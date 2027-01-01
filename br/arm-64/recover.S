// recover.S (arm64): a WAL whose index (-shm) is lost: missing, never filled in, or another WAL's. br asks this once, when the program starts,
// before it looks at the schema or at the command's arguments (main.rs, schema_migration.rs recover_wal_index_for_startup, wal_index.rs):
//   - with frames in the WAL nobody can say what they are: it refuses, whatever the command is, and touches nothing
//   - without frames it makes the index anew on a private copy. If that has failed before over the very same files, it says so and doesn't try
//     again: the receipts are in .br_recovery/schema-migrations/RUN/recovery-failed.json
// A recovery that begins here for the first time is heal.S' and wal.S' matter. Where it would fail for a reason that they don't know, the port
// has no answer (rc_unsound).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "hold.h"

#define JV_NULL    0
#define JV_BOOL    1
#define JV_U64     2
#define JV_STR     5
#define JV_ARRAY   6
#define JV_OBJECT  7
#define JV_SIZE    24

#define S_IFMT     0xF000
#define S_IFDIR    0x4000
#define S_IFIFO    0x1000
#define S_IFREG    0x8000
#define S_IFLNK    0xA000

// one file of the family
#define FP_THERE   0
#define FP_LEN     8
#define FP_MODE    16
#define FP_HASHED  24
#define FP_PATH    32       /* STR */
#define FP_HEX     48       /* 64 bytes */
#define FP_ERR     112      /* -errno, if there is no telling what it is */
#define FP_SIZE    120
#define RC_NPARTS  9

#define RC_SU      0
#define RC_ROOT    16       /* STR: the folder of the runs */
#define RC_STAGE   32       /* STR: what the receipt that fits says */
#define RC_ERROR   48       /* STR: 0 if it has none */
#define RC_BACKUP  64       /* STR */
#define RC_FILE    80       /* STR */
#define RC_JSON    96       /* JSONV */
#define RC_JERR    120      /* JSONV_ERR */
#define RC_TMP     160      /* STR */
#define RC_PARTS   176
#define RC_HOLD    (RC_PARTS + RC_NPARTS * FP_SIZE)
#define RC_STAT    (RC_HOLD + H_SIZE)
#define RC_DBX     (RC_STAT + STAT_STRUCT)
#define RC_OWN     (RC_DBX + DB_SIZE)      /* a byte for each page: 1 if something uses it */
#define RC_OWNED   (RC_OWN + 8)
#define RC_BAD     (RC_OWN + 16)           /* the pages aren't those of a sound file */
#define RC_NULLED  (RC_OWN + 24)           /* an index has rows that its condition leaves out */
#define RC_IO      (RC_OWN + 32)           /* 1: the words in RC_FILE are an IO_ERROR's, 0: an INTERNAL_ERROR's */
#define RC_FOLLOW  (RC_OWN + 64)           /* 1: a link counts as what it leads to */
#define RC_WATCH   (RC_OWN + 40)           /* 1: how many names the files have isn't rc_lost's to say */
#define RC_LINKED  (RC_OWN + 48)           /* 1: a file of the family has another name */
#define RC_NO_DB   (RC_OWN + 56)
#define RC_SIZE    (RC_OWN + 72)

.macro RC_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro RC_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

.macro RC_PUT text
    ADDR x0, \text
    mov x1, #\text\()_len
    bl SYM(out_bytes)
.endm

// x0 = the value of a key of the object in \obj, or 0
.macro RC_GET obj, key
    mov x0, \obj
    ADDR x1, \key
    mov x2, #\key\()_len
    bl SYM(jsonv_get)
.endm

BSS_SYM(g_rc_asked, 8, 3)
BSS_SYM(g_rc_watched, 8, 3)          // 1: rc_watch has nothing against the files. file.S asks
BSS_SYM(g_rc_mended, 8, 3)           // 1: the WAL has only its header, and br would have made its index anew by now. wal.S asks

RODATA
rc_sqlite: .asciz "SQLite format 3"
TEXT_LIT rc_pre0, "Sync conflict: "
TEXT_LIT rc_pre1, "Sync conflict: Refusing schema preflight because the "
TEXT_LIT rc_pre2, " path is not a regular file"
TEXT_LIT rc_pre3, " changed before its no-follow schema-preflight handle could be opened: "
TEXT_LIT rc_pre_hard, "I/O error: WAL-index recovery refuses hard-linked files"
TEXT_LIT rc_pre_odd, "I/O error: WAL-index recovery refuses non-regular files"
TEXT_LIT rc_pre_io, "Database error: I/O error: "
TEXT_LIT rc_pre_open, "Database error: unable to open database file: '"
TEXT_LIT rc_pre_quote, "'"
rc_n_wal: .ascii "WAL"
rc_n_shm: .ascii "SHM"
TEXT_LIT rc_hard, "WAL-index recovery refuses hard-linked files"
TEXT_LIT rc_sep, "/"
TEXT_LIT rc_link, "refusing schema migration file-family symlink "
TEXT_LIT rc_irregular, "schema migration family member is not a regular file: "
TEXT_LIT rc_frames, "engine recovery refused before opening: WAL contains frames that may hold committed, uncheckpointed changes; close other database readers/writers and have the owning SQLite engine complete a truncating checkpoint before retrying; do not delete or replace the WAL or rebuild this database from JSONL"
TEXT_LIT rc_again1, "automatic WAL index recovery already failed for this exact database family at stage "
TEXT_LIT rc_again2, " ("
TEXT_LIT rc_again3, "); its pre-recovery state is retained at "
TEXT_LIT rc_again4, ". The database was not copied again. Run `br doctor migrate-schema recover` to retry explicitly, or `br doctor` for diagnosis."
TEXT_LIT rc_noerror, "no recorded error"
rc_runs: .ascii SEP_S ".br_recovery" SEP_S "schema-migrations\0"
rc_failed: .ascii SEP_S "recovery-failed.json\0"
TEXT_LIT rc_k_backup, "backup_path"
TEXT_LIT rc_k_stage, "stage"
TEXT_LIT rc_k_before, "raw_before"
TEXT_LIT rc_k_parts, "components"
TEXT_LIT rc_k_error, "error"
TEXT_LIT rc_k_suffix, "suffix"
TEXT_LIT rc_k_there, "present"
TEXT_LIT rc_k_len, "length"
TEXT_LIT rc_k_sha, "sha256"
TEXT_LIT rc_k_mode, "unix_mode"
TEXT_LIT rc_k_schema, "schema_version"
TEXT_LIT rc_k_scope, "backup_scope"
TEXT_LIT rc_k_after, "raw_after"
TEXT_LIT rc_k_logical, "logical_after"
TEXT_LIT rc_k_index, "index_corruption"
TEXT_LIT rc_k_kind, "failure_kind"
TEXT_LIT rc_v_live, "live-recovery"
TEXT_LIT rc_v_schema, "br.doctor.schema_migration.recovery.v1"
TEXT_LIT rc_v_whole, "complete-family"
TEXT_LIT rc_v_only, "wal-index-only"
TEXT_LIT rc_v_passing, "transient-contention"
TEXT_LIT rc_v_busy, "Database error: database is busy"
TEXT_LIT rc_v_busy2, "Database error: database is busy (recovery in progress)"
TEXT_LIT rc_s_where, "WHERE"
TEXT_LIT rc_s_notnull, "IS NOT NULL"
TEXT_LIT rc_s_one, " = 1"
rc_dot: .asciz "."
rc_hex: .ascii "0123456789abcdef"
// the family, in br's order (db_sidecar_suffixes)
rc_s0: .asciz ""
rc_s1: .asciz "-wal"
rc_s2: .asciz "-shm"
rc_s3: .asciz "-journal"
rc_s4: .asciz "-wal-cert"
rc_s5: .asciz "-wal-cert-head"
rc_s6: .asciz "-fsqlite-ns-gate"
rc_s7: .asciz "-fsqlite-ns-use"
rc_s8: .asciz ".fsqlite-migration-state"
// commands that neither take the write lock nor change anything (main.rs needs_write_lock, command_must_refuse_during_pending_merge)
rc_never:
    .byte CMD_ROOT, CMD_AGENTS, CMD_CAPABILITIES, CMD_COMPLETIONS, CMD_CONFIG, CMD_CONFIG_PATH
    .byte CMD_CONFIG_SCHEMA, CMD_HISTORY, CMD_HISTORY_LIST, CMD_HISTORY_DIFF, CMD_ROBOT_DOCS, CMD_ROBOT_DOCS_GUIDE
    .byte CMD_SCHEMA, CMD_UPGRADE, CMD_VCS_STATUS, CMD_VERSION, CMD_DOCTOR, CMD_DOCTOR_CAPABILITIES, CMD_DOCTOR_ROBOT_DOCS
    .byte CMD_DOCTOR_HEALTH, CMD_DOCTOR_LS, CMD_DOCTOR_UNDO, CMD_DOCTOR_MIGRATE_SCHEMA, CMD_DOCTOR_EXPLAIN
    .byte CMD_DOCTOR_MIGRATE_SCHEMA_RECOVER, CMD_DOCTOR_MIGRATE_SCHEMA_PLAN, CMD_DOCTOR_MIGRATE_SCHEMA_APPLY
    .byte CMD_DOCTOR_MIGRATE_SCHEMA_UNDO, CMD_DOCTOR_MIGRATE_SCHEMA_HEAL, CMD_HELP, CMD_HELP_SHORT, CMD_VERSION_FLAG, 255
// commands without that lock that take a changed issues.jsonl over (should_auto_import)
rc_takes: .byte CMD_CAPACITY, CMD_CAPACITY_EXEMPTIONS, CMD_GATE, CMD_GATE_LIST, 255
// those that can read without a lock (supports_read_only_fast_open). sync has its own rule
rc_reads:
    .byte CMD_STATS, CMD_STATUS, CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_LIST, CMD_SHOW, CMD_SEARCH, CMD_READY, CMD_SCHEDULER
    .byte CMD_BLOCKED, CMD_COUNT, CMD_STALE, CMD_LINT, CMD_CHANGELOG, CMD_GRAPH, CMD_ORPHANS, CMD_COMMENTS, CMD_COMMENTS_LIST
    .byte CMD_EPIC_STATUS, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES, CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_QUERY_RUN, CMD_QUERY_LIST, 255
