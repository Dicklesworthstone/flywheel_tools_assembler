// wal.S (arm64): SQLite WAL, SHM, journal, and namespace sidecar reader/validator for br (lane 3, fta-fyk.2.4).
// Hooked once from db.S::db_open_image right after main 100-byte header validation.
// Rules: beads_rattle shell/src/store.rt (frames_for, is_stale_index, private_wal_frames, is_wal_lost, is_done_beyond, is_shut),
//        beads_rust v0.7.6 WAL / SHM / private snapshot recovery.
//
// Prototype for api.h:
//   int64_t wal_load(DB *db, uint8_t *pbuf, uint64_t plen, uint32_t main_mode);
//   Expects: db->main, db->page_size, db->usable, db->main_pages, db->page_count filled from main beads.db;
//            pbuf[0..plen] holds the NUL-terminated DB path with >= 32 spare bytes after plen;
//            main_mode is the st_mode of beads.db.
//   Returns: 0 on success (filling db->wal, db->shm, db->wal_table, db->page_count, db->flags), or NOT_MINE (-1).
//   Guarantees: bounds-checked throughout (never reads past mapped file length); zero side effects before certainty.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

#define S_IFIFO 0x1000
#include "line.h"
#include "db.h"
#include "hold.h"

#define W_S_IFMT       0xf000
#define W_S_IFREG      0x8000
#define W_S_IFDIR      0x4000
#define W_S_IFIFO      0x1000
#define W_WAL_HDR_SZ   32
#define W_SHM_MIN_SZ   32768
#define W_E_INTR       4

// Extra DB_FLAGS bits (bit 0 is DBF_HAS_WAL in db.h)
#define DBF_IGNORED_WAL       2
#define DBF_PRIVATE_WAL       4
#define DBF_EMPTY_DONE_BEYOND 8

// Caller mode bits returned by wal_call_mode
#define WM_NO_DB          1
#define WM_IS_STATUS      2
#define WM_IS_FIXED       4
#define WM_READ_ONLY      8
#define WM_CAN_PRIVATE    16
#define WM_ALREADY_LOCKED 32

// refuse.S flags & disposition (matching br/next/refuse.S & api.h)
#define REFUSE_KIND_DB       0
#define REFUSE_KIND_CONFLICT 1
#define REFUSE_KIND_CONFIG   2
#define REFUSE_BUSY          4
#define REFUSE_WARN_ONLY     8
#define REFUSE_LOCKED        16
#define REFUSE_FAULT         32
#define REFUSE_NO_LOCK       64
#define RF_DISP_SKIP         0
#define RF_DISP_REFUSE       1
#define RF_DISP_READONLY     2

// WAL preflight error kinds for w_format_preflight
#define WPF_MAGIC     1
#define WPF_VERSION   2
#define WPF_PAGESIZE  3
#define WPF_CHECKSUM  4

.macro W_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro W_LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

// Pending loose-sidecar mend state (deferred to wal_settle so nothing on disk is touched before certainty)
#define WMEND_ACTIVE   0            // u64: 1 if pending
#define WMEND_PBUF     8            // uint8_t * (arena copy with >= 32 spare bytes)
#define WMEND_PLEN     16           // u64
#define WMEND_CMODE    24           // u64 (call_mode)
#define WMEND_MODES    32           // u64 (gate_mode lo32 | use_mode hi32)
#define WMEND_SIZE     48

BSS_SYM(g_wal_ro_lenient, 8, 3)     // 1 once a read-only open relied on ignored_wal / private_wal / empty_done_beyond
BSS_SYM(g_wal_opened_ok, 8, 3)      // 1 once wal_load succeeded in this process (later opens may hold HOLD_TWO)
BSS_SYM(g_wal_import_probe, 8, 3)   // 1 if direct db_open_image() probe (import_locks) ran before commit open
BSS_SYM(g_wal_mend, WMEND_SIZE, 3)  // deferred loose-sidecar chmod state for wal_settle()
BSS_SYM(g_wal_cur, 24, 3)           // active wal_load context: [0]=pbuf, [8]=plen, [16]=call_mode

RODATA
w_env_rust_log:  .asciz "RUST_LOG="
w_sqlite_magic:  .ascii "SQLite format 3\0"
w_hex_digits:    .ascii "0123456789abcdef"

TEXT_LIT w_suf_journal, "-journal\0"
TEXT_LIT w_suf_gate,    "-fsqlite-ns-gate\0"
TEXT_LIT w_suf_use,     "-fsqlite-ns-use\0"
TEXT_LIT w_suf_wal,     "-wal\0"
TEXT_LIT w_suf_shm,     "-shm\0"
TEXT_LIT w_suf_cert,    "-wal-cert\0"
TEXT_LIT w_suf_chead,   "-wal-cert-head\0"
TEXT_LIT w_suf_jsonl,   SEP_S "issues.jsonl\0"
TEXT_LIT w_suf_jsonl_old, SEP_S "beads.jsonl\0"
TEXT_LIT w_s_db_error,  "Database error: "
TEXT_LIT w_suf_recdir,  SEP_S ".br_recovery\0"
TEXT_LIT w_suf_trunc,   ".truncated-wal\0"
TEXT_LIT w_suf_wlock,   SEP_S ".write.lock\0"
w_str_dot:       .asciz "."
w_str_slash:     .asciz "/"
w_cert_magic:    .ascii "FSQLCERT\004\000"
w_ec_sync_conf:  .asciz "SYNC_CONFLICT"
w_ec_db_err:     .asciz "DATABASE_ERROR"

TEXT_LIT w_s_priv_ctx1,   "engine recovery failed at private-recovery; complete pre-state retained at "
TEXT_LIT w_s_priv_ctx2,   SEP_S ".br_recovery" SEP_S "schema-migrations" SEP_S
TEXT_LIT w_s_priv_ctx3,   SEP_S "recovery-before"
TEXT_LIT w_s_priv_mid,    ": Sync conflict: "
TEXT_LIT w_s_priv_inner,  "WAL page size disagrees with the database during index recovery"
TEXT_LIT w_s_priv_j1,     "{\"message\":\"WAL page size disagrees with the database during index recovery\",\"wrapper_context\":"
TEXT_LIT w_s_priv_j2,     "}"
TEXT_LIT w_s_priv_bmid,   ": Database error: database is busy (recovery in progress)"
TEXT_LIT w_s_priv_bj1,    "{\"wrapper_context\":"
TEXT_LIT w_s_priv_bhint,  "The WAL index (.beads/beads.db-shm) must be rebuilt before br can read the database. Run `br doctor migrate-schema recover`: it rebuilds the index, keeps the pre-recovery files under .beads/.br_recovery, and does not change issue data. If another br process is recovering the database right now, retry after it finishes."
TEXT_LIT w_s_z_dash,      "Z-"
TEXT_LIT w_s_dash0,       "-0"

TEXT_LIT w_s_ar1,         "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the original database could not be opened ("
TEXT_LIT w_s_ar2,         "); unflushed tombstones, dirty issues, and their relationships could not be read\nThe database was not replaced. Keep the current database family at '"
TEXT_LIT w_s_ar3,         "' and any previously retained recovery files in '"
TEXT_LIT w_s_ar4,         "'. Run `br doctor` to inspect the damage, then use `br doctor --repair` for explicit best-effort repair and review its preservation warnings. A repair can only preserve state it can read; retained files are not proof that unreadable changes can be recovered."

TEXT_LIT w_s_db_pfx,      "Database error: "
TEXT_LIT w_s_io_isdir,    "Database error: I/O error: Is a directory (os error 21)"
TEXT_LIT w_s_io_isdir_b,  "I/O error: Is a directory (os error 21)"
TEXT_LIT w_s_io_eperm_b,  "I/O error: Permission denied (os error 13)"
TEXT_LIT w_s_jrn_trunc1,  "Database error: database disk image is malformed: rollback journal has a nonzero truncated magic: "
TEXT_LIT w_s_jrn_trunc2,  " bytes"
TEXT_LIT w_s_loose_w1,    "Pending sync-merge state is unknown because an fsqlite namespace sidecar beside database '"
TEXT_LIT w_s_loose_w2,    "' is group/other accessible; the repair to owner-only (0600) runs once the database-family authority is held"
TEXT_LIT w_s_cert_garb,   "WAL file is corrupt: parallel WAL certificate sidecar starts with non-record garbage"
TEXT_LIT w_s_cert_magic,  "WAL file is corrupt: parallel WAL certificate newest record is invalid: durable certificate record magic mismatch"
TEXT_LIT w_s_cert_bound,  "WAL file is corrupt: parallel WAL certificate suffix does not start at a record boundary"
TEXT_LIT w_s_cert_ver,    "WAL file is corrupt: parallel WAL certificate newest record is invalid: unsupported durable certificate record version "
TEXT_LIT w_s_cert_len1,   "WAL file is corrupt: parallel WAL certificate newest record is invalid: durable certificate record length mismatch: declared "
TEXT_LIT w_s_cert_actual, ", actual "
TEXT_LIT w_s_cert_foot1,  "WAL file is corrupt: parallel WAL certificate suffix is invalid: durable certificate length footer mismatch: header="
TEXT_LIT w_s_cert_foot2,  ", footer="
TEXT_LIT w_s_cert_crc,    "WAL file is corrupt: parallel WAL certificate newest record is invalid: durable certificate envelope checksum mismatch"

TEXT_LIT w_s_head_zero,   "WAL file is corrupt: parallel WAL checkpoint certificate handoff has invalid size 0"
TEXT_LIT w_s_head_short,  "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: durable certificate record too short: expected at least 152, got "
TEXT_LIT w_s_head_magic,  "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: durable certificate record magic mismatch"
TEXT_LIT w_s_head_ver,    "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: unsupported durable certificate record version "
TEXT_LIT w_s_head_len1,   "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: durable certificate record length mismatch: declared "
TEXT_LIT w_s_head_foot1,  "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: durable certificate length footer mismatch: header="
TEXT_LIT w_s_head_crc,    "WAL file is corrupt: parallel WAL checkpoint certificate handoff is invalid: durable certificate envelope checksum mismatch"

TEXT_LIT w_s_eng_refused, "engine recovery refused before opening: WAL contains frames that may hold committed, uncheckpointed changes; close other database readers/writers and have the owning SQLite engine complete a truncating checkpoint before retrying; do not delete or replace the WAL or rebuild this database from JSONL"
TEXT_LIT w_s_no_hdr,      "Refusing writable database open because committed WAL frames exist without a stable readable main-database header"
TEXT_LIT w_s_pend_sch,    "Pending sync-merge state is unknown because the database schema is missing or unreadable"
TEXT_LIT w_s_hdr_small1,  "Database error: database disk image is malformed: database file too small for header: "
TEXT_LIT w_s_hdr_small2,  " bytes (< 100)"
TEXT_LIT w_s_hdr_magic,   "Database error: database disk image is malformed: invalid database header: invalid database header magic"
TEXT_LIT w_s_pf_magic1,   "Refusing schema preflight because WAL magic 0x"
TEXT_LIT w_s_pf_magic2,   " is invalid"
TEXT_LIT w_s_pf_ver1,     "Refusing schema preflight because WAL format version "
TEXT_LIT w_s_pf_ver2,     " is unsupported"
TEXT_LIT w_s_pf_ps1,      "Refusing schema preflight because WAL page size "
TEXT_LIT w_s_pf_ps2,      " is invalid"
TEXT_LIT w_s_pf_csum,     "Refusing schema preflight because the WAL header checksum is invalid"
TEXT_LIT w_s_pf_wal_nr,   "Refusing schema preflight because the WAL path is not a regular file"
TEXT_LIT w_s_wal_ver1,    "Database error: WAL file is corrupt: unsupported WAL format version: "
TEXT_LIT w_s_wal_ver2,    " (expected 3007000)"
TEXT_LIT w_s_wal_ps1,     "Database error: WAL file is corrupt: WAL page size "
TEXT_LIT w_s_wal_ps2,     " does not match database page size "
TEXT_LIT w_s_unable1,     "Database error: unable to open database file: '"
TEXT_LIT w_s_squote,      "'"
TEXT_LIT w_s_ro_db,       "Database error: attempt to write a readonly database"
TEXT_LIT w_s_rec_tail,    "Sync conflict: WAL index recovery refuses a partial frame tail"
TEXT_LIT w_s_rec_f1,      "Sync conflict: WAL index recovery refuses frame "
TEXT_LIT w_s_rec_salt,    " with mismatched salts"
TEXT_LIT w_s_rec_csum,    " with invalid checksum"
TEXT_LIT w_s_sch_warn1,   "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT w_s_sch_warn2,   "' does not have the current supported schema"

TEXT_LIT w_tw_j1, "{\"level\":\"warning\",\"code\":\"torn_wal_quarantined\",\"message\":\"Moved a torn "
TEXT_LIT w_tw_j2, "-byte WAL sidecar (shorter than its 32-byte header, so it held no committed frames) out of the database family; the database file is intact\",\"retained_paths\":["
TEXT_LIT w_tw_j3, "]}\n"
TEXT_LIT w_tw_t1, "warning: Moved a torn "
TEXT_LIT w_tw_t2, "-byte WAL sidecar (shorter than its 32-byte header, so it held no committed frames) out of the database family; the database file is intact. Original bytes retained at: "
TEXT_LIT w_tw_comma, ","
TEXT_LIT w_tw_csp,   ", "
TEXT_LIT w_tw_nl,    "\n"

w_arg_dd:        .asciz "--"
w_arg_status:    .asciz "--status"
w_arg_flush:     .asciz "--flush-only"
w_arg_import:    .asciz "--import-only"
w_arg_merge:     .asciz "--merge"
w_arg_reconcile: .asciz "--reconcile"
w_arg_dry_run: .asciz "--dry-run"
w_arg_rec_add:   .asciz "--reconcile-additive"
w_arg_migrate:   .asciz "--migrate-source-repo-path"
w_arg_witness:   .asciz "--witness"

// Read-only commands that open storage (config::open_storage_with_cli / sync --status / --reconcile) in br v0.7.6.
// Commands NOT listed here (config list/get/path/schema, where, info, history list/diff, agents list, version, etc.)
// either never open the database or only take an opportunistic snapshot that ignores open errors.
// Terminated by 255.
.p2align 2
w_ro_storage_cmds:
    .byte CMD_BLOCKED, CMD_CHANGELOG, CMD_COMMENTS, CMD_COMMENTS_LIST
    .byte CMD_COUNT, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES
    .byte CMD_EPIC_STATUS, CMD_EPIC_CLOSE_ELIGIBLE, CMD_GATE_LIST, CMD_GRAPH
    .byte CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_LINT, CMD_LIST, CMD_ORPHANS
    .byte CMD_QUERY, CMD_QUERY_RUN, CMD_QUERY_LIST
    .byte CMD_READY, CMD_SCHEDULER, CMD_SEARCH, CMD_SHOW, CMD_STALE, CMD_STATS, CMD_STATUS
    .byte CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY
    .byte CMD_CAPACITY, CMD_CAPACITY_EXEMPTIONS
    .byte CMD_COORDINATION, CMD_COORDINATION_STATUS
    .byte CMD_SYNC
    .byte 255

// Pure read commands (matches store.rt !is_write_use(how); CMD_SYNC is handled separately via --status).
// Terminated by 255.
.p2align 2
w_read_cmds:
    .byte CMD_BLOCKED, CMD_CHANGELOG, CMD_COMMENTS, CMD_COMMENTS_LIST
    .byte CMD_COUNT, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES
    .byte CMD_EPIC_STATUS, CMD_GATE_LIST, CMD_GRAPH
    .byte CMD_HISTORY_LIST, CMD_HISTORY_DIFF, CMD_INFO
    .byte CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_LINT, CMD_LIST
    .byte CMD_QUERY, CMD_QUERY_RUN, CMD_QUERY_LIST
    .byte CMD_READY, CMD_SEARCH, CMD_SHOW, CMD_STALE, CMD_STATS, CMD_STATUS
    .byte CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY
    .byte CMD_CAPACITY, CMD_CAPACITY_EXEMPTIONS
    .byte CMD_CONFIG_LIST, CMD_CONFIG_GET
    .byte CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_SCHEDULER
    .byte 255

TEXT

// ============================================================================
// Leaf helpers
// ============================================================================

// w_memcpy(x0=dst, x1=src, x2=n). Clobbers x0-x5.
.p2align 2
w_memcpy:
    cbz x2, 4f
    subs x2, x2, #16
    b.lo 2f
1:  ldp x3, x4, [x1], #16
    stp x3, x4, [x0], #16
    subs x2, x2, #16
    b.hs 1b
2:  adds x2, x2, #16
    b.eq 4f
3:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  ret

// w_mem_eq(x0=a, x1=b, x2=n) -> x0 (1 if equal, 0 else). Clobbers x0-x5.
.p2align 2
w_mem_eq:
    cbz x2, 3f
1:  cmp x2, #8
    b.lo 2f
    ldr x3, [x0], #8
    ldr x4, [x1], #8
    cmp x3, x4
    b.ne 4f
    sub x2, x2, #8
    cbnz x2, 1b
    b 3f
2:  ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 4f
    subs x2, x2, #1
    b.ne 2b
3:  mov x0, #1
    ret
4:  mov x0, #0
    ret

// w_wal_checksum(x0=data, x1=len_mult8, w2=big, w3=s0, w4=s1) -> (w0=s0, w1=s1). Clobbers x0-x6.
.p2align 2
w_wal_checksum:
    cbz x1, 3f
    cbnz w2, 2f
1:  ldp w5, w6, [x0], #8
    add w3, w3, w5
    add w3, w3, w4
    add w4, w4, w6
    add w4, w4, w3
    subs x1, x1, #8
    b.ne 1b
    b 3f
2:  ldp w5, w6, [x0], #8
    rev w5, w5
    rev w6, w6
    add w3, w3, w5
    add w3, w3, w4
    add w4, w4, w6
    add w4, w4, w3
    subs x1, x1, #8
    b.ne 2b
3:  mov w0, w3
    mov w1, w4
    ret

