// read_epic.S (arm64): `br epic status` (SPEC.md S25.5-S25.7, l2-reads.txt, lane 2).
// Exports:
//   int64_t cmd_epic_status(void)
// Handles JSON, TOON (via main.S toon_finish), quiet (-q), plain text, rich TTY panels (panel.S),
// and TERM=DUMB crossterm inline colors.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "panel.h"

// Entry per open epic (32 bytes)
#define RE_ISSUE     0      // const ISSUE *
#define RE_TOTAL     8      // u64
#define RE_CLOSED    16     // u64
#define RE_ELIG      24     // u64 (0 or 1)
#define RE_SIZE      32

// Command state allocated zeroed in arena (288 bytes)
#define ES_SETUP     0      // SETUP (128)
#define ES_SET       128    // SET (64)
#define ES_LINE      192    // LINE (32)
#define ES_ENTRIES   224    // RE*
#define ES_NENTRIES  232    // u64
#define ES_ELIG_ONLY 240    // u32
#define ES_IS_JSON   244    // u32
#define ES_IS_QUIET  248    // u32
#define ES_NO_COLOR  252    // u32
#define ES_SIZE      256

RODATA
es_s_epic:          .ascii "epic"
es_s_pchild:        .ascii "parent-child"
es_env_no_color:    .asciz "NO_COLOR="
es_env_term:        .asciz "TERM="
es_env_tmpdir:      .asciz "TMPDIR="
es_s_dumb_lo:       .asciz "dumb"

TEXT_LIT es_j_lbr,          "["
TEXT_LIT es_j_comma,        ","
TEXT_LIT es_j_open,         "{\"epic\":"
TEXT_LIT es_j_tot,          "},\"total_children\":"
TEXT_LIT es_j_cls,          ",\"closed_children\":"
TEXT_LIT es_j_elig_t,       ",\"eligible_for_close\":true}"
TEXT_LIT es_j_elig_f,       ",\"eligible_for_close\":false}"
TEXT_LIT es_j_rbr_nl,       "]\n"

TEXT_LIT es_t_none,         "No open epics found\n"
TEXT_LIT es_t_none_bare,    "No open epics found"
TEXT_LIT es_t_check_sp,     "\xe2\x9c\x93 "
TEXT_LIT es_t_circ_sp,      "\xe2\x97\x8b "
TEXT_LIT es_t_check,        "\xe2\x9c\x93"
TEXT_LIT es_t_circ,         "\xe2\x97\x8b"
TEXT_LIT es_t_sp,           " "
TEXT_LIT es_t_nl,           "\n"
TEXT_LIT es_t_prog1,        "   Progress: "
TEXT_LIT es_t_slash,        "/"
TEXT_LIT es_t_prog2,        " children closed ("
TEXT_LIT es_t_prog3,        "%)\n"
TEXT_LIT es_t_elig_ln,      "   Eligible for closure\n"
TEXT_LIT es_t_elig_txt,     "Eligible for closure"

// Rich panel literals
TEXT_LIT es_r_title,        "Epic Status"
TEXT_LIT es_r_ind,          "\n   "
TEXT_LIT es_r_ind3,         "   "
TEXT_LIT es_r_lbr,          "["
TEXT_LIT es_r_rbr_sp,       "] "
TEXT_LIT es_r_fill,         "\xe2\x96\x88"
TEXT_LIT es_r_empty,        "\xe2\x96\x91"
TEXT_LIT es_r_lparen,       "("
TEXT_LIT es_r_rpct,         "%)"
TEXT_LIT es_r_ready,        "Ready for closure"

// Crossterm ANSI fragments (TERM=DUMB colored plain mode)
TEXT_LIT es_ct_10,          "\x1b[38;5;10m"
TEXT_LIT es_ct_11,          "\x1b[38;5;11m"
TEXT_LIT es_ct_14,          "\x1b[38;5;14m"
TEXT_LIT es_ct_fg_rst,      "\x1b[39m"
TEXT_LIT es_ct_bold,        "\x1b[1m"
TEXT_LIT es_ct_rst,         "\x1b[0m"

