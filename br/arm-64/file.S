// file.S (arm64): locks, database opener lease, .br_history backup/pruning, atomic file replacement, and last-touched.
// Rules: SPEC.md S8, S12.4, S12.9, S12.10, S13.6, S13.7; beads_rattle shell/src/{write,lease,doctordb,brerror}.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "hold.h"

#define S_IFMT   0xF000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IWUSR  0x0080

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
f_name_sync_lock:   .asciz ".sync.lock"
f_name_history:     .asciz ".br_history"
f_name_last_touch:  .asciz "last-touched"
f_name_config_yaml: .asciz "config.yaml"
f_name_issues:      .asciz "issues"
f_suf_jsonl:        .asciz ".jsonl"
f_suf_meta_json:    .asciz ".meta.json"
f_dot:              .asciz "."
f_dotdot:           .asciz ".."
f_slash:            .asciz "/"
f_proc_cwd:         .asciz "/proc/self/cwd"

f_opt_lock_timeout:    .asciz "--lock-timeout"
f_opt_lock_timeout_eq: .asciz "--lock-timeout="
f_opt_actor:           .asciz "--actor"
f_opt_actor_eq:        .asciz "--actor="
f_opt_dashdash:        .asciz "--"

f_env_pwd:          .asciz "PWD="
f_env_bd_actor:     .asciz "BD_ACTOR="
f_env_user:         .asciz "USER="
f_env_no_color:     .asciz "NO_COLOR="
f_env_term:         .asciz "TERM="
f_env_no_history:   .asciz "BD_NO_HISTORY="
f_env_hist_min:     .asciz "BR_HISTORY_MIN_INTERVAL_SECS="
f_env_hist_max:     .asciz "BR_HISTORY_MAX_BYTES="
f_str_dumb:         .asciz "dumb"
f_str_unknown:      .asciz "unknown"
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
f_desc_db_auth:     .asciz "database-authority"
f_desc_jsonl_auth:  .asciz "jsonl-authority"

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
TEXT_LIT f_msg_unsafe_3,  ": expected a regular file, not a symlink or special file"
TEXT_LIT f_msg_open_1,    "Failed to open "
TEXT_LIT f_msg_open_2,    " at "
TEXT_LIT f_msg_open_perm, ": Permission denied (os error 13)"
TEXT_LIT f_msg_open_os,   ": os error "
TEXT_LIT f_msg_open_rp,   ")"
TEXT_LIT f_msg_op_to_1,   "Database opener admission timed out after "
TEXT_LIT f_msg_op_to_2,   "ms at "
TEXT_LIT f_msg_op_to_3,   "; a peer is performing exclusive maintenance"
TEXT_LIT f_msg_ex_to_1,   "another process has had the database open for "
TEXT_LIT f_msg_ex_to_2,   "ms at "
TEXT_LIT f_msg_ex_to_3,   "; try again or pass --lock-timeout"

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
TEXT_LIT f_sc_4,          "\"}"

TEXT_LIT f_tmp_mid,       ".tmp."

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
    b.ne 1b
    // found '/' at x9
    cbnz x9, 15f
    ADDR x10, f_slash
    mov x11, #1
    stp x10, x11, [x2]
    b 16f
15: stp x0, x9, [x2]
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
    // If dir == "/", don't double slash
    mov x24, #1                     // add '/'
    cmp x20, #1
    b.ne 1f
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne 1f
    mov x24, #0
1:  add x0, x20, x24
    add x0, x0, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // start
    mov x1, x19
    mov x2, x20
    bl f_copy_n
    cbz x24, 2f
    mov w10, #'/'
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
    cmp w9, #'/'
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
    cmp w9, #'/'
    b.ne 2f
    add x26, x26, #1
    b 1b
2:  // Find end of component
    mov x19, x26                    // comp_start