RELRO
.p2align 3
rc_suffixes: .quad rc_s0, rc_s1, rc_s2, rc_s3, rc_s4, rc_s5, rc_s6, rc_s7, rc_s8

TEXT

// rc_among(x0 = a number, x1 = bytes that 255 ends) -> 1 or 0
rc_among:
1:  ldrb w9, [x1], #1
    cmp w9, #255
    b.eq 2f
    cmp x9, x0
    b.ne 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// rc_line(x0 = the command, x1 = LINE *): the line's own options, and the flags stay as they are. 0, or NOT_MINE
rc_line:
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

// uint64_t recover_unasked(void): 1 if the command is one of the two that take the import with them, and there is none to come: br opens the database for them without
// having asked about a merge, and so without having looked at its version
FN(recover_unasked)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x1, rc_takes
    bl rc_among
    cbz x0, 9f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    bl SYM(setup_no_auto_import)
    cbz x0, 9f
8:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(recover_unasked)

// rc_asks(x0 = 1 if the environment takes the quick way of reading away) -> 1 if br asks for the index before this command
rc_asks:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: LINE
    mov x20, x0
    bl SYM(line_cmd_id)
    tbnz x0, #63, 8f
    mov x19, x0
    cmp x19, #CMD_SYNC
    b.eq 5f
    bl SYM(open_refused_disposition)
    cmp x0, #1                      // it changes something
    b.eq 7f
    mov x0, x19
    ADDR x1, rc_never
    bl rc_among
    cbnz x0, 8f
    bl SYM(recover_unasked)
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, rc_takes
    bl rc_among
    cbnz x0, 7f
    cbnz x20, 7f
    mov x0, x19
    ADDR x1, rc_reads
    bl rc_among
    cbz x0, 7f
    cmp x19, #CMD_LABEL_LIST        // of an issue: not that quick way
    b.ne 1f
    mov x0, x19
    add x1, sp, #32
    bl rc_line
    cbnz x0, 8f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbnz w9, 7f
1:  mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 7f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 7f
    b 8f
5:  mov x0, x19
    add x1, sp, #32
    bl rc_line
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbz x0, 6f
    add x0, sp, #32
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbnz x0, 8f
    b 7f
6:  add x0, sp, #32
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_MERGE
    bl SYM(line_flag)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_RECONCILE_ADDITIVE
    bl SYM(line_flag)
    cbz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_APPLY
    bl SYM(line_flag)
    cbz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_join(STR *out, x1 = p, x2 = n, x3 = a C string): both in one text with a NUL behind it
rc_join:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x22
    bl SYM(c_length)
    mov x23, x0
    add x0, x21, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x9, x21, x23
    stp x0, x9, [x19]
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x0, x0, x21
    mov x9, #0
