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

// l_parse_u64(x0 = C string, w1 = allow_plus) -> x0 = 0 valid, 1 empty, 2 invalid digit, 3 overflow.
// Leading zeros allowed; checks <= UINT64_MAX (18446744073709551615).
l_parse_u64:
    ldrb w2, [x0]
    cbz w2, 81f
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
    b.hi 82f
    mov x4, #1
    cmp x3, x6
    b.hi 83f
    b.lo 3f
    cmp w2, #5
    b.hi 83f
3:  madd x3, x3, x5, x2
    b 2b
5:  cbz x4, 82f
    mov x0, #0
    ret
81: mov x0, #1                      // empty
    ret
82: mov x0, #2                      // invalid digit
    ret
83: mov x0, #3                      // too large
    ret

// l_parse_i64(x0 = C string, x1 = int64_t *out) -> x0 = 0 valid, 1 empty, 2 invalid digit, 3 too large, 4 too small.
// Optional '+' or '-', >=1 digits, leading zeros allowed, exact INT64_MIN..=INT64_MAX.
l_parse_i64:
    ldrb w2, [x0]
    cbz w2, 81f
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
    b.hi 82f
    mov x4, #1
    cmp x3, x6
    b.hi 83f
    b.lo 3f
    cmp w2, w10
    b.hi 83f
3:  madd x3, x3, x5, x2
    b 2b
5:  cbz x4, 82f
    cbz w9, 6f
    neg x3, x3
6:  cbz x1, 7f
    str x3, [x1]
7:  mov x0, #0
    ret
81: mov x0, #1                      // empty
    ret
82: mov x0, #2                      // invalid digit
    ret
83: mov x0, #3                      // too large
    cbz w9, 84f
    mov x0, #4                      // too small
84: ret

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

// ============================================================================
// Clap 4.6.7 Usage & Error Formatting (fta-fyk.1.1: S64, S80, usage.rt)
// ============================================================================

#define LB_PTR      0
#define LB_LEN      8
#define LB_CAP      16
#define LB_SIZE     24

#define FS_MATCH    0       // const char * (without "--")
#define FS_SUB      8       // const char * (or 0)
#define FS_CANON    16      // u64 canonical OPT_* slot on self (or 0)
#define FS_SIZE     24

// ---- Growable byte buffer (LBUF) ----

