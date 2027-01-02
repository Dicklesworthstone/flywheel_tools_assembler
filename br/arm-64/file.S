// file.S (arm64): locks, database opener lease, .br_history backup/pruning, atomic file replacement, and last-touched.
// Rules: SPEC.md S8, S12.4, S12.9, S12.10, S13.6, S13.7; beads_rattle shell/src/{write,lease,doctordb,brerror}.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "hold.h"
#include "line.h"
#include "db.h"

#define S_IFMT   0xF000
#define S_IFIFO  0x1000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000
#define S_IWUSR  0x0080

#define FSF_FAST_OPEN_DIS   1
#define FSF_JSONL_EACCES    2
#define FSF_DB_BAD          4
#define FSF_DIR_UNWRITABLE  8
#define FSF_AFTER_MAKES_DB  16
#define FSF_SHARED          32
#define FSF_OPENS_BIT       9       // 512: the caller opens the storage, also with a command that isn't among those

#define REFUSE_KIND_DB       0
#define REFUSE_KIND_CONFLICT 1
#define REFUSE_KIND_CONFIG   2
#define REFUSE_WARN_ONLY     8
#define REFUSE_FAULT         32

#define E_INTR   4
#define E_IO     5
#define E_NOTDIR 20
#define E_ISDIR  21
#define E_INVAL  22
#define E_ROFS   30
#ifdef OS_MAC
#define E_LOOP   62
#else
#define E_LOOP   40
#endif

#define DEFAULT_TIMEOUT_MS 30000
#define OPENER_WAIT_MS     5000
#define POLL_MS            10
#define WAITER_POLL_MS     25
#define WAITER_ATTEMPTS    64
#define W_FD               0
#define W_DEV              8
#define W_INO              16
#define W_QDEV             24
#define W_QINO             32
#define W_PATH             40        // STR (16)
#define W_NAME             56        // char[48] (44 + NUL)
#define W_SIZE             112
#define CANON_BUF          4096
#define DIR_BUF            16384
#define MAX_SYMLINKS       40
#define MAX_WALK_DEPTH     128

#define HIST_MOST_COPIES   100
#define HIST_MOST_AGE_SEC  2592000   // 30 * 86400
#define HIST_LEAST_SECS    5
#define HIST_BUDGET        1073741824

// Saved history entry (64 bytes)
#define SV_NAME            0         // STR (16), NUL-terminated
#define SV_SEC             16        // i64
#define SV_NS              24        // u32
#define SV_FLAGS           28        // u32: bit0=ours, bit1=protected, bit2=has_sidecar
#define SV_SIZE            32        // u64
#define SV_SIDECAR_SIZE    40        // u64
#define SV_SHA             48        // STR (16)
#define SV_STRUCT_SIZE     64

#define SVF_OURS           1
#define SVF_PROTECTED      2
#define SVF_SIDECAR        4

// Load st_mode from stat buffer in `base` into `dst` (w register)
.macro LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

// Load st_nlink from stat buffer in `base` into `dst` (w register)
.macro LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

// Load st_dev from stat buffer in `base` into `dst` (x register)
.macro LOAD_DEV dst, base
#ifdef OS_MAC
    ldrsw \dst, [\base]
#else
    ldr \dst, [\base]
#endif
.endm

RODATA
.p2align 3
f_sec_to_1970:     .quad 74784816000     // 865565 * 86400
f_const_86400:     .quad 86400
f_const_146097:    .quad 146097
f_const_1000000:   .quad 1000000
f_const_budget:    .quad HIST_BUDGET
f_const_age_sec:   .quad HIST_MOST_AGE_SEC
f_u64_max_div10:   .quad 1844674407370955161

f_hex_digits:      .ascii "0123456789abcdef"

// Lock tags (lengths include the trailing NUL byte!)
TEXT_LIT f_tag_db_write,    "beads-rust-database-write-authority-v1\0"
TEXT_LIT f_tag_jsonl_write, "beads-rust-jsonl-write-authority-v1\0"
TEXT_LIT f_tag_openers,     "beads-rust-database-openers-v1\0"

f_form_db_write:    .asciz ".br-db-write-"
f_form_jsonl_write: .asciz ".br-jsonl-write-"
f_form_openers:     .asciz ".br-db-openers-"
f_suf_lock:         .asciz ".lock"
f_suf_trans_lock:   .asciz ".transition.lock"
f_name_write_lock:  .asciz ".write.lock"
f_name_waiters_dir: .asciz ".write-waiters.lock"
f_suf_waiter:       .asciz ".waiter"
f_suf_orp_sc:       .asciz ".orphaned-sidecar"
f_suf_reb_fail:     .asciz ".rebuild-failed"
f_name_sync_lock:   .asciz ".sync.lock"
f_name_recovery:    .asciz ".br_recovery"
f_name_history:     .asciz ".br_history"
f_name_last_touch:  .asciz "last-touched"
f_env_cache:        .asciz "BEADS_CACHE_DIR="
f_name_config_yaml: .asciz "config.yaml"
f_name_issues:      .asciz "issues"
f_suf_jsonl:        .asciz ".jsonl"
f_suf_meta_json:    .asciz ".meta.json"
f_suf_wal:          .asciz "-wal"
f_suf_shm:          .asciz "-shm"
f_suf_journal:      .asciz "-journal"
f_suf_wal_cert:     .asciz "-wal-cert"
f_suf_wal_cert_hd:  .asciz "-wal-cert-head"
f_suf_ns_gate:      .asciz "-fsqlite-ns-gate"
f_suf_ns_use:       .asciz "-fsqlite-ns-use"
f_suf_mig_state:    .asciz ".fsqlite-migration-state"
f_sqlite_magic:     .ascii "SQLite format 3\0"
f_dot:              .asciz "."
f_slash:            .asciz "/"
f_proc_cwd:         .asciz "/proc/self/cwd"

f_opt_lock_timeout:    .asciz "--lock-timeout"
f_opt_lock_timeout_eq: .asciz "--lock-timeout="
f_opt_dashdash:        .asciz "--"
f_opt_flush_only:      .asciz "--flush-only"
f_opt_status:          .asciz "--status"
f_opt_dry_run:         .asciz "--dry-run"
f_opt_import_only:     .asciz "--import-only"
f_opt_merge:           .asciz "--merge"
f_opt_reconcile:       .asciz "--reconcile"
f_opt_rec_add:         .asciz "--reconcile-additive"
f_opt_mig_src:         .asciz "--migrate-source-repo-path"

f_env_pwd:          .asciz "PWD="
f_env_no_color:     .asciz "NO_COLOR="
f_env_term:         .asciz "TERM="
f_env_no_history:   .asciz "BD_NO_HISTORY="
f_env_hist_min:     .asciz "BR_HISTORY_MIN_INTERVAL_SECS="
f_env_hist_max:     .asciz "BR_HISTORY_MAX_BYTES="
f_str_dumb:         .asciz "dumb"
f_str_relative:     .asciz "relative"
f_str_absolute:     .asciz "absolute"
f_str_target:       .asciz "target"
f_str_kind:         .asciz "kind"
f_str_path:         .asciz "path"
f_str_protected:    .asciz "protected"
f_str_raw_sha256:   .asciz "raw_sha256"

f_role_workspace:   .asciz "workspace write lock"
f_role_db:          .asciz "database-family write lock"
f_role_jsonl:       .asciz "JSONL-family write lock"
f_role_openers:     .asciz "database opener lease"
f_role_sync:        .asciz "sync lock"
f_role_db_auth:     .asciz "database write authority"
f_role_db_leaf:     .asciz "configured database leaf"
f_role_jsonl_leaf:  .asciz "JSONL authority leaf"
f_desc_db_auth:     .asciz "database-authority"
f_desc_jsonl_auth:  .asciz "jsonl-authority"
f_desc_ext_path:    .asciz "external-path"

f_code_db_locked:   .asciz "DATABASE_LOCKED"
f_code_cfg_err:     .asciz "CONFIG_ERROR"

TEXT_LIT f_hint_retry,    "Retry after the active writer finishes; investigate a stuck process if contention persists. Do not delete the lock file."
TEXT_LIT f_hint_noretry,  "Inspect the operation state before retrying: this authority may be acquired after writes. Do not delete the lock file or blindly repeat the primary mutation."

TEXT_LIT f_msg_to_1,      "Timed out after "
TEXT_LIT f_msg_to_2,      "ms waiting for write lock ("
TEXT_LIT f_msg_to_3,      ") at "
TEXT_LIT f_msg_cfg_pfx,   "Configuration error: "
TEXT_LIT f_msg_unsafe_1,  "Refusing unsafe "
TEXT_LIT f_msg_unsafe_2,  " path "
TEXT_LIT f_msg_unsafe_sp, " "
TEXT_LIT f_msg_unsafe_3,  ": expected a regular file, not a symlink or special file"
TEXT_LIT f_msg_open_1,    "Failed to open "
TEXT_LIT f_msg_inspect_1, "Failed to inspect "
TEXT_LIT f_msg_open_2,    " at "
TEXT_LIT f_msg_colon_sp,  ": "
TEXT_LIT f_msg_open_perm, ": Permission denied (os error 13)"
TEXT_LIT f_msg_trav_par, "Could not securely traverse JSONL parent "
TEXT_LIT f_msg_open_os,   ": os error "
TEXT_LIT f_msg_open_rp,   ")"
TEXT_LIT f_msg_wal_skip,  "WAL checkpoint skipped: another br process has the database open (FrankenSQLite checkpoints are only safe for a sole opener)"
TEXT_LIT f_msg_pinned_1,  "Could not open pinned JSONL leaf "
TEXT_LIT f_msg_eexist,    "File exists (os error 17)"
TEXT_LIT f_msg_eacces,    "Permission denied (os error 13)"
TEXT_LIT f_msg_op_to_1,   "Database opener admission timed out after "
TEXT_LIT f_msg_op_to_2,   "ms at "
TEXT_LIT f_msg_op_to_3,   "; a peer is performing exclusive maintenance"
TEXT_LIT f_msg_ex_to_1,   "another process has had the database open for "
TEXT_LIT f_msg_ex_to_2,   "ms at "
TEXT_LIT f_msg_ex_to_3,   "; try again or pass --lock-timeout"
TEXT_LIT f_msg_wq_1,      "Workspace write waiter queue "
TEXT_LIT f_msg_wq_dir,    "expected a directory, not a symlink or special file"
TEXT_LIT f_msg_wq_reg,    "expected a regular file, not a symlink or special file"
TEXT_LIT f_msg_wq_utf8,   "non-UTF-8 waiter name"
TEXT_LIT f_msg_wq_unexp,  "unexpected waiter entry"
TEXT_LIT f_msg_wq_seq,    "waiter sequence exhausted"
TEXT_LIT f_msg_wq_alloc,  "waiter name allocation exhausted"
TEXT_LIT f_msg_wq_gone,   "waiter registration changed or disappeared"
TEXT_LIT f_msg_wq_sym_1,  "JSONL leaf for "
TEXT_LIT f_msg_wq_sym_2,  " must not be a symlink"
TEXT_LIT f_msg_wq_opn_1,  "Could not open pinned JSONL leaf "

TEXT_LIT f_desc_mid,      " sha256="
TEXT_LIT f_err_hdr,       "Error: "
TEXT_LIT f_err_hdr_col,   "\x1b[31mError:\x1b[0m "
TEXT_LIT f_hint_hdr,      "\nHint: "
TEXT_LIT f_hint_hdr_col,  "\n\x1b[33mHint:\x1b[0m "
TEXT_LIT f_nl,            "\n"

TEXT_LIT f_je_1,          "{\n  \"error\": {\n    \"code\": "
TEXT_LIT f_je_2,          ",\n    \"message\": "
TEXT_LIT f_je_3,          ",\n    \"hint\": "
TEXT_LIT f_je_4,          ",\n    \"retryable\": "
TEXT_LIT f_je_5,          ",\n    \"context\": "
TEXT_LIT f_je_ctx_1,      "{\n      \"lock_role\": "
TEXT_LIT f_je_ctx_2,      ",\n      \"path\": "
TEXT_LIT f_je_ctx_3,      ",\n      \"timeout_ms\": "
TEXT_LIT f_je_ctx_4,      "\n    }"
TEXT_LIT f_je_end,        "\n  }\n}\n"
TEXT_LIT f_lit_null,      "null"
TEXT_LIT f_lit_true,      "true"
TEXT_LIT f_lit_false,     "false"

TEXT_LIT f_sc_1,          "{\"target\":{\"kind\":\""
TEXT_LIT f_sc_2,          "\",\"path\":"
TEXT_LIT f_sc_3,          "},\"protected\":false,\"raw_sha256\":\""
TEXT_LIT f_sc_3p,         "},\"protected\":true,\"raw_sha256\":\""
TEXT_LIT f_sc_4,          "\"}"
TEXT_LIT f_presalvage,    ".pre-salvage"

TEXT_LIT f_tmp_pre,       ".br_put.tmp."

TEXT

// ============================================================================
// Small local helpers
// ============================================================================

// f_c_len(const char *s): length before NUL
f_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// f_copy_n(uint8_t *dst, const uint8_t *src, uint64_t n): returns dst + n
f_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// f_copy_c(uint8_t *dst, const char *src): copies including NUL, returns pointer to NUL
f_copy_c:
1:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, #1
    ret

// f_c_eq(const char *a, const char *b): 1 if equal, else 0
f_c_eq:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// f_c_starts(const char *s, const char *pfx): 1 if s starts with pfx, else 0
f_c_starts:
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// f_str_eq_c(const uint8_t *p, uint64_t n, const char *cstr): 1 if equal, else 0
f_str_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// f_str_eq_ci_c(const uint8_t *p, uint64_t n, const char *lower_cstr): 1 if ASCII case-insensitive equal
f_str_eq_ci_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    sub w5, w4, #'A'
    cmp w5, #25
    b.hi 11f
    add w4, w4, #32
11: cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// f_put_dec(uint8_t *dst, uint64_t val): writes unsigned decimal digits, returns dst + len
f_put_dec:
    mov x9, x0                      // dst
    mov x10, x1                     // val
    mov x11, #10
    cbnz x10, 1f
    mov w12, #'0'
    strb w12, [x9], #1
    mov x0, x9
    ret
1:  mov x12, x9                     // start of digits
2:  cbz x10, 3f
    udiv x13, x10, x11
    msub x14, x13, x11, x10
    add w14, w14, #'0'
    strb w14, [x9], #1
    mov x10, x13
    b 2b
3:  // reverse [x12 .. x9)
    mov x0, x9                      // end (return value)
    sub x13, x9, #1
4:  cmp x12, x13
    b.hs 5f
    ldrb w14, [x12]
    ldrb w15, [x13]
    strb w15, [x12], #1
    strb w14, [x13], #-1
    b 4b
5:  ret

// f_put_dec_w(uint8_t *dst, uint64_t val, uint64_t width): writes zero-padded decimal of exact width, returns dst + width
f_put_dec_w:
    add x9, x0, x2                  // end
    mov x10, x9
    mov x11, #10
1:  cmp x10, x0
    b.ls 2f
    sub x10, x10, #1
    udiv x12, x1, x11
    msub x13, x12, x11, x1
    add w13, w13, #'0'
    strb w13, [x10]
    mov x1, x12
    b 1b
2:  mov x0, x9
    ret

// f_put_hex_u64(uint8_t *dst, uint64_t val, uint64_t digits): writes lowercase hex of `digits` nibbles, returns dst + digits
f_put_hex_u64:
    ADDR x9, f_hex_digits
    add x10, x0, x2                 // end
    mov x11, x10
1:  cmp x11, x0
    b.ls 2f
    sub x11, x11, #1
    and x12, x1, #15
    ldrb w13, [x9, x12]
    strb w13, [x11]
    lsr x1, x1, #4
    b 1b
2:  mov x0, x10
    ret

// f_trim_ws(const uint8_t *p, uint64_t n, STR *out): trims Unicode White_Space at both ends (write.rt::trimmed)
f_trim_ws:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2                     // out
    add x21, x0, x1                 // end
    mov x1, x21
    bl SYM(skip_white)
    mov x20, x0                     // left
1:  cmp x20, x21
    b.hs 4f
    mov x22, #3                     // try width 3, 2, 1
2:  cbz x22, 4f
    sub x9, x21, x20
    cmp x9, x22
    b.lo 3f
    sub x0, x21, x22
    mov x1, x21
    bl SYM(white)
    cmp x0, x22
    b.ne 3f
    sub x21, x21, x22
    b 1b
3:  sub x22, x22, #1
    b 2b
4:  sub x21, x21, x20
    stp x20, x21, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_parse_u64_exact(const uint8_t *p, uint64_t n, uint64_t *out):
// Parses non-empty ASCII decimal u64 without overflow. Returns 0 on success, -1 on error.
f_parse_u64_exact:
    cbz x1, 9f
    mov x3, #0                      // acc
    mov x4, #10
    ADDR x9, f_u64_max_div10
    ldr x5, [x9]                    // 1844674407370955161
1:  cbz x1, 8f
    ldrb w6, [x0], #1
    sub x1, x1, #1
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    cmp x3, x5
    b.hi 9f
    b.lo 2f
    cmp w6, #5                      // UINT64_MAX ends in 5
    b.hi 9f
2:  madd x3, x3, x4, x6
    b 1b
8:  str x3, [x2]
    mov x0, #0
    ret
9:  mov x0, #-1
    ret

// f_clock_ms(): current time in milliseconds (u64) via sys_clock
f_clock_ms:
    ENTER 32
    add x0, sp, #16
    bl SYM(sys_clock)
    ldp x9, x10, [sp, #16]
    mov x11, #1000
    mul x9, x9, x11
    ADDR x12, f_const_1000000
    ldr x12, [x12]
    udiv x10, x10, x12
    add x0, x9, x10
    LEAVE 32

// f_open_retry(path, flags, mode): sys_open retrying on -EINTR
f_open_retry:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_flock_retry(fd, how): sys_flock retrying on -EINTR
f_flock_retry:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  mov x0, x19
    mov x1, x20
    bl SYM(sys_flock)
    cmn x0, #E_INTR
    b.eq 1b
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// f_fsync_retry(fd): sys_fsync retrying on -EINTR
f_fsync_retry:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  mov x0, x19
    bl SYM(sys_fsync)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// f_split_path(const char *path, uint64_t len, STR *parent_out, STR *base_out):
// Splits path at its last '/'. Trailing slashes are not expected for file paths.
// If no '/': parent=".", base=path. If slash==0: parent="/", base=path+1.
// Parent is NOT NUL-terminated in-place; callers copy parent bytes + NUL when needed.
f_split_path:
    mov x9, x1
1:  cbz x9, 2f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    cmp w10, #'/'
    b.eq 12f
#ifdef OS_WIN
    cmp w10, #'\\'
    b.ne 1b
12:
#else
    b.ne 1b
12:
#endif
    // found separator at x9
    cbnz x9, 15f
    ADDR x10, f_slash
    mov x11, #1
    stp x10, x11, [x2]
    b 16f
15:
#ifdef OS_WIN
    mov x11, x9
    cmp x11, #2
    b.ne 155f
    ldrb w10, [x0, #1]
    cmp w10, #':'
    cinc x11, x11, eq
155: stp x0, x11, [x2]
#else
    stp x0, x9, [x2]
#endif
16: add x10, x0, x9
    add x10, x10, #1
    sub x11, x1, x9
    sub x11, x11, #1
    stp x10, x11, [x3]
    ret
2:  ADDR x10, f_dot
    mov x11, #1
    stp x10, x11, [x2]
    stp x0, x1, [x3]
    ret

// f_join_2(const uint8_t *a, uint64_t an, const char *sep_and_b):
// Allocates a + sep_and_b + NUL in arena, returns ptr in x0, len in x1 (via STR *out in x3)
// Signature: f_join_c(const STR *dir, const char *name_cstr, STR *out) -> builds "<dir>/<name>\0"
f_join_c:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0]              // dir.p, dir.n
    mov x21, x1                     // name
    mov x22, x2                     // out
    mov x0, x21
    bl f_c_len
    mov x23, x0                     // name_len
    // If dir ends with '/' (or '\\' on Windows), don't double separator
    mov x24, #1
#ifdef OS_WIN
    cbz x20, 1f
    sub x9, x20, #1
    ldrb w9, [x19, x9]
    cmp w9, #'\\'
    b.eq 05f
    CMP_SEP w9
    b.ne 1f
05: mov x24, #0
#else
    cmp x20, #1
    b.ne 1f
    ldrb w9, [x19]
    CMP_SEP w9
    b.ne 1f
    mov x24, #0
#endif
1:  add x0, x20, x24
    add x0, x0, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // start
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    cbz x24, 2f
#ifdef OS_WIN
    mov w10, #'\\'
#else
    mov w10, #'/'
#endif
    strb w10, [x0], #1
2:  mov x1, x21
    mov x2, x23
    bl f_copy_n
    strb wzr, [x0]
    add x10, x20, x24
    add x10, x10, x23
    sub x0, x0, x10
    stp x0, x10, [x22]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Path canonicalization: file_canon_dir(const char *path, STR *out)
// ============================================================================

// f_resolve_abs(const uint8_t *abs_p, uint64_t abs_n, STR *out):
// Resolves an absolute path component-by-component via sys_readlink (up to MAX_SYMLINKS).
// Returns 0 on success (NUL-terminated in arena -> *out), or -1 on error/loop.
f_resolve_abs:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // init src
    mov x20, x1                     // init len
    mov x21, x2                     // out
    cbz x20, .Lra_fail
    ldrb w9, [x19]
    CMP_SEP w9
    b.ne .Lra_fail
    cmp x20, #CANON_BUF
    b.hs .Lra_fail
    // Allocate 3 buffers in arena: res(4096), rem(4096), link(4096)
    mov x0, #(CANON_BUF * 3)
    bl SYM(arena_alloc)
    mov x22, x0                     // res
    add x23, x0, #CANON_BUF         // rem (remaining work queue)
    add x24, x23, #CANON_BUF        // link_buf
    // Copy initial path into rem
    mov x0, x23
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    strb wzr, [x0]
    mov x25, #0                     // res_len
    mov x26, #0                     // rem_pos
    mov x27, x20                    // rem_len
    mov x28, #0                     // symlink_count

.Lra_loop:
    // Skip leading '/'
1:  cmp x26, x27
    b.hs .Lra_done
    ldrb w9, [x23, x26]
    CMP_SEP w9
    b.ne 2f
    add x26, x26, #1
    b 1b
2:  // Find end of component
    mov x19, x26                    // comp_start
3:  cmp x26, x27
    b.hs 4f
    ldrb w9, [x23, x26]
    CMP_SEP w9
    b.eq 4f
    add x26, x26, #1
    b 3b
4:  sub x20, x26, x19               // comp_len
    // Check "."
    cmp x20, #1
    b.ne 5f
    ldrb w9, [x23, x19]
    cmp w9, #'.'
    b.eq .Lra_loop
5:  // Check ".."
    cmp x20, #2
    b.ne 6f
    ldrb w9, [x23, x19]
    cmp w9, #'.'
    b.ne 6f
    add x10, x19, #1
    ldrb w9, [x23, x10]
    cmp w9, #'.'
    b.ne 6f
    // Pop last component from res
51: cbz x25, .Lra_loop
    sub x25, x25, #1
    ldrb w9, [x22, x25]
    CMP_SEP w9
    b.ne 51b
    strb wzr, [x22, x25]
    b .Lra_loop

6:  // Append "/" + comp to res
    add x9, x25, x20
    add x9, x9, #2
    cmp x9, #CANON_BUF
    b.hs .Lra_fail
    mov x10, x25                    // old_res_len
    mov w9, #SEP
    strb w9, [x22, x25]
    add x25, x25, #1
    add x0, x22, x25
    add x1, x23, x19
    mov x2, x20
    bl f_copy_n
    add x25, x25, x20
    strb wzr, [x22, x25]

    // Probe readlink on res (save old_res_len in x19)
    mov x19, x10
    mov x0, x22
    mov x1, x24
    mov x2, #(CANON_BUF - 1)
    bl SYM(sys_readlink)
    tbnz x0, #63, .Lra_loop         // not a symlink (EINVAL/ENOENT/etc.) -> keep component

    // It IS a symlink of length x0 in link_buf (x24)
    mov x20, x0                     // link_len
    add x28, x28, #1
    cmp x28, #MAX_SYMLINKS
    b.hi .Lra_fail
    // Pop appended component; if symlink is absolute, reset res_len = 0
    mov x25, x19
    cbz x20, 61f
    ldrb w9, [x24]
    CMP_ABS x24, w9
    b.ne 61f
    mov x25, #0
61: strb wzr, [x22, x25]
    // Rebuild rem = link_buf[0..link_len) + (rem_tail ? "/" + rem_tail : "")
    sub x9, x27, x26                // tail_len
    add x10, x20, x9
    add x10, x10, #2
    cmp x10, #CANON_BUF
    b.hs .Lra_fail
    // Shift tail to end of rem (backwards copy safe even if overlapping)
    cbz x9, 63f
    add x11, x20, #1                // new tail offset
    add x12, x11, x9                // new end
    add x13, x26, x9                // old end
62: cmp x13, x26
    b.ls 63f
    sub x13, x13, #1
    sub x12, x12, #1
    ldrb w14, [x23, x13]
    strb w14, [x23, x12]
    b 62b
63: // Copy link_buf into rem[0..link_len)
    mov x0, x23
    mov x1, x24
    mov x2, x20
    bl f_copy_n
    cbz x9, 64f
    mov w14, #SEP
    strb w14, [x23, x20]
    add x27, x20, #1
    add x27, x27, x9
    b 65f
64: mov x27, x20
65: strb wzr, [x23, x27]
    mov x26, #0
    b .Lra_loop

.Lra_done:
    cbnz x25, 7f
    mov w9, #SEP
    strb w9, [x22]
    mov x25, #1
    strb wzr, [x22, #1]
7:  add x0, x25, #1
    bl SYM(arena_alloc)
    mov x19, x0
    mov x1, x22
    mov x2, x25
    bl f_copy_n
    strb wzr, [x0]
    stp x19, x25, [x21]
    mov x0, #0
    b .Lra_ret
.Lra_fail:
    mov x0, #-1
.Lra_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// f_walk_up_canon(const char *path, uint64_t dev, uint64_t ino, STR *out):
// Walks ".." via sys_open + sys_fstat + sys_entries + sys_statat until root.
// Returns 0 on success, -errno on failure.
f_walk_up_canon:
    sub sp, sp, #(112 + STAT_STRUCT * 2)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: comps array ptr (MAX_WALK_DEPTH * 16), [sp, #104]: out STR*
    // [sp, #112]: parent_stat (STAT_STRUCT), [sp, #112+STAT_STRUCT]: entry_stat (STAT_STRUCT)
    mov x19, x0                     // init path
    mov x20, x1                     // cur_dev
    mov x21, x2                     // cur_ino
    str x3, [sp, #104]              // out
    mov x0, #(CANON_BUF + DIR_BUF + MAX_WALK_DEPTH * 16)
    bl SYM(arena_alloc)
    mov x22, x0                     // cur_path buf (CANON_BUF)
    add x23, x0, #CANON_BUF         // dirent buf (DIR_BUF)
    add x9, x23, #DIR_BUF
    str x9, [sp, #96]               // comps[MAX_WALK_DEPTH] of STR
    mov x0, x19
    bl f_c_len
    cmp x0, #(CANON_BUF - 8)
    b.hs .Lwu_fail
    mov x24, x0                     // cur_path_len
    mov x0, x22
    mov x1, x19
    mov x2, x24
    bl f_copy_n
    strb wzr, [x0]
    mov x25, #0                     // depth (count of comps)

.Lwu_step:
    cmp x25, #MAX_WALK_DEPTH
    b.hs .Lwu_fail
    add x9, x24, #4
    cmp x9, #CANON_BUF
    b.hs .Lwu_fail
    // Append "/.." to cur_path
    add x10, x22, x24
    mov w9, #SEP
    strb w9, [x10, #0]
    mov w9, #'.'
    strb w9, [x10, #1]
    strb w9, [x10, #2]
    strb wzr, [x10, #3]
    add x24, x24, #3
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lwu_err
    mov x26, x0                     // pfd
    add x1, sp, #112
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lwu_close_err
    add x9, sp, #112
    LOAD_DEV x27, x9                // pdev
    ldr x28, [x9, #STAT_INO_OFF]    // pino
    cmp x27, x20
    b.ne .Lwu_scan
    cmp x28, x21
    b.ne .Lwu_scan
    // Reached "/"!
    mov x0, x26
    bl SYM(sys_close)
    b .Lwu_build

.Lwu_scan:
    mov x19, #0                     // found flag
.Lwu_read_dir:
    mov x0, x26
    mov x1, x23
    mov x2, #DIR_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, .Lwu_close_err
    cbz x0, .Lwu_scan_end
    mov x9, x23                     // cur entry ptr
    add x10, x23, x0                // end ptr
.Lwu_ent:
    cmp x9, x10
    b.hs .Lwu_read_dir
    ldrh w11, [x9, #DE_LENGTH]
    cbz w11, .Lwu_read_dir
    // Save x9, x10, x11 across calls via x19? No, save cur/end in stack? Wait: let's check regs!
    // Free scratch regs aren't preserved across bl. Save next_ptr and end_ptr on stack or use arena?
    // Even cleaner: we have x27/x28 (pdev/pino) in parent_stat on stack at [sp, #112]! Reload them after scan!
    add x27, x9, x11                // next entry ptr
    mov x28, x10                    // end ptr
    add x0, x9, #DE_NAME            // entry name
    // Skip "." and ".."
    ldrb w12, [x0]
    cmp w12, #'.'
    b.ne .Lwu_stat_ent
    ldrb w12, [x0, #1]
    cbz w12, .Lwu_next_ent
    cmp w12, #'.'
    b.ne .Lwu_stat_ent
    ldrb w12, [x0, #2]
    cbz w12, .Lwu_next_ent
.Lwu_stat_ent:
    mov x19, x0                     // save entry name ptr
    mov x1, x0
    mov x0, x26                     // pfd
    add x2, sp, #(112 + STAT_STRUCT)
    bl SYM(sys_statat)
    tbnz x0, #63, .Lwu_next_ent
    add x9, sp, #(112 + STAT_STRUCT)
    LOAD_MODE w12, x9
    and w12, w12, #S_IFMT
    cmp w12, #S_IFDIR
    b.ne .Lwu_next_ent
    LOAD_DEV x13, x9
    cmp x13, x20
    b.ne .Lwu_next_ent
    ldr x14, [x9, #STAT_INO_OFF]
    cmp x14, x21
    b.ne .Lwu_next_ent
    // Match! Copy name into arena and push onto comps[x25]
    mov x0, x19
    bl f_c_len
    mov x20, x0                     // name_len (x20 is done for this level)
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x21, x0                     // saved name ptr
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    strb wzr, [x0]
    ldr x9, [sp, #96]
    lsl x10, x25, #4
    add x9, x9, x10
    stp x21, x20, [x9]
    add x25, x25, #1
    mov x19, #1                     // found!
    b .Lwu_scan_end
.Lwu_next_ent:
    mov x9, x27
    mov x10, x28
    b .Lwu_ent

.Lwu_scan_end:
    mov x0, x26
    bl SYM(sys_close)
    cbz x19, .Lwu_fail              // entry not found in parent
    // Reload cur_dev, cur_ino from parent_stat at [sp, #112]
    add x9, sp, #112
    LOAD_DEV x20, x9
    ldr x21, [x9, #STAT_INO_OFF]
    b .Lwu_step

.Lwu_build:
    // Calculate total length = sum(1 + comp[i].len), or 1 for "/"
    cbnz x25, 1f
    mov x0, #2
    bl SYM(arena_alloc)
    mov w9, #SEP
    strb w9, [x0]
    strb wzr, [x0, #1]
    mov x1, #1
    ldr x2, [sp, #104]
    stp x0, x1, [x2]
    mov x0, #0
    b .Lwu_ret
1:  ldr x19, [sp, #96]              // comps
    mov x20, #0                     // total_len
    mov x9, #0
2:  cmp x9, x25
    b.hs 3f
    lsl x10, x9, #4
    add x11, x19, x10
    ldr x12, [x11, #8]
    add x20, x20, x12
    add x20, x20, #1
    add x9, x9, #1
    b 2b
3:  add x0, x20, #1
    bl SYM(arena_alloc)
    mov x21, x0                     // dst start
    mov x22, x0                     // cursor
    mov x24, x25                    // i = depth
4:  cbz x24, 5f
    sub x24, x24, #1
    mov w9, #SEP
    strb w9, [x22], #1
    lsl x10, x24, #4
    add x11, x19, x10
    ldp x1, x2, [x11]
    mov x0, x22
    bl f_copy_n
    mov x22, x0
    b 4b
5:  strb wzr, [x22]
    ldr x2, [sp, #104]
    stp x21, x20, [x2]
    mov x0, #0
    b .Lwu_ret

.Lwu_close_err:
    mov x19, x0
    mov x0, x26
    bl SYM(sys_close)
    mov x0, x19
    b .Lwu_ret
.Lwu_fail:
    mov x0, #-E_NOENT
.Lwu_err:
.Lwu_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT * 2)
    ret

// int64_t file_canon_dir(const char *path, STR *out)
// Canonicalizes directory `path` into a NUL-terminated STR in the arena. Returns 0 or -errno.
FN(file_canon_dir)
    sub sp, sp, #(80 + STAT_STRUCT * 2)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: tmp STR
    // [sp, #80]: target_stat, [sp, #80+STAT_STRUCT]: check_stat
    mov x19, x0                     // path
    mov x20, x1                     // out
    stp xzr, xzr, [x20]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, .Lcd_ret
    add x9, sp, #80
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 1f
    mov x0, #-E_NOTDIR
    b .Lcd_ret
1:  LOAD_DEV x21, x9                // target_dev
    ldr x22, [x9, #STAT_INO_OFF]    // target_ino
    mov x0, x19
    bl f_c_len
    mov x23, x0                     // path_len
    cbz x23, .Lcd_walk
#ifdef OS_WIN
    b .Lcd_rel
#endif
    ldrb w9, [x19]
    CMP_SEP w9
    b.ne .Lcd_rel
    // Path is already absolute: try f_resolve_abs directly
    mov x0, x19
    mov x1, x23
    add x2, sp, #64
    bl f_resolve_abs
    tbnz x0, #63, .Lcd_walk
    b .Lcd_verify

.Lcd_rel:
    // On macOS/Windows, use sys_realpath directly — avoids O(N) readdir walk over huge dirs and keeps Windows drive letters
    mov x0, #CANON_BUF
    bl SYM(arena_alloc)
    mov x24, x0                     // cand_buf
#if defined(OS_MAC) || defined(OS_WIN)
    mov x0, x19
    mov x1, x24
    bl SYM(sys_realpath)
    tbnz x0, #63, .Lcd_walk
    mov x0, x24
    bl f_c_len
    stp x24, x0, [sp, #64]
    b .Lcd_verify
#else
    ADDR x0, f_proc_cwd
    mov x1, x24
    mov x2, #(CANON_BUF - 2)
    bl SYM(sys_readlink)
    tbz x0, #63, .Lcd_have_cwd
#endif
    ADDR x0, f_env_pwd
    bl SYM(env_find)
    cbz x0, .Lcd_walk
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne .Lcd_walk
    mov x9, x0
    bl f_c_len
    cmp x0, #(CANON_BUF - 2)
    b.hs .Lcd_walk
    mov x10, x0                     // pwd_len
    mov x0, x24
    mov x1, x9
    mov x2, x10
    bl f_copy_n
    mov x0, x10
.Lcd_have_cwd:
    // x0 = cwd_len in x24; append "/" + path
    add x9, x0, x23
    add x9, x9, #2
    cmp x9, #CANON_BUF
    b.hs .Lcd_walk
    mov w10, #SEP
    strb w10, [x24, x0]
    add x10, x0, #1
    add x0, x24, x10
    mov x1, x19
    mov x2, x23
    bl f_copy_n
    strb wzr, [x0]
    add x1, x10, x23
    mov x0, x24
    add x2, sp, #64
    bl f_resolve_abs
    tbnz x0, #63, .Lcd_walk

.Lcd_verify:
    ldr x0, [sp, #64]
    add x1, sp, #(80 + STAT_STRUCT)
    bl SYM(sys_stat)
    tbnz x0, #63, .Lcd_walk
    add x9, sp, #(80 + STAT_STRUCT)
    LOAD_DEV x10, x9
    cmp x10, x21
    b.ne .Lcd_walk
    ldr x11, [x9, #STAT_INO_OFF]
    cmp x11, x22
    b.ne .Lcd_walk
    ldp x0, x1, [sp, #64]
    stp x0, x1, [x20]
    mov x0, #0
    b .Lcd_ret

.Lcd_walk:
    mov x0, x19
    mov x1, x21
    mov x2, x22
    mov x3, x20
    bl f_walk_up_canon
.Lcd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT * 2)
    ret
END(file_canon_dir)

// ============================================================================
// Structured error emission matching br 0.7.6 (brerror.rt)
// ============================================================================

// f_use_color_stderr(): 1 if stderr should emit ANSI color, else 0
f_use_color_stderr:
    ENTER 16
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, 9f                 // F_NO_COLOR (bit 3 = 8)
    ADDR x0, f_env_no_color
    bl SYM(env_find)
    cbnz x0, 9f
    ADDR x0, f_env_term
    bl SYM(env_find)
    cbz x0, 1f
    ADDR x1, f_str_dumb
    bl f_c_eq
    cbnz x0, 9f
1:  mov x0, #2
    bl SYM(sys_isatty)
    cmp x0, #1
    cset x0, eq
    LEAVE 16
9:  mov x0, #0
    LEAVE 16

// void path_descriptor(const uint8_t *path, uint64_t n, STR *out): "<external-path sha256=..>", as br names a path that it doesn't want to show
FN(path_descriptor)
    mov x3, x2
    ADDR x2, f_desc_ext_path
    b f_path_descriptor
END(path_descriptor)

// f_path_descriptor(const uint8_t *path, uint64_t path_len, const char *role, STR *out):
// Builds "<{role} sha256={hex64}>\0" in arena (doctordb.rt::path_descriptor).
f_path_descriptor:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: digest32, [sp, #80..143]: hex64
    mov x19, x2                     // role
    mov x20, x3                     // out
    add x2, sp, #48
    bl SYM(sha256)
    add x0, sp, #48
    add x1, sp, #80
    bl SYM(hex32)
    mov x0, x19
    bl f_c_len
    mov x21, x0                     // role_len
    // total = 1 ('<') + role_len + 8 (" sha256=") + 64 + 1 ('>') = role_len + 74
    add x22, x21, #74
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // start
    mov w10, #'<'
    strb w10, [x0], #1
    mov x1, x19
    mov x2, x21
    bl f_copy_n
    ADDR x1, f_desc_mid
    mov x2, #f_desc_mid_len
    bl f_copy_n
    add x1, sp, #80
    mov x2, #64
    bl f_copy_n
    mov w10, #'>'
    strb w10, [x0], #1
    strb wzr, [x0]
    sub x0, x0, x22
    stp x0, x22, [x20]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// f_emit_lock_error(const char *code, const STR *msg, const STR *hint_or_null, uint64_t retryable,
//                   const STR *ctx_role_or_null, const STR *ctx_path_or_null, uint64_t ctx_timeout_ms)
// NOTE: Uses a small struct on caller stack (7 args would exceed x4):
//   x0 = err_spec ptr (64 bytes):
//     +0:  code C-str
//     +8:  msg STR* (ptr)
//     +16: hint STR* (or 0)
//     +24: retryable u64 (0 or 1)
//     +32: ctx_role C-str (or 0 for context: null)
//     +40: ctx_path STR* (or 0)
//     +48: ctx_timeout_ms u64
f_emit_br_error:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // spec
    ADDR x20, SYM(g_ctx)
    ldr x9, [x20, #CTX_FLAGS]
    tbz x9, #0, .Leb_text           // F_JSON == 1 (bit 0)

    // JSON mode -> stdout via out_bytes
    ADDR x0, f_je_1
    mov x1, #f_je_1_len
    bl SYM(out_bytes)
    ldr x21, [x19, #0]              // code C-str
    mov x0, x21
    bl f_c_len
    mov x1, x0
    mov x0, x21
    bl SYM(out_quoted)
    ADDR x0, f_je_2
    mov x1, #f_je_2_len
    bl SYM(out_bytes)
    ldr x9, [x19, #8]               // msg STR*
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    ADDR x0, f_je_3
    mov x1, #f_je_3_len
    bl SYM(out_bytes)
    ldr x9, [x19, #16]              // hint STR*
    cbz x9, 1f
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    b 2f
1:  ADDR x0, f_lit_null
    mov x1, #f_lit_null_len
    bl SYM(out_bytes)
2:  ADDR x0, f_je_4
    mov x1, #f_je_4_len
    bl SYM(out_bytes)
    ldr x9, [x19, #24]              // retryable
    cbz x9, 3f
    ADDR x0, f_lit_true
    mov x1, #f_lit_true_len
    b 4f
3:  ADDR x0, f_lit_false
    mov x1, #f_lit_false_len
4:  bl SYM(out_bytes)
    ADDR x0, f_je_5
    mov x1, #f_je_5_len
    bl SYM(out_bytes)
    ldr x21, [x19, #32]             // ctx_role C-str
    cbz x21, 5f
    ADDR x0, f_je_ctx_1
    mov x1, #f_je_ctx_1_len
    bl SYM(out_bytes)
    mov x0, x21
    bl f_c_len
    mov x1, x0
    mov x0, x21
    bl SYM(out_quoted)
    ADDR x0, f_je_ctx_2
    mov x1, #f_je_ctx_2_len
    bl SYM(out_bytes)
    ldr x9, [x19, #40]              // ctx_path STR*
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    ADDR x0, f_je_ctx_3
    mov x1, #f_je_ctx_3_len
    bl SYM(out_bytes)
    ldr x0, [x19, #48]              // ctx_timeout_ms
    bl SYM(out_u64)
    ADDR x0, f_je_ctx_4
    mov x1, #f_je_ctx_4_len
    bl SYM(out_bytes)
    b 6f
5:  ADDR x0, f_lit_null
    mov x1, #f_lit_null_len
    bl SYM(out_bytes)
6:  ADDR x0, f_je_end
    mov x1, #f_je_end_len
    bl SYM(out_bytes)
    b .Leb_done

.Leb_text:
    ldr x21, [x20, #CTX_OUT_LEN]    // save `from` for out_as_note
    bl f_use_color_stderr
    mov x22, x0
    cbz x22, 11f
    ADDR x0, f_err_hdr_col
    mov x1, #f_err_hdr_col_len
    b 12f
11: ADDR x0, f_err_hdr
    mov x1, #f_err_hdr_len
12: bl SYM(out_bytes)
    ldr x9, [x19, #8]               // msg STR*
    ldp x0, x1, [x9]
    mov x2, #1
    bl SYM(out_clean)
    ldr x9, [x19, #16]              // hint STR*
    cbz x9, 15f
    cbz x22, 13f
    ADDR x0, f_hint_hdr_col
    mov x1, #f_hint_hdr_col_len
    b 14f
13: ADDR x0, f_hint_hdr
    mov x1, #f_hint_hdr_len
14: bl SYM(out_bytes)
    ldr x9, [x19, #16]
    ldp x0, x1, [x9]
    mov x2, #1
    bl SYM(out_clean)
15: ADDR x0, f_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_as_note)

.Leb_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_emit_lock_timeout(const char *role, const STR *disp, uint64_t timeout_ms, uint64_t retryable):
// Emits DATABASE_LOCKED via errors.S (supports JSON, TOON, text, color) and returns 2.
f_emit_lock_timeout:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x4, x3                      // retryable
    mov x3, x2                      // timeout_ms
    ldp x1, x2, [x1]                // disp.p, disp.n
    bl SYM(error_write_lock_timeout)
    ldp x29, x30, [sp], #16
    ret

// f_emit_lock_cfg_err(const char *role, const STR *disp, int64_t kind_or_neg_errno):
// kind == 0: unsafe with " path " ("Refusing unsafe <role> path <disp>: ...")
// kind == 1: unsafe without "path" ("Refusing unsafe <role> <disp>: ...")
// kind < 0 && kind > -4096: open failed ("Failed to open <role> at <disp>: <os_err>")
// kind <= -4096: inspect failed ("Failed to inspect <role> at <disp>: <os_err>", errno = -(kind + 4096))
// Emits CONFIG_ERROR via errors.S (supports JSON, TOON, text, color) and returns 7.
f_emit_lock_cfg_err:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: os_str STR
    mov x19, x0                     // role
    mov x20, x1                     // disp STR*
    mov x21, x2                     // kind / -errno
    mov x0, x19
    bl f_c_len
    ldr x9, [x20, #8]
    add x0, x0, x9
    add x0, x0, #192
    bl SYM(arena_alloc)
    mov x22, x0                     // start
    tbnz x21, #63, 1f
    // Unsafe path (0 -> with " path ", 1 -> with " ")
    ADDR x1, f_msg_unsafe_1
    mov x2, #f_msg_unsafe_1_len
    bl f_copy_n
    mov x1, x19
    bl f_copy_c
    cbnz x21, 05f
    ADDR x1, f_msg_unsafe_2
    mov x2, #f_msg_unsafe_2_len
    b 06f
05: ADDR x1, f_msg_unsafe_sp
    mov x2, #f_msg_unsafe_sp_len
06: bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    ADDR x1, f_msg_unsafe_3
    mov x2, #f_msg_unsafe_3_len
    bl f_copy_n
    b 3f
1:  // Open or inspect failed
    neg x23, x21                    // positive magnitude
    mov x24, #0                     // is_inspect = 0
    cmp x23, #4096
    b.lo 11f
    sub x23, x23, #4096
    mov x24, #1                     // is_inspect = 1
11: mov x0, x22
    cbnz x24, 12f
    ADDR x1, f_msg_open_1
    mov x2, #f_msg_open_1_len
    b 13f
12: ADDR x1, f_msg_inspect_1
    mov x2, #f_msg_inspect_1_len
13: bl f_copy_n
    mov x1, x19
    bl f_copy_c
    ADDR x1, f_msg_open_2
    mov x2, #f_msg_open_2_len
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    mov x24, x0                     // save cursor before error_os
    mov x0, x23
    add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, 2f
    mov x0, x24
    ADDR x1, f_msg_colon_sp
    mov x2, #f_msg_colon_sp_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    b 3f
2:  mov x0, x24
    ADDR x1, f_msg_open_os
    mov x2, #f_msg_open_os_len
    bl f_copy_n
    mov x1, x23
    bl f_put_dec
    ADDR x1, f_msg_open_rp
    mov x2, #f_msg_open_rp_len
    bl f_copy_n
3:  strb wzr, [x0]
    sub x1, x0, x22
    mov x0, x22
    bl SYM(error_config)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// f_emit_wal_checkpoint_skipped(void): emits WAL_CHECKPOINT_SKIPPED_MSG via error_config -> returns 7.
f_emit_wal_checkpoint_skipped:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, f_msg_wal_skip
    mov x1, #f_msg_wal_skip_len
    bl SYM(error_config)
    ldp x29, x30, [sp], #16
    ret

// f_emit_opener_timeout(const STR *path, uint64_t wait_ms, uint64_t is_exclusive):
// Emits CONFIG_ERROR for opener lease timeout via errors.S and returns 7.
f_emit_opener_timeout:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // path STR*
    mov x20, x1                     // wait_ms
    mov x21, x2                     // is_exclusive
    ldr x0, [x19, #8]
    add x0, x0, #192
    bl SYM(arena_alloc)
    mov x22, x0                     // start (callee-saved across f_put_dec!)
    cbnz x21, 1f
    ADDR x1, f_msg_op_to_1
    mov x2, #f_msg_op_to_1_len
    bl f_copy_n
    mov x1, x20
    bl f_put_dec
    ADDR x1, f_msg_op_to_2
    mov x2, #f_msg_op_to_2_len
    bl f_copy_n
    ldp x1, x2, [x19]
    bl f_copy_n
    ADDR x1, f_msg_op_to_3
    mov x2, #f_msg_op_to_3_len
    bl f_copy_n
    b 2f
1:  ADDR x1, f_msg_ex_to_1
    mov x2, #f_msg_ex_to_1_len
    bl f_copy_n
    mov x1, x20
    bl f_put_dec
    ADDR x1, f_msg_ex_to_2
    mov x2, #f_msg_ex_to_2_len
    bl f_copy_n
    ldp x1, x2, [x19]
    bl f_copy_n
    ADDR x1, f_msg_ex_to_3
    mov x2, #f_msg_ex_to_3_len
    bl f_copy_n
2:  strb wzr, [x0]
    sub x1, x0, x22
    mov x0, x22
    bl SYM(error_config)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Locks & Lease: hold_take(SETUP *setup, uint64_t kind, HOLD *out), hold_drop(HOLD *hold)
// ============================================================================

// f_parse_argv_timeout(uint64_t *out_ms):
// Scans g_ctx.argv for --lock-timeout <N> or --lock-timeout=<N>.
// Returns 0 if found, 1 if not found, NOT_MINE if invalid.
f_parse_argv_timeout:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // out_ms
    ADDR x9, SYM(g_ctx)
    ldp x20, x21, [x9, #CTX_ARGC]   // argc, argv
    cbz x21, .Lpt_none
    cmp x20, #2
    b.lt .Lpt_none
    mov x22, #1                     // i = 1
    mov x23, #0                     // found
.Lpt_loop:
    cmp x22, x20
    b.ge .Lpt_done
    ldr x24, [x21, x22, lsl #3]
    cbz x24, .Lpt_done
    mov x0, x24
    ADDR x1, f_opt_dashdash
    bl f_c_eq
    cbnz x0, .Lpt_done
    mov x0, x24
    ADDR x1, f_opt_lock_timeout
    bl f_c_eq
    cbz x0, 1f
    add x22, x22, #1
    cmp x22, x20
    b.ge .Lpt_bad
    ldr x0, [x21, x22, lsl #3]
    b 2f
1:  mov x0, x24
    ADDR x1, f_opt_lock_timeout_eq
    bl f_c_starts
    cbz x0, 3f
    add x0, x24, #15                // strlen("--lock-timeout=")
2:  mov x24, x0
    bl f_c_len
    mov x1, x0
    mov x0, x24
    mov x2, x19
    bl f_parse_u64_exact
    tbnz x0, #63, .Lpt_bad
    mov x23, #1
3:  add x22, x22, #1
    b .Lpt_loop
.Lpt_done:
    cbnz x23, 4f
.Lpt_none:
    mov x0, #1
    b .Lpt_ret
4:  mov x0, #0
    b .Lpt_ret
.Lpt_bad:
    mov x0, #NOT_MINE
.Lpt_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

#ifdef OS_WIN
// file_win_utf16le(x0 = dst, x1 = utf8_src, x2 = utf8_len) -> x0 = new dst (leaf)
// Encodes UTF-8 into UTF-16LE, translating '/' to '\\'.
FN(file_win_utf16le)
f_put_win_utf16le:
    add x3, x1, x2                  // end
1:  cmp x1, x3
    b.hs 9f
    ldrb w4, [x1]
    add x1, x1, #1
    cmp w4, #0x80
    b.hs 2f
    cmp w4, #'/'
    b.ne 11f
    mov w4, #'\\'
11: strh w4, [x0]
    add x0, x0, #2
    b 1b
2:  and w5, w4, #0xE0
    cmp w5, #0xC0
    b.ne 3f
    cmp x1, x3
    b.hs 9f
    ldrb w6, [x1]
    add x1, x1, #1
    and w4, w4, #0x1F
    and w6, w6, #0x3F
    lsl w4, w4, #6
    orr w4, w4, w6
    strh w4, [x0]
    add x0, x0, #2
    b 1b
3:  and w5, w4, #0xF0
    cmp w5, #0xE0
    b.ne 4f
    add x7, x1, #1
    cmp x7, x3
    b.hs 9f
    ldrb w6, [x1]
    ldrb w7, [x1, #1]
    add x1, x1, #2
    and w4, w4, #0x0F
    and w6, w6, #0x3F
    and w7, w7, #0x3F
    lsl w4, w4, #12
    lsl w6, w6, #6
    orr w4, w4, w6
    orr w4, w4, w7
    strh w4, [x0]
    add x0, x0, #2
    b 1b
4:  add x7, x1, #2
    cmp x7, x3
    b.hs 9f
    ldrb w6, [x1]
    ldrb w7, [x1, #1]
    ldrb w8, [x1, #2]
    add x1, x1, #3
    and w4, w4, #0x07
    and w6, w6, #0x3F
    and w7, w7, #0x3F
    and w8, w8, #0x3F
    lsl w4, w4, #18
    lsl w6, w6, #12
    lsl w7, w7, #6
    orr w4, w4, w6
    orr w4, w4, w7
    orr w4, w4, w8
    movz w5, #0x0000
    movk w5, #0x0001, lsl #16       // 0x10000
    sub w4, w4, w5
    lsr w6, w4, #10
    movz w5, #0xD800
    orr w6, w6, w5                  // high surrogate
    strh w6, [x0]
    add x0, x0, #2
    and w7, w4, #0x3FF
    movz w5, #0xDC00
    orr w7, w7, w5                  // low surrogate
    strh w7, [x0]
    add x0, x0, #2
    b 1b
9:  ret
END(file_win_utf16le)

RODATA
TEXT_LIT f_long,     "\\\\?\\"
TEXT_LIT f_long_unc, "\\\\?\\UNC\\"
TEXT

// lock_key(p, n, tag, STR *out): `tag` bytes as they are, and behind them the whole path as br has it there: UTF-16LE, \\?\C:\.. or \\?\UNC\server\..
//   x19 p  x20 n  x21 the path, x22 its length  x23 the new text  x24 out
FN(lock_key)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    add x21, x0, x2
    sub x22, x1, x2
    mov x24, x3
    lsl x0, x1, #1
    add x0, x0, #32
    bl SYM(arena_alloc)
    mov x23, x0
    mov x1, x19
    sub x2, x21, x19
    bl f_copy_n
    cmp x22, #4
    b.lo 3f
    ldrb w9, [x21]
    CMP_SEP w9
    b.ne 3f
    ldrb w9, [x21, #1]
    CMP_SEP w9
    b.ne 3f
    ldrb w9, [x21, #2]
    cmp w9, #'?'
    b.eq 4f                         // it is the long form
    ADDR x1, f_long_unc
    mov x2, #f_long_unc_len
    bl f_put_win_utf16le
    add x21, x21, #2
    sub x22, x22, #2
    b 4f
3:  ADDR x1, f_long
    mov x2, #f_long_len
    bl f_put_win_utf16le
4:  mov x1, x21
    mov x2, x22
    bl f_put_win_utf16le
    sub x9, x0, x23
    stp x23, x9, [x24]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(lock_key)

// lock_sha256(p, n, digest, tag)
FN(lock_sha256)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    mov x2, x3
    add x3, sp, #32
    bl SYM(lock_key)
    ldp x0, x1, [sp, #32]
    mov x2, x19
    bl SYM(sha256)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(lock_sha256)
#endif

// f_authority_path(const uint8_t *tag, uint64_t tag_len, const STR *canon_parent, const STR *fname, const char *form_cstr, STR *out):
// Wait: 6 params -> put (tag, tag_len, form_cstr) in a small table or pass 5 params by bundling tag+form!
// Let's pass: x0 = tag_id (0=db-write, 1=jsonl-write, 2=openers), x1 = canon_parent STR*, x2 = fname STR*, x3 = out STR*.
// Computes SHA256(tag || canon_parent || '/' || fname), takes first 24 hex chars -> "<canon_parent>/<form><24hex>.lock\0".
f_authority_path:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]: digest32, [sp, #112..175]: hex64
    mov x19, x1                     // canon_parent STR*
    mov x20, x2                     // fname STR*
    mov x21, x3                     // out STR*
    cbnz x0, 1f
    ADDR x22, f_tag_db_write
    mov x23, #f_tag_db_write_len
    ADDR x24, f_form_db_write
    b 3f
1:  cmp x0, #1
    b.ne 2f
    ADDR x22, f_tag_jsonl_write
    mov x23, #f_tag_jsonl_write_len
    ADDR x24, f_form_jsonl_write
    b 3f
2:  ADDR x22, f_tag_openers
    mov x23, #f_tag_openers_len
    ADDR x24, f_form_openers
3:  // Build hash key
    ldr x9, [x19, #8]               // parent_len
    ldr x10, [x20, #8]              // fname_len
    add x25, x23, x9
    add x25, x25, #1
    add x25, x25, x10               // key_len
    mov x0, x25
    bl SYM(arena_alloc)
    mov x26, x0                     // key_buf
    mov x1, x22
    mov x2, x23
    bl f_copy_n
    ldp x1, x2, [x19]
    bl f_copy_n
    mov w9, #SEP
#ifdef OS_WIN
    sub x10, x0, #1                 // X:\ has its own
    ldrb w10, [x10]
    cmp w10, #SEP
    cset x10, ne
    strb w9, [x0]
    add x0, x0, x10
#else
    strb w9, [x0], #1
#endif
    ldp x1, x2, [x20]
    bl f_copy_n
#ifdef OS_WIN
    sub x25, x0, x26
#endif
    mov x0, x26
    mov x1, x25
    add x2, sp, #80
    LOCK_SHA256 x23
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(hex32)
39: // Build "<canon_parent>/<form><24hex>.lock\0"
    mov x0, x24
    bl f_c_len
    mov x25, x0                     // form_len
    ldr x9, [x19, #8]
    // Check if canon_parent ends with separator
    mov x26, #1
#ifdef OS_WIN
    cbz x9, 4f
    ldr x10, [x19]
    sub x11, x9, #1
    ldrb w11, [x10, x11]
    cmp w11, #'\\'
    b.eq 395f
    CMP_SEP w11
    b.ne 4f
395: mov x26, #0
#else
    cmp x9, #1
    b.ne 4f
    ldr x10, [x19]
    ldrb w11, [x10]
    CMP_ABS x10, w11
    b.ne 4f
    mov x26, #0
#endif
4:  add x22, x9, x26
    add x22, x22, x25
    add x22, x22, #29               // 24 hex + 5 (".lock")
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // result start
    ldp x1, x2, [x19]
    bl f_copy_n
    cbz x26, 5f
#ifdef OS_WIN
    mov w9, #'\\'
#else
    mov w9, #'/'
#endif
    strb w9, [x0], #1
5:  mov x1, x24
    mov x2, x25
    bl f_copy_n
    add x1, sp, #112
    mov x2, #24
    bl f_copy_n
    ADDR x1, f_suf_lock
    mov x2, #5
    bl f_copy_n
    strb wzr, [x0]
    stp x23, x22, [x21]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ============================================================================
// Workspace write waiter queue (.beads/.write-waiters.lock/)
// Matches beads_rust v0.7.6 src/sync/mod.rs:1825-2197.
// ============================================================================

// f_waiter_valid_name(const char *name, uint64_t *seq_out) -> 1 valid, 0 invalid
// Format: <20 ASCII digits>-<16 ASCII alphanumeric>.waiter (exact length 44)
f_waiter_valid_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // name
    mov x20, x1                     // seq_out
    bl f_c_len
    cmp x0, #44
    b.ne 8f
    // Check 20 decimal digits and parse u64 with overflow check
    mov x9, #0                      // seq
    mov x10, #0                     // idx
    ADDR x11, f_u64_max_div10
    ldr x11, [x11]                  // 1844674407370955161
    mov x12, #10
1:  ldrb w13, [x19, x10]
    sub w13, w13, #'0'
    cmp w13, #9
    b.hi 8f
    cmp x9, x11
    b.hi 8f
    b.lo 11f
    cmp w13, #5
    b.hi 8f
11: mul x9, x9, x12
    add x9, x9, x13
    add x10, x10, #1
    cmp x10, #20
    b.lo 1b
    // Byte 20 must be '-'
    ldrb w13, [x19, #20]
    cmp w13, #'-'
    b.ne 8f
    // Bytes 21..36 must be 16 ASCII alphanumeric
    mov x10, #21
2:  ldrb w13, [x19, x10]
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 21f
    sub w14, w13, #'a'
    cmp w14, #25
    b.ls 21f
    sub w14, w13, #'A'
    cmp w14, #25
    b.hi 8f
21: add x10, x10, #1
    cmp x10, #37
    b.lo 2b
    // Bytes 37..44 must be ".waiter\0"
    add x0, x19, #37
    ADDR x1, f_suf_waiter
    bl f_c_eq
    cbz x0, 8f
    str x9, [x20]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_waiter_format_name(uint64_t seq, uint64_t nonce, char *dst48)
// Writes "<20-digit-seq>-<16-lower-hex-nonce>.waiter\0" (44 bytes + NUL).
f_waiter_format_name:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // seq
    mov x20, x1                     // nonce
    mov x21, x2                     // dst
    mov x9, #20
    mov x10, #10
1:  sub x9, x9, #1
    udiv x11, x19, x10
    mul x12, x11, x10
    sub x13, x19, x12
    add w13, w13, #'0'
    strb w13, [x21, x9]
    mov x19, x11
    cbnz x9, 1b
    mov w9, #'-'
    strb w9, [x21, #20]
    add x0, x21, #21
    mov x1, x20
    mov x2, #16
    bl f_put_hex_u64
    ADDR x1, f_suf_waiter
    mov x2, #7
    bl f_copy_n
    strb wzr, [x0]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_memcmp_44(const char *a, const char *b) -> <0, 0, >0 (returns -1, 0, or 1)
f_memcmp_44:
    mov x9, #0
1:  ldrb w10, [x0, x9]
    ldrb w11, [x1, x9]
    cmp w10, w11
    b.lo 2f
    b.hi 3f
    add x9, x9, #1
    cmp x9, #44
    b.lo 1b
    mov x0, #0
    ret
2:  mov x0, #-1
    ret
3:  mov x0, #1
    ret

// f_emit_waiter_err(const STR *path, const uint8_t *detail_p, uint64_t detail_n) -> 7
f_emit_waiter_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // path STR*
    mov x20, x1                     // detail_p
    mov x21, x2                     // detail_n
    ldr x9, [x19, #8]
    add x0, x9, x21
    add x0, x0, #(f_msg_wq_1_len + 4)
    bl SYM(arena_alloc)
    mov x9, x0                      // start (save in x19 after copying path)
    ADDR x1, f_msg_wq_1
    mov x2, #f_msg_wq_1_len
    bl f_copy_n
    ldp x1, x2, [x19]
    mov x19, x9
    bl f_copy_n
    ADDR x1, f_msg_colon_sp
    mov x2, #f_msg_colon_sp_len
    bl f_copy_n
    mov x1, x20
    mov x2, x21
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x19
    mov x0, x19
    bl SYM(error_config)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_emit_waiter_os_err(const STR *path, int64_t neg_errno) -> 7
f_emit_waiter_os_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: os STR
    mov x19, x0                     // path STR*
    mov x0, x1                      // neg_errno
    add x1, sp, #32
    bl SYM(error_os)
    cbnz x0, 1f
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl f_emit_waiter_err
    b 2f
1:  mov x0, x19
    ADDR x1, f_msg_eacces
    mov x2, #f_msg_eacces_len
    bl f_emit_waiter_err
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_emit_waiter_leaf_sym(const STR *entry_path) -> 7
// "JSONL leaf for <external-path sha256=...> must not be a symlink"
f_emit_waiter_leaf_sym:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: desc STR
    ldp x0, x1, [x0]
    ADDR x2, f_desc_ext_path
    add x3, sp, #32
    bl f_path_descriptor
    ldr x9, [sp, #40]
    add x0, x9, #(f_msg_wq_sym_1_len + f_msg_wq_sym_2_len + 2)
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x1, f_msg_wq_sym_1
    mov x2, #f_msg_wq_sym_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #32]
    bl f_copy_n
    ADDR x1, f_msg_wq_sym_2
    mov x2, #f_msg_wq_sym_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x19
    mov x0, x19
    bl SYM(error_config)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_emit_waiter_leaf_open(const STR *entry_path, int64_t neg_errno) -> 7
// "Could not open pinned JSONL leaf <external-path sha256=...>: <os_err>"
f_emit_waiter_leaf_open:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: desc STR, [sp, #48..63]: os STR
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    ADDR x2, f_desc_ext_path
    add x3, sp, #32
    bl f_path_descriptor
    mov x0, x20
    add x1, sp, #48
    bl SYM(error_os)
    cbz x0, 1f
    ADDR x9, f_msg_eacces
    mov x10, #f_msg_eacces_len
    stp x9, x10, [sp, #48]
1:  ldr x9, [sp, #40]
    ldr x10, [sp, #56]
    add x0, x9, x10
    add x0, x0, #(f_msg_wq_opn_1_len + 4)
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x1, f_msg_wq_opn_1
    mov x2, #f_msg_wq_opn_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #32]
    bl f_copy_n
    ADDR x1, f_msg_colon_sp
    mov x2, #f_msg_colon_sp_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x19
    mov x0, x19
    bl SYM(error_config)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_waiters_scan(const STR *queue, uint64_t *out_count, uint64_t *out_max_seq, char *out_min_name) -> 0 or br exit (7)
// Scans .write-waiters.lock for live (flock-held) waiter files. Never creates or deletes anything.
f_waiters_scan:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  out_count*, [sp, #104]: out_max_seq*, [sp, #112]: out_min_name*
    // [sp, #120]: q_dev, [sp, #128]: q_ino
    // [sp, #136]: seq u64
    // [sp, #144..159]: entry_path STR
    // [sp, #160..]: STAT_STRUCT
    mov x19, x0                     // queue STR*
    str x1, [sp, #96]
    str x2, [sp, #104]
    str x3, [sp, #112]
    str xzr, [x1]
    str xzr, [x2]
    mov x23, #0                     // count
    mov x24, #0                     // max_seq

    // lstat(queue)
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #160
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Lws_ok_noent
    tbnz x0, #63, .Lws_os_err
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .Lws_not_dir
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    stp x10, x11, [sp, #120]        // q_dev, q_ino

    // Open queue directory without following symlinks
    ldr x0, [x19]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lws_os_err
    mov x20, x0                     // dir_fd
    add x1, sp, #160
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lws_close_os_err
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .Lws_close_not_dir
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    ldp x12, x13, [sp, #120]
    cmp x10, x12
    b.ne .Lws_close_gone
    cmp x11, x13
    b.ne .Lws_close_gone

    mov x0, #DIR_BUF
    bl SYM(arena_alloc)
    mov x21, x0                     // dir_buf

.Lws_read:
    mov x0, x20
    mov x1, x21
    mov x2, #DIR_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, .Lws_close_os_err
    cbz x0, .Lws_eof
    mov x25, x21                    // cur
    add x26, x21, x0                // end
.Lws_ent:
    cmp x25, x26
    b.hs .Lws_read
    ldrh w9, [x25, #DE_LENGTH]
    cbz w9, .Lws_read
    add x27, x25, x9                // next
    add x28, x25, #DE_NAME          // name cstr
    // Skip "." and ".."
    ldrb w10, [x28]
    cmp w10, #'.'
    b.ne 1f
    ldrb w10, [x28, #1]
    cbz w10, .Lws_next
    cmp w10, #'.'
    b.ne 1f
    ldrb w10, [x28, #2]
    cbz w10, .Lws_next
1:  // Check UTF-8
    mov x0, x28
    bl f_c_len
    mov x1, x0
    mov x0, x28
    bl SYM(k_utf8)
    cbz x0, .Lws_close_utf8
    // Validate <20d>-<16alnum>.waiter
    mov x0, x28
    add x1, sp, #136
    bl f_waiter_valid_name
    cbz x0, .Lws_close_unexp
    // Build entry_path = queue + "/" + name
    mov x0, x19
    mov x1, x28
    add x2, sp, #144
    bl f_join_c
    // Open entry read-only, O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_NOENT
    b.eq .Lws_next                  // waiter left concurrently
    cmn x0, #E_LOOP
    b.eq .Lws_close_leaf_sym
    tbnz x0, #63, .Lws_close_leaf_open
    mov x22, x0                     // efd
    // Verify opened fd is S_IFREG
    add x1, sp, #160
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lws_close_efd_os
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lws_close_efd_notreg
    // Probe flock(LOCK_EX | LOCK_NB): Ok => abandoned (ignore!), EWOULDBLOCK => live waiter!
    mov x0, x22
    mov x1, #(LOCK_EX | LOCK_NB)
    bl f_flock_retry
    mov x25, x0                     // save flock rc (x25 free, next is in x27!)
    mov x0, x22
    bl SYM(sys_close)
    cbz x25, .Lws_next              // abandoned waiter: leave file untouched, skip
    cmn x25, #E_WOULDBLOCK
    b.ne .Lws_close_entry_os
    // Live waiter!
    ldr x9, [sp, #136]              // seq
    cbz x23, 2f
    cmp x9, x24
    csel x24, x9, x24, hi
    ldr x1, [sp, #112]              // out_min_name
    cbz x1, 3f
    mov x0, x28
    bl f_memcmp_44
    cmp x0, #0
    b.ge 3f
    ldr x0, [sp, #112]
    mov x1, x28
    mov x2, #45
    bl f_copy_n
    b 3f
2:  mov x24, x9
    ldr x0, [sp, #112]
    cbz x0, 3f
    mov x1, x28
    mov x2, #45
    bl f_copy_n
3:  add x23, x23, #1
.Lws_next:
    mov x25, x27
    b .Lws_ent

.Lws_eof:
    mov x0, x20
    bl SYM(sys_close)
    // Verify queue route didn't change during scan
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #160
    bl SYM(sys_statat)
    tbnz x0, #63, .Lws_gone
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .Lws_gone
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    ldp x12, x13, [sp, #120]
    cmp x10, x12
    b.ne .Lws_gone
    cmp x11, x13
    b.ne .Lws_gone
    ldr x9, [sp, #96]
    str x23, [x9]
    ldr x9, [sp, #104]
    str x24, [x9]
.Lws_ok_noent:
    mov x0, #0
    b .Lws_ret

.Lws_close_efd_notreg:
    mov x0, x22
    bl SYM(sys_close)
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x19
    ADDR x1, f_msg_wq_reg
    mov x2, #f_msg_wq_reg_len
    bl f_emit_waiter_err
    b .Lws_ret
.Lws_close_efd_os:
    mov x25, x0
    mov x0, x22
    bl SYM(sys_close)
.Lws_close_entry_os:
    mov x0, x20
    bl SYM(sys_close)
    add x0, sp, #144
    mov x1, x25
    bl f_emit_waiter_os_err
    b .Lws_ret
.Lws_close_leaf_sym:
    mov x0, x20
    bl SYM(sys_close)
    add x0, sp, #144
    bl f_emit_waiter_leaf_sym
    b .Lws_ret
.Lws_close_leaf_open:
    mov x25, x0
    mov x0, x20
    bl SYM(sys_close)
    add x0, sp, #144
    mov x1, x25
    bl f_emit_waiter_leaf_open
    b .Lws_ret
.Lws_close_utf8:
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x19
    ADDR x1, f_msg_wq_utf8
    mov x2, #f_msg_wq_utf8_len
    bl f_emit_waiter_err
    b .Lws_ret
.Lws_close_unexp:
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x19
    ADDR x1, f_msg_wq_unexp
    mov x2, #f_msg_wq_unexp_len
    bl f_emit_waiter_err
    b .Lws_ret
.Lws_close_not_dir:
    mov x0, x20
    bl SYM(sys_close)
.Lws_not_dir:
    mov x0, x19
    ADDR x1, f_msg_wq_dir
    mov x2, #f_msg_wq_dir_len
    bl f_emit_waiter_err
    b .Lws_ret
.Lws_close_gone:
    mov x0, x20
    bl SYM(sys_close)
.Lws_gone:
    mov x0, x19
    ADDR x1, f_msg_wq_gone
    mov x2, #f_msg_wq_gone_len
    bl f_emit_waiter_err
    b .Lws_ret
.Lws_close_os_err:
    mov x25, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x25
.Lws_os_err:
    mov x1, x0
    mov x0, x19
    bl f_emit_waiter_os_err
.Lws_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// f_waiter_verify(const STR *queue, const WAITER *w) -> 1 intact, 0 changed/disappeared
f_waiter_verify:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // queue
    mov x20, x1                     // waiter
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 8f
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    ldp x12, x13, [x20, #W_QDEV]
    cmp x10, x12
    b.ne 8f
    cmp x11, x13
    b.ne 8f
    mov x0, #AT_FDCWD
    ldr x1, [x20, #W_PATH]
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    ldp x12, x13, [x20, #W_DEV]
    cmp x10, x12
    b.ne 8f
    cmp x11, x13
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// f_waiter_drop(const STR *queue, WAITER *w): identity-verified unlink (while locked), then close fd.
f_waiter_drop:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // queue
    mov x20, x1                     // w
    ldr x9, [x20, #W_FD]
    tbnz x9, #63, 9f                // already closed (-1)
    mov x0, x19
    mov x1, x20
    bl f_waiter_verify
    cbz x0, 1f                      // replaced/swapped: preserve file!
    ldr x0, [x20, #W_PATH]
    bl SYM(sys_unlink)
1:  ldr x0, [x20, #W_FD]
    bl SYM(sys_close)
    mov x9, #-1
    str x9, [x20, #W_FD]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// f_waiter_join(const STR *queue, const STR *ws_disp, uint64_t start_ms, uint64_t wait_ms, WAITER *out) -> 0 or br exit (2/7)
f_waiter_join:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: count, [sp, #88]: max_seq, [sp, #96]: nonce, [sp, #104]: ws_disp STR*
    // [sp, #128..]: STAT_STRUCT
    mov x19, x0                     // queue STR*
    str x1, [sp, #104]              // ws_disp STR*
    mov x20, x2                     // start_ms
    mov x21, x3                     // wait_ms
    mov x22, x4                     // out WAITER*
    mov x9, #-1
    str x9, [x22, #W_FD]

    // mkdir(queue, 0700) if absent
    ldr x0, [x19]
    mov x1, #0700
    bl SYM(sys_mkdir)
    cbz x0, 1f
    cmn x0, #E_EXIST
    b.ne .Lwj_os_err
1:  // lstat(queue) must be directory; save q_dev/q_ino
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #128
    bl SYM(sys_statat)
    tbnz x0, #63, .Lwj_os_err
    add x9, sp, #128
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .Lwj_not_dir
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    stp x10, x11, [x22, #W_QDEV]

    // Scan live waiters to get max_seq
    mov x0, x19
    add x1, sp, #80
    add x2, sp, #88
    mov x3, #0
    bl f_waiters_scan
    cbnz x0, .Lwj_ret
    ldr x23, [sp, #88]              // max_seq
    adds x23, x23, #1               // sequence = max_seq + 1
    b.cs .Lwj_seq_exhausted

    mov x24, #0                     // attempt = 0..63
.Lwj_try:
    cmp x24, #WAITER_ATTEMPTS
    b.hs .Lwj_alloc_exhausted
    add x0, sp, #96
    mov x1, #8
    bl SYM(sys_random)
    tbnz x0, #63, .Lwj_os_err
    mov x0, x23
    ldr x1, [sp, #96]
    add x2, x22, #W_NAME
    bl f_waiter_format_name
    mov x0, x19
    add x1, x22, #W_NAME
    add x2, x22, #W_PATH
    bl f_join_c
    ldr x0, [x22, #W_PATH]
    NUMBER w1, (O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    mov x2, #0600
    bl f_open_retry
    cmn x0, #E_EXIST
    b.ne 2f
    add x24, x24, #1
    b .Lwj_try
2:  tbnz x0, #63, .Lwj_os_err
    mov x25, x0                     // fd
    str x25, [x22, #W_FD]
    // Enforce mode 0600 regardless of umask
    ldr x0, [x22, #W_PATH]
    mov x1, #0600
    bl SYM(sys_chmod)
    // fstat(fd) -> verify S_IFREG and save (dev, ino)
    mov x0, x25
    add x1, sp, #128
    bl SYM(sys_fstat)
    tbnz x0, #63, .Lwj_drop_os_err
    add x9, sp, #128
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lwj_drop_not_reg
    LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    stp x10, x11, [x22, #W_DEV]

    // Acquire exclusive flock on our own waiter registration (sharing start_ms/wait_ms deadline!)
.Lwj_lock:
    bl f_clock_ms
    sub x10, x0, x20                // elapsed
    cmp x10, x21
    b.hs .Lwj_timeout
    mov x0, x25
    mov x1, #(LOCK_EX | LOCK_NB)
    bl f_flock_retry
    cbz x0, .Lwj_locked
    cmn x0, #E_WOULDBLOCK
    b.ne .Lwj_drop_os_err
    bl f_clock_ms
    sub x10, x0, x20
    subs x11, x21, x10
    csel x11, xzr, x11, lo
    mov x0, #WAITER_POLL_MS
    cmp x11, x0
    csel x0, x11, x0, lo
    bl SYM(sys_sleep)
    b .Lwj_lock

.Lwj_locked:
    // Verify identity after locking
    mov x0, x19
    mov x1, x22
    bl f_waiter_verify
    cbz x0, .Lwj_drop_gone
    mov x0, #0
    b .Lwj_ret

.Lwj_timeout:
    mov x0, x19
    mov x1, x22
    bl f_waiter_drop
    ADDR x0, f_role_workspace
    ldr x1, [sp, #104]              // ws_disp STR*
    mov x2, x21                     // wait_ms
    mov x3, #1                      // retryable = 1
    bl f_emit_lock_timeout
    b .Lwj_ret
.Lwj_drop_gone:
    mov x0, x19
    mov x1, x22
    bl f_waiter_drop
    add x0, x22, #W_PATH
    ADDR x1, f_msg_wq_gone
    mov x2, #f_msg_wq_gone_len
    bl f_emit_waiter_err
    b .Lwj_ret
.Lwj_drop_not_reg:
    mov x0, x19
    mov x1, x22
    bl f_waiter_drop
    mov x0, x19
    ADDR x1, f_msg_wq_reg
    mov x2, #f_msg_wq_reg_len
    bl f_emit_waiter_err
    b .Lwj_ret
.Lwj_drop_os_err:
    mov x26, x0
    mov x0, x19
    mov x1, x22
    bl f_waiter_drop
    mov x0, x26
.Lwj_os_err:
    mov x1, x0
    mov x0, x19
    bl f_emit_waiter_os_err
    b .Lwj_ret
.Lwj_not_dir:
    mov x0, x19
    ADDR x1, f_msg_wq_dir
    mov x2, #f_msg_wq_dir_len
    bl f_emit_waiter_err
    b .Lwj_ret
.Lwj_seq_exhausted:
    mov x0, x19
    ADDR x1, f_msg_wq_seq
    mov x2, #f_msg_wq_seq_len
    bl f_emit_waiter_err
    b .Lwj_ret
.Lwj_alloc_exhausted:
    mov x0, x19
    ADDR x1, f_msg_wq_alloc
    mov x2, #f_msg_wq_alloc_len
    bl f_emit_waiter_err
.Lwj_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// f_take_one_lock(const STR *path, const char *role, const char *desc_role, uint64_t wait_ms, uint64_t mode_flags, int64_t *fd_out)
// Pass via x0 = LOCK_REQ ptr (48 bytes):
//   +0:  path STR*
//   +8:  role C-str
//   +16: desc_role C-str (or 0 for plain path)
//   +24: wait_ms u64
//   +32: flags u64: bit0=retryable, bit1=allow_symlink (.sync.lock), bit2=shared (LOCK_SH), bit3=is_opener_sh, bit4=use_waiters (.write.lock)
//   +40: fd_out int64_t*
// Returns 0 on success, else br exit status (2 or 7) after emitting br's error.
#define TL_STAT_OFF  (112 + W_SIZE + 96)
#define TL_FRAME     (TL_STAT_OFF + STAT_STRUCT)
f_take_one_lock:
    sub sp, sp, #TL_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   disp STR
    // [sp, #96]:       start_ms
    // [sp, #104]:      rt_changed: the queue's own files, gone again at the end, are no change
    // [sp, #112..223]: WAITER (W_SIZE = 112)
    // [sp, #224..239]: queue STR
    // [sp, #240..255]: scan_count u64, scan_max_seq u64
    // [sp, #256..303]: min_name[48]
    // [sp, #304..319]: tmp parent STR
    // [sp, #320..]:    STAT_STRUCT
    mov x19, x0                     // req
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    str x9, [sp, #104]
    ldr x20, [x19, #0]              // path STR*
    ldr x21, [x19, #8]              // role
    ldr x22, [x19, #16]             // desc_role
    ldr x23, [x19, #24]             // wait_ms
    ldr x24, [x19, #32]             // flags
    mov x9, #-1
    str x9, [sp, #(112 + W_FD)]
    // Build display path (plain or <desc_role sha256=...>)
    cbnz x22, 1f
    ldp x0, x1, [x20]
    stp x0, x1, [sp, #80]
    b 2f
1:  ldp x0, x1, [x20]
    mov x2, x22
    add x3, sp, #80
    bl f_path_descriptor

2:  // Validate path via lstat unless allow_symlink (bit 1)
    tbnz x24, #1, .Ltl_open
    mov x0, #AT_FDCWD
    ldr x1, [x20]
    add x2, sp, #TL_STAT_OFF
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Ltl_open
    tbnz x0, #63, .Ltl_inspect_err
    add x9, sp, #TL_STAT_OFF
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq .Ltl_open
    // Unsafe path (symlink, dir, fifo, etc.)
    mov x0, x21
    add x1, sp, #80
    mov x2, #0
    bl f_emit_lock_cfg_err
    b .Ltl_ret

.Ltl_open:
    ldr x0, [x20]
    tbnz x24, #1, 3f
    NUMBER w1, (O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
    b 4f
3:  NUMBER w1, (O_RDWR | O_CREAT | O_CLOEXEC)
4:  mov x2, #0666
    bl f_open_retry
    tbnz x0, #63, .Ltl_after_open_err
    mov x25, x0                     // fd
    // Verify opened fd is regular file (unless allow_symlink)
    tbnz x24, #1, .Ltl_flock
    add x1, sp, #TL_STAT_OFF
    bl SYM(sys_fstat)
    tbnz x0, #63, .Ltl_close_open_err
    add x9, sp, #TL_STAT_OFF
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq .Ltl_flock
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x21
    add x1, sp, #80
    mov x2, #0
    bl f_emit_lock_cfg_err
    b .Ltl_ret

.Ltl_flock:
    bl f_clock_ms
    str x0, [sp, #96]               // start_ms
    mov x26, #LOCK_EX
    tbz x24, #2, 5f
    mov x26, #LOCK_SH
5:  orr x26, x26, #LOCK_NB
    // Workspace write lock (bit 4) uses .write-waiters.lock/ FIFO queue!
    tbnz x24, #4, .Ltl_waiters_start

.Ltl_poll:
    mov x0, x25
    mov x1, x26
    bl f_flock_retry
    cbz x0, .Ltl_ok
    cmn x0, #E_WOULDBLOCK
    b.ne .Ltl_close_open_err
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9                 // elapsed_ms
    cmp x10, x23
    b.hs .Ltl_timeout
    sub x11, x23, x10               // remaining
    mov x0, #POLL_MS
    cmp x11, x0
    csel x0, x11, x0, lo
    bl SYM(sys_sleep)
    b .Ltl_poll

.Ltl_waiters_start:
    // Build queue = parent(lock_path) + "/.write-waiters.lock"
    ldp x0, x1, [x20]
    add x2, sp, #304                // parent STR
    add x3, sp, #224                // tmp base STR
    bl f_split_path
    add x0, sp, #304
    ADDR x1, f_name_waiters_dir
    add x2, sp, #224                // queue STR
    bl f_join_c
    // Check live waiters (does NOT create .write-waiters.lock/ if absent!)
    add x0, sp, #224
    add x1, sp, #240                // count
    add x2, sp, #248                // max_seq
    mov x3, #0
    bl f_waiters_scan
    cbnz x0, .Ltl_close_ret
    ldr x9, [sp, #240]
    cbnz x9, .Ltl_waiters_slow      // live waiters present -> must NOT overtake!
    // Fast path: no live waiters -> try lock once without creating .write-waiters.lock/
    mov x0, x25
    mov x1, x26
    bl f_flock_retry
    cbz x0, .Ltl_ok
    cmn x0, #E_WOULDBLOCK
    b.ne .Ltl_close_open_err

.Ltl_waiters_slow:
    bl SYM(part_is_abroad)          // br asks for another tracker's lock once. Whoever asks again here has no time left to wait
    cbz x0, 7f
    ADDR x9, SYM(g_waited)
    ldp x2, x3, [x9]
    ldp x0, x1, [x20]
    cmp x1, x3
    b.ne 7f
    mov x1, x2
    mov x2, x3
    bl SYM(k_equal)
    cbnz x0, .Ltl_timeout
7:
    // Check timeout BEFORE creating .write-waiters.lock/ (matches --lock-timeout 0!)
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9
    cmp x10, x23
    b.hs .Ltl_timeout
    // Join queue (.write-waiters.lock/ 0700 + <20d>-<16hex>.waiter 0600 locked)
    add x0, sp, #224                // queue STR*
    add x1, sp, #80                 // ws_disp STR*
    ldr x2, [sp, #96]               // start_ms
    mov x3, x23                     // wait_ms
    add x4, sp, #112                // WAITER*
    bl f_waiter_join
    cbnz x0, .Ltl_close_ret

.Ltl_w_loop:
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9
    cmp x10, x23
    b.hs .Ltl_w_timeout
    sub x11, x23, x10
    mov x0, #WAITER_POLL_MS
    cmp x11, x0
    csel x0, x11, x0, lo
    bl SYM(sys_sleep)
    // Verify our waiter registration wasn't replaced/swapped, then check is_first
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_verify
    cbz x0, .Ltl_w_gone
    add x0, sp, #224
    add x1, sp, #240                // count
    add x2, sp, #248                // max_seq
    add x3, sp, #256                // min_name[48]
    bl f_waiters_scan
    cbnz x0, .Ltl_w_drop_ret
    ldr x9, [sp, #240]
    cbz x9, .Ltl_w_loop
    add x0, sp, #256
    add x1, sp, #(112 + W_NAME)
    bl f_memcmp_44
    cbnz x0, .Ltl_w_loop            // not first yet
    // Re-check deadline before retrying OS lock
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9
    cmp x10, x23
    b.hs .Ltl_w_loop                // let top of loop emit timeout
    mov x0, x25
    mov x1, x26
    bl f_flock_retry
    cbz x0, .Ltl_w_got
    cmn x0, #E_WOULDBLOCK
    b.eq .Ltl_w_loop
    mov x26, x0
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_drop
    mov x0, x26
    b .Ltl_close_open_err
.Ltl_w_got:
    // Re-check deadline after acquiring OS lock (br src/sync/mod.rs:2173)
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9
    cmp x10, x23
    b.hs .Ltl_w_timeout
    // Final waiter identity check before dropping registration
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_verify
    cbz x0, .Ltl_w_gone
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_drop
    b .Ltl_ok

.Ltl_w_gone:
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_drop
    add x0, sp, #(112 + W_PATH)
    ADDR x1, f_msg_wq_gone
    mov x2, #f_msg_wq_gone_len
    bl f_emit_waiter_err
    b .Ltl_close_ret
.Ltl_w_drop_ret:
    mov x26, x0
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_drop
    mov x0, x26
.Ltl_close_ret:
    mov x26, x0
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x26
    b .Ltl_ret
.Ltl_w_timeout:
    add x0, sp, #224
    add x1, sp, #112
    bl f_waiter_drop
    b .Ltl_timeout

.Ltl_ok:
    ldr x9, [x19, #40]
    str x25, [x9]
    mov x0, #0
    b .Ltl_ret

.Ltl_timeout:
    mov x0, x25
    bl SYM(sys_close)
    ldp x9, x10, [x20]
    ADDR x0, SYM(g_waited)
    stp x9, x10, [x0]
    mov x1, #16
    bl SYM(run_keep)
    tbnz x24, #3, 6f                // is_opener_sh
    mov x0, x21                     // role
    add x1, sp, #80                 // disp
    mov x2, x23                     // wait_ms
    and x3, x24, #1                 // retryable
    bl f_emit_lock_timeout
    b .Ltl_ret
6:  add x0, sp, #80
    mov x1, x23
    mov x2, #0                      // shared opener timeout
    bl f_emit_opener_timeout
    b .Ltl_ret

.Ltl_after_open_err:
    cmn x0, #E_LOOP
    b.ne .Ltl_open_err
    mov x0, x21
    add x1, sp, #80
    mov x2, #0
    bl f_emit_lock_cfg_err
    b .Ltl_ret
.Ltl_close_open_err:
    mov x26, x0
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x26
.Ltl_open_err:
    mov x2, x0
    mov x0, x21
    add x1, sp, #80
    bl f_emit_lock_cfg_err
    b .Ltl_ret
.Ltl_inspect_err:
    sub x2, x0, #4096               // encode lstat failure -> "Failed to inspect ..."
    mov x0, x21
    add x1, sp, #80
    bl f_emit_lock_cfg_err
.Ltl_ret:
    ldr x10, [sp, #104]
    ADDR x9, SYM(rt_changed)
    str x10, [x9]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #TL_FRAME
    ret

// f_try_open_reg(const char *path, int64_t *fd_out):
// Validates non-symlink/regular (if exists), opens O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC mode 0666, checks fstat S_IFREG.
// Returns 0 on success, -E_LOOP for unsafe/non-regular, or -errno.
f_try_open_reg:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // path
    mov x20, x1                     // fd_out
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 1f
    tbnz x0, #63, .Ltor_ret
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 1f
    mov x0, #-E_LOOP
    b .Ltor_ret
1:  mov x0, x19
    NUMBER w1, (O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl f_open_retry
    tbnz x0, #63, .Ltor_ret
    mov x21, x0
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 2f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 3f
    mov x0, #-E_LOOP
2:  mov x19, x0
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x19
    b .Ltor_ret
3:  str x21, [x20]
    mov x0, #0
.Ltor_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// f_probe_lock_ro(const char *path, uint64_t allow_symlink):
// Read-only probe (creates ZERO files) matching doctordb.rt::check_lock_file_err / check_sync_lock_err.
// Returns:
//   0             : ok (writable regular file, or ENOENT in writable parent dir)
//   1             : unsafe (symlink or non-regular file, when allow_symlink == 0)
//   -errno        : open failed (or ENOENT in unwritable parent -> -E_ACCES)
//   -(errno+4096) : lstat failed with errno != ENOENT
f_probe_lock_ro:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: parent STR, [sp, #48..63]: base STR, [sp, #80..]: stat buf
    mov x19, x0                     // path
    mov x20, x1                     // allow_symlink
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Lpr_noent
    tbnz x0, #63, .Lpr_lstat_err
    add x9, sp, #80
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cbnz x20, .Lpr_allow_sym
    cmp w10, #S_IFREG
    b.ne .Lpr_unsafe
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_LOOP
    b.eq .Lpr_unsafe
    tbnz x0, #63, .Lpr_ret
    bl SYM(sys_close)
    mov x0, #0
    b .Lpr_ret
.Lpr_allow_sym:
    cmp w10, #S_IFLNK
    b.ne 1f
    // Dangling .sync.lock symlink is allowed (S13.7.2)
    mov x0, x19
    add x1, sp, #80
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq .Lpr_ok
1:  mov x0, x19
    NUMBER w1, (O_RDWR | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lpr_ret
    bl SYM(sys_close)
    mov x0, #0
    b .Lpr_ret
.Lpr_noent:
    // Check whether parent folder is writable (mode & S_IWUSR, when euid != 0)
    bl SYM(sys_geteuid)
    cbz x0, .Lpr_ok
    mov x0, x19
    bl f_c_len
    mov x1, x0
    mov x0, x19
    add x2, sp, #32
    add x3, sp, #48
    bl f_split_path
    ldr x0, [sp, #40]               // parent.n
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x19, x0
    ldp x1, x2, [sp, #32]
    bl f_copy_n
    strb wzr, [x0]
    mov x0, x19
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, .Lpr_eacces
    add x9, sp, #80
    LOAD_MODE w10, x9
    tst w10, #S_IWUSR
    b.eq .Lpr_eacces
.Lpr_ok:
    mov x0, #0
    b .Lpr_ret
.Lpr_eacces:
    mov x0, #-E_ACCES
    b .Lpr_ret
.Lpr_unsafe:
    mov x0, #1
    b .Lpr_ret
.Lpr_lstat_err:
    sub x0, x0, #4096
.Lpr_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// f_take_openers_ex(const STR *openers_path, uint64_t wait_ms, uint64_t req_trans, int64_t *fd_trans_out, int64_t *fd_open_out):
// Validates openers_path first (without creating .transition.lock), then takes .transition.lock (barrier) and .br-db-openers-<hash>.lock, both LOCK_EX.
// When .transition.lock fails with req_trans != 0, emits WAL_CHECKPOINT_SKIPPED_MSG without creating openers_path. With req_trans 2 there is no barrier, and no such file.
// Returns 0 on success, else 7 after emitting error. With a wait_ms of -1 it asks once, and says -E_WOULDBLOCK without an error.
f_take_openers_ex:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: start_ms, [sp, #104]: trans_path ptr
    mov x19, x0                     // openers_path STR*
    mov x20, x1                     // wait_ms
    mov x21, x2                     // req_trans
    mov x22, x3                     // fd_trans_out
    mov x23, x4                     // fd_open_out
    // 0. Check openers_path read-only FIRST so bad openers_path never creates .transition.lock!
    ldr x0, [x19]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 01f
    mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    cmp x0, #1
    b.eq .Ltoe_bad_open
    mov x2, x0
    ADDR x0, f_role_openers
    mov x1, x19
    bl f_emit_lock_cfg_err
    b .Ltoe_ret
01: // Build trans_path = openers_path without ".lock" + ".transition.lock\0"
    ldp x24, x25, [x19]
    cmp x25, #5
    b.lo .Ltoe_bad_open
    sub x25, x25, #5                // strip ".lock"
    add x0, x25, #17
    bl SYM(arena_alloc)
    str x0, [sp, #104]
    mov x1, x24
    mov x2, x25
    bl f_copy_n
    ADDR x1, f_suf_trans_lock
    mov x2, #16
    bl f_copy_n
    strb wzr, [x0]

    bl f_clock_ms
    str x0, [sp, #96]

.Ltoe_loop:
    mov x26, #-1                    // trans_fd
    mov x27, #-1                    // open_fd
    cmp x21, #2
    b.eq 2f
    // 1. Try transition barrier
    ldr x0, [sp, #104]
    mov x1, x22
    bl f_try_open_reg
    tbnz x0, #63, 1f
    ldr x26, [x22]
    mov x0, x26
    mov x1, #(LOCK_EX | LOCK_NB)
    bl f_flock_retry
    cbz x0, 2f
    cmn x0, #E_WOULDBLOCK
    b.eq .Ltoe_retry
    // Unexpected flock error on transition
    b .Ltoe_close_err_t
1:  // Could not open transition.lock: fail with WAL_CHECKPOINT_SKIPPED_MSG if req_trans != 0 (S13.7.2)
    cbnz x21, .Ltoe_trans_skip
    mov x26, #-1

2:  // 2. Open and LOCK_EX openers_path (always strictly validated)
    ldr x0, [x19]
    mov x1, x23
    bl f_try_open_reg
    tbnz x0, #63, .Ltoe_err_open
    ldr x27, [x23]
    mov x0, x27
    mov x1, #(LOCK_EX | LOCK_NB)
    bl f_flock_retry
    cbz x0, .Ltoe_ok
    cmn x0, #E_WOULDBLOCK
    b.eq .Ltoe_retry
    b .Ltoe_close_err_o

.Ltoe_retry:
    tbnz x27, #63, 3f
    mov x0, x27
    bl SYM(sys_close)
3:  tbnz x26, #63, 4f
    mov x0, x26
    bl SYM(sys_close)
4:  tbnz x20, #63, .Ltoe_not_now
    bl f_clock_ms
    ldr x9, [sp, #96]
    sub x10, x0, x9
    cmp x10, x20
    b.hs .Ltoe_timeout
    sub x11, x20, x10
    mov x0, #POLL_MS
    cmp x11, x0
    csel x0, x11, x0, lo
    bl SYM(sys_sleep)
    b .Ltoe_loop

.Ltoe_ok:
    str x26, [x22]
    str x27, [x23]
    mov x0, #0
    b .Ltoe_ret

.Ltoe_not_now:
    mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    mov x0, #-E_WOULDBLOCK
    b .Ltoe_ret

.Ltoe_timeout:
    mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl f_emit_opener_timeout
    b .Ltoe_ret

.Ltoe_trans_skip:
    mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    bl f_emit_wal_checkpoint_skipped
    b .Ltoe_ret

.Ltoe_close_err_o:
    mov x28, x0
    mov x0, x27
    bl SYM(sys_close)
    mov x0, x28
.Ltoe_close_err_t:
.Ltoe_err_open:
    mov x28, x0
    tbnz x26, #63, 5f
    mov x0, x26
    bl SYM(sys_close)
5:  mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    cmn x28, #E_LOOP
    b.ne 6f
.Ltoe_bad_open:
    ADDR x0, f_role_openers
    mov x1, x19
    mov x2, #0
    bl f_emit_lock_cfg_err
    b .Ltoe_ret
6:  ADDR x0, f_role_openers
    mov x1, x19
    mov x2, x28
    bl f_emit_lock_cfg_err
.Ltoe_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t hold_own(void): 1 if a HOLD of this process has .write.lock: to ask for it again would wait for itself
FN(hold_own)
    ADDR x9, SYM(g_write_locks)
    ldr x9, [x9]
    cmp x9, #0
    cset x0, gt
    ret
END(hold_own)

// void hold_drop(HOLD *hold)
// Releases and closes all open lock fds in reverse acquisition order. Idempotent.
FN(hold_drop)
    cbz x0, 9f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #-1
    // Reverse order: openers -> transition -> sync -> jsonl -> db -> write
    ldr x0, [x19, #H_FD_OPENERS]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_OPENERS]
1:  ldr x0, [x19, #H_FD_TRANSITION]
    tbnz x0, #63, 2f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_TRANSITION]
2:  ldr x0, [x19, #H_FD_SYNC]
    tbnz x0, #63, 3f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_SYNC]
3:  ldr x0, [x19, #H_FD_JSONL]
    tbnz x0, #63, 4f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_JSONL]
4:  ldr x0, [x19, #H_FD_DB]
    tbnz x0, #63, 5f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_DB]
5:  ldr x0, [x19, #H_FD_WRITE]
    tbnz x0, #63, 6f
    bl SYM(sys_close)
    str x20, [x19, #H_FD_WRITE]
    ADDR x9, SYM(g_write_locks)
    ldr x10, [x9]
    sub x10, x10, #1
    str x10, [x9]
6:  str xzr, [x19, #H_HELD]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
9:  ret
END(hold_drop)

// f_canon_parent_and_base(const STR *full_path, const STR *canon_dir, const STR *setup_dir, STR *cparent_out, STR *base_out):
// Fast path: if full_path starts with setup_dir + "/" and remainder has no '/', cparent = canon_dir.
// Otherwise canonicalizes parent directory via file_canon_dir.
// Pass via 4 args + stack? No, just pass: x0 = full_path STR*, x1 = setup SETUP*, x2 = canon_dir STR*, x3 = cparent_out, x4 = base_out!
f_canon_parent_and_base:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: raw_parent STR
    mov x19, x0                     // full_path STR*
    mov x20, x1                     // setup
    mov x21, x2                     // canon_dir STR*
    mov x22, x3                     // cparent_out
    mov x23, x4                     // base_out
    ldp x0, x1, [x19]
    add x2, sp, #64
    mov x3, x23
    bl f_split_path
    // Fast path: compare raw_parent with setup->dir
    ldp x0, x1, [sp, #64]
    ldp x9, x10, [x20, #SU_DIR]
    cmp x1, x10
    b.ne 1f
    mov x2, x1
    mov x1, x9
    bl SYM(k_equal)
    cbz x0, 1f
    ldp x0, x1, [x21]
    stp x0, x1, [x22]
    mov x0, #0
    b 9f
1:  // Copy raw_parent with NUL and call file_canon_dir
    ldp x24, x9, [sp, #64]
    add x0, x9, #1
    bl SYM(arena_alloc)
    mov x19, x0
    mov x1, x24
    ldr x2, [sp, #72]
    bl f_copy_n
    strb wzr, [x0]
    mov x0, x19
    mov x1, x22
    bl SYM(file_canon_dir)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t hold_take(SETUP *setup, uint64_t kind, HOLD *out)
// Acquires br's locks in br's exact order:
//   1. .write.lock
//   2. .br-db-write-<hash>.lock
//   3. .br-jsonl-write-<hash>.lock
//   4. .sync.lock
//   5. .br-db-openers-<hash>.lock (shared or transition + exclusive)
// Returns 0 on success, NOT_MINE (-1) if setup/args cannot be handled, or br's exit status (2 or 7) after emitting error.
FN(hold_take)
    mov x3, #-1                     // req_trans_override = -1 (default: !SU_HAS_DB && SU_HAS_JSONL)
    b f_hold_take_impl
END(hold_take)

f_hold_take_impl:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..127]:  LOCK_REQ (48 bytes)
    // [sp, #128..143]: lock_path STR
    // [sp, #144..159]: cparent STR
    // [sp, #160..175]: base STR
    // [sp, #176..183]: parsed_timeout u64
    // [sp, #184..191]: start_ms u64 (for shared timeout budget across write+db+jsonl)
    // [sp, #192..199]: orig_timeout_ms u64
    // [sp, #200..207]: req_trans_override i64 (-1=default, 0=no, 1=yes)
    mov x19, x0                     // setup
    mov x20, x1                     // kind
    mov x21, x2                     // out (HOLD *)
    str x3, [sp, #200]              // req_trans_override
    bl SYM(read_release)            // or it would wait for this process itself
    cbz x19, .Lht_notmine
    cbz x21, .Lht_notmine

    // Default kind when kind == 0
    cbnz x20, 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x20, #HOLD_ALL_WRITE
    tbz x9, #1, 1f                  // F_NO_DB (bit 1)
    mov x20, #HOLD_NO_DB

1:  // Initialize HOLD unless HOLD_ADD is set
    tbnz x20, #6, .Lht_timeout      // HOLD_ADD == 64 (bit 6)
    // Preserve out->timeout_ms if HOLD_USE_TIMEOUT (bit 7) is set
    ldr x22, [x21, #H_TIMEOUT_MS]
    mov x9, #0
2:  str xzr, [x21, x9]
    add x9, x9, #8
    cmp x9, #H_SIZE
    b.lo 2b
    mov x9, #-1
    str x9, [x21, #H_FD_WRITE]
    str x9, [x21, #H_FD_DB]
    str x9, [x21, #H_FD_JSONL]
    str x9, [x21, #H_FD_OPENERS]
    str x9, [x21, #H_FD_TRANSITION]
    str x9, [x21, #H_FD_SYNC]
    tbz x20, #7, .Lht_timeout
    str x22, [x21, #H_TIMEOUT_MS]

.Lht_timeout:
    tbnz x20, #7, 3f                // HOLD_USE_TIMEOUT: keep caller's out->timeout_ms
    tbnz x20, #6, 3f                // HOLD_ADD: keep existing out->timeout_ms
    add x0, sp, #176
    bl f_parse_argv_timeout
    cmn x0, #1
    b.eq .Lht_notmine
    cbnz x0, 25f
    ldr x22, [sp, #176]
    b 26f
25: add x0, sp, #176
    bl SYM(setup_lock_timeout)
    cbz x0, 255f
    ldr x22, [sp, #176]
    b 26f
255: mov x22, #DEFAULT_TIMEOUT_MS
26: str x22, [x21, #H_TIMEOUT_MS]
3:  ldr x22, [x21, #H_TIMEOUT_MS]   // x22 = wait_ms
    str x22, [sp, #192]
    bl f_clock_ms
    str x0, [sp, #184]              // start_ms

    // Canonicalize setup->dir once (cached in out->canon_dir)
    ldr x9, [x21, #H_CANON_DIR]
    cbnz x9, .Lht_ws
    ldr x0, [x19, #SU_DIR]
    cbz x0, .Lht_notmine
    add x1, x21, #H_CANON_DIR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lht_notmine

    // ---- Step 1: .write.lock (HOLD_WRITE)
.Lht_ws:
    tbz x20, #0, .Lht_db
    ldr x9, [x21, #H_FD_WRITE]
    tbz x9, #63, .Lht_db            // already held
    add x0, x21, #H_CANON_DIR
    ADDR x1, f_name_write_lock
    add x2, sp, #128
    bl f_join_c
    add x0, sp, #128
    str x0, [sp, #80]               // path STR*
    ADDR x0, f_role_workspace
    str x0, [sp, #88]               // role
    str xzr, [sp, #96]              // desc_role = NULL (plain path)
    str x22, [sp, #104]             // wait_ms
    mov x0, #17                     // retryable (1) | use_waiters (16)
    str x0, [sp, #112]
    add x0, x21, #H_FD_WRITE
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_WRITE
    str x9, [x21, #H_HELD]
    ADDR x9, SYM(g_write_locks)
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    // ---- Step 2: .br-db-write-<hash>.lock (HOLD_DB)
.Lht_db:
    tbz x20, #1, .Lht_jsonl
    ldr x9, [x21, #H_FD_DB]
    tbz x9, #63, .Lht_jsonl         // already held
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, x21, #H_CANON_DIR
    add x3, sp, #144
    add x4, sp, #160
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lht_drop_notmine
    mov x0, #0                      // db-write tag
    add x1, sp, #144
    add x2, sp, #160
    add x3, sp, #128
    bl f_authority_path
    // Remaining timeout budget from start_ms (matches br's ~49ms after 1ms on .write.lock)
    bl f_clock_ms
    ldr x9, [sp, #184]
    sub x10, x0, x9
    ldr x11, [sp, #192]
    subs x12, x11, x10
    csel x12, xzr, x12, lo
    add x0, sp, #128
    str x0, [sp, #80]
    ADDR x0, f_role_db
    str x0, [sp, #88]
    ADDR x0, f_desc_db_auth
    str x0, [sp, #96]
    str x12, [sp, #104]
    str xzr, [sp, #112]             // retryable = 0
    add x0, x21, #H_FD_DB
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_DB
    str x9, [x21, #H_HELD]

    // ---- Step 3: .br-jsonl-write-<hash>.lock (HOLD_JSONL)
.Lht_jsonl:
    tbz x20, #2, .Lht_sync
    ldr x9, [x21, #H_FD_JSONL]
    tbz x9, #63, .Lht_sync          // already held
    add x0, x19, #SU_JSONL
    mov x1, x19
    add x2, x21, #H_CANON_DIR
    add x3, sp, #144
    add x4, sp, #160
    bl f_canon_parent_and_base
    tbz x0, #63, .Lht_jl_folder
    bl SYM(line_cmd_id)             // its folder isn't there: `sync` says so, and the export of a change makes it
    cmp x0, #CMD_SYNC
    b.ne 1f
    mov x0, x19
    add x1, x21, #H_CANON_DIR
    bl SYM(setup_jsonl_gone)
    cmp x0, #0
    b.gt .Lht_fail
    b .Lht_drop_notmine
1:  tbz x20, #6, .Lht_drop_notmine  // HOLD_ADD
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, .Lht_drop_notmine  // F_NO_DB
    mov x0, x19
    bl SYM(file_make_jsonl_folder)
    cbnz x0, .Lht_drop_notmine
    add x0, x19, #SU_JSONL
    mov x1, x19
    add x2, x21, #H_CANON_DIR
    add x3, sp, #144
    add x4, sp, #160
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lht_drop_notmine
.Lht_jl_folder:
    add x0, sp, #144
    add x1, sp, #160
    add x2, sp, #80
    bl f_folder_unlisted
    cbz x0, .Lht_jl_pinned
    ldp x0, x1, [sp, #80]
    bl SYM(error_config)
    b .Lht_fail
.Lht_jl_pinned:
    mov x0, #1                      // jsonl-write tag
    add x1, sp, #144
    add x2, sp, #160
    add x3, sp, #128
    bl f_authority_path
    bl f_clock_ms
    ldr x9, [sp, #184]
    sub x10, x0, x9
    ldr x11, [sp, #192]
    subs x12, x11, x10
    csel x12, xzr, x12, lo
    add x0, sp, #128
    str x0, [sp, #80]
    ADDR x0, f_role_jsonl
    str x0, [sp, #88]
    ADDR x0, f_desc_jsonl_auth
    str x0, [sp, #96]
    str x12, [sp, #104]
    str xzr, [sp, #112]             // retryable = 0
    add x0, x21, #H_FD_JSONL
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_JSONL
    str x9, [x21, #H_HELD]

    // ---- Step 4: .sync.lock (HOLD_SYNC)
.Lht_sync:
    tbz x20, #5, .Lht_openers
    ldr x9, [x21, #H_FD_SYNC]
    tbz x9, #63, .Lht_openers       // already held
    add x0, x21, #H_CANON_DIR
    ADDR x1, f_name_sync_lock
    add x2, sp, #128
    bl f_join_c
    add x0, sp, #128
    str x0, [sp, #80]
    ADDR x0, f_role_sync
    str x0, [sp, #88]
    str xzr, [sp, #96]
    ldr x11, [sp, #192]
    str x11, [sp, #104]
    mov x0, #2                      // allow_symlink = 1 (bit 1)
    str x0, [sp, #112]
    add x0, x21, #H_FD_SYNC
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_SYNC
    str x9, [x21, #H_HELD]

    // ---- Step 5: .br-db-openers-<hash>.lock (HOLD_OPENERS_EX or HOLD_OPENERS_SH)
.Lht_openers:
    tst x20, #(HOLD_OPENERS_SH | HOLD_OPENERS_EX)
    b.eq .Lht_ok
    // Compute openers path if not cached yet
    ldr x9, [x21, #H_OPENERS_PATH]
    cbnz x9, 5f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, x21, #H_CANON_DIR
    add x3, sp, #144
    add x4, sp, #160
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lht_drop_notmine
    mov x0, #2                      // openers tag
    add x1, sp, #144
    add x2, sp, #160
    add x3, x21, #H_OPENERS_PATH
    bl f_authority_path
5:  tbz x20, #4, .Lht_op_sh         // HOLD_OPENERS_EX == 16 (bit 4)
    // Already holding exclusive?
    ldr x9, [x21, #H_HELD]
    tbnz x9, #4, .Lht_ok
    // If currently holding shared, release shared first so we don't self-deadlock
    tbz x9, #3, 51f
    ldr x0, [x21, #H_FD_OPENERS]
    tbnz x0, #63, 50f
    bl SYM(sys_close)
    mov x10, #-1
    str x10, [x21, #H_FD_OPENERS]
50: ldr x9, [x21, #H_HELD]
    bic x9, x9, #HOLD_OPENERS_SH
    str x9, [x21, #H_HELD]
51: // req_trans: override if >= 0, else 1 iff !SU_HAS_DB && SU_HAS_JSONL (S13.7.2)
    ldr x2, [sp, #200]
    tbz x2, #63, 52f
    ldr w9, [x19, #SU_HAS_DB]
    ldr w10, [x19, #SU_HAS_JSONL]
    cmp w9, #0
    cset w9, eq
    cmp w10, #0
    cset w10, ne
    and w2, w9, w10
52: ldr x9, [x21, #H_FLAGS]
    mov x10, #2                     // no barrier
    tst x9, #HF_NO_TRANSITION
    csel x2, x10, x2, ne
    add x0, x21, #H_OPENERS_PATH
    ldr x1, [sp, #192]              // wait_ms
#ifndef OS_WIN
    mov x9, #-1
    tst x20, #HOLD_OPENERS_TRY
    csel x1, x1, x9, eq
#endif
    add x3, x21, #H_FD_TRANSITION
    add x4, x21, #H_FD_OPENERS
    bl f_take_openers_ex
    cmn x0, #E_WOULDBLOCK
    b.eq .Lht_op_sh                 // beside the others
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_OPENERS_EX
    str x9, [x21, #H_HELD]
    b .Lht_ok

.Lht_op_sh:
    ldr x9, [x21, #H_HELD]
    tst x9, #(HOLD_OPENERS_SH | HOLD_OPENERS_EX)
    b.ne .Lht_ok
    add x0, x21, #H_OPENERS_PATH
    str x0, [sp, #80]
    ADDR x0, f_role_openers
    str x0, [sp, #88]
    str xzr, [sp, #96]
    mov x0, #OPENER_WAIT_MS
    str x0, [sp, #104]
    mov x0, #12                     // shared (bit 2) | is_opener_sh (bit 3)
    str x0, [sp, #112]
    add x0, x21, #H_FD_OPENERS
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_OPENERS_SH
    str x9, [x21, #H_HELD]

.Lht_ok:
    tbz x20, #0, 6f                 // HOLD_WRITE
    tbnz x20, #6, 6f                // HOLD_ADD
    bl SYM(clock_anew)
6:  mov x0, #0
    b .Lht_ret

.Lht_drop_notmine:
    mov x0, x21
    bl SYM(hold_drop)
.Lht_notmine:
    mov x0, #NOT_MINE
    b .Lht_ret

.Lht_fail:
    mov x23, x0
    ldr x9, [x21, #H_HELD]
    bic x9, x20, x9
    and x22, x9, #HOLD_TWO          // it is one of the first two
    mov x0, x21
    bl SYM(hold_drop)
    bl SYM(elsewhere_dir)           // br words it otherwise for a tracker that it found by a route
    cbz x0, .Lht_fail_own
    tbnz x23, #63, .Lht_fail_own
    mov x23, #NOT_MINE
    cbz x22, .Lht_fail_own
    bl SYM(part_says_busy)
    mov x23, x0
.Lht_fail_own:
    mov x0, x23
.Lht_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// ============================================================================
// Atomic file replacement: file_put(path, p, n) & file_put_mode(path, p, n, mode)
// ============================================================================

// int64_t file_put(const char *path, const uint8_t *p, uint64_t n)
// Writes p[0..n) atomically to `path` with mode 0600, fsyncing file and parent folder. 0 or -errno.
FN(file_put)
    mov x3, #0600
    b SYM(file_put_mode)
END(file_put)

// int64_t file_put_mode(const char *path, const uint8_t *p, uint64_t n, uint64_t mode)
// If mode != 0: opens with `mode` and explicit sys_chmod(tmp, mode). If mode == 0: opens with 0666 (umask).
FN(file_put_mode)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  parent STR
    // [sp, #112..127]: base STR
    // [sp, #128..135]: rnd u64
    // [sp, #136..143]: parent_cstr ptr
    mov x19, x0                     // path
    mov x20, x1                     // p
    mov x21, x2                     // n
    mov x22, x3                     // mode
    cbz x19, .Lfp_inval
    mov x0, x19
    bl f_c_len
    cbz x0, .Lfp_inval
    mov x1, x0
    mov x0, x19
    add x2, sp, #96
    add x3, sp, #112
    bl f_split_path
    ldr x9, [sp, #120]              // base.n
    cbz x9, .Lfp_inval

    // NUL-terminated parent string for dir fsync
    ldp x23, x24, [sp, #96]
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #136]
    mov x1, x23
    mov x2, x24
    bl f_copy_n
    strb wzr, [x0]

    // Allocate temp path buffer: parent + "/.br_put.tmp." + pid(<=20) + ".x" + hex(16) + NUL
    // Note: intentionally omits target basename so temp files for beads.base.jsonl never contain
    // ".base.jsonl" (which br doctor flags as WARN jsonl.merge_artifacts if killed before rename),
    // and prefixes hex tail with 'x' so it is never all-digits (tmp_files_orphan).
    add x0, x24, #64
    bl SYM(arena_alloc)
    mov x25, x0                     // tmp_path
    bl SYM(sys_getpid)
    mov x26, x0                     // pid
    mov x27, #0                     // attempts

.Lfp_try:
    cmp x27, #16
    b.hs .Lfp_exist
    add x0, sp, #128
    mov x1, #8
    bl SYM(sys_random)
    tbnz x0, #63, .Lfp_ret
    // Format tmp_path = parent + "/.br_put.tmp." + pid + ".x" + rnd16hex
    mov x0, x25
    ldp x1, x2, [sp, #96]
    bl f_copy_n
    // Don't double-slash if parent == "/"
    cmp x24, #1
    b.ne 1f
    ldrb w9, [x23]
    CMP_SEP w9
    b.eq 2f
1:  mov w9, #SEP
    strb w9, [x0], #1
2:  ADDR x1, f_tmp_pre
    mov x2, #f_tmp_pre_len
    bl f_copy_n
    mov x1, x26
    bl f_put_dec
    mov w9, #'.'
    strb w9, [x0], #1
    mov w9, #'x'
    strb w9, [x0], #1
    ldr x1, [sp, #128]
    mov x2, #16
    bl f_put_hex_u64
    strb wzr, [x0]

    mov x0, x25
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    cbz x22, 3f
    mov x2, x22
3:  bl f_open_retry
    cmn x0, #E_EXIST
    b.ne 4f
    add x27, x27, #1
    b .Lfp_try
4:  tbnz x0, #63, .Lfp_ret
    mov x28, x0                     // tmp_fd

    // Enforce explicit mode if requested (defeating any restrictive umask)
    cbz x22, 5f
    mov x0, x25
    mov x1, x22
    bl SYM(sys_chmod)
    tbnz x0, #63, .Lfp_fail_close

5:  // Write all bytes
    mov x0, x28
    mov x1, x20
    mov x2, x21
    bl SYM(write_all)
    tbnz x0, #63, .Lfp_fail_close

    // Fsync file data + metadata before rename
    mov x0, x28
    bl f_fsync_retry
    tbnz x0, #63, .Lfp_fail_close

    // Close temp file
    mov x0, x28
    bl SYM(sys_close)
    tbnz x0, #63, .Lfp_fail_unlink

    // Atomic rename into place
    mov x0, x25
    mov x1, x19
    bl SYM(sys_rename)
    tbnz x0, #63, .Lfp_fail_unlink

    // Fsync parent directory so rename is durable on power loss
    ldr x0, [sp, #136]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lfp_ok           // best effort if dir cannot be opened RDONLY
    mov x28, x0
    bl f_fsync_retry
    mov x27, x0
    mov x0, x28
    bl SYM(sys_close)
    cbz x27, .Lfp_ok
    cmn x27, #E_INVAL               // ignore EINVAL on filesystems that reject dir fsync
    b.eq .Lfp_ok
    cmn x27, #E_ROFS
    b.eq .Lfp_ok
    mov x0, x27
    b .Lfp_ret

.Lfp_ok:
    mov x0, #0
    b .Lfp_ret

.Lfp_fail_close:
    mov x27, x0
    mov x0, x28
    bl SYM(sys_close)
    mov x0, x25
    bl SYM(sys_unlink)
    mov x0, x27
    b .Lfp_ret
.Lfp_fail_unlink:
    mov x27, x0
    mov x0, x25
    bl SYM(sys_unlink)
    mov x0, x27
    b .Lfp_ret
.Lfp_exist:
    mov x0, #-E_EXIST
    b .Lfp_ret
.Lfp_inval:
    mov x0, #-E_INVAL
.Lfp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(file_put_mode)

// ============================================================================
// History backups & pruning: history_keep(SETUP *setup, const STR *old, const DATE *now)
// ============================================================================

// f_is_truthy(const uint8_t *p, uint64_t n): 1 if trimmed is "1", "true", "yes", "on" (case-insensitive)
f_is_truthy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x2, sp, #32
    bl f_trim_ws
    ldp x19, x20, [sp, #32]
    cbz x20, 9f
    cmp x20, #1
    b.ne 1f
    ldrb w9, [x19]
    cmp w9, #'1'
    cset x0, eq
    b 10f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, f_cstr_true
    bl f_str_eq_ci_c
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_str_yes
    bl f_str_eq_ci_c
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_str_on
    bl f_str_eq_ci_c
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

RODATA
f_str_yes:         .asciz "yes"
f_str_on:          .asciz "on"
f_str_no:          .asciz "no"
f_str_off:         .asciz "off"
f_cstr_null:       .asciz "null"
f_cstr_true:       .asciz "true"
f_cstr_false:      .asciz "false"
f_cfg_hist_en:     .asciz "history_enabled:"
f_cfg_sync_hist:   .asciz "sync.history_enabled:"
f_cfg_no_hist:     .asciz "no_history:"
f_cfg_sync_sec:    .asciz "sync:"

TEXT

// f_is_falsy(const uint8_t *p, uint64_t n): 1 if trimmed is "0", "false", "no", "off" (case-insensitive)
f_is_falsy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x2, sp, #32
    bl f_trim_ws
    ldp x19, x20, [sp, #32]
    cbz x20, 9f
    cmp x20, #1
    b.ne 1f
    ldrb w9, [x19]
    cmp w9, #'0'
    cset x0, eq
    b 10f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, f_cstr_false
    bl f_str_eq_ci_c
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_str_no
    bl f_str_eq_ci_c
    cbnz x0, 10f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_str_off
    bl f_str_eq_ci_c
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_history_disabled(const SETUP *setup): 1 if BD_NO_HISTORY or config.yaml disables history, else 0.
f_history_disabled:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: path/map STR, [sp, #80..95]: tmp STR
    mov x19, x0                     // setup
    ADDR x0, f_env_no_history
    bl SYM(env_find)
    cbz x0, 1f
    mov x20, x0
    bl f_c_len
    mov x1, x0
    mov x0, x20
    bl f_is_truthy
    cbnz x0, .Lhd_yes
1:  // Map <SU_DIR>/config.yaml (follows symlinks per S13.6)
    add x0, x19, #SU_DIR
    ADDR x1, f_name_config_yaml
    add x2, sp, #64
    bl f_join_c
    ldr x0, [sp, #64]
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, .Lhd_no
    ldp x20, x21, [sp, #64]         // cur, len
    add x21, x20, x21               // end
    mov x22, #0                     // in_sync_section
.Lhd_line:
    cmp x20, x21
    b.hs .Lhd_no
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    mov x23, x20                    // line start
    add x24, x20, x0                // line end
    add x20, x24, #1
    cmp x20, x21
    csel x20, x20, x21, lo
    // Strip trailing '\r'
    cmp x24, x23
    b.ls .Lhd_line
    ldrb w9, [x24, #-1]
    cmp w9, #'\r'
    b.ne 2f
    sub x24, x24, #1
2:  // Count leading spaces
    mov x9, #0
3:  add x10, x23, x9
    cmp x10, x24
    b.hs .Lhd_line
    ldrb w11, [x10]
    cmp w11, #' '
    b.ne 4f
    add x9, x9, #1
    b 3b
4:  cmp w11, #'#'
    b.eq .Lhd_line
    // If indent == 0, update in_sync_section
    cbnz x9, 5f
    sub x11, x24, x23
    mov x0, x23
    mov x1, x11
    ADDR x2, f_cfg_sync_sec
    bl f_str_eq_c
    mov x22, x0
    cbnz x0, .Lhd_line
    // Check top-level "sync.history_enabled:" or "no_history:"
    sub x11, x24, x23
    cmp x11, #21
    b.lo 41f
    mov x0, x23
    mov x1, #21
    ADDR x2, f_cfg_sync_hist
    bl f_str_eq_c
    cbz x0, 41f
    add x0, x23, #21
    sub x1, x24, x0
    bl f_is_falsy
    cbnz x0, .Lhd_yes
    b .Lhd_line
41: sub x11, x24, x23
    cmp x11, #11
    b.lo .Lhd_line
    mov x0, x23
    mov x1, #11
    ADDR x2, f_cfg_no_hist
    bl f_str_eq_c
    cbz x0, .Lhd_line
    add x0, x23, #11
    sub x1, x24, x0
    bl f_is_truthy
    cbnz x0, .Lhd_yes
    b .Lhd_line
5:  // Indented line: check under sync: for "history_enabled:"
    cbz x22, .Lhd_line
    add x23, x23, x9
    sub x11, x24, x23
    cmp x11, #16
    b.lo .Lhd_line
    mov x0, x23
    mov x1, #16
    ADDR x2, f_cfg_hist_en
    bl f_str_eq_c
    cbz x0, .Lhd_line
    add x0, x23, #16
    sub x1, x24, x0
    bl f_is_falsy
    cbnz x0, .Lhd_yes
    b .Lhd_line

.Lhd_yes:
    mov x0, #1
    b .Lhd_ret
.Lhd_no:
    mov x0, #0
.Lhd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// f_env_u64_default(const char *env_name, uint64_t def_val):
// Parses trimmed decimal env var (write.rt::min_interval_secs / BR_HISTORY_MAX_BYTES), else returns def_val.
f_env_u64_default:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: trimmed STR, [sp, #48..55]: parsed u64
    mov x19, x1                     // def_val
    bl SYM(env_find)
    cbz x0, 9f
    mov x20, x0
    bl f_c_len
    mov x1, x0
    mov x0, x20
    add x2, sp, #32
    bl f_trim_ws
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl f_parse_u64_exact
    tbnz x0, #63, 9f
    ldr x0, [sp, #48]
    b 10f
9:  mov x0, x19
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_digits_at(const uint8_t *p, uint64_t n, uint64_t from): count of ASCII digits starting at `from`
f_digits_at:
    mov x9, #0
1:  add x10, x2, x9
    cmp x10, x1
    b.hs 2f
    ldrb w11, [x0, x10]
    sub w11, w11, #'0'
    cmp w11, #9
    b.hi 2f
    add x9, x9, #1
    b 1b
2:  mov x0, x9
    ret

// f_parse_hist_when(const uint8_t *rest, uint64_t len, DATE *out):
// Parses YYYYMMDD_HHMMSS[_nanos(1..9)][.N] (write.rt::when_of).
// Note: nanos is literal integer value of the 1..9 digits (e.g. "000000000" -> 0, "5" -> 5).
// Returns 0 on success, -1 on mismatch.
f_parse_hist_when:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: 20-byte RFC3339 buffer "YYYY-MM-DDTHH:MM:SSZ"
    mov x19, x0                     // rest
    mov x20, x1                     // len
    mov x21, x2                     // out DATE*
    cmp x20, #15
    b.lo .Lhw_bad
    mov x2, #0
    bl f_digits_at
    cmp x0, #8
    b.ne .Lhw_bad
    ldrb w9, [x19, #8]
    cmp w9, #'_'
    b.ne .Lhw_bad
    mov x0, x19
    mov x1, x20
    mov x2, #9
    bl f_digits_at
    cmp x0, #6
    b.ne .Lhw_bad
    mov x22, #15                    // end
    mov x9, #0                      // nanos
    cmp x22, x20
    b.hs 2f
    ldrb w10, [x19, x22]
    cmp w10, #'_'
    b.ne 2f
    mov x0, x19
    mov x1, x20
    mov x2, #16
    bl f_digits_at
    cbz x0, .Lhw_bad
    cmp x0, #9
    b.hi .Lhw_bad
    // Parse x0 digits at rest+16 into x9
    mov x10, #0
    mov x11, #10
    mov x12, #0
1:  cmp x12, x0
    b.hs 15f
    add x13, x12, #16
    ldrb w14, [x19, x13]
    sub w14, w14, #'0'
    madd x10, x10, x11, x14
    add x12, x12, #1
    b 1b
15: mov x9, x10
    add x22, x0, #16
2:  // Optional '.' + digits
    cmp x22, x20
    b.hs 3f
    ldrb w10, [x19, x22]
    cmp w10, #'.'
    b.ne .Lhw_bad
    // Save nanos (x9) across f_digits_at in [sp, #72]
    str x9, [sp, #72]
    mov x0, x19
    mov x1, x20
    add x2, x22, #1
    bl f_digits_at
    ldr x9, [sp, #72]
    cbz x0, .Lhw_bad
    add x22, x22, #1
    add x22, x22, x0
3:  cmp x22, x20
    b.ne .Lhw_bad
    // Format "YYYY-MM-DDTHH:MM:SSZ" at [sp, #48]
    str x9, [sp, #72]               // save nanos across date_read
    add x10, sp, #48
    ldrb w11, [x19, #0]
    strb w11, [x10, #0]
    ldrb w11, [x19, #1]
    strb w11, [x10, #1]
    ldrb w11, [x19, #2]
    strb w11, [x10, #2]
    ldrb w11, [x19, #3]
    strb w11, [x10, #3]
    mov w11, #'-'
    strb w11, [x10, #4]
    ldrb w11, [x19, #4]
    strb w11, [x10, #5]
    ldrb w11, [x19, #5]
    strb w11, [x10, #6]
    mov w11, #'-'
    strb w11, [x10, #7]
    ldrb w11, [x19, #6]
    strb w11, [x10, #8]
    ldrb w11, [x19, #7]
    strb w11, [x10, #9]
    mov w11, #'T'
    strb w11, [x10, #10]
    ldrb w11, [x19, #9]
    strb w11, [x10, #11]
    ldrb w11, [x19, #10]
    strb w11, [x10, #12]
    mov w11, #':'
    strb w11, [x10, #13]
    ldrb w11, [x19, #11]
    strb w11, [x10, #14]
    ldrb w11, [x19, #12]
    strb w11, [x10, #15]
    mov w11, #':'
    strb w11, [x10, #16]
    ldrb w11, [x19, #13]
    strb w11, [x10, #17]
    ldrb w11, [x19, #14]
    strb w11, [x10, #18]
    mov w11, #'Z'
    strb w11, [x10, #19]
    mov x0, x10
    mov x1, #20
    mov x2, x21
    bl SYM(date_read)
    cbnz x0, .Lhw_bad
    ldr x9, [sp, #72]
    str w9, [x21, #8]               // store exact nanos
    mov x0, #0
    b .Lhw_ret
.Lhw_bad:
    mov x0, #-1
.Lhw_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// f_stem_and_when(const uint8_t *base, uint64_t base_len, const STR *expected_stem, DATE *when_out):
// Tries each '.' from index 1..base_len-1. Returns: -1 no match, 0 match (stem != expected), 1 match (stem == expected).
f_stem_and_when:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // base
    mov x20, x1                     // base_len
    mov x21, x2                     // expected_stem STR*
    mov x22, x3                     // when_out
    mov x23, #1                     // dot
1:  cmp x23, x20
    b.hs 9f
    ldrb w9, [x19, x23]
    cmp w9, #'.'
    b.ne 2f
    add x0, x19, x23
    add x0, x0, #1
    sub x1, x20, x23
    sub x1, x1, #1
    mov x2, x22
    bl f_parse_hist_when
    cbz x0, 3f
2:  add x23, x23, #1
    b 1b
3:  // Matched! Check if base[0..dot) == expected_stem
    ldp x9, x10, [x21]
    cmp x23, x10
    b.ne 4f
    mov x0, x19
    mov x1, x9
    mov x2, x23
    bl SYM(k_equal)
    b 10f
4:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Minimal JSON object helpers for .meta.json sidecar parsing
// f_jws(cur, end): skip JSON whitespace (' ', '\t', '\n', '\r')
f_jws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 11f
    cmp w9, #9
    b.eq 11f
    cmp w9, #10
    b.eq 11f
    cmp w9, #13
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// f_jstr_raw(cur, end, STR *inner_out): parses JSON string starting at '"'.
// Sets inner_out to raw interior (between quotes). Returns ptr past closing '"', or 0 on error.
f_jstr_raw:
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne 9f
    add x0, x0, #1
    mov x10, x0                     // start
1:  cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #'\\'
    b.ne 11f
    add x0, x0, #2
    cmp x0, x1
    b.hi 9f
    b 1b
11: add x0, x0, #1
    b 1b
2:  sub x11, x0, x10
    stp x10, x11, [x2]
    add x0, x0, #1
    ret
9:  mov x0, #0
    ret

// f_jval_skip(cur, end): skips one JSON value (string, object, array, primitive). Returns ptr past value, or 0 on error.
f_jval_skip:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: tmp STR
    bl f_jws
    cmp x0, x1
    b.hs .Ljvs_bad
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne 1f
    add x2, sp, #32
    bl f_jstr_raw
    b .Ljvs_ret
1:  cmp w9, #'{'
    b.eq 2f
    cmp w9, #'['
    b.eq 2f
    // Primitive: scan until delimiter or whitespace
11: cmp x0, x1
    b.hs .Ljvs_ret
    ldrb w9, [x0]
    cmp w9, #','
    b.eq .Ljvs_ret
    cmp w9, #'}'
    b.eq .Ljvs_ret
    cmp w9, #']'
    b.eq .Ljvs_ret
    cmp w9, #' '
    b.eq .Ljvs_ret
    cmp w9, #9
    b.eq .Ljvs_ret
    cmp w9, #10
    b.eq .Ljvs_ret
    cmp w9, #13
    b.eq .Ljvs_ret
    add x0, x0, #1
    b 11b
2:  // Nested object/array: count depth while skipping strings
    mov x19, #0                     // depth
    mov x20, x1                     // end
3:  cmp x0, x20
    b.hs .Ljvs_bad
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne 31f
    mov x1, x20
    add x2, sp, #32
    bl f_jstr_raw
    cbz x0, .Ljvs_bad
    b 3b
31: cmp w9, #'{'
    b.eq 32f
    cmp w9, #'['
    b.ne 33f
32: add x19, x19, #1
    add x0, x0, #1
    b 3b
33: cmp w9, #'}'
    b.eq 34f
    cmp w9, #']'
    b.ne 35f
34: sub x19, x19, #1
    add x0, x0, #1
    cbz x19, .Ljvs_ret
    b 3b
35: add x0, x0, #1
    b 3b
.Ljvs_bad:
    mov x0, #0
.Ljvs_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_jobj_find(const uint8_t *p, uint64_t n, const char *key_cstr, STR *val_out):
// Finds top-level key in JSON object `p[0..n)`. Sets *val_out to raw value slice (trimmed). Returns 1 if found, 0 else.
f_jobj_find:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: key STR, [sp, #64..79]: unesc STR
    add x19, x0, x1                 // end
    mov x20, x2                     // key_cstr
    mov x21, x3                     // val_out
    mov x1, x19
    bl f_jws
    cmp x0, x19
    b.hs .Ljof_no
    ldrb w9, [x0]
    cmp w9, #'{'
    b.ne .Ljof_no
    add x0, x0, #1
.Ljof_loop:
    mov x1, x19
    bl f_jws
    cmp x0, x19
    b.hs .Ljof_no
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq .Ljof_no
    cmp w9, #','
    b.ne 1f
    add x0, x0, #1
    b .Ljof_loop
1:  mov x1, x19
    add x2, sp, #48
    bl f_jstr_raw
    cbz x0, .Ljof_no
    mov x1, x19
    bl f_jws
    cmp x0, x19
    b.hs .Ljof_no
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Ljof_no
    add x0, x0, #1
    mov x1, x19
    bl f_jws
    mov x22, x0                     // val_start
    mov x1, x19
    bl f_jval_skip
    cbz x0, .Ljof_no
    mov x9, x0                      // val_end
    // Save val_end in [sp, #64] while comparing key
    str x9, [sp, #64]
    ldp x0, x1, [sp, #48]
    mov x2, x20
    bl f_str_eq_c
    ldr x9, [sp, #64]
    cbz x0, 2f
    sub x10, x9, x22
    stp x22, x10, [x21]
    mov x0, #1
    b .Ljof_ret
2:  mov x0, x9
    b .Ljof_loop
.Ljof_no:
    stp xzr, xzr, [x21]
    mov x0, #0
.Ljof_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// f_jval_unesc_str(const STR *val, STR *out): if val is a JSON string "...", unescapes into *out. Returns 1 on ok, 0 else.
f_jval_unesc_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: raw inner STR
    mov x19, x1                     // out
    ldp x0, x1, [x0]
    add x1, x0, x1
    add x2, sp, #32
    bl f_jstr_raw
    cbz x0, 9f
    ldp x0, x1, [sp, #32]
    mov x2, x19
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, #1
    b 10f
9:  stp xzr, xzr, [x19]
    mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_sidecar_of(const STR *hist_dir, const STR *name, uint64_t by_name, const STR *want_path, uint64_t want_rel, void *sv_entry)
// Bundle args: x0 = hist_dir STR*, x1 = sv_entry (already has SV_NAME set), x2 = by_name, x3 = want_path STR*, x4 = want_rel.
// Updates SV_FLAGS, SV_SIDECAR_SIZE, SV_SHA in sv_entry (write.rt::sidecar_of).
f_sidecar_of:
    sub sp, sp, #(176 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   meta_path STR
    // [sp, #80..95]:   meta_file STR
    // [sp, #96..111]:  target_val STR
    // [sp, #112..127]: tmp1 STR
    // [sp, #128..143]: kind_str STR
    // [sp, #144..159]: path_str STR
    // [sp, #160..175]: sha_val STR
    // [sp, #176..]:    stat buf
    mov x19, x0                     // hist_dir
    mov x20, x1                     // sv_entry
    mov x21, x2                     // by_name
    mov x22, x3                     // want_path
    mov x23, x4                     // want_rel
    // Build "<hist_dir>/<name>.meta.json\0"
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]              // SV_NAME.n
    add x0, x9, x10
    add x0, x0, #13
    bl SYM(arena_alloc)
    mov x24, x0
    ldp x1, x2, [x19]
    bl f_copy_n
    mov w9, #SEP
    strb w9, [x0], #1
    ldp x1, x2, [x20, #SV_NAME]
    bl f_copy_n
    ADDR x1, f_suf_meta_json
    mov x2, #10
    bl f_copy_n
    strb wzr, [x0]
    sub x9, x0, x24
    stp x24, x9, [sp, #64]

    // lstat sidecar
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #176
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 1f
    // No sidecar -> ours = by_name, protected = 0, no sidecar
    cbz x21, .Lsc_done
    mov w9, #SVF_OURS
    str w9, [x20, #SV_FLAGS]
    b .Lsc_done
1:  tbnz x0, #63, .Lsc_done
    add x9, sp, #176
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lsc_done
    ldr x21, [x9, #STAT_SIZE_OFF]   // sidecar_size
    // Map sidecar
    mov x0, x24
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, .Lsc_done

    // Extract "target" object -> "kind" and "path"
    ldp x0, x1, [sp, #80]
    ADDR x2, f_str_target
    add x3, sp, #96
    bl f_jobj_find
    cbz x0, .Lsc_done
    ldp x0, x1, [sp, #96]
    ADDR x2, f_str_kind
    add x3, sp, #112
    bl f_jobj_find
    cbz x0, .Lsc_done
    add x0, sp, #112
    add x1, sp, #128
    bl f_jval_unesc_str
    cbz x0, .Lsc_done
    // Check kind == "relative" or "absolute"
    ldp x0, x1, [sp, #128]
    ADDR x2, f_str_relative
    bl f_str_eq_c
    cbnz x0, 2f
    ldp x0, x1, [sp, #128]
    ADDR x2, f_str_absolute
    bl f_str_eq_c
    cbz x0, .Lsc_done
    mov x24, #0                     // is_rel_meta = 0
    b 3f
2:  mov x24, #1                     // is_rel_meta = 1
3:  ldp x0, x1, [sp, #96]
    ADDR x2, f_str_path
    add x3, sp, #112
    bl f_jobj_find
    cbz x0, 35f
    add x0, sp, #112
    add x1, sp, #144
    bl f_jval_unesc_str
    b 36f
35: stp xzr, xzr, [sp, #144]
36: // Valid sidecar! Mark SVF_SIDECAR and store sidecar_size
    mov w19, #SVF_SIDECAR           // flags accumulator
    str x21, [x20, #SV_SIDECAR_SIZE]
    // Check ours: is_rel_meta == want_rel && path == want_path
    cmp x24, x23
    b.ne 4f
    ldp x0, x1, [sp, #144]
    ldp x9, x10, [x22]
    cmp x1, x10
    b.ne 4f
    mov x2, x1
    mov x1, x9
    bl SYM(k_equal)
    cbz x0, 4f
    orr w19, w19, #SVF_OURS
4:  // Check "protected": true
    ldp x0, x1, [sp, #80]
    ADDR x2, f_str_protected
    add x3, sp, #112
    bl f_jobj_find
    cbz x0, 5f
    ldp x0, x1, [sp, #112]
    ADDR x2, f_cstr_true
    bl f_str_eq_c
    cbz x0, 5f
    orr w19, w19, #SVF_PROTECTED
5:  str w19, [x20, #SV_FLAGS]
    // Check "raw_sha256"
    ldp x0, x1, [sp, #80]
    ADDR x2, f_str_raw_sha256
    add x3, sp, #160
    bl f_jobj_find
    cbz x0, .Lsc_done
    add x0, sp, #160
    add x1, x20, #SV_SHA
    bl f_jval_unesc_str

.Lsc_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(176 + STAT_STRUCT)
    ret

// f_scan_history(const STR *hist_dir, const STR *stem, const STR *want_path, uint64_t want_rel, STR *arr_out):
// Scans hist_dir for matching .jsonl backups. Sets arr_out->p = SAVED*, arr_out->n = count.
f_scan_history:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]:  want_path STR*
    // [sp, #104]: want_rel
    // [sp, #112]: arr_out STR*
    // [sp, #120]: cap (in entries)
    // [sp, #128..143]: DATE when
    // [sp, #144..]: stat buf
    mov x19, x0                     // hist_dir
    mov x20, x1                     // stem
    str x2, [sp, #96]
    str x3, [sp, #104]
    str x4, [sp, #112]
    stp xzr, xzr, [x4]
    ldr x0, [x19]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsh_ret
    mov x21, x0                     // dir_fd
    mov x0, #DIR_BUF
    bl SYM(arena_alloc)
    mov x22, x0                     // dirent buf
    mov x0, #(128 * SV_STRUCT_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
    mov x24, #0                     // count
    mov x9, #128
    str x9, [sp, #120]              // cap

.Lsh_read:
    mov x0, x21
    mov x1, x22
    mov x2, #DIR_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, .Lsh_close
    cbz x0, .Lsh_close
    mov x25, x22                    // cur
    add x26, x22, x0                // end
.Lsh_ent:
    cmp x25, x26
    b.hs .Lsh_read
    ldrh w9, [x25, #DE_LENGTH]
    cbz w9, .Lsh_read
    add x27, x25, x9                // next
    add x28, x25, #DE_NAME          // name ptr
    mov x0, x28
    bl f_c_len
    cmp x0, #7                      // at least "x.jsonl"
    b.lo .Lsh_next
    // Save name_len in x25 (we have next in x27!)
    mov x25, x0
    // Must be valid UTF-8
    mov x0, x28
    mov x1, x25
    bl SYM(k_utf8)
    cbz x0, .Lsh_next
    // Must end with ".jsonl"
    sub x9, x25, #6
    add x0, x28, x9
    mov x1, #6
    ADDR x2, f_suf_jsonl
    bl f_str_eq_c
    cbz x0, .Lsh_next
    // Parse stem + timestamp
    mov x0, x28
    sub x1, x25, #6
    mov x2, x20                     // expected_stem
    add x3, sp, #128                // when_out
    bl f_stem_and_when
    tbnz x0, #63, .Lsh_next
    // Save by_name (0 or 1) in [sp, #140] (DATE.zero padding slot is at 140..143!)
    str w0, [sp, #140]
    // lstat "<hist_dir>/<name>" (use sys_statat(dir_fd, name, &st) - no path alloc needed!)
    mov x0, x21
    mov x1, x28
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, .Lsh_next
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lsh_next

    // Grow arr if count == cap
    ldr x9, [sp, #120]
    cmp x24, x9
    b.lo 1f
    lsl x9, x9, #1
    str x9, [sp, #120]
    lsl x0, x9, #6                  // * 64 (SV_STRUCT_SIZE)
    bl SYM(arena_alloc)
    mov x1, x23
    lsl x2, x24, #6
    mov x23, x0
    bl f_copy_n
1:  // Copy name into arena
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // saved_name
    mov x1, x28
    mov x2, x25
    bl f_copy_n
    strb wzr, [x0]
    sub x9, x0, x25                 // start of saved_name
    // Fill arr[count]
    lsl x10, x24, #6
    add x28, x23, x10               // entry ptr
    stp x9, x25, [x28, #SV_NAME]
    ldr x11, [sp, #128]             // when.sec
    ldr w12, [sp, #136]             // when.ns
    str x11, [x28, #SV_SEC]
    str w12, [x28, #SV_NS]
    str wzr, [x28, #SV_FLAGS]
    add x13, sp, #144
    ldr x14, [x13, #STAT_SIZE_OFF]
    str x14, [x28, #SV_SIZE]
    str xzr, [x28, #SV_SIDECAR_SIZE]
    stp xzr, xzr, [x28, #SV_SHA]
    // Inspect sidecar
    mov x0, x19
    mov x1, x28
    ldr w2, [sp, #140]
    ldr x3, [sp, #96]
    ldr x4, [sp, #104]
    bl f_sidecar_of
    add x24, x24, #1

.Lsh_next:
    mov x25, x27
    b .Lsh_ent

.Lsh_close:
    mov x0, x21
    bl SYM(sys_close)
    ldr x9, [sp, #112]
    stp x23, x24, [x9]
.Lsh_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// f_format_hist_stamp(const DATE *now, uint8_t out[25]):
// Formats YYYYMMDD_HHMMSS_NNNNNNNNN (25 bytes, write.rt::written(..., false)).
f_format_hist_stamp:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // out
    ldr x9, [x0]                    // sec since 1970
    ldr w20, [x0, #8]               // ns
    ADDR x10, f_sec_to_1970
    ldr x10, [x10]
    add x9, x9, x10                 // seconds since 1 March -400
    ADDR x10, f_const_86400
    ldr x10, [x10]
    udiv x11, x9, x10               // days
    msub x21, x11, x10, x9          // tod (0..86399)
    // Civil date from days since 1 March -400 (Hinnant, same as text.S::out_date)
    ADDR x10, f_const_146097
    ldr x10, [x10]
    udiv x12, x11, x10              // era
    msub x13, x12, x10, x11         // doe (0..146096)
    mov x14, #1460
    udiv x15, x13, x14              // doe / 1460
    mov x14, #36524
    udiv x16, x13, x14              // doe / 36524
    sub x14, x10, #1                // 146096
    cmp x13, x14
    cset x17, eq                    // doe / 146096
    sub x14, x13, x15
    add x14, x14, x16
    sub x14, x14, x17
    mov x15, #365
    udiv x16, x14, x15              // yoe (0..399)
    // doy = doe - (365*yoe + yoe/4 - yoe/100)
    mul x17, x16, x15
    add x17, x17, x16, lsr #2
    mov x15, #100
    udiv x14, x16, x15
    sub x17, x17, x14
    sub x13, x13, x17               // doy (0..365)
    // mp = (5*doy + 2) / 153
    mov x14, #5
    mul x15, x13, x14
    add x15, x15, #2
    mov x14, #153
    udiv x17, x15, x14              // mp (0..11)
    // day = doy - (153*mp + 2)/5 + 1
    mul x15, x17, x14
    add x15, x15, #2
    mov x14, #5
    udiv x15, x15, x14
    sub x24, x13, x15
    add x24, x24, #1                // day (1..31)
    // month = mp < 10 ? mp + 3 : mp - 9
    cmp x17, #10
    add x14, x17, #3
    sub x15, x17, #9
    csel x23, x14, x15, lo          // month (1..12)
    // year = yoe + era * 400 + (month <= 2 ? 1 : 0) - 400
    mov x14, #400
    madd x22, x12, x14, x16
    cmp x23, #2
    cinc x22, x22, ls
    sub x22, x22, #400              // year

    mov x0, x19
    mov x1, x22
    mov x2, #4
    bl f_put_dec_w
    mov x1, x23
    mov x2, #2
    bl f_put_dec_w
    mov x1, x24
    mov x2, #2
    bl f_put_dec_w
    mov w9, #'_'
    strb w9, [x0], #1
    mov x10, #3600
    udiv x1, x21, x10               // hour
    msub x21, x1, x10, x21
    mov x2, #2
    bl f_put_dec_w
    mov x10, #60
    udiv x1, x21, x10               // min
    msub x21, x1, x10, x21          // sec
    mov x2, #2
    bl f_put_dec_w
    mov x1, x21
    mov x2, #2
    bl f_put_dec_w
    mov w9, #'_'
    strb w9, [x0], #1
    mov w1, w20                     // ns
    mov x2, #9
    bl f_put_dec_w

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// void stamp_text(const DATE *when, uint8_t out[25]): YYYYMMDD_HHMMSS_NNNNNNNNN, as `br` names its copies
FN(stamp_text)
    b f_format_hist_stamp
END(stamp_text)

// f_unlink_pair(const STR *hist_dir, const STR *name): unlinks <hist>/<name> and <hist>/<name>.meta.json
f_unlink_pair:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // hist_dir
    mov x20, x1                     // name
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]
    add x0, x9, x10
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x21, x0
    ldp x1, x2, [x19]
    bl f_copy_n
    mov w9, #SEP
    strb w9, [x0], #1
    ldp x1, x2, [x20]
    bl f_copy_n
    strb wzr, [x0]
    mov x19, x0                     // end of <name>
    mov x0, x21
    bl SYM(sys_unlink)
    mov x0, x19
    ADDR x1, f_suf_meta_json
    mov x2, #10
    bl f_copy_n
    strb wzr, [x0]
    mov x0, x21
    bl SYM(sys_unlink)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_buf_append_quoted(uint8_t *dst, const uint8_t *p, uint64_t n):
// Appends serde_json-quoted string into `dst` (caller ensures >= 6*n + 2 bytes), returns new dst.
f_buf_append_quoted:
    ADDR x9, f_hex_digits
    mov w10, #'"'
    strb w10, [x0], #1
1:  cbz x2, 9f
    ldrb w11, [x1], #1
    sub x2, x2, #1
    cmp w11, #'"'
    b.eq 2f
    cmp w11, #'\\'
    b.eq 2f
    cmp w11, #0x20
    b.hs 8f
    mov w10, #'\\'
    strb w10, [x0], #1
    cmp w11, #8
    b.ne 3f
    mov w11, #'b'
    b 8f
3:  cmp w11, #9
    b.ne 4f
    mov w11, #'t'
    b 8f
4:  cmp w11, #10
    b.ne 5f
    mov w11, #'n'
    b 8f
5:  cmp w11, #12
    b.ne 6f
    mov w11, #'f'
    b 8f
6:  cmp w11, #13
    b.ne 7f
    mov w11, #'r'
    b 8f
7:  mov w10, #'u'
    strb w10, [x0], #1
    mov w10, #'0'
    strb w10, [x0], #1
    strb w10, [x0], #1
    lsr w12, w11, #4
    add w12, w12, #'0'
    strb w12, [x0], #1
    and w12, w11, #15
    ldrb w11, [x9, x12]
    b 8f
2:  mov w10, #'\\'
    strb w10, [x0], #1
8:  strb w11, [x0], #1
    b 1b
9:  mov w10, #'"'
    strb w10, [x0], #1
    ret

// int64_t history_ready(SETUP *setup): can a copy go into .br_history? 0 if yes, if the folder isn't there yet, or if the
// settings want no copies. 1: a symbolic link stands there. 2: something else that is no folder. 3: a folder that can't be written, or
// can't be looked at. Touches nothing.
FN(history_ready)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR path
    mov x19, x0
    bl f_history_disabled
    cbnz x0, 8f
    add x0, x19, #SU_DIR
    ADDR x1, f_name_history
    add x2, sp, #32
    bl f_join_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    tbnz x0, #63, 3f
    add x9, sp, #48
    LOAD_MODE w19, x9
    and w10, w19, #S_IFMT
    mov x0, #1
    mov w11, #0120000               // a link
    cmp w10, w11
    b.eq 9f
    mov x0, #2
    cmp w10, #S_IFDIR
    b.ne 9f
    tbnz w19, #7, 8f                // its owner may write
    bl SYM(sys_geteuid)
    cbz x0, 9f
3:  mov x0, #3
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(history_ready)

// int64_t history_keep(SETUP *setup, const STR *old, const DATE *now)
// Copies `old` into .beads/.br_history/<stem>.YYYYMMDD_HHMMSS_NNNNNNNNN.jsonl with .meta.json sidecar,
// honoring dedup, min-interval throttle, 30-day max age, max 100 copies, and BR_HISTORY_MAX_BYTES budget.
// Returns 0 on success (including disabled/skipped), or -errno on failure.
FN(history_keep)
    mov x3, #0
    b f_history_make
END(history_keep)

// int64_t history_salvage(SETUP *setup, const STR *old, const DATE *now, STR *name): a copy of issues.jsonl before bad lines are thrown out
// of it, <stem>.pre-salvage.<time>.jsonl. Whatever the settings of the history say: it is made, it is protected, and no other one goes for it.
// `name` is the copy's name. 0 or -errno.
FN(history_salvage)
    b f_history_make
END(history_salvage)

// f_history_make(setup, old, now, name): both. name is 0 for history_keep
.p2align 2
f_history_make:
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    //   [sp, #96..111]:  hist_dir STR
    //   [sp, #112..127]: target_str STR
    //   [sp, #128..143]: stem STR
    //   [sp, #144..159]: copies STR (p = SAVED*, n = count)
    //   [sp, #160..175]: parent/base temp STR
    //   [sp, #176..191]: base STR
    //   [sp, #192..223]: digest32
    //   [sp, #224..287]: hex64
    //   [sp, #288..319]: stamp[25] + pad
    //   [sp, #320]:      is_rel u64
    //   [sp, #328]:      copy_path ptr
    //   [sp, #336]:      meta_path ptr
    //   [sp, #344..359]: mapped legacy file STR
    //   [sp, #360]:      name STR*, or 0
    //   [sp, #368..]:    stat buf
    mov x19, x0                     // setup
    mov x20, x1                     // old STR*
    mov x21, x2                     // now DATE*
    str x3, [sp, #360]
    cbz x19, .Lhk_inval
    cbz x20, .Lhk_inval
    cbz x21, .Lhk_inval

    // 1. Check disabled via BD_NO_HISTORY or config.yaml
    cbnz x3, 1f
    mov x0, x19
    bl f_history_disabled
    cbnz x0, .Lhk_ok
1:
    // 2. Build hist_dir = "<SU_DIR>/.br_history" and validate / create
    add x0, x19, #SU_DIR
    ADDR x1, f_name_history
    add x2, sp, #96
    bl f_join_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #96]
    add x2, sp, #368
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Lhk_mkdir
    tbnz x0, #63, .Lhk_ret
    add x9, sp, #368
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.ne .Lhk_notdir
    // Check writable (owner write bit unless root)
    tbnz w10, #7, .Lhk_target       // S_IWUSR == 0200 (bit 7)
    bl SYM(sys_geteuid)
    cbz x0, .Lhk_target
    mov x0, #-E_ACCES
    b .Lhk_ret

.Lhk_mkdir:
    ldr x0, [sp, #96]
    mov x1, #0777
    bl SYM(sys_mkdir)
    cbz x0, 1f
    cmn x0, #E_EXIST
    b.ne .Lhk_ret
1:  mov x0, #AT_FDCWD
    ldr x1, [sp, #96]
    add x2, sp, #368
    bl SYM(sys_statat)
    tbnz x0, #63, .Lhk_ret
    add x9, sp, #368
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.ne .Lhk_notdir

.Lhk_target:
    // 3. Determine (is_rel, target_str, stem) from SU_JSONL vs SU_DIR
    ldp x0, x1, [x19, #SU_JSONL]
    add x2, sp, #160                // jparent
    add x3, sp, #176                // jbase
    bl f_split_path
    // Compute stem from jbase (strip last '.' if dot > 0)
    ldp x22, x23, [sp, #176]        // base.p, base.n
    cbz x23, 2f
    mov x9, x23
11: sub x9, x9, #1
    cbz x9, 12f
    ldrb w10, [x22, x9]
    cmp w10, #'.'
    b.ne 11b
    mov x23, x9                     // stem_len = dot
12: stp x22, x23, [sp, #128]
    b 3f
2:  ADDR x9, f_name_issues
    mov x10, #6
    stp x9, x10, [sp, #128]
3:  // Check if SU_JSONL starts with SU_DIR + "/"
    ldp x22, x23, [x19, #SU_JSONL]
    ldp x24, x25, [x19, #SU_DIR]
    add x9, x25, #1
    cmp x23, x9
    b.ls 4f
    mov x0, x22
    mov x1, x24
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, 4f
    ldrb w9, [x22, x25]
    CMP_SEP w9
    b.ne 4f
    // Relative to .beads!
    add x9, x22, x25
    add x9, x9, #1
    sub x10, x23, x25
    sub x10, x10, #1
.Lhk_rel_dot:                       // Path::strip_prefix leaves no "./" and no "/" in front of what it returns
    cmp x10, #2
    b.ls .Lhk_rel_named
    ldrb w11, [x9]
    CMP_SEP w11
    b.eq .Lhk_rel_skip
    cmp w11, #'.'
    b.ne .Lhk_rel_named
    ldrb w11, [x9, #1]
    CMP_SEP w11
    b.ne .Lhk_rel_named
.Lhk_rel_skip:
    add x9, x9, #1
    sub x10, x10, #1
    b .Lhk_rel_dot
.Lhk_rel_named:
    stp x9, x10, [sp, #112]
    mov x9, #1
    str x9, [sp, #320]
    b 5f
4:  // Absolute / external path: canonicalize parent dir + "/" + jbase to match br's
    // normalize_db_override_path / absolute_or_current_dir_join in BackupMetadata.
    stp x22, x23, [sp, #112]
    str xzr, [sp, #320]
    ldp x24, x25, [sp, #160]        // jparent.p, jparent.n (not NUL-terminated if > 1)
    cbz x25, 5f
    add x0, x25, #1
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x24
    mov x2, x25
    bl f_copy_n
    strb wzr, [x26, x25]
    mov x0, x26
    add x1, sp, #160                // canon_parent STR
    bl SYM(file_canon_dir)
    tbnz x0, #63, 5f
    ldr x1, [sp, #176]              // jbase (NUL-terminated suffix of SU_JSONL)
    cbz x1, 5f
    add x0, sp, #160
    add x2, sp, #112
    bl f_join_c
    ldr x0, [x19, #SU_DIR]          // spelled in another way it may still lie below the tracker's folder
    add x1, sp, #160
    bl SYM(file_canon_dir)
    tbnz x0, #63, 5f
    ldp x22, x23, [sp, #112]
    ldp x24, x25, [sp, #160]
    add x9, x25, #1
    cmp x23, x9
    b.ls 5f
    mov x0, x22
    mov x1, x24
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, 5f
    ldrb w9, [x22, x25]
    CMP_SEP w9
    b.ne 5f
    add x9, x22, x25
    add x9, x9, #1
    sub x10, x23, x25
    sub x10, x10, #1
    stp x9, x10, [sp, #112]
    mov x9, #1
    str x9, [sp, #320]

5:  // 4. SHA-256 of old
    ldp x0, x1, [x20]
    add x2, sp, #192
    bl SYM(sha256)
    add x0, sp, #192
    add x1, sp, #224
    bl SYM(hex32)
    ldr x9, [sp, #360]
    cbz x9, 57f
    ldr x24, [sp, #136]             // stem.n
    mov x9, #f_presalvage_len
    add x24, x24, x9
    mov x0, x24
    bl SYM(arena_alloc)
    mov x25, x0
    ldp x1, x2, [sp, #128]
    bl f_copy_n
    ADDR x1, f_presalvage
    mov x2, #f_presalvage_len
    bl f_copy_n
    stp x25, x24, [sp, #128]
    b .Lhk_create
57:
    // 5. Scan existing copies and check is_needed
    add x0, sp, #96                 // hist_dir
    add x1, sp, #128                // stem
    add x2, sp, #112                // target_str
    ldr x3, [sp, #320]              // is_rel
    add x4, sp, #144                // copies STR
    bl f_scan_history

    // Find latest entry with SVF_OURS && !SVF_PROTECTED
    ldp x22, x23, [sp, #144]        // arr, count
    mov x24, #0                     // best entry ptr (0 = none)
    mov x25, #0                     // i
.Lhk_find_latest:
    cmp x25, x23
    b.hs .Lhk_check_latest
    lsl x9, x25, #6
    add x26, x22, x9
    ldr w10, [x26, #SV_FLAGS]
    and w11, w10, #(SVF_OURS | SVF_PROTECTED)
    cmp w11, #SVF_OURS
    b.ne 55f
    cbz x24, 54f
    // Replace best iff copy.when > best.when
    ldr x12, [x26, #SV_SEC]
    ldr x13, [x24, #SV_SEC]
    cmp x12, x13
    b.gt 54f
    b.lt 55f
    ldr w12, [x26, #SV_NS]
    ldr w13, [x24, #SV_NS]
    cmp w12, w13
    b.ls 55f
54: mov x24, x26
55: add x25, x25, #1
    b .Lhk_find_latest

.Lhk_check_latest:
    cbz x24, .Lhk_create
    // Compare content: sidecar sha if present, else map legacy file
    ldp x25, x26, [x24, #SV_SHA]
    cbz x26, 6f
    cmp x26, #64
    b.ne 7f
    mov x0, x25
    add x1, sp, #224
    mov x2, #64
    bl SYM(k_equal)
    cbnz x0, .Lhk_ok                // identical content -> skip without pruning
    b 7f
6:  // Legacy copy without sha: map <hist>/<latest.name>
    add x0, sp, #96
    ldr x1, [x24, #SV_NAME]
    add x2, sp, #344
    bl f_join_c
    ldr x0, [sp, #344]
    add x1, sp, #344
    bl SYM(file_map)
    cbnz x0, 7f
    ldp x0, x1, [sp, #344]
    ldp x9, x10, [x20]
    cmp x1, x10
    b.ne 7f
    mov x2, x1
    mov x1, x9
    bl SYM(k_equal)
    cbnz x0, .Lhk_ok

7:  // Check min-interval throttle: age = trunc_toward_zero((now - latest) / 10^9)
    ADDR x0, f_env_hist_min
    mov x1, #HIST_LEAST_SECS
    bl f_env_u64_default
    mov x25, x0                     // least
    ldr x9, [x21, #0]               // now.sec
    ldr x10, [x24, #SV_SEC]         // latest.sec
    sub x11, x9, x10                // d_sec
    ldr w12, [x21, #8]              // now.ns (zero-extended into x12)
    ldr w13, [x24, #SV_NS]          // latest.ns (zero-extended into x13)
    sub x14, x12, x13               // d_ns (-999999999 .. +999999999)
    // Exact trunc_toward_zero((d_sec * 10^9 + d_ns) / 10^9):
    cmp x11, #0
    b.eq 73f
    b.lt 72f
    // d_sec > 0: if d_ns < 0, d_sec -= 1
    cmp x14, #0
    b.ge 74f
    sub x11, x11, #1
    b 74f
72: // d_sec < 0: if d_ns > 0, d_sec += 1
    cmp x14, #0
    b.le 74f
    add x11, x11, #1
    b 74f
73: mov x11, #0
74: // Throttle iff 0 <= age && (u64)age < least
    tbnz x11, #63, .Lhk_create
    cmp x11, x25
    b.lo .Lhk_ok

    // 6. Create new copy + .meta.json
.Lhk_create:
    mov x0, x21
    add x1, sp, #288
    bl f_format_hist_stamp
    // Allocate buffers for copy_path and meta_path
    ldr x9, [sp, #104]              // hist_dir.n
    ldr x10, [sp, #136]             // stem.n
    add x22, x9, x10
    add x22, x22, #64               // room for "/<stem>.<25>.1023.jsonl.meta.json\0"
    lsl x0, x22, #1
    bl SYM(arena_alloc)
    str x0, [sp, #328]              // copy_path
    add x9, x0, x22
    str x9, [sp, #336]              // meta_path

    mov x23, #0                     // tried = 0..1023
.Lhk_new_try:
    cmp x23, #1024
    b.hs .Lhk_exist
    // Format copy_path = "<hist_dir>/<stem>.<stamp>[.<tried>].jsonl"
    ldr x0, [sp, #328]
    ldp x1, x2, [sp, #96]
    bl f_copy_n
    mov w9, #SEP
    strb w9, [x0], #1
    ldp x1, x2, [sp, #128]
    bl f_copy_n
    mov w9, #'.'
    strb w9, [x0], #1
    add x1, sp, #288
    mov x2, #25
    bl f_copy_n
    cbz x23, 81f
    mov w9, #'.'
    strb w9, [x0], #1
    mov x1, x23
    bl f_put_dec
81: ADDR x1, f_suf_jsonl
    mov x2, #6
    bl f_copy_n
    strb wzr, [x0]
    ldr x9, [sp, #328]
    sub x24, x0, x9                 // copy_path_len
    // Format meta_path = copy_path + ".meta.json"
    ldr x0, [sp, #336]
    mov x1, x9
    mov x2, x24
    bl f_copy_n
    ADDR x1, f_suf_meta_json
    mov x2, #10
    bl f_copy_n
    strb wzr, [x0]
    // Skip if meta_path already exists (write.rt::new_copy)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #336]
    add x2, sp, #368
    bl SYM(sys_statat)
    cbz x0, 82f
    // Create copy_path exclusively (mode 0666 -> umask 0644)
    ldr x0, [sp, #328]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl f_open_retry
    cmn x0, #E_EXIST
    b.eq 82f
    tbnz x0, #63, .Lhk_ret
    mov x25, x0                     // copy_fd
    b .Lhk_write_copy
82: add x23, x23, #1
    b .Lhk_new_try

.Lhk_write_copy:
    mov x0, x25
    ldp x1, x2, [x20]
    bl SYM(write_all)
    tbnz x0, #63, .Lhk_fail_copy_fd
    mov x0, x25
    bl f_fsync_retry
    tbnz x0, #63, .Lhk_fail_copy_fd
    mov x0, x25
    bl SYM(sys_close)
    tbnz x0, #63, .Lhk_fail_copy

    // Build sidecar JSON in arena:
    // {"target":{"kind":"relative"|"absolute","path":"<quoted>"},"protected":false,"raw_sha256":"<64hex>"}
    ldr x9, [sp, #120]              // target_str.n
    lsl x10, x9, #2
    add x10, x10, x9, lsl #1        // 6 * target_str.n
    add x0, x10, #192
    bl SYM(arena_alloc)
    mov x26, x0                     // sidecar_buf
    ADDR x1, f_sc_1
    mov x2, #f_sc_1_len
    bl f_copy_n
    ldr x9, [sp, #320]
    cbz x9, 83f
    ADDR x1, f_str_relative
    mov x2, #8
    b 84f
83: ADDR x1, f_str_absolute
    mov x2, #8
84: bl f_copy_n
    ADDR x1, f_sc_2
    mov x2, #f_sc_2_len
    bl f_copy_n
    ldp x1, x2, [sp, #112]          // target_str
    bl f_buf_append_quoted
    ADDR x1, f_sc_3
    mov x2, #f_sc_3_len
    ldr x9, [sp, #360]
    cbz x9, 85f
    ADDR x1, f_sc_3p
    mov x2, #f_sc_3p_len
85: bl f_copy_n
    add x1, sp, #224                // hex64
    mov x2, #64
    bl f_copy_n
    ADDR x1, f_sc_4
    mov x2, #f_sc_4_len
    bl f_copy_n
    sub x27, x0, x26                // sidecar_len

    ldr x0, [sp, #336]
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl f_open_retry
    tbnz x0, #63, .Lhk_fail_copy
    mov x25, x0                     // meta_fd
    mov x1, x26
    mov x2, x27
    bl SYM(write_all)
    tbnz x0, #63, .Lhk_fail_meta_fd
    mov x0, x25
    bl f_fsync_retry
    tbnz x0, #63, .Lhk_fail_meta_fd
    mov x0, x25
    bl SYM(sys_close)
    tbnz x0, #63, .Lhk_fail_meta

    ldr x9, [sp, #360]
    cbz x9, 86f
    ldr x10, [sp, #328]
    ldr x11, [sp, #104]             // hist_dir.n
    add x11, x11, #1
    add x10, x10, x11
    sub x11, x24, x11
    stp x10, x11, [x9]
    b .Lhk_ok
86:
    // 7. Prune (rotate_for): pass 1 (age > 30d or newer >= 100)
    add x0, sp, #96
    add x1, sp, #128
    add x2, sp, #112
    ldr x3, [sp, #320]
    add x4, sp, #144
    bl f_scan_history
    ldp x22, x23, [sp, #144]        // arr, count
    ADDR x9, f_const_age_sec
    ldr x9, [x9]
    ldr x24, [x21, #0]
    sub x24, x24, x9                // cutoff_sec
    ldr w25, [x21, #8]              // cutoff_ns
    mov x26, #0                     // i
.Lhk_p1_i:
    cmp x26, x23
    b.hs .Lhk_p2
    lsl x9, x26, #6
    add x27, x22, x9                // copy
    ldr w10, [x27, #SV_FLAGS]
    and w11, w10, #(SVF_OURS | SVF_PROTECTED)
    cmp w11, #SVF_OURS
    b.ne .Lhk_p1_next
    // Count how many other (ours && !protected) are strictly newer
    mov x28, #0                     // newer count
    mov x9, #0                      // j
    ldr x12, [x27, #SV_SEC]
    ldr w13, [x27, #SV_NS]
.Lhk_p1_j:
    cmp x9, x23
    b.hs .Lhk_p1_chk
    lsl x10, x9, #6
    add x11, x22, x10               // other
    ldr w14, [x11, #SV_FLAGS]
    and w14, w14, #(SVF_OURS | SVF_PROTECTED)
    cmp w14, #SVF_OURS
    b.ne 91f
    ldr x15, [x11, #SV_SEC]
    cmp x12, x15
    b.lt 90f
    b.gt 91f
    ldr w15, [x11, #SV_NS]
    cmp w13, w15
    b.hs 91f
90: add x28, x28, #1
91: add x9, x9, #1
    b .Lhk_p1_j
.Lhk_p1_chk:
    cmp x28, #HIST_MOST_COPIES
    b.hs .Lhk_p1_rm
    cmp x12, x24
    b.lt .Lhk_p1_rm
    b.gt .Lhk_p1_next
    cmp w13, w25
    b.hs .Lhk_p1_next
.Lhk_p1_rm:
    add x0, sp, #96
    add x1, x27, #SV_NAME
    bl f_unlink_pair
.Lhk_p1_next:
    add x26, x26, #1
    b .Lhk_p1_i

    // Pass 2: byte budget (BR_HISTORY_MAX_BYTES) across all non-protected sidecar copies, keeping at least 1
.Lhk_p2:
    ADDR x0, f_env_hist_max
    ADDR x9, f_const_budget
    ldr x1, [x9]
    bl f_env_u64_default
    mov x24, x0                     // budget
    add x0, sp, #96
    add x1, sp, #128
    add x2, sp, #112
    ldr x3, [sp, #320]
    add x4, sp, #144
    bl f_scan_history
    ldp x22, x23, [sp, #144]        // arr, count
    cbz x23, .Lhk_ok
    // Build kept[] pointer array in arena and compute saturating total
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // kept (SAVED**)
    mov x26, #0                     // kept_len
    mov x27, #0                     // total bytes
    mov x9, #0
.Lhk_p2_collect:
    cmp x9, x23
    b.hs .Lhk_p2_trim
    lsl x10, x9, #6
    add x11, x22, x10
    ldr w12, [x11, #SV_FLAGS]
    and w13, w12, #(SVF_PROTECTED | SVF_SIDECAR)
    cmp w13, #SVF_SIDECAR
    b.ne 92f
    str x11, [x25, x26, lsl #3]
    add x26, x26, #1
    ldr x14, [x11, #SV_SIZE]
    ldr x15, [x11, #SV_SIDECAR_SIZE]
    adds x14, x14, x15
    csinv x14, x14, xzr, cc         // saturating add
    adds x27, x27, x14
    csinv x27, x27, xzr, cc
92: add x9, x9, #1
    b .Lhk_p2_collect

.Lhk_p2_trim:
    cmp x27, x24
    b.ls .Lhk_ok
    cmp x26, #1
    b.ls .Lhk_ok
    // Find oldest in kept[0..kept_len) (min when, tie-break min name via k_compare)
    mov x28, #0                     // best_idx
    mov x22, #1                     // i
.Lhk_p2_find:
    cmp x22, x26
    b.hs .Lhk_p2_drop
    ldr x19, [x25, x22, lsl #3]     // it
    ldr x20, [x25, x28, lsl #3]     // best
    ldr x9, [x19, #SV_SEC]
    ldr x10, [x20, #SV_SEC]
    cmp x9, x10
    b.lt 94f
    b.gt 95f
    ldr w9, [x19, #SV_NS]
    ldr w10, [x20, #SV_NS]
    cmp w9, w10
    b.lo 94f
    b.hi 95f
    add x0, x19, #SV_NAME
    add x1, x20, #SV_NAME
    bl SYM(k_compare)
    cmp x0, #0
    b.ge 95f
94: mov x28, x22
95: add x22, x22, #1
    b .Lhk_p2_find

.Lhk_p2_drop:
    ldr x19, [x25, x28, lsl #3]     // gone
    sub x26, x26, #1
    ldr x9, [x25, x26, lsl #3]
    str x9, [x25, x28, lsl #3]      // swap_remove
    ldr x10, [x19, #SV_SIZE]
    ldr x11, [x19, #SV_SIDECAR_SIZE]
    adds x10, x10, x11
    csinv x10, x10, xzr, cc
    subs x27, x27, x10
    csel x27, xzr, x27, lo          // saturating sub
    add x0, sp, #96
    add x1, x19, #SV_NAME
    bl f_unlink_pair
    b .Lhk_p2_trim

.Lhk_ok:
    mov x0, #0
    b .Lhk_ret

.Lhk_fail_meta_fd:
    mov x24, x0
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x24
.Lhk_fail_meta:
    mov x24, x0
    ldr x0, [sp, #336]
    bl SYM(sys_unlink)
    mov x0, x24
    b .Lhk_fail_copy
.Lhk_fail_copy_fd:
    mov x24, x0
    mov x0, x25
    bl SYM(sys_close)
    mov x0, x24
.Lhk_fail_copy:
    mov x24, x0
    ldr x0, [sp, #328]
    bl SYM(sys_unlink)
    mov x0, x24
    b .Lhk_ret
.Lhk_notdir:
    mov x0, #-E_NOTDIR
    b .Lhk_ret
.Lhk_exist:
    mov x0, #-E_EXIST
    b .Lhk_ret
.Lhk_inval:
    mov x0, #-E_INVAL
.Lhk_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret
END(history_keep)

// ============================================================================
// last_touched(SETUP *setup, const uint8_t *id, uint64_t n)
// ============================================================================

// f_is_yaml_typed(const uint8_t *p, uint64_t n): 1 if plain YAML value would be null/bool/number (write.rt::is_typed)
f_is_yaml_typed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x1, 9f
    mov x19, x0
    mov x20, x1
    ldrb w9, [x19]
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 8f
    cmp w9, #'+'
    b.eq 8f
    cmp w9, #'-'
    b.eq 8f
    cmp w9, #'.'
    b.eq 8f
    cmp w9, #'~'
    b.eq 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_cstr_null
    bl f_str_eq_ci_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_cstr_true
    bl f_str_eq_ci_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, f_cstr_false
    bl f_str_eq_ci_c
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// f_resolve_process_actor(SETUP *setup, STR *out): write.S's actor (S12.4), or {0, 0} if it has a line feed or a carriage return: then
// last-touched has no line for it.
FN(touched_actor)
f_resolve_process_actor:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x20, [sp, #16]
    // [sp, #32..47]: tmp STR
    mov x20, x1                     // out
    stp xzr, xzr, [x20]
    mov x1, #0
    add x2, sp, #32
    bl SYM(write_actor)
    cbnz x0, 5f
    ldp x9, x10, [sp, #32]
    mov x11, #0
3:  cmp x11, x10
    b.hs 4f
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 5f
    cmp w12, #13
    b.eq 5f
    add x11, x11, #1
    b 3b
4:  stp x9, x10, [x20]
5:  ldr x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// void cache_folder(const STR *beads_dir, STR *out): the folder of the database and of last-touched: BEADS_CACHE_DIR if that names something, else the
// tracker's (br's util::resolve_cache_dir). As it is written there. Ends with a NUL if beads_dir does
//   x19 beads_dir  x20 out  x21 the variable's text
FN(cache_folder)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x1
    ldp x9, x10, [x0]
    stp x9, x10, [x20]
    ADDR x0, f_env_cache
    bl SYM(env_find)
    cbz x0, 9f
    mov x21, x0
    bl f_c_len
    cbz x0, 9f
    mov x19, x0
    mov x1, x0
    mov x0, x21
    bl SYM(k_utf8)                  // env::var gives nothing for others
    cbz x0, 9f
    stp x21, x19, [x20]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cache_folder)

// void touched_path(const SETUP *setup, STR *out): where br keeps last-touched (br's util::last_touched_path). Ends with a NUL
FN(touched_path)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR folder
    mov x19, x1
    add x0, x0, #SU_DIR
    add x1, sp, #32
    bl SYM(cache_folder)
    add x0, sp, #32
    ADDR x1, f_name_last_touch
    mov x2, x19
    bl f_join_c
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(touched_path)

// void touched_read(const SETUP *setup, STR *id, STR *actor): the two lines of last-touched, trimmed; empty if it isn't there, holds more than 4096
// bytes, or isn't UTF-8 (br's util::get_last_touched). The id ends with a NUL
FN(touched_read)
    mov x3, #1
    b f_touched_read
END(touched_read)

// void touched_read_there(const SETUP *setup, STR *id, STR *actor): the same of this tracker, also in a run that elsewhere.S has sent to it
FN(touched_read_there)
    mov x3, #0
f_touched_read:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR path, then the file's text. [sp, #64]: STR line
    mov x19, x1
    mov x20, x2
    cbz x3, 1f
    str x0, [sp, #64]
    mov x0, x19
    mov x1, x20
    bl SYM(elsewhere_touched)       // br reads the one in the line's own folder
    cbnz x0, 9f
    ldr x0, [sp, #64]
1:
    stp xzr, xzr, [x19]
    stp xzr, xzr, [x20]
    add x1, sp, #48
    bl SYM(touched_path)
    ldr x0, [sp, #48]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 9f
    ldp x21, x22, [sp, #48]
    cbz x22, 9f
    cmp x22, #4096
    b.hi 9f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x21
    mov x1, x22
    bl SYM(k_line)
    stp x21, x0, [sp, #64]
    add x21, x21, x0
    sub x22, x22, x0
    add x0, sp, #64
    bl SYM(text_trim)
    ldr x9, [sp, #72]
    cbz x9, 1f
    add x0, x9, #1
    bl SYM(arena_alloc)
    ldp x1, x2, [sp, #64]
    stp x0, x2, [x19]
    bl f_copy_n
    strb wzr, [x0]
1:  cmp x22, #1                     // the line's end, and one more line
    b.ls 9f
    add x0, x21, #1
    sub x1, x22, #1
    str x0, [x20]
    bl SYM(k_line)
    str x0, [x20, #8]
    mov x0, x20
    bl SYM(text_trim)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(touched_read_there)

// int64_t file_folders(char *path): makes the folders that the file at `path` needs, as fs::create_dir_all does: 0 or -errno. It writes into path, and
// puts back what was there
//   x19 path  x20 where in it  x21 what mkdir said
FN(file_folders)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: stat
    mov x19, x0
    mov x20, #0
    mov x21, #0
1:  add x20, x20, #1
    ldrb w9, [x19, x20]
    cbz w9, 8f
    CMP_SEP w9
    b.ne 1b
    cbnz x21, 7f                    // a file, and something below it
    strb wzr, [x19, x20]
    mov x0, x19
    mov x1, #0777
    bl SYM(sys_mkdir)
    mov x21, x0
    cbz x0, 2f
    mov x0, x19
    add x1, sp, #48
    bl SYM(sys_stat)
    cbnz x0, 2f
    add x9, sp, #48
    LOAD_MODE w9, x9
    and w9, w9, #0170000
    cmp w9, #0040000
    csel x21, xzr, x21, eq          // there is one
2:  mov w9, #SEP
    strb w9, [x19, x20]
    cbz x21, 1b
    cmn x21, #E_EXIST
    b.eq 1b
    b 8f
7:  mov x21, #-E_NOTDIR
8:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(file_folders)

// int64_t last_touched(SETUP *setup, const uint8_t *id, uint64_t n)
// Writes "<id>\n<actor>\n" (or "<id>\n" if actor has line break) to last-touched (touched_path).
// Mode 0600 if new; follows symlinks (S13.6). Errors are ignored (returns 0, matching write.rt::touch).
FN(last_touched)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: path STR, [sp, #80..95]: actor STR
    mov x19, x0                     // setup
    mov x20, x1                     // id
    mov x21, x2                     // id_len
    cbz x19, .Llt_done
    cbz x20, .Llt_done
    cbz x21, .Llt_done
    add x0, sp, #64                 // br writes it in the line's own folder, wherever the issue is
    add x1, sp, #80
    bl SYM(elsewhere_place)
    cbnz x0, 0f
    mov x0, x19
    add x1, sp, #80
    bl f_resolve_process_actor
    mov x0, x19
    add x1, sp, #64
    bl SYM(touched_path)
0:
    // Build payload: id + '\n' + (actor ? actor + '\n' : "")
    ldr x22, [sp, #88]              // actor.n
    add x23, x21, #1
    cbz x22, 1f
    add x23, x23, x22
    add x23, x23, #1
1:  mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    mov x1, x20
    mov x2, x21
    bl f_copy_n
    mov w9, #10
    strb w9, [x0], #1
    cbz x22, 2f
    ldr x1, [sp, #80]
    mov x2, x22
    bl f_copy_n
    mov w9, #10
    strb w9, [x0], #1
2:  // Open WITHOUT O_NOFOLLOW (follows symlinks per S13.6), mode 0600 if new
    ldr x0, [sp, #64]
    NUMBER w1, (O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC)
    mov x2, #0600
    bl f_open_retry
    cmn x0, #E_NOENT
    b.ne 3f
    ldr x0, [sp, #64]
    bl SYM(file_folders)            // BEADS_CACHE_DIR isn't there yet
    ldr x0, [sp, #64]
    NUMBER w1, (O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC)
    mov x2, #0600
    bl f_open_retry
3:  tbnz x0, #63, .Llt_done
    mov x22, x0                     // fd
    mov x1, x24
    mov x2, x23
    bl SYM(write_all)
    mov x0, x22
    bl SYM(sys_close)
.Llt_done:
    mov x0, #0
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(last_touched)

// ============================================================================
// Storage / Lock / Permission Preflight Faults: file_setup_fault (fta-fyk.2.3)
// ============================================================================

// f_join_suf(const STR *base, const char *suf_cstr, STR *out): builds "<base><suf>\0" in arena.
f_join_suf:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]              // base.p, base.n
    mov x21, x1                     // suf
    mov x22, x2                     // out
    mov x0, x21
    bl f_c_len
    str x0, [sp, #48]               // suf_len
    add x0, x20, x0
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    mov x1, x21
    ldr x2, [sp, #48]
    bl f_copy_n
    strb wzr, [x0]
    ldr x10, [sp, #48]
    add x10, x10, x20
    sub x0, x0, x10
    stp x0, x10, [x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_has_any_db_sidecar(const SETUP *su): returns 1 if any beads.db* sidecar exists via lstat, else 0.
f_has_any_db_sidecar:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: path STR, [sp, #64..]: stat buf
    mov x19, x0                     // su
    ADDR x20, f_sidecar_sufs
1:  ldrb w9, [x20]
    cbz w9, 8f
    add x0, x19, #SU_DB
    mov x1, x20
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 7f
    mov x0, x20
    bl f_c_len
    add x20, x20, x0
    add x20, x20, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

RODATA
f_sidecar_sufs:
    .asciz "-wal"
    .asciz "-shm"
    .asciz "-journal"
    .asciz "-wal-cert"
    .asciz "-wal-cert-head"
    .asciz "-fsqlite-ns-gate"
    .asciz "-fsqlite-ns-use"
    .asciz ".fsqlite-migration-state"
    .byte 0
TEXT

// f_has_hidden_err_db(const SETUP *su): 1 if beads.db, -wal, or -shm fails check_hidden_err, else 0.
f_has_hidden_err_db:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: path STR, [sp, #64..]: stat buf
    mov x19, x0
    // 1. beads.db itself: must be regular (not symlink/dir/fifo)
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, 7f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
2:  // 2. -wal and -shm: if present, must be regular, nlink==1, and readable
    mov x20, #0
3:  cbz x20, 31f
    ADDR x1, f_suf_shm
    b 32f
31: ADDR x1, f_suf_wal
32: add x0, x19, #SU_DB
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 4f
    tbnz x0, #63, 7f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.ne 7f
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 7f
    bl SYM(sys_close)
4:  add x20, x20, #1
    cmp x20, #2
    b.lo 3b
    mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// f_ns_sidecars_clean(const SETUP *su): returns 1 if -fsqlite-ns-gate/-use (if present) are clean
// (regular, nlink==1, owned by euid, O_RDWR openable, and -use size <= 40), else 0.
f_ns_sidecars_clean:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: path STR, [sp, #64..]: stat buf
    mov x19, x0
    bl SYM(sys_geteuid)
    mov x21, x0                     // euid
    mov x20, #0                     // 0=gate, 1=use
1:  cbz x20, 11f
    ADDR x1, f_suf_ns_use
    b 12f
11: ADDR x1, f_suf_ns_gate
12: add x0, x19, #SU_DB
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, 8f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr w10, [x9, #STAT_UID_OFF]
    cmp w10, w21
    b.ne 8f
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.ne 8f
    cbz x20, 13f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.hi 8f
13: ldr x0, [sp, #48]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    bl SYM(sys_close)
2:  add x20, x20, #1
    cmp x20, #2
    b.lo 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// f_db_header_version(const char *db_path): returns SQLite user_version (>= 0) if db_path is a regular nlink==1
// file with >= 64 bytes and valid "SQLite format 3\0" magic, else -1.
f_db_header_version:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..95]: 64-byte header buf, [sp, #112..]: stat buf
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    mov x19, x0                     // fd
    add x1, sp, #112
    bl SYM(sys_fstat)
    tbnz x0, #63, 7f
    add x9, sp, #112
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    mov x0, x19                     // how many names it has, the callers have looked at
    add x1, sp, #32
    mov x2, #64
    bl SYM(sys_read)
    cmp x0, #64
    b.ne 7f
    mov x0, x19
    bl SYM(sys_close)
    add x0, sp, #32
    ADDR x1, f_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 8f
    // Big-endian u32 at offset 60 (sp + 92)
    ldrb w9, [sp, #92]
    ldrb w10, [sp, #93]
    ldrb w11, [sp, #94]
    ldrb w12, [sp, #95]
    lsl x0, x9, #24
    orr x0, x0, x10, lsl #16
    orr x0, x0, x11, lsl #8
    orr x0, x0, x12
    b 9f
7:  mov x0, x19
    bl SYM(sys_close)
8:  mov x0, #-1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// f_wal_ok_for_ver(const SETUP *su, uint64_t main_v):
// Returns 1 if beads.db has a regular .fsqlite-migration-state sidecar (not loose) AND
// beads.db-wal is absent / < 32B / valid WAL with no matching-salt page-1 frame changing user_version away from main_v.
// Returns 0 otherwise.
f_wal_ok_for_ver:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: path STR, [sp, #64..79]: mapped wal STR, [sp, #80..]: stat buf
    mov x19, x0                     // su
    mov x20, x1                     // main_v
    // 1. Check .fsqlite-migration-state exists as regular file (!is_loose)
    add x0, x19, #SU_DB
    ADDR x1, f_suf_mig_state
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #80
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #80
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    // 2. Stat beads.db-wal
    add x0, x19, #SU_DB
    ADDR x1, f_suf_wal
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 7f
    tbnz x0, #63, 8f
    add x9, sp, #80
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.lo 7f
    // 3. Map beads.db-wal and verify header magic, page_size, and page-1 frames
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(file_map)
    tbnz x0, #63, 8f
    ldp x21, x22, [sp, #64]         // wal.p, wal.n
    cmp x22, #32
    b.lo 7f
    // Big-endian magic at [0..3] must be 0x377f0682 or 0x377f0683
    ldrb w9, [x21, #0]
    ldrb w10, [x21, #1]
    ldrb w11, [x21, #2]
    ldrb w12, [x21, #3]
    cmp w9, #0x37
    b.ne 8f
    cmp w10, #0x7f
    b.ne 8f
    cmp w11, #0x06
    b.ne 8f
    cmp w12, #0x82
    b.eq 1f
    cmp w12, #0x83
    b.ne 8f
1:  // Big-endian page_size at [8..11]: 512..65536 power of 2
    ldrb w9, [x21, #8]
    ldrb w10, [x21, #9]
    ldrb w11, [x21, #10]
    ldrb w12, [x21, #11]
    lsl x13, x9, #24
    orr x13, x13, x10, lsl #16
    orr x13, x13, x11, lsl #8
    orr x13, x13, x12               // ps
    cmp x13, #512
    b.lo 8f
    mov x14, #65536
    cmp x13, x14
    b.hi 8f
    sub x14, x13, #1
    tst x13, x14
    b.ne 8f
    // Header salts [16..23] (raw 64-bit compare!)
    ldr x14, [x21, #16]
    add x15, x13, #24               // frame_stride = 24 + ps
    mov x9, #32                     // off
2:  add x10, x9, x15
    cmp x10, x22
    b.hi 7f
    add x11, x21, x9                // frame ptr
    ldr x12, [x11, #8]              // frame salt1..salt2
    cmp x12, x14
    b.ne 7f                         // end of valid WAL generation
    // pgno = be32(frame[0..3])
    ldrb w0, [x11, #0]
    ldrb w1, [x11, #1]
    ldrb w2, [x11, #2]
    ldrb w3, [x11, #3]
    lsl x0, x0, #24
    orr x0, x0, x1, lsl #16
    orr x0, x0, x2, lsl #8
    orr x0, x0, x3
    cmp x0, #1
    b.ne 3f
    // Page 1 in WAL: check user_version at frame + 24 + 60 = frame + 84
    ldrb w0, [x11, #84]
    ldrb w1, [x11, #85]
    ldrb w2, [x11, #86]
    ldrb w3, [x11, #87]
    lsl x0, x0, #24
    orr x0, x0, x1, lsl #16
    orr x0, x0, x2, lsl #8
    orr x0, x0, x3
    cmp x0, x20
    b.ne 8f                         // WAL page 1 changes user_version!
3:  add x9, x9, x15
    b 2b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// Callbacks + helper for f_db_clean_for_auto_import
f_any_row_cb:
    mov x0, #1
    ret

f_meta_clean_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48B)
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x19, x20, [sp, #(32 + DV_PTR)]
    cmp x20, #21
    b.ne 1f
    mov x0, x19
    ADDR x1, f_mk_smp_v1
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 9f
    mov x0, x19
    ADDR x1, f_mk_smp_v2
    mov x2, #21
    bl SYM(k_equal)
    cbnz x0, 9f
    b 8f
1:  cmp x20, #11
    b.ne 8f
    mov x0, x19
    ADDR x1, f_mk_needs_flush
    mov x2, #11
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    cmp x1, #4
    b.ne 8f
    ADDR x1, f_lit_true
    mov x2, #4
    bl SYM(k_equal)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

f_cfg_clean_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x19, x20, [sp, #(32 + DV_PTR)]
    cmp x20, #12
    b.ne 1f
    mov x0, x19
    ADDR x1, f_ck_issue_prefix
    mov x2, #12
    bl SYM(k_equal)
    cbnz x0, 2f
    b 8f
1:  cmp x20, #6
    b.ne 8f
    mov x0, x19
    ADDR x1, f_ck_prefix
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 8f
2:  ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    bl SYM(yaml_is_usable_prefix)
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

RODATA
f_mk_smp_v1:      .ascii "sync_merge_pending_v1"
f_mk_smp_v2:      .ascii "sync_merge_pending_v2"
f_mk_needs_flush: .ascii "needs_flush"
f_ck_issue_prefix: .ascii "issue_prefix"
f_ck_prefix:      .ascii "prefix"
TEXT

// f_db_clean_for_auto_import(const SETUP *su):
// Returns 1 if DB is a clean v19 DB that failed store_ready ONLY because JSONL needs auto-import
// (no pending sync-merge, no dirty rows, no needs_flush, valid config/prefix, auto-import enabled), else 0.
f_db_clean_for_auto_import:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // su
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 8f
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // DB *
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_DIRTY]
    ADDR x2, f_any_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 1f                     // dirty (1) or corrupt (-1)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, f_meta_clean_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbz x0, 2f                      // sync_merge_pending / needs_flush / corrupt
1:  mov x0, x20                     // beside unsaved changes br needs the same locks, and then imports nothing
    bl SYM(auto_dirty)
    cmp x0, #1
    b.ne 8f
    mov x0, x20
    mov x1, x19
    bl SYM(store_ready)
    ADDR x9, SYM(g_unsaved)
    ldr x9, [x9]
    cbz x9, 8f
    mov x0, #1
    b 9f
2:
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_CONFIG]
    ADDR x2, f_cfg_clean_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 8f                     // unusable prefix / corrupt
    // Confirm store_ready actually fails (i.e. JSONL is stale/unimported/receipt!=1, NOT clean)
    mov x0, x20
    mov x1, x19
    bl SYM(store_ready)
    cbz x0, 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_sync_mode(): scans g_ctx.argv before "--" for sync sub-mode flags.
// Returns bitmask: bit0=--flush-only, bit1=--status, bit2=--dry-run, bit3=other sync mode flag.
f_sync_mode:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ADDR x9, SYM(g_ctx)
    ldp x19, x20, [x9, #CTX_ARGC]
    mov x21, #0                     // mask
    cbz x20, 9f
    mov x22, #1
1:  cmp x22, x19
    b.ge 9f
    ldr x23, [x20, x22, lsl #3]
    cbz x23, 9f
    mov x0, x23
    ADDR x1, f_opt_dashdash
    bl f_c_eq
    cbnz x0, 9f
    mov x0, x23
    ADDR x1, f_opt_flush_only
    bl f_c_eq
    cbz x0, 2f
    orr x21, x21, #1
    b 8f
2:  mov x0, x23
    ADDR x1, f_opt_status
    bl f_c_eq
    cbz x0, 3f
    orr x21, x21, #2
    b 8f
3:  mov x0, x23
    ADDR x1, f_opt_dry_run
    bl f_c_eq
    cbz x0, 4f
    orr x21, x21, #4
    b 8f
4:  mov x0, x23
    ADDR x1, f_opt_import_only
    bl f_c_eq
    cbz x0, 41f
    orr x21, x21, #16
    b 8f
41: mov x0, x23
    ADDR x1, f_opt_merge
    bl f_c_eq
    cbnz x0, 7f
    mov x0, x23
    ADDR x1, f_opt_reconcile
    bl f_c_eq
    cbnz x0, 7f
    mov x0, x23
    ADDR x1, f_opt_rec_add
    bl f_c_eq
    cbnz x0, 7f
    mov x0, x23
    ADDR x1, f_opt_mig_src
    bl f_c_eq
    cbz x0, 8f
7:  orr x21, x21, #8
8:  add x22, x22, #1
    b 1b
9:  mov x0, x21
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_rec_is_non_dir(const STR *dir): returns 1 if <dir>/.br_recovery exists via lstat and is NOT S_IFDIR, else 0.
f_rec_is_non_dir:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16..31]: path STR, [sp, #48..]: stat buf
    ADDR x1, f_name_recovery
    add x2, sp, #16
    bl f_join_c
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    tbnz x0, #63, 8f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// ============================================================================
// Wave 2A: DB/sidecar/authority/shared/recovery fault helpers & pending-merge warning
// ============================================================================

RODATA
f_code_io_err:       .asciz "IO_ERROR"
f_k_wrapper_ctx:     .asciz "wrapper_context"
f_pfx_cfg_s:         .asciz "Configuration error: "
f_pfx_db_s:          .asciz "Database error: "
f_pfx_sc_s:          .asciz "Sync conflict: "

TEXT_LIT f_pw_json_1, "{\"level\":\"warning\",\"code\":\"sync_merge_pending_unknown\",\"message\":\"Read-only command is proceeding with automatic sync disabled because pending merge state could not be inspected\",\"inspection_error\":"
TEXT_LIT f_pw_json_2, ",\"remediation\":\"Run `br doctor --json` and restore read-only database-family access before mutating.\"}\n"
TEXT_LIT f_pw_json_2_busy, ",\"remediation\":\"The WAL index (.beads/beads.db-shm) must be rebuilt before br can read the database. Run `br doctor migrate-schema recover`: it rebuilds the index, keeps the pre-recovery files under .beads/.br_recovery, and does not change issue data. If another br process is recovering the database right now, retry after it finishes.\"}\n"
TEXT_LIT f_pw_txt_1,  "warning: could not prove that no sync merge is pending ("
TEXT_LIT f_pw_txt_2,  "). Read-only command will proceed with automatic sync disabled; do not mutate until `br doctor` succeeds.\n"
TEXT_LIT f_pw_busy_s, "Database error: database is busy (recovery in progress)"
f_pfx_io_s:           .asciz "I/O error: "
TEXT_LIT f_aged_w_1,  "warning: "
TEXT_LIT f_aged_w_2,  ". This read-only command reads issues.jsonl directly instead (as with --no-db).\n"
TEXT_LIT f_stop_out_1,"Database recovery stopped after another canonical database generation appeared; left it untouched and retained recovery artifacts in '"
TEXT_LIT f_stop_in_1, "Failed to open recovery artifact '"
TEXT_LIT f_stop_in_2, "' for hashing: "
TEXT_LIT f_jl_uns_1,  "Refusing unsafe JSONL authority leaf "
TEXT_LIT f_jl_out_1,  "Symlink '"
TEXT_LIT f_jl_out_2,  "' points outside beads directory to '"
TEXT_LIT f_jl_uns_2,  ": expected a regular file, not a symlink or special file"
TEXT_LIT f_io_enotdir,"I/O error: Not a directory (os error 20)"
TEXT_LIT f_unab_gate_2,"_7.db-fsqlite-ns-gate'"
f_stop_sufs:
    .asciz "-wal"
    .asciz "-shm"
    .asciz "-journal"
    .asciz "-wal-cert"
    .asciz "-wal-cert-head"
    .asciz "-fsqlite-ns-gate"
    .asciz "-fsqlite-ns-use"
    .asciz ".fsqlite-migration-state"
    .byte 0
f_create_issues_eacces:
    .ascii "execute_batch failed on statement: -- Issues table\n"
    .ascii "    -- Note: TEXT fields use DEFAULT '' for bd (Go) compatibility.\n"
    .ascii "    -- bd's sql.Scan doesn't handle NULL well when scanning into string fields.\n"
    .ascii "    -- Closed-at invariant is enforced by the CHECK clause below.\n"
    .ascii "    CREATE TABLE IF NOT EXISTS issues (\n"
    .ascii "        id TEXT PRIMARY KEY,\n"
    .ascii "        content_hash TEXT,\n"
    .ascii "        title TEXT NOT NULL CHECK(length(title) <= 500),\n"
    .ascii "        description TEXT NOT NULL DEFAULT '',\n"
    .ascii "        design TEXT NOT NULL DEFAULT '',\n"
    .ascii "        acceptance_criteria TEXT NOT NULL DEFAULT '',\n"
    .ascii "        notes TEXT NOT NULL DEFAULT '',\n"
    .ascii "        status TEXT NOT NULL DEFAULT 'open',\n"
    .ascii "        priority INTEGER NOT NULL DEFAULT 2 CHECK(priority >= 0 AND priority <= 4),\n"
    .ascii "        issue_type TEXT NOT NULL DEFAULT 'task',\n"
    .ascii "        assignee TEXT,\n"
    .ascii "        owner TEXT DEFAULT '',\n"
    .ascii "        estimated_minutes INTEGER,\n"
    .ascii "        created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n"
    .ascii "        created_by TEXT DEFAULT '',\n"
    .ascii "        updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n"
    .ascii "        closed_at DATETIME,\n"
    .ascii "        close_reason TEXT DEFAULT '',\n"
    .ascii "        closed_by_session TEXT DEFAULT '',\n"
    .ascii "        due_at DATETIME,\n"
    .ascii "        defer_until DATETIME,\n"
    .ascii "        external_ref TEXT,\n"
    .ascii "        source_system TEXT DEFAULT '',\n"
    .ascii "        source_repo TEXT NOT NULL DEFAULT '.',\n"
    .ascii "        deleted_at DATETIME,\n"
    .ascii "        deleted_by TEXT DEFAULT '',\n"
    .ascii "        delete_reason TEXT DEFAULT '',\n"
    .ascii "        original_type TEXT DEFAULT '',\n"
    .ascii "        compaction_level INTEGER DEFAULT 0,\n"
    .ascii "        compacted_at DATETIME,\n"
    .ascii "        compacted_at_commit TEXT,\n"
    .ascii "        original_size INTEGER,\n"
    .ascii "        sender TEXT DEFAULT '',\n"
    .ascii "        ephemeral INTEGER NOT NULL DEFAULT 0,\n"
    .ascii "        pinned INTEGER NOT NULL DEFAULT 0,\n"
    .ascii "        is_template INTEGER NOT NULL DEFAULT 0,\n"
    .ascii "        -- The repo-path column is appended at the end (after the template\n"
    .ascii "        -- flag) to match the position SQLite assigns to ALTER TABLE ADD\n"
    .ascii "        -- COLUMN on existing DBs. This keeps `EXPECTED_ISSUE_COLUMN_ORDER`\n"
    .ascii "        -- consistent for both freshly-created and migrated databases.\n"
    .ascii "        -- Column names are deliberately not repeated in these comments:\n"
    .ascii "        -- fsqlite 0.3+ stores the CREATE TABLE text faithfully (comments\n"
    .ascii "        -- included), and schema audits count declaration tokens. See #289.\n"
    .ascii "        source_repo_path TEXT,\n"
    .ascii "        -- agent_context (schema v11, #297) carries canonical-JSON governing\n"
    .ascii "        -- instructions inherited by descendants on br update --status\n"
    .ascii "        -- in_progress / --claim and br show. The on-disk shape is a JSON\n"
    .ascii "        -- string; serde_json validation happens at the CLI boundary so the\n"
    .ascii "        -- column itself stays a TEXT bag. NULL means no inherited context;\n"
    .ascii "        -- emission for descendants silently skips ancestors with NULL.\n"
    .ascii "        agent_context TEXT,\n"
    .ascii "        prerequisites TEXT NOT NULL DEFAULT '',\n"
    .ascii "        CHECK (\n"
    .ascii "            (status = 'closed' AND closed_at IS NOT NULL) OR\n"
    .ascii "            (status = 'tombstone') OR\n"
    .ascii "            (status NOT IN ('closed', 'tombstone') AND closed_at IS NULL)\n"
    .ascii "        )\n"
    .ascii "    )\n"
    .set f_create_issues_pfx_len, . - f_create_issues_eacces
    .ascii "Error: Io(Os { code: 13, kind: PermissionDenied, message: \"Permission denied\" })\n"
    .set f_create_issues_eacces_len, . - f_create_issues_eacces
    .byte 0
TEXT_LIT f_ci_err_isdir,  "Error: Io(Os { code: 21, kind: IsADirectory, message: \"Is a directory\" })\n"
TEXT_LIT f_ci_err_hzero,  "Error: WalCorrupt { detail: \"parallel WAL checkpoint certificate handoff has invalid size 0\" }\n"
TEXT_LIT f_cert_h_zero,   "WAL file is corrupt: parallel WAL checkpoint certificate handoff has invalid size 0"

TEXT_LIT f_hid_sym,     "refusing schema migration file-family symlink "
TEXT_LIT f_hid_nonreg,  "schema migration family member is not a regular file: "
TEXT_LIT f_hid_hard,    "WAL-index recovery refuses hard-linked files"
TEXT_LIT f_hid_nonreg_w,"WAL-index recovery refuses non-regular files"

TEXT_LIT f_leaf_w_1,    "Sync conflict: Cannot inspect pending sync-merge state because database path '"
TEXT_LIT f_leaf_w_sym,  "' is a symlink"
TEXT_LIT f_leaf_w_nreg, "' is not a regular file"

TEXT_LIT f_ro_chg_1,    "Sync conflict: database changed before its no-follow schema-preflight handle could be opened: "
TEXT_LIT f_sch_unk_1,   "Sync conflict: Pending sync-merge state is unknown because database '"
TEXT_LIT f_sch_unk_2,   "' does not have the current supported schema"

TEXT_LIT f_ns_uns_1,    "Refusing unsafe fsqlite namespace sidecar "
TEXT_LIT f_ns_uns_2,    ": expected a regular file, not a symlink or special file"
TEXT_LIT f_ns_ref_1,    "fsqlite refused its namespace sidecar "
TEXT_LIT f_ns_uid_1,    " because it is owned by uid "
TEXT_LIT f_ns_uid_2,    ", not the current user (uid "
TEXT_LIT f_ns_uid_3,    "). Database integrity remains unverified. Run br as the workspace owner, or have that owner correct the database-family ownership while no br process is using the workspace"
TEXT_LIT f_ns_nlnk_1,   " because it has "
TEXT_LIT f_ns_nlnk_2,   " hard links and the engine requires exactly one. Database integrity remains unverified. Have the workspace owner resolve the extra links while no br process is using the workspace"
TEXT_LIT f_ns_mode_1,   " because it has mode "
TEXT_LIT f_ns_orph,     " and there is no regular database file beside it to bound that mode against. The sidecar is an orphaned, regenerable lock file; move it out of the way (or restore the database) and retry"
TEXT_LIT f_ns_rule,     ". Database integrity remains unverified. FrankenSQLite 0.4.10 (linked into this br) accepts a namespace lock sidecar only when it is owner-only (0600) or grants no group/other permission beyond the database file's. "
TEXT_LIT f_ns_bnd,      "The sidecar grants nothing beyond the database file itself, so this is either an older engine that still requires owner-only sidecars or a filesystem that will not hold the repaired mode"
TEXT_LIT f_ns_tail_1,   ". br repairs the mode automatically when it opens the database under its database-family authority; otherwise run `br doctor --repair`, or have the workspace owner run `chmod 0600 "
TEXT_LIT f_ns_tail_2,   "` while no br process is using the workspace"

f_env_tmpdir:           .asciz "TMPDIR="
f_tmp_def:              .asciz "/tmp"
.set f_tmp_def_len,     4
TEXT_LIT f_unab_1,      "unable to open database file: '"
TEXT_LIT f_unab_mem_m,  SEP_S "beads_mem_"
TEXT_LIT f_unab_mem_2,  "_7.db'"
TEXT_LIT f_squote_lit,  "'"

TEXT_LIT f_io_pfx,      "I/O error: "
TEXT_LIT f_io_isdir,    "I/O error: Is a directory (os error 21)"
TEXT_LIT f_io_inval,    "I/O error: Invalid argument (os error 22)"
TEXT_LIT f_io_eacces_f, "I/O error: Permission denied (os error 13)"
    .byte 0
f_eng_cant_open: .asciz "unable to open database file: '"
f_eng_quote:     .asciz "'"
TEXT_LIT f_jrn_trunc_1, "database disk image is malformed: rollback journal has a nonzero truncated magic: "
TEXT_LIT f_jrn_trunc_2, " bytes"

TEXT_LIT f_rec_f_1,     "Automatic database recovery failed (I/O error: Permission denied (os error 13) at path \""
TEXT_LIT f_rec_f_2,     SEP_S ".vacuum-source-000000\"); original database restore from '"
TEXT_LIT f_rec_f_3,     "' also failed"

TEXT_LIT f_orp_1,       "Automatic database recovery refused because unflushed-state preservation could not be established:\n- the main database is missing, but orphaned sidecar '"
TEXT_LIT f_orp_2,       "' holds more than an empty header or is not a regular file; its unflushed state cannot be read\nThe database was not replaced. Keep the current database family at '"
TEXT_LIT f_orp_3,       "' and any previously retained recovery files in '"
TEXT_LIT f_orp_4,       "'. Run `br doctor` to inspect the damage, then use `br doctor --repair` for explicit best-effort repair and review its preservation warnings. A repair can only preserve state it can read; retained files are not proof that unreadable changes can be recovered."
TEXT

// f_put_oct4(char *dst, uint64_t mode): writes 4 octal digits of (mode & 07777), returns dst + 4.
f_put_oct4:
    lsr x9, x1, #9
    and x9, x9, #7
    add w9, w9, #'0'
    strb w9, [x0], #1
    lsr x9, x1, #6
    and x9, x9, #7
    add w9, w9, #'0'
    strb w9, [x0], #1
    lsr x9, x1, #3
    and x9, x9, #7
    add w9, w9, #'0'
    strb w9, [x0], #1
    and x9, x1, #7
    add w9, w9, #'0'
    strb w9, [x0], #1
    ret

// f_is_dir_shut(const char *path): returns 1 if path is S_IFDIR, euid != 0, and !(mode & S_IWUSR), else 0.
f_is_dir_shut:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(sys_geteuid)
    cbz x0, 8f
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #32
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #32
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.ne 8f
    tst w10, #S_IWUSR
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// f_cat_pfx(const char *pfx_cstr, const STR *body, STR *out): builds "<pfx><body[0..n]>\0" in arena.
f_cat_pfx:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pfx
    mov x20, x1                     // body STR*
    mov x21, x2                     // out STR*
    bl f_c_len
    mov x22, x0                     // pfx_len
    ldr x9, [x20, #8]
    add x0, x22, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x22
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    strb wzr, [x0]
    ldr x10, [x20, #8]
    add x10, x10, x22
    sub x0, x0, x10
    stp x0, x10, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_prepend_pwarn(const uint8_t *msg, uint64_t len, uint64_t is_busy):
// Prepends br's emit_pending_merge_warning line onto g_ctx.CTX_NOTE (preserving any existing Error: note).
f_prepend_pwarn:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: warn STR, [sp, #64]: is_busy
    mov x19, x0
    mov x20, x1
    str x2, [sp, #64]
    bl SYM(error_is_json)
    cbz x0, 1f
    // JSON warning line built via CTX_OUT_LEN + out_taken (does not disturb existing CTX_OUT)
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ADDR x0, f_pw_json_1
    mov x1, #f_pw_json_1_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ldr x9, [sp, #64]
    cbnz x9, 05f
    ADDR x0, f_pw_json_2
    mov x1, #f_pw_json_2_len
    b 06f
05: ADDR x0, f_pw_json_2_busy
    mov x1, #f_pw_json_2_busy_len
06: bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    b 2f
1:  // Text warning line
    add x0, x20, #(f_pw_txt_1_len + f_pw_txt_2_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_pw_txt_1
    mov x2, #f_pw_txt_1_len
    bl f_copy_n
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    ADDR x1, f_pw_txt_2
    mov x2, #f_pw_txt_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x21
    stp x21, x1, [sp, #48]
2:  // Prepend warn STR [sp, #48..63] before g_ctx.CTX_NOTE
    ADDR x22, SYM(g_ctx)
    ldp x19, x20, [x22, #CTX_NOTE]  // old note p, n
    ldp x21, x9, [sp, #48]          // warn p, n
    cbnz x20, 3f
    stp x21, x9, [x22, #CTX_NOTE]
    b 9f
3:  add x0, x9, x20
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x1, x21
    ldr x2, [sp, #56]
    bl f_copy_n
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    strb wzr, [x0]
    ldr x9, [sp, #56]
    add x9, x9, x20
    sub x0, x0, x9
    stp x0, x9, [x22, #CTX_NOTE]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// f_emit_br_err(uint64_t kind, const STR *body, const STR *pwarn_or_null, uint64_t saved_out_len):
// kind: 0=config, 1=internal, 2=io, 3=sync_conflict, 4=database, 5=database_busy_recovery.
// Emits error via errors.S, optionally prepends pwarn, calls fault_keep. Returns 1 if kept, 0 if failed.
f_emit_br_err:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2                     // pwarn_or_null
    mov x20, x3                     // saved_out_len
    mov x21, x0                     // kind
    cmp x21, #5
    b.eq 45f
    ldp x0, x1, [x1]
    cbnz x21, 1f
    bl SYM(error_config)
    b 5f
1:  cmp x21, #1
    b.ne 2f
    bl SYM(error_internal)
    b 5f
2:  cmp x21, #2
    b.ne 3f
    bl SYM(error_io)
    b 5f
3:  cmp x21, #3
    b.ne 4f
    bl SYM(error_sync_conflict)
    b 5f
4:  bl SYM(error_database)
    b 5f
45: bl SYM(error_database_busy_recovery)
5:  cmp x0, #0
    b.le 8f
    mov x22, x0                     // status
    cbz x19, 6f
    ldp x0, x1, [x19]
    cbz x1, 6f
    cmp x21, #5
    cset x2, eq                     // is_busy = (kind == 5)
    bl f_prepend_pwarn
6:  mov x0, x22
    mov x1, x20
    bl SYM(fault_keep)
    mov x0, #1
    b 9f
8:  ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// f_has_sqlite_magic(const char *path): 1 if path is O_RDONLY|O_NOFOLLOW openable with 16B "SQLite format 3\0", else 0.
f_has_sqlite_magic:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: 16B buf
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #32
    mov x2, #16
    bl SYM(sys_read)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cmp x20, #16
    b.ne 8f
    add x0, sp, #32
    ADDR x1, f_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint64_t file_is_foreign(const char *path): 1 if this file can be read and isn't one of SQLite, as an empty one or one cut off within its first 16
// bytes. br says then that it can't hold a pending merge (sqlite.rs, inspect_pending_sync_merge_under_authority)
FN(file_is_foreign)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    bl SYM(sys_close)
    mov x0, x19
    bl f_has_sqlite_magic
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(file_is_foreign)

// f_gate_gone(x0 = const STR *db_path) -> 1 if the engine's -fsqlite-ns-gate isn't there
.p2align 2
f_gate_gone:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    ADDR x1, f_suf_ns_gate
    add x2, sp, #16
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #32
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    cset x0, eq
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// f_check_lock_err_msg(const STR *path, const char *role, const char *desc_role_or_null, uint64_t has_path_word, STR *out_body):
// Read-only exact replica of doctordb.rt::check_lock_file_err. Returns 1 (with out_body filled) if broken, else 0.
f_check_lock_err_msg:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: disp STR, [sp, #80..95]: os_err STR, [sp, #96..111]: par STR, [sp, #112..]: stat buf
    mov x19, x0                     // path STR*
    mov x20, x1                     // role
    mov x21, x2                     // desc_role
    mov x22, x3                     // has_path_word
    mov x23, x4                     // out_body STR*
    // lstat(path)
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Lclm_noent
    tbnz x0, #63, .Lclm_inspect
    // Exists: check S_IFREG
    add x9, sp, #112
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lclm_unsafe
    // Try O_RDWR | O_NOFOLLOW
    ldr x0, [x19]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lclm_open_err
    bl SYM(sys_close)
    mov x0, #0
    b .Lclm_ret

.Lclm_noent:
    // If parent dir is unwritable, return EACCES open error
    ldp x0, x1, [x19]
    add x2, sp, #96
    add x3, sp, #80
    bl f_split_path
    ldr x0, [sp, #104]
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ldp x1, x2, [sp, #96]
    bl f_copy_n
    strb wzr, [x0]
    mov x0, x24
    bl f_is_dir_shut
    cbz x0, .Lclm_ok
    mov x0, #-E_ACCES
    b .Lclm_open_err
.Lclm_ok:
    mov x0, #0
    b .Lclm_ret

.Lclm_unsafe:
    mov x24, #0                     // mode 0 = unsafe
    b .Lclm_fmt
.Lclm_open_err:
    mov x24, x0                     // -errno
    b .Lclm_fmt
.Lclm_inspect:
    sub x24, x0, #4096              // -(errno + 4096)

.Lclm_fmt:
    // Build disp STR at [sp, #64..79]
    cbz x21, 1f
    ldp x0, x1, [x19]
    mov x2, x21
    add x3, sp, #64
    bl f_path_descriptor
    b 2f
1:  ldp x0, x1, [x19]
    stp x0, x1, [sp, #64]
2:  mov x0, x20
    bl f_c_len
    ldr x9, [sp, #72]
    add x0, x0, x9
    add x0, x0, #192
    bl SYM(arena_alloc)
    mov x21, x0                     // dst start (x21 free now)
    tbnz x24, #63, 3f
    // Unsafe
    ADDR x1, f_msg_unsafe_1
    mov x2, #f_msg_unsafe_1_len
    bl f_copy_n
    mov x1, x20
    bl f_copy_c
    cbz x22, 21f
    ADDR x1, f_msg_unsafe_2
    mov x2, #f_msg_unsafe_2_len
    b 22f
21: ADDR x1, f_msg_unsafe_sp
    mov x2, #f_msg_unsafe_sp_len
22: bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_msg_unsafe_3
    mov x2, #f_msg_unsafe_3_len
    bl f_copy_n
    b 6f
3:  neg x24, x24
    mov x22, #0
    cmp x24, #4096
    b.lo 31f
    sub x24, x24, #4096
    mov x22, #1
31: mov x0, x21
    cbnz x22, 32f
    ADDR x1, f_msg_open_1
    mov x2, #f_msg_open_1_len
    b 33f
32: ADDR x1, f_msg_inspect_1
    mov x2, #f_msg_inspect_1_len
33: bl f_copy_n
    mov x1, x20
    bl f_copy_c
    ADDR x1, f_msg_open_2
    mov x2, #f_msg_open_2_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    mov x22, x0
    mov x0, x24
    add x1, sp, #80
    bl SYM(error_os)
    cbnz x0, 4f
    mov x0, x22
    ADDR x1, f_msg_colon_sp
    mov x2, #f_msg_colon_sp_len
    bl f_copy_n
    ldp x1, x2, [sp, #80]
    bl f_copy_n
    b 6f
4:  mov x0, x22
    ADDR x1, f_msg_open_os
    mov x2, #f_msg_open_os_len
    bl f_copy_n
    mov x1, x24
    bl f_put_dec
    ADDR x1, f_msg_open_rp
    mov x2, #f_msg_open_rp_len
    bl f_copy_n
6:  strb wzr, [x0]
    sub x1, x0, x21
    stp x21, x1, [x23]
    mov x0, #1
.Lclm_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// f_check_hidden_err(const STR *canon_db, uint64_t db_exists, uint64_t check_main, STR *out_body, uint64_t *out_kind):
// Exact replica of doctordb.rt::check_hidden_err. Returns 1 if fault found (out_kind: 1=internal, 2=io), else 0.
f_check_hidden_err:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: path STR, [sp, #80..95]: os_err STR, [sp, #96..]: stat buf
    mov x19, x0                     // canon_db STR*
    mov x20, x1                     // db_exists
    mov x21, x2                     // check_main
    mov x22, x3                     // out_body STR*
    mov x23, x4                     // out_kind u64*
    cbz x20, .Lch_nodb

    // db_exists == 1:
    cbz x21, .Lch_ws_type
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, .Lch_ws_type
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq .Lch_sym_main
    cmp w10, #S_IFREG
    b.ne .Lch_nreg_main
    b .Lch_ws_type
.Lch_sym_main:
    ldp x0, x1, [x19]
    stp x0, x1, [sp, #64]
    b .Lch_emit_sym
.Lch_nreg_main:
    ldp x0, x1, [x19]
    stp x0, x1, [sp, #64]
    b .Lch_emit_nreg

.Lch_ws_type:
    // Pass 1: -wal, -shm symlink/non-regular -> internal error
    mov x24, #0
1:  cbz x24, 11f
    ADDR x1, f_suf_shm
    b 12f
11: ADDR x1, f_suf_wal
12: mov x0, x19
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 13f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq .Lch_emit_sym
    cmp w10, #S_IFREG
    b.ne .Lch_emit_nreg
13: add x24, x24, #1
    cmp x24, #2
    b.lo 1b

    // Pass 2: -wal, -shm nlink != 1 or File::open(O_RDONLY) fails -> io error
    mov x24, #0
2:  cbz x24, 21f
    ADDR x1, f_suf_shm
    b 22f
21: ADDR x1, f_suf_wal
22: mov x0, x19
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 23f
    add x9, sp, #96
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.ne .Lch_emit_hard
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lch_emit_open_io
    bl SYM(sys_close)
23: add x24, x24, #1
    cmp x24, #2
    b.lo 2b
    b .Lch_none

.Lch_nodb:
    // db_exists == 0: check -wal only
    mov x0, x19
    ADDR x1, f_suf_wal
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, .Lch_none
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lch_emit_nreg_w
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.ne .Lch_emit_hard
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lch_emit_open_io
    bl SYM(sys_close)
    b .Lch_none

.Lch_emit_sym:
    ldr x9, [sp, #72]
    add x0, x9, #(f_hid_sym_len + 1)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_hid_sym
    mov x2, #f_hid_sym_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x22]
    mov x9, #1
    str x9, [x23]
    mov x0, #1
    b .Lch_ret

.Lch_emit_nreg:
    ldr x9, [sp, #72]
    add x0, x9, #(f_hid_nonreg_len + 1)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_hid_nonreg
    mov x2, #f_hid_nonreg_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x22]
    mov x9, #1
    str x9, [x23]
    mov x0, #1
    b .Lch_ret

.Lch_emit_hard:
    ADDR x9, f_hid_hard
    mov x10, #f_hid_hard_len
    stp x9, x10, [x22]
    mov x9, #2
    str x9, [x23]
    mov x0, #1
    b .Lch_ret

.Lch_emit_nreg_w:
    ADDR x9, f_hid_nonreg_w
    mov x10, #f_hid_nonreg_w_len
    stp x9, x10, [x22]
    mov x9, #2
    str x9, [x23]
    mov x0, #1
    b .Lch_ret

.Lch_emit_open_io:
    add x1, sp, #80
    bl SYM(error_os)
    cbnz x0, .Lch_none
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x22]
    mov x9, #2
    str x9, [x23]
    mov x0, #1
    b .Lch_ret

.Lch_none:
    mov x0, #0
.Lch_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// f_check_ns_sidecar_unsafe(const STR *canon_db, STR *out_body):
// Checks -fsqlite-ns-gate, -fsqlite-ns-use for symlink or non-regular file. Returns 1 (out_body filled) or 0.
f_check_ns_sidecar_unsafe:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: side STR, [sp, #64..]: stat buf
    mov x19, x0                     // canon_db
    mov x20, x1                     // out_body
    mov x21, #0
1:  cbz x21, 11f
    ADDR x1, f_suf_ns_use
    b 12f
11: ADDR x1, f_suf_ns_gate
12: mov x0, x19
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 2f
    // Unsafe namespace sidecar!
    ldr x9, [sp, #56]
    add x0, x9, #(f_ns_uns_1_len + f_ns_uns_2_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_ns_uns_1
    mov x2, #f_ns_uns_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]
    bl f_copy_n
    ADDR x1, f_ns_uns_2
    mov x2, #f_ns_uns_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x21
    stp x21, x1, [x20]
    mov x0, #1
    b 9f
2:  add x21, x21, #1
    cmp x21, #2
    b.lo 1b
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// f_check_ns_sidecar_err(const STR *canon_db, STR *out_body, uint64_t *out_kind):
// Exact replica of doctordb.rt::check_ns_sidecar_err.
// Returns 1 if error found (out_kind: 0=config [NS_REFUSED], 4=database [NS_UNABLE]), 2 if br would first take bits of the file's mode away, else 0.
f_check_ns_sidecar_err:
    sub sp, sp, #(96 + STAT_STRUCT * 2)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: side STR, [sp, #80]: has_db_reg u64, [sp, #88]: euid u64
    // [sp, #96..]: db_stat, [sp, #96+STAT_STRUCT..]: side_stat
    mov x19, x0                     // canon_db
    mov x20, x1                     // out_body
    mov x21, x2                     // out_kind
    bl SYM(sys_geteuid)
    str x0, [sp, #88]
    // lstat(canon_db) for bounding check
    str xzr, [sp, #80]
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 1f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 1f
    mov x9, #1
    str x9, [sp, #80]
1:  mov x22, #0
.Lcns_loop:
    cbz x22, 11f
    ADDR x1, f_suf_ns_use
    b 12f
11: ADDR x1, f_suf_ns_gate
12: mov x0, x19
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #(96 + STAT_STRUCT)
    bl SYM(sys_statat)
    tbnz x0, #63, .Lcns_next
    add x23, sp, #(96 + STAT_STRUCT)
    LOAD_MODE w10, x23
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne .Lcns_next
    // 1. uid != euid
    ldr w12, [x23, #STAT_UID_OFF]
    ldr x13, [sp, #88]
    cmp x12, x13
    b.ne .Lcns_uid
    // 2. nlink != 1
    LOAD_LINKS w12, x23
    cmp w12, #1
    b.ne .Lcns_nlink
    // 3. O_RDWR open check
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbz x0, #63, 13f
    // O_RDWR failed: check (mode & 0077)
    LOAD_MODE w24, x23
    tst w24, #0077
    b.ne .Lcns_mode
    // mode & 0077 == 0 -> Database error: unable to open database file: '<side>'
    ldr x9, [sp, #72]
    add x0, x9, #(f_unab_1_len + 4)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_unab_1
    mov x2, #f_unab_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_squote_lit
    mov x2, #1
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x20]
    mov x9, #4
    str x9, [x21]
    mov x0, #1
    b .Lcns_ret
13: bl SYM(sys_close)
.Lcns_next:
    add x22, x22, #1
    cmp x22, #2
    b.lo .Lcns_loop
    mov x0, #0
    b .Lcns_ret

.Lcns_uid:
    ldr x9, [sp, #72]
    add x0, x9, #320
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_ns_ref_1
    mov x2, #f_ns_ref_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_ns_uid_1
    mov x2, #f_ns_uid_1_len
    bl f_copy_n
    ldr w1, [x23, #STAT_UID_OFF]
    bl f_put_dec
    ADDR x1, f_ns_uid_2
    mov x2, #f_ns_uid_2_len
    bl f_copy_n
    ldr x1, [sp, #88]
    bl f_put_dec
    ADDR x1, f_ns_uid_3
    mov x2, #f_ns_uid_3_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x20]
    str xzr, [x21]
    mov x0, #1
    b .Lcns_ret

.Lcns_nlink:
    ldr x9, [sp, #72]
    add x0, x9, #320
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_ns_ref_1
    mov x2, #f_ns_ref_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_ns_nlnk_1
    mov x2, #f_ns_nlnk_1_len
    bl f_copy_n
    LOAD_LINKS w1, x23
    bl f_put_dec
    ADDR x1, f_ns_nlnk_2
    mov x2, #f_ns_nlnk_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x20]
    str xzr, [x21]
    mov x0, #1
    b .Lcns_ret

.Lcns_mode:
    // x24 = sidecar mode, [sp, #80] = has_db_reg
    ldr x9, [sp, #72]
    lsl x9, x9, #1                  // side path appears twice
    add x0, x9, #768
    bl SYM(arena_alloc)
    mov x22, x0                     // start (x22 free)
    ADDR x1, f_ns_ref_1
    mov x2, #f_ns_ref_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_ns_mode_1
    mov x2, #f_ns_mode_1_len
    bl f_copy_n
    mov x1, x24
    bl f_put_oct4
    ldr x9, [sp, #80]
    cbnz x9, .Lcns_mode_db
    ADDR x1, f_ns_orph
    mov x2, #f_ns_orph_len
    bl f_copy_n
    b .Lcns_mode_done
.Lcns_mode_db:
    ADDR x1, f_ns_rule
    mov x2, #f_ns_rule_len
    bl f_copy_n
    // Compute bound from db_stat [sp, #96] and side_stat [x23]
    add x9, sp, #96
    LOAD_MODE w10, x9               // db_mode
    lsr w11, w10, #3
    and w11, w11, #7                // dg
    and w12, w10, #7                // do_
    ldr w13, [x23, #STAT_GID_OFF]
    ldr w14, [x9, #STAT_GID_OFF]
    cmp w13, w14
    b.ne 31f
    lsl w13, w11, #3
    orr w13, w13, w12               // bound = (dg << 3) | do_
    b 32f
31: and w13, w11, w12
    lsl w14, w13, #3
    add w13, w14, w13               // bound = (dg & do_) * 9
32: and w14, w24, #0077
    bic w14, w14, w13
    cbnz w14, 33f
    ADDR x1, f_ns_bnd
    mov x2, #f_ns_bnd_len
    bl f_copy_n
    b 34f
33: mov x0, #2
    b .Lcns_ret
34: ADDR x1, f_ns_tail_1
    mov x2, #f_ns_tail_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_ns_tail_2
    mov x2, #f_ns_tail_2_len
    bl f_copy_n
.Lcns_mode_done:
    strb wzr, [x0]
    sub x1, x0, x22
    stp x22, x1, [x20]
    str xzr, [x21]
    mov x0, #1
.Lcns_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT * 2)
    ret

// f_wal_is_settled(const STR *canon_db):
// 1 iff WAL has no uncheckpointed frames (no -wal, or wal_size <= 32, or -shm mxFrame == nBackfill), else 0.
f_wal_is_settled:
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: side STR, [sp, #48..147]: 100B shm buf, [sp, #160..]: stat
    mov x19, x0
    ADDR x1, f_suf_wal
    add x2, sp, #32
    bl f_join_suf
    ldr x0, [sp, #32]
    add x1, sp, #160
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 7f                         // no -wal -> settled
    tbnz x0, #63, 8f
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.ls 7f                         // wal_size <= 32 -> settled
#ifdef OS_WIN
    b 8f
#endif
    // wal_size > 32: check -shm mxFrame (off 16) == nBackfill (off 96)
    mov x0, x19
    ADDR x1, f_suf_shm
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #160
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #100
    b.lo 8f
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #48
    mov x2, #100
    bl SYM(sys_read)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cmp x20, #100
    b.lt 8f
    add x9, sp, #48
    ldr w10, [x9, #16]              // mxFrame
    ldr w11, [x9, #96]              // nBackfill
    cmp w10, w11
    cset x0, eq
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// f_check_orphan_no_file_err(const STR *canon_db, STR *out_body, uint64_t *out_create_pfx):
// Missing-DB, no-JSONL sidecar open errors after quarantine_orphaned_sidecars (store.rt::is_unmakeable(false)):
// Regular files readable via O_RDONLY (incl. hard-linked or mode-0444) are quarantined by br and exit 0.
// Only fails on O_RDONLY-unreadable regular files (mode 0000) or -shm dir/fifo.
f_check_orphan_no_file_err:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: path STR, [sp, #64..79]: os STR, [sp, #96..]: stat
    mov x19, x0                     // canon_db
    mov x20, x1                     // out_body
    mov x21, x2                     // out_create_pfx
    str xzr, [x21]
    // 1. Regular -fsqlite-ns-gate / -fsqlite-ns-use unreadable via O_RDONLY -> unable_open(side)
    mov x22, #0
1:  cbz x22, 11f
    ADDR x1, f_suf_ns_use
    b 12f
11: ADDR x1, f_suf_ns_gate
12: mov x0, x19
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 13f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 13f
    ldr x0, [sp, #48]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 14f
    bl SYM(sys_close)
13: add x22, x22, #1
    cmp x22, #2
    b.lo 1b
    b 2f
14: add x0, sp, #48
    mov x1, x20
    bl f_build_unable_open
    mov x0, #1
    b 9f

2:  // 2. 0-byte regular -journal unreadable via O_RDONLY -> I/O error: <os>
    mov x0, x19
    ADDR x1, f_suf_journal
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 3f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 3f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, 3f
    ldr x0, [sp, #48]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 7f
    bl SYM(sys_close)

3:  // 3. -shm dir / fifo / O_RDONLY-unreadable regular file
    mov x0, x19
    ADDR x1, f_suf_shm
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 4f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 61f
    cmp w10, #S_IFIFO
    b.eq 62f
    cmp w10, #S_IFREG
    b.ne 4f
    ldr x0, [sp, #48]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 7f
    bl SYM(sys_close)

4:  // 4. -wal-cert / -wal-cert-head: dir / fifo / unreadable reg / (-wal-cert-head live symlink) -> CREATE TABLE prefix + DATABASE_ERROR
    mov x22, #0
41: cbz x22, 42f
    ADDR x1, f_suf_wal_cert_hd
    b 43f
42: ADDR x1, f_suf_wal_cert
43: mov x0, x19
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 45f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 442f
    cmp w10, #S_IFIFO
    b.eq 443f
    cmp w10, #S_IFLNK
    b.eq 446f
    cmp w10, #S_IFREG
    b.ne 45f
    ldr x0, [sp, #48]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_ACCES
    b.eq 44f
    tbnz x0, #63, 45f
    bl SYM(sys_close)
    b 45f
446: // Symlink: only -wal-cert-head pointing to an existing target fails on no_file
    cbz x22, 45f
    ldr x0, [sp, #48]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 45f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 442f
    cmp w10, #S_IFIFO
    b.eq 444f
    cmp w10, #S_IFREG
    b.ne 45f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 444f
45: add x22, x22, #1
    cmp x22, #2
    b.lo 41b
    b 8f
44: mov x9, #1
    str x9, [x21]
    ADDR x9, f_io_eacces_f
    mov x10, #f_io_eacces_f_len
    stp x9, x10, [x20]
    mov x0, #1
    b 9f
442: mov x9, #2
    str x9, [x21]
    ADDR x9, f_io_isdir
    mov x10, #f_io_isdir_len
    stp x9, x10, [x20]
    mov x0, #1
    b 9f
443: cbnz x22, 444f                 // -wal-cert-head FIFO fails deterministically with invalid size 0
    b 45f                           // -wal-cert FIFO varies in br (group-commit epoch & DDL statement) -> NOT_MINE before writing anything
444: mov x9, #4
    str x9, [x21]
    ADDR x9, f_cert_h_zero
    mov x10, #f_cert_h_zero_len
    stp x9, x10, [x20]
    mov x0, #1
    b 9f

61: ADDR x9, f_io_isdir
    mov x10, #f_io_isdir_len
    stp x9, x10, [x20]
    mov x0, #1
    b 9f
62: ADDR x9, f_io_inval
    mov x10, #f_io_inval_len
    stp x9, x10, [x20]
    mov x0, #1
    b 9f
7:  add x1, sp, #64
    bl SYM(error_os)
    cbnz x0, 8f
    ADDR x0, f_pfx_io_s
    add x1, sp, #64
    mov x2, x20
    bl f_cat_pfx
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// f_check_db_sidecar_io_msg(const STR *canon_db, uint64_t is_write, uint64_t write_only_for_mut, STR *out_body):
// Exact replica of doctordb.rt::check_db_sidecar_io_err (+ missing-DB -shm FIFO invalid arg).
// When write_only_for_mut == 1, skips faults caught by read-only pending-merge inspection (Lane 4).
// Returns 1 (out_body filled) or 0.
f_check_db_sidecar_io_msg:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]: path STR, [sp, #80..95]: os_err STR, [sp, #96..]: stat buf
    mov x19, x0                     // canon_db
    mov x20, x1                     // is_write
    mov x21, x2                     // write_only_for_mut
    mov x22, x3                     // out_body

    // 1. -journal (follow symlinks like fs::metadata)
    mov x0, x19
    ADDR x1, f_suf_journal
    add x2, sp, #64
    bl f_join_suf
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 2f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 11f
    cbnz x21, 2f                    // write_only_for_mut -> Lane 4 catches -journal dir
    b .Lsio_isdir
11: cmp w10, #S_IFREG
    b.ne 2f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 115f                   // 0-byte journal
    cbnz x21, 2f                    // write_only_for_mut -> skip read-only truncated journal
    cmp x10, #8
    b.hs 2f
    // 1..7-byte regular journal: if any byte is nonzero, emit rollback journal truncated magic error
    mov x23, x10                    // jrn_len (1..7)
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    str x0, [sp, #88]
    add x1, sp, #80
    mov x2, x23
    bl SYM(sys_read)
    mov x9, x0                      // nread
    ldr x0, [sp, #88]
    str x9, [sp, #88]
    bl SYM(sys_close)
    ldr x9, [sp, #88]
    cmp x9, x23
    b.ne 2f
    mov x9, #0
    add x10, sp, #80
112: cmp x9, x23
    b.hs 2f
    ldrb w11, [x10, x9]
    cbnz w11, 113f
    add x9, x9, #1
    b 112b
113: mov x0, #(f_jrn_trunc_1_len + 1 + f_jrn_trunc_2_len + 1)
    bl SYM(arena_alloc)
    mov x9, x0
    ADDR x1, f_jrn_trunc_1
    mov x2, #f_jrn_trunc_1_len
    bl f_copy_n
    add w10, w23, #'0'
    strb w10, [x0], #1
    ADDR x1, f_jrn_trunc_2
    mov x2, #f_jrn_trunc_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x9
    stp x9, x1, [x22]
    mov x0, #1
    b .Lsio_ret
115: cbnz x20, 12f
    // Read-only open on 0-byte journal
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    bl SYM(sys_close)
    b 2f
12: // Write mode on 0-byte journal: if write_only_for_mut, ensure O_RDONLY succeeds first!
    cbz x21, 13f
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 2f                // O_RDONLY failed -> Lane 4 catches it
    bl SYM(sys_close)
13: ldr x0, [sp, #64]
    NUMBER w1, (O_RDWR | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    bl SYM(sys_close)

2:  // 2. -shm (skipped when write_only_for_mut == 1, since read-only inspection opens -shm O_RDWR)
    cbnz x21, 3f
    mov x0, x19
    ADDR x1, f_suf_shm
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 3f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq .Lsio_isdir
    cmp w10, #S_IFIFO
    b.eq .Lsio_inval
    cmp w10, #S_IFREG
    b.ne 3f
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    bl SYM(sys_close)

3:  // 3. Write-mode sidecars: -wal, -wal-cert, -wal-cert-head
    cbz x20, .Lsio_none
    mov x0, x19
    ADDR x1, f_suf_wal
    add x2, sp, #64
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 4f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 4f
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    bl SYM(sys_close)

4:  // -wal-cert (S_IFREG only, O_RDWR) and -wal-cert-head (only when WAL is settled & S_IFREG, O_RDONLY)
    // Directories at -wal-cert / -wal-cert-head follow br's recovery/quarantine path, NOT simple DATABASE_ERROR!
    mov x23, #0
41: cbz x23, 42f
    mov x0, x19
    bl f_wal_is_settled
    cbz x0, 45f                     // !settled (e.g. clean DB with active WAL frames) -> br never opens -wal-cert-head
    ADDR x1, f_suf_wal_cert_hd
    b 43f
42: ADDR x1, f_suf_wal_cert
43: mov x0, x19
    add x2, sp, #64
    bl f_join_suf
    ldr x0, [sp, #64]
    add x1, sp, #96
    bl SYM(sys_stat)
    tbnz x0, #63, 45f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 45f
    ldr x0, [sp, #64]
    cbnz x23, 44f
    NUMBER w1, (O_RDWR | O_CLOEXEC)
    b 441f
44: NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
441: mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lsio_os
    bl SYM(sys_close)
45: add x23, x23, #1
    cmp x23, #2
    b.lo 41b
    b .Lsio_none

.Lsio_isdir:
    ADDR x9, f_io_isdir
    mov x10, #f_io_isdir_len
    stp x9, x10, [x22]
    mov x0, #1
    b .Lsio_ret
.Lsio_inval:
    ADDR x9, f_io_inval
    mov x10, #f_io_inval_len
    stp x9, x10, [x22]
    mov x0, #1
    b .Lsio_ret
.Lsio_os:
    add x1, sp, #80
    bl SYM(error_os)
    cbnz x0, .Lsio_none
    ldr x9, [sp, #88]
    add x0, x9, #(f_io_pfx_len + 1)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, f_io_pfx
    mov x2, #f_io_pfx_len
    bl f_copy_n
    ldp x1, x2, [sp, #80]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x23
    stp x23, x1, [x22]
    mov x0, #1
    b .Lsio_ret
.Lsio_none:
    mov x0, #0
.Lsio_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// f_db_ro_inspect_passes_for_sidecar_io(const STR *canon_db):
// Returns 1 if read-only pending-merge inspection will NOT fail on -shm / -journal, else 0.
f_db_ro_inspect_passes_for_sidecar_io:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: path STR, [sp, #64..]: stat buf
    mov x19, x0
    // -shm must be absent or S_IFREG + O_RDWR
    ADDR x1, f_suf_shm
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 1f
    tbnz x0, #63, 8f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    bl SYM(sys_close)
1:  // -journal must be absent or (not dir AND if 0-byte reg then O_RDONLY ok)
    mov x0, x19
    ADDR x1, f_suf_journal
    add x2, sp, #32
    bl f_join_suf
    ldr x0, [sp, #32]
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x9, sp, #64
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 8f
    cmp w10, #S_IFREG
    b.ne 7f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 15f
    cmp x10, #8
    b.hs 7f
    str x10, [sp, #24]
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    str x0, [sp, #56]
    add x1, sp, #48
    ldr x2, [sp, #24]
    bl SYM(sys_read)
    mov x9, x0
    ldr x0, [sp, #56]
    str x9, [sp, #56]
    bl SYM(sys_close)
    ldr x9, [sp, #56]
    ldr x10, [sp, #24]
    cmp x9, x10
    b.ne 8f
    mov x9, #0
    add x11, sp, #48
12: cmp x9, x10
    b.hs 7f
    ldrb w12, [x11, x9]
    cbnz w12, 8f                    // 1..7-byte nonzero -journal fails read-only inspection!
    add x9, x9, #1
    b 12b
15: ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    bl SYM(sys_close)
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// f_emit_recovery_dir_fail(const STR *rec_path, uint64_t saved_out_len):
// Emits br's with_context("Automatic database recovery failed ...", io_error("Permission denied (os error 13)")) via error_put.
f_emit_recovery_dir_fail:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: ctx_msg STR, [sp, #64..79]: quoted_ctx STR, [sp, #80..87]: keys[1], [sp, #88..103]: ctx_json STR
    ldp x19, x20, [x0]              // rec_path.p, .n
    mov x21, x1                     // saved_out_len
    lsl x0, x20, #1
    add x0, x0, #(f_rec_f_1_len + f_rec_f_2_len + f_rec_f_3_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0                     // start (callee-saved across f_copy_n!)
    ADDR x1, f_rec_f_1
    mov x2, #f_rec_f_1_len
    bl f_copy_n
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    ADDR x1, f_rec_f_2
    mov x2, #f_rec_f_2_len
    bl f_copy_n
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    ADDR x1, f_rec_f_3
    mov x2, #f_rec_f_3_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x22
    stp x22, x1, [sp, #48]          // ctx_msg STR
    mov x0, x22
    add x2, sp, #64                 // quoted_ctx STR
    bl SYM(err_jtext)
    ADDR x9, f_k_wrapper_ctx
    str x9, [sp, #80]
    add x0, sp, #80                 // keys
    add x1, sp, #64                 // vals
    mov x2, #1
    add x3, sp, #88                 // ctx_json STR
    bl SYM(err_ctx_object)
    // Build 3-part array in arena (48B)
    mov x0, #48
    bl SYM(arena_alloc)
    mov x19, x0
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x19, #0]
    ADDR x9, f_msg_colon_sp
    mov x10, #f_msg_colon_sp_len
    stp x9, x10, [x19, #16]
    ADDR x9, f_io_eacces_f
    mov x10, #f_io_eacces_f_len
    stp x9, x10, [x19, #32]
    ADDR x0, f_code_io_err
    mov x1, x19
    mov x2, #3
    mov x3, #0
    add x4, sp, #88
    bl SYM(error_put)
    cmp x0, #0
    b.le 8f
    mov x1, x21
    bl SYM(fault_keep)
    mov x0, #1
    b 9f
8:  ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// f_build_unable_open(const STR *path_or_null, STR *out_body):
// If path_or_null == 0: "unable to open database file: '<tmpdir>/beads_mem_<pid>_7.db'"
//   (uses canonicalized $TMPDIR if set & non-empty, else "/tmp")
// Else: "unable to open database file: '<path>'"
f_build_unable_open:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: tdir STR
    mov x19, x0
    mov x20, x1
    cbz x19, 1f
    ldr x9, [x19, #8]
    add x0, x9, #(f_unab_1_len + 4)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_unab_1
    mov x2, #f_unab_1_len
    bl f_copy_n
    ldp x1, x2, [x19]
    bl f_copy_n
    ADDR x1, f_squote_lit
    mov x2, #1
    bl f_copy_n
    b 2f
1:  ADDR x0, f_env_tmpdir
    bl SYM(env_find)
    cbz x0, 11f
    mov x22, x0
    ldrb w9, [x22]
    cbz w9, 11f
    mov x0, x22
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbz x0, #63, 12f
    // Fallback: raw TMPDIR stripped of trailing '/' (keep at least 1 byte)
    mov x0, x22
    bl f_c_len
10: cmp x0, #1
    b.ls 105f
    sub x9, x0, #1
    ldrb w10, [x22, x9]
    CMP_SEP w10
    b.ne 105f
    mov x0, x9
    b 10b
105: stp x22, x0, [sp, #48]
    b 12f
11: ADDR x9, f_tmp_def
    mov x10, #f_tmp_def_len
    stp x9, x10, [sp, #48]
12: bl SYM(sys_getpid)
    mov x19, x0
    ldr x9, [sp, #56]               // tdir.n
    add x0, x9, #(f_unab_1_len + f_unab_mem_m_len + 24 + f_unab_mem_2_len + 4)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_unab_1
    mov x2, #f_unab_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]           // tdir
    // If tdir == "/", omit leading '/' from f_unab_mem_m
    cmp x2, #1
    b.ne 13f
    ldrb w9, [x1]
    CMP_SEP w9
    b.ne 13f
    bl f_copy_n
    ADDR x1, f_unab_mem_m
    add x1, x1, #1
    mov x2, #(f_unab_mem_m_len - 1)
    bl f_copy_n
    b 14f
13: bl f_copy_n
    ADDR x1, f_unab_mem_m
    mov x2, #f_unab_mem_m_len
    bl f_copy_n
14: mov x1, x19
    bl f_put_dec
    ADDR x1, f_unab_mem_2
    mov x2, #f_unab_mem_2_len
    bl f_copy_n
2:  strb wzr, [x0]
    sub x1, x0, x21
    stp x21, x1, [x20]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// f_is_unindexed(const STR *canon_db):
// 1 iff stat(canon_db + "-wal") is S_IFREG with size >= 32 AND lstat(canon_db + "-shm") returns ENOENT.
f_is_unindexed:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47]: side STR, [sp, #48..]: stat
    mov x19, x0
    ADDR x1, f_suf_wal
    add x2, sp, #32
    bl f_join_suf
    ldr x0, [sp, #32]
    add x1, sp, #48
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.lo 8f
    mov x0, x19
    ADDR x1, f_suf_shm
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #48
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// f_is_shm_busy_recovery(const STR *canon_db):
// 1 iff stat(-wal) is S_IFREG >= 32B AND lstat(-shm) is S_IFREG AND
//   (0 < shm_size < 136 OR (shm_size >= 136 && hdr1[0..48] non-blank && (byte[12] > 1 || hdr1 != hdr2 || ver != 3007000))).
f_is_shm_busy_recovery:
#ifdef OS_WIN
    mov x0, #0                      // the engine never reads that file there
    ret
#endif
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: side STR, [sp, #48..143]: 96B shm hdr buf, [sp, #160..]: stat
    mov x19, x0
    ADDR x1, f_suf_wal
    add x2, sp, #32
    bl f_join_suf
    ldr x0, [sp, #32]
    add x1, sp, #160
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.lo 8f
    mov x0, x19
    ADDR x1, f_suf_shm
    add x2, sp, #32
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #160
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 8f                     // 0-byte shm: leave alone
    cmp x10, #96
    b.lo 7f                         // 0 < size < 136 -> BusyRecovery!
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 8f
    mov x19, x0                     // fd
    add x1, sp, #48
    mov x2, #96
    bl SYM(sys_read)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cmp x20, #96
    b.lt 8f
    // Check if hdr1[0..48] is all-zero (blank)
    add x9, sp, #48
    mov x10, #0
    mov x11, #0
1:  ldr x12, [x9, x10]
    orr x11, x11, x12
    add x10, x10, #8
    cmp x10, #48
    b.lo 1b
    cbz x11, 8f                     // blank shm -> NOT BusyRecovery
    // Check byte[12] (isInitialized) <= 1
    ldrb w12, [x9, #12]
    cmp w12, #1
    b.hi 7f
    // Check version u32_le[0..4] == 3007000 (0x002de218)
    ldr w12, [x9]
    movz w13, #0xe218
    movk w13, #0x002d, lsl #16
    cmp w12, w13
    b.ne 7f
    // Check hdr1[0..48] == hdr2[48..96]
    mov x10, #0
2:  ldr x12, [x9, x10]
    add x13, x10, #48
    ldr x14, [x9, x13]
    cmp x12, x14
    b.ne 7f
    add x10, x10, #8
    cmp x10, #48
    b.lo 2b
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret

// f_check_stopped_recovery(const STR *canon_db, const STR *db_cpar, STR *out_outer, STR *out_inner):
// Read-only scan of the 8 recovery sidecars for an unreadable S_IFREG artifact (db_exists == 0 && has_jsonl == 1).
// Returns 1 with out_outer & out_inner filled, or 0.
f_check_stopped_recovery:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: side STR, [sp, #80..95]: rec/os STR, [sp, #96..]: stat
    mov x19, x0                     // canon_db
    mov x20, x1                     // db_cpar
    mov x21, x2                     // out_outer
    mov x22, x3                     // out_inner
    ADDR x23, f_stop_sufs
1:  ldrb w9, [x23]
    cbz w9, 8f
    mov x0, x19
    mov x1, x23
    add x2, sp, #64
    bl f_join_suf
    // Advance x23 past current suffix (save cur in x24 only if needed)
    mov x0, x23
    bl f_c_len
    add x23, x23, x0
    add x23, x23, #1
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 1b
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 1b
    ldr x0, [sp, #64]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 2f
    bl SYM(sys_close)
    b 1b
2:  // Unreadable regular sidecar! Build out_inner = "Failed to open recovery artifact '<side>' for hashing: <os>"
    add x1, sp, #80
    bl SYM(error_os)
    cbnz x0, 8f
    ldr x9, [sp, #72]               // side.n
    ldr x10, [sp, #88]              // os.n
    add x0, x9, x10
    add x0, x0, #(f_stop_in_1_len + f_stop_in_2_len + 2)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_stop_in_1
    mov x2, #f_stop_in_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_stop_in_2
    mov x2, #f_stop_in_2_len
    bl f_copy_n
    ldp x1, x2, [sp, #80]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x22]
    // Build out_outer = f_stop_out_1 + rec + "'"
    mov x0, x20
    ADDR x1, f_name_recovery
    add x2, sp, #80
    bl f_join_c
    ldr x9, [sp, #88]
    add x0, x9, #(f_stop_out_1_len + 3)
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_stop_out_1
    mov x2, #f_stop_out_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #80]
    bl f_copy_n
    ADDR x1, f_squote_lit
    mov x2, #1
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x21]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// f_emit_wrapped_io(const STR *outer, const STR *inner, uint64_t saved_out_len):
// Emits error_put("IO_ERROR", [outer, ": ", inner], 3, NULL, {"wrapper_context": outer}) + fault_keep.
f_emit_wrapped_io:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63]: quoted_ctx STR, [sp, #64]: key ptr, [sp, #72..87]: ctx_json STR
    mov x19, x0                     // outer STR*
    mov x20, x1                     // inner STR*
    mov x21, x2                     // saved_out_len
    ldp x0, x1, [x19]
    add x2, sp, #48
    bl SYM(err_jtext)
    ADDR x9, f_k_wrapper_ctx
    str x9, [sp, #64]
    add x0, sp, #64
    add x1, sp, #48
    mov x2, #1
    add x3, sp, #72
    bl SYM(err_ctx_object)
    mov x0, #48
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    stp x9, x10, [x0, #0]
    ADDR x9, f_msg_colon_sp
    mov x10, #f_msg_colon_sp_len
    stp x9, x10, [x0, #16]
    ldp x9, x10, [x20]
    stp x9, x10, [x0, #32]
    mov x1, x0
    ADDR x0, f_code_io_err
    mov x2, #3
    mov x3, #0
    add x4, sp, #72
    bl SYM(error_put)
    cmp x0, #0
    b.le 8f
    mov x1, x21
    bl SYM(fault_keep)
    mov x0, #1
    b 9f
8:  ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// f_check_nodb_tmpdir(STR *out_body):
// Exact replica of doctordb.rt::diagnose_nodb_tmpdir_err. Returns 1 with out_body for error_database, else 0.
f_check_nodb_tmpdir:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: dir/os STR, [sp, #64..79]: tmp STR, [sp, #80..]: stat
    mov x19, x0                     // out_body
    ADDR x0, f_env_tmpdir
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 2f
1:  ADDR x0, f_tmp_def
2:  mov x20, x0                     // raw dir cstr
    add x1, sp, #80
    bl SYM(sys_stat)
    tbz x0, #63, 3f
    // stat failed -> "I/O error: " + error_os(err)
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 8f
    ADDR x0, f_pfx_io_s
    add x1, sp, #48
    mov x2, x19
    bl f_cat_pfx
    mov x0, #1
    b 9f
3:  add x9, sp, #80
    LOAD_MODE w21, x9
    and w10, w21, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 4f
    ADDR x9, f_io_enotdir
    mov x10, #f_io_enotdir_len
    stp x9, x10, [x19]
    mov x0, #1
    b 9f
4:  bl SYM(sys_geteuid)
    cbz x0, 8f
    tst w21, #S_IWUSR
    b.ne 8f
    // Unwritable TMPDIR directory -> "unable to open database file: '<abs_dir>/beads_mem_<pid>_7.db-fsqlite-ns-gate'"
    mov x0, x20
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbz x0, #63, 5f
    mov x0, x20
    bl f_c_len
    stp x20, x0, [sp, #48]
5:  bl SYM(sys_getpid)
    mov x21, x0
    ldr x9, [sp, #56]
    add x0, x9, #(f_unab_1_len + f_unab_mem_m_len + 24 + f_unab_gate_2_len + 4)
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, f_unab_1
    mov x2, #f_unab_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]
    cmp x2, #1
    b.ne 51f
    ldrb w9, [x1]
    CMP_SEP w9
    b.ne 51f
    bl f_copy_n
    ADDR x1, f_unab_mem_m
    add x1, x1, #1
    mov x2, #(f_unab_mem_m_len - 1)
    bl f_copy_n
    b 52f
51: bl f_copy_n
    ADDR x1, f_unab_mem_m
    mov x2, #f_unab_mem_m_len
    bl f_copy_n
52: mov x1, x21
    bl f_put_dec
    ADDR x1, f_unab_gate_2
    mov x2, #f_unab_gate_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x22
    stp x22, x1, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// f_set_aged_notice(const char *pfx_cstr, const STR *body, SETUP *su):
// Builds "warning: <pfx><body>. This read-only command reads issues.jsonl directly instead (as with --no-db).\n"
// into g_notice, sets F_NO_DB in g_ctx.CTX_FLAGS, and clears SU_HAS_DB & SU_OPENED on su.
f_set_aged_notice:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pfx_cstr
    mov x20, x1                     // body STR*
    mov x21, x2                     // su
    bl f_c_len
    mov x22, x0                     // pfx_len
    ldr x9, [x20, #8]
    add x0, x22, x9
    add x0, x0, #(f_aged_w_1_len + f_aged_w_2_len + 2)
    bl SYM(arena_alloc)
    mov x9, x0
    str x9, [sp, #48]
    ADDR x1, f_aged_w_1
    mov x2, #f_aged_w_1_len
    bl f_copy_n
    mov x1, x19
    mov x2, x22
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    ADDR x1, f_aged_w_2
    mov x2, #f_aged_w_2_len
    bl f_copy_n
    strb wzr, [x0]
    ldr x9, [sp, #48]
    sub x10, x0, x9
    ADDR x11, SYM(g_notice)
    stp x9, x10, [x11]
    ADDR x11, SYM(g_ctx)
    ldr x12, [x11, #CTX_FLAGS]
    orr x12, x12, #F_NO_DB
    str x12, [x11, #CTX_FLAGS]
    str wzr, [x21, #SU_HAS_DB]
    str xzr, [x21, #SU_OPENED]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// f_check_orphaned_sidecar(const STR *canon_db, const STR *db_cpar, STR *out_body):
// Exact replica of conflict.rt::diagnose_orphaned_sidecar when main DB is missing (-wal > 32B or non-reg, -journal > 0B or non-reg).
// Returns 1 (with out_body filled for error_sync_conflict) or 0.
f_check_orphaned_sidecar:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: side STR, [sp, #64..79]: rec STR, [sp, #80..]: stat buf
    mov x19, x0                     // canon_db
    mov x20, x1                     // db_cpar
    mov x21, x2                     // out_body
    mov x22, #0                     // 0=-wal (limit 32), 1=-journal (limit 0)
1:  cbz x22, 11f
    ADDR x1, f_suf_journal
    b 12f
11: ADDR x1, f_suf_wal
12: mov x0, x19
    add x2, sp, #48
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #80
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, 2f
    add x9, sp, #80
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 3f                         // non-regular or symlink -> refused!
    ldr x10, [x9, #STAT_SIZE_OFF]
    mov x11, #32
    cbz x22, 13f
    mov x11, #0
13: cmp x10, x11
    b.hi 3f                         // size > limit -> refused!
2:  add x22, x22, #1
    cmp x22, #2
    b.lo 1b
    mov x0, #0
    b 9f
3:  // Build rec = db_cpar + "/.br_recovery"
    mov x0, x20
    ADDR x1, f_name_recovery
    add x2, sp, #64
    bl f_join_c
    ldr x9, [sp, #56]               // side.n
    ldr x10, [x19, #8]              // canon_db.n
    ldr x11, [sp, #72]              // rec.n
    add x0, x9, x10
    add x0, x0, x11
    add x0, x0, #(f_orp_1_len + f_orp_2_len + f_orp_3_len + f_orp_4_len + 1)
    bl SYM(arena_alloc)
    mov x22, x0                     // start
    ADDR x1, f_orp_1
    mov x2, #f_orp_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]
    bl f_copy_n
    ADDR x1, f_orp_2
    mov x2, #f_orp_2_len
    bl f_copy_n
    ldp x1, x2, [x19]
    bl f_copy_n
    ADDR x1, f_orp_3
    mov x2, #f_orp_3_len
    bl f_copy_n
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    ADDR x1, f_orp_4
    mov x2, #f_orp_4_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x22
    stp x22, x1, [x21]
    mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// f_looks_late(x0 = the command) -> 1 if br opens no database before this reading command, so that it says nothing of a pending merge
f_looks_late:
    cmp x0, #CMD_GATE_LIST
    b.eq 1f
    cmp x0, #CMD_CAPACITY_EXEMPTIONS
    b.eq 1f
    mov x0, #0
    ret
1:  stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(setup_no_auto_import)
    cbnz x0, 2f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
2:  cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #16
    ret

// int64_t file_setup_fault(SETUP *su, int64_t cmd_id, uint64_t ctx_flags, uint64_t extra):
// Read-only lock/folder/DB/sidecar/recovery preflight; if br's exact error & lock-creation sequence is certain,
// acquires/drops only the exact prior locks, emits br's error (and pending-merge warning if any) via fault_keep,
// and returns 1. Otherwise touches NOTHING and returns 0 (caller stays NOT_MINE).
#define FSF_STAT_OFF (400 + H_SIZE)
#define FSF_FRAME    (FSF_STAT_OFF + STAT_STRUCT)
FN(file_setup_fault)
    sub sp, sp, #FSF_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  canon_dir STR
    // [sp, #112..127]: db_cpar STR
    // [sp, #128..143]: db_base STR
    // [sp, #144..159]: jl_cpar STR
    // [sp, #160..175]: jl_base STR
    // [sp, #176..191]: ws_path STR
    // [sp, #192..207]: db_lock STR
    // [sp, #208..223]: jl_lock STR
    // [sp, #224..239]: op_lock STR
    // [sp, #240..255]: tr_path STR
    // [sp, #256..271]: tmp STR (pinned path / sync_path / rec_path)
    // [sp, #272..287]: tmp2 STR (desc / body / err_body)
    // [sp, #288]:      saved out_len
    // [sp, #296]:      sync_mode (bit0=flush, bit1=status, bit2=dry_run, bit3=other, bit4=import)
    // [sp, #304]:      is_write
    // [sp, #312]:      opens_storage
    // [sp, #320]:      db_exists (1 iff lstat(SU_DB) == 0)
    // [sp, #328]:      err_kind u64 (scratch)
    // [sp, #336..351]: canon_db STR
    // [sp, #352..367]: pwarn STR
    // [sp, #368..383]: err_body2 STR
    // [sp, #384]:      is_status_sync (u64)
    // [sp, #392]:      is_mut (u64)
    // [sp, #400..]:    HOLD (H_SIZE = 128), then STAT_STRUCT at FSF_STAT_OFF
    mov x19, x0                     // su
    mov x20, x1                     // cmd_id
    mov x21, x2                     // ctx_flags
    mov x22, x3                     // extra
    cbz x19, .Lfsf_none
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #288]

    // Canonicalize SU_DIR, DB parent/base, JSONL parent/base
    ldr x0, [x19, #SU_DIR]
    cbz x0, .Lfsf_none
    add x1, sp, #96
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lfsf_none

    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #96
    add x3, sp, #112
    add x4, sp, #128
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lfsf_none

    // Build canon_db = db_cpar + "/" + db_base
    add x0, sp, #112
    ldr x1, [sp, #128]
    add x2, sp, #336
    bl f_join_c

    add x0, x19, #SU_JSONL
    mov x1, x19
    add x2, sp, #96
    add x3, sp, #144
    add x4, sp, #160
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lfsf_none

    // Build all 5 lock paths read-only
    add x0, sp, #96
    ADDR x1, f_name_write_lock
    add x2, sp, #176
    bl f_join_c

    mov x0, #0                      // db-write
    add x1, sp, #112
    add x2, sp, #128
    add x3, sp, #192
    bl f_authority_path

    mov x0, #1                      // jsonl-write
    add x1, sp, #144
    add x2, sp, #160
    add x3, sp, #208
    bl f_authority_path

    mov x0, #2                      // openers
    add x1, sp, #112
    add x2, sp, #128
    add x3, sp, #224
    bl f_authority_path

    // Build trans_path from op_lock (strip ".lock", append ".transition.lock")
    ldp x23, x24, [sp, #224]
    cmp x24, #5
    b.lo .Lfsf_none
    sub x24, x24, #5
    add x0, x24, #17
    bl SYM(arena_alloc)
    mov x25, x0
    mov x1, x23
    mov x2, x24
    bl f_copy_n
    ADDR x1, f_suf_trans_lock
    mov x2, #16
    bl f_copy_n
    strb wzr, [x0]
    add x24, x24, #16
    stp x25, x24, [sp, #240]

    // Probe db_exists via lstat(canon_db)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #336]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    cmp x0, #0
    cset x9, eq
    str x9, [sp, #320]              // db_exists

    // Classify command
    mov x0, x20
    bl SYM(setup_cmd_opens_storage)
    ubfx x9, x22, #FSF_OPENS_BIT, #1
    orr x0, x0, x9
    str x0, [sp, #312]              // opens_storage
    mov x0, x20
    bl SYM(setup_cmd_is_write)
    str x0, [sp, #304]              // is_write
    mov x0, #0
    cmp x20, #CMD_SYNC
    b.ne 1f
    bl f_sync_mode
1:  str x0, [sp, #296]              // sync_mode

    // Compute is_status_sync, is_flush_sync (x25), is_import_sync (x27), is_mut
    mov x25, #0                     // is_flush_sync
    mov x26, #0                     // is_status_sync
    mov x27, #0                     // is_import_sync
    cmp x20, #CMD_SYNC
    b.ne 15f
    ldr x9, [sp, #296]
    tst x9, #12                     // --dry-run (4) or other (8)
    b.ne 15f
    cmp x9, #1                      // --flush-only alone
    cset x25, eq
    cmp x9, #2                      // --status alone
    cset x26, eq
    cmp x9, #16                     // --import-only alone
    cset x27, eq
15: str x26, [sp, #384]             // is_status_sync
    ldr x9, [sp, #304]
    orr x9, x9, x25
    orr x9, x9, x27
    str x9, [sp, #392]              // is_mut
    // Command must be opens_storage or flush/status/import sync
    ldr x10, [sp, #312]
    orr x10, x10, x25
    orr x10, x10, x26
    orr x10, x10, x27
    tbnz x22, #6, 152f              // the caller has looked at the mode
    cbz x10, .Lfsf_none
152:

    // ---- Branch D: FSF_DEAD_JSONL (bit 6 = 64: sync --flush-only or --no-db write with dangling issues.jsonl symlink)
    tbz x22, #6, .Lfsf_s
    cmp x20, #CMD_SYNC              // sync --flush-only, --import-only, --merge
    b.eq 160f
    tbz x21, #1, .Lfsf_none         // non-sync: only F_NO_DB writes
    ldr x9, [sp, #392]              // is_mut
    cbz x9, .Lfsf_none
    b 161f
160: tbnz x21, #1, 161f             // with --no-db no database is made
    ldr x9, [sp, #320]              // db_exists
    cbnz x9, 161f
    tbnz x22, #3, 161f              // FSF_DIR_UNWRITABLE -> let 161f emit exact lock open error
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 1605f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
1605: mov x0, x19
    bl SYM(write_make_empty_db)
    cbnz x0, .Lfsf_none
    b 162f
161: ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
162: add x0, sp, #144               // jl_cpar
    ldr x1, [sp, #160]              // jl_base
    add x2, sp, #256
    bl f_join_c
    ldp x0, x1, [sp, #256]
    ADDR x2, f_desc_jsonl_auth
    add x3, sp, #272
    bl f_path_descriptor
    ldr x9, [sp, #280]
    add x0, x9, #(f_jl_uns_1_len + f_jl_uns_2_len + 2)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, f_jl_uns_1
    mov x2, #f_jl_uns_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #272]
    bl f_copy_n
    ADDR x1, f_jl_uns_2
    mov x2, #f_jl_uns_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x23
    stp x23, x1, [sp, #272]
    mov x0, #0
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

    // ---- Branch S: FSF_SHARED (FSQLITE_TRUSTED_UNIX_DATABASE / _GID)
.Lfsf_s:
    tbz x22, #5, .Lfsf_t
    ldr x24, [sp, #392]             // is_mut
    ldr x23, [sp, #320]             // db_exists
    cbz x23, .Lfsf_sh_nodb
    // db_exists == 1: writes wrap unable_open(canon_db) via refuse.S::open_refused; reads emit unable_open (+ pwarn if !F_NO_DB)
    cbz x24, .Lfsf_sh_read
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbz x0, .Lfsf_none
    // Verify beads.db is O_RDWR (if read-only/unreadable, normal db_write_auth applies)
    ldr x0, [sp, #336]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lfsf_none
    bl SYM(sys_close)
    add x0, sp, #336                // canon_db
    add x1, sp, #272
    bl f_build_unable_open
    mov x0, x19
    mov x1, #(REFUSE_KIND_DB | REFUSE_FAULT)
    add x2, sp, #272
    bl SYM(open_refused)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret
.Lfsf_sh_read:
    tbnz x21, #1, .Lfsf_sh_mem_read
    add x0, sp, #336                // canon_db
    add x1, sp, #272
    bl f_build_unable_open
    ADDR x0, f_pfx_db_s
    add x1, sp, #272
    add x2, sp, #352
    bl f_cat_pfx
    mov x0, #4
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
.Lfsf_sh_mem_read:
    mov x0, #0
    add x1, sp, #272
    bl f_build_unable_open
    mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
.Lfsf_sh_nodb:
    // db_exists == 0:
    // - F_NO_DB: use beads_mem_<pid>_7.db; acquire+drop HOLD_TWO iff is_mut != 0; zero locks on read.
    // - !F_NO_DB: all reads & writes acquire+drop HOLD_THREE (if has_jsonl) else HOLD_TWO,
    //   then emit unable_open(canon_db).
    tbnz x21, #1, 001f
002: mov x1, #HOLD_TWO
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 0025f
    mov x1, #HOLD_THREE
0025: mov x0, x19
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    add x0, sp, #336
    b 005f
001: cbz x24, 004f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
004: mov x0, #0
005: add x1, sp, #272
    bl f_build_unable_open
    mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

    // ---- Branch T: F_NO_DB unwritable/missing TMPDIR (doctordb.rt::diagnose_nodb_tmpdir_err)
.Lfsf_t:
    tbz x21, #1, .Lfsf_b0           // only when F_NO_DB
    ldr x9, [sp, #312]              // opens_storage
    cbz x9, .Lfsf_b0
    cmp x20, #CMD_SHOW
    b.eq .Lfsf_b0
    add x0, sp, #272
    bl f_check_nodb_tmpdir
    cbz x0, .Lfsf_b0
    ldr x24, [sp, #392]             // is_mut
    cbz x24, .Lfsf_t_emit
    // Writes check ws & db_lock and acquire+drop HOLD_TWO before TMPDIR error
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
.Lfsf_t_emit: mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

    // ---- Branch 0: FSF_JSONL_EACCES (issues.jsonl is mode 0000, db_exists == 0)
.Lfsf_b0:
    tbz x22, #1, .Lfsf_b1
    ldr x9, [sp, #320]
    cbnz x9, .Lfsf_none
    ldr x9, [sp, #312]              // opens_storage
    cbz x9, .Lfsf_none
    mov x0, x19
    bl f_has_any_db_sidecar
    cbnz x0, .Lfsf_none
    ldr x9, [sp, #304]
    cbnz x9, 01f
    tbnz x21, #1, 04f
01: ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    ldr x0, [sp, #208]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_jl
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
04: add x0, sp, #144
    ldr x1, [sp, #160]
    add x2, sp, #256
    bl f_join_c
    ldp x0, x1, [sp, #256]
    ADDR x2, f_desc_ext_path
    add x3, sp, #272
    bl f_path_descriptor
    ldr x9, [sp, #280]
    add x0, x9, #128
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, f_msg_pinned_1
    mov x2, #f_msg_pinned_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #272]
    bl f_copy_n
    ADDR x1, f_msg_open_perm
    mov x2, #f_msg_open_perm_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x23
    mov x0, x23
    bl SYM(error_config)
    b .Lfsf_keep

    // ---- Branch 1: db_exists == 0 && !F_NO_DB (no DB yet, making DB)
.Lfsf_b1:
    ldr x9, [sp, #320]
    cbnz x9, .Lfsf_b2
    tbnz x21, #1, .Lfsf_none        // F_NO_DB with no DB -> command handles directly
    // 1a. Orphan -wal check_hidden_err (non-reg/hard-link/unreadable -> IO_ERROR, zero locks!)
    add x0, sp, #336
    mov x1, #0                      // db_exists = 0
    mov x2, #0
    add x3, sp, #272
    add x4, sp, #328
    bl f_check_hidden_err
    cbz x0, 10f
    ldr x0, [sp, #328]
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
10: mov x0, x19
    bl f_has_any_db_sidecar
    cbnz x0, .Lfsf_b1_orphan
    // Clean no-sidecar path: ws -> db_lock -> (if jsonl) jl_lock -> openers (+ trans if jsonl) -> .br_recovery -> dir shut
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    ldr w23, [x19, #SU_HAS_JSONL]
    cbz w23, 12f
    ldr x0, [sp, #208]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_jl
12: ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 125f
    mov x24, #0                     // is_transition = 0 (op_lock failed)
    b 13f
125: cbz w23, 14f
    ldr x0, [sp, #240]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 14f
    mov x24, #1                     // is_transition = 1 (tr_path failed)
13: cbnz w23, .Lfsf_fail_reb
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
14: // Check .br_recovery non-dir OR unwritable dir when has_jsonl == 1
    cbz w23, 15f
    add x0, sp, #112                // db_cpar
    bl f_rec_is_non_dir
    cbz x0, 141f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_msg_eexist
    mov x1, #f_msg_eexist_len
    bl SYM(error_io)
    b .Lfsf_keep
141: // Check .br_recovery is unwritable directory (mode 555 / 000)
    add x0, sp, #112
    ADDR x1, f_name_recovery
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    bl f_is_dir_shut
    cbz x0, 15f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    add x0, sp, #256
    ldr x1, [sp, #288]
    bl f_emit_recovery_dir_fail
    b .Lfsf_ret
15: // All locks succeeded (already existed), but folder itself is unwritable (mode 555)
    tbz x22, #3, .Lfsf_none
    bl SYM(sys_geteuid)
    cbz x0, .Lfsf_none
    ADDR x0, f_msg_eacces
    mov x1, #f_msg_eacces_len
    bl SYM(error_io)
    b .Lfsf_keep

.Lfsf_b1_orphan:
    // Orphan sidecars with db_exists == 0 (BOTH with and without JSONL):
    // First check ws_lock & db_lock (matches br's HOLD_TWO before diagnose_orphaned_sidecar!)
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    // Check diagnose_orphaned_sidecar (-wal > 32B/non-reg, -journal > 0B/non-reg) -> HOLD_TWO + Sync conflict
    add x0, sp, #336
    add x1, sp, #112
    add x2, sp, #272
    bl f_check_orphaned_sidecar
    cbz x0, 155f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #3
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
155: // With JSONL: check jl_lock, op_lock, tr_path, .br_recovery, then stopped-recovery unreadable sidecars!
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 158f
    ldr x0, [sp, #208]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_jl
    ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 1555f
    mov x24, #0
    b .Lfsf_fail_reb
1555: ldr x0, [sp, #240]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 157f
    mov x24, #1
    b .Lfsf_fail_reb
157: add x0, sp, #112
    bl f_rec_is_non_dir
    cbz x0, 1571f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_msg_eexist
    mov x1, #f_msg_eexist_len
    bl SYM(error_io)
    b .Lfsf_keep
1571: add x0, sp, #112
    ADDR x1, f_name_recovery
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    bl f_is_dir_shut
    cbz x0, 1572f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    add x0, sp, #256
    ldr x1, [sp, #288]
    bl f_emit_recovery_dir_fail
    b .Lfsf_ret
1572: add x0, sp, #336              // canon_db
    add x1, sp, #112                // db_cpar
    add x2, sp, #272                // out_outer
    add x3, sp, #368                // out_inner
    bl f_check_stopped_recovery
    cbz x0, .Lfsf_none
    // Stopped recovery: HOLD_THREE + leave_stopped_recovery(rec, canon_db) + wrapped IO_ERROR
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    // leave_stopped_recovery: mkdir(.br_recovery, 0755) + create_new(canon_db, 0600)
    ldr x0, [sp, #256]              // rec path
    mov x1, #0777
    bl SYM(sys_mkdir)
    ldr x0, [sp, #336]              // canon_db
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0600
    bl f_open_retry
    tbnz x0, #63, 1573f
    bl SYM(sys_close)
1573: add x0, sp, #272
    add x1, sp, #368
    ldr x2, [sp, #288]
    bl f_emit_wrapped_io
    b .Lfsf_ret

158: // SU_HAS_JSONL == 0 with orphan sidecars
    ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 16f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
16: // Namespace sidecar unsafe (symlink/dir/fifo) -> Sync conflict
    add x0, sp, #336
    add x1, sp, #272
    bl f_check_ns_sidecar_unsafe
    cbz x0, 17f
    mov x0, #3
    str x0, [sp, #328]
    b .Lfsf_b1_orp_emit
17: // Missing DB + no JSONL: quarantine_orphaned_sidecars moves readable regular files (hard-linked/0444);
    // only fail on O_RDONLY-unreadable regular files (mode 0000) or -shm dir/fifo!
    add x0, sp, #336
    add x1, sp, #272
    add x2, sp, #328                // out_create_pfx (1 if -wal-cert* EACCES)
    bl f_check_orphan_no_file_err
    cbz x0, .Lfsf_none
    ldr x24, [sp, #328]             // needs_create_pfx
    mov x9, #4
    str x9, [sp, #328]              // DATABASE_ERROR
    cbz x24, .Lfsf_b1_orp_emit
    ldr x9, [sp, #392]              // is_mut
    cbz x9, 175f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
175: cmp x24, #1
    b.ne 176f
    ADDR x10, f_create_issues_eacces
    mov x11, #f_create_issues_eacces_len
    b 179f
176: ADDR x25, f_ci_err_isdir
    mov x26, #f_ci_err_isdir_len
    cmp x24, #2
    b.eq 177f
    ADDR x25, f_ci_err_hzero
    mov x26, #f_ci_err_hzero_len
177: mov x9, #f_create_issues_pfx_len
    add x0, x26, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x1, f_create_issues_eacces
    mov x2, #f_create_issues_pfx_len
    bl f_copy_n
    mov x1, x25
    mov x2, x26
    bl f_copy_n
    strb wzr, [x0]
    mov x10, x27
    sub x11, x0, x27
179: ADDR x9, SYM(g_ctx)
    stp x10, x11, [x9, #CTX_NOTE]
    mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
.Lfsf_b1_orp_emit:
    ldr x9, [sp, #392]              // is_mut
    cbz x9, 18f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
18: ldr x0, [sp, #328]
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

    // ---- Branch 2: db_exists == 1 (beads.db exists on disk via lstat)
.Lfsf_b2:
    // 2a. Check if canon_db is symlink or non-regular (DB_LEAF_UNSAFE for F_NO_DB writes & sync --status)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #336]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, .Lfsf_none
    add x9, sp, #FSF_STAT_OFF
    LOAD_MODE w23, x9
    and w23, w23, #S_IFMT
    cmp w23, #S_IFREG
    b.eq .Lfsf_b2_reg
    // Non-regular or symlink beads.db!
    tbnz x21, #1, .Lfsf_b2_leaf_nodb
    mov x0, x20
    bl f_looks_late
    cbnz x0, .Lfsf_b2_leaf
    ldr x9, [sp, #384]              // is_status_sync
    cbz x9, .Lfsf_b2_hidden
    // sync --status with symlink/non-reg beads.db -> pwarn + DB_LEAF_UNSAFE (zero locks!)
    ldr x9, [sp, #344]              // canon_db.n
    add x0, x9, #128
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, f_leaf_w_1
    mov x2, #f_leaf_w_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #336]
    bl f_copy_n
    cmp w23, #S_IFLNK
    b.ne 201f
    ADDR x1, f_leaf_w_sym
    mov x2, #f_leaf_w_sym_len
    b 202f
201: ADDR x1, f_leaf_w_nreg
    mov x2, #f_leaf_w_nreg_len
202: bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [sp, #352]         // pwarn STR
    // Build Refusing unsafe configured database leaf <database-authority sha256=...>
    add x0, sp, #336
    ADDR x1, f_role_db_leaf
    ADDR x2, f_desc_db_auth
    mov x3, #0                      // no "path" word
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, .Lfsf_none
    mov x0, #0
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
.Lfsf_b2_leaf_nodb:
    // F_NO_DB with non-reg/symlink beads.db: only mutating writes refuse with DB_LEAF_UNSAFE (zero locks!)
    ldr x9, [sp, #392]              // is_mut
    cbz x9, .Lfsf_none
.Lfsf_b2_leaf:
    add x0, sp, #336
    ADDR x1, f_role_db_leaf
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, .Lfsf_none
    mov x0, #0
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

.Lfsf_b2_reg:
.Lfsf_b2_hidden:
    // 2b. check_hidden_err when !F_NO_DB && !observational_startup:
    //     sync --status and fixed read-only fast-open (FSF_AFTER_MAKES_DB + FSF_FIXED_RO + !FSF_FAST_OPEN_DIS + !is_mut + reg DB)
    //     follow -wal symlinks (br main.rs:124 skips schema_migration symlink checks under observational_startup).
    tbnz x21, #1, 20f
    ldr x9, [sp, #384]              // is_status_sync
    cbnz x9, 20f
    cmp w23, #S_IFREG
    b.ne 19f
    ldr x9, [sp, #392]              // is_mut
    cbnz x9, 19f
    tbz x22, #4, 19f                // FSF_AFTER_MAKES_DB
    tbz x22, #7, 19f                // FSF_FIXED_RO
    tbz x22, #0, 20f                // !FSF_FAST_OPEN_DIS -> observational_startup!
19: ADDR x9, SYM(g_rc_watched)      // recover.S has looked at them, for a command that only looks: they are for others to read
    ldr x9, [x9]
    cbnz x9, 20f
    add x0, sp, #336
    mov x1, #1                      // db_exists = 1
    mov x2, #1                      // check_main = 1
    add x3, sp, #272
    add x4, sp, #328
    bl f_check_hidden_err
    cbz x0, 20f
    ldr x0, [sp, #328]
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

20: ldr x24, [sp, #392]             // is_mut (is_write || is_flush_sync || is_import_sync)
    cbz x24, .Lfsf_b2_read

    // ---- Sub-branch 2A: mutating write / sync --flush-only / sync --import-only beside existing DB
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    // Check DB write authority (mode 0444 / 0000 beads.db -> HOLD_TWO + CONFIG_ERROR, both !F_NO_DB & F_NO_DB!)
    add x0, sp, #336
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 205f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #0
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
205: // Check NS_SIDECAR_UNSAFE: SQLite magic -> open_refused (both !F_NO_DB & F_NO_DB); non-SQLite !F_NO_DB -> plain Sync conflict
    add x0, sp, #336
    add x1, sp, #272
    bl f_check_ns_sidecar_unsafe
    cbz x0, 206f
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbz x0, 2051f
    mov x0, x19
    mov x1, #(REFUSE_KIND_CONFLICT | REFUSE_FAULT)
    add x2, sp, #272
    bl SYM(open_refused)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret
2051: tbnz x21, #1, .Lfsf_none      // F_NO_DB with non-SQLite DB classifies Absent
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #3
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
206: // Check NS_SIDECAR_REFUSED (kind==0 -> OURS with HOLD_TWO; kind==4 + SQLite magic -> open_refused)
    add x0, sp, #336
    add x1, sp, #272
    add x2, sp, #328
    bl f_check_ns_sidecar_err
    cbz x0, 2065f
    cmp x0, #2
    b.eq 2062f
    ldr x9, [sp, #328]
    cbz x9, 2061f
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbz x0, .Lfsf_none
    mov x0, x19
    mov x1, #(REFUSE_KIND_DB | REFUSE_FAULT)
    add x2, sp, #272
    bl SYM(open_refused)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret
2062: mov x0, #1                     // not ported
    b .Lfsf_ret
2061: mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #0
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2065: // Non-SQLite writable main DB + committed WAL (>32B) on !F_NO_DB -> wal_check_no_header;
    // SQLite main DB with nlink != 1 or -fsqlite-ns-use > 40 -> open_refused(unable_open(canon_db))
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbnz x0, 2067f
    tbnz x21, #1, 207f
    mov x0, x19
    bl SYM(wal_check_no_header)
    cbz x0, 207f
    mov x0, #1
    b .Lfsf_ret
2067: mov x0, #AT_FDCWD
    ldr x1, [sp, #336]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, 207f
    add x9, sp, #FSF_STAT_OFF
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.eq 20672f
    ldp x0, x1, [sp, #336]
    bl SYM(recover_ours)
    cbz x0, 2068f                   // the engine's files name another database
    tbnz x21, #1, 20672f            // --no-db only looks into it
    add x0, sp, #336
    ADDR x1, f_suf_ns_use
    add x2, sp, #256
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #256]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, 207f              // no record: the engine makes one, and writes
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    cmp x0, #19
    b.ne .Lfsf_none                 // an older one br makes anew: not ported for one with other names
    mov x0, x19                     // one: it finds that out only when it writes
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    add x0, sp, #336
    b 005b
20672:
    add x0, sp, #336
    ADDR x1, f_suf_ns_use
    add x2, sp, #256
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #256]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, 207f
    add x9, sp, #FSF_STAT_OFF
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 207f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.ls 207f
2068: add x0, sp, #336
    bl f_gate_gone
    cbnz x0, .Lfsf_none
    add x0, sp, #336
    add x1, sp, #272
    bl f_build_unable_open
    mov x0, x19
    mov x1, #(REFUSE_KIND_DB | REFUSE_FAULT)
    add x2, sp, #272
    bl SYM(open_refused)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret
207: // Remaining write checks require clean ns sidecars & valid SQLite header (nlink==1, -ns-use <= 40B)
    mov x0, x19
    bl f_ns_sidecars_clean
    cbz x0, .Lfsf_none
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    tbnz x0, #63, .Lfsf_none
    cmp x0, #19
    b.eq 22f
    b.hi .Lfsf_none
    // Aged DB (ver < 19) write rebuild (!F_NO_DB only, and WAL keeps version == main_v)
    tbnz x21, #1, .Lfsf_none
    mov x1, x0                      // main_v
    mov x0, x19
    bl f_wal_ok_for_ver
    cbz x0, .Lfsf_none
    ldr w23, [x19, #SU_HAS_JSONL]
    cbz w23, 212f
    ldr x0, [sp, #208]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_jl
212: ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 2125f
    mov x24, #0
    b 213f
2125: cbz w23, 214f
    ldr x0, [sp, #240]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 214f
    mov x24, #1
213: cbnz w23, .Lfsf_fail_reb
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
214: cbz w23, .Lfsf_none
    add x0, sp, #112                // db_cpar
    bl f_rec_is_non_dir
    cbz x0, 215f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_msg_eexist
    mov x1, #f_msg_eexist_len
    bl SYM(error_io)
    b .Lfsf_keep
215: // Aged DB write with unwritable .br_recovery/ -> HOLD_THREE + plain IO_ERROR Permission denied
    add x0, sp, #112
    ADDR x1, f_name_recovery
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    bl f_is_dir_shut
    cbz x0, .Lfsf_none
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_msg_eacces
    mov x1, #f_msg_eacces_len
    bl SYM(error_io)
    b .Lfsf_keep

22: // ver == 19 write / sync --flush-only / sync --import-only
    ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 225f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
225: // DB sidecar IO on !F_NO_DB: if read-only inspection fails (-journal dir/0B-EACCES/1..7B-nonzero, -shm EACCES/dir/FIFO),
    // emit via open_refused(REFUSE_KIND_DB | REFUSE_FAULT); else check write-only sidecars!
    tbnz x21, #1, 23f
    add x0, sp, #336
    bl f_db_ro_inspect_passes_for_sidecar_io
    cbnz x0, 226f
    add x0, sp, #336
    mov x1, #0                      // is_write = 0
    mov x2, #0                      // write_only_for_mut = 0
    add x3, sp, #272
    bl f_check_db_sidecar_io_msg
    cbz x0, 23f
    mov x0, x19
    mov x1, #(REFUSE_KIND_DB | REFUSE_FAULT)
    add x2, sp, #272
    bl SYM(open_refused)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbz x10, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret
226: add x0, sp, #336
    mov x1, #1                      // is_write = 1
    mov x2, #1                      // write_only_for_mut = 1
    add x3, sp, #272
    bl f_check_db_sidecar_io_msg
    cbz x0, 23f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
23: cbnz x25, 231f                  // sync --flush-only checks jsonl_lock up front
    cbnz x27, .Lfsf_none            // sync --import-only done
    // Write command beside v19 DB (!F_NO_DB): if .sync.lock is broken and DB needs auto-import, fail on .sync.lock
    tbnz x21, #1, .Lfsf_none
    add x0, sp, #96
    ADDR x1, f_name_sync_lock
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    mov x1, #1                      // allow_symlink = 1
    bl f_probe_lock_ro
    cbz x0, .Lfsf_none
    mov x0, x19
    bl f_db_clean_for_auto_import
    cbnz x0, .Lfsf_fail_sync
    b .Lfsf_none
231: ldr x0, [sp, #208]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_jl
    b .Lfsf_none

    // ---- Sub-branch 2B: read command / sync --status beside existing DB (!F_NO_DB)
.Lfsf_b2_read:
    tbnz x21, #1, .Lfsf_none
    // 2B.1: Unreadable beads.db (mode 0000) -> pwarn(database changed...) + (ws || db_lock || db_write_auth)
    ldr x0, [sp, #336]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbz x0, #63, 250f
    // Build pwarn = "Sync conflict: database changed before its no-follow schema-preflight handle could be opened: <os>"
    add x1, sp, #256
    bl SYM(error_os)
    cbnz x0, .Lfsf_none
    ldr x9, [sp, #264]
    add x0, x9, #(f_ro_chg_1_len + 1)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, f_ro_chg_1
    mov x2, #f_ro_chg_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #256]
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x23
    stp x23, x1, [sp, #352]         // pwarn STR
    b .Lfsf_read_auth_chain
250: bl SYM(sys_close)

    // 2B.2: NS_SIDECAR_UNSAFE (symlink/dir/fifo) -> pwarn + Sync conflict
    add x0, sp, #336
    add x1, sp, #272
    bl f_check_ns_sidecar_unsafe
    cbz x0, 251f
    ADDR x0, f_pfx_sc_s
    add x1, sp, #272
    add x2, sp, #352
    bl f_cat_pfx
    mov x0, #3
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

251: // 2B.3: NS_SIDECAR_REFUSED / NS_UNABLE_OPEN
    add x0, sp, #336
    add x1, sp, #272
    add x2, sp, #328
    bl f_check_ns_sidecar_err
    cbz x0, 252f
    cmp x0, #2
    b.eq 2062b
    ldr x9, [sp, #328]
    ADDR x0, f_pfx_cfg_s
    cbz x9, 2511f
    ADDR x0, f_pfx_db_s
2511: add x1, sp, #272
    add x2, sp, #352                // pwarn = ns_err
    bl f_cat_pfx
    // If beads.db itself also cannot be opened O_RDWR (db_list_mode_all_read): emit ws || db_lock || db_write_auth with pwarn!
    ldr x0, [sp, #336]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, .Lfsf_read_auth_chain
    bl SYM(sys_close)
    ldr x0, [sp, #328]
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

252: // 2B.3b: Non-SQLite writable main DB beside committed WAL frames (>32B):
    // br runs preflight_effective_schema_before_writable_open (wal.S::w_refuse_no_header, SYNC_CONFLICT)
    // BEFORE DatabaseOpenerLease (2B.5) and BEFORE Connection::open nlink/ns-use (2B.4)!
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbnz x0, 2520f
    add x0, sp, #336
    ADDR x1, f_suf_wal
    add x2, sp, #256
    bl f_join_suf
    ldr x0, [sp, #256]
    add x1, sp, #FSF_STAT_OFF
    bl SYM(sys_stat)
    tbnz x0, #63, 2520f
    add x9, sp, #FSF_STAT_OFF
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 2520f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #32
    b.ls 2520f
    ldr x0, [sp, #336]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 2520f
    bl SYM(sys_close)
    mov x0, x19
    bl SYM(wal_check_no_header)
    cbz x0, .Lfsf_none
    mov x0, #1
    b .Lfsf_ret

2520: // 2B.4: beads.db nlink != 1 OR -fsqlite-ns-use size > 40 -> pwarn + unable_open(canon_db)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #336]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, .Lfsf_none
    add x9, sp, #FSF_STAT_OFF
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.eq 25201f
    ldp x0, x1, [sp, #336]
    bl SYM(recover_ours)
    cbz x0, 2521f
25201:
    add x0, sp, #336
    ADDR x1, f_suf_ns_use
    add x2, sp, #256
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #256]
    add x2, sp, #FSF_STAT_OFF
    bl SYM(sys_statat)
    tbnz x0, #63, 253f
    add x9, sp, #FSF_STAT_OFF
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 253f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.ls 253f
2521: add x0, sp, #336
    bl f_gate_gone
    cbnz x0, .Lfsf_none
    add x0, sp, #336
    add x1, sp, #272
    bl f_build_unable_open
    ADDR x0, f_pfx_db_s
    add x1, sp, #272
    add x2, sp, #352
    bl f_cat_pfx
    mov x0, #4
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

253: // br takes no locks of its own accord for gate and capacity. Without an automatic import it doesn't look for a merge before them, and they
    // take the two locks, then the lease
    mov x0, x20
    bl f_looks_late
    cbz x0, 2530f
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    cmp x0, #19
    b.ne 2530f
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    ldr x0, [sp, #224]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 254f
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_SH)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
2530: // 2B.5: Opener lease error on read (db_list_openers_*, setup_*_mode_folder_read_db, sync_status_lock_openers_*)
    add x0, sp, #224                // op_lock
    ADDR x1, f_role_openers
    mov x2, #0
    mov x3, #1                      // has_path_word = 1
    add x4, sp, #272                // op_body
    bl f_check_lock_err_msg
    cbz x0, 254f
    ADDR x0, f_pfx_cfg_s
    add x1, sp, #272
    add x2, sp, #352                // pwarn = "Configuration error: " + op_body
    bl f_cat_pfx
    mov x0, x19
    add x1, sp, #368
    bl f_ns_loose                   // which br looks at before it asks for the lease
    cbz x0, 25305f
    ADDR x0, f_pfx_sc_s
    add x1, sp, #368
    add x2, sp, #352
    bl f_cat_pfx
25305:
    // If ws_lock ALSO fails (mode_folder_read_db): emit ws_err with op_err as pwarn!
    add x0, sp, #176
    ADDR x1, f_role_workspace
    mov x2, #0
    mov x3, #1
    add x4, sp, #368                // ws_body
    bl f_check_lock_err_msg
    cbz x0, 2531f
    mov x0, #0
    add x1, sp, #368
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2531: // Then the database's own lock, before the lease is asked for again
    add x0, sp, #192
    ADDR x1, f_role_db
    ADDR x2, f_desc_db_auth
    mov x3, #1
    add x4, sp, #368
    bl f_check_lock_err_msg
    cbz x0, 2533f
    mov x0, x19                     // br has made .write.lock by then
    mov x1, #HOLD_WRITE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, #0
    add x1, sp, #368
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2533: // Only op_lock failed: if sync --status, acquire+drop HOLD_TWO first!
    ldr x9, [sp, #384]              // is_status_sync
    cbnz x9, 25315f
    // Non-sync read beside aged DB (ver < 19) with JSONL: route to 256: for aged-DB ws/db/fallback checks!
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    cmp x0, #19
    b.eq 25315f                     // it asks for the lease again behind these two
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 2532f
    tbnz x0, #63, 2532f
    cmp x0, #19
    b.hs 2532f
    mov x1, x0
    mov x0, x19
    bl f_wal_ok_for_ver
    cbnz x0, 256f
    b 2532f
25315: mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    mov x0, x19                     // the database itself comes before the lease
    add x1, sp, #368
    bl SYM(file_check_db_lock_err)
    cbz x0, 2532f
    mov x0, #0
    add x1, sp, #368
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2532: mov x0, #0
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

254: // 2B.6: Read-mode DB sidecar IO (-journal dir/0B-ro/1..7B-nonzero, -shm rw) -> pwarn + Database error (HOLD_TWO on sync --status)
    add x0, sp, #336
    mov x1, #0                      // is_write = 0
    mov x2, #0
    add x3, sp, #272
    bl f_check_db_sidecar_io_msg
    cbz x0, 255f
    ldr x9, [sp, #384]              // is_status_sync
    cbz x9, 2541f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
2541: ADDR x0, f_pfx_db_s
    add x1, sp, #272
    add x2, sp, #352
    bl f_cat_pfx
    mov x0, #4
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

255: // 2B.7: Non-SQLite header + unwritable beads.db (db_list_text_read) -> pwarn(schema_unknown) + auth chain
    ldr x0, [x19, #SU_DB]
    bl f_has_sqlite_magic
    cbnz x0, 256f
    ldr x0, [sp, #336]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbz x0, #63, 2551f
    ldr x9, [sp, #344]
    add x0, x9, #(f_sch_unk_1_len + f_sch_unk_2_len + 1)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x1, f_sch_unk_1
    mov x2, #f_sch_unk_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #336]
    bl f_copy_n
    ADDR x1, f_sch_unk_2
    mov x2, #f_sch_unk_2_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x23
    stp x23, x1, [sp, #352]
    b .Lfsf_read_auth_chain
2551: bl SYM(sys_close)
    b .Lfsf_none

256: // 2B.8: Valid SQLite header -> check user_version
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    tbnz x0, #63, .Lfsf_none
    cmp x0, #19
    b.eq 26f
    b.hi .Lfsf_none
    // Aged DB (ver < 19) read: ws || db_lock || db_write_auth fail with exit 7 (no pwarn!),
    // then (for non-observational reads with JSONL) broken jl_lock/op_lock/tr_path/.br_recovery
    // emit warning in g_notice and fall back to --no-db (return 2).
    ldr x9, [sp, #384]              // is_status_sync
    cbnz x9, .Lfsf_none
    mov x1, x0                      // main_v
    mov x0, x19
    bl f_wal_ok_for_ver
    cbz x0, .Lfsf_none
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    add x0, sp, #336
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 257f
    stp xzr, xzr, [sp, #352]        // no pwarn
    b .Lfsf_read_auth_touch_db
257: // Aged-DB read fallback to --no-db (exit 0 + warning on stderr via g_notice):
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .Lfsf_none
    // Skip if observational_startup (FSF_FIXED_RO bit 7 set && FSF_FAST_OPEN_DIS bit 0 clear)
    tbz x22, #7, 2571f
    tbz x22, #0, .Lfsf_none
2571: // 1. jl_lock broken -> HOLD_TWO + warning(Config: jl_err) + fallback
    add x0, sp, #208
    ADDR x1, f_role_jsonl
    ADDR x2, f_desc_jsonl_auth
    mov x3, #1
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 2572f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_pfx_cfg_s
    b .Lfsf_aged_fb
2572: // 2. op_lock broken -> HOLD_THREE + stage 0B .rebuild-failed + warning(Config: op_err) + fallback
    add x0, sp, #224
    ADDR x1, f_role_openers
    mov x2, #0
    mov x3, #1
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 2573f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    mov x0, x19
    add x1, sp, #112                // db_cpar
    add x2, sp, #128                // db_base
    add x3, sp, #224                // op_lock
    mov x4, #0                      // is_transition = 0
    bl f_stage_rebuild_failed
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x0, f_pfx_cfg_s
    b .Lfsf_aged_fb
2573: // 3. tr_path broken -> HOLD_THREE + stage rebuilt DB .rebuild-failed (+ op_lock) + warning(WAL checkpoint skipped) + fallback
    ldr x0, [sp, #240]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 2574f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    mov x0, x19
    add x1, sp, #112                // db_cpar
    add x2, sp, #128                // db_base
    add x3, sp, #224                // op_lock
    mov x4, #1                      // is_transition = 1
    bl f_stage_rebuild_failed
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x9, f_msg_wal_skip
    mov x10, #f_msg_wal_skip_len
    stp x9, x10, [sp, #272]
    ADDR x0, f_pfx_cfg_s
    b .Lfsf_aged_fb
2574: // 4. .br_recovery non-dir -> HOLD_THREE + warning(I/O: File exists) + fallback
    add x0, sp, #112
    bl f_rec_is_non_dir
    cbz x0, 2575f
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x9, f_msg_eexist
    mov x10, #f_msg_eexist_len
    stp x9, x10, [sp, #272]
    ADDR x0, f_pfx_io_s
    b .Lfsf_aged_fb
2575: // 5. .br_recovery unwritable dir -> HOLD_THREE + warning(I/O: Permission denied) + fallback
    add x0, sp, #112
    ADDR x1, f_name_recovery
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    bl f_is_dir_shut
    cbz x0, .Lfsf_none
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x9, f_msg_eacces
    mov x10, #f_msg_eacces_len
    stp x9, x10, [sp, #272]
    ADDR x0, f_pfx_io_s
.Lfsf_aged_fb:
    add x1, sp, #272
    mov x2, x19
    bl f_set_aged_notice
    mov x0, #2
    b .Lfsf_ret

26: // ver == 19 read: unindexed (sync --status or fixed-ro), shm busy_recovery (sync --status), fast-open disabled, or auto-import
    tbz x22, #8, 2600f              // FSF_LOCKS: it takes the locks of a command that writes
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 2598f
    mov x0, x19
    bl SYM(file_lease_left)
    b .Lfsf_fail_ws
2598: ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbz x0, 2600f
    mov x0, x19
    bl SYM(file_lease_left)
    b .Lfsf_fail_db
2600:
    // 26a. Unindexed (-wal >= 32B, no -shm) with valid v19 WAL:
    add x0, sp, #336
    bl f_is_unindexed
    cbz x0, 2602f
    ldp x0, x1, [sp, #336]
    bl SYM(recover_ours)            // it reads the WAL without its index then
    cbnz x0, 2602f
    mov x0, x19
    mov x1, #19
    bl f_wal_ok_for_ver
    cbz x0, 2602f
    ldr x9, [sp, #384]              // is_status_sync
    cbnz x9, 2601f
    tbz x22, #7, 2602f              // FSF_FIXED_RO (--no-auto-import && --no-auto-flush)
    tbnz x22, #0, 2602f             // BR_DISABLE_READ_ONLY_FAST_OPEN=1 clears observational_startup for non-sync reads
    b 26015f
2601: mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
26015: add x0, sp, #336
    add x1, sp, #272
    bl f_build_unable_open
    ADDR x0, f_pfx_db_s
    add x1, sp, #272
    add x2, sp, #352
    bl f_cat_pfx
    mov x0, #4
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2602: // 26b. sync --status with broken/mismatched -shm -> HOLD_TWO + pwarn + error_database_busy_recovery
    ldr x9, [sp, #384]
    cbz x9, 2605f
    add x0, sp, #336
    bl f_is_shm_busy_recovery
    cbz x0, 2605f
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    add x0, sp, #400
    bl SYM(hold_drop)
    ADDR x9, f_pw_busy_s
    mov x10, #f_pw_busy_s_len
    stp x9, x10, [sp, #352]
    mov x0, #5
    mov x1, #0
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret
2605: tbz x22, #0, 261f               // FSF_FAST_OPEN_DIS
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    add x0, sp, #336
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 261f
    stp xzr, xzr, [sp, #352]
    b .Lfsf_read_auth_touch_db
261: ldr x9, [sp, #384]              // is_status_sync
    cbnz x9, .Lfsf_none
    bl SYM(autosync_due)            // the others never take .sync.lock
    cbz x0, .Lfsf_none
    mov x0, x19
    bl f_db_clean_for_auto_import
    cbz x0, .Lfsf_none
    ldr x0, [sp, #176]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_ws
    ldr x0, [sp, #192]
    mov x1, #0
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_db
    add x0, sp, #336
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 262f
    stp xzr, xzr, [sp, #352]
    b .Lfsf_read_auth_touch_db
262: add x0, sp, #96
    ADDR x1, f_name_sync_lock
    add x2, sp, #256
    bl f_join_c
    ldr x0, [sp, #256]
    mov x1, #1                      // allow_symlink = 1
    bl f_probe_lock_ro
    cbnz x0, .Lfsf_fail_sync
    // Write-mode sidecar IO during auto-import (-wal read-only, -wal-cert unreadable, etc.)
    add x0, sp, #336
    mov x1, #1
    mov x2, #0
    add x3, sp, #272
    bl f_check_db_sidecar_io_msg
    cbz x0, .Lfsf_none
    mov x0, #4
    add x1, sp, #272
    mov x2, #0
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

// Shared helper: emit (ws || db_lock || db_write_auth) with pwarn at [sp, #352..367]
.Lfsf_read_auth_chain:
    add x0, sp, #176
    ADDR x1, f_role_workspace
    mov x2, #0
    mov x3, #1
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbnz x0, .Lfsf_read_auth_emit
    add x0, sp, #192
    ADDR x1, f_role_db
    ADDR x2, f_desc_db_auth
    mov x3, #1
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, 291f
    // Create .write.lock before failing on db_lock
    mov x0, x19
    mov x1, #HOLD_WRITE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
    b .Lfsf_read_auth_emit
291: add x0, sp, #336
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #272
    bl f_check_lock_err_msg
    cbz x0, .Lfsf_none
.Lfsf_read_auth_touch_db:
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_restore_none
    add x0, sp, #400
    bl SYM(hold_drop)
.Lfsf_read_auth_emit:
    mov x0, #0
    add x1, sp, #272
    add x2, sp, #352
    ldr x3, [sp, #288]
    bl f_emit_br_err
    b .Lfsf_ret

.Lfsf_fail_ws:
    mov x0, x19
    mov x1, #HOLD_WRITE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
.Lfsf_fail_db:
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
.Lfsf_fail_reb:
    // Failed JSONL rebuild (op_lock if x24==0, tr_path if x24==1):
    // Take HOLD_THREE, stage .br_recovery/<db>.<stamp>.rebuild-failed (and op_lock when tr_path failed),
    // then fail via HOLD_OPENERS_EX | HOLD_ADD (emits exact error & drops HOLD_THREE).
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    cbnz x0, .Lfsf_from_hold_rc
    mov x0, x19
    add x1, sp, #112                // db_cpar
    add x2, sp, #128                // db_base
    add x3, sp, #224                // op_lock
    mov x4, x24                     // is_transition (0 or 1)
    bl f_stage_rebuild_failed
    mov x0, x19
    mov x1, #(HOLD_OPENERS_EX | HOLD_ADD)
    add x2, sp, #400
    mov x3, #1                      // req_trans = 1
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc

.Lfsf_fail_jl:
    mov x0, x19
    mov x1, #HOLD_THREE
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
    b .Lfsf_from_hold_rc
.Lfsf_fail_sync:
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_SYNC)
    add x2, sp, #400
    mov x3, #0
    bl f_hold_take_impl
.Lfsf_from_hold_rc:
    cmp x0, #0
    b.gt .Lfsf_keep
    b.eq 91f
    b .Lfsf_restore_none
91: // Unexpected success (race) -> drop hold and stay NOT_MINE
    add x0, sp, #400
    bl SYM(hold_drop)
    b .Lfsf_restore_none
.Lfsf_keep:
    ldr x1, [sp, #288]
    bl SYM(fault_keep)
    mov x0, #1
    b .Lfsf_ret
.Lfsf_restore_none:
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #288]
    str x10, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
.Lfsf_none:
    mov x0, #0
.Lfsf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #FSF_FRAME
    ret
END(file_setup_fault)

// f_fsync_dir_c(const char *dir): best-effort directory fsync
f_fsync_dir_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 9f
    mov x19, x0
    bl f_fsync_retry
    mov x0, x19
    bl SYM(sys_close)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t file_quarantine_orphans(const SETUP *setup):
// Implements br src/config/mod.rs::quarantine_orphaned_sidecars when beads.db is absent (no-JSONL path):
// moves all readable regular orphan sidecars (among the 8 DB sidecar suffixes) into
// <db_parent>/.br_recovery/<db_base><suf>.<stamp>.orphaned-sidecar without overwriting.
// Returns 0 on success (or best-effort no-op when unreadable/no regular orphans), -1 if .br_recovery blocks quarantine of a non-migration sidecar.
#define FQO_FRAME (240 + STAT_STRUCT)
FN(file_quarantine_orphans)
    sub sp, sp, #FQO_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  parent STR (NUL-terminated copy)
    // [sp, #112..127]: base STR
    // [sp, #128..143]: rec STR
    // [sp, #144..159]: src STR
    // [sp, #160..175]: dst STR
    // [sp, #176..191]: DATE (16B)
    // [sp, #192..223]: stamp[25] + pad
    // [sp, #240..]:    STAT_STRUCT
    mov x19, x0                     // setup
    cbz x19, .Lfqo_ok
    ldp x0, x1, [x19, #SU_DB]
    cbz x0, .Lfqo_ok
    cbz x1, .Lfqo_ok
    // Must only run when main DB does not exist (lstat == ENOENT)
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne .Lfqo_ok

    // Pass 1: inspect all 8 suffixes -> reg_mask (x21), any_unreadable (x22)
    mov x21, #0                     // bitmask of regular orphans (bits 0..7)
    mov x22, #0                     // 1 if any regular orphan is unreadable via O_RDONLY
    ADDR x23, f_sidecar_sufs
    mov x24, #0                     // index 0..7
1:  ldrb w9, [x23]
    cbz w9, 2f
    add x0, x19, #SU_DB
    mov x1, x23
    add x2, sp, #144
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #144]
    add x2, sp, #240
    bl SYM(sys_statat)
    tbnz x0, #63, 15f
    add x9, sp, #240
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 15f
    mov x9, #1
    lsl x9, x9, x24
    orr x21, x21, x9
    ldr x0, [sp, #144]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbz x0, #63, 12f
    mov x22, #1
    b 15f
12: bl SYM(sys_close)
15: ldrb w9, [x23], #1
    cbnz w9, 15b
    add x24, x24, #1
    b 1b

2:  cbz x21, .Lfqo_ok               // no regular orphan sidecars -> leave .br_recovery untouched

    // Split SU_DB into NUL-terminated parent and base
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #96
    add x3, sp, #112
    bl f_split_path
    ldp x25, x26, [sp, #96]
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x27, x0
    mov x1, x25
    mov x2, x26
    bl f_copy_n
    strb wzr, [x0]
    stp x27, x26, [sp, #96]

    // Build rec = parent + "/.br_recovery" and create_dir_all
    add x0, sp, #96
    ADDR x1, f_name_recovery
    add x2, sp, #128
    bl f_join_c
    ldr x0, [sp, #128]
    mov x1, #0777
    bl SYM(sys_mkdir)
    // Verify rec is a directory
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #240
    bl SYM(sys_statat)
    tbnz x0, #63, .Lfqo_rec_blocked
    add x9, sp, #240
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne .Lfqo_rec_blocked

    // If any regular orphan was unreadable, br created .br_recovery and rolled back the whole batch -> return 0
    cbnz x22, .Lfqo_ok

    // Format timestamp stamp[25]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [sp, #176]
    str w11, [sp, #184]
    cbnz x10, 3f
    add x0, sp, #176
    bl SYM(sys_clock)
3:  add x0, sp, #176
    add x1, sp, #192
    bl SYM(stamp_text)

    // Pass 2: rename each regular orphan to <rec>/<base><suf>.<stamp>.orphaned-sidecar
    ADDR x23, f_sidecar_sufs
    mov x24, #0
    mov x28, #0                     // moved count
4:  ldrb w9, [x23]
    cbz w9, 6f
    lsr x9, x21, x24
    tbz x9, #0, 5f
    add x0, x19, #SU_DB
    mov x1, x23
    add x2, sp, #144
    bl f_join_suf
    mov x0, x23
    bl f_c_len
    mov x25, x0                     // suf_len
    ldr x9, [sp, #136]              // rec.n
    ldr x10, [sp, #120]             // base.n
    add x0, x9, x10
    add x0, x0, x25
    add x0, x0, #64
    bl SYM(arena_alloc)
    mov x26, x0                     // dst_p
    ldp x1, x2, [sp, #128]          // rec
    bl f_copy_n
    mov w9, #SEP
    strb w9, [x0], #1
    ldp x1, x2, [sp, #112]          // base
    bl f_copy_n
    mov x1, x23
    mov x2, x25
    bl f_copy_n
    mov w9, #'.'
    strb w9, [x0], #1
    add x1, sp, #192
    mov x2, #25
    bl f_copy_n
    ADDR x1, f_suf_orp_sc
    bl f_copy_c
    // Do not overwrite an existing recovery artifact
    mov x0, #AT_FDCWD
    mov x1, x26
    add x2, sp, #240
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 5f
    ldr x0, [sp, #144]
    mov x1, x26
    bl SYM(sys_rename)
    tbnz x0, #63, 5f
    add x28, x28, #1
5:  ldrb w9, [x23], #1
    cbnz w9, 5b
    add x24, x24, #1
    b 4b

6:  cbz x28, .Lfqo_ok
    ldr x0, [sp, #128]
    bl f_fsync_dir_c
    ldr x0, [sp, #96]
    bl f_fsync_dir_c
.Lfqo_ok:
    mov x0, #0
    b .Lfqo_ret
.Lfqo_rec_blocked:
    // If only .fsqlite-migration-state (bit 7) was present, br still succeeds; otherwise return -1 so caller stays NOT_MINE
    cmp x21, #128
    b.eq .Lfqo_ok
    mov x0, #-1
.Lfqo_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #FQO_FRAME
    ret
END(file_quarantine_orphans)

// f_is_below(const STR *path, const STR *folder) -> 1 if the path is the folder, or lies in it
.p2align 2
f_is_below:
    ldp x9, x10, [x0]
    ldp x11, x12, [x1]
    cmp x10, x12
    b.lo 8f
    mov x13, #0
1:  cmp x13, x12
    b.hs 2f
    ldrb w14, [x9, x13]
    ldrb w16, [x11, x13]
    cmp w14, w16
    b.ne 8f
    add x13, x13, #1
    b 1b
2:  cmp x10, x12
    b.eq 7f
    ldrb w14, [x9, x12]
    CMP_SEP w14
    b.ne 8f
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// int64_t file_dead_link_out(const SETUP *setup, STR out[2]): is issues.jsonl a link that leads nowhere, and out of the folder `.beads`? 0 no. Else bits:
// 1 the path in the link, taken as it is, lies outside (out[0]); 2 the same path without its `.` and `..` does (out[1]);
// 4 the first isn't sure, since it's spelled with `//` or `/./`. `br` asks for the one in `sync`, and for the other everywhere
//   x19 setup  x20 out  x21 bits  x22 the link's text
FN(file_dead_link_out)
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] canonical folder  [sp, #64] the file's folder  [sp, #80] its name  [sp, #128] stat
    mov x19, x0
    mov x20, x1
    mov x21, #0
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    cbz x1, 9f
    add x2, sp, #128
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #128
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 9f
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #128
    bl SYM(sys_stat)
    tbz x0, #63, 9f
    ldr x0, [x19, #SU_DIR]
    cbz x0, 9f
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbnz x0, #63, 9f
    add x0, x19, #SU_JSONL
    mov x1, x19
    add x2, sp, #48
    add x3, sp, #64
    add x4, sp, #80
    bl f_canon_parent_and_base
    tbnz x0, #63, 9f
    add x0, sp, #64
    add x1, sp, #48
    bl f_is_below
    cbz x0, 9f                      // a file elsewhere has other rules
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x0
    ldr x0, [x19, #SU_JSONL]
    mov x2, #4095
    bl SYM(sys_readlink)
    cmp x0, #0
    b.le 9f
    strb wzr, [x22, x0]
    stp x22, x0, [x20]
    ldrb w9, [x22]
    CMP_ABS x22, w9
    b.eq 2f
    add x0, sp, #64
    mov x1, x22
    mov x2, x20
    bl f_join_c
2:  mov x0, x20
    add x1, x20, #16
    bl SYM(path_lexical)
    cbz x0, 3f
    ldp x9, x10, [x20]
    stp x9, x10, [x20, #16]
3:  mov x0, x20
    add x1, sp, #48
    bl f_is_below
    cbnz x0, 5f
    mov x21, #1
    ldp x9, x10, [x20]
    mov x11, #1
4:  cmp x11, x10
    b.hs 5f
    sub x12, x11, #1
    ldrb w12, [x9, x12]
    ldrb w13, [x9, x11]
    add x11, x11, #1
    CMP_SEP w12
    b.ne 4b
    CMP_SEP w13
    b.eq 45f
    cmp w13, #'.'
    b.ne 4b
    cmp x11, x10
    b.hs 45f
    ldrb w13, [x9, x11]
    CMP_SEP w13
    b.ne 4b
45: orr x21, x21, #4
5:  add x0, x20, #16
    add x1, sp, #48
    bl f_is_below
    cbnz x0, 9f
    orr x21, x21, #2
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret
END(file_dead_link_out)

// uint64_t file_jsonl_homeless(const SETUP *setup): 1 if the folder of issues.jsonl isn't there
FN(file_jsonl_homeless)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #SU_JSONL]
1:  cbz x20, 8f
    sub x20, x20, #1
    ldrb w9, [x19, x20]
    CMP_SEP w9
    b.ne 1b
    cbz x20, 8f
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x1, x19
    mov x19, x0
    mov x2, x20
    bl f_copy_n
    mov x0, #AT_FDCWD
    mov x1, x19
    add x2, sp, #32
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(file_jsonl_homeless)

// int64_t file_make_jsonl_folder(const SETUP *setup): makes the folder of issues.jsonl, and those above it, where they aren't there: 0, or what the system says
FN(file_make_jsonl_folder)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x21, x20, [x0, #SU_JSONL]
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x19, x0
    mov x1, x21
    mov x2, x20
    bl f_copy_n
    mov x22, #0                     // where a name ends
    mov x21, #0                     // what the last one gave
1:  add x22, x22, #1
    cmp x22, x20
    b.hs 7f
    ldrb w9, [x19, x22]
    CMP_SEP w9
    b.ne 1b
    strb wzr, [x19, x22]
    mov x0, x19
    mov x1, #0777
    bl SYM(sys_mkdir)
    mov x21, x0
    mov w9, #SEP
    strb w9, [x19, x22]
    b 1b
7:  cmn x21, #E_EXIST
    csel x21, xzr, x21, eq
    mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(file_make_jsonl_folder)

// f_folder_unlisted(x0 = const STR * of the folder of issues.jsonl, x1 = const STR * of its name there, x2 = STR *out) -> 1 and what `br` says if this folder can't be opened to be
// read, or 0. It holds on to that folder before it takes the file's lock; whoever may only go through it reads the file all the same
f_folder_unlisted:
#ifdef OS_WIN
    mov x0, #0
    ret
#else
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19]
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 1f
    cmn x0, #E_ACCES
    b.ne 2f
    mov x0, x19
    ldr x1, [x20]
    add x2, sp, #48
    bl f_join_c
    ldp x0, x1, [sp, #48]
    ADDR x2, f_desc_ext_path
    add x3, sp, #48
    bl f_path_descriptor
    ldr x9, [sp, #56]
    add x0, x9, #128
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x1, f_msg_trav_par
    mov x2, #f_msg_trav_par_len
    bl f_copy_n
    ldp x1, x2, [sp, #48]
    bl f_copy_n
    ADDR x1, f_msg_open_perm
    mov x2, #f_msg_open_perm_len
    bl f_copy_n
    strb wzr, [x0]
    sub x1, x0, x19
    stp x19, x1, [x21]
    mov x0, #1
    b 3f
1:  bl SYM(sys_close)
2:  mov x0, #0
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
#endif

// int64_t file_check_jsonl_lock_err(const SETUP *setup, STR *out_msg):
// Checks JSONL authority leaf (non-reg/symlink) then .br-jsonl-write-<hash>.lock without modifying disk.
// Matches beads_rust v0.7.6 blocking_jsonl_family_write_lock_with_timeout (src/sync/mod.rs:1655).
// Returns 1 with out_msg = "Configuration error: <lock/leaf error>" if unsafe/unwritable, else 0.
FN(file_check_jsonl_lock_err)
    sub sp, sp, #(160 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:  canon_beads STR
    // [sp, #64..79]:  jl_cpar STR
    // [sp, #80..95]:  jl_base STR
    // [sp, #96..111]: jl_lock / full_jsonl STR
    // [sp, #112..127]: err_body / desc STR
    // [sp, #128..143]: body_out STR
    // [sp, #160..]:   STAT_STRUCT
    mov x19, x0                     // su
    mov x20, x1                     // out_msg
    cbz x19, 8f
    bl SYM(setup_export_refused)    // `br` looks at its place before it takes a lock
    cbnz x0, 9f
    ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    add x0, x19, #SU_JSONL
    mov x1, x19
    add x2, sp, #48
    add x3, sp, #64
    add x4, sp, #80
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    // 0. Its folder has to be one that can be listed
    add x0, sp, #64
    add x1, sp, #80
    add x2, sp, #128
    bl f_folder_unlisted
    cbz x0, 17f
    ADDR x0, f_pfx_cfg_s
    add x1, sp, #128
    mov x2, x20
    bl f_cat_pfx
    mov x0, #1
    b 9f
17: // 1. Check JSONL authority leaf first (lstat(SU_JSONL): symlink or non-regular file -> Refusing unsafe JSONL authority leaf ...)
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    add x2, sp, #160
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #160
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 2f
    add x0, sp, #64                 // jl_cpar
    ldr x1, [sp, #80]               // jl_base
    add x2, sp, #96                 // full_jsonl STR
    bl f_join_c
    mov x0, x19
    add x1, sp, #112
    bl SYM(file_dead_link_out)
    tbz x0, #1, 1f
    ldr x9, [sp, #104]
    ldr x10, [sp, #136]
    add x0, x9, x10
    add x0, x0, #(f_jl_out_1_len + f_jl_out_2_len + 2)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_jl_out_1
    mov x2, #f_jl_out_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #96]
    bl f_copy_n
    ADDR x1, f_jl_out_2
    mov x2, #f_jl_out_2_len
    bl f_copy_n
    ldp x1, x2, [sp, #128]
    bl f_copy_n
    mov w9, #39
    strb w9, [x0], #1
    b 15f
1:  ldp x0, x1, [sp, #96]
    ADDR x2, f_desc_jsonl_auth
    add x3, sp, #112                // desc STR
    bl f_path_descriptor
    ldr x9, [sp, #120]              // desc.n
    add x0, x9, #(f_jl_uns_1_len + f_jl_uns_2_len + 2)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, f_jl_uns_1
    mov x2, #f_jl_uns_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #112]
    bl f_copy_n
    ADDR x1, f_jl_uns_2
    mov x2, #f_jl_uns_2_len
    bl f_copy_n
15: strb wzr, [x0]
    sub x1, x0, x21
    stp x21, x1, [sp, #128]
    ADDR x0, f_pfx_cfg_s
    add x1, sp, #128
    mov x2, x20
    bl f_cat_pfx
    mov x0, #1
    b 9f
2:  // 2. Check .br-jsonl-write-<hash>.lock
    mov x0, #1                      // jsonl-write authority
    add x1, sp, #64
    add x2, sp, #80
    add x3, sp, #96
    bl f_authority_path
    add x0, sp, #96
    ADDR x1, f_role_jsonl
    ADDR x2, f_desc_jsonl_auth
    mov x3, #1                      // has_path_word = 1
    add x4, sp, #112
    bl f_check_lock_err_msg
    cbz x0, 8f
    ADDR x0, f_pfx_cfg_s
    add x1, sp, #112
    mov x2, x20
    bl f_cat_pfx
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(160 + STAT_STRUCT)
    ret
END(file_check_jsonl_lock_err)

// int64_t file_odd_db_says(const SETUP *setup, STR *out): 1 with the engine's words ("Sync conflict: Cannot inspect ..") if there is something else than a plain
// file where the database should be; else 0. It changes nothing
FN(file_odd_db_says)
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR of the tracker's folder. [sp, #48]: STR of the database's. [sp, #64]: STR of its name. [sp, #80]: STR of its whole path. [sp, #96]: stat
    mov x19, x0
    mov x20, x1
    ldr x1, [x19, #SU_DB]
    cbz x1, 8f
    mov x0, #AT_FDCWD
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    cbnz x0, 1f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 8f
1:  ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    add x0, sp, #48
    ldr x1, [sp, #64]
    add x2, sp, #80
    bl f_join_c
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #96
    bl SYM(sys_statat)
    cbnz x0, 8f
    ldr x0, [sp, #88]
    add x0, x0, #128
    bl SYM(arena_alloc)
    str x0, [x20]
    ADDR x1, f_leaf_w_1
    mov x2, #f_leaf_w_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #80]
    bl f_copy_n
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.ne 2f
    ADDR x1, f_leaf_w_sym
    mov x2, #f_leaf_w_sym_len
    b 3f
2:  ADDR x1, f_leaf_w_nreg
    mov x2, #f_leaf_w_nreg_len
3:  bl f_copy_n
    strb wzr, [x0]
    ldr x9, [x20]
    sub x9, x0, x9
    str x9, [x20, #8]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret
END(file_odd_db_says)

// int64_t file_check_db_leaf_err(const SETUP *setup, STR *out_msg): 1 with the words behind "Configuration error: " if there is something else than a plain
// file where the database should be, which br looks at before it takes a lock; else 0. It changes nothing
FN(file_check_db_leaf_err)
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR of the tracker's folder. [sp, #48]: STR of the database's. [sp, #64]: STR of its name. [sp, #80]: STR of its whole path. [sp, #96]: stat
    mov x19, x0
    mov x20, x1
    ldr x1, [x19, #SU_DB]
    cbz x1, 8f
    mov x0, #AT_FDCWD
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    cbnz x0, 1f
    add x9, sp, #96
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.eq 8f
1:  ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    add x0, sp, #48
    ldr x1, [sp, #64]
    add x2, sp, #80
    bl f_join_c
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #96
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x0, sp, #80
    ADDR x1, f_role_db_leaf
    ADDR x2, f_desc_db_auth
    mov x3, #0
    mov x4, x20
    bl f_check_lock_err_msg
    b 9f
2:  add x1, sp, #48                 // it can't be looked at
    bl SYM(error_os)
    cbnz x0, 8f
    ldp x0, x1, [sp, #80]
    ADDR x2, f_desc_db_auth
    add x3, sp, #64
    bl f_path_descriptor
    ADDR x0, f_msg_colon
    add x1, sp, #48
    add x2, sp, #48
    bl f_cat_pfx
    ldr x0, [sp, #64]
    add x1, sp, #48
    add x2, sp, #48
    bl f_cat_pfx
    ADDR x0, f_msg_leaf_shut
    add x1, sp, #48
    mov x2, x20
    bl f_cat_pfx
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret
END(file_check_db_leaf_err)
RODATA
f_msg_colon:        .asciz ": "
f_msg_leaf_shut:    .asciz "Could not inspect configured database leaf "
TEXT

// int64_t file_check_db_lock_err(const SETUP *setup, STR *out_msg): 1 with the words behind "Configuration error: " if br can't lock the database file
// itself, which it opens for that behind the two locks beside it; else 0, also where there is none. It changes nothing
FN(file_check_db_lock_err)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR of the tracker's folder. [sp, #48]: STR of the database's. [sp, #64]: STR of its name. [sp, #80]: STR of its whole path
    mov x19, x0
    mov x20, x1
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    add x0, sp, #48
    ldr x1, [sp, #64]
    add x2, sp, #80
    bl f_join_c
    add x0, sp, #80
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    mov x4, x20
    bl f_check_lock_err_msg
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(file_check_db_lock_err)

BSS_SYM(g_write_locks, 8, 3)        // how many HOLDs of this process have .write.lock
// int64_t file_db_shut(const SETUP *setup, STR *out_msg): 1 with the words behind "Configuration error: " if beads.db is a plain file that can't be opened to be
// written, else 0. br opens it so together with its locks, also for a command that then changes nothing. Asks only SU_DIR and SU_DB
//   x19 setup  x20 out_msg  [sp, #32] stat
FN(file_db_shut)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x1, [x19, #SU_DB]
    cbz x1, 8f
    mov x0, #AT_FDCWD
    add x2, sp, #32
    bl SYM(sys_statat)
    cbnz x0, 8f
    add x9, sp, #32
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 8f
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [x0, #SU_DIR]
    ldp x9, x10, [x19, #SU_DB]
    stp x9, x10, [x0, #SU_DB]
    mov w9, #1
    str w9, [x0, #SU_HAS_DB]
    mov x1, x20
    bl SYM(file_check_db_lock_err)
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(file_db_shut)

// int64_t file_db_unreadable(const SETUP *setup, STR *out_msg): 1 if beads.db is there and may not be read, with the engine's words for it
// ("Sync conflict: database changed before ..") in *out_msg, if that isn't 0; else 0
//   x19 the words  x20 out_msg  [sp, #32] STR
FN(file_db_unreadable)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    ldr x0, [x0, #SU_DB]
    cbz x0, 8f
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_ACCES
    b.ne 7f
    cbz x20, 1f
    add x1, sp, #32
    bl SYM(error_os)
    cbnz x0, 8f
    ldr x9, [sp, #40]
    add x0, x9, #(f_ro_chg_1_len + 1)
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x1, f_ro_chg_1
    mov x2, #f_ro_chg_1_len
    bl f_copy_n
    ldp x1, x2, [sp, #32]
    bl f_copy_n
    strb wzr, [x0]
    sub x9, x0, x19
    stp x19, x9, [x20]
1:  mov x0, #1
    b 9f
7:  tbnz x0, #63, 8f
    bl SYM(sys_close)
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(file_db_unreadable)

// uint64_t file_beside_shut(const SETUP *setup): 1 if the database has a -wal and a -shm that may not be written, or a -wal that may not and is shorter
// than its header, or not even readable: the engine can't open it then, not even to read. An index alone doesn't matter
//   x19 the path with room behind it  x20 where the name's end is written  [sp, #32] the header
FN(file_beside_shut)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #SU_DB]
    cbz x19, 8f
    add x0, x20, #8
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x20
    mov x19, x0
    bl f_copy_n
    mov x20, x0
    ADDR x1, f_suf_wal
    mov x2, #5                      // with its NUL
    bl f_copy_n
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_ACCES
    b.ne 2f
    mov x0, x19                     // .. that one may only be read
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    tbnz x0, #63, 7f
    str x0, [sp, #32]
    add x1, sp, #40
    mov x2, #16
    bl SYM(sys_read)
    cmp x0, #16
    b.ne 6f
    ldr x0, [sp, #32]
    add x1, sp, #40
    mov x2, #16
    bl SYM(sys_read)
    cmp x0, #16
    b.ne 6f
    ldr x0, [sp, #32]
2:  tbnz x0, #63, 8f
    bl SYM(sys_close)
    mov x0, x20
    ADDR x1, f_suf_shm
    mov x2, #5
    bl f_copy_n
    mov x0, x19
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl f_open_retry
    cmn x0, #E_ACCES
    b.eq 7f
    tbnz x0, #63, 8f
    bl SYM(sys_close)
8:  mov x0, #0
    b 9f
6:  ldr x0, [sp, #32]
    bl SYM(sys_close)
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(file_beside_shut)

// int64_t file_db_passed(SETUP *setup): for info and where, without --no-db. 1 if beads.db is there and may not be read: br has said so in a warning, and goes on
// without its rows. Then SU_HAS_DB is 1. Else 0, or NOT_MINE
FN(file_db_passed)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x1, sp, #32
    bl SYM(file_db_unreadable)
    cbz x0, 9f
    mov w9, #1
    str w9, [x19, #SU_HAS_DB]
    mov x0, x19
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
    add x2, sp, #32
    bl SYM(open_refused)
    cmp x0, #0
    mov x9, #NOT_MINE
    mov x0, #1
    csel x0, x0, x9, eq
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(file_db_passed)

BSS_SYM(g_dir_shut, 8, 3)           // 1: the command goes on in a folder that nobody may write in
BSS_SYM(g_waited, 16, 3)            // STR: the lock that this command has waited for in vain

// f_lock_err(x0 = const SETUP *setup, x1 = 0 .write.lock, 1 the database's, 2 the lease of those that have it open, x2 = STR *out_msg):
// 1 with the words behind "Configuration error: " if br can't have this lock, else 0; -1 where that isn't known. It changes nothing
f_lock_err:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR of the tracker's folder. [sp, #64]: STR of the database's. [sp, #80]: STR of its name. [sp, #96]: STR of the lock
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #48
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    cbnz x20, 1f
    add x0, sp, #48
    ADDR x1, f_name_write_lock
    add x2, sp, #96
    bl f_join_c
    add x0, sp, #96
    ADDR x1, f_role_workspace
    mov x2, #0
    b 3f
1:  add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #48
    add x3, sp, #64
    add x4, sp, #80
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    mov x0, #0
    mov x9, #2
    cmp x20, #1
    csel x0, x0, x9, eq
    add x1, sp, #64
    add x2, sp, #80
    add x3, sp, #96
    bl f_authority_path
    add x0, sp, #96
    ADDR x1, f_role_db
    ADDR x2, f_desc_db_auth
    cmp x20, #1
    b.eq 3f
    ADDR x1, f_role_openers
    mov x2, #0
3:  mov x3, #1
    mov x4, x21
    bl f_check_lock_err_msg
    b 9f
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// f_beside(x0 = const STR *db, x1 = suffix): 1 if there is such a file, else 0
f_beside:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x2, sp, #16
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #32
    bl SYM(sys_statat)
    cmp x0, #0
    cset x0, eq
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// f_owner_shut(x0 = const STR *db, x1 = suffix): 1 if there is such a file, it is ours, and its mode doesn't let us read and write it, else 0
f_owner_shut:
    mov x2, #0600
// f_owner_lacks(x0 = const STR *db, x1 = suffix, x2 = 0400, 0200 or both): 1 if there is such a file, it is ours, and its mode doesn't give us all of these, else 0
f_owner_lacks:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x2, [sp, #32]
    add x2, sp, #16
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #48
    bl SYM(sys_statat)
    cbnz x0, 8f
    bl SYM(sys_geteuid)
    cbz x0, 8f                      // root may
    add x9, sp, #48
    ldr w10, [x9, #STAT_UID_OFF]
    cmp w10, w0
    b.ne 8f
    LOAD_MODE w10, x9
    mvn w10, w10
    ldr x9, [sp, #32]
    tst w10, w9
    b.eq 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// f_engine_one(x0 = const STR *db, x1 = suffix): 0 if nothing is wrong with that file, 1 if we may only read it, 2 if we may not read it
f_engine_one:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x2, #0400
    bl f_owner_lacks
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    mov x2, #0200
    bl f_owner_lacks
    b 9f
2:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// f_engine_words(x0 = const SETUP *, x1 = suffix, x2 = STR *said): what the engine says of its file that it can't have. 0, or not if the whole path isn't known
f_engine_words:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR of the database's whole path. [sp, #48]: STR of the one beside it
    mov x19, x1
    mov x20, x2
    add x1, sp, #32
    bl f_db_place
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    add x2, sp, #48
    bl f_join_suf
    ADDR x0, f_eng_cant_open
    add x1, sp, #48
    add x2, sp, #32
    bl f_cat_pfx
    add x0, sp, #32
    ADDR x1, f_eng_quote
    mov x2, x20
    bl f_join_suf
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t file_engine_loose(const SETUP *setup, STR *said): 1 with the words behind "Database error: " if the engine's gate or the file of those who use it is more
// open than the database: whoever doesn't set that right first can't open it. 0 if not, NOT_MINE if the whole path isn't known
FN(file_engine_loose)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x0, #SU_DB
    bl SYM(ddb_ns_loose)
    cbz x0, 9f
    ADDR x1, f_suf_ns_gate
    ADDR x9, f_suf_ns_use
    cmp x0, #1
    csel x1, x1, x9, eq
    mov x0, x19
    mov x2, x20
    bl f_engine_words
    cbnz x0, 8f
    mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(file_engine_loose)

// int64_t file_engine_shut(const SETUP *setup, STR *said): may br's engine have its files beside the database? 0: yes. 1: it may only read one of them, but the index
// of the WAL: that is enough for whoever only looks. 2 with the words behind "Database error: ": it can't open the database. 3: it can't, or not as usual, and what
// br says then isn't known (more than one of them, another schema, no lease)
FN(file_engine_shut)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #80]: suffix of the engine's file that is shut, or 0
    mov x19, x0
    mov x20, x1
    mov x21, #0
    str xzr, [sp, #80]
    bl SYM(file_lease_refused)
    cbz x0, 1f
    cmp x0, #3
    b.ne 7f
    mov x21, #2                     // the index of the WAL
1:  add x0, x19, #SU_DB
    ADDR x1, f_suf_wal
    bl f_engine_one
    cbz x0, 2f
    cbnz x21, 7f
    mov x21, x0
2:  add x0, x19, #SU_DB
    ADDR x1, f_suf_ns_gate
    bl f_engine_one
    cbz x0, 3f
    cbnz x21, 7f
    mov x21, x0
    ADDR x9, f_suf_ns_gate
    str x9, [sp, #80]
3:  add x0, x19, #SU_DB
    ADDR x1, f_suf_ns_use
    bl f_engine_one
    cbz x0, 4f
    cbnz x21, 7f
    mov x21, x0
    ADDR x9, f_suf_ns_use
    str x9, [sp, #80]
4:  cbz x21, 8f
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    cmp x0, #19
    b.ne 7f
    cmp x21, #2
    b.ne 8f
    ADDR x9, f_io_eacces_f
    mov x10, #f_io_eacces_f_len
    stp x9, x10, [x20]
    ldr x1, [sp, #80]
    cbz x1, 8f
    mov x0, x19
    mov x2, x20
    bl f_engine_words
    cbnz x0, 7f
8:  mov x0, x21
    b 9f
7:  mov x0, #3
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(file_engine_shut)

// int64_t file_shut_reads(const SETUP *setup, uint64_t locks): 1 if a command that writes nothing goes on in this folder though nobody may write in it: all files
// are there that br would make. locks: the command takes the locks of one that writes, and then the engine makes its own files, too. Else 0
FN(file_shut_reads)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR, the words that nobody needs here
    mov x19, x0
    mov x20, x1
    bl SYM(sys_geteuid)
    cbz x0, 8f                      // root may write everywhere
    mov x0, x19
    mov x1, #2
    add x2, sp, #32
    bl f_lock_err
    cbnz x0, 8f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_wal
    bl f_beside
    cbz x0, 1f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_shm
    bl f_beside
    cbz x0, 8f
    cbz x20, 7f
    mov x0, x19
    mov x1, #0
    add x2, sp, #32
    bl f_lock_err
    cbnz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl f_lock_err
    cbnz x0, 8f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_ns_gate
    bl f_beside
    cbz x0, 8f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_ns_use
    bl f_beside
    cbz x0, 8f
    b 7f
1:  cbnz x20, 8f
7:  ADDR x9, SYM(g_dir_shut)
    mov x0, #1
    str x0, [x9]
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(file_shut_reads)

// int64_t file_is_shut(void): 1 if this command reads in a folder that nobody may write in. Whatever would change something there isn't ported
FN(file_is_shut)
    ADDR x9, SYM(g_dir_shut)
    ldr x0, [x9]
    ret
END(file_is_shut)

// f_db_place(x0 = const SETUP *setup, x1 = STR *out): 0 with the whole path of the database, its folder's links followed, else -1
f_db_place:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR of the tracker's folder. [sp, #48]: STR of the database's. [sp, #64]: STR of its name
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DIR]
    cbz x0, 8f
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, 8f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, 8f
    add x0, sp, #48
    ldr x1, [sp, #64]
    mov x2, x20
    bl f_join_c
    mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t file_leaf_refused(const STR *folder, const STR *db, STR *said): 1 with br's whole message if a link, a folder or the like stands in the database's
// place, else 0. br looks at this before it touches a lock
FN(file_leaf_refused)
    sub sp, sp, #(48 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    // [sp, #32]: STR, the words. [sp, #48]: SETUP, of which two are asked
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #(48 + SU_DIR)]
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #(48 + SU_DB)]
    add x0, sp, #48
    add x1, sp, #32
    bl SYM(file_check_db_leaf_err)
    cbz x0, 9f
    ADDR x0, f_pfx_cfg_s
    add x1, sp, #32
    mov x2, x19
    bl f_cat_pfx
    mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE)
    ret
END(file_leaf_refused)

// int64_t file_family_refused(const STR *folder, const STR *db, STR *said): 1 with br's whole message if it can't have the lock of this database, 2 if it has
// that one and can't open the database itself to write, else 0
FN(file_family_refused)
    sub sp, sp, #(48 + SU_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    mov x20, #1
    // [sp, #32]: STR, the words. [sp, #48]: SETUP, of which two are asked
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #(48 + SU_DIR)]
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #(48 + SU_DB)]
    add x0, sp, #48
    mov x1, #1
    add x2, sp, #32
    bl f_lock_err
    cmp x0, #1
    b.eq 1f
    add x0, sp, #48                 // then the database itself, if there is one
    add x1, sp, #32
    bl f_db_place
    cbnz x0, 8f
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #(48 + SU_SIZE)
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    mov x20, #2
    add x0, sp, #32
    ADDR x1, f_role_db_auth
    ADDR x2, f_desc_db_auth
    mov x3, #0
    add x4, sp, #48
    bl f_check_lock_err_msg
    cbz x0, 8f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #32]
1:  ADDR x0, f_pfx_cfg_s
    add x1, sp, #32
    mov x2, x19
    bl f_cat_pfx
    mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE + STAT_STRUCT)
    ret
END(file_family_refused)

// f_ns_loose(const SETUP *setup, STR *words) -> 1 with br's words if a database of version 19 has a namespace sidecar that more people may read than itself; else 0
.p2align 2
f_ns_loose:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DB]
    cbz x0, 8f
    bl f_db_header_version
    cmp x0, #19
    b.ne 8f
    add x0, x19, #SU_DB
    mov x1, x20
    bl SYM(wal_loose)
    cmp x0, #1
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t file_unread(SETUP *setup): for info, where and config, which look into a database only if nothing stands in the way. 1: something does, the warning is
// out, and nothing in there may be read; 0 go on; NOT_MINE
FN(file_unread)
    sub sp, sp, #(48 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR  [sp, #48]: HOLD
    mov x19, x0
    add x1, sp, #32
    bl f_ns_loose                   // with those br asks for no lock, and reads nothing
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
    cbnz x0, 2f
    mov x0, x19
    add x1, sp, #32
    bl SYM(file_lease_refused)      // the first lock that they ask for. Without it they need no other, and still read what is there: from a copy
    cmp x0, #1
    b.ne 01f
    mov x0, x19
    mov x1, #(2 | 8)                // REFUSE_KIND_CONFIG | REFUSE_WARN_ONLY
    add x2, sp, #32
    bl SYM(open_refused)
    cbnz x0, 8f
    add x0, x19, #SU_DB
    add x1, sp, #32
    bl SYM(wal_loose)
    cbz x0, 9f
    b 8f
01: mov x0, x19
    add x1, sp, #32
    bl SYM(file_check_db_lock_err)
    cbz x0, 05f
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    tbnz x0, #63, 05f               // one that nobody can read, or an empty one, stops nothing
    cmp x0, #19
    b.ne 8f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, #HOLD_OPENERS_SH        // the file of the lease stays, and br waits for the other two first
    add x2, sp, #48
    bl SYM(hold_take)
    cbnz x0, 8f
    add x0, sp, #48
    bl SYM(hold_drop)
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #48
    bl SYM(hold_take)
    tbnz x0, #63, 8f
    cbnz x0, 04f
    add x0, sp, #48
    bl SYM(hold_drop)
    ldp x0, x1, [sp, #32]
    bl SYM(error_config)
    tbnz x0, #63, 8f
04: mov x1, x20
    bl SYM(fault_keep)
    b 8f
05: mov x0, x19
    add x1, sp, #32
    bl SYM(file_lease_refused)
    cbz x0, 1f
    cmp x0, #2
    b.eq 8f
    mov x1, #(2 | 8)                // REFUSE_KIND_CONFIG | REFUSE_WARN_ONLY
    mov x9, #8                      // REFUSE_KIND_DB | REFUSE_WARN_ONLY
    csel x1, x9, x1, hi
    b 2f
1:  ldr x0, [x19, #SU_DB]
    cbz x0, 9f
    bl f_db_header_version
    cmp x0, #19
    mov x0, #0
    b.ne 9f
    add x0, x19, #SU_DB
    add x1, sp, #32
    bl SYM(wal_loose)
    tbnz x0, #63, 9f
    cbz x0, 9f
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
2:  mov x0, x19
    add x2, sp, #32
    bl SYM(open_refused)
    cbnz x0, 8f
    mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + H_SIZE)
    ret
END(file_unread)

// int64_t file_lease_refused(const SETUP *setup, STR *out_msg): before a command looks into a database of version 19. 1 with the words behind "Configuration error: "
// if br can't have the lease for it: then it reads nothing in there. 2: it stops, since the WAL is there, its index isn't, and nobody may make it.
// 3 with the words behind "Database error: ": its owner may not write the index, and it reads nothing in there. Else 0
FN(file_lease_refused)
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x0, [x19, #SU_DB]
    cbz x0, 8f
    bl f_db_header_version
    cmp x0, #19
    b.ne 8f
    mov x0, x19
    mov x1, #2
    mov x2, x20
    bl f_lock_err
    cmp x0, #1
    b.eq 9f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_shm
    bl f_owner_shut
    cbz x0, 3f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_wal
    bl f_beside
    mov x9, x0
    mov x0, #2                      // without a WAL: not measured
    cbz x9, 9f
    ADDR x10, f_io_eacces_f
    mov x11, #f_io_eacces_f_len
    stp x10, x11, [x20]
    mov x0, #3
    b 9f
3:  ldr x0, [x19, #SU_DIR]
    add x1, sp, #32
    bl SYM(sys_stat)
    cbnz x0, 8f
    add x9, sp, #32
    LOAD_MODE w10, x9
    tbnz w10, #7, 8f
    bl SYM(sys_geteuid)
    cbz x0, 8f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_wal
    bl f_beside
    cbz x0, 8f
    add x0, x19, #SU_DB
    ADDR x1, f_suf_shm
    bl f_beside
    cbnz x0, 8f
    mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret
END(file_lease_refused)

// int64_t file_look_refused(SETUP *setup): for info and where, once setup_open has said nothing and given up. br takes the lease of those that have the database open
// first (which file_lease_refused is for), and leaves its file; then .write.lock and the database's lock, and without one of them it stops. One of an
// older schema needs the lease behind these, to be rebuilt. The status with its error, or NOT_MINE with nothing made if it could have them all
FN(file_look_refused)
    sub sp, sp, #(64 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR  [sp, #64]: HOLD
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 8f
    ldr x10, [x9, #CTX_FLAGS]
    tbnz x10, #1, 8f                // F_NO_DB
    ldr x9, [x19, #SU_JSONL]
    cbz x9, 8f                      // no tracker, or settings that can't be read
    mov x20, #0                     // the version, 0 without a database
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 1f
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    mov x20, x0
    cmp x20, #0
    b.le 8f
1:  cmp x20, #19
    b.hi 8f
    b.ne 2f
    mov x0, x19
    add x1, sp, #48
    bl SYM(file_lease_refused)
    cbnz x0, 8f
2:  mov x21, #HOLD_TWO
    mov x0, x19
    mov x1, #0
    add x2, sp, #48
    bl f_lock_err
    tbnz x0, #63, 8f
    cbnz x0, 4f
    mov x0, x19
    mov x1, #1
    add x2, sp, #48
    bl f_lock_err
    tbnz x0, #63, 8f
    cbnz x0, 4f
    cbz x20, 8f
    cmp x20, #19
    b.eq 8f
    mov x21, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x0, x19
    mov x1, #2
    add x2, sp, #48
    bl f_lock_err
    cmp x0, #1
    b.ne 8f
4:  cmp x20, #19
    b.ne 5f
    mov x0, x19
    mov x1, #HOLD_OPENERS_SH
    add x2, sp, #64
    bl SYM(hold_take)
    cbnz x0, 7f
    add x0, sp, #64
    bl SYM(hold_drop)
5:  mov x0, x19
    mov x1, x21
    add x2, sp, #64
    bl SYM(hold_take)
    cmp x0, #0
    b.gt 6f
    b.lt 7f
    add x0, sp, #64
    bl SYM(hold_drop)
    b 7f
6:  ADDR x9, SYM(g_ctx)             // an error is never TOON
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    b 9f
7:  ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + H_SIZE)
    ret
END(file_look_refused)

// int64_t file_change_refused(SETUP *setup): the same for a command that changes something, but no issue: it looks for nothing before its locks. .write.lock, the
// database's lock, the database itself, the lease. The status with its error, or NOT_MINE with nothing made if it could have them all
FN(file_change_refused)
    sub sp, sp, #(64 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR  [sp, #64]: HOLD
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 8f
    ldr x10, [x9, #CTX_FLAGS]
    tbnz x10, #1, 8f                // F_NO_DB
    ldr x9, [x19, #SU_JSONL]
    cbz x9, 8f                      // no tracker, or settings that can't be read
    ldr w20, [x19, #SU_HAS_DB]
    cbz w20, 1f
    ldr x0, [x19, #SU_DB]
    bl f_db_header_version
    cmp x0, #19
    b.ne 8f
1:  mov x21, #HOLD_TWO
    mov x0, x19
    mov x1, #0
    add x2, sp, #48
    bl f_lock_err
    tbnz x0, #63, 8f
    cbnz x0, 4f
    mov x0, x19
    mov x1, #1
    add x2, sp, #48
    bl f_lock_err
    tbnz x0, #63, 8f
    cbnz x0, 4f
    cbz w20, 8f
    mov x0, x19
    add x1, sp, #48
    bl SYM(file_check_db_lock_err)
    cbnz x0, 3f
    mov x21, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x0, x19
    mov x1, #2
    add x2, sp, #48
    bl f_lock_err
    cmp x0, #1
    b.ne 8f
    b 4f
3:  mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #64
    bl SYM(hold_take)
    cmp x0, #0
    b.gt 6f
    b.lt 7f
    add x0, sp, #64
    bl SYM(hold_drop)
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    cmp x0, #0
    b.gt 6f
    b 7f
4:  mov x0, x19
    mov x1, x21
    add x2, sp, #64
    bl SYM(hold_take)
    cmp x0, #0
    b.gt 6f
    b.lt 7f
    add x0, sp, #64
    bl SYM(hold_drop)
    b 7f
6:  ADDR x9, SYM(g_ctx)             // an error is never TOON
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    b 9f
7:  ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + H_SIZE)
    ret
END(file_change_refused)

// void file_lease_left(const SETUP *setup): br has had the lease of a database of version 19 by the time that it can't have another lock, and its file stays
FN(file_lease_left)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR of the tracker's folder. [sp, #48]: STR of the database's. [sp, #64]: STR of its name. [sp, #80]: STR of the lock
    mov x19, x0
    ldr x0, [x19, #SU_DB]
    cbz x0, 9f
    bl f_db_header_version
    cmp x0, #19
    b.ne 9f
    mov x0, x19
    add x1, sp, #32
    bl f_ns_loose                   // .. and before that it stops at those
    cbnz x0, 9f
    ldr x0, [x19, #SU_DIR]
    cbz x0, 9f
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, 9f
    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, 9f
    mov x0, #2
    add x1, sp, #48
    add x2, sp, #64
    add x3, sp, #80
    bl f_authority_path
    ldr x0, [sp, #80]
    NUMBER w1, (O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl f_open_retry
    tbnz x0, #63, 9f
    bl SYM(sys_close)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(file_lease_left)

// int64_t file_look_goes_on(const SETUP *setup): 1 if info and where have their answer though some lock isn't to be had: the lease of a database that they then
// don't read, or that of one which isn't there. It changes nothing
FN(file_look_goes_on)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: STR
    mov x19, x0
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 1f
    add x1, sp, #32
    bl f_ns_loose
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #32
    bl SYM(file_lease_refused)
    cmp x0, #1
    cset x0, eq
    b 9f
1:  mov x0, x19
    mov x1, #0
    add x2, sp, #32
    bl f_lock_err
    cbnz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl f_lock_err
    cbnz x0, 8f
    mov x0, x19
    mov x1, #2
    add x2, sp, #32
    bl f_lock_err
    cmp x0, #1
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(file_look_goes_on)

// f_stage_rebuild_failed(x0 = SETUP *su, x1 = const STR *db_cpar, x2 = const STR *db_base, x3 = const STR *op_lock, x4 = uint64_t is_transition):
// Called while HOLD_THREE is held on a failed JSONL rebuild (broken openers or transition lock).
// Creates .br_recovery/ (0755) and stages <db_base>.<stamp>.rebuild-failed (mode 0600):
//   - is_transition == 0 (op_lock failed): 0-byte empty file (matching install_empty_database_replacement_and_bind).
//   - is_transition == 1 (tr_path failed): creates op_lock (0644) and writes rebuilt schema-19 DB from issues.jsonl
//     into .rebuild-failed (falling back to 0-byte if JSONL cannot be built).
f_stage_rebuild_failed:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]:   rec_dir STR
    // [sp, #80..95]:   now DATE (16B)
    // [sp, #96..127]:  stamp[32] (25B + NUL)
    mov x19, x0                     // su
    mov x20, x1                     // db_cpar STR*
    mov x21, x2                     // db_base STR*
    mov x22, x3                     // op_lock STR*
    mov x23, x4                     // is_transition

    // 1. Ensure <db_cpar>/.br_recovery exists (0755)
    mov x0, x20
    ADDR x1, f_name_recovery
    add x2, sp, #64
    bl f_join_c
    ldr x0, [sp, #64]
    mov x1, #0777
    bl SYM(sys_mkdir)
    cbz x0, 1f
    cmn x0, #E_EXIST
    b.ne 9f

1:  // 2. Timestamp (UTC from g_ctx or sys_clock)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 2f
    add x0, sp, #80
    bl SYM(sys_clock)
    b 3f
2:  str x10, [sp, #80]
    str w11, [sp, #88]
    str wzr, [sp, #92]
3:  add x0, sp, #80
    add x1, sp, #96
    bl SYM(stamp_text)

    // 3. Build dst = <rec_dir>/<db_base>.<stamp>.rebuild-failed
    ldr x9, [sp, #72]               // rec_dir.n
    ldr x10, [x21, #8]              // db_base.n
    add x0, x9, x10
    add x0, x0, #48                 // '/' + '.' + 25 + 15 + NUL
    bl SYM(arena_alloc)
    mov x24, x0                     // dst ptr
    ldp x1, x2, [sp, #64]
    bl f_copy_n
    mov w9, #SEP
    strb w9, [x0], #1
    ldp x1, x2, [x21]
    bl f_copy_n
    mov w9, #'.'
    strb w9, [x0], #1
    add x1, sp, #96
    mov x2, #25
    bl f_copy_n
    ADDR x1, f_suf_reb_fail
    mov x2, #15
    bl f_copy_n
    strb wzr, [x0]

    // 4. If transition lock failed: touch op_lock (0644) and write rebuilt schema-19 DB into dst
    cbz x23, 5f
    ldr x0, [x22]
    NUMBER w1, (O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0666
    bl f_open_retry
    tbnz x0, #63, 4f
    bl SYM(sys_close)
4:  mov x0, x19
    mov x1, x24
    bl SYM(write_stage_rebuilt_db)
    cbz x0, 6f

5:  // 5. Fallback / op_lock failed: create 0-byte dst (mode 0600)
    mov x0, x24
    NUMBER w1, (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0600
    bl f_open_retry
    tbnz x0, #63, 6f
    bl SYM(sys_close)

6:  ldr x0, [sp, #64]
    bl f_fsync_dir_c
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// int64_t file_config_ro_probe(SETUP *setup):
// Pre-read probe for `config list`/`config get` beside an existing DB (!F_NO_DB).
// Checks namespace sidecars (-fsqlite-ns-gate/-use), hard-linked DB, and .br-db-openers-<hash>.lock.
// If pending-merge inspection would fail, emits sync_merge_pending_unknown via open_refused(REFUSE_WARN_ONLY)
// and returns 1 (caller forces sync.auto_flush/import=false and skips read_watch + DB open).
// Returns 0 if clean, NOT_MINE if open_refused refused (e.g. RUST_LOG set).
FN(file_config_ro_probe)
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]:   STR canon_dir
    // [sp, #48..63]:   STR db_cpar
    // [sp, #64..79]:   STR db_base
    // [sp, #80..95]:   STR canon_db
    // [sp, #96..111]:  STR op_lock
    // [sp, #112..127]: STR body
    // [sp, #128..143]: STR tmp_path
    // [sp, #144..151]: u64 kind
    // [sp, #224..]:    STAT_STRUCT
    mov x19, x0
    cbz x19, .Lfcrp_ok
    ldr x0, [x19, #SU_DIR]
    cbz x0, .Lfcrp_ok
    add x1, sp, #32
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lfcrp_ok

    add x0, x19, #SU_DB
    mov x1, x19
    add x2, sp, #32
    add x3, sp, #48
    add x4, sp, #64
    bl f_canon_parent_and_base
    tbnz x0, #63, .Lfcrp_ok

    add x0, sp, #48
    ldr x1, [sp, #64]
    add x2, sp, #80
    bl f_join_c

    mov x0, #2                      // openers
    add x1, sp, #48
    add x2, sp, #64
    add x3, sp, #96
    bl f_authority_path

    // 1. Unsafe namespace sidecars (-fsqlite-ns-gate/-use symlink/dir/fifo)
    add x0, sp, #80
    add x1, sp, #112
    bl f_check_ns_sidecar_unsafe
    cbz x0, 1f
    mov x0, x19
    mov x1, #(REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY)
    add x2, sp, #112
    bl SYM(open_refused)
    cbnz x0, .Lfcrp_nm
    mov x0, #1
    b .Lfcrp_ret

1:  // 2. Unreadable namespace sidecars (-fsqlite-ns-gate/-use mode 0000/bad perms)
    add x0, sp, #80
    add x1, sp, #112
    add x2, sp, #144
    bl f_check_ns_sidecar_err
    cbz x0, 2f
    cmp x0, #2
    b.eq .Lfcrp_nm
    ldr x9, [sp, #144]
    mov x10, #(REFUSE_KIND_CONFIG | REFUSE_WARN_ONLY)
    mov x11, #(REFUSE_KIND_DB | REFUSE_WARN_ONLY)
    cmp x9, #0
    csel x1, x10, x11, eq
    mov x0, x19
    add x2, sp, #112
    bl SYM(open_refused)
    cbnz x0, .Lfcrp_nm
    mov x0, #1
    b .Lfcrp_ret

2:  // 3. Hard-linked DB (nlink != 1 && !recover_ours) or oversized -fsqlite-ns-use (> 40B)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 3f
    add x9, sp, #224
    LOAD_LINKS w10, x9
    cmp w10, #1
    b.eq 21f
    ldp x0, x1, [sp, #80]
    bl SYM(recover_ours)
    cbz x0, 22f
21: add x0, sp, #80
    ADDR x1, f_suf_ns_use
    add x2, sp, #128
    bl f_join_suf
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 3f
    add x9, sp, #224
    LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 3f
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.ls 3f
22: add x0, sp, #80
    bl f_gate_gone
    cbnz x0, .Lfcrp_nm
    add x0, sp, #80
    add x1, sp, #112
    bl f_build_unable_open
    mov x0, x19
    mov x1, #(REFUSE_KIND_DB | REFUSE_WARN_ONLY)
    add x2, sp, #112
    bl SYM(open_refused)
    cbnz x0, .Lfcrp_nm
    mov x0, #1
    b .Lfcrp_ret

3:  // 4. Opener lease lock (.br-db-openers-<hash>.lock)
    add x0, sp, #96
    ADDR x1, f_role_openers
    mov x2, #0
    mov x3, #1
    add x4, sp, #112
    bl f_check_lock_err_msg
    cbz x0, .Lfcrp_ok
    mov x0, x19
    mov x1, #(REFUSE_KIND_CONFIG | REFUSE_WARN_ONLY)
    add x2, sp, #112
    bl SYM(open_refused)
    cbnz x0, .Lfcrp_nm
    mov x0, #1
    b .Lfcrp_ret

.Lfcrp_nm:
    mov x0, #NOT_MINE
    b .Lfcrp_ret
.Lfcrp_ok:
    mov x0, #0
.Lfcrp_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret
END(file_config_ro_probe)

NOTE_STACK
