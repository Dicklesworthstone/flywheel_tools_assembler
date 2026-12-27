// line.S (arm64): clap 4.6.7 command-line parser driven by the single generated table in include/line.h.
// Covers all 102 commands (1,837 options from br-0.7.6-help.json), global options before/between/after commands,
// --opt=val, -n5/-n=5/-n 5, bundled short flags, --, repeatable options, value parsers with bounds,
// conflicts, static and dynamic requires, aliases, and subcommands.
#include "asm.h"
#include "layout.h"
#define LINE_DEFINE_TABLES
#include "line.h"
#include "sysdef.h"

// Static parsed state for the current process (re-zeroed on every line_read call)
#define GL_STATUS      0    // u64: 0=err/none, 1=OK, 2=VERSION_FLAG, 3=HELP, 4=HELP_SHORT
#define GL_CMD_ID      8    // u64: 0..101, or CMD_HELP / CMD_HELP_SHORT / CMD_VERSION_FLAG
#define GL_FIRST_IDX   16   // u64: argv index of top-level command word (or --version/-V)
#define GL_ROOT_FLAGS  24   // u64: F_* from root frame only
#define GL_ALL_FLAGS   32   // u64: F_* from all frames (including --robot, --format json)
#define GL_LINE        40   // LINE (32 bytes): L_NWORDS, L_NOPTIONS, L_WORDS, L_OPTIONS
#define GL_SIZE        80

#define GLS_NONE       0
#define GLS_OK         1
#define GLS_VERSION    2
#define GLS_HELP       3
#define GLS_HELP_SHORT 4

// Per-command-level parse frame (allocated in arena during line_read, max depth 4)
#define MAX_FRAMES     4
#define FR_CMD_ID      0    // u64 (0..101)
#define FR_HAS_SUBCMD  8    // u32 (0 or 1)
#define FR_NUSED       12   // u32 (count in FR_USED)
#define FR_USED        16   // u16* array (capacity 256 u16s = 512 bytes)
#define FR_WORDS       24   // const char **
#define FR_NWORDS      32   // u32
#define FR_NGIVEN      36   // u32
#define FR_GIVEN       40   // pairs of (u64 slot, const char *val)
#define FR_PEND_KIND   48   // u32: 0=None, 1=Opt, 2=Pos
#define FR_PEND_DONE   52   // u32: Opt: 0=waiting, 1=done; Pos: 0=single, 1=multi
#define FR_PEND_OPT    56   // const OPT_ROW* (Opt) or pos_idx (Pos)
#define FR_PEND_VALS   64   // const char **
#define FR_PEND_NVALS  72   // u32
#define FR_FLAGS       80   // u64: F_* on this frame
#define FR_SIZE        96

#define PEND_NONE      0
#define PEND_OPT       1
#define PEND_POS       2

BSS_SYM(g_line, GL_SIZE, 4)

TEXT

// ---- String and UTF-8 helpers ----

// l_strlen(x0 = C string) -> x0 = byte length (does NOT require UTF-8). Clobbers x1, w2.
l_strlen:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// l_utf8_len(x0 = C string) -> x0 = byte length if valid UTF-8 (RFC 3629), else -1. Clobbers x1..x4.
l_utf8_len:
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

// l_streq(x0 = a, x1 = b) -> x0 = 1 if equal C strings, else 0. Clobbers w2, w3.
l_streq:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// l_strneq(x0 = ptr, x1 = len, x2 = C string) -> x0 = 1 if equal, else 0. Clobbers w3, w4.
l_strneq:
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

// l_is_one_of(x0 = val C string, x1 = pipe-delimited C string) -> x0 = 1 if val equals one token, else 0.
l_is_one_of:
    mov x2, x1
1:  mov x3, x0
2:  ldrb w4, [x2]
    ldrb w5, [x3]
    cbz w4, 3f
    cmp w4, #'|'
    b.eq 3f
    cbz w5, 4f
    cmp w4, w5
    b.ne 4f
    add x2, x2, #1
    add x3, x3, #1
    b 2b
3:  cbz w5, 8f
4:  ldrb w4, [x2]
    cbz w4, 9f
    add x2, x2, #1
    cmp w4, #'|'
    b.ne 4b
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ---- Numeric / moment value parsers (exact clap 4.6.7 + core::num::ParseIntError rules) ----

// l_parse_u64(x0 = C string, w1 = allow_plus) -> x0 = 0 valid, -1 invalid.
// Leading zeros allowed; checks <= UINT64_MAX (18446744073709551615).
l_parse_u64:
    ldrb w2, [x0]
    cbz w2, 8f
    cbz w1, 1f
    cmp w2, #'+'
    b.ne 1f
    add x0, x0, #1
1:  mov x3, #0                      // acc
    mov x4, #0                      // seen_digit
    mov x5, #10
    mov x6, #0x9999                 // UINT64_MAX / 10 = 0x1999999999999999
    movk x6, #0x9999, lsl #16
    movk x6, #0x9999, lsl #32
    movk x6, #0x1999, lsl #48
2:  ldrb w2, [x0], #1
    cbz w2, 5f
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 8f
    mov x4, #1
    cmp x3, x6
    b.hi 8f
    b.lo 3f
    cmp w2, #5
    b.hi 8f
3:  madd x3, x3, x5, x2
    b 2b
5:  cbz x4, 8f
    mov x0, #0
    ret
8:  mov x0, #NOT_MINE
    ret

// l_parse_i64(x0 = C string, x1 = int64_t *out) -> x0 = 0 valid, -1 invalid.
// Optional '+' or '-', >=1 digits, leading zeros allowed, exact INT64_MIN..=INT64_MAX.
l_parse_i64:
    ldrb w2, [x0]
    cbz w2, 8f
    mov w9, #0                      // neg = 0
    cmp w2, #'-'
    b.ne 10f
    mov w9, #1
    add x0, x0, #1
    b 1f
10: cmp w2, #'+'
    b.ne 1f
    add x0, x0, #1
1:  mov x3, #0                      // unsigned magnitude
    mov x4, #0                      // seen_digit
    mov x5, #10
    mov x6, #0xCCCC                 // 922337203685477580 = 0x0CCCCCCCCCCCCCCC
    movk x6, #0xCCCC, lsl #16
    movk x6, #0xCCCC, lsl #32
    movk x6, #0x0CCC, lsl #48
    add w10, w9, #7                 // max last digit: 7 if pos, 8 if neg
2:  ldrb w2, [x0], #1
    cbz w2, 5f
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 8f
    mov x4, #1
    cmp x3, x6
    b.hi 8f
    b.lo 3f
    cmp w2, w10
    b.hi 8f
3:  madd x3, x3, x5, x2
    b 2b
5:  cbz x4, 8f
    cbz w9, 6f
    neg x3, x3
6:  cbz x1, 7f
    str x3, [x1]
7:  mov x0, #0
    ret
8:  mov x0, #NOT_MINE
    ret

// l_parse_now(x0 = C string, x1 = &sec, x2 = &nsec): SECONDS[.FRAC(1..9)] where SECONDS is u64 (no '+').
// Returns 0 on success, NOT_MINE on error.
l_parse_now:
    mov x3, #0                      // sec
    mov x4, #0                      // seen_digit
    mov x5, #10
    mov x6, #0x9999                 // UINT64_MAX / 10 = 0x1999999999999999
    movk x6, #0x9999, lsl #16
    movk x6, #0x9999, lsl #32
    movk x6, #0x1999, lsl #48
1:  ldrb w7, [x0]
    cbz w7, 2f
    cmp w7, #'.'
    b.eq 3f
    sub w7, w7, #'0'
    cmp w7, #9
    b.hi 8f
    cmp x3, x6
    b.hi 8f
    b.lo 11f
    cmp w7, #5
    b.hi 8f
11: madd x3, x3, x5, x7
    mov x4, #1
    add x0, x0, #1
    b 1b
2:  cbz x4, 8f
    cbz x1, 21f
    str x3, [x1]
21: cbz x2, 22f
    str xzr, [x2]
22: mov x0, #0
    ret
3:  cbz x4, 8f
    add x0, x0, #1                  // skip '.'
    ADDR x6, pow10_table
    mov x4, #0                      // frac count
    mov x5, #0                      // nsec
