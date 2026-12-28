// setup.S (arm64): YAML 1.2 (serde_norway 0.9.42 subset) parser, metadata.json parser,
// 4-layer configuration loader, and full tracker discovery (--db, BEADS_DIR, BD_DB/BD_DATABASE/BEADS_DB,
// upward walk for .beads/_beads, symlinks, redirect chains, linked git worktrees, and env vars).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"

#define S_IFMT   0xF000
#define S_IFIFO  0x1000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xA000
#define S_IWUSR  0x0080
#define E_NOTDIR 20
#define MAX_DEPTH 64
#define MAX_YAML_DEPTH 32
#define MAX_JSON_DEPTH 64
#define MAX_SYMLINKS 40
#define MAX_REDIRECTS 10

// YAML_NODE (32 bytes)
#define YAML_NULL   0
#define YAML_BOOL   1
#define YAML_SCALAR 2
#define YAML_SEQ    3
#define YAML_MAP    4
#define YN_KIND  0
#define YN_DATA  8
#define YN_LEN   16
#define YN_FLAGS 24
#define YN_SIZE  32

// YAML_ENTRY (64 bytes)
#define YE_KEY_P  0
#define YE_KEY_N  8
#define YE_IS_STR 16
#define YE_PAD    24
#define YE_VAL    32
#define YE_SIZE   64

// YAML_KV (32 bytes)
#define YKV_KEY_P 0
#define YKV_KEY_N 8
#define YKV_VAL_P 16
#define YKV_VAL_N 24
#define YKV_SIZE  32

// YAML_LINE (48 bytes)
#define YL_RAW_P  0
#define YL_RAW_N  8
#define YL_CNT_P  16
#define YL_CNT_N  24
#define YL_INDENT 32
#define YL_LINENO 40
#define YL_SIZE   48

// Growable vector header (24 bytes; allocate 32 on stack/structs)
#define YV_PTR 0
#define YV_LEN 8
#define YV_CAP 16

// DB placement constants (match api.h)
#define DB_PLACE_STANDARD 0
#define DB_PLACE_NAMED    1
#define DB_PLACE_EXTERNAL 2

// Global resolved setup/config state (512 bytes in BSS)
#define SC_START_P              0
#define SC_START_N              8
#define SC_START_CAP            16
#define SC_RUN_P                24
#define SC_RUN_N                32
#define SC_RUN_CAP              40
#define SC_ACTOR_P              48
#define SC_ACTOR_N              56
#define SC_DB_OV_P              64
#define SC_DB_OV_N              72
#define SC_META_DB_P            80
#define SC_META_DB_N            88
#define SC_META_JSONL_P         96
#define SC_META_JSONL_N         104
#define SC_ISSUE_PFX_P          112
#define SC_ISSUE_PFX_N          120
#define SC_LOCK_TIMEOUT         128
#define SC_RETENTION_DAYS       136
#define SC_DIR_DEV              144
#define SC_DIR_INO              152
#define SC_NO_DB                160
#define SC_NO_AUTO_IMPORT       161
#define SC_NO_AUTO_FLUSH        162
#define SC_HISTORY_ENABLED      163
#define SC_HAS_LOCK_TIMEOUT     164
#define SC_HAS_RETENTION        165
#define SC_INHERITED_ENABLED    166
#define SC_PREFIX_UNUSABLE      167
#define SC_HAS_CONFIGURED_PFX   168
#define SC_DB_PLACE             169
#define SC_HAS_CLI_DB           170
#define SC_FAST_OPEN_DISABLED   171
#define SC_STARTUP_CACHE        172
#define SC_DISPLAY_COLOR        173
#define SC_PROJ_INHERITED       174
#define SC_HAS_BR_INH           175
#define SC_BR_INH_VAL           176
#define SC_YAML_ALLOW_DUP       177
#define SC_EMIT_FAULT           178
#define E_ISDIR                 21
#define HOLD_TWO_BITS           3
#define HOLD_THREE_BITS         7
#define HOLD_THREE_OPEN_BITS    15
#define H_SIZE_LOCAL            128
#define SC_DIR_MODE             180
#define SC_DB_PAR_MODE          184
#define SC_DB_MODE              188
#define SC_DB_GID               192
#define SC_ENV_HOME_P           200
#define SC_ENV_HOME_N           208
#define SC_ENV_BEADS_DIR        216
#define SC_ENV_BD_DB            224
#define SC_ENV_BD_DATABASE      232
#define SC_ENV_BEADS_DB         240
#define SC_ENV_BEADS_JSONL      248
#define SC_ENV_BEADS_CACHE      256
#define SC_ENV_BR_FMT           264
#define SC_ENV_TOON_FMT         272
#define SC_ENV_NO_COLOR         280
#define SC_ENV_TERM             288
#define SC_CLI_DB               296
#define SC_DB_PARENT_P          304
#define SC_DB_PARENT_N          312
#define SC_DB_FILE_P            320
#define SC_DB_FILE_N            328
#define SC_DB_PAR_DEV           336
#define SC_DB_PAR_INO           344
#define SC_SOURCE_P             352     // STR: the tracker's folder as it was found, before redirects
#define SC_SOURCE_N             360
#define SC_SOURCE_NAMED         368     // u8: 1 if --db or a variable names it, 0 if it was found on the way up
#define SC_WHO                  376     // STR: who names it, as br's errors say it: BEADS_DIR, or database override '..'
#define SC_FSQLITE_SHARED       392     // u8: 1 if FSQLITE_TRUSTED_UNIX_DATABASE or FSQLITE_TRUSTED_UNIX_GID set
#define SC_DB_BAD               393     // u8: 1 if SU_DB exists and is non-reg/symlink/unreadable/nlink!=1/ro-fast-open
#define SC_DB_EXISTS            394     // u8: 1 if lstat(SU_DB) succeeded
#define SC_DB_PAR_MISSING       395     // u8: 1 if SU_DB parent directory does not exist (ENOENT)
#define SC_DB_FROM_CACHE        396     // u8: 1 if SU_DB came from BEADS_CACHE_DIR
#define SC_DB_RAW_P             400     // STR: exact database_path string for <database-authority sha256=...>
#define SC_DB_RAW_N             408
#define SC_ONLY_PATHS           416     // u8: 1 for setup_settings
#define SC_FOUND                417     // u8: 1 once the tracker's folder is found
#define SC_JSONL_OUTSIDE        418     // u8: 1 if BEADS_JSONL points outside SU_DIR (non-sync storage cmd)
#define SC_OVERRIDE_DIR         424     // const char *: explicit routed beads_dir for setup_open_dir
#define SC_SIZE                 512

BSS_SYM(g_setup_cfg, SC_SIZE, 4)

TEXT

// Load st_mode from stat buffer in `base` into `dst`
.macro LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

// Load st_nlink from stat buffer in `base` into `dst`
.macro LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

// Load (st_dev, st_ino) from stat buffer in `base`
.macro LOAD_DEV_INO ddev, dino, base
#ifdef OS_MAC
    ldrsw \ddev, [\base, #0]
#else
    ldr \ddev, [\base, #0]
#endif
    ldr \dino, [\base, #STAT_INO_OFF]
.endm

// ============================================================================
// Basic byte / string / vector / file helpers
// ============================================================================

// s_c_len(x0 = C string) -> x0 length (leaf)
s_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// s_utf8_len(x0 = C string): byte length if valid UTF-8 (RFC 3629), or -1
s_utf8_len:
    mov x1, x0
1:  ldrb w2, [x0]
    cbz w2, 9f
    tbz w2, #7, 2f
    cmp w2, #0xC2
    b.lo 8f
    cmp w2, #0xDF
    b.hi 3f
    ldrb w3, [x0, #1]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #2
    b 1b
2:  add x0, x0, #1
    b 1b
3:  cmp w2, #0xEF
    b.hi 5f
    ldrb w3, [x0, #1]
    cmp w2, #0xE0
    b.ne 31f
    cmp w3, #0xA0
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 33f
31: cmp w2, #0xED
    b.ne 32f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x9F
    b.hi 8f
    b 33f
32: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
33: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #3
    b 1b
5:  cmp w2, #0xF4
    b.hi 8f
    ldrb w3, [x0, #1]
    cmp w2, #0xF0
    b.ne 51f
    cmp w3, #0x90
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 53f
51: cmp w2, #0xF4
    b.ne 52f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x8F
    b.hi 8f
    b 53f
52: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
53: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    ldrb w3, [x0, #3]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #4
    b 1b
8:  mov x0, #-1
    ret
9:  sub x0, x0, x1
    ret

// s_starts(x0 = C str, x1 = prefix C str): 1 if str starts with prefix, else 0
s_starts:
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// s_starts_n(x0 = ptr, x1 = len, x2 = prefix C str): 1 if ptr[0..len) starts with C str, else 0
s_starts_n:
1:  ldrb w3, [x2], #1
    cbz w3, 2f
    cbz x1, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// s_memeq(x0 = a, x1 = a_n, x2 = b, x3 = b_n): 1 if equal, else 0
s_memeq:
    cmp x1, x3
    b.ne 3f
1:  cbz x1, 2f
    ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    cmp w4, w5
    b.ne 3f
    sub x1, x1, #1
    b 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// s_memeq_c(x0 = ptr, x1 = len, x2 = C string): 1 if equal, else 0
s_memeq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cbz w3, 3f
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// s_copy_c(x0 = dst, x1 = src C string): copies including NUL, returns dst at NUL
s_copy_c:
1:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, #1
    ret

// s_copy_n(x0 = dst, x1 = src, x2 = len): copies len bytes, returns dst + len
s_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// s_dup_z(x0 = p, x1 = n): arena-allocated copy with trailing NUL. Returns x0 = ptr, x1 = n.
s_dup_z:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x1, x19
    mov x2, x20
    bl s_copy_n
    strb wzr, [x0]
    sub x0, x0, x20
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_strip_sp_tab(x0 = p, x1 = n): strips ASCII ' ' and '\t' from both ends -> x0 = p', x1 = n'
s_strip_sp_tab:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.ne 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #' '
    b.eq 21f
    cmp w2, #'\t'
    b.ne 3f
21: sub x1, x1, #1
    b 2b
3:  ret

// s_trim_ascii_ws(x0 = p, x1 = n): strips ' ', '\t', '\n', '\r', '\v', '\f' from both ends -> x0, x1
s_trim_ascii_ws:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    sub w3, w2, #9
    cmp w3, #4                      // 9..13 (\t, \n, \v, \f, \r)
    b.hi 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x4, x1, #1
    ldrb w2, [x0, x4]
    cmp w2, #' '
    b.eq 21f
    sub w3, w2, #9
    cmp w3, #4
    b.hi 3f
21: sub x1, x1, #1
    b 2b
3:  ret

// s_trim_uni_impl(x0 = p, x1 = n): trims Unicode White_Space (via white() in record.S) from both ends -> x0, x1
s_trim_uni_impl:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0                     // trimmed start
    mov x21, x19                    // scan cur
    mov x22, x19                    // last non-white end
1:  cmp x21, x20
    b.hs 2f
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbnz x0, 11f
    // Not whitespace: advance one UTF-8 byte (or char; non-ws bytes advance at least 1, check UTF-8 lead)
    ldrb w2, [x21]
    mov x3, #1
    tbz w2, #7, 12f
    cmp w2, #0xE0
    b.lo 13f
    cmp w2, #0xF0
    b.lo 14f
    mov x3, #4
    b 12f
13: mov x3, #2
    b 12f
14: mov x3, #3
12: add x21, x21, x3
    cmp x21, x20
    csel x21, x20, x21, hi
    mov x22, x21
    b 1b
11: add x21, x21, x0
    b 1b
2:  mov x0, x19
    sub x1, x22, x19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_vec_push(x0 = YVEC *, x1 = elem_size): appends one zeroed element, returns its address
y_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #YV_PTR]    // ptr, len
    ldr x9, [x19, #YV_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #YV_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #YV_PTR]
    mul x2, x22, x20
    mov x1, x21
    mov x21, x0
    bl s_copy_n
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #YV_LEN]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_buf_push(x0 = YVEC * (byte buffer), x1 = src, x2 = len): appends bytes to growable byte buffer
y_buf_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x9, x22, [x19, #YV_PTR]     // ptr, len
    ldr x10, [x19, #YV_CAP]
    add x11, x22, x21               // needed
    cmp x11, x10
    b.ls 2f
    // Grow cap until >= needed (min 32)
    mov x12, #32
    cmp x10, x12
    csel x10, x10, x12, hs
1:  cmp x10, x11
    b.hs 11f
    lsl x10, x10, #1
    b 1b
11: str x10, [x19, #YV_CAP]
    mov x0, x10
    bl SYM(arena_alloc)
    ldr x1, [x19, #YV_PTR]
    str x0, [x19, #YV_PTR]
    mov x2, x22
    bl s_copy_n
2:  ldr x9, [x19, #YV_PTR]
    add x0, x9, x22
    mov x1, x20
    mov x2, x21
    bl s_copy_n
    add x22, x22, x21
    str x22, [x19, #YV_LEN]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_buf_push_b(x0 = YVEC *, w1 = byte): appends 1 byte
y_buf_push_b:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl y_buf_push
    ldp x29, x30, [sp], #32
    ret

// s_map_reg(x0 = path, w1 = open_flags, x2 = STR *out):
// Opens path, verifies S_IFREG, mmaps if non-empty, closes fd.
// Returns 0 = mapped, 1 = ENOENT/ENOTDIR, -E_ACCES/-E_ISDIR on permission/directory, else -1.
s_map_reg:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    stp xzr, xzr, [x19]
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 6f
    cmn x0, #E_NOTDIR
    b.eq 6f
    cmn x0, #E_ACCES
    b.eq 9f
    cmn x0, #E_ISDIR
    b.eq 9f
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 7f
    add x9, sp, #48
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.eq 71f
    cmp w2, #S_IFREG
    b.ne 7f
    ldr x21, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x21, 5f
    mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, 7f
    stp x0, x21, [x19]
5:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
71: mov x0, x20
    bl SYM(sys_close)
    mov x0, #-E_ISDIR
    b 9f
7:  mov x0, x20
    bl SYM(sys_close)
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// s_cat2(x0 = p1, x1 = n1, x2 = p2, x3 = n2, x4 = STR *out): arena-allocated concatenation with trailing NUL.
s_cat2:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x24, x20, x22
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x1, x19
    mov x2, x20
    bl s_copy_n
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    ldr x0, [sp, #64]
    stp x0, x24, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Component 1: YAML 1.2 (serde_norway 0.9.42 subset) parser
// ============================================================================

// y_hex_val(w0 = byte) -> w0 = 0..15 or 255
y_hex_val:
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls 1f
    orr w1, w0, #0x20
    sub w1, w1, #'a'
    cmp w1, #5
    b.hi 2f
    add w0, w1, #10
    ret
1:  mov w0, w1
    ret
2:  mov w0, #255
    ret

// y_parse_u128_rad(x0 = digits, x1 = len, w2 = rad [2,8,10,16]):
// Parses unsigned integer up to 2^128-1.
// Returns x0 = 0 ok (x1 = lo, x2 = hi), x0 = 1 overflow (>2^128-1), x0 = -1 invalid digit / empty.
y_parse_u128_rad:
    cbz x1, 9f
    mov x3, #0                      // lo
    mov x4, #0                      // hi
    mov x5, #0                      // overflow flag
    mov w6, w2                      // rad
1:  cbz x1, 8f
    ldrb w7, [x0], #1
    sub x1, x1, #1
    // digit value into w8
    sub w8, w7, #'0'
    cmp w8, #9
    b.ls 11f
    orr w8, w7, #0x20
    sub w8, w8, #'a'
    cmp w8, #5
    b.hi 9f
    add w8, w8, #10
11: cmp w8, w6
    b.hs 9f
    cbnz x5, 1b                     // already overflowed; still validate remaining digits!
    // Multiply (x4:x3) by rad (2, 8, 10, 16)
    cmp w6, #10
    b.eq 2f
    // Power of 2: shift count k = 1 (rad=2), 3 (rad=8), 4 (rad=16)
    mov w9, #1
    cmp w6, #8
    csel w9, w9, w9, ne
    b.ne 12f
    mov w9, #3
    b 13f
12: cmp w6, #16
    b.ne 13f
    mov w9, #4
13: // Check top k bits of hi
    mov w10, #64
    sub w10, w10, w9
    lsr x11, x4, x10
    cbnz x11, 7f
    lsl x4, x4, x9
    lsr x11, x3, x10
    orr x4, x4, x11
    lsl x3, x3, x9
    b 3f
2:  // Multiply (x4:x3) by 10: t = (x4:x3)*2, u = t*4, sum = u + t
    lsr x11, x4, #61                // if top 3 bits of hi != 0, *8 overflows!
    cbnz x11, 7f
    // t = (hi:lo) << 1
    lsl x9, x4, #1
    lsr x11, x3, #63
    orr x9, x9, x11                 // t_hi
    lsl x10, x3, #1                 // t_lo
    // u = (hi:lo) << 3
    lsl x12, x4, #3
    lsr x11, x3, #61
    orr x12, x12, x11               // u_hi
    lsl x13, x3, #3                 // u_lo
    // sum_lo = u_lo + t_lo
    add x3, x13, x10
    cmp x3, x13
    cset x14, lo                    // carry
    // sum_hi = u_hi + t_hi + carry
    add x15, x12, x9
    cmp x15, x12
    b.lo 7f
    add x4, x15, x14
    cmp x4, x15
    b.lo 7f
3:  // Add digit x8 to (x4:x3)
    uxtw x8, w8
    add x9, x3, x8
    cmp x9, x3
    cset x14, lo
    mov x3, x9
    add x10, x4, x14
    cmp x10, x4
    b.lo 7f
    mov x4, x10
    b 1b
7:  mov x5, #1
    b 1b
8:  mov x0, x5
    mov x1, x3
    mov x2, x4
    ret
9:  mov x0, #-1
    ret

// int64_t yaml_is_int128_rejected(const uint8_t *p, uint64_t n):
// 1 if 65..128-bit integer literal rejected by serde_norway 0.9.42 (S13.1.2 / S41.1), else 0.
FN(yaml_is_int128_rejected)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // is_neg = 0
    cbz x20, 8f
    ldrb w2, [x19]
    cmp w2, #'-'
    b.ne 1f
    mov x21, #1
    add x19, x19, #1
    sub x20, x20, #1
    b 2f
1:  cmp w2, #'+'
    b.ne 2f
    add x19, x19, #1
    sub x20, x20, #1
2:  cbz x20, 8f
    // Check 0x / 0o / 0b
    cmp x20, #2
    b.ls 3f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.ne 3f
    ldrb w3, [x19, #1]
    mov w4, #16
    cmp w3, #'x'
    b.eq 21f
    mov w4, #8
    cmp w3, #'o'
    b.eq 21f
    mov w4, #2
    cmp w3, #'b'
    b.ne 3f
21: add x0, x19, #2
    sub x1, x20, #2
    mov w2, w4
    bl y_parse_u128_rad
    b 4f
3:  // Decimal: reject multi-digit leading zero ("00...")
    cmp x20, #1
    b.ls 31f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.eq 8f
31: mov x0, x19
    mov x1, x20
    mov w2, #10
    bl y_parse_u128_rad
4:  cbnz x0, 8f                     // -1 invalid or 1 (>2^128-1) -> NOT rejected
    // Valid u128 in (x2:x1)
    cbnz x21, 5f
    // Unsigned: rejected iff hi != 0 (> MAX_U64)
    cmp x2, #0
    cset x0, ne
    b 9f
5:  // Negative: rejected iff MAX_I64_NEG (2^63) < n <= MAX_I128_NEG (2^127)
    mov x3, #(1 << 63)
    cbnz x2, 51f
    cmp x1, x3
    cset x0, hi
    b 9f
51: cmp x2, x3
    b.lo 6f
    b.hi 8f
    // hi == 2^63: rejected iff lo == 0
    cmp x1, #0
    cset x0, eq
    b 9f
6:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(yaml_is_int128_rejected)

// int64_t yaml_is_usable_prefix(const uint8_t *p, uint64_t n):
// Exact S13.1.1 rule (setup.rt::is_usable_prefix): returns 1 if an ASCII alnum appears before 64 sign chars in "_-.:#".
FN(yaml_is_usable_prefix)
    mov x2, #0                      // signs count
1:  cbz x1, 8f
    ldrb w3, [x0], #1
    sub x1, x1, #1
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 7f
    orr w4, w3, #0x20
    sub w4, w4, #'a'
    cmp w4, #25
    b.ls 7f
    cmp w3, #'_'
    b.eq 2f
    cmp w3, #'-'
    b.eq 2f
    cmp w3, #'.'
    b.eq 2f
    cmp w3, #':'
    b.eq 2f
    cmp w3, #'#'
    b.ne 1b
2:  add x2, x2, #1
    cmp x2, #64
    b.eq 8f
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret
END(yaml_is_usable_prefix)

// y_is_printable(x0 = p, x1 = n): 1 if valid UTF-8 and printable YAML bytes (setup.rt::is_printable), else 0
y_is_printable:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl SYM(k_utf8)
    cbz x0, 8f
    mov x2, #0                      // at
1:  cmp x2, x20
    b.hs 7f
    ldrb w3, [x19, x2]              // one
    add x4, x2, #1
    mov w5, #0
    cmp x4, x20
    b.hs 11f
    ldrb w5, [x19, x4]              // next
11: add x4, x2, #2
    mov w6, #0
    cmp x4, x20
    b.hs 12f
    ldrb w6, [x19, x4]              // third
12: cmp w3, #0x7F
    b.eq 8f
    cmp w3, #32
    b.hs 2f
    cmp w3, #9
    b.eq 3f
    cmp w3, #10
    b.eq 3f
    cmp w3, #13
    b.ne 8f
    cmp w5, #10
    b.ne 8f
    b 3f
2:  cmp w3, #194
    b.ne 21f
    cmp w5, #128
    b.lo 3f
    cmp w5, #159
    b.ls 8f
    b 3f
21: cmp w3, #226
    b.ne 22f
    cmp w5, #128
    b.ne 3f
    cmp w6, #168
    b.eq 8f
    cmp w6, #169
    b.eq 8f
    b 3f
22: cmp w3, #239
    b.ne 3f
    cmp w5, #187
    b.ne 23f
    cmp w6, #191
    b.eq 8f
    b 3f
23: cmp w5, #191
    b.ne 3f
    cmp w6, #190
    b.eq 8f
    cmp w6, #191
    b.eq 8f
3:  add x2, x2, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_is_sign(w0 = byte): 1 if in "-?:,[]{}#&*!|>'\"%@`", else 0
y_is_sign:
    ADDR x1, yaml_signs
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    cmp w0, w2
    b.ne 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// y_has_colon_tab(x0 = p, x1 = n): 1 if ":\t" occurs, else 0
y_has_colon_tab:
    cmp x1, #2
    b.lo 2f
    sub x1, x1, #1
1:  ldrb w2, [x0], #1
    cmp w2, #':'
    b.ne 11f
    ldrb w3, [x0]
    cmp w3, #'\t'
    b.eq 3f
11: subs x1, x1, #1
    b.ne 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// y_tab_first(x0 = p, x1 = n): 1 if first non-' ' byte is '\t', else 0
y_tab_first:
1:  cbz x1, 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.ne 11f
    add x0, x0, #1
    sub x1, x1, #1
    b 1b
11: cmp w2, #'\t'
    cset x0, eq
    ret
2:  mov x0, #0
    ret

// y_is_item(x0 = p, x1 = n): 1 if "-" or "- " or "-\n" or "-\r"
y_is_item:
    cbz x1, 2f
    ldrb w2, [x0]
    cmp w2, #'-'
    b.ne 2f
    cmp x1, #1
    b.eq 1f
    ldrb w2, [x0, #1]
    cmp w2, #' '
    b.eq 1f
    cmp w2, #'\n'
    b.eq 1f
    cmp w2, #'\r'
    b.ne 2f
1:  mov x0, #1
    ret
2:  mov x0, #0
    ret

// y_colon(x0 = p, x1 = n): index of first ':' followed by EOL/' '/'\t' outside leading-quote string, or -1
y_colon:
    mov x2, #0                      // at
    mov w3, #0                      // quote
1:  cmp x2, x1
    b.hs 9f
    ldrb w4, [x0, x2]
    cbz w3, 2f
    cmp w3, #'"'
    b.ne 11f
    cmp w4, #'\\'
    b.ne 11f
    add x2, x2, #2
    b 1b
11: cmp w4, w3
    b.ne 13f
    cmp w3, #'\''
    b.ne 12f
    add x5, x2, #1
    cmp x5, x1
    b.hs 12f
    ldrb w6, [x0, x5]
    cmp w6, #'\''
    b.ne 12f
    add x2, x2, #2
    b 1b
12: mov w3, #0
13: add x2, x2, #1
    b 1b
2:  cbnz x2, 21f
    cmp w4, #'"'
    b.eq 20f
    cmp w4, #'\''
    b.ne 21f
20: mov w3, w4
    add x2, x2, #1
    b 1b
21: cmp w4, #':'
    b.ne 13b
    add x5, x2, #1
    cmp x5, x1
    b.hs 8f
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 8f
    cmp w6, #'\t'
    b.eq 8f
    b 13b
8:  mov x0, x2
    ret
9:  mov x0, #-1
    ret

// y_uncommented(x0 = p, x1 = n): strips comment (respecting quotes) and leading/trailing ' '/'\t' -> x0, x1
y_uncommented:
    mov x2, #0                      // at
    mov w3, #0                      // quote
1:  cmp x2, x1
    b.hs 5f
    ldrb w4, [x0, x2]
    cbz w3, 2f
    cmp w3, #'"'
    b.ne 11f
    cmp w4, #'\\'
    b.ne 11f
    add x2, x2, #2
    b 1b
11: cmp w4, w3
    b.ne 13f
    cmp w3, #'\''
    b.ne 12f
    add x5, x2, #1
    cmp x5, x1
    b.hs 12f
    ldrb w6, [x0, x5]
    cmp w6, #'\''
    b.ne 12f
    add x2, x2, #2
    b 1b
12: mov w3, #0
13: add x2, x2, #1
    b 1b
2:  // Outside quote: check if at == 0 or prev is ' '/'\t'
    mov w5, #1
    cbz x2, 21f
    sub x6, x2, #1
    ldrb w6, [x0, x6]
    cmp w6, #' '
    b.eq 21f
    cmp w6, #'\t'
    cset w5, eq
21: cbz w5, 13b
    cmp w4, #'"'
    b.eq 22f
    cmp w4, #'\''
    b.eq 22f
    cmp w4, #'#'
    b.ne 13b
    mov x1, x2
    b 5f
22: mov w3, w4
    add x2, x2, #1
    b 1b
5:  b s_strip_sp_tab

// y_is_yaml_null(x0 = p, x1 = n): 1 if empty, "~", "null", "Null", "NULL"
y_is_yaml_null:
    cbz x1, 8f
    cmp x1, #1
    b.ne 1f
    ldrb w2, [x0]
    cmp w2, #'~'
    cset x0, eq
    ret
1:  cmp x1, #4
    b.ne 9f
    ldr w2, [x0]
    movz w3, #0x756E                // "null"
    movk w3, #0x6C6C, lsl #16
    cmp w2, w3
    b.eq 8f
    movz w3, #0x754E                // "Null"
    movk w3, #0x6C6C, lsl #16
    cmp w2, w3
    b.eq 8f
    movz w3, #0x554E                // "NULL"
    movk w3, #0x4C4C, lsl #16
    cmp w2, w3
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// y_is_yaml_bool(x0 = p, x1 = n): returns 1 for true/True/TRUE, 0 for false/False/FALSE, -1 otherwise
y_is_yaml_bool:
    cmp x1, #4
    b.ne 1f
    ldr w2, [x0]
    movz w3, #0x7274                // "true"
    movk w3, #0x6575, lsl #16
    cmp w2, w3
    b.eq 7f
    movz w3, #0x7254                // "True"
    movk w3, #0x6575, lsl #16
    cmp w2, w3
    b.eq 7f
    movz w3, #0x5254                // "TRUE"
    movk w3, #0x4555, lsl #16
    cmp w2, w3
    b.eq 7f
    b 9f
1:  cmp x1, #5
    b.ne 9f
    ldr w2, [x0]
    ldrb w4, [x0, #4]
    movz w3, #0x6166                // "fals"
    movk w3, #0x736C, lsl #16
    cmp w2, w3
    b.ne 11f
    cmp w4, #'e'
    b.eq 6f
    b 9f
11: movz w3, #0x6146                // "Fals"
    movk w3, #0x736C, lsl #16
    cmp w2, w3
    b.ne 12f
    cmp w4, #'e'
    b.eq 6f
    b 9f
12: movz w3, #0x4146                // "FALS"
    movk w3, #0x534C, lsl #16
    cmp w2, w3
    b.ne 9f
    cmp w4, #'E'
    b.eq 6f
9:  mov x0, #-1
    ret
6:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// y_encode_utf8(x0 = YVEC *buf, w1 = codepoint <= 0x10FFFF)
y_encode_utf8:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x2, sp, #16
    cmp w1, #0x80
    b.hs 1f
    strb w1, [x2]
    mov x3, #1
    b 4f
1:  cmp w1, #0x800
    b.hs 2f
    lsr w4, w1, #6
    orr w4, w4, #0xC0
    and w5, w1, #0x3F
    orr w5, w5, #0x80
    strb w4, [x2, #0]
    strb w5, [x2, #1]
    mov x3, #2
    b 4f
2:  cmp w1, #0x10000
    b.hs 3f
    lsr w4, w1, #12
    orr w4, w4, #0xE0
    lsr w5, w1, #6
    and w5, w5, #0x3F
    orr w5, w5, #0x80
    and w6, w1, #0x3F
    orr w6, w6, #0x80
    strb w4, [x2, #0]
    strb w5, [x2, #1]
    strb w6, [x2, #2]
    mov x3, #3
    b 4f
3:  lsr w4, w1, #18
    orr w4, w4, #0xF0
    lsr w5, w1, #12
    and w5, w5, #0x3F
    orr w5, w5, #0x80
    lsr w6, w1, #6
    and w6, w6, #0x3F
    orr w6, w6, #0x80
    and w7, w1, #0x3F
    orr w7, w7, #0x80
    strb w4, [x2, #0]
    strb w5, [x2, #1]
    strb w6, [x2, #2]
    strb w7, [x2, #3]
    mov x3, #4
4:  mov x1, x2
    mov x2, x3
    bl y_buf_push
    ldp x29, x30, [sp], #32
    ret

// y_unescape_double(x0 = inside_p, x1 = inside_n, x2 = STR *out): 0 ok, -1 invalid
y_unescape_double:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // out STR*
    add x22, sp, #64                // YVEC buf (32 bytes)
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
1:  cmp x19, x20
    b.hs 8f
    ldrb w2, [x19], #1
    cmp w2, #'"'
    b.eq 9f
    cmp w2, #'\\'
    b.eq 2f
    mov x0, x22
    mov w1, w2
    bl y_buf_push_b
    b 1b
2:  cmp x19, x20
    b.hs 9f
    ldrb w2, [x19], #1
    cmp w2, #'\\'
    b.eq 20f
    cmp w2, #'"'
    b.eq 20f
    cmp w2, #'/'
    b.eq 20f
    cmp w2, #' '
    b.eq 20f
    cmp w2, #'\t'
    b.eq 20f
    cmp w2, #'0'
    b.ne 21f
    mov w2, #0
    b 20f
21: cmp w2, #'a'
    b.ne 22f
    mov w2, #7
    b 20f
22: cmp w2, #'b'
    b.ne 23f
    mov w2, #8
    b 20f
23: cmp w2, #'t'
    b.ne 24f
    mov w2, #9
    b 20f
24: cmp w2, #'n'
    b.ne 25f
    mov w2, #10
    b 20f
25: cmp w2, #'v'
    b.ne 26f
    mov w2, #11
    b 20f
26: cmp w2, #'f'
    b.ne 27f
    mov w2, #12
    b 20f
27: cmp w2, #'r'
    b.ne 28f
    mov w2, #13
    b 20f
28: cmp w2, #'e'
    b.ne 29f
    mov w2, #27
    b 20f
29: cmp w2, #'\n'
    b.eq 1b                         // \<LF> -> nothing
    cmp w2, #'\r'
    b.ne 30f
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'\n'
    b.ne 9f
    add x19, x19, #1
    b 1b
30: cmp w2, #'x'
    b.eq 31f
    cmp w2, #'u'
    b.eq 32f
    cmp w2, #'U'
    b.eq 33f
    b 9f
31: // \xHH
    sub x3, x20, x19
    cmp x3, #2
    b.lo 9f
    ldrb w0, [x19, #0]
    bl y_hex_val
    cmp w0, #16
    b.hs 9f
    lsl w23, w0, #4
    ldrb w0, [x19, #1]
    bl y_hex_val
    cmp w0, #16
    b.hs 9f
    orr w1, w23, w0
    add x19, x19, #2
    mov x0, x22
    bl y_encode_utf8
    b 1b
32: // \uHHHH
    sub x3, x20, x19
    cmp x3, #4
    b.lo 9f
    mov w23, #0
    mov x4, #0
321: ldrb w0, [x19, x4]
    bl y_hex_val
    cmp w0, #16
    b.hs 9f
    lsl w23, w23, #4
    orr w23, w23, w0
    add x4, x4, #1
    cmp x4, #4
    b.lo 321b
    add x19, x19, #4
    // Reject surrogate 0xD800..0xDFFF (cp >> 11 == 0x1B)
    lsr w3, w23, #11
    cmp w3, #0x1B
    b.eq 9f
    mov x0, x22
    mov w1, w23
    bl y_encode_utf8
    b 1b
33: // \UHHHHHHHH
    sub x3, x20, x19
    cmp x3, #8
    b.lo 9f
    mov w23, #0
    mov x4, #0
331: ldrb w0, [x19, x4]
    bl y_hex_val
    cmp w0, #16
    b.hs 9f
    cmp x4, #2
    b.hs 332f
    cbnz w0, 9f                     // top 2 hex digits must be 0
332: lsl w23, w23, #4
    orr w23, w23, w0
    add x4, x4, #1
    cmp x4, #8
    b.lo 331b
    add x19, x19, #8
    movz w3, #0xFFFF
    movk w3, #0x10, lsl #16         // 0x10FFFF
    cmp w23, w3
    b.hi 9f
    lsr w3, w23, #11
    cmp w3, #0x1B
    b.eq 9f
    mov x0, x22
    mov w1, w23
    bl y_encode_utf8
    b 1b
20: mov x0, x22
    mov w1, w2
    bl y_buf_push_b
    b 1b
8:  ldp x0, x1, [x22, #YV_PTR]
    cbnz x0, 81f
    ADDR x0, str_empty_lit
81: stp x0, x1, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// y_unescape_single(x0 = inside_p, x1 = inside_n, x2 = STR *out): 0 ok, -1 invalid
y_unescape_single:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    add x22, sp, #48
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
1:  cmp x19, x20
    b.hs 8f
    ldrb w2, [x19], #1
    cmp w2, #'\''
    b.ne 2f
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'\''
    b.ne 9f
    add x19, x19, #1
2:  mov x0, x22
    mov w1, w2
    bl y_buf_push_b
    b 1b
8:  ldp x0, x1, [x22, #YV_PTR]
    cbnz x0, 81f
    ADDR x0, str_empty_lit
81: stp x0, x1, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// y_u64_to_str(x0 = val, w1 = neg_flag, x2 = STR *out): formats integer in arena
y_u64_to_str:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    add x3, sp, #72                 // end of temp digit buffer
    mov x4, x3
    mov x5, #10
    cbnz x0, 1f
    mov w1, #0                      // -0 -> "0"
    mov w6, #'0'
    sub x4, x4, #1
    strb w6, [x4]
    b 2f
1:  cbz x0, 2f
    udiv x6, x0, x5
    msub x7, x6, x5, x0
    add w7, w7, #'0'
    sub x4, x4, #1
    strb w7, [x4]
    mov x0, x6
    b 1b
2:  cbz w1, 3f
    mov w6, #'-'
    sub x4, x4, #1
    strb w6, [x4]
3:  sub x20, x3, x4                 // len
    mov x0, x4
    mov x1, x20
    bl s_dup_z
    stp x0, x1, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// y_format_float(x0 = p, x1 = n, x2 = STR *out):
// Matches setup_more.rt::format_yaml_float + .inf/.nan canonicalization.
// Returns 1 if formatted into *out, 0 if not a YAML float (caller keeps raw).
y_format_float:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // raw_p
    mov x20, x1                     // raw_n
    mov x21, x2                     // out STR*
    cbz x20, 8f
    cmp x20, #1000
    b.hi 8f

    // Check .inf / .Inf / .INF / +.inf / -.inf / .nan / .NaN / .NAN
    mov x22, #0                     // neg = 0
    mov x23, x19                    // body_p
    mov x24, x20                    // body_n
    ldrb w3, [x23]
    cmp w3, #'-'
    b.ne 1f
    mov x22, #1
    add x23, x23, #1
    sub x24, x24, #1
    b 11f
1:  cmp w3, #'+'
    b.ne 11f
    add x23, x23, #1
    sub x24, x24, #1
11: cmp x24, #4
    b.ne 2f
    ldrb w3, [x23]
    cmp w3, #'.'
    b.ne 2f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_inf1
    bl s_memeq_c
    cbnz x0, 12f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_inf2
    bl s_memeq_c
    cbnz x0, 12f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_inf3
    bl s_memeq_c
    cbnz x0, 12f
    // Check .nan / .NaN / .NAN ONLY when unsigned (x23 == x19)
    cmp x23, x19
    b.ne 2f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_nan1
    bl s_memeq_c
    cbnz x0, 13f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_nan2
    bl s_memeq_c
    cbnz x0, 13f
    mov x0, x23
    mov x1, #4
    ADDR x2, y_lit_nan3
    bl s_memeq_c
    cbz x0, 2f
13: ADDR x0, y_lit_nan1
    mov x1, #4
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
12: cbnz x22, 121f
    ADDR x0, y_lit_inf1
    mov x1, #4
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
121: ADDR x0, y_lit_ninf
    mov x1, #5
    stp x0, x1, [x21]
    mov x0, #1
    b 9f

2:  // Find 'e'/'E' in body [x23..x23+x24)
    cbz x24, 8f
    mov x25, #0                     // e_idx
21: cmp x25, x24
    b.hs 22f
    ldrb w3, [x23, x25]
    orr w3, w3, #0x20
    cmp w3, #'e'
    b.eq 22f
    add x25, x25, #1
    b 21b
22: // Parse exponent if has_exp (x25 < x24)
    mov x26, #0                     // exp_neg
    mov x27, #0                     // exp_u
    cmp x25, x24
    b.hs 3f
    add x3, x23, x25
    add x3, x3, #1                  // exp_raw_p
    sub x4, x24, x25
    sub x4, x4, #1                  // exp_raw_n
    cbz x4, 8f
    ldrb w5, [x3]
    cmp w5, #'-'
    b.ne 23f
    mov x26, #1
    add x3, x3, #1
    sub x4, x4, #1
    b 24f
23: cmp w5, #'+'
    b.ne 24f
    add x3, x3, #1
    sub x4, x4, #1
24: cbz x4, 8f
    mov x5, #0                      // exp acc
25: cbz x4, 26f
    ldrb w6, [x3], #1
    sub x4, x4, #1
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 8f
    mov x7, #10
    mul x5, x5, x7
    uxtw x6, w6
    add x5, x5, x6
    cmp x5, #15
    b.hi 8f                         // |exp| > 15 -> leave raw
    b 25b
26: mov x27, x5
    // For negative exponent > 5 (like 1e-15), serde_norway keeps scientific notation
    cbz x26, 3f
    cmp x27, #5
    b.hi 8f

3:  // Split mantissa [x23..x23+x25) at '.'
    mov x3, #0                      // dot_idx
31: cmp x3, x25
    b.hs 32f
    ldrb w4, [x23, x3]
    cmp w4, #'.'
    b.eq 32f
    add x3, x3, #1
    b 31b
32: // Must have dot OR exp
    cmp x3, x25
    b.lo 33f
    cmp x25, x24
    b.hs 8f
33: // int_part = [x23, len=x3), frac_part = [x23+x3+1, len=x25-x3-1 if has_dot else 0)
    mov x4, #0                      // frac_n
    cmp x3, x25
    b.hs 34f
    sub x4, x25, x3
    sub x4, x4, #1
34: add x5, x3, x4                  // total digits
    cbz x5, 8f
    // Validate int_part digits
    mov x6, #0
35: cmp x6, x3
    b.hs 36f
    ldrb w7, [x23, x6]
    sub w7, w7, #'0'
    cmp w7, #9
    b.hi 8f
    add x6, x6, #1
    b 35b
36: // Validate frac_part digits
    cbz x4, 37f
    add x7, x23, x3
    add x7, x7, #1
    mov x6, #0
361: cmp x6, x4
    b.hs 37f
    ldrb w8, [x7, x6]
    sub w8, w8, #'0'
    cmp w8, #9
    b.hi 8f
    add x6, x6, #1
    b 361b
37: // Reject multi-digit leading zero on int_part ONLY when there is no dot (actually 00.5 -> 0.5 in br; 00e1 -> check!)
    // Build concatenated digits buffer in arena: digits_n = x3 + x4, int_len = x3
    str x3, [sp, #96]               // save int_len
    str x4, [sp, #104]              // save frac_n
    add x28, x3, x4                 // digits_n
    add x0, x28, #32                // room for digits + shift
    bl SYM(arena_alloc)
    str x0, [sp, #112]              // digits_p
    mov x1, x23
    ldr x2, [sp, #96]
    bl s_copy_n
    ldr x4, [sp, #104]
    cbz x4, 38f
    ldr x3, [sp, #96]
    add x1, x23, x3
    add x1, x1, #1
    mov x2, x4
    bl s_copy_n
38: // Build formatted output into YVEC at sp+96? Wait: use arena alloc of size digits_n + 40!
    add x0, x28, #40
    bl SYM(arena_alloc)
    mov x19, x0                     // out_start
    mov x20, x0                     // out_cur
    cbz x22, 4f
    mov w3, #'-'
    strb w3, [x20], #1
4:  ldr x3, [sp, #96]               // int_len
    ldr x4, [sp, #112]              // digits_p
    cbz x26, 5f
    // exp_neg == 1
    cmp x27, x3
    b.hs 42f
    // pos = int_len - exp_u
    sub x5, x3, x27
    // strip leading zeros of digits[0..pos)
    mov x6, #0
41: add x7, x6, #1
    cmp x7, x5
    b.hs 411f
    ldrb w8, [x4, x6]
    cmp w8, #'0'
    b.ne 411f
    add x6, x6, #1
    b 41b
411: mov x0, x20
    add x1, x4, x6
    sub x2, x5, x6
    bl s_copy_n
    mov x20, x0
    mov w8, #'.'
    strb w8, [x20], #1
    // strip trailing zeros of digits[pos..digits_n)
    sub x6, x28, x5                 // rem len
    add x7, x4, x5
    mov x8, #0                      // keep
    mov x9, #0
412: cmp x9, x6
    b.hs 413f
    ldrb w10, [x7, x9]
    add x9, x9, #1
    cmp w10, #'0'
    csel x8, x9, x8, ne
    b 412b
413: cbnz x8, 414f
    mov w10, #'0'
    strb w10, [x20], #1
    b 6f
414: mov x0, x20
    mov x1, x7
    mov x2, x8
    bl s_copy_n
    mov x20, x0
    b 6f
42: // exp_u >= int_len: "0." + (exp_u - int_len)*'0' + digits, strip trailing zeros
    mov w8, #'0'
    strb w8, [x20], #1
    mov w8, #'.'
    strb w8, [x20], #1
    // Find last non-zero in digits[0..digits_n)
    mov x8, #0
    mov x9, #0
421: cmp x9, x28
    b.hs 422f
    ldrb w10, [x4, x9]
    add x9, x9, #1
    cmp w10, #'0'
    csel x8, x9, x8, ne
    b 421b
422: cbnz x8, 423f
    mov w10, #'0'
    strb w10, [x20], #1
    b 6f
423: sub x5, x27, x3                // leading zeros count
424: cbz x5, 425f
    mov w10, #'0'
    strb w10, [x20], #1
    sub x5, x5, #1
    b 424b
425: mov x0, x20
    mov x1, x4
    mov x2, x8
    bl s_copy_n
    mov x20, x0
    b 6f

5:  // exp_neg == 0: pos = int_len + exp_u
    add x5, x3, x27
    cmp x28, x5
    b.hi 52f
    // digits_n <= pos: whole = digits + (pos - digits_n)*'0', strip leading zeros, then ".0"
    // Append (pos - digits_n) zeros onto digits buffer (we allocated +32 extra!)
    sub x6, x5, x28
    add x7, x4, x28
51: cbz x6, 511f
    mov w8, #'0'
    strb w8, [x7], #1
    sub x6, x6, #1
    b 51b
511: mov x6, #0
512: add x7, x6, #1
    cmp x7, x5
    b.hs 513f
    ldrb w8, [x4, x6]
    cmp w8, #'0'
    b.ne 513f
    add x6, x6, #1
    b 512b
513: mov x0, x20
    add x1, x4, x6
    sub x2, x5, x6
    bl s_copy_n
    mov x20, x0
    mov w8, #'.'
    strb w8, [x20], #1
    mov w8, #'0'
    strb w8, [x20], #1
    b 6f
52: // pos < digits_n: strip lead zeros of [0..pos), '.', strip trail zeros of [pos..digits_n)
    cbnz x5, 520f
    mov w8, #'0'
    strb w8, [x20], #1
    b 5225f
520: mov x6, #0
521: add x7, x6, #1
    cmp x7, x5
    b.hs 522f
    ldrb w8, [x4, x6]
    cmp w8, #'0'
    b.ne 522f
    add x6, x6, #1
    b 521b
522: mov x0, x20
    add x1, x4, x6
    sub x2, x5, x6
    bl s_copy_n
    mov x20, x0
5225: mov w8, #'.'
    strb w8, [x20], #1
    sub x6, x28, x5
    add x7, x4, x5
    mov x8, #0
    mov x9, #0
523: cmp x9, x6
    b.hs 524f
    ldrb w10, [x7, x9]
    add x9, x9, #1
    cmp w10, #'0'
    csel x8, x9, x8, ne
    b 523b
524: cbnz x8, 525f
    mov w10, #'0'
    strb w10, [x20], #1
    b 6f
525: mov x0, x20
    mov x1, x7
    mov x2, x8
    bl s_copy_n
    mov x20, x0

6:  strb wzr, [x20]
    sub x1, x20, x19
    stp x19, x1, [x21]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// y_plain_scalar(x0 = raw_p, x1 = raw_n, x2 = STR *out):
// Formats plain scalar (after null/bool checks). Returns 0 ok, -1 rejected (int128).
y_plain_scalar:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(yaml_is_int128_rejected)
    cbnz x0, 9f

    // Check signed/unsigned 0x, 0o, 0b, +dec, -0
    mov x22, #0                     // neg = 0
    mov x3, x19
    mov x4, x20
    cbz x4, 5f
    ldrb w5, [x3]
    cmp w5, #'-'
    b.ne 1f
    mov x22, #1
    add x3, x3, #1
    sub x4, x4, #1
    b 2f
1:  cmp w5, #'+'
    b.ne 2f
    add x3, x3, #1
    sub x4, x4, #1
2:  cbz x4, 5f
    // Check 0x / 0o / 0b
    cmp x4, #2
    b.ls 3f
    ldrb w5, [x3]
    cmp w5, #'0'
    b.ne 3f
    ldrb w6, [x3, #1]
    mov w2, #16
    cmp w6, #'x'
    b.eq 21f
    mov w2, #8
    cmp w6, #'o'
    b.eq 21f
    mov w2, #2
    cmp w6, #'b'
    b.ne 3f
21: add x0, x3, #2
    sub x1, x4, #2
    bl y_parse_u128_rad
    cbnz x0, 5f                     // invalid or >2^128-1 -> raw
    cbnz x2, 5f                     // > u64 -> raw
    // If neg: must fit in i64 (val <= 2^63)
    cbz x22, 22f
    mov x5, #(1 << 63)
    cmp x1, x5
    b.hi 5f
22: mov x0, x1
    mov w1, w22
    mov x2, x21
    bl y_u64_to_str
    b 8f
3:  // Check +dec or -0 (signed decimal)
    cmp x3, x19
    b.eq 4f                         // unsigned decimal already canonical
    cmp x4, #1
    b.ls 31f
    ldrb w5, [x3]
    cmp w5, #'0'
    b.eq 4f                         // multi-digit leading zero like -00 or +00 stays raw string (or float!)
31: mov x0, x3
    mov x1, x4
    mov w2, #10
    bl y_parse_u128_rad
    cbnz x0, 4f
    cbnz x2, 4f
    cbz x22, 32f
    mov x5, #(1 << 63)
    cmp x1, x5
    b.hi 4f
32: mov x0, x1
    mov w1, w22
    mov x2, x21
    bl y_u64_to_str
    b 8f
4:  // Try float formatting
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl y_format_float
    cbnz x0, 8f
5:  // Keep raw
    stp x19, x20, [x21]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_is_number_key(x0 = p, x1 = n): 1 if YAML number key (non-str), else 0
y_is_number_key:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x20, 8f
    // Check 0x / 0o / 0b (with optional +/-)
    mov x2, x19
    mov x3, x20
    ldrb w4, [x2]
    cmp w4, #'+'
    b.eq 01f
    cmp w4, #'-'
    b.ne 02f
01: add x2, x2, #1
    sub x3, x3, #1
02: cbz x3, 8f
    cmp x3, #2
    b.ls 1f
    ldrb w4, [x2]
    cmp w4, #'0'
    b.ne 1f
    ldrb w5, [x2, #1]
    mov w6, #16
    cmp w5, #'x'
    b.eq 03f
    mov w6, #8
    cmp w5, #'o'
    b.eq 03f
    mov w6, #2
    cmp w5, #'b'
    b.ne 1f
03: add x0, x2, #2
    sub x1, x3, #2
    mov w2, w6
    bl y_parse_u128_rad
    cmn x0, #1
    cset x0, ne
    b 9f
1:  // Decimal int/float: no leading zero if multi-digit without '.'
    cmp x3, #1
    b.ls 11f
    ldrb w4, [x2]
    cmp w4, #'0'
    b.ne 11f
    ldrb w5, [x2, #1]
    cmp w5, #'.'
    b.ne 8f
11: mov x4, #0                      // saw_dot
    mov x5, #0                      // saw_digit
12: cbz x3, 15f
    ldrb w6, [x2], #1
    sub x3, x3, #1
    cmp w6, #'.'
    b.ne 13f
    cbnz x4, 8f
    mov x4, #1
    b 12b
13: sub w6, w6, #'0'
    cmp w6, #9
    b.hi 8f
    mov x5, #1
    b 12b
15: mov x0, x5
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_parse_key(x0 = raw_p, x1 = raw_n, x2 = STR *out_key, x3 = u64 *out_is_str): 0 ok, -1 error
y_parse_key:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cbz x20, 9f
    ldrb w4, [x19]
    cmp w4, #'"'
    b.ne 1f
    cmp x20, #2
    b.lo 9f
    sub x5, x20, #1
    ldrb w6, [x19, x5]
    cmp w6, #'"'
    b.ne 9f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_double
    cbnz x0, 9f
    mov x0, #1
    str x0, [x22]
    b 8f
1:  cmp w4, #'\''
    b.ne 2f
    cmp x20, #2
    b.lo 9f
    sub x5, x20, #1
    ldrb w6, [x19, x5]
    cmp w6, #'\''
    b.ne 9f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_single
    cbnz x0, 9f
    mov x0, #1
    str x0, [x22]
    b 8f
2:  // Reject "<<", '#', is_sign(first)
    cmp x20, #2
    b.lo 21f
    ldrb w5, [x19, #0]
    cmp w5, #'<'
    b.ne 21f
    ldrb w5, [x19, #1]
    cmp w5, #'<'
    b.eq 9f
21: mov x5, #0
22: cmp x5, x20
    b.hs 23f
    ldrb w6, [x19, x5]
    cmp w6, #'#'
    b.eq 9f
    add x5, x5, #1
    b 22b
23: mov w0, w4
    bl y_is_sign
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(yaml_is_int128_rejected)
    cbnz x0, 9f
    stp x19, x20, [x21]
    mov x0, x19
    mov x1, x20
    bl y_is_yaml_null
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    bl y_is_yaml_bool
    cmn x0, #1
    b.ne 3f
    mov x0, x19
    mov x1, x20
    bl y_is_number_key
    cbnz x0, 3f
    mov x0, #1
    str x0, [x22]
    b 8f
3:  str xzr, [x22]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_split_flow_items(x0 = inside_p, x1 = inside_n, x2 = YVEC *out_strs):
// Appends STR items to out_strs (elem_size 16). Returns 0 ok, -1 error.
y_split_flow_items:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out YVEC*
    mov x22, #0                     // start
    mov x23, #0                     // at
    mov x24, #0                     // depth
    mov w25, #0                     // quote
1:  cmp x23, x20
    b.hs 5f
    ldrb w3, [x19, x23]
    cbz w25, 2f
    cmp w25, #'"'
    b.ne 11f
    cmp w3, #'\\'
    b.ne 11f
    add x23, x23, #2
    b 1b
11: cmp w3, w25
    b.ne 13f
    cmp w25, #'\''
    b.ne 12f
    add x4, x23, #1
    cmp x4, x20
    b.hs 12f
    ldrb w5, [x19, x4]
    cmp w5, #'\''
    b.ne 12f
    add x23, x23, #2
    b 1b
12: mov w25, #0
13: add x23, x23, #1
    b 1b
2:  cmp w3, #'"'
    b.eq 20f
    cmp w3, #'\''
    b.eq 20f
    cmp w3, #'['
    b.eq 21f
    cmp w3, #'{'
    b.eq 21f
    cmp w3, #']'
    b.eq 22f
    cmp w3, #'}'
    b.eq 22f
    cmp w3, #','
    b.ne 13b
    cbnz x24, 13b
    // Push stripped(p[start..at))
    add x0, x19, x22
    sub x1, x23, x22
    bl s_strip_sp_tab
    mov x26, x0
    str x1, [sp, #80]
    mov x0, x21
    mov x1, #16
    bl y_vec_push
    ldr x1, [sp, #80]
    stp x26, x1, [x0]
    add x22, x23, #1
    b 13b
20: mov w25, w3
    b 13b
21: add x24, x24, #1
    b 13b
22: cbz x24, 9f
    sub x24, x24, #1
    b 13b
5:  cbnz w25, 9f
    cbnz x24, 9f
    add x0, x19, x22
    sub x1, x20, x22
    bl s_strip_sp_tab
    cbz x1, 51f
    mov x26, x0
    str x1, [sp, #80]
    mov x0, x21
    mov x1, #16
    bl y_vec_push
    ldr x1, [sp, #80]
    stp x26, x1, [x0]
    b 8f
51: ldr x0, [x21, #YV_LEN]
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// y_parse_quoted_or_raw(x0 = raw_p, x1 = raw_n, x2 = STR *out): for !!str tag. 0 ok, -1 err.
y_parse_quoted_or_raw:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x20, 1f
    ADDR x0, str_empty_lit
    stp x0, xzr, [x21]
    mov x0, #0
    b 10f
1:  ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 2f
    cmp x20, #2
    b.lo 9f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'"'
    b.ne 9f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_double
    b 10f
2:  cmp w3, #'\''
    b.ne 3f
    cmp x20, #2
    b.lo 9f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'\''
    b.ne 9f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_single
    b 10f
3:  mov w0, w3
    bl y_is_sign
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl y_colon
    cmn x0, #1
    b.ne 9f
    stp x19, x20, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_parse_scalar(x0 = raw_p, x1 = raw_n, x2 = YAML_NODE *out, x3 = depth): 0 ok, -1 err
y_parse_scalar:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x21, x2                     // out YAML_NODE*
    mov x22, x3                     // depth
    stp xzr, xzr, [x21, #0]
    stp xzr, xzr, [x21, #16]
    cmp x22, #MAX_YAML_DEPTH
    b.hi 99f
    bl s_strip_sp_tab
    mov x19, x0                     // raw_p
    mov x20, x1                     // raw_n
    cbz x20, 90f                    // empty -> YAML_NULL

    ldrb w3, [x19]
    // Tag starting with '!'
    cmp w3, #'!'
    b.ne 10f
    mov x23, #0
1:  cmp x23, x20
    b.hs 2f
    ldrb w4, [x19, x23]
    cmp w4, #' '
    b.eq 2f
    cmp w4, #'\t'
    b.eq 2f
    add x23, x23, #1
    b 1b
2:  add x0, x19, x23
    sub x1, x20, x23
    bl s_strip_sp_tab
    mov x24, x0                     // rest_p
    mov x25, x1                     // rest_n
    mov x0, x19
    mov x1, x23
    ADDR x2, y_tag_str
    bl s_memeq_c
    cbz x0, 3f
    mov x0, x24
    mov x1, x25
    add x2, sp, #80
    bl y_parse_quoted_or_raw
    cbnz x0, 99f
    mov x0, #YAML_SCALAR
    str x0, [x21, #YN_KIND]
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x21, #YN_DATA]
    b 90f
3:  mov x0, x19
    mov x1, x23
    ADDR x2, y_tag_null
    bl s_memeq_c
    cbz x0, 35f
    mov x0, x24
    mov x1, x25
    bl y_is_yaml_null
    cbz x0, 99f
    b 90f                           // YAML_NULL already zeroed
35: mov x0, x19
    mov x1, x23
    ADDR x2, y_tag_bool
    bl s_memeq_c
    cbz x0, 4f
    mov x0, x24
    mov x1, x25
    mov x2, x21
    add x3, x22, #1
    bl y_parse_scalar
    cbnz x0, 99f
    ldr x0, [x21, #YN_KIND]
    cmp x0, #YAML_BOOL
    b.ne 99f
    b 90f
4:  mov x0, x19
    mov x1, x23
    ADDR x2, y_tag_int
    bl s_memeq_c
    cbnz x0, 41f
    mov x0, x19
    mov x1, x23
    ADDR x2, y_tag_float
    bl s_memeq_c
    cbz x0, 99f
41: mov x0, x24
    mov x1, x25
    mov x2, x21
    add x3, x22, #1
    bl y_parse_scalar
    b 100f

10: // Double-quoted "..."
    cmp w3, #'"'
    b.ne 20f
    cmp x20, #2
    b.lo 99f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'"'
    b.ne 99f
    add x0, x19, #1
    sub x1, x20, #2
    add x2, sp, #80
    bl y_unescape_double
    cbnz x0, 99f
    mov x0, #YAML_SCALAR
    str x0, [x21, #YN_KIND]
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x21, #YN_DATA]
    mov x0, #1
    str x0, [x21, #YN_FLAGS]
    b 90f

20: // Single-quoted '...'
    cmp w3, #'\''
    b.ne 30f
    cmp x20, #2
    b.lo 99f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'\''
    b.ne 99f
    add x0, x19, #1
    sub x1, x20, #2
    add x2, sp, #80
    bl y_unescape_single
    cbnz x0, 99f
    mov x0, #YAML_SCALAR
    str x0, [x21, #YN_KIND]
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x21, #YN_DATA]
    mov x0, #1
    str x0, [x21, #YN_FLAGS]
    b 90f

30: // Flow sequence [...]
    cmp w3, #'['
    b.ne 40f
    cmp x20, #2
    b.lo 99f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #']'
    b.ne 99f
    add x0, x19, #1
    sub x1, x20, #2
    bl s_strip_sp_tab
    cbnz x1, 31f
    mov x0, #YAML_SEQ
    str x0, [x21, #YN_KIND]
    b 90f
31: mov x2, x21
    add x3, x22, #1
    bl y_parse_flow_seq
    b 100f

40: // Flow map {...}
    cmp w3, #'{'
    b.ne 50f
    cmp x20, #2
    b.lo 99f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'}'
    b.ne 99f
    add x0, x19, #1
    sub x1, x20, #2
    bl s_strip_sp_tab
    cbnz x1, 41f
    mov x0, #YAML_MAP
    str x0, [x21, #YN_KIND]
    b 90f
41: mov x2, x21
    add x3, x22, #1
    bl y_parse_flow_map
    b 100f

50: // Plain scalar: reject leading indicators (except '-'/'+')
    cmp w3, #'-'
    b.eq 51f
    cmp w3, #'+'
    b.eq 52f
    mov w0, w3
    bl y_is_sign
    cbnz x0, 99f
    b 52f
51: cmp x20, #1
    b.eq 99f
    ldrb w4, [x19, #1]
    cmp w4, #' '
    b.eq 99f
    cmp w4, #'\t'
    b.eq 99f
52: mov x0, x19
    mov x1, x20
    bl y_colon
    cmn x0, #1
    b.ne 99f
    mov x0, x19
    mov x1, x20
    bl y_is_yaml_null
    cbnz x0, 90f                    // YAML_NULL
    mov x0, x19
    mov x1, x20
    bl y_is_yaml_bool
    cmn x0, #1
    b.eq 53f
    mov x1, #YAML_BOOL
    str x1, [x21, #YN_KIND]
    str x0, [x21, #YN_DATA]
    b 90f
53: mov x0, x19
    mov x1, x20
    add x2, sp, #80
    bl y_plain_scalar
    cbnz x0, 99f
    mov x0, #YAML_SCALAR
    str x0, [x21, #YN_KIND]
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x21, #YN_DATA]
90: mov x0, #0
    b 100f
99: mov x0, #-1
100: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// y_parse_flow_seq(x0 = inside_p, x1 = inside_n, x2 = YAML_NODE *out, x3 = depth): 0 ok, -1 err
y_parse_flow_seq:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // out
    mov x20, x3                     // depth
    add x21, sp, #64                // raw items YVEC (32B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    mov x2, x21
    bl y_split_flow_items
    cbnz x0, 9f
    ldp x22, x23, [x21, #YV_PTR]    // items_p, count
    lsl x0, x23, #5                 // count * YN_SIZE (32)
    bl SYM(arena_alloc)
    mov x24, x0                     // nodes array
    mov x21, #0                     // i
1:  cmp x21, x23
    b.hs 8f
    add x3, x22, x21, lsl #4
    ldp x0, x1, [x3]
    cbz x1, 9f                      // empty item rejected
    add x2, x24, x21, lsl #5
    mov x3, x20
    bl y_parse_scalar
    cbnz x0, 9f
    add x21, x21, #1
    b 1b
8:  mov x0, #YAML_SEQ
    str x0, [x19, #YN_KIND]
    stp x24, x23, [x19, #YN_DATA]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// y_parse_flow_map(x0 = inside_p, x1 = inside_n, x2 = YAML_NODE *out, x3 = depth): 0 ok, -1 err
y_parse_flow_map:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x2                     // out
    mov x20, x3                     // depth
    add x21, sp, #96                // raw items YVEC (32B)
    stp xzr, xzr, [x21]
    str xzr, [x21, #16]
    add x22, sp, #128               // entries YVEC (32B)
    stp xzr, xzr, [x22]
    str xzr, [x22, #16]
    mov x2, x21
    bl y_split_flow_items
    cbnz x0, 9f
    ldp x23, x24, [x21, #YV_PTR]    // raw_items_p, count
    mov x25, #0                     // i
1:  cmp x25, x24
    b.hs 8f
    add x3, x23, x25, lsl #4
    ldp x26, x27, [x3]              // item_p, item_n
    mov x0, x26
    mov x1, x27
    bl y_colon
    tbnz x0, #63, 9f
    mov x28, x0                     // colon idx
    // Parse key
    mov x0, x26
    mov x1, x28
    bl s_strip_sp_tab
    // Push temporary entry slot (we keep ALL entries in entries vec so duplicate check covers non-str keys too,
    // and YE_IS_STR tells flatten whether to keep!)
    mov x0, x22
    mov x1, #YE_SIZE
    bl y_vec_push
    mov x21, x0                     // new YAML_ENTRY*
    mov x0, x26
    mov x1, x28
    bl s_strip_sp_tab
    mov x2, x21                     // &entry->key
    add x3, x21, #YE_IS_STR
    bl y_parse_key
    cbnz x0, 9f
    // Duplicate key check against all previous entries (skipped in yaml_parse_policy)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_YAML_ALLOW_DUP]
    cbnz w9, 3f
    ldp x4, x5, [x22, #YV_PTR]
    sub x5, x5, #1                  // prev count
2:  cbz x5, 3f
    ldp x0, x1, [x4, #YE_KEY_P]
    ldp x2, x3, [x21, #YE_KEY_P]
    str x4, [sp, #96]
    str x5, [sp, #104]
    bl s_memeq
    ldr x4, [sp, #96]
    ldr x5, [sp, #104]
    cbnz x0, 9f
    add x4, x4, #YE_SIZE
    sub x5, x5, #1
    b 2b
3:  // Parse value after ':'
    add x0, x26, x28
    add x0, x0, #1
    sub x1, x27, x28
    sub x1, x1, #1
    add x2, x21, #YE_VAL
    mov x3, x20
    bl y_parse_scalar
    cbnz x0, 9f
    add x25, x25, #1
    b 1b
8:  mov x0, #YAML_MAP
    str x0, [x19, #YN_KIND]
    ldp x0, x1, [x22, #YV_PTR]
    stp x0, x1, [x19, #YN_DATA]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// y_parse_block_header(x0 = p, x1 = n):
// Parses | / > with optional chomp (-/+) and optional indent (1..9).
// Returns x0 = 0 ok (x1 = folded 0/1, x2 = chomp -1/0/1, x3 = indent_ind 0 or 1..9), or x0 = -1 not a header.
y_parse_block_header:
    cbz x1, 9f
    cmp x1, #3
    b.hi 9f
    ldrb w4, [x0]
    cmp w4, #'|'
    b.eq 1f
    cmp w4, #'>'
    b.ne 9f
    mov x5, #1                      // folded = 1
    b 2f
1:  mov x5, #0                      // folded = 0
2:  mov x6, #0                      // chomp = 0
    mov x7, #0                      // indent_ind = 0 (None)
    mov w8, #0                      // saw_sign = 0
    add x0, x0, #1
    sub x1, x1, #1
3:  cbz x1, 8f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w4, #'-'
    b.ne 31f
    cbnz w8, 9f
    mov w8, #1
    mov x6, #-1
    b 3b
31: cmp w4, #'+'
    b.ne 32f
    cbnz w8, 9f
    mov w8, #1
    mov x6, #1
    b 3b
32: sub w4, w4, #'1'
    cmp w4, #8
    b.hi 9f
    cbnz x7, 9f
    add w7, w4, #1
    uxtw x7, w7
    b 3b
8:  mov x0, #0
    mov x1, x5
    mov x2, x6
    mov x3, x7
    ret
9:  mov x0, #-1
    ret

// y_split_lines(x0 = text_p, x1 = text_n, x2 = YVEC *out_lines): 0 ok, -1 non-printable
y_split_lines:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl y_is_printable
    cbz x0, 9f
    mov x22, #0                     // lineno
1:  cbz x20, 8f
    add x22, x22, #1
    mov x23, #0                     // end
2:  cmp x23, x20
    b.hs 3f
    ldrb w3, [x19, x23]
    cmp w3, #'\n'
    b.eq 3f
    add x23, x23, #1
    b 2b
3:  mov x24, x23                    // line_n
    // Strip trailing \r
    cbz x24, 31f
    sub x3, x24, #1
    ldrb w4, [x19, x3]
    cmp w4, #'\r'
    b.ne 31f
    sub x24, x24, #1
31: // Push YAML_LINE
    mov x0, x21
    mov x1, #YL_SIZE
    bl y_vec_push
    stp x19, x24, [x0, #YL_RAW_P]
    // Count leading spaces
    mov x3, #0
32: cmp x3, x24
    b.hs 33f
    ldrb w4, [x19, x3]
    cmp w4, #' '
    b.ne 33f
    add x3, x3, #1
    b 32b
33: add x4, x19, x3
    sub x5, x24, x3
    stp x4, x5, [x0, #YL_CNT_P]
    stp x3, x22, [x0, #YL_INDENT]
    // Advance past \n if present
    cmp x23, x20
    b.hs 4f
    add x23, x23, #1
4:  add x19, x19, x23
    sub x20, x20, x23
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// y_line_at(x0 = YVEC *lines, x1 = idx) -> x0 = YAML_LINE* or 0 (leaf)
y_line_at:
    ldr x2, [x0, #YV_LEN]
    cmp x1, x2
    b.hs 1f
    ldr x2, [x0, #YV_PTR]
    mov x3, #YL_SIZE
    madd x0, x1, x3, x2
    ret
1:  mov x0, #0
    ret

// y_skip_ignorable(x0 = YVEC *lines, x1 = u64 *pos): returns 1 ok, 0 if leading tab error
y_skip_ignorable:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f
    ldp x2, x3, [x0, #YL_CNT_P]
    cbz x3, 2f
    ldrb w4, [x2]
    cmp w4, #'\t'
    b.eq 9f
    cmp w4, #'#'
    b.eq 2f
    mov x0, x2
    mov x1, x3
    bl s_strip_sp_tab
    cbnz x1, 8f
2:  ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_parse_block_scalar(x0 = lines, x1 = pos*, x2 = parent_indent, x3 = folded, x4 = chomp, x5 = indent_ind, x6 = STR *out)
// Returns 0 ok, -1 error.
y_parse_block_scalar:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // lines
    mov x20, x1                     // pos*
    mov x21, x2                     // parent_indent
    str x3, [sp, #96]               // folded
    str x4, [sp, #104]              // chomp
    str x6, [sp, #112]              // out STR*
    // block_indent = (indent_ind != 0) ? (parent_indent + indent_ind) : -1
    mov x22, #-1
    cbz x5, 0f
    add x22, x21, x5
0:  add x23, sp, #128               // raw_lines YVEC of STR (16B each)
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    mov x24, #0                     // trailing_blanks

1:  ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 5f
    mov x25, x0                     // line*
    ldp x0, x1, [x25, #YL_RAW_P]
    bl s_strip_sp_tab
    cbnz x1, 2f
    // Blank line
    mov x0, x23
    mov x1, #16
    bl y_vec_push
    mov x26, x0                     // STR slot
    tbnz x22, #63, 11f              // block_indent unset
    ldp x2, x3, [x25, #YL_RAW_P]
    cmp x22, x3
    b.hs 11f
    add x2, x2, x22
    sub x3, x3, x22
    stp x2, x3, [x26]
    mov x24, #0
    b 12f
11: stp xzr, xzr, [x26]
    add x24, x24, #1
12: ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    b 1b

2:  // Non-blank line
    ldr x26, [x25, #YL_INDENT]
    tbz x22, #63, 21f
    cmp x26, x21
    b.ls 5f                         // indent <= parent_indent -> end
    ldp x2, x3, [x25, #YL_CNT_P]
    cbz x3, 20f
    ldrb w4, [x2]
    cmp w4, #'\t'
    b.eq 9f
20: mov x22, x26                    // set block_indent
21: cmp x26, x22
    b.hs 22f
    cmp x21, x26
    b.lo 9f                         // parent_indent < line.indent < block_indent -> err
    b 5f
22: mov x0, x23
    mov x1, #16
    bl y_vec_push
    ldp x2, x3, [x25, #YL_RAW_P]
    cmp x22, x3
    b.hs 23f
    add x2, x2, x22
    sub x3, x3, x22
    stp x2, x3, [x0]
    b 24f
23: stp xzr, xzr, [x0]
24: mov x24, #0
    ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    b 1b

5:  // Assemble output buffer
    ldp x25, x26, [x23, #YV_PTR]    // raw_lines_p, total_len
    sub x26, x26, x24               // content_end
    // Allocate YVEC byte buffer at sp+128 (reuse? we already loaded x25, x26!)
    add x27, sp, #128
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x28, #0                     // i
    ldr x21, [sp, #96]              // folded
    cbnz x21, 65f                   // folded block scalar path
    // Literal block scalar ('|'): join lines with '\n'
6:  cmp x28, x26
    b.hs 7f
    cbz x28, 62f
    mov x0, x27
    mov w1, #'\n'
    bl y_buf_push_b
62: add x4, x25, x28, lsl #4
    ldp x1, x2, [x4]
    mov x0, x27
    bl y_buf_push
    add x28, x28, #1
    b 6b
65: // Folded block scalar ('>'): exact YAML 1.2 folding with more-indented & blank runs
    // x19 = prev_kind (0=none, 1=norm, 2=more), x20 = blanks
    mov x19, #0
    mov x20, #0
66: cmp x28, x26
    b.hs 7f
    add x4, x25, x28, lsl #4
    ldp x1, x2, [x4]
    cbnz x2, 661f
    add x20, x20, #1
    add x28, x28, #1
    b 66b
661: // Non-blank line (x1, x2); cur_kind in x21 (1=norm, 2=more)
    mov x21, #1
    ldrb w3, [x1]
    cmp w3, #' '
    b.eq 662f
    cmp w3, #'\t'
    b.ne 663f
662: mov x21, #2
663: cbz x19, 665f                  // prev_kind == 0 -> emit blanks '\n's
    cmp x19, #1
    b.ne 664f
    cmp x21, #1
    b.ne 664f
    // Both norm: blanks == 0 -> ' ', else blanks '\n's
    cbnz x20, 665f
    mov x0, x27
    mov w1, #' '
    bl y_buf_push_b
    b 667f
664: // At least one more-indented: emit blanks + 1 '\n's
    add x20, x20, #1
665: cbz x20, 667f
    mov x0, x27
    mov w1, #'\n'
    bl y_buf_push_b
    sub x20, x20, #1
    b 665b
667: add x4, x25, x28, lsl #4
    ldp x1, x2, [x4]
    mov x0, x27
    bl y_buf_push
    mov x19, x21
    mov x20, #0
    add x28, x28, #1
    b 66b
7:  ldr x22, [sp, #104]             // chomp (-1, 0, 1)
    cbz x26, 72f
    tbnz x22, #63, 73f              // chomp < 0 (strip)
    mov x0, x27
    mov w1, #'\n'
    bl y_buf_push_b
    cmp x22, #0
    b.le 73f
72: cmp x22, #0
    b.le 73f
721: cbz x24, 73f
    mov x0, x27
    mov w1, #'\n'
    bl y_buf_push_b
    sub x24, x24, #1
    b 721b
73: ldp x0, x1, [x27, #YV_PTR]
    cbnz x0, 74f
    ADDR x0, str_empty_lit
74: ldr x2, [sp, #112]
    stp x0, x1, [x2]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// y_parse_map_value(x0 = lines, x1 = pos*, x2 = map_indent, x3 = depth, x4 = val_p, x5 = val_n, x6 = YAML_NODE *out)
y_parse_map_value:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // lines
    mov x20, x1                     // pos*
    mov x21, x2                     // map_indent
    mov x22, x3                     // depth
    mov x23, x4                     // val_p
    mov x24, x5                     // val_n
    mov x25, x6                     // out
    stp xzr, xzr, [x25, #0]
    stp xzr, xzr, [x25, #16]
    cbnz x24, 2f

    // Empty value on key line: peek next non-ignorable line
    ldr x26, [x20]                  // save pos
    mov x0, x19
    mov x1, x20
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f                      // EOF -> Null
    ldr x2, [x0, #YL_INDENT]
    cmp x2, x21
    b.lo 1f
    b.hi 11f
    // next.indent == map_indent: indentless sequence?
    ldp x0, x1, [x0, #YL_CNT_P]
    bl y_is_item
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x3, x22, #1
    mov x4, x25
    bl y_parse_seq
    b 10f
11: // next.indent > map_indent
    mov x0, x19
    mov x1, x20
    // x2 already next.indent
    add x3, x22, #1
    mov x4, x25
    bl y_parse_node
    b 10f
1:  str x26, [x20]                  // restore pos -> Null
    b 8f

2:  // Check block scalar header
    mov x0, x23
    mov x1, x24
    bl y_parse_block_header
    cbnz x0, 3f
    // x1=folded, x2=chomp, x3=indent_ind
    mov x4, x2
    mov x5, x3
    mov x3, x1
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x6, sp, #80
    bl y_parse_block_scalar
    cbnz x0, 9f
    mov x0, #YAML_SCALAR
    str x0, [x25, #YN_KIND]
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x25, #YN_DATA]
    b 8f

3:  // Inline scalar / flow value
    mov x0, x23
    mov x1, x24
    mov x2, x25
    add x3, x22, #1
    bl y_parse_scalar
    cbnz x0, 9f
    // Reject if next non-ignorable line has indent > map_indent (multiline plain scalar)
    ldr x0, [x20]
    str x0, [sp, #80]
    mov x0, x19
    add x1, sp, #80
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [sp, #80]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f
    ldr x2, [x0, #YL_INDENT]
    cmp x2, x21
    b.hi 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// y_parse_map_rest(x0 = lines, x1 = pos*, x2 = map_indent, x3 = depth, x4 = entries YVEC*): 0 ok, -1 err
y_parse_map_rest:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // lines
    mov x20, x1                     // pos*
    mov x21, x2                     // map_indent
    mov x22, x3                     // depth
    mov x23, x4                     // entries YVEC*
1:  mov x0, x19
    mov x1, x20
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f
    mov x24, x0                     // line*
    ldr x2, [x24, #YL_INDENT]
    cmp x2, x21
    b.lo 8f
    b.hi 9f
    ldp x25, x26, [x24, #YL_CNT_P]
    cbnz x2, 2f
    // indent == 0: check --- (reject) and ... (end of doc)
    mov x0, x25
    mov x1, x26
    ADDR x2, y_lit_docstart
    bl s_starts_n
    cbnz x0, 9f
    mov x0, x25
    mov x1, x26
    bl s_strip_sp_tab
    ADDR x2, y_lit_docend
    bl s_memeq_c
    cbz x0, 2f
    ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    b 8f
2:  mov x0, x25
    mov x1, x26
    bl y_is_item
    cbnz x0, 9f
    mov x0, x25
    mov x1, x26
    bl y_has_colon_tab
    cbnz x0, 9f
    mov x0, x25
    mov x1, x26
    bl y_colon
    tbnz x0, #63, 9f
    mov x27, x0                     // colon pos
    // Push entry
    mov x0, x23
    mov x1, #YE_SIZE
    bl y_vec_push
    mov x28, x0                     // YAML_ENTRY*
    mov x0, x25
    mov x1, x27
    bl s_strip_sp_tab
    mov x2, x28
    add x3, x28, #YE_IS_STR
    bl y_parse_key
    cbnz x0, 9f
    // Duplicate key check (skipped in yaml_parse_policy)
    ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_YAML_ALLOW_DUP]
    cbnz w9, 4f
    ldp x4, x5, [x23, #YV_PTR]
    sub x5, x5, #1
3:  cbz x5, 4f
    ldp x0, x1, [x4, #YE_KEY_P]
    ldp x2, x3, [x28, #YE_KEY_P]
    str x4, [sp, #96]
    str x5, [sp, #104]
    bl s_memeq
    ldr x4, [sp, #96]
    ldr x5, [sp, #104]
    cbnz x0, 9f
    add x4, x4, #YE_SIZE
    sub x5, x5, #1
    b 3b
4:  // Value after ':'
    add x0, x25, x27
    add x0, x0, #1
    sub x1, x26, x27
    sub x1, x1, #1
    bl y_uncommented
    mov x4, x0
    mov x5, x1
    // Advance pos
    ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    add x6, x28, #YE_VAL
    bl y_parse_map_value
    cbnz x0, 9f
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// y_parse_map(x0 = lines, x1 = pos*, x2 = map_indent, x3 = depth, x4 = YAML_NODE *out)
y_parse_map:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x4
    cmp x3, #MAX_YAML_DEPTH
    b.hi 9f
    add x20, sp, #32                // entries YVEC (32B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    mov x4, x20
    bl y_parse_map_rest
    cbnz x0, 9f
    mov x0, #YAML_MAP
    str x0, [x19, #YN_KIND]
    ldp x0, x1, [x20, #YV_PTR]
    stp x0, x1, [x19, #YN_DATA]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// y_parse_seq(x0 = lines, x1 = pos*, x2 = seq_indent, x3 = depth, x4 = YAML_NODE *out)
y_parse_seq:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // lines
    mov x20, x1                     // pos*
    mov x21, x2                     // seq_indent
    mov x22, x3                     // depth
    mov x23, x4                     // out
    cmp x22, #MAX_YAML_DEPTH
    b.hi 9f
    add x24, sp, #96                // items YVEC of YAML_NODE (32B each)
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]

1:  mov x0, x19
    mov x1, x20
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f
    mov x25, x0                     // line*
    ldr x2, [x25, #YL_INDENT]
    cmp x2, x21
    b.lo 8f
    b.hi 9f
    ldp x26, x27, [x25, #YL_CNT_P]
    mov x0, x26
    mov x1, x27
    bl y_is_item
    cbz x0, 8f
    // Check tab_first(after) and has_colon_tab(content)
    add x0, x26, #1
    sub x1, x27, #1
    bl y_tab_first
    cbnz x0, 9f
    mov x0, x26
    mov x1, x27
    bl y_has_colon_tab
    cbnz x0, 9f
    // Compute lead spaces after '-'
    mov x3, #1
11: cmp x3, x27
    b.hs 12f
    ldrb w4, [x26, x3]
    cmp w4, #' '
    b.ne 12f
    add x3, x3, #1
    b 11b
12: str x3, [sp, #160]              // save lead
    add x0, x26, #1
    sub x1, x27, #1
    bl y_uncommented
    mov x26, x0                     // val_p
    mov x27, x1                     // val_n
    // Advance pos
    ldr x1, [x20]
    add x1, x1, #1
    str x1, [x20]
    // Push YAML_NODE slot
    mov x0, x24
    mov x1, #YN_SIZE
    bl y_vec_push
    mov x28, x0                     // item YAML_NODE*
    cbnz x27, 2f

    // Empty item after '-': check child on next line
    mov x0, x19
    mov x1, x20
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 1b                      // Null item
    ldr x2, [x0, #YL_INDENT]
    cmp x2, x21
    b.ls 1b                         // Null item
    mov x0, x19
    mov x1, x20
    add x3, x22, #1
    mov x4, x28
    bl y_parse_node
    cbnz x0, 9f
    b 1b

2:  // Check block scalar header
    mov x0, x26
    mov x1, x27
    bl y_parse_block_header
    cbnz x0, 3f
    mov x4, x2
    mov x5, x3
    mov x3, x1
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x6, sp, #128
    bl y_parse_block_scalar
    cbnz x0, 9f
    mov x0, #YAML_SCALAR
    str x0, [x28, #YN_KIND]
    ldp x0, x1, [sp, #128]
    stp x0, x1, [x28, #YN_DATA]
    b 1b

3:  // Check inline map entry "- key: val" (not starting with [, {, !)
    ldrb w3, [x26]
    cmp w3, #'['
    b.eq 4f
    cmp w3, #'{'
    b.eq 4f
    cmp w3, #'!'
    b.eq 4f
    mov x0, x26
    mov x1, x27
    bl y_colon
    tbnz x0, #63, 4f
    // Inline block map at item_indent = seq_indent + lead
    str x0, [sp, #168]              // colon idx
    add x25, sp, #128               // entries YVEC (32B)
    stp xzr, xzr, [x25]
    str xzr, [x25, #16]
    mov x0, x25
    mov x1, #YE_SIZE
    bl y_vec_push
    mov x4, x0                      // first YAML_ENTRY*
    str x4, [sp, #152]
    mov x0, x26
    ldr x1, [sp, #168]
    bl s_strip_sp_tab
    ldr x2, [sp, #152]
    add x3, x2, #YE_IS_STR
    bl y_parse_key
    cbnz x0, 9f
    ldr x5, [sp, #168]
    add x0, x26, x5
    add x0, x0, #1
    sub x1, x27, x5
    sub x1, x1, #1
    bl y_uncommented
    mov x4, x0
    mov x5, x1
    ldr x2, [sp, #160]              // lead
    add x2, x21, x2                 // item_indent
    str x2, [sp, #160]
    mov x0, x19
    mov x1, x20
    add x3, x22, #1
    ldr x6, [sp, #152]
    add x6, x6, #YE_VAL
    bl y_parse_map_value
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ldr x2, [sp, #160]
    add x3, x22, #1
    mov x4, x25
    bl y_parse_map_rest
    cbnz x0, 9f
    mov x0, #YAML_MAP
    str x0, [x28, #YN_KIND]
    ldp x0, x1, [x25, #YV_PTR]
    stp x0, x1, [x28, #YN_DATA]
    b 1b

4:  // Plain/quoted/flow scalar item
    mov x0, x26
    mov x1, x27
    mov x2, x28
    add x3, x22, #1
    bl y_parse_scalar
    cbnz x0, 9f
    b 1b

8:  mov x0, #YAML_SEQ
    str x0, [x23, #YN_KIND]
    ldp x0, x1, [x24, #YV_PTR]
    stp x0, x1, [x23, #YN_DATA]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// y_parse_node(x0 = lines, x1 = pos*, x2 = indent, x3 = depth, x4 = YAML_NODE *out)
y_parse_node:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // lines
    mov x20, x1                     // pos*
    mov x21, x2                     // indent
    mov x22, x3                     // depth
    mov x23, x4                     // out
    cmp x22, #MAX_YAML_DEPTH
    b.hi 9f
    ldr x1, [x20]
    mov x0, x19
    bl y_line_at
    cbz x0, 9f
    mov x24, x0
    ldp x0, x1, [x24, #YL_CNT_P]
    bl y_is_item
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl y_parse_seq
    b 10f
1:  ldp x0, x1, [x24, #YL_CNT_P]
    cbz x1, 2f
    ldrb w2, [x0]
    cmp w2, #'{'
    b.eq 2f
    cmp w2, #'['
    b.eq 2f
    bl y_colon
    tbnz x0, #63, 2f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl y_parse_map
    b 10f
2:  ldp x0, x1, [x24, #YL_CNT_P]
    bl y_uncommented
    ldr x2, [x20]
    add x2, x2, #1
    str x2, [x20]
    mov x2, x23
    add x3, x22, #1
    bl y_parse_scalar
    cbnz x0, 9f
    ldr x0, [x20]
    str x0, [sp, #64]
    mov x0, x19
    add x1, sp, #64
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [sp, #64]
    mov x0, x19
    bl y_line_at
    cbz x0, 8f
    ldr x2, [x0, #YL_INDENT]
    cmp x2, x21
    b.hs 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t yaml_parse_policy(const uint8_t *p, uint64_t n, YAML_NODE *out):
// Parses YAML 1.2 document allowing duplicate map keys (for policy.yaml BTreeMaps). 0 ok, -1 err.
FN(yaml_parse_policy)
    ADDR x9, SYM(g_setup_cfg)
    mov w10, #1
    strb w10, [x9, #SC_YAML_ALLOW_DUP]
    b y_parse_doc_common
END(yaml_parse_policy)

// int64_t yaml_parse(const uint8_t *p, uint64_t n, YAML_NODE *out):
// Parses YAML 1.2 document (serde_norway 0.9.42 subset). 0 on success, -1 on error.
FN(yaml_parse)
    ADDR x9, SYM(g_setup_cfg)
    strb wzr, [x9, #SC_YAML_ALLOW_DUP]
y_parse_doc_common:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x2                     // out YAML_NODE*
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]

    add x20, sp, #96                // lines YVEC (32B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    mov x2, x20
    bl y_split_lines
    cbnz x0, 9f

    str xzr, [sp, #128]             // pos = 0
    mov x0, x20
    add x1, sp, #128
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [sp, #128]
    mov x0, x20
    bl y_line_at
    cbz x0, 8f                      // empty/comments-only -> YAML_NULL
    mov x21, x0
    ldr x2, [x21, #YL_INDENT]
    cbnz x2, 9f                     // top-level indented -> error

    // Check bare "..." before "---" -> YAML_ERROR in serde_norway!
    ldp x0, x1, [x21, #YL_CNT_P]
    bl y_uncommented
    mov x22, x0
    mov x23, x1
    ADDR x2, y_lit_docend
    bl s_memeq_c
    cbnz x0, 9f

    // Check "---" document start marker
    mov x0, x22
    mov x1, x23
    ADDR x2, y_lit_docstart
    bl s_memeq_c
    cbz x0, 1f
    ldr x1, [sp, #128]
    add x1, x1, #1
    str x1, [sp, #128]
    mov x0, x20
    add x1, sp, #128
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [sp, #128]
    mov x0, x20
    bl y_line_at
    cbz x0, 8f                      // "---" only -> YAML_NULL
    mov x21, x0
    ldr x2, [x21, #YL_INDENT]
    cbnz x2, 9f
    // "---" followed by "..." -> YAML_NULL (if nothing after)
    ldp x0, x1, [x21, #YL_CNT_P]
    bl y_uncommented
    ADDR x2, y_lit_docend
    bl s_memeq_c
    cbz x0, 1f
    ldr x1, [sp, #128]
    add x1, x1, #1
    str x1, [sp, #128]
    mov x0, x20
    add x1, sp, #128
    bl y_skip_ignorable
    cbz x0, 9f
    ldr x1, [sp, #128]
    ldr x2, [x20, #YV_LEN]
    cmp x1, x2
    b.hs 8f
    b 9f

1:  // Save start pos for multiline flow fallback
    ldr x22, [sp, #128]             // start_pos
    mov x0, x20
    add x1, sp, #128
    mov x2, #0
    mov x3, #0
    mov x4, x19
    bl y_parse_node
    cbnz x0, 2f
    mov x0, x20
    add x1, sp, #128
    bl y_skip_ignorable
    cbz x0, 2f
    ldr x1, [sp, #128]
    ldr x2, [x20, #YV_LEN]
    cmp x1, x2
    b.hs 8f

2:  // Multiline flow collection fallback (JSON-style indented flow doc)
    mov x0, x20
    mov x1, x22
    bl y_line_at
    cbz x0, 9f
    ldp x2, x3, [x0, #YL_CNT_P]
    cbz x3, 9f
    ldrb w4, [x2]
    cmp w4, #'{'
    b.eq 21f
    cmp w4, #'['
    b.ne 9f
21: add x23, sp, #144               // joined YVEC byte buf (32B)
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    mov w24, #0                     // quote
    mov w25, #0                     // last byte
    ldr x26, [x20, #YV_LEN]
22: cmp x22, x26
    b.hs 29f
    mov x0, x20
    mov x1, x22
    bl y_line_at
    mov x27, x0                     // line*
    ldp x0, x1, [x27, #YL_CNT_P]
    bl s_strip_sp_tab
    cbz x1, 28f
    mov x28, x0                     // whole_p
    str x1, [sp, #176]              // whole_n
    cbnz w24, 9f                    // unclosed quote across line
    ldr x2, [x27, #YL_INDENT]
    cbnz x2, 23f
    mov x0, x28
    ldr x1, [sp, #176]
    ADDR x2, y_lit_docstart
    bl s_starts_n
    cbnz x0, 9f
    mov x0, x28
    ldr x1, [sp, #176]
    ADDR x2, y_lit_docend
    bl s_starts_n
    cbnz x0, 9f
23: // Scan line for quotes & comments
    ldr x3, [sp, #176]              // end = whole_n
    mov x4, #0                      // at
24: cmp x4, x3
    b.hs 26f
    ldrb w5, [x28, x4]
    cbz w24, 25f
    cmp w24, #'"'
    b.ne 241f
    cmp w5, #'\\'
    b.ne 241f
    add x4, x4, #2
    b 24b
241: cmp w5, w24
    b.ne 243f
    cmp w24, #'\''
    b.ne 242f
    add x6, x4, #1
    cmp x6, x3
    b.hs 242f
    ldrb w7, [x28, x6]
    cmp w7, #'\''
    b.ne 242f
    add x4, x4, #2
    b 24b
242: mov w24, #0
243: add x4, x4, #1
    b 24b
25: cmp w5, #'"'
    b.eq 251f
    cmp w5, #'\''
    b.eq 251f
    cmp w5, #'#'
    b.ne 243b
    cbz x4, 252f
    sub x6, x4, #1
    ldrb w7, [x28, x6]
    cmp w7, #' '
    b.eq 252f
    cmp w7, #'\t'
    b.ne 9f
252: mov x3, x4
    b 26f
251: mov w24, w5
    b 243b
26: mov x0, x28
    mov x1, x3
    bl s_strip_sp_tab
    cbz x1, 28f
    mov x28, x0
    str x1, [sp, #176]
    ldr x2, [x23, #YV_LEN]
    cbz x2, 27f
    ldrb w5, [x28]                  // first
    cmp w5, #':'
    b.eq 9f
    cmp w25, #','
    b.eq 261f
    cmp w25, #'{'
    b.eq 261f
    cmp w25, #'['
    b.eq 261f
    cmp w25, #':'
    b.eq 261f
    cmp w5, #','
    b.eq 261f
    cmp w5, #'}'
    b.eq 261f
    cmp w5, #']'
    b.ne 9f
261: mov x0, x23
    mov w1, #' '
    bl y_buf_push_b
27: ldr x2, [sp, #176]
    sub x3, x2, #1
    ldrb w25, [x28, x3]
    mov x0, x23
    mov x1, x28
    bl y_buf_push
28: add x22, x22, #1
    b 22b
29: cbnz w24, 9f
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    ldp x0, x1, [x23, #YV_PTR]
    mov x2, x19
    mov x3, #0
    bl y_parse_scalar
    b 10f

8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(yaml_parse)

// y_scalar_bytes(x0 = const YAML_NODE *, x1 = STR *out): 1 if Bool/Scalar, 0 otherwise
y_scalar_bytes:
    ldr x2, [x0, #YN_KIND]
    cmp x2, #YAML_BOOL
    b.ne 1f
    ldr x3, [x0, #YN_DATA]
    cbz x3, 11f
    ADDR x2, y_lit_true
    mov x3, #4
    stp x2, x3, [x1]
    mov x0, #1
    ret
11: ADDR x2, y_lit_false
    mov x3, #5
    stp x2, x3, [x1]
    mov x0, #1
    ret
1:  cmp x2, #YAML_SCALAR
    b.ne 2f
    ldp x2, x3, [x0, #YN_DATA]
    stp x2, x3, [x1]
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// y_flatten_rec(x0 = const YAML_NODE *, x1 = pfx_p, x2 = pfx_n, x3 = YVEC *out_kvs)
y_flatten_rec:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // node
    mov x20, x1                     // pfx_p
    mov x21, x2                     // pfx_n
    mov x22, x3                     // out_kvs YVEC*
    ldr x4, [x19, #YN_KIND]
    cmp x4, #YAML_MAP
    b.eq 1f
    cmp x4, #YAML_SEQ
    b.eq 3f
    // Scalar/Bool/Null
    mov x0, x19
    add x1, sp, #80
    bl y_scalar_bytes
    cbz x0, 9f
    mov x0, x22
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    ldp x2, x3, [sp, #80]
    stp x2, x3, [x0, #YKV_VAL_P]
    b 9f

1:  // YAML_MAP
    ldp x23, x24, [x19, #YN_DATA]   // entries*, count
    mov x25, #0
2:  cmp x25, x24
    b.hs 9f
    add x26, x23, x25, lsl #6       // entry* (YE_SIZE = 64)
    ldr x4, [x26, #YE_IS_STR]
    cbz x4, 29f                     // skip non-str keys (matching serde_yml key.as_str())
    ldp x4, x5, [x26, #YE_KEY_P]
    cbnz x21, 21f
    // Empty prefix: next = key
    add x0, x26, #YE_VAL
    mov x1, x4
    mov x2, x5
    mov x3, x22
    bl y_flatten_rec
    b 29f
21: // Non-empty prefix: next = prefix + "." + key
    add x0, x21, x5
    add x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #80]
    mov x1, x20
    mov x2, x21
    bl s_copy_n
    mov w3, #'.'
    strb w3, [x0], #1
    ldp x1, x2, [x26, #YE_KEY_P]
    bl s_copy_n
    strb wzr, [x0]
    ldr x1, [sp, #80]
    sub x2, x0, x1
    add x0, x26, #YE_VAL
    mov x3, x22
    bl y_flatten_rec
29: add x25, x25, #1
    b 2b

3:  // YAML_SEQ: join scalar/bool items with ','
    add x23, sp, #96                // joined byte YVEC (32B)
    stp xzr, xzr, [x23]
    str xzr, [x23, #16]
    ldp x24, x25, [x19, #YN_DATA]   // nodes*, count
    mov x26, #0                     // first=0 -> not yet emitted
    mov x4, #0                      // i
    str x4, [sp, #128]
4:  ldr x4, [sp, #128]
    cmp x4, x25
    b.hs 5f
    add x0, x24, x4, lsl #5         // YN_SIZE = 32
    add x1, sp, #80
    bl y_scalar_bytes
    cbz x0, 41f
    cbz x26, 40f
    mov x0, x23
    mov w1, #','
    bl y_buf_push_b
40: mov x26, #1
    mov x0, x23
    ldp x1, x2, [sp, #80]
    bl y_buf_push
41: ldr x4, [sp, #128]
    add x4, x4, #1
    str x4, [sp, #128]
    b 4b
5:  mov x0, x22
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    ldp x2, x3, [x23, #YV_PTR]
    cbnz x2, 51f
    ADDR x2, str_empty_lit
51: stp x2, x3, [x0, #YKV_VAL_P]

9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// uint64_t yaml_flatten(const YAML_NODE *doc, YAML_KV **out):
// Flattens Map/Scalar/Bool into dot-joined keys (as br's flatten_yaml); returns count.
FN(yaml_flatten)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out
    add x20, sp, #32                // YVEC (32B)
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    ADDR x1, str_empty_lit
    mov x2, #0
    mov x3, x20
    bl y_flatten_rec
    ldp x1, x0, [x20, #YV_PTR]      // ptr, count
    str x1, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(yaml_flatten)

// y_doc_inherited_enabled(x0 = const YAML_NODE *doc): 1 if root.inherited_context.enabled == Bool(true), else 0
y_doc_inherited_enabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x1, [x0, #YN_KIND]
    cmp x1, #YAML_MAP
    b.ne 8f
    ldp x19, x20, [x0, #YN_DATA]
1:  cbz x20, 8f
    ldr x1, [x19, #YE_IS_STR]
    cbz x1, 11f
    ldp x0, x1, [x19, #YE_KEY_P]
    ADDR x2, ckey_inherited_context
    bl s_memeq_c
    cbnz x0, 2f
11: add x19, x19, #YE_SIZE
    sub x20, x20, #1
    b 1b
2:  ldr x1, [x19, #(YE_VAL + YN_KIND)]
    cmp x1, #YAML_MAP
    b.ne 8f
    ldp x19, x20, [x19, #(YE_VAL + YN_DATA)]
3:  cbz x20, 8f
    ldr x1, [x19, #YE_IS_STR]
    cbz x1, 31f
    ldp x0, x1, [x19, #YE_KEY_P]
    ADDR x2, ckey_enabled
    bl s_memeq_c
    cbnz x0, 4f
31: add x19, x19, #YE_SIZE
    sub x20, x20, #1
    b 3b
4:  ldr x1, [x19, #(YE_VAL + YN_KIND)]
    cmp x1, #YAML_BOOL
    b.ne 8f
    ldr x0, [x19, #(YE_VAL + YN_DATA)]
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Component 2: Full JSON metadata.json parser
// ============================================================================

// s_jws(x0 = cur, x1 = end): skip JSON whitespace (' ', '\t', '\n', '\r') -> x0
s_jws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.eq 11f
    cmp w2, #'\n'
    b.eq 11f
    cmp w2, #'\r'
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// s_jstr_scan(x0 = cur, x1 = end, x2 = STR *out_raw_inside):
// Scans JSON string starting at '"', validates escapes minimally & unescapes via json_unescape.
// Returns x0 = new cur past closing '"', or 0 on error. *out_raw_inside receives unescaped STR.
s_jstr_read:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cur
    mov x20, x1                     // end
    mov x21, x2                     // out STR*
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 9f
    add x19, x19, #1
    mov x22, x19                    // inside start
    mov w4, #0                      // has_escape
1:  cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.eq 2f
    cmp w3, #0x20
    b.lo 9f                         // unescaped control char invalid in JSON
    cmp w3, #'\\'
    b.ne 11f
    mov w4, #1
    add x19, x19, #2
    cmp x19, x20
    b.hi 9f
    b 1b
11: add x19, x19, #1
    b 1b
2:  sub x1, x19, x22                // inside len
    add x19, x19, #1                // past closing '"'
    cbnz w4, 3f
    stp x22, x1, [x21]
    mov x0, x19
    b 10f
3:  mov x0, x22
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_jval_skip(x0 = cur, x1 = end, x2 = depth): validates and skips any JSON value.
// Returns x0 = new cur, or 0 on error.
s_jval_skip:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x2, #MAX_JSON_DEPTH
    b.hi 9f
    mov x21, x2                     // depth
    mov x20, x1                     // end
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 1f
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl s_jstr_read
    b 10f
1:  cmp w3, #'{'
    b.ne 2f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'}'
    b.ne 11f
    add x0, x19, #1
    b 10f
11: mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl s_jstr_read
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #':'
    b.ne 9f
    add x0, x19, #1
    mov x1, x20
    add x2, x21, #1
    bl s_jval_skip
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #','
    b.ne 12f
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b 11b
12: cmp w3, #'}'
    b.ne 9f
    add x0, x19, #1
    b 10f

2:  cmp w3, #'['
    b.ne 3f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #']'
    b.ne 21f
    add x0, x19, #1
    b 10f
21: mov x0, x19
    mov x1, x20
    add x2, x21, #1
    bl s_jval_skip
    cbz x0, 9f
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #','
    b.ne 22f
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b 21b
22: cmp w3, #']'
    b.ne 9f
    add x0, x19, #1
    b 10f

3:  // true / false / null
    sub x4, x20, x19
    cmp w3, #'t'
    b.ne 31f
    cmp x4, #4
    b.lo 9f
    mov x0, x19
    mov x1, #4
    ADDR x2, y_lit_true
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #4
    b 10f
31: cmp w3, #'f'
    b.ne 32f
    cmp x4, #5
    b.lo 9f
    mov x0, x19
    mov x1, #5
    ADDR x2, y_lit_false
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #5
    b 10f
32: cmp w3, #'n'
    b.ne 4f
    cmp x4, #4
    b.lo 9f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 9f
    add x0, x19, #4
    b 10f

4:  // JSON number: -?(0|[1-9][0-9]*)(.[0-9]+)?([eE][+-]?[0-9]+)?
    cmp w3, #'-'
    b.ne 41f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
41: cmp w3, #'0'
    b.ne 42f
    add x19, x19, #1
    b 43f
42: sub w4, w3, #'1'
    cmp w4, #8
    b.hi 9f
    add x19, x19, #1
421: cmp x19, x20
    b.hs 43f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 43f
    add x19, x19, #1
    b 421b
43: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    cmp w3, #'.'
    b.ne 44f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    add x19, x19, #1
431: cmp x19, x20
    b.hs 44f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 44f
    add x19, x19, #1
    b 431b
44: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    orr w4, w3, #0x20
    cmp w4, #'e'
    b.ne 45f
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
    cmp w3, #'+'
    b.eq 441f
    cmp w3, #'-'
    b.ne 442f
441: add x19, x19, #1
    cmp x19, x20
    b.hs 9f
    ldrb w3, [x19]
442: sub w4, w3, #'0'
    cmp w4, #9
    b.hi 9f
    add x19, x19, #1
443: cmp x19, x20
    b.hs 45f
    ldrb w3, [x19]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 45f
    add x19, x19, #1
    b 443b
45: mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_parse_metadata(x0 = ptr, x1 = len):
// Parses metadata.json into g_setup_cfg (SC_META_DB, SC_META_JSONL, SC_HAS_RETENTION, SC_RETENTION_DAYS).
// Returns 0 ok, NOT_MINE on malformed JSON / invalid types / duplicate known keys.
s_parse_metadata:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    bl SYM(k_utf8)
    cbz x0, .pm_fail
    mov x21, #0                     // seen mask (bit0=database, bit1=jsonl_export, bit2=backend, bit3=retention)
    ADDR x26, SYM(g_setup_cfg)

    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #'{'
    b.ne .pm_fail
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #'}'
    b.eq .pm_end_obj

.pm_pair:
    mov x0, x19
    mov x1, x20
    add x2, sp, #80                 // key STR
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x22, x23, [sp, #80]         // key_p, key_n

    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #':'
    b.ne .pm_fail
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0

    // Match "database"
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_database
    bl s_memeq_c
    cbz x0, .pm_k_jsonl
    tbnz x21, #0, .pm_fail
    orr x21, x21, #1
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x0, x1, [sp, #96]
    bl s_trim_ascii_ws
    cbz x1, .pm_after_val           // blank -> default beads.db
    ldp x0, x1, [sp, #96]
    bl s_dup_z
    stp x0, x1, [x26, #SC_META_DB_P]
    b .pm_after_val

.pm_k_jsonl:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_jsonl
    bl s_memeq_c
    cbz x0, .pm_k_backend
    tbnz x21, #1, .pm_fail
    orr x21, x21, #2
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    ldp x0, x1, [sp, #96]
    bl s_trim_ascii_ws
    cbz x1, .pm_after_val           // blank -> None
    ldp x0, x1, [sp, #96]           // NOTE: preserve exact unescaped string (e.g. " issues.jsonl")!
    bl s_dup_z
    stp x0, x1, [x26, #SC_META_JSONL_P]
    b .pm_after_val

.pm_k_backend:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_backend
    bl s_memeq_c
    cbz x0, .pm_k_ret
    tbnz x21, #2, .pm_fail
    orr x21, x21, #4
    // Accept null or string
    sub x3, x20, x19
    cmp x3, #4
    b.lo 1f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 1f
    add x19, x19, #4
    b .pm_after_val
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl s_jstr_read
    cbz x0, .pm_fail
    mov x19, x0
    b .pm_after_val

.pm_k_ret:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_retention
    bl s_memeq_c
    cbz x0, .pm_k_other
    tbnz x21, #3, .pm_fail
    orr x21, x21, #8
    // Accept null or 1..19 ASCII digits (non-negative integer)
    sub x3, x20, x19
    cmp x3, #4
    b.lo 2f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 2f
    add x19, x19, #4
    b .pm_after_val
2:  mov x24, x19                    // start of digits
    mov x25, #0                     // acc
    mov x3, #0                      // count
21: cmp x19, x20
    b.hs 22f
    ldrb w4, [x19]
    sub w5, w4, #'0'
    cmp w5, #9
    b.hi 22f
    add x3, x3, #1
    cmp x3, #19
    b.hi .pm_fail
    mov x6, #10
    mul x25, x25, x6
    uxtw x5, w5
    add x25, x25, x5
    add x19, x19, #1
    b 21b
22: cbz x3, .pm_fail
    // Reject leading zero like 01? JSON rejects 01; also reject '.' / 'e' / 'E' after digits
    cmp x3, #1
    b.ls 23f
    ldrb w4, [x24]
    cmp w4, #'0'
    b.eq .pm_fail
23: cmp x19, x20
    b.hs 24f
    ldrb w4, [x19]
    cmp w4, #'.'
    b.eq .pm_fail
    orr w4, w4, #0x20
    cmp w4, #'e'
    b.eq .pm_fail
24: cbz x25, .pm_after_val
    mov w0, #1
    strb w0, [x26, #SC_HAS_RETENTION]
    str x25, [x26, #SC_RETENTION_DAYS]
    b .pm_after_val

.pm_k_other:
    // Unknown key in metadata.json: skip any valid JSON value!
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl s_jval_skip
    cbz x0, .pm_fail
    mov x19, x0

.pm_after_val:
    mov x0, x19
    mov x1, x20
    bl s_jws
    mov x19, x0
    cmp x19, x20
    b.hs .pm_fail
    ldrb w0, [x19]
    cmp w0, #','
    b.eq 3f
    cmp w0, #'}'
    b.eq .pm_end_obj
    b .pm_fail
3:  add x0, x19, #1
    mov x1, x20
    bl s_jws
    mov x19, x0
    b .pm_pair

.pm_end_obj:
    add x0, x19, #1
    mov x1, x20
    bl s_jws
    cmp x0, x20
    b.ne .pm_fail
    mov x0, #0
    b .pm_ret
.pm_fail:
    mov x0, #NOT_MINE
.pm_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ============================================================================
// Component 3: 4-Layer Configuration Loader
// ============================================================================

// s_key_norm_buf(x0 = key_p, x1 = key_n, w2 = from_ch, w3 = to_ch, x4 = STR *out):
// Strips ' '/'\t', checks ASCII (<128), lowercases, replaces from_ch with to_ch into arena.
// Returns 1 ok, 0 if non-ASCII.
s_key_norm_buf:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w21, w2                     // from_ch
    mov w22, w3                     // to_ch
    str x4, [sp, #48]               // out STR*
    bl s_strip_sp_tab
    mov x19, x0
    mov x20, x1
    // Verify ASCII
    mov x5, #0
1:  cmp x5, x20
    b.hs 2f
    ldrb w6, [x19, x5]
    tbnz w6, #7, 8f
    add x5, x5, #1
    b 1b
2:  add x0, x20, #1
    bl SYM(arena_alloc)
    mov x5, #0
3:  cmp x5, x20
    b.hs 4f
    ldrb w6, [x19, x5]
    cmp w6, #'A'
    b.lo 31f
    cmp w6, #'Z'
    b.hi 31f
    add w6, w6, #32
31: cmp w6, w21
    csel w6, w22, w6, eq
    strb w6, [x0, x5]
    add x5, x5, #1
    b 3b
4:  strb wzr, [x0, x20]
    ldr x4, [sp, #48]
    stp x0, x20, [x4]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_is_startup_key(x0 = norm_p, x1 = norm_n): 1 if startup key (setup.rt::is_startup_key), else 0
s_is_startup_key:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    // Check prefixes
    ADDR x21, startup_prefixes
1:  ldr x2, [x21], #8
    cbz x2, 2f
    mov x0, x19
    mov x1, x20
    bl s_starts_n
    cbnz x0, 8f
    b 1b
2:  // Check exact names
    ADDR x21, startup_exact
3:  ldr x2, [x21], #8
    cbz x2, 7f
    mov x0, x19
    mov x1, x20
    bl s_memeq_c
    cbnz x0, 8f
    b 3b
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_cfg_put_vec(x0 = YVEC *vec, x1 = canon_p, x2 = canon_n, x3 = val_p, x4 = val_n):
// Replaces existing entry with key == canon, else appends new YAML_KV.
s_cfg_put_vec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // vec
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    mov x22, x3                     // val_p
    mov x23, x4                     // val_n
    ldp x24, x5, [x19, #YV_PTR]     // entries*, count
    str x5, [sp, #64]
1:  ldr x5, [sp, #64]
    cbz x5, 2f
    sub x5, x5, #1
    str x5, [sp, #64]
    ldp x0, x1, [x24, #YKV_KEY_P]
    mov x2, x20
    mov x3, x21
    bl s_memeq
    cbnz x0, 3f
    add x24, x24, #YKV_SIZE
    b 1b
3:  stp x22, x23, [x24, #YKV_VAL_P]
    b 9f
2:  mov x0, x19
    mov x1, #YKV_SIZE
    bl y_vec_push
    stp x20, x21, [x0, #YKV_KEY_P]
    stp x22, x23, [x0, #YKV_VAL_P]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_cfg_insert(x0 = key_p, x1 = key_n, x2 = val_p, x3 = val_n):
// Inserts into g_setup_cfg startup or runtime map per is_startup_key(normal(key)).
s_cfg_insert:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // key_p
    mov x20, x1                     // key_n
    mov x21, x2                     // val_p
    mov x22, x3                     // val_n
    // norm: '_' -> '-'
    mov w2, #'_'
    mov w3, #'-'
    add x4, sp, #48                 // norm STR
    bl s_key_norm_buf
    cbz x0, 9f
    // canon: '-' -> '_'
    mov x0, x19
    mov x1, x20
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #64                 // canon STR
    bl s_key_norm_buf
    cbz x0, 9f
    // db: a blank one doesn't hide the one of a file that counts less, so the last one that isn't blank is kept here
    ldp x0, x1, [sp, #64]
    ADDR x2, ck_db
    bl s_memeq_c
    cbz x0, 2f
    mov x0, x21
    mov x1, x22
    bl s_trim_uni_impl
    cbz x1, 2f
    bl s_dup_z
    ADDR x5, SYM(g_setup_cfg)
    stp x0, x1, [x5, #SC_DB_OV_P]
2:  ldp x0, x1, [sp, #48]
    bl s_is_startup_key
    ADDR x5, SYM(g_setup_cfg)
    cbnz x0, 1f
    add x5, x5, #SC_RUN_P
1:  mov x0, x5
    ldp x1, x2, [sp, #64]
    mov x3, x21
    mov x4, x22
    bl s_cfg_put_vec
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// s_cfg_find_vec(x0 = YVEC *vec, x1 = canon_cstr, x2 = STR *out): 1 if found, 0 else
s_cfg_find_vec:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #YV_PTR]     // entries*, count
    mov x21, x1                     // canon C str
    mov x22, x2                     // out STR*
1:  cbz x20, 8f
    ldp x0, x1, [x19, #YKV_KEY_P]
    mov x2, x21
    bl s_memeq_c
    cbnz x0, 7f
    add x19, x19, #YKV_SIZE
    sub x20, x20, #1
    b 1b
7:  ldp x0, x1, [x19, #YKV_VAL_P]
    stp x0, x1, [x22]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_parse_bool_str(x0 = p, x1 = n): returns 1 (true), 0 (false), or -1 (invalid)
s_parse_bool_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    cmp x20, #5
    b.hi 9f
    // Pack lowercased ASCII bytes into x3
    mov x3, #0
    mov x4, #0
1:  cmp x4, x20
    b.hs 2f
    ldrb w5, [x19, x4]
    tbnz w5, #7, 9f
    cmp w5, #'A'
    b.lo 11f
    cmp w5, #'Z'
    b.hi 11f
    add w5, w5, #32
11: lsl x6, x4, #3
    lsl x5, x5, x6
    orr x3, x3, x5
    add x4, x4, #1
    b 1b
2:  cmp x20, #1
    b.ne 3f
    cmp w3, #'1'
    b.eq 7f
    cmp w3, #'y'
    b.eq 7f
    cmp w3, #'0'
    b.eq 6f
    cmp w3, #'n'
    b.eq 6f
    b 9f
3:  cmp x20, #2
    b.ne 4f
    mov w4, #0x6E6F                 // "on"
    cmp w3, w4
    b.eq 7f
    mov w4, #0x6F6E                 // "no"
    cmp w3, w4
    b.eq 6f
    b 9f
4:  cmp x20, #3
    b.ne 5f
    movz w4, #0x6579                // "yes"
    movk w4, #0x73, lsl #16
    cmp w3, w4
    b.eq 7f
    movz w4, #0x666F                // "off"
    movk w4, #0x66, lsl #16
    cmp w3, w4
    b.eq 6f
    b 9f
5:  cmp x20, #4
    b.ne 51f
    movz w4, #0x7274                // "true"
    movk w4, #0x6575, lsl #16
    cmp w3, w4
    b.eq 7f
    b 9f
51: // len == 5: "false"
    movz x4, #0x6166
    movk x4, #0x736C, lsl #16
    movk x4, #0x65, lsl #32
    cmp x3, x4
    b.eq 6f
9:  mov x0, #-1
    b 10f
6:  mov x0, #0
    b 10f
7:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_is_inherited_env_enabled(x0 = p, x1 = n): 1 if trimmed lower is non-empty and not 0/false/no
s_is_inherited_env_enabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cbz x20, 8f
    cmp x20, #1
    b.ne 1f
    ldrb w2, [x19]
    cmp w2, #'0'
    b.eq 8f
    b 7f
1:  cmp x20, #2
    b.ne 2f
    ldrb w2, [x19, #0]
    ldrb w3, [x19, #1]
    orr w2, w2, #0x20
    orr w3, w3, #0x20
    cmp w2, #'n'
    b.ne 7f
    cmp w3, #'o'
    b.eq 8f
    b 7f
2:  cmp x20, #5
    b.ne 7f
    // check case-insensitive "false"
    mov x0, x19
    mov x1, #5
    bl s_parse_bool_str
    cbz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_is_fast_open_disabled(x0 = p, x1 = n): 1 if trimmed lower is "1"/"true"/"yes"/"on", else 0 (NOT "y")
s_is_fast_open_disabled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
    cmp x20, #1
    b.ne 1f
    ldrb w2, [x19]
    cmp w2, #'1'
    cset x0, eq
    b 9f
1:  mov x0, x19
    mov x1, x20
    bl s_parse_bool_str
    cmp x0, #1
    cset x0, eq
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_parse_u64_trimmed(x0 = p, x1 = n, x2 = u64 *out): 1 ok, 0 invalid
s_parse_u64_trimmed:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    bl s_trim_uni_impl
    cbz x1, 8f
    mov w2, #10
    bl y_parse_u128_rad
    cbnz x0, 8f                     // invalid or >2^128-1
    cbnz x2, 8f                     // >u64::MAX
    str x1, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_load_yaml_layer(x0 = path, w1 = record_proj_inherited):
// Reads YAML file (follows symlinks), parses, flattens into g_setup_cfg.
// ENOENT / ENOTDIR -> returns 0 (empty layer). Malformed / unreadable / top-level Seq -> NOT_MINE.
s_load_yaml_layer:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov w19, w1                     // record_proj_inherited
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48                 // STR file (16B)
    bl s_map_reg
    tbnz x0, #63, 10f               // preserve -E_ACCES / -E_ISDIR / -1
    cbnz x0, 8f                     // 1 == ENOENT/ENOTDIR -> empty layer
    ldp x0, x1, [sp, #48]
    add x2, sp, #64                 // YAML_NODE doc (32B)
    bl SYM(yaml_parse)
    cbnz x0, 91f
    cbz w19, 1f
    add x0, sp, #64
    bl y_doc_inherited_enabled
    ADDR x1, SYM(g_setup_cfg)
    strb w0, [x1, #SC_PROJ_INHERITED]
1:  ldr x0, [sp, #(64 + YN_KIND)]
    cmp x0, #YAML_NULL
    b.eq 8f
    cmp x0, #YAML_SEQ
    b.eq 9f                         // top-level sequence rejected in config.yaml
    add x0, sp, #64
    add x1, sp, #96                 // YAML_KV* out
    bl SYM(yaml_flatten)
    mov x20, x0                     // count
    ldr x21, [sp, #96]              // kvs*
    mov x22, #0
2:  cmp x22, x20
    b.hs 8f
    add x4, x21, x22, lsl #5        // YKV_SIZE = 32
    ldp x0, x1, [x4, #YKV_KEY_P]
    ldp x2, x3, [x4, #YKV_VAL_P]
    bl s_cfg_insert
    add x22, x22, #1
    b 2b
8:  mov x0, #0
    b 10f
91: ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_EMIT_FAULT]
    cbz w9, 9f
    ldp x0, x1, [sp, #48]
    cbz x1, 9f
    bl SYM(k_utf8)
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    add x2, sp, #96                 // STR msg
    bl SYM(yaml_diagnose_error)
    cbz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #96]
    bl SYM(error_yaml)
    cmp x0, #0
    b.le 92f
    mov x1, x21
    bl SYM(fault_keep)
    b 9f
92: ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_load_env_layer(): inserts BD_* and 4 BEADS_* aliases into g_setup_cfg
s_load_env_layer:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ADDR x0, SYM(g_ctx)
    ldr x19, [x0, #CTX_ENVP]
    cbz x19, 8f
1:  ldr x20, [x19], #8
    cbz x20, 4f
    mov x0, x20
    ADDR x1, env_bd
    bl s_starts
    cbz x0, 1b
    // Find '=' in x20 + 3
    add x21, x20, #3                // rest_p
    mov x22, #0                     // rest_n
11: ldrb w2, [x21, x22]
    cbz w2, 1b
    cmp w2, #'='
    b.eq 12f
    add x22, x22, #1
    b 11b
12: add x23, x21, x22
    add x23, x23, #1                // val_p
    mov x0, x23
    bl s_c_len
    mov x24, x0                     // val_n
    // Allocate 3 buffers of size rest_n + 1 (rest_lower, dotted, dashed)
    add x0, x22, #1
    lsl x1, x0, #1
    add x0, x0, x1                  // 3 * (rest_n + 1)
    bl SYM(arena_alloc)
    mov x25, x0                     // lower_p
    add x26, x25, x22
    add x26, x26, #1                // dotted_p
    add x3, x26, x22
    add x3, x3, #1                  // dashed_p
    str x3, [sp, #80]
    mov x4, #0
13: cmp x4, x22
    b.hs 14f
    ldrb w5, [x21, x4]
    cmp w5, #'A'
    b.lo 131f
    cmp w5, #'Z'
    b.hi 131f
    add w5, w5, #32
131: strb w5, [x25, x4]
    mov w6, #'.'
    cmp w5, #'_'
    csel w6, w6, w5, eq
    strb w6, [x26, x4]
    mov w6, #'-'
    cmp w5, #'_'
    csel w6, w6, w5, eq
    strb w6, [x3, x4]
    add x4, x4, #1
    b 13b
14: strb wzr, [x25, x22]
    strb wzr, [x26, x22]
    strb wzr, [x3, x22]
    // Insert lower, dotted, dashed
    mov x0, x25
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    mov x0, x26
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    ldr x0, [sp, #80]
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    b 1b

4:  // 4 BEADS_* mapped aliases
    ADDR x20, beads_env_aliases
5:  ldp x21, x22, [x20], #16        // env_name_eq, target_key
    cbz x21, 8f
    mov x0, x21
    bl SYM(env_find)
    cbz x0, 5b
    mov x23, x0
    bl s_c_len
    mov x24, x0
    mov x0, x22
    bl s_c_len
    mov x1, x0
    mov x0, x22
    mov x2, x23
    mov x3, x24
    bl s_cfg_insert
    b 5b

8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_normalize_prefix(x0 = raw_p, x1 = raw_n, x2 = STR *out):
// Matches br-src normalize_prefix: trim, lowercase ASCII, strip trailing '-', fallback "br".
s_normalize_prefix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2
    bl s_trim_uni_impl
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    sub x3, x20, #1
    ldrb w4, [x19, x3]
    cmp w4, #'-'
    b.ne 2f
    sub x20, x20, #1
    b 1b
2:  cbnz x20, 3f
    ADDR x0, str_default_pfx
    mov x1, #2
    stp x0, x1, [x21]
    b 9f
3:  add x0, x20, #1
    bl SYM(arena_alloc)
    mov x3, #0
4:  cmp x3, x20
    b.hs 5f
    ldrb w4, [x19, x3]
    cmp w4, #'A'
    b.lo 41f
    cmp w4, #'Z'
    b.hi 41f
    add w4, w4, #32
41: strb w4, [x0, x3]
    add x3, x3, #1
    b 4b
5:  strb wzr, [x0, x20]
    stp x0, x20, [x21]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Component 4: Path, Symlink, Redirect, Worktree, and --db Helpers
// ============================================================================

// s_is_beads_name(x0 = p, x1 = n): 1 if ".beads" or "_beads", else 0
s_is_beads_name:
    cmp x1, #6
    b.ne 9f
    ldrb w2, [x0, #0]
    cmp w2, #'.'
    b.eq 1f
    cmp w2, #'_'
    b.ne 9f
1:  ldrb w2, [x0, #1]
    cmp w2, #'b'
    b.ne 9f
    ldrb w2, [x0, #2]
    cmp w2, #'e'
    b.ne 9f
    ldrb w2, [x0, #3]
    cmp w2, #'a'
    b.ne 9f
    ldrb w2, [x0, #4]
    cmp w2, #'d'
    b.ne 9f
    ldrb w2, [x0, #5]
    cmp w2, #'s'
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// s_trim_slashes(x0 = p, x1 = n): strips trailing '/' (preserving "/" if all slashes) -> x0 = p, x1 = n'
s_trim_slashes:
    mov x2, #0                      // pos
    mov x3, #0                      // seen_non_slash
    mov x4, #0                      // last_non_slash_end
1:  cmp x2, x1
    b.hs 2f
    ldrb w5, [x0, x2]
    add x2, x2, #1
    cmp w5, #'/'
    b.eq 1b
    mov x3, #1
    mov x4, x2
    b 1b
2:  cbnz x3, 3f
    cmp x1, #0
    cset x1, ne                     // all slashes -> 1, empty -> 0
    ret
3:  mov x1, x4
    ret

// s_split_parent_file(x0 = p, x1 = n, x2 = STR *out_parent, x3 = STR *out_file):
// Matches beads_rattle/src/dbpath.rt::split_parent_file. Returns 1 ok, 0 if empty/./..
s_split_parent_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2                     // out_parent
    mov x20, x3                     // out_file
    bl s_trim_slashes
    // Scan x0[0..x1)
    mov x2, #0                      // pos
    mov x3, #0                      // seen_non_slash
    mov x4, #0                      // last_non
    mov x5, #0                      // parent_end
    mov x6, #0                      // has_slash
    mov x7, #0                      // name_start
1:  cmp x2, x1
    b.hs 2f
    ldrb w8, [x0, x2]
    cmp w8, #'/'
    b.ne 11f
    cbz x3, 10f
    mov x5, x4
10: mov x6, #1
    add x7, x2, #1
    b 12f
11: mov x3, #1
    add x4, x2, #1
12: add x2, x2, #1
    b 1b
2:  add x8, x0, x7                  // file_p
    sub x9, x1, x7                  // file_n
    cbz x9, 9f
    cmp x9, #1
    b.ne 21f
    ldrb w10, [x8]
    cmp w10, #'.'
    b.eq 9f
    b 22f
21: cmp x9, #2
    b.ne 22f
    ldrb w10, [x8, #0]
    ldrb w11, [x8, #1]
    cmp w10, #'.'
    b.ne 22f
    cmp w11, #'.'
    b.eq 9f
22: // parent len
    mov x10, #0
    cbz x6, 23f
    mov x10, #1
    cbz x5, 23f
    mov x10, x5
23: stp x0, x10, [x19]
    stp x8, x9, [x20]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_beads_dir_of(x0 = p, x1 = n, x2 = STR *out):
// Finds prefix ending at the LAST ".beads" or "_beads" component (dbpath.rt::beads_dir_of).
// Returns 1 if found (NUL-terminated copy in *out), 0 if none.
s_beads_dir_of:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    mov x22, #0                     // pos
    mov x23, #0                     // comp_start
    mov x24, #-1                    // found_end
1:  cmp x22, x20
    b.hs 2f
    ldrb w3, [x19, x22]
    cmp w3, #'/'
    b.ne 11f
    add x0, x19, x23
    sub x1, x22, x23
    bl s_is_beads_name
    cbz x0, 10f
    mov x24, x22
10: add x23, x22, #1
11: add x22, x22, #1
    b 1b
2:  add x0, x19, x23
    sub x1, x20, x23
    bl s_is_beads_name
    cbz x0, 3f
    mov x24, x20
3:  tbnz x24, #63, 8f
    mov x0, x19
    mov x1, x24
    bl s_dup_z
    stp x0, x1, [x21]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_path_join(x0 = base_p, x1 = base_n, x2 = rel_p, x3 = rel_n, x4 = STR *out):
// Joins base + "/" + rel (if rel starts with '/', copies rel; if base empty or ".", copies rel).
// Allocates NUL-terminated path in arena.
s_path_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // base_p
    mov x20, x1                     // base_n
    mov x21, x2                     // rel_p
    mov x22, x3                     // rel_n
    mov x23, x4                     // out
    cbz x22, 1f
    ldrb w5, [x21]
    cmp w5, #'/'
    b.eq 2f
1:  cbz x20, 2f
    cmp x20, #1
    b.ne 3f
    ldrb w5, [x19]
    cmp w5, #'.'
    b.eq 2f
    cmp w5, #'/'
    b.ne 3f
    // base == "/"
    add x0, x22, #2
    bl SYM(arena_alloc)
    mov x4, x0
    mov w5, #'/'
    strb w5, [x0], #1
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    add x1, x22, #1
    stp x4, x1, [x23]
    b 9f
2:  mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x23]
    b 9f
3:  // Trim trailing '/' from base
    mov x0, x19
    mov x1, x20
    bl s_trim_slashes
    mov x20, x1
    add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x4, x0
    mov x1, x19
    mov x2, x20
    bl s_copy_n
    mov w5, #'/'
    strb w5, [x0], #1
    mov x1, x21
    mov x2, x22
    bl s_copy_n
    strb wzr, [x0]
    add x1, x20, x22
    add x1, x1, #1
    stp x4, x1, [x23]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_path_build_comps(x0 = abs_flag, x1 = YVEC *comps, x2 = STR *out): builds NUL-terminated path from STR components
s_path_build_comps:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // abs_flag
    ldp x20, x21, [x1, #YV_PTR]     // STR*, count
    mov x22, x2                     // out
    // Compute total length
    mov x23, x19                    // 1 if abs else 0
    mov x3, #0
1:  cmp x3, x21
    b.hs 2f
    cbz x3, 11f
    add x23, x23, #1                // '/'
11: add x4, x20, x3, lsl #4
    ldr x5, [x4, #8]
    add x23, x23, x5
    add x3, x3, #1
    b 1b
2:  cbnz x23, 21f
    ADDR x0, str_dot
    mov x1, #1
    stp x0, x1, [x22]
    b 9f
21: add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // dst start
    cbz x19, 3f
    mov w3, #'/'
    strb w3, [x0], #1
3:  mov x3, #0
4:  cmp x3, x21
    b.hs 5f
    cbz x3, 41f
    mov w4, #'/'
    strb w4, [x0], #1
41: add x4, x20, x3, lsl #4
    ldp x1, x2, [x4]
    str x3, [sp, #64]
    bl s_copy_n
    ldr x3, [sp, #64]
    add x3, x3, #1
    b 4b
5:  strb wzr, [x0]
    sub x1, x0, x24
    stp x24, x1, [x22]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_path_norm_symlinks(x0 = path_p, x1 = path_n, x2 = STR *out, x3 = hops_left):
// Normalizes path collapsing '.', '//', and 'X/..' (expanding symlinks via sys_readlink on X before '..'
// and on the final component!), returning NUL-terminated path in *out. 0 ok, -1 error/ELOOP.
s_path_norm_symlinks:
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out STR*
    mov x22, x3                     // hops_left
    cbz x20, .pns_fail
    cmp x22, #0
    b.le .pns_fail

    // abs_flag = (p[0] == '/')
    ldrb w3, [x19]
    cmp w3, #'/'
    cset x23, eq                    // abs_flag
    add x24, sp, #96                // comps YVEC of STR (32B)
    stp xzr, xzr, [x24]
    str xzr, [x24, #16]

    mov x25, #0                     // pos
.pns_comp:
    cmp x25, x20
    b.hs .pns_done_comps
    ldrb w3, [x19, x25]
    cmp w3, #'/'
    b.ne 1f
    add x25, x25, #1
    b .pns_comp
1:  mov x26, x25                    // comp_start
2:  cmp x25, x20
    b.hs 3f
    ldrb w3, [x19, x25]
    cmp w3, #'/'
    b.eq 3f
    add x25, x25, #1
    b 2b
3:  sub x27, x25, x26               // comp_n
    add x28, x19, x26               // comp_p
    // Skip "."
    cmp x27, #1
    b.ne 4f
    ldrb w3, [x28]
    cmp w3, #'.'
    b.eq .pns_comp
4:  // Handle ".."
    cmp x27, #2
    b.ne 5f
    ldrb w3, [x28, #0]
    ldrb w4, [x28, #1]
    cmp w3, #'.'
    b.ne 5f
    cmp w4, #'.'
    b.ne 5f
    // "..": check if comps has a non-".." top component
    ldr x3, [x24, #YV_LEN]
    cbz x3, 45f
    ldr x4, [x24, #YV_PTR]
    sub x5, x3, #1
    add x5, x4, x5, lsl #4
    ldp x6, x7, [x5]
    cmp x7, #2
    b.ne 41f
    ldrb w8, [x6, #0]
    ldrb w9, [x6, #1]
    cmp w8, #'.'
    b.ne 41f
    cmp w9, #'.'
    b.eq 45f                        // top is ".." -> push ".."
41: // Build current prefix path to check if top component is a symlink!
    mov x0, x23
    mov x1, x24
    add x2, sp, #128                // tmp STR
    bl s_path_build_comps
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #192                // STAT
    bl SYM(sys_statat)
    tbnz x0, #63, 43f               // not existing -> collapse lexically
    add x9, sp, #192
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFLNK
    b.ne 43f
    // Top component IS a symlink! Readlink, join with parent + remainder (".." + rest), recurse!
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [sp, #144]              // linkbuf
    mov x1, x0
    ldr x0, [sp, #128]
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .pns_fail
    str x0, [sp, #152]              // linklen
    ldr x1, [sp, #144]
    strb wzr, [x1, x0]
    // Pop top component to get parent
    ldr x3, [x24, #YV_LEN]
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    mov x0, x23
    mov x1, x24
    add x2, sp, #160                // parent STR
    bl s_path_build_comps
    // Join parent + linkbuf (if parent == "." and !abs_flag, s_path_join drops ".")
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128                // expanded STR
    bl s_path_join
    // Append "/" + p[comp_start..n) (which starts with "..")
    ldp x0, x1, [sp, #128]
    add x2, x19, x26
    sub x3, x20, x26
    add x4, sp, #160
    bl s_path_join
    ldp x0, x1, [sp, #160]
    mov x2, x21
    sub x3, x22, #1
    bl s_path_norm_symlinks
    b .pns_ret
43: // Not a symlink: pop top component!
    ldr x3, [x24, #YV_LEN]
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    b .pns_comp
45: // No non-".." to pop: if abs_flag, ignore ".." at root; else push ".."
    cbnz x23, .pns_comp
5:  mov x0, x24
    mov x1, #16
    bl y_vec_push
    stp x28, x27, [x0]
    b .pns_comp

.pns_done_comps:
    mov x0, x23
    mov x1, x24
    mov x2, x21
    bl s_path_build_comps
    // Check if the final resolved path itself is a symlink (and if so, expand & recurse!)
    mov x0, #AT_FDCWD
    ldr x1, [x21]
    add x2, sp, #192
    bl SYM(sys_statat)
    tbnz x0, #63, .pns_ok
    add x9, sp, #192
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFLNK
    b.ne .pns_ok
    // Final component is a symlink: expand and recurse!
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [sp, #144]
    mov x1, x0
    ldr x0, [x21]
    mov x2, #4095
    bl SYM(sys_readlink)
    tbnz x0, #63, .pns_fail
    str x0, [sp, #152]
    ldr x1, [sp, #144]
    strb wzr, [x1, x0]
    // Parent of final component: pop last comp if any
    ldr x3, [x24, #YV_LEN]
    cbz x3, .pns_fail
    sub x3, x3, #1
    str x3, [x24, #YV_LEN]
    mov x0, x23
    mov x1, x24
    add x2, sp, #160
    bl s_path_build_comps
    ldp x0, x1, [sp, #160]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_path_join
    ldp x0, x1, [sp, #128]
    mov x2, x21
    sub x3, x22, #1
    bl s_path_norm_symlinks
    b .pns_ret

.pns_ok:
    mov x0, #0
    b .pns_ret
.pns_fail:
    mov x0, #-1
.pns_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret

// s_check_beads_dir_valid(x0 = path_p, x1 = path_n, x2 = STR *out_resolved, x3 = u64 *out_dev, x4 = u64 *out_ino, x5 = u32 *out_mode, w6 = allow_under):
// Normalizes symlinks on path, stats it (must be S_IFDIR), checks final basename is ".beads" (or "_beads" if allow_under).
// Returns 1 ok, 0 invalid.
s_check_beads_dir_valid:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // out_resolved
    mov x20, x3                     // out_dev
    mov x21, x4                     // out_ino
    mov x22, x5                     // out_mode
    mov w23, w6                     // allow_under
    mov x2, x19
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, 8f
    ldr x0, [x19]
    add x1, sp, #112
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #112
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne 8f
    str w3, [x22]
    LOAD_DEV_INO x4, x5, x9
    str x4, [x20]
    str x5, [x21]
    // Check basename of *out_resolved
    ldp x0, x1, [x19]
    add x2, sp, #64                 // parent STR
    add x3, sp, #80                 // file STR
    bl s_split_parent_file
    cbz x0, 8f
    ldp x0, x1, [sp, #80]
    cbnz w23, 1f
    ADDR x2, str_beads
    bl s_memeq_c
    b 9f
1:  bl s_is_beads_name
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// s_follow_redirects(x0 = start_p, x1 = start_n, x2 = STR *out_dir, x3 = u64 *out_dev, x4 = u64 *out_ino, x5 = u32 *out_mode):
// Matches setup.rt::follow_redirects (up to 10 hops, cycle check via (dev,ino), <=4096 B, final basename .beads/_beads).
// Returns 1 ok, 0 invalid.
s_follow_redirects:
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // Stack:
    //   [sp, #80..95]   cur STR
    //   [sp, #96..111]  tmp STR
    //   [sp, #112..127] file STR
    //   [sp, #128..143] dev, ino
    //   [sp, #144..159] mode, depth
    //   [sp, #160..351] visited[12] of {dev, ino} = 192 bytes
    //   [sp, #368..]    STAT_STRUCT
    mov x19, x2                     // out_dir
    mov x20, x3                     // out_dev
    mov x21, x4                     // out_ino
    mov x22, x5                     // out_mode
    mov x2, sp
    add x2, x2, #80
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .fr_fail

    // Stat initial cur
    ldr x0, [sp, #80]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_fail
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .fr_fail
    str w3, [sp, #144]
    LOAD_DEV_INO x23, x24, x9
    stp x23, x24, [sp, #160]        // visited[0]
    mov x25, #1                     // visited_cnt = 1 (depth = visited_cnt - 1)

.fr_loop:
    // Build cur + "/redirect"
    ldp x0, x1, [sp, #80]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #96
    bl s_path_join
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_done          // no redirect file
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFREG
    b.ne .fr_done                   // not a regular file -> not a redirect
    ldr x3, [sp, #(368 + STAT_SIZE_OFF)]
    cmp x3, #4096
    b.hi .fr_too_long
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #112
    bl s_map_reg
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    cmp x1, #4096
    b.hi .fr_too_long
    bl SYM(k_utf8)
    cbz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    bl s_trim_uni_impl
    cbz x1, .fr_done                // empty redirect -> stop
    cmp x25, #(MAX_REDIRECTS + 1)
    b.hs .fr_fail                   // depth >= 10 -> fail
    stp x0, x1, [sp, #128]          // what the redirect says
    // Join target against cur
    mov x2, x0
    mov x3, x1
    ldp x0, x1, [sp, #80]
    add x4, sp, #96
    bl s_path_join
    // Normalize symlinks on next
    ldr x0, [sp, #96]
    add x1, sp, #368
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq .fr_gone
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .fr_fail
    // Stat next
    ldr x0, [sp, #112]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, .fr_fail
    add x9, sp, #368
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .fr_file
    LOAD_DEV_INO x4, x5, x9
    // Self-redirect check against current (x23, x24)
    cmp x4, x23
    b.ne 1f
    cmp x5, x24
    b.eq .fr_done
1:  // Cycle check against visited[0..x25)
    mov x6, #0
    add x7, sp, #160
2:  cmp x6, x25
    b.hs 3f
    add x8, x7, x6, lsl #4
    ldp x10, x11, [x8]
    cmp x4, x10
    b.ne 21f
    cmp x5, x11
    b.eq .fr_loop_err               // cycle!
21: add x6, x6, #1
    b 2b
3:  // Accept hop
    add x8, x7, x25, lsl #4
    stp x4, x5, [x8]
    add x25, x25, #1
    mov x23, x4
    mov x24, x5
    str w3, [sp, #144]
    ldp x0, x1, [sp, #112]
    stp x0, x1, [sp, #80]
    b .fr_loop

.fr_done:
    // Verify final basename is ".beads" or "_beads"
    ldp x0, x1, [sp, #80]
    add x2, sp, #96                 // parent
    add x3, sp, #112                // file
    bl s_split_parent_file
    cbnz x0, 1f
    // "." / ".." / "/" -> canonicalize to inspect actual basename (e.g. redirect to "..")
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #96]
    add x2, sp, #128                // parent
    add x3, sp, #112                // file
    bl s_split_parent_file
    cbz x0, .fr_not_beads
1:  ldp x0, x1, [sp, #112]
    bl s_is_beads_name
    cbz x0, .fr_not_beads
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x19]
    str x23, [x20]
    str x24, [x21]
    ldr w3, [sp, #144]
    str w3, [x22]
    mov x0, #1
    b .fr_ret
.fr_not_beads:
    ldp x0, x1, [sp, #80]
    stp x0, x1, [x19]
    mov x0, #2
    b .fr_ret
.fr_gone:                           // nothing there: what the redirect says, behind the canonical folder that has the redirect
    ldr x0, [sp, #80]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #128]
    mov x4, x19
    bl s_path_join
    mov x0, #3
    b .fr_ret
.fr_file:                           // no folder: its canonical path
    ldr x0, [sp, #112]
    mov x1, x19
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    mov x0, #3
    b .fr_ret
.fr_too_long:                       // redirect file > 4096 bytes: <canon_cur>/redirect
    ldr x0, [sp, #80]
    add x1, sp, #112
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #112]
    ADDR x2, str_redirect
    mov x3, #8
    mov x4, x19
    bl s_path_join
    mov x0, #4
    b .fr_ret
.fr_loop_err:                       // cycle: "<canon_cur> -> <next_raw>"
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl SYM(policy_canonical_path)
    cbnz x0, .fr_fail
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #128]
    add x4, sp, #112
    bl s_path_join
    ldp x0, x1, [sp, #96]
    ADDR x2, err_sym_arrow
    mov x3, #err_sym_arrow_len
    add x4, sp, #96
    bl s_cat2
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #112]
    mov x4, x19
    bl s_cat2
    mov x0, #5
    b .fr_ret
.fr_fail:
    mov x0, #0
.fr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret

// s_primary_beads_from_git(x0 = git_file_p, x1 = git_file_n, x2 = wt_root_p, x3 = wt_root_n, x4 = STR *out_primary):
// Matches setup.rt::primary_beads_dir_from_git_file. Returns 1 if primary .beads dir found, else 0.
s_primary_beads_from_git:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // wt_root_p
    mov x20, x3                     // wt_root_n
    mov x21, x4                     // out_primary
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #64                 // file STR
    bl s_map_reg
    cbnz x0, .pg_none
    ldp x22, x23, [sp, #64]         // cur, rem
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbz x0, .pg_none
    // Find first line whose trimmed content starts with "gitdir:"
1:  cbz x23, .pg_none
    mov x24, #0
11: cmp x24, x23
    b.hs 12f
    ldrb w3, [x22, x24]
    cmp w3, #'\n'
    b.eq 12f
    add x24, x24, #1
    b 11b
12: mov x0, x22
    mov x1, x24
    bl s_trim_ascii_ws
    stp x0, x1, [sp, #80]
    ADDR x2, str_gitdir_pfx
    bl s_starts_n
    cbnz x0, 2f
    cmp x24, x23
    b.hs .pg_none
    add x24, x24, #1
    add x22, x22, x24
    sub x23, x23, x24
    b 1b
2:  ldp x3, x4, [sp, #80]
    add x0, x3, #7
    sub x1, x4, #7
    bl s_trim_ascii_ws
    cbz x1, .pg_none
    // gitdir = join(wt_root, raw_gitdir)
    mov x2, x0
    mov x3, x1
    mov x0, x19
    mov x1, x20
    add x4, sp, #80                 // gitdir STR
    bl s_path_join
    // Check gitdir/commondir
    ldp x0, x1, [sp, #80]
    ADDR x2, str_commondir
    mov x3, #9
    add x4, sp, #96                 // commondir_path STR
    bl s_path_join
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #112                // commondir file STR
    bl s_map_reg
    cbnz x0, 3f
    ldp x0, x1, [sp, #112]
    bl SYM(k_utf8)
    cbz x0, .pg_none
    ldp x0, x1, [sp, #112]
    bl s_trim_ascii_ws
    cbz x1, .pg_none
    mov x2, x0
    mov x3, x1
    ldp x0, x1, [sp, #80]
    add x4, sp, #128                // common_dir STR
    bl s_path_join
    b 4f
3:  // No commondir file: check parent(gitdir) basename == "worktrees"
    ldp x0, x1, [sp, #80]
    add x2, sp, #144                // worktrees STR
    add x3, sp, #160                // leaf STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #144]
    add x2, sp, #128                // common_dir STR
    add x3, sp, #160                // wt_name STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #160]
    ADDR x2, str_worktrees
    bl s_memeq_c
    cbz x0, .pg_none
4:  // Normalize symlinks & '..' on common_dir
    ldp x0, x1, [sp, #128]
    add x2, sp, #144                // common_canon STR
    mov x3, #MAX_SYMLINKS
    bl s_path_norm_symlinks
    cbnz x0, .pg_none
    // Verify basename == ".git"
    ldp x0, x1, [sp, #144]
    add x2, sp, #160                // primary_root STR
    add x3, sp, #176                // git_base STR
    bl s_split_parent_file
    cbz x0, .pg_none
    ldp x0, x1, [sp, #176]
    ADDR x2, str_git
    bl s_memeq_c
    cbz x0, .pg_none
    // primary_beads = join(primary_root, ".beads")
    ldp x0, x1, [sp, #160]
    ADDR x2, str_beads
    mov x3, #6
    mov x4, x21
    bl s_path_join
    ldr x0, [x21]
    add x1, sp, #224
    bl SYM(sys_stat)
    tbnz x0, #63, .pg_none
    add x9, sp, #224
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .pg_none
    mov x0, #1
    b .pg_ret
.pg_none:
    mov x0, #0
.pg_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// s_is_inside_dir(x0 = dir_p, x1 = dir_n, x2 = target_dev, x3 = target_ino):
// Walks upwards from dir_p via "/.." checking if any ancestor has (target_dev, target_ino). 1 yes, 0 no.
s_is_inside_dir:
    sub sp, sp, #(128 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // target_dev
    mov x20, x3                     // target_ino
    // Copy initial dir_p (or "." if empty)
    cbnz x1, 0f
    ADDR x0, str_dot
    mov x1, #1
0:  bl s_dup_z
    stp x0, x1, [sp, #80]           // cur STR
    mov x21, #0                     // depth
    mov x22, #0                     // prev_dev
    mov x23, #0                     // prev_ino
1:  ldr x0, [sp, #80]
    add x1, sp, #128
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #128
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne 8f
    LOAD_DEV_INO x4, x5, x9
    cmp x4, x19
    b.ne 2f
    cmp x5, x20
    b.eq 7f
2:  cbz x21, 3f
    cmp x4, x22
    b.ne 3f
    cmp x5, x23
    b.eq 8f                         // reached root
3:  cmp x21, #MAX_DEPTH
    b.hs 8f
    mov x22, x4
    mov x23, x5
    add x21, x21, #1
    ldp x0, x1, [sp, #80]
    ADDR x2, str_dotdot
    mov x3, #2
    add x4, sp, #80
    bl s_path_join
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(128 + STAT_STRUCT)
    ret

// s_check_routes_file_empty(x0 = path):
// 0 if file doesn't exist, is a directory (S13.5), or is valid UTF-8 with only blank/# comment lines.
// NOT_MINE if unreadable, non-UTF-8, or contains any route entry (handled by policy.S).
s_check_routes_file_empty:
    sub sp, sp, #(80 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // path
    add x1, sp, #80
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 8f
    cmn x0, #E_NOTDIR
    b.eq 8f
    tbnz x0, #63, 9f
    add x9, sp, #80
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.eq 8f                         // directory in place of routes.jsonl -> absent (S13.5)
    cmp w2, #S_IFREG
    b.ne 9f
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48
    bl s_map_reg
    cbnz x0, 9f
    ldp x19, x20, [sp, #48]         // cur, rem
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
1:  cbz x20, 8f
    mov x2, #0
2:  cmp x2, x20
    b.hs 3f
    ldrb w3, [x19, x2]
    cmp w3, #'\n'
    b.eq 3f
    add x2, x2, #1
    b 2b
3:  // Trim ASCII whitespace on line [x19..x19+x2)
    mov x0, x19
    mov x1, x2
    str x2, [sp, #64]
    bl s_trim_ascii_ws
    cbz x1, 4f
    ldrb w3, [x0]
    cmp w3, #'#'
    b.ne 9f                         // non-comment line -> NOT_MINE (belongs to policy.S)
4:  ldr x2, [sp, #64]
    cmp x2, x20
    b.hs 8f
    add x2, x2, #1
    add x19, x19, x2
    sub x20, x20, x2
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + STAT_STRUCT)
    ret

// s_is_excluded_jsonl(x0 = p, x1 = n): 1 if in setup.rt::is_excluded_jsonl list, else 0
s_is_excluded_jsonl:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, excluded_jsonl_names
1:  ldr x2, [x21], #8
    cbz x2, 8f
    mov x0, x19
    mov x1, x20
    bl s_memeq_c
    cbnz x0, 7f
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Component 5: s_beside (generalized for custom DB filename and parent dir)
// ============================================================================

#define SB_BUF 4096

// s_is_ours(x0 = folder_fd, x1 = name, x2 = STAT *, x24 = euid):
// 1 if plain file of this user (x24) with nlink==1 and mode&0600==0600, 2 if disappeared concurrently, else 0.
// Leaves mode in w9 and size in x10.
s_is_ours:
    mov w3, #0
// s_is_ours_ro(x0 = folder_fd, x1 = name, x2 = STAT *, w3 = allow_ro, x24 = euid):
// Same as s_is_ours, but when w3 != 0 requires mode&0400==0400 instead of 0600.
s_is_ours_ro:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    str w3, [sp, #24]
    bl SYM(sys_statat)
    ldr x2, [sp, #16]
    ldr w3, [sp, #24]
    ldp x29, x30, [sp], #32
    cmn x0, #AT_ENOENT
    b.eq 2f
    tbnz x0, #63, 1f
    LOAD_MODE w9, x2
    LOAD_LINKS w11, x2
    ldr w12, [x2, #STAT_UID_OFF]
    ldr x10, [x2, #STAT_SIZE_OFF]
    and w13, w9, #S_IFMT
    cmp w13, #S_IFREG
    b.ne 1f
    cmp w11, #1
    b.eq 4f
    tbz w3, #1, 1f                  // bit 1: the caller looks after other names, w11 is their number
4:  cmp w12, w24
    b.ne 1f
    mov w14, #0600
    tbz w3, #0, 3f
    mov w14, #0400
3:  and w13, w9, w14
    cmp w13, w14
    b.ne 1f
    mov x0, #1
    ret
2:  mov x0, #2                      // disappeared concurrently between getdents and statat
    ret
1:  mov x0, #0
    ret

// s_lock_is_ours(x0 = folder_fd, x1 = name, x2 = STAT *, x24 = euid):
// 1 if plain regular file of this user (x24) with mode&0600==0600 (hard links allowed for locks), else 0.
s_lock_is_ours:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    bl SYM(sys_statat)
    ldr x2, [sp, #16]
    ldp x29, x30, [sp], #32
    tbnz x0, #63, 1f
    LOAD_MODE w9, x2
    ldr w12, [x2, #STAT_UID_OFF]
    and w13, w9, #S_IFMT
    cmp w13, #S_IFREG
    b.ne 1f
    cmp w12, w24
    b.ne 1f
    and w13, w9, #0600
    cmp w13, #0600
    b.ne 1f
    mov x0, #1
    ret
1:  mov x0, #0
    ret

// s_ends_with_c(x0 = str_cstr, x1 = suf_cstr): 1 if str ends with suf, else 0
s_ends_with_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl s_c_len
    mov x21, x0                     // str_len
    mov x0, x20
    bl s_c_len
    cmp x21, x0
    b.lo 8f
    sub x9, x21, x0
    add x0, x19, x9
    mov x1, x20
    bl SYM(c_equal)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_sync_argv_flags(): bit0=flush, bit1=status, bit2=import, bit3=rename_prefix, bit4=other_mode (no side effects on CTX_FLAGS)
s_sync_argv_flags:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ARGC]
    ldr x20, [x9, #CTX_ARGV]
    mov x21, #1
    mov x22, #0                     // bit0=flush, bit1=status, bit2=import, bit3=rename_prefix, bit4=other
1:  cmp x21, x19
    b.hs 6f
    ldr x0, [x20, x21, lsl #3]
    cbz x0, 6f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 5f
    ldrb w9, [x0, #1]
    cmp w9, #'-'
    b.ne 5f
    ldrb w9, [x0, #2]
    cbz w9, 6f                      // "--" ends options
    ADDR x1, opt_s_status
    bl SYM(c_equal)
    cbz x0, 2f
    orr x22, x22, #2
    b 5f
2:  ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_flush
    bl SYM(c_equal)
    cbz x0, 3f
    orr x22, x22, #1
    b 5f
3:  ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_import
    bl SYM(c_equal)
    cbz x0, 31f
    orr x22, x22, #4
    b 5f
31: ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_rename_pfx
    bl SYM(c_equal)
    cbz x0, 32f
    orr x22, x22, #8
    b 5f
32: ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_merge
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_reconcile
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_rec_add
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_dry_run
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_witness
    bl SYM(c_equal)
    cbnz x0, 4f
    ldr x0, [x20, x21, lsl #3]
    ADDR x1, opt_s_mig_src
    bl SYM(c_equal)
    cbz x0, 5f
4:  orr x22, x22, #16
5:  add x21, x21, #1
    b 1b
6:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_sync_argv_mode(): 2 if --status alone, 1 if --flush-only alone, else 0 (no side effects on CTX_FLAGS)
s_sync_argv_mode:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl s_sync_argv_flags
    cmp x0, #1
    b.eq 7f
    cmp x0, #2
    b.eq 7f
    mov x0, #0
7:  ldp x29, x30, [sp], #16
    ret

// s_beside_dir(x0 = folder_path, x1 = db_file_p, x2 = db_file_n, w3 = db_mode, w4 = db_gid, w5 = check_locks):
// Checks locks/recovery (if check_locks!=0) and known db_file sidecars (if db_file_n!=0) in folder_path.
// check_locks bits:
//   bit 0 (1):  .br-* (excl db-write/openers) + indicates write/mutating sidecar rules when db exists
//   bit 1 (2):  .write.lock + .br-db-write-*
//   bit 2 (4):  .br_recovery dir (only when recovery/quarantine may run: missing DB + JSONL, or aged DB)
//   bit 3 (8):  .br-db-openers-*.lock (non-transition)
//   bit 4 (16): .br-db-openers-*.transition.lock (only when !SU_HAS_DB && SU_HAS_JSONL, or aged DB)
//   bit 5 (32): there is an issues.jsonl. bit 6 (64): without a database, what an old one has left may lie there
//   bit 7 (128): the command only reads. bit 9 (512): it writes, beside a database of version 19
// Returns 0 ok, NOT_MINE if anything could stop br.
s_beside_dir:
    sub sp, sp, #(144 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: check_locks (u32), [sp, #104]: mode (u32), [sp, #108]: size (u32)
    // [sp, #112..127]: folder STR, [sp, #128..143]: joined path STR, [sp, #144..]: STAT_STRUCT
    mov x19, x1                     // db_file_p
    mov x28, x2                     // db_file_n
    mov w26, w3                     // db_mode
    mov w27, w4                     // db_gid
    str w5, [sp, #96]               // check_locks
    str x0, [sp, #112]              // folder_path ptr
    bl s_c_len
    str x0, [sp, #120]              // folder_path len
    ldr x0, [sp, #112]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0                     // dir_fd
    mov x0, #SB_BUF
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
    bl SYM(sys_geteuid)
    mov x24, x0                     // euid

1:  mov x0, x20
    mov x1, x21
    mov x2, #SB_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, 8f
    cbz x0, 7f
    mov x22, x21
    add x23, x21, x0
2:  cmp x22, x23
    b.hs 1b
    add x25, x22, #DE_NAME          // entry C name
    cbz x28, 3f                     // skip db prefix check if db_file_n == 0
    // Check if entry starts with db_file[0..db_file_n)
    mov x0, x25
    bl s_c_len
    cmp x0, x28
    b.lo 3f
    mov x0, x25
    mov x1, x28
    mov x2, x19
    mov x3, x28
    bl s_memeq
    cbz x0, 3f
    // Entry starts with db_file: classify exact suffix (skip unrelated files like beads.db-other / beads.db-full!)
    add x0, x25, x28                // suf cstr
    ldrb w9, [x0]
    cbz w9, 201f                    // exact db_file itself
    ADDR x1, name_wal
    bl SYM(c_equal)
    cbnz x0, 200f
    add x0, x25, x28
    ADDR x1, name_shm
    bl SYM(c_equal)
    cbnz x0, 20f
    add x0, x25, x28
    ADDR x1, name_wal_cert
    bl SYM(c_equal)
    cbnz x0, 25f
    add x0, x25, x28
    ADDR x1, name_ns_gate
    bl SYM(c_equal)
    cbnz x0, 22f
    add x0, x25, x28
    ADDR x1, name_ns_use
    bl SYM(c_equal)
    cbnz x0, 225f
    add x0, x25, x28
    ADDR x1, name_journal
    bl SYM(c_equal)
    cbnz x0, 24f
    add x0, x25, x28
    ADDR x1, name_wal_cert_head
    bl SYM(c_equal)
    cbnz x0, 26f
    add x0, x25, x28
    ADDR x1, name_mig_state
    bl SYM(c_equal)
    cbz x0, 5f                      // unrelated beads.db* file (e.g. beads.db-other, beads.db-full): ignore!
    // .fsqlite-migration-state: when DB exists always OK; when DB absent check orphan rules (283f)
    cbz w26, 283f
    b 5f

200: // -wal: when DB absent check orphan -wal rules (280f); on observational_startup fast-open (bit 8) follow symlink to readable reg or dangling; else fall through to 201f
    cbz w26, 280f
    ldr w9, [sp, #96]
    tbz w9, #8, 201f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFLNK
    b.ne 201f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling -wal symlink under observational_startup: open sees ENOENT (absent WAL)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    tst w10, #0400
    b.eq 8f
    b 5f
201: // Main DB and -wal: owned regular nlink==1, mode 0400 if bit 7 (is_read_only) else 0600
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    ldr w3, [sp, #96]
    ubfx w3, w3, #7, #1
    orr w3, w3, #2
    bl s_is_ours_ro
    cbz x0, 8f
    cmp x0, #2
    b.eq 5f
    cmp w11, #1
    b.eq 5f
    // it has other names. br reads such a WAL, and never writes beside one
    ldr w9, [sp, #96]
    ldrb w10, [x25, x28]
    cbz w10, 2011f
    tbz w9, #7, 8f
    b 5f
2011: // the database: br reads it unless the engine's own files name another one. It writes it only if there is no such record, and then under both names:
    // the port would put a new file in the place of one of them
    tbz w9, #7, 8f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldp x0, x1, [sp, #128]
    bl SYM(recover_ours)
    cbz x0, 8f
    b 5f

20: // -shm: must be owned regular nlink==1 mode 0600 (or orphan when db_mode == 0). br reads one with other names, and never writes beside it
    cbz w26, 285f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    ldr w3, [sp, #96]
    ubfx w3, w3, #7, #1
    lsl w3, w3, #1
    bl s_is_ours_ro
    cbz x0, 8f
    b 5f

22: // -fsqlite-ns-gate: owned regular nlink==1 mode 0600 (heal.S and wal.S look after one that is looser than the database)
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_is_ours
    cbz x0, 8f
    b 5f

225: // -fsqlite-ns-use: the same, and size <= 40
    cbz w26, 282f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_is_ours
    cbz x0, 8f
    cmp x0, #2
    b.eq 5f
    cmp x10, #40
    b.hi 8f
    b 5f

24: // -journal: orphan if db_mode==0 (281f); else FIFO ok, dangling symlink ok, or (via symlink/direct) 0-byte 0600 (0400 if read-only) regular file
    cbz w26, 281f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFIFO
    b.eq 5f                         // FIFO journal -> br treats as size 0, succeeds
    cmp w11, #S_IFLNK
    b.eq 241f
    cmp w11, #S_IFREG
    b.ne 8f                         // dir / special -> fail
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f                    // non-empty journal -> fail
    ldr w12, [sp, #96]
    mov w13, #0600
    tbz w12, #7, 240f
    mov w13, #0400                  // read-only open accepts 0400 0-byte -journal
240: and w11, w10, w13
    cmp w11, w13
    b.ne 8f                         // read-only / mode-0000 -> fail (let file_setup_fault handle)
    b 5f
241: // Symlink -journal: follow via sys_stat(<folder>/<entry>)
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling symlink -journal -> br ignores
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f                    // symlink to non-empty file -> fail
    ldr w12, [sp, #96]
    mov w13, #0600
    tbz w12, #7, 242f
    mov w13, #0400
242: and w11, w10, w13
    cmp w11, w13
    b.ne 8f
    b 5f

25: // -wal-cert:
    //   db_mode == 0 (orphan): with JSONL (bit 2), allow all except mode-0000 reg; without JSONL, allow readable reg + symlinks (dir/fifo/0000 -> file_setup_fault)
    //   db_mode != 0 (DB exists): pure reads ignore; writes follow symlinks (dangling, dir, or 0600 reg ok; FIFO/0000/0444 -> file_setup_fault)
    cbnz w26, 255f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 251f
    tst w10, #0400
    b.eq 8f                         // mode 0000 regular orphan -> file_setup_fault
    b 5f
251: ldr w9, [sp, #96]
    tbnz w9, #2, 5f                 // has JSONL: br quarantines orphan link/dead/fifo/dir into .br_recovery
    cmp w11, #S_IFLNK
    b.eq 5f                         // no JSONL: -wal-cert symlink (live or dead) succeeds
    b 8f                            // no JSONL: dir / FIFO -> file_setup_fault
255: ldr w9, [sp, #96]
    tbnz w9, #0, 256f
    tbz w9, #9, 5f                  // a read: br never opens -wal-cert unless it imports (wal.S, write.S and file.S look at it then)
256:
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // dangling symlink -wal-cert: write.S/cmd_sync.S checks target parent
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq 5f                         // directory -wal-cert: wal.S::w_check_certs_on_ok handles active-WAL & settled auto-import errors
    cmp w11, #S_IFREG
    b.ne 8f                         // FIFO / special on write -> refuse safely
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 8f                         // mode 0000 / 0444 -> let file_setup_fault emit DATABASE_ERROR
    b 5f

26: // -wal-cert-head:
    //   db_mode == 0 (orphan): with JSONL (bit 2), allow all except mode-0000 reg; without JSONL, allow readable reg + dangling symlink (live link/dir/fifo/0000 -> file_setup_fault)
    //   db_mode != 0 (DB exists): clean reads & active-WAL writes ignore it, settled writes check in wal.S/write.S
    cbnz w26, 5f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 261f
    tst w10, #0400
    b.eq 8f                         // mode 0000 regular orphan -> file_setup_fault
    b 5f
261: ldr w9, [sp, #96]
    tbnz w9, #2, 5f                 // has JSONL: br quarantines orphan link/dead/fifo/dir into .br_recovery
    cmp w11, #S_IFLNK
    b.ne 8f                         // no JSONL: dir / FIFO -> file_setup_fault
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f                         // no JSONL: dangling symlink -wal-cert-head succeeds
    b 8f                            // no JSONL: symlink to existing file/dir/fifo -> file_setup_fault

// Missing-DB orphan sidecar rules (bit 6 = allow_orphans, bit 5 = has_jsonl):
280: // Orphan -wal: must be S_IFREG, nlink==1, size<=32, and O_RDONLY readable
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
#ifdef OS_MAC
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    cmp w11, #1
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cmp x12, #32
    b.hi 8f
    b 284f
281: // Orphan -journal: must be S_IFREG, size==0, and O_RDONLY readable (hard links ok)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    ldr x12, [x9, #STAT_SIZE_OFF]
    cbnz x12, 8f
    b 284f
283: // Orphan .fsqlite-migration-state: always OK without JSONL; with JSONL regular must be readable
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    tbz w9, #5, 5f
285: // Orphan -shm: regular must be readable; with JSONL non-regular moves to .br_recovery; without JSONL dead or writable-reg symlink allowed (store.rt::is_unmakeable)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 284f
    ldr w9, [sp, #96]
    tbnz w9, #5, 5f
    cmp w11, #S_IFLNK
    b.ne 8f
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    add x1, sp, #144
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 5f
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 8f
    and w11, w10, #0600
    cmp w11, #0600
    b.ne 8f
    b 5f
282: // Orphan -fsqlite-ns-gate / -fsqlite-ns-use (or .fsqlite-migration-state with JSONL)
    ldr w9, [sp, #96]
    tbz w9, #6, 8f
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.eq 284f
    ldr w9, [sp, #96]
    tbnz w9, #5, 5f                 // non-regular moved to .br_recovery/*.bak when has_jsonl
    b 8f
284: // Verify regular orphan is O_RDONLY readable (else stopped-recovery / EACCES fault)
    mov x0, x25
    bl s_c_len
    mov x3, x0
    ldp x0, x1, [sp, #112]
    mov x2, x25
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    bl SYM(sys_close)
    b 5f

3:  ldr w9, [sp, #96]               // check_flags: bit0=.br-*, bit1=write/db-write, bit2=.br_recovery, bit3=openers, bit4=transition
    cbz w9, 5f
    tbz w9, #2, 31f
    mov x0, x25
    ADDR x1, name_recovery
    bl s_starts
    cbz x0, 31f
    ldrb w9, [x22, #DE_TYPE]
    cmp w9, #DT_DIR
    b.ne 8f
    cbnz w26, 5f
    // Missing-DB JSONL rebuild needs writable .br_recovery/
    mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl SYM(sys_statat)
    tbnz x0, #63, 8f
    add x9, sp, #144
    LOAD_MODE w10, x9
    tst w10, #S_IWUSR
    b.eq 8f
    b 5f
31: ldr w9, [sp, #96]
    tbz w9, #1, 33f
    mov x0, x25
    ADDR x1, name_write_lock
    bl s_starts
    cbnz x0, 4f
    mov x0, x25
    ADDR x1, name_br_db_write
    bl s_starts
    cbnz x0, 4f
33: ldr w9, [sp, #96]
    tbz w9, #3, 34f
    mov x0, x25
    ADDR x1, name_br_openers
    bl s_starts
    cbz x0, 34f
    // Distinguish .transition.lock (only check if bit 4 set) from .lock
    mov x0, x25
    ADDR x1, name_trans_suf
    bl s_ends_with_c
    cbz x0, 4f
    ldr w9, [sp, #96]
    tbnz w9, #4, 4f
    b 5f
34: ldr w9, [sp, #96]
    tbz w9, #0, 5f
    mov x0, x25
    ADDR x1, name_br
    bl s_starts
    cbz x0, 5f
    mov x0, x25
    ADDR x1, name_br_db_write
    bl s_starts
    cbnz x0, 5f
    mov x0, x25
    ADDR x1, name_br_openers
    bl s_starts
    cbnz x0, 5f
4:  mov x0, x20
    mov x1, x25
    add x2, sp, #144
    bl s_lock_is_ours
    cbz x0, 8f
5:  ldrh w9, [x22, #DE_LENGTH]
    cbz w9, 8f
    add x22, x22, x9
    b 2b

7:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 10f
8:  mov x0, x20
    bl SYM(sys_close)
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(144 + STAT_STRUCT)
    ret

// ============================================================================
// Component 6: Command Classification Helpers & setup_open
// ============================================================================

RODATA
s_routed:
    .byte CMD_SHOW, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_COMMENTS_ADD, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DELETE, CMD_DEFER, CMD_UNDEFER, CMD_GRAPH
    .byte CMD_LABEL_LIST, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_DEP_ADD, CMD_DEP_REMOVE, CMD_DEP_LIST, CMD_DEP_TREE, CMD_AUDIT_LOG, CMD_LINT, 255
TEXT

// int64_t setup_cmd_is_routed(int64_t cmd_id): 1 if routes.jsonl says in which tracker this command looks for the ids of its line, else 0
FN(setup_cmd_is_routed)
s_cmd_is_routed:
    ADDR x9, s_routed
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret
END(setup_cmd_is_routed)

// int64_t setup_follow_redirects(const char *path, uint64_t path_n, STR *out): 1 ok, 0 err
FN(setup_follow_redirects)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x3, sp, #16                 // dev
    add x4, sp, #24                 // ino
    add x5, sp, #32                 // mode
    bl s_follow_redirects
    cmp x0, #1
    cset x0, eq
    ldp x29, x30, [sp], #48
    ret
END(setup_follow_redirects)

// int64_t setup_cmd_opens_storage(int64_t cmd_id): 1 if command opens storage in setup_open (write_makes_db), else 0
FN(setup_cmd_opens_storage)
    tbnz x0, #63, 8f
    ADDR x9, s_opens_storage
1:  ldrb w10, [x9], #1
    cmp w10, #0xff
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret
END(setup_cmd_opens_storage)

// int64_t setup_cmd_is_write(int64_t cmd_id): 1 if command is a mutating write command, else 0
// uint64_t setup_only_reads(void): 1 if this command changes no issue, so that `br` doesn't check them again, and keeps no copy of the file.
// sync is asked for itself where it matters, and counts as a write here
FN(setup_only_reads)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.eq 1f
    bl SYM(setup_cmd_is_write)
    cmp x0, #0
    cset x0, eq
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret
END(setup_only_reads)

FN(setup_cmd_is_write)
    tbnz x0, #63, 8f
    cmp x0, #CMD_ORPHANS
    b.eq 5f
    ADDR x9, s_write_cmds
1:  ldrb w10, [x9], #1
    cmp w10, #0xff
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    mov x0, #1
    ret
5:  stp x29, x30, [sp, #-64]!       // orphans is one with --fix
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    str x10, [sp, #16]              // line_command sets them back to those of the line alone
    add x1, sp, #32                 // LINE
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #16]
    str x10, [x9, #CTX_FLAGS]
    cbnz x0, 6f
    add x0, sp, #32
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #64
    ret
6:  ldp x29, x30, [sp], #64
8:  mov x0, #0
    ret
END(setup_cmd_is_write)

// s_cmd_checks_prefix(x0 = cmd_id or -1, x1 = ctx_flags):
// S13.1.1: 1 if command fails on unusable configured issue_prefix even beside an existing DB.
s_cmd_checks_prefix:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    tbnz x0, #63, 8f
    // CMD_SYNC ignores empty issue_prefix beside an existing DB unless --rename-prefix (or reconcile/other)
    cmp x0, #CMD_SYNC
    b.ne 0f
    bl s_sync_argv_flags
    cmp x0, #1                      // --flush-only alone
    b.eq 8f
    cmp x0, #2                      // --status alone
    b.eq 8f
    cmp x0, #4                      // --import-only alone (no --rename-prefix)
    b.eq 8f
    b 7f
0:  // Commands that NEVER check prefix beside a DB:
    cmp x0, #CMD_COUNT
    b.eq 8f
    cmp x0, #CMD_STALE
    b.eq 8f
    cmp x0, #CMD_LINT
    b.eq 8f
    cmp x0, #CMD_CHANGELOG
    b.eq 8f
    cmp x0, #CMD_QUERY_LIST
    b.eq 8f
    cmp x0, #CMD_LABEL_LIST_ALL
    b.eq 8f
    cmp x0, #CMD_WHERE
    b.eq 8f
    cmp x0, #CMD_INFO
    b.eq 8f
    cmp x0, #CMD_CONFIG
    b.eq 8f
    cmp x0, #CMD_CONFIG_LIST
    b.lo 1f
    cmp x0, #CMD_CONFIG_PATH
    b.ls 8f
1:  // Commands that check prefix ONLY when NOT --json/--format toon/--format csv (text mode, lib.rt:1002):
    cmp x0, #CMD_LIST
    b.eq 2f
    cmp x0, #CMD_SEARCH
    b.eq 2f
    cmp x0, #CMD_STATS
    b.eq 2f
    cmp x0, #CMD_STATUS
    b.ne 7f
2:  mov w9, #(F_JSON | F_TOON | F_CSV)
    tst x1, x9
    cset x0, eq
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// s_is_fixed_ro(): 1 iff CLI flags --no-auto-import AND --no-auto-flush are both given (not --allow-stale)
s_is_fixed_ro:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 1f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cmp x0, #0
    cset x0, ne
1:  ldp x29, x30, [sp], #16
    ret

RODATA
// those that open the database at the start and never ask for the file's name again
s_unread:
    .byte CMD_LIST, CMD_READY, CMD_BLOCKED, CMD_STALE, CMD_STATS, CMD_STATUS, CMD_COORDINATION, CMD_COORDINATION_STATUS, CMD_SCHEDULER
    .byte CMD_DEP_CYCLES, CMD_COUNT, CMD_SEARCH, CMD_LINT, CMD_LABEL_LIST_ALL, CMD_QUERY_LIST, CMD_QUERY_RUN, CMD_CHANGELOG, 255
// of these, those that ask the settings for colors before they print text, and with them for the file
s_unread_loud:
    .byte CMD_LIST, CMD_READY, CMD_BLOCKED, CMD_STATS, CMD_STATUS, CMD_SEARCH, 255
s_unread_csv: .asciz "csv"
// those that look for it, but take a folder as no file
s_unread_folder:
    .byte CMD_SHOW, CMD_GRAPH, CMD_COMMENTS, CMD_COMMENTS_LIST, CMD_EPIC_STATUS, CMD_DEP_LIST, CMD_DEP_TREE, CMD_LABEL_LIST, CMD_GATE_LIST, CMD_AUDIT_LOG
    .byte CMD_AUDIT_SUMMARY, CMD_ORPHANS, 255
TEXT

// s_jsonl_unread(x0 = 1 if issues.jsonl is a folder; x19 SETUP *, x20 the settings, x21 the command, x22 the flags) -> 1 if this command answers from
// the database and doesn't care, -1 beside a database of an older schema: br looks at that first, and says so in words that aren't ported.
// A frame of its own, and only reads its caller's registers
s_jsonl_unread:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    str x23, [sp, #16]
    // [sp, #32]: LINE, [sp, #64]: the database's first 64 bytes, [sp, #128]: 1 for a folder
    str x0, [sp, #128]
    tbz x22, #1, 10f
    mov x0, x21                     // --no-db: a command that only reads has no eye for the database
    bl s_cmd_is_pure_read
    cbnz x0, 8f
10: ldrb w9, [x20, #SC_DB_EXISTS]
    cbz w9, 8f
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, 8f
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x23, x0
    add x1, sp, #64
    mov x2, #64
    bl SYM(sys_read)
    str x0, [sp, #136]
    mov x0, x23
    bl SYM(sys_close)
    ldr x9, [sp, #136]
    cmp x9, #64
    b.ne 13f
    ldr w9, [sp, #(64 + 60)]
    rev w9, w9
    cmp w9, #19
    b.hs 13f
    cbnz w9, 12f
    ldr x9, [sp, #64]               // 0 only counts in a file that begins as a database: "SQLite f"
    movz x10, #0x5153
    movk x10, #0x694c, lsl #16
    movk x10, #0x6574, lsl #32
    movk x10, #0x6620, lsl #48
    cmp x9, x10
    b.ne 13f
12: mov x0, #-1
    b 9f
13: ldr x23, [sp, #128]
    tbnz x22, #1, 8f                // F_NO_DB
    ldrb w9, [x20, #SC_NO_AUTO_IMPORT]
    cbz w9, 8f
    ADDR x9, s_unread
1:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 2f
    cmp w10, w21
    b.ne 1b
    cbnz x23, 7f
    ADDR x9, s_unread_loud
5:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 7f
    cmp w10, w21
    b.ne 5b
    mov x9, #(F_JSON | F_TOON)
    cmp x21, #CMD_BLOCKED           // it asks even if it prints nothing
    b.eq 6f
    mov x9, #(F_JSON | F_TOON | F_QUIET)
6:  tst x22, x9
    b.ne 7f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_FLAGS]
    mov x0, x21
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x23, [x9, #CTX_FLAGS]
    cbnz x0, 14f
    add x0, sp, #32
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 8f
    ADDR x1, s_unread_csv
    bl SYM(c_equal)
    cbnz x0, 7f
    b 8f
14: mov x0, #-1
    b 9f
2:  cbz x23, 8f
    ADDR x9, s_unread_folder
3:  ldrb w10, [x9], #1
    cmp w10, #255
    b.eq 4f
    cmp w10, w21
    b.ne 3b
    cmp x21, #CMD_ORPHANS
    b.ne 7f
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, 7f
4:  mov x0, x21                     // a change is made, and br warns that it can't write the file: not ported
    bl SYM(setup_cmd_is_write)
    cbz x0, 8f
    cmp x21, #CMD_SYNC
    b.eq 8f
    mov x0, #-1
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// s_cmd_is_pure_read(x0 = cmd_id or -1): 1 for read commands that use fast-open beside an existing DB
// (matches br main.rs supports_read_only_fast_open && (fixed_ro || supports_auto_import_read_only_probe))
s_cmd_is_pure_read:
    stp x29, x30, [sp, #-(32 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    tbnz x19, #63, 8f
    cmp x19, #CMD_LIST
    b.eq 7f
    cmp x19, #CMD_READY
    b.eq 7f
    cmp x19, #CMD_BLOCKED
    b.eq 7f
    cmp x19, #CMD_SHOW
    b.eq 7f
    cmp x19, #CMD_SEARCH
    b.eq 7f
    cmp x19, #CMD_COUNT
    b.eq 7f
    cmp x19, #CMD_STALE
    b.eq 7f
    cmp x19, #CMD_COMMENTS
    b.eq 7f
    cmp x19, #CMD_COMMENTS_LIST
    b.eq 7f
    cmp x19, #CMD_DEP_LIST
    b.eq 7f
    cmp x19, #CMD_DEP_TREE
    b.eq 7f
    cmp x19, #CMD_DEP_CYCLES
    b.eq 7f
    cmp x19, #CMD_GRAPH
    b.eq 7f
    cmp x19, #CMD_CHANGELOG
    b.eq 7f
    cmp x19, #CMD_COORDINATION
    b.eq 7f
    cmp x19, #CMD_COORDINATION_STATUS
    b.eq 7f
    cmp x19, #CMD_SCHEDULER
    b.eq 7f
    cmp x19, #CMD_EPIC_STATUS
    b.eq 7f
    cmp x19, #CMD_LABEL_LIST_ALL
    b.eq 7f
    cmp x19, #CMD_QUERY_LIST
    b.eq 7f
    cmp x19, #CMD_QUERY_RUN
    b.eq 7f
    cmp x19, #CMD_LABEL_LIST
    b.eq 1f
    cmp x19, #CMD_LINT
    b.eq 2f
    cmp x19, #CMD_STATS
    b.eq 3f
    cmp x19, #CMD_STATUS
    b.eq 3f
    cmp x19, #CMD_ORPHANS
    b.eq 4f
    b 8f
1:  // CMD_LABEL_LIST: only with no issue arg (even with fixed_ro)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    ldr w9, [sp, #(32 + L_NWORDS)]
    cbz w9, 7f
    b 8f
2:  // CMD_LINT: fixed_ro || no ids
    bl s_is_fixed_ro
    cbnz x0, 7f
    b 1b
3:  // CMD_STATS / CMD_STATUS: fixed_ro || --no-activity
    bl s_is_fixed_ro
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cbnz x0, 7f
    b 8f
4:  // CMD_ORPHANS: fixed_ro && !--fix
    bl s_is_fixed_ro
    cbz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    add x1, sp, #32
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 8f
    add x0, sp, #32
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cbz x0, 7f
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + L_SIZE)
    ret

// s_cmd_rejects_dead_jsonl(x0 = cmd_id or -1):
// 1 for the writing commands that fail beside a dangling issues.jsonl symlink, with a database.
s_cmd_rejects_dead_jsonl:
    tbnz x0, #63, 8f
    cmp x0, #CMD_CREATE
    b.eq 7f
    cmp x0, #CMD_Q
    b.eq 7f
    cmp x0, #CMD_UPDATE
    b.eq 7f
    cmp x0, #CMD_CLOSE
    b.eq 7f
    cmp x0, #CMD_REOPEN
    b.eq 7f
    cmp x0, #CMD_DELETE
    b.eq 7f
    cmp x0, #CMD_DEFER
    b.eq 7f
    cmp x0, #CMD_UNDEFER
    b.eq 7f
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 7f
    cmp x0, #CMD_DEP_ADD
    b.eq 7f
    cmp x0, #CMD_DEP_REMOVE
    b.eq 7f
    cmp x0, #CMD_LABEL_ADD
    b.eq 7f
    cmp x0, #CMD_LABEL_REMOVE
    b.eq 7f
    cmp x0, #CMD_SYNC
    b.eq 7f
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// s_env_format_kind(x0 = C string or 0):
// Returns 0 = unset/unknown, 1 = text/plain, 2 = json/toon/csv (non-plain format that changes output).
s_env_format_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x0, 8f
    mov x19, x0
    bl s_c_len
    mov x1, x0
    mov x0, x19
    bl s_trim_uni_impl
    cbz x1, 8f
    cmp x1, #5
    b.hi 8f
    // Pack lowercased bytes into x3
    mov x3, #0
    mov x4, #0
1:  cmp x4, x1
    b.hs 2f
    ldrb w5, [x0, x4]
    tbnz w5, #7, 8f
    cmp w5, #'A'
    b.lo 11f
    cmp w5, #'Z'
    b.hi 11f
    add w5, w5, #32
11: lsl x6, x4, #3
    lsl x5, x5, x6
    orr x3, x3, x5
    add x4, x4, #1
    b 1b
2:  cmp x1, #3
    b.ne 3f
    movz w4, #0x7363                // "csv"
    movk w4, #0x76, lsl #16
    cmp x3, x4
    b.eq 7f
    b 8f
3:  cmp x1, #4
    b.ne 4f
    movz w4, #0x6574                // "text"
    movk w4, #0x7478, lsl #16
    cmp x3, x4
    b.eq 6f
    movz w4, #0x736A                // "json"
    movk w4, #0x6E6F, lsl #16
    cmp x3, x4
    b.eq 7f
    movz w4, #0x6F74                // "toon"
    movk w4, #0x6E6F, lsl #16
    cmp x3, x4
    b.eq 7f
    b 8f
4:  // len == 5: "plain" = 0x6E69616C70
    movz x4, #0x6C70
    movk x4, #0x6961, lsl #16
    movk x4, #0x6E, lsl #32
    cmp x3, x4
    b.eq 6f
8:  mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_db_name_in_dir(x0 = dir_p, x1 = dir_n, x2 = STR *out_name):
// Reads dir/metadata.json "database" if valid non-blank string, else "beads.db".
// Used ONLY by worktree check (before main metadata parse).
s_db_name_in_dir:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2                     // out
    ADDR x3, mval_beads_db
    mov x4, #8
    stp x3, x4, [x19]
    ADDR x2, str_metadata_json
    mov x3, #13
    add x4, sp, #32                 // path STR
    bl s_path_join
    ldr x0, [sp, #32]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #48                 // file STR
    bl s_map_reg
    cbnz x0, 9f
    // Temporarily save g_setup_cfg meta fields, parse, read SC_META_DB, restore
    ADDR x20, SYM(g_setup_cfg)
    stp xzr, xzr, [x20, #SC_META_DB_P]
    stp xzr, xzr, [x20, #SC_META_JSONL_P]
    strb wzr, [x20, #SC_HAS_RETENTION]
    str xzr, [x20, #SC_RETENTION_DAYS]
    ldp x0, x1, [sp, #48]
    bl s_parse_metadata
    cbnz x0, 8f
    ldp x0, x1, [x20, #SC_META_DB_P]
    cbz x0, 8f
    stp x0, x1, [x19]
8:  stp xzr, xzr, [x20, #SC_META_DB_P]
    stp xzr, xzr, [x20, #SC_META_JSONL_P]
    strb wzr, [x20, #SC_HAS_RETENTION]
    str xzr, [x20, #SC_RETENTION_DAYS]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// s_stat_is_reg_follow(x0 = path): 1 if sys_stat succeeds and S_IFREG, else 0
s_stat_is_reg_follow:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    add x9, sp, #32
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFREG
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// s_say_who(x0 = g_setup_cfg*, x1 = the database's path as it was given)
s_say_who:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x19, x0, #SC_WHO
    mov x20, x1
    mov x0, x20
    bl s_c_len
    mov x3, x0
    mov x2, x20
    ADDR x0, su_who_db
    mov x1, #su_who_db_len
    mov x4, x19
    bl s_cat2
    ldp x0, x1, [x19]
    ADDR x2, su_who_end
    mov x3, #1
    mov x4, x19
    bl s_cat2
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// s_env_db(x0 = g_setup_cfg*) -> the first of BD_DB, BD_DATABASE and BEADS_DB that isn't empty, or 0. Blanks count as a path (leaf)
s_env_db:
    mov x1, x0
    ldr x0, [x1, #SC_ENV_BD_DB]
    cbz x0, 1f
    ldrb w2, [x0]
    cbnz w2, 9f
1:  ldr x0, [x1, #SC_ENV_BD_DATABASE]
    cbz x0, 2f
    ldrb w2, [x0]
    cbnz w2, 9f
2:  ldr x0, [x1, #SC_ENV_BEADS_DB]
    cbz x0, 9f
    ldrb w2, [x0]
    cbnz w2, 9f
    mov x0, #0
9:  ret

// s_discover_env_beads_for_cli_db(x0 = g_setup_cfg*, x1 = STR *out_dir):
// Matches dbpath.rt::env_beads_dir_from_db + env_beads_dir.
// Returns 1 found (*out_dir, SC_DIR_DEV/INO/MODE filled), 0 none (fall through to walk), -1 error!
s_discover_env_beads_for_cli_db:
    sub sp, sp, #(112 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cfg
    mov x20, x1                     // out_dir
    // 1. First non-empty of BD_DB, BD_DATABASE, BEADS_DB
    mov x0, x19
    bl s_env_db
    cbz x0, 2f
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, sp, #64                 // derived STR
    bl s_beads_dir_of
    cbz x0, 2f                      // no .beads/_beads component -> fall through to BEADS_DIR!
    // Must not be _beads, must not be symlink, must not have redirect, must be valid .beads
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #112
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.ne 9f
    ldp x0, x1, [sp, #64]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #80
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [sp, #64]
    mov x2, x20
    add x3, x19, #SC_DIR_DEV
    add x4, x19, #SC_DIR_INO
    add x5, x19, #SC_DIR_MODE
    mov w6, #0                      // allow_under = 0
    bl s_check_beads_dir_valid
    cbz x0, 9f
    b 7f
    b 10f

2:  // 2. BEADS_DIR, if there is more in it than blanks. They belong to the path
    ldr x21, [x19, #SC_ENV_BEADS_DIR]
    cbz x21, 8f
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, 8f
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #64]
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #112
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFDIR
    b.ne 9f
    ldp x0, x1, [sp, #64]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #80
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #112
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne 9f
    ldp x0, x1, [sp, #64]
    mov x2, x20
    add x3, x19, #SC_DIR_DEV
    add x4, x19, #SC_DIR_INO
    add x5, x19, #SC_DIR_MODE
    mov w6, #0
    bl s_check_beads_dir_valid
    cbz x0, 9f
7:  ldp x0, x1, [sp, #64]
    stp x0, x1, [x19, #SC_SOURCE_P]
    mov w0, #1
    strb w0, [x19, #SC_SOURCE_NAMED]
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT)
    ret

// The commands for which `br` opens the database before it looks at their words. (sync does it for itself. where, info, config, doctor, history,
// vcs-status, agents and schema don't.)
RODATA
s_opens_storage:
    .byte CMD_BLOCKED, CMD_CHANGELOG, CMD_CLOSE, CMD_COMMENTS, CMD_COUNT, CMD_CREATE, CMD_DEFER, CMD_DELETE, CMD_GRAPH, CMD_LINT, CMD_LIST
    .byte CMD_ORPHANS, CMD_Q, CMD_READY, CMD_REOPEN, CMD_SCHEDULER, CMD_SEARCH, CMD_SHOW, CMD_STALE, CMD_STATS, CMD_STATUS, CMD_UNDEFER
    .byte CMD_UPDATE, CMD_AUDIT_LOG, CMD_AUDIT_SUMMARY, CMD_CAPACITY_EXEMPTIONS, CMD_COMMENTS_ADD, CMD_COMMENTS_LIST, CMD_COORDINATION_STATUS
    .byte CMD_DEP_ADD, CMD_DEP_IMPORT, CMD_DEP_REMOVE, CMD_DEP_LIST, CMD_DEP_TREE, CMD_DEP_CYCLES, CMD_EPIC_STATUS, CMD_EPIC_CLOSE_ELIGIBLE
    .byte CMD_GATE_LIST, CMD_GATE_REPORT, CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_LIST, CMD_LABEL_LIST_ALL, CMD_LABEL_RENAME
    .byte CMD_QUERY_SAVE, CMD_QUERY_RUN, CMD_QUERY_LIST, CMD_QUERY_DELETE, 0xff
s_write_cmds:
    .byte CMD_CREATE, CMD_Q, CMD_UPDATE, CMD_CLOSE, CMD_REOPEN, CMD_DEFER, CMD_UNDEFER, CMD_DELETE
    .byte CMD_COMMENTS_ADD, CMD_DEP_ADD, CMD_DEP_REMOVE, CMD_DEP_IMPORT
    .byte CMD_LABEL_ADD, CMD_LABEL_REMOVE, CMD_LABEL_RENAME
    .byte CMD_EPIC_CLOSE_ELIGIBLE, CMD_GATE_REPORT, CMD_QUERY_SAVE, CMD_QUERY_DELETE, 0xff
TEXT

// s_desc_path(x0 = p, x1 = n, x2 = role_cstr, x3 = STR *out): formats "<role sha256=HEX64>" into arena.
s_desc_path:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79]: digest32, [sp, #80..143]: hex64
    mov x19, x2                     // role_cstr
    mov x20, x3                     // out STR*
    add x2, sp, #48
    bl SYM(sha256)
    add x0, sp, #48
    add x1, sp, #80
    bl SYM(hex32)
    mov x0, x19
    bl s_c_len
    mov x21, x0                     // role_len
    add x22, x21, #74               // '<' + role + " sha256=" (8) + 64 + '>'
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, x0                      // write cursor
    mov w10, #'<'
    strb w10, [x9], #1
    mov x11, #0
1:  cmp x11, x21
    b.hs 2f
    ldrb w10, [x19, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 1b
2:  ADDR x12, s_desc_mid
    mov x11, #0
3:  mov x13, #s_desc_mid_len
    cmp x11, x13
    b.hs 4f
    ldrb w10, [x12, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 3b
4:  add x12, sp, #80
    mov x11, #0
5:  cmp x11, #64
    b.hs 6f
    ldrb w10, [x12, x11]
    strb w10, [x9], #1
    add x11, x11, #1
    b 5b
6:  mov w10, #'>'
    strb w10, [x9], #1
    strb wzr, [x9]
    stp x0, x22, [x20]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// s_touch_hold(x0 = SETUP *su, x1 = uint64_t kind): acquires and releases lock set `kind` via file.S::hold_take/hold_drop.
// Returns 0 on success, non-zero on error.
s_touch_hold:
    sub sp, sp, #(32 + H_SIZE_LOCAL)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    add x2, sp, #32                 // HOLD on stack (128B)
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE_LOCAL)
    ret

// s_db_header_ver(x0 = db_path_cstr): user_version (0..0xffffffff) if valid SQLite header, else -1.
s_db_header_ver:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..95]: 64-byte SQLite header buf
    cbz x0, 8f
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0                     // fd
    add x1, sp, #32
    mov x2, #64
    bl SYM(sys_read)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cmp x20, #64
    b.lt 8f
    add x0, sp, #32
    mov x1, #16
    ADDR x2, s_sqlite_magic
    mov x3, #16
    bl s_memeq
    cbz x0, 8f
    ldrb w9, [sp, #92]
    ldrb w10, [sp, #93]
    ldrb w11, [sp, #94]
    ldrb w12, [sp, #95]
    lsl w9, w9, #24
    orr w9, w9, w10, lsl #16
    orr w9, w9, w11, lsl #8
    orr w9, w9, w12
    mov w0, w9
    b 9f
8:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// s_db_is_aged(x0 = db_path_cstr): 1 if that is a SQLite database of a version before 19, else 0.
s_db_is_aged:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl s_db_header_ver
    cmp x0, #19                     // -1 is above every version
    cset x0, lo
    ldp x29, x30, [sp], #16
    ret

// s_check_dirs_ok(x0 = SETUP *su, x1 = cmd_id): 0 if .beads & DB parent dir writable and sidecars/locks clean, else 1.
s_check_dirs_ok:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // su
    ADDR x20, SYM(g_setup_cfg)      // cfg
    mov x22, #1                     // look at the files beside the database
    ldr w0, [x19, #SU_HAS_DB]
    cbnz w0, 11f
    cmp x1, #CMD_WHERE              // these two never make a database: what an old one has left is only named
    csel x22, xzr, x22, eq
    cmp x1, #CMD_INFO
    csel x22, xzr, x22, eq
11: cmp x1, #CMD_SYNC
    b.ne 12f
    ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 20f                     // sync with missing DB: check locks + transition + safe orphans if jsonl
    bl s_sync_argv_mode
    cmp x0, #2                      // sync --status alone beside DB: ONLY openers unless fast-open disabled!
    b.ne 115f
    mov x21, #(8 | 128 | 256)       // openers + is_read_only + sync --status fast-open (-wal symlink allowed)
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, 3f
    mov x21, #10                    // BR_DISABLE_READ_ONLY_FAST_OPEN=1 -> takes .write.lock + .br-db-write-* + openers
    b 3f
115: mov x21, #11                   // sync --flush-only / import / other beside DB: no .sync.lock; check .br_recovery + .transition.lock if aged
    ldr x0, [x19, #SU_DB]
    bl s_db_is_aged
    cbz x0, 3f
    mov x21, #31
    b 3f
12: mov x0, x1                      // cmd_id
    bl s_cmd_is_pure_read
    cbnz x0, 1f
    ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 2f                      // write with missing DB: check transition iff SU_HAS_JSONL
    ldr x0, [x19, #SU_DB]
    bl s_db_header_ver
    mov x21, #(512 | 8 | 2)         // beside a v19 database: write/db-write + openers. .br-jsonl-write-* comes later, as AUTO_FLUSH_FAILED
    cmp x0, #19
    b.eq 3f
    mov x21, #11                    // another version: jsonl-write + write/db-write + openers
    tbnz x0, #63, 3f
    cmp x0, #19
    b.hs 3f
    mov x21, #31                    // an aged one is made anew: .br_recovery + .transition.lock
    b 3f
1:  ldr w0, [x19, #SU_HAS_DB]
    cbz w0, 2f
    mov x21, #(8 | 128)             // openers + is_read_only
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, 15f
    mov x21, #10                    // write.lock/db-write + openers (non-transition)
15: ldr x0, [x19, #SU_DB]
    bl s_db_is_aged
    cbz x0, 16f
    bic x21, x21, #128              // an old one is rebuilt before it is read: that isn't only a read
    orr x21, x21, #16               // aged DB read may rebuild -> check .transition.lock (fallback to --no-db in file_setup_fault)
    b 3f
16: tbz x21, #7, 3f                 // observational_startup: read_only_fast_open (bit 7) && --no-auto-import && --no-auto-flush
    bl s_is_fixed_ro
    cbz x0, 3f
    orr x21, x21, #256              // follow -wal symlink (main.rs:124 skips schema_migration symlink check)
    b 3f
20: mov x21, #11                    // CMD_SYNC with missing DB without JSONL
    ldr w0, [x19, #SU_HAS_JSONL]
    cbz w0, 3f
    mov x21, #(31 | 32 | 64)        // CMD_SYNC with missing DB + JSONL: allow safe orphans (rebuilt into .br_recovery/*.bak)
    b 3f
2:  mov x21, #(10 | 64)             // missing DB without JSONL: write.lock/db-write + openers + allow safe orphans (NO jsonl-write, NO transition!)
    ldr w0, [x19, #SU_HAS_JSONL]
    cbz w0, 3f
    mov x21, #(31 | 32 | 64)        // missing DB with JSONL: jsonl-write + write/db-write + .br_recovery + openers + transition + has_jsonl + safe orphans
3:  ldr w0, [x20, #SC_DIR_MODE]
    tst w0, #S_IWUSR
    b.eq 9f
    ldr w0, [x20, #SC_DB_PAR_MODE]
    tst w0, #S_IWUSR
    b.eq 9f
    ldp x0, x1, [x20, #SC_DIR_DEV]
    ldp x2, x3, [x20, #SC_DB_PAR_DEV]
    cmp x0, x2
    b.ne 4f
    cmp x1, x3
    b.ne 4f
    ldr x0, [x19, #SU_DIR]
    ldp x1, x2, [x20, #SC_DB_FILE_P]
    cmp x22, #0
    csel x2, xzr, x2, eq
    ldr w3, [x20, #SC_DB_MODE]
    ldr w4, [x20, #SC_DB_GID]
    mov w5, w21
    bl s_beside_dir
    cbnz x0, 9f
    b 8f
4:  ldr x0, [x19, #SU_DIR]
    mov x1, #0
    mov x2, #0
    mov w3, #0
    mov w4, #0
    mov w5, w21
    bl s_beside_dir
    cbnz x0, 9f
    ldr x0, [x20, #SC_DB_PARENT_P]
    ldp x1, x2, [x20, #SC_DB_FILE_P]
    cmp x22, #0
    csel x2, xzr, x2, eq
    ldr w3, [x20, #SC_DB_MODE]
    ldr w4, [x20, #SC_DB_GID]
    and w5, w21, #(32 | 64 | 128 | 256)
    bl s_beside_dir
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_canon_jsonl_path(x0 = SETUP *su, x1 = STR *out): canonicalizes parent dir of SU_JSONL + "/" + leaf. 0 ok, -1 err.
s_canon_jsonl_path:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19, #SU_JSONL]
    add x2, sp, #32                 // parent STR
    add x3, sp, #48                 // leaf STR
    bl s_split_parent_file
    cbz x0, 9f
    ldp x0, x1, [sp, #32]
    cbnz x1, 1f
    ADDR x0, str_dot
    mov x1, #1
    b 2f
1:  bl s_dup_z
2:  add x1, sp, #64                 // canon_par STR
    bl SYM(policy_canonical_path)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #48]
    mov x4, x20
    bl s_path_join
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t setup_open(SETUP *out):
// Legacy entry point: runs s_setup_open_impl(out, 1) (emitting exact br errors via fault_keep) and policy_setup_compat.
FN(setup_open)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
    mov x0, x19
    bl SYM(policy_setup_compat)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open)

// int64_t setup_open_base(SETUP *out):
// Discovers tracker (.beads/_beads/--db/BEADS_DIR/BD_DB/redirect/worktree/symlinks),
// parses metadata.json & 4-layer YAML+env config, checks env/files/sidecars,
// and fills SETUP (paths NUL-terminated in arena) and g_setup_cfg.
// Never emits faults via fault_keep (stays quiet for where/info/config/doctor/epic/gate).
// Returns 0 on success, NOT_MINE whenever any error or unported feature applies.
FN(setup_open_base)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #0
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_base)

// int64_t setup_open_fault(SETUP *out):
// Same as setup_open with fault emission, without policy_setup_compat (for route-aware commands).
FN(setup_open_fault)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    mov x2, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_fault)

// int64_t setup_open_dir(SETUP *out, const char *beads_dir_z):
// Opens an explicit routed .beads directory (clears CLI/env db overrides, skips policy_setup_compat).
FN(setup_open_dir)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x2, x1
    mov x1, #0
    bl s_setup_open_impl
    cbnz x0, 9f
    ldp x9, x10, [x19, #SU_DIR]
    ADDR x11, SYM(g_sync)           // commit.S
    stp x9, x10, [x11]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(setup_open_dir)

// int64_t setup_settings(SETUP *out): only the tracker's folder and the settings, for a command that looks at no file by itself (cmd_vcs.S).
// SU_DB and SU_JSONL are the two names as metadata.json has them, the second one 0 if it has none. -> 0; 1 if the folder is there, but the
// settings can't be read, with br's error kept (fault_keep); or NOT_MINE, with br's error kept if it has one
FN(setup_settings)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, #3
    mov x2, #0
    bl s_setup_open_impl
    cbz x0, 9f
    ADDR x9, SYM(g_setup_cfg)
    ldrb w9, [x9, #SC_FOUND]
    cbz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 9f
    mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret
END(setup_settings)

// uint64_t setup_db_setting(STR *out): the database that a setting names (db:, BD_DB), as it is written there. 1, or 0 if none does
FN(setup_db_setting)
    ADDR x9, SYM(g_setup_cfg)
    ldp x10, x11, [x9, #SC_DB_OV_P]
    stp x10, x11, [x0]
    cmp x10, #0
    cset x0, ne
    ret
END(setup_db_setting)

#define SO_FRAME (448 + STAT_STRUCT)
s_setup_open_impl:
    sub sp, sp, #SO_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // Stack locals:
    //   [sp, #96..111]   prev_dev, prev_ino (for upward walk)
    //   [sp, #112..127]  tmp STR 1
    //   [sp, #128..143]  tmp STR 2
    //   [sp, #144..159]  tmp STR 3
    //   [sp, #160..175]  linked_git_file STR (path)
    //   [sp, #176..191]  linked_git_root STR (parent dir of .git)
    //   [sp, #192..207]  cmd_id (x), ctx_flags (x)
    //   [sp, #208..447]  pathbuf (240 bytes)
    //   [sp, #448..]     STAT_STRUCT (144 bytes)

    mov x19, x0                     // x19 = SETUP *out
    mov x26, x1                     // x26 = 1: emit faults, 2: only the settings (setup_settings)
    mov x27, x2                     // x27 = override_dir_z (or 0)
    ADDR x20, SYM(g_setup_cfg)      // x20 = g_setup_cfg *

    // 0. Zero SETUP (128 bytes) and g_setup_cfg (512 bytes)
    mov x1, #0
01: add x2, x19, x1
    stp xzr, xzr, [x2]
    add x1, x1, #16
    cmp x1, #SU_SIZE
    b.lo 01b
    mov x1, #0
02: add x2, x20, x1
    stp xzr, xzr, [x2]
    add x1, x1, #16
    cmp x1, #SC_SIZE
    b.lo 02b
    str x27, [x20, #SC_OVERRIDE_DIR]
    // Defaults
    and w9, w26, #1
    strb w9, [x20, #SC_EMIT_FAULT]
    lsr w9, w26, #1
    strb w9, [x20, #SC_ONLY_PATHS]
    mov w1, #1
    strb w1, [x20, #SC_HISTORY_ENABLED]
    mov w1, #-1
    strb w1, [x20, #SC_DISPLAY_COLOR]

    // Record cmd_id and ctx_flags
    bl SYM(line_cmd_id)
    ADDR x1, SYM(g_ctx)
    ldr x2, [x1, #CTX_FLAGS]
    stp x0, x2, [sp, #192]

    // Refuse internal --jsonl override
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .su_fail

    // Check --db PATH
    mov w0, #OPT_DB
    bl SYM(line_global)
    str x0, [x20, #SC_CLI_DB]
    cbz x0, .su_scan_env
    mov w1, #1
    strb w1, [x20, #SC_HAS_CLI_DB]

    // 1. Scan envp: UTF-8 check on EVERY entry, reject FSQLITE_*, capture key env vars
.su_scan_env:
    ADDR x1, SYM(g_ctx)
    ldr x21, [x1, #CTX_ENVP]
    cbz x21, .su_after_env
.su_env_loop:
    ldr x22, [x21], #8
    cbz x22, .su_after_env
    mov x0, x22
    bl s_utf8_len
    tbnz x0, #63, .su_fail          // non-UTF-8 env var -> NOT_MINE (br exits 7)
    mov x23, x0                     // entry_len

    // Check FSQLITE_* (capture FSQLITE_TRUSTED_UNIX_DATABASE / _GID for file_setup_fault; reject any other)
    mov x0, x22
    ADDR x1, env_fsqlite
    bl s_starts
    cbz x0, 100f
    mov x0, x22
    ADDR x1, env_fsqlite_db
    bl s_starts
    cbnz x0, 99f
    mov x0, x22
    ADDR x1, env_fsqlite_gid
    bl s_starts
    cbz x0, .su_fail
99: mov w1, #1
    strb w1, [x20, #SC_FSQLITE_SHARED]
    b .su_env_loop
100:

    // HOME=
    mov x0, x22
    ADDR x1, env_home
    bl s_starts
    cbz x0, 101f
    ldr x1, [x20, #SC_ENV_HOME_P]
    cbnz x1, .su_env_loop
    add x1, x22, #5
    sub x2, x23, #5
    stp x1, x2, [x20, #SC_ENV_HOME_P]
    b .su_env_loop

101: // BEADS_DIR=
    mov x0, x22
    ADDR x1, env_beads_dir
    bl s_starts
    cbz x0, 102f
    add x1, x22, #10
    str x1, [x20, #SC_ENV_BEADS_DIR]
    b .su_env_loop

102: // BD_DB=
    mov x0, x22
    ADDR x1, env_bd_db
    bl s_starts
    cbz x0, 103f
    add x1, x22, #6
    str x1, [x20, #SC_ENV_BD_DB]
    b .su_env_loop

103: // BD_DATABASE=
    mov x0, x22
    ADDR x1, env_bd_database
    bl s_starts
    cbz x0, 104f
    add x1, x22, #12
    str x1, [x20, #SC_ENV_BD_DATABASE]
    b .su_env_loop

104: // BEADS_DB=
    mov x0, x22
    ADDR x1, env_beads_db
    bl s_starts
    cbz x0, 105f
    add x1, x22, #9
    str x1, [x20, #SC_ENV_BEADS_DB]
    b .su_env_loop

105: // BEADS_JSONL=
    mov x0, x22
    ADDR x1, env_beads_jsonl
    bl s_starts
    cbz x0, 106f
    add x1, x22, #12
    str x1, [x20, #SC_ENV_BEADS_JSONL]
    b .su_env_loop

106: // BEADS_CACHE_DIR=
    mov x0, x22
    ADDR x1, env_beads_cache
    bl s_starts
    cbz x0, 107f
    add x1, x22, #16
    str x1, [x20, #SC_ENV_BEADS_CACHE]
    b .su_env_loop

107: // BR_OUTPUT_FORMAT=
    mov x0, x22
    ADDR x1, env_br_fmt
    bl s_starts
    cbz x0, 108f
    add x1, x22, #17
    str x1, [x20, #SC_ENV_BR_FMT]
    b .su_env_loop

108: // TOON_DEFAULT_FORMAT=
    mov x0, x22
    ADDR x1, env_toon_fmt
    bl s_starts
    cbz x0, 109f
    add x1, x22, #20
    str x1, [x20, #SC_ENV_TOON_FMT]
    b .su_env_loop

109: // BR_INHERITED_CONTEXT=
    mov x0, x22
    ADDR x1, env_br_inh
    bl s_starts
    cbz x0, 110f
    mov w1, #1
    strb w1, [x20, #SC_HAS_BR_INH]
    add x0, x22, #21
    sub x1, x23, #21
    bl s_is_inherited_env_enabled
    strb w0, [x20, #SC_BR_INH_VAL]
    b .su_env_loop

110: // BR_DISABLE_READ_ONLY_FAST_OPEN=
    mov x0, x22
    ADDR x1, env_br_fastopen
    bl s_starts
    cbz x0, 111f
    add x0, x22, #31
    sub x1, x23, #31
    bl s_is_fast_open_disabled
    strb w0, [x20, #SC_FAST_OPEN_DISABLED]
    b .su_env_loop

111: // BR_STARTUP_CACHE=
    mov x0, x22
    ADDR x1, env_br_scache
    bl s_starts
    cbz x0, 112f
    add x0, x22, #17
    sub x1, x23, #17
    bl s_parse_bool_str
    cmp x0, #1
    cset w0, eq
    strb w0, [x20, #SC_STARTUP_CACHE]
    b .su_env_loop

112: // NO_COLOR=
    mov x0, x22
    ADDR x1, env_no_color
    bl s_starts
    cbz x0, 113f
    add x1, x22, #9
    str x1, [x20, #SC_ENV_NO_COLOR]
    b .su_env_loop

113: // TERM=
    mov x0, x22
    ADDR x1, env_term
    bl s_starts
    cbz x0, .su_env_loop
    add x1, x22, #5
    str x1, [x20, #SC_ENV_TERM]
    b .su_env_loop

.su_after_env:
    // BR_OUTPUT_FORMAT, TOON_DEFAULT_FORMAT, TOON_STATS are handled by toon.S; pass through here.

    // 2. Discover workspace beads_dir (Case A: CLI --db vs Case B: default)
.su_discover:
    ldr x21, [x20, #SC_OVERRIDE_DIR]
    cbz x21, 0f
    // External routed workspace (cli_for_routed_workspace clears db override)
    str xzr, [x20, #SC_CLI_DB]
    strb wzr, [x20, #SC_HAS_CLI_DB]
    str xzr, [x20, #SC_ENV_BD_DB]
    str xzr, [x20, #SC_ENV_BD_DATABASE]
    str xzr, [x20, #SC_ENV_BEADS_DB]
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #112]
    b .su_w_follow
0:
    ldr x21, [x20, #SC_CLI_DB]
    cbz x21, .su_disc_no_cli

    // ---- Case A: Explicit CLI --db PATH (dbpath.rt::resolve_explicit) ----
    mov x0, x21
    bl s_c_len
    mov x22, x0                     // raw_db_n
    cbz x22, .su_fail
    // Try beads_dir_of(raw_cli_db)
    mov x0, x21
    mov x1, x22
    add x2, sp, #112                // derived STR
    bl s_beads_dir_of
    cbz x0, .su_cli_find_ws
    mov w9, #1
    strb w9, [x20, #SC_SOURCE_NAMED]
    mov x0, x20
    mov x1, x21
    bl s_say_who
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fault_not_there
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fault_not_there
    // Derived from CLI --db: follow redirects & validate final .beads/_beads dir (resolve_explicit_beads_dir)
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_SOURCE_P]
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    bl s_follow_redirects
    cmp x0, #1
    b.eq .su_cli_classify
    b .su_redir_dispatch

.su_cli_find_ws:
    // No .beads/_beads in --db: try BD_DB/BD_DATABASE/BEADS_DB, then BEADS_DIR, then walk_beads_dir
    mov x0, x20
    add x1, x19, #SU_DIR
    bl s_discover_env_beads_for_cli_db
    tbnz x0, #63, .su_fail
    cbnz x0, .su_cli_classify
    // Walk upwards from "." for .beads (refusing symlink, redirect, or _beads per dbpath.rt::walk_beads_dir)
    ADDR x0, str_dot
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    stp x0, x1, [sp, #96]           // prev_dev, prev_ino
    mov x23, #0                     // depth
    add x24, sp, #208               // pathbuf
.su_cli_walk:
    mov x25, #0
    mov x3, #0
1:  cmp x3, x23
    b.hs 2f
    add x5, x24, x25
    mov w4, #'.'
    strb w4, [x5, #0]
    strb w4, [x5, #1]
    mov w4, #'/'
    strb w4, [x5, #2]
    add x25, x25, #3
    add x3, x3, #1
    b 1b
2:  // Probe <prefix>.beads
    add x0, x24, x25
    ADDR x1, str_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 3f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne 3f
    // Found .beads dir: must NOT be symlink, must NOT have redirect
    mov x0, #AT_FDCWD
    mov x1, x24
    add x2, sp, #448
    bl SYM(sys_statat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fail
    add x26, x25, #6
    mov x0, x24
    mov x1, x26
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #128
    bl s_path_join
    mov x0, #AT_FDCWD
    ldr x1, [sp, #128]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.ne .su_fail
    mov x0, x24
    mov x1, x26
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    mov w6, #0
    bl s_check_beads_dir_valid
    cbz x0, .su_fail
    b .su_cli_classify
3:  // Reject if <prefix>_beads is a dir
    add x0, x24, x25
    ADDR x1, str_under_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 4f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fail
4:  cmp x23, #MAX_DEPTH
    b.hs .su_fail
    add x0, x24, x25
    ADDR x1, str_dotdot
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    ldp x2, x3, [sp, #96]
    cmp x0, x2
    b.ne 41f
    cmp x1, x3
    b.eq .su_fault_ext_no_ws        // reached root without finding .beads -> NOT_INITIALIZED with wrapper_context
41: stp x0, x1, [sp, #96]
    add x23, x23, #1
    b .su_cli_walk

.su_cli_classify:
    ldr x9, [x20, #SC_SOURCE_P]
    cbnz x9, 1f
    ldp x9, x10, [x19, #SU_DIR]     // found on the way up, where links and redirects are refused
    stp x9, x10, [x20, #SC_SOURCE_P]
1:  ldrb w9, [x20, #SC_ONLY_PATHS]
    cbnz w9, .su_have_dir
    // Normalize & classify raw_cli_db (x21, len x22) against SU_DIR
    // Reject if raw_cli_db itself is an existing directory
    mov x0, x21
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fault_cli_db_dir
1:  mov x0, x21
    mov x1, x22
    bl s_trim_slashes
    bl s_dup_z
    stp x0, x1, [sp, #112]          // trimmed_db STR
    // Also reject if trimmed_db is an existing directory
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 2f
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.eq .su_fault_cli_db_dir
2:  ldp x0, x1, [sp, #112]
    add x2, sp, #128                // db_parent STR
    add x3, sp, #144                // db_file STR
    bl s_split_parent_file
    cbz x0, .su_fail                // empty / "." / ".." -> DirDb -> fail
    // Probe db_parent (or "." if empty)
    ldp x0, x1, [sp, #128]
    cbnz x1, 21f
    ADDR x0, str_dot
    mov x1, #1
    b 22f
21: bl s_dup_z
22: stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq .su_cli_par_missing
    tbnz x0, #63, .su_fail          // parent dir error!
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    // Save db_file (NUL-terminated)
    ldp x0, x1, [sp, #144]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]

    // Compare (db_par_dev, db_par_ino) with (SC_DIR_DEV, SC_DIR_INO)
    ldp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x6, x7, [x20, #SC_DIR_DEV]
    cmp x4, x6
    b.ne .su_cli_external
    cmp x5, x7
    b.ne .su_cli_external
    // Inside beads_dir: StandardDb ("beads.db") or NamedDb!
    ldp x0, x1, [x20, #SC_DB_FILE_P]
    ADDR x2, mval_beads_db
    bl s_memeq_c
    mov w1, #DB_PLACE_NAMED
    cbz x0, 23f
    mov w1, #DB_PLACE_STANDARD
23: strb w1, [x20, #SC_DB_PLACE]
    // SU_DB = SU_DIR + "/" + db_file, SU_JSONL = SU_DIR + "/issues.jsonl"
    ldp x0, x1, [x19, #SU_DIR]
    ldp x2, x3, [x20, #SC_DB_FILE_P]
    add x4, x19, #SU_DB
    bl s_path_join
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

.su_cli_par_missing:
    mov w1, #1
    strb w1, [x20, #SC_DB_PAR_MISSING]
    mov w1, #DB_PLACE_EXTERNAL
    strb w1, [x20, #SC_DB_PLACE]
    ldp x0, x1, [sp, #144]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    mov x0, x21
    mov x1, x22
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_RAW_P]
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [sp, #128]          // raw db_parent (empty if cwd)
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

.su_cli_external:
    mov w1, #DB_PLACE_EXTERNAL
    strb w1, [x20, #SC_DB_PLACE]
    // SU_DB = trimmed_db, SU_JSONL = sibling issues.jsonl in db_parent
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [sp, #128]          // raw db_parent (empty if cwd)
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_have_dir

    // ---- Case B: No CLI --db (setup.rt::go_to_tracker) ----
.su_disc_no_cli:
    // 2a. BD_DB, BD_DATABASE, BEADS_DB: a path with a tracker's folder in it. `br` asks these before BEADS_DIR
    mov x0, x20
    bl s_env_db
    cbz x0, .su_disc_env_dir
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, sp, #112                // derived STR
    bl s_beads_dir_of
    cbz x0, .su_disc_env_dir
    mov x0, x20
    mov x1, x21
    bl s_say_who
    b .su_disc_named

.su_disc_env_dir:
    // 2b. BEADS_DIR, if there is more in it than blanks. They belong to the path
    ldr x21, [x20, #SC_ENV_BEADS_DIR]
    cbz x21, .su_disc_walk
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, .su_disc_walk
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl SYM(k_utf8)                  // `br` doesn't see a variable that isn't text
    cbz x0, .su_fail
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_dup_z
    stp x0, x1, [sp, #112]
    ADDR x9, su_who_dir
    mov x10, #su_who_dir_len
    stp x9, x10, [x20, #SC_WHO]

.su_disc_named:                     // [sp, #112] = the folder that a variable names: it has to be there
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fault_not_there
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_fault_not_there
    mov w9, #1
    strb w9, [x20, #SC_SOURCE_NAMED]
    b .su_w_follow

.su_disc_walk:
    // 2c. Walk upwards from "." for .beads / _beads / linked git worktree .git
    stp xzr, xzr, [sp, #160]        // linked_git_file = none
    stp xzr, xzr, [sp, #176]        // linked_git_root = none
    ADDR x0, str_dot
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    stp x0, x1, [sp, #96]           // prev_dev, prev_ino
    mov x21, #0                     // depth
    add x24, sp, #208               // pathbuf

.su_wloop:
    mov x25, #0
    mov x3, #0
1:  cmp x3, x21
    b.hs 2f
    add x5, x24, x25
    mov w4, #'.'
    strb w4, [x5, #0]
    strb w4, [x5, #1]
    mov w4, #'/'
    strb w4, [x5, #2]
    add x25, x25, #3
    add x3, x3, #1
    b 1b
2:  // Probe <prefix>.beads (follows symlinks via sys_stat -> skips dead symlinks & files!)
    add x0, x24, x25
    ADDR x1, str_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_under
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_w_under

    // Found <prefix>.beads dir! Save candidate in [sp, #112]
    add x1, x25, #6
    mov x0, x24
    bl s_dup_z
    stp x0, x1, [sp, #112]
    // Check linked_worktree_primary_beads_dir(<prefix>, cand)
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    mov x0, x24
    bl s_stat_is_reg_follow
    cbz x0, .su_w_follow            // no .git regular file -> use cand
    // Check cand/redirect (if regular file -> skip worktree override)
    ldp x0, x1, [sp, #112]
    ADDR x2, str_redirect
    mov x3, #8
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbnz x0, .su_w_follow
    // Check cand/<db_name_in_dir> (if regular file -> local DB exists, skip worktree override)
    ldp x0, x1, [sp, #112]
    add x2, sp, #144                // db_name STR
    bl s_db_name_in_dir
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbnz x0, .su_w_follow
    // Try primary_beads_dir_from_git_file(<prefix>.git, <prefix>)
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    add x1, x25, #4
    mov x0, x24
    mov x2, x24
    mov x3, x25
    add x4, sp, #128                // primary STR
    bl s_primary_beads_from_git
    cbz x0, .su_w_follow
    ldp x0, x1, [sp, #128]
    stp x0, x1, [sp, #112]          // override candidate with worktree primary!
    b .su_w_follow

.su_w_under:
    // Probe <prefix>_beads (follows symlinks)
    add x0, x24, x25
    ADDR x1, str_under_beads
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_git
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w3, w3, #S_IFMT
    cmp w3, #S_IFDIR
    b.ne .su_w_git
    add x1, x25, #6
    mov x0, x24
    bl s_dup_z
    stp x0, x1, [sp, #112]
    b .su_w_follow

.su_w_git:
    // Record first linked .git regular file encountered while walking up
    ldr x0, [sp, #160]
    cbnz x0, .su_w_step
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    mov x0, x24
    bl s_stat_is_reg_follow
    cbz x0, .su_w_step
    mov x0, x24
    add x1, x25, #4
    bl s_dup_z
    stp x0, x1, [sp, #160]          // linked_git_file
    mov x0, x24
    mov x1, x25
    bl s_dup_z
    stp x0, x1, [sp, #176]          // linked_git_root

.su_w_step:
    cmp x21, #MAX_DEPTH
    b.hs .su_w_fallback_git
    add x0, x24, x25
    ADDR x1, str_dotdot
    bl s_copy_c
    mov x0, x24
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_w_fallback_git
    add x9, sp, #448
    LOAD_DEV_INO x0, x1, x9
    ldp x2, x3, [sp, #96]
    cmp x0, x2
    b.ne 3f
    cmp x1, x3
    b.eq .su_w_fallback_git         // reached root
3:  stp x0, x1, [sp, #96]
    add x21, x21, #1
    b .su_wloop

.su_w_fallback_git:
    ldp x0, x1, [sp, #160]
    cbz x0, .su_w_no_tracker
    ldp x2, x3, [sp, #176]
    add x4, sp, #112
    bl s_primary_beads_from_git
    cbnz x0, .su_w_follow
.su_w_no_tracker:
    cmp x21, #MAX_DEPTH
    b.hs .su_fail
    ldrb w9, [x20, #SC_HAS_CLI_DB]
    cbnz w9, .su_fail
    ldr x9, [x20, #SC_ENV_BEADS_DIR]
    cbnz x9, .su_fail
    ldr x9, [x20, #SC_ENV_BD_DB]
    cbnz x9, .su_fail
    ldr x9, [x20, #SC_ENV_BD_DATABASE]
    cbnz x9, .su_fail
    ldr x9, [x20, #SC_ENV_BEADS_DB]
    cbnz x9, .su_fail
    b .su_fault_not_init

.su_w_follow:
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_SOURCE_P]
    add x2, x19, #SU_DIR
    add x3, x20, #SC_DIR_DEV
    add x4, x20, #SC_DIR_INO
    add x5, x20, #SC_DIR_MODE
    bl s_follow_redirects
    cmp x0, #1
    b.eq .su_have_dir
.su_redir_dispatch:
    cmp x0, #2
    b.eq .su_fault_redir_name
    cmp x0, #3
    b.eq .su_fault_redir_gone
    cmp x0, #4
    b.eq .su_fault_redir_long
    cmp x0, #5
    b.eq .su_fault_redir_loop
    b .su_fail

    // 3. We have resolved SU_DIR! Policy & routes are validated by policy.S (or policy_setup_compat).
.su_have_dir:
    mov w9, #1
    strb w9, [x20, #SC_FOUND]
    b .su_load_meta

    // 4. Parse <SU_DIR>/metadata.json
.su_load_meta:
    ADDR x0, mval_beads_db
    mov x1, #8
    stp x0, x1, [x20, #SC_META_DB_P]
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, str_metadata_json
    mov x3, #13
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #128
    bl s_map_reg
    tbnz x0, #63, .su_maybe_io_fault
    cbnz x0, .su_load_cfg           // ENOENT -> defaults
    ldp x0, x1, [sp, #128]
    bl s_parse_metadata
    cbz x0, .su_load_cfg
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_metadata_json)
    cmp x0, #0
    b.le 8151f
    mov x1, x21
    bl SYM(fault_keep)
    b .su_fail
8151:
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    b .su_fail

    // 5. Load 4-layer config: ~/.beads/config.yaml < ~/.config/(beads|bd)/config.yaml < <SU_DIR>/config.yaml < env
.su_load_cfg:
    ldp x21, x22, [x20, #SC_ENV_HOME_P]
    cbz x21, .su_cfg_proj
    cbz x22, .su_cfg_proj
    cmp x22, #3900
    b.hi .su_fail
    // 5a. $HOME/.beads/config.yaml
    mov x0, x21
    mov x1, x22
    ADDR x2, str_home_legacy
    mov x3, #18
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault
    // 5b. $HOME/.config/beads/config.yaml (if exists, shadows $HOME/.config/bd/config.yaml!)
    mov x0, x21
    mov x1, x22
    ADDR x2, str_home_beads
    mov x3, #25
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, 1f
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault
    b .su_cfg_proj
1:  mov x0, x21
    mov x1, x22
    ADDR x2, str_home_bd
    mov x3, #22
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #0
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault

.su_cfg_proj:
    // 5c. <SU_DIR>/config.yaml
    ldp x0, x1, [x19, #SU_DIR]
    ADDR x2, str_config_yaml
    mov x3, #11
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    mov w1, #1                      // record SC_PROJ_INHERITED
    bl s_load_yaml_layer
    tbnz x0, #63, .su_maybe_io_fault

    // 5d. Env layer (BD_* + 4 BEADS_* aliases)
    bl s_load_env_layer

    // 5e. Resolve typed settings from g_setup_cfg
    // no_db
    mov x0, x20
    ADDR x1, ck_no_db
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 201f
    mov x0, x20
    ADDR x1, ck_no_dot_db
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 202f
201: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 202f
    mov w0, #1
    strb w0, [x20, #SC_NO_DB]
202: ldr x2, [sp, #200]             // ctx_flags
    tbz x2, #1, 203f                // F_NO_DB
    mov w0, #1
    strb w0, [x20, #SC_NO_DB]

203: // no_auto_import: sync.auto_import / sync.auto.import (inverted) else no_auto_import / no.auto.import
    mov x0, x20
    ADDR x1, ck_sync_ai
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 204f
    mov x0, x20
    ADDR x1, ck_sync_a_dot_i
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 205f
204: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 205f
    eor w0, w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]
    b 207f
205: mov x0, x20
    ADDR x1, ck_no_ai
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 206f
    mov x0, x20
    ADDR x1, ck_no_a_dot_i
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 207f
206: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 207f
    mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]
207: mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbnz x0, 2071f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 208f
2071: mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_IMPORT]

208: // no_auto_flush: sync.auto_flush / sync.auto.flush (inverted) else no_auto_flush / no.auto.flush
    mov x0, x20
    ADDR x1, ck_sync_af
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 209f
    mov x0, x20
    ADDR x1, ck_sync_a_dot_f
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 210f
209: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 210f
    eor w0, w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]
    b 212f
210: mov x0, x20
    ADDR x1, ck_no_af
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 211f
    mov x0, x20
    ADDR x1, ck_no_a_dot_f
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 212f
211: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    cmp x0, #1
    b.ne 212f
    mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]
212: mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 213f
    mov w0, #1
    strb w0, [x20, #SC_NO_AUTO_FLUSH]

213: // history_enabled (default 1): sync.history_enabled / sync.history.enabled else !no_history / !no.history
    mov x0, x20
    ADDR x1, ck_sync_he
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 214f
    mov x0, x20
    ADDR x1, ck_sync_h_dot_e
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 215f
214: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 215f
    strb w0, [x20, #SC_HISTORY_ENABLED]
    b 217f
215: mov x0, x20
    ADDR x1, ck_no_hist
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 216f
    mov x0, x20
    ADDR x1, ck_no_dot_hist
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 217f
216: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 217f
    eor w0, w0, #1
    strb w0, [x20, #SC_HISTORY_ENABLED]

217: // lock_timeout (CLI --lock-timeout wins over config lock_timeout)
    mov w0, #OPT_LOCK_TIMEOUT
    bl SYM(line_global)
    cbz x0, 218f
    mov x21, x0
    bl s_c_len
    mov x1, x0
    mov x0, x21
    add x2, x20, #SC_LOCK_TIMEOUT
    bl s_parse_u64_trimmed
    strb w0, [x20, #SC_HAS_LOCK_TIMEOUT]
    b 219f
218: mov x0, x20
    ADDR x1, ck_lock_timeout
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 219f
    ldp x0, x1, [sp, #112]
    add x2, x20, #SC_LOCK_TIMEOUT
    bl s_parse_u64_trimmed
    strb w0, [x20, #SC_HAS_LOCK_TIMEOUT]

219: // actor (trimmed non-empty)
    mov x0, x20
    ADDR x1, ck_actor
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 220f
    ldp x0, x1, [sp, #112]
    bl s_trim_uni_impl
    cbz x1, 220f
    bl s_dup_z
    stp x0, x1, [x20, #SC_ACTOR_P]

220: // db override: s_cfg_insert has kept it
    // display.color / display_color (startup then runtime)
    mov x0, x20
    ADDR x1, ck_disp_dot_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    mov x0, x20
    ADDR x1, ck_disp_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    add x0, x20, #SC_RUN_P
    ADDR x1, ck_disp_dot_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbnz x0, 222f
    add x0, x20, #SC_RUN_P
    ADDR x1, ck_disp_col
    add x2, sp, #112
    bl s_cfg_find_vec
    cbz x0, 223f
222: ldp x0, x1, [sp, #112]
    bl s_parse_bool_str
    tbnz x0, #63, 223f
    strb w0, [x20, #SC_DISPLAY_COLOR]

223: // inherited_context enabled (BR_INHERITED_CONTEXT overrides config.yaml)
    ldrb w0, [x20, #SC_HAS_BR_INH]
    cbz w0, 2231f
    ldrb w0, [x20, #SC_BR_INH_VAL]
    b 2232f
2231: ldrb w0, [x20, #SC_PROJ_INHERITED]
2232: strb w0, [x20, #SC_INHERITED_ENABLED]

    // issue_prefix / prefix (runtime layer)
    add x0, x20, #SC_RUN_P
    ADDR x1, ckey_issue_prefix
    add x2, sp, #112                // ip STR
    bl s_cfg_find_vec
    mov x21, x0                     // has_ip
    add x0, x20, #SC_RUN_P
    ADDR x1, ckey_prefix
    add x2, sp, #128                // sp STR
    bl s_cfg_find_vec
    mov x22, x0                     // has_sp
    orr x0, x21, x22
    cbz x0, .su_resolve_paths
    mov w0, #1
    strb w0, [x20, #SC_HAS_CONFIGURED_PFX]
    // Winning prefix: ip if present else sp; record SC_PREFIX_UNUSABLE = 1 if winning is unusable,
    // or 2 if winning is usable while secondary sp is unusable (conservative NOT_MINE).
    cbz x21, 224f
    ldp x0, x1, [sp, #112]
    stp x0, x1, [x20, #SC_ISSUE_PFX_P]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 2241f
    mov w0, #1
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
2241: cbz x22, 225f
    ldp x0, x1, [sp, #128]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 225f
    mov w0, #2
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
224: ldp x0, x1, [sp, #128]
    stp x0, x1, [x20, #SC_ISSUE_PFX_P]
    bl SYM(yaml_is_usable_prefix)
    cbnz x0, 225f
    mov w0, #1
    strb w0, [x20, #SC_PREFIX_UNUSABLE]
    b .su_resolve_paths
225: ldp x0, x1, [x20, #SC_ISSUE_PFX_P]
    add x2, x19, #SU_PREFIX
    bl s_normalize_prefix

    // 6. Resolve final SU_DB (with --db it is known) and SU_JSONL
.su_resolve_paths:
    ldrb w9, [x20, #SC_ONLY_PATHS]
    cbz w9, 1f
    ldp x0, x1, [x20, #SC_META_DB_P]
    stp x0, x1, [x19, #SU_DB]
    ldp x0, x1, [x20, #SC_META_JSONL_P]
    stp x0, x1, [x19, #SU_JSONL]
    mov x0, #0
    b .su_ret
1:  ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbnz w0, .su_jsonl_resolve

    // 6a. SU_DB
    ldp x21, x22, [x20, #SC_DB_OV_P]
    cbz x21, .su_db_from_meta
    // Relative config db: / BD_DB override (absolute rejected per setup.rt::database_name)
    ldrb w3, [x21]
    cmp w3, #'/'
    b.eq .su_fail
    // Join onto canonical SU_DIR (matching br's canonical beads_dir.join(db_val))
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #144
    bl SYM(policy_canonical_path)
    cbz x0, 11f
    ldp x0, x1, [x19, #SU_DIR]
    b 12f
11: ldp x0, x1, [sp, #144]
12: mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    // Split parent/file and verify parent dir exists
    ldp x0, x1, [x19, #SU_DB]
    add x2, sp, #112                // parent STR
    add x3, sp, #128                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 15f                        // missing db: parent dir -> defer to .su_guards
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
15: mov w9, #1
    strb w9, [x20, #SC_DB_PAR_MISSING]
    ldp x0, x1, [x19, #SU_DB]
    stp x0, x1, [x20, #SC_DB_RAW_P]
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve

.su_db_from_meta:
    // Reject metadata database containing '/'
    ldp x21, x22, [x20, #SC_META_DB_P]
    mov x3, #0
2:  cmp x3, x22
    b.hs 25f
    ldrb w4, [x21, x3]
    cmp w4, #'/'
    b.eq .su_fail
    add x3, x3, #1
    b 2b
25: // Check non-empty BEADS_CACHE_DIR (util::resolve_cache_dir: non-empty raw env path)
    ldr x0, [x20, #SC_ENV_BEADS_CACHE]
    cbz x0, 3f
    ldrb w1, [x0]
    cbz w1, 3f
    bl s_c_len
    mov x1, x0
    ldr x0, [x20, #SC_ENV_BEADS_CACHE]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    mov w9, #1
    strb w9, [x20, #SC_DB_FROM_CACHE]
    ldp x0, x1, [x19, #SU_DB]
    stp x0, x1, [x20, #SC_DB_RAW_P]
    add x2, sp, #112                // parent STR
    add x3, sp, #128                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl s_dup_z
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 27f
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w3, x9
    and w4, w3, #S_IFMT
    cmp w4, #S_IFDIR
    b.ne .su_fail
    str w3, [x20, #SC_DB_PAR_MODE]
    LOAD_DEV_INO x4, x5, x9
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    ldp x6, x7, [x20, #SC_DIR_DEV]
    cmp x4, x6
    b.ne 26f
    cmp x5, x7
    b.eq 265f
26: mov w9, #DB_PLACE_EXTERNAL
    strb w9, [x20, #SC_DB_PLACE]
265: stp x21, x22, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
27: mov w9, #1
    strb w9, [x20, #SC_DB_PAR_MISSING]
    mov w9, #DB_PLACE_EXTERNAL
    strb w9, [x20, #SC_DB_PLACE]
    stp x21, x22, [x20, #SC_DB_FILE_P]
    b .su_jsonl_resolve
3:  ldp x0, x1, [x19, #SU_DIR]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_DB
    bl s_path_join
    ldp x0, x1, [x19, #SU_DIR]
    stp x0, x1, [x20, #SC_DB_PARENT_P]
    ldr w3, [x20, #SC_DIR_MODE]
    str w3, [x20, #SC_DB_PAR_MODE]
    ldp x4, x5, [x20, #SC_DIR_DEV]
    stp x4, x5, [x20, #SC_DB_PAR_DEV]
    stp x21, x22, [x20, #SC_DB_FILE_P]

.su_jsonl_resolve:
    // 6b. SU_JSONL: BEADS_JSONL > metadata.jsonl_export > db: sibling > <SU_DIR>/(issues|beads).jsonl
    ldr x21, [x20, #SC_ENV_BEADS_JSONL]
    cbz x21, .su_jsonl_meta
    mov x0, x21
    bl s_c_len
    mov x1, x0
    mov x0, x21
    bl s_trim_uni_impl
    cbz x1, .su_jsonl_meta
    cmp x0, x21                     // `br` takes blanks around it as a part of the path
    b.ne .su_fail
    ldrb w2, [x0, x1]
    cbnz w2, .su_fail
    bl s_dup_z
    stp x0, x1, [sp, #112]          // full BEADS_JSONL path
    // Validate boundary: parent dir must be inside SU_DIR (by walking up to SC_DIR_DEV/INO)
    add x2, sp, #128                // parent
    add x3, sp, #144                // file
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, 1f
    // BEADS_JSONL outside SU_DIR: handle non-sync storage-opening commands unless path targets .git
    ldr x0, [sp, #192]              // cmd_id
    cmp x0, #CMD_SYNC
    b.eq .su_fail
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl s_has_git_comp
    cbnz x0, .su_fail
    mov w9, #1
    strb w9, [x20, #SC_JSONL_OUTSIDE]
1:  ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_JSONL]
    b .su_guards

.su_jsonl_meta:
    ldp x21, x22, [x20, #SC_META_JSONL_P]
    cbz x21, .su_jsonl_db_or_def
    mov x0, x21
    mov x1, x22
    ADDR x2, mval_issues_jsonl
    bl s_memeq_c
    cbnz x0, .su_jsonl_db_or_def
    mov x0, x21
    mov x1, x22
    bl s_is_excluded_jsonl
    cbnz x0, .su_jsonl_db_or_def
    ldp x0, x1, [x19, #SU_DIR]
    mov x2, x21
    mov x3, x22
    add x4, x19, #SU_JSONL
    bl s_path_join
    b .su_guards

.su_jsonl_db_or_def:
    // Base dir is SU_DIR when BEADS_CACHE_DIR was used (no --db/db: override), else SC_DB_PARENT
    ldrb w0, [x20, #SC_DB_FROM_CACHE]
    cbnz w0, 31f
    ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbz w0, 3f
    ldrb w0, [x20, #SC_DB_PLACE]
    cmp w0, #DB_PLACE_EXTERNAL
    b.eq 3f
    ldp x0, x1, [x19, #SU_DIR]
    stp x0, x1, [x20, #SC_DB_PARENT_P]
3:  ldp x23, x24, [x20, #SC_DB_PARENT_P]
    b 32f
31: ldp x23, x24, [x19, #SU_DIR]
32: mov x0, x23
    mov x1, x24
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, sp, #112                // primary STR
    bl s_path_join
    ldr x0, [sp, #112]
    bl s_stat_is_reg_follow
    cbnz x0, 1f
    mov x0, x23
    mov x1, x24
    ADDR x2, mval_beads_jsonl
    mov x3, #11
    add x4, sp, #128                // fallback STR
    bl s_path_join
    ldr x0, [sp, #128]
    bl s_stat_is_reg_follow
    cbz x0, 1f
    ldp x0, x1, [sp, #128]
    stp x0, x1, [x19, #SU_JSONL]
    b .su_guards
1:  ldp x0, x1, [sp, #112]
    stp x0, x1, [x19, #SU_JSONL]

    // 7. Apply config flags & safety guards for existing handlers
.su_guards:
    ldp x21, x22, [sp, #192]        // x21 = cmd_id, x22 = ctx_flags

    // 7a. If config/env sets no_db: set F_NO_DB in g_ctx (cmd_show.S now checks F_NO_DB after setup_open!)
    ldrb w0, [x20, #SC_NO_DB]
    cbz w0, .su_g_db_par
    orr x22, x22, #F_NO_DB
    str x22, [sp, #200]
    ADDR x1, SYM(g_ctx)
    str x22, [x1, #CTX_FLAGS]

.su_g_db_par:
    // 7b. Missing DB parent dir (BEADS_CACHE_DIR, --db, config db: / BD_DB) & existing BEADS_CACHE_DIR write guard
    ldrb w0, [x20, #SC_DB_PAR_MISSING]
    cbz w0, 1f
    tbz x22, #1, .su_fault_db_par_missing
    cmp x21, #CMD_WHERE
    b.eq .su_g_color                // where --no-db succeeds even when DB parent is absent!
    ldrb w0, [x20, #SC_HAS_CLI_DB]
    cbz w0, .su_fail
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbnz x0, .su_fault_db_par_missing       // a write takes its locks first, and that needs the folder
    cmp x21, #CMD_SHOW
    b.eq .su_fault_show_no_file
    b .su_fault_jsonl_traverse
1:  ldrb w0, [x20, #SC_DB_FROM_CACHE]
    cbz w0, .su_g_color
    cmp x21, #CMD_WHERE
    b.eq .su_g_color
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbnz x0, .su_fail               // defer existing-cache writes until last_touched supports BEADS_CACHE_DIR

.su_g_color:
    // 7c. display.color: true / BD_DISPLAY_COLOR=true on non-JSON/non-quiet/non-no-color text output:
    // br forces ANSI color even on pipes unless NO_COLOR is non-empty or TERM=="dumb" (exact lowercase!).
    ldrsb w0, [x20, #SC_DISPLAY_COLOR]
    cmp w0, #1
    b.ne .su_probe_db
    cmp x21, #CMD_EPIC_STATUS       // list, search, ready, blocked, show, dep and stats print colors themselves. All others don't ask for it
    b.eq 1f
    cmp x21, #CMD_EPIC_CLOSE_ELIGIBLE
    b.ne .su_probe_db
1:
    mov w0, #(F_JSON | F_QUIET | F_NO_COLOR)
    tst x22, x0
    b.ne .su_probe_db
    ldr x0, [x20, #SC_ENV_NO_COLOR]
    cbz x0, 1f
    ldrb w1, [x0]
    cbnz w1, .su_probe_db           // NO_COLOR non-empty disables color
1:  ldr x0, [x20, #SC_ENV_TERM]
    cbz x0, .su_fail
    ADDR x1, str_term_dumb
    bl SYM(c_equal)
    cbz x0, .su_fail                // not exact "dumb" -> br emits ANSI colors -> NOT_MINE

    // 7d. Probe SU_DB first (lstat + O_NOFOLLOW) so SU_HAS_DB / SC_DB_EXISTS / SC_DB_BAD are known
.su_probe_db:
    tbz x22, #1, .su_probe_db_go    // !F_NO_DB -> probe DB
    mov x0, x21
    bl s_cmd_is_pure_read
    cbnz x0, .su_probe_jsonl        // read-only --no-db ignores beads.db completely!
    cmp x21, #CMD_SYNC
    b.ne .su_probe_db_go
    bl s_sync_argv_mode
    cmp x0, #2                      // sync --status --no-db skips DB probe (sy_beside reports SF_B_FOREIGN)
    b.eq .su_probe_jsonl
.su_probe_db_go:
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq .su_probe_jsonl
    tbnz x0, #63, .su_fail
    mov w0, #1
    strb w0, [x20, #SC_DB_EXISTS]
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w3, w2, #S_IFMT
    cmp w3, #S_IFREG
    b.ne .su_probe_db_bad
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.eq .su_probe_db_bad
    tbnz x0, #63, .su_fail
    mov x23, x0
    add x1, sp, #448
    bl SYM(sys_fstat)
    tbnz x0, #63, .su_probe_db_close_fail
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w3, w2, #S_IFMT
    cmp w3, #S_IFREG
    b.ne .su_probe_db_close_bad
    mov w0, #1
    str w0, [x19, #SU_HAS_DB]
    str w2, [x20, #SC_DB_MODE]
    ldr w3, [x9, #STAT_GID_OFF]
    str w3, [x20, #SC_DB_GID]
#ifdef OS_MAC
    ldrh w3, [x9, #STAT_LINKS_OFF]
#else
    ldr w3, [x9, #STAT_LINKS_OFF]
#endif
    cmp w3, #1
    b.eq .su_probe_db_close_ok
    // nlink != 1: without F_NO_DB -> SC_DB_BAD. With F_NO_DB, br ignores non-SQLite (<16B or non-magic) files
    tbz x22, #1, .su_probe_db_names
    mov x0, x23
    add x1, sp, #448
    mov x2, #16
    bl SYM(sys_read)
    tbnz x0, #63, .su_probe_db_close_bad
    cmp x0, #16
    b.lo .su_probe_db_close_ok
    add x0, sp, #448
    ADDR x1, s_sqlite_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, .su_probe_db_close_ok
.su_probe_db_names:                 // br reads it all the same, unless the engine's own files name another database
    ldp x0, x1, [x19, #SU_DB]
    bl SYM(recover_ours)
    cbnz x0, .su_probe_db_close_ok
    ADDR x9, SYM(g_rc_unwritten)    // with an empty record br looks at the WAL first where it would have to make an older database anew: not ported
    ldr x9, [x9]
    cbz x9, .su_probe_db_close_bad
    ldr x0, [x19, #SU_DB]
    bl s_db_header_ver
    cmp x0, #19
    b.lo .su_probe_db_close_fail
    b .su_probe_db_close_bad
.su_probe_db_close_ok:
    mov x0, x23
    bl SYM(sys_close)
    // If BR_DISABLE_READ_ONLY_FAST_OPEN=1 and !F_NO_DB, DB must be writable (0600)
    ldrb w0, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w0, .su_probe_jsonl
    tbnz x22, #1, .su_probe_jsonl
    ldr w2, [x20, #SC_DB_MODE]
    and w3, w2, #0600
    cmp w3, #0600
    b.eq .su_probe_jsonl
    b .su_probe_db_bad
.su_probe_db_close_fail:
    mov x0, x23
    bl SYM(sys_close)
    b .su_fail
.su_probe_db_close_bad:
    mov x0, x23
    bl SYM(sys_close)
.su_probe_db_bad:
    mov w0, #1
    strb w0, [x20, #SC_DB_BAD]

    // 7e. Probe SU_JSONL (refuse live symlink / dir / FIFO; dead symlink rejected on ready/blocked/writes)
.su_probe_jsonl:
    mov x0, x19
    ldrb w1, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_startup)         // before the rest of its refusals `br` asks for a WAL whose index is lost
    ldrb w9, [x20, #SC_JSONL_OUTSIDE]
    cbnz w9, .su_fault_jsonl_outside
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_JSONL]
    add x2, sp, #448
    bl SYM(sys_statat)
    cmn x0, #AT_ENOENT
    b.eq .su_check_prefix           // SU_HAS_JSONL stays 0
    tbnz x0, #63, .su_fail
    add x9, sp, #448
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFLNK
    b.ne 1f
    // Symlink at issues.jsonl: check if dangling (stat fails ENOENT) vs live!
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #448
    bl SYM(sys_stat)
    cmn x0, #AT_ENOENT
    b.eq 11f
    tbnz x0, #63, .su_fail
    mov x0, #0
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    b .su_fault_jsonl_symlink
11: // Dangling symlink at issues.jsonl:
    cmp x21, #CMD_SYNC
    b.ne 115f
    bl s_sync_argv_mode
    cmp x0, #2                      // sync --status treats dangling JSONL symlink as absent, but not with --no-db
    b.ne 114f
    tbnz x22, #1, .su_fault_jsonl_leaf
    b .su_check_prefix
114:
    cmp x0, #1                      // sync --flush-only routes to file_setup_fault(FSF_DEAD_JSONL=64)
    b.ne .su_fail
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x3, #64
    b .su_call_file_fault
115: // Not sync. With --no-db every read that opens the tracker says that this may not be a link;
    // --no-db writes with no DB fail under HOLD_TWO with "Refusing unsafe JSONL authority leaf ...".
    // In DB mode, a dangling issues.jsonl symlink is absent on read/import, and auto-flush emits AUTO_FLUSH_FAILED.
    tbz x22, #1, .su_check_prefix
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_check_prefix
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, .su_fault_jsonl_leaf
    ldrb w9, [x20, #SC_DB_EXISTS]
    cbnz w9, .su_fail
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x3, #64                     // FSF_DEAD_JSONL -> HOLD_TWO + "Refusing unsafe JSONL authority leaf ..."
    b .su_call_file_fault
1:  cmp w2, #S_IFREG
    b.eq 12f
    cmp w2, #S_IFDIR
    b.ne .su_fault_jsonl_nonreg
    mov x0, #1
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    b .su_fault_jsonl_nonreg        // dir / FIFO / etc. -> refuse or emit fault
12:
    // Verify readable
    ldr x0, [x19, #SU_JSONL]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #E_ACCES
    b.ne 13f
    mov x0, #0
    bl s_jsonl_unread
    tbnz x0, #63, .su_fail
    cbnz x0, .su_check_prefix
    b .su_fault_jsonl_eacces
13: tbnz x0, #63, .su_fail
    bl SYM(sys_close)
    mov w0, #1
    str w0, [x19, #SU_HAS_JSONL]

    // 7f. Check unusable configured issue_prefix per S13.1.1 (dbpath.rt::checks_prefix)
.su_check_prefix:
    ldrb w0, [x20, #SC_PREFIX_UNUSABLE]
    cbz w0, .su_check_dirs
    cmp x21, #CMD_WHERE             // these two pass over an empty one, and never make a database
    b.eq .su_check_dirs
    cmp x21, #CMD_INFO
    b.eq .su_check_dirs
    // makes_db = (F_NO_DB) || (SU_HAS_DB == 0)
    tbnz x22, #1, .su_fault_prefix
    ldr w0, [x19, #SU_HAS_DB]
    cbz w0, .su_fault_prefix
    mov x0, x21
    mov x1, x22
    bl s_cmd_checks_prefix
    cbnz x0, .su_fault_prefix

    // 7g. Without F_NO_DB: verify directory writability & s_beside_dir (matching write.rt::is_shut_to_a_read_at & S72.2)
.su_check_dirs:
    // Record DB snapshot for write commands before pre-lock probes so held.S::read_again can retry under HOLD_TWO on concurrent writer races
    tbnz x22, #1, .su_cd_go
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_cd_go
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    cbz x0, .su_cd_go
    mov x0, x19
    bl SYM(read_watch)
.su_cd_go:
    ldrb w9, [x20, #SC_FSQLITE_SHARED]
    cbnz w9, .su_fault_dirs
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, .su_fault_dirs
    tbnz x22, #1, .su_check_nodb_locks
    mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbz x0, .su_ok
    ldrb w1, [x20, #SC_EMIT_FAULT]
    cbz w1, .su_fail
    mov x0, x19
    bl SYM(heal_on_dir_fail)        // an older schema where nothing can be written: its own refusals, or without the database
    cmp x0, #1
    b.eq .su_heal_nodb
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, .su_fail
    b .su_fault_dirs

.su_check_nodb_locks:
    // With F_NO_DB, check unwritable/missing TMPDIR and broken write/opener locks/db auth up front
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ok
    mov x0, x19
    mov x1, x21
    mov x2, x22
    mov x3, #0
    bl SYM(file_setup_fault)
    cbnz x0, .su_fail
    b .su_ok

.su_fault_jsonl_eacces:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x3, #2                      // FSF_JSONL_EACCES
    b .su_call_file_fault

.su_fault_dirs:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x3, #0
.su_call_file_fault:
    mov x24, x3
    bl s_is_fixed_ro
    cbz x0, 155f
    orr x24, x24, #128              // FSF_FIXED_RO (--no-auto-import && --no-auto-flush)
155: mov x3, x24
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w9, 1f
    orr x3, x3, #1                  // FSF_FAST_OPEN_DIS
1:  ldrb w9, [x20, #SC_DB_BAD]
    cbz w9, 15f
    orr x3, x3, #4                  // FSF_DB_BAD
15: ldrb w9, [x20, #SC_FSQLITE_SHARED]
    cbz w9, 16f
    orr x3, x3, #32                 // FSF_SHARED
16: ldr w9, [x20, #SC_DIR_MODE]
    tst w9, #S_IWUSR
    b.eq 2f
    ldr w9, [x20, #SC_DB_PAR_MODE]
    tst w9, #S_IWUSR
    b.ne 3f
2:  orr x3, x3, #8                  // FSF_DIR_UNWRITABLE
3:  mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    b .su_fail

.su_ok:                             // `br` rebuilds a database of an older schema, then makes the database of the file, or takes a changed file over
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    ldrb w1, [x20, #SC_FAST_OPEN_DISABLED]
    bl SYM(recover_startup)         // before that, a WAL whose index is lost
    mov x0, x19
    ldrb w1, [x20, #SC_EMIT_FAULT]
    bl SYM(heal_startup)
    tbnz x0, #63, .su_heal_failed
    cmp x0, #1
    b.ne .su_ok_storage
.su_heal_nodb:
    mov w9, #1
    strb w9, [x20, #SC_NO_DB]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]
    mov x0, #0
    b .su_ret
.su_heal_failed:
    // If heal_startup kept a fault, return NOT_MINE; else discard unkept output and let file_setup_fault check aged-DB faults
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .su_fail
    str x26, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fail
    mov x24, #16                    // FSF_AFTER_MAKES_DB
    bl s_is_fixed_ro
    cbz x0, 145f
    orr x24, x24, #128
145: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 146f
    orr x3, x3, #1
146: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    b .su_fail
.su_ok_storage:
    ldp x10, x11, [sp, #192]        // the command, the flags
    mov x0, #0
    tbnz x11, #1, .su_ret           // F_NO_DB
    // If explicitly read-only (--no-auto-import && --no-auto-flush, NOT --allow-stale) on a pure read beside an existing DB,
    // let file_setup_fault check unindexed v19 DB before write_makes_db/wal.S (br emits unable_open, not busy_recovery).
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, 00f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 00f
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbnz w9, 00f                    // BR_DISABLE_READ_ONLY_FAST_OPEN=1 disables observational_startup on non-sync reads
    bl s_is_fixed_ro
    cbz x0, 00f
    ldr x0, [sp, #192]
    bl s_cmd_is_pure_read
    cbz x0, 00f
    mov x3, #144                    // FSF_AFTER_MAKES_DB (16) | FSF_FIXED_RO (128)
    ldrb w9, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w9, 001f
    orr x3, x3, #1
001: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    cbnz x0, .su_fail
00: ldp x10, x11, [sp, #192]
    mov x0, #0
    cmp x10, #CMD_AUDIT_SUMMARY     // it opens the database, and doesn't take a changed file over
    b.ne 0f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, .su_ret
0:  ADDR x9, s_opens_storage
1:  ldrb w12, [x9], #1
    cmp x12, #0xff
    b.eq .su_ok_non_storage
    cmp x12, x10
    b.ne 1b
    // CMD_GATE_LIST & CMD_EPIC_CLOSE_ELIGIBLE with empty .beads/ (no DB and no JSONL)
    // initialize their empty cookie-61 DB in read_gate.S / cmd_epic.S
    cmp x10, #CMD_GATE_LIST
    b.eq 11f
    cmp x10, #CMD_EPIC_CLOSE_ELIGIBLE
    b.ne 12f
11: ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 12f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, .su_ret
12: ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    bl SYM(write_makes_db)
    // If rows_open / write_makes_db failed with no fault kept yet, ask file_setup_fault!
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ret
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, .su_ret
    ldr w10, [x19, #SU_HAS_DB]
    cbz w10, 18f
    ldr x10, [x19, #SU_OPENED]
    cbnz x10, .su_ret
    b 19f
18: cbz x0, .su_ret
19: mov x25, x0
    str x26, [x9, #CTX_OUT_LEN]     // discard any unkept hold_take output from failed import
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x24, #16                    // FSF_AFTER_MAKES_DB
    bl s_is_fixed_ro
    cbz x0, 195f
    orr x24, x24, #128              // FSF_FIXED_RO
195: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 2f
    orr x3, x3, #1                  // FSF_FAST_OPEN_DIS
2:  mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cmp x0, #2
    b.eq .su_heal_nodb
    cbnz x0, .su_fail
    mov x0, x25
    b .su_ret

.su_ok_non_storage:
    // For CMD_SYNC beside an existing DB (!F_NO_DB), let file_setup_fault check unindexed / busy_recovery
    cmp x10, #CMD_SYNC
    b.ne .su_ret
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_ret
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_ret
    mov x24, #16
    bl s_is_fixed_ro
    cbz x0, 25f
    orr x24, x24, #128
25: mov x3, x24
    ldrb w10, [x20, #SC_FAST_OPEN_DISABLED]
    cbz w10, 26f
    orr x3, x3, #1
26: mov x0, x19
    mov x1, x21
    mov x2, x22
    bl SYM(file_setup_fault)
    cbnz x0, .su_fail
    mov x0, #0
    b .su_ret

.su_fault_db_par_missing:
    // Missing DB parent dir without --no-db: take & drop .write.lock (HOLD_WRITE=1), then emit CONFIG_ERROR
    // "Could not canonicalize database lock authority parent for <database-authority sha256=...>: No such file or directory (os error 2)"
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_WHERE             // these don't open the database for good, but br locks for them, too
    b.eq 1f
    cmp x21, #CMD_CONFIG_LIST
    b.eq 1f
    cmp x21, #CMD_CONFIG_GET
    b.eq 1f
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
1:  ldp x0, x1, [x20, #SC_DB_RAW_P]
    cbz x0, .su_fail
    ADDR x2, s_role_db_auth
    add x3, sp, #112                // desc STR
    bl s_desc_path
    ADDR x0, err_db_par_pre
    mov x1, #err_db_par_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #112
    bl s_cat2
    mov x0, #-AT_ENOENT
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    mov x0, x19
    mov x1, #1                      // HOLD_WRITE (.beads/.write.lock ONLY!)
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    mov x0, x25
    b .su_keep_fault

.su_fault_jsonl_traverse:
    // Missing DB/JSONL parent dir with --db + --no-db: zero locks, emit CONFIG_ERROR
    // "Could not securely traverse JSONL source <external-path sha256=...>: No such file or directory (os error 2)"
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    ldp x0, x1, [x19, #SU_JSONL]
    cbz x0, .su_fail
    ADDR x2, s_role_ext_path
    add x3, sp, #112                // desc STR
    bl s_desc_path
    ADDR x0, err_jsonl_trav_pre
    mov x1, #err_jsonl_trav_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_colon_sp
    mov x3, #err_colon_sp_len
    add x4, sp, #112
    bl s_cat2
    mov x0, #-AT_ENOENT
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_cli_db_dir:
    // --db <dir> on storage-opening command:
    //   !F_NO_DB: INTERNAL_ERROR (dbpath_db_is_beads_dir)
    //   F_NO_DB pure-read (!show): sibling issues.jsonl outside .beads -> CONFIG_ERROR (dbpath_db_is_beads_dir_nodb)
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x0, x1, [sp, #192]          // x0 = cmd_id, x1 = ctx_flags
    tbnz x1, #1, .su_fault_cli_db_dir_nodb
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    mov x0, x21                     // raw_cli_db
    add x1, sp, #112                // canon_dir STR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .su_fail
    ADDR x0, su_hid_nonreg
    mov x1, #su_hid_nonreg_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_internal)
    b .su_keep_fault

.su_fault_cli_db_dir_nodb:
    cmp x0, #CMD_SHOW
    b.eq .su_fail
    bl s_cmd_is_pure_read
    cbz x0, .su_fail
    mov x0, x21                     // raw_cli_db
    add x1, sp, #112                // canon_dir STR
    bl SYM(file_canon_dir)
    tbnz x0, #63, .su_fail
    ldp x0, x1, [sp, #112]
    add x2, sp, #128                // parent STR
    add x3, sp, #144                // file STR
    bl s_split_parent_file
    cbz x0, .su_fail
    ldp x0, x1, [sp, #128]
    bl s_dup_z
    stp x0, x1, [sp, #128]
    ldp x2, x3, [x20, #SC_DIR_DEV]
    bl s_is_inside_dir
    cbnz x0, .su_fail               // parent is inside .beads -> not external
    // Build sibling issues.jsonl (or beads.jsonl if issues.jsonl not reg and beads.jsonl is reg)
    ldp x0, x1, [sp, #128]
    ADDR x2, mval_issues_jsonl
    mov x3, #12
    add x4, sp, #112
    bl s_path_join
    ldr x0, [sp, #112]
    bl s_stat_is_reg_follow
    cbnz x0, 1f
    ldp x0, x1, [sp, #128]
    ADDR x2, mval_beads_jsonl
    mov x3, #11
    add x4, sp, #144
    bl s_path_join
    ldr x0, [sp, #144]
    bl s_stat_is_reg_follow
    cbz x0, 1f
    ldp x0, x1, [sp, #144]
    stp x0, x1, [sp, #112]
1:  ldp x0, x1, [sp, #112]
    ADDR x2, s_role_ext_path
    add x3, sp, #112
    bl s_desc_path
    ldp x0, x1, [sp, #112]
    ADDR x2, err_outside_beads
    mov x3, #err_outside_beads_len
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_jsonl_outside:
    // BEADS_JSONL outside SU_DIR on non-sync storage-opening command:
    // CONFIG_ERROR "<external-path sha256=...> is outside .beads; pass --allow-external-jsonl to authorize it"
    // Takes HOLD_TWO on write commands (DB or --no-db) and on reads with !F_NO_DB && !SU_HAS_DB.
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    ldrb w9, [x20, #SC_DB_BAD]
    cbnz w9, .su_fail
    cmp x21, #CMD_SHOW
    b.ne 1f
    tbz x22, #1, 1f
    ldr x0, [x19, #SU_JSONL]        // show --no-db only emits outside-beads when file exists
    add x1, sp, #448
    bl SYM(sys_stat)
    tbnz x0, #63, .su_fail
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
    mov x27, x0                     // x27 = need_hold_two
    cbnz x27, 2f
    tbnz x22, #1, 3f                // pure read + F_NO_DB -> zero locks
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 3f                     // pure read + SU_HAS_DB -> zero locks
    mov x27, #1                     // pure read + !F_NO_DB + !SU_HAS_DB -> HOLD_TWO
2:  mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
3:  ldp x0, x1, [x19, #SU_JSONL]    // raw BEADS_JSONL string (matches external_path_sha256)
    ADDR x2, s_role_ext_path
    add x3, sp, #112
    bl s_desc_path
    ldp x0, x1, [sp, #112]
    ADDR x2, err_outside_beads
    mov x3, #err_outside_beads_len
    add x4, sp, #128
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    cbz x27, 4f
    mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
4:  mov x0, x25
    b .su_keep_fault

.su_fault_ext_no_ws:
    // External CLI --db PATH (no .beads component) and upward walk reached root without finding .beads:
    // NOT_INITIALIZED (status 2) with wrapper_context (v0.7.6:src/config/mod.rs:614-620).
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, .su_fail
    ADDR x0, su_ext_now_pre
    mov x1, #su_ext_now_pre_len
    mov x2, x21
    mov x3, x22
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ADDR x2, su_ext_now_suf
    mov x3, #su_ext_now_suf_len
    add x4, sp, #208                // [sp, #208] = wrapper_context STR
    bl s_cat2
    ldp x0, x1, [sp, #208]
    add x2, sp, #224                // quoted wrapper_context
    bl SYM(err_jtext)
    ADDR x9, su_wrapper
    str x9, [sp, #240]
    add x0, sp, #240
    add x1, sp, #224
    mov x2, #1
    add x3, sp, #248                // context JSON STR
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #208]
    stp x9, x10, [sp, #280]
    ADDR x9, su_ext_now_msg
    mov x10, #su_ext_now_msg_len
    stp x9, x10, [sp, #296]
    ADDR x9, su_ext_now_hint
    mov x10, #su_ext_now_hint_len
    stp x9, x10, [sp, #312]
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, su_code_not_init
    add x1, sp, #280
    mov x2, #2
    add x3, sp, #312
    add x4, sp, #248
    bl SYM(error_put)
    b .su_keep_fault

// ---- Exact br error emissions via fault_keep (only when SC_EMIT_FAULT == 1)

.su_maybe_io_fault:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    cmn x0, #E_ACCES
    b.eq 1f
    cmn x0, #E_ISDIR
    b.ne .su_fail
1:  mov x25, x0                     // -errno
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x25
    add x1, sp, #112                // os_msg STR
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    bl SYM(error_io)
    b .su_keep_fault

.su_fault_not_there:                // WHO not found or not a .beads directory: [sp, #112]
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x0, x1, [x20, #SC_WHO]
    ADDR x2, su_not_there
    mov x3, #su_not_there_len
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    bl SYM(k_utf8)
    cbz x0, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_redir_emit:               // x25 = prefix ptr, x27 = prefix len, [sp, #112] = detail STR
    ldrb w9, [x20, #SC_SOURCE_NAMED]
    cbnz w9, .su_fault_redir_named
    mov x0, x25
    mov x1, x27
    ldp x2, x3, [sp, #112]
    add x4, sp, #128                // msg STR
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #128]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_redir_named:              // named source: WHO is invalid: Configuration error: <prefix><detail>
    ldp x0, x1, [x20, #SC_WHO]
    ADDR x2, su_is_invalid
    mov x3, #su_is_invalid_len
    add x4, sp, #208                // STR: WHO is invalid
    bl s_cat2
    ldp x0, x1, [sp, #208]
    add x2, sp, #224                // STR, quoted
    bl SYM(err_jtext)
    ADDR x9, su_wrapper
    str x9, [sp, #240]
    add x0, sp, #240
    add x1, sp, #224
    mov x2, #1
    add x3, sp, #248                // STR: the context
    bl SYM(err_ctx_object)
    ADDR x9, su_config_error
    mov x10, #su_config_error_len
    stp x9, x10, [sp, #264]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [sp, #280]
    ldp x9, x10, [sp, #264]
    stp x9, x10, [sp, #296]
    stp x25, x27, [sp, #312]        // prefix
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #328]         // detail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ADDR x0, su_code_config
    add x1, sp, #280
    mov x2, #4
    mov x3, #0
    add x4, sp, #248
    bl SYM(error_put)
    b .su_keep_fault

.su_fault_redir_name:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #112                // canon_target STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ADDR x25, err_redir_not_beads
    mov x27, #err_redir_not_beads_len
    b .su_fault_redir_emit

.su_fault_redir_gone:               // Redirect target not found: PATH (wrapped when SC_SOURCE_NAMED != 0)
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_gone
    mov x27, #err_redir_gone_len
    b .su_fault_redir_emit

.su_fault_redir_long:               // Redirect file exceeds maximum size of 4096 bytes: PATH
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_long
    mov x27, #err_redir_long_len
    b .su_fault_redir_emit

.su_fault_redir_loop:               // Redirect loop detected: CUR -> NEXT
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldp x9, x10, [x19, #SU_DIR]
    stp x9, x10, [sp, #112]
    ADDR x25, err_redir_loop
    mov x27, #err_redir_loop_len
    b .su_fault_redir_emit

.su_fault_not_init:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    bl SYM(error_not_initialized)
    b .su_keep_fault

.su_fault_prefix:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cmp w9, #1
    b.ne .su_fail
    mov x28, #0                     // x28 = sync lock bits (0 if non-sync or zero-lock sync --status --no-db)
    cmp x21, #CMD_SYNC
    b.eq .su_fp_sync
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail                // non-storage commands handle prefix/locks themselves
    mov x0, x21
    bl SYM(setup_cmd_is_write)
    mov x27, x0                     // x27 = is_write
    cbnz x27, 05f                   // write commands acquire locks even with --no-db
    tbnz x22, #1, 1f                // read + F_NO_DB -> no locks, skip dir check
05: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 1f
.su_fp_sync:
    bl s_sync_argv_flags
    cmp x0, #2                      // sync --status alone
    b.eq .su_fp_s_status
    cmp x0, #1                      // sync --flush-only alone
    b.eq .su_fp_s_flush
    cmp x0, #4                      // sync --import-only alone
    b.eq .su_fp_s_import
    cmp x0, #12                     // sync --import-only --rename-prefix
    b.ne .su_fail
    tbnz x22, #1, .su_fail
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fail
    mov x28, #HOLD_THREE_OPEN_BITS  // .write.lock + .br-db-write + .br-jsonl-write + .br-db-openers
    b .su_fp_s_chk
.su_fp_s_status:
    tbnz x22, #1, 1f                // sync --status --no-db -> zero locks!
    mov x28, #HOLD_THREE_BITS       // sync --status (alone, !SU_HAS_DB) -> HOLD_THREE
    b .su_fp_s_chk
.su_fp_s_flush:
    mov x28, #HOLD_THREE_BITS       // sync --flush-only (alone or --no-db)
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, .su_fp_s_chk
    mov x28, #HOLD_THREE_OPEN_BITS
    b .su_fp_s_chk
.su_fp_s_import:
    tbnz x22, #1, .su_fp_s_imp_nodb
    mov x28, #HOLD_THREE_BITS       // sync --import-only (!SU_HAS_DB && !F_NO_DB)
    b .su_fp_s_chk
.su_fp_s_imp_nodb:
    mov x28, #HOLD_TWO_BITS         // sync --import-only --no-db -> HOLD_TWO (no jsonl lock!)
    b 1f
.su_fp_s_chk:
    tbnz x22, #1, 1f
    mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
1:  ldp x0, x1, [x20, #SC_ISSUE_PFX_P]
    add x2, sp, #112                // quoted STR
    bl SYM(err_debug_quote)
    ADDR x0, err_pfx_pre
    mov x1, #err_pfx_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_pfx_suf
    mov x3, #err_pfx_suf_len
    add x4, sp, #144
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0                     // exit status
    cmp x21, #CMD_SYNC
    b.ne 12f
    cbz x28, 2f
    mov x0, x19
    mov x1, x28
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    b 2f
12: // Write commands: HOLD_TWO with existing DB (!F_NO_DB), else HOLD_THREE (no DB or --no-db).
    // Read commands: HOLD_TWO only when !F_NO_DB && !SU_HAS_DB.
    cbz x27, 15f
    mov x1, #HOLD_THREE_BITS
    tbnz x22, #1, 14f               // F_NO_DB -> HOLD_THREE
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 14f                     // !SU_HAS_DB -> HOLD_THREE
    mov x1, #HOLD_TWO_BITS          // SU_HAS_DB && !F_NO_DB -> HOLD_TWO
14: mov x0, x19
    bl s_touch_hold
    cbnz x0, .su_restore_fail
    b 2f
15: tbnz x22, #1, 2f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 2f
    mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
2:  mov x0, x25
    b .su_keep_fault

.su_fault_jsonl_nonreg:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_SYNC
    b.eq .su_fnr_sync
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    // show --no-db opens JSONL directly without validate_sync_path
    cmp x21, #CMD_SHOW
    b.ne 1f
    tbnz x22, #1, .su_fail
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
    mov x27, x0                     // x27 = is_write
    mov x28, #0                     // x28 = need_empty_db
    tbnz x22, #1, 15f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 15f
    mov x28, #1                     // !F_NO_DB && !SU_HAS_DB: br creates empty beads.db before failing!
15: cbnz x27, 18f                   // write commands acquire HOLD_TWO even with --no-db
    cbnz x28, 18f                   // creating empty DB needs clean dirs/locks
    tbnz x22, #1, 2f
18: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 2f
.su_fnr_sync:
    bl s_sync_argv_mode
    mov x28, #0                     // CMD_SYNC never creates beads.db on non-reg JSONL
    mov x27, #0
    cmp x0, #2                      // sync --status -> zero locks!
    b.eq 2f
    mov x27, #1                     // sync --flush-only / --import-only -> HOLD_TWO!
2:  mov x0, x19
    add x1, sp, #112                // canon_jsonl STR
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    ADDR x0, err_path_pre
    mov x1, #err_path_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_path_reg
    mov x3, #err_path_reg_len
    add x4, sp, #144
    bl s_cat2
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    cbz x28, 24f
    mov x0, x19
    bl SYM(write_make_empty_db)
    cbnz x0, .su_restore_fail
    b 3f
24: cbnz x27, 25f
    cmp x21, #CMD_SYNC
    b.eq 3f                         // sync --status -> zero locks
    tbnz x22, #1, 3f
25: mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
3:  mov x0, x25
    b .su_keep_fault

.su_fault_jsonl_leaf:
    // "JSONL source leaf for <external-path sha256=...> must not be a symlink", no lock
    cmp x21, #CMD_SHOW
    b.eq .su_fault_show_no_file
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, x19
    add x1, sp, #112
    bl s_canon_jsonl_path           // the digest is over the whole path
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #112]
    ADDR x2, s_role_ext_path
    add x3, sp, #112                // desc STR
    bl s_desc_path
    ADDR x0, err_jsonl_leaf_pre
    mov x1, #err_jsonl_leaf_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_leaf_sym
    mov x3, #err_leaf_sym_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    bl SYM(error_config)
    b .su_keep_fault

.su_fault_show_no_file:
    // show --no-db reads the file by its name, where every other command goes the safe way
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    mov x0, #-AT_ENOENT
    add x1, sp, #144
    bl SYM(error_os)
    cbnz x0, .su_fail
    ldp x0, x1, [sp, #144]
    bl SYM(error_io)
    b .su_keep_fault

.su_fault_jsonl_symlink:
    ldrb w9, [x20, #SC_EMIT_FAULT]
    cbz w9, .su_fail
    ldrb w9, [x20, #SC_PREFIX_UNUSABLE]
    cbnz w9, .su_fail
    cmp x21, #CMD_SYNC
    b.eq .su_fsym_sync
    mov x0, x21
    bl SYM(setup_cmd_opens_storage)
    cbz x0, .su_fail
    cmp x21, #CMD_SHOW
    b.ne 1f
    tbnz x22, #1, .su_fail
1:  mov x0, x21
    bl SYM(setup_cmd_is_write)
    mov x27, x0                     // x27 = is_write
    cbnz x27, 15f
    tbnz x22, #1, 2f
15: mov x0, x19
    mov x1, x21
    bl s_check_dirs_ok
    cbnz x0, .su_fail
    b 2f
.su_fsym_sync:
    bl s_sync_argv_mode
    mov x27, #0
    cmp x0, #2                      // sync --status -> zero locks
    b.eq 2f
    mov x27, #1                     // sync --flush-only / --import-only -> HOLD_TWO
2:  mov x0, x19
    add x1, sp, #112                // canon_jsonl STR
    bl s_canon_jsonl_path
    cbnz x0, .su_fail
    ldr x0, [x19, #SU_DIR]
    add x1, sp, #128                // canon_dir STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #144                // canon_tgt STR
    bl SYM(policy_canonical_path)
    cbnz x0, .su_fail
    // Is canon_tgt strictly inside canon_dir?
    ldp x23, x24, [sp, #128]        // canon_dir.p, canon_dir.n
    ldp x25, x26, [sp, #144]        // canon_tgt.p, canon_tgt.n
    cmp x26, x24
    b.ls .su_sym_out
    mov x0, x25
    mov x1, x24
    mov x2, x23
    mov x3, x24
    bl s_memeq
    cbz x0, .su_sym_out
    ldrb w9, [x25, x24]
    cmp w9, #'/'
    b.ne .su_sym_out
    // Inside beads_dir -> Path '<canon_jsonl>' must be a regular file
    ADDR x0, err_path_pre
    mov x1, #err_path_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_path_reg
    mov x3, #err_path_reg_len
    add x4, sp, #144
    bl s_cat2
    b .su_sym_emit
.su_sym_out:
    cmp x21, #CMD_SYNC
    b.eq .su_sym_out_sync
    // Outside beads_dir (non-sync) -> Symlink '<canon_jsonl>' points outside beads directory to '<canon_tgt>'
    ADDR x0, err_sym_pre
    mov x1, #err_sym_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_sym_mid
    mov x3, #err_sym_mid_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]          // canon_tgt
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_squote
    mov x3, #1
    add x4, sp, #144
    bl s_cat2
    b .su_sym_emit
.su_sym_out_sync:
    // Outside beads_dir (CMD_SYNC) -> Refusing to use JSONL path through symlink escaping .beads: <canon_jsonl> -> <canon_tgt>
    ADDR x0, err_sym_sync_pre
    mov x1, #err_sym_sync_pre_len
    ldp x2, x3, [sp, #112]
    add x4, sp, #128
    bl s_cat2
    ldp x0, x1, [sp, #128]
    ADDR x2, err_sym_arrow
    mov x3, #err_sym_arrow_len
    add x4, sp, #112
    bl s_cat2
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [sp, #144]          // canon_tgt
    add x4, sp, #144
    bl s_cat2
.su_sym_emit:
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #144]
    bl SYM(error_config)
    cmp x0, #0
    b.le .su_restore_fail
    mov x25, x0
    cbnz x27, 25f
    cmp x21, #CMD_SYNC
    b.eq 3f                         // sync --status -> zero locks
    tbnz x22, #1, 3f
25: mov x0, x19
    mov x1, #HOLD_TWO_BITS
    bl s_touch_hold
    cbnz x0, .su_restore_fail
3:  mov x0, x25

.su_keep_fault:
    cmp x0, #0
    b.le .su_restore_fail
    mov x1, x26
    bl SYM(fault_keep)
    b .su_fail
.su_restore_fail:
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
.su_fail:
    mov x0, #NOT_MINE
.su_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SO_FRAME
    ret

// ============================================================================
// Component 2B: YAML error diagnoser (doctordb.rt::diagnose_yaml_bytes)
// ============================================================================

// y_buf_push_c(x0 = YVEC *, x1 = const char *cstr)
y_buf_push_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl s_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl y_buf_push
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// y_buf_push_u64(x0 = YVEC *, x1 = uint64_t val)
y_buf_push_u64:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    mov w1, #0
    add x2, sp, #32                 // STR out
    bl y_u64_to_str
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl y_buf_push
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_u128_to_str(x0 = lo, x1 = hi, w2 = is_neg, x3 = STR *out)
// Formats 128-bit unsigned (hi:lo), optionally prefixed by '-', into arena string.
y_u128_to_str:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] = 48-byte reverse digit scratch
    mov w19, w2                     // is_neg
    mov x20, x3                     // out STR*
    // Split (hi:lo) into four 32-bit limbs: w9=lo_lo, w10=lo_hi, w11=hi_lo, w12=hi_hi (zero-extended in x9..x12)
    mov w9, w0
    lsr x10, x0, #32
    mov w11, w1
    lsr x12, x1, #32
    add x21, sp, #96                // write cursor (walks backward)
    mov x13, #10
    orr x14, x9, x10
    orr x14, x14, x11
    orr x14, x14, x12
    cbnz x14, 1f
    mov w15, #'0'
    sub x21, x21, #1
    strb w15, [x21]
    b 2f
1:  // Divide (x12, x11, x10, x9) by 10 -> remainder in x14
    mov x14, #0
    // limb 3
    udiv x15, x12, x13
    msub x14, x15, x13, x12
    mov x12, x15
    // limb 2
    orr x11, x11, x14, lsl #32
    udiv x15, x11, x13
    msub x14, x15, x13, x11
    mov x11, x15
    // limb 1
    orr x10, x10, x14, lsl #32
    udiv x15, x10, x13
    msub x14, x15, x13, x10
    mov x10, x15
    // limb 0
    orr x9, x9, x14, lsl #32
    udiv x15, x9, x13
    msub x14, x15, x13, x9
    mov x9, x15
    add w14, w14, #'0'
    sub x21, x21, #1
    strb w14, [x21]
    orr x14, x9, x10
    orr x14, x14, x11
    orr x14, x14, x12
    cbnz x14, 1b
2:  cbz w19, 3f
    mov w15, #'-'
    sub x21, x21, #1
    strb w15, [x21]
3:  add x9, sp, #96
    sub x22, x9, x21                // len
    add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x20]
    mov x1, x21
    mov x2, x22
    mov x19, x0
    bl s_copy_n
    strb wzr, [x19, x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// y_parse_int128_err_tok(x0 = p, x1 = n, x2 = STR *out_dec) -> 0 none, 1 u128 (>u64::MAX), 2 i128 (<i64::MIN).
y_parse_int128_err_tok:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2                     // out_dec
    mov x22, #0                     // is_neg
    cbz x20, 8f
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne 1f
    mov x22, #1
    add x19, x19, #1
    sub x20, x20, #1
    b 2f
1:  cmp w9, #'+'
    b.ne 2f
    add x19, x19, #1
    sub x20, x20, #1
2:  cbz x20, 8f
    cmp x20, #2
    b.ls 3f
    ldrb w9, [x19]
    cmp w9, #'0'
    b.ne 3f
    ldrb w10, [x19, #1]
    mov w2, #16
    cmp w10, #'x'
    b.eq 21f
    mov w2, #8
    cmp w10, #'o'
    b.eq 21f
    mov w2, #2
    cmp w10, #'b'
    b.ne 3f
21: add x0, x19, #2
    sub x1, x20, #2
    bl y_parse_u128_rad
    b 4f
3:  cmp x20, #1
    b.ls 31f
    ldrb w9, [x19]
    cmp w9, #'0'
    b.eq 8f
31: mov x0, x19
    mov x1, x20
    mov w2, #10
    bl y_parse_u128_rad
4:  cbnz x0, 8f
    // Valid u128 in (x2:x1)
    cbnz x22, 5f
    cbz x2, 8f                      // <= u64::MAX
    mov x0, x1
    mov x1, x2
    mov w2, #0
    mov x3, x21
    bl y_u128_to_str
    mov x0, #1
    b 9f
5:  // Negative: rejected iff 2^63 < (x2:x1) <= 2^127
    mov x9, #(1 << 63)
    cbnz x2, 51f
    cmp x1, x9
    b.ls 8f
    b 6f
51: cmp x2, x9
    b.lo 6f
    b.hi 8f
    cbnz x1, 8f
6:  mov x0, x1
    mov x1, x2
    mov w2, #1
    mov x3, x21
    bl y_u128_to_str
    mov x0, #2
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_find_colon_any(x0 = p, x1 = n) -> index of first ':' followed by EOL/' '/'\t' outside quotes & flow brackets, or -1.
y_find_colon_any:
    mov x2, #0                      // i
    mov w3, #0                      // quote
    mov x4, #0                      // bracket depth []
    mov x5, #0                      // brace depth {}
1:  cmp x2, x1
    b.hs 9f
    ldrb w6, [x0, x2]
    cbz w3, 2f
    cmp w3, #'"'
    b.ne 11f
    cmp w6, #'\\'
    b.ne 11f
    add x2, x2, #2
    b 1b
11: cmp w6, w3
    b.ne 13f
    cmp w3, #'\''
    b.ne 12f
    add x7, x2, #1
    cmp x7, x1
    b.hs 12f
    ldrb w8, [x0, x7]
    cmp w8, #'\''
    b.ne 12f
    add x2, x2, #2
    b 1b
12: mov w3, #0
13: add x2, x2, #1
    b 1b
2:  cmp w6, #'"'
    b.eq 20f
    cmp w6, #'\''
    b.ne 21f
20: mov w3, w6
    add x2, x2, #1
    b 1b
21: cmp w6, #'['
    b.ne 22f
    add x4, x4, #1
    b 13b
22: cmp w6, #']'
    b.ne 23f
    cbz x4, 9f
    sub x4, x4, #1
    b 13b
23: cmp w6, #'{'
    b.ne 24f
    add x5, x5, #1
    b 13b
24: cmp w6, #'}'
    b.ne 25f
    cbz x5, 9f
    sub x5, x5, #1
    b 13b
25: cmp w6, #':'
    b.ne 13b
    orr x7, x4, x5
    cbnz x7, 13b
    add x7, x2, #1
    cmp x7, x1
    b.hs 8f
    ldrb w8, [x0, x7]
    cmp w8, #' '
    b.eq 8f
    cmp w8, #'\t'
    b.eq 8f
    b 13b
8:  mov x0, x2
    ret
9:  mov x0, #-1
    ret

// y_is_plain_str_key(x0 = p, x1 = n) -> 1 if plain string YAML key (doctordb.rt::is_plain_string_yaml_key), else 0.
y_is_plain_str_key:
    cbz x1, 9f
    ldrb w2, [x0]
    orr w3, w2, #0x20
    sub w3, w3, #'a'
    cmp w3, #26
    b.lo 1f
    cmp w2, #'_'
    b.ne 9f
1:  mov x4, #0
2:  cmp x4, x1
    b.hs 3f
    ldrb w2, [x0, x4]
    orr w3, w2, #0x20
    sub w3, w3, #'a'
    cmp w3, #26
    b.lo 21f
    sub w3, w2, #'0'
    cmp w3, #10
    b.lo 21f
    cmp w2, #'_'
    b.eq 21f
    cmp w2, #'-'
    b.eq 21f
    cmp w2, #'.'
    b.ne 9f
21: add x4, x4, #1
    b 2b
3:  // Reject case-insensitive true / false / null
    cmp x1, #4
    b.eq 31f
    cmp x1, #5
    b.ne 8f
    ldrb w2, [x0]
    orr w2, w2, #0x20
    cmp w2, #'f'
    b.ne 8f
    ldrb w2, [x0, #1]
    orr w2, w2, #0x20
    cmp w2, #'a'
    b.ne 8f
    ldrb w2, [x0, #2]
    orr w2, w2, #0x20
    cmp w2, #'l'
    b.ne 8f
    ldrb w2, [x0, #3]
    orr w2, w2, #0x20
    cmp w2, #'s'
    b.ne 8f
    ldrb w2, [x0, #4]
    orr w2, w2, #0x20
    cmp w2, #'e'
    b.eq 9f
    b 8f
31: ldrb w2, [x0]
    orr w2, w2, #0x20
    cmp w2, #'t'
    b.ne 32f
    ldrb w2, [x0, #1]
    orr w2, w2, #0x20
    cmp w2, #'r'
    b.ne 8f
    ldrb w2, [x0, #2]
    orr w2, w2, #0x20
    cmp w2, #'u'
    b.ne 8f
    ldrb w2, [x0, #3]
    orr w2, w2, #0x20
    cmp w2, #'e'
    b.eq 9f
    b 8f
32: cmp w2, #'n'
    b.ne 8f
    ldrb w2, [x0, #1]
    orr w2, w2, #0x20
    cmp w2, #'u'
    b.ne 8f
    ldrb w2, [x0, #2]
    orr w2, w2, #0x20
    cmp w2, #'l'
    b.ne 8f
    ldrb w2, [x0, #3]
    orr w2, w2, #0x20
    cmp w2, #'l'
    b.eq 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// y_diag_unquote_key(x0 = p, x1 = n, x2 = STR *out): trims and unquotes "..." or '...' if closed, else raw trimmed.
y_diag_unquote_key:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2
    bl s_strip_sp_tab
    mov x19, x0
    mov x20, x1
    cmp x20, #2
    b.lo 7f
    ldrb w9, [x19]
    sub x10, x20, #1
    ldrb w11, [x19, x10]
    cmp w9, #'"'
    b.ne 2f
    cmp w11, #'"'
    b.ne 7f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_double
    cbz x0, 8f
    b 7f
2:  cmp w9, #'\''
    b.ne 7f
    cmp w11, #'\''
    b.ne 7f
    add x0, x19, #1
    sub x1, x20, #2
    mov x2, x21
    bl y_unescape_single
    cbz x0, 8f
7:  stp x19, x20, [x21]
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// y_diag_push_path(x0 = YVEC *buf, x1 = stack_ptr, x2 = depth, x3 = has_idx, x4 = idx)
// Emits "k0.k1[idx]: " (or "" if depth==0 && !has_idx).
y_diag_push_path:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // buf
    mov x20, x1                     // stack_ptr (24B per entry: indent, key.p, key.n)
    mov x21, x2                     // depth
    mov x22, x3                     // has_idx
    mov x23, x4                     // idx
    orr x9, x21, x22
    cbz x9, 9f
    mov x24, #0
1:  cmp x24, x21
    b.hs 2f
    cbz x24, 11f
    mov x0, x19
    mov w1, #'.'
    bl y_buf_push_b
11: mov x9, #24
    madd x9, x24, x9, x20
    mov x0, x19
    ldp x1, x2, [x9, #8]
    bl y_buf_push
    add x24, x24, #1
    b 1b
2:  cbz x22, 3f
    mov x0, x19
    mov w1, #'['
    bl y_buf_push_b
    mov x0, x19
    mov x1, x23
    bl y_buf_push_u64
    mov x0, x19
    mov w1, #']'
    bl y_buf_push_b
3:  mov x0, x19
    ADDR x1, yd_colon_sp
    bl y_buf_push_c
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// y_diag_push_int_err(x0 = YVEC *buf, x1 = kind (1=u128, 2=i128), x2 = const STR *val, x3 = line_no, x4 = col)
y_diag_push_int_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x0, x19
    ADDR x1, yd_int_pre
    bl y_buf_push_c
    mov x0, x19
    ldp x1, x2, [x21]
    bl y_buf_push
    mov x0, x19
    cmp x20, #2
    ADDR x1, yd_int_u128
    ADDR x2, yd_int_i128
    csel x1, x2, x1, eq
    bl y_buf_push_c
    mov x0, x19
    mov x1, x22
    bl y_buf_push_u64
    mov x0, x19
    ADDR x1, yd_col
    bl y_buf_push_c
    mov x0, x19
    mov x1, x23
    bl y_buf_push_u64
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

#define YDF_DEPTH 512

// What stands before a sign, for .yd_flow_eof
#define YDT_LINE    0               // the start of a line outside of brackets
#define YDT_WANTS   1               // an open bracket or a comma
#define YDT_VALUE   2               // a colon, or the dash of a list
#define YDT_WORD    3               // a word without quotes, which goes on behind blanks
#define YDT_DONE    4               // a quoted word, or a closed bracket

// ydf_top(x10 = the entries of the open brackets, x25 = how many) -> x10 = the innermost one's. Only x10 changes
ydf_top:
    add x10, x10, x25, lsl #5
    sub x10, x10, #32
    ret

// int64_t yaml_diagnose_error(const uint8_t *p, uint64_t n, STR *out_msg):
// Exact port of doctordb.rt::diagnose_yaml_bytes (u128/i128 >64-bit ints, tab indent,
// mapping values not allowed, duplicate top-level key). Returns 1 if diagnosed, 0 otherwise.
FN(yaml_diagnose_error)
    sub sp, sp, #672
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = YVEC msg (32B)
    // [sp, #128..159] = YVEC seen_top (32B)
    // [sp, #160..167] = dup_check
    // [sp, #168..175] = prev_plain_line
    // [sp, #176..183] = prev_plain_col
    // [sp, #184..191] = flow_doc (-1 unset, 0 false, 1 true)
    // [sp, #192..199] = flow_depth
    // [sp, #200..207] = flow_quote
    // [sp, #208..215] = in_block (0/1)
    // [sp, #216..223] = block_parent
    // [sp, #224..231] = seq_idx
    // [sp, #232..239] = stack_depth
    // [sp, #240..255] = STR tmp1 (dec / key)
    // [sp, #256..271] = STR tmp2 (val_tok)
    // [sp, #272..279] = val_col
    // [sp, #280..287] = scratch
    // [sp, #288..671] = stack[16] * 24B ({ indent, key.p, key.n })
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out_msg
    // Skip UTF-8 BOM
    cmp x20, #3
    b.lo 0f
    ldrb w9, [x19]
    cmp w9, #0xEF
    b.ne 0f
    ldrb w9, [x19, #1]
    cmp w9, #0xBB
    b.ne 0f
    ldrb w9, [x19, #2]
    cmp w9, #0xBF
    b.ne 0f
    add x19, x19, #3
    sub x20, x20, #3
0:  add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    str x19, [sp, #120]             // orig_p (post-BOM)
    add x9, sp, #128
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    str x20, [sp, #152]             // orig_n (post-BOM)
    mov x9, #1
    str x9, [sp, #160]              // dup_check = 1
    stp xzr, xzr, [sp, #168]        // prev_plain = none
    mov x9, #-1
    str x9, [sp, #184]              // flow_doc = -1
    stp xzr, xzr, [sp, #192]        // flow_depth=0, flow_quote=0
    stp xzr, xzr, [sp, #208]        // in_block=0, block_parent=0
    stp xzr, xzr, [sp, #224]        // seq_idx=0, stack_depth=0
    mov x22, #0                     // line_no
    add x23, x19, x20               // end

.yd_line:
    cmp x19, x23
    b.hs .yd_flow_eof
    add x22, x22, #1
    // Find '\n'
    mov x0, x19
    sub x1, x23, x19
    bl SYM(k_line)
    mov x24, x19                    // line_p
    mov x25, x0                     // line_n
    add x19, x19, x0
    cmp x19, x23
    b.hs 1f
    add x19, x19, #1
1:  // Strip trailing '\r'
    cbz x25, 11f
    sub x9, x25, #1
    ldrb w10, [x24, x9]
    cmp w10, #'\r'
    b.ne 11f
    sub x25, x25, #1
11: // Count leading spaces -> x26 = indent
    mov x26, #0
12: cmp x26, x25
    b.hs 13f
    ldrb w9, [x24, x26]
    cmp w9, #' '
    b.ne 13f
    add x26, x26, #1
    b 12b
13: // Inside block scalar?
    ldr x9, [sp, #208]
    cbz x9, 135f
    cmp x26, x25
    b.hs .yd_line                   // blank line inside block scalar
    ldr x10, [sp, #216]             // block_parent
    cmp x26, x10
    b.hi .yd_line                   // indented content line inside block scalar
    str xzr, [sp, #208]             // dedented out of block scalar
135:
    // Flow doc tracking
    ldr x9, [sp, #192]              // flow_depth
    ldr x10, [sp, #200]             // flow_quote
    orr x27, x9, x10                // starts_inside
    ldr x11, [sp, #184]             // flow_doc
    cmn x11, #1
    b.ne 14f
    cmp x26, x25
    b.hs 14f
    ldrb w12, [x24, x26]
    cmp w12, #'#'
    b.eq 14f
    mov x11, #0
    cbnz x26, 131f
    cmp w12, #'{'
    b.eq 130f
    cmp w12, #'['
    b.ne 131f
130: mov x11, #1
131: str x11, [sp, #184]
14: cmp x11, #1
    b.ne 15f
    mov x12, x26
    ldr x9, [sp, #192]
    ldr x10, [sp, #200]
141: cmp x12, x25
    b.hs 148f
    ldrb w13, [x24, x12]
    cbz x10, 143f
    cmp x10, #'"'
    b.ne 142f
    cmp w13, #'\\'
    b.ne 142f
    add x12, x12, #2
    b 141b
142: cmp w13, w10
    b.ne 147f
    cmp x10, #'\''
    b.ne 1421f
    add x14, x12, #1
    cmp x14, x25
    b.hs 1421f
    ldrb w15, [x24, x14]
    cmp w15, #'\''
    b.ne 1421f
    add x12, x12, #2
    b 141b
1421: mov x10, #0
    b 147f
143: cmp w13, #'"'
    b.eq 144f
    cmp w13, #'\''
    b.eq 144f
    cmp w13, #'#'
    b.ne 145f
    cbz x12, 148f
    sub x14, x12, #1
    ldrb w15, [x24, x14]
    cmp w15, #' '
    b.eq 148f
    cmp w15, #'\t'
    b.eq 148f
    b 147f
144: uxtw x10, w13
    b 147f
145: cmp w13, #'{'
    b.eq 1451f
    cmp w13, #'['
    b.ne 146f
1451: add x9, x9, #1
    b 147f
146: cmp w13, #'}'
    b.eq 1461f
    cmp w13, #']'
    b.ne 147f
1461: cbz x9, 147f
    sub x9, x9, #1
147: add x12, x12, #1
    b 141b
148: str x9, [sp, #192]
    str x10, [sp, #200]
15: cbnz x27, .yd_line

    // Empty line?
    cmp x26, x25
    b.hs .yd_line
    // Tab indentation error?
    ldrb w9, [x24, x26]
    cmp w9, #'\t'
    b.ne 2f
    add x27, x26, #1                // col
    ldr x9, [sp, #168]              // prev_plain_line
    cbz x9, 16f
    add x0, sp, #96
    ADDR x1, yd_tab_plain1
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x22
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x27
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_tab_plain2
    bl y_buf_push_c
    add x0, sp, #96
    ldr x1, [sp, #168]
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    ldr x1, [sp, #176]
    bl y_buf_push_u64
    b .yd_found
16: add x0, sp, #96
    ADDR x1, yd_tab_tok1
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x22
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x27
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_tab_tok2
    bl y_buf_push_c
    b .yd_found

2:  add x27, x24, x26               // content_p
    sub x28, x25, x26               // content_n
    ldrb w9, [x27]
    cmp w9, #'#'
    b.ne 21f
    str xzr, [sp, #168]
    b .yd_line
21: // --- / ... at indent 0
    cbnz x26, 22f
    mov x0, x27
    mov x1, x28
    ADDR x2, y_lit_docstart
    mov x3, #3
    bl s_starts_n
    cbnz x0, 211f
    mov x0, x27
    mov x1, x28
    ADDR x2, y_lit_docend
    mov x3, #3
    bl s_starts_n
    cbz x0, 22f
211: str xzr, [sp, #160]            // dup_check = 0
    str xzr, [sp, #168]
    b .yd_line

22: // Block sequence item? ("-" or "- " or "-\t")
    ldrb w9, [x27]
    cmp w9, #'-'
    b.ne 23f
    cmp x28, #1
    b.eq 221f
    ldrb w10, [x27, #1]
    cmp w10, #' '
    b.eq 221f
    cmp w10, #'\t'
    b.ne 23f
221: str xzr, [sp, #168]
    // Pop stack entries strictly deeper than indent (keep parent mapping key at <= indent)
    ldr x9, [sp, #232]
    add x10, sp, #288
222: cbz x9, 223f
    sub x11, x9, #1
    mov x12, #24
    madd x12, x11, x12, x10
    ldr x13, [x12]                  // entry.indent
    cmp x13, x26
    b.ls 223f
    mov x9, x11
    b 222b
223: str x9, [sp, #232]
    // Scan spaces after '-'
    mov x25, #1                     // val_rel
224: cmp x25, x28
    b.hs 225f
    ldrb w9, [x27, x25]
    cmp w9, #' '
    b.ne 225f
    add x25, x25, #1
    b 224b
225: add x0, x27, x25
    sub x1, x28, x25
    bl y_uncommented
    stp x0, x1, [sp, #256]
    // Bail out on nested sequence or sequence-of-mappings so we never misreport nested paths
    cbz x1, 229f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 226f
    cmp x1, #1
    b.eq .yd_none
    ldrb w10, [x0, #1]
    cmp w10, #' '
    b.eq .yd_none
    cmp w10, #'\t'
    b.eq .yd_none
226: bl y_find_colon_any
    tbz x0, #63, .yd_none
    ldp x0, x1, [sp, #256]
    add x2, sp, #240                // dec STR
    bl y_parse_int128_err_tok
    cbz x0, 229f
    str x0, [sp, #280]              // kind
    add x24, x26, x25
    add x24, x24, #1                // col = indent + val_rel + 1
    add x0, sp, #96
    add x1, sp, #288
    ldr x2, [sp, #232]
    mov x3, #1                      // has_idx = 1
    ldr x4, [sp, #224]              // seq_idx
    bl y_diag_push_path
    add x0, sp, #96
    ldr x1, [sp, #280]
    add x2, sp, #240
    mov x3, x22
    mov x4, x24
    bl y_diag_push_int_err
    b .yd_found
229: ldr x9, [sp, #224]
    add x9, x9, #1
    str x9, [sp, #224]
    b .yd_line

23: // Flow collection at line start?
    ldrb w9, [x27]
    cmp w9, #'{'
    b.eq 231f
    cmp w9, #'['
    b.ne 3f
231: str xzr, [sp, #168]
    b .yd_line

3:  // Block mapping line: find colon
    mov x0, x27
    mov x1, x28
    bl y_find_colon_any
    tbnz x0, #63, 39f
    mov x25, x0                     // colon pos c
    // Pop stack entries with entry.indent >= indent
    ldr x9, [sp, #232]
    add x10, sp, #288
301: cbz x9, 302f
    sub x11, x9, #1
    mov x12, #24
    madd x12, x11, x12, x10
    ldr x13, [x12]
    cmp x13, x26
    b.lo 302f
    mov x9, x11
    b 301b
302: str x9, [sp, #232]
    // Check raw_k = trimmed(content[0..c]) for int128 error
    mov x0, x27
    mov x1, x25
    bl s_strip_sp_tab
    add x2, sp, #240                // dec STR
    bl y_parse_int128_err_tok
    cbz x0, 305f
    str x0, [sp, #280]
    add x24, x26, #1                // col = indent + 1
    add x0, sp, #96
    add x1, sp, #288
    ldr x2, [sp, #232]              // parent depth (0 if indent==0)
    mov x3, #0
    mov x4, #0
    bl y_diag_push_path
    add x0, sp, #96
    ldr x1, [sp, #280]
    add x2, sp, #240
    mov x3, x22
    mov x4, x24
    bl y_diag_push_int_err
    b .yd_found

305: // Unquote key and push (indent, key) onto stack
    mov x0, x27
    mov x1, x25
    add x2, sp, #240                // key_name STR
    bl y_diag_unquote_key
    ldr x9, [sp, #232]
    cmp x9, #16
    b.hs .yd_none                   // too deeply nested -> don't guess
    add x10, sp, #288
    mov x11, #24
    madd x12, x9, x11, x10
    str x26, [x12]
    ldp x13, x14, [sp, #240]
    stp x13, x14, [x12, #8]
    add x9, x9, #1
    str x9, [sp, #232]
    str xzr, [sp, #224]             // seq_idx = 0

    // Scan value after colon
    add x9, x25, #1
    add x0, x27, x9                 // after_p
    sub x1, x28, x9                 // after_n
    mov x10, #0                     // ws
31: cmp x10, x1
    b.hs 32f
    ldrb w11, [x0, x10]
    cmp w11, #' '
    b.ne 32f
    add x10, x10, #1
    b 31b
32: add x11, x26, x25
    add x11, x11, #1
    add x11, x11, x10
    add x11, x11, #1                // val_col (1-based)
    str x11, [sp, #272]
    add x0, x0, x10
    sub x1, x1, x10
    bl y_uncommented
    stp x0, x1, [sp, #256]          // val_tok
    cbz x1, 35f
    ldrb w9, [x0]
    cmp w9, #'|'
    b.eq 321f
    cmp w9, #'>'
    b.ne 322f
321: mov x10, #1
    str x10, [sp, #208]             // in_block = 1
    str x26, [sp, #216]             // block_parent = indent
    b 35f
322: cmp w9, #'['
    b.ne 33f
    sub x10, x1, #1
    ldrb w11, [x0, x10]
    cmp w11, #']'
    b.ne 35f
    // Flow sequence `[...]`: scan comma-separated elements
    str xzr, [sp, #168]
    add x24, x0, #1                 // inner_p
    sub x25, x1, #2                 // inner_n
    mov x27, #0                     // elem_start
    mov x28, #0                     // eidx
    mov x12, #0                     // j
    mov w13, #0                     // quote
323: cmp x12, x25
    b.hi 36f
    cmp x12, x25
    b.eq 325f
    ldrb w14, [x24, x12]
    cbz w13, 3231f
    cmp w13, #'"'
    b.ne 3230f
    cmp w14, #'\\'
    b.ne 3230f
    add x12, x12, #2
    b 323b
3230: cmp w14, w13
    b.ne 324f
    mov w13, #0
    b 324f
3231: cmp w14, #'"'
    b.eq 3232f
    cmp w14, #'\''
    b.ne 3233f
3232: mov w13, w14
    b 324f
3233: cmp w14, #'['
    b.eq .yd_none                   // nested flow -> bail out safely
    cmp w14, #'{'
    b.eq .yd_none
    cmp w14, #','
    b.eq 325f
324: add x12, x12, #1
    b 323b
325: // Element inner[elem_start..j]
    str x12, [sp, #280]
    add x0, x24, x27                // raw_e_p
    sub x1, x12, x27                // raw_e_n
    mov x9, #0                      // lead spaces
3251: cmp x9, x1
    b.hs 3252f
    ldrb w10, [x0, x9]
    cmp w10, #' '
    b.ne 3252f
    add x9, x9, #1
    b 3251b
3252: str x9, [sp, #256]            // save lead
    bl s_strip_sp_tab
    add x2, sp, #240                // dec STR
    bl y_parse_int128_err_tok
    cbz x0, 326f
    str x0, [sp, #264]              // kind
    ldr x9, [sp, #272]              // val_col
    add x9, x9, #1
    add x9, x9, x27                 // + elem_start
    ldr x10, [sp, #256]             // + lead
    add x27, x9, x10                // ecol
    add x0, sp, #96
    add x1, sp, #288
    ldr x2, [sp, #232]
    mov x3, #1
    mov x4, x28                     // eidx
    bl y_diag_push_path
    add x0, sp, #96
    ldr x1, [sp, #264]
    add x2, sp, #240
    mov x3, x22
    mov x4, x27
    bl y_diag_push_int_err
    b .yd_found
326: ldr x12, [sp, #280]
    add x28, x28, #1
    add x27, x12, #1
    add x12, x12, #1
    mov w13, #0
    b 323b

33: cmp w9, #'"'
    b.eq 35f
    cmp w9, #'\''
    b.eq 35f
    cmp w9, #'{'
    b.eq 35f
    // Nested colon in plain value?
    bl y_find_colon_any
    tbnz x0, #63, 335f
    ldr x11, [sp, #272]
    add x25, x11, x0                // col2
    add x0, sp, #96
    ADDR x1, yd_mapval1
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x22
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x25
    bl y_buf_push_u64
    b .yd_found
335: // Check plain value for int128 error
    ldp x0, x1, [sp, #256]
    add x2, sp, #240                // dec STR
    bl y_parse_int128_err_tok
    cbz x0, 34f
    str x0, [sp, #280]
    add x0, sp, #96
    add x1, sp, #288
    ldr x2, [sp, #232]
    mov x3, #0
    mov x4, #0
    bl y_diag_push_path
    add x0, sp, #96
    ldr x1, [sp, #280]
    add x2, sp, #240
    mov x3, x22
    ldr x4, [sp, #272]              // val_col
    bl y_diag_push_int_err
    b .yd_found
34: str x22, [sp, #168]             // prev_plain_line
    ldr x9, [sp, #272]
    str x9, [sp, #176]              // prev_plain_col
    b 36f
35: str xzr, [sp, #168]
36: // Duplicate top-level key check (indent == 0 && dup_check)
    cbnz x26, .yd_line
    ldr x9, [sp, #160]
    cbz x9, .yd_line
    // Key is at stack[0].key (sp + 288 + 8)
    ldp x0, x1, [sp, #296]
    bl y_is_plain_str_key
    cbz x0, 38f
    ldp x24, x25, [sp, #128]        // seen_top ptr, len
    mov x26, #0
37: cmp x26, x25
    b.hs 375f
    add x9, x24, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #296]
    bl s_memeq
    cbz x0, 371f
    add x0, sp, #96
    ADDR x1, yd_dupkey1
    bl y_buf_push_c
    add x0, sp, #96
    ldp x1, x2, [sp, #296]
    bl y_buf_push
    add x0, sp, #96
    mov w1, #'"'
    bl y_buf_push_b
    b .yd_found
371: add x26, x26, #1
    b 37b
375: add x0, sp, #128
    mov x1, #16
    bl y_vec_push
    ldp x9, x10, [sp, #296]
    stp x9, x10, [x0]
    b .yd_line
38: str xzr, [sp, #160]
    b .yd_line
39: str xzr, [sp, #168]
    b .yd_line

.yd_flow_eof:
    // Brackets and quotes that aren't closed, as libyaml reads them. Where it may stop for another reason, there is no answer
    ldr x19, [sp, #120]             // orig_p
    ldr x20, [sp, #152]             // orig_n
    mov x22, #1                     // line
    mov x23, #1                     // column, in characters
    mov x24, #0                     // i
    mov x25, #0                     // open brackets
    mov x26, #0                     // 0 outside, 1 in a comment, 2 in '..', 3 in ".."
    mov x27, #1                     // 1 behind a blank or at the start of a line
    mov x28, #YDT_LINE              // what stands before
    NUMBER x0, (YDF_DEPTH * 32)
    bl SYM(arena_alloc)
    str x0, [sp, #120]              // {line, column, sign, 1 if a colon was in this entry} of each open bracket
    str x22, [sp, #152]             // the line where the last word began
.ydf_loop:
    cmp x24, x20
    b.hs .ydf_done
    ldrb w9, [x19, x24]
    and w10, w9, #0xC0
    cmp w10, #0x80
    cset x10, eq
    sub x23, x23, x10
    cmp w9, #'\n'
    b.eq .ydf_newline
    cmp x26, #1
    b.eq .ydf_next
    b.hi .ydf_quoted
    cmp w9, #' '
    b.eq .ydf_blank
    cmp w9, #'\t'
    b.eq .ydf_blank
    cmp w9, #'\r'
    b.eq .ydf_blank
    cmp w9, #'#'
    b.ne 1f
    cbz x27, 1f
    mov x26, #1
    b .ydf_next
1:  mov x27, #0
    add x10, x24, #1                // x11 = 1 if a word ends behind this sign
    mov x11, #1
    cmp x10, x20
    b.hs 3f
    ldrb w12, [x19, x10]
    cmp w12, #' '
    b.ls 3f
    mov x11, #0
    cbz x25, 3f
    ADDR x13, yd_flow_signs
2:  ldrb w14, [x13], #1
    cbz w14, 3f
    cmp w14, w12
    b.ne 2b
    mov x11, #1
3:  cbz x25, .ydf_block

    // Inside of brackets
    cmp w9, #','
    b.eq .ydf_comma
    cmp w9, #']'
    b.eq .ydf_close
    cmp w9, #'}'
    b.eq .ydf_close
    cmp w9, #':'
    b.ne 4f
    cmp x28, #YDT_DONE
    b.eq .ydf_colon
    cbnz x11, .ydf_colon
4:  cmp x28, #YDT_DONE
    b.eq .ydf_err_here
    cmp w9, #'['
    b.eq 5f
    cmp w9, #'{'
    b.ne 6f
5:  cmp x28, #YDT_WORD
    b.eq .ydf_err_here
    b .ydf_open
6:  cmp x28, #YDT_WORD
    b.eq .ydf_next
    b .ydf_begins

.ydf_block:
    cmp x28, #YDT_DONE
    b.ne 1f
    cmp w9, #':'
    b.ne .yd_none
    cbz x11, .yd_none
    mov x28, #YDT_VALUE
    b .ydf_next
1:  cmp x28, #YDT_WORD
    b.ne 2f
    cmp w9, #':'
    b.ne .ydf_next
    cbz x11, .ydf_next
    mov x28, #YDT_VALUE
    b .ydf_next
2:  cmp w9, #'['
    b.eq .ydf_open
    cmp w9, #'{'
    b.eq .ydf_open
    cmp w9, #'-'
    b.eq 3f
    cmp w9, #'?'
    b.ne .ydf_begins
3:  cbz x11, .ydf_begins
    mov x28, #YDT_VALUE
    b .ydf_next

.ydf_begins:                        // a word
    str x22, [sp, #152]
    cmp w9, #'\''
    b.eq 3f
    cmp w9, #'"'
    b.eq 4f
    ADDR x13, yd_flow_unsure
1:  ldrb w14, [x13], #1
    cbz w14, 2f
    cmp w14, w9
    b.ne 1b
    b .yd_none
2:  mov x28, #YDT_WORD
    cbz x11, .ydf_next
    cmp w9, #'-'
    b.eq .yd_none
    cmp w9, #'?'
    b.eq .yd_none
    cmp w9, #':'
    b.eq .yd_none
    b .ydf_next
3:  mov x26, #2
    b 5f
4:  mov x26, #3
5:  stp x22, x23, [sp, #160]        // where the quotes began
    b .ydf_next

.ydf_open:
    cmp x25, #YDF_DEPTH
    b.hs .yd_none
    ldr x10, [sp, #120]
    add x10, x10, x25, lsl #5
    stp x22, x23, [x10]
    stp x9, xzr, [x10, #16]
    add x25, x25, #1
    mov x28, #YDT_WANTS
    b .ydf_next

.ydf_comma:
    cmp x28, #YDT_WANTS
    b.eq .ydf_node_here
    ldr x10, [sp, #120]
    bl ydf_top
    str xzr, [x10, #24]
    mov x28, #YDT_WANTS
    b .ydf_next

.ydf_colon:
    cmp x28, #YDT_WANTS
    b.eq .yd_none
    cmp x28, #YDT_VALUE
    b.eq .yd_none
    ldr x10, [sp, #120]
    bl ydf_top
    ldr x11, [x10, #24]
    cbnz x11, .ydf_err_here         // a second one in this entry
    ldr x11, [sp, #152]
    cmp x11, x22
    b.ne .ydf_err_here              // a key has to stand on one line
    mov x11, #1
    str x11, [x10, #24]
    mov x28, #YDT_VALUE
    b .ydf_next

.ydf_close:
    ldr x10, [sp, #120]
    bl ydf_top
    ldr x11, [x10, #16]
    add x11, x11, #2                // '[' + 2 is ']', and '{' + 2 is '}'
    cmp x11, x9
    b.ne .ydf_stops
    ldr x11, [x10]
    str x11, [sp, #152]
    sub x25, x25, #1
    mov x28, #YDT_DONE
    b .ydf_next

.ydf_quoted:
    add x10, x24, #1
    cmp x26, #3
    b.eq 2f
    cmp w9, #'\''
    b.ne .ydf_next
    cmp x10, x20
    b.hs 1f
    ldrb w11, [x19, x10]
    cmp w11, #'\''
    b.eq 3f
1:  mov x26, #0
    mov x27, #0
    mov x28, #YDT_DONE
    b .ydf_next
2:  cmp w9, #'"'
    b.eq 1b
    cmp w9, #'\\'
    b.ne .ydf_next
    cmp x10, x20
    b.hs .ydf_next
    ldrb w11, [x19, x10]
    cmp w11, #'\n'
    b.eq .ydf_next
3:  add x23, x23, #1
    add x24, x24, #1
    b .ydf_next

.ydf_newline:
    add x22, x22, #1
    mov x23, #1
    add x24, x24, #1
    mov x27, #1
    cmp x26, #2
    b.hs 1f
    mov x26, #0
    cmp x25, #0
    csel x28, xzr, x28, eq
1:  // The marks between documents end everything
    add x10, x24, #3
    cmp x10, x20
    b.hi .ydf_loop
    ldrh w11, [x19, x24]
    add x12, x19, x24
    ldrb w12, [x12, #2]
    orr w11, w11, w12, lsl #16
    NUMBER w12, 0x2D2D2D
    cmp w11, w12
    b.eq .yd_none
    NUMBER w12, 0x2E2E2E
    cmp w11, w12
    b.eq .yd_none
    b .ydf_loop

.ydf_blank:
    mov x27, #1
.ydf_next:
    add x23, x23, #1
    add x24, x24, #1
    b .ydf_loop

.ydf_done:
    cmp x26, #2
    b.lo 1f
    ADDR x1, yd_quote1
    ADDR x24, yd_quote2
    ldp x25, x26, [sp, #160]
    b .ydf_say
1:  cbz x25, .yd_none
    cmp x23, #1                     // libyaml ends the last line itself
    b.ls .ydf_stops
    add x22, x22, #1
    mov x23, #1

.ydf_stops:                         // x22, x23: where it stops. Behind a bracket, a comma or a colon it wants a value, and else a comma or the end
    cmp x28, #YDT_WANTS
    b.eq .ydf_node_here
    cmp x28, #YDT_VALUE
    b.eq .ydf_node_here
.ydf_err_here:
    ldr x10, [sp, #120]
    bl ydf_top
    ldp x25, x26, [x10]
    ldr x11, [x10, #16]
    ADDR x1, yd_map1
    ADDR x24, yd_map2
    cmp x11, #'['
    b.ne .ydf_say
    ADDR x1, yd_seq1
    ADDR x24, yd_seq2
    b .ydf_say
.ydf_node_here:
    ADDR x1, yd_flow1
    ADDR x24, yd_flow2
    mov x25, #1
    mov x26, #1
.ydf_say:                           // x1 "what at line ", x22, x23, x24 ", while ..", x25, x26 where that began: br leaves it out at the very start
    add x0, sp, #96
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x22
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x23
    bl y_buf_push_u64
    add x0, sp, #96
    mov x1, x24
    bl y_buf_push_c
    cmp x25, #1
    ccmp x26, #1, #0, eq
    b.eq .yd_found
    cmp x25, x22
    ccmp x26, x23, #0, eq
    b.eq .yd_found
    add x0, sp, #96
    ADDR x1, yd_at_line
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x25
    bl y_buf_push_u64
    add x0, sp, #96
    ADDR x1, yd_col
    bl y_buf_push_c
    add x0, sp, #96
    mov x1, x26
    bl y_buf_push_u64

.yd_found:
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x21]
    mov x0, #1
    b .yd_ret
.yd_none:
    mov x0, #0
.yd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #672
    ret
END(yaml_diagnose_error)

// ============================================================================
// Component 7: Exported setup_* getters (api.h)
// ============================================================================

// int64_t setup_config_get(const char *key, STR *out): 1 if found in startup or runtime, else 0
FN(setup_config_get)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out STR*
    mov x20, x0                     // key C str
    bl s_c_len
    mov x1, x0
    mov x0, x20
    mov w2, #'-'
    mov w3, #'_'
    add x4, sp, #32                 // canon STR
    bl s_key_norm_buf
    cbz x0, 8f
    ADDR x0, SYM(g_setup_cfg)
    ldr x1, [sp, #32]
    mov x2, x19
    bl s_cfg_find_vec
    cbnz x0, 9f
    ADDR x0, SYM(g_setup_cfg)
    add x0, x0, #SC_RUN_P
    ldr x1, [sp, #32]
    mov x2, x19
    bl s_cfg_find_vec
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(setup_config_get)

// int64_t setup_external_projects(void): 1 if the configuration names the folder of another project (external_projects.NAME)
FN(setup_external_projects)
    ADDR x0, SYM(g_setup_cfg)
    mov w9, #2                      // the values of the start, and the others
1:  ldp x1, x2, [x0, #YV_PTR]
2:  cbz x2, 5f
    ldp x3, x4, [x1, #YKV_KEY_P]
    add x1, x1, #YKV_SIZE
    sub x2, x2, #1
    cmp x4, #18
    b.lo 2b
    ADDR x5, sp_ext_proj
    mov x6, #0
3:  ldrb w7, [x3, x6]
    ldrb w8, [x5, x6]
    cmp w7, #'_'
    mov w10, #'-'
    csel w7, w10, w7, eq
    cmp w7, w8
    b.ne 2b
    add x6, x6, #1
    cmp x6, #18
    b.lo 3b
    mov x0, #1
    ret
5:  add x0, x0, #SC_RUN_P
    subs w9, w9, #1
    b.ne 1b
    mov x0, #0
    ret
END(setup_external_projects)

// int64_t setup_asks_others(const SET *set): 1 if `br` would ask another project's tracker, after an import there if that one is old:
// a link leads out of this tracker, and the folder of a project is known
FN(setup_asks_others)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    bl SYM(setup_external_projects)
    cbz x0, 9f
    ldp x19, x20, [x19, #S_ISSUES]
1:  cbz x20, 8f
    ldr x21, [x19, #I_DEPS]
    ldr w22, [x19, #I_NDEPS]
2:  cbz w22, 3f
    ldp x0, x1, [x21, #D_TARGET]
    bl SYM(id_is_external)
    cbnz x0, 9f
    add x21, x21, #DEP_SIZE
    sub w22, w22, #1
    b 2b
3:  add x19, x19, #ISSUE_SIZE
    sub x20, x20, #1
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(setup_asks_others)

FN(setup_no_db)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_DB]
    ret
END(setup_no_db)

FN(setup_no_auto_import)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_AUTO_IMPORT]
    ret
END(setup_no_auto_import)

// void setup_leave_import(void): from now on as with --no-auto-import (autosync.S)
FN(setup_leave_import)
    ADDR x1, SYM(g_setup_cfg)
    mov w0, #1
    strb w0, [x1, #SC_NO_AUTO_IMPORT]
    ret
END(setup_leave_import)

FN(setup_no_auto_flush)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_NO_AUTO_FLUSH]
    ret
END(setup_no_auto_flush)

FN(setup_history_enabled)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HISTORY_ENABLED]
    ret
END(setup_history_enabled)

FN(setup_lock_timeout)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w2, [x1, #SC_HAS_LOCK_TIMEOUT]
    cbz w2, 1f
    ldr x2, [x1, #SC_LOCK_TIMEOUT]
    str x2, [x0]
    mov x0, #1
    ret
1:  mov x0, #0
    ret
END(setup_lock_timeout)

FN(setup_actor)
    ADDR x1, SYM(g_setup_cfg)
    ldp x2, x3, [x1, #SC_ACTOR_P]
    cbz x2, 1f
    stp x2, x3, [x0]
    mov x0, #1
    ret
1:  stp xzr, xzr, [x0]
    mov x0, #0
    ret
END(setup_actor)

FN(setup_display_color)
    ADDR x1, SYM(g_setup_cfg)
    ldrsb x0, [x1, #SC_DISPLAY_COLOR]
    ret
END(setup_display_color)

FN(setup_retention_days)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w2, [x1, #SC_HAS_RETENTION]
    cbz w2, 1f
    ldr x2, [x1, #SC_RETENTION_DAYS]
    str x2, [x0]
    mov x0, #1
    ret
1:  mov x0, #0
    ret
END(setup_retention_days)

FN(setup_inherited_enabled)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_INHERITED_ENABLED]
    ret
END(setup_inherited_enabled)

FN(setup_prefix_unusable)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_PREFIX_UNUSABLE]
    ret
END(setup_prefix_unusable)

FN(setup_has_configured_prefix)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HAS_CONFIGURED_PFX]
    ret
END(setup_has_configured_prefix)

FN(setup_db_place)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_DB_PLACE]
    ret
END(setup_db_place)

// uint64_t setup_source(STR *out): the tracker's folder as it was found, before redirects and with its links. 1 if --db or a variable names it:
// then it's spelled as there. 0 if it was found on the way up from this folder
FN(setup_source)
    ADDR x1, SYM(g_setup_cfg)
    ldp x2, x3, [x1, #SC_SOURCE_P]
    stp x2, x3, [x0]
    ldrb w0, [x1, #SC_SOURCE_NAMED]
    ret
END(setup_source)

FN(setup_has_cli_db)
    ADDR x1, SYM(g_setup_cfg)
    ldrb w0, [x1, #SC_HAS_CLI_DB]
    ret
END(setup_has_cli_db)

// s_has_git_comp(x0 = p, x1 = n): 1 if any '/'-separated component is ".git", else 0 (leaf)
.p2align 2
s_has_git_comp:
    add x2, x0, x1
1:  cmp x0, x2
    b.hs 8f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.ne 2f
    add x0, x0, #1
    b 1b
2:  mov x3, x0                      // comp start
3:  cmp x0, x2
    b.hs 4f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.eq 4f
    add x0, x0, #1
    b 3b
4:  sub x4, x0, x3
    cmp x4, #4
    b.ne 1b
    ldrb w9, [x3, #0]
    cmp w9, #'.'
    b.ne 1b
    ldrb w9, [x3, #1]
    cmp w9, #'g'
    b.ne 1b
    ldrb w9, [x3, #2]
    cmp w9, #'i'
    b.ne 1b
    ldrb w9, [x3, #3]
    cmp w9, #'t'
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ============================================================================
// Read-only data & tables
// ============================================================================

RODATA
str_empty_lit:          .asciz ""
str_dot:                .asciz "."
str_dotdot:             .asciz ".."
str_beads:              .asciz ".beads"
str_under_beads:        .asciz "_beads"
str_git:                .asciz ".git"
str_gitdir_pfx:         .asciz "gitdir:"
str_commondir:          .asciz "commondir"
str_worktrees:          .asciz "worktrees"
str_redirect:           .asciz "redirect"
str_town:               .asciz "mayor/town.json"
str_policy_yaml:        .asciz "policy.yaml"
str_routes_jsonl:       .asciz "routes.jsonl"
str_metadata_json:      .asciz "metadata.json"
str_config_yaml:        .asciz "config.yaml"
str_default_pfx:        .asciz "br"
str_term_dumb:          .asciz "dumb"
str_home_legacy:        .asciz ".beads/config.yaml"
str_home_beads:         .asciz ".config/beads/config.yaml"
str_home_bd:            .asciz ".config/bd/config.yaml"

yaml_signs:             .asciz "-?:,[]{}#&*!|>'\"%@`"
y_lit_docstart:         .asciz "---"
y_lit_docend:           .asciz "..."
y_lit_true:             .asciz "true"
y_lit_false:            .asciz "false"
y_lit_inf1:             .asciz ".inf"
y_lit_inf2:             .asciz ".Inf"
y_lit_inf3:             .asciz ".INF"
y_lit_ninf:             .asciz "-.inf"
y_lit_nan1:             .asciz ".nan"
y_lit_nan2:             .asciz ".NaN"
y_lit_nan3:             .asciz ".NAN"
y_tag_str:              .asciz "!!str"
y_tag_null:             .asciz "!!null"
y_tag_bool:             .asciz "!!bool"
y_tag_int:              .asciz "!!int"
y_tag_float:            .asciz "!!float"

mkey_database:          .asciz "database"
mkey_jsonl:             .asciz "jsonl_export"
mkey_backend:           .asciz "backend"
mkey_retention:         .asciz "deletions_retention_days"
mval_beads_db:          .asciz "beads.db"
mval_issues_jsonl:      .asciz "issues.jsonl"
mval_beads_jsonl:       .asciz "beads.jsonl"
lit_null:               .asciz "null"

ckey_issue_prefix:      .asciz "issue_prefix"
ckey_prefix:            .asciz "prefix"
ckey_inherited_context: .asciz "inherited_context"
ckey_enabled:           .asciz "enabled"
ck_no_db:               .asciz "no_db"
ck_no_dot_db:           .asciz "no.db"
ck_sync_ai:             .asciz "sync.auto_import"
ck_sync_a_dot_i:        .asciz "sync.auto.import"
ck_no_ai:               .asciz "no_auto_import"
ck_no_a_dot_i:          .asciz "no.auto.import"
ck_sync_af:             .asciz "sync.auto_flush"
ck_sync_a_dot_f:        .asciz "sync.auto.flush"
ck_no_af:               .asciz "no_auto_flush"
ck_no_a_dot_f:          .asciz "no.auto.flush"
ck_sync_he:             .asciz "sync.history_enabled"
ck_sync_h_dot_e:        .asciz "sync.history.enabled"
ck_no_hist:             .asciz "no_history"
ck_no_dot_hist:         .asciz "no.history"
ck_lock_timeout:        .asciz "lock_timeout"
ck_actor:               .asciz "actor"
ck_db:                  .asciz "db"
ck_disp_dot_col:        .asciz "display.color"
ck_disp_col:            .asciz "display_color"

env_bd:                 .asciz "BD_"
env_fsqlite:            .asciz "FSQLITE_"
env_fsqlite_db:         .asciz "FSQLITE_TRUSTED_UNIX_DATABASE="
env_fsqlite_gid:        .asciz "FSQLITE_TRUSTED_UNIX_GID="
env_home:               .asciz "HOME="
env_beads_dir:          .asciz "BEADS_DIR="
env_bd_db:              .asciz "BD_DB="
env_bd_database:        .asciz "BD_DATABASE="
env_beads_db:           .asciz "BEADS_DB="
env_beads_jsonl:        .asciz "BEADS_JSONL="
env_beads_cache:        .asciz "BEADS_CACHE_DIR="
env_br_fmt:             .asciz "BR_OUTPUT_FORMAT="
env_toon_fmt:           .asciz "TOON_DEFAULT_FORMAT="
env_br_inh:             .asciz "BR_INHERITED_CONTEXT="
env_br_fastopen:        .asciz "BR_DISABLE_READ_ONLY_FAST_OPEN="
env_br_scache:          .asciz "BR_STARTUP_CACHE="
env_no_color:           .asciz "NO_COLOR="
env_term:               .asciz "TERM="

env_a_flush:            .asciz "BEADS_FLUSH_DEBOUNCE="
key_a_flush:            .asciz "flush-debounce"
env_a_ident:            .asciz "BEADS_IDENTITY="
key_a_ident:            .asciz "identity"
env_a_remote:           .asciz "BEADS_REMOTE_SYNC_INTERVAL="
key_a_remote:           .asciz "remote-sync-interval"
env_a_daemon:           .asciz "BEADS_AUTO_START_DAEMON="
key_a_daemon:           .asciz "no-daemon"

sp_git:                 .asciz "git."
sp_routing:             .asciz "routing."
sp_validation:          .asciz "validation."
sp_directory:           .asciz "directory."
sp_sync:                .asciz "sync."
sp_display:             .asciz "display."
sp_ext_proj:            .asciz "external-projects."

se_no_db:               .asciz "no-db"
se_no_daemon:           .asciz "no-daemon"
se_no_af:               .asciz "no-auto-flush"
se_no_ai:               .asciz "no-auto-import"
se_no_hist:             .asciz "no-history"
se_json:                .asciz "json"
se_db:                  .asciz "db"
se_actor:               .asciz "actor"
se_identity:            .asciz "identity"
se_flush_deb:           .asciz "flush-debounce"
se_lock_to:             .asciz "lock-timeout"
se_rem_sync:            .asciz "remote-sync-interval"
se_no_git:              .asciz "no-git-ops"
se_no_push:             .asciz "no-push"
se_sync_br:             .asciz "sync-branch"
se_sync_dot_br:         .asciz "sync.branch"
se_ext_proj:            .asciz "external-projects"
se_hier_max:            .asciz "hierarchy.max-depth"

exj_1:                  .asciz "beads.base.jsonl"
exj_2:                  .asciz "deletions.jsonl"
exj_3:                  .asciz "interactions.jsonl"
exj_4:                  .asciz "routes.jsonl"
exj_5:                  .asciz "last-touched"
exj_6:                  .asciz "beads.left.jsonl"
exj_7:                  .asciz "beads.right.jsonl"
exj_8:                  .asciz "merge-artifacts.jsonl"

name_journal:           .asciz "-journal"
name_wal:               .asciz "-wal"
name_shm:               .asciz "-shm"
name_wal_cert:          .asciz "-wal-cert"
name_wal_cert_head:     .asciz "-wal-cert-head"
name_ns_gate:           .asciz "-fsqlite-ns-gate"
name_ns_use:            .asciz "-fsqlite-ns-use"
name_mig_state:         .asciz ".fsqlite-migration-state"
name_trans_suf:         .asciz ".transition.lock"
name_recovery:          .asciz ".br_recovery"
name_br:                .asciz ".br-"
name_br_db_write:       .asciz ".br-db-write-"
name_br_openers:        .asciz ".br-db-openers-"
name_write_lock:        .asciz ".write.lock"
s_sqlite_magic:         .ascii "SQLite format 3\0"
opt_s_status:           .asciz "--status"
opt_s_flush:            .asciz "--flush-only"
opt_s_import:           .asciz "--import-only"
opt_s_rename_pfx:       .asciz "--rename-prefix"
opt_s_merge:            .asciz "--merge"
opt_s_reconcile:        .asciz "--reconcile"
opt_s_rec_add:          .asciz "--reconcile-additive"
opt_s_dry_run:          .asciz "--dry-run"
opt_s_witness:          .asciz "--witness"
opt_s_mig_src:          .asciz "--migrate-source-repo-path"
TEXT_LIT err_redir_not_beads, "Redirect target must be a .beads or _beads directory: "
TEXT_LIT err_redir_gone, "Redirect target not found: "
TEXT_LIT err_redir_long, "Redirect file exceeds maximum size of 4096 bytes: "
TEXT_LIT err_redir_loop, "Redirect loop detected: "
TEXT_LIT err_outside_beads, " is outside .beads; pass --allow-external-jsonl to authorize it"
TEXT_LIT su_ext_now_pre, "Cannot resolve the project .beads directory for database override '"
TEXT_LIT su_ext_now_suf, "'; run from the target workspace or set BEADS_DIR"
TEXT_LIT su_ext_now_msg, ": Beads not initialized: run 'br init' first"
TEXT_LIT su_ext_now_hint, "Run: br init"
su_code_not_init: .asciz "NOT_INITIALIZED"
TEXT_LIT su_who_db, "database override '"
TEXT_LIT su_who_end, "'"
TEXT_LIT su_who_dir, "BEADS_DIR"
TEXT_LIT su_not_there, " not found or not a .beads directory: "
TEXT_LIT su_is_invalid, " is invalid"
TEXT_LIT su_config_error, ": Configuration error: "
TEXT_LIT su_hid_nonreg, "schema migration family member is not a regular file: "
su_wrapper: .asciz "wrapper_context"
su_code_config: .asciz "CONFIG_ERROR"
TEXT_LIT err_pfx_pre,         "issue_prefix "
TEXT_LIT err_pfx_suf,         " contains no usable ASCII letters, digits, or separators"
TEXT_LIT err_path_pre,        "Path '"
TEXT_LIT err_path_reg,        "' must be a regular file"
TEXT_LIT err_sym_pre,         "Symlink '"
TEXT_LIT err_sym_mid,         "' points outside beads directory to '"
TEXT_LIT err_sym_sync_pre,    "Refusing to use JSONL path through symlink escaping .beads: "
TEXT_LIT err_db_par_pre,      "Could not canonicalize database lock authority parent for "
TEXT_LIT err_jsonl_trav_pre,  "Could not securely traverse JSONL source "
TEXT_LIT err_jsonl_leaf_pre,  "JSONL source leaf for "
TEXT_LIT err_leaf_sym,        " must not be a symlink"
TEXT_LIT err_colon_sp,        ": "
TEXT_LIT s_desc_mid,          " sha256="
s_role_db_auth:               .asciz "database-authority"
s_role_ext_path:              .asciz "external-path"
TEXT_LIT err_sym_arrow,       " -> "
err_squote:             .asciz "'"
yd_colon_sp:            .asciz ": "
yd_col:                 .asciz " column "
yd_int_pre:             .asciz "invalid type: integer `"
yd_int_u128:            .asciz "` as u128, expected any YAML value at line "
yd_int_i128:            .asciz "` as i128, expected any YAML value at line "
yd_mapval1:             .asciz "mapping values are not allowed in this context at line "
yd_tab_plain1:          .asciz "found a tab character that violates indentation at line "
yd_tab_plain2:          .asciz ", while scanning a plain scalar at line "
yd_tab_tok1:            .asciz "found character that cannot start any token at line "
yd_tab_tok2:            .asciz ", while scanning for the next token"
yd_dupkey1:             .asciz "duplicate entry with key \""
yd_flow1:               .asciz "did not find expected node content at line "
yd_flow2:               .asciz ", while parsing a flow node"
yd_seq1:                .asciz "did not find expected ',' or ']' at line "
yd_map1:                .asciz "did not find expected ',' or '}' at line "
yd_seq2:                .asciz ", while parsing a flow sequence"
yd_map2:                .asciz ", while parsing a flow mapping"
yd_quote1:              .asciz "found unexpected end of stream at line "
yd_quote2:              .asciz ", while scanning a quoted scalar"
yd_at_line:             .asciz " at line "
yd_flow_signs:          .asciz ",[]{}"
yd_flow_unsure:         .asciz "&*!|>%@`"

RELRO
.p2align 3
startup_prefixes:
    .quad sp_git
    .quad sp_routing
    .quad sp_validation
    .quad sp_directory
    .quad sp_sync
    .quad sp_display
    .quad sp_ext_proj
    .quad 0

startup_exact:
    .quad se_no_db
    .quad se_no_daemon
    .quad se_no_af
    .quad se_no_ai
    .quad se_no_hist
    .quad se_json
    .quad se_db
    .quad se_actor
    .quad se_identity
    .quad se_flush_deb
    .quad se_lock_to
    .quad se_rem_sync
    .quad se_no_git
    .quad se_no_push
    .quad se_sync_br
    .quad se_sync_dot_br
    .quad se_ext_proj
    .quad se_hier_max
    .quad 0

beads_env_aliases:
    .quad env_a_flush, key_a_flush
    .quad env_a_ident, key_a_ident
    .quad env_a_remote, key_a_remote
    .quad env_a_daemon, key_a_daemon
    .quad 0, 0

excluded_jsonl_names:
    .quad exj_1
    .quad exj_2
    .quad exj_3
    .quad exj_4
    .quad exj_5
    .quad exj_6
    .quad exj_7
    .quad exj_8
    .quad 0

NOTE_STACK
