// line.S (arm64): the command line. In doubt it says NOT_MINE, and br-full reads the line as clap does.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

TEXT

// l_utf8_len(x0 = C string): byte length if valid UTF-8 (RFC 3629), or -1
l_utf8_len:
    mov x1, x0
1:  ldrb w2, [x0]
    cbz w2, 9f
    tbz w2, #7, 2f                  // ASCII fast path
    cmp w2, #0xC2
    b.lo 8f
    cmp w2, #0xDF
    b.hi 3f
    // 2-byte: C2..DF, 80..BF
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
    // 3-byte: E0 A0..BF, ED 80..9F, else 80..BF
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
    // 4-byte: F0 90..BF, F4 80..8F, F1..F3 80..BF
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

// l_streq(x0 = a, x1 = b): 1 if equal C strings, else 0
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

// l_strneq(x0 = ptr, x1 = len, x2 = C string): 1 if equal, else 0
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

// l_parse_now(x0 = C string, x1 = &sec, x2 = &nsec): parses SECONDS[.FRAC(1..9)] into u64 sec (<= INT64_MAX) and u64 nsec.
// Returns 0 on success, NOT_MINE on error.
l_parse_now:
    mov x3, #0                      // sec
    mov x4, #0                      // seen_digit
    mov x5, #10
    mov x6, #0xCCCC                 // 922337203685477580 = 0x0CCCCCCCCCCCCCC
    movk x6, #0xCCCC, lsl #16
    movk x6, #0xCCCC, lsl #32
    movk x6, #0x0CCC, lsl #48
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
    cmp w7, #7
    b.hi 8f
11: madd x3, x3, x5, x7
    mov x4, #1
    add x0, x0, #1
    b 1b
2:  cbz x4, 8f
    str x3, [x1]
    str xzr, [x2]
    mov x0, #0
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
    str x3, [x1]
    str x5, [x2]
    mov x0, #0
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