3:  cmp x9, x23
    b.hs 4f
    ldrb w10, [x22, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 3b
4:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_look(x0 = RC *, x1 = which file) -> 0 a file, 1 nothing there, -1 something else. Its length and mode are in its part
rc_look:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x9, #FP_SIZE
    mul x20, x1, x9
    add x20, x20, x19
    add x20, x20, #RC_PARTS
    str xzr, [x20, #FP_THERE]
    ldr x9, [x19, #RC_FOLLOW]
    cbz x9, 3f
    ldr x0, [x20, #FP_PATH]
    add x1, x19, #RC_STAT
    bl SYM(sys_stat)
    b 4f
3:  mov x0, #AT_FDCWD
    ldr x1, [x20, #FP_PATH]
    add x2, x19, #RC_STAT
    bl SYM(sys_statat)
4:  cmn x0, #E_NOENT
    b.eq 1f
    str x0, [x20, #FP_ERR]
    tbnz x0, #63, 2f
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    str x10, [x20, #FP_MODE]
    ldr x11, [x9, #STAT_SIZE_OFF]
    str x11, [x20, #FP_LEN]
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 2f
    mov x9, #1
    str x9, [x20, #FP_THERE]
    mov x0, #0
    b 9f
1:  mov x0, #1
    b 9f
2:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_short_shut(RC *) -> 1 if there is a WAL without a whole header that can't be opened to write: the engine opens it so even to read, and br
// ends with that error. Not ported
rc_short_shut:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    bl rc_look
    cbnz x0, 8f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.hs 8f
    ldr x0, [x19, #(RC_PARTS + FP_SIZE + FP_PATH)]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    bl SYM(sys_close)
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_hidden(RC *) -> 3 as rc_os if there is no database, but a WAL that nobody may read. 0 otherwise
rc_hidden:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0
    bl rc_look
    cmp x0, #1
    b.ne 8f
    mov x0, x19
    mov x1, #1
    bl rc_look
    cbnz x0, 8f
    ldr x0, [x19, #(RC_PARTS + FP_SIZE + FP_PATH)]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    bl SYM(sys_close)
8:  mov x0, #0
    b 9f
7:  cmn x0, #E_ACCES
    b.ne 8b
    mov x1, x0
    mov x0, x19
    bl rc_os
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_odd(x0 = RC *, x1 = which file, behind an rc_look that gave -1) -> 3 with br's words for it in RC_FILE, and 1 in RC_IO if it is an IO_ERROR
rc_odd:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x9, #FP_SIZE
    mul x20, x1, x9
    add x20, x20, x19
    add x20, x20, #RC_PARTS
    ldr x0, [x20, #FP_ERR]
    cbnz x0, 3f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldr w9, [x20, #FP_MODE]
    and w9, w9, #S_IFMT
    cmp w9, #S_IFLNK
    b.ne 1f
    RC_PUT rc_link
    b 2f
1:  RC_PUT rc_irregular
2:  mov x0, x19
    mov x1, x20
    bl rc_whole
    mov x0, x21
    add x1, x19, #RC_FILE
    bl SYM(out_taken)
    str xzr, [x19, #RC_IO]
    mov x0, #3
    b 9f
3:  mov x1, x0
    mov x0, x19
    bl rc_os
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_whole(x0 = RC *, x1 = a file's part): its name goes out as br has it, from the root and through no link
rc_whole:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x1, #FP_PATH]
    mov x21, x20                    // where its last part begins
1:  cbz x21, 2f
    sub x9, x21, #1
    ldrb w10, [x19, x9]
    CMP_SEP w10
    b.eq 2f
    mov x21, x9
    b 1b
2:  add x0, x21, #2
    bl SYM(arena_alloc)
    cbnz x21, 3f
    mov w9, #'.'
    strb w9, [x0]
    b 5f
3:  mov x9, #0
4:  ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x21
    b.lo 4b
5:  add x1, sp, #48
    bl SYM(file_canon_dir)
    cbnz x0, 6f
    ldp x0, x1, [sp, #48]
    cmp x1, #1
    b.eq 51f                        // the root itself ends with the slash
    bl SYM(out_bytes)
51: RC_PUT rc_sep
    add x19, x19, x21
    sub x20, x20, x21
6:  mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_os(x0 = RC *, x1 = -errno) -> 3 with the system's reason in RC_FILE, and 1 in RC_IO
rc_os:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    add x1, x19, #RC_FILE
    bl SYM(error_os)
    cbz x0, 1f
    stp xzr, xzr, [x19, #RC_FILE]   // no words: not ported
1:  mov x9, #1
    str x9, [x19, #RC_IO]
    mov x0, #3
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_opens(x0 = RC *, x1 = which file, one that is there) -> 0 if it can be read and has only one name, else 3 as rc_os
rc_opens:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x9, #FP_SIZE
    mul x9, x1, x9
    add x9, x9, x19
    ldr x0, [x9, #(RC_PARTS + FP_PATH)]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, x19, #RC_STAT
    bl SYM(sys_fstat)
    mov x9, x0
    mov x0, x20
    mov x20, x9
    bl SYM(sys_close)
    mov x0, x20
    cbnz x0, 8f
    add x9, x19, #RC_STAT
    RC_LINKS w10, x9
    mov x0, #0
    cmp x10, #1
    b.eq 9f
    ADDR x9, rc_hard
    mov x10, #rc_hard_len
    stp x9, x10, [x19, #RC_FILE]
    mov x9, #1
    str x9, [x19, #RC_IO]
    mov x0, #3
    b 9f
8:  mov x1, x0
    mov x0, x19
    bl rc_os
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_head(x0 = path, x1 = where to, x2 = how many bytes, 32 or 96) -> 0 if the file has them, else 1
rc_head:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    mov x20, x2
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl SYM(sys_read)
    mov x19, x0
    mov x0, x21
    bl SYM(sys_close)
    cmp x19, x20
    b.ne 8f
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_sum(x0 = p, x1 = n, x2 = 1 for words that begin with the high byte) -> the WAL's checksum: s0 in the low half, s1 in the high one
rc_sum:
    mov w3, #0
    mov w4, #0
1:  cbz x1, 3f
    ldr w5, [x0]
    ldr w6, [x0, #4]
    cbz x2, 2f
    rev w5, w5
    rev w6, w6
2:  add w3, w3, w5
    add w3, w3, w4
    add w4, w4, w6
    add w4, w4, w3
    add x0, x0, #8
    sub x1, x1, #8
    b 1b
3:  lsl x4, x4, #32
    mov w3, w3
    orr x0, x4, x3
    ret

// rc_lost(RC *) -> 0 the index is fine, or it isn't for us to say; 1 it is lost and the WAL has more than its header; 2 lost, and only the header;
// 3 a file of the family isn't one that br looks at: its words are in RC_FILE; 4 a torn WAL, shorter than its header
//   x19 RC  x20 the WAL's length  x21 its page size  x22 1 if its words begin with the high byte
rc_lost:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: the WAL's first 32 bytes, [sp, #80]: the index's first 96
    mov x19, x0
    mov x1, #0
    bl rc_look
    cbz x0, 10f
    tbz x0, #63, 7f
    ldr x9, [x19, #(RC_PARTS + FP_ERR)]
    cbnz x9, 7f
    mov x1, #0                      // the database itself is a link, a folder or the like
    b 5f
10: mov x0, x19
    mov x1, #1
    bl rc_look
    mov x1, #1
    tbnz x0, #63, 5f
    mov x22, x0                     // 1 if there is no WAL
    ldr x20, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cbnz x0, 11f
    sub x9, x20, #1
    cmp x9, #31
    b.lo 6f                         // a torn one
11: mov x0, x19
    mov x1, #2
    bl rc_look
    mov x1, #2
    tbnz x0, #63, 5f
    cbnz x22, 7f
    cbz x0, 12f
    cbz x20, 7f
    b 8f
12: ldr x9, [x19, #RC_WATCH]
    cbnz x9, 13f
    mov x0, x19
    mov x1, #1
    bl rc_opens
    cbnz x0, 9f
    cbz x20, 7f
    mov x0, x19
    mov x1, #2
    bl rc_opens
    cbnz x0, 9f
13: cbz x20, 7f
#ifdef OS_WIN
    b 7f                            // the engine's index is in its memory there: it can't be lost
#endif
    ldr x0, [x19, #(RC_PARTS + FP_SIZE + FP_PATH)]
    add x1, sp, #48
    mov x2, #32
    bl rc_head
    cbnz x0, 7f
    ldr x0, [x19, #(RC_PARTS + 2 * FP_SIZE + FP_PATH)]
    add x1, sp, #80
    mov x2, #96
    bl rc_head
    cbnz x0, 7f
    // a WAL header that is one
    ldr w9, [sp, #48]
    rev w9, w9
    mov w10, #0x0682
    movk w10, #0x377f, lsl #16
    sub w22, w9, w10
    cmp w22, #1
    b.hi 7f
    ldr w9, [sp, #52]
    rev w9, w9
    mov w10, #0xe218                // 3007000
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 7f
    ldr w21, [sp, #56]
    rev w21, w21
    cmp w21, #512
    b.lo 7f
    mov w9, #65536
    cmp w21, w9
    b.hi 7f
    sub w9, w21, #1
    and w9, w9, w21
    cbnz w9, 7f
    add x0, sp, #48
    mov x1, #24
    mov x2, x22
    bl rc_sum
    ldr w9, [sp, #72]
    rev w9, w9
    ldr w10, [sp, #76]
    rev w10, w10
    lsl x10, x10, #32
    orr x9, x9, x10
    cmp x0, x9
    b.ne 7f
    // both copies of the index's header are the same
    mov x9, #0
1:  add x10, sp, #80
    ldr x11, [x10, x9]
    add x10, sp, #128
    ldr x12, [x10, x9]
    cmp x11, x12
    b.ne 7f
    add x9, x9, #8
    cmp x9, #48
    b.lo 1b
    ldrb w9, [sp, #92]              // is it filled in?
    cbz w9, 8f
    cmp w9, #1
    b.ne 7f
    // one that names no page and no WAL: SQLite's own beside an empty WAL is fine, any other of them is not
    ldrh w9, [sp, #94]
    ldr x10, [sp, #96]
    orr x9, x9, x10
    ldr x10, [sp, #112]
    orr x9, x9, x10
    cbnz x9, 3f
    ldr w9, [sp, #80]
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16
    cbz w9, 8f
    cmp w9, w10
    b.ne 3f
    cmp x20, #32
    b.ne 8f
    ldrb w9, [sp, #93]
    cmp w9, #1
    b.hi 8f
    add x0, sp, #80
    mov x1, #40
    mov x2, #0
    bl rc_sum
    ldr x9, [sp, #120]
    cmp x0, x9
    b.eq 7f
    b 8f
3:  // it has to tell of this WAL, and of no more frames than there are
    ldrh w9, [sp, #94]
    cmp w9, #1
    b.ne 4f
    mov w9, #65536
4:  cmp w9, w21
    b.ne 8f
    ldrb w9, [sp, #93]
    cmp w9, w22
    b.ne 8f
    ldr x9, [sp, #112]
    ldr x10, [sp, #64]
    cmp x9, x10
    b.ne 8f
    sub x9, x20, #32
    mov w10, w21
    add x10, x10, #24
    udiv x9, x9, x10
    ldr w10, [sp, #96]
    cmp x10, x9
    b.hi 8f
    b 7f
6:  ldr x0, [x19, #(RC_PARTS + FP_PATH)]
    add x1, sp, #48
    mov x2, #16
    bl rc_head
    cbnz x0, 61f
    ldp x9, x10, [sp, #48]
    ADDR x11, rc_sqlite
    ldp x11, x12, [x11]
    cmp x9, x11
    b.ne 61f
    cmp x10, x12
    b.ne 61f
    ldr x0, [x19, #(RC_PARTS + FP_PATH)]
    add x1, sp, #48
    mov x2, #64
    bl rc_head
    cbnz x0, 7f
    ldr w9, [sp, #108]
    rev w9, w9
    cmp w9, #19                     // heal.S looks after one of an older schema
    b.ne 7f
61: mov x0, #4
    b 9f
7:  mov x0, #0
    b 9f
5:  mov x0, x19
    bl rc_odd
    b 9f
8:  mov x0, #1
    mov x9, #2
    cmp x20, #32
    csel x0, x9, x0, eq
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// rc_is(x0 = JSONV * or 0, x1 = p, x2 = n) -> 1 if it is this text
rc_is:
    cbz x0, 2f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 2f
    ldp x10, x11, [x0, #8]
    cmp x11, x2
    b.ne 2f
    mov x9, #0
1:  cmp x9, x2
    b.hs 3f
    ldrb w11, [x10, x9]
    ldrb w12, [x1, x9]
    add x9, x9, #1
    cmp w11, w12
    b.eq 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// rc_none(x0 = JSONV * or 0) -> 1 if it isn't there or null
rc_none:
    cbz x0, 1f
    ldr x9, [x0]
    cbz x9, 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// rc_passing(x0 = JSONV *receipt) -> 1 if it only says that somebody else had the database open: br tries again then
rc_passing:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    RC_GET x19, rc_k_schema
    ADDR x1, rc_v_schema
    mov x2, #rc_v_schema_len
    bl rc_is
    cbz x0, 8f
    RC_GET x19, rc_k_scope
    ADDR x1, rc_v_only
    mov x2, #rc_v_only_len
    bl rc_is
    cbnz x0, 1f
    RC_GET x19, rc_k_scope
    ADDR x1, rc_v_whole
    mov x2, #rc_v_whole_len
    bl rc_is
    cbz x0, 8f
1:  RC_GET x19, rc_k_after
    cbz x0, 8f
    bl rc_none
    cbz x0, 8f
    RC_GET x19, rc_k_logical
    cbz x0, 8f
    bl rc_none
    cbz x0, 8f
    RC_GET x19, rc_k_index
    bl rc_none
    cbz x0, 8f
    RC_GET x19, rc_k_kind
    cbz x0, 2f
    ADDR x1, rc_v_passing
    mov x2, #rc_v_passing_len
    bl rc_is
    b 9f
2:  RC_GET x19, rc_k_error
    ADDR x1, rc_v_busy
    mov x2, #rc_v_busy_len
    bl rc_is
    cbnz x0, 9f
    RC_GET x19, rc_k_error
    ADDR x1, rc_v_busy2
    mov x2, #rc_v_busy2_len
    bl rc_is
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_hash(x0 = a file's part) -> 0, or 1 if it can't be read. FP_HEX is its SHA-256
rc_hash:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR, and then the 32 bytes
    mov x19, x0
    ldr x9, [x19, #FP_HASHED]
    cbnz x9, 8f
    ldr x0, [x19, #FP_PATH]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    ldr x9, [x19, #FP_LEN]
    cmp x1, x9
    b.ne 7f
    cbnz x0, 1f
    ADDR x0, rc_dot
1:  add x2, sp, #48
    bl SYM(sha256)
    ADDR x11, rc_hex
    add x12, x19, #FP_HEX
    add x13, sp, #48
    mov x9, #0
2:  ldrb w10, [x13, x9]
    lsr w14, w10, #4
    ldrb w14, [x11, x14]
    strb w14, [x12], #1
    and w14, w10, #15
    ldrb w14, [x11, x14]
    strb w14, [x12], #1
    add x9, x9, #1
    cmp x9, #32
    b.lo 2b
    mov x9, #1
    str x9, [x19, #FP_HASHED]
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_fits(x0 = RC *, x1 = JSONV *components) -> 1 if those are the files as they are now, 0 if not, -1 if a file can't be read
//   x19 RC  x20 the elements  x21 which  x22 its part  x23 1 in the second round, that compares the hashes
rc_fits:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    cbz x1, 7f
    ldp x9, x20, [x1]
    cmp x9, #JV_ARRAY
    b.ne 7f
    ldr x9, [x1, #16]
    cmp x9, #RC_NPARTS
    b.ne 7f
    mov x23, #0
1:  mov x21, #0
    add x22, x19, #RC_PARTS
2:  mov x9, #JV_SIZE
    madd x24, x21, x9, x20
    ldr x9, [x24]
    cmp x9, #JV_OBJECT
    b.ne 7f
    cbnz x23, 5f
    ADDR x9, rc_suffixes
    ldr x0, [x9, x21, lsl #3]
    bl SYM(c_length)
    str x0, [x19, #(RC_TMP + 8)]
    RC_GET x24, rc_k_suffix
    ADDR x9, rc_suffixes
    ldr x1, [x9, x21, lsl #3]
    ldr x2, [x19, #(RC_TMP + 8)]
    bl rc_is
    cbz x0, 7f
    RC_GET x24, rc_k_there
    cbz x0, 7f
    ldp x9, x10, [x0]
    cmp x9, #JV_BOOL
    b.ne 7f
    ldr x11, [x22, #FP_THERE]
    cmp x10, x11
    b.ne 7f
    RC_GET x24, rc_k_len
    ldr x1, [x22, #FP_LEN]
    ldr x2, [x22, #FP_THERE]
    bl rc_number
    cbz x0, 7f
    RC_GET x24, rc_k_mode
    ldr x1, [x22, #FP_MODE]
    ldr x2, [x22, #FP_THERE]
    bl rc_number
    cbz x0, 7f
    ldr x9, [x22, #FP_THERE]
    cbnz x9, 6f
    RC_GET x24, rc_k_sha
    bl rc_none
    cbz x0, 7f
    b 6f
5:  ldr x9, [x22, #FP_THERE]
    cbz x9, 6f
    mov x0, x22
    bl rc_hash
    cbnz x0, 8f
    RC_GET x24, rc_k_sha
    add x1, x22, #FP_HEX
    mov x2, #64
    bl rc_is
    cbz x0, 7f
6:  add x22, x22, #FP_SIZE
    add x21, x21, #1
    cmp x21, #RC_NPARTS
    b.lo 2b
    add x23, x23, #1
    cmp x23, #2
    b.lo 1b
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_number(x0 = JSONV * or 0, x1 = a number, x2 = 1 if there is one) -> 1 if it says the same
rc_number:
    cbnz x2, 1f
    b rc_none
1:  cbz x0, 2f
    ldp x9, x10, [x0]
    cmp x9, #JV_U64
    b.ne 2f
    cmp x10, x1
    b.ne 2f
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// rc_receipt(RC *) -> 1 if the receipt in RC_FILE is a failure over the files as they are now; 0 if not, or if br couldn't read it; -1
rc_receipt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x0, x1, [x19, #RC_FILE]
    cbz x1, 7f
    add x2, x19, #RC_JSON
    add x3, x19, #RC_JERR
    bl SYM(jsonv_parse)
    cbnz x0, 7f
    add x20, x19, #RC_JSON
    ldr x9, [x20]
    cmp x9, #JV_OBJECT
    b.ne 7f
    RC_GET x20, rc_k_backup
    cbz x0, 7f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 7f
    ldp x10, x11, [x0, #8]
    stp x10, x11, [x19, #RC_BACKUP]
    RC_GET x20, rc_k_stage
    cbz x0, 7f
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne 7f
    ldp x10, x11, [x0, #8]
    stp x10, x11, [x19, #RC_STAGE]
    RC_GET x20, rc_k_error
    ADDR x10, rc_noerror
    mov x11, #rc_noerror_len
    cbz x0, 1f
    ldr x9, [x0]
    cbz x9, 1f
    cmp x9, #JV_STR
    b.ne 7f
    ldp x10, x11, [x0, #8]
1:  stp x10, x11, [x19, #RC_ERROR]
    RC_GET x20, rc_k_before
    cbz x0, 7f
    ldr x9, [x0]
    cmp x9, #JV_OBJECT
    b.ne 7f
    mov x21, x0
    RC_GET x21, rc_k_parts
    mov x1, x0
    mov x0, x19
    bl rc_fits
    cmp x0, #1
    b.ne 9f
    RC_GET x20, rc_k_stage
    ADDR x1, rc_v_live
    mov x2, #rc_v_live_len
    bl rc_is
    cbz x0, 8f
    mov x0, x20
    bl rc_passing
    cbnz x0, 7f
8:  mov x0, #1
    b 9f
7:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_prior(RC *) -> 1 if this recovery has failed before, 0 if not, -1 if that can't be told. The first one that fits, in the folder's own order
//   x19 RC  x20 the folder  x21 the entry  x22 their end  x23 the buffer
rc_prior:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    // the folder of the database, without links
    ldp x9, x10, [x19, #(RC_PARTS + FP_PATH)]
1:  cbz x10, 2f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.ne 1b
    cmp x10, #0
    csinc x2, x10, xzr, ne          // "/" for a file in the root
    add x0, x19, #RC_TMP
    mov x1, x9
    ADDR x3, rc_s0
    bl rc_join
    ldr x0, [x19, #RC_TMP]
    b 3f
2:  ADDR x0, rc_dot
3:  add x1, x19, #RC_TMP
    bl SYM(file_canon_dir)
    cbnz x0, 8f
    ldp x1, x2, [x19, #RC_TMP]
    ADDR x3, rc_runs
    add x0, x19, #RC_ROOT
    bl rc_join
    ldr x0, [x19, #RC_ROOT]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_NOENT
    b.eq 7f
    mov x20, x0                     // a reason why it can't be read counts behind the look at the files
    // the files of the family, as they are now
    mov x21, #3
4:  mov x0, x19
    mov x1, x21
    bl rc_look
    tbnz x0, #63, 6f
    add x21, x21, #1
    cmp x21, #RC_NPARTS
    b.lo 4b
    tbz x20, #63, 41f
    mov x0, x19
    mov x1, x20
    bl rc_unread
41: mov x0, #32768
    bl SYM(arena_alloc)
    mov x23, x0
5:  mov x0, x20
    mov x1, x23
    mov x2, #32768
    bl SYM(sys_entries)
    tbnz x0, #63, 6f
    cbz x0, 65f
    mov x21, x23
    add x22, x23, x0
51: cmp x21, x22
    b.hs 5b
    add x9, x21, #DE_NAME
    ldrb w10, [x9]
    cmp w10, #'.'
    b.ne 52f
    ldrb w10, [x9, #1]
    cbz w10, 55f
    cmp w10, #'.'
    b.ne 52f
    ldrb w10, [x9, #2]
    cbz w10, 55f
52: mov x0, x20
    mov x1, x9
    add x2, x19, #RC_STAT
    bl SYM(sys_statat)
    cbnz x0, 6f
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 55f
    add x0, x19, #RC_TMP
    ldp x1, x2, [x19, #RC_ROOT]
    ADDR x3, rc_slash
    bl rc_join
    add x0, x19, #RC_TMP
    ldp x1, x2, [x0]
    add x3, x21, #DE_NAME
    bl rc_join
    add x0, x19, #RC_TMP
    ldp x1, x2, [x0]
    ADDR x3, rc_failed
    bl rc_join
    ldr x0, [x19, #RC_TMP]
    add x1, x19, #RC_STAT
    bl SYM(sys_stat)
    cbnz x0, 53f                    // the opening says why
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    and w10, w10, #S_IFMT
    mov x1, #-E_ISDIR
    cmp w10, #S_IFDIR
    b.eq 54f
53: ldr x0, [x19, #RC_TMP]
    add x1, x19, #RC_FILE
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 55f
    cbz x0, 56f
    mov x1, x0
54: mov x0, x19
    bl rc_unread
56:
    mov x0, x19
    bl rc_receipt
    tbnz x0, #63, 6f
    cbnz x0, 66f
55: ldrh w9, [x21, #DE_LENGTH]
    cbz w9, 6f
    add x21, x21, x9
    b 51b
6:  mov x21, #-1
    tbnz x20, #63, 8f
    b 67f
65: mov x21, #0
    b 67f
66: mov x21, #1
67: mov x0, x20
    bl SYM(sys_close)
    mov x0, x21
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_wal(RC *): the WAL as br opens it to look at its length: a file with one name that can be read, else its SYNC_CONFLICT. Then it doesn't return
rc_wal:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    bl rc_opens
    cbz x0, 9f
    mov x0, x19
    ldp x1, x2, [x19, #RC_FILE]
    bl rc_refuse
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_sound(RC *) -> 1 if nothing but the index is wrong with a family whose WAL has only its header: one name for the database, no journal, and a
// header that is one. Else br's private recovery fails, and says so with a path of its own
rc_sound:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0
    bl rc_look
    cbnz x0, 7f
    add x9, x19, #RC_STAT
    RC_LINKS w10, x9
    cmp x10, #1
    b.ne 7f
    mov x0, x19
    mov x1, #3
    bl rc_look
    cmp x0, #1
    b.ne 7f                         // the recovery takes even an empty one away, and stumbles over that
    ldr x0, [x19, #(RC_PARTS + FP_SIZE + FP_PATH)]
    add x1, sp, #32
    mov x2, #32
    bl rc_head
    cbnz x0, 7f
    add x0, sp, #32
    bl rc_is_head
    cbz x0, 7f
    mov x0, #1
    b 9f
7:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_is_head(x0 = 32 bytes) -> 1 if they are the header of a WAL
rc_is_head:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19]
    rev w9, w9
    mov w10, #0x0682
    movk w10, #0x377f, lsl #16
    sub w2, w9, w10
    cmp w2, #1
    b.hi 7f
    ldr w9, [x19, #4]
    rev w9, w9
    mov w10, #0xe218                // 3007000
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 7f
    ldr w9, [x19, #8]
    rev w9, w9
    cmp w9, #512
    b.lo 7f
    mov w10, #65536
    cmp w9, w10
    b.hi 7f
    sub w10, w9, #1
    and w10, w10, w9
    cbnz w10, 7f
    mov x1, #24
    bl rc_sum
    ldr w9, [x19, #24]
    rev w9, w9
    ldr w10, [x19, #28]
    rev w10, w10
    lsl x10, x10, #32
    orr x9, x9, x10
    cmp x0, x9
    cset x0, eq
    b 9f
7:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_unread(x0 = RC *, x1 = -errno): br's IO_ERROR with the system's reason, behind the same two locks. Doesn't return
rc_unread:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    add x1, x19, #RC_FILE
    bl SYM(error_os)
    cbz x0, 1f
    bl SYM(command_ends)
1:  mov x0, x19
    ldp x1, x2, [x19, #RC_FILE]
    mov x3, #1
    bl rc_says
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_refuse(x0 = RC *, x1 = p, x2 = n): br's SYNC_CONFLICT with these words, behind the two locks that it takes for its look. Doesn't return
rc_refuse:
    mov x3, #0
// rc_says(.., x3 = 1): an IO_ERROR
rc_says:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    mov x20, x2
    mov x21, x3
    bl rc_locks
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl rc_over
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_over(x0 = p, x1 = n, x2 = 0 a SYNC_CONFLICT, 1 an IO_ERROR, 2 an INTERNAL_ERROR): ends the program with these words. Without words: not ported
rc_over:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbz x1, 3f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    cmp x2, #1
    b.eq 1f
    b.hi 2f
    bl SYM(error_sync_conflict)
    b 21f
1:  bl SYM(error_io)
    b 21f
2:  bl SYM(error_internal)
21: tbnz x0, #63, 3f
    mov x1, x19
    bl SYM(fault_keep)
3:  bl SYM(command_ends)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_locks(RC *): the two locks that br takes before it looks, and the database itself. It returns if they can be had, and doesn't keep them
rc_locks:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldr x0, [x19, #RC_SU]
    mov x1, #HOLD_TWO
    add x2, x19, #RC_HOLD
    bl SYM(hold_take)
    cbnz x0, 2f
    add x0, x19, #RC_HOLD
    bl SYM(hold_drop)
    mov x0, #SU_SIZE                // the setup may not know yet that there is a database, or can't read it
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x19, #RC_SU]
    mov x10, #0
1:  ldr x11, [x9, x10]
    str x11, [x21, x10]
    add x10, x10, #8
    cmp x10, #SU_SIZE
    b.lo 1b
    mov w9, #1
    str w9, [x21, #SU_HAS_DB]
    mov x0, x21
    add x1, x19, #RC_TMP
    bl SYM(file_check_db_lock_err)
    cbz x0, 9f
    ldp x0, x1, [x19, #RC_TMP]
    bl SYM(error_config)
2:  tbnz x0, #63, 3f
    mov x1, x20
    bl SYM(fault_keep)
3:  bl SYM(command_ends)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_var(x0 = p, x1 = end) -> x0 the number, x1 behind it, or 0 if it doesn't end before the end
rc_var:
    mov x9, #0
    mov x10, #0
1:  cmp x0, x1
    b.hs 3f
    ldrb w11, [x0], #1
    add x10, x10, #1
    cmp x10, #9
    b.eq 2f
    and x12, x11, #127
    lsl x9, x9, #7
    orr x9, x9, x12
    tbnz w11, #7, 1b
    b 4f
2:  lsl x9, x9, #8
    orr x9, x9, x11
4:  mov x1, x0
    mov x0, x9
    ret
3:  mov x1, #0
    ret

// rc_mark(x0 = RC *, x1 = a page) -> its bytes, or 0 (and RC_BAD) if it isn't in the file or something else uses it already
rc_mark:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w20, w1
    cbz x20, 1f
    ldr x9, [x19, #(RC_DBX + DB_PAGE_COUNT)]
    cmp x20, x9
    b.hi 1f
    ldr x10, [x19, #RC_OWN]
    ldrb w11, [x10, x20]
    cbnz w11, 1f
    mov w11, #1
    strb w11, [x10, x20]
    ldr x9, [x19, #RC_OWNED]
    add x9, x9, #1
    str x9, [x19, #RC_OWNED]
    add x0, x19, #RC_DBX
    mov x1, x20
    bl SYM(db_page)
    cbnz x0, 2f
1:  mov x9, #1
    str x9, [x19, #RC_BAD]
    mov x0, #0
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_tree(x0 = RC *, x1 = page): marks the pages of a tree, and those that its long entries go on in. RC_BAD if they aren't in order
//   x19 RC  x20 the page  x21 its header  x22 cells  x23 which  x24 its kind  x25 the page's end  x26 the cell
rc_tree:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x21, x1
    ldr x9, [x19, #RC_BAD]
    cbnz x9, 9f
    bl rc_mark
    cbz x0, 9f
    mov x20, x0
    cmp w21, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    add x21, x20, x9
    ldr x25, [x19, #(RC_DBX + DB_USABLE)]
    add x25, x25, x20
    ldrb w24, [x21]
    cmp w24, #2
    b.eq 1f
    cmp w24, #5
    b.eq 1f
    cmp w24, #10
    b.eq 1f
    cmp w24, #13
    b.ne 8f
1:  ldrh w22, [x21, #3]
    rev16 w22, w22
    mov x23, #0
2:  cmp x23, x22
    b.hs 6f
    add x9, x21, x23, lsl #1
    add x10, x9, #8
    add x11, x9, #12
    cmp w24, #10
    csel x9, x10, x11, hs
    add x10, x9, #2
    cmp x10, x25
    b.hi 8f
    ldrh w9, [x9]
    rev16 w9, w9
    add x26, x20, x9
    add x10, x26, #4
    cmp x10, x25
    b.hi 8f
    cmp w24, #10
    b.hs 3f
    ldr w1, [x26], #4
    rev w1, w1
    mov x0, x19
    bl rc_tree
    ldr x9, [x19, #RC_BAD]
    cbnz x9, 9f
    cmp w24, #5
    b.eq 5f
3:  mov x0, x26
    mov x1, x25
    bl rc_var
    cbz x1, 8f
    mov x26, x1
    mov x1, x0                      // the length of what the cell holds
    cmp w24, #13
    b.ne 4f
    str x1, [x19, #RC_TMP]
    mov x0, x26
    mov x1, x25
    bl rc_var
    cbz x1, 8f
    mov x26, x1
    ldr x1, [x19, #RC_TMP]
4:  mov x0, x19
    mov x2, x26
    mov x3, x25
    mov x4, x24
    bl rc_rest
    ldr x9, [x19, #RC_BAD]
    cbnz x9, 9f
5:  add x23, x23, #1
    b 2b
6:  cmp w24, #10
    b.hs 9f
    ldr w1, [x21, #8]
    rev w1, w1
    mov x0, x19
    bl rc_tree
    b 9f
8:  mov x9, #1
    str x9, [x19, #RC_BAD]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rc_rest(x0 = RC *, x1 = an entry's length, x2 = where it begins, x3 = the page's end, x4 = the page's kind): marks the pages that it goes on in
rc_rest:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #(RC_DBX + DB_USABLE)]
    sub x10, x9, #12
    lsl x10, x10, #5
    mov x11, #255
    udiv x10, x10, x11
    sub x10, x10, #23               // the least that stays here
    sub x12, x9, #35
    cmp w4, #13
    b.eq 1f
    sub x12, x9, #12
    lsl x12, x12, #6
    udiv x12, x12, x11
    sub x12, x12, #23
1:  cmp x1, x12                     // the most
    b.ls 9f
    sub x13, x9, #4
    sub x14, x1, x10
    udiv x11, x14, x13
    msub x14, x11, x13, x14
    add x14, x14, x10
    cmp x14, x12
    csel x14, x14, x10, ls
    add x2, x2, x14
    add x9, x2, #4
    cmp x9, x3
    b.hi 8f
    ldr w1, [x2]
    rev w1, w1
2:  mov x0, x19
    bl rc_mark
    cbz x0, 9f
    ldr w1, [x0]
    rev w1, w1
    cbnz w1, 2b
    b 9f
8:  mov x9, #1
    str x9, [x19, #RC_BAD]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_first(x0 = RC *, x1 = the root of an index) -> the kind of the first value of its first entry (SQLite's serial type), or -1 without one
rc_first:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov w20, w1
    mov x21, #40                    // no tree is that deep
1:  add x0, x19, #RC_DBX
    mov x1, x20
    bl SYM(db_page)
    cbz x0, 8f
    ldr x1, [x19, #(RC_DBX + DB_USABLE)]
    add x1, x1, x0
    ldrb w9, [x0]
    ldrh w10, [x0, #3]
    cbz w10, 8f
    cmp w9, #10
    b.eq 2f
    cmp w9, #2
    b.ne 8f
    ldrh w10, [x0, #12]
    rev16 w10, w10
    add x10, x0, x10
    add x11, x10, #4
    cmp x11, x1
    b.hi 8f
    ldr w20, [x10]
    rev w20, w20
    sub x21, x21, #1
    cbnz x21, 1b
    b 8f
2:  ldrh w10, [x0, #8]
    rev16 w10, w10
    mov x21, x1
    add x0, x0, x10
    bl rc_var
    cbz x1, 8f
    mov x0, x1
    mov x1, x21
    bl rc_var                       // the length of the kinds
    cbz x1, 8f
    mov x0, x1
    mov x1, x21
    bl rc_var
    cbz x1, 8f
    b 9f
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rc_ends(x0 = p, x1 = n, x2 = the end, x3 = its length) -> 1 if the text ends with it
rc_ends:
    cmp x1, x3
    b.lo 2f
    sub x9, x1, x3
    add x0, x0, x9
1:  cbz x3, 3f
    ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    sub x3, x3, #1
    cmp w9, w10
    b.eq 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// rc_row(const DB_ROW *, RC *): one row of the schema: marks its pages. An index with a condition: does its first entry meet it? NULL and 0 come
// first, so that one tells. Older engines wrote every row into those indexes, and the check that follows a recovery finds that
rc_row:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: DB_VAL[5]
    mov x19, x1
    add x1, sp, #48
    mov x9, #0
1:  add x10, x1, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #112
    b.lo 1b
    str xzr, [sp, #160]
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x20, [sp, #(48 + 3 * DV_SIZE + DV_INT)]
    cbz x20, 9f                     // a view, a trigger
    mov x0, x19
    mov x1, x20
    bl rc_tree
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x21, x22, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    // a condition at all?
    mov x9, #0
2:  mov x10, #rc_s_where_len
    add x10, x10, x9
    cmp x10, x22
    b.hi 9f
    mov x0, x21
    mov x1, x10
    ADDR x2, rc_s_where
    mov x3, #rc_s_where_len
    str x9, [x19, #RC_TMP]
    bl rc_ends
    ldr x9, [x19, #RC_TMP]
    add x9, x9, #1
    cbz x0, 2b
    mov x0, x21
    mov x1, x22
    ADDR x2, rc_s_notnull
    mov x3, #rc_s_notnull_len
    bl rc_ends
    cbnz x0, 3f
    mov x0, x21
    mov x1, x22
    ADDR x2, rc_s_one
    mov x3, #rc_s_one_len
    bl rc_ends
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    bl rc_first
    cbz x0, 7f
    cmp x0, #8                      // the number 0
    b.eq 7f
    b 9f
3:  mov x0, x19
    mov x1, x20
    bl rc_first
    cbnz x0, 9f
7:  mov x9, #1
    str x9, [x19, #RC_NULLED]
    b 9f
8:  mov x9, #1
    str x9, [x19, #RC_BAD]
9:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// int64_t recover_unsound(const char *path): the same of a database that nobody has asked about yet
FN(recover_unsound)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    str x19, [x0, #(RC_PARTS + FP_PATH)]
    bl rc_unsound
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(recover_unsound)

// rc_unsound(RC *) -> 1 if a recovery of these files fails for a reason that the port can't word yet: rows in an index that its condition leaves
// out, or pages that nothing uses, or another number of free pages in the header than in their list: br's engine takes that for damage (and repairs it, and
// so changes the WAL that it had to leave alone)
rc_unsound:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str xzr, [sp, #48]              // how many of them are in the list
    mov x19, x0
    ldr x0, [x19, #(RC_PARTS + FP_PATH)]
    add x1, x19, #RC_DBX
    bl SYM(heal_open_any_schema)
    cbnz x0, 8f
    ldr x0, [x19, #(RC_DBX + DB_PAGE_COUNT)]
    lsr x9, x0, #28
    cbnz x9, 7f
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [x19, #RC_OWN]
    mov x0, x19
    mov x1, #1
    bl rc_tree
    add x0, x19, #RC_DBX
    mov w1, #1
    ADDR x2, rc_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x9, [x19, #RC_NULLED]
    cbnz x9, 7f
    // the free pages
    ldr x20, [x19, #(RC_DBX + DB_MAIN)]
    ldr w9, [x20, #52]
    cbnz w9, 8f                     // it has pages of another kind too, and br's engine doesn't look for unused ones
    ldr w21, [x20, #32]
    rev w21, w21
1:  cbz w21, 3f
    mov x0, x19
    mov x1, x21
    bl rc_mark
    cbz x0, 8f
    mov x22, x0
    ldr w21, [x22]
    rev w21, w21
    ldr w20, [x22, #4]
    rev w20, w20
    ldr x9, [x19, #(RC_DBX + DB_USABLE)]
    lsr x9, x9, #2
    sub x9, x9, #2
    cmp x20, x9
    b.hi 8f
    ldr x9, [sp, #48]
    add x9, x9, x20
    add x9, x9, #1
    str x9, [sp, #48]
    add x22, x22, #8
2:  cbz x20, 1b
    ldr w1, [x22], #4
    rev w1, w1
    mov x0, x19
    bl rc_mark
    cbz x0, 8f
    sub x20, x20, #1
    b 2b
3:  ldr x9, [x19, #RC_BAD]          // that has words of its own (heal.S, wal.S)
    cbnz x9, 8f
    ldr x20, [x19, #(RC_DBX + DB_MAIN)]
    ldr w9, [x20, #36]              // .. and as many as the header says
    rev w9, w9
    ldr x10, [sp, #48]
    cmp x9, x10
    b.ne 7f
    ldr w9, [x20, #28]              // the header says how many pages there are, if it isn't an older program's
    rev w9, w9
    ldr x10, [x19, #(RC_DBX + DB_MAIN_PAGES)]
    ldr w11, [x20, #24]
    ldr w12, [x20, #92]
    cmp w11, w12
    csel x9, x9, x10, eq
    cmp x9, #0
    csel x9, x10, x9, eq
    cmp x9, x10
    csel x9, x9, x10, lo
    ldr x11, [x19, #(RC_DBX + DB_PAGE_SIZE)]    // the page at 1 GiB is never used
    mov x12, #0x40000000
    udiv x12, x12, x11
    cmp x12, x9
    csetm x12, lo
    add x9, x9, x12
    ldr x10, [x19, #RC_OWNED]
    cmp x9, x10
    b.eq 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_looks(x0 = 1 if the environment takes the quick way of reading away) -> 1 for a command that only looks: br mends nothing before it
rc_looks:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: LINE
    mov x20, x0
    bl SYM(line_cmd_id)
    tbnz x0, #63, 8f
    mov x19, x0
    cmp x19, #CMD_SYNC
    b.eq 5f
    cbnz x20, 8f
    ADDR x1, rc_reads
    bl rc_among
    cbz x0, 8f
    cmp x19, #CMD_LABEL_LIST
    b.ne 1f
    mov x0, x19
    add x1, sp, #32
    bl rc_line
    cbnz x0, 8f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbnz w9, 8f
1:  mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 8f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 8f
    b 7f
5:  mov x0, x19
    add x1, sp, #32
    bl rc_line
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbnz x0, 7f
    add x0, sp, #32
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t recover_ours(const char *db, size_t n) -> 1 if the engine's two files beside the database, -fsqlite-ns-gate and -use, aren't both there, or if they name this database. 0:
// they name another one, as in a copied tracker, or none
BSS_SYM(g_rc_unwritten, 8, 3)       // 1: that record is empty, and the WAL has lost its index
FN(recover_ours)
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: the record, [sp, #96]: what it should say behind its first 10 bytes, [sp, #128]: STAT_STRUCT
    mov x19, x0
    mov x20, x0
    mov x21, x1
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x9, #0
1:  ldrb w10, [x20, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x21
    b.lo 1b
    mov x20, x0
    add x21, x0, x21
    ADDR x9, rc_gate
    ldp x10, x11, [x9]
    stp x10, x11, [x21]
    str xzr, [x21, #16]
    add x1, sp, #128
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 7f
    ADDR x9, rc_use
    ldp x10, x11, [x9]
    stp x10, x11, [x21]
    mov x0, x20
    add x1, sp, #128
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 7f
    cbnz x0, 8f
    ldr x9, [sp, #(128 + STAT_SIZE_OFF)]
    cbz x9, 5f
    cmp x9, #40
    b.ne 8f
    mov x0, x20
    add x1, sp, #48
#ifdef OS_WIN
    mov x2, #40
#else
    mov x2, #32
#endif
    bl rc_head
    cbnz x0, 8f
    strb wzr, [x21]                 // the database itself
#ifdef OS_WIN
    mov x0, x20
    add x1, sp, #96
    bl SYM(sys_win_file_id)
    cbnz x0, 8f
    add x0, sp, #48
    ADDR x1, rc_use_head
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 8f
    add x0, sp, #57
    add x1, sp, #96
    mov x2, #25
    bl SYM(k_equal)
    b 9f
#endif
    mov x0, x20
    add x1, sp, #128
    bl SYM(sys_stat)
    cbnz x0, 8f
#ifdef OS_MAC
    ldrsw x9, [sp, #128]            // st_dev
#else
    ldr x9, [sp, #128]
#endif
    ldr x10, [sp, #(128 + STAT_INO_OFF)]
    rev x9, x9
    rev x10, x10
    stp x9, x10, [sp, #96]
    add x0, sp, #48
    ADDR x1, rc_use_head
    mov x2, #10
    bl SYM(k_equal)
    cbz x0, 8f
    add x0, sp, #58
    add x1, sp, #96
    mov x2, #16
    bl SYM(k_equal)
    b 9f
5:  ADDR x9, rc_s2             // an empty record is written by whoever comes first: ours, unless the WAL has lost its index
    ldr w9, [x9]
    str w9, [x21]
    strb wzr, [x21, #4]
    mov x0, x20
    add x1, sp, #128
    bl SYM(sys_stat)
    cbz x0, 7f
    ADDR x9, rc_s1
    ldr w9, [x9]
    str w9, [x21]
    mov x0, x20
    add x1, sp, #128
    bl SYM(sys_stat)
    cbnz x0, 7f
    ldr x9, [sp, #(128 + STAT_SIZE_OFF)]
    cmp x9, #32
    b.lo 7f
    ADDR x9, SYM(g_rc_unwritten)
    mov x10, #1
    str x10, [x9]
    b 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret
END(recover_ours)
RODATA
rc_env_db: .asciz "FSQLITE_TRUSTED_UNIX_DATABASE"
rc_env_gid: .asciz "FSQLITE_TRUSTED_UNIX_GID"
TEXT
// rc_ledger(const char *db, size_t n) -> 1 if its -fsqlite-ns-use is longer than one record
rc_ledger:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x1, #32
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x9, rc_use
    ldp x10, x11, [x9]
    add x9, x0, x20
    stp x10, x11, [x9]
    add x1, sp, #48
    bl SYM(sys_stat)
    mov x9, x0
    mov x0, #0
    cbnz x9, 3f
    ldr x9, [sp, #(48 + STAT_SIZE_OFF)]
    cmp x9, #40
    cset x0, hi
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret
// rc_trusted() -> 1 if one of the two is set
rc_trusted:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, rc_env_db
    bl SYM(env_find)
    cbnz x0, 1f
    ADDR x0, rc_env_gid
    bl SYM(env_find)
1:  cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #16
    ret
TEXT_LIT rc_unable, "unable to open database file: '"
// int64_t recover_unable(const char *db, size_t n, STR *said) -> 1 and br's words, if the database has other names and the engine's files name another
// one. 2 if it has other names, and br can read it. 3 if its WAL has other names, or that isn't known. Else 0
FN(recover_unable)
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR, [sp, #64]: STAT_STRUCT
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x1, #32
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
3:  ldrb w10, [x19, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    cmp x9, x20
    b.lo 3b
    ADDR x9, rc_dash_wal
    ldr x9, [x9]
    add x10, x22, x20
    str x9, [x10]
    mov x0, x22
    add x1, sp, #64
    bl SYM(sys_stat)
    mov x22, x0
    bl rc_trusted
    cbnz x0, 5f
    cbnz x22, 4f
    add x9, sp, #64
    RC_LINKS w10, x9
    cmp w10, #1
    mov x0, #3
    b.hi 9f
4:  mov x0, x19
    add x1, sp, #64
    bl SYM(sys_stat)
    cbnz x0, 7f
    add x9, sp, #64
    RC_LINKS w10, x9
    cmp w10, #1
    b.ls 7f
    mov x0, x19
    mov x1, x20
    bl SYM(recover_ours)
    cbnz x0, 6f
    ADDR x9, SYM(g_rc_unwritten)
    ldr x9, [x9]
    mov x0, #3
    cbnz x9, 9f
5:  ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, rc_unable
    mov x1, #rc_unable_len
    bl SYM(out_bytes)
    stp x19, x20, [sp, #48]
    mov x0, x19
    add x1, sp, #48
    bl SYM(path_real)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, rc_quote
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)
    mov x0, #1
    b 9f
6:  mov x0, #2
    b 9f
7:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret
END(recover_unable)
RODATA
rc_quote: .ascii "'"
rc_dash_wal: .asciz "-wal"
    .zero 3
rc_gate: .asciz "-fsqlite-ns-gate"
    .zero 7
rc_use: .asciz "-fsqlite-ns-use"
rc_use_head: .ascii "FSQLNS01\001\001"
TEXT

// rc_watch(RC *) -> 0 if the program may go on and read the files itself, 1 if br can't read them: its words are kept, or it isn't ported.
// storage/sqlite.rs, missing_read_only_wal_index: the -shm first, and the -wal only where there is no -shm
//   x19 RC  x20 which file  x21 where the output began  x22 1 if the database itself has another name
rc_watch:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    mov x1, #0
    bl rc_look
    cbnz x0, 7f
    mov x0, x19
    bl rc_names
    ldr x22, [x19, #RC_LINKED]
    str xzr, [x19, #RC_LINKED]      // the database's counts only if the engine's files name another one
    ldr x9, [x19, #RC_NO_DB]
    cbnz x9, 101f
    mov x0, x19
    bl rc_short_shut
    cbnz x0, 6f
    b 10f
101: mov x0, x19                    // with --no-db, a file that is no database, or that nobody can read, is for others
    bl rc_magic
    cbz x0, 7f
    ldr x0, [x19, #(RC_PARTS + FP_PATH)]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f                // .. or that br can't open to write
    bl SYM(sys_close)
10: mov x20, #2
1:  mov x0, x19
    mov x1, x20
    bl rc_look
    cbz x0, 2f
    tbz x0, #63, 4f
    mov x9, #FP_SIZE
    madd x9, x20, x9, x19
    ldr x9, [x9, #(RC_PARTS + FP_ERR)]
    cbnz x9, 6f
    ldr x9, [x19, #RC_NO_DB]        // beside an older schema br may read through a link that leads to a file: not ported
    cbnz x9, 12f
    mov x0, x19
    bl rc_newest
    cbnz x0, 12f
    mov x0, x19                     // and without a WAL nothing asks for its index
    mov x1, #1
    bl rc_look
    cmp x0, #1
    b.eq 7f
    cbnz x0, 13f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.hs 13f
    mov x9, #FP_SIZE                // br answers. The port does beside a link, and has other words where a folder is
    madd x9, x20, x9, x19
    ldr w9, [x9, #(RC_PARTS + FP_MODE)]
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.eq 6f
    b 7f
13: mov x9, #FP_SIZE
    madd x9, x20, x9, x19
    ldr x0, [x9, #(RC_PARTS + FP_PATH)]
    add x1, x19, #RC_STAT
    bl SYM(sys_stat)
    cbnz x0, 12f
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 6f
12: RC_PUT rc_pre1
    mov x0, x20
    bl rc_named
    RC_PUT rc_pre2
    b 5f
2:  mov x0, x19
    bl rc_names
    mov x9, #FP_SIZE
    madd x9, x20, x9, x19
    ldr x0, [x9, #(RC_PARTS + FP_PATH)]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 3f
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 6f
    RC_PUT rc_pre0
    mov x0, x20
    bl rc_named
    RC_PUT rc_pre3
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    b 5f
3:  bl SYM(sys_close)
    ldp x0, x1, [x19, #(RC_PARTS + FP_PATH)]
    bl SYM(recover_ours)
    cbz x0, 30f
    cmp x20, #2
    b.eq 35f
    mov x0, x19                     // it finds out by itself what the WAL has. An empty -journal stops its private copy, with a path made by chance: not ported
    mov x1, #3
    bl rc_look
    mov x22, x0
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.lo 39f
    ldp x0, x1, [x19, #(RC_PARTS + FP_PATH)]
    bl rc_ledger                    // .. and so does a list of more than one database without its gate
    cbnz x0, 6f
39: cbnz x22, 7f
    ldr x9, [x19, #(RC_PARTS + 3 * FP_SIZE + FP_LEN)]
    cbnz x9, 7f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.lo 7f
    b 6f
35:
    mov x22, #0                     // .. and how many names the database has doesn't matter
    b 31f
30: cbz x22, 31f
    str x22, [x19, #RC_LINKED]
31: cmp x20, #2
    b.eq 20f
    // no -shm: the engine makes none for a file that it may only read, so it can't read one with a WAL. For an older schema the migration's own
    // look comes first, if nothing is to be written
    cbnz x22, 32f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.lo 7f
    ldr x9, [x19, #RC_NO_DB]
    cbnz x9, 33f
    mov x0, x19
    bl rc_newest
    cbnz x0, 32f
    mov x0, x19                     // an empty -journal: br's copy of the database fails there, not ported
    mov x1, #3
    bl rc_look
    cbnz x0, 36f
    ldr x9, [x19, #(RC_PARTS + 3 * FP_SIZE + FP_LEN)]
    cbz x9, 6f
36: ldr x9, [x19, #RC_SU]           // the port looks at an issues.jsonl that isn't a file before it looks at the older schema, br behind it
    ldr x1, [x9, #SU_JSONL]
    cbz x1, 34f
    mov x0, #AT_FDCWD
    add x2, x19, #RC_STAT
    bl SYM(sys_statat)
    cbnz x0, 34f
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 6f
34: mov x0, x19
    bl rc_lease
    cbnz x0, 6f
    b 7f
32: ldr x9, [x19, #RC_NO_DB]
    cbnz x9, 33f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.ne 35f
    ldr x9, [x19, #RC_SU]           // sync --status warns of the database, and then has words of its own for an issues.jsonl that isn't a file
    ldr x1, [x9, #SU_JSONL]
    cbz x1, 35f
    mov x0, #AT_FDCWD
    add x2, x19, #RC_STAT
    bl SYM(sys_statat)
    cbnz x0, 35f
    add x9, x19, #RC_STAT
    RC_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 6f
35: mov x0, x19
    bl rc_lease
    cbnz x0, 6f
33: RC_PUT rc_pre_open
    mov x0, x19
    add x1, x19, #RC_PARTS
    bl rc_whole
    RC_PUT rc_pre_quote
5:  mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    ldr x0, [x19, #RC_SU]
    mov x1, #(3 | 32)               // REFUSE_KIND_IO | REFUSE_FAULT
    add x2, sp, #48
    bl SYM(open_refused)
6:  mov x0, #1
    b 9f
4:  cmp x20, #2
    b.ne 7f                         // neither of them
    mov x20, #1
    b 1b
20: // there is a -shm, a file: what it says counts, and the WAL may even be a link, unless the index is lost
    cbnz x22, 32b
    mov x9, #1
    str x9, [x19, #RC_WATCH]
    mov x0, x19
    mov x1, #1
    bl rc_look
    cmp x0, #1
    b.eq 7f
    cbz x0, 21f
    ldr x9, [x19, #RC_NO_DB]        // .. and is there a mode to put right, br looks at the WAL by itself before that
    cbz x9, 28f
    ldr x9, [x19, #RC_SU]
    add x0, x9, #SU_DB
    add x1, sp, #48
    bl SYM(wal_loose)
    tbnz x0, #63, 6b
    mov x20, #1
    cbnz x0, 12b
    mov x20, #2
28: ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_MODE)]
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.ne 25f
    mov x0, #-E_ISDIR               // whatever the index says
    b 24f
25: mov x9, #1
    str x9, [x19, #RC_FOLLOW]
    mov x0, x19
    mov x1, #1
    bl rc_look
    cbnz x0, 27f
    mov x0, x19
    bl rc_lost
    cmp x0, #4
    csel x0, xzr, x0, eq
    str xzr, [x19, #RC_FOLLOW]
    cbz x0, 22f
    RC_PUT rc_pre_odd
    b 5b
22: ldr x9, [x19, #RC_NO_DB]
    cbnz x9, 7f
    mov x0, x19
    bl rc_newest
    cbz x0, 6b                      // an older schema: not ported
    b 7f
21: mov x0, x19
    bl rc_names
    ldr x0, [x19, #(RC_PARTS + FP_SIZE + FP_PATH)]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 23f
24: add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 6b
    RC_PUT rc_pre_io
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    b 5b
23: bl SYM(sys_close)
    ldr x9, [x19, #RC_LINKED]
    cbz x9, 7f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_LEN)]
    cmp x9, #32
    b.lo 7f
    ldr x9, [x19, #(RC_PARTS + 2 * FP_SIZE + FP_LEN)]
    cmp x9, #96                     // too short to say anything: lost for br, whatever the port calls it
    b.lo 26f
    mov x0, x19
    bl rc_lost
    cmp x0, #4
    csel x0, xzr, x0, eq
    cbz x0, 7f
26:
    RC_PUT rc_pre_hard
    b 5b
27: // no file, or it leads to none. With --no-db that is no WAL at all, unless it's a folder; else it isn't ported
    str xzr, [x19, #RC_FOLLOW]
    ldr x9, [x19, #RC_NO_DB]
    cbz x9, 6b
    cmp x0, #1
    b.eq 7f
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_ERR)]
    cbnz x9, 6b
    ldr x9, [x19, #(RC_PARTS + FP_SIZE + FP_MODE)]
    and w9, w9, #S_IFMT
    cmp w9, #S_IFIFO
    b.eq 7f
    cmp w9, #S_IFDIR
    b.ne 6b
    mov x0, #-E_ISDIR
    b 24b
7:  ADDR x9, SYM(g_rc_watched)
    mov x10, #1
    str x10, [x9]
7:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rc_magic(RC *) -> 1 if the database begins as one
rc_magic:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    // [sp, #16]: its first 96 bytes
    ldr x0, [x0, #(RC_PARTS + FP_PATH)]
    add x1, sp, #16
    mov x2, #96
    bl rc_head
    mov x9, x0
    mov x0, #0
    cbnz x9, 9f
    add x0, sp, #16
    ADDR x1, rc_sqlite
    mov x2, #16
    bl SYM(k_equal)
9:  ldp x29, x30, [sp], #112
    ret

// rc_beyond(RC *) -> 1 if the index is one that SQLite could have written but for this: more of its frames are written back than there are. The
// engine makes that one anew only in a copy, and stumbles: wal.S has its words
rc_beyond:
#ifdef OS_WIN
    mov x0, #0
    ret
#endif
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    // [sp, #16]: the index's first 104 bytes
    ldr x0, [x0, #(RC_PARTS + 2 * FP_SIZE + FP_PATH)]
    add x1, sp, #16
    mov x2, #104
    bl rc_head
    mov x9, x0
    mov x0, #0
    cbnz x9, 9f
    ldr w9, [sp, #16]
    mov w10, #0xe218                // 3007000
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 9f
    ldrb w9, [sp, #(16 + 12)]
    cmp w9, #1
    b.hi 9f
    ldr w9, [sp, #(16 + 96)]
    ldr w10, [sp, #(16 + 16)]
    cmp w9, w10
    b.ls 9f
    add x0, sp, #16
    mov x1, #40
    mov x2, #0
    bl rc_sum
    ldr x9, [sp, #(16 + 40)]
    cmp x0, x9
    cset x0, eq
9:  ldp x29, x30, [sp], #128
    ret

// rc_newest(RC *) -> 1 if the database's own header names the schema of today
rc_newest:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    // [sp, #16]: its first 96 bytes
    ldr x0, [x0, #(RC_PARTS + FP_PATH)]
    add x1, sp, #16
    mov x2, #96
    bl rc_head
    mov x9, x0
    mov x0, #0
    cbnz x9, 9f
    ldr w9, [sp, #(16 + 60)]
    rev w9, w9
    cmp w9, #19
    cset x0, eq
9:  ldp x29, x30, [sp], #112
    ret

// rc_lease(RC *) -> 0, or 1 if the lease of those that have the database open can't be taken: br warns of that, and then can't take the lock
rc_lease:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldr x0, [x19, #RC_SU]
    mov x1, #HOLD_OPENERS_SH
    add x2, x19, #RC_HOLD
    bl SYM(hold_take)
    cbnz x0, 8f
    add x0, x19, #RC_HOLD
    bl SYM(hold_drop)
    mov x0, #0
    b 9f
8:  ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_OUT_LEN]
    mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rc_names(RC *): behind rc_look, that this file has more than one name (leaf)
rc_names:
    add x9, x0, #RC_STAT
    RC_LINKS w10, x9
    cmp x10, #1
    b.eq 1f
    mov x10, #1
    str x10, [x0, #RC_LINKED]
1:  ret

// rc_named(x0 = which file): WAL or SHM goes out
rc_named:
    ADDR x9, rc_n_wal
    ADDR x10, rc_n_shm
    cmp x0, #1
    csel x0, x9, x10, eq
    mov x1, #3
    b SYM(out_bytes)

// uint64_t recover_looks(uint64_t disabled): 1 for a command that only looks, so that br mends nothing before it
FN(recover_looks)
    b rc_looks
END(recover_looks)

// void recover_startup(const SETUP *setup, uint64_t disabled): only SU_DB of the setup has to be known, and whether there is a database at all is
// setup_no_db's to say. disabled: 1 if BR_DISABLE_READ_ONLY_FAST_OPEN is set. It returns if the program may go on
FN(recover_startup)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x9, SYM(g_rc_asked)        // once: another tracker that this command opens isn't asked
    ldr x10, [x9]
    cbnz x10, 9f
    mov x10, #1
    str x10, [x9]
    mov x20, x0
    mov x21, x1
    ldr x9, [x20, #(SU_DB + 8)]
    cbz x9, 9f
    mov x0, #RC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    bl SYM(setup_no_db)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ubfx x9, x9, #1, #1             // F_NO_DB, for a command that reads no settings
    orr x9, x9, x0
    str x9, [x19, #RC_NO_DB]
    str x20, [x19, #RC_SU]
    mov x20, #0
1:  mov x9, #FP_SIZE
    mul x9, x20, x9
    add x9, x9, x19
    add x0, x9, #(RC_PARTS + FP_PATH)
    ldr x9, [x19, #RC_SU]
    ldp x1, x2, [x9, #SU_DB]
    ADDR x9, rc_suffixes
    ldr x3, [x9, x20, lsl #3]
    bl rc_join
    add x20, x20, #1
    cmp x20, #RC_NPARTS
    b.lo 1b
    ldr x9, [x19, #RC_NO_DB]
    cbz x9, 7f
    bl SYM(open_refused_disposition)
    cmp x0, #1                      // it changes something: br looks for a pending merge even then
    b.ne 9f
    b 71f
7:  mov x0, x19
    bl rc_hidden
    cbz x0, 70f
    mov x0, x21
    bl rc_looks
    cbnz x0, 8f                     // it doesn't look at that, and makes a database: not ported
    mov x0, x21
    bl rc_asks
    cbz x0, 9f
    ldp x0, x1, [x19, #RC_FILE]     // before any lock
    mov x2, #1
    bl rc_over
70: mov x0, x21
    bl rc_looks
    cbz x0, 10f
71:
    mov x0, x19
    bl rc_watch
    cbnz x0, 8f
    b 9f
10: mov x0, x19
    bl rc_lost
    mov x20, x0
    cbnz x0, 14f
    mov x0, x19                     // nothing to mend. But beside a database an empty WAL that nobody may write stops br, with words that aren't ported
    mov x1, #0
    bl rc_look
    cbnz x0, 9f
    mov x0, x19
    bl rc_short_shut
    cbz x0, 9f
    mov x0, x21
    bl rc_asks
    cbnz x0, 8f
    b 9f
14: ldr x9, [x19, #RC_SU]
    ldp x0, x1, [x9, #SU_DB]
    bl SYM(wal_moving)
    cbnz x0, 10b                    // perhaps a commit was only half to be seen
    bl SYM(file_is_shut)
    cbnz x0, 8f
    mov x0, x21
    bl rc_asks
    cbz x0, 9f
    cmp x20, #4
    b.eq 12f
    cmp x20, #3
    b.ne 11f
    ldp x0, x1, [x19, #RC_FILE]     // before any lock
    ldr x9, [x19, #RC_IO]
    mov x10, #1
    cmp x9, #0
    cinc x2, x10, eq
    bl rc_over
11: mov x0, x19
    bl rc_wal
    cmp x20, #1
    b.ne 2f
    mov x0, x19
    ADDR x1, rc_frames
    mov x2, #rc_frames_len
    bl rc_refuse
2:  mov x0, x19
    bl rc_beyond
    cbnz x0, 9f
    mov x0, x19
    bl rc_locks
    mov x0, x19
    bl rc_prior
    tbnz x0, #63, 8f
    cbz x0, 3f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    RC_PUT rc_again1
    ldp x0, x1, [x19, #RC_STAGE]
    bl SYM(out_bytes)
    RC_PUT rc_again2
    ldp x0, x1, [x19, #RC_ERROR]
    bl SYM(out_bytes)
    RC_PUT rc_again3
    ldp x0, x1, [x19, #RC_BACKUP]
    bl SYM(out_bytes)
    RC_PUT rc_again4
    mov x0, x20
    add x1, x19, #RC_TMP
    bl SYM(out_taken)
    mov x0, x19
    ldp x1, x2, [x19, #RC_TMP]
    bl rc_refuse
3:  bl rc_trusted                   // br's private recovery fails then
    cbnz x0, 8f
    ldr x9, [x19, #RC_SU]           // .. and where the engine has written down more than one database, too
    ldp x0, x1, [x9, #SU_DB]
    bl rc_ledger
    cbnz x0, 8f
    mov x0, x19
    bl rc_sound
    cbz x0, 8f
    ADDR x9, SYM(g_rc_mended)       // rc_unsound opens the database as well
    mov x10, #1
    str x10, [x9]
    mov x0, x19
    bl rc_unsound
    cbnz x0, 8f
    ldr x0, [x19, #RC_SU]           // a fault in its indexes, too
    add x0, x0, #SU_DB
    bl SYM(copy_index_fault)
    cbz x0, 9f
    cmp x0, #1
    b.eq 8f
    ldr w9, [x19, #(RC_DBX + DB_USER_VERSION)]
    cmp w9, #19                     // what an older one looks like isn't known there
    b.ne 9f
8:  bl SYM(command_ends)
12: mov x0, x19
    bl rc_locks
    str xzr, [x19, #(RC_HOLD + H_TIMEOUT_MS)]
    ldr x0, [x19, #RC_SU]
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX | HOLD_USE_TIMEOUT)
    add x2, x19, #RC_HOLD
    bl SYM(hold_take)
    cbnz x0, 8b                     // somebody has it open: br leaves the file there
    ldr x0, [x19, #RC_SU]
    bl SYM(wal_quarantine_torn_locked)
    mov x20, x0
    add x0, x19, #RC_HOLD
    bl SYM(hold_drop)
    cbnz x20, 8b
    bl SYM(changes_done)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(recover_startup)

RODATA
rc_slash: .asciz "/"

NOTE_STACK
