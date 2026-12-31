// refuse.S (arm64): br's errors and warnings when a database cannot be opened or its pending sync-merge
// state cannot be inspected. Shared across lane 1 (file.S), lane 3 (wal.S), and lane 4 (damage.S / write.S / rows.S).
// Rules: S65 (44-err-conflict); beads_rust v0.7.6 src/main.rs (lines 220-482, 1327-1474, 1695-1734);
// beads_rattle shell/src/conflict.rt (lines 222-250).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "hold.h"
#include "parts.h"

// open_refused `how` bitflags (copy into api.h alongside the prototype):
#define REFUSE_KIND_MASK     3      // bits 0..1: fallback error kind when `inner` lacks a Display prefix
#define REFUSE_KIND_DB       0      // DATABASE_ERROR (status 2, prefix "Database error: ")
#define REFUSE_KIND_CONFLICT 1      // SYNC_CONFLICT  (status 6, prefix "Sync conflict: ")
#define REFUSE_KIND_CONFIG   2      // CONFIG_ERROR   (status 7, prefix "Configuration error: ")
#define REFUSE_KIND_IO       3      // IO_ERROR       (status 8, prefix "I/O error: "): only with the prefix in `inner`, else as REFUSE_KIND_DB
#define REFUSE_BUSY          4      // BusyRecovery: appends WAL_RECOVERY_REMEDIATION in refuse msg, JSON warning remediation, error_database_busy_recovery()
#define REFUSE_WARN_ONLY     8      // read-only: append sync_merge_pending_unknown warning to g_notice and return 0 (no lock, no error)
#define REFUSE_LOCKED        16     // caller already holds HOLD_TWO (.write.lock + .br-db-write-<hash>.lock)
#define REFUSE_FAULT         32     // store emitted error via fault_keep(status, out_len_before) and return NOT_MINE
#define REFUSE_NO_LOCK       64     // read-only failure: do not take HOLD_TWO before emitting the error

// Disposition codes returned by open_refused_disposition():
#define RF_DISP_SKIP         0      // doctor, sync --merge, or no parsed CLI command -> NOT_MINE
#define RF_DISP_REFUSE       1      // mutating command (command_must_refuse_during_pending_merge)
#define RF_DISP_READONLY     2      // read-only command (advisory warning + disable auto-sync)

BSS_SYM(rf_warned, 8, 3)            // 1 once sync_merge_pending_unknown warning has been queued in g_notice

RODATA
rf_env_rust_log: .asciz "RUST_LOG="

TEXT_LIT rf_s_pfx_db,    "Database error: "
TEXT_LIT rf_s_pfx_sc,    "Sync conflict: "
TEXT_LIT rf_s_pfx_cf,    "Configuration error: "
TEXT_LIT rf_s_pfx_io,    "I/O error: "
TEXT_LIT rf_s_busy_msg,  "database is busy (recovery in progress)"
TEXT_LIT rf_s_busy_full, "Database error: database is busy (recovery in progress)"
TEXT_LIT rf_s_dot_sp,    ". "
TEXT_LIT rf_s_busy_rem,  "The WAL index (.beads/beads.db-shm) must be rebuilt before br can read the database. Run `br doctor migrate-schema recover`: it rebuilds the index, keeps the pre-recovery files under .beads/.br_recovery, and does not change issue data. If another br process is recovering the database right now, retry after it finishes."
TEXT_LIT rf_s_open,      "Refusing storage open because pending sync-merge state could not be inspected under database-family authority: "
TEXT_LIT rf_s_nodb,      "Refusing no-DB mutation because pending sync-merge state could not be inspected under database-family authority: "

TEXT_LIT rf_s_wj1,       "{\"level\":\"warning\",\"code\":\"sync_merge_pending_unknown\",\"message\":\"Read-only command is proceeding with automatic sync disabled because pending merge state could not be inspected\",\"inspection_error\":"
TEXT_LIT rf_s_wj2,       ",\"remediation\":"
TEXT_LIT rf_s_wj_defrem, "\"Run `br doctor --json` and restore read-only database-family access before mutating.\""
TEXT_LIT rf_s_wj_end,    "}\n"