// line_read(): global options before the command into CTX_FLAGS, --now (or system clock) into CTX_NOW_*,
// command word index into CTX_CMD. Returns 0, or NOT_MINE if any unrecognized/invalid/duplicate option or no command.
FN(line_read)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ADDR x19, SYM(g_ctx)
    stp xzr, xzr, [x19, #CTX_FLAGS] // CTX_FLAGS = 0, CTX_CMD = 0
    add x0, x19, #CTX_NOW_SEC
    bl SYM(sys_clock)
    ldp x20, x21, [x19, #CTX_ARGC]  // x20 = argc, x21 = argv
    mov x22, #1                     // i = 1
    mov x23, #0                     // flags
    mov x24, #0                     // seen mask (bit0=json,1=no-db,2=quiet,3=no-color,4=no-daemon,5=now)
1:  cmp x22, x20
    b.ge 8f
    ldr x25, [x21, x22, lsl #3]     // arg = argv[i]
    mov x0, x25
    bl l_utf8_len
    tbnz x0, #63, 8f                // non-UTF-8 -> NOT_MINE
    ldrb w1, [x25]
    cbz w1, 8f                      // empty word -> NOT_MINE
    cmp w1, #'-'
    b.ne 7f                         // command word found

    // --version or -V at root acts as the command word for cmd_version_flag
    mov x0, x25
    ADDR x1, opt_version
    bl l_streq
    cbnz x0, 7f
    mov x0, x25
    ADDR x1, opt_V
    bl l_streq
    cbnz x0, 7f

    // --json
    mov x0, x25
    ADDR x1, opt_json
    bl l_streq
    cbz x0, 2f
    tbnz x24, #0, 8f
    orr x24, x24, #1
    orr x23, x23, #F_JSON
    add x22, x22, #1
    b 1b

2:  // --no-db
    mov x0, x25
    ADDR x1, opt_no_db
    bl l_streq
    cbz x0, 3f
    tbnz x24, #1, 8f
    orr x24, x24, #2
    orr x23, x23, #F_NO_DB
    add x22, x22, #1
    b 1b

3:  // --quiet or -q
    mov x0, x25
    ADDR x1, opt_quiet
    bl l_streq
    cbnz x0, 31f
    mov x0, x25
    ADDR x1, opt_q
    bl l_streq
    cbz x0, 4f
31: tbnz x24, #2, 8f
    orr x24, x24, #4
    orr x23, x23, #F_QUIET
    add x22, x22, #1
    b 1b

4:  // --no-color
    mov x0, x25
    ADDR x1, opt_no_color
    bl l_streq
    cbz x0, 5f
    tbnz x24, #3, 8f
    orr x24, x24, #8
    orr x23, x23, #F_NO_COLOR
    add x22, x22, #1
    b 1b

5:  // --no-daemon
    mov x0, x25
    ADDR x1, opt_no_daemon
    bl l_streq
    cbz x0, 6f
    tbnz x24, #4, 8f
    orr x24, x24, #16
    add x22, x22, #1
    b 1b

6:  // --now VAL or --now=VAL
    mov x0, x25
    ADDR x1, opt_now
    bl l_streq
    cbz x0, 61f
    tbnz x24, #5, 8f
    orr x24, x24, #32
    add x22, x22, #1
    cmp x22, x20
    b.ge 8f
    ldr x0, [x21, x22, lsl #3]
    mov x25, x0
    bl l_utf8_len
    tbnz x0, #63, 8f
    mov x0, x25
    b 62f
61: mov x0, x25
    mov x1, #6
    ADDR x2, opt_now_eq
    bl l_strneq
    cbz x0, 8f
    tbnz x24, #5, 8f
    orr x24, x24, #32
    add x0, x25, #6
62: add x1, x19, #CTX_NOW_SEC
    add x2, x19, #CTX_NOW_NSEC
    bl l_parse_now
    tbnz x0, #63, 8f
    add x22, x22, #1
    b 1b

7:  stp x23, x22, [x19, #CTX_FLAGS] // CTX_FLAGS = flags, CTX_CMD = i
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(line_read)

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
// Returns 0 on success, NOT_MINE if any unknown/invalid/duplicate option or non-UTF-8 arg.
FN(line_options)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Local stack slots: [sp, #96] = nwords (u64), [sp, #104] = noptions (u64)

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

    // Pre-pass: verify UTF-8 on all remaining args and sum lengths for worst-case option count
    mov x25, x22                    // k = start
    mov x26, #1                     // total_chars (at least 1)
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
    sub x0, x23, x22                // rem = argc - start
    cbz x0, .lo_empty
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #L_WORDS]
    lsl x0, x26, #4
    bl SYM(arena_alloc)
    str x0, [x21, #L_OPTIONS]

    ldr x25, [x19, #CTX_FLAGS]      // x25 = cur_flags
    and x26, x25, #15               // x26 = seen_global (bits 0..3 from pre-command flags; bit 4 = no-daemon)
    mov x27, #0                     // x27 = ended (after "--")
    stp xzr, xzr, [sp, #96]         // nwords = 0, noptions = 0

.lo_loop:
    cmp x22, x23
    b.ge .lo_done
    ldr x28, [x24, x22, lsl #3]     // arg = argv[i]
    cbnz x27, .lo_pos
    ldrb w0, [x28]
    cmp w0, #'-'
    b.ne .lo_pos
    ldrb w1, [x28, #1]
    cbz w1, .lo_pos                 // "-" alone is a positional word
    cmp w1, #'-'
    b.ne .lo_short

    // Starts with "--"
    ldrb w2, [x28, #2]
    cbnz w2, .lo_long
    mov x27, #1                     // exact "--" ends options
    add x22, x22, #1
    b .lo_loop

.lo_pos:
    ldr x0, [sp, #96]               // nwords
    ldr x1, [x21, #L_WORDS]
    str x28, [x1, x0, lsl #3]
    add x0, x0, #1
    str x0, [sp, #96]
    add x22, x22, #1
    b .lo_loop

// ---- Long option (--name or --name=val) ----
.lo_long:
    // Scan for '=' to find name_len (x9) and eq_ptr (x10, 0 if none)
    add x10, x28, #2
1:  ldrb w0, [x10]
    cbz w0, 2f
    cmp w0, #'='
    b.eq 3f
    add x10, x10, #1
    b 1b
2:  sub x9, x10, x28                // name_len = strlen(arg)
    mov x10, #0                     // no '='
    b 4f
3:  sub x9, x10, x28                // name_len = eq_ptr - arg
    add x10, x10, #1                // x10 = attached value pointer (non-zero!)

4:  // 1. Search caller's OPTION table first
    cbz x20, .lo_long_global
    mov x11, x20
.lo_ltab:
    ldr x12, [x11]                  // opt->name
    cbz x12, .lo_long_global
    mov x0, x28
    mov x1, x9
    mov x2, x12
    // Preserve x9, x10, x11, x12 across l_strneq (it only touches x0..x4)
    bl l_strneq
    cbnz x0, .lo_lmatch
    add x11, x11, #16
    b .lo_ltab

.lo_lmatch:
    ldr w13, [x11, #8]              // takes_value
    ldr w14, [x11, #12]             // slot (zero-extended into x14)
    cbnz w13, .lo_lval

    // Flag in table: reject =val and reject duplicate slot
    cbnz x10, .lo_fail
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
    // Record (slot, "")
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    add x2, x0, x1, lsl #4
    ADDR x3, str_empty
    stp x14, x3, [x2]
    add x1, x1, #1
    str x1, [sp, #104]
    // If opt->name is "--robot", also set F_JSON
    ldr x0, [x11]
    ADDR x1, opt_robot
    bl l_streq
    cbz x0, 5f
    orr x25, x25, #F_JSON
5:  add x22, x22, #1
    b .lo_loop

.lo_lval:
    // Value option in table: attached x10 or next argv
    cbnz x10, 6f
    add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
    ldrb w0, [x10]
    cmp w0, #'-'
    b.ne 6f
    ldrb w1, [x10, #1]
    cbnz w1, .lo_fail               // value starting with '-' (other than "-") -> NOT_MINE

6:  // Special validation for "--format" (no dup; only "json" or "text")
    ldr x0, [x11]
    ADDR x1, opt_format
    bl l_streq
    cbz x0, 62f
    ldr x0, [x21, #L_OPTIONS]
    ldr x1, [sp, #104]
    mov x2, x14
    bl l_slot_seen
    cbnz x0, .lo_fail
    mov x0, x10
    ADDR x1, val_json
    bl l_streq
    cbz x0, 61f
    orr x25, x25, #F_JSON
    b 64f
61: mov x0, x10
    ADDR x1, val_text
    bl l_streq
    cbz x0, .lo_fail
    b 64f

62: // "--limit" and "--sort" are never repeatable in br
    ldr x0, [x11]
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

// ---- Global long options ----
.lo_long_global:
    cbnz x10, .lo_fail              // all handled globals are flags, so --opt=val is invalid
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
    cbz x0, .lo_fail
    tbnz x26, #4, .lo_fail
    orr x26, x26, #16
    add x22, x22, #1
    b .lo_loop

// ---- Short option(s) (-x, -xy, -xVAL, -x=VAL, -xyVAL) ----
.lo_short:
    add x9, x28, #1                 // p = arg + 1
.lo_sloop:
    ldrb w10, [x9]                  // ch = *p
    cbz w10, .lo_snext
    tbnz w10, #7, .lo_fail          // non-ASCII short option -> NOT_MINE

    // 1. Search caller's OPTION table for "-<ch>"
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
    ldr w13, [x11, #8]              // takes_value
    ldr w14, [x11, #12]             // slot
    cbnz w13, .lo_sval

    // Short flag in table: reject duplicate slot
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
    // Short value option: attached (tail or =tail) or next argv
    ldrb w0, [x9, #1]
    cbz w0, 82f
    cmp w0, #'='
    b.ne 83f
    add x10, x9, #2                 // -n=VALUE
    b 84f
83: add x10, x9, #1                 // -nVALUE
    b 84f
82: add x22, x22, #1
    cmp x22, x23
    b.ge .lo_fail
    ldr x10, [x24, x22, lsl #3]
    ldrb w0, [x10]
    cmp w0, #'-'
    b.ne 84f
    ldrb w1, [x10, #1]
    cbnz w1, .lo_fail               // value starting with '-' (other than "-") -> NOT_MINE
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
    b.ne .lo_fail
    tbnz x26, #2, .lo_fail
    orr x26, x26, #4
    orr x25, x25, #F_QUIET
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

// line_value(x0 = const LINE *line, w1 = uint32_t slot): last value for slot, "" for a flag, or 0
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

RODATA
.p2align 2
pow10_table:
    .word 100000000, 10000000, 1000000, 100000, 10000, 1000, 100, 10, 1
str_empty:     .asciz ""
opt_version:   .asciz "--version"
opt_V:         .asciz "-V"
opt_json:      .asciz "--json"
opt_no_db:     .asciz "--no-db"
opt_quiet:     .asciz "--quiet"
opt_q:         .asciz "-q"
opt_no_color:  .asciz "--no-color"
opt_no_daemon: .asciz "--no-daemon"
opt_now:       .asciz "--now"
opt_now_eq:    .asciz "--now="
opt_robot:     .asciz "--robot"
opt_format:    .asciz "--format"
opt_limit:     .asciz "--limit"
opt_sort:      .asciz "--sort"
val_json:      .asciz "json"
val_text:      .asciz "text"

NOTE_STACK