4:  ldrb w7, [x0], #1
    cbz w7, 5f
    cmp x4, #9
    b.hs 8f
    sub w7, w7, #'0'
    cmp w7, #9
    b.hi 8f
    ldr w8, [x6, x4, lsl #2]
    madd x5, x7, x8, x5
    add x4, x4, #1
    b 4b
5:  cbz x4, 8f
    cbz x1, 51f
    str x3, [x1]
51: cbz x2, 52f
    str x5, [x2]
52: mov x0, #0
    ret
8:  mov x0, #NOT_MINE
    ret

// c_number(C string of 1 to 18 digits): its value, or NOT_MINE
FN(c_number)
    mov x1, x0
    mov x0, #0
    mov x3, #0
    mov x5, #10
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 3f
    madd x0, x0, x5, x2
    add x3, x3, #1
    cmp x3, #18
    b.hi 3f
    b 1b
2:  cbz x3, 3f
    ret
3:  mov x0, #NOT_MINE
    ret
END(c_number)

// ---- Table lookups (driven entirely by line_cmd_table / line_own_opts / line_global_opts) ----

// l_cmd_row(x0 = cmd_id) -> x0 = &line_cmd_table[cmd_id]. Clobbers x1.
l_cmd_row:
    add x1, x0, x0, lsl #1          // cmd_id * 3
    ADDR x0, line_cmd_table
    add x0, x0, x1, lsl #3          // + cmd_id * 24
    ret

// l_find_subcmd(x0 = cur_cmd_id, x1 = word_cstr) -> x0 = child cmd_id (0..101), or -1.
l_find_subcmd:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // parent_id
    mov x20, x1                     // word
    ADDR x21, line_cmd_table
    ADDR x22, line_strpool
    mov x23, #0                     // cid = 0
1:  cmp x23, #LINE_CMD_COUNT
    b.hs 9f
    ldrh w9, [x21, #CR_PARENT]
    cmp x9, x19
    b.ne 2f
    ldrh w9, [x21, #CR_NAME]
    add x0, x22, x9
    mov x1, x20
    bl l_streq
    cbnz x0, 8f
    ldrh w9, [x21, #CR_ALIAS]
    cbz w9, 2f
    add x0, x22, x9
    mov x1, x20
    bl l_streq
    cbnz x0, 8f
2:  add x21, x21, #CR_SIZE
    add x23, x23, #1
    b 1b
8:  mov x0, x23
    b 10f
9:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// l_find_long(x0 = cur_cmd_id, x1 = name_ptr [without --], x2 = name_len) -> x0 = const OPT_ROW* or 0.
l_find_long:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // name_ptr
    mov x20, x2                     // name_len
    bl l_cmd_row
    ldrh w9, [x0, #CR_OPT_START]
    ldrh w22, [x0, #CR_OPT_COUNT]
    ADDR x21, line_own_opts
    add x21, x21, x9, lsl #4        // row ptr = &own[opt_start]
    ADDR x23, line_strpool
    // 1. Search command's own options
1:  cbz w22, 3f
    ldrh w9, [x21, #OR_NAME]
    mov x0, x19
    mov x1, x20
    add x2, x23, x9
    bl l_strneq
    cbnz x0, 8f
    ldrh w9, [x21, #OR_ALIAS]
    cbz w9, 2f
    mov x0, x19
    mov x1, x20
    add x2, x23, x9
    bl l_strneq
    cbnz x0, 8f
2:  add x21, x21, #OR_SIZE
    sub w22, w22, #1
    b 1b
    // 2. Search global options
3:  ADDR x21, line_global_opts
    mov w22, #LINE_GLOBAL_COUNT
4:  cbz w22, 9f
    ldrh w9, [x21, #OR_NAME]
    mov x0, x19
    mov x1, x20
    add x2, x23, x9
    bl l_strneq
    cbnz x0, 8f
    add x21, x21, #OR_SIZE
    sub w22, w22, #1
    b 4b
8:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// l_find_short(x0 = cur_cmd_id, w1 = ascii_ch) -> x0 = const OPT_ROW* or 0. Leaf!
l_find_short:
    add x9, x0, x0, lsl #1
    ADDR x10, line_cmd_table
    add x10, x10, x9, lsl #3
    ldrh w9, [x10, #CR_OPT_START]
    ldrh w11, [x10, #CR_OPT_COUNT]
    ADDR x10, line_own_opts
    add x10, x10, x9, lsl #4
1:  cbz w11, 2f
    ldrb w12, [x10, #OR_SHORT]
    cmp w12, w1
    b.eq 8f
    add x10, x10, #OR_SIZE
    sub w11, w11, #1
    b 1b
2:  ADDR x10, line_global_opts
    mov w11, #LINE_GLOBAL_COUNT
3:  cbz w11, 9f
    ldrb w12, [x10, #OR_SHORT]
    cmp w12, w1
    b.eq 8f
    add x10, x10, #OR_SIZE
    sub w11, w11, #1
    b 3b
8:  mov x0, x10
    ret
9:  mov x0, #0
    ret

// ---- Value validation ----

// l_validate_val(x0 = val C string, w1 = takes, x2 = enum C string or 0) -> x0 = 0 valid, -1 invalid.
l_validate_val:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = i64 temp
    mov x19, x0                     // val
    mov w20, w1                     // takes
    mov x21, x2                     // enum_cstr

    // TAKES_PATH: non-empty raw bytes (non-UTF-8 allowed!)
    cmp w20, #TAKES_PATH
    b.ne 1f
    ldrb w9, [x19]
    cbz w9, .vv_bad
    b .vv_ok

1:  // All other types require valid UTF-8
    mov x0, x19
    bl l_utf8_len
    tbnz x0, #63, .vv_bad

    cmp w20, #TAKES_TEXT
    b.eq .vv_ok
    cmp w20, #TAKES_HYPHEN
    b.eq .vv_ok
    cmp w20, #TAKES_MAYBE
    b.eq .vv_ok

    cmp w20, #TAKES_NATURAL
    b.ne 2f
    mov x0, x19
    mov w1, #1                      // allow leading '+'
    bl l_parse_u64
    b .vv_ret

2:  cmp w20, #TAKES_MOMENT
    b.ne 3f
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl l_parse_now
    b .vv_ret

3:  cmp w20, #TAKES_BYTE
    b.lo 6f
    cmp w20, #TAKES_LONG
    b.hi 6f
    mov x0, x19
    add x1, sp, #48
    bl l_parse_i64
    cbnz x0, .vv_bad
    ldr x9, [sp, #48]
    cmp w20, #TAKES_LONG
    b.eq .vv_ok
    cmp w20, #TAKES_BYTE
    b.ne 4f
    cmp x9, #0
    b.lt .vv_bad
    cmp x9, #255
    b.gt .vv_bad
    b .vv_ok
4:  cmp w20, #TAKES_MEDIUM
    b.ne 5f
    lsr x10, x9, #32
    cbnz x10, .vv_bad
    b .vv_ok
5:  // TAKES_SIGNED (i32)
    sxtw x10, w9
    cmp x9, x10
    b.ne .vv_bad
    b .vv_ok

6:  cmp w20, #TAKES_ONEOF
    b.ne 7f
    mov x0, x19
    mov x1, x21
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_bad
7:  cmp w20, #TAKES_BASIC
    b.ne 8f
    mov x0, x19
    ADDR x1, enum_basic
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_bad
8:  cmp w20, #TAKES_FORMAT
    b.ne 9f
    mov x0, x19
    ADDR x1, enum_format
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_bad
9:  cmp w20, #TAKES_SORT
    b.ne .vv_bad
    mov x0, x19
    ADDR x1, enum_sort
    bl l_is_one_of
    cbnz x0, .vv_ok
.vv_bad:
    mov x0, #NOT_MINE
    b .vv_ret
.vv_ok:
    mov x0, #0
.vv_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Frame helpers ----

// l_used_has(x0 = frame, w1 = key_u16) -> x0 = 1 if present, else 0. Leaf!
l_used_has:
    ldr w9, [x0, #FR_NUSED]
    cbz w9, 2f
    ldr x10, [x0, #FR_USED]
1:  ldrh w11, [x10], #2
    cmp w11, w1
    b.eq 3f
    sub w9, w9, #1
    cbnz w9, 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// l_used_add(x0 = frame, w1 = key_u16): adds key_u16 if not already in frame->used. Leaf!
l_used_add:
    ldr w9, [x0, #FR_NUSED]
    ldr x10, [x0, #FR_USED]
    mov w11, #0
1:  cmp w11, w9
    b.hs 2f
    ldrh w12, [x10, x11, lsl #1]
    cmp w12, w1
    b.eq 9f
    add w11, w11, #1
    b 1b
2:  cmp w9, #256
    b.hs 9f
    strh w1, [x10, x9, lsl #1]
    add w9, w9, #1
    str w9, [x0, #FR_NUSED]
9:  ret

// l_conflicts_with_used(x0 = frame, x1 = cmd_row, w2 = key_u16) -> x0 = 1 if key_u16 conflicts with any used item, else 0.
l_conflicts_with_used:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // frame
    mov w20, w2                     // key
    ldrb w22, [x1, #CR_CONF_COUNT]
    cbz w22, 9f
    ldrh w9, [x1, #CR_CONF_START]
    ADDR x21, line_conflicts
    add x21, x21, x9, lsl #2        // CP_SIZE == 4
1:  ldrh w9, [x21, #CP_A]
    ldrh w10, [x21, #CP_B]
    cmp w9, w20
    b.ne 2f
    mov x0, x19
    mov w1, w10
    bl l_used_has
    cbnz x0, 8f
    ldrh w9, [x21, #CP_A]
    ldrh w10, [x21, #CP_B]
2:  cmp w10, w20
    b.ne 3f
    mov x0, x19
    mov w1, w9
    bl l_used_has
    cbnz x0, 8f
3:  add x21, x21, #CP_SIZE
    sub w22, w22, #1
    cbnz w22, 1b
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// l_init_frame(x0 = frame, x1 = cmd_id, x2 = argc, x3 = max_given)
l_init_frame:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // frame
    mov x20, x2                     // argc
    mov x21, x3                     // max_given
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]
    stp xzr, xzr, [x19, #64]
    stp xzr, xzr, [x19, #80]
    str x1, [x19, #FR_CMD_ID]
    mov x0, #512                    // 256 u16s for FR_USED
    bl SYM(arena_alloc)
    str x0, [x19, #FR_USED]
    add x0, x20, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x19, #FR_WORDS]
    add x0, x20, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x19, #FR_PEND_VALS]
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [x19, #FR_GIVEN]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// l_commit_opt(x0 = frame, x1 = const OPT_ROW *opt, x2 = const char **vals, w3 = nvals) -> x0 = 0 or -1.
l_commit_opt:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // frame
    mov x20, x1                     // opt
    mov x21, x2                     // vals
    mov w22, w3                     // nvals

    ldrb w23, [x20, #OR_TAKES]      // takes
    ldrh w24, [x20, #OR_SLOT]       // slot
    ldrb w25, [x20, #OR_FLAGS]      // oflags

    // 1. Check required value: !bare && nvals == 0 && takes != TAKES_MAYBE -> fail
    cmp w23, #TAKES_HELP
    b.ls 1f
    cbnz w22, 1f
    cmp w23, #TAKES_MAYBE
    b.ne .co_fail

1:  // 2. Duplicate check within this frame (unless OF_MANY)
    tbnz w25, #0, 2f                // OF_MANY == 1
    mov x0, x19
    mov w1, w24
    bl l_used_has
    cbnz x0, .co_fail

2:  // 3. Mark slot present in frame->used
    mov x0, x19
    mov w1, w24
    bl l_used_add

    // 4. Bare flag / count / TAKES_MAYBE with 0 vals -> push (slot, "")
    cmp w23, #TAKES_HELP
    b.ls 3f
    cbnz w22, 4f
3:  ldr x9, [x19, #FR_GIVEN]
    ldr w10, [x19, #FR_NGIVEN]
    add x11, x9, x10, lsl #4
    ADDR x12, str_empty
    stp x24, x12, [x11]
    add w10, w10, #1
    str w10, [x19, #FR_NGIVEN]
    // Update FR_FLAGS for F_JSON / F_NO_DB / F_QUIET / F_NO_COLOR
    ldr x9, [x19, #FR_FLAGS]
    cmp w24, #OPT_JSON
    b.eq 31f
    cmp w24, #OPT_ROBOT
    b.ne 32f
31: orr x9, x9, #F_JSON
    b 35f
32: cmp w24, #OPT_NO_DB
    b.ne 33f
    orr x9, x9, #F_NO_DB
    b 35f
33: cmp w24, #OPT_QUIET
    b.ne 34f
    orr x9, x9, #F_QUIET
    b 35f
34: cmp w24, #OPT_NO_COLOR
    b.ne 35f
    orr x9, x9, #F_NO_COLOR
35: str x9, [x19, #FR_FLAGS]
    b .co_ok

4:  // 5. Validate and record each value in vals[0..nvals-1]
    mov w26, #0                     // vi
41: cmp w26, w22
    b.hs .co_ok
    ldr x25, [x21, x26, lsl #3]     // val = vals[vi]
    ldrh w9, [x20, #OR_ENUM]
    mov x2, #0
    cbz w9, 42f
    ADDR x2, line_strpool
    add x2, x2, x9
42: mov x0, x25
    mov w1, w23
    bl l_validate_val
    cbnz x0, .co_fail
    // Record (slot, val)
    ldr x9, [x19, #FR_GIVEN]
    ldr w10, [x19, #FR_NGIVEN]
    add x11, x9, x10, lsl #4
    stp x24, x25, [x11]
    add w10, w10, #1
    str w10, [x19, #FR_NGIVEN]
    // Side effects: OPT_NOW -> update CTX_NOW_*, OPT_FORMAT "json" -> F_JSON
    cmp w24, #OPT_NOW
    b.ne 43f
    ADDR x9, SYM(g_ctx)
    mov x0, x25
    add x1, x9, #CTX_NOW_SEC
    add x2, x9, #CTX_NOW_NSEC
    bl l_parse_now
    b 44f
43: cmp w24, #OPT_FORMAT
    b.ne 44f
    mov x0, x25
    ADDR x1, val_json
    bl l_streq
    cbz x0, 44f
    ldr x9, [x19, #FR_FLAGS]
    orr x9, x9, #F_JSON
    str x9, [x19, #FR_FLAGS]
44: add w26, w26, #1
    b 41b

.co_ok:
    mov x0, #0
    b .co_ret
.co_fail:
    mov x0, #NOT_MINE
.co_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_commit_pos(x0 = frame, w1 = pos_idx, x2 = const char **vals, w3 = nvals) -> x0 = 0 or -1.
l_commit_pos:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // frame
    mov w20, w1                     // pos_idx
    mov x21, x2                     // vals
    mov w22, w3                     // nvals

    ldr x0, [x19, #FR_CMD_ID]
    bl l_cmd_row
    mov x23, x0                     // cmd_row
    ldrh w24, [x23, #CR_FLAGS]      // cflags

    // config set: max 2 values
    tbz w24, #7, 1f                 // CF_POS0_MAX2 == 128 (bit 7)
    cmp w22, #2
    b.hi .cp_fail

1:  // Mark CONF_POS0 + pos_idx present
    mov x0, x19
    mov w1, #CONF_POS0
    add w1, w1, w20
    bl l_used_add

    mov w25, #0                     // vi
2:  cmp w25, w22
    b.hs .cp_ok
    ldr x26, [x21, x25, lsl #3]     // val = vals[vi]
    cbnz w20, 4f
    // pos_idx == 0: check CF_POS0_PATH (bit 6 = 64)
    tbz w24, #6, 3f
    ldrb w9, [x26]
    cbz w9, .cp_fail                // empty path fails; non-UTF-8 allowed!
    b 5f
3:  // pos_idx == 0: check pos0_enum (completions, schema)
    ldrh w9, [x23, #CR_POS0_ENUM]
    cbz w9, 4f
    mov x0, x26
    bl l_utf8_len
    tbnz x0, #63, .cp_fail
    ldrh w9, [x23, #CR_POS0_ENUM]
    ADDR x1, line_strpool
    add x1, x1, x9
    mov x0, x26
    bl l_is_one_of
    cbz x0, .cp_fail
    b 5f
4:  // Normal positional: valid UTF-8 required
    mov x0, x26
    bl l_utf8_len
    tbnz x0, #63, .cp_fail
5:  // Append val to frame->words
    ldr x9, [x19, #FR_WORDS]
    ldr w10, [x19, #FR_NWORDS]
    str x26, [x9, x10, lsl #3]
    add w10, w10, #1
    str w10, [x19, #FR_NWORDS]
    add w25, w25, #1
    b 2b

.cp_ok:
    mov x0, #0
    b .cp_ret
.cp_fail:
    mov x0, #NOT_MINE
.cp_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_resolve_pending(x0 = frame) -> x0 = 0 or -1.
l_resolve_pending:
    ldr w9, [x0, #FR_PEND_KIND]
    cbz w9, 1f
    str wzr, [x0, #FR_PEND_KIND]
    ldr x1, [x0, #FR_PEND_OPT]
    ldr x2, [x0, #FR_PEND_VALS]
    ldr w3, [x0, #FR_PEND_NVALS]
    cmp w9, #PEND_OPT
    b.eq l_commit_opt
    b l_commit_pos
1:  mov x0, #0
    ret

// l_validate_frame(x0 = frame) -> x0 = 0 or -1.
l_validate_frame:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // frame
    ldr x0, [x19, #FR_CMD_ID]
    bl l_cmd_row
    mov x20, x0                     // cmd_row
    ldrh w21, [x20, #CR_FLAGS]      // cflags

    // 1. subcommand_required
    tbz w21, #1, 2f                 // CF_SUBCMD_REQ == 2 (bit 1)
    ldr w9, [x19, #FR_HAS_SUBCMD]
    cbz w9, .vf_fail

2:  // 2. Conflict pairs
    ldrb w23, [x20, #CR_CONF_COUNT]
    cbz w23, 3f
    ldrh w9, [x20, #CR_CONF_START]
    ADDR x22, line_conflicts
    add x22, x22, x9, lsl #2
21: ldrh w1, [x22, #CP_A]
    mov x0, x19
    bl l_used_has
    cbz x0, 22f
    ldrh w1, [x22, #CP_B]
    mov x0, x19
    bl l_used_has
    cbnz x0, .vf_fail
22: add x22, x22, #CP_SIZE
    sub w23, w23, #1
    cbnz w23, 21b

3:  // 3. Static required options (OF_REQUIRED == 4, bit 2)
    ldrh w23, [x20, #CR_OPT_COUNT]
    cbz w23, 4f
    ldrh w9, [x20, #CR_OPT_START]
    ADDR x22, line_own_opts
    add x22, x22, x9, lsl #4
31: ldrb w9, [x22, #OR_FLAGS]
    tbz w9, #2, 32f                 // OF_REQUIRED
    ldrh w24, [x22, #OR_SLOT]
    mov x0, x19
    mov w1, w24
    bl l_used_has
    cbnz x0, 32f
    mov x0, x19
    mov x1, x20
    mov w2, w24
    bl l_conflicts_with_used
    cbz x0, .vf_fail
32: add x22, x22, #OR_SIZE
    sub w23, w23, #1
    cbnz w23, 31b

4:  // 4. Dynamic requires (req_pairs)
    ldrb w23, [x20, #CR_REQ_COUNT]
    cbz w23, 5f
    ldrb w9, [x20, #CR_REQ_START]
    ADDR x22, line_requires
    add x22, x22, x9, lsl #2
41: ldrh w1, [x22, #RP_SRC]
    mov x0, x19
    bl l_used_has
    cbz x0, 42f
    ldrh w24, [x22, #RP_NEED]
    mov x0, x19
    mov w1, w24
    bl l_used_has
    cbnz x0, 42f
    mov x0, x19
    mov x1, x20
    mov w2, w24
    bl l_conflicts_with_used
    cbz x0, .vf_fail
42: add x22, x22, #RP_SIZE
    sub w23, w23, #1
    cbnz w23, 41b

5:  // 5. Required positionals
    ldrb w23, [x20, #CR_POS_COUNT]
    cbz w23, .vf_ok
    // Pos 0
    mov w24, #0
    tst w21, #CF_POS0_REQ
    b.ne 51f
    tst w21, #CF_POS0_UNLESS_LIST
    b.eq 53f
    mov x0, x19
    mov w1, #OPT_LIST
    bl l_used_has
    cbnz x0, 53f
51: mov x0, x19
    mov w1, #CONF_POS0
    bl l_used_has
    cbnz x0, 53f
    mov x0, x19
    mov x1, x20
    mov w2, #CONF_POS0
    bl l_conflicts_with_used
    cbz x0, .vf_fail
53: cmp w23, #2
    b.lo .vf_ok
    // Pos 1
    tst w21, #CF_POS1_REQ
    b.eq .vf_ok
    mov x0, x19
    mov w1, #CONF_POS1
    bl l_used_has
    cbz x0, .vf_fail

.vf_ok:
    mov x0, #0
    b .vf_ret
.vf_fail:
    mov x0, #NOT_MINE
.vf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Public API ----

// int64_t line_read(void): parses argv[1..argc-1] as clap 4.6.7 does, using the generated table in line.h.
// Populates g_line, g_ctx[CTX_FLAGS] (root flags), g_ctx[CTX_CMD] (top-level command argv index), and CTX_NOW_*.
// Returns 0 on success (valid command or root --version/-V), or NOT_MINE on error or --help/-h/help.
FN(line_read)
    // Stack slots:
    //   [sp, #96]  = frames ptr (FR_SIZE * MAX_FRAMES)
    //   [sp, #104] = nframes (u64)
    //   [sp, #112] = first_cmd_idx (u64)
    //   [sp, #120] = max_given (u64)
    //   [sp, #128] = pos_counter (u64)
    //   [sp, #136] = ended (u64)
    //   [sp, #144] = tmp 1-element val array (const char *[1])
    //   [sp, #152] = word_idx (u64)
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // 1. Zero g_line and g_ctx.{flags, cmd}; read clock
    ADDR x19, SYM(g_line)
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]
    stp xzr, xzr, [x19, #64]

    ADDR x20, SYM(g_ctx)
    stp xzr, xzr, [x20, #CTX_FLAGS] // CTX_FLAGS = 0, CTX_CMD = 0
    add x0, x20, #CTX_NOW_SEC
    bl SYM(sys_clock)

    ldp x21, x22, [x20, #CTX_ARGC]  // x21 = argc, x22 = argv

    // 2. Compute safe upper bound on given option pairs across all args (no UTF-8 rejection here!)
    mov x23, #1                     // max_given = 1
    mov x24, #1                     // k = 1
1:  cmp x24, x21
    b.ge 2f
    ldr x0, [x22, x24, lsl #3]
    bl l_strlen
    add x23, x23, x0
    add x23, x23, #1
    add x24, x24, #1
    b 1b

2:  str x23, [sp, #120]             // max_given
    // Allocate frame array (MAX_FRAMES * FR_SIZE = 384 bytes)
    mov x0, #(MAX_FRAMES * FR_SIZE)
    bl SYM(arena_alloc)
    str x0, [sp, #96]               // frames
    // Init frame 0 (CMD_ROOT)
    mov x1, #CMD_ROOT
    mov x2, x21
    mov x3, x23
    bl l_init_frame

    mov x9, #1
    str x9, [sp, #104]              // nframes = 1
    str xzr, [sp, #112]             // first_cmd_idx = 0
    str xzr, [sp, #128]             // pos_counter = 0
    str xzr, [sp, #136]             // ended = 0
    mov x23, #1                     // x23 = i (argv index)

// ---- Main token loop ----
// Registers live across loop:
//   x19 = &g_line, x20 = &g_ctx, x21 = argc, x22 = argv, x23 = i
//   x24 = cur_frame, x25 = word, x26 = cur_cmd_row, x27 = flags_pack, x28 = scratch
.lr_loop:
    cmp x23, x21
    b.ge .lr_finish
    ldr x25, [x22, x23, lsl #3]     // word = argv[i]
    str x23, [sp, #152]             // word_idx = i
    add x23, x23, #1                // i++

    // cur_frame = &frames[nframes - 1]
    ldr x9, [sp, #104]
    sub x9, x9, #1
    mov x10, #FR_SIZE
    madd x24, x9, x10, xzr
    ldr x10, [sp, #96]
    add x24, x24, x10

    ldr x0, [x24, #FR_CMD_ID]
    bl l_cmd_row
    mov x26, x0                     // cur_cmd_row

    // Compute bitmask x27:
    //   bit 0 = waiting_opt  (pend_kind == PEND_OPT && pend_done == 0)
    //   bit 1 = hyphen_opt   (waiting_opt && pend_opt->takes == TAKES_HYPHEN)
    //   bit 2 = in_pos_or_opt (waiting_opt || (pend_kind == PEND_POS && pend_done != 0))
    mov x27, #0
    ldr w9, [x24, #FR_PEND_KIND]
    ldr w10, [x24, #FR_PEND_DONE]
    cmp w9, #PEND_OPT
    b.ne 10f
    cbnz w10, 12f
    mov x27, #5                     // waiting_opt (1) | in_pos_or_opt (4)
    ldr x11, [x24, #FR_PEND_OPT]
    ldrb w12, [x11, #OR_TAKES]
    cmp w12, #TAKES_HYPHEN
    b.ne 12f
    orr x27, x27, #2                // hyphen_opt (2)
    b 12f
10: cmp w9, #PEND_POS
    b.ne 12f
    cbz w10, 12f
    orr x27, x27, #4                // in_pos_or_opt (4)

12: // ---- Step 1: Subcommand check ----
    ldr x9, [sp, #136]              // ended
    cbnz x9, .lr_step2
    tbnz x27, #2, .lr_step2         // in_pos_or_opt
    ldrh w9, [x26, #CR_FLAGS]
    tbz w9, #0, .lr_step2           // CF_IS_GROUP == 1 (bit 0)
    // Subcommand word must be valid UTF-8
    mov x0, x25
    bl l_utf8_len
    tbnz x0, #63, .lr_step2
    // Check "help"
    mov x0, x25
    ADDR x1, str_help
    bl l_streq
    cbz x0, 15f
    mov x9, #GLS_HELP
    str x9, [x19, #GL_STATUS]
    mov x9, #CMD_HELP
    str x9, [x19, #GL_CMD_ID]
    b .lr_fail                      // fta-fyk.1.2 handles help output

15: ldr x0, [x24, #FR_CMD_ID]
    mov x1, x25
    bl l_find_subcmd
    tbnz x0, #63, .lr_step2
    // Subcommand matched: x0 = next_cid
    mov x28, x0
    mov w9, #1
    str w9, [x24, #FR_HAS_SUBCMD]
    ldr x9, [sp, #104]              // nframes
    cmp x9, #1
    b.ne 16f
    ldr x10, [sp, #152]             // word_idx
    str x10, [sp, #112]             // first_cmd_idx
16: cmp x9, #MAX_FRAMES
    b.hs .lr_fail
    mov x10, #FR_SIZE
    madd x0, x9, x10, xzr
    ldr x11, [sp, #96]
    add x0, x0, x11                 // &frames[nframes]
    add x9, x9, #1
    str x9, [sp, #104]              // nframes++
    mov x1, x28                     // next_cid
    mov x2, x21                     // argc
    ldr x3, [sp, #120]              // max_given
    bl l_init_frame
    str xzr, [sp, #128]             // pos_counter = 0
    b .lr_loop

// ---- Step 2: --, --long, -short ----
.lr_step2:
    ldr x9, [sp, #136]              // ended
    cbnz x9, .lr_step3
    tbnz x27, #1, .lr_step3         // hyphen_opt suppresses option matching
    ldrb w9, [x25]
    cmp w9, #'-'
    b.ne .lr_step3
    ldrb w10, [x25, #1]
    cbz w10, .lr_step3              // "-" alone is a value / positional
    cmp w10, #'-'
    b.ne .lr_short

    // Starts with "--"
    ldrb w11, [x25, #2]
    cbnz w11, .lr_long
    // Exact "--"
    mov x9, #1
    str x9, [sp, #136]              // ended = 1
    b .lr_loop

// ---- Long option (--name or --name=val) ----
.lr_long:
    add x9, x25, #2                 // p = word + 2
20: ldrb w10, [x9]
    cbz w10, 21f
    cmp w10, #'='
    b.eq 22f
    add x9, x9, #1
    b 20b
21: sub x2, x9, x25
    sub x2, x2, #2                  // name_len
    mov x28, #0                     // attached = 0
    b 23f
22: sub x2, x9, x25
    sub x2, x2, #2                  // name_len
    add x28, x9, #1                 // attached = p + 1
23: ldr x0, [x24, #FR_CMD_ID]
    add x1, x25, #2                 // name_ptr
    bl l_find_long
    cbz x0, .lr_fail                // unknown long option
    mov x26, x0                     // x26 = OPT_ROW* (reused for this iteration)
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.hi 25f
    // Bare option (FLAG, COUNT, HELP): reject attached value
    cbnz x28, .lr_fail
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.ne 24f
    // --version or --help
    ldrh w10, [x26, #OR_SLOT]
    cmp w10, #OPT_VERSION
    b.eq .lr_ret_version
    mov x9, #GLS_HELP
    str x9, [x19, #GL_STATUS]
    mov x9, #CMD_HELP
    str x9, [x19, #GL_CMD_ID]
    b .lr_fail
24: mov x0, x24
    mov x1, x26
    mov x2, #0
    mov w3, #0
    bl l_commit_opt
    cbnz x0, .lr_fail
    b .lr_loop

25: // Value option: attached or pending
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    cbz x28, 26f
    str x28, [sp, #144]
    mov x0, x24
    mov x1, x26
    add x2, sp, #144
    mov w3, #1
    bl l_commit_opt
    cbnz x0, .lr_fail
    b .lr_loop
26: mov w9, #PEND_OPT
    str w9, [x24, #FR_PEND_KIND]
    str wzr, [x24, #FR_PEND_DONE]
    str x26, [x24, #FR_PEND_OPT]
    str wzr, [x24, #FR_PEND_NVALS]
    b .lr_loop

// ---- Short option(s) (-x, -xy, -xVAL, -x=VAL) ----
.lr_short:
    add x28, x25, #1                // p = word + 1
30: ldrb w9, [x28]
    cbz w9, .lr_loop                // finished bundled short flags
    tbnz w9, #7, .lr_fail           // non-ASCII short flag
    ldr x0, [x24, #FR_CMD_ID]
    mov w1, w9
    bl l_find_short
    cbz x0, .lr_fail                // unknown short flag
    mov x26, x0                     // OPT_ROW*
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.ne 32f
    // -h or -V
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    ldrh w10, [x26, #OR_SLOT]
    cmp w10, #OPT_VERSION
    b.eq .lr_ret_version
    mov x9, #GLS_HELP_SHORT
    str x9, [x19, #GL_STATUS]
    mov x9, #CMD_HELP_SHORT
    str x9, [x19, #GL_CMD_ID]
    b .lr_fail
32: cmp w9, #TAKES_COUNT
    b.hi 34f
    // Flag or Count
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    mov x0, x24
    mov x1, x26
    mov x2, #0
    mov w3, #0
    bl l_commit_opt
    cbnz x0, .lr_fail
    add x28, x28, #1
    b 30b
34: // Short option taking value
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    ldrb w9, [x28, #1]
    cbz w9, 36f
    cmp w9, #'='
    b.ne 35f
    add x9, x28, #2                 // -n=VAL
    b 351f
35: add x9, x28, #1                 // -nVAL
351: str x9, [sp, #144]
    mov x0, x24
    mov x1, x26
    add x2, sp, #144
    mov w3, #1
    bl l_commit_opt
    cbnz x0, .lr_fail
    b .lr_loop
36: mov w9, #PEND_OPT
    str w9, [x24, #FR_PEND_KIND]
    str wzr, [x24, #FR_PEND_DONE]
    str x26, [x24, #FR_PEND_OPT]
    str wzr, [x24, #FR_PEND_NVALS]
    b .lr_loop

// ---- Step 3: Value for open pending option ----
.lr_step3:
    ldr x9, [sp, #136]              // ended
    cbnz x9, .lr_step4
    tbz x27, #0, .lr_step4          // waiting_opt
    ldr x9, [x24, #FR_PEND_VALS]
    ldr w10, [x24, #FR_PEND_NVALS]
    str x25, [x9, x10, lsl #3]
    add w10, w10, #1
    str w10, [x24, #FR_PEND_NVALS]
    ldr x11, [x24, #FR_PEND_OPT]
    ldrb w12, [x11, #OR_FLAGS]
    tbnz w12, #1, .lr_loop          // OF_MULTI_VALS == 2 (bit 1): keep collecting
    mov w12, #1
    str w12, [x24, #FR_PEND_DONE]
    b .lr_loop

// ---- Step 4: Positional argument ----
.lr_step4:
    ldr x27, [sp, #128]             // pos_counter
    ldrb w9, [x26, #CR_POS_COUNT]
    cmp x27, x9
    b.hs .lr_fail                   // Step 5: no matching positional slot
    // Compute multi = (pos_counter == 0 ? CF_POS0_MULTI : CF_POS1_MULTI)
    ldrh w10, [x26, #CR_FLAGS]
    cbnz x27, 41f
    tst w10, #CF_POS0_MULTI
    cset w28, ne
    b 42f
41: tst w10, #CF_POS1_MULTI
    cset w28, ne
42: // same_pending = (pend_kind == PEND_POS && pend_opt == pos_counter && multi != 0)
    cbz w28, 43f
    ldr w9, [x24, #FR_PEND_KIND]
    cmp w9, #PEND_POS
    b.ne 43f
    ldr x9, [x24, #FR_PEND_OPT]
    cmp x9, x27
    b.ne 43f
    // Append to same pending pos
    ldr x9, [x24, #FR_PEND_VALS]
    ldr w10, [x24, #FR_PEND_NVALS]
    str x25, [x9, x10, lsl #3]
    add w10, w10, #1
    str w10, [x24, #FR_PEND_NVALS]
    b .lr_loop
43: mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    mov w9, #PEND_POS
    str w9, [x24, #FR_PEND_KIND]
    str w28, [x24, #FR_PEND_DONE]
    str x27, [x24, #FR_PEND_OPT]
    ldr x9, [x24, #FR_PEND_VALS]
    str x25, [x9]
    mov w10, #1
    str w10, [x24, #FR_PEND_NVALS]
    cbnz w28, .lr_loop
    add x27, x27, #1
    str x27, [sp, #128]
    b .lr_loop

// ---- Early return for --version / -V at root ----
.lr_ret_version:
    mov x9, #GLS_VERSION
    str x9, [x19, #GL_STATUS]
    mov x9, #CMD_VERSION_FLAG
    str x9, [x19, #GL_CMD_ID]
    ldr x10, [sp, #152]             // word_idx
    str x10, [x19, #GL_FIRST_IDX]
    ldr x11, [sp, #96]              // frames[0]
    ldr x12, [x11, #FR_FLAGS]
    str x12, [x19, #GL_ROOT_FLAGS]
    str x12, [x19, #GL_ALL_FLAGS]
    stp x12, x10, [x20, #CTX_FLAGS] // CTX_FLAGS = root_flags, CTX_CMD = word_idx
    mov x0, #0
    b .lr_ret

// ---- End of argv: resolve & validate frames innermost to outermost ----
.lr_finish:
    ldr x23, [sp, #104]             // fi = nframes
50: cbz x23, 55f
    sub x23, x23, #1
    mov x10, #FR_SIZE
    madd x24, x23, x10, xzr
    ldr x11, [sp, #96]
    add x24, x24, x11
    mov x0, x24
    bl l_resolve_pending
    cbnz x0, .lr_fail
    mov x0, x24
    bl l_validate_frame
    cbnz x0, .lr_fail
    b 50b

55: // Sum FR_NGIVEN and OR FR_FLAGS across frames[0 .. nframes-1]
    ldr x23, [sp, #104]             // nframes
    ldr x24, [sp, #96]              // frames base
    mov x25, #0                     // total_given
    mov x26, #0                     // all_flags
    mov x27, #0                     // fi = 0
56: cmp x27, x23
    b.hs 57f
    mov x10, #FR_SIZE
    madd x11, x27, x10, x24
    ldr w9, [x11, #FR_NGIVEN]
    add x25, x25, x9
    ldr x9, [x11, #FR_FLAGS]
    orr x26, x26, x9
    add x27, x27, #1
    b 56b

57: // Allocate contiguous all_given array in arena (if total_given > 0)
    mov x28, #0
    cbz x25, 60f
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x28, x0                     // dst ptr
    mov x12, x0                     // cur dst
    mov x27, #0                     // fi = 0
58: cmp x27, x23
    b.hs 60f
    mov x10, #FR_SIZE
    madd x11, x27, x10, x24
    ldr w9, [x11, #FR_NGIVEN]
    ldr x13, [x11, #FR_GIVEN]
59: cbz w9, 591f
    ldp x14, x15, [x13], #16
    stp x14, x15, [x12], #16
    sub w9, w9, #1
    b 59b
591: add x27, x27, #1
    b 58b

60: // Fill g_line from innermost frame (frames[nframes - 1]) and frames[0]
    sub x9, x23, #1
    mov x10, #FR_SIZE
    madd x11, x9, x10, x24          // last frame
    mov x9, #GLS_OK
    str x9, [x19, #GL_STATUS]
    ldr x9, [x11, #FR_CMD_ID]
    str x9, [x19, #GL_CMD_ID]
    ldr x9, [sp, #112]              // first_cmd_idx
    str x9, [x19, #GL_FIRST_IDX]
    ldr x10, [x24, #FR_FLAGS]       // root_flags
    str x10, [x19, #GL_ROOT_FLAGS]
    str x26, [x19, #GL_ALL_FLAGS]
    ldr w12, [x11, #FR_NWORDS]
    str w12, [x19, #(GL_LINE + L_NWORDS)]
    str w25, [x19, #(GL_LINE + L_NOPTIONS)]
    ldr x13, [x11, #FR_WORDS]
    str x13, [x19, #(GL_LINE + L_WORDS)]
    str x28, [x19, #(GL_LINE + L_OPTIONS)]

    // What --format and the environment say of the format
    mov x0, x26
    bl SYM(format_flags)
    ldp x10, x9, [x19, #GL_ROOT_FLAGS]
    orr x10, x10, x0
    orr x9, x9, x0
    stp x10, x9, [x19, #GL_ROOT_FLAGS]
    ldr x9, [sp, #112]

    // CTX_FLAGS = root_flags (legacy handlers add post-command flags in line_options;
    // new handlers get all_flags in line_command), CTX_CMD = first_cmd_idx
    stp x10, x9, [x20, #CTX_FLAGS]
    mov x0, #0
    b .lr_ret

.lr_fail:
    mov x0, #NOT_MINE
.lr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret
END(line_read)

// int64_t line_cmd_id(void): resolved CMD_* (0..101) from line_read(), or NOT_MINE.
FN(line_cmd_id)
    ADDR x9, SYM(g_line)
    ldr x10, [x9, #GL_STATUS]
    cmp x10, #GLS_OK
    b.ne 1f
    ldr x0, [x9, #GL_CMD_ID]
    ret
1:  mov x0, #NOT_MINE
    ret
END(line_cmd_id)

// int64_t line_command(x0 = uint64_t cmd, x1 = LINE *out):
// Fills `out` with words and all options (global + command, in CLI order) if line_read() succeeded
// and resolved command matches `cmd` (or `cmd == CMD_ANY`). Also updates CTX_FLAGS with all_flags.
// Returns 0 or NOT_MINE.
FN(line_command)
    ADDR x9, SYM(g_line)
    ldr x10, [x9, #GL_STATUS]
    cmp x10, #GLS_OK
    b.ne 9f
    mov w11, #CMD_ANY
    cmp w0, w11
    b.eq 1f
    ldr x12, [x9, #GL_CMD_ID]
    cmp x0, x12
    b.ne 9f
1:  ldp x10, x11, [x9, #GL_LINE]
    ldp x12, x13, [x9, #(GL_LINE + 16)]
    stp x10, x11, [x1]
    stp x12, x13, [x1, #16]
    ldr x10, [x9, #GL_ALL_FLAGS]
    ADDR x11, SYM(g_ctx)
    str x10, [x11, #CTX_FLAGS]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret
END(line_command)

// const char *line_value(x0 = const LINE *line, w1 = uint32_t slot):
// Last value for `slot`, "" for a flag that is there, or 0 if absent.
FN(line_value)
    ldr w2, [x0, #L_NOPTIONS]
    cbz w2, 2f
    ldr x3, [x0, #L_OPTIONS]
    mov w1, w1
1:  sub w2, w2, #1
    add x4, x3, x2, lsl #4
    ldr x5, [x4]
    cmp x5, x1
    b.eq 3f
    cbnz w2, 1b
2:  mov x0, #0
    ret
3:  ldr x0, [x4, #8]
    ret
END(line_value)

// uint64_t line_flag(x0 = const LINE *line, w1 = uint32_t slot):
// Count of how many times `slot` appeared in `line` (0 if absent, 1 for a flag, N for repeated/-v).
FN(line_flag)
    ldr w2, [x0, #L_NOPTIONS]
    mov x9, #0
    cbz w2, 3f
    ldr x3, [x0, #L_OPTIONS]
    mov w1, w1
1:  ldr x4, [x3]
    cmp x4, x1
    b.ne 2f
    add x9, x9, #1
2:  add x3, x3, #16
    sub w2, w2, #1
    cbnz w2, 1b
3:  mov x0, x9
    ret
END(line_flag)

// uint64_t line_values(x0 = const LINE *line, w1 = uint32_t slot, x2 = const char ***out):
// Allocates an arena array of all values for `slot` in CLI order into `*out` (0 if count == 0), returns count.
FN(line_values)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // line
    mov w20, w1                     // slot (zero-extended into x20)
    mov x21, x2                     // out
    cbz x21, 1f
    str xzr, [x21]
1:  ldr w9, [x19, #L_NOPTIONS]
    mov x22, #0                     // count
    cbz w9, 8f
    ldr x10, [x19, #L_OPTIONS]
2:  ldr x11, [x10]
    cmp x11, x20
    b.ne 3f
    add x22, x22, #1
3:  add x10, x10, #16
    sub w9, w9, #1
    cbnz w9, 2b
    cbz x22, 8f
    cbz x21, 8f
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x23, x0                     // dst
    ldr w9, [x19, #L_NOPTIONS]
    ldr x10, [x19, #L_OPTIONS]
4:  ldp x11, x12, [x10], #16
    cmp x11, x20
    b.ne 5f
    str x12, [x23], #8
5:  sub w9, w9, #1
    cbnz w9, 4b
8:  mov x0, x22
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(line_values)

// const char *line_global(w0 = uint32_t slot):
// Last value of `slot` from line_read()'s parsed options ("" for a flag), or 0 if absent/unparsed.
FN(line_global)
    ADDR x9, SYM(g_line)
    ldr x10, [x9, #GL_STATUS]
    cmp x10, #GLS_OK
    b.ne 1f
    mov w1, w0
    add x0, x9, #GL_LINE
    b SYM(line_value)
1:  mov x0, #0
    ret
END(line_global)

// ---- Legacy line_options(table, skip, out) for existing read handlers (cmd_show, cmd_list, cmd_ready, cmd_dep) ----

// l_slot_seen(x0 = options ptr, x1 = noptions, x2 = slot): 1 if slot already recorded, else 0
l_slot_seen:
    cbz x1, 2f
1:  ldr x3, [x0]
    cmp x3, x2
    b.eq 3f
    add x0, x0, #16
    sub x1, x1, #1
    cbnz x1, 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// line_options(x0 = const OPTION *table, x1 = uint64_t skip, x2 = LINE *out):
// Parses argv[CTX_CMD + 1 + skip .. argc - 1] into `out` and updates CTX_FLAGS.
// Accepts all 12 global options without polluting `out->options`. Returns 0 or NOT_MINE.
FN(line_options)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = nwords (u64), [sp, #104] = noptions (u64)

    ADDR x19, SYM(g_ctx)
    mov x20, x0                     // table
    mov x21, x2                     // out
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]

    ldr x22, [x19, #CTX_CMD]
    cbz x22, .lo_fail
    ldp x23, x24, [x19, #CTX_ARGC]  // x23 = argc, x24 = argv
    cmp x1, x23
    b.hi .lo_fail
    add x22, x22, #1
    add x22, x22, x1                // start = CTX_CMD + 1 + skip
    cmp x22, x23
    b.hi .lo_fail

    // Pre-pass: verify UTF-8 on remaining args and sum lengths for worst-case option count
    mov x25, x22
    mov x26, #1
.lo_pre:
    cmp x25, x23
    b.ge .lo_alloc
    ldr x0, [x24, x25, lsl #3]
    bl l_utf8_len
    tbnz x0, #63, .lo_fail
    add x26, x26, x0
    add x26, x26, #1
    add x25, x25, #1
    b .lo_pre

.lo_alloc:
    sub x0, x23, x22
    cbz x0, .lo_empty
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #L_WORDS]
    lsl x0, x26, #4
    bl SYM(arena_alloc)
    str x0, [x21, #L_OPTIONS]

    ldr x25, [x19, #CTX_FLAGS]      // x25 = cur_flags
    mov x26, #0                     // x26 = seen_global in THIS frame only (per clap 4.6.7!)
    mov x27, #0                     // x27 = ended (after "--")
    stp xzr, xzr, [sp, #96]

.lo_loop:
    cmp x22, x23
    b.ge .lo_done
    ldr x28, [x24, x22, lsl #3]
    cbnz x27, .lo_pos
    ldrb w0, [x28]
    cmp w0, #'-'
    b.ne .lo_pos
    ldrb w1, [x28, #1]
    cbz w1, .lo_pos
    cmp w1, #'-'
    b.ne .lo_short

    ldrb w2, [x28, #2]
    cbnz w2, .lo_long
    mov x27, #1
    add x22, x22, #1
    b .lo_loop

.lo_pos:
    ldr x0, [sp, #96]
    ldr x1, [x21, #L_WORDS]
    str x28, [x1, x0, lsl #3]
    add x0, x0, #1
    str x0, [sp, #96]
    add x22, x22, #1
    b .lo_loop

.lo_long:
    add x10, x28, #2
1:  ldrb w0, [x10]
    cbz w0, 2f
    cmp w0, #'='
    b.eq 3f
    add x10, x10, #1
    b 1b
2:  sub x9, x10, x28
    mov x10, #0
    b 4f
3:  sub x9, x10, x28
    add x10, x10, #1

4:  cbz x20, .lo_long_global
    mov x11, x20
.lo_ltab:
    ldr x12, [x11]
    cbz x12, .lo_long_global
    mov x0, x28
    mov x1, x9
    mov x2, x12
    bl l_strneq
    cbnz x0, .lo_lmatch
    add x11, x11, #16
    b .lo_ltab

.lo_lmatch:
    ldr w13, [x11, #8]
    ldr w14, [x11, #12]
    cbnz w13, .lo_lval
    cbnz x10, .lo_fail
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    add x2, x0, x1, lsl #4
    ADDR x3, str_empty
    stp x14, x3, [x2]
    add x1, x1, #1
    str x1, [sp, #104]
    ldr x0, [x11]
    ADDR x1, opt_robot
    bl l_streq
    cbz x0, 5f
    orr x25, x25, #F_JSON
5:  add x22, x22, #1
    b .lo_loop

.lo_lval:
    cbnz x10, 6f
    add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
    ldrb w0, [x10]
    cmp w0, #'-'
    b.ne 6f
    ldrb w1, [x10, #1]
    cbnz w1, .lo_fail
6:  ldr x0, [x11]
    ADDR x1, opt_format
    bl l_streq
    cbz x0, 62f
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
    b 64f                           // line_read has checked the value, and format_flags has settled what counts
62: ldr x0, [x11]
    ADDR x1, opt_limit
    bl l_streq
    cbnz x0, 63f
    ldr x0, [x11]
    ADDR x1, opt_sort
    bl l_streq
    cbz x0, 64f
63: ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
64: ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    add x2, x0, x1, lsl #4
    stp x14, x10, [x2]
    add x1, x1, #1
    str x1, [sp, #104]
    add x22, x22, #1
    b .lo_loop

.lo_long_global:
    // Global value options: --actor, --lock-timeout, --db
    mov x0, x28
    mov x1, x9
    ADDR x2, opt_actor
    bl l_strneq
    cbz x0, 701f
    tbnz x26, #8, .lo_fail
    orr x26, x26, #256
    b 705f
701: mov x0, x28
    mov x1, x9
    ADDR x2, opt_lock_timeout
    bl l_strneq
    cbz x0, 702f
    tbnz x26, #9, .lo_fail
    orr x26, x26, #512
    cbnz x10, 7011f
    add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
7011: mov x0, x10
    mov w1, #1
    bl l_parse_u64
    cbnz x0, .lo_fail
    add x22, x22, #1
    b .lo_loop
702: mov x0, x28
    mov x1, x9
    ADDR x2, opt_db
    bl l_strneq
    cbz x0, 709f
    tbnz x26, #10, .lo_fail
    orr x26, x26, #1024
    cbnz x10, 7021f
    add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
7021: ldrb w0, [x10]
    cbz w0, .lo_fail
    add x22, x22, #1
    b .lo_loop
705: // --actor value consumption
    cbnz x10, 706f
    add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
    ldrb w0, [x10]
    cmp w0, #'-'
    b.ne 706f
    ldrb w1, [x10, #1]
    cbnz w1, .lo_fail
706: add x22, x22, #1
    b .lo_loop

709: // Global flags (reject =val)
    cbnz x10, .lo_fail
    mov x0, x28
    ADDR x1, opt_json
    bl l_streq
    cbz x0, 71f
    tbnz x26, #0, .lo_fail
    orr x26, x26, #1
    orr x25, x25, #F_JSON
    add x22, x22, #1
    b .lo_loop
71: mov x0, x28
    ADDR x1, opt_no_db
    bl l_streq
    cbz x0, 72f
    tbnz x26, #1, .lo_fail
    orr x26, x26, #2
    orr x25, x25, #F_NO_DB
    add x22, x22, #1
    b .lo_loop
72: mov x0, x28
    ADDR x1, opt_quiet
    bl l_streq
    cbz x0, 73f
    tbnz x26, #2, .lo_fail
    orr x26, x26, #4
    orr x25, x25, #F_QUIET
    add x22, x22, #1
    b .lo_loop
73: mov x0, x28
    ADDR x1, opt_no_color
    bl l_streq
    cbz x0, 74f
    tbnz x26, #3, .lo_fail
    orr x26, x26, #8
    orr x25, x25, #F_NO_COLOR
    add x22, x22, #1
    b .lo_loop
74: mov x0, x28
    ADDR x1, opt_no_daemon
    bl l_streq
    cbz x0, 75f
    tbnz x26, #4, .lo_fail
    orr x26, x26, #16
    add x22, x22, #1
    b .lo_loop
75: mov x0, x28
    ADDR x1, opt_no_auto_flush
    bl l_streq
    cbz x0, 76f
    tbnz x26, #5, .lo_fail
    orr x26, x26, #32
    add x22, x22, #1
    b .lo_loop
76: mov x0, x28
    ADDR x1, opt_no_auto_import
    bl l_streq
    cbz x0, 77f
    tbnz x26, #6, .lo_fail
    orr x26, x26, #64
    add x22, x22, #1
    b .lo_loop
77: mov x0, x28
    ADDR x1, opt_allow_stale
    bl l_streq
    cbz x0, 78f
    tbnz x26, #7, .lo_fail
    orr x26, x26, #128
    add x22, x22, #1
    b .lo_loop
78: mov x0, x28
    ADDR x1, opt_verbose
    bl l_streq
    cbz x0, .lo_fail
    add x22, x22, #1
    b .lo_loop

.lo_short:
    add x9, x28, #1
.lo_sloop:
    ldrb w10, [x9]
    cbz w10, .lo_snext
    tbnz w10, #7, .lo_fail
    cbz x20, .lo_sglobal
    mov x11, x20
.lo_stab:
    ldr x12, [x11]
    cbz x12, .lo_sglobal
    ldrb w0, [x12]
    cmp w0, #'-'
    b.ne 81f
    ldrb w0, [x12, #1]
    cmp w0, w10
    b.ne 81f
    ldrb w0, [x12, #2]
    cbz w0, .lo_smatch
81: add x11, x11, #16
    b .lo_stab

.lo_smatch:
    ldr w13, [x11, #8]
    ldr w14, [x11, #12]
    cbnz w13, .lo_sval
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    add x2, x0, x1, lsl #4
    ADDR x3, str_empty
    stp x14, x3, [x2]
    add x1, x1, #1
    str x1, [sp, #104]
    add x9, x9, #1
    b .lo_sloop

.lo_sval:
    ldrb w0, [x9, #1]
    cbz w0, 82f
    cmp w0, #'='
    b.ne 83f
    add x10, x9, #2
    b 84f
83: add x10, x9, #1
    b 84f
82: add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
    ldrb w0, [x10]
    cmp w0, #'-'
    b.ne 84f
    ldrb w1, [x10, #1]
    cbnz w1, .lo_fail
84: ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    add x2, x0, x1, lsl #4
    stp x14, x10, [x2]
    add x1, x1, #1
    str x1, [sp, #104]
    add x22, x22, #1
    b .lo_loop

.lo_sglobal:
    cmp w10, #'q'
    b.ne 85f
    tbnz x26, #2, .lo_fail
    orr x26, x26, #4
    orr x25, x25, #F_QUIET
    add x9, x9, #1
    b .lo_sloop
85: cmp w10, #'v'
    b.ne .lo_fail
    add x9, x9, #1
    b .lo_sloop

.lo_snext:
    add x22, x22, #1
    b .lo_loop

.lo_done:
    str x25, [x19, #CTX_FLAGS]
    ldr x0, [sp, #96]
    ldr x1, [sp, #104]
    str w0, [x21, #L_NWORDS]
    str w1, [x21, #L_NOPTIONS]
.lo_empty:
    mov x0, #0
    b .lo_ret
.lo_fail:
    mov x0, #NOT_MINE
.lo_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(line_options)

// ---- Read-only data and generated tables (zero relocations) ----

RODATA
.p2align 2
pow10_table:
    .word 100000000, 10000000, 1000000, 100000, 10000, 1000, 100, 10, 1

str_empty:          .asciz ""
str_help:           .asciz "help"
enum_basic:         .asciz "text|json|toon"
enum_format:        .asciz "text|json|csv|toon"
enum_sort:          .asciz "hybrid|priority|oldest"
val_json:           .asciz "json"
val_text:           .asciz "text"

opt_json:           .asciz "--json"
opt_no_db:          .asciz "--no-db"
opt_quiet:          .asciz "--quiet"
opt_no_color:       .asciz "--no-color"
opt_no_daemon:      .asciz "--no-daemon"
opt_no_auto_flush:  .asciz "--no-auto-flush"
opt_no_auto_import: .asciz "--no-auto-import"
opt_allow_stale:    .asciz "--allow-stale"
opt_verbose:        .asciz "--verbose"
opt_actor:          .asciz "--actor"
opt_lock_timeout:   .asciz "--lock-timeout"
opt_db:             .asciz "--db"
opt_robot:          .asciz "--robot"
opt_format:         .asciz "--format"
opt_limit:          .asciz "--limit"
opt_sort:           .asciz "--sort"

.p2align 2
line_strpool:
    LINE_STRPOOL

.p2align 3
line_cmd_table:
    LINE_CMD_TABLE

.p2align 3
line_global_opts:
    LINE_GLOBAL_OPTS

.p2align 3
line_own_opts:
    LINE_OWN_OPTS

.p2align 2
line_conflicts:
    LINE_CONFLICTS

.p2align 2
line_requires:
    LINE_REQUIRES

NOTE_STACK