TEXT_LIT rf_s_wt1,       "warning: could not prove that no sync merge is pending ("
TEXT_LIT rf_s_wt2,       "). Read-only command will proceed with automatic sync disabled; do not mutate until `br doctor` succeeds.\n"

// Unconditional mutating commands from beads_rust v0.7.6 src/main.rs::command_must_refuse_during_pending_merge
// (terminated by 255). Flag-conditional commands (sync, epic close-eligible, orphans, agents) and
// doctor (exempt) are handled explicitly in open_refused_disposition().
.p2align 2
rf_never_open:
    .byte CMD_INIT, CMD_CONFIG_SET, CMD_CONFIG_EDIT, CMD_HISTORY_PRUNE, CMD_HISTORY_RESTORE
    .byte CMD_AUDIT_RECORD, CMD_AUDIT_COORDINATION, CMD_AUDIT_LABEL, CMD_AGENTS, 255
rf_mut_cmds:
    .byte CMD_CLOSE, CMD_CREATE, CMD_DEFER, CMD_DELETE, CMD_INIT
    .byte CMD_Q, CMD_REOPEN, CMD_UNDEFER, CMD_UPDATE
    .byte CMD_AUDIT_RECORD, CMD_AUDIT_COORDINATION, CMD_AUDIT_LABEL
    .byte CMD_CAPACITY_EXEMPT, CMD_CAPACITY_RENEW, CMD_CAPACITY_REVOKE
    .byte CMD_COMMENTS_ADD
    .byte CMD_CONFIG_SET, CMD_CONFIG_DELETE, CMD_CONFIG_EDIT
    .byte CMD_DEP_ADD, CMD_DEP_IMPORT, CMD_DEP_REMOVE
    .byte CMD_GATE_REPORT
    .byte CMD_HISTORY_RESTORE, CMD_HISTORY_PRUNE
    .byte CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME
    .byte CMD_QUERY_SAVE, CMD_QUERY_DELETE
    .byte 255

// Doctor commands (exempt from pending sync-merge startup inspection in main.rs)
.p2align 2
rf_doctor_cmds:
    .byte CMD_DOCTOR
    .byte CMD_DOCTOR_CAPABILITIES, CMD_DOCTOR_ROBOT_DOCS, CMD_DOCTOR_HEALTH
    .byte CMD_DOCTOR_LS, CMD_DOCTOR_UNDO, CMD_DOCTOR_MIGRATE_SCHEMA, CMD_DOCTOR_EXPLAIN
    .byte CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER, CMD_DOCTOR_MIGRATE_SCHEMA_PLAN
    .byte CMD_DOCTOR_MIGRATE_SCHEMA_APPLY, CMD_DOCTOR_MIGRATE_SCHEMA_UNDO
    .byte CMD_DOCTOR_MIGRATE_SCHEMA_HEAL
    .byte 255

TEXT

// rf_copy(x0 = dst, x1 = src, x2 = n) -> x0 = dst + n
.p2align 2
rf_copy:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// rf_starts_with(x0 = p, x1 = n, x2 = pfx, x3 = pfx_n) -> 1 if p[0..n] starts with pfx[0..pfx_n], else 0.
.p2align 2
rf_starts_with:
    cmp x1, x3
    b.lo 9f
    mov x4, #0