// w_is_header_of(x0=shm_hdr, x1=wal_hdr, x2=wal_ps, w3=big) -> x0 (1 if shm header matches wal, else 0). Leaf.
.p2align 2
w_is_header_of:
    ldrh w4, [x0, #14]
    cmp w4, #1
    b.ne 1f
    mov w4, #65536
1:  cmp x4, x2
    b.ne 9f
    ldrb w4, [x0, #13]
    cmp w4, w3
    b.ne 9f
    ldr x4, [x0, #32]
    ldr x5, [x1, #16]
    cmp x4, x5
    b.ne 9f
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// w_is_wal_lost(x0=shm_p, x1=shm_n, x2=wal_p, x3=wal_n, x4=wal_ps, w5=big) -> x0 (1 if is_wal_lost, else 0). Leaf.
// store.rt::is_wal_lost: shm present (>=48) && wal.n > 32 && (shm[12] != 1 || !is_header_of(shm, wal))
.p2align 2
w_is_wal_lost:
    cbz x0, 8f
    cmp x1, #48
    b.lo 8f
    cmp x3, #W_WAL_HDR_SZ
    b.ls 8f
    ldrb w6, [x0, #12]
    cmp w6, #1
    b.ne 7f
    ldrh w6, [x0, #14]
    cmp w6, #1
    b.ne 1f
    mov w6, #65536
1:  cmp x6, x4
    b.ne 7f
    ldrb w6, [x0, #13]
    cmp w6, w5
    b.ne 7f
    ldr x6, [x0, #32]
    ldr x7, [x2, #16]
    cmp x6, x7
    b.ne 7f
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// w_is_stale_index(x0=shm_p, x1=shm_n, x2=wal_p, x3=wal_n, x4=wal_ps, w5=big) -> x0 (1 or 0).
// Exact port of store.rt::is_stale_index.
.p2align 2
w_is_stale_index:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // shm_p
    mov x20, x1                     // shm_n
    mov x21, x2                     // wal_p
    mov x22, x3                     // wal_n
    mov x23, x4                     // wal_ps
    mov w24, w5                     // big
    cmp x20, #96
    b.lo 8f
    // one == second (48 bytes)
    mov x0, x19
    add x1, x19, #48
    mov x2, #48
    bl w_mem_eq
    cbz x0, 8f
    ldrb w9, [x19, #12]             // isInit
    cmp w9, #1
    b.hi 8f
    cbz w9, 7f                      // init == 0 -> stale!
    // Check if wal.len() == 32 && names_none (bytes 14..24 and 32..40 all 0)
    cmp x22, #W_WAL_HDR_SZ
    b.ne 1f
    ldrh w9, [x19, #14]
    ldr x10, [x19, #16]
    ldr x11, [x19, #32]
    orr x9, x9, x10
    orr x9, x9, x11
    cbz x9, 8f                      // wal.len()==32 && names_none -> NOT stale!
1:  // wal_frames = (wal_n - 32) / (24 + wal_ps)
    sub x9, x22, #W_WAL_HDR_SZ
    add x10, x23, #24
    udiv x11, x9, x10               // wal_frames
    // in_index != wal_ps || big_byte != big || salts != wal_salts || last > wal_frames
    ldrh w9, [x19, #14]
    cmp w9, #1
    b.ne 2f
    mov w9, #65536
2:  cmp x9, x23
    b.ne 7f
    ldrb w9, [x19, #13]
    cmp w9, w24
    b.ne 7f
    ldr x9, [x19, #32]
    ldr x10, [x21, #16]
    cmp x9, x10
    b.ne 7f
    ldr w9, [x19, #16]              // last (u32 LE)
    cmp x9, x11
    b.hi 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Caller mode classification: wal_call_mode() -> x0 = WM_* bitmask
// ============================================================================
// w_is_sync_status() -> 1 for `sync --status` and `sync --reconcile --dry-run`, which only look
.p2align 2
w_is_sync_status:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ARGC]
    ldr x20, [x9, #CTX_ARGV]
    mov x21, #1                     // i = 1
    mov x22, #0                     // has_status
1:  cmp x21, x19
    b.hs 7f
    ldr x23, [x20, x21, lsl #3]
    add x21, x21, #1
    cbz x23, 7f
    mov x0, x23
    ADDR x1, w_arg_dd
    bl SYM(c_equal)
    cbnz x0, 7f
    mov x0, x23
    ADDR x1, w_arg_status
    bl SYM(c_equal)
    cbz x0, 2f
    orr x22, x22, #1
    b 1b
2:  mov x0, x23
    ADDR x1, w_arg_flush
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x23
    ADDR x1, w_arg_import
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x23
    ADDR x1, w_arg_merge
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x23
    ADDR x1, w_arg_reconcile
    bl SYM(c_equal)
    orr x22, x22, x0, lsl #1
    cbnz x0, 1b
    mov x0, x23
    ADDR x1, w_arg_dry_run
    bl SYM(c_equal)
    orr x22, x22, x0, lsl #2
    cbnz x0, 1b
    mov x0, x23
    ADDR x1, w_arg_rec_add
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x23
    ADDR x1, w_arg_migrate
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x23
    ADDR x1, w_arg_witness
    bl SYM(c_equal)
    cbnz x0, 8f
    b 1b
7:  and x9, x22, #6                 // --reconcile alone writes
    cmp x9, #6
    cset x10, eq
    cmp x9, #2
    b.eq 8f
    and x0, x22, #1
    orr x0, x0, x10
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

.p2align 2
w_is_sync_import:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ARGC]
    ldr x20, [x9, #CTX_ARGV]
    mov x21, #1
1:  cmp x21, x19
    b.hs 8f
    ldr x22, [x20, x21, lsl #3]
    add x21, x21, #1
    cbz x22, 8f
    mov x0, x22
    ADDR x1, w_arg_dd
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x22
    ADDR x1, w_arg_import
    bl SYM(c_equal)
    cbnz x0, 7f
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.p2align 2
w_call_mode:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, #0                     // mode bits
    // Detect if locks may already be held in this process (second open or sync --import-only)
    ADDR x9, SYM(g_wal_opened_ok)
    ldr x10, [x9]
    ADDR x9, SYM(g_wal_ro_lenient)
    ldr x11, [x9]
    orr x10, x10, x11
    cbz x10, 0f
    orr x19, x19, #WM_ALREADY_LOCKED

0:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 1f                  // F_NO_DB
    mov x10, #(WM_NO_DB | WM_READ_ONLY | WM_CAN_PRIVATE)
    orr x19, x19, x10
    b 9f

1:  // Check is_fixed = --no-auto-import (CLI, NOT --allow-stale! lib.rt:778-782) && setup_no_auto_flush()
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 2f
    bl SYM(setup_no_auto_flush)
    cbz x0, 2f
    orr x19, x19, #WM_IS_FIXED

2:  bl SYM(line_cmd_id)
    tbnz x0, #63, 9f
    mov x20, x0
    cmp x20, #CMD_SYNC
    b.ne 3f
    bl w_is_sync_status
    cbz x0, 25f
    mov x10, #(WM_IS_STATUS | WM_READ_ONLY | WM_CAN_PRIVATE)
    orr x19, x19, x10
    b 9f
25: // Check if sync --import-only (holds HOLD_ALL_WRITE before calling db_open!)
    bl w_is_sync_import
    cbz x0, 9f
    orr x19, x19, #WM_ALREADY_LOCKED
    b 9f

3:  // Check if cmd_id is in w_read_cmds
    ADDR x9, w_read_cmds
4:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 9f
    cmp x20, x10
    b.ne 4b
    // Pure read command: read-only on first open; if a previous open already succeeded
    // (or relied on leniency) and import_jsonl_to_db is now re-opening to write, treat as writable!
    // Keep non-rows_open read commands (audit/config/info/history/capacity) read-only.
    ADDR x9, SYM(g_wal_ro_lenient)
    ldr x10, [x9]
    cbnz x10, 9f
    ADDR x9, SYM(g_wal_opened_ok)
    ldr x10, [x9]
    cbz x10, 5f
    cmp x20, #CMD_AUDIT_LOG
    b.eq 5f
    cmp x20, #CMD_AUDIT_SUMMARY
    b.eq 5f
    cmp x20, #CMD_CONFIG_LIST
    b.eq 5f
    cmp x20, #CMD_CONFIG_GET
    b.eq 5f
    cmp x20, #CMD_INFO
    b.eq 5f
    cmp x20, #CMD_HISTORY_LIST
    b.eq 5f
    cmp x20, #CMD_HISTORY_DIFF
    b.eq 5f
    cmp x20, #CMD_CAPACITY
    b.eq 5f
    cmp x20, #CMD_CAPACITY_EXEMPTIONS
    b.eq 5f
    b 9f
5:  orr x19, x19, #WM_READ_ONLY
    tbz x19, #2, 9f                 // WM_IS_FIXED?
    orr x19, x19, #WM_CAN_PRIVATE

9:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Sidecar file opening helper
// w_open_reg(x0=path, w1=oflags, x2=uint32_t *out_mode, x3=int64_t *out_size, x4=uint32_t *out_gid_or_0)
// Opens path with oflags; fstats it; checks S_IFREG and nlink == 1.
// Returns fd >= 0, -AT_ENOENT (-2), or NOT_MINE (-1).
// ============================================================================
.p2align 2
w_open_reg:
    mov x5, #0
w_open_named:                       // x5 = 1: the file may have other names
    stp x29, x30, [sp, #-(64 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x5, [sp, #48]
    mov x19, x2                     // out_mode
    mov x20, x3                     // out_size
    mov x21, x4                     // out_gid
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    mov x22, x0                     // fd
    add x1, sp, #64
    bl SYM(sys_fstat)
    tbnz x0, #63, 8f
    add x9, sp, #64
    W_LOAD_MODE w10, x9
    and w11, w10, #W_S_IFMT
    cmp w11, #W_S_IFREG
    b.ne 8f
    W_LOAD_LINKS w11, x9
    ldr x12, [sp, #56]
    cbnz x12, 11f
    cmp w11, #1
    b.ne 8f
11: ldr x12, [x9, #STAT_SIZE_OFF]
    ldr w13, [x9, #STAT_GID_OFF]
    cbz x19, 1f
    str w10, [x19]
1:  cbz x20, 2f
    str x12, [x20]
2:  cbz x21, 3f
    str w13, [x21]
3:  mov x0, x22
    b 9f
7:  cmn x0, #AT_ENOENT
    b.eq 9f
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, x22
    bl SYM(sys_close)
    mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + STAT_STRUCT)
    ret

// w_check_not_loose(x0=pbuf, x1=plen, w2=side_mode, w3=side_gid, w4=main_mode) -> 0 ok, NOT_MINE if loose
.p2align 2
w_check_not_loose:
    and w9, w2, #077
    cbz w9, 8f                      // fast path: no group/other bits at all
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov w19, w9                     // side_mode & 077
    mov w20, w3                     // side_gid
    mov w21, w4                     // main_mode
    strb wzr, [x0, x1]              // NUL-terminate main path in pbuf
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 7f
    ldr w9, [sp, #(48 + STAT_GID_OFF)]
    cmp w20, w9
    b.ne 1f
    and w10, w21, #077              // same gid: (group<<3) | other
    b 2f
1:  and w10, w21, #7                // diff gid: (group & other) * 9
    ubfx w11, w21, #3, #3
    and w10, w10, w11
    add w10, w10, w10, lsl #3
2:  bic w19, w19, w10
    cbnz w19, 6f
    mov x0, #0
    b 9f
6:  mov x0, #1                      // loose sidecar (group/other looser than main DB)
    b 9f
7:  mov x0, #NOT_MINE               // stat error
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
8:  mov x0, #0
    ret

// ============================================================================
// Private WAL snapshot recovery (store.rt::private_wal_frames)
// w_private_frames(x0=DB*, x1=wal_p, x2=wal_n, x3=ps, w4=big, x5=packed_hdr_sum) -> 0 or NOT_MINE
// ============================================================================
.p2align 2
w_private_frames:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = salts (8 bytes), [sp, #104] = count_frames
    mov x19, x0                     // db
    mov x20, x1                     // wal_p
    mov x21, x2                     // wal_n
    mov x22, x3                     // ps
    mov w23, w4                     // big
    mov x24, x5                     // packed (s0 lo32, s1 hi32)

    sub x9, x21, #W_WAL_HDR_SZ      // rem = wal_n - 32
    cbz x9, 70f                     // header-only WAL -> 0 frames, ok!
    add x10, x22, #24               // frame_bytes = 24 + ps
    udiv x25, x9, x10               // count_frames
    msub x11, x25, x10, x9          // rem % frame_bytes
    cbnz x11, 90f                   // trailing partial frame -> NOT_MINE
    str x25, [sp, #104]

    // Allocate temporary array of (pgno u64, data_ptr u64) pairs: count_frames * 16
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x26, x0                     // pairs base

    ldr x9, [x20, #16]
    str x9, [sp, #96]               // wal header salts
    add x27, x20, #W_WAL_HDR_SZ     // cur frame ptr
    ldr x28, [x19, #DB_MAIN_PAGES]  // highest = main_pages
    mov x20, #0                     // idx = 0 (wal_p no longer needed)
    mov w21, #0                     // last after = 0 (wal_n no longer needed)

10: cmp x20, x25
    b.hs 30f
    ldr w9, [x27, #0]
    rev w9, w9                      // pgno
    cbz w9, 90f
    ldr w21, [x27, #4]
    rev w21, w21                    // after
    ldr x10, [x27, #8]
    ldr x11, [sp, #96]
    cmp x10, x11
    b.ne 90f
    // Update checksum with frame[0..8] then frame[24..24+ps]
    stp x9, xzr, [sp, #-16]!
    mov x0, x27
    mov x1, #8
    mov w2, w23
    ubfx x3, x24, #0, #32
    ubfx x4, x24, #32, #32
    bl w_wal_checksum
    mov w3, w0
    mov w4, w1
    add x0, x27, #24
    mov x1, x22
    mov w2, w23
    bl w_wal_checksum
    ldr w2, [x27, #16]
    rev w2, w2
    ldr w3, [x27, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 89f
    bfi x24, x0, #0, #32
    bfi x24, x1, #32, #32
    ldp x9, xzr, [sp], #16          // restore pgno
    cmp x9, x28
    csel x28, x9, x28, hi           // highest = max(highest, pgno)
    add x10, x27, #24
    add x11, x26, x20, lsl #4
    stp x9, x10, [x11]
    add x27, x27, #24
    add x27, x27, x22
    add x20, x20, #1
    b 10b

30: // End of frames: final after must be non-zero and <= highest
    cbz w21, 90f
    uxtw x21, w21
    cmp x21, x28
    b.hi 90f
    lsr x9, x21, #27
    cbnz x9, 90f
    str x21, [x19, #DB_PAGE_COUNT]
    add x0, x21, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x19, #DB_WAL_TABLE]
    // Populate wal_table[pgno] = data_ptr in frame order
    mov x9, #0
31: cmp x9, x25
    b.hs 32f
    add x10, x26, x9, lsl #4
    ldp x11, x12, [x10]
    cmp x11, x21
    b.hi 311f
    str x12, [x0, x11, lsl #3]
311:
    add x9, x9, #1
    b 31b
32: ldr w9, [x19, #DB_FLAGS]
    mov w10, #(DBF_HAS_WAL | DBF_PRIVATE_WAL)
    orr w9, w9, w10
    str w9, [x19, #DB_FLAGS]
    b 75f

70: ldr w9, [x19, #DB_FLAGS]
    orr w9, w9, #DBF_PRIVATE_WAL
    str w9, [x19, #DB_FLAGS]
75: ADDR x9, SYM(g_wal_ro_lenient)
    mov x10, #1
    str x10, [x9]
    mov x0, #0
    b 99f

89: add sp, sp, #16
90: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// Step 2: Torn WAL (1..31 bytes) quarantine + torn_wal_quarantined warning
// Matches beads_rust v0.7.6 src/main.rs::quarantine_torn_wal_for_startup &
// beads_rattle shell/src/doctordb.rt::quarantine_torn_wal (line 5098).
// ============================================================================

// w_fsync_dir(x0 = const char *dir_path): best-effort directory fsync
.p2align 2
w_fsync_dir:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  mov x0, x19
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #W_E_INTR
    b.eq 1b
    tbnz x0, #63, 3f
    mov x19, x0
2:  mov x0, x19
    bl SYM(sys_fsync)
    cmn x0, #W_E_INTR
    b.eq 2b
    mov x0, x19
    bl SYM(sys_close)
3:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// w_build_trunc_path(x0 = rec_p, x1 = rec_n, x2 = base_p, x3 = base_n, x4 = suf_p [4 bytes "-wal"/"-shm"],
//                    x5 = stamp25_p, x6 = STR *out) -> writes NUL-terminated path into arena & *out.
.p2align 2
w_build_trunc_path:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // rec_p
    mov x20, x1                     // rec_n
    mov x21, x2                     // base_p
    mov x22, x3                     // base_n
    mov x23, x4                     // suf_p (4 bytes)
    mov x24, x5                     // stamp25_p
    mov x25, x6                     // STR *out
    // total_len = rec_n + 1 ('/') + base_n + 4 (suf) + 1 ('.') + 25 (stamp) + 14 (".truncated-wal")
    add x26, x20, x22
    add x26, x26, #45
    add x0, x26, #1                 // + NUL
    bl SYM(arena_alloc)
    stp x0, x26, [x25]
    mov x25, x0                     // cursor (reusing x25; out already written)
    // copy rec_p
    mov x1, x19
    mov x2, x20
    bl w_memcpy
    add x25, x25, x20
    mov w9, #SEP
    strb w9, [x25], #1
    // copy base_p
    mov x0, x25
    mov x1, x21
    mov x2, x22
    bl w_memcpy
    add x25, x25, x22
    // copy 4-byte suffix ("-wal" or "-shm")
    mov x0, x25
    mov x1, x23
    mov x2, #4
    bl w_memcpy
    add x25, x25, #4
    mov w9, #'.'
    strb w9, [x25], #1
    // copy 25-byte stamp
    mov x0, x25
    mov x1, x24
    mov x2, #25
    bl w_memcpy
    add x25, x25, #25
    // copy ".truncated-wal\0" (15 bytes)
    mov x0, x25
    ADDR x1, w_suf_trunc
    mov x2, #w_suf_trunc_len
    bl w_memcpy
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Step 3: Exact WAL / SHM / preflight refusal helpers (calling refuse.S & errors.S)
// ============================================================================

// w_concurrent_busy() -> 1 if wal_load is unlocked and either the database moved since store_look
// or another writer currently holds <parent>/.write.lock (without creating any file or setting rt_changed).
// Returning 1 suppresses fault emission so held.S::command_again waits for HOLD_TWO and retries cleanly.
.p2align 2
w_concurrent_busy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x9, SYM(g_wal_cur)
    ldp x19, x20, [x9, #0]          // pbuf, plen
    ldr x10, [x9, #16]              // call_mode
    cbz x19, 8f
    tbnz x10, #5, 8f                // WM_ALREADY_LOCKED -> this process holds locks
    bl SYM(read_has_write_lock)
    cbnz x0, 8f                     // held.S already holds HOLD_WRITE across retry
    bl SYM(store_unchanged)
    cbnz x0, 7f                     // DB/-wal/-shm moved since store_look -> concurrent commit!
    // Check non-blocking LOCK_SH on <parent>/.write.lock (O_RDONLY: never creates file, never sets rt_changed)
    mov x21, x20
1:  cbz x21, 2f
    sub x21, x21, #1
    ldrb w9, [x19, x21]
    CMP_SEP w9
    b.ne 1b
    // parent = (x21 == 0) ? "/" (1) : pbuf[0..x21]
    cbnz x21, 3f
    mov x0, #16
    bl SYM(arena_alloc)
    mov w9, #SEP
    strb w9, [x0]
    mov x21, #1
    b 4f
2:  mov x0, #16
    bl SYM(arena_alloc)
    mov w9, #'.'
    strb w9, [x0]
    mov x21, #1
    b 4f
3:  add x0, x21, #16
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x21
    mov x19, x0
    bl w_memcpy
    mov x0, x19
4:  mov x19, x0                     // path buf
    add x0, x19, x21
    ADDR x1, w_suf_wlock
    mov x2, #w_suf_wlock_len
    bl w_memcpy
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0                     // fd
    mov x1, #(LOCK_SH | LOCK_NB)
    bl SYM(sys_flock)
    cmp x0, #0
    cset x20, ne                    // 1 if writer holds .write.lock
    mov x0, x19
    bl SYM(sys_close)
    mov x0, x20
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_can_fault() -> disposition (1=REFUSE, 2=READONLY), or 0 if RUST_LOG is non-empty, concurrent writer is active,
// command is doctor/sync --merge, or command is a read-only command that does not fail on DB open in br v0.7.6.
.p2align 2
w_can_fault:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x0, w_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  bl w_concurrent_busy
    cbnz x0, 8f
    ADDR x9, SYM(g_wal_cur)
    ldp x0, x1, [x9]
    bl wal_open
    cbnz x0, 8f                     // db.S looks again
    bl SYM(open_refused_disposition)
    cmp x0, #RF_DISP_READONLY
    b.ne 9f
    mov x19, x0
    bl SYM(line_cmd_id)
    tbnz x0, #63, 8f
    ADDR x9, w_ro_storage_cmds
2:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 8f
    cmp x0, x10
    b.ne 2b
    mov x0, x19
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// w_make_tmp_setup(x0 = pbuf, x1 = plen, x2 = STR *out_canon_db_or_0) -> x0 = SETUP * (or 0 on error)
// Copies pbuf[0..plen] cleanly into arena (does not require pbuf[plen] == 0).
.p2align 2
w_make_tmp_setup:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR canon_parent
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // out_canon_db (may be 0)

    // Split pbuf[0..plen] into parent_cstr (x22, x23) and base (x24, x25)
    mov x9, x20
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.ne 1b
    cbnz x9, 15f
    ADDR x22, w_str_slash
    mov x23, #1
    b 16f
15: mov x23, x9
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x19
    mov x2, x23
    bl w_memcpy
    strb wzr, [x22, x23]
16: add x10, x23, #1
    sub x25, x20, x10
    cbz x25, 9f
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x24, x0
    add x1, x19, x23
    add x1, x1, #1
    mov x2, x25
    bl w_memcpy
    strb wzr, [x24, x25]
    b 3f
2:  ADDR x22, w_str_dot
    mov x23, #1
    mov x25, x20
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x19
    mov x2, x25
    bl w_memcpy
    strb wzr, [x24, x25]

3:  // Copy clean NUL-terminated db path into arena (x26)
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x19
    mov x2, x20
    bl w_memcpy
    strb wzr, [x26, x20]

    // Optionally build canonical db path (canon_parent + "/" + base) into *out_canon_db
    cbz x21, 5f
    mov x0, x22
    add x1, sp, #80
    bl SYM(file_canon_dir)
    tbz x0, #63, 4f
    // Fallback to raw db_path if canonicalize failed
    stp x26, x20, [x21]
    b 5f
4:  ldp x9, x10, [sp, #80]          // canon_parent.p, canon_parent.n
    cmp x10, #1
    b.ne 41f
    ldrb w11, [x9]
    CMP_SEP w11
    b.ne 41f
    // parent is "/" -> "/" + base
    add x0, x25, #2
    bl SYM(arena_alloc)
    add x12, x25, #1
    stp x0, x12, [x21]
    mov w9, #SEP
    strb w9, [x0], #1
    mov x1, x24
    mov x2, x25
    bl w_memcpy
    b 5f
41: add x0, x10, x25
    add x0, x0, #2                  // canon_parent.n + 1 + base.n + NUL
    bl SYM(arena_alloc)
    ldr x10, [sp, #88]
    add x12, x10, x25
    add x12, x12, #1
    stp x0, x12, [x21]
    mov x19, x0                     // dst cursor (pbuf no longer needed)
    ldp x1, x2, [sp, #80]
    bl w_memcpy
    ldr x10, [sp, #88]
    add x19, x19, x10
    mov w9, #SEP
    strb w9, [x19], #1
    mov x0, x19
    mov x1, x24
    mov x2, x25
    bl w_memcpy

5:  mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    stp x22, x23, [x0, #SU_DIR]
    stp x26, x20, [x0, #SU_DB]
    mov w9, #1
    str w9, [x0, #SU_HAS_DB]
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_touch_hold_two(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = out_len_before) -> 0 ok, NOT_MINE on lock failure (with fault_keep if hold_take emitted an error)
.p2align 2
w_touch_hold_two:
    sub sp, sp, #(64 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    mov x22, x3                     // out_len_before
    tbnz x21, #5, 8f                // WM_ALREADY_LOCKED -> already held!
    ADDR x9, SYM(g_mend_alone)
    ldr x9, [x9]
    cbnz x9, 8f                     // mend_settle already holds HOLD_TWO!
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, 9f
    mov x1, #HOLD_TWO
    str x0, [sp, #48]               // SETUP *
    add x2, sp, #64
    bl SYM(hold_take)
    cbnz x0, 1f
    add x0, sp, #64
    bl SYM(hold_drop)
    ldr x0, [sp, #48]
    add x1, sp, #64                 // STR
    bl SYM(file_check_db_lock_err)
    cbz x0, 8f
    ldp x0, x1, [sp, #64]
    bl SYM(error_config)
    b 1f
8:  mov x0, #0
    b 10f
1:  cmn x0, #1
    b.eq 9f
    mov x1, x22
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + H_SIZE)
    ret

// w_emit_direct_conflict(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = msg_p, x4 = msg_n) -> NOT_MINE
// w_emit_direct: the same with x5 = 1 for an error of the database
.p2align 2
w_emit_direct_conflict:
    mov x5, #0
w_emit_direct:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x5, [sp, #64]
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    mov x22, x3                     // msg_p
    mov x23, x4                     // msg_n
    bl w_can_fault
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x24
    bl w_touch_hold_two
    cbnz x0, 9f
    mov x0, x22
    mov x1, x23
    ldr x9, [sp, #64]
    cbnz x9, 1f
    bl SYM(error_sync_conflict)
    b 2f
1:  bl SYM(error_database)
2:  cmn x0, #1
    b.eq 9f
    mov x1, x24
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_emit_direct_busy(x0 = pbuf, x1 = plen, x2 = call_mode) -> NOT_MINE
.p2align 2
w_emit_direct_busy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    bl w_can_fault
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl w_touch_hold_two
    cbnz x0, 9f
    bl SYM(error_database_busy_recovery)
    cmn x0, #1
    b.eq 9f
    mov x1, x22
    bl SYM(fault_keep)
9:  mov x0, #NOT_MINE
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_emit_schema_warn(x0 = pbuf, x1 = plen): on read-only commands, appends sync_merge_pending_unknown warning
// with "Sync conflict: Pending sync-merge state is unknown because database '<CANON>' does not have the current supported schema".
.p2align 2
w_emit_schema_warn:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR canon_db, [sp, #64..79] = STR warn_msg
    mov x19, x0
    mov x20, x1
    bl w_can_fault
    cmp x0, #RF_DISP_READONLY
    b.ne 9f
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl w_make_tmp_setup
    cbz x0, 9f
    bl SYM(setup_db_spelled)
    cbz x0, 1f
    stp x19, x20, [sp, #48]
1:  ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_sch_warn1
    mov x1, #w_s_sch_warn1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, w_s_sch_warn2
    mov x1, #w_s_sch_warn2_len
    bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #64
    bl SYM(out_taken)
    mov x0, #0
    mov x1, #(REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY)
    add x2, sp, #64
    bl SYM(open_refused)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_emit_refused(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = how, x4 = const STR *inner_or_0) -> NOT_MINE
.p2align 2
w_emit_refused:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    mov x22, x3                     // how
    mov x23, x4                     // inner
    bl w_can_fault
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, 9f
    mov x1, x22
    orr x1, x1, #REFUSE_FAULT
    tbz x21, #5, 1f                 // WM_ALREADY_LOCKED?
    mov x9, #(REFUSE_LOCKED | REFUSE_NO_LOCK)
    orr x1, x1, x9
1:  mov x2, x23
    bl SYM(open_refused)
9:  mov x0, #NOT_MINE
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

RODATA
w_suf_marker: .asciz ".fsqlite-migration-state"
TEXT
// int64_t wal_marked(const char *db, size_t n) -> 1 if the engine has marked this database as looked through. Without the mark it does that now, on br's
// private copy, and what it finds and says there isn't ported
FN(wal_marked)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x1, #32
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl w_memcpy
    add x0, x21, x20
    ADDR x1, w_suf_marker
    mov x2, #25
    bl w_memcpy
    mov x0, x21
    add x1, sp, #48
    bl SYM(sys_stat)
    mov x9, x0
    mov x0, #0
    cbnz x9, 9f
    add x9, sp, #48
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    cset x0, eq
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(wal_marked)

// w_emit_busy_for_db(x0 = DB *db, x1 = pbuf, x2 = plen, x3 = call_mode) -> NOT_MINE
// Schema 19: open_refused(REFUSE_BUSY | REFUSE_FAULT).
// Older schema: on read-only commands, emit schema warning + direct busy recovery; on mutating commands leave NOT_MINE.
.p2align 2
w_emit_busy_for_db:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // pbuf
    mov x21, x2                     // plen
    mov x22, x3                     // call_mode
    ldr x9, [x19, #DB_MAIN]
    cbz x9, 9f
    ldr x10, [x19, #(DB_MAIN + 8)]
    cmp x10, #100
    b.lo 9f
    ldr w11, [x9, #60]
    rev w11, w11
    cmp w11, #19
    b.ne 1f
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, #REFUSE_BUSY
    mov x4, #0
    bl w_emit_refused
    b 9f
1:  // Aged / non-19 schema: only handle read-only disposition (e.g. sync_status_db_aged_unindexed*)
    bl w_can_fault
    cmp x0, #RF_DISP_READONLY
    b.ne 9f
    mov x0, x20
    mov x1, x21
    bl SYM(wal_marked)
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    bl w_emit_schema_warn
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl w_emit_direct_busy
9:  mov x0, #NOT_MINE
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_format_preflight(w0 = kind [WPF_*], w1 = val, x2 = STR *out): formats "Refusing schema preflight because ..." into arena.
.p2align 2
w_format_preflight:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] = 8-byte hex buf
    mov w19, w0                     // kind
    mov w20, w1                     // val
    mov x21, x2                     // out STR *
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]

    cmp w19, #WPF_MAGIC
    b.eq 1f
    cmp w19, #WPF_VERSION
    b.eq 2f
    cmp w19, #WPF_PAGESIZE
    b.eq 3f
    ADDR x0, w_s_pf_csum
    mov x1, #w_s_pf_csum_len
    bl SYM(out_bytes)
    b 8f

1:  ADDR x0, w_s_pf_magic1
    mov x1, #w_s_pf_magic1_len
    bl SYM(out_bytes)
    // Format w20 as 8 lowercase hex digits at [sp, #48..55]
    ADDR x9, w_hex_digits
    add x10, sp, #48
    mov w11, #28
11: lsr w12, w20, w11
    and w12, w12, #15
    ldrb w13, [x9, x12]
    strb w13, [x10], #1
    subs w11, w11, #4
    b.ge 11b
    add x0, sp, #48
    mov x1, #8
    bl SYM(out_bytes)
    ADDR x0, w_s_pf_magic2
    mov x1, #w_s_pf_magic2_len
    bl SYM(out_bytes)
    b 8f

2:  ADDR x0, w_s_pf_ver1
    mov x1, #w_s_pf_ver1_len
    bl SYM(out_bytes)
    uxtw x0, w20
    bl SYM(out_u64)
    ADDR x0, w_s_pf_ver2
    mov x1, #w_s_pf_ver2_len
    bl SYM(out_bytes)
    b 8f

3:  ADDR x0, w_s_pf_ps1
    mov x1, #w_s_pf_ps1_len
    bl SYM(out_bytes)
    uxtw x0, w20
    bl SYM(out_u64)
    ADDR x0, w_s_pf_ps2
    mov x1, #w_s_pf_ps2_len
    bl SYM(out_bytes)

8:  mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_emit_wal_ver_err(x0 = pbuf, x1 = plen, x2 = call_mode, w3 = ver) -> NOT_MINE
.p2align 2
w_emit_wal_ver_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR inner
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w22, w3
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_wal_ver1
    mov x1, #w_s_wal_ver1_len
    bl SYM(out_bytes)
    uxtw x0, w22
    bl SYM(out_u64)
    ADDR x0, w_s_wal_ver2
    mov x1, #w_s_wal_ver2_len
    bl SYM(out_bytes)
    mov x0, x23
    add x1, sp, #64
    bl SYM(out_taken)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #REFUSE_KIND_DB
    add x4, sp, #64
    bl w_emit_refused
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_emit_wal_ps_err(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = wal_ps, x4 = db_ps) -> NOT_MINE
.p2align 2
w_emit_wal_ps_err:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR inner
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_wal_ps1
    mov x1, #w_s_wal_ps1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, w_s_wal_ps2
    mov x1, #w_s_wal_ps2_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    mov x0, x24
    add x1, sp, #64
    bl SYM(out_taken)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #REFUSE_KIND_DB
    add x4, sp, #64
    bl w_emit_refused
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_emit_unable_open(x0 = pbuf, x1 = plen, x2 = call_mode) -> NOT_MINE
.p2align 2
w_emit_unable_open:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR canon_db, [sp, #64..79] = STR inner
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl w_can_fault
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl w_make_tmp_setup
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_unable1
    mov x1, #w_s_unable1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, w_s_squote
    mov x1, #w_s_squote_len
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #REFUSE_KIND_DB
    add x4, sp, #64
    bl w_emit_refused
9:  mov x0, #NOT_MINE
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_wal_has_committed_frames(x0 = wal_p, x1 = wal_n, x2 = wal_ps, w3 = big, x4 = packed_hdr_sum) -> 1 or 0
// Exact port of conflict.rt::wal_has_committed_frames.
.p2align 2
w_wal_has_committed_frames:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // wal_p
    mov x20, x1                     // wal_n
    mov x21, x2                     // wal_ps
    mov w22, w3                     // big
    mov x23, x4                     // packed running (s0, s1)
    add x24, x21, #24               // frame_len
    ldr x25, [x19, #16]             // hdr_salts
    mov x26, #W_WAL_HDR_SZ          // offset
1:  add x9, x26, x24
    cmp x9, x20
    b.hi 8f
    add x10, x19, x26               // frame ptr
    ldr x11, [x10, #8]
    cmp x11, x25
    b.ne 8f
    mov x0, x10
    mov x1, #8
    mov w2, w22
    ubfx x3, x23, #0, #32
    ubfx x4, x23, #32, #32
    bl w_wal_checksum
    mov w3, w0
    mov w4, w1
    add x10, x19, x26
    add x0, x10, #24
    mov x1, x21
    mov w2, w22
    bl w_wal_checksum
    add x10, x19, x26
    ldr w2, [x10, #16]
    rev w2, w2
    ldr w3, [x10, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 8f
    bfi x23, x0, #0, #32
    bfi x23, x1, #32, #32
    ldr w9, [x10, #4]               // commit_pages (BE; != 0 iff nonzero)
    cbnz w9, 7f
    add x26, x26, x24
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// w_head_sums(x0 = wal) -> x0 = both sums of its head, x1 = its page size, w2 = 1 where its numbers are big-endian
.p2align 2
w_head_sums:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldrb w20, [x19, #3]
    and w20, w20, #1
    mov x1, #24
    mov w2, w20
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    mov x9, #0
    bfi x9, x0, #0, #32
    bfi x9, x1, #32, #32
    mov x0, x9
    ldr w1, [x19, #8]
    rev w1, w1
    mov w2, w20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

FN(wal_head_good)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldp x19, x9, [x0, #DB_WAL]
    cbz x19, 8f
    cmp x9, #W_WAL_HDR_SZ
    b.lo 8f
    ldr w9, [x19]
    rev w9, w9
    mov w10, #0x0682
    movk w10, #0x377f, lsl #16
    and w9, w9, #0xfffffffe
    cmp w9, w10
    b.ne 8f
    ldr w9, [x19, #4]
    rev w9, w9
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16        // 3007000
    cmp w9, w10
    b.ne 8f
    mov x0, x19
    bl w_head_sums
    ldr w9, [x19, #24]
    rev w9, w9
    ldr w10, [x19, #28]
    rev w10, w10
    ubfx x11, x0, #0, #32
    ubfx x12, x0, #32, #32
    cmp w9, w11
    ccmp w10, w12, #0, eq
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(wal_head_good)

FN(wal_index_cut)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #(DB_SHM + 8)]
    cmp x9, #96
    b.lo 8f
    mov x10, #W_SHM_MIN_SZ
    cmp x9, x10
    b.hs 8f
    ldr x0, [x19, #DB_WAL]
    bl w_head_sums
    mov x4, x1
    mov w5, w2
    ldp x0, x1, [x19, #DB_SHM]
    ldp x2, x3, [x19, #DB_WAL]
    bl w_is_stale_index
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(wal_index_cut)

FN(wal_frames_refused)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #DB_WAL]
    bl w_head_sums
    mov x4, x0
    mov w3, w2
    mov x2, x1
    mov x5, x20
    ldp x0, x1, [x19, #DB_WAL]
    bl w_validate_wal_frames_for_recovery
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(wal_frames_refused)

// w_validate_wal_frames_for_recovery(x0 = wal_p, x1 = wal_n, x2 = wal_ps, w3 = big, x4 = packed_hdr_sum, x5 = STR *out)
// Exact port of conflict/sqlite.rt::validate_wal_frames_for_recovery. Returns 1 if error written to *out, else 0.
.p2align 2
w_validate_wal_frames_for_recovery:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // wal_p
    mov x20, x1                     // wal_n
    mov x21, x2                     // wal_ps
    mov w22, w3                     // big
    mov x23, x4                     // packed sum
    mov x24, x5                     // out STR *

    cmp x20, #W_WAL_HDR_SZ
    b.ls 8f
    sub x9, x20, #W_WAL_HDR_SZ
    add x25, x21, #24               // frame_len
    udiv x26, x9, x25               // count
    msub x10, x26, x25, x9          // rem % frame_len
    cbz x10, 1f
    ADDR x9, w_s_rec_tail
    mov x10, #w_s_rec_tail_len
    stp x9, x10, [x24]
    mov x0, #1
    b 9f

1:  ldr x27, [x19, #16]             // hdr_salts
    mov x28, #0                     // idx = 0
2:  cmp x28, x26
    b.hs 8f
    madd x10, x28, x25, x19
    add x10, x10, #W_WAL_HDR_SZ     // frame ptr
    ldr x11, [x10, #8]
    cmp x11, x27
    b.ne 3f
    mov x0, x10
    mov x1, #8
    mov w2, w22
    ubfx x3, x23, #0, #32
    ubfx x4, x23, #32, #32
    bl w_wal_checksum
    mov w3, w0
    mov w4, w1
    madd x10, x28, x25, x19
    add x10, x10, #W_WAL_HDR_SZ
    add x0, x10, #24
    mov x1, x21
    mov w2, w22
    bl w_wal_checksum
    madd x10, x28, x25, x19
    add x10, x10, #W_WAL_HDR_SZ
    ldr w2, [x10, #16]
    rev w2, w2
    ldr w3, [x10, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 4f
    bfi x23, x0, #0, #32
    bfi x23, x1, #32, #32
    add x28, x28, #1
    b 2b

3:  // Mismatched salts at frame x28
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_rec_f1
    mov x1, #w_s_rec_f1_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, w_s_rec_salt
    mov x1, #w_s_rec_salt_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x24
    bl SYM(out_taken)
    mov x0, #1
    b 9f

4:  // Invalid checksum at frame x28
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_rec_f1
    mov x1, #w_s_rec_f1_len
    bl SYM(out_bytes)
    mov x0, x28
    bl SYM(out_u64)
    ADDR x0, w_s_rec_csum
    mov x1, #w_s_rec_csum_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x24
    bl SYM(out_taken)
    mov x0, #1
    b 9f

8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t wal_not_database(const SETUP *setup, uint64_t beside_log): 1 if the database's file has bytes and isn't one, else 0. With `beside_log` 0 only where no
// log of the engine stands beside it. 0 also beside a rollback journal
FN(wal_not_database)
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = the first 16 bytes, [sp, #64] = STR, [sp, #80] = stat
    mov x19, x0
    mov x22, x1
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    ldp x20, x21, [x19, #SU_DB]
    cbz x20, 8f
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #80
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 8f
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, sp, #48
    mov x2, #16
    bl SYM(sys_read)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    tbnz x21, #63, 8f
    cmp x21, #16
    b.lo 1f
    add x0, sp, #48
    ADDR x1, w_sqlite_magic
    mov x2, #16
    bl w_mem_eq
    cbnz x0, 8f
1:  ldp x20, x21, [x19, #SU_DB]
    add x0, x21, #16
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x1, x20
    mov x2, x21
    bl w_memcpy
    ldr x20, [sp, #64]
    add x0, x20, x21
    ADDR x1, w_suf_journal
    mov x2, #w_suf_journal_len
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #80
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 8f                    // what the engine says of a journal comes first
2:  cbnz x22, 7f
    add x0, x20, x21
    ADDR x1, w_suf_wal
    mov x2, #w_suf_wal_len
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 7f
    add x9, sp, #80
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #W_WAL_HDR_SZ
    b.hs 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret
END(wal_not_database)

// int64_t wal_not_database_words(const char *path, STR *out): what the engine says of such a file, from "Database error: " on. 0, or NOT_MINE if it can't be looked at
FN(wal_not_database_words)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #32
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    ldr x20, [sp, #(32 + STAT_SIZE_OFF)]
    ADDR x9, w_s_hdr_magic
    mov x10, #w_s_hdr_magic_len
    stp x9, x10, [x19]
    cmp x20, #100
    b.hs 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_OUT_LEN]
    str x9, [x19]
    ADDR x0, w_s_hdr_small1
    mov x1, #w_s_hdr_small1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_hdr_small2
    mov x1, #w_s_hdr_small2_len
    bl SYM(out_bytes)
    ldr x0, [x19]
    mov x1, x19
    bl SYM(out_taken)
1:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(wal_not_database_words)

// int64_t wal_not_database_says(SETUP *setup, uint64_t plain): what `br` says of such a file, behind the locks of the writers, and its status. With `plain` always the
// engine's own words; else, where there is a JSONL file, that nothing is recovered from it
FN(wal_not_database_says)
    sub sp, sp, #(112 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR the engine's words, [sp, #64] = STR all of them, [sp, #80] = STR, [sp, #112] = HOLD
    mov x19, x0
    mov x20, x1
    ADDR x0, w_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:
    ldr x0, [x19, #SU_DB]
    add x1, sp, #48
    bl SYM(wal_not_database_words)
    cbnz x0, 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cmp w9, #0
    csinc x20, x20, xzr, ne         // nothing to recover from
    cbnz x20, 3f
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #48
    add x3, sp, #64
    bl w_auto_rec_words
    cbnz x0, 8f
3:  ldp x0, x1, [x19, #SU_DB]       // a command that only looks says first that it could not look for a pending merge
    bl w_emit_schema_warn
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #112
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #112
    bl SYM(hold_drop)
    mov x0, x19
    add x1, sp, #80
    bl SYM(file_check_db_lock_err)
    cbz x0, 4f
    ldp x0, x1, [sp, #80]
    bl SYM(error_config)
    b 9f
4:  cbz x20, 5f
    ldp x0, x1, [sp, #48]
    mov x9, #w_s_db_error_len
    add x0, x0, x9
    sub x1, x1, x9
    bl SYM(error_database)
    b 9f
5:  ldp x0, x1, [sp, #64]
    bl SYM(error_sync_conflict)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + H_SIZE)
    ret
END(wal_not_database_says)

// int64_t wal_check_no_header(const SETUP *su):
// Preflight check for non-SQLite (< 16B or bad magic) regular main DB files beside a -wal
// (matching br v0.7.6 sqlite.rs:2712 preflight_effective_schema_before_writable_open, which runs
// BEFORE DatabaseOpenerLease::register and Connection::open's nlink / -fsqlite-ns-use checks).
// Called from file.S::file_setup_fault right before 2B.4/2B.5 (and write-path nlink/use_long/openers).
// Returns 1 if it kept a fault in CTX_FAULT (SYNC_CONFLICT + read schema warn), else 0.
FN(wal_check_no_header)
    sub sp, sp, #(80 + DB_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]                         = uint8_t hdr16[16]
    // [sp, #80 .. 80+DB_SIZE-1]             = DB tmp_db (256B)
    // [sp, #80+DB_SIZE .. 80+DB_SIZE+STAT-1]= STAT_STRUCT
    mov x19, x0                     // const SETUP *su
    cbz x19, .Lwcn_zero
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .Lwcn_zero

    ldp x20, x21, [x19, #SU_DB]     // db_p, db_n
    cbz x20, .Lwcn_zero
    cbz x21, .Lwcn_zero
    cmp x21, #4000
    b.hi .Lwcn_zero

    // Open main DB O_RDONLY|O_NONBLOCK|O_NOFOLLOW without rejecting nlink != 1
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lwcn_zero
    mov x22, x0                     // fd
    add x1, sp, #(80 + DB_SIZE)
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lwcn_close
    add x9, sp, #(80 + DB_SIZE)
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.ne .Lwcn_close
    ldr x23, [x9, #STAT_SIZE_OFF]   // main_size

    // Read up to 16 bytes into [sp, #64..79]
    mov x24, #0                     // read_n
    cbz x23, .Lwcn_got_hdr
    mov x0, x22
    add x1, sp, #64
    mov x2, #16
    bl SYM(sys_read)
    tbnz x0, #63, .Lwcn_close
    mov x24, x0
.Lwcn_got_hdr:
    mov x0, x22
    bl SYM(sys_close)

    // Skip if main DB has valid 16-byte "SQLite format 3\0" magic
    cmp x24, #16
    b.lo 1f
    add x0, sp, #64
    ADDR x1, w_sqlite_magic
    mov x2, #16
    bl w_mem_eq
    cbnz x0, .Lwcn_zero

1:  // Zero tmp_db at [sp, #80] and store DB_MAIN = {&hdr16, read_n}
    add x22, sp, #80
    mov x9, #0
2:  add x10, x22, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #DB_SIZE
    b.lo 2b
    add x9, sp, #64
    stp x9, x24, [x22, #DB_MAIN]

    // Copy db_path into arena pbuf with >= 32 spare bytes for sidecar suffixes
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x23, x0                     // pbuf
    mov x1, x20
    mov x2, x21
    bl w_memcpy
    strb wzr, [x23, x21]

    bl w_call_mode
    mov x3, x0
    mov x0, x22                     // &tmp_db
    mov x1, x23                     // pbuf
    mov x2, x21                     // plen
    mov x4, #0                      // allow_no_wal_err = 0 (only WAL preflight before 2B.4/2B.5)
    bl w_refuse_no_header

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cmp x10, #0
    cset x0, ne
    b .Lwcn_ret

.Lwcn_close:
    mov x0, x22
    bl SYM(sys_close)
.Lwcn_zero:
    mov x0, #0
.Lwcn_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + DB_SIZE + STAT_STRUCT)
    ret
END(wal_check_no_header)

// w_refuse_no_header(x0 = DB *db, x1 = pbuf, x2 = plen, x3 = call_mode, x4 = allow_no_wal_err) -> NOT_MINE
// Handles non-SQLite (< 100 bytes or bad magic) main DB files (conflict.rt::diagnose_read_non_sqlite / diagnose_write_non_sqlite):
//   - Valid WAL > 32B with stale SHM -> ENGINE_RECOVERY_REFUSED_MSG (no warning)
//   - If allow_no_wal_err && is_sqlite && db_len < 100 && RF_DISP_READONLY -> schema warn + PENDING_SCHEMA_MISSING_MSG
//   - Invalid WAL header -> [read-only schema warn +] wal_preflight_conflict_msg
//   - Valid WAL with committed frames -> [read-only schema warn +] WRITABLE_WAL_NO_HEADER_MSG
//   - If allow_no_wal_err && !is_sqlite && db_len > 0 && has_jsonl -> [schema warn +] auto_recovery_open_err
.p2align 2
w_refuse_no_header:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  i64 tmp_size
    // [sp, #104]: u32 big, [sp, #108]: u32 wal_ps
    // [sp, #112..127]: STR msg
    // [sp, #128]: u64 packed_sum
    // [sp, #136]: u32 flags (bit 0 = is_sqlite, bit 1 = allow_no_wal_err)
    // [sp, #144]: u64 db_len
    // [sp, #160..]: STAT_STRUCT
    mov x19, x0                     // db
    mov x20, x1                     // pbuf
    mov x21, x2                     // plen
    mov x22, x3                     // call_mode
    lsl w23, w4, #1                 // bit 1 = allow_no_wal_err

    // Skip --no-db (diagnose_write_non_sqlite returns None for no_db)
    tbnz x22, #0, .Lrnh_ret
    bl w_can_fault
    cbz x0, .Lrnh_ret

    // Classify main DB: is_sqlite = (db_len >= 16 && magic == "SQLite format 3\0")
    ldp x9, x10, [x19, #DB_MAIN]
    str x10, [sp, #144]             // save db_len
    cmp x10, #16
    b.lo 91f
    mov x0, x9
    ADDR x1, w_sqlite_magic
    mov x2, #16
    bl w_mem_eq
    cbz x0, 91f
    // Has SQLite magic: if db_len >= 100 -> bad header field -> leave to damage.S!
    ldr x10, [sp, #144]
    cmp x10, #100
    b.hs .Lrnh_ret
    orr w23, w23, #1                // bit 0 = is_sqlite
91: str w23, [sp, #136]

1:  // Open & read -wal (optional; if present must be regular nlink==1; < 32B treated as absent in preflight)
    add x0, x20, x21
    ADDR x1, w_suf_wal
    mov x2, #w_suf_wal_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    add x3, sp, #96
    mov x4, #0
    bl w_open_reg
    cmn x0, #AT_ENOENT
    b.eq .Lrnh_no_wal
    tbnz x0, #63, .Lrnh_ret         // non-regular / hardlink -> leave to damage.S / setup.S
    mov x23, x0                     // fd
    ldr x24, [sp, #96]              // wal_n
    cmp x24, #W_WAL_HDR_SZ
    b.hs 2f
    mov x0, x23
    bl SYM(sys_close)
    b .Lrnh_no_wal
2:  mov x0, x23
    mov x1, x24
    bl SYM(wal_take)
    mov x25, x0                     // wal_p
    tbnz x25, #63, .Lrnh_ret

    // Open & read -shm (optional)
    mov x27, #0                     // shm_p
    mov x28, #0                     // shm_n
#ifdef OS_WIN
    b 4f
#endif
    add x0, x20, x21
    ADDR x1, w_suf_shm
    mov x2, #w_suf_shm_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    add x3, sp, #96
    mov x4, #0
    bl w_open_reg
    cmn x0, #AT_ENOENT
    b.eq 4f
    tbnz x0, #63, .Lrnh_ret         // non-regular / hardlink -> leave to setup.S
    mov x23, x0
    ldr x28, [sp, #96]
    cbz x28, 3f
    mov x0, x23
    mov x1, x28
    bl SYM(wal_take)
    mov x27, x0
    tbnz x27, #63, .Lrnh_ret
    b 4f
3:  mov x0, x23
    bl SYM(sys_close)

4:  // Scan WAL header preflight (conflict.rt::scan_wal_preflight exact order)
    ldr w23, [x25, #0]
    rev w23, w23                    // magic
    mov w9, #0x0682
    movk w9, #0x377f, lsl #16
    mov w26, #0                     // big
    cmp w23, w9
    b.eq 41f
    add w9, w9, #1
    cmp w23, w9
    b.ne .Lrnh_pf_magic
    mov w26, #1
41: str w26, [sp, #104]
    ldr w23, [x25, #4]
    rev w23, w23                    // version
    mov w9, #0xe218
    movk w9, #0x2d, lsl #16
    cmp w23, w9
    b.ne .Lrnh_pf_ver
    ldr w23, [x25, #8]
    rev w23, w23                    // wal_ps
    cmp w23, #512
    b.lo .Lrnh_pf_ps
    mov w9, #65536
    cmp w23, w9
    b.hi .Lrnh_pf_ps
    sub w9, w23, #1
    tst w23, w9
    b.ne .Lrnh_pf_ps
    str w23, [sp, #108]
    mov x0, x25
    mov x1, #24
    mov w2, w26
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x25, #24]
    rev w2, w2
    ldr w3, [x25, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne .Lrnh_pf_csum

    // Valid WAL header! Pack (s0, s1) into [sp, #128]
    mov x9, #0
    bfi x9, x0, #0, #32
    bfi x9, x1, #32, #32
    str x9, [sp, #128]

    // If wal_n > 32 && shm_p != 0 && shm_n >= 32768 && is_stale_index -> ENGINE_RECOVERY_REFUSED_MSG (no warn!)
    cmp x24, #W_WAL_HDR_SZ
    b.ls .Lrnh_no_wal
    cbz x27, 5f
    cmp x28, #96
    b.lo 5f
    mov x0, x27
    mov x1, x28
    mov x2, x25
    mov x3, x24
    ldr w4, [sp, #108]
    uxtw x4, w4
    ldr w5, [sp, #104]
    bl w_is_stale_index
    cbz x0, 5f
    mov x0, x20
    mov x1, x21
    mov x2, x22
    ADDR x3, w_s_eng_refused
    mov x4, #w_s_eng_refused_len
    bl w_emit_direct_conflict
    b .Lrnh_ret

5:  // If is_sqlite && db_len < 100: PENDING_SCHEMA_MISSING_MSG precedes WAL committed-frames check (conflict.rt:1380)
    ldr w9, [sp, #136]
    tbnz w9, #0, .Lrnh_sqlite_short

    // Check if WAL has committed frames -> [read-only schema warn +] WRITABLE_WAL_NO_HEADER_MSG
    mov x0, x25
    mov x1, x24
    ldr w2, [sp, #108]
    uxtw x2, w2
    ldr w3, [sp, #104]
    ldr x4, [sp, #128]
    bl w_wal_has_committed_frames
    cbz x0, .Lrnh_no_wal
    mov x0, x20
    mov x1, x21
    bl w_emit_schema_warn
    mov x0, x20
    mov x1, x21
    mov x2, x22
    ADDR x3, w_s_no_hdr
    mov x4, #w_s_no_hdr_len
    bl w_emit_direct_conflict
    b .Lrnh_ret

.Lrnh_pf_magic:
    mov w0, #WPF_MAGIC
    mov w1, w23
    b .Lrnh_pf_emit
.Lrnh_pf_ver:
    mov w0, #WPF_VERSION
    mov w1, w23
    b .Lrnh_pf_emit
.Lrnh_pf_ps:
    mov w0, #WPF_PAGESIZE
    mov w1, w23
    b .Lrnh_pf_emit
.Lrnh_pf_csum:
    mov w0, #WPF_CHECKSUM
    mov w1, #0
.Lrnh_pf_emit:
    ldr w9, [sp, #136]
    tbnz w9, #0, .Lrnh_sqlite_short
    add x2, sp, #112
    bl w_format_preflight
    mov x0, x20
    mov x1, x21
    bl w_emit_schema_warn
    mov x0, x20
    mov x1, x21
    mov x2, x22
    ldp x3, x4, [sp, #112]
    bl w_emit_direct_conflict
    b .Lrnh_ret

.Lrnh_sqlite_short:
    // is_sqlite && db_len < 100 (head_cut_16, head_cut_99): read-only emits schema warn + PENDING_SCHEMA_MISSING_MSG.
    // Writes defer to damage.S ("Refusing storage open because pending sync-merge state could not be inspected...").
    ldr w9, [sp, #136]
    tbz w9, #1, .Lrnh_ret
    bl w_can_fault
    cmp x0, #RF_DISP_READONLY
    b.ne .Lrnh_ret
    mov x0, x20
    mov x1, x21
    bl w_emit_schema_warn
    mov x0, x20
    mov x1, x21
    mov x2, x22
    ADDR x3, w_s_pend_sch
    mov x4, #w_s_pend_sch_len
    bl w_emit_direct_conflict
    b .Lrnh_ret

.Lrnh_no_wal:
    // No WAL preflight / stale-SHM / committed-frames conflict!
    ldr w9, [sp, #136]
    tbz w9, #1, .Lrnh_ret           // allow_no_wal_err == 0 (wal_check_no_header) -> stop here
    tbnz w9, #0, .Lrnh_sqlite_short // is_sqlite && db_len < 100
    // !is_sqlite: 0-byte DB (nothing_wal_gone / empty) is NOT a refusal (br rebuilds it -> exit 0)!
    ldr x23, [sp, #144]             // db_len
    cbz x23, .Lrnh_ret
    // Check <parent>/issues.jsonl exists as a regular file (conflict.rt:970, 1399)
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, .Lrnh_ret
    ldp x24, x25, [x0, #SU_DIR]
    mov x9, #w_suf_jsonl_len
    add x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x24
    mov x2, x25
    bl w_memcpy
    add x0, x26, x25
    ADDR x1, w_suf_jsonl
    mov x2, #w_suf_jsonl_len
    bl w_memcpy
    mov x28, #1                     // 1: there is a file to recover from
    mov x0, x26
    add x1, sp, #160
    bl SYM(sys_stat)
    tbz x0, #63, 58f
    cmn x0, #AT_ENOENT
    b.ne .Lrnh_ret
    bl SYM(setup_jsonl_usual)
    cbz x0, .Lrnh_ret
    mov x9, #w_suf_jsonl_len        // the other name that br knows
    add x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x24
    mov x2, x25
    bl w_memcpy
    add x0, x26, x25
    ADDR x1, w_suf_jsonl_old
    mov x2, #w_suf_jsonl_old_len
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x26
    add x2, sp, #160
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne .Lrnh_ret
    mov x28, #0
    b 59f
58: add x9, sp, #160
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.ne .Lrnh_ret
59:
    // Format open_err into [sp, #112]:
    //   db_len < 100: "...database file too small for header: <db_len> bytes (< 100)"
    //   db_len >= 100: "...invalid database header: invalid database header magic"
    cmp x23, #100
    b.hs 60f
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_hdr_small1
    mov x1, #w_s_hdr_small1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, w_s_hdr_small2
    mov x1, #w_s_hdr_small2_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #112
    bl SYM(out_taken)
    b 61f
60: ADDR x9, w_s_hdr_magic
    mov x10, #w_s_hdr_magic_len
    stp x9, x10, [sp, #112]

61: // Emit read-only schema warning (no-op on writes) + auto_recovery_open_err!
    mov x0, x20
    mov x1, x21
    bl w_emit_schema_warn
    mov x0, x20
    mov x1, x21
    mov x2, x22
    cbnz x28, 62f
    ldp x3, x4, [sp, #112]          // nothing to recover from: the engine's own words
    mov x9, #w_s_db_error_len
    add x3, x3, x9
    sub x4, x4, x9
    mov x5, #1
    bl w_emit_direct
    b .Lrnh_ret
62: add x3, sp, #112
    bl w_emit_auto_rec_open_err

.Lrnh_ret:
    mov x0, #NOT_MINE
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// ============================================================================
// Step 3 Part 2: Private-recovery WAL page-size conflict & Parallel WAL certificates (-wal-cert / -wal-cert-head)
// ============================================================================

// w_u16_le(x0 = p, x1 = off) -> w0 (unaligned-safe LE u16). Leaf.
.p2align 2
w_u16_le:
    add x2, x0, x1
    ldrb w0, [x2, #0]
    ldrb w3, [x2, #1]
    orr w0, w0, w3, lsl #8
    ret

// w_u32_le(x0 = p, x1 = off) -> w0 (unaligned-safe LE u32). Leaf.
.p2align 2
w_u32_le:
    add x2, x0, x1
    ldrb w0, [x2, #0]
    ldrb w3, [x2, #1]
    orr w0, w0, w3, lsl #8
    ldrb w3, [x2, #2]
    orr w0, w0, w3, lsl #16
    ldrb w3, [x2, #3]
    orr w0, w0, w3, lsl #24
    ret

// w_crc32c(x0 = p, x1 = n) -> w0 (Castagnoli CRC-32C, poly 0x82f63b78). Leaf.
.p2align 2
w_crc32c:
    mov w2, #-1                     // sum = 0xFFFFFFFF
    mov w4, #0x3b78
    movk w4, #0x82f6, lsl #16       // poly = 0x82f63b78
1:  cbz x1, 4f
    ldrb w3, [x0], #1
    eor w2, w2, w3
    mov w5, #8
2:  tst w2, #1
    lsr w2, w2, #1
    b.eq 3f
    eor w2, w2, w4
3:  subs w5, w5, #1
    b.ne 2b
    subs x1, x1, #1
    b.ne 1b
4:  mvn w0, w2
    ret

// w_cert_record_at(x0 = p, x1 = n, x2 = pos) -> x0 = size (>=156) if valid v4 record at pos, else 0.
.p2align 2
w_cert_record_at:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x2, x1
    b.hs 9f
    sub x19, x1, x2                 // rem = n - pos
    cmp x19, #156
    b.lo 9f
    add x20, x0, x2                 // one = p + pos
    mov x0, x20
    ADDR x1, w_cert_magic
    mov x2, #10                     // "FSQLCERT\x04\x00"
    bl w_mem_eq
    cbz x0, 9f
    mov x0, x20
    mov x1, #10
    bl w_u32_le
    uxtw x21, w0                    // size
    cmp x21, #156
    b.lo 9f
    cmp x21, x19
    b.hi 9f
    // footer == size
    mov x0, x20
    sub x1, x21, #4
    bl w_u32_le
    uxtw x9, w0
    cmp x9, x21
    b.ne 9f
    // crc32c(one[0..size-8]) == u32_le(one, size-8)
    mov x0, x20
    sub x1, x21, #8
    bl w_u32_le
    mov w22, w0                     // stored_crc
    mov x0, x20
    sub x1, x21, #8
    bl w_crc32c
    cmp w0, w22
    b.ne 9f
    mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// w_cert_tail_record_size(x0 = p, x1 = n) -> x0 = size (>=156) if p ends with a valid v4 record, else 0.
.p2align 2
w_cert_tail_record_size:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #156
    b.lo 9f
    mov x0, x19
    sub x1, x20, #4
    bl w_u32_le
    uxtw x9, w0                     // size
    cmp x9, #156
    b.lo 9f
    cmp x9, x20
    b.hi 9f
    mov x0, x19
    mov x1, x20
    sub x2, x20, x9                 // pos = n - size
    bl w_cert_record_at
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_cert_is_torn_at(x0 = p, x1 = n, x2 = pos) -> x0 = 1 if torn trailing v4 record at pos, else 0.
.p2align 2
w_cert_is_torn_at:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x2, x1
    b.hs 8f
    sub x19, x1, x2                 // rem = n - pos
    add x20, x0, x2                 // rest = p + pos
    mov x21, x2                     // pos
    cmp x19, #8
    b.hs 1f
    cbnz x21, 7f                    // pos > 0 && rem < 8 -> torn
    mov x0, x20
    ADDR x1, w_cert_magic
    mov x2, x19
    bl w_mem_eq
    b 10f
1:  cmp x19, #156
    b.hs 8f
    mov x0, x20
    ADDR x1, w_cert_magic
    mov x2, #8
    bl w_mem_eq
    cbz x0, 8f
    cmp x19, #10
    b.lo 7f
    mov x0, x20
    mov x1, #8
    bl w_u16_le
    cmp w0, #4
    b.ne 8f
    cmp x19, #14
    b.lo 7f
    mov x0, x20
    mov x1, #10
    bl w_u32_le
    uxtw x9, w0
    cmp x9, x19
    cset x0, hi
    b 10f
7:  mov x0, #1
    b 10f
8:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_map_reg_follow(x0 = path, x1 = STR *out, x2 = uint32_t *out_mode_or_0) -> 0 ok (out={0,0} if ENOENT or empty), 1 if not regular, -2 on EACCES, -1 on other err.
.p2align 2
w_map_reg_follow:
    stp x29, x30, [sp, #-(64 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // path
    mov x20, x1                     // out
    mov x21, x2                     // out_mode
    stp xzr, xzr, [x20]
    cbz x21, 0f
    str wzr, [x21]
0:  mov x0, x19
    add x1, sp, #64
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 80f                        // absent -> ok with {0, 0}
    cmn x0, #E_ACCES
    b.eq 98f                        // permission denied
    tbnz x0, #63, 99f
    add x9, sp, #64
    W_LOAD_MODE w10, x9
    cbz x21, 1f
    str w10, [x21]
1:  and w11, w10, #W_S_IFMT
    cmp w11, #W_S_IFREG
    b.ne 81f                        // dir / FIFO / non-regular!
    ldr x22, [x9, #STAT_SIZE_OFF]
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq 98f                        // mode 0000 / EACCES (even if 0-byte!)
    tbnz x0, #63, 99f
    mov x19, x0                     // fd
    cbnz x22, 2f
    mov x0, x19
    bl SYM(sys_close)
    b 80f                           // empty readable regular file -> ok with {0, 0}
2:  mov x0, x19
    mov x1, x22
    bl SYM(wal_take)
    mov x21, x0
    tbnz x21, #63, 99f
    stp x21, x22, [x20]
80: mov x0, #0
    b 100f
81: mov x0, #1
    b 100f
98: mov x0, #-2
    b 100f
99: mov x0, #-1
100:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + STAT_STRUCT)
    ret

// w_diagnose_cert_open(x0 = pbuf, x1 = plen, x2 = STR *out) -> 1 if error written to *out (with "Database error: " prefix), else 0.
// Exact port of conflict/sqlite.rt::diagnose_wal_cert_err (used when wal_len > 32 -> AUTO_REC_REFUSED).
.p2align 2
w_diagnose_cert_open:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR bytes, [sp, #96] = u32 mode
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // out STR *

    add x0, x19, x20
    ADDR x1, w_suf_cert
    mov x2, #w_suf_cert_len
    bl w_memcpy
    mov x0, x19
    add x1, sp, #80
    add x2, sp, #96
    bl w_map_reg_follow
    tbnz x0, #63, .Ldco_none
    cbz x0, 1f
    // Non-regular: if directory -> "Database error: I/O error: Is a directory (os error 21)"
    ldr w9, [sp, #96]
    and w9, w9, #W_S_IFMT
    cmp w9, #W_S_IFDIR
    b.ne .Ldco_none
    ADDR x9, w_s_io_isdir
    mov x10, #w_s_io_isdir_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldco_ret

1:  ldp x22, x23, [sp, #80]         // p, n
    cbz x23, .Ldco_none
    mov x24, #0                     // pos = 0
2:  cmp x24, x23
    b.hs .Ldco_none
    mov x0, x22
    mov x1, x23
    mov x2, x24
    bl w_cert_record_at
    cbz x0, 3f
    add x24, x24, x0
    b 2b

3:  // Invalid record at pos = x24; rem = x25 = n - pos; rest = x26 = p + pos
    // First check torn trailing v4 record (e.g. 1..7 bytes behind a valid record or prefix of FSQLCERT at 0)!
    mov x0, x22
    mov x1, x23
    mov x2, x24
    bl w_cert_is_torn_at
    cbnz x0, .Ldco_none
    sub x25, x23, x24
    add x26, x22, x24
    // Check magic at rest[0..8]
    cmp x25, #8
    b.lo 31f
    mov x0, x26
    ADDR x1, w_cert_magic
    mov x2, #8
    bl w_mem_eq
    cbnz x0, 4f
31: // !has_magic (and !torn)
    cbnz x24, 32f
    cmp x25, #156
    b.hs 32f
    ADDR x19, w_s_cert_garb
    mov x20, #w_s_cert_garb_len
    b .Ldco_emit_lit
32: cmp x25, #156
    b.lo 33f
    mov x0, x22
    sub x1, x23, #4
    bl w_u32_le
    uxtw x9, w0
    cmp x9, x25
    b.ne 33f
    ADDR x19, w_s_cert_magic
    mov x20, #w_s_cert_magic_len
    b .Ldco_emit_lit
33: ADDR x19, w_s_cert_bound
    mov x20, #w_s_cert_bound_len
    b .Ldco_emit_lit

4:  // has_magic == true
    cmp x25, #156
    b.hs 5f
    mov x0, x22
    mov x1, x23
    mov x2, x24
    bl w_cert_is_torn_at
    cbnz x0, .Ldco_none
    ADDR x19, w_s_cert_bound
    mov x20, #w_s_cert_bound_len
    b .Ldco_emit_lit

5:  // rem >= 156 && has_magic: check version
    mov x0, x26
    mov x1, #8
    bl w_u16_le
    cmp w0, #4
    b.eq 6f
    mov w24, w0                     // ver
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_db_pfx
    mov x1, #w_s_db_pfx_len
    bl SYM(out_bytes)
    ADDR x0, w_s_cert_ver
    mov x1, #w_s_cert_ver_len
    bl SYM(out_bytes)
    uxtw x0, w24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldco_ret

6:  // Check declared length
    mov x0, x26
    mov x1, #10
    bl w_u32_le
    uxtw x20, w0                    // declared
    cmp x20, #156
    b.lo 61f
    cmp x20, x25
    b.ls 7f
61: // declared < 156 || pos + declared > len
    mov x0, x22
    sub x1, x23, #4
    bl w_u32_le
    uxtw x9, w0                     // tail_foot
    cmp x9, x25
    b.ne 33b                        // boundary
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_db_pfx
    mov x1, #w_s_db_pfx_len
    bl SYM(out_bytes)
    ADDR x0, w_s_cert_len1
    mov x1, #w_s_cert_len1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_actual
    mov x1, #w_s_cert_actual_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldco_ret

7:  // Check footer == declared
    mov x0, x26
    sub x1, x20, #4
    bl w_u32_le
    uxtw x24, w0                    // footer
    cmp x24, x20
    b.eq 8f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_db_pfx
    mov x1, #w_s_db_pfx_len
    bl SYM(out_bytes)
    ADDR x0, w_s_cert_foot1
    mov x1, #w_s_cert_foot1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_foot2
    mov x1, #w_s_cert_foot2_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldco_ret

8:  // Check CRC-32C -> mismatch
    ADDR x19, w_s_cert_crc
    mov x20, #w_s_cert_crc_len

.Ldco_emit_lit:
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_db_pfx
    mov x1, #w_s_db_pfx_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldco_ret

.Ldco_none:
    mov x0, #0
.Ldco_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_diagnose_cert_commit(x0 = pbuf, x1 = plen, x2 = STR *out_body) -> 1 if error written (no "Database error: " prefix), else 0.
// Exact port of store.rt::diagnose_wal_cert_err(name, check_head=true) for wal_len <= 32.
.p2align 2
w_diagnose_cert_commit:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR bytes, [sp, #96] = u32 mode
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // out_body STR *

    // ---- 1. Check -wal-cert ----
    add x0, x19, x20
    ADDR x1, w_suf_cert
    mov x2, #w_suf_cert_len
    bl w_memcpy
    mov x0, x19
    add x1, sp, #80
    add x2, sp, #96
    bl w_map_reg_follow
    cmn x0, #2
    b.eq .Ldcc_eperm
    tbnz x0, #63, .Ldcc_head
    cbz x0, 10f
    ldr w9, [sp, #96]
    and w9, w9, #W_S_IFMT
    cmp w9, #W_S_IFDIR
    b.eq .Ldcc_isdir
    b .Ldcc_head
10: ldp x22, x23, [sp, #80]         // p, n
    cbz x23, .Ldcc_head
    mov x0, x22
    mov x1, x23
    bl w_cert_tail_record_size
    cbnz x0, .Ldcc_head             // ends with valid record -> ok!
    // Walk forward through valid records
    mov x24, #0                     // at = 0
1:  mov x0, x22
    mov x1, x23
    mov x2, x24
    bl w_cert_record_at
    cbz x0, 2f
    add x24, x24, x0
    b 1b
2:  cmp x24, x23
    b.hs .Ldcc_head
    mov x0, x22
    mov x1, x23
    mov x2, x24
    bl w_cert_is_torn_at
    cbnz x0, .Ldcc_head             // torn trailing v4 record -> ok!

    // Corrupt suffix at at=x24! rest = x26 = p + at, rem = x25 = n - at
    sub x25, x23, x24
    add x26, x22, x24
    cbnz x24, 205f
    cmp x25, #8
    b.hs 205f
    ADDR x9, w_s_cert_garb
    mov x10, #w_s_cert_garb_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
205: cmp x25, #152
    b.lo .Ldcc_c_bound
    mov x0, x22
    sub x1, x23, #4
    bl w_u32_le
    uxtw x24, w0                    // footer
    mov x0, x26
    ADDR x1, w_cert_magic
    mov x2, #8
    bl w_mem_eq
    cbz x0, 25f
    // Starts with "FSQLCERT": check ver, decl, footer, crc
    mov x0, x26
    mov x1, #8
    bl w_u16_le
    cmp w0, #4
    b.eq 21f
    mov w24, w0
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_cert_ver
    mov x1, #w_s_cert_ver_len
    bl SYM(out_bytes)
    uxtw x0, w24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
21: mov x0, x26
    mov x1, #10
    bl w_u32_le
    uxtw x20, w0                    // decl
    cmp x20, x25
    b.ne 22f
    cmp x24, x20
    b.eq 23f
    // decl == rem && footer != decl -> footer mismatch
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_cert_foot1
    mov x1, #w_s_cert_foot1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_foot2
    mov x1, #w_s_cert_foot2_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
22: // decl != rem: if footer == rem -> length mismatch
    cmp x24, x25
    b.ne .Ldcc_c_bound
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_cert_len1
    mov x1, #w_s_cert_len1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_actual
    mov x1, #w_s_cert_actual_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
23: // decl == rem && footer == decl -> CRC mismatch
    ADDR x9, w_s_cert_crc
    mov x10, #w_s_cert_crc_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
25: // Does not start with FSQLCERT: if footer == rem -> magic mismatch, else boundary
    cmp x24, x25
    b.ne .Ldcc_c_bound
    ADDR x9, w_s_cert_magic
    mov x10, #w_s_cert_magic_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
.Ldcc_c_bound:
    ADDR x9, w_s_cert_bound
    mov x10, #w_s_cert_bound_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret

    // ---- 2. Check -wal-cert-head ----
.Ldcc_head:
    add x0, x19, x20
    ADDR x1, w_suf_chead
    mov x2, #w_suf_chead_len
    bl w_memcpy
    mov x0, x19
    add x1, sp, #80
    add x2, sp, #96
    bl w_map_reg_follow
    cmn x0, #2
    b.eq .Ldcc_eperm
    tbnz x0, #63, .Ldcc_none
    cbz x0, 30f
    // Non-regular: dir -> Is a directory; FIFO -> invalid size 0
    ldr w9, [sp, #96]
    and w9, w9, #W_S_IFMT
    cmp w9, #W_S_IFDIR
    b.eq .Ldcc_isdir
    cmp w9, #W_S_IFIFO
    b.ne .Ldcc_none
.Ldcc_h_zero:
    ADDR x9, w_s_head_zero
    mov x10, #w_s_head_zero_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
.Ldcc_isdir:
    ADDR x9, w_s_io_isdir_b
    mov x10, #w_s_io_isdir_b_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
.Ldcc_eperm:
    ADDR x9, w_s_io_eperm_b
    mov x10, #w_s_io_eperm_b_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret

30: ldr w9, [sp, #96]
    cbz w9, .Ldcc_none              // absent (ENOENT) -> ok!
    ldp x22, x23, [sp, #80]         // p, n
    cbz x23, .Ldcc_h_zero           // 0-byte regular file -> invalid size 0!
    mov x0, x22
    mov x1, x23
    bl w_cert_tail_record_size
    cmp x0, x23
    b.eq .Ldcc_none                 // entire file is 1 valid v4 record -> ok!
    // Invalid -wal-cert-head: exact store.rt:4948-4988 order
    cmp x23, #152
    b.hs 31f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_head_short
    mov x1, #w_s_head_short_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
31: mov x0, x22
    ADDR x1, w_cert_magic
    mov x2, #8
    bl w_mem_eq
    cbnz x0, 32f
    ADDR x9, w_s_head_magic
    mov x10, #w_s_head_magic_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret
32: mov x0, x22
    mov x1, #8
    bl w_u16_le
    cmp w0, #4
    b.eq 33f
    mov w24, w0
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_head_ver
    mov x1, #w_s_head_ver_len
    bl SYM(out_bytes)
    uxtw x0, w24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
33: mov x0, x22
    mov x1, #10
    bl w_u32_le
    uxtw x20, w0                    // decl
    cmp x20, x23
    b.eq 34f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_head_len1
    mov x1, #w_s_head_len1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_actual
    mov x1, #w_s_cert_actual_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
34: mov x0, x22
    sub x1, x23, #4
    bl w_u32_le
    uxtw x24, w0                    // footer
    cmp x24, x20
    b.eq 35f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_head_foot1
    mov x1, #w_s_head_foot1_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    ADDR x0, w_s_cert_foot2
    mov x1, #w_s_cert_foot2_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    mov x0, x19
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b .Ldcc_ret
35: ADDR x9, w_s_head_crc
    mov x10, #w_s_head_crc_len
    stp x9, x10, [x21]
    mov x0, #1
    b .Ldcc_ret

.Ldcc_none:
    mov x0, #0
.Ldcc_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_auto_rec_words(x0 = pbuf, x1 = plen, x2 = const STR *open_err, x3 = STR *out) -> 0 or NOT_MINE: that nothing is recovered from the JSONL file
.p2align 2
w_auto_rec_words:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR canon_db, [sp, #64..79] = STR canon_parent
    mov x21, x2
    mov x22, x3
    add x2, sp, #48                 // &canon_db
    bl w_make_tmp_setup
    cbz x0, 8f
    ldr x0, [x0, #SU_DIR]
    add x1, sp, #64                 // &canon_parent
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_ar1
    mov x1, #w_s_ar1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21]               // open_err
    bl SYM(out_bytes)
    ADDR x0, w_s_ar2
    mov x1, #w_s_ar2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]           // canon_db
    bl SYM(out_bytes)
    ADDR x0, w_s_ar3
    mov x1, #w_s_ar3_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]           // canon_parent
    bl SYM(out_bytes)
    ADDR x0, w_suf_recdir
    mov x1, #13                     // "/.br_recovery" (without NUL)
    bl SYM(out_bytes)
    ADDR x0, w_s_ar4
    mov x1, #w_s_ar4_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x22
    bl SYM(out_taken)
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// w_emit_auto_rec_open_err(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = const STR *open_err) -> NOT_MINE
.p2align 2
w_emit_auto_rec_open_err:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR canon_db, [sp, #80..95] = STR msg, [sp, #96..111] = STR canon_parent
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    mov x22, x3                     // open_err STR *

    bl w_can_fault
    cbz x0, 9f
    bl SYM(line_never_opens)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    add x2, sp, #64                 // &canon_db
    bl w_make_tmp_setup
    cbz x0, 9f
    bl SYM(refused_elsewhere)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    add x3, sp, #80
    bl w_auto_rec_words
    cbnz x0, 9f

    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldp x3, x4, [sp, #80]
    bl w_emit_direct_conflict
9:  mov x0, #NOT_MINE
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// w_emit_priv_rec_ps(x0 = pbuf, x1 = plen, x2 = call_mode) -> NOT_MINE
// Exact port of conflict.rt::private_recovery_wal_ps_err (14 PRIV_REC_PS cases).
.p2align 2
w_emit_priv_rec_ps:
    mov x3, #0
    b w_emit_priv_rec

// w_emit_priv_rec_busy(x0 = pbuf, x1 = plen, x2 = call_mode) -> NOT_MINE
// Exact port of doctordb.rt::classify_private_recovery_failure for BusyRecovery
// (wal.n == 32, stale non-poisoned -shm with nBackfill > mxFrame).
.p2align 2
w_emit_priv_rec_busy:
    mov x3, #1

// w_emit_priv_rec(x0 = pbuf, x1 = plen, x2 = call_mode, x3 = is_busy) -> NOT_MINE
.p2align 2
w_emit_priv_rec:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR canon_parent
    // [sp, #96..111]  = DATE now
    // [sp, #112..143] = uint8_t stamp[25]
    // [sp, #144..159] = STR ctx_str
    // [sp, #160..175] = STR msg_str
    // [sp, #176..191] = STR ctx_json
    // [sp, #192..207] = STR hint_str
    mov x19, x0                     // pbuf
    mov x20, x1                     // plen
    mov x21, x2                     // call_mode
    mov x25, x3                     // is_busy (0=WAL page size, 1=BusyRecovery)

    bl w_can_fault
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, 9f
    ldr x0, [x0, #SU_DIR]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    tbnz x0, #63, 9f

    // Acquire & drop HOLD_TWO unless already locked
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]     // saved out_len_before
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl w_touch_hold_two
    cbnz x0, 9f

    // Format UTC timestamp via stamp_text ("YYYYMMDD_HHMMSS_NNNNNNNNN")
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [sp, #96]
    str w11, [sp, #104]
    str wzr, [sp, #108]
    cbnz x10, 1f
    add x0, sp, #96
    bl SYM(sys_clock)
1:  add x0, sp, #96
    add x1, sp, #112
    bl SYM(stamp_text)
    // Convert stamp[8] = 'T', stamp[15] = '.' -> "YYYYMMDDTHHMMSS.UUUUUU" is first 22 bytes!
    mov w9, #'T'
    strb w9, [sp, #(112 + 8)]
    mov w9, #'.'
    strb w9, [sp, #(112 + 15)]

    bl SYM(sys_getpid)
    mov x23, x0                     // pid

    // Build ctx_str
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_priv_ctx1
    mov x1, #w_s_priv_ctx1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]           // canon_parent
    bl SYM(out_bytes)
    ADDR x0, w_s_priv_ctx2
    mov x1, #w_s_priv_ctx2_len
    bl SYM(out_bytes)
    add x0, sp, #112                // "YYYYMMDDTHHMMSS.UUUUUU" (22 bytes)
    mov x1, #22
    bl SYM(out_bytes)
    ADDR x0, w_s_z_dash
    mov x1, #w_s_z_dash_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, w_s_dash0
    mov x1, #w_s_dash0_len
    bl SYM(out_bytes)
    ADDR x0, w_s_priv_ctx3
    mov x1, #w_s_priv_ctx3_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #144                // ctx_str
    bl SYM(out_taken)

    cbnz x25, 2f

    // ---- Variant 0: WAL page size conflict (SYNC_CONFLICT, no hint) ----
    ADDR x0, SYM(g_ctx)
    ldr x24, [x0, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(out_bytes)
    ADDR x0, w_s_priv_mid
    mov x1, #w_s_priv_mid_len
    bl SYM(out_bytes)
    ADDR x0, w_s_priv_inner
    mov x1, #w_s_priv_inner_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #160                // msg_str
    bl SYM(out_taken)

    ADDR x0, SYM(g_ctx)
    ldr x24, [x0, #CTX_OUT_LEN]
    ADDR x0, w_s_priv_j1
    mov x1, #w_s_priv_j1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #144]
    bl SYM(out_quoted)
    ADDR x0, w_s_priv_j2
    mov x1, #w_s_priv_j2_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #176                // ctx_json
    bl SYM(out_taken)

    ADDR x0, w_ec_sync_conf
    add x1, sp, #160
    mov x2, #0                      // hint = null
    add x3, sp, #176
    mov x4, #-1                     // default retryable (false)
    bl SYM(error_put_retry)
    b 3f

2:  // ---- Variant 1: BusyRecovery (DATABASE_ERROR, hint = WAL_RECOVERY_REMEDIATION) ----
    ADDR x0, SYM(g_ctx)
    ldr x24, [x0, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(out_bytes)
    ADDR x0, w_s_priv_bmid
    mov x1, #w_s_priv_bmid_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #160                // msg_str
    bl SYM(out_taken)

    ADDR x0, SYM(g_ctx)
    ldr x24, [x0, #CTX_OUT_LEN]
    ADDR x0, w_s_priv_bj1
    mov x1, #w_s_priv_bj1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #144]
    bl SYM(out_quoted)
    ADDR x0, w_s_priv_j2
    mov x1, #w_s_priv_j2_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #176                // ctx_json
    bl SYM(out_taken)

    ADDR x9, w_s_priv_bhint
    mov x10, #w_s_priv_bhint_len
    stp x9, x10, [sp, #192]

    ADDR x0, w_ec_db_err
    add x1, sp, #160
    add x2, sp, #192                // hint = WAL_RECOVERY_REMEDIATION
    add x3, sp, #176
    mov x4, #-1                     // default retryable (false)
    bl SYM(error_put_retry)

3:  cmn x0, #1
    b.eq 9f
    mov x1, x22
    bl SYM(fault_keep)

9:  mov x0, #NOT_MINE
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// w_check_certs_on_ok(x0 = DB *db, x1 = pbuf, x2 = plen, x3 = call_mode) -> 0 ok, NOT_MINE if cert refused
.p2align 2
w_check_certs_on_ok:
    stp x29, x30, [sp, #-(112 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR cert_err
    // [sp, #112..] = STAT_STRUCT
    mov x19, x0                     // db
    mov x20, x1                     // pbuf
    mov x21, x2                     // plen
    mov x22, x3                     // call_mode

    // Skip direct db_open_image() probes (e.g. write.S::import_locks) and note that an import probe ran!
    ADDR x9, SYM(g_in_db_open)
    ldr x9, [x9]
    cbnz x9, 0f
    ADDR x9, SYM(g_wal_import_probe)
    mov x10, #1
    str x10, [x9]
    b .Lwco_ok
0:  // Skip on --no-db, sync --status, fixed read-only, or pure read-only open
    mov x9, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED | WM_READ_ONLY)
    tst x22, x9
    b.ne .Lwco_ok
    // Schema-19 only
    ldr x9, [x19, #DB_MAIN]
    cbz x9, .Lwco_ok
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19
    b.ne .Lwco_ok
    bl w_can_fault
    cbz x0, .Lwco_ok

    ldr x23, [x19, #(DB_WAL + 8)]   // wal_len
    cmp x23, #W_WAL_HDR_SZ
    b.ls .Lwco_settled

    // ---- Rule 1: wal_len > 32 (uncheckpointed WAL) -> AUTO_REC_REFUSED when issues.jsonl exists ----
    // Check <parent>/issues.jsonl exists as regular file
    mov x0, x20
    mov x1, x21
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, .Lwco_ok
    ldp x23, x24, [x0, #SU_DIR]     // parent.p, parent.n
    mov x9, #w_suf_jsonl_len
    add x0, x24, x9
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x23
    mov x2, x24
    bl w_memcpy
    add x0, x25, x24
    ADDR x1, w_suf_jsonl
    mov x2, #w_suf_jsonl_len
    bl w_memcpy
    mov x0, x25
    add x1, sp, #112
    bl SYM(sys_stat)
    tbnz x0, #63, .Lwco_ok
    add x9, sp, #112
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.ne .Lwco_ok

    // Diagnose -wal-cert (open-time check)
    mov x0, x20
    mov x1, x21
    add x2, sp, #80
    bl w_diagnose_cert_open
    cbz x0, .Lwco_ok
    mov x0, x20
    mov x1, x21
    mov x2, x22
    add x3, sp, #80
    bl w_emit_auto_rec_open_err
    b .Lwco_nm

.Lwco_settled:
    // ---- Rule 2: wal_len <= 32 (settled / empty / header-only WAL) -> commit-time check! ----
    // Only emit direct DATABASE_ERROR during auto-import (g_wal_import_probe != 0: all *_later / *_later_write)
    // or CMD_Q (dmgw_q_settled_*). Other up-to-date mutations either recover cleanly (create/update/close) or
    // run br's post-write recovery failure (comments add / label add / defer -> leave NOT_MINE to write_ready).
    ADDR x9, SYM(g_wal_opened_ok)
    ldr x9, [x9]
    cbz x9, .Lwco_ok
    ADDR x9, SYM(g_wal_import_probe)
    ldr x9, [x9]
    cbnz x9, 50f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_Q
    b.ne .Lwco_ok
50: mov x0, x20
    mov x1, x21
    add x2, sp, #80
    bl w_diagnose_cert_commit
    cbz x0, .Lwco_ok
    // Emit direct DATABASE_ERROR (status 2) + fault_keep (caller already holds exact locks!)
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #80]
    bl SYM(error_database)
    cmn x0, #1
    b.eq .Lwco_nm
    mov x1, x23
    bl SYM(fault_keep)
    b .Lwco_nm

.Lwco_ok:
    mov x0, #0
    b .Lwco_ret
.Lwco_nm:
    mov x0, #NOT_MINE
.Lwco_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(112 + STAT_STRUCT)
    ret


// void wal_emit_empty_schema_warn(SETUP *setup):
// Emits sync_merge_pending_unknown warning on read-only open of a 0-byte empty database.
FN(wal_emit_empty_schema_warn)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldp x0, x1, [x0, #SU_DB]
    bl w_emit_schema_warn
    ldp x29, x30, [sp], #16
    ret
END(wal_emit_empty_schema_warn)

// uint64_t wal_said_only(void): 1 if g_notice says nothing, or only that a torn WAL was moved away: then br may still have more to say of the database
FN(wal_said_only)
    ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbz x1, 8f
    mov x10, #0
1:  ldrb w11, [x0, x10]             // one line
    add x10, x10, #1
    cmp x10, x1
    b.hs 2f
    cmp w11, #10
    b.ne 1b
    b 9f
2:  ADDR x2, w_tw_t1
    mov x3, #w_tw_t1_len
    ldrb w11, [x0]
    cmp w11, #'{'
    b.ne 3f
    ADDR x2, w_tw_j1
    mov x3, #w_tw_j1_len
3:  cmp x1, x3
    b.lo 9f
    mov x10, #0
4:  ldrb w11, [x0, x10]
    ldrb w12, [x2, x10]
    cmp w11, w12
    b.ne 9f
    add x10, x10, #1
    cmp x10, x3
    b.lo 4b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret
END(wal_said_only)

// int64_t wal_quarantine_torn_locked(SETUP *setup):
// Quarantines a 1..31 byte torn -wal (and -shm if present) into <canon_parent>/.br_recovery/<base>-{wal,shm}.<stamp>.truncated-wal
// while the caller ALREADY holds HOLD_ALL_WRITE (e.g. heal.S::hl_rebuild_from_jsonl on aged DB + torn WAL),
// fsyncs both dirs, and appends the torn_wal_quarantined warning to g_notice. Returns 0 or NOT_MINE.
FN(wal_quarantine_torn_locked)
    sub sp, sp, #(208 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    //   [sp, #96..111]:  STR canon_parent
    //   [sp, #112..127]: DATE now (16B)
    //   [sp, #128..159]: uint8_t stamp[25] (32B)
    //   [sp, #160..175]: STR wal_dst
    //   [sp, #176..191]: STR shm_dst
    //   [sp, #192..207]: STR rec_dir
    //   [sp, #208..]:    STAT_STRUCT
    mov x19, x0                     // setup
    ldp x22, x21, [x19, #SU_DB]     // raw db_p, db_n
    cbz x21, .Lqtl_nm
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x20, x0                     // pbuf (writable, +32B spare for suffix)
    mov x1, x22
    mov x2, x21
    bl w_memcpy
    strb wzr, [x20, x21]

    // Split pbuf[0..x21] into parent_cstr (x22, x23) and base (x24, x25)
    mov x9, x21
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x20, x9]
    CMP_SEP w10
    b.ne 1b
    cbnz x9, 15f
    ADDR x22, w_str_slash
    mov x23, #1
    b 16f
15: mov x23, x9
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x20
    mov x2, x23
    bl w_memcpy
    strb wzr, [x22, x23]
16: add x10, x23, #1
    sub x25, x21, x10
    cbz x25, .Lqtl_nm
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x24, x0
    add x1, x20, x23
    add x1, x1, #1
    mov x2, x25
    bl w_memcpy
    strb wzr, [x24, x25]
    b 3f
2:  ADDR x22, w_str_dot
    mov x23, #1
    mov x25, x21
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x20
    mov x2, x25
    bl w_memcpy
    strb wzr, [x24, x25]

3:  // Re-stat <db>-wal under caller's HOLD_ALL_WRITE; must be S_IFREG with 1 <= size < 32
    add x0, x20, x21
    ADDR x1, w_suf_wal
    mov x2, #w_suf_wal_len
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #208
    bl SYM(sys_statat)
    tbnz x0, #63, .Lqtl_nm
    add x9, sp, #208
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.ne .Lqtl_nm
    ldr x26, [x9, #STAT_SIZE_OFF]   // x26 = verified wal_len
    cbz x26, .Lqtl_nm
    cmp x26, #W_WAL_HDR_SZ
    b.hs .Lqtl_nm

    // Canonicalize parent folder -> [sp, #96..111]
    mov x0, x22
    add x1, sp, #96
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lqtl_nm

    // Build timestamp (25B) at [sp, #128]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [sp, #112]
    str w11, [sp, #120]
    str wzr, [sp, #124]
    cbnz x10, 4f
    add x0, sp, #112
    bl SYM(sys_clock)
4:  add x0, sp, #112
    add x1, sp, #128
    bl SYM(stamp_text)

    // Build rec_dir = "<canon_parent>/.br_recovery" -> [sp, #192..207]
    ldp x9, x10, [sp, #96]
    add x27, x10, #13
    add x0, x27, #1
    bl SYM(arena_alloc)
    stp x0, x27, [sp, #192]
    ldp x1, x2, [sp, #96]
    mov x27, x0
    bl w_memcpy
    ldr x10, [sp, #104]
    add x0, x27, x10
    ADDR x1, w_suf_recdir
    mov x2, #w_suf_recdir_len
    bl w_memcpy

    // Ensure rec_dir exists and is a directory
    mov x0, #AT_FDCWD
    mov x1, x27
    add x2, sp, #208
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 5f
    tbnz x0, #63, .Lqtl_nm
    add x9, sp, #208
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFDIR
    b.ne .Lqtl_nm
    b 6f
5:  mov x0, x27
    mov x1, #0777
    bl SYM(sys_mkdir)
    tbnz x0, #63, .Lqtl_nm

6:  // Build wal_dst and verify absent
    ldp x0, x1, [sp, #192]
    mov x2, x24
    mov x3, x25
    ADDR x4, w_suf_wal
    add x5, sp, #128
    add x6, sp, #160
    bl w_build_trunc_path
    mov x0, #AT_FDCWD
    ldr x1, [sp, #160]
    add x2, sp, #208
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne .Lqtl_nm

    // Check if <db>-shm exists; if so build shm_dst and verify absent
    stp xzr, xzr, [sp, #176]
    add x0, x20, x21
    ADDR x1, w_suf_shm
    mov x2, #w_suf_shm_len
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #208
    bl SYM(sys_statat)
    tbnz x0, #63, 7f
    ldp x0, x1, [sp, #192]
    mov x2, x24
    mov x3, x25
    ADDR x4, w_suf_shm
    add x5, sp, #128
    add x6, sp, #176
    bl w_build_trunc_path
    mov x0, #AT_FDCWD
    ldr x1, [sp, #176]
    add x2, sp, #208
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 7f
    stp xzr, xzr, [sp, #176]

7:  // Rename <db>-wal -> wal_dst
    add x0, x20, x21
    ADDR x1, w_suf_wal
    mov x2, #w_suf_wal_len
    bl w_memcpy
    mov x0, x20
    ldr x1, [sp, #160]
    bl SYM(sys_rename)
    tbnz x0, #63, .Lqtl_nm

    // Rename <db>-shm -> shm_dst (if shm present & dest free)
    ldr x9, [sp, #176]
    cbz x9, 8f
    add x0, x20, x21
    ADDR x1, w_suf_shm
    mov x2, #w_suf_shm_len
    bl w_memcpy
    mov x0, x20
    ldr x1, [sp, #176]
    bl SYM(sys_rename)
    tbz x0, #63, 8f
    stp xzr, xzr, [sp, #176]

8:  // Fsync recovery dir and parent dir
    ldr x0, [sp, #192]
    bl w_fsync_dir
    ldr x0, [sp, #96]
    bl w_fsync_dir

    // Append torn_wal_quarantined warning (JSON or text) into g_notice
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    ADDR x9, SYM(g_notice)
    ldp x0, x1, [x9]
    cbz x1, 91f
    bl SYM(out_bytes)
91: ldr x9, [x22, #CTX_FLAGS]
    tbz x9, #0, 95f                 // F_JSON?
    ADDR x0, w_tw_j1
    mov x1, #w_tw_j1_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, w_tw_j2
    mov x1, #w_tw_j2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #160]
    bl SYM(out_quoted)
    ldp x0, x1, [sp, #176]
    cbz x0, 92f
    ADDR x0, w_tw_comma
    mov x1, #w_tw_comma_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #176]
    bl SYM(out_quoted)
92: ADDR x0, w_tw_j3
    mov x1, #w_tw_j3_len
    bl SYM(out_bytes)
    b 98f
95: ADDR x0, w_tw_t1
    mov x1, #w_tw_t1_len
    bl SYM(out_bytes)
    mov x0, x26
    bl SYM(out_u64)
    ADDR x0, w_tw_t2
    mov x1, #w_tw_t2_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #160]
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #176]
    cbz x0, 96f
    ADDR x0, w_tw_csp
    mov x1, #w_tw_csp_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #176]
    bl SYM(out_bytes)
96: ADDR x0, w_tw_nl
    mov x1, #w_tw_nl_len
    bl SYM(out_bytes)
98: mov x0, x23
    ADDR x1, SYM(g_notice)
    bl SYM(out_taken)
    mov x0, #0
    b .Lqtl_ret
.Lqtl_nm:
    mov x0, #NOT_MINE
.Lqtl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(208 + STAT_STRUCT)
    ret
END(wal_quarantine_torn_locked)

// int64_t wal_loose(const STR *db, STR *words) -> 1 if one of its namespace sidecars may be read by more people than the database, with br's words for that; 0; NOT_MINE
FN(wal_loose)
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: STR, the database's name as br says it    [sp, #112]: stat
    mov x19, x0
    mov x20, x1
    ldr x1, [x19]
    mov x0, #AT_FDCWD
    add x2, sp, #112
    bl SYM(sys_statat)
    mov x9, x0
    mov x0, #0
    tbnz x9, #63, 9f                // no database
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w23, [x9, #STAT_MODE_OFF]
#else
    ldr w23, [x9, #STAT_MODE_OFF]
#endif
    ldr x22, [x19, #8]
    add x0, x22, #32
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x19]
    mov x2, x22
    bl w_memcpy
    mov x24, #0
1:  add x0, x21, x22
    ADDR x1, w_suf_gate
    mov x2, #w_suf_gate_len
    cbz x24, 2f
    ADDR x1, w_suf_use
    mov x2, #w_suf_use_len
2:  strb wzr, [x0, x2]
    bl w_memcpy
    mov x0, #AT_FDCWD
    mov x1, x21
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq 3f
    tbnz x0, #63, 8f
    bl SYM(sys_geteuid)
    ldr w9, [sp, #(112 + STAT_UID_OFF)]
    cmp w9, w0
    b.ne 8f
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_LINKS_OFF]
    ldrh w2, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_LINKS_OFF]
    ldr w2, [x9, #STAT_MODE_OFF]
#endif
    cmp w10, #1
    b.ne 8f
    and w10, w2, #0170000
    cmp w10, #0100000
    b.ne 8f
    ldr w3, [x9, #STAT_GID_OFF]
    mov x0, x21
    mov x1, x22
    mov w4, w23
    bl w_check_not_loose
    tbnz x0, #63, 8f
    cbnz x0, 4f
3:  add x24, x24, #1
    cmp x24, #2
    b.ne 1b
    mov x0, #0
    b 9f
4:  strb wzr, [x21, x22]
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl w_make_tmp_setup
    cbz x0, 8f
    mov x0, x20
    add x1, sp, #64
    bl w_loose_words
    mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret
END(wal_loose)

// w_loose_words(x0 = STR *out, x1 = const STR *db): what br says of a loose sidecar beside it
.p2align 2
w_loose_words:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_loose_w1
    mov x1, #w_s_loose_w1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    ADDR x0, w_s_loose_w2
    mov x1, #w_s_loose_w2_len
    bl SYM(out_bytes)
    mov x0, x21
    mov x1, x19
    bl SYM(out_taken)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// w_mend_later(x20 the database's path, x21 its length, x22 the caller's mode, x23 the modes that were found): for wal_settle, with a copy of the path. Changes x24
.p2align 2
w_mend_later:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x20
    mov x2, x21
    bl w_memcpy
    strb wzr, [x24, x21]
    ADDR x9, SYM(g_wal_mend)
    mov x10, #1
    str x10, [x9, #WMEND_ACTIVE]
    str x24, [x9, #WMEND_PBUF]
    str x21, [x9, #WMEND_PLEN]
    str x22, [x9, #WMEND_CMODE]
    str x23, [x9, #WMEND_MODES]
    ldp x29, x30, [sp], #16
    ret

// w_mend_loose_on_ok(x0 = DB *db, x1 = pbuf, x2 = plen, x3 = call_mode, x4 = gate_mode | (use_mode << 32)) -> 0 ok, NOT_MINE
// Handles loose -fsqlite-ns-{gate,use} sidecars on schema-19 read-only commands (br sqlite.rs:18643, store.rt:208-268, lib.rt:505-590):
// verifies main_v == 19 && eff_v == 19, records deferred mend state in g_wal_mend (zero disk/lock side effects here!),
// and queues sync_merge_pending_unknown warning into g_notice (setting open_refused_warned() = 1).
// The actual HOLD_TWO + no-follow recheck + chmod runs in wal_settle() ONLY once the command has its answer.
.p2align 2
w_mend_loose_on_ok:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95]   = STR canon_db
    // [sp, #96..111]  = STR warn_msg
    mov x19, x0                     // db
    mov x20, x1                     // pbuf
    mov x21, x2                     // plen
    mov x22, x3                     // call_mode
    mov x23, x4                     // packed_modes (lo32=gate, hi32=use)

    // with --no-db only a command that changes something looks into the database, under its locks
    tbz x22, #0, 05f                // WM_NO_DB
    bl w_can_fault
    cmp x0, #RF_DISP_REFUSE
    b.ne .Lwml_nm
05:

    // Require main_v == 19 AND effective page-1 user_version == 19
    ldr x9, [x19, #DB_MAIN]
    cbz x9, .Lwml_nm
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19
    b.ne .Lwml_nm
    mov x0, x19
    mov x1, #1
    bl SYM(db_page)
    cbz x0, .Lwml_nm
    ldr w10, [x0, #60]
    rev w10, w10
    cmp w10, #19
    b.ne .Lwml_nm

    // Mutating commands (RF_DISP_REFUSE): allow pre-lock open without touching disk;
    // commit_tighten_ns repairs loose sidecars under database-family locks!
    bl w_can_fault
    cmp x0, #RF_DISP_REFUSE
    b.ne 0f
    and x22, x22, #~32              // WM_ALREADY_LOCKED: no longer, when wal_settle looks
    bl w_mend_later
    mov x0, #0
    b .Lwml_ret

0:  // Read-only commands: only during db_open (not direct db_open_image probes) with mends == true && warns == true
    cmp x0, #RF_DISP_READONLY
    b.ne .Lwml_nm
    ADDR x9, SYM(g_in_db_open)
    ldr x9, [x9]
    cbz x9, .Lwml_nm
    bl SYM(line_cmd_id)
    tbnz x0, #63, .Lwml_nm
    cmp x0, #CMD_SYNC
    b.ne 1f
    tbz x22, #1, .Lwml_nm           // WM_IS_STATUS required for CMD_SYNC

1:  mov x0, x20
    mov x1, x21
    add x2, sp, #80                 // &canon_db
    bl w_make_tmp_setup
    cbz x0, .Lwml_nm

    and x22, x22, #~32              // WM_ALREADY_LOCKED: a second look, and nothing held
    bl w_mend_later

    add x0, sp, #96
    add x1, sp, #80                 // canon_db
    bl w_loose_words
    mov x0, #0
    mov x1, #(REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY)
    add x2, sp, #96
    bl SYM(open_refused)
    mov x0, #0
    b .Lwml_ret

.Lwml_nm:
    mov x0, #NOT_MINE
.Lwml_ret:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t wal_settle(void):
// Called by main.S only once the command has produced its answer and passed read_settle.
// If g_wal_mend is active, takes HOLD_TWO, re-verifies each loose namespace sidecar (O_NOFOLLOW, regular,
// nlink==1, still looser than live beads.db), strips group/other bits (mode & 0o7700), and drops HOLD_TWO.
// Returns 0 on success, or NOT_MINE on error (with fault_keep if hold_take emitted a real br error).
FN(wal_settle)
    sub sp, sp, #(128 + H_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]       = saved_out_len
    // [sp, #88..103]  = saved_note STR
    // [sp, #104]      = took_hold (0 or 1)
    // [sp, #112]      = u32 cur_side_mode, [sp, #116] = u32 cur_side_gid
    // [sp, #120]      = u32 live_db_mode,  [sp, #124] = u32 pad
    // [sp, #128 .. 128+H_SIZE-1] = HOLD
    // [sp, #128+H_SIZE ..]       = STAT_STRUCT
    ADDR x9, SYM(g_wal_mend)
    ldr x10, [x9, #WMEND_ACTIVE]
    cbz x10, .Lws_ok
    str xzr, [x9, #WMEND_ACTIVE]    // clear immediately so error paths never re-enter
    ldr x19, [x9, #WMEND_PBUF]
    ldr x20, [x9, #WMEND_PLEN]
    ldr x21, [x9, #WMEND_CMODE]
    ldr x22, [x9, #WMEND_MODES]

    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl w_make_tmp_setup
    cbz x0, .Lws_nm
    mov x23, x0                     // tmp_setup

    // Save CTX_OUT_LEN and CTX_NOTE across hold_take so lock errors replace output cleanly
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #80]
    ldp x11, x12, [x9, #CTX_NOTE]
    stp x11, x12, [sp, #88]
    str xzr, [sp, #104]             // took_hold = 0

    tbnz x21, #5, 1f                // WM_ALREADY_LOCKED
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, x23
    mov x1, #HOLD_TWO
    add x2, sp, #128
    bl SYM(hold_take)
    cbz x0, 05f
    cmn x0, #1
    b.eq .Lws_restore_nm
    mov x1, #0                      // the error stands in the answer's place, from the start
    bl SYM(fault_keep)
    b .Lws_nm
05: mov x0, x23
    add x1, sp, #112                // a STR, before the modes are there
    bl SYM(file_check_db_lock_err)  // br has to have the database itself then, to write
    cbz x0, 06f
    add x0, sp, #128
    bl SYM(hold_drop)
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    tbnz x0, #63, .Lws_restore_nm
    mov x1, #0
    bl SYM(fault_keep)
    b .Lws_nm
06: ADDR x9, SYM(g_ctx)
    ldp x11, x12, [sp, #88]
    stp x11, x12, [x9, #CTX_NOTE]
    mov x9, #1
    str x9, [sp, #104]

1:  // Re-stat live main DB under HOLD_TWO (what was decided before locks is checked again under them)
    strb wzr, [x19, x20]
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #(128 + H_SIZE)
    bl SYM(sys_statat)
    tbnz x0, #63, .Lws_drop_ok
    add x9, sp, #(128 + H_SIZE)
    W_LOAD_MODE w10, x9
    and w11, w10, #W_S_IFMT
    cmp w11, #W_S_IFREG
    b.ne .Lws_drop_ok
    str w10, [sp, #120]             // live_db_mode

    // Re-check and mend -fsqlite-ns-gate if originally loose
    ubfx x24, x22, #0, #32
    cbz x24, 2f
    add x0, x19, x20
    ADDR x1, w_suf_gate
    mov x2, #w_suf_gate_len
    bl w_memcpy
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #112                // &cur_side_mode
    mov x3, #0
    add x4, sp, #116                // &cur_side_gid
    bl w_open_reg
    tbnz x0, #63, 2f                // absent or changed -> skip
    bl SYM(sys_close)
    mov x0, x19
    mov x1, x20
    ldr w2, [sp, #112]
    ldr w3, [sp, #116]
    ldr w4, [sp, #120]
    bl w_check_not_loose
    cmp x0, #1
    b.ne 2f                         // already mended by another process
    add x0, x19, x20
    ADDR x1, w_suf_gate
    mov x2, #w_suf_gate_len
    bl w_memcpy
    mov x0, x19
    ldr w25, [sp, #112]
    and x1, x25, #0xfc0             // mode & 0o7700
    bl SYM(sys_chmod)
    tbnz x0, #63, .Lws_drop_nm

2:  // Re-check and mend -fsqlite-ns-use if originally loose
    ubfx x24, x22, #32, #32
    cbz x24, .Lws_drop_ok
    add x0, x19, x20
    ADDR x1, w_suf_use
    mov x2, #w_suf_use_len
    bl w_memcpy
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #112                // &cur_side_mode
    mov x3, #0
    add x4, sp, #116                // &cur_side_gid
    bl w_open_reg
    tbnz x0, #63, .Lws_drop_ok
    bl SYM(sys_close)
    mov x0, x19
    mov x1, x20
    ldr w2, [sp, #112]
    ldr w3, [sp, #116]
    ldr w4, [sp, #120]
    bl w_check_not_loose
    cmp x0, #1
    b.ne .Lws_drop_ok
    add x0, x19, x20
    ADDR x1, w_suf_use
    mov x2, #w_suf_use_len
    bl w_memcpy
    mov x0, x19
    ldr w25, [sp, #112]
    and x1, x25, #0xfc0             // mode & 0o7700
    bl SYM(sys_chmod)
    tbnz x0, #63, .Lws_drop_nm

.Lws_drop_ok:
    ldr x9, [sp, #104]
    cbz x9, .Lws_ok
    add x0, sp, #128
    bl SYM(hold_drop)
.Lws_ok:
    mov x0, #0
    b .Lws_ret

.Lws_drop_nm:
    ldr x9, [sp, #104]
    cbz x9, .Lws_nm
    add x0, sp, #128
    bl SYM(hold_drop)
    b .Lws_nm
.Lws_restore_nm:
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #80]
    str x10, [x9, #CTX_OUT_LEN]
    ldp x11, x12, [sp, #88]
    stp x11, x12, [x9, #CTX_NOTE]
.Lws_nm:
    mov x0, #NOT_MINE
.Lws_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + H_SIZE + STAT_STRUCT)
    ret
END(wal_settle)

// Two files can't be read at one moment. While another program writes, the -shm may be of before a commit and the -wal of behind it. `br` calls that
// a recovery that it refuses, or a busy one; we look again first, as long as somebody has the -shm open, up to two seconds
#define MOVING_MOST 2000
BSS_SYM(g_wal_moving, 8, 3)         // how often this program has looked again

// wal_open(char *db, n) -> 1 if another process has its -shm open, and we have asked less than MOVING_MOST times
.p2align 2
wal_open:
#ifdef OS_WIN
    mov x0, #0                      // the engine has its index in memory there
    ret
#else
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x9, SYM(g_wal_moving)
    ldr x9, [x9]
    mov x10, #MOVING_MOST
    cmp x9, x10
    b.hs 8f
    mov x19, x0
    mov x20, x1
    cbz x19, 8f
    add x0, x1, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl w_memcpy
    add x0, x21, x20
    ADDR x1, w_suf_shm
    mov x2, #w_suf_shm_len
    bl w_memcpy
    mov x0, x21
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    mov x1, #F_WRLCK
    mov x2, #128                    // whoever has it open keeps this byte
    mov x3, #1
    bl SYM(sys_range_taken)
    cmp x0, #0
    cset x20, gt
    mov x0, x19
    bl SYM(sys_close)
    mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
#endif

FN(wal_moving)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl wal_open
    cbz x0, 9f
    ADDR x0, SYM(g_wal_moving)
    ldr x9, [x0]
    add x9, x9, #1
    str x9, [x0]
    mov x1, #8
    bl SYM(run_keep)
    mov x0, #1
    bl SYM(sys_sleep)
    mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(wal_moving)

// int64_t wal_take(int64_t fd, uint64_t n): the first n bytes of the file, in new memory, and closes it. Their address, or NOT_MINE if it is
// shorter. A -wal, a -shm or a certificate is never mapped: a checkpoint by somebody else makes it shorter, and then the bytes behind the
// new end of a map are a SIGBUS.
FN(wal_take)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, #0
1:  mov x0, x19
    add x1, x21, x22
    sub x2, x20, x22
    bl SYM(sys_read)
    cmp x0, #0
    b.le 2f
    add x22, x22, x0
    cmp x22, x20
    b.lo 1b
2:  mov x0, x19
    bl SYM(sys_close)
    cmp x22, x20
    mov x9, #NOT_MINE
    csel x0, x21, x9, eq
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(wal_take)

// ============================================================================
// int64_t wal_load(DB *db, uint8_t *pbuf, uint64_t plen, uint32_t main_mode)
// Validates -journal, -fsqlite-ns-gate, -fsqlite-ns-use; opens/maps -wal and -shm;
// validates WAL/SHM headers and builds committed frame lookup table in db->wal_table;
// diagnoses exact WAL/SHM/preflight refusals into CTX_FAULT via refuse.S & errors.S.
// Returns 0 on success, NOT_MINE (-1) otherwise.
// ============================================================================
FN(wal_load)
    stp x29, x30, [sp, #-(192 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    //   [sp, #96]:  u32 main_mode
    //   [sp, #100]: u32 side_mode
    //   [sp, #104]: u32 side_gid
    //   [sp, #108]: u32 big (0 or 1)
    //   [sp, #112]: i64 tmp_size
    //   [sp, #120]: u64 call_mode (WM_*)
    //   [sp, #128]: u64 wal_salts (8 bytes)
    //   [sp, #136]: u64 saved_pbuf
    //   [sp, #144]: u64 saved_plen
    //   [sp, #152..167]: STR scratch (for formatted messages)
    //   [sp, #168]: u32 saved_wal_ver, [sp, #172]: u32 hdr_sum_ok / has_shm (bit 0=hdr_sum_ok, bit 1=has_shm)
    //   [sp, #176]: u32 loose_gate_mode (0 if not loose), [sp, #180]: u32 loose_use_mode (0 if not loose)
    //   [sp, #192..]: STAT_STRUCT
    mov x19, x0                     // DB *db
    mov x20, x1                     // pbuf
    mov x21, x2                     // plen
    str w3, [sp, #96]               // main_mode
    str x20, [sp, #136]             // saved_pbuf
    str x21, [sp, #144]             // saved_plen
    str wzr, [sp, #172]             // clear flags (hdr_sum_ok=0, has_shm=0)
    str xzr, [sp, #176]             // clear loose_gate_mode & loose_use_mode

    // Guard 0: if a fault was already kept earlier in this process, fail fast without double-warning!
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .Lwl_nm

    // 0. Determine caller mode (no-db, sync --status, is_fixed, read_only, can_recover_private, already_locked)
    bl w_call_mode
    str x0, [sp, #120]
    ADDR x9, SYM(g_wal_cur)
    stp x20, x21, [x9, #0]
    str x0, [x9, #16]

    // Guard 1: main DB header invalid or < 100 bytes (DB_PAGE_SIZE == 0) -> diagnose WAL/SHM/header refusals only!
    ldr x9, [x19, #DB_PAGE_SIZE]
    cbnz x9, .Lwl_journal
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [sp, #120]
    mov x4, #1                      // allow_no_wal_err = 1 (called after setup.S checks)
    bl w_refuse_no_header
    b .Lwl_nm

.Lwl_journal:
    // 1. Check -journal: absent, dangling symlink (-ENOENT), FIFO (treated as empty, store.rt:196),
    //    or 0-byte regular file. If 1..7-byte regular file with any nonzero byte -> rollback journal truncated magic refusal (conflict.rt:696-736).
    add x0, x20, x21
    ADDR x1, w_suf_journal
    mov x2, #w_suf_journal_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .Lwl_ns_gate
    tbnz x0, #63, .Lwl_nm
    mov x22, x0                     // fd
    add x1, sp, #192
    bl SYM(sys_fstat)
    tbnz x0, #63, 71f
    add x9, sp, #192
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFIFO
    b.eq 70f                        // FIFO treated as empty!
    cmp w10, #W_S_IFREG
    b.ne 71f
    ldr x23, [x9, #STAT_SIZE_OFF]
    cbz x23, 70f                    // empty journal -> ok
    cmp x23, #8
    b.hs 71f                        // >= 8 bytes -> NOT_MINE
    // 1..7 bytes: read into [sp, #152] and check if any byte is nonzero
    mov x0, x22
    add x1, sp, #152
    mov x2, x23
    bl SYM(sys_read)
    mov x24, x0                     // nread
    mov x0, x22
    bl SYM(sys_close)
    cmp x24, x23
    b.ne .Lwl_nm
    mov x9, #0
    add x10, sp, #152
72: cmp x9, x23
    b.hs .Lwl_nm                    // all zeros -> NOT_MINE
    ldrb w11, [x10, x9]
    cbnz w11, 73f
    add x9, x9, #1
    b 72b
73: // Nonzero truncated rollback journal magic! Emit via w_emit_refused(REFUSE_KIND_DB)
    ADDR x9, SYM(g_ctx)
    ldr x24, [x9, #CTX_OUT_LEN]
    ADDR x0, w_s_jrn_trunc1
    mov x1, #w_s_jrn_trunc1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, w_s_jrn_trunc2
    mov x1, #w_s_jrn_trunc2_len
    bl SYM(out_bytes)
    mov x0, x24
    add x1, sp, #152
    bl SYM(out_taken)
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    mov x3, #REFUSE_KIND_DB
    add x4, sp, #152
    bl w_emit_refused
    b .Lwl_nm
70: mov x0, x22
    bl SYM(sys_close)
    b .Lwl_ns_gate
71: mov x0, x22
    bl SYM(sys_close)
    b .Lwl_nm

.Lwl_ns_gate:
    // 2. Check -fsqlite-ns-gate: absent, or regular nlink==1 O_RDWR file; record mode if looser than main DB
    add x0, x20, x21
    ADDR x1, w_suf_gate
    mov x2, #w_suf_gate_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #100                // &side_mode
    add x3, sp, #112                // &tmp_size
    add x4, sp, #104                // &side_gid
    bl w_open_reg
    cmn x0, #AT_ENOENT
    b.eq .Lwl_ns_use
    tbnz x0, #63, .Lwl_nm
    bl SYM(sys_close)
    mov x0, x20
    mov x1, x21
    ldr w2, [sp, #100]
    ldr w3, [sp, #104]
    ldr w4, [sp, #96]
    bl w_check_not_loose
    tbnz x0, #63, .Lwl_nm
    cbz x0, .Lwl_ns_use
    ldr w9, [sp, #100]
    str w9, [sp, #176]              // save loose gate_mode for .Lwl_ok

.Lwl_ns_use:
    // 3. Check -fsqlite-ns-use: absent, or regular nlink==1 O_RDWR file <= 40 bytes; record mode if looser than main DB
    add x0, x20, x21
    ADDR x1, w_suf_use
    mov x2, #w_suf_use_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #100
    add x3, sp, #112
    add x4, sp, #104
    bl w_open_reg
    cmn x0, #AT_ENOENT
    b.eq .Lwl_open_shm
    tbnz x0, #63, .Lwl_nm
    bl SYM(sys_close)
    ldr x0, [sp, #112]
    cmp x0, #40
    b.hi .Lwl_nm
    mov x0, x20
    mov x1, x21
    ldr w2, [sp, #100]
    ldr w3, [sp, #104]
    ldr w4, [sp, #96]
    bl w_check_not_loose
    tbnz x0, #63, .Lwl_nm
    cbz x0, .Lwl_open_shm
    ldr w9, [sp, #100]
    str w9, [sp, #180]              // save loose use_mode for .Lwl_ok

.Lwl_open_shm:
    // 4. Open & read -shm, before the -wal, so that every frame that it names is there (optional; regular nlink==1 O_RDWR|O_NOFOLLOW; of any size)
    add x0, x20, x21
    ADDR x1, w_suf_shm
    mov x2, #w_suf_shm_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #100
    add x3, sp, #112
    mov x4, #0
    ldr x9, [sp, #120]
    tst x9, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    cset x5, ne
    bl w_open_named
    cmn x0, #AT_ENOENT
    b.eq .Lwl_open_wal
    tbnz x0, #63, .Lwl_nm
    mov x22, x0
    // Mark has_shm (bit 1 of [sp, #172]) even when shm_size == 0!
    mov w9, #2
    str w9, [sp, #172]
#ifdef OS_WIN
    b 51f                           // the engine's index is in its memory there, made from the WAL
#endif
    ldr x23, [sp, #112]             // shm_size
    cbz x23, 51f
    mov x0, x22
    mov x1, x23
    bl SYM(wal_take)
    mov x24, x0
    tbnz x24, #63, .Lwl_nm
    stp x24, x23, [x19, #DB_SHM]
    b .Lwl_open_wal
51: mov x0, x22
    bl SYM(sys_close)

.Lwl_open_wal:
    // 5. Open & read -wal (optional; regular nlink==1 O_RDONLY|O_NOFOLLOW).
    //    Where -shm is sound (identical 48B copies, ver==3007000, isInit==1, valid checksum,
    //    shm_ps==db->page_size, last>=done) and max(64, 32+last*(24+ps)) < wal_file_size,
    //    read only those bytes (never mapping -wal). If the 32B WAL header disagrees with -shm
    //    (stale/diagnostic WAL), re-open and read the whole -wal so diagnosis sees every byte.
    add x0, x20, x21
    ADDR x1, w_suf_wal
    mov x2, #w_suf_wal_len
    bl w_memcpy
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    ldr x9, [sp, #120]              // call_mode: observational_startup (sync --status or fixed read-only) follows -wal symlinks iff -shm exists
    tbz x9, #0, 403f                // WM_NO_DB: the engine follows a link where there is an index, and a pipe is no WAL for it
    ldr w10, [sp, #172]
    tbz w10, #1, 405f
    mov x0, x20
    add x1, sp, #192
    bl SYM(sys_stat)
    tbnz x0, #63, 4045f
    add x9, sp, #192
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #S_IFIFO
    b.eq .Lwl_resolve
    b 4045f
403: tbnz x9, #1, 404f              // WM_IS_STATUS -> observational_startup
    and x10, x9, #(WM_IS_FIXED | WM_READ_ONLY)
    cmp x10, #(WM_IS_FIXED | WM_READ_ONLY)
    b.ne 405f
404: // br sqlite.rs::missing_read_only_wal_index: if -shm is absent, StableSchemaSource::open_optional rejects non-regular/symlink -wal!
    ldr w9, [sp, #172]
    tbnz w9, #1, 4045f              // has_shm == 1 -> follow -wal symlink
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #192
    bl SYM(sys_statat)
    tbnz x0, #63, 4042f             // ENOENT -> absent WAL
    add x9, sp, #192
    W_LOAD_MODE w10, x9
    and w10, w10, #W_S_IFMT
    cmp w10, #W_S_IFREG
    b.eq 4042f
    ADDR x9, w_s_pf_wal_nr
    mov x10, #w_s_pf_wal_nr_len
    stp x9, x10, [sp, #152]
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    mov x3, #REFUSE_KIND_CONFLICT
    add x4, sp, #152
    bl w_emit_refused
    b .Lwl_nm
4042: mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    b 405f
4045: mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
405: add x2, sp, #100
    add x3, sp, #112
    mov x4, #0
    ldr x9, [sp, #120]              // br refuses to write beside a WAL with a second name, and does so before this
    tst x9, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    cset x5, ne
    bl w_open_named
    cmn x0, #AT_ENOENT
    b.eq .Lwl_resolve
    tbnz x0, #63, .Lwl_nm
    mov x22, x0                     // fd
    ldr x23, [sp, #112]             // wal_file_size
    cbz x23, 41f
    mov x25, x23                    // x25 = bytes to read (default: full wal_file_size)
    cmp x23, #64
    b.ls 42f
    ldp x27, x28, [x19, #DB_SHM]
    cbz x27, 42f
    cmp x28, #W_SHM_MIN_SZ
    b.lo 42f
    mov x0, x27
    add x1, x27, #48
    mov x2, #48
    bl w_mem_eq
    cbz x0, 42f
    ldr w9, [x27, #0]
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16        // 3007000
    cmp w9, w10
    b.ne 42f
    ldrb w9, [x27, #12]             // isInit
    cmp w9, #1
    b.ne 42f
    ldrh w9, [x27, #14]             // shm_ps (1 -> 65536)
    mov w10, #65536
    cmp w9, #1
    csel w9, w10, w9, eq
    ldr w10, [x19, #DB_PAGE_SIZE]
    cmp w9, w10
    b.ne 42f
    ldr w26, [x27, #16]             // x26 = last (zero-extended u32)
    ldr w9, [x27, #96]              // done
    cmp w26, w9
    b.lo 42f
    mov x0, x27
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x27, #40]
    ldr w3, [x27, #44]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 42f
    ldr x10, [x19, #DB_PAGE_SIZE]
    add x10, x10, #24               // frame_len
    mul x11, x26, x10
    add x11, x11, #W_WAL_HDR_SZ
    mov x12, #64
    cmp x11, x12
    csel x11, x12, x11, lo
    cmp x11, x23
    b.hs 42f
    mov x25, x11                    // bounded need (< wal_file_size)

42: mov x0, x22
    mov x1, x25
    bl SYM(wal_take)
    mov x24, x0
    tbnz x24, #63, .Lwl_nm
    cmp x25, x23
    b.eq 44f
    // Bounded read succeeded: verify 32B WAL header matches -shm (magic/big, ver, ps, salts, csum).
    // If any check fails, re-open and read full -wal so stale-index/recovery diagnosis has every byte.
    ldr w9, [x24, #0]
    rev w9, w9
    mov w10, #0x0682
    movk w10, #0x377f, lsl #16
    mov w26, #0
    cmp w9, w10
    b.eq 421f
    add w10, w10, #1
    cmp w9, w10
    b.ne 43f
    mov w26, #1
421: ldrb w9, [x27, #13]            // shm_big
    cmp w9, w26
    b.ne 43f
    ldr w9, [x24, #4]
    rev w9, w9
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 43f
    ldr w9, [x24, #8]
    rev w9, w9
    ldr w10, [x19, #DB_PAGE_SIZE]
    cmp w9, w10
    b.ne 43f
    ldr x9, [x24, #16]              // wal_salts
    ldr x10, [x27, #32]             // shm_salts
    cmp x9, x10
    b.ne 43f
    mov x0, x24
    mov x1, #24
    mov w2, w26
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x24, #24]
    rev w2, w2
    ldr w3, [x24, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.eq 44f
43: // Header disagreed with -shm: re-open and read full -wal for diagnosis/recovery
    mov x0, x20
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    ldr x9, [sp, #120]
    tbz x9, #0, 433f
    ldr w10, [sp, #172]
    tbnz w10, #1, 434f
    b 435f
433: tbnz x9, #1, 434f
    and x10, x9, #(WM_IS_FIXED | WM_READ_ONLY)
    cmp x10, #(WM_IS_FIXED | WM_READ_ONLY)
    b.ne 435f
434: NUMBER w1, (O_RDONLY | O_NONBLOCK)
435: add x2, sp, #100
    add x3, sp, #112
    mov x4, #0
    ldr x9, [sp, #120]
    tst x9, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    cset x5, ne
    bl w_open_named
    tbnz x0, #63, .Lwl_nm
    mov x22, x0
    ldr x25, [sp, #112]
    cbz x25, 41f
    mov x0, x22
    mov x1, x25
    bl SYM(wal_take)
    mov x24, x0
    tbnz x24, #63, .Lwl_nm
44: stp x24, x25, [x19, #DB_WAL]
    b .Lwl_resolve
41: mov x0, x22
    bl SYM(sys_close)

    // ========================================================================
    // 6. WAL + SHM resolution + exact Step 3 refusals
    // Registers from here:
    //   x19 = DB *db
    //   x23 = db->page_size
    //   x24 = db->main_pages (in_file)
    //   x25 = wal.p,  x26 = wal.n
    //   x27 = shm.p,  x28 = shm.n
    //   [sp, #136] = saved_pbuf, [sp, #144] = saved_plen
    // ========================================================================
.Lwl_resolve:
    ldr x23, [x19, #DB_PAGE_SIZE]
    ldr x24, [x19, #DB_MAIN_PAGES]
    ldp x25, x26, [x19, #DB_WAL]
    ldp x27, x28, [x19, #DB_SHM]

    cmp x26, #W_WAL_HDR_SZ
    b.hs .Lwl_has_hdr

    // ---- Case A: wal.n < 32 ----
    cbz x26, .Lwl_empty_wal
    // 1..31 bytes: a torn one is no WAL for the engine. br moves it away only when it starts, and only in the command's own tracker (recover_startup)
    ldr x9, [sp, #120]
    mov x10, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    tst x9, x10
    b.ne .Lwl_ok
    bl w_concurrent_busy            // somebody may be writing its header just now
    cbnz x0, .Lwl_nm
    ldr x9, [x19, #DB_MAIN]
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19                    // beside an older schema: heal.S
    b.ne .Lwl_nm
    b .Lwl_ok

.Lwl_empty_wal:
    // wal.n == 0 (absent or empty WAL):
    // Short/broken -shm is fine! Only fail if !read_only && is_done_beyond(shm) (shm.n >= 100 && last < done).
    cbz x27, .Lwl_ok
    cmp x28, #100
    b.lo .Lwl_ok
    ldr w9, [x27, #16]              // last
    ldr w10, [x27, #96]             // done
    cmp w9, w10
    b.hs .Lwl_ok
    // is_done_beyond is TRUE!
    ldr x9, [sp, #120]              // call_mode
    tbz x9, #3, .Lwl_ref_empty_done // !WM_READ_ONLY -> unwrapped busy recovery!
    ldr w10, [x19, #DB_FLAGS]
    orr w10, w10, #DBF_EMPTY_DONE_BEYOND
    str w10, [x19, #DB_FLAGS]
    ADDR x10, SYM(g_wal_ro_lenient)
    mov x11, #1
    str x11, [x10]
    b .Lwl_ok
.Lwl_ref_empty_done:
    // Unwrapped DATABASE_ERROR busy recovery (schema-19 only; matches all 14 *_wal_{gone,empty}_index_done* cases)
    ldr x9, [x19, #DB_MAIN]
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19
    b.ne .Lwl_nm
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    bl w_emit_direct_busy
    b .Lwl_nm

    // ---- Case B: wal.n >= 32 ----
.Lwl_has_hdr:
    // Parse WAL header in conflict.rt::scan_wal_preflight exact order: magic -> version -> wal_ps -> checksum
    ldr w0, [x25, #0]
    rev w0, w0                      // magic
    mov w1, #0x0682
    movk w1, #0x377f, lsl #16
    mov w21, #0                     // w21 = big (0 or 1)
    cmp w0, w1
    b.eq 601f
    add w1, w1, #1                  // 0x377f0683
    cmp w0, w1
    b.ne .Lwl_bad_magic
    mov w21, #1
601:
    str w21, [sp, #108]             // save big
    // Compute WAL header checksum over wal[0..24] now (needed for both version and checksum checks!)
    mov x0, x25
    mov x1, #24
    mov w2, w21
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x25, #24]
    rev w2, w2
    ldr w3, [x25, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    cset w9, eq
    ldr w10, [sp, #172]             // preserve bit 1 (has_shm)
    bic w10, w10, #1
    orr w10, w10, w9
    str w10, [sp, #172]             // bit 0 = hdr_sum_ok, bit 1 = has_shm
    // Save running WAL header sum (s0=w2, s1=w3) in x22 (lo32=s0, hi32=s1)
    mov x22, #0
    bfi x22, x2, #0, #32
    bfi x22, x3, #32, #32

    // Check WAL format version == 3007000
    ldr w0, [x25, #4]
    rev w0, w0
    str w0, [sp, #168]              // saved_wal_ver
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16
    cmp w0, w1
    b.ne .Lwl_bad_version

    // Check WAL page size: 512 <= wps <= 65536 and power of 2
    ldr w20, [x25, #8]
    rev w20, w20                    // w20 = wps
    cmp w20, #512
    b.lo .Lwl_bad_ps
    mov w9, #65536
    cmp w20, w9
    b.hi .Lwl_bad_ps
    sub w9, w20, #1
    tst w20, w9
    b.ne .Lwl_bad_ps

    // Check header checksum (bit 0 of [sp, #172])
    ldr w9, [sp, #172]
    tbz w9, #0, .Lwl_bad_csum
    b 603f

.Lwl_bad_magic:
    mov w20, w0                     // bad magic value
    ldr x9, [sp, #120]
    mov w0, #WPF_MAGIC
    mov w1, w20
    tbnz x9, #3, .Lwl_ignore_wal    // WM_READ_ONLY -> ignore WAL (Step 1)
    b .Lwl_ref_preflight

.Lwl_bad_version:
    // If WAL header checksum is VALID (e.g. *_wal_right_version*): ALWAYS refuse via open_refused!
    ldr w9, [sp, #172]
    tbz w9, #0, 6021f
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    ldr w3, [sp, #168]
    bl w_emit_wal_ver_err
    b .Lwl_nm
6021:
    // Checksum invalid + bad version: read-only ignores WAL; writable emits preflight conflict!
    ldr x9, [sp, #120]
    mov w0, #WPF_VERSION
    ldr w1, [sp, #168]
    tbnz x9, #3, .Lwl_ignore_wal
    b .Lwl_ref_preflight

.Lwl_bad_ps:
    ldr x9, [sp, #120]
    mov w0, #WPF_PAGESIZE
    mov w1, w20
    tbnz x9, #3, .Lwl_ignore_wal
    b .Lwl_ref_preflight

.Lwl_bad_csum:
    ldr x9, [sp, #120]
    mov w0, #WPF_CHECKSUM
    mov w1, #0
    tbnz x9, #3, .Lwl_ignore_wal
    b .Lwl_ref_preflight

.Lwl_ignore_wal:                    // w0 = WPF_*, w1 = the value that is wrong
    ldr w9, [sp, #172]
    tbnz w9, #1, 6022f
    // no -shm: br makes an index in memory, and says what is wrong. Only if the engine's own files name another database can't it open this one at all
    stp w0, w1, [sp, #152]
    ldp x0, x1, [sp, #136]
    bl SYM(recover_ours)
    ldp w10, w11, [sp, #152]
    ldr x9, [sp, #120]
    cbnz x0, 6023f
    tbnz x9, #0, .Lwl_ref_nodb_noshm
    cmp w10, #WPF_MAGIC
    b.eq .Lwl_ref_nodb_noshm
    b 6022f
6023:
    ldr x9, [x19, #DB_MAIN]
    ldrb w12, [x9, #18]             // write_ver
    ldrb w13, [x9, #19]             // read_ver
    cmp w12, w13
    b.ne .Lwl_nm
    sub w12, w12, #1
    cmp w12, #1
    b.hi .Lwl_nm
    mov w0, w10
    mov w1, w11
    add x2, sp, #152
    bl w_format_preflight
6024:                               // [sp, #152]: what br says
    ldp x0, x1, [sp, #136]
    ldr x2, [sp, #120]
    tbnz x2, #0, 6025f
    mov x0, #0
    mov x1, #(REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY)
    add x2, sp, #152
    bl SYM(open_refused)
    ldp x0, x1, [sp, #136]
    ldr x2, [sp, #120]
    ldp x3, x4, [sp, #152]
    bl w_emit_direct_conflict
    b .Lwl_nm
6025:
    mov x3, #REFUSE_KIND_CONFLICT
    add x4, sp, #152
    bl w_emit_refused
    b .Lwl_nm
6022:
    ldr w10, [x19, #DB_FLAGS]
    orr w10, w10, #DBF_IGNORED_WAL
    str w10, [x19, #DB_FLAGS]
    ADDR x10, SYM(g_wal_ro_lenient)
    mov x11, #1
    str x11, [x10]
    b .Lwl_ok

.Lwl_ref_preflight:
    // Before emitting preflight conflict: skip if --no-db or if main DB header write/read versions are incompatible
    ldr x9, [sp, #120]
    tbnz x9, #0, .Lwl_nm            // WM_NO_DB
    ldr x9, [x19, #DB_MAIN]
    ldrb w10, [x9, #18]             // write_ver
    ldrb w11, [x9, #19]             // read_ver
    cmp w10, w11
    b.ne .Lwl_nm
    cmp w10, #1
    b.eq 6025f
    cmp w10, #2
    b.ne .Lwl_nm
6025:
    add x2, sp, #152
    bl w_format_preflight
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    ldp x3, x4, [sp, #152]
    bl w_emit_direct_conflict
    b .Lwl_nm

603:
    // Valid WAL header (magic, version 3007000, valid power-of-2 wps, valid header checksum).
    // Check if wal_ps != db->page_size (conflict.rt:998-1006, 1540-1548)!
    uxtw x20, w20                   // x20 = wal_ps
    cmp x20, x23
    b.eq .Lwl_ps_match

    // wal_ps != db->page_size! Determine if shm is Absent or StaleIndex (against wal_ps)
    ldr w9, [sp, #172]
    tbz w9, #1, 604f                // has_shm == 0 -> Absent -> stale/absent branch
    cmp x28, #96
    b.lo 605f                       // BusyRecovery (0..32767B SHM, not Absent/StaleIndex) -> WAL page size mismatch!
    mov x0, x27
    mov x1, x28
    mov x2, x25
    mov x3, x26
    mov x4, x20                     // wal_ps
    ldr w5, [sp, #108]
    bl w_is_stale_index
    cbz x0, 605f                    // Not stale -> WAL page size mismatch!

604: // wal_ps != db_ps && shm in {Absent, StaleIndex}:
    ldr x9, [sp, #120]
    mov x10, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    tst x9, x10
    b.ne 605f                       // --no-db / sync --status / fixed read-only -> WAL page size mismatch!
    cmp x26, #W_WAL_HDR_SZ
    b.ne 6045f
    // wal_len == 32 -> private-recovery WAL page size conflict (14 PRIV_REC_PS cases)
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    bl w_emit_priv_rec_ps
    b .Lwl_nm
6045:
    // wal_len > 32 -> ENGINE_RECOVERY_REFUSED_MSG!
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    ADDR x3, w_s_eng_refused
    mov x4, #w_s_eng_refused_len
    bl w_emit_direct_conflict
    b .Lwl_nm

605: // Emit "Database error: WAL file is corrupt: WAL page size W does not match database page size D" via open_refused!
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    mov x3, x20                     // wal_ps
    mov x4, x23                     // db_ps
    bl w_emit_wal_ps_err
    b .Lwl_nm

.Lwl_ps_match:
    // Check SHM presence (bit 1 of [sp, #172] distinguishes 0-byte SHM from absent SHM!)
    ldr w9, [sp, #172]
    tbnz w9, #1, .Lwl_has_shm
    // No -shm beside wal.n >= 32:
    cmp x26, #W_WAL_HDR_SZ
    b.ne 6056f
    ADDR x9, SYM(g_rc_mended)       // recover_startup has found this index lost, and br has made it anew
    ldr x9, [x9]
    cbnz x9, .Lwl_ok
6056:
    ldr x0, [sp, #136]              // unless the engine's own files name another database, it reads the frames into an index in memory
    ldr x1, [sp, #144]
    bl SYM(recover_ours)
    ldr x9, [sp, #120]
    cbz x0, 6054f
    mov x10, #(WM_NO_DB | WM_IS_STATUS | WM_IS_FIXED)
    tst x9, x10
    b.eq 6054f
    ldr x10, [x19, #DB_MAIN]
    ldr w11, [x10, #60]
    rev w11, w11
    cmp w11, #19
    b.eq 606f
    b.hi 6054f
    tbnz x9, #0, 6061f
6054:
    tbnz x9, #0, .Lwl_ref_nodb_noshm    // WM_NO_DB -> "unable to open database file: '<PATH>'"
    mov x10, #(WM_IS_STATUS | WM_IS_FIXED)
    tst x9, x10
    b.eq 6055f
    // Read-only open (sync --status or --no-auto-import --no-auto-flush) with absent -shm:
    // Per br v0.7.6 / store.rt:4680-4698 + doctordb.rt:4765-4780:
    //   - aged DB (main user_version < 19): BusyRecovery + schema-unknown warning
    //   - schema-19 DB: "Database error: unable to open database file: '<PATH>'" + matching warn
    //   - future schema (> 19): defer (NOT_MINE)
    ldr x10, [x19, #DB_MAIN]
    ldr w11, [x10, #60]
    rev w11, w11
    cmp w11, #19
    b.lo .Lwl_ref_busy_unindexed
    b.eq .Lwl_ref_nodb_noshm
    b .Lwl_nm
6055:
    cmp x26, #W_WAL_HDR_SZ
    b.eq .Lwl_ok                        // wal.n == 32 && writable/normal -> 0 frames OK (Step 1)
    // wal.n > 32 && no SHM -> ENGINE_RECOVERY_REFUSED_MSG, whatever the schema: br asks this before it looks at it
    ldr x9, [x19, #DB_MAIN]
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19
    b.hi .Lwl_nm
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    ADDR x3, w_s_eng_refused
    mov x4, #w_s_eng_refused_len
    bl w_emit_direct_conflict
    b .Lwl_nm

.Lwl_ref_nodb_noshm:
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    bl w_emit_unable_open
    b .Lwl_nm

.Lwl_has_shm:
    // recover_startup has found this index lost, and br has made it anew
    cmp x26, #W_WAL_HDR_SZ
    b.ne 607f
    ADDR x9, SYM(g_rc_mended)
    ldr x9, [x9]
    cbz x9, 607f
    stp xzr, xzr, [x19, #DB_SHM]
    b .Lwl_ok
607:
#ifdef OS_WIN
    // FrankenSQLite's WindowsVfs keeps its index in memory: the committed frames are read from the WAL itself
    cmp x26, #W_WAL_HDR_SZ
    b.eq .Lwl_ok
    mov x0, x19
    mov x1, x25
    mov x2, x26
    mov x3, x23
    ldr w4, [sp, #108]
    mov x5, x22
    bl w_private_frames
    cbz x0, .Lwl_ok
    b .Lwl_ref_busy
#endif
    // Check stale index (is_stale_index)
    mov x0, x27
    mov x1, x28
    mov x2, x25
    mov x3, x26
    mov x4, x23
    ldr w5, [sp, #108]
    bl w_is_stale_index
    cbnz x0, 608f
    cmp x28, #W_SHM_MIN_SZ          // not stale: a -shm that isn't whole (0 bytes, too) -> BUSY!
    b.lo .Lwl_ref_busy
    b .Lwl_std_shm

608:
    // SHM is StaleIndex!
    ldr x9, [sp, #120]
    tbz x9, #4, .Lwl_stale_nonpriv  // WM_CAN_PRIVATE?
    // Only use private WAL snapshot recovery on schema-19 DBs (or --no-db); aged schemas fail with BUSY + schema warn!
    tbnz x9, #0, 606f
    ldr x10, [x19, #DB_MAIN]
    ldr w11, [x10, #60]
    rev w11, w11
    cmp w11, #19
    b.ne .Lwl_ref_busy_unindexed
606:
    // Try private WAL snapshot recovery (Step 1)
    mov x0, x19
    mov x1, x25
    mov x2, x26
    mov x3, x23
    ldr w4, [sp, #108]
    mov x5, x22
    bl w_private_frames
    cbz x0, .Lwl_ok
    // Private recovery failed!
    ldr w10, [sp, #172]
    tbz w10, #1, 6061f              // no -shm at all: it says why
    ldr x9, [sp, #120]
    tbz x9, #0, .Lwl_ref_busy_unindexed // sync --status / fixed read-only -> BUSY (with schema warn if aged!)
6061:
    // --no-db stale-SHM private recovery failure: validate_wal_frames_for_recovery, else BUSY!
    cmp x26, #W_WAL_HDR_SZ
    b.ls .Lwl_ref_busy
    mov x0, x25
    mov x1, x26
    mov x2, x23
    ldr w3, [sp, #108]
    mov x4, x22
    add x5, sp, #152
    bl w_validate_wal_frames_for_recovery
    cbz x0, .Lwl_ref_busy
    ldp x9, x10, [sp, #152]         // "Sync conflict: " stands in front of it, and will again
    ldrb w11, [x9]
    cmp w11, #'S'
    b.ne 6024b
    add x9, x9, #15
    sub x10, x10, #15
    stp x9, x10, [sp, #152]
    b 6024b

.Lwl_stale_nonpriv:
    // !WM_CAN_PRIVATE && StaleIndex:
    // If wal.n > 32 -> ENGINE_RECOVERY_REFUSED_MSG!
    cmp x26, #W_WAL_HDR_SZ
    b.hi .Lwl_stale_eng_refused
    // wal.n == 32 && !WM_CAN_PRIVATE && StaleIndex (wal_index_needs_recovery_diag == true):
    // Per br v0.7.6 schema_migration.rs::recover_engine_admission_with_complete_backup
    // (doctordb.rt:4419-4430): if main schema <= 19, SHM is NOT poisoned (ver==3007000,
    // isInit<=1, valid header checksum over 0..40) and is_done_beyond (mxFrame < nBackfill),
    // emit private-recovery wrapped BusyRecovery with NO stderr warning!
    ldr x9, [x19, #DB_MAIN]
    ldr w10, [x9, #60]
    rev w10, w10
    cmp w10, #19
    b.hi .Lwl_nm
    cmp x28, #100
    b.lo .Lwl_std_shm
    ldr w0, [x27, #0]
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16
    cmp w0, w1
    b.ne .Lwl_std_shm
    ldrb w0, [x27, #12]
    cmp w0, #1
    b.hi .Lwl_std_shm
    mov x0, x27
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x27, #40]
    ldr w3, [x27, #44]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne .Lwl_std_shm
    ldr w0, [x27, #16]              // mxFrame (last)
    ldr w1, [x27, #96]              // nBackfill (done)
    cmp w0, w1
    b.hs .Lwl_std_shm
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    bl w_emit_priv_rec_busy
    b .Lwl_nm
.Lwl_stale_eng_refused:
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    ADDR x3, w_s_eng_refused
    mov x4, #w_s_eng_refused_len
    bl w_emit_direct_conflict
    b .Lwl_nm

.Lwl_std_shm:
    // Standard SHM path (store.rt:696-740):
    // 1. Copy 1 == Copy 2 (48 bytes)
    mov x0, x27
    add x1, x27, #48
    mov x2, #48
    bl w_mem_eq
    cbz x0, .Lwl_ref_busy

    // 2. Blank SHM header (all 48 bytes 0): allowed iff wal.n == 32
    mov x0, #0
    mov x1, #0
610:
    ldr x2, [x27, x1]
    orr x0, x0, x2
    add x1, x1, #8
    cmp x1, #48
    b.lo 610b
    cbnz x0, 611f
    cmp x26, #W_WAL_HDR_SZ
    b.eq .Lwl_ok
    b .Lwl_ref_busy

611:
    // 3. Validate SHM header: ver==3007000, isInit<=1, checksum ok, last >= done
    ldr w0, [x27, #0]
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16
    cmp w0, w1
    b.ne .Lwl_ref_busy
    ldrb w0, [x27, #12]
    cmp w0, #1
    b.hi .Lwl_ref_busy
    mov x0, x27
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    ldr w2, [x27, #40]
    ldr w3, [x27, #44]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne .Lwl_ref_busy
    ldr w20, [x27, #16]             // w20 = last (mxFrame)
    ldr w0, [x27, #96]              // done (nBackfill)
    cmp w20, w0
    b.lo .Lwl_ref_busy

    // 4. If last == 0: check !is_wal_lost (unless --no-db), then 0 frames!
    cbnz w20, 620f
    ldr x9, [sp, #120]
    tbnz x9, #0, .Lwl_ok            // WM_NO_DB skips is_wal_lost
    mov x0, x27
    mov x1, x28
    mov x2, x25
    mov x3, x26
    mov x4, x23
    ldr w5, [sp, #108]
    bl w_is_wal_lost
    cbnz x0, .Lwl_ref_busy
    b .Lwl_ok

620:
    // 5. last > 0: check 5 reader marks at shm[100..120]
    // Slot 0 (offset 100): must be unused or <= last
    ldr w1, [x27, #100]
    cmn w1, #1
    b.eq 6205f
    cmp w20, w1
    b.lo .Lwl_nm
6205:
    // Slots 1..4 (offsets 104, 108, 112, 116): stale mark > last -> "attempt to write a readonly database" (conflict/sqlite.rt:1663)!
    mov x0, #104
621:
    ldr w1, [x27, x0]
    cmn w1, #1                      // == 0xFFFFFFFF -> unused
    b.eq 622f
    cmp w20, w1
    b.lo .Lwl_ref_ro_db
622:
    add x0, x0, #4
    cmp x0, #120
    b.lo 621b

    // 6. If wal.n == 32 (header only): 0 committed frames! (store.rt:719)
    cmp x26, #W_WAL_HDR_SZ
    b.eq .Lwl_ok

    // 7. wal.n > 32 && last > 0: require isInit == 1 && is_header_of(shm, wal)
    ldrb w0, [x27, #12]
    cmp w0, #1
    b.ne .Lwl_ref_busy
    mov x0, x27
    mov x1, x25
    mov x2, x23
    ldr w3, [sp, #108]
    bl w_is_header_of
    cbz x0, .Lwl_ref_busy

    // 8. Check WAL holds `last` frames: 32 + last * (24 + ps) <= wal.n
    uxtw x20, w20                   // x20 = last
    add x0, x23, #24
    mul x1, x20, x0
    add x1, x1, #W_WAL_HDR_SZ
    cmp x1, x26
    b.hi .Lwl_ref_busy

    // 9. Expected page_count after commit: nPage = le32(shm, 20)
    ldr w0, [x27, #20]
    cbz w0, .Lwl_ref_busy
    lsr x1, x0, #27                 // it may name more than the file and the frames hold: a free page is never written
    cbnz x1, .Lwl_nm
    str x0, [x19, #DB_PAGE_COUNT]

    // Allocate wal_table[(nPage + 1) * 8] in arena
    add x0, x0, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x19, #DB_WAL_TABLE]
    ldr w1, [x19, #DB_FLAGS]
    orr w1, w1, #DBF_HAS_WAL
    str w1, [x19, #DB_FLAGS]

    // 10. Walk `last` committed frames, verifying salts & cumulative checksum
    mov x21, x0                     // wal_table
    ldr x9, [x25, #16]
    str x9, [sp, #128]              // wal header salts
    add x25, x25, #W_WAL_HDR_SZ     // cur_frame_ptr
    mov x28, #0                     // after = 0

630:
    ldr w0, [x25, #0]
    rev w0, w0                      // pgno
    cbz w0, .Lwl_ref_busy
    ldr w28, [x25, #4]
    rev w28, w28                    // after
    ldr x1, [x25, #8]
    ldr x2, [sp, #128]
    cmp x1, x2
    b.ne .Lwl_ref_busy
    // Checksum frame header[0..8] then frame data[24..24+ps]
    stp x0, xzr, [sp, #-16]!
    mov x0, x25
    mov x1, #8
    ldr w2, [sp, #(108 + 16)]       // big
    ubfx x3, x22, #0, #32
    ubfx x4, x22, #32, #32
    bl w_wal_checksum
    mov w3, w0
    mov w4, w1
    add x0, x25, #24
    mov x1, x23
    ldr w2, [sp, #(108 + 16)]       // big
    bl w_wal_checksum
    ldr w2, [x25, #16]
    rev w2, w2
    ldr w3, [x25, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 639f
    bfi x22, x0, #0, #32
    bfi x22, x1, #32, #32
    ldp x0, xzr, [sp], #16          // restore pgno
    cmp x0, x24
    csel x24, x0, x24, hi           // highest = max(highest, pgno)
    ldr x1, [x19, #DB_PAGE_COUNT]
    cmp x0, x1
    b.hi 631f
    add x2, x25, #24
    str x2, [x21, x0, lsl #3]
631:
    add x25, x25, #24
    add x25, x25, x23
    subs x20, x20, #1
    b.ne 630b

    // End of frames: after == nPage && nPage <= highest && final_sum == shm[24..32]
    ldr x1, [x19, #DB_PAGE_COUNT]
    cmp x28, x1
    b.ne .Lwl_ref_busy
    cmp x1, x24
    b.ls 632f
    ldr x9, [x19, #DB_MAIN]         // the file is shorter than its own head says: damage.S finds the page that br can't read
    ldr w10, [x9, #28]
    rev w10, w10
    ldr x11, [x19, #DB_MAIN_PAGES]
    cmp x10, x11
    b.hi .Lwl_nm
    b .Lwl_ref_busy
632:
    ldr w2, [x27, #24]
    ldr w3, [x27, #28]
    ubfx x0, x22, #0, #32
    ubfx x1, x22, #32, #32
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne .Lwl_ref_busy

.Lwl_ok:
    ldr x4, [sp, #176]              // packed loose_gate_mode | (loose_use_mode << 32)
    cbnz x4, 645f
    ADDR x9, SYM(g_wal_mend)
    str xzr, [x9, #WMEND_ACTIVE]    // clear stale pending mend on READ_AGAIN retry
    b 650f
645: mov x0, x19
    ldr x1, [sp, #136]
    ldr x2, [sp, #144]
    ldr x3, [sp, #120]
    bl w_mend_loose_on_ok
    cbnz x0, .Lwl_nm
650: mov x0, x19
    ldr x1, [sp, #136]
    ldr x2, [sp, #144]
    ldr x3, [sp, #120]
    bl w_check_certs_on_ok
    cbnz x0, .Lwl_nm
    ADDR x9, SYM(g_wal_opened_ok)
    mov x10, #1
    str x10, [x9]
    mov x0, #0
    b .Lwl_ret

.Lwl_ref_ro_db:
    // Stale read mark in SHM slot 1..4 with wal_len > 32 (conflict/sqlite.rt:1663)
    cmp x26, #W_WAL_HDR_SZ
    b.ls .Lwl_nm
    ADDR x9, w_s_ro_db
    mov x10, #w_s_ro_db_len
    stp x9, x10, [sp, #152]
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    mov x3, #REFUSE_KIND_DB
    add x4, sp, #152
    bl w_emit_refused
    b .Lwl_nm

639:
    add sp, sp, #16
.Lwl_ref_busy:
    // Corrupt SHM (short/0-byte/copies/sum/ver/isInit>1/done>last/frame-err): br fails BEFORE reading user_version,
    // so open_refused(REFUSE_BUSY) applies even on aged schemas!
    ldr x0, [sp, #136]
    ldr x1, [sp, #144]
    ldr x2, [sp, #120]
    mov x3, #REFUSE_BUSY
    mov x4, #0
    bl w_emit_refused
    b .Lwl_nm

.Lwl_ref_busy_unindexed:
    // Absent or StaleIndex SHM on sync --status / fixed read-only: aged DBs read user_version first (schema warn + busy)!
    mov x0, x19
    ldr x1, [sp, #136]
    ldr x2, [sp, #144]
    ldr x3, [sp, #120]
    bl w_emit_busy_for_db
.Lwl_nm:
    mov x0, #NOT_MINE
.Lwl_ret:
    ADDR x9, SYM(g_wal_cur)
    str xzr, [x9]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(192 + STAT_STRUCT)
    ret
END(wal_load)

// int64_t wal_diagnose_cert_commit(const char *db_path, uint64_t db_len, STR *out_body):
// Returns 1 if -wal-cert or -wal-cert-head has a commit-time error (written to *out_body without "Database error: "), else 0.
FN(wal_diagnose_cert_commit)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db_path
    mov x20, x1                     // db_len
    mov x21, x2                     // out_body
    mov x0, #0
    cbz x19, 9f
    cbz x20, 9f
    add x0, x20, #32
    bl SYM(arena_alloc)
    mov x22, x0                     // pbuf
    mov x1, x19
    mov x2, x20
    bl w_memcpy
    strb wzr, [x22, x20]
    mov x0, x22
    mov x1, x20
    mov x2, x21
    bl w_diagnose_cert_commit
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(wal_diagnose_cert_commit)

// int64_t wal_build_of_pages(const uint8_t *db_bytes, uint64_t db_len, uint32_t salt1, uint32_t salt2, STR *out_wal):
// Exact port of beads_rattle conflict.rt::wal_of_pages (little-endian magic 0x377f0682, ckpt_seq=1, all pages committed).
// Returns 0 on success (writes {ptr, len} into *out_wal), or -1 on invalid DB bytes.
FN(wal_build_of_pages)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = out_wal, [sp, #88] = wal_len, [sp, #96] = wbuf, [sp, #104] = s1 (u32), [sp, #108] = s2 (u32)
    mov x19, x0                     // src = db_bytes
    mov x20, x1                     // db_len
    mov w21, w2                     // salt1
    mov w22, w3                     // salt2
    str x4, [sp, #80]               // out_wal
    cmp x20, #100
    b.lo 9f
    ldrh w9, [x19, #16]
    rev16 w9, w9
    uxth w24, w9
    cmp w24, #1
    b.ne 1f
    movz x24, #1, lsl #16           // 65536
1:  cmp x24, #512
    b.lo 9f
    udiv x25, x20, x24              // pages
    msub x9, x25, x24, x20
    cbnz x9, 9f
    cbz x25, 9f
    add x9, x24, #24
    mul x9, x25, x9
    add x9, x9, #32                 // wal_len
    str x9, [sp, #88]
    mov x0, x9
    bl SYM(arena_alloc)
    str x0, [sp, #96]               // wbuf
    mov x23, x0                     // hdr / dst
    NUMBER w9, 0x377f0682
    rev w9, w9
    str w9, [x23, #0]
    NUMBER w9, 3007000
    rev w9, w9
    str w9, [x23, #4]
    rev w9, w24
    str w9, [x23, #8]
    mov w9, #1
    rev w9, w9
    str w9, [x23, #12]
    rev w9, w21
    str w9, [x23, #16]
    rev w9, w22
    str w9, [x23, #20]
    mov x0, x23
    mov x1, #24
    mov w2, #0                      // little-endian checksum
    mov w3, #0
    mov w4, #0
    bl w_wal_checksum
    str w0, [sp, #104]              // s1
    str w1, [sp, #108]              // s2
    rev w9, w0
    rev w10, w1
    str w9, [x23, #24]
    str w10, [x23, #28]
    add x20, x23, #32               // dst = wbuf + 32
    mov x26, #1                     // num = 1..pages
2:  cmp x26, x25
    b.hi 8f
    mov w9, #0
    cmp x26, x25
    csel w9, w25, w9, eq            // commit = (num == pages ? pages : 0)
    rev w10, w26
    rev w9, w9
    str w10, [x20, #0]
    str w9, [x20, #4]
    rev w9, w21
    rev w10, w22
    str w9, [x20, #8]
    str w10, [x20, #12]
    mov x0, x20
    mov x1, #8
    mov w2, #0
    ldr w3, [sp, #104]
    ldr w4, [sp, #108]
    bl w_wal_checksum
    mov w3, w0
    mov w4, w1
    mov x0, x19
    mov x1, x24
    mov w2, #0
    bl w_wal_checksum
    str w0, [sp, #104]
    str w1, [sp, #108]
    rev w9, w0
    rev w10, w1
    str w9, [x20, #16]
    str w10, [x20, #20]
    add x0, x20, #24
    mov x1, x19
    mov x2, x24
    bl w_memcpy
    add x19, x19, x24
    add x20, x20, #24
    add x20, x20, x24
    add x26, x26, #1
    b 2b
8:  ldr x9, [sp, #80]
    ldr x10, [sp, #96]
    ldr x11, [sp, #88]
    stp x10, x11, [x9]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(wal_build_of_pages)

NOTE_STACK