// lb_init(x0 = LBUF *b)
lb_init:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #512
    bl SYM(arena_alloc)
    str x0, [x19, #LB_PTR]
    str xzr, [x19, #LB_LEN]
    mov x9, #512
    str x9, [x19, #LB_CAP]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// lb_copy_n(x0 = dst, x1 = src, x2 = len) -> x0 = dst + len. Leaf!
lb_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// lb_push_n(x0 = LBUF *b, x1 = p, x2 = n)
lb_push_n:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    cbz x2, 9f
    mov x19, x0                     // b
    mov x20, x1                     // p
    mov x21, x2                     // n
    ldr x22, [x19, #LB_LEN]         // len
    ldr x23, [x19, #LB_CAP]         // cap
    add x24, x22, x21               // need
    cmp x24, x23
    b.ls 2f
1:  lsl x23, x23, #1
    cmp x23, x24
    b.lo 1b
    mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // new_ptr
    ldr x1, [x19, #LB_PTR]
    mov x2, x22
    bl lb_copy_n
    str x24, [x19, #LB_PTR]
    str x23, [x19, #LB_CAP]
2:  ldr x0, [x19, #LB_PTR]
    add x0, x0, x22
    mov x1, x20
    mov x2, x21
    bl lb_copy_n
    add x22, x22, x21
    str x22, [x19, #LB_LEN]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lb_push_b(x0 = LBUF *b, w1 = byte)
lb_push_b:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl lb_push_n
    ldp x29, x30, [sp], #32
    ret

// lb_push_c(x0 = LBUF *b, x1 = C string)
lb_push_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl l_strlen
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl lb_push_n
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// lb_push_i64(x0 = LBUF *b, x1 = int64_t val)
lb_push_i64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x2, sp, #60                 // end of temp buffer [sp+32..sp+60]
    mov x3, x2
    mov x4, x20                     // unsigned mag
    tbz x20, #63, 1f
    neg x4, x20
1:  mov x5, #10
2:  udiv x6, x4, x5
    msub x7, x6, x5, x4
    add w7, w7, #'0'
    sub x3, x3, #1
    strb w7, [x3]
    mov x4, x6
    cbnz x4, 2b
    tbz x20, #63, 3f
    mov w7, #'-'
    sub x3, x3, #1
    strb w7, [x3]
3:  mov x0, x19
    mov x1, x3
    sub x2, x2, x3
    bl lb_push_n
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lb_finish_note(x0 = LBUF *b) -> x0 = 2. Publishes b into CTX_NOTE and clears CTX_CMD/CTX_OUT. The styles stay in it where standard error
// takes colors. Elsewhere they are taken out as anstream does it, and with them every escape in the words of the user.
lb_finish_note:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #2
    bl SYM(clap_colored)
    cbnz x0, 1f
    ldp x0, x1, [x19, #LB_PTR]
    bl SYM(ansi_strip)
    str x0, [x19, #LB_LEN]
1:  ldp x9, x10, [x19, #LB_PTR]
    ADDR x11, SYM(g_ctx)
    stp x9, x10, [x11, #CTX_NOTE]
    stp xzr, xzr, [x11, #CTX_OUT_PTR]
    str xzr, [x11, #CTX_CMD]
    mov x0, #2
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Exact Rust String::from_utf8_lossy (RFC 3629 maximal subpart -> U+FFFD) ----

// text_lossy(p, n, STR *out) as api.h says
FN(text_lossy)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    bl l_lossy_utf8_n
    ldr x9, [sp, #16]
    stp x0, x1, [x9]
    ldp x29, x30, [sp], #32
    ret
END(text_lossy)

// l_lossy_utf8_n(x0 = src, x1 = n) -> x0 = NUL-terminated arena C string, x1 = byte len.
l_lossy_utf8_n:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // src
    mov x20, x1                     // n
    // Worst case: every invalid byte expands to 3 bytes (U+FFFD) + NUL
    add x0, x20, x20, lsl #1
    add x0, x0, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // dst_start
    mov x22, x0                     // dst_cur
    mov x23, #0                     // i = 0
1:  cmp x23, x20
    b.hs 9f
    ldrb w2, [x19, x23]
    // 1-byte ASCII
    tbnz w2, #7, 2f
    strb w2, [x22], #1
    add x23, x23, #1
    b 1b
2:  // 2-byte: 0xC2..=0xDF + 0x80..=0xBF
    cmp w2, #0xC2
    b.lo 8f
    cmp w2, #0xDF
    b.hi 3f
    add x9, x23, #1
    cmp x9, x20
    b.hs 8f
    ldrb w3, [x19, x9]
    and w10, w3, #0xC0
    cmp w10, #0x80
    b.ne 8f
    strb w2, [x22], #1
    strb w3, [x22], #1
    add x23, x23, #2
    b 1b
3:  // 3-byte: 0xE0..=0xEF
    cmp w2, #0xEF
    b.hi 5f
    add x9, x23, #1
    cmp x9, x20
    b.hs 8f
    ldrb w3, [x19, x9]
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
32: and w10, w3, #0xC0
    cmp w10, #0x80
    b.ne 8f
33: // Byte 1 valid; check byte 2 (if invalid, maximal subpart is 2 bytes)
    add x9, x23, #2
    cmp x9, x20
    b.hs 82f
    ldrb w4, [x19, x9]
    and w10, w4, #0xC0
    cmp w10, #0x80
    b.ne 82f
    strb w2, [x22], #1
    strb w3, [x22], #1
    strb w4, [x22], #1
    add x23, x23, #3
    b 1b
5:  // 4-byte: 0xF0..=0xF4
    cmp w2, #0xF4
    b.hi 8f
    add x9, x23, #1
    cmp x9, x20
    b.hs 8f
    ldrb w3, [x19, x9]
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
52: and w10, w3, #0xC0
    cmp w10, #0x80
    b.ne 8f
53: // Byte 1 valid; check byte 2 (if invalid, maximal subpart is 2 bytes)
    add x9, x23, #2
    cmp x9, x20
    b.hs 82f
    ldrb w4, [x19, x9]
    and w10, w4, #0xC0
    cmp w10, #0x80
    b.ne 82f
    // Byte 2 valid; check byte 3 (if invalid, maximal subpart is 3 bytes)
    add x9, x23, #3
    cmp x9, x20
    b.hs 83f
    ldrb w5, [x19, x9]
    and w10, w5, #0xC0
    cmp w10, #0x80
    b.ne 83f
    strb w2, [x22], #1
    strb w3, [x22], #1
    strb w4, [x22], #1
    strb w5, [x22], #1
    add x23, x23, #4
    b 1b
83: add x23, x23, #1
82: add x23, x23, #1
8:  add x23, x23, #1
    mov w9, #0xEF
    strb w9, [x22], #1
    mov w9, #0xBF
    strb w9, [x22], #1
    mov w9, #0xBD
    strb w9, [x22], #1
    b 1b
9:  strb wzr, [x22]
    mov x0, x21
    sub x1, x22, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_lossy_utf8(x0 = C string) -> x0 = arena C string, x1 = byte len.
l_lossy_utf8:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl l_strlen
    mov x1, x0
    mov x0, x19
    bl l_lossy_utf8_n
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Exact IEEE-754 f64 arithmetic & Jaro similarity (matching strsim 0.11 + clap 4.6.7) ----

// lf64_from_u128(x0 = lo, x1 = hi, w2 = exp_in) -> x0 = sig [2^52..2^53) or 0, w1 = exp (i32). Leaf!
lf64_from_u128:
    orr x9, x0, x1
    cbnz x9, 1f
    mov x0, #0
    mov w1, #0
    ret
1:  cbnz x1, 4f
    // hi == 0
    clz x9, x0
    mov x10, #64
    sub x10, x10, x9                // bits = 64 - clz(lo)
    cmp x10, #53
    b.hi 2f
    // bits <= 53
    mov x11, #53
    sub x11, x11, x10               // sh = 53 - bits
    lsl x0, x0, x11
    sub w1, w2, w11
    ret
2:  // 54 <= bits <= 64: sh = bits - 53 (1..11)
    sub x11, x10, #53
    lsr x3, x0, x11                 // q
    mov x12, #1
    sub x13, x11, #1
    lsl x4, x12, x13                // half = 1 << (sh - 1)
    lsl x12, x12, x11
    sub x12, x12, #1                // mask = (1 << sh) - 1
    and x5, x0, x12                 // rem
    cmp x5, x4
    b.hi 3f
    b.lo 31f
    tbz x3, #0, 31f
3:  add x3, x3, #1
31: add w1, w2, w11
    mov x12, #1
    lsl x12, x12, #53
    cmp x3, x12
    b.ne 32f
    lsr x3, x3, #1
    add w1, w1, #1
32: mov x0, x3
    ret
4:  // hi != 0: bits = 128 - clz(hi), sh = bits - 53 (12..75; in lf64_add always <= 54)
    clz x9, x1
    mov x10, #128
    sub x10, x10, x9                // bits
    sub x11, x10, #53               // sh (12..63)
    mov x12, #64
    sub x12, x12, x11               // 64 - sh
    lsl x3, x1, x12
    lsr x13, x0, x11
    orr x3, x3, x13                 // q
    mov x12, #1
    sub x13, x11, #1
    lsl x4, x12, x13                // half
    lsl x12, x12, x11
    sub x12, x12, #1                // mask
    and x5, x0, x12                 // rem
    cmp x5, x4
    b.hi 5f
    b.lo 51f
    tbz x3, #0, 51f
5:  add x3, x3, #1
51: add w1, w2, w11
    mov x12, #1
    lsl x12, x12, #53
    cmp x3, x12
    b.ne 52f
    lsr x3, x3, #1
    add w1, w1, #1
52: mov x0, x3
    ret

// lf64_add(x0 = a_sig, w1 = a_exp, x2 = b_sig, w3 = b_exp) -> x0 = sig, w1 = exp.
lf64_add:
    cbnz x0, 1f
    mov x0, x2
    mov w1, w3
    ret
1:  cbnz x2, 2f
    ret
2:  // Ensure a_exp >= b_exp
    cmp w1, w3
    b.ge 3f
    mov x9, x0
    mov w10, w1
    mov x0, x2
    mov w1, w3
    mov x2, x9
    mov w3, w10
3:  sxtw x9, w1
    sxtw x10, w3
    sub x11, x9, x10                // diff = hi.exp - lo.exp >= 0
    cmp x11, #54
    b.hs 9f                         // diff >= 54 -> return hi
    // (hi.sig << diff) + lo.sig into (x0 = lo, x1 = hi)
    cbnz x11, 4f
    mov x12, #0
    mov x13, x0
    b 5f
4:  mov x14, #64
    sub x14, x14, x11
    lsr x12, x0, x14                // sh_hi
    lsl x13, x0, x11                // sh_lo
5:  add x0, x13, x2                 // sum_lo
    cmp x0, x13
    cset x14, lo                    // carry
    add x1, x12, x14                // sum_hi
    mov w2, w3                      // lo.exp
    b lf64_from_u128
9:  ret

// lf64_div_u64(x0 = a_sig, w1 = a_exp, x2 = den) -> x0 = sig, w1 = exp. Leaf!
lf64_div_u64:
    cbz x0, 8f
    cbz x2, 8f
    clz x9, x2
    mov x10, #64
    sub x10, x10, x9                // bd = 64 - clz(den) (1..64)
    sub x11, x10, #1                // sh = bd - 1 (0..63)
    sub w1, w1, w11                 // e = a_exp - sh
    // (hi:lo) = a_sig << sh
    cbnz x11, 1f
    mov x3, #0                      // rem = hi = 0
    mov x4, x0                      // lo = a_sig
    b 2f
1:  mov x12, #64
    sub x12, x12, x11
    lsr x3, x0, x12                 // rem = hi
    lsl x4, x0, x11                 // lo
2:  // 64-step restoring 128/64 division: (x3:x4) / x2 -> q in x5, rem in x3
    mov x5, #0                      // q
    mov w6, #64
3:  lsr x7, x3, #63                 // carry
    lsl x3, x3, #1
    lsr x9, x4, #63
    orr x3, x3, x9
    lsl x4, x4, #1
    lsl x5, x5, #1
    cbnz x7, 31f
    cmp x3, x2
    b.lo 32f
31: sub x3, x3, x2
    orr x5, x5, #1
32: subs w6, w6, #1
    b.ne 3b
    // If q < 2^52, do one extra division step (sh += 1, e -= 1)
    mov x12, #1
    lsl x12, x12, #52
    cmp x5, x12
    b.hs 4f
    sub w1, w1, #1
    lsr x7, x3, #63
    lsl x3, x3, #1
    lsl x5, x5, #1
    cbnz x7, 35f
    cmp x3, x2
    b.lo 4f
35: sub x3, x3, x2
    orr x5, x5, #1
4:  // Round to nearest even: twice = rem << 1 (with carry)
    lsr x7, x3, #63
    lsl x9, x3, #1
    cbnz x7, 41f
    cmp x9, x2
    b.hi 41f
    b.lo 42f
    tbz x5, #0, 42f
41: add x5, x5, #1
42: mov x12, #1
    lsl x12, x12, #53
    cmp x5, x12
    b.ne 43f
    lsr x5, x5, #1
    add w1, w1, #1
43: mov x0, x5
    ret
8:  mov x0, #0
    mov w1, #0
    ret

// lf64_gt(x0 = a_sig, w1 = a_exp, x2 = b_sig, w3 = b_exp) -> x0 = 1 if a > b else 0. Leaf!
lf64_gt:
    cbz x0, 8f
    cbz x2, 7f
    cmp w1, w3
    b.gt 7f
    b.lt 8f
    cmp x0, x2
    cset x0, hi
    ret
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// l_utf8_to_u32(x0 = valid UTF-8 C string, x1 = u32 *out) -> x0 = char count. Leaf!
l_utf8_to_u32:
    mov x2, #0                      // count
1:  ldrb w3, [x0]
    cbz w3, 9f
    tbnz w3, #7, 2f
    str w3, [x1, x2, lsl #2]
    add x0, x0, #1
    add x2, x2, #1
    b 1b
2:  cmp w3, #0xE0
    b.hs 3f
    and w4, w3, #0x1F
    ldrb w5, [x0, #1]
    and w5, w5, #0x3F
    lsl w4, w4, #6
    orr w4, w4, w5
    str w4, [x1, x2, lsl #2]
    add x0, x0, #2
    add x2, x2, #1
    b 1b
3:  cmp w3, #0xF0
    b.hs 4f
    and w4, w3, #0x0F
    ldrb w5, [x0, #1]
    ldrb w6, [x0, #2]
    and w5, w5, #0x3F
    and w6, w6, #0x3F
    lsl w4, w4, #12
    orr w4, w4, w5, lsl #6
    orr w4, w4, w6
    str w4, [x1, x2, lsl #2]
    add x0, x0, #3
    add x2, x2, #1
    b 1b
4:  and w4, w3, #0x07
    ldrb w5, [x0, #1]
    ldrb w6, [x0, #2]
    ldrb w7, [x0, #3]
    and w5, w5, #0x3F
    and w6, w6, #0x3F
    and w7, w7, #0x3F
    lsl w4, w4, #18
    orr w4, w4, w5, lsl #12
    orr w4, w4, w6, lsl #6
    orr w4, w4, w7
    str w4, [x1, x2, lsl #2]
    add x0, x0, #4
    add x2, x2, #1
    b 1b
9:  mov x0, x2
    ret

// l_jaro_f64(x0 = a_cstr, x1 = b_cstr) -> x0 = sig, w1 = exp.
// Both inputs must be valid UTF-8 (use l_lossy_utf8 on raw argv first).
l_jaro_f64:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // a_cstr
    mov x20, x1                     // b_cstr
    bl l_strlen
    add x0, x0, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x21, x0                     // av (u32*)
    mov x0, x19
    mov x1, x21
    bl l_utf8_to_u32
    mov x22, x0                     // la

    mov x0, x20
    bl l_strlen
    add x0, x0, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x23, x0                     // bv (u32*)
    mov x0, x20
    mov x1, x23
    bl l_utf8_to_u32
    mov x24, x0                     // lb

    orr x9, x22, x24
    cbnz x9, 1f
    // Both empty -> 1.0 = (1 << 52, -52)
    mov x0, #1
    lsl x0, x0, #52
    mov w1, #-52
    b .jf_ret
1:  cbz x22, .jf_zero
    cbz x24, .jf_zero

    // Allocate af (la bytes) and bf (lb bytes), both zeroed by arena_alloc
    mov x0, x22
    bl SYM(arena_alloc)
    mov x25, x0                     // af
    mov x0, x24
    bl SYM(arena_alloc)
    mov x26, x0                     // bf

    // search_range = saturating_sub(max(la, lb) / 2, 1)
    cmp x22, x24
    csel x9, x24, x22, lo
    lsr x9, x9, #1
    mov x10, #0
    cbz x9, 2f
    sub x10, x9, #1
2:  // Matching pass
    mov x27, #0                     // matches
    mov x11, #0                     // i
21: cmp x11, x22
    b.hs 3f
    ldr w12, [x21, x11, lsl #2]     // ca = av[i]
    // lo = i.saturating_sub(search_range)
    mov x13, #0
    cmp x11, x10
    b.lo 22f
    sub x13, x11, x10
22: // hi = min(i + search_range + 1, lb)
    add x14, x11, x10
    add x14, x14, #1
    cmp x14, x24
    csel x14, x24, x14, hi
    mov x15, x13                    // j
23: cmp x15, x14
    b.hs 25f
    ldrb w16, [x26, x15]
    cbnz w16, 24f
    ldr w17, [x23, x15, lsl #2]
    cmp w12, w17
    b.ne 24f
    mov w16, #1
    strb w16, [x25, x11]
    strb w16, [x26, x15]
    add x27, x27, #1
    b 25f
24: add x15, x15, #1
    b 23b
25: add x11, x11, #1
    b 21b

3:  cbz x27, .jf_zero
    // Transpositions pass
    mov x28, #0                     // trans
    mov x11, #0                     // ai
    mov x12, #0                     // bi
31: cmp x11, x22
    b.hs 4f
    ldrb w13, [x25, x11]
    cbz w13, 34f
32: cmp x12, x24
    b.hs 33f
    ldrb w14, [x26, x12]
    cbnz w14, 33f
    add x12, x12, #1
    b 32b
33: ldr w15, [x21, x11, lsl #2]
    ldr w16, [x23, x12, lsl #2]
    cmp w15, w16
    b.eq 331f
    add x28, x28, #1
331: add x12, x12, #1
34: add x11, x11, #1
    b 31b

4:  lsr x28, x28, #1                // trans /= 2
    // mf = lf64_from_u128(matches, 0, 0)
    mov x0, x27
    mov x1, #0
    mov w2, #0
    bl lf64_from_u128
    str x0, [sp, #96]               // mf_sig
    str w1, [sp, #104]              // mf_exp
    // t1 = mf / la
    mov x2, x22
    bl lf64_div_u64
    str x0, [sp, #112]              // t1_sig
    str w1, [sp, #120]              // t1_exp
    // t2 = mf / lb
    ldr x0, [sp, #96]
    ldr w1, [sp, #104]
    mov x2, x24
    bl lf64_div_u64
    // sum12 = t1 + t2
    mov x2, x0
    mov w3, w1
    ldr x0, [sp, #112]
    ldr w1, [sp, #120]
    bl lf64_add
    str x0, [sp, #112]
    str w1, [sp, #120]
    // t3 = lf64_from_u128(matches - trans, 0, 0) / matches
    sub x0, x27, x28
    mov x1, #0
    mov w2, #0
    bl lf64_from_u128
    mov x2, x27
    bl lf64_div_u64
    // sum = sum12 + t3
    mov x2, x0
    mov w3, w1
    ldr x0, [sp, #112]
    ldr w1, [sp, #120]
    bl lf64_add
    // result = sum / 3
    mov x2, #3
    bl lf64_div_u64
    b .jf_ret

.jf_zero:
    mov x0, #0
    mov w1, #0
.jf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// l_did_you_mean(x0 = needle, x1 = const char **cands, x2 = ncands, x3 = const char ***out_arr) -> x0 = nout.
// Exact clap suggestions::did_you_mean: Jaro > 0.7, stable ascending order (best is last).
l_did_you_mean:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // needle
    mov x20, x1                     // cands
    mov x21, x2                     // ncands
    mov x22, x3                     // out_arr**
    str xzr, [x22]
    cbz x21, .dym_zero

    // Allocate scored arrays (sig: u64, exp: i32, val: const char*)
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // sigs
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // exps
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // vals
    mov x26, #0                     // nout
    mov x27, #0                     // i
    // Threshold 0.7_f64 = (6305039478318694 = 0x0016666666666666, -53)
    movz x28, #0x6666
    movk x28, #0x6666, lsl #16
    movk x28, #0x6666, lsl #32
    movk x28, #0x0016, lsl #48

1:  cmp x27, x21
    b.hs 8f
    ldr x1, [x20, x27, lsl #3]
    mov x0, x19
    bl l_jaro_f64
    str x0, [sp, #96]               // conf_sig
    str w1, [sp, #104]              // conf_exp
    mov x2, x28
    mov w3, #-53
    bl lf64_gt
    cbz x0, 5f
    // Find insertion pos: first pos where scored[pos] > conf
    mov x9, #0
2:  cmp x9, x26
    b.hs 3f
    ldr x0, [x23, x9, lsl #3]
    ldr w1, [x24, x9, lsl #2]
    ldr x2, [sp, #96]
    ldr w3, [sp, #104]
    str x9, [sp, #112]
    bl lf64_gt
    ldr x9, [sp, #112]
    cbnz x0, 3f
    add x9, x9, #1
    b 2b
3:  // Shift [pos .. nout-1] right by 1
    mov x10, x26
4:  cmp x10, x9
    b.ls 41f
    sub x11, x10, #1
    ldr x12, [x23, x11, lsl #3]
    str x12, [x23, x10, lsl #3]
    ldr w12, [x24, x11, lsl #2]
    str w12, [x24, x10, lsl #2]
    ldr x12, [x25, x11, lsl #3]
    str x12, [x25, x10, lsl #3]
    mov x10, x11
    b 4b
41: ldr x12, [sp, #96]
    str x12, [x23, x9, lsl #3]
    ldr w12, [sp, #104]
    str w12, [x24, x9, lsl #2]
    ldr x12, [x20, x27, lsl #3]
    str x12, [x25, x9, lsl #3]
    add x26, x26, #1
5:  add x27, x27, #1
    b 1b

8:  str x25, [x22]
    mov x0, x26
    b .dym_ret
.dym_zero:
    mov x0, #0
.dym_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ---- Usage table lookup helpers ----

// l_ucmd_row(x0 = cmd_id) -> x0 = const UCMD_ROW*. Leaf!
l_ucmd_row:
    ADDR x9, line_ucmds
    add x0, x9, x0, lsl #5          // UCR_SIZE == 32
    ret

// l_find_uopt(x0 = cmd_id, w1 = slot) -> x0 = const UOPT_ROW* or 0. Leaf!
l_find_uopt:
    ADDR x9, line_ucmds
    add x9, x9, x0, lsl #5
    ldrh w10, [x9, #UCR_UOPT_START]
    ldrh w11, [x9, #UCR_UOPT_COUNT]
    ADDR x12, line_uopts
    add x12, x12, x10, lsl #4       // UOR_SIZE == 16
1:  cbz w11, 9f
    ldrh w13, [x12, #UOR_SLOT]
    cmp w13, w1
    b.eq 8f
    add x12, x12, #UOR_SIZE
    sub w11, w11, #1
    b 1b
8:  mov x0, x12
    ret
9:  mov x0, #0
    ret

// l_opt_styl(x0 = cmd_id, w1 = slot) -> x0 = stylized C string (falls back to --now/--jsonl).
l_opt_styl:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov w19, w1
    bl l_find_uopt
    cbz x0, 1f
    ldrh w9, [x0, #UOR_STYL_OFF]
    ADDR x10, line_ustrpool
    add x0, x10, x9
    b 9f
1:  cmp w19, #OPT_NOW
    b.ne 2f
    ADDR x0, str_opt_now
    b 9f
2:  ADDR x0, str_opt_jsonl
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// l_pos_raw(x0 = cmd_id, w1 = pos_idx) -> x0 = raw C string ("" if none). Leaf!
l_pos_raw:
    ADDR x9, line_ucmds
    add x9, x9, x0, lsl #5
    cbnz w1, 1f
    ldrh w10, [x9, #UCR_POS0_RAW]
    b 2f
1:  ldrh w10, [x9, #UCR_POS1_RAW]
2:  ADDR x11, line_ustrpool
    add x0, x11, x10
    ret

// l_push_pos_req(x0 = LBUF *b, x1 = raw C string): "[X]..." -> "<X>...", "[X]" -> "<X>", else raw.
l_push_pos_req:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl l_strlen
    mov x21, x0                     // n
    cmp x21, #2
    b.lo 5f
    ldrb w9, [x20]
    cmp w9, #'['
    b.ne 5f
    // Check "]..." suffix (len >= 5)
    cmp x21, #5
    b.lo 2f
    sub x10, x21, #4
    ldrb w9, [x20, x10]
    cmp w9, #']'
    b.ne 2f
    add x11, x10, #1
    ldrb w9, [x20, x11]
    cmp w9, #'.'
    b.ne 2f
    // Emit '<' + raw[1..n-4] + ">..."
    mov x0, x19
    mov w1, #'<'
    bl lb_push_b
    mov x0, x19
    add x1, x20, #1
    sub x2, x21, #5
    bl lb_push_n
    mov x0, x19
    ADDR x1, str_gt_dots
    bl lb_push_c
    b 9f
2:  sub x10, x21, #1
    ldrb w9, [x20, x10]
    cmp w9, #']'
    b.ne 5f
    mov x0, x19
    mov w1, #'<'
    bl lb_push_b
    mov x0, x19
    add x1, x20, #1
    sub x2, x21, #2
    bl lb_push_n
    mov x0, x19
    mov w1, #'>'
    bl lb_push_b
    b 9f
5:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl lb_push_n
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// l_push_pos_nobracket(x0 = LBUF *b, x1 = raw C string): strips trailing "..." and outer <>/[].
l_push_pos_nobracket:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl l_strlen
    mov x21, x0
    cmp x21, #3
    b.lo 1f
    sub x9, x21, #3
    ldrb w10, [x20, x9]
    cmp w10, #'.'
    b.ne 1f
    add x9, x9, #1
    ldrb w10, [x20, x9]
    cmp w10, #'.'
    b.ne 1f
    add x9, x9, #1
    ldrb w10, [x20, x9]
    cmp w10, #'.'
    b.ne 1f
    sub x21, x21, #3
1:  cmp x21, #2
    b.lo 2f
    ldrb w9, [x20]
    sub x10, x21, #1
    ldrb w11, [x20, x10]
    cmp w9, #'<'
    b.ne 11f
    cmp w11, #'>'
    b.eq 12f
11: cmp w9, #'['
    b.ne 2f
    cmp w11, #']'
    b.ne 2f
12: add x20, x20, #1
    sub x21, x21, #2
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl lb_push_n
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// l_push_arg_disp(x0 = LBUF *b, x1 = cmd_id, w2 = key_u16)
l_push_arg_disp:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov w9, #CONF_POS0
    cmp w2, w9
    b.hs 1f
    mov x0, x1
    mov w1, w2
    bl l_opt_styl
    b 2f
1:  sub w2, w2, w9
    mov x0, x1
    mov w1, w2
    bl l_pos_raw
2:  mov x1, x0
    mov x0, x19
    bl lb_push_c
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// l_all_long_names(x0 = cmd_id, x1 = const char ***out_names, x2 = u16 **out_slots) -> x0 = count.
l_all_long_names:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // out_names**
    mov x21, x2                     // out_slots**
    bl l_ucmd_row
    ldrh w22, [x0, #UCR_UOPT_START]
    ldrh w23, [x0, #UCR_UOPT_COUNT]
    // Upper bound on names = count * 2 + 16 (at most 9 aliases across all 102 cmds)
    lsl x0, x23, #1
    add x0, x0, #16
    mov x24, x0
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // names
    lsl x0, x24, #1
    bl SYM(arena_alloc)
    mov x26, x0                     // slots

    ADDR x9, line_uopts
    add x9, x9, x22, lsl #4         // uopt ptr
    ADDR x10, line_ustrpool
    ADDR x11, line_ualiases
    mov x12, #0                     // nout
1:  cbz w23, 8f
    ldrh w13, [x9, #UOR_LONG_OFF]
    ldrh w14, [x9, #UOR_SLOT]
    add x15, x10, x13
    str x15, [x25, x12, lsl #3]
    strh w14, [x26, x12, lsl #1]
    add x12, x12, #1
    ldrb w16, [x9, #UOR_AL_COUNT]
    cbz w16, 3f
    ldrh w17, [x9, #UOR_AL_START]
2:  ldrh w13, [x11, x17, lsl #1]
    add x15, x10, x13
    str x15, [x25, x12, lsl #3]
    strh w14, [x26, x12, lsl #1]
    add x12, x12, #1
    add w17, w17, #1
    sub w16, w16, #1
    cbnz w16, 2b
3:  add x9, x9, #UOR_SIZE
    sub w23, w23, #1
    b 1b
8:  str x25, [x20]
    cbz x21, 9f
    str x26, [x21]
9:  mov x0, x12
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_did_you_mean_flag(x0 = cmd_id, x1 = name_disp, x2 = const char **rem, x3 = nrem, x4 = FSUG *out) -> x0 = 1 found, 0 else.
l_did_you_mean_flag:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // name_disp
    mov x21, x2                     // rem
    mov x22, x3                     // nrem
    mov x23, x4                     // FSUG *out
    stp xzr, xzr, [x23, #0]
    str xzr, [x23, #16]

    // 1. Try current command's long names + aliases
    mov x0, x19
    add x1, sp, #96                 // names**
    add x2, sp, #104                // slots**
    bl l_all_long_names
    mov x2, x0
    mov x0, x20
    ldr x1, [sp, #96]
    add x3, sp, #112                // matches**
    bl l_did_you_mean
    cbz x0, 2f
    // Pop last match
    sub x0, x0, #1
    ldr x9, [sp, #112]
    ldr x24, [x9, x0, lsl #3]       // best_cand (const char *)
    str x24, [x23, #FS_MATCH]
    // Find canonical slot for best_cand by pointer match in names[]
    mov x0, x19
    bl l_ucmd_row
    ldr x9, [sp, #96]
    ldr x10, [sp, #104]
    mov x11, #0
1:  ldr x12, [x9, x11, lsl #3]
    cmp x12, x24
    b.eq 11f
    add x11, x11, #1
    b 1b
11: ldrh w13, [x10, x11, lsl #1]
    str x13, [x23, #FS_CANON]
    mov x0, #1
    b .dymf_ret

2:  // 2. Look for earliest subcommand in rem[0..nrem-1] that has a similar long flag
    cbz x22, .dymf_none
    mov x0, x19
    bl l_ucmd_row
    ldrh w24, [x0, #UCR_SUB_START]
    ldrh w25, [x0, #UCR_SUB_COUNT]
    cbz w25, .dymf_none
    mov x26, #-1                    // best_pos (u64 max)
    str xzr, [sp, #120]             // best_cand
    str xzr, [sp, #128]             // best_sub
    mov w27, #0                     // si = 0
21: cmp w27, w25
    b.hs 6f
    add w9, w24, w27
    ADDR x10, line_usubs
    add x10, x10, x9, lsl #2        // USR_SIZE == 4
    ldrh w28, [x10, #USR_CHILD_CMD]
    cmp w28, #LINE_CMD_COUNT
    b.hs 29f                        // skip help (0xFFFF) and aliases (0xFFFE)
    ldrh w9, [x10, #USR_NAME_OFF]
    ADDR x10, line_ustrpool
    add x10, x10, x9                // sub_name
    str x10, [sp, #136]
    // Find earliest occurrence of sub_name in rem[0..nrem-1]
    mov x19, #0                     // ri (x19 no longer needed for cmd_id!)
22: cmp x19, x22
    b.hs 29f
    ldr x0, [x21, x19, lsl #3]
    ldr x1, [sp, #136]
    bl l_streq
    cbnz x0, 23f
    add x19, x19, #1
    b 22b
23: // Found at ri = x19; skip if ri >= best_pos
    cmp x19, x26
    b.hs 29f
    // Check did_you_mean on child_cid = x28
    mov x0, x28
    add x1, sp, #96
    mov x2, #0
    bl l_all_long_names
    mov x2, x0
    mov x0, x20
    ldr x1, [sp, #96]
    add x3, sp, #112
    bl l_did_you_mean
    cbz x0, 29f
    sub x0, x0, #1
    ldr x9, [sp, #112]
    ldr x10, [x9, x0, lsl #3]
    mov x26, x19
    str x10, [sp, #120]
    ldr x11, [sp, #136]
    str x11, [sp, #128]
29: add w27, w27, #1
    b 21b

6:  ldr x9, [sp, #120]
    cbz x9, .dymf_none
    str x9, [x23, #FS_MATCH]
    ldr x10, [sp, #128]
    str x10, [x23, #FS_SUB]
    mov x0, #1
    b .dymf_ret
.dymf_none:
    mov x0, #0
.dymf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ---- Smart Usage & Unneeded Attached Usage ----

// l_u16_has(x0 = u16 *arr, w1 = n, w2 = target) -> x0 = 1 if present, else 0. Leaf!
l_u16_has:
    mov w9, #0
1:  cmp w9, w1
    b.hs 8f
    ldrh w10, [x0, x9, lsl #1]
    cmp w10, w2
    b.eq 7f
    add w9, w9, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// l_u16_push_uniq(x0 = u16 *arr, x1 = u32 *n, w2 = item, w3 = cap). Leaf!
l_u16_push_uniq:
    ldr w9, [x1]
    mov w10, #0
1:  cmp w10, w9
    b.hs 2f
    ldrh w11, [x0, x10, lsl #1]
    cmp w11, w2
    b.eq 9f
    add w10, w10, #1
    b 1b
2:  cmp w9, w3
    b.hs 9f
    strh w2, [x0, x9, lsl #1]
    add w9, w9, #1
    str w9, [x1]
9:  ret

// l_split_used(x0 = cmd_id, x1 = u16 *used, w2 = nused, x3 = u16 *out_opts, x4 = u32 *out_pos_mask) -> x0 = nopts. Leaf!
// Excludes port-only --now / --jsonl at CMD_ROOT.
l_split_used:
    mov w9, #0                      // nopts
    mov w10, #0                     // pos_mask
    mov w11, #0                     // i
1:  cmp w11, w2
    b.hs 8f
    ldrh w12, [x1, x11, lsl #1]
    mov w13, #CONF_POS0
    cmp w12, w13
    b.hs 3f
    // Option slot: skip port-only at CMD_ROOT
    cbnz x0, 2f
    cmp w12, #OPT_NOW
    b.eq 4f
    cmp w12, #OPT_JSONL
    b.eq 4f
2:  // Deduplicate into out_opts
    mov w14, #0
21: cmp w14, w9
    b.hs 22f
    ldrh w15, [x3, x14, lsl #1]
    cmp w15, w12
    b.eq 4f
    add w14, w14, #1
    b 21b
22: cmp w9, #256
    b.hs 4f
    strh w12, [x3, x9, lsl #1]
    add w9, w9, #1
    b 4f
3:  sub w12, w12, w13
    mov w14, #1
    lsl w14, w14, w12
    orr w10, w10, w14
4:  add w11, w11, #1
    b 1b
8:  str w10, [x4]
    mov x0, x9
    ret

// l_build_smart_usage(x0 = LBUF *b, x1 = cmd_id, x2 = u16 *extra_req, w3 = nextra, x4 = u16 *used_opts, w5 = nused_opts, w6 = pos_mask)
l_build_smart_usage:
    sub sp, sp, #624
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // b
    mov x20, x1                     // cmd_id
    mov x21, x2                     // extra_req
    mov w22, w3                     // nextra
    mov x23, x4                     // used_opts
    mov w24, w5                     // nused_opts
    mov w25, w6                     // pos_mask

    mov x0, x20
    bl l_ucmd_row
    mov x26, x0                     // ucmd_row

    // If used_opts empty and pos_mask == 0 -> default_usage
    orr w9, w24, w25
    cbnz w9, 1f
    ldrh w9, [x26, #UCR_USAGE_OFF]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x19
    bl lb_push_c
    b .bsu_ret

1:  // Collect unique req_opts into [sp+112 .. sp+623] (up to 256 u16s), count at [sp+96]
    str wzr, [sp, #96]
    add x27, sp, #112
    // 1a. static_req_opts
    ldrh w9, [x26, #UCR_SREQ_START]
    ldrb w10, [x26, #UCR_SREQ_COUNT]
    ADDR x11, line_usreqs
    add x11, x11, x9, lsl #1
    str x11, [sp, #104]
    str w10, [sp, #100]
    mov w28, #0
11: ldr w10, [sp, #100]
    cmp w28, w10
    b.hs 12f
    ldr x11, [sp, #104]
    ldrh w2, [x11, x28, lsl #1]
    mov x0, x27
    add x1, sp, #96
    mov w3, #256
    bl l_u16_push_uniq
    add w28, w28, #1
    b 11b
12: // 1b. extra_req_opts
    mov w28, #0
13: cmp w28, w22
    b.hs 14f
    ldrh w2, [x21, x28, lsl #1]
    mov x0, x27
    add x1, sp, #96
    mov w3, #256
    bl l_u16_push_uniq
    add w28, w28, #1
    b 13b
14: // 1c. used_opts
    mov w28, #0
15: cmp w28, w24
    b.hs 2f
    ldrh w2, [x23, x28, lsl #1]
    mov x0, x27
    add x1, sp, #96
    mov w3, #256
    bl l_u16_push_uniq
    add w28, w28, #1
    b 15b

2:  // Emit bin_name
    ldrh w9, [x26, #UCR_BIN_OFF]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x19
    bl lb_push_c

    // Emit each req_opt stylized
    ldr w28, [sp, #96]              // nreq
    mov w22, #0                     // i
21: cmp w22, w28
    b.hs 3f
    mov x0, x19
    mov w1, #' '
    bl lb_push_b
    ldrh w1, [x27, x22, lsl #1]
    mov x0, x20
    bl l_opt_styl
    mov x1, x0
    mov x0, x19
    bl lb_push_c
    add w22, w22, #1
    b 21b

3:  // Emit positionals (0 .. pos_count-1)
    mov x0, x20
    bl l_cmd_row
    ldrb w28, [x0, #CR_POS_COUNT]
    ldrh w21, [x0, #CR_FLAGS]       // cflags
    mov w22, #0                     // pi
31: cmp w22, w28
    b.hs 4f
    mov x0, x19
    mov w1, #' '
    bl lb_push_b
    mov x0, x20
    mov w1, w22
    bl l_pos_raw
    mov x27, x0                     // raw positional C string
    // is_used = pos.required || ((pos_mask >> pi) & 1)
    mov w9, #0
    cbnz w22, 32f
    tst w21, #CF_POS0_REQ
    cset w9, ne
    b 33f
32: tst w21, #CF_POS1_REQ
    cset w9, ne
33: lsr w10, w25, w22
    and w10, w10, #1
    orr w9, w9, w10
    mov x0, x19
    mov x1, x27
    cbz w9, 34f
    bl l_push_pos_req
    b 35f
34: bl lb_push_c
35: add w22, w22, #1
    b 31b

4:  // If UCF_SUBCMD_REQ: append " <COMMAND>"
    ldrb w9, [x26, #UCR_FLAGS]
    tbz w9, #1, .bsu_ret
    mov x0, x19
    ADDR x1, str_sp_cmd
    bl lb_push_c

.bsu_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #624
    ret

// l_opt_in_group(x0 = cmd_id, w1 = slot) -> x0 = 1 if UOF_IN_GROUP set, else 0.
l_opt_in_group:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl l_find_uopt
    cbz x0, 8f
    ldrb w0, [x0, #UOR_FLAGS]
    and w0, w0, #UOF_IN_GROUP
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// l_build_unneeded_attached_usage(x0 = LBUF *b, x1 = cmd_id, x2 = u16 *prior_opts, w3 = nprior, w4 = pos_mask, w5 = attached_slot)
l_build_unneeded_attached_usage:
    sub sp, sp, #640
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // b
    mov x20, x1                     // cmd_id
    mov x21, x2                     // prior_opts
    mov w22, w3                     // nprior
    mov w23, w4                     // pos_mask
    mov w24, w5                     // attached_slot

    mov x0, x20
    bl l_ucmd_row
    mov x25, x0                     // ucmd_row

    // struct_group_active (w26)
    mov w26, #0
    ldrb w9, [x25, #UCR_FLAGS]
    tbz w9, #0, 1f                  // UCF_POS_IN_GROUP == 1
    cbz w23, 1f
    mov w26, #1
    b 2f
1:  mov w28, #0
11: cmp w28, w22
    b.hs 2f
    mov x0, x20
    ldrh w1, [x21, x28, lsl #1]
    bl l_opt_in_group
    cbz x0, 12f
    mov w26, #1
    b 2f
12: add w28, w28, #1
    b 11b

2:  // sync_action_active (w27): cmd_id == CMD_SYNC && OPT_FLUSH_ONLY in prior_opts
    mov w27, #0
    cmp x20, #CMD_SYNC
    b.ne 3f
    mov x0, x21
    mov w1, w22
    mov w2, #OPT_FLUSH_ONLY
    bl l_u16_has
    mov w27, w0

3:  // If neither group active -> plain smart_usage(prior_opts + [attached_slot])
    orr w9, w26, w27
    cbnz w9, 4f
    str wzr, [sp, #96]
    add x28, sp, #128
    mov w9, #0
    str w9, [sp, #100]
31: ldr w9, [sp, #100]
    cmp w9, w22
    b.hs 32f
    ldrh w2, [x21, x9, lsl #1]
    mov x0, x28
    add x1, sp, #96
    mov w3, #256
    bl l_u16_push_uniq
    ldr w9, [sp, #100]
    add w9, w9, #1
    str w9, [sp, #100]
    b 31b
32: mov x0, x28
    add x1, sp, #96
    mov w2, w24
    mov w3, #256
    bl l_u16_push_uniq
    mov x0, x19
    mov x1, x20
    mov x2, #0
    mov w3, #0
    mov x4, x28
    ldr w5, [sp, #96]
    mov w6, w23
    bl l_build_smart_usage
    b .bua_ret

4:  // Collect non-group req_opts into [sp+128], count at [sp+96]
    str wzr, [sp, #96]
    // 4a. static_req_opts
    ldrh w9, [x25, #UCR_SREQ_START]
    ldrb w10, [x25, #UCR_SREQ_COUNT]
    str w9, [sp, #100]
    str w10, [sp, #104]
    mov w28, #0
41: ldr w10, [sp, #104]
    cmp w28, w10
    b.hs 42f
    ldr w9, [sp, #100]
    add w9, w9, w28
    ADDR x11, line_usreqs
    ldrh w12, [x11, x9, lsl #1]
    str w12, [sp, #108]
    cbz w26, 411f
    mov x0, x20
    mov w1, w12
    bl l_opt_in_group
    cbnz x0, 413f
411: cbz w27, 412f
    ldr w12, [sp, #108]
    cmp w12, #OPT_FLUSH_ONLY
    b.eq 413f
412: add x0, sp, #128
    add x1, sp, #96
    ldr w2, [sp, #108]
    mov w3, #256
    bl l_u16_push_uniq
413: add w28, w28, #1
    b 41b

42: // 4b. prior_opts
    mov w28, #0
43: cmp w28, w22
    b.hs 44f
    ldrh w12, [x21, x28, lsl #1]
    str w12, [sp, #108]
    cbz w26, 431f
    mov x0, x20
    mov w1, w12
    bl l_opt_in_group
    cbnz x0, 433f
431: cbz w27, 432f
    ldr w12, [sp, #108]
    cmp w12, #OPT_FLUSH_ONLY
    b.eq 433f
432: add x0, sp, #128
    add x1, sp, #96
    ldr w2, [sp, #108]
    mov w3, #256
    bl l_u16_push_uniq
433: add w28, w28, #1
    b 43b

44: // 4c. attached_slot
    cbz w26, 441f
    mov x0, x20
    mov w1, w24
    bl l_opt_in_group
    cbnz x0, 5f
441: cbz w27, 442f
    cmp w24, #OPT_FLUSH_ONLY
    b.eq 5f
442: add x0, sp, #128
    add x1, sp, #96
    mov w2, w24
    mov w3, #256
    bl l_u16_push_uniq

5:  // Emit bin_name + non-group req_opts
    ldrh w9, [x25, #UCR_BIN_OFF]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x19
    bl lb_push_c

    mov w28, #0
51: ldr w9, [sp, #96]
    cmp w28, w9
    b.hs 6f
    mov x0, x19
    mov w1, #' '
    bl lb_push_b
    add x10, sp, #128
    ldrh w1, [x10, x28, lsl #1]
    mov x0, x20
    bl l_opt_styl
    mov x1, x0
    mov x0, x19
    bl lb_push_c
    add w28, w28, #1
    b 51b

6:  // If struct_group_active: emit " <member1|member2|...>"
    cbz w26, 7f
    mov w28, #0                     // emitted count (in [sp+100])
    str wzr, [sp, #100]
    // First positionals if UCF_POS_IN_GROUP
    ldrb w9, [x25, #UCR_FLAGS]
    tbz w9, #0, 62f
    mov x0, x20
    bl l_cmd_row
    ldrb w22, [x0, #CR_POS_COUNT]   // reuse w22 (prior_opts no longer needed)
    mov w28, #0
61: cmp w28, w22
    b.hs 62f
    ldr w9, [sp, #100]
    cbnz w9, 611f
    mov x0, x19
    ADDR x1, str_sp_lt
    bl lb_push_c
    b 612f
611: mov x0, x19
    mov w1, #'|'
    bl lb_push_b
612: mov x0, x20
    mov w1, w28
    bl l_pos_raw
    mov x1, x0
    mov x0, x19
    bl l_push_pos_nobracket
    ldr w9, [sp, #100]
    add w9, w9, #1
    str w9, [sp, #100]
    add w28, w28, #1
    b 61b
62: // Then all uopts with UOF_IN_GROUP
    ldrh w21, [x25, #UCR_UOPT_START] // reuse x21/w22
    ldrh w22, [x25, #UCR_UOPT_COUNT]
    mov w28, #0
63: cmp w28, w22
    b.hs 64f
    add w9, w21, w28
    ADDR x10, line_uopts
    add x10, x10, x9, lsl #4
    ldrb w11, [x10, #UOR_FLAGS]
    tbz w11, #0, 639f
    ldrh w12, [x10, #UOR_STYL_OFF]
    str w12, [sp, #108]
    ldr w9, [sp, #100]
    cbnz w9, 631f
    mov x0, x19
    ADDR x1, str_sp_lt
    bl lb_push_c
    b 632f
631: mov x0, x19
    mov w1, #'|'
    bl lb_push_b
632: ldr w12, [sp, #108]
    ADDR x10, line_ustrpool
    add x1, x10, x12
    mov x0, x19
    bl lb_push_c
    ldr w9, [sp, #100]
    add w9, w9, #1
    str w9, [sp, #100]
639: add w28, w28, #1
    b 63b
64: ldr w9, [sp, #100]
    cbz w9, 7f
    mov x0, x19
    mov w1, #'>'
    bl lb_push_b

7:  // If sync_action_active: emit " <--flush-only>"
    cbz w27, 8f
    mov x0, x19
    ADDR x1, str_sp_flush_grp
    bl lb_push_c

8:  // Non-suppressed positionals: !(struct_group_active && UCF_POS_IN_GROUP)
    cbz w26, 80f
    ldrb w9, [x25, #UCR_FLAGS]
    tbnz w9, #0, 9f
80: mov x0, x20
    bl l_cmd_row
    ldrb w22, [x0, #CR_POS_COUNT]
    ldrh w24, [x0, #CR_FLAGS]
    mov w28, #0
81: cmp w28, w22
    b.hs 9f
    mov x0, x19
    mov w1, #' '
    bl lb_push_b
    mov x0, x20
    mov w1, w28
    bl l_pos_raw
    mov x21, x0
    mov w9, #0
    cbnz w28, 82f
    tst w24, #CF_POS0_REQ
    cset w9, ne
    b 83f
82: tst w24, #CF_POS1_REQ
    cset w9, ne
83: lsr w10, w23, w28
    and w10, w10, #1
    orr w9, w9, w10
    mov x0, x19
    mov x1, x21
    cbz w9, 84f
    bl l_push_pos_req
    b 85f
84: bl lb_push_c
85: add w28, w28, #1
    b 81b

9:  // If UCF_SUBCMD_REQ: append " <COMMAND>"
    ldrb w9, [x25, #UCR_FLAGS]
    tbz w9, #1, .bua_ret
    mov x0, x19
    ADDR x1, str_sp_cmd
    bl lb_push_c

.bua_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #640
    ret

// ---- Clap 4.6.7 RichFormatter Templates ----

// l_push_pv_u16_list(x0 = LBUF *b, x1 = label_cstr, x2 = u16 *str_offs, w3 = count)
l_push_pv_u16_list:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz w3, 9f
    mov x19, x0                     // b
    mov x20, x1                     // label
    mov x21, x2                     // offs*
    mov w22, w3                     // count
    mov x0, x19
    ADDR x1, str_nl_lbrack
    bl lb_push_c
    mov x0, x19
    mov x1, x20
    bl lb_push_c
    mov x0, x19
    ADDR x1, str_colon_sp
    bl lb_push_c
    mov w23, #0
1:  cmp w23, w22
    b.hs 2f
    cbz w23, 11f
    mov x0, x19
    ADDR x1, str_comma_sp
    bl lb_push_c
11: mov x0, x19
    ADDR x1, str_green
    bl lb_push_c
    ldrh w9, [x21, x23, lsl #1]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x19
    bl lb_push_c
    mov x0, x19
    ADDR x1, str_off
    bl lb_push_c
    add w23, w23, #1
    b 1b
2:  mov x0, x19
    mov w1, #']'
    bl lb_push_b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// l_push_usage_tail(x0 = LBUF *b, x1 = usage_p, x2 = usage_n, w3 = with_try_help)
l_push_usage_tail:
    stp x29, x30, [sp, #-64]!               // [sp, #48]: STR, the styled line
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w22, w3
    mov x0, x19
    ADDR x1, str_nl_usage
    bl lb_push_c
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl SYM(clap_usage)
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl lb_push_n
    cbz w22, 1f
    mov x0, x19
    ADDR x1, str_try_help
    bl lb_push_c
    b 9f
1:  mov x0, x19
    mov w1, #'\n'
    bl lb_push_b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// l_push_default_usage_tail(x0 = LBUF *b, x1 = cmd_id)
l_push_default_usage_tail:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x0, x1
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_USAGE_OFF]
    ADDR x10, line_ustrpool
    add x20, x10, x9
    mov x0, x20
    bl l_strlen
    mov x2, x0
    mov x0, x19
    mov x1, x20
    mov w3, #1
    bl l_push_usage_tail
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// l_err_unknown_arg(x0 = arg_cstr, x1 = FSUG *sug_or_0, w2 = suggested_trailing, x3 = usage_p, x4 = usage_n) -> 2
l_err_unknown_arg:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // arg_cstr
    mov x20, x1                     // sug_or_0
    mov w21, w2                     // suggested_trailing
    mov x22, x3                     // usage_p
    mov x23, x4                     // usage_n
    add x24, sp, #80                // LBUF (24B)
    mov x0, x24
    bl lb_init
    mov x0, x24
    ADDR x1, str_err_unexp_arg
    bl lb_push_c
    mov x0, x24
    mov x1, x19
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_sq_found
    bl lb_push_c
    mov w25, #0                     // suggested = 0
    cbz x20, 1f
    ldr x9, [x20, #FS_SUB]
    cbnz x9, 1f
    // Self flag suggestion
    mov x0, x24
    ADDR x1, str_tip_sim_arg
    bl lb_push_c
    mov x0, x24
    ldr x1, [x20, #FS_MATCH]
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_off_sq
    bl lb_push_c
    mov w25, #1
1:  mov w26, #0                     // has_sub_tip
    cbz x20, 2f
    ldr x9, [x20, #FS_SUB]
    cmp x9, #0
    cset w26, ne
2:  orr w9, w21, w26
    cbz w9, 5f
    cbnz w25, 3f
    mov x0, x24
    mov w1, #'\n'
    bl lb_push_b
3:  cbz w21, 4f
    mov x0, x24
    ADDR x1, str_tip_pass_val
    bl lb_push_c
    mov x0, x24
    mov x1, x19
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_as_val_use
    bl lb_push_c
    mov x0, x24
    mov x1, x19
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_off_sq
    bl lb_push_c
4:  cbz w26, 5f
    mov x0, x24
    ADDR x1, str_tip_sq
    bl lb_push_c
    mov x0, x24
    ldr x1, [x20, #FS_SUB]
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_sp_dd
    bl lb_push_c
    mov x0, x24
    ldr x1, [x20, #FS_MATCH]
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_sq_exists
    bl lb_push_c
5:  mov x0, x24
    mov x1, x22
    mov x2, x23
    mov w3, #1
    bl l_push_usage_tail
    mov x0, x24
    bl lb_finish_note
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// l_err_unnecessary_dd(x0 = cmd_id, x1 = arg_cstr) -> 2
l_err_unnecessary_dd:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // arg
    add x21, sp, #48
    mov x0, x21
    bl lb_init
    mov x0, x21
    ADDR x1, str_err_unexp_arg
    bl lb_push_c
    mov x0, x21
    mov x1, x20
    bl lb_push_c
    mov x0, x21
    ADDR x1, str_tip_sub_dd1
    bl lb_push_c
    mov x0, x21
    mov x1, x20
    bl lb_push_c
    mov x0, x21
    ADDR x1, str_tip_sub_dd2
    bl lb_push_c
    mov x0, x21
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x21
    bl lb_finish_note
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_invalid_subcmd(x0 = cmd_id, x1 = sub_cstr, x2 = const char **cands, x3 = ncands, w4 = suggested_trailing) -> 2
l_err_invalid_subcmd:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // sub
    mov x21, x2                     // cands
    mov x22, x3                     // ncands
    mov w23, w4                     // suggested_trailing
    add x24, sp, #80
    mov x0, x24
    bl lb_init
    mov x0, x24
    ADDR x1, str_err_unrec_sub
    bl lb_push_c
    mov x0, x24
    mov x1, x20
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_off_sq
    bl lb_push_c
    cbz x22, 3f
    mov x0, x24
    cmp x22, #1
    b.ne 1f
    ADDR x1, str_tip_sim_sub1
    b 11f
1:  ADDR x1, str_tip_sim_subn
11: bl lb_push_c
    mov x25, #0
2:  cmp x25, x22
    b.hs 3f
    cbz x25, 21f
    mov x0, x24
    ADDR x1, str_comma_sp
    bl lb_push_c
21: mov x0, x24
    mov w1, #'\''
    bl lb_push_b
    mov x0, x24
    ADDR x1, str_green
    bl lb_push_c
    mov x0, x24
    ldr x1, [x21, x25, lsl #3]
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_off_sq
    bl lb_push_c
    add x25, x25, #1
    b 2b
3:  cbz w23, 5f
    cbnz x22, 4f
    mov x0, x24
    mov w1, #'\n'
    bl lb_push_b
4:  mov x0, x24
    ADDR x1, str_tip_pass_val
    bl lb_push_c
    mov x0, x24
    mov x1, x20
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_as_val_use_bin
    bl lb_push_c
    mov x0, x19
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_BIN_OFF]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x24
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_sp_dd_sp
    bl lb_push_c
    mov x0, x24
    mov x1, x20
    bl lb_push_c
    mov x0, x24
    ADDR x1, str_off_sq
    bl lb_push_c
5:  mov x0, x24
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x24
    bl lb_finish_note
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// l_err_unrecognized_subcmd(x0 = cmd_id, x1 = sub_cstr) -> 2
l_err_unrecognized_subcmd:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x21, sp, #48
    mov x0, x21
    bl lb_init
    mov x0, x21
    ADDR x1, str_err_unrec_sub
    bl lb_push_c
    mov x0, x21
    mov x1, x20
    bl lb_push_c
    mov x0, x21
    ADDR x1, str_off_sq
    bl lb_push_c
    mov x0, x21
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x21
    bl lb_finish_note
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_help_sub_unrecognized(w0 = group_0_14, x1 = sub_cstr) -> 2
l_err_help_sub_unrecognized:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov w19, w0
    mov x20, x1
    add x21, sp, #48
    mov x0, x21
    bl lb_init
    mov x0, x21
    ADDR x1, str_err_unrec_sub
    bl lb_push_c
    mov x0, x21
    mov x1, x20
    bl lb_push_c
    mov x0, x21
    ADDR x1, str_off_sq
    bl lb_push_c
    ADDR x9, line_help_sub_usage
    ldrh w10, [x9, x19, lsl #1]
    ADDR x11, line_ustrpool
    add x20, x11, x10
    mov x0, x20
    bl l_strlen
    mov x2, x0
    mov x0, x21
    mov x1, x20
    mov w3, #0                      // NO "For more information, try '--help'."
    bl l_push_usage_tail
    mov x0, x21
    bl lb_finish_note
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_missing_subcmd(x0 = cmd_id) -> 2
l_err_missing_subcmd:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cmd_id
    add x20, sp, #64
    mov x0, x20
    bl lb_init
    mov x0, x20
    ADDR x1, str_err_sq
    bl lb_push_c
    mov x0, x19
    bl l_ucmd_row
    mov x21, x0
    ldrh w9, [x21, #UCR_BIN_OFF]
    ADDR x10, line_ustrpool
    add x1, x10, x9
    mov x0, x20
    bl lb_push_c
    mov x0, x20
    ADDR x1, str_req_subcmd
    bl lb_push_c
    // [subcommands: ...] from line_usubs
    ldrh w22, [x21, #UCR_SUB_START]
    ldrh w23, [x21, #UCR_SUB_COUNT]
    cbz w23, 2f
    mov x0, x20
    ADDR x1, str_nl_subcmds
    bl lb_push_c
    mov w24, #0
1:  cmp w24, w23
    b.hs 12f
    cbz w24, 11f
    mov x0, x20
    ADDR x1, str_comma_sp
    bl lb_push_c
11: mov x0, x20
    ADDR x1, str_green
    bl lb_push_c
    add w9, w22, w24
    ADDR x10, line_usubs
    add x10, x10, x9, lsl #2
    ldrh w11, [x10, #USR_NAME_OFF]
    ADDR x12, line_ustrpool
    add x1, x12, x11
    mov x0, x20
    bl lb_push_c
    mov x0, x20
    ADDR x1, str_off
    bl lb_push_c
    add w24, w24, #1
    b 1b
12: mov x0, x20
    mov w1, #']'
    bl lb_push_b
2:  mov x0, x20
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x20
    bl lb_finish_note
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// l_err_display_help(x0 = cmd_id) -> 2, or NOT_MINE. The command's short help page into CTX_NOTE.
l_err_display_help:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(help_note)
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_CMD]
    ldp x29, x30, [sp], #16
    ret

// l_err_dup_arg(x0 = cmd_id, w1 = slot) -> 2
l_err_dup_arg:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov w20, w1
    add x21, sp, #48
    mov x0, x21
    bl lb_init
    mov x0, x21
    ADDR x1, str_err_the_arg
    bl lb_push_c
    mov x0, x19
    mov w1, w20
    bl l_opt_styl
    mov x1, x0
    mov x0, x21
    bl lb_push_c
    mov x0, x21
    ADDR x1, str_dup_tail
    bl lb_push_c
    mov x0, x21
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x21
    bl lb_finish_note
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_conflict(x0 = cmd_id, w1 = former_key, x2 = u16 *others, w3 = nothers, x4 = usage_p, x5 = usage_n) -> 2
l_err_conflict:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cmd_id
    mov w20, w1                     // former_key
    mov x21, x2                     // others
    mov w22, w3                     // nothers
    mov x23, x4                     // usage_p
    mov x24, x5                     // usage_n
    add x25, sp, #80
    mov x0, x25
    bl lb_init
    mov x0, x25
    ADDR x1, str_err_the_arg
    bl lb_push_c
    mov x0, x25
    mov x1, x19
    mov w2, w20
    bl l_push_arg_disp
    mov x0, x25
    ADDR x1, str_cant_with
    bl lb_push_c
    cmp w22, #1
    b.ne 1f
    mov x0, x25
    ADDR x1, str_sp_sq
    bl lb_push_c
    mov x0, x25
    mov x1, x19
    ldrh w2, [x21]
    bl l_push_arg_disp
    mov x0, x25
    ADDR x1, str_off_sq
    bl lb_push_c
    b 3f
1:  mov x0, x25
    mov w1, #':'
    bl lb_push_b
    mov w26, #0
2:  cmp w26, w22
    b.hs 3f
    mov x0, x25
    ADDR x1, str_nl_2sp_yellow
    bl lb_push_c
    mov x0, x25
    mov x1, x19
    ldrh w2, [x21, x26, lsl #1]
    bl l_push_arg_disp
    mov x0, x25
    ADDR x1, str_off
    bl lb_push_c
    add w26, w26, #1
    b 2b
3:  mov x0, x25
    mov x1, x23
    mov x2, x24
    mov w3, #1
    bl l_push_usage_tail
    mov x0, x25
    bl lb_finish_note
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// l_err_missing_req(x0 = cmd_id, x1 = u16 *missing_keys, w2 = nmissing, x3 = usage_p, x4 = usage_n) -> 2
l_err_missing_req:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // cmd_id
    mov x20, x1                     // missing_keys
    mov w21, w2                     // nmissing
    mov x22, x3                     // usage_p
    mov x23, x4                     // usage_n
    add x24, sp, #80
    mov x0, x24
    bl lb_init
    mov x0, x24
    ADDR x1, str_err_miss_req
    bl lb_push_c
    mov w25, #0
1:  cmp w25, w21
    b.hs 3f
    mov x0, x24
    ADDR x1, str_nl_2sp_green
    bl lb_push_c
    ldrh w9, [x20, x25, lsl #1]
    mov w10, #CONF_POS0
    cmp w9, w10
    b.hs 2f
    mov x0, x19
    mov w1, w9
    bl l_opt_styl
    mov x1, x0
    mov x0, x24
    bl lb_push_c
    b 21f
2:  sub w1, w9, w10
    mov x0, x19
    bl l_pos_raw
    mov x1, x0
    mov x0, x24
    bl l_push_pos_req
21: mov x0, x24
    ADDR x1, str_off
    bl lb_push_c
    add w25, w25, #1
    b 1b
3:  mov x0, x24
    mov x1, x22
    mov x2, x23
    mov w3, #1
    bl l_push_usage_tail
    mov x0, x24
    bl lb_finish_note
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// l_err_empty_value(x0 = arg_styl, x1 = u16 *pv_offs, w2 = npvs) -> 2
l_err_empty_value:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // arg_styl
    mov x20, x1                     // pv_offs
    mov w21, w2                     // npvs
    add x22, sp, #48
    mov x0, x22
    bl lb_init
    mov x0, x22
    ADDR x1, str_err_val_req
    bl lb_push_c
    mov x0, x22
    mov x1, x19
    bl lb_push_c
    mov x0, x22
    ADDR x1, str_none_supp
    bl lb_push_c
    mov x0, x22
    ADDR x1, str_lbl_poss_vals
    mov x2, x20
    mov w3, w21
    bl l_push_pv_u16_list
    mov x0, x22
    ADDR x1, str_try_help
    bl lb_push_c
    mov x0, x22
    bl lb_finish_note
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_invalid_value(x0 = arg_styl, x1 = bad_disp, x2 = u16 *pv_offs, w3 = npvs) -> 2
l_err_invalid_value:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arg_styl
    mov x20, x1                     // bad_disp
    mov x21, x2                     // pv_offs
    mov w22, w3                     // npvs
    ldrb w9, [x20]
    cbnz w9, 1f
    // Empty value delegates to fmt_empty_value
    mov x0, x19
    mov x1, x21
    mov w2, w22
    bl l_err_empty_value
    b 9f
1:  add x23, sp, #72                // LBUF
    mov x0, x23
    bl lb_init
    mov x0, x23
    ADDR x1, str_err_inv_val
    bl lb_push_c
    mov x0, x23
    mov x1, x20
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_sq_for_sq
    bl lb_push_c
    mov x0, x23
    mov x1, x19
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_off_sq
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_lbl_poss_vals
    mov x2, x21
    mov w3, w22
    bl l_push_pv_u16_list
    // did_you_mean(bad_disp, pvs)
    cbz w22, 3f
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // const char *cands[npvs]
    ADDR x10, line_ustrpool
    mov w9, #0
2:  cmp w9, w22
    b.hs 21f
    ldrh w11, [x21, x9, lsl #1]
    add x12, x10, x11
    str x12, [x24, x9, lsl #3]
    add w9, w9, #1
    b 2b
21: mov x0, x20
    mov x1, x24
    uxtw x2, w22
    add x3, sp, #64                 // matches**
    bl l_did_you_mean
    cbz x0, 3f
    sub x0, x0, #1
    ldr x9, [sp, #64]
    ldr x24, [x9, x0, lsl #3]
    mov x0, x23
    ADDR x1, str_tip_sim_val
    bl lb_push_c
    mov x0, x23
    mov x1, x24
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_off_sq
    bl lb_push_c
3:  mov x0, x23
    ADDR x1, str_try_help
    bl lb_push_c
    mov x0, x23
    bl lb_finish_note
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// l_err_val_validation(x0 = arg_styl, x1 = bad_disp, x2 = reason_cstr) -> 2
l_err_val_validation:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x22, sp, #48
    mov x0, x22
    bl lb_init
    mov x0, x22
    ADDR x1, str_err_inv_val
    bl lb_push_c
    mov x0, x22
    mov x1, x20
    bl lb_push_c
    mov x0, x22
    ADDR x1, str_sq_for_sq
    bl lb_push_c
    mov x0, x22
    mov x1, x19
    bl lb_push_c
    mov x0, x22
    ADDR x1, str_sq_colon_sp
    bl lb_push_c
    mov x0, x22
    mov x1, x21
    bl lb_push_c
    mov x0, x22
    ADDR x1, str_try_help
    bl lb_push_c
    mov x0, x22
    bl lb_finish_note
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_too_many_values(x0 = bad_disp, x1 = arg_styl, x2 = usage_p, x3 = usage_n) -> 2
l_err_too_many_values:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x23, sp, #64
    mov x0, x23
    bl lb_init
    mov x0, x23
    ADDR x1, str_err_unexp_val
    bl lb_push_c
    mov x0, x23
    mov x1, x19
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_sq_for_sq
    bl lb_push_c
    mov x0, x23
    mov x1, x20
    bl lb_push_c
    mov x0, x23
    ADDR x1, str_no_more_exp
    bl lb_push_c
    mov x0, x23
    mov x1, x21
    mov x2, x22
    mov w3, #1
    bl l_push_usage_tail
    mov x0, x23
    bl lb_finish_note
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// l_err_invalid_utf8(x0 = cmd_id) -> 2
l_err_invalid_utf8:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, sp, #32
    mov x0, x20
    bl lb_init
    mov x0, x20
    ADDR x1, str_err_inv_utf8
    bl lb_push_c
    mov x0, x20
    mov x1, x19
    bl l_push_default_usage_tail
    mov x0, x20
    bl lb_finish_note
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- High-level error orchestrators called from line_read ----

// l_err_help_sub_walk(x0 = cur_cmd_id, x1 = const char **rem, x2 = nrem) -> 2 if invalid, else the page is the answer: 1, or NOT_MINE
l_err_help_sub_walk:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // cur_cmd
    mov x20, x1                     // rem
    mov x21, x2                     // nrem
    mov w22, #-1                    // in_help_sub (-1 or 0..14)
    mov x23, #0                     // wi
1:  cmp x23, x21
    b.hs 8f
    ldr x24, [x20, x23, lsl #3]     // raw_word
    // If already in `help` subcommand, ANY further word fails with help_sub_unrecognized
    tbz w22, #31, 4f
    // Check UTF-8
    mov x0, x24
    bl l_utf8_len
    tbnz x0, #63, 5f
    // Check "help"
    mov x0, x24
    ADDR x1, str_help
    bl l_streq
    cbz x0, 2f
    mov x0, x19
    bl l_ucmd_row
    ldrb w9, [x0, #UCR_HELP_GRP]
    cmp w9, #15
    b.hs 5f                         // leaf command has no `help` subcommand
    mov w22, w9
    b 3f
2:  mov x0, x19
    mov x1, x24
    bl l_find_subcmd
    tbnz x0, #63, 5f
    mov x19, x0
3:  add x23, x23, #1
    b 1b
4:  mov x0, x24
    bl l_lossy_utf8
    mov x1, x0
    mov w0, w22
    bl l_err_help_sub_unrecognized
    b 9f
5:  mov x0, x24
    bl l_lossy_utf8
    mov x1, x0
    mov x0, x19
    bl l_err_unrecognized_subcmd
    b 9f
8:  // All words valid: the page
    tbz w22, #31, 85f
    mov x0, x19
    mov x1, #0
    bl SYM(help_page)
    b 9f
85: ADDR x9, line_help_sub_usage    // `br dep help help`
    ldrh w10, [x9, x22, lsl #1]
    ADDR x0, line_ustrpool
    add x0, x0, x10
    bl SYM(help_sub_page)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// l_err_unknown_long(x0 = frame, x1 = raw_name, x2 = name_len, x3 = rem, x4 = nrem, w5 = ended) -> 2
l_err_unknown_long:
    sub sp, sp, #720
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // frame
    mov x20, x1                     // raw_name
    mov x21, x2                     // name_len
    mov x22, x3                     // rem
    mov x23, x4                     // nrem
    mov w24, w5                     // ended

    // Discard pending error (updating frame->used per clap start_custom_arg)
    mov x0, x19
    mov w1, #0
    bl l_resolve_pending

    mov x0, x20
    mov x1, x21
    bl l_lossy_utf8_n
    mov x25, x0                     // name_disp
    mov x26, x1                     // name_disp_len

    ldr x27, [x19, #FR_CMD_ID]
    mov x0, x27
    mov x1, x25
    mov x2, x22
    mov x3, x23
    add x4, sp, #112                // FSUG (24B)
    bl l_did_you_mean_flag
    mov w28, w0                     // has_sug

    // Split frame->used into [sp+192] (u16[256]), pos_mask at [sp+96]
    mov x0, x27
    ldr x1, [x19, #FR_USED]
    ldr w2, [x19, #FR_NUSED]
    add x3, sp, #192
    add x4, sp, #96
    bl l_split_used
    str w0, [sp, #100]              // nused_opts
    // If self canonical suggestion: push_unique into used_opts
    cbz w28, 1f
    ldr x9, [sp, #(112 + FS_CANON)]
    cbz x9, 1f
    add x0, sp, #192
    add x1, sp, #100
    mov w2, w9
    mov w3, #256
    bl l_u16_push_uniq
1:  // Build smart usage into LBUF at [sp+144]
    add x0, sp, #144
    bl lb_init
    add x0, sp, #144
    mov x1, x27
    mov x2, #0
    mov w3, #0
    add x4, sp, #192
    ldr w5, [sp, #100]
    ldr w6, [sp, #96]
    bl l_build_smart_usage

    // suggested_trailing = !has_sug && !ended && pos_count > 0
    mov w21, #0
    cbnz w28, 2f
    cbnz w24, 2f
    mov x0, x27
    bl l_cmd_row
    ldrb w9, [x0, #CR_POS_COUNT]
    cmp w9, #0
    cset w21, ne
2:  // bad_arg = "--" + name_disp
    add x0, x26, #4
    bl SYM(arena_alloc)
    mov x22, x0
    mov w9, #'-'
    strb w9, [x22, #0]
    strb w9, [x22, #1]
    add x0, x22, #2
    mov x1, x25
    mov x2, x26
    bl lb_copy_n
    strb wzr, [x0]

    mov x0, x22
    add x1, sp, #112
    cbnz w28, 3f
    mov x1, #0
3:  mov w2, w21
    ldr x3, [sp, #(144 + LB_PTR)]
    ldr x4, [sp, #(144 + LB_LEN)]
    bl l_err_unknown_arg

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #720
    ret

// l_err_unneeded_attached(x0 = frame, x1 = opt_row, x2 = raw_val) -> 2
l_err_unneeded_attached:
    sub sp, sp, #688
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // frame
    mov x20, x1                     // opt_row
    mov x21, x2                     // raw_val
    ldr x22, [x19, #FR_CMD_ID]
    ldrh w23, [x20, #OR_SLOT]

    // Build prior used BEFORE resolve_pending
    mov x0, x22
    ldr x1, [x19, #FR_USED]
    ldr w2, [x19, #FR_NUSED]
    add x3, sp, #160
    add x4, sp, #96
    bl l_split_used
    mov w24, w0

    add x0, sp, #112
    bl lb_init
    add x0, sp, #112
    mov x1, x22
    add x2, sp, #160
    mov w3, w24
    ldr w4, [sp, #96]
    mov w5, w23
    bl l_build_unneeded_attached_usage

    mov x0, x21
    bl l_lossy_utf8
    mov x21, x0
    mov x0, x22
    mov w1, w23
    bl l_opt_styl
    mov x1, x0
    mov x0, x21
    ldr x2, [sp, #(112 + LB_PTR)]
    ldr x3, [sp, #(112 + LB_LEN)]
    bl l_err_too_many_values

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #688
    ret

// l_err_unknown_short(x0 = frame, x1 = rest_ptr, w2 = ended) -> 2
l_err_unknown_short:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // frame
    mov x20, x1                     // rest_ptr
    mov w21, w2                     // ended
    mov x0, x19
    mov w1, #0
    bl l_resolve_pending

    mov x0, x20
    bl l_utf8_len
    lsr x22, x0, #63                // had_odd = (utf8_len < 0)
    mov x0, x20
    bl l_lossy_utf8
    mov x23, x0                     // clean_rest
    mov x24, x1                     // clean_len

    // If had_odd && clean_rest starts with U+FFFD (EF BF BD): use full clean_rest; else first UTF-8 char
    cbz x22, 1f
    cmp x24, #3
    b.lo 1f
    ldrb w9, [x23, #0]
    cmp w9, #0xEF
    b.ne 1f
    ldrb w9, [x23, #1]
    cmp w9, #0xBF
    b.ne 1f
    ldrb w9, [x23, #2]
    cmp w9, #0xBD
    b.eq 2f                         // keep full x24
1:  // Length of first UTF-8 char of clean_rest
    ldrb w9, [x23]
    mov x24, #1
    tbz w9, #7, 2f
    mov x24, #2
    cmp w9, #0xE0
    b.lo 2f
    mov x24, #3
    cmp w9, #0xF0
    b.lo 2f
    mov x24, #4
2:  // bad = "-" + clean_rest[0..x24)
    add x0, x24, #3
    bl SYM(arena_alloc)
    mov x20, x0
    mov w9, #'-'
    strb w9, [x20]
    add x0, x20, #1
    mov x1, x23
    mov x2, x24
    bl lb_copy_n
    strb wzr, [x0]

    ldr x22, [x19, #FR_CMD_ID]
    mov w23, #0                     // suggested_trailing
    cbnz w21, 3f
    mov x0, x22
    bl l_cmd_row
    ldrb w9, [x0, #CR_POS_COUNT]
    cmp w9, #0
    cset w23, ne
3:  mov x0, x22
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_USAGE_OFF]
    ADDR x10, line_ustrpool
    add x24, x10, x9
    mov x0, x24
    bl l_strlen
    mov x4, x0
    mov x0, x20
    mov x1, #0
    mov w2, w23
    mov x3, x24
    bl l_err_unknown_arg

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// l_err_match_arg(x0 = frame, x1 = raw_word, w2 = ended) -> 2
l_err_match_arg:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // frame
    mov x20, x1                     // raw_word
    mov w21, w2                     // ended
    mov x0, x19
    mov w1, #0
    bl l_resolve_pending

    ldr x22, [x19, #FR_CMD_ID]
    mov x0, x20
    bl l_utf8_len
    lsr x23, x0, #63                // is_odd
    mov x0, x20
    bl l_lossy_utf8
    mov x24, x0                     // disp

    // 1. If ended && !is_odd && is_subcommand_or_help -> fmt_unnecessary_double_dash
    cbz w21, 2f
    cbnz x23, 2f
    mov x0, x22
    bl l_cmd_row
    ldrh w9, [x0, #CR_FLAGS]
    tbz w9, #0, 1f
    mov x0, x24
    ADDR x1, str_help
    bl l_streq
    cbnz x0, 11f
1:  mov x0, x22
    mov x1, x24
    bl l_find_subcmd
    tbnz x0, #63, 2f
11: mov x0, x22
    mov x1, x24
    bl l_err_unnecessary_dd
    b .ema_ret

2:  // suggested_trailing = !ended && pos_count > 0 && looks_like_flag
    mov w25, #0
    cbnz w21, 3f
    ldrb w9, [x20]
    cmp w9, #'-'
    b.ne 3f
    ldrb w9, [x20, #1]
    cbz w9, 3f
    mov x0, x22
    bl l_cmd_row
    ldrb w9, [x0, #CR_POS_COUNT]
    cmp w9, #0
    cset w25, ne

3:  // If command has subcommands: try did_you_mean on all_subcommand_names
    mov x0, x22
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_SUB_START]
    ldrh w10, [x0, #UCR_SUB_COUNT]
    cbz w10, 5f
    str w9, [sp, #80]
    str w10, [sp, #84]
    lsl x0, x10, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // const char *subs[count]
    ldr w9, [sp, #80]
    ldr w10, [sp, #84]
    ADDR x11, line_usubs
    add x11, x11, x9, lsl #2
    ADDR x12, line_ustrpool
    mov w13, #0
31: cmp w13, w10
    b.hs 32f
    ldrh w14, [x11, #USR_NAME_OFF]
    add x15, x12, x14
    str x15, [x26, x13, lsl #3]
    add x11, x11, #USR_SIZE
    add w13, w13, #1
    b 31b
32: mov x0, x24
    mov x1, x26
    uxtw x2, w10
    add x3, sp, #88                 // matches**
    bl l_did_you_mean
    cbz x0, 4f
    mov x3, x0
    mov x0, x22
    mov x1, x24
    ldr x2, [sp, #88]
    mov w4, w25
    bl l_err_invalid_subcmd
    b .ema_ret
4:  // No similar subcommand: if pos_count == 0 -> fmt_unrecognized_subcommand
    mov x0, x22
    bl l_cmd_row
    ldrb w9, [x0, #CR_POS_COUNT]
    cbnz w9, 5f
    mov x0, x22
    mov x1, x24
    bl l_err_unrecognized_subcmd
    b .ema_ret

5:  // Fallback: fmt_unknown_arg(disp, None, suggested_trailing, default_usage)
    mov x0, x22
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_USAGE_OFF]
    ADDR x10, line_ustrpool
    add x26, x10, x9
    mov x0, x26
    bl l_strlen
    mov x4, x0
    mov x0, x24
    mov x1, #0
    mov w2, w25
    mov x3, x26
    bl l_err_unknown_arg

.ema_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ---- Value validation ----

// l_validate_val(x0 = val C string, w1 = takes, x2 = enum C string or 0, x3 = cmd_id, w4 = slot, w5 = emit_err)
// Returns 0 valid, 2 invalid (emitting clap error into CTX_NOTE if emit_err != 0).
l_validate_val:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = i64 temp, [sp, #88..111] = LBUF for range reason
    mov x19, x0                     // val
    mov w20, w1                     // takes
    mov x21, x2                     // enum_cstr
    mov x22, x3                     // cmd_id
    mov w23, w4                     // slot
    mov w24, w5                     // emit_err

    // TAKES_PATH: non-empty raw bytes (non-UTF-8 allowed!)
    cmp w20, #TAKES_PATH
    b.ne 1f
    ldrb w9, [x19]
    cbnz w9, .vv_ok
    cbz w24, .vv_err
    mov x0, x22
    mov w1, w23
    bl l_opt_styl
    mov x1, #0
    mov w2, #0
    bl l_err_empty_value
    b .vv_err

1:  // Enum types (TAKES_ONEOF, BASIC, FORMAT, SORT): check BEFORE invalid-UTF-8 (EnumValueParser uses lossy!)
    cmp w20, #TAKES_ONEOF
    b.lo 2f
    mov x0, x19
    bl l_utf8_len
    tbnz x0, #63, .vv_enum_bad
    cmp w20, #TAKES_ONEOF
    b.ne 11f
    mov x0, x19
    mov x1, x21
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_enum_bad
11: cmp w20, #TAKES_BASIC
    b.ne 12f
    mov x0, x19
    ADDR x1, enum_basic
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_enum_bad
12: cmp w20, #TAKES_FORMAT
    b.ne 13f
    mov x0, x19
    ADDR x1, enum_format
    bl l_is_one_of
    cbnz x0, .vv_ok
    b .vv_enum_bad
13: cmp w20, #TAKES_SORT
    b.ne .vv_enum_bad
    mov x0, x19
    ADDR x1, enum_sort
    bl l_is_one_of
    cbnz x0, .vv_ok
.vv_enum_bad:
    cbz w24, .vv_err
    mov x0, x19
    bl l_lossy_utf8
    mov x25, x0                     // bad_disp
    mov x0, x22
    mov w1, w23
    bl l_find_uopt
    mov x26, x0                     // uopt*
    mov x0, x22
    mov w1, w23
    bl l_opt_styl                   // x0 = arg_styl
    mov x1, x25
    mov x2, #0
    mov w3, #0
    cbz x26, 14f
    ldrh w9, [x26, #UOR_PV_START]
    ldrb w3, [x26, #UOR_PV_COUNT]
    ADDR x2, line_upvs
    add x2, x2, x9, lsl #1
14: bl l_err_invalid_value
    b .vv_err

2:  // All other types require valid UTF-8
    mov x0, x19
    bl l_utf8_len
    tbz x0, #63, 21f
    cbz w24, .vv_err
    mov x0, x22
    bl l_err_invalid_utf8
    b .vv_err

21: cmp w20, #TAKES_TEXT
    b.eq .vv_ok
    cmp w20, #TAKES_HYPHEN
    b.eq .vv_ok
    cmp w20, #TAKES_MAYBE
    b.eq .vv_ok

    cmp w20, #TAKES_NATURAL
    b.ne 3f
    mov x0, x19
    mov w1, #1                      // allow leading '+'
    bl l_parse_u64
    cbz x0, .vv_ok
    b .vv_int_reason

3:  cmp w20, #TAKES_MOMENT
    b.ne 4f
    mov x0, x19
    mov x1, #0
    mov x2, #0
    bl l_parse_now
    cbz x0, .vv_ok
    cbz w24, .vv_err
    mov x0, x22
    mov w1, w23
    bl l_opt_styl
    mov x1, x19
    ADDR x2, str_rsn_moment
    bl l_err_val_validation
    b .vv_err

4:  // TAKES_BYTE / MEDIUM / SIGNED / LONG
    mov x0, x19
    add x1, sp, #80
    bl l_parse_i64
    cbnz x0, .vv_int_reason
    ldr x25, [sp, #80]              // parsed i64 value
    cmp w20, #TAKES_LONG
    b.eq .vv_ok
    cmp w20, #TAKES_BYTE
    b.ne 41f
    cmp x25, #0
    b.lt 45f
    cmp x25, #255
    b.gt 45f
    b .vv_ok
41: cmp w20, #TAKES_MEDIUM
    b.ne 42f
    lsr x9, x25, #32
    cbnz x9, 46f
    b .vv_ok
42: // TAKES_SIGNED (i32)
    sxtw x9, w25
    cmp x25, x9
    b.ne 47f
    b .vv_ok

45: ADDR x26, str_rng_byte
    b 48f
46: ADDR x26, str_rng_medium
    b 48f
47: ADDR x26, str_rng_signed
48: cbz w24, .vv_err
    // Build "<val> is not in <range>" in LBUF at [sp+88]
    add x0, sp, #88
    bl lb_init
    add x0, sp, #88
    mov x1, x25
    bl lb_push_i64
    add x0, sp, #88
    mov x1, x26
    bl lb_push_c
    add x0, sp, #88
    mov w1, #0
    bl lb_push_b
    mov x0, x22
    mov w1, w23
    bl l_opt_styl
    mov x1, x19
    ldr x2, [sp, #(88 + LB_PTR)]
    bl l_err_val_validation
    b .vv_err

.vv_int_reason:
    cbz w24, .vv_err
    // x0 = 1 empty, 2 invalid digit, 3 too large, 4 too small
    cmp x0, #1
    b.ne 51f
    ADDR x26, str_rsn_empty
    b 55f
51: cmp x0, #2
    b.ne 52f
    ADDR x26, str_rsn_digit
    b 55f
52: cmp x0, #3
    b.ne 53f
    ADDR x26, str_rsn_large
    b 55f
53: ADDR x26, str_rsn_small
55: mov x0, x22
    mov w1, w23
    bl l_opt_styl
    mov x1, x19
    mov x2, x26
    bl l_err_val_validation
.vv_err:
    mov x0, #2
    b .vv_ret
.vv_ok:
    mov x0, #0
.vv_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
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

// l_used_remove(x0 = frame, w1 = key_u16): removes key_u16 from frame->used if present. Leaf!
l_used_remove:
    ldr w9, [x0, #FR_NUSED]
    ldr x10, [x0, #FR_USED]
    mov w11, #0
1:  cmp w11, w9
    b.hs 9f
    ldrh w12, [x10, x11, lsl #1]
    cmp w12, w1
    b.eq 2f
    add w11, w11, #1
    b 1b
2:  add w12, w11, #1
3:  cmp w12, w9
    b.hs 4f
    ldrh w13, [x10, x12, lsl #1]
    strh w13, [x10, x11, lsl #1]
    mov w11, w12
    add w12, w12, #1
    b 3b
4:  sub w9, w9, #1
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

// l_commit_opt(x0 = frame, x1 = const OPT_ROW *opt, x2 = const char **vals, w3 = nvals, w4 = emit_err) -> x0 = 0 or 2.
l_commit_opt:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // frame
    mov x20, x1                     // opt
    mov x21, x2                     // vals
    mov w22, w3                     // nvals
    mov w27, w4                     // emit_err

    ldrb w23, [x20, #OR_TAKES]      // takes
    ldrh w24, [x20, #OR_SLOT]       // slot
    ldrb w25, [x20, #OR_FLAGS]      // oflags

    // 1. Check required value: !bare && nvals == 0 && takes != TAKES_MAYBE -> fmt_empty_value
    cmp w23, #TAKES_HELP
    b.ls 1f
    cbnz w22, 1f
    cmp w23, #TAKES_MAYBE
    b.eq 1f
    cbz w27, .co_fail
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w24
    bl l_find_uopt
    mov x26, x0
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w24
    bl l_opt_styl
    mov x1, #0
    mov w2, #0
    cbz x26, 11f
    ldrh w9, [x26, #UOR_PV_START]
    ldrb w2, [x26, #UOR_PV_COUNT]
    ADDR x1, line_upvs
    add x1, x1, x9, lsl #1
11: bl l_err_empty_value
    b .co_fail

1:  // 2. Duplicate check within this frame (unless OF_MANY)
    tbnz w25, #0, 2f                // OF_MANY == 1
    mov x0, x19
    mov w1, w24
    bl l_used_has
    cbz x0, 2f
    mov x0, x19
    mov w1, w24
    bl l_used_remove
    cbz w27, .co_fail
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w24
    bl l_err_dup_arg
    b .co_fail

2:  // 3. Mark slot present in frame->used (BEFORE value validation, matching clap start_custom_arg)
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
    ldr x3, [x19, #FR_CMD_ID]
    mov w4, w24
    mov w5, w27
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
    ADDR x9, SYM(clock_given)
    str x9, [x9]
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
    mov x0, #2
.co_ret:
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// l_commit_pos(x0 = frame, w1 = pos_idx, x2 = const char **vals, w3 = nvals, w4 = emit_err) -> x0 = 0 or 2.
l_commit_pos:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // frame
    mov w20, w1                     // pos_idx
    mov x21, x2                     // vals
    mov w22, w3                     // nvals
    mov w27, w4                     // emit_err

    ldr x0, [x19, #FR_CMD_ID]
    bl l_cmd_row
    mov x23, x0                     // cmd_row
    ldrh w24, [x23, #CR_FLAGS]      // cflags

    // config set: max 2 values
    tbz w24, #7, 1f                 // CF_POS0_MAX2 == 128 (bit 7)
    cmp w22, #2
    b.ls 1f
    cbz w27, .cp_fail
    sub w9, w22, #1
    ldr x0, [x21, x9, lsl #3]
    bl l_lossy_utf8
    mov x25, x0                     // bad_disp
    ldr x0, [x19, #FR_CMD_ID]
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_USAGE_OFF]
    ADDR x10, line_ustrpool
    add x26, x10, x9                // default_usage
    mov x0, x26
    bl l_strlen
    mov x24, x0                     // usage_len
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w20
    bl l_pos_raw
    mov x1, x0
    mov x0, x25
    mov x2, x26
    mov x3, x24
    bl l_err_too_many_values
    b .cp_fail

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
    cbnz w9, 5f
    cbz w27, .cp_fail
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w20
    bl l_pos_raw
    mov x1, #0
    mov w2, #0
    bl l_err_empty_value
    b .cp_fail
3:  // pos_idx == 0: check pos0_enum (completions, schema)
    ldrh w9, [x23, #CR_POS0_ENUM]
    cbz w9, 4f
    mov x0, x26
    bl l_utf8_len
    tbnz x0, #63, 35f
    ldrh w9, [x23, #CR_POS0_ENUM]
    ADDR x1, line_strpool
    add x1, x1, x9
    mov x0, x26
    bl l_is_one_of
    cbnz x0, 5f
35: cbz w27, .cp_fail
    mov x0, x26
    bl l_lossy_utf8
    mov x25, x0                     // bad_disp
    ldr x0, [x19, #FR_CMD_ID]
    bl l_ucmd_row
    mov x26, x0
    ldr x0, [x19, #FR_CMD_ID]
    mov w1, w20
    bl l_pos_raw
    mov x1, x25
    ldrh w9, [x26, #UCR_POS0_PV_START]
    ldrb w3, [x26, #UCR_POS0_PV_COUNT]
    ADDR x2, line_upvs
    add x2, x2, x9, lsl #1
    bl l_err_invalid_value
    b .cp_fail
4:  // Normal positional: valid UTF-8 required
    mov x0, x26
    bl l_utf8_len
    tbz x0, #63, 5f
    cbz w27, .cp_fail
    ldr x0, [x19, #FR_CMD_ID]
    bl l_err_invalid_utf8
    b .cp_fail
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
    mov x0, #2
.cp_ret:
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// l_resolve_pending(x0 = frame, w1 = emit_err) -> x0 = 0 or 2.
l_resolve_pending:
    ldr w9, [x0, #FR_PEND_KIND]
    cbz w9, 1f
    str wzr, [x0, #FR_PEND_KIND]
    mov w4, w1                      // emit_err
    ldr x1, [x0, #FR_PEND_OPT]
    ldr x2, [x0, #FR_PEND_VALS]
    ldr w3, [x0, #FR_PEND_NVALS]
    cmp w9, #PEND_OPT
    b.eq l_commit_opt
    b l_commit_pos
1:  mov x0, #0
    ret

// l_pairs_conflict(x0 = cmd_row, w1 = key_a, w2 = key_b) -> x0 = 1 if (a,b) in line_conflicts, else 0. Leaf!
l_pairs_conflict:
    ldrb w9, [x0, #CR_CONF_COUNT]
    cbz w9, 8f
    ldrh w10, [x0, #CR_CONF_START]
    ADDR x11, line_conflicts
    add x11, x11, x10, lsl #2
1:  ldrh w12, [x11, #CP_A]
    ldrh w13, [x11, #CP_B]
    cmp w12, w1
    b.ne 2f
    cmp w13, w2
    b.eq 7f
2:  cmp w13, w1
    b.ne 3f
    cmp w12, w2
    b.eq 7f
3:  add x11, x11, #CP_SIZE
    sub w9, w9, #1
    cbnz w9, 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// l_validate_frame(x0 = frame) -> x0 = 0 or 2 (exact clap Validator::validate).
l_validate_frame:
    // Stack layout (total 1760 bytes):
    //   [sp, #96..143]    = counters & scalars
    //   [sp, #144..167]   = LBUF (24B) for smart_usage
    //   [sp, #176..687]   = bufA u16[256] (512B): conflicts / dyn_req_opts / used_opts
    //   [sp, #688..1199]  = bufB u16[256] (512B): used_filtered / all_req_opts / u_opts
    //   [sp, #1200..1711] = bufC u16[256] (512B): incls / missing_keys
    //   [sp, #1712..1743] = missing_opts u16[16] (32B)
    sub sp, sp, #1760
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // frame
    ldr x20, [x19, #FR_CMD_ID]      // cmd_id
    mov x0, x20
    bl l_cmd_row
    mov x21, x0                     // cmd_row
    ldrh w22, [x21, #CR_FLAGS]      // cflags

    // 1. arg_required_else_help & subcommand_required
    tbz w22, #1, 2f                 // CF_SUBCMD_REQ == 2 (bit 1)
    ldr w9, [x19, #FR_HAS_SUBCMD]
    cbnz w9, 2f
    // Split frame->used (excluding port-only at root)
    mov x0, x20
    ldr x1, [x19, #FR_USED]
    ldr w2, [x19, #FR_NUSED]
    add x3, sp, #176
    add x4, sp, #96                 // pos_mask
    bl l_split_used
    ldr w9, [sp, #96]
    orr w9, w0, w9
    cbnz w9, 11f
    mov x0, x20
    bl l_err_display_help
    b .vf_ret
11: mov x0, x20
    bl l_err_missing_subcmd
    b .vf_ret

2:  // 2. validate_conflicts: iterate present args in frame->used insertion order
    ldrb w9, [x21, #CR_CONF_COUNT]
    cbz w9, 3f
    ldr x23, [x19, #FR_USED]        // used*
    ldr w24, [x19, #FR_NUSED]       // nused
    mov w25, #0                     // ai
21: cmp w25, w24
    b.hs 3f
    ldrh w26, [x23, x25, lsl #1]    // a
    str wzr, [sp, #96]              // nconflicts = 0
    mov w27, #0                     // bi
22: cmp w27, w24
    b.hs 23f
    ldrh w28, [x23, x27, lsl #1]    // b
    cmp w28, w26
    b.eq 221f
    mov x0, x21
    mov w1, w26
    mov w2, w28
    bl l_pairs_conflict
    cbz x0, 221f
    add x0, sp, #176                // conflicts bufA
    add x1, sp, #96
    mov w2, w28
    mov w3, #256
    bl l_u16_push_uniq
221: add w27, w27, #1
    b 22b
23: ldr w9, [sp, #96]
    cbz w9, 29f
    // Conflict found for former = w26, others = bufA[0..nconflicts-1]
    // used_filtered (bufB, count at [sp+100]) = used minus conflicts
    str wzr, [sp, #100]
    mov w27, #0
24: cmp w27, w24
    b.hs 25f
    ldrh w28, [x23, x27, lsl #1]
    add x0, sp, #176
    ldr w1, [sp, #96]
    mov w2, w28
    bl l_u16_has
    cbnz x0, 241f
    ldr w9, [sp, #100]
    add x10, sp, #688
    strh w28, [x10, x9, lsl #1]
    add w9, w9, #1
    str w9, [sp, #100]
241: add w27, w27, #1
    b 24b
25: // incls (bufC, count at [sp+104]): non-present non-conflicting requires of used_filtered, then used_filtered
    str wzr, [sp, #104]
    ldrb w9, [x21, #CR_REQ_COUNT]
    cbz w9, 26f
    mov w27, #0                     // ui
251: ldr w10, [sp, #100]
    cmp w27, w10
    b.hs 26f
    add x10, sp, #688
    ldrh w28, [x10, x27, lsl #1]    // k
    ldrb w9, [x21, #CR_REQ_START]
    ldrb w11, [x21, #CR_REQ_COUNT]
    str w9, [sp, #108]
    str w11, [sp, #112]
    mov w24, #0                     // ri (safe to reuse w24 now, exiting on conflict!)
252: ldr w11, [sp, #112]
    cmp w24, w11
    b.hs 255f
    ldr w9, [sp, #108]
    add w9, w9, w24
    ADDR x12, line_requires
    add x12, x12, x9, lsl #2
    ldrh w13, [x12, #RP_SRC]
    cmp w13, w28
    b.ne 254f
    ldrh w14, [x12, #RP_NEED]
    str w14, [sp, #116]
    add x0, sp, #688
    ldr w1, [sp, #100]
    mov w2, w14
    bl l_u16_has
    cbnz x0, 254f
    add x0, sp, #176
    ldr w1, [sp, #96]
    ldr w2, [sp, #116]
    bl l_u16_has
    cbnz x0, 254f
    add x0, sp, #1200
    add x1, sp, #104
    ldr w2, [sp, #116]
    mov w3, #256
    bl l_u16_push_uniq
254: add w24, w24, #1
    b 252b
255: add w27, w27, #1
    b 251b
26: // Append used_filtered into incls (bufC)
    mov w27, #0
261: ldr w10, [sp, #100]
    cmp w27, w10
    b.hs 27f
    add x10, sp, #688
    ldrh w2, [x10, x27, lsl #1]
    add x0, sp, #1200
    add x1, sp, #104
    mov w3, #256
    bl l_u16_push_uniq
    add w27, w27, #1
    b 261b
27: // Split incls (bufC) into bufB (u_opts) and pos_mask ([sp+108])
    mov x0, x20
    add x1, sp, #1200
    ldr w2, [sp, #104]
    add x3, sp, #688
    add x4, sp, #108
    bl l_split_used
    mov w27, w0
    add x0, sp, #144
    bl lb_init
    add x0, sp, #144
    mov x1, x20
    mov x2, #0
    mov w3, #0
    add x4, sp, #688
    mov w5, w27
    ldr w6, [sp, #108]
    bl l_build_smart_usage
    mov x0, x20
    mov w1, w26
    add x2, sp, #176
    ldr w3, [sp, #96]
    ldr x4, [sp, #(144 + LB_PTR)]
    ldr x5, [sp, #(144 + LB_LEN)]
    bl l_err_conflict
    b .vf_ret
29: add w25, w25, #1
    b 21b

3:  // 3. validate_required: dyn_req_opts (bufA, [sp+96]), all_req_opts (bufB, [sp+100])
    str wzr, [sp, #96]              // ndyn
    str wzr, [sp, #100]             // nall
    // 3a. Collect dyn_req_opts in frame->used order then line_requires order
    ldrb w9, [x21, #CR_REQ_COUNT]
    cbz w9, 32f
    ldr x23, [x19, #FR_USED]
    ldr w24, [x19, #FR_NUSED]
    mov w25, #0                     // ui
31: cmp w25, w24
    b.hs 32f
    ldrh w26, [x23, x25, lsl #1]
    ldrb w9, [x21, #CR_REQ_START]
    ldrb w10, [x21, #CR_REQ_COUNT]
    ADDR x11, line_requires
    add x11, x11, x9, lsl #2
    mov w12, #0
311: cmp w12, w10
    b.hs 313f
    ldrh w13, [x11, #RP_SRC]
    cmp w13, w26
    b.ne 312f
    ldrh w2, [x11, #RP_NEED]
    str w10, [sp, #108]
    str x11, [sp, #112]
    str w12, [sp, #120]
    add x0, sp, #176
    add x1, sp, #96
    mov w3, #256
    bl l_u16_push_uniq
    ldr w10, [sp, #108]
    ldr x11, [sp, #112]
    ldr w12, [sp, #120]
312: add x11, x11, #RP_SIZE
    add w12, w12, #1
    b 311b
313: add w25, w25, #1
    b 31b

32: // 3b. all_req_opts (bufB) = static_req_opts ++ dyn_req_opts (unique)
    mov x0, x20
    bl l_ucmd_row
    ldrh w9, [x0, #UCR_SREQ_START]
    ldrb w10, [x0, #UCR_SREQ_COUNT]
    ADDR x11, line_usreqs
    add x11, x11, x9, lsl #1
    mov w25, #0
321: cmp w25, w10
    b.hs 322f
    ldrh w2, [x11, x25, lsl #1]
    str w10, [sp, #108]
    str x11, [sp, #112]
    add x0, sp, #688
    add x1, sp, #100
    mov w3, #256
    bl l_u16_push_uniq
    ldr w10, [sp, #108]
    ldr x11, [sp, #112]
    add w25, w25, #1
    b 321b
322: mov w25, #0
323: ldr w9, [sp, #96]
    cmp w25, w9
    b.hs 33f
    add x10, sp, #176
    ldrh w2, [x10, x25, lsl #1]
    add x0, sp, #688
    add x1, sp, #100
    mov w3, #256
    bl l_u16_push_uniq
    add w25, w25, #1
    b 323b

33: // 3c. missing_opts ([sp+1712], count at [sp+104]): in all_req_opts, !used_has && !conflicts_with_used
    str wzr, [sp, #104]
    mov w25, #0
331: ldr w9, [sp, #100]
    cmp w25, w9
    b.hs 34f
    add x10, sp, #688
    ldrh w26, [x10, x25, lsl #1]
    mov x0, x19
    mov w1, w26
    bl l_used_has
    cbnz x0, 332f
    mov x0, x19
    mov x1, x21
    mov w2, w26
    bl l_conflicts_with_used
    cbnz x0, 332f
    add x0, sp, #1712
    add x1, sp, #104
    mov w2, w26
    mov w3, #16
    bl l_u16_push_uniq
332: add w25, w25, #1
    b 331b

34: // 3d. missing_pos_mask (w27, bit 0 / bit 1)
    mov w27, #0
    ldrb w24, [x21, #CR_POS_COUNT]
    cbz w24, 35f
    // Pos 0
    tst w22, #CF_POS0_REQ
    b.ne 341f
    tst w22, #CF_POS0_UNLESS_LIST
    b.eq 342f
    mov x0, x19
    mov w1, #OPT_LIST
    bl l_used_has
    cbnz x0, 342f
341: mov x0, x19
    mov w1, #CONF_POS0
    bl l_used_has
    cbnz x0, 342f
    mov x0, x19
    mov x1, x21
    mov w2, #CONF_POS0
    bl l_conflicts_with_used
    cbnz x0, 342f
    orr w27, w27, #1
342: cmp w24, #2
    b.lo 35f
    tst w22, #CF_POS1_REQ
    b.eq 35f
    mov x0, x19
    mov w1, #CONF_POS1
    bl l_used_has
    cbnz x0, 35f
    mov x0, x19
    mov x1, x21
    mov w2, #CONF_POS1
    bl l_conflicts_with_used
    cbnz x0, 35f
    orr w27, w27, #2

35: // If missing_opts == 0 && missing_pos_mask == 0 -> OK!
    ldr w9, [sp, #104]
    orr w9, w9, w27
    cbz w9, .vf_ok

    // Build missing_keys (bufC, count at [sp+108]): all non-present in all_req_opts, then missing_pos
    str wzr, [sp, #108]
    mov w25, #0
351: ldr w9, [sp, #100]
    cmp w25, w9
    b.hs 353f
    add x10, sp, #688
    ldrh w26, [x10, x25, lsl #1]
    mov x0, x19
    mov w1, w26
    bl l_used_has
    cbnz x0, 352f
    ldr w9, [sp, #108]
    add x10, sp, #1200
    strh w26, [x10, x9, lsl #1]
    add w9, w9, #1
    str w9, [sp, #108]
352: add w25, w25, #1
    b 351b
353: tbz w27, #0, 354f
    ldr w9, [sp, #108]
    add x10, sp, #1200
    mov w11, #CONF_POS0
    strh w11, [x10, x9, lsl #1]
    add w9, w9, #1
    str w9, [sp, #108]
354: tbz w27, #1, 36f
    ldr w9, [sp, #108]
    add x10, sp, #1200
    mov w11, #CONF_POS1
    strh w11, [x10, x9, lsl #1]
    add w9, w9, #1
    str w9, [sp, #108]

36: // Build used_opts (bufB, [sp+112]) + missing_opts, used_pos_mask ([sp+116]) | missing_pos_mask
    mov x0, x20
    ldr x1, [x19, #FR_USED]
    ldr w2, [x19, #FR_NUSED]
    add x3, sp, #688
    add x4, sp, #116
    bl l_split_used
    str w0, [sp, #112]
    mov w25, #0
361: ldr w9, [sp, #104]
    cmp w25, w9
    b.hs 362f
    add x10, sp, #1712
    ldrh w2, [x10, x25, lsl #1]
    add x0, sp, #688
    add x1, sp, #112
    mov w3, #256
    bl l_u16_push_uniq
    add w25, w25, #1
    b 361b
362: ldr w9, [sp, #116]
    orr w9, w9, w27
    str w9, [sp, #116]

    // smart_usage(cmd, dyn_req_opts=bufA, used_opts=bufB, pos_mask=[sp+116]) into LBUF at [sp+144]
    add x0, sp, #144
    bl lb_init
    add x0, sp, #144
    mov x1, x20
    add x2, sp, #176
    ldr w3, [sp, #96]
    add x4, sp, #688
    ldr w5, [sp, #112]
    ldr w6, [sp, #116]
    bl l_build_smart_usage

    mov x0, x20
    add x1, sp, #1200
    ldr w2, [sp, #108]
    ldr x3, [sp, #(144 + LB_PTR)]
    ldr x4, [sp, #(144 + LB_LEN)]
    bl l_err_missing_req
    b .vf_ret

.vf_ok:
    mov x0, #0
.vf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1760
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
    // Walk remaining words under `help`: if unrecognized, emit clap status-2 error; if valid, the page is the answer
    ldr x0, [x24, #FR_CMD_ID]
    add x1, x22, x23, lsl #3        // &argv[i]
    sub x2, x21, x23                // argc - i
    bl l_err_help_sub_walk
    b .lr_ret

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
23: str x2, [sp, #144]              // save name_len across l_find_long
    ldr x0, [x24, #FR_CMD_ID]
    add x1, x25, #2                 // name_ptr
    bl l_find_long
    cbnz x0, 235f
    // Unknown long option -> clap status-2 error
    mov x0, x24
    add x1, x25, #2
    ldr x2, [sp, #144]              // name_len
    add x3, x22, x23, lsl #3        // &argv[i]
    sub x4, x21, x23                // argc - i
    ldr x5, [sp, #136]              // ended
    bl l_err_unknown_long
    b .lr_ret
235: mov x26, x0                     // x26 = OPT_ROW* (reused for this iteration)
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.hi 25f
    // Bare option (FLAG, COUNT, HELP): reject attached value (UnneededAttachedValue)
    cbz x28, 236f
    mov x0, x24
    mov x1, x26
    mov x2, x28
    bl l_err_unneeded_attached
    b .lr_ret
236: mov x0, x24
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.ne 24f
    // --version or --help
    ldrh w10, [x26, #OR_SLOT]
    cmp w10, #OPT_VERSION
    b.eq .lr_ret_version
    ldr x0, [x24, #FR_CMD_ID]
    mov x1, #0
    bl SYM(help_page)
    b .lr_ret
24: mov x0, x24
    mov x1, x26
    mov x2, #0
    mov w3, #0
    mov w4, #1
    bl l_commit_opt
    cbnz x0, .lr_ret
    b .lr_loop

25: // Value option: attached or pending
    mov x0, x24
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
    cbz x28, 26f
    str x28, [sp, #144]
    mov x0, x24
    mov x1, x26
    add x2, sp, #144
    mov w3, #1
    mov w4, #1
    bl l_commit_opt
    cbnz x0, .lr_ret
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
    tbnz w9, #7, 305f               // non-ASCII short flag -> unknown short error
    ldr x0, [x24, #FR_CMD_ID]
    mov w1, w9
    bl l_find_short
    cbnz x0, 31f
305: mov x0, x24
    mov x1, x28
    ldr x2, [sp, #136]              // ended
    bl l_err_unknown_short
    b .lr_ret
31: mov x26, x0                     // OPT_ROW*
    ldrb w9, [x26, #OR_TAKES]
    cmp w9, #TAKES_HELP
    b.ne 32f
    // -h or -V
    mov x0, x24
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
    ldrh w10, [x26, #OR_SLOT]
    cmp w10, #OPT_VERSION
    b.eq .lr_ret_version
    ldr x0, [x24, #FR_CMD_ID]
    mov x1, #1
    bl SYM(help_page)
    b .lr_ret
32: cmp w9, #TAKES_COUNT
    b.hi 34f
    // Flag or Count
    mov x0, x24
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
    mov x0, x24
    mov x1, x26
    mov x2, #0
    mov w3, #0
    mov w4, #1
    bl l_commit_opt
    cbnz x0, .lr_ret
    add x28, x28, #1
    b 30b
34: // Short option taking value
    mov x0, x24
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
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
    mov w4, #1
    bl l_commit_opt
    cbnz x0, .lr_ret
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
    b.lo 40f
    // Step 5: no matching positional slot -> match_arg_error
    mov x0, x24
    mov x1, x25
    ldr x2, [sp, #136]              // ended
    bl l_err_match_arg
    b .lr_ret
40: // Compute multi = (pos_counter == 0 ? CF_POS0_MULTI : CF_POS1_MULTI)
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
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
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
    mov w1, #1
    bl l_resolve_pending
    cbnz x0, .lr_ret
    mov x0, x24
    bl l_validate_frame
    cbnz x0, .lr_ret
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
    b.eq 0f
    cmp x10, #GLS_VERSION
    b.ne 1f
0:  ldr x0, [x9, #GL_CMD_ID]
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

    // Pre-pass: verify UTF-8 on remaining args (except raw OS path value of --db) and sum lengths
    mov x25, x22
    mov x26, #1
.lo_pre:
    cmp x25, x23
    b.ge .lo_alloc
    ldr x0, [x24, x25, lsl #3]
    bl l_utf8_len
    tbz x0, #63, .lo_pre_ok
    // Allow non-UTF-8 raw OS bytes if this arg is the value of --db (either "--db=<bytes>" or preceded by "--db")
    ldr x9, [x24, x25, lsl #3]
    ldrb w10, [x9]
    cmp w10, #'-'
    b.ne .lo_pre_prev
    ldrb w10, [x9, #1]
    cmp w10, #'-'
    b.ne .lo_pre_prev
    ldrb w10, [x9, #2]
    cmp w10, #'d'
    b.ne .lo_pre_prev
    ldrb w10, [x9, #3]
    cmp w10, #'b'
    b.ne .lo_pre_prev
    ldrb w10, [x9, #4]
    cmp w10, #'='
    b.eq .lo_pre_raw
.lo_pre_prev:
    cmp x25, x22
    b.ls .lo_fail
    sub x10, x25, #1
    ldr x0, [x24, x10, lsl #3]
    ADDR x1, opt_db
    bl l_streq
    cbz x0, .lo_fail
.lo_pre_raw:
    ldr x0, [x24, x25, lsl #3]
    bl l_strlen
.lo_pre_ok:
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
    cmp w13, #2
    b.eq .lo_lmaybe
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

.lo_lmaybe:                         // the value may be missing, and is empty then: at the end, or before another option
    cbnz x10, 64f
    ADDR x10, str_empty
    add x9, x22, #1
    cmp x9, x23
    b.ge 64f
    ldr x9, [x24, x9, lsl #3]
    ldrb w0, [x9]
    cmp w0, #'-'
    b.ne 60f
    ldrb w1, [x9, #1]
    cbnz w1, 64f
60: mov x10, x9
    add x22, x22, #1
    b 64f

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

// The messages carry clap's styles (error: bold red, what is wrong yellow, what is right green, a literal bold). lb_finish_note takes them out.
str_opt_now:        .asciz "--now"
str_opt_jsonl:      .asciz "--jsonl"
str_gt_dots:        .asciz ">..."
str_sp_cmd:         .asciz " <COMMAND>"
str_sp_lt:          .asciz " <"
str_sp_flush_grp:   .asciz " <--flush-only>"
str_nl_lbrack:      .asciz "\n  ["
str_colon_sp:       .asciz ": "
str_comma_sp:       .asciz ", "
str_nl_usage:       .asciz "\n\n"
str_try_help:       .asciz "\n\nFor more information, try '\033[1m--help\033[0m'.\n"
str_err_unexp_arg:  .asciz "\033[1m\033[31merror:\033[0m unexpected argument '\033[33m"
str_sq_found:       .asciz "\033[0m' found"
str_tip_sim_arg:    .asciz "\n\n  \033[32mtip:\033[0m a similar argument exists: '\033[32m--"
str_tip_pass_val:   .asciz "\n  \033[32mtip:\033[0m to pass '\033[33m"
str_as_val_use:     .asciz "\033[0m' as a value, use '\033[32m-- "
str_as_val_use_bin: .asciz "\033[0m' as a value, use '\033[32m"
str_sp_dd_sp:       .asciz " -- "
str_tip_sq:         .asciz "\n  \033[32mtip:\033[0m '\033[32m"
str_sp_dd:          .asciz " --"
str_sq_exists:      .asciz "\033[0m' exists"
str_tip_sub_dd1:    .asciz "\033[0m' found\n\n  \033[32mtip:\033[0m subcommand '\033[32m"
str_tip_sub_dd2:    .asciz "\033[0m' exists; to use it, remove the '\033[33m--\033[0m' before it"
str_err_unrec_sub:  .asciz "\033[1m\033[31merror:\033[0m unrecognized subcommand '\033[33m"
str_tip_sim_sub1:   .asciz "\n\n  \033[32mtip:\033[0m a similar subcommand exists: "
str_tip_sim_subn:   .asciz "\n\n  \033[32mtip:\033[0m some similar subcommands exist: "
str_err_sq:         .asciz "\033[1m\033[31merror:\033[0m '\033[33m"
str_req_subcmd:     .asciz "\033[0m' requires a subcommand but one was not provided"
str_nl_subcmds:     .asciz "\n  [subcommands: "
str_err_the_arg:    .asciz "\033[1m\033[31merror:\033[0m the argument '\033[33m"
str_dup_tail:       .asciz "\033[0m' cannot be used multiple times"
str_cant_with:      .asciz "\033[0m' cannot be used with"
str_sp_sq:          .asciz " '\033[33m"
str_nl_2sp_yellow:  .asciz "\n  \033[33m"
str_nl_2sp_green:   .asciz "\n  \033[32m"
str_green:          .asciz "\033[32m"
str_off:            .asciz "\033[0m"
str_off_sq:         .asciz "\033[0m'"
str_err_miss_req:   .asciz "\033[1m\033[31merror:\033[0m the following required arguments were not provided:"
str_err_val_req:    .asciz "\033[1m\033[31merror:\033[0m a value is required for '\033[33m"
str_none_supp:      .asciz "\033[0m' but none was supplied"
str_lbl_poss_vals:  .asciz "possible values"
str_err_inv_val:    .asciz "\033[1m\033[31merror:\033[0m invalid value '\033[33m"
str_sq_for_sq:      .asciz "\033[0m' for '\033[1m"
str_tip_sim_val:    .asciz "\n\n  \033[32mtip:\033[0m a similar value exists: '\033[32m"
str_sq_colon_sp:    .asciz "\033[0m': "
str_err_unexp_val:  .asciz "\033[1m\033[31merror:\033[0m unexpected value '\033[33m"
str_no_more_exp:    .asciz "\033[0m' found; no more were expected"
str_err_inv_utf8:   .asciz "\033[1m\033[31merror:\033[0m invalid UTF-8 was detected in one or more arguments"
str_rsn_empty:      .asciz "cannot parse integer from empty string"
str_rsn_digit:      .asciz "invalid digit found in string"
str_rsn_large:      .asciz "number too large to fit in target type"
str_rsn_small:      .asciz "number too small to fit in target type"
str_rsn_moment:     .asciz "invalid moment"
str_rng_byte:       .asciz " is not in 0..=255"
str_rng_medium:     .asciz " is not in 0..=4294967295"
str_rng_signed:     .asciz " is not in -2147483648..=2147483647"

.p2align 2
line_ustrpool:
    LINE_USTRPOOL

.p2align 2

.p2align 3
line_ucmds:
    LINE_UCMD_TABLE

.p2align 3
line_uopts:
    LINE_UOPT_TABLE

.p2align 2
line_usubs:
    LINE_USUB_TABLE

.p2align 2
line_upvs:
    LINE_UPV_TABLE

.p2align 2
line_ualiases:
    LINE_UALIAS_TABLE

.p2align 2
line_usreqs:
    LINE_USREQ_TABLE

.p2align 2
line_help_sub_usage:
    LINE_HELP_SUB_USAGE

NOTE_STACK