1:  cmp x4, x3
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// rf_line_has(x0 = cmd_id, x1 = LINE *scratch) -> 0 ok, NOT_MINE on error.
// Preserves g_ctx.CTX_FLAGS across line_command().
.p2align 2
rf_load_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x19, [x9, #CTX_FLAGS]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t open_refused_warned(void):
// Returns 1 if sync_merge_pending_unknown was emitted in this process (read-only command must keep
// automatic sync disabled), else 0.
FN(open_refused_warned)
    ADDR x9, SYM(rf_warned)
    ldr x0, [x9]
    ret
END(open_refused_warned)

// int64_t open_refused_disposition(void):
// Classifies the current CLI command per beads_rust v0.7.6 src/main.rs::pending_merge_startup_disposition:
//   0 (RF_DISP_SKIP)     = doctor, sync --merge, a mere plan of sync --reconcile-additive, sync --migrate-source-repo-path (sync_mode_opens_storage: br
//                          never looks for a merge before those two), or no parsed CLI command
//   1 (RF_DISP_REFUSE)   = mutating command (must refuse on unknown pending sync-merge state)
//   2 (RF_DISP_READONLY) = read-only command (emits sync_merge_pending_unknown warning)
FN(open_refused_disposition)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = LINE (32 bytes)
    bl SYM(line_cmd_id)
    tbnz x0, #63, .rd_skip
    mov x19, x0

    // 1. Doctor commands are exempt
    ADDR x9, rf_doctor_cmds
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp w10, w19
    b.eq .rd_skip
    b 1b

2:  // 2. Unconditional mutating commands
    ADDR x9, rf_mut_cmds
3:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 4f
    cmp w10, w19
    b.eq .rd_refuse
    b 3b

4:  // 3. Flag-conditional commands
    cmp x19, #CMD_SYNC
    b.eq .rd_sync
    cmp x19, #CMD_EPIC_CLOSE_ELIGIBLE
    b.eq .rd_epic_ce
    cmp x19, #CMD_ORPHANS
    b.eq .rd_orphans
    cmp x19, #CMD_AGENTS
    b.eq .rd_agents
    b .rd_readonly

.rd_sync:
    mov x0, x19
    add x1, sp, #32
    bl rf_load_line
    cbnz x0, .rd_skip
    add x20, sp, #32
    mov x0, x20
    mov w1, #OPT_MERGE
    bl SYM(line_value)
    cbnz x0, .rd_skip               // sync --merge is Resume, not Refuse or ReadOnly
    mov x0, x20
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    mov x0, x20
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    mov x0, x20
    mov w1, #OPT_RECONCILE
    bl SYM(line_value)
    cbz x0, 10f
    mov x0, x20
    mov w1, #OPT_DRY_RUN
    bl SYM(line_value)
    cbz x0, .rd_refuse
    b .rd_readonly
10: mov x0, x20
    mov w1, #OPT_MIGRATE_SOURCE_REPO_PATH
    bl SYM(line_value)
    cbnz x0, .rd_skip               // it opens the database by itself, much later
    mov x0, x20
    mov w1, #OPT_RECONCILE_ADDITIVE
    bl SYM(line_value)
    cbz x0, .rd_readonly
    mov x0, x20
    mov w1, #OPT_APPLY
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    b .rd_skip

.rd_epic_ce:
    mov x0, x19
    add x1, sp, #32
    bl rf_load_line
    cbnz x0, .rd_skip
    add x0, sp, #32
    mov w1, #OPT_DRY_RUN
    bl SYM(line_value)
    cbz x0, .rd_refuse              // close-eligible without --dry-run mutates
    b .rd_readonly

.rd_orphans:
    mov x0, x19
    add x1, sp, #32
    bl rf_load_line
    cbnz x0, .rd_skip
    add x0, sp, #32
    mov w1, #OPT_FIX
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    b .rd_readonly

.rd_agents:
    mov x0, x19
    add x1, sp, #32
    bl rf_load_line
    cbnz x0, .rd_skip
    add x20, sp, #32
    mov x0, x20
    mov w1, #OPT_DRY_RUN
    bl SYM(line_value)
    cbnz x0, .rd_readonly
    mov x0, x20
    mov w1, #OPT_ADD
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    mov x0, x20
    mov w1, #OPT_REMOVE
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    mov x0, x20
    mov w1, #OPT_UPDATE
    bl SYM(line_value)
    cbnz x0, .rd_refuse
    b .rd_readonly

.rd_skip:
    mov x0, #RF_DISP_SKIP
    b .rd_ret
.rd_refuse:
    mov x0, #RF_DISP_REFUSE
    b .rd_ret
.rd_readonly:
    mov x0, #RF_DISP_READONLY
.rd_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(open_refused_disposition)

// int64_t line_never_opens(void): 1 if this command changes something and never opens the storage as the others do: br looks for a pending merge before it, and that is all.
// (init opens it without a recovery)
FN(line_never_opens)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x9, rf_never_open
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    b 9f
2:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(line_never_opens)

// void refused_of(const SETUP *setup): a command that doesn't come through setup_open says which tracker refused_why has to look at
FN(refused_of)
    ADDR x9, SYM(g_opened)
    mov x11, #0
1:  ldr x10, [x0, x11]
    str x10, [x9, x11]
    add x11, x11, #8
    cmp x11, #SU_SIZE
    b.lo 1b
    ret
END(refused_of)

// void refused_why(void): behind a changing command that gave up without an error of its own. Before each of them br looks whether a merge is pending, so if
// that is what is wrong, or if it can't look, those words are kept (fault_keep), and it is no gap
FN(refused_why)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_opened)
    ldr x9, [x19, #SU_DB]
    cbz x9, 9f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 9f
    bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_REFUSE
    b.ne 9f
    bl SYM(hold_own)
    mov x20, x0                     // DMG_LOCKED
    bl SYM(setup_no_db)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ubfx x9, x9, #1, #1             // F_NO_DB
    orr x0, x0, x9
    orr x1, x20, x0, lsl #1         // DMG_NO_DB
    mov x0, x19
    bl SYM(damage_open_failed)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(refused_why)

// rf_append_notice(x0 = const uint8_t *p, x1 = uint64_t n):
// Appends p[0..n] to main.S's g_notice STR (preserving any prior notice bytes).
.p2align 2
rf_append_notice:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // new_p
    mov x20, x1                     // new_n
    cbz x20, 9f
    ADDR x21, SYM(g_notice)
    ldp x22, x23, [x21]             // old_p, old_n
    cbnz x23, 1f
    stp x19, x20, [x21]
    b 9f
1:  add x0, x23, x20
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x22
    mov x2, x23
    bl rf_copy
    mov x1, x19
    mov x2, x20
    bl rf_copy
    add x10, x23, x20
    stp x24, x10, [x21]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rf_emit_warning(x0 = full_p, x1 = full_n, x2 = is_busy):
// Formats `sync_merge_pending_unknown` (JSON or human text per error_is_json()) and appends it to g_notice,
// at most once per process.
.p2align 2
rf_emit_warning:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR taken
    ADDR x9, SYM(rf_warned)
    ldr x10, [x9]
    cbnz x10, 9f
    mov x10, #1
    str x10, [x9]
    ADDR x9, SYM(g_read_unlocked)
    str x10, [x9]

    mov x19, x0                     // full_p
    mov x20, x1                     // full_n
    mov x21, x2                     // is_busy

    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]     // saved out_len

    bl SYM(error_is_json)
    cbz x0, 20f

    // JSON warning line
    ADDR x0, rf_s_wj1
    mov x1, #rf_s_wj1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, rf_s_wj2
    mov x1, #rf_s_wj2_len
    bl SYM(out_bytes)
    cbz x21, 10f
    ADDR x0, rf_s_busy_rem
    mov x1, #rf_s_busy_rem_len
    bl SYM(out_quoted)
    b 11f