TEXT

// es_clean_to_str(x0=p, x1=n, x2=STR *out): runs out_clean(p, n, 0) into arena STR via out_taken
.p2align 2
es_clean_to_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    mov x0, x20
    mov x1, x19
    bl SYM(out_taken)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// es_is_dumb_upper_colored(w0=no_color) -> 1 if TTY && !no_color && NO_COLOR empty && TERM != "dumb" && ci_eq(TERM,"dumb") && display.color!=0
.p2align 2
es_is_dumb_upper_colored:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbnz w0, 8f
    mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 8f
    ADDR x0, es_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ADDR x0, es_env_term
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    // Must be 4 chars, case-insensitively "dumb", and NOT exact lowercase "dumb"
    ldrb w9, [x19, #0]
    cbz w9, 8f
    ldrb w10, [x19, #1]
    cbz w10, 8f
    ldrb w11, [x19, #2]
    cbz w11, 8f
    ldrb w12, [x19, #3]
    cbz w12, 8f
    ldrb w13, [x19, #4]
    cbnz w13, 8f
    orr w14, w9, #32
    cmp w14, #'d'
    b.ne 8f
    orr w14, w10, #32
    cmp w14, #'u'
    b.ne 8f
    orr w14, w11, #32
    cmp w14, #'m'
    b.ne 8f
    orr w14, w12, #32
    cmp w14, #'b'
    b.ne 8f
    // Reject exact lowercase "dumb"
    cmp w9, #'d'
    b.ne 2f
    cmp w10, #'u'
    b.ne 2f
    cmp w11, #'m'
    b.ne 2f
    cmp w12, #'b'
    b.eq 8f
2:  bl SYM(setup_display_color)
    cbz x0, 8f                      // 0 = explicitly disabled; -1 or 1 = enabled
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// es_count_children(x0=const SET *set, x1=const STR *epic_id, x2=u64 *total_out, x3=u64 *closed_out)
// S25.5: counts non-template issues with at least one parent-child dep targeting epic_id.
.p2align 2
es_count_children:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    ldp x19, x20, [x0, #S_ISSUES]   // issues, count
    ldp x21, x22, [x1]              // epic_id.p, epic_id.n
    mov x23, x2                     // total_out
    mov x24, x3                     // closed_out
    mov x25, #0                     // total
    mov x26, #0                     // closed
    mov x27, #0                     // i = 0..count-1
1:  cmp x27, x20
    b.hs 9f
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x19          // &issues[i]
    ldr w9, [x28, #I_BITS]
    tbnz w9, #1, 4f                 // IB_TEMPLATE -> skip
    ldr w10, [x28, #I_NDEPS]
    cbz w10, 4f
    ldr x11, [x28, #I_DEPS]
    mov x12, #0                     // j = 0..ndeps-1
2:  cmp x12, x10
    b.hs 4f
    mov x13, #DEP_SIZE
    madd x14, x12, x13, x11         // &deps[j]
    ldp x0, x1, [x14, #D_TYPE]
    cmp x1, #12                     // "parent-child"
    b.ne 3f
    stp x10, x11, [sp, #-16]!
    stp x12, x14, [sp, #-16]!
    ADDR x1, es_s_pchild
    mov x2, #12
    bl SYM(k_equal)
    ldp x12, x14, [sp], #16
    ldp x10, x11, [sp], #16
    cbz x0, 3f
    ldp x0, x1, [x14, #D_TARGET]
    cmp x1, x22
    b.ne 3f
    stp x10, x11, [sp, #-16]!
    stp x12, x14, [sp, #-16]!
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    ldp x12, x14, [sp], #16
    ldp x10, x11, [sp], #16
    cbz x0, 3f
    // Matched child! Count once per issue
    add x25, x25, #1
    ldr w9, [x28, #I_BITS]
    tbz w9, #4, 4f                  // IB_TERMINAL
    add x26, x26, #1
    b 4f
3:  add x12, x12, #1
    b 2b
4:  add x27, x27, #1
    b 1b
9:  str x25, [x23]
    str x26, [x24]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// es_collect(x0=ES_CTX *st) -> 0 ok, NOT_MINE err
// Collects open non-template epics (filtered by ES_ELIG_ONLY), sorted by newest_key (order.S::keys_sorted).
.p2align 2
es_collect:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR type_str
    // [sp, #112..119]: total
    // [sp, #120..127]: closed
    // [sp, #128..135]: u64 *closed_by_idx
    mov x19, x0                     // st
    ldp x20, x21, [x19, #(ES_SET + S_ISSUES)]
    cbz x21, .Lesc_ok

    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // KEY *keys
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // u64 *totals_by_idx
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // u64 *closed_by_idx

    mov x24, #0                     // nmatched
    mov x25, #0                     // i = 0..count-1
1:  cmp x25, x21
    b.hs 5f
    mov x9, #ISSUE_SIZE
    madd x26, x25, x9, x20          // &issues[i]
    ldr w9, [x26, #I_BITS]
    tbnz w9, #1, 4f                 // IB_TEMPLATE
    tbnz w9, #4, 4f                 // IB_TERMINAL
    mov x0, x26
    mov x1, #I_TYPE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .Lesc_fail
    ldp x0, x9, [sp, #96]
    cmp x9, #4
    b.ne 4f
    ADDR x1, es_s_epic
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 4f
    // Count children
    add x0, x19, #ES_SET
    add x1, x26, #I_ID
    add x2, sp, #112
    add x3, sp, #120
    bl es_count_children
    ldp x9, x10, [sp, #112]         // total, closed
    ldr w11, [x19, #ES_ELIG_ONLY]
    cbz w11, 2f
    cbz x9, 4f
    cmp x9, x10
    b.ne 4f
2:  str x9, [x23, x25, lsl #3]
    ldr x11, [sp, #128]
    str x10, [x11, x25, lsl #3]
    // newest_key: priority asc, created_at desc, id asc
    ldr x9, [x26, #I_CREATED_SEC]
    ldr w10, [x26, #I_CREATED_NS]
    mov x11, #0x8000000000
    add x9, x9, x11
    mov x13, #0xffffffffff
    eor x9, x9, x13
    mvn w10, w10
    ldr w12, [x26, #I_PRIORITY]
    and w12, w12, #255
    orr x9, x9, x12, lsl #40
    add x14, x22, x24, lsl #4
    str x9, [x14, #K_HIGH]
    stp w10, w25, [x14, #K_LOW]
    add x24, x24, #1
4:  add x25, x25, #1
    b 1b

5:  cbz x24, .Lesc_ok
    mov x0, x22
    mov x1, x24
    mov x2, x20
    bl SYM(keys_sorted)
    mov x22, x0

    mov x9, #RE_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x27, x0                     // RE *entries
    ldr x28, [sp, #128]             // closed_by_idx
    mov x25, #0
6:  cmp x25, x24
    b.hs 7f
    add x9, x22, x25, lsl #4
    ldr w10, [x9, #K_INDEX]
    mov x11, #ISSUE_SIZE
    madd x12, x10, x11, x20         // ISSUE*
    ldr x13, [x23, x10, lsl #3]     // total
    ldr x14, [x28, x10, lsl #3]     // closed
    mov x15, #0
    cbz x13, 61f
    cmp x13, x14
    cset x15, eq
61: mov x9, #RE_SIZE
    madd x16, x25, x9, x27
    stp x12, x13, [x16, #RE_ISSUE]
    stp x14, x15, [x16, #RE_CLOSED]
    add x25, x25, #1
    b 6b
7:  str x27, [x19, #ES_ENTRIES]
    str x24, [x19, #ES_NENTRIES]
.Lesc_ok:
    mov x0, #0
    b .Lesc_ret
.Lesc_fail:
    mov x0, #NOT_MINE
.Lesc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// es_percent(x0=closed, x1=total) -> pct (0..100)
.p2align 2
es_percent:
    cbz x1, 9f
    cmp x0, x1
    csel x0, x0, x1, lo
    mov x9, #100
    mul x0, x0, x9
    udiv x0, x0, x1
    ret
9:  mov x0, #0
    ret

// es_bar_filled(x0=closed, x1=total) -> 0..20
.p2align 2
es_bar_filled:
    cbz x1, 9f
    cmp x0, x1
    csel x0, x0, x1, lo
    mov x9, #20
    mul x0, x0, x9
    udiv x0, x0, x1
    ret
9:  mov x0, #0
    ret

// es_emit_json(x0=ES_CTX *st) -> 0 or NOT_MINE
.p2align 2
es_emit_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ADDR x0, es_j_lbr
    mov x1, #es_j_lbr_len
    bl SYM(out_bytes)
    ldp x20, x21, [x19, #ES_ENTRIES]
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    ADDR x0, es_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  ADDR x0, es_j_open
    mov x1, #es_j_open_len
    bl SYM(out_bytes)
    mov x9, #RE_SIZE
    madd x23, x22, x9, x20
    ldr x24, [x23, #RE_ISSUE]
    // Suppress I_NLABELS temporarily so out_fields omits "labels" (S25.6)
    ldr w9, [x24, #I_NLABELS]
    str w9, [sp, #64]
    str wzr, [x24, #I_NLABELS]
    mov x0, x24
    bl SYM(out_fields)
    ldr w9, [sp, #64]
    str w9, [x24, #I_NLABELS]
    cbnz x0, 8f
    ADDR x0, es_j_tot
    mov x1, #es_j_tot_len
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_TOTAL]
    bl SYM(out_u64)
    ADDR x0, es_j_cls
    mov x1, #es_j_cls_len
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_CLOSED]
    bl SYM(out_u64)
    ldr x9, [x23, #RE_ELIG]
    cbz x9, 3f
    ADDR x0, es_j_elig_t
    mov x1, #es_j_elig_t_len
    b 4f
3:  ADDR x0, es_j_elig_f
    mov x1, #es_j_elig_f_len
4:  bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
9:  ADDR x0, es_j_rbr_nl
    mov x1, #es_j_rbr_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b 10f
8:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// es_emit_plain(x0=ES_CTX *st, x1=dumb_hi) -> 0 or NOT_MINE
.p2align 2
es_emit_plain:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR tmp
    mov x19, x0                     // st
    mov x26, x1                     // dumb_hi
    ldp x20, x21, [x19, #ES_ENTRIES]
    cbnz x21, 1f
    ADDR x0, es_t_none
    mov x1, #es_t_none_len
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

1:  mov x22, #0
2:  cmp x22, x21
    b.hs 90f
    mov x9, #RE_SIZE
    madd x23, x22, x9, x20
    ldr x24, [x23, #RE_ISSUE]
    ldr x0, [x23, #RE_CLOSED]
    ldr x1, [x23, #RE_TOTAL]
    bl es_percent
    mov x25, x0                     // pct

    // Icon
    ldr x9, [x23, #RE_ELIG]
    cbnz x26, 20f
    // Plain monochrome icon
    cbz x9, 11f
    ADDR x0, es_t_check_sp
    mov x1, #es_t_check_sp_len
    b 12f
11: ADDR x0, es_t_circ_sp
    mov x1, #es_t_circ_sp_len
12: bl SYM(out_bytes)
    // id + " " + title + "\n"
    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #80]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, es_t_sp
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #80]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, es_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    // "   Progress: <closed>/<total> children closed (<pct>%)\n"
    ADDR x0, es_t_prog1
    mov x1, #es_t_prog1_len
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_CLOSED]
    bl SYM(out_u64)
    ADDR x0, es_t_slash
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_TOTAL]
    bl SYM(out_u64)
    ADDR x0, es_t_prog2
    mov x1, #es_t_prog2_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, es_t_prog3
    mov x1, #es_t_prog3_len
    bl SYM(out_bytes)
    ldr x9, [x23, #RE_ELIG]
    cbz x9, 19f
    ADDR x0, es_t_elig_ln
    mov x1, #es_t_elig_ln_len
    bl SYM(out_bytes)
19: ADDR x0, es_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b 39f

20: // TERM=DUMB crossterm colored plain output!
    cbz x9, 21f
    ADDR x0, es_ct_10
    mov x1, #es_ct_10_len
    bl SYM(out_bytes)
    ADDR x0, es_t_check
    mov x1, #es_t_check_len
    bl SYM(out_bytes)
    ADDR x0, es_ct_fg_rst
    mov x1, #es_ct_fg_rst_len
    bl SYM(out_bytes)
    b 23f
21: cbz x25, 22f
    ADDR x0, es_ct_11
    mov x1, #es_ct_11_len
    bl SYM(out_bytes)
    ADDR x0, es_t_circ
    mov x1, #es_t_circ_len
    bl SYM(out_bytes)
    ADDR x0, es_ct_fg_rst
    mov x1, #es_ct_fg_rst_len
    bl SYM(out_bytes)
    b 23f
22: ADDR x0, es_t_circ
    mov x1, #es_t_circ_len
    bl SYM(out_bytes)
23: ADDR x0, es_t_sp
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, es_ct_14
    mov x1, #es_ct_14_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #80]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, es_ct_fg_rst
    mov x1, #es_ct_fg_rst_len
    bl SYM(out_bytes)
    ADDR x0, es_t_sp
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, es_ct_bold
    mov x1, #es_ct_bold_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #80]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, es_ct_rst
    mov x1, #es_ct_rst_len
    bl SYM(out_bytes)
    ADDR x0, es_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    // Progress line
    ADDR x0, es_t_prog1
    mov x1, #es_t_prog1_len
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_CLOSED]
    bl SYM(out_u64)
    ADDR x0, es_t_slash
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [x23, #RE_TOTAL]
    bl SYM(out_u64)
    ADDR x0, es_t_prog2
    mov x1, #es_t_prog2_len
    bl SYM(out_bytes)
    mov x0, x25
    bl SYM(out_u64)
    ADDR x0, es_t_prog3
    mov x1, #es_t_prog3_len
    bl SYM(out_bytes)
    ldr x9, [x23, #RE_ELIG]
    cbz x9, 29f
    ADDR x0, es_r_ind3
    mov x1, #es_r_ind3_len
    bl SYM(out_bytes)
    ADDR x0, es_ct_10
    mov x1, #es_ct_10_len
    bl SYM(out_bytes)
    ADDR x0, es_t_elig_txt
    mov x1, #es_t_elig_txt_len
    bl SYM(out_bytes)
    ADDR x0, es_ct_fg_rst
    mov x1, #es_ct_fg_rst_len
    bl SYM(out_bytes)
    ADDR x0, es_t_nl
    mov x1, #1
    bl SYM(out_bytes)
29: ADDR x0, es_t_nl
    mov x1, #1
    bl SYM(out_bytes)

39: add x22, x22, #1
    b 2b

90: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// es_emit_rich(x0=ES_CTX *st) -> 0 or NOT_MINE (renders rich TTY panel via panel.S::panel_out!)
.p2align 2
es_emit_rich:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR tmp
    // [sp, #112..127]: STR cleaned
    // [sp, #128..135]: u64 filled
    mov x19, x0                     // st
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0                     // TXT *body

    ldp x21, x22, [x19, #ES_ENTRIES]
    cbnz x22, 1f
    // Empty: "No open epics found" (ST_DIM) + "\n"
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, es_t_none_bare
    mov x3, #es_t_none_bare_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_t_nl
    mov x3, #1
    bl SYM(txt_add)
    b 50f

1:  mov x23, #0
2:  cmp x23, x22
    b.hs 50f
    cbz x23, 3f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_t_nl
    mov x3, #1
    bl SYM(txt_add)
3:  mov x9, #RE_SIZE
    madd x24, x23, x9, x21
    ldr x25, [x24, #RE_ISSUE]
    ldr x0, [x24, #RE_CLOSED]
    ldr x1, [x24, #RE_TOTAL]
    bl es_percent
    mov x26, x0                     // pct
    ldr x0, [x24, #RE_CLOSED]
    ldr x1, [x24, #RE_TOTAL]
    bl es_bar_filled
    str x0, [sp, #128]              // filled

    // Icon segment
    ldr x9, [x24, #RE_ELIG]
    cbz x9, 10f
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, es_t_check_sp
    mov x3, #es_t_check_sp_len
    bl SYM(txt_add)
    b 12f
10: mov x1, #ST_DIM
    mov x10, #ST_WARNING
    cmp x26, #0
    csel x1, x10, x1, ne
    mov x0, x20
    ADDR x2, es_t_circ_sp
    mov x3, #es_t_circ_sp_len
    bl SYM(txt_add)
12: // id (ST_SECTION) + " " + title (ST_BOLD) + "\n   "
    mov x0, x25
    mov x1, #I_ID
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl es_clean_to_str
    mov x0, x20
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #112]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_t_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    bl es_clean_to_str
    mov x0, x20
    mov x1, #ST_BOLD
    ldp x2, x3, [sp, #112]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_r_ind
    mov x3, #es_r_ind_len
    bl SYM(txt_add)

    // "[" (ST_DIM) + filled*'█' (ST_SUCCESS) + (20-filled)*'░' (ST_DIM) + "] " (ST_DIM)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, es_r_lbr
    mov x3, #1
    bl SYM(txt_add)
    ldr x27, [sp, #128]             // filled
    cbz x27, 21f
    mov x0, x20
    mov x1, #ST_SUCCESS
    bl SYM(txt_open)
    mov x28, x27
20: mov x0, x20
    ADDR x1, es_r_fill
    mov x2, #es_r_fill_len
    bl SYM(txt_put)
    subs x28, x28, #1
    b.ne 20b
21: mov x28, #20
    sub x28, x28, x27
    cbz x28, 23f
    mov x0, x20
    mov x1, #ST_DIM
    bl SYM(txt_open)
22: mov x0, x20
    ADDR x1, es_r_empty
    mov x2, #es_r_empty_len
    bl SYM(txt_put)
    subs x28, x28, #1
    b.ne 22b
23: mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, es_r_rbr_sp
    mov x3, #es_r_rbr_sp_len
    bl SYM(txt_add)

    // "<closed>/<total> " (plain)
    mov x0, x20
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x20
    ldr x1, [x24, #RE_CLOSED]
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, es_t_slash
    mov x2, #1
    bl SYM(txt_put)
    mov x0, x20
    ldr x1, [x24, #RE_TOTAL]
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, es_t_sp
    mov x2, #1
    bl SYM(txt_put)

    // "(<pct>%)" (ST_DIM) + "\n" (plain)
    mov x0, x20
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x20
    ADDR x1, es_r_lparen
    mov x2, #1
    bl SYM(txt_put)
    mov x0, x20
    mov x1, x26
    bl SYM(txt_number)
    mov x0, x20
    ADDR x1, es_r_rpct
    mov x2, #es_r_rpct_len
    bl SYM(txt_put)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_t_nl
    mov x3, #1
    bl SYM(txt_add)

    // If eligible: "   " (plain) + "Ready for closure" (ST_SUCCESS) + "\n" (plain)
    ldr x9, [x24, #RE_ELIG]
    cbz x9, 39f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_r_ind3
    mov x3, #es_r_ind3_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, es_r_ready
    mov x3, #es_r_ready_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, es_t_nl
    mov x3, #1
    bl SYM(txt_add)

39: add x23, x23, #1
    b 2b

50: // Build title TXT("Epic Status", ST_BOLD) and call panel_out(body, title, ST_NONE)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0
    mov x1, #ST_BOLD
    ADDR x2, es_r_title
    mov x3, #es_r_title_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x21
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 99f

98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// es_seed_nodb_if_unset_tmpdir(x0=SETUP *su):
// On --no-db with TMPDIR unset (macOS), seeds SU_CACHE from issues.jsonl (or empty SET if absent).
.p2align 2
es_seed_nodb_if_unset_tmpdir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR mapped
    mov x19, x0
    ldr x9, [x19, #SU_CACHE]
    cbnz x9, 9f
    ADDR x0, es_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 9f                     // TMPDIR set -> let store.S validate it
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 1f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SU_CACHE]
    b 9f
1:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    add x0, sp, #32
    mov x1, x20
    bl SYM(jsonl_read)
    cbnz x0, 9f                     // leave SU_CACHE=0 so read_failed reports exact JSONL error
    str x20, [x19, #SU_CACHE]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t cmd_epic_status(void): handles `br epic status [--eligible-only] [--json] [-q] [--no-color]`
FN(cmd_epic_status)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #ES_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_EPIC_STATUS
    add x1, x19, #ES_LINE
    bl SYM(line_command)
    cbnz x0, .Lces_nm

    // Reject positional words and unhandled flags
    ldr w9, [x19, #(ES_LINE + L_NWORDS)]
    cbnz w9, .Lces_nm
    add x0, x19, #ES_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lces_nm

    add x0, x19, #ES_LINE
    mov w1, #OPT_ELIGIBLE_ONLY
    bl SYM(line_flag)
    str w0, [x19, #ES_ELIG_ONLY]

    // Open tracker: try setup_open first; if policy_setup_compat refused a non-empty policy.yaml,
    // fall back to setup_open_base + policy_load (which still rejects invalid policy.yaml & warns unknown keys).
    add x0, x19, #ES_SETUP
    bl SYM(setup_open)
    cbz x0, .Lces_opened
    add x0, x19, #ES_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lces_nm
    add x0, x19, #ES_SETUP
    add x1, sp, #40
    bl SYM(policy_load)
    cbnz x0, .Lces_ret

.Lces_opened:
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #ES_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #ES_IS_QUIET]
    tst x9, #F_NO_COLOR
    cset w10, ne
    str w10, [x19, #ES_NO_COLOR]

    // With --no-db and unset TMPDIR (macOS harness), seed SU_CACHE directly so store.S::st_has_temp doesn't refuse
    tbz x9, #1, 100f
    add x0, x19, #ES_SETUP
    bl es_seed_nodb_if_unset_tmpdir
100:
    add x0, x19, #ES_SETUP
    add x1, x19, #ES_SET
    bl SYM(issue_all)
    cbz x0, 1f
    add x0, x19, #ES_SETUP
    bl SYM(read_failed)
    b .Lces_ret

1:  add x0, x19, #ES_SETUP          // it loads the whole configuration
    bl SYM(config_refused)
    cbnz x0, .Lces_ret
    mov x0, x19
    bl es_collect
    cbnz x0, .Lces_nm

    // Dispatch output format
    ldr w9, [x19, #ES_IS_JSON]
    cbz w9, 2f
    mov x0, x19
    bl es_emit_json
    cbnz x0, .Lces_nm
    mov x0, #0
    b .Lces_ret

2:  ldr w9, [x19, #ES_IS_QUIET]
    cbnz w9, 8f

    bl SYM(rich_mode)
    tbnz x0, #63, .Lces_nm
    cbz x0, 3f
    mov x0, x19
    bl es_emit_rich
    cbnz x0, .Lces_nm
    mov x0, #0
    b .Lces_ret

3:  ldr w0, [x19, #ES_NO_COLOR]
    bl es_is_dumb_upper_colored
    mov x1, x0
    mov x0, x19
    bl es_emit_plain
    cbnz x0, .Lces_nm
8:  mov x0, #0
    b .Lces_ret

.Lces_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lces_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_epic_status)

NOTE_STACK