3:  cmp x26, x27
    b.hs 4f
    ldrb w9, [x23, x26]
    cmp w9, #'/'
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
    cmp w9, #'/'
    b.ne 51b
    strb wzr, [x22, x25]
    b .Lra_loop

6:  // Append "/" + comp to res
    add x9, x25, x20
    add x9, x9, #2
    cmp x9, #CANON_BUF
    b.hs .Lra_fail
    mov x10, x25                    // old_res_len
    mov w9, #'/'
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
    cmp w9, #'/'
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
    mov w14, #'/'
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
    mov w9, #'/'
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
    mov w9, #'/'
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
    mov w9, #'/'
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
    mov w9, #'/'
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
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne .Lcd_rel
    // Path is already absolute: try f_resolve_abs directly
    mov x0, x19
    mov x1, x23
    add x2, sp, #64
    bl f_resolve_abs
    tbnz x0, #63, .Lcd_walk
    b .Lcd_verify

.Lcd_rel:
    // Try /proc/self/cwd on Linux, else PWD= from env
    mov x0, #CANON_BUF
    bl SYM(arena_alloc)
    mov x24, x0                     // cand_buf
#ifndef OS_MAC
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
    cmp w9, #'/'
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
    mov w10, #'/'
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
// Emits DATABASE_LOCKED and returns 2.
f_emit_lock_timeout:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]: msg STR, [sp, #80..95]: hint STR, [sp, #96..159]: err_spec
    mov x19, x0                     // role
    mov x20, x1                     // disp STR*
    mov x21, x2                     // timeout_ms
    mov x22, x3                     // retryable
    mov x0, x19
    bl f_c_len
    ldr x9, [x20, #8]               // disp.n
    add x0, x0, x9
    add x0, x0, #128
    bl SYM(arena_alloc)
    mov x23, x0                     // start (callee-saved across f_put_dec!)
    ADDR x1, f_msg_to_1
    mov x2, #f_msg_to_1_len
    bl f_copy_n
    mov x1, x21
    bl f_put_dec
    ADDR x1, f_msg_to_2
    mov x2, #f_msg_to_2_len
    bl f_copy_n
    mov x1, x19
    bl f_copy_c
    ADDR x1, f_msg_to_3
    mov x2, #f_msg_to_3_len
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    strb wzr, [x0]
    sub x10, x0, x23                // msg_len
    stp x23, x10, [sp, #64]
    cbz x22, 1f
    ADDR x0, f_hint_retry
    mov x1, #f_hint_retry_len
    b 2f
1:  ADDR x0, f_hint_noretry
    mov x1, #f_hint_noretry_len
2:  stp x0, x1, [sp, #80]
    ADDR x0, f_code_db_locked
    str x0, [sp, #96]
    add x0, sp, #64
    str x0, [sp, #104]
    add x0, sp, #80
    str x0, [sp, #112]
    str x22, [sp, #120]
    str x19, [sp, #128]
    str x20, [sp, #136]
    str x21, [sp, #144]
    add x0, sp, #96
    bl f_emit_br_error
    mov x0, #2
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// f_emit_lock_cfg_err(const char *role, const STR *disp, int64_t kind_or_neg_errno):
// kind_or_neg_errno == 0 -> unsafe path; < 0 -> open failed with -errno. Emits CONFIG_ERROR and returns 7.
f_emit_lock_cfg_err:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: msg STR, [sp, #64..127]: err_spec
    mov x19, x0                     // role
    mov x20, x1                     // disp STR*
    mov x21, x2                     // kind / -errno
    mov x0, x19
    bl f_c_len
    ldr x9, [x20, #8]
    add x0, x0, x9
    add x0, x0, #160
    bl SYM(arena_alloc)
    mov x22, x0                     // start (callee-saved across f_put_dec!)
    ADDR x1, f_msg_cfg_pfx
    mov x2, #f_msg_cfg_pfx_len
    bl f_copy_n
    cbnz x21, 1f
    // Unsafe path
    ADDR x1, f_msg_unsafe_1
    mov x2, #f_msg_unsafe_1_len
    bl f_copy_n
    mov x1, x19
    bl f_copy_c
    ADDR x1, f_msg_unsafe_2
    mov x2, #f_msg_unsafe_2_len
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    ADDR x1, f_msg_unsafe_3
    mov x2, #f_msg_unsafe_3_len
    bl f_copy_n
    b 3f
1:  // Open failed
    ADDR x1, f_msg_open_1
    mov x2, #f_msg_open_1_len
    bl f_copy_n
    mov x1, x19
    bl f_copy_c
    ADDR x1, f_msg_open_2
    mov x2, #f_msg_open_2_len
    bl f_copy_n
    ldp x1, x2, [x20]
    bl f_copy_n
    neg x21, x21
    cmp x21, #E_ACCES
    b.ne 2f
    ADDR x1, f_msg_open_perm
    mov x2, #f_msg_open_perm_len
    bl f_copy_n
    b 3f
2:  ADDR x1, f_msg_open_os
    mov x2, #f_msg_open_os_len
    bl f_copy_n
    mov x1, x21
    bl f_put_dec
    ADDR x1, f_msg_open_rp
    mov x2, #f_msg_open_rp_len
    bl f_copy_n
3:  strb wzr, [x0]
    sub x10, x0, x22
    stp x22, x10, [sp, #48]
    ADDR x0, f_code_cfg_err
    str x0, [sp, #64]
    add x0, sp, #48
    str x0, [sp, #72]
    str xzr, [sp, #80]              // hint = null
    str xzr, [sp, #88]              // retryable = false
    str xzr, [sp, #96]              // context = null
    str xzr, [sp, #104]
    str xzr, [sp, #112]
    add x0, sp, #64
    bl f_emit_br_error
    mov x0, #7
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// f_emit_opener_timeout(const STR *path, uint64_t wait_ms, uint64_t is_exclusive):
// Emits CONFIG_ERROR for opener lease timeout and returns 7.
f_emit_opener_timeout:
    stp x29, x30, [sp, #-128]!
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
    ADDR x1, f_msg_cfg_pfx
    mov x2, #f_msg_cfg_pfx_len
    bl f_copy_n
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
    sub x10, x0, x22
    stp x22, x10, [sp, #48]
    ADDR x0, f_code_cfg_err
    str x0, [sp, #64]
    add x0, sp, #48
    str x0, [sp, #72]
    str xzr, [sp, #80]
    str xzr, [sp, #88]
    str xzr, [sp, #96]
    str xzr, [sp, #104]
    str xzr, [sp, #112]
    add x0, sp, #64
    bl f_emit_br_error
    mov x0, #7
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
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
3:  // Build hash key = tag + canon_parent + '/' + fname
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
    mov w9, #'/'
    strb w9, [x0], #1
    ldp x1, x2, [x20]
    bl f_copy_n
    mov x0, x26
    mov x1, x25
    add x2, sp, #80
    bl SYM(sha256)
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(hex32)
    // Build "<canon_parent>/<form><24hex>.lock\0"
    mov x0, x24
    bl f_c_len
    mov x25, x0                     // form_len
    ldr x9, [x19, #8]
    // Check if canon_parent == "/"
    mov x26, #1
    cmp x9, #1
    b.ne 4f
    ldr x10, [x19]
    ldrb w11, [x10]
    cmp w11, #'/'
    b.ne 4f
    mov x26, #0
4:  add x22, x9, x26
    add x22, x22, x25
    add x22, x22, #29               // 24 hex + 5 (".lock")
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // result start
    ldp x1, x2, [x19]
    bl f_copy_n
    cbz x26, 5f
    mov w9, #'/'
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

// f_take_one_lock(const STR *path, const char *role, const char *desc_role, uint64_t wait_ms, uint64_t mode_flags, int64_t *fd_out)
// Pass via x0 = LOCK_REQ ptr (48 bytes):
//   +0:  path STR*
//   +8:  role C-str
//   +16: desc_role C-str (or 0 for plain path)
//   +24: wait_ms u64
//   +32: flags u64: bit0=retryable, bit1=allow_symlink (.sync.lock), bit2=shared (LOCK_SH), bit3=is_opener_sh
//   +40: fd_out int64_t*
// Returns 0 on success, else br exit status (2 or 7) after emitting br's error.
f_take_one_lock:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: disp STR
    // [sp, #96]: start_ms
    // [sp, #112..]: stat buf
    mov x19, x0                     // req
    ldr x20, [x19, #0]              // path STR*
    ldr x21, [x19, #8]              // role
    ldr x22, [x19, #16]             // desc_role
    ldr x23, [x19, #24]             // wait_ms
    ldr x24, [x19, #32]             // flags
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
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Ltl_open
    tbnz x0, #63, .Ltl_open_err
    add x9, sp, #112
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
    add x1, sp, #112
    bl SYM(sys_fstat)
    tbnz x0, #63, .Ltl_close_open_err
    add x9, sp, #112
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

.Ltl_ok:
    ldr x9, [x19, #40]
    str x25, [x9]
    mov x0, #0
    b .Ltl_ret

.Ltl_timeout:
    mov x0, x25
    bl SYM(sys_close)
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
.Ltl_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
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

// f_take_openers_ex(const STR *openers_path, uint64_t wait_ms, uint64_t req_trans, int64_t *fd_trans_out, int64_t *fd_open_out):
// Takes .transition.lock (barrier) first, then .br-db-openers-<hash>.lock, both LOCK_EX (lease.rt::alone / is_taken).
// Returns 0 on success, else 7 after emitting error.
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
    // Build trans_path = openers_path without ".lock" + ".transition.lock\0"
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
    // 1. Try transition barrier
    ldr x0, [sp, #104]
    add x1, sp, #88                 // temp slot? No, x28 is saved at [sp, #80..95]! Don't clobber!
    // Use fd_trans_out directly as temp fd output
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
1:  // Could not open transition.lock: fail only if req_trans != 0 (making new DB per S13.7.2)
    cbnz x21, .Ltoe_err_open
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
4:  bl f_clock_ms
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

.Ltoe_timeout:
    mov x9, #-1
    str x9, [x22]
    str x9, [x23]
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl f_emit_opener_timeout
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
    mov x19, x0                     // setup
    mov x20, x1                     // kind
    mov x21, x2                     // out (HOLD *)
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
25: mov x22, #DEFAULT_TIMEOUT_MS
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
    mov x0, #1                      // retryable = 1
    str x0, [sp, #112]
    add x0, x21, #H_FD_WRITE
    str x0, [sp, #120]
    add x0, sp, #80
    bl f_take_one_lock
    cbnz x0, .Lht_fail
    ldr x9, [x21, #H_HELD]
    orr x9, x9, #HOLD_WRITE
    str x9, [x21, #H_HELD]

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
    tbnz x0, #63, .Lht_drop_notmine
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
51: // req_trans = 1 iff !SU_HAS_DB && SU_HAS_JSONL (making new DB from file per S13.7.2)
    ldr w9, [x19, #SU_HAS_DB]
    ldr w10, [x19, #SU_HAS_JSONL]
    cmp w9, #0
    cset w9, eq
    cmp w10, #0
    cset w10, ne
    and w2, w9, w10
    add x0, x21, #H_OPENERS_PATH
    ldr x1, [sp, #192]              // wait_ms
    add x3, x21, #H_FD_TRANSITION
    add x4, x21, #H_FD_OPENERS
    bl f_take_openers_ex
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
    mov x0, #0
    b .Lht_ret

.Lht_drop_notmine:
    mov x0, x21
    bl SYM(hold_drop)
.Lht_notmine:
    mov x0, #NOT_MINE
    b .Lht_ret

.Lht_fail:
    mov x23, x0
    mov x0, x21
    bl SYM(hold_drop)
    mov x0, x23
.Lht_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret
END(hold_take)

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

    // Allocate temp path buffer: parent + "/." + base + ".tmp." + pid(<=20) + "." + hex(16) + NUL
    ldr x9, [sp, #120]
    add x0, x24, x9
    add x0, x0, #64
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
    // Format tmp_path = parent + "/." + base + ".tmp." + pid + "." + rnd16hex
    mov x0, x25
    ldp x1, x2, [sp, #96]
    bl f_copy_n
    // Don't double-slash if parent == "/"
    cmp x24, #1
    b.ne 1f
    ldrb w9, [x23]
    cmp w9, #'/'
    b.eq 2f
1:  mov w9, #'/'
    strb w9, [x0], #1
2:  mov w9, #'.'
    strb w9, [x0], #1
    ldp x1, x2, [sp, #112]
    bl f_copy_n
    ADDR x1, f_tmp_mid
    mov x2, #f_tmp_mid_len
    bl f_copy_n
    mov x1, x26
    bl f_put_dec
    mov w9, #'.'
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
f_cfg_actor_pfx:   .asciz "actor"
f_cfg_actor_colon: .asciz "actor: "
f_cfg_q_actor:     .asciz "\"actor"
f_cfg_sq_actor:    .asciz "'actor"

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
    mov w9, #'/'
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
    mov w9, #'/'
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
    //   [sp, #368..]:    stat buf
    mov x19, x0                     // setup
    mov x20, x1                     // old STR*
    mov x21, x2                     // now DATE*
    cbz x19, .Lhk_inval
    cbz x20, .Lhk_inval
    cbz x21, .Lhk_inval

    // 1. Check disabled via BD_NO_HISTORY or config.yaml
    mov x0, x19
    bl f_history_disabled
    cbnz x0, .Lhk_ok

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
    cmp w9, #'/'
    b.ne 4f
    // Relative to .beads!
    add x9, x22, x25
    add x9, x9, #1
    sub x10, x23, x25
    sub x10, x10, #1
    stp x9, x10, [sp, #112]
    mov x9, #1
    str x9, [sp, #320]
    b 5f
4:  // Absolute / external path
    stp x22, x23, [sp, #112]
    str xzr, [sp, #320]

5:  // 4. SHA-256 of old
    ldp x0, x1, [x20]
    add x2, sp, #192
    bl SYM(sha256)
    add x0, sp, #192
    add x1, sp, #224
    bl SYM(hex32)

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
    mov w9, #'/'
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
    bl f_copy_n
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

// f_actor_from_config(const SETUP *setup, STR *out):
// Reads `actor:` from <SU_DIR>/config.yaml matching write.rt::actor_in. Returns 1 if found, 0 else.
f_actor_from_config:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:  path/map STR
    // [sp, #96..111]: trimmed value STR
    mov x19, x1                     // out
    stp xzr, xzr, [x19]
    add x0, x0, #SU_DIR
    ADDR x1, f_name_config_yaml
    add x2, sp, #80
    bl f_join_c
    ldr x0, [sp, #80]
    add x1, sp, #80
    bl SYM(file_map)
    cbnz x0, .Lac_no
    ldp x20, x21, [sp, #80]
    add x21, x20, x21               // end
    mov x22, #0                     // found_flag
.Lac_line:
    cmp x20, x21
    b.hs .Lac_done
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    mov x23, x20                    // line start
    add x24, x20, x0                // line end
    add x20, x24, #1
    cmp x20, x21
    csel x20, x20, x21, lo
    sub x25, x24, x23               // line_len
    // Check if line starts with "actor", "\"actor", "'actor"
    cmp x25, #5
    b.lo .Lac_line
    mov x0, x23
    mov x1, #5
    ADDR x2, f_cfg_actor_pfx
    bl f_str_eq_c
    cbnz x0, 1f
    cmp x25, #6
    b.lo .Lac_line
    mov x0, x23
    mov x1, #6
    ADDR x2, f_cfg_q_actor
    bl f_str_eq_c
    cbnz x0, .Lac_no
    mov x0, x23
    mov x1, #6
    ADDR x2, f_cfg_sq_actor
    bl f_str_eq_c
    cbnz x0, .Lac_no
    b .Lac_line
1:  // Must start with "actor: " (7 bytes)
    cmp x25, #7
    b.lo .Lac_no
    mov x0, x23
    mov x1, #7
    ADDR x2, f_cfg_actor_colon
    bl f_str_eq_c
    cbz x0, .Lac_no
    add x0, x23, #6
    sub x1, x25, #6
    add x2, sp, #96
    bl f_trim_ws
    // Strip inline comment: (' ' or '\t') followed by '#'
    ldp x23, x24, [sp, #96]         // val.p, val.n
    mov x9, #0
2:  add x10, x9, #1
    cmp x10, x24
    b.hs 3f
    ldrb w11, [x23, x9]
    cmp w11, #' '
    b.eq 21f
    cmp w11, #9
    b.ne 22f
21: ldrb w12, [x23, x10]
    cmp w12, #'#'
    b.ne 22f
    mov x0, x23
    mov x1, x9
    add x2, sp, #96
    bl f_trim_ws
    ldp x23, x24, [sp, #96]
    b 3f
22: add x9, x9, #1
    b 2b
3:  cbz x24, .Lac_no
    ldrb w9, [x23]                  // first
    sub x10, x24, #1
    ldrb w11, [x23, x10]            // last
    cmp x24, #2
    b.lo 4f
    cmp w9, #'"'
    b.eq 31f
    cmp w9, #'\''
    b.ne 4f
31: cmp w9, w11
    b.ne 4f
    // Quoted: strip quotes and reject \, ", ' inside
    add x23, x23, #1
    sub x24, x24, #2
    mov x12, #0
32: cmp x12, x24
    b.hs 5f
    ldrb w13, [x23, x12]
    cmp w13, #'\\'
    b.eq .Lac_no
    cmp w13, #'"'
    b.eq .Lac_no
    cmp w13, #'\''
    b.eq .Lac_no
    add x12, x12, #1
    b 32b
4:  // Unquoted: reject typed or YAML indicator first char (|>&*!%@`[{"'#)
    mov x0, x23
    mov x1, x24
    bl f_is_yaml_typed
    cbnz x0, .Lac_no
    ldrb w9, [x23]
    cmp w9, #'|'
    b.eq .Lac_no
    cmp w9, #'>'
    b.eq .Lac_no
    cmp w9, #'&'
    b.eq .Lac_no
    cmp w9, #'*'
    b.eq .Lac_no
    cmp w9, #'!'
    b.eq .Lac_no
    cmp w9, #'%'
    b.eq .Lac_no
    cmp w9, #'@'
    b.eq .Lac_no
    cmp w9, #'`'
    b.eq .Lac_no
    cmp w9, #'['
    b.eq .Lac_no
    cmp w9, #'{'
    b.eq .Lac_no
    cmp w9, #'"'
    b.eq .Lac_no
    cmp w9, #'\''
    b.eq .Lac_no
    cmp w9, #'#'
    b.eq .Lac_no
5:  stp x23, x24, [x19]
    mov x22, #1
    b .Lac_line

.Lac_done:
    mov x0, x22
    b .Lac_ret
.Lac_no:
    stp xzr, xzr, [x19]
    mov x0, #0
.Lac_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// f_resolve_process_actor(const SETUP *setup, STR *out):
// S12.4 actor resolution for last-touched:
//   1. --actor in g_ctx.argv (first present decides, even if blank -> falls through to USER/unknown)
//   2. BD_ACTOR= in env (first present decides, even if blank -> falls through to USER/unknown)
//   3. actor: in .beads/config.yaml
//   4. USER= in env (trimmed)
//   5. "unknown"
// Finally: if chosen contains '\n' (10) or '\r' (13), sets out = {0, 0} (omitted from last-touched).
f_resolve_process_actor:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: tmp STR
    mov x19, x0                     // setup
    mov x20, x1                     // out
    stp xzr, xzr, [x20]

    // 1. Scan g_ctx.argv for --actor / --actor=
    ADDR x9, SYM(g_ctx)
    ldp x21, x22, [x9, #CTX_ARGC]
    mov x23, #0                     // found_argv_actor ptr (0 = not given)
    cbz x22, .Lrpa_bd
    mov x24, #1
1:  cmp x24, x21
    b.ge 2f
    ldr x9, [x22, x24, lsl #3]
    cbz x9, 2f
    mov x0, x9
    ADDR x1, f_opt_dashdash
    bl f_c_eq
    cbnz x0, 2f
    ldr x9, [x22, x24, lsl #3]
    mov x0, x9
    ADDR x1, f_opt_actor
    bl f_c_eq
    cbz x0, 11f
    add x24, x24, #1
    cmp x24, x21
    b.ge 2f
    ldr x23, [x22, x24, lsl #3]
    b 12f
11: ldr x9, [x22, x24, lsl #3]
    mov x0, x9
    ADDR x1, f_opt_actor_eq
    bl f_c_starts
    cbz x0, 12f
    ldr x9, [x22, x24, lsl #3]
    add x23, x9, #8                 // strlen("--actor=")
12: add x24, x24, #1
    b 1b
2:  cbz x23, .Lrpa_bd
    mov x0, x23
    bl f_c_len
    mov x1, x0
    mov x0, x23
    add x2, sp, #64
    bl f_trim_ws
    ldp x9, x10, [sp, #64]
    cbnz x10, .Lrpa_got
    b .Lrpa_user                    // blank --actor -> skip BD_ACTOR & config, fall through to USER

.Lrpa_bd:
    ADDR x0, f_env_bd_actor
    bl SYM(env_find)
    cbz x0, .Lrpa_cfg
    mov x23, x0
    bl f_c_len
    mov x1, x0
    mov x0, x23
    add x2, sp, #64
    bl f_trim_ws
    ldp x9, x10, [sp, #64]
    cbnz x10, .Lrpa_got
    b .Lrpa_user                    // blank BD_ACTOR -> skip config, fall through to USER

.Lrpa_cfg:
    mov x0, x19
    add x1, sp, #64
    bl f_actor_from_config
    cbz x0, .Lrpa_user
    ldp x9, x10, [sp, #64]
    cbnz x10, .Lrpa_got

.Lrpa_user:
    ADDR x0, f_env_user
    bl SYM(env_find)
    cbz x0, .Lrpa_unk
    mov x23, x0
    bl f_c_len
    mov x1, x0
    mov x0, x23
    add x2, sp, #64
    bl f_trim_ws
    ldp x9, x10, [sp, #64]
    cbnz x10, .Lrpa_got

.Lrpa_unk:
    ADDR x9, f_str_unknown
    mov x10, #7

.Lrpa_got:
    // Reject if actor contains '\n' (10) or '\r' (13)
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
5:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t last_touched(SETUP *setup, const uint8_t *id, uint64_t n)
// Writes "<id>\n<actor>\n" (or "<id>\n" if actor has line break) to <SU_DIR>/last-touched.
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
    mov x0, x19
    add x1, sp, #80
    bl f_resolve_process_actor
    add x0, x19, #SU_DIR
    ADDR x1, f_name_last_touch
    add x2, sp, #64
    bl f_join_c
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
    tbnz x0, #63, .Llt_done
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

NOTE_STACK