10: ADDR x0, rf_s_wj_defrem
    mov x1, #rf_s_wj_defrem_len
    bl SYM(out_bytes)
11: ADDR x0, rf_s_wj_end
    mov x1, #rf_s_wj_end_len
    bl SYM(out_bytes)
    b 30f

20: // Human text warning line
    ADDR x0, rf_s_wt1
    mov x1, #rf_s_wt1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ADDR x0, rf_s_wt2
    mov x1, #rf_s_wt2_len
    bl SYM(out_bytes)

30: mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl rf_append_notice

9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rf_own_part() -> 1 if this run is the part of a line (parts.S) for its ids of the own tracker: that one is opened then, wherever the other ids lead
.p2align 2
rf_own_part:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(part_now)
    cbz x0, 9f
    ldr x9, [x0, #PT_DIR]
    ldr x10, [x0, #PT_FLAGS]
    mov x0, #0
    cbnz x9, 9f
    tst x10, #PTF_NOTHING           // br has only looked at it
    cset x0, eq
9:  ldp x29, x30, [sp], #16
    ret

// uint64_t refused_elsewhere(const SETUP *setup): 1 where br has no error for a database that can't be read: a `sync` that says itself how the file is
// taken over sets that database aside, and a command that only looks, with an id of another tracker, never opens it
//   x19 setup
FN(refused_elsewhere)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(sync_defers)
    cbnz x0, 7f
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 8f
    bl SYM(part_leads)
    cbnz x0, 8f
    bl rf_own_part
    cbnz x0, 8f
    mov x0, x19
    bl SYM(routes_elsewhere)
    cbnz x0, 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(refused_elsewhere)

// int64_t open_refused(SETUP *setup, uint64_t how, const STR *inner);
//
// Contract (for lanes 1, 3, 4 and api.h):
//   Puts out br's error or read-only warning when a database cannot be opened or its pending sync-merge
//   state cannot be inspected, wrapping the engine/inspection error `inner`.
//
//   Arguments:
//     setup  Tracker SETUP * (used for HOLD_TWO when acquiring database-family authority; may be 0 if REFUSE_LOCKED/REFUSE_NO_LOCK/REFUSE_WARN_ONLY).
//     how    Bitmask of REFUSE_* flags:
//              Bits 0..1 (REFUSE_KIND_MASK): fallback kind when `inner` lacks a Display prefix:
//                REFUSE_KIND_DB (0)       -> DATABASE_ERROR (status 2, "Database error: ")
//                REFUSE_KIND_CONFLICT (1) -> SYNC_CONFLICT  (status 6, "Sync conflict: ")
//                REFUSE_KIND_CONFIG (2)   -> CONFIG_ERROR   (status 7, "Configuration error: ")
//              REFUSE_BUSY (4)            -> BusyRecovery: appends ". " + WAL_RECOVERY_REMEDIATION in mutating
//                                            "Refusing ..." messages, uses WAL_RECOVERY_REMEDIATION in JSON warning
//                                            "remediation", and emits error_database_busy_recovery() on read-only error.
//                                            Also auto-detected when `inner` is "Database error: database is busy (recovery in progress)".
//              REFUSE_WARN_ONLY (8)       -> On a read-only command, emit only the `sync_merge_pending_unknown` warning
//                                            (to g_notice, once per process) and return 0 so the command proceeds with
//                                            automatic sync disabled (or emits a distinct error). Ignored on mutating commands.
//              REFUSE_LOCKED (16)         -> Caller already holds HOLD_TWO; do not call hold_take/hold_drop.
//              REFUSE_FAULT (32)          -> On non-zero error exit, call fault_keep(status, out_len_before) and return NOT_MINE.
//              REFUSE_NO_LOCK (64)        -> On read-only failure, do not take HOLD_TWO before emitting the error.
//     inner  STR * of the engine/inspection error, with or without its BeadsError Display prefix
//            ("Database error: ", "Sync conflict: ", or "Configuration error: ").
//            May be 0 or empty when REFUSE_BUSY is set (uses canonical busy-recovery text).
//
//   Returns:
//     - NOT_MINE if RUST_LOG is non-empty, command is doctor / sync --merge / unknown, or (REFUSE_FAULT and error emitted).
//     - 0 on read-only command with REFUSE_WARN_ONLY (warning queued in g_notice; open_refused_warned() == 1).
//     - br's exit status (2, 6, 7, or hold_take's status) after emitting the structured JSON/text error.
FN(open_refused)
    sub sp, sp, #(128 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = out_len_before
    // [sp, #104] = kind (0=DB, 1=CONFLICT, 2=CONFIG)
    // [sp, #112] = is_busy (0 or 1)
    // [sp, #120] = disposition (1=REFUSE, 2=READONLY)
    // [sp, #128 .. 128+H_SIZE-1] = HOLD
    mov x19, x0                     // setup
    mov x20, x1                     // how
    mov x21, x2                     // inner STR *

    // 1. Refuse non-empty RUST_LOG before touching anything
    ADDR x0, rf_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .or_not_mine

1:  // 2. Classify command (must run before any lock or warning)
    bl SYM(open_refused_disposition)
    cbz x0, .or_not_mine
    str x0, [sp, #120]
    cmp x0, #2
    b.ne 191f
    tbnz x20, #3, 191f              // REFUSE_WARN_ONLY
    bl SYM(part_leads)
    cbnz x0, 191f
    bl rf_own_part
    cbnz x0, 191f
    mov x0, x19
    bl SYM(routes_first_elsewhere)
    cbnz x0, .or_not_mine           // br reads that tracker first, and perhaps never opens this one
191:

    // 3. Normalize inner -> full=(x22,x23), body=(x24,x25), kind([sp,#104]), is_busy([sp,#112])
    ubfx x26, x20, #2, #1           // is_busy = (how & REFUSE_BUSY) != 0
    cbz x21, 5f
    ldp x22, x23, [x21]
    cbz x22, 5f
    cbnz x23, 6f
5:  // Empty/NULL inner: allowed only with REFUSE_BUSY
    cbz x26, .or_not_mine
    ADDR x22, rf_s_busy_full
    mov x23, #rf_s_busy_full_len
    ADDR x24, rf_s_busy_msg
    mov x25, #rf_s_busy_msg_len
    str xzr, [sp, #104]
    mov x9, #1
    str x9, [sp, #112]
    b 20f

6:  // Check known Display prefixes on inner
    mov x0, x22
    mov x1, x23
    ADDR x2, rf_s_pfx_db
    mov x3, #rf_s_pfx_db_len
    bl rf_starts_with
    cbz x0, 7f
    str xzr, [sp, #104]             // kind = DB
    mov x9, #rf_s_pfx_db_len
    add x24, x22, x9
    sub x25, x23, x9
    b 15f

7:  mov x0, x22
    mov x1, x23
    ADDR x2, rf_s_pfx_sc
    mov x3, #rf_s_pfx_sc_len
    bl rf_starts_with
    cbz x0, 8f
    mov x9, #REFUSE_KIND_CONFLICT
    str x9, [sp, #104]
    mov x9, #rf_s_pfx_sc_len
    add x24, x22, x9
    sub x25, x23, x9
    b 15f

8:  mov x0, x22
    mov x1, x23
    ADDR x2, rf_s_pfx_cf
    mov x3, #rf_s_pfx_cf_len
    bl rf_starts_with
    cbz x0, 9f
    mov x9, #REFUSE_KIND_CONFIG
    str x9, [sp, #104]
    mov x9, #rf_s_pfx_cf_len
    add x24, x22, x9
    sub x25, x23, x9
    b 15f

9:  and x9, x20, #REFUSE_KIND_MASK
    cbz x9, 90f                     // for a caller that blames the database it is part of the database's error
    mov x0, x22
    mov x1, x23
    ADDR x2, rf_s_pfx_io
    mov x3, #rf_s_pfx_io_len
    bl rf_starts_with
    cbz x0, 90f
    mov x9, #REFUSE_KIND_IO
    str x9, [sp, #104]
    mov x9, #rf_s_pfx_io_len
    add x24, x22, x9
    sub x25, x23, x9
    b 15f

90: // No Display prefix: prepend according to (how & REFUSE_KIND_MASK)
    mov x24, x22
    mov x25, x23
    tbz x20, #8, 900f               // REFUSE_PLAIN
    str xzr, [sp, #104]
    b 15f
900:
    and x9, x20, #REFUSE_KIND_MASK
    cmp x9, #REFUSE_KIND_CONFLICT
    b.eq 91f
    cmp x9, #REFUSE_KIND_CONFIG
    b.eq 92f
    str xzr, [sp, #104]
    ADDR x27, rf_s_pfx_db
    mov x28, #rf_s_pfx_db_len
    b 95f
91: str x9, [sp, #104]
    ADDR x27, rf_s_pfx_sc
    mov x28, #rf_s_pfx_sc_len
    b 95f
92: str x9, [sp, #104]
    ADDR x27, rf_s_pfx_cf
    mov x28, #rf_s_pfx_cf_len
95: add x23, x28, x25
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x27
    mov x2, x28
    bl rf_copy
    mov x1, x24
    mov x2, x25
    bl rf_copy

15: // Auto-detect BusyRecovery if kind == DB && body == "database is busy (recovery in progress)"
    cbnz x26, 16f
    ldr x9, [sp, #104]
    cbnz x9, 16f
    mov x9, #rf_s_busy_msg_len
    cmp x25, x9
    b.ne 16f
    mov x0, x24
    ADDR x1, rf_s_busy_msg
    mov x2, #rf_s_busy_msg_len
    bl SYM(k_equal)
    mov x26, x0
16: str x26, [sp, #112]

20: // Record CTX_OUT_LEN before emitting anything (for REFUSE_FAULT)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]

    ldr x9, [sp, #120]
    cmp x9, #RF_DISP_READONLY
    b.eq .or_readonly

    // ---- Mutating command (RF_DISP_REFUSE) ----
    // Acquire and release HOLD_TWO unless REFUSE_LOCKED or setup == 0
    cbz x19, 30f
    tst x20, #REFUSE_LOCKED
    b.ne 30f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #128
    bl SYM(hold_take)
    cbnz x0, .or_finish_rc          // propagate lock error (or NOT_MINE)
    add x0, sp, #128
    bl SYM(hold_drop)

30: // Determine F_NO_DB (CTX_FLAGS bit 1, CLI --no-db, or setup_no_db)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tst x10, #F_NO_DB
    b.ne 31f
    mov w0, #OPT_NO_DB
    bl SYM(line_global)
    cbnz x0, 31f
    bl SYM(setup_no_db)
    cbnz x0, 31f
    ADDR x27, rf_s_open
    mov x28, #rf_s_open_len
    b 32f
31: ADDR x27, rf_s_nodb
    mov x28, #rf_s_nodb_len

32: // Build message = prefix + full [+ ". " + WAL_RECOVERY_REMEDIATION if is_busy]
    ldr x26, [sp, #112]             // is_busy
    add x0, x28, x23
    cbz x26, 33f
    mov x9, #rf_s_dot_sp_len
    add x0, x0, x9
    mov x9, #rf_s_busy_rem_len
    add x0, x0, x9
33: mov x21, x0                     // total len
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // msg_p
    mov x1, x27
    mov x2, x28
    bl rf_copy
    mov x1, x22
    mov x2, x23
    bl rf_copy
    cbz x26, 34f
    ADDR x1, rf_s_dot_sp
    mov x2, #rf_s_dot_sp_len
    bl rf_copy
    ADDR x1, rf_s_busy_rem
    mov x2, #rf_s_busy_rem_len
    bl rf_copy
34: mov x0, x24
    mov x1, x21
    bl SYM(error_sync_conflict)
    b .or_finish_rc

    // ---- Read-only command (RF_DISP_READONLY) ----
.or_readonly:
    mov x0, x22
    mov x1, x23
    ldr x2, [sp, #112]
    bl rf_emit_warning

    tst x20, #REFUSE_WARN_ONLY
    b.eq 40f
    mov x0, #0
    b .or_ret

40: // Read-only failure: acquire & release HOLD_TWO unless REFUSE_LOCKED | REFUSE_NO_LOCK | setup == 0
    cbz x19, 45f
    tbnz x20, #4, 45f               // REFUSE_LOCKED
    tbnz x20, #6, 45f               // REFUSE_NO_LOCK
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #128
    bl SYM(hold_take)
    cbnz x0, .or_finish_rc
    add x0, sp, #128
    bl SYM(hold_drop)

45: // Emit underlying error
    ldr x9, [sp, #112]              // is_busy
    cbz x9, 46f
    bl SYM(error_database_busy_recovery)
    b .or_finish_rc
46: ldr x9, [sp, #104]              // kind
    cmp x9, #REFUSE_KIND_CONFLICT
    b.eq 47f
    cmp x9, #REFUSE_KIND_CONFIG
    b.eq 48f
    cmp x9, #REFUSE_KIND_IO
    b.eq 49f
    mov x0, x24
    mov x1, x25
    bl SYM(error_database)
    b .or_finish_rc
49: mov x0, x24
    mov x1, x25
    bl SYM(error_io)
    b .or_finish_rc
47: mov x0, x24
    mov x1, x25
    bl SYM(error_sync_conflict)
    b .or_finish_rc
48: mov x0, x24
    mov x1, x25
    bl SYM(error_config)

.or_finish_rc:
    cmn x0, #1
    b.eq .or_not_mine
    tst x20, #REFUSE_FAULT
    b.eq .or_ret
    ldr x1, [sp, #96]               // out_len_before
    bl SYM(fault_keep)
.or_not_mine:
    mov x0, #NOT_MINE
.or_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + H_SIZE)
    ret
END(open_refused)

NOTE_STACK
