// views.S (arm64): what list, ready and search show at a terminal: a table of issues (output/components/issue_table.rs), or lines, in colors
// and as wide as the terminal (format/text.rs). A handler gives its rows, in its order, and asks view_mode first. Every function returns
// NOT_MINE before anything is put out, or 0.
#include "asm.h"
#include "layout.h"
#include "panel.h"

#define VW_ISSUES 0        // ISSUE[]
#define VW_ROWS 8          // address of the first row's u32 index into them
#define VW_STEP 16         // bytes from there to the next row's
#define VW_COUNT 24
#define VW_WRAPS 32        // --wrap
#define VW_COLUMNS 40      // a bit for each of vw_columns
#define VW_TITLE 48        // TXT *
#define VW_FIND 56         // u32[]: the text that is looked for, folded, and how many characters. 0 if nothing is marked
#define VW_NFIND 64
#define VW_HINTS 72        // STR[]: where the text stands in the description, for each row. 0 without that column
#define VW_SIZE 80

#define VC_ID 1
#define VC_PRIORITY 2
#define VC_STATUS 4
#define VC_TYPE 8
#define VC_TITLE 16
#define VC_ASSIGNEE 32
#define VC_CREATED 64
#define VC_UPDATED 128
#define VC_CONTEXT 256
#define VC_MOST 9
#define VC_SHORT (VC_ID | VC_PRIORITY | VC_STATUS | VC_TYPE | VC_TITLE)

#define FIND_MOST 4096     /* characters. br's regex has a limit too, somewhere above that */
#define AROUND 32          /* characters of the description on both sides */

#define VL_WRAP 1          /* line_view's flags, as in api.h */
#define VL_LONG 2
#define VL_PRETTY 4
#define VL_READY 8
#define ST_DEFAULT ST_COLOR(39, 0) /* what a color leaves behind when it ends */

#define BA_ID 0            /* the arguments of blocked's lines, by 8 bytes: STR */
#define BA_TITLE 2         /* STR */
#define BA_STATUS 4        /* STR */
#define BA_PRIORITY 6
#define BA_NUMBER 7
#define BA_STYLE 8

BSS_SYM(vw_how, 24, 3)             // what view_mode said, 1 if colors are printed as crossterm does, and 1 for a terminal

RODATA
.p2align 3
.macro COLUMN name, n, width, min, max, center
    .ascii "\name"
    .rept 12 - \n
    .byte 0
    .endr
    .long \n, \width, \min, \max, \center
.endm
vw_columns:
    COLUMN "ID", 2, 0, 10, 0, 0
    COLUMN "P", 1, 3, 0, 0, 1
    COLUMN "Status", 6, 0, 8, 0, 0
    COLUMN "Type", 4, 0, 7, 0, 0
    COLUMN "Title", 5, 0, 20, 0, 0       // its most is up to the terminal
    COLUMN "Assignee", 8, 0, 0, 20, 0
    COLUMN "Created", 7, 10, 0, 0, 0
    COLUMN "Updated", 7, 10, 0, 0, 0
    COLUMN "Context", 7, 0, 20, 60, 0

.macro NAMED name, n, style:vararg
    .ascii "\name"
    .rept 12 - \n
    .byte 0
    .endr
    .long \style
.endm
vw_states:                          // theme.rs status_style, and what isn't here is muted
    NAMED "open", 4, ST_GREEN
    NAMED "in_progress", 11, ST_WARNING
    NAMED "blocked", 7, ST_RED
    NAMED "deferred", 8, ST_DEFERRED
    NAMED "draft", 5, ST_DEFERRED
    NAMED "pinned", 6, ST_HIGHLIGHT
    .long 0
vw_types:                           // type_style
    NAMED "task", 4, ST_INFO
    NAMED "bug", 3, ST_RED
    NAMED "feature", 7, ST_GREEN
    NAMED "epic", 4, ST_EPIC
    NAMED "docs", 4, ST_ACCENT
    NAMED "question", 8, ST_YELLOW
    .long 0
vw_priorities: .long ST_ERROR, ST_RED, ST_YELLOW, ST_GREEN
vw_line_states:                     // the same in lines (format/text.rs): brighter, and what isn't here has no color
    NAMED "open", 4, ST_COLOR(92, 0)
    NAMED "in_progress", 11, ST_COLOR(93, 0)
    NAMED "blocked", 7, ST_COLOR(91, 0)
    NAMED "deferred", 8, ST_COLOR(94, 0)
    NAMED "draft", 5, ST_COLOR(94, 0)
    NAMED "closed", 6, ST_COLOR(37, 0)
    NAMED "tombstone", 9, ST_COLOR(37, 0)
    NAMED "pinned", 6, ST_COLOR(95, ST_BOLD)
    .long 0
vw_line_types:
    NAMED "bug", 3, ST_COLOR(91, 0)
    NAMED "feature", 7, ST_COLOR(96, 0)
    NAMED "epic", 4, ST_COLOR(95, ST_BOLD)
    NAMED "docs", 4, ST_COLOR(94, 0)
    NAMED "question", 8, ST_COLOR(94, 0)
    NAMED "chore", 5, ST_COLOR(37, 0)
    .long 0
vw_line_priorities: .long ST_COLOR(91, ST_BOLD), ST_COLOR(91, 0), ST_COLOR(93, 0), ST_COLOR(37, 0), ST_COLOR(37, 0)

TEXT_LIT vw_t_issues, "Issues ("
TEXT_LIT vw_t_close, ")"
TEXT_LIT vw_t_ready, "Ready work ("
TEXT_LIT vw_t_one, " issue with no blockers)"
TEXT_LIT vw_t_many, " issues with no blockers)"
TEXT_LIT vw_t_search, "Search: \""
TEXT_LIT vw_t_quote, "\" - "
TEXT_LIT vw_t_showing, "showing "
TEXT_LIT vw_t_result, " result"
TEXT_LIT vw_t_results, " results"
TEXT_LIT vw_t_id_match, "ID match"
TEXT_LIT vw_t_orphans, "Orphan Issues ("
TEXT_LIT vl_bullet, " [\342\227\217 "   // ●
TEXT_LIT vl_type, "] ["
TEXT_LIT vl_title, "] - "
TEXT_LIT vl_id, "] "
TEXT_LIT vl_colon, ": "
TEXT_LIT vl_two, "\n  "
TEXT_LIT vl_more, "\n\342\224\234\342\224\200\342\224\200 "   // ├──
TEXT_LIT vl_last, "\n\342\224\224\342\224\200\342\224\200 "   // └──
TEXT_LIT vl_status, "Status: "
TEXT_LIT vl_priority, "Priority: "
TEXT_LIT vl_kind, "Type: "
TEXT_LIT vl_assignee, "Assignee: "
TEXT_LIT vl_owner, "Owner: "
TEXT_LIT vl_due, "Due: "
TEXT_LIT vl_defer, "Deferred Until: "
TEXT_LIT vl_created, "Created: "
TEXT_LIT vl_updated, "Updated: "
TEXT_LIT vl_256, "\033[38;5;"
TEXT_LIT vl_m, "m"
TEXT_LIT vl_bold, "\033[1m"
TEXT_LIT vl_off, "\033[0m"
TEXT_LIT vl_default, "\033[39m"
TEXT_LIT vl_newline, "\n"
// blocked's lines, for txt_fmt. The arguments: BA_* below
vb_none:                            // rich, and then the same without colors
    T_STYLE ST_GREEN
    .ascii "\342\234\250 "           // ✨
    T_STYLE ST_SUCCESS
    .ascii "No blocked issues"
    T_END
vb_none_plain:
    .ascii "\342\234\250 No blocked issues"
    T_END
vb_head:
    T_STYLE ST_RED
    .ascii "\360\237\232\253 "       // 🚫
    T_STYLE ST_ERROR
    .ascii "Blocked issues"
    T_STYLE ST_DIM
    .ascii " ("
    T_NUMBER BA_NUMBER
    .ascii ")"
    T_PLAIN
    .ascii "\n"
    T_END
vb_head_plain:
    .ascii "\n\360\237\232\253 Blocked issues ("
    T_NUMBER BA_NUMBER
    .ascii "):\n"
    T_END
vb_issue:
    T_STYLE ST_EPIC
    .ascii "[P"
    T_NUMBER BA_PRIORITY
    .ascii "] "
    T_STYLE ST_SECTION
    T_ARG BA_ID
    T_PLAIN
    .ascii ": "
    T_ARG BA_TITLE
    T_STYLE_ARG BA_STYLE
    .ascii " ["
    T_NUMBER BA_NUMBER
    .ascii " blockers]\n"
    T_STYLE ST_DIM
    T_END
vb_issue_plain:
    .ascii "[\342\227\217 P"
    T_NUMBER BA_PRIORITY
    .ascii "] "
    T_ARG BA_ID
    .ascii ": "
    T_ARG BA_TITLE
    .ascii "\n"
    T_END
vb_by:
    .ascii "  Blocked by: "
    T_STYLE ST_YELLOW
    .ascii "["
    T_END
vb_by_plain:
    .ascii "  Blocked by "
    T_NUMBER BA_NUMBER
    .ascii " open dependencies: ["
    T_END
vb_each:
    .ascii "\n"
    T_STYLE ST_YELLOW
    .ascii "    \342\200\242 "        // •
    T_STYLE ST_ACCENT
    T_ARG BA_ID
    T_END
vb_each_plain:
    .ascii "\n    \342\200\242 "
    T_ARG BA_ID
    T_END
vb_found:
    T_PLAIN
    .ascii ": "
    T_ARG BA_TITLE
    T_STYLE ST_DIM
    .ascii " [P"
    T_NUMBER BA_PRIORITY
    .ascii "]"
    T_STYLE ST_DIM
    .ascii " ["
    T_ARG BA_STATUS
    .ascii "]"
    T_END
vb_found_plain:
    .ascii ": "
    T_ARG BA_TITLE
    .ascii " [P"
    T_NUMBER BA_PRIORITY
    .ascii "] ["
    T_ARG BA_STATUS
    .ascii "]"
    T_END
vb_lost:
    T_STYLE ST_DIM
vb_lost_plain:
    .ascii " (not found)"
    T_END
TEXT_LIT vb_more, "  Blocked by:"
TEXT_LIT vb_comma, ", "
TEXT_LIT vb_close, "]"
vl_digits: .ascii "P0P1P2P3P4"
vw_env_no_color: .asciz "NO_COLOR="
vw_env_term:     .asciz "TERM="
vw_env_columns:  .asciz "COLUMNS="
vw_dumb:         .asciz "dumb"
vw_t_info: .ascii "\342\204\271"     // ℹ

TEXT

// int64_t view_mode(void): how list, ready and search print for people (config/mod.rs should_use_color, context.rs from_output_format).
// 0 plain lines, however long: that is up to the handler. 1 and 2 a rich terminal, without and with colors: tables, and line_view for lines.
// 3 line_view for all: a terminal without colors, or colors that aren't rich. NOT_MINE. Behind setup_open, which reads display.color
//   x19 are colors asked for?  x20 is it a terminal?
FN(view_mode)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    cset x20, eq
    bl SYM(setup_display_color)     // -1 unset, 0 false, 1 true
    mov x19, x0
    tbz x19, #63, 1f
    mov x19, x20
1:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_COLOR
    csel x19, xzr, x19, ne
    ADDR x0, vw_env_no_color
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cmp w9, #0
    csel x19, xzr, x19, ne
2:  ADDR x0, vw_env_term
    bl SYM(env_find)
    cbz x0, 4f
    ADDR x1, vw_dumb                // in small letters only
3:  ldrb w9, [x0], #1
    ldrb w10, [x1], #1
    cmp w9, w10
    b.ne 4f
    cbnz w9, 3b
    mov x19, #0
4:  cbz x19, 5f
    bl SYM(rich_mode)
    cbnz x0, 6f
5:  orr x0, x19, x20
    cbz x0, 6f
    mov x0, #3
6:  ADDR x9, SYM(vw_how)
    str x0, [x9]
    cmp x0, #3
    csel x10, x19, xzr, eq
    str x10, [x9, #8]
    str x20, [x9, #16]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(view_mode)

// uint64_t view_colored(void): 1 if text that isn't rich has colors all the same. Ask view_mode first
FN(view_colored)
    ADDR x9, SYM(vw_how)
    ldr x0, [x9, #8]
    ret
END(view_colored)

// void out_info(void): what stands before a message of ctx.info in a rich terminal
FN(out_info)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #ST_INFO
    ADDR x1, vw_t_info
    mov x2, #3
    bl SYM(out_styled)
    mov x0, #1
    bl SYM(out_spaces)
    ldp x29, x30, [sp], #16
    ret
END(out_info)

// ---------------------------------------------------------------- texts

// void text_clean(STR *text): control characters become escapes, line ends too (sanitize_terminal_inline). A text without any stays as it is
FN(text_clean)
    mov x1, #0
    b vw_clean
END(text_clean)
// void text_clean_lines(STR *text): the same for a text of several lines: tabs and new lines stay
FN(text_clean_lines)
    mov x1, #1
    b vw_clean
END(text_clean_lines)
.p2align 2
vw_clean:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x1, [sp, #48]
    mov x19, x0
    ldp x9, x10, [x0]
    add x10, x9, x10
1:  cmp x9, x10
    b.hs 9f
    ldrb w11, [x9], #1
    cmp w11, #32
    b.lo 2f                         // out_clean knows which of them stay
    cmp w11, #127
    b.eq 2f
    cmp w11, #0xc2
    b.ne 1b
    cmp x9, x10
    b.hs 9f
    ldrb w11, [x9], #1              // U+0080 to U+009F
    cmp w11, #0xa0
    b.hs 1b
2:  ADDR x20, SYM(g_ctx)            // out_clean writes into the out buffer: taken back from there
    ldr x21, [x20, #CTX_OUT_LEN]
    ldp x0, x1, [x19]
    ldr x2, [sp, #48]
    bl SYM(out_clean)
    ldr x22, [x20, #CTX_OUT_LEN]
    str x21, [x20, #CTX_OUT_LEN]
    sub x22, x22, x21
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x19]
    ldr x9, [x20, #CTX_OUT_PTR]
    add x9, x9, x21
3:  cbz x22, 9f
    ldrb w10, [x9], #1
    strb w10, [x0], #1
    sub x22, x22, #1
    b 3b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vw_field(issue, offset, STR *out) -> 0 or NOT_MINE: a text of an issue, clean
vw_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl SYM(issue_text)
    cbnz x0, 1f
    mov x0, x19
    bl SYM(text_clean)
    mov x0, #0
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vw_named(names, const STR *name) -> x0 the style that the list has for it, else muted. vw_colored: else none
vw_colored:
    mov x7, #ST_NONE
    b vw_name
vw_named:
    mov x7, #ST_MUTED
vw_name:
    ldp x1, x2, [x1]
    cmp x2, #12
    b.hs 8f
1:  ldr w3, [x0]
    cbz w3, 8f
    mov x4, #0
2:  ldrb w5, [x0, x4]
    cmp x4, x2
    b.eq 3f
    ldrb w6, [x1, x4]
    cmp w5, w6
    b.ne 4f
    add x4, x4, #1
    b 2b
3:  cbz w5, 5f                      // the name is over too
4:  add x0, x0, #16
    b 1b
5:  ldr w0, [x0, #12]
    ret
8:  mov x0, x7
    ret

// uint64_t style_state(const STR *name), style_type(name), style_priority(uint64_t): the theme's style of a status, a type and a priority
FN(style_state)
    mov x1, x0
    ADDR x0, vw_states
    b vw_named
END(style_state)
FN(style_type)
    mov x1, x0
    ADDR x0, vw_types
    b vw_named
END(style_type)
FN(style_priority)
    ADDR x1, vw_priorities
    cmp x0, #4
    b.hs 1f
    ldr w0, [x1, x0, lsl #2]
    ret
1:  mov x0, #ST_MUTED
    ret
END(style_priority)

// vw_day(seconds since 1970, buf[10]) -> 0 or NOT_MINE: 2026-01-31, for the years 0 to 9999
vw_day:
    movz x9, #0x6200                // the seconds from 1 March of the year 0 to 1970
    movk x9, #0x7925, lsl #16
    movk x9, #0xe, lsl #32
    adds x10, x0, x9
    b.mi 8f
    movz x9, #0x5180                // 86400
    movk x9, #1, lsl #16
    udiv x10, x10, x9               // days
    movz x9, #0x3ab1                // 146097 days in 400 years
    movk x9, #2, lsl #16
    udiv x11, x10, x9               // era
    msub x10, x11, x9, x10          // the day in it
    mov x12, #1460
    udiv x12, x10, x12
    sub x13, x10, x12
    movz x12, #0x8eac               // 36524
    udiv x12, x10, x12
    add x13, x13, x12
    sub x9, x9, #1
    udiv x12, x10, x9
    sub x13, x13, x12
    mov x12, #365
    udiv x13, x13, x12              // the year in it
    mul x14, x13, x12
    add x14, x14, x13, lsr #2
    mov x12, #100
    udiv x15, x13, x12
    sub x14, x14, x15
    sub x10, x10, x14               // the day in that year
    mov x12, #400
    madd x13, x11, x12, x13
    add x14, x10, x10, lsl #2
    add x14, x14, #2
    mov x12, #153
    udiv x14, x14, x12              // the month, from March on
    mul x15, x14, x12
    add x15, x15, #2
    mov x12, #5
    udiv x15, x15, x12
    sub x10, x10, x15
    add x10, x10, #1                // the day
    add x15, x14, #3
    sub x12, x14, #9
    cmp x14, #10
    csel x14, x15, x12, lo          // the month
    cmp x14, #2
    cinc x13, x13, ls               // the year
    mov x12, #10000
    cmp x13, x12
    b.hs 8f
    mov w9, #'-'
    strb w9, [x1, #4]
    strb w9, [x1, #7]
    mov x12, #10
    udiv x9, x10, x12
    msub x11, x9, x12, x10
    add w9, w9, #'0'
    add w11, w11, #'0'
    strb w9, [x1, #8]
    strb w11, [x1, #9]
    udiv x9, x14, x12
    msub x11, x9, x12, x14
    add w9, w9, #'0'
    add w11, w11, #'0'
    strb w9, [x1, #5]
    strb w11, [x1, #6]
    mov x15, #3
1:  udiv x9, x13, x12
    msub x11, x9, x12, x13
    add w11, w11, #'0'
    strb w11, [x1, x15]
    mov x13, x9
    subs x15, x15, #1
    b.pl 1b
    mov x0, #0
    ret
8:  mov x0, #NOT_MINE
    ret

// ---------------------------------------------------------------- what is looked for

// vw_ask(view, const STR *query) -> 0 or NOT_MINE: fills VW_FIND. As a pattern of the crate regex without case: a letter for a letter
vw_ask:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x1]
    cmp x21, #FIND_MOST
    b.hi 8f
    add x21, x20, x21
    sub x0, x21, x20
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [x19, #VW_FIND]
    mov x22, x0
1:  cmp x20, x21
    b.hs 2f
    mov x0, x20
    bl SYM(uni_char)
    add x20, x20, x0, lsr #32
    bl SYM(uni_fold)
    str w0, [x22], #4
    b 1b
2:  ldr x9, [x19, #VW_FIND]
    sub x9, x22, x9
    lsr x9, x9, #2
    str x9, [x19, #VW_NFIND]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vw_find(view, p, end) -> x0 where the text that is looked for begins, or 0. x1 where it ends
vw_find:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ldp x19, x20, [x0, #VW_FIND]
    mov x21, x1
    mov x22, x2
    ldr w25, [x19]
1:  cmp x21, x22                    // the first character
    b.hs 8f
    ldrb w9, [x21]
    tbnz w9, #7, 2f
    sub w10, w9, #'a'
    sub w11, w9, #32
    cmp w10, #26
    csel w9, w11, w9, lo
    cmp w9, w25
    b.eq 2f
    add x21, x21, #1
    b 1b
2:  mov x23, x21
    mov x24, #0
3:  cmp x24, x20
    b.hs 7f
    cmp x23, x22
    b.hs 8f                         // too short, and what begins later is shorter
    mov x0, x23
    bl SYM(uni_char)
    add x23, x23, x0, lsr #32
    bl SYM(uni_fold)
    ldr w9, [x19, x24, lsl #2]
    cmp w0, w9
    b.ne 4f
    add x24, x24, #1
    b 3b
4:  add x21, x21, #1                // from the next character on
    cmp x21, x22
    b.hs 8f
    ldrb w9, [x21]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 4b
    b 1b
7:  mov x0, x21
    mov x1, x23
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// vw_marked(view, style, const STR *text) -> x0 a TXT with this style under it, where what is looked for stands out (highlight_text)
vw_marked:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x23, x1
    ldp x20, x21, [x2]
    ldr x9, [x19, #VW_FIND]
    cbz x9, 4f
    add x21, x20, x21
    mov x1, x20
    mov x2, x21
    bl vw_find
    cbz x0, 3f
    mov x22, x0
    mov x24, x1
    mov x0, x23
    bl SYM(txt_new)
    mov x23, x0
1:  mov x0, x23                     // up to there
    mov x1, #PC_PLAIN
    mov x2, x20
    subs x3, x22, x20
    b.eq 2f
    bl SYM(txt_add)
2:  mov x0, x23
    mov x1, #ST_HIGHLIGHT
    mov x2, x22
    sub x3, x24, x22
    bl SYM(txt_add)
    mov x20, x24
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl vw_find
    mov x22, x0
    mov x24, x1
    cbnz x22, 1b
    mov x0, x23
    mov x1, #PC_PLAIN
    mov x2, x20
    subs x3, x21, x20
    b.eq 21f
    bl SYM(txt_add)
21: mov x0, x23
    b 9f
3:  sub x21, x21, x20
4:  mov x0, x23
    mov x1, x20
    mov x2, x21
    bl SYM(txt_of)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vw_hint(view, issue, STR *out) -> 0 or NOT_MINE: the description around the first place, or that it is the id (build_context_snippets).
// Empty if neither
vw_hint:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    mov x0, x20
    mov x1, #I_DESCRIPTION
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x22, x23, [sp, #80]
    cbz x23, 6f
    add x23, x22, x23
    mov x0, x19
    mov x1, x22
    mov x2, x23
    bl vw_find
    cbz x0, 6f
    mov x9, #AROUND
1:  cmp x0, x22                     // back
    b.ls 12f
11: sub x0, x0, #1
    ldrb w10, [x0]
    and w10, w10, #0xc0
    cmp w10, #0x80
    b.eq 11b
    subs x9, x9, #1
    b.ne 1b
12: mov x9, #AROUND
2:  cmp x1, x23                     // and on
    b.hs 22f
21: add x1, x1, #1
    cmp x1, x23
    b.hs 22f
    ldrb w10, [x1]
    and w10, w10, #0xc0
    cmp w10, #0x80
    b.eq 21b
    subs x9, x9, #1
    b.ne 2b
22: mov x24, x0
    mov x25, x1
    sub x0, x1, x0
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x26, x0
    str x0, [x21]
    cmp x24, x22
    b.ls 3f
    bl vw_dots
3:  str x26, [sp, #96]              // the words, with one space between them
31: mov x0, x24
    mov x1, x25
    bl SYM(skip_white)
    mov x24, x0
    cmp x24, x25
    b.hs 5f
    ldr x9, [sp, #96]
    cmp x26, x9
    b.eq 4f
    mov w9, #' '
    strb w9, [x26], #1
4:  ldrb w9, [x24], #1
    strb w9, [x26], #1
    cmp x24, x25
    b.hs 5f
    mov x0, x24
    mov x1, x25
    bl SYM(white)
    cbz x0, 4b
    b 31b
5:  ldr x9, [sp, #96]
    cmp x26, x9
    b.eq 6f                         // nothing but white space
    cmp x25, x23
    b.hs 51f
    bl vw_dots
51: ldr x9, [x21]
    sub x9, x26, x9
    str x9, [x21, #8]
    mov x0, #0
    b 9f
6:  stp xzr, xzr, [x21]             // the id, and not the title?
    mov x0, x20
    mov x1, #I_ID
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x1, x2, [sp, #80]
    add x2, x1, x2
    mov x0, x19
    bl vw_find
    cbz x0, 9f
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x1, x2, [sp, #80]
    add x2, x1, x2
    mov x0, x19
    bl vw_find
    cbnz x0, 8f
    ADDR x9, vw_t_id_match
    mov x10, #vw_t_id_match_len
    stp x9, x10, [x21]
8:  mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// Puts "..." at x26, and x26 behind it
vw_dots:
    mov w9, #'.'
    strb w9, [x26], #1
    strb w9, [x26], #1
    strb w9, [x26], #1
    ret

// ---------------------------------------------------------------- the table

// vw_new(set, rows, step, count, wraps) -> x0 a view
vw_new:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldr x19, [x0, #S_ISSUES]
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x0, #VW_SIZE
    bl SYM(arena_alloc)
    stp x19, x20, [x0, #VW_ISSUES]
    stp x21, x22, [x0, #VW_STEP]
    mov x9, #VC_SHORT
    stp x23, x9, [x0, #VW_WRAPS]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vw_cell(table, style, const STR *text): a cell of one style
vw_cell:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    ldp x1, x2, [x2]
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x19
    bl SYM(table_cell)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// vw_date(table, seconds since 1970) -> 0 or NOT_MINE: a cell with that day
vw_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #16
    bl SYM(arena_alloc)
    mov x9, #10
    stp x0, x9, [sp, #32]
    mov x1, x0
    mov x0, x20
    bl vw_day
    cbnz x0, 1f
    mov x0, x19
    mov x1, #ST_MUTED
    add x2, sp, #32
    bl vw_cell
    mov x0, #0
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vw_table(view) -> 0 or NOT_MINE
//   x19 the view  x20 the table  x21 the row's index  x22 rows left  x23 the columns' bits  x24 the issue  x25 the most columns of a title
//   x26 the row's hint
vw_table:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldr x23, [x19, #VW_COLUMNS]
    mov x25, #60
    ldr x9, [x19, #VW_WRAPS]
    cbz x9, 1f
    bl SYM(rich_width)
    tbnz x0, #63, 99f
    subs x0, x0, #100
    csel x0, x0, xzr, hs
    cmp x0, x25
    csel x25, x0, x25, hi
1:  mov x0, #(VC_MOST * COL_SIZE)
    bl SYM(arena_alloc)
    mov x1, x0
    ADDR x9, vw_columns
    mov x2, #0                      // how many
    mov x10, #0
2:  lsr x11, x23, x10
    tbz x11, #0, 3f
    add x12, x1, x2, lsl #5
    ldr w13, [x9, #12]
    stp x9, x13, [x12, #COL_HEAD]
    ldp w13, w14, [x9, #16]
    stp w13, w14, [x12, #COL_WIDTH]
    ldp w13, w14, [x9, #24]
    cmp x10, #4                     // VC_TITLE
    csel w13, w25, w13, eq
    stp w13, w14, [x12, #COL_MAX]
    add x2, x2, #1
3:  add x9, x9, #32
    add x10, x10, #1
    cmp x10, #VC_MOST
    b.lo 2b
    ldr x0, [x19, #VW_TITLE]
    bl SYM(table_new)
    mov x20, x0
    ldr x21, [x19, #VW_ROWS]
    ldr x22, [x19, #VW_COUNT]
    ldr x26, [x19, #VW_HINTS]
10: cbz x22, 90f
    ldr w9, [x21]
    ldr x10, [x19, #VW_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x24, x9, x11, x10
    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #80
    bl vw_field
    cbnz x0, 99f
    mov x0, x20
    mov x1, #ST_SECTION
    add x2, sp, #80
    bl vw_cell
    ldr w9, [x24, #I_PRIORITY]      // P0 to P4
    cmp w9, #4
    b.hi 98f
    mov x10, #ST_MUTED
    ADDR x11, vw_priorities
    b.eq 11f
    ldr w10, [x11, x9, lsl #2]
11: mov x0, x10
    bl SYM(txt_new)
    mov x25, x0
    mov w9, #'P'
    strb w9, [sp, #96]
    ldr w9, [x24, #I_PRIORITY]
    add w9, w9, #'0'
    strb w9, [sp, #97]
    add x1, sp, #96
    mov x2, #2
    bl SYM(txt_put)
    mov x0, x20
    mov x1, x25
    bl SYM(table_cell)
    tbz x23, #2, 11f                // VC_STATUS
    mov x0, x24
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 99f
    ADDR x0, vw_states
    add x1, sp, #80
    bl vw_named
    mov x25, x0
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    mov x1, x25
    add x2, sp, #80
    bl vw_cell
11: tbz x23, #3, 11f                // VC_TYPE
    mov x0, x24
    mov x1, #I_TYPE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 99f
    ADDR x0, vw_types
    add x1, sp, #80
    bl vw_named
    mov x25, x0
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    mov x1, x25
    add x2, sp, #80
    bl vw_cell
11: mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #80
    bl vw_field
    cbnz x0, 99f
    ldr x9, [x19, #VW_WRAPS]
    cbnz x9, 12f
    add x0, sp, #80
    mov x1, #60
    add x2, sp, #80
    bl SYM(text_cut)
12: mov x0, x19
    mov x1, #ST_BOLD
    add x2, sp, #80
    bl vw_marked
    mov x1, x0
    mov x0, x20
    bl SYM(table_cell)
    tbz x23, #5, 14f                // VC_ASSIGNEE
    mov x0, x24
    mov x1, #I_ASSIGNEE
    add x2, sp, #80
    bl vw_field
    cbnz x0, 99f
    mov x0, x20
    mov x1, #ST_GREEN
    add x2, sp, #80
    bl vw_cell
14: tbz x23, #6, 15f                // VC_CREATED, and with it VC_UPDATED
    mov x0, x20
    ldr x1, [x24, #I_CREATED_SEC]
    bl vw_date
    cbnz x0, 99f
    mov x0, x20
    ldr x1, [x24, #I_UPDATED_SEC]
    bl vw_date
    cbnz x0, 99f
15: tbz x23, #8, 16f                // VC_CONTEXT
    ldp x9, x10, [x26], #16
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x19
    mov x1, #ST_MUTED
    add x2, sp, #80
    bl vw_marked
    mov x1, x0
    mov x0, x20
    bl SYM(table_cell)
16: ldr x9, [x19, #VW_STEP]
    add x21, x21, x9
    sub x22, x22, #1
    b 10b
90: mov x0, x20
    bl SYM(table_out)
    b 99f
98: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t list_view(const SET *set, const KEY *keys, uint64_t count, uint64_t is_long, uint64_t wraps): br list
FN(list_view)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x2
    mov x21, x3
    add x1, x1, #K_INDEX
    mov x3, x2
    mov x2, #16
    bl vw_new
    mov x19, x0
    cbz x21, 1f
    ldr x9, [x19, #VW_COLUMNS]
    orr x9, x9, #VC_ASSIGNEE
    orr x9, x9, #(VC_CREATED | VC_UPDATED)
    str x9, [x19, #VW_COLUMNS]
1:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0
    str x0, [x19, #VW_TITLE]
    ADDR x1, vw_t_issues
    mov x2, #vw_t_issues_len
    bl SYM(txt_put)
    mov x0, x21
    mov x1, x20
    bl SYM(txt_number)
    mov x0, x21
    ADDR x1, vw_t_close
    mov x2, #vw_t_close_len
    bl SYM(txt_put)
    mov x0, x19
    bl vw_table
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(list_view)

// int64_t ready_view(const SET *set, const uint32_t *rows, uint64_t count, uint64_t wraps): br ready, if there is something ready
FN(ready_view)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x2
    mov x4, x3
    mov x3, x2
    mov x2, #4
    bl vw_new
    mov x19, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0
    str x0, [x19, #VW_TITLE]
    ADDR x1, vw_t_ready
    mov x2, #vw_t_ready_len
    bl SYM(txt_put)
    mov x0, x21
    mov x1, x20
    bl SYM(txt_number)
    ADDR x1, vw_t_many
    mov x2, #vw_t_many_len
    cmp x20, #1
    b.ne 1f
    ADDR x1, vw_t_one
    mov x2, #vw_t_one_len
1:  mov x0, x21
    bl SYM(txt_put)
    mov x0, x19
    bl vw_table
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(ready_view)

// int64_t orphans_view(const SET *set, const uint32_t *rows, uint64_t count, const STR *contexts): br orphans, if there are some. contexts, or
// 0: for each row what its last column says
//   x19 the view  x20 how many  x21 the title
FN(orphans_view)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x2
    mov x21, x3
    mov x3, x2
    mov x2, #4
    mov x4, #0
    bl vw_new
    mov x19, x0
    str x21, [x19, #VW_HINTS]
    mov x9, #(VC_ID | VC_PRIORITY | VC_TITLE)
    mov x10, #(VC_ID | VC_PRIORITY | VC_TITLE | VC_CONTEXT)
    cmp x21, #0
    csel x9, x10, x9, ne
    str x9, [x19, #VW_COLUMNS]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0
    str x0, [x19, #VW_TITLE]
    ADDR x1, vw_t_orphans
    mov x2, #vw_t_orphans_len
    bl SYM(txt_put)
    mov x0, x21
    mov x1, x20
    bl SYM(txt_number)
    mov x0, x21
    ADDR x1, vw_t_close
    mov x2, #vw_t_close_len
    bl SYM(txt_put)
    mov x0, x19
    bl vw_table
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(orphans_view)

// int64_t search_view(const SET *set, const KEY *keys, uint64_t count, const STR *query, uint64_t flags): br search. The query has no white
// space around it. flags: 1 is --wrap, 2 that there are more
//   x19 the view  x20 how many  x21 the query  x22 flags  x23 the title  x24 the next row  x25 its hint  x26 rows left
FN(search_view)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x2
    mov x21, x3
    mov x22, x4
    add x1, x1, #K_INDEX
    mov x3, x2
    mov x2, #16
    and x4, x4, #1
    bl vw_new
    mov x19, x0
    mov x1, x21
    bl vw_ask
    cbnz x0, 9f
    // The hints. Without any there is no column for them
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x25, x0
    str x0, [x19, #VW_HINTS]
    ldr x24, [x19, #VW_ROWS]
    mov x26, x20
    mov x23, #0
1:  cbz x26, 2f
    ldr w9, [x24], #16
    ldr x10, [x19, #VW_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x1, x9, x11, x10
    mov x0, x19
    mov x2, x25
    bl vw_hint
    cbnz x0, 9f
    ldr x9, [x25, #8]
    orr x23, x23, x9
    add x25, x25, #16
    sub x26, x26, #1
    b 1b
2:  ldr x9, [x19, #VW_COLUMNS]
    orr x9, x9, #VC_ASSIGNEE
    orr x10, x9, #VC_CONTEXT
    cmp x23, #0
    csel x9, x10, x9, ne
    str x9, [x19, #VW_COLUMNS]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0
    str x0, [x19, #VW_TITLE]
    ADDR x1, vw_t_search
    mov x2, #vw_t_search_len
    bl SYM(txt_put)
    ldp x9, x10, [x21]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x23
    ldp x1, x2, [sp, #80]
    bl SYM(txt_put)
    mov x0, x23
    ADDR x1, vw_t_quote
    mov x2, #vw_t_quote_len
    bl SYM(txt_put)
    tbz x22, #1, 3f
    mov x0, x23
    ADDR x1, vw_t_showing
    mov x2, #vw_t_showing_len
    bl SYM(txt_put)
3:  mov x0, x23
    mov x1, x20
    bl SYM(txt_number)
    ADDR x1, vw_t_results
    mov x2, #vw_t_results_len
    cmp x20, #1
    b.ne 4f
    ADDR x1, vw_t_result
    mov x2, #vw_t_result_len
4:  mov x0, x23
    bl SYM(txt_put)
    mov x0, x19
    bl vw_table
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(search_view)

// ---------------------------------------------------------------- lines

// int64_t view_width(void): how wide br's lines may be at a terminal: COLUMNS, else the terminal's own columns, else 80 (format/text.rs
// terminal_width). NOT_MINE where rich_width doesn't know
FN(view_width)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, vw_env_columns
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    mov x20, x0
1:  ldrb w9, [x20], #1
    cbnz w9, 1b
    sub x20, x20, #1
    sub x1, x20, x19
    bl SYM(k_utf8)
    cbz x0, 8f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #'+'
    cinc x19, x19, eq
    mov x10, #0                     // the number
    mov x11, #10
    mov x12, x19
2:  cmp x12, x20
    b.hs 3f
    ldrb w9, [x12]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 3f
    umulh x13, x10, x11
    cbnz x13, 8f
    mul x10, x10, x11
    adds x10, x10, x9
    b.cs 8f
    add x12, x12, #1
    b 2b
3:  cmp x12, x19
    b.eq 8f                         // no digit
    mov x19, x10
    mov x0, x12
    mov x1, x20
    bl SYM(skip_white)
    cmp x0, x20
    b.ne 8f
    mov x0, x19
    cbnz x0, 9f
8:  bl SYM(rich_width)
    cbnz x0, 9f
    mov x0, #80
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(view_width)

// vl_paint(t, style, const STR *text): a word in a color, and behind it what the color leaves: nothing if it was bold too, because that ends
// with a full reset, else the default color, which is a style as well (crossterm's Stylize, rich_rust's ansi.rs)
vl_paint:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x20, 1f
    bl SYM(txt_open)
1:  mov x0, x19
    ldp x1, x2, [x21]
    bl SYM(txt_put)
    cbz x20, 2f
    mov x0, x19
    mov x1, #PC_PLAIN
    mov x9, #ST_DEFAULT
    tst x20, #ST_BOLD
    csel x1, x9, x1, eq
    bl SYM(txt_open)
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vl_raw(t): prints it with the colors as crossterm writes them
//   x19 the text  x20 the piece  x21 pieces left  x22 where it begins  x23 where it ends  x24 its style
vl_raw:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #TX_PIECES]
    mov x22, #0
    cbz x21, 6f
    ldr x22, [x20, #PC_START]
    cbz x22, 1f
    ldr x0, [x19, #TX_P]            // before the first piece
    mov x1, x22
    bl SYM(out_bytes)
1:  ldr x24, [x20, #PC_STYLE]
    ldr x23, [x19, #TX_N]
    subs x21, x21, #1
    b.eq 2f
    ldr x23, [x20, #(PC_SIZE + PC_START)]
2:  tbnz x24, #63, 3f
    mov x9, #ST_DEFAULT
    cmp x24, x9
    b.eq 3f
    ADDR x0, vl_256
    mov x1, #vl_256_len
    bl SYM(out_bytes)
    lsr x9, x24, #8                 // 90 to 97 are 8 to 15 of 256 colors, and 37 is 7
    sub x0, x9, #82
    cmp x9, #90
    mov x9, #7
    csel x0, x0, x9, hs
    bl SYM(out_u64)
    ADDR x0, vl_m
    mov x1, #vl_m_len
    bl SYM(out_bytes)
    tbz x24, #0, 3f                 // ST_BOLD
    ADDR x0, vl_bold
    mov x1, #vl_bold_len
    bl SYM(out_bytes)
3:  ldr x0, [x19, #TX_P]
    add x0, x0, x22
    subs x1, x23, x22
    b.eq 4f
    bl SYM(out_bytes)
4:  tbnz x24, #63, 5f
    mov x9, #ST_DEFAULT
    cmp x24, x9
    b.eq 5f
    ADDR x0, vl_default
    mov x1, #vl_default_len
    ADDR x9, vl_off
    tst x24, #ST_BOLD
    csel x0, x9, x0, ne
    mov x9, #vl_off_len
    csel x1, x9, x1, ne
    bl SYM(out_bytes)
5:  mov x22, x23
    add x20, x20, #PC_SIZE
    cbnz x21, 1b
    b 7f
6:  ldp x0, x1, [x19, #TX_P]
    bl SYM(out_bytes)
7:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// vl_out(t): prints it as view_mode said, line by line, and ends the last one (context.rs print_styled_line)
//   x19 the text  x20 where the line begins  x21 where it ends
vl_out:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x9, SYM(vw_how)
    ldp x9, x10, [x9]
    cmp x9, #3
    b.ne 2f
    cbz x10, 1f
    bl vl_raw
    b 5f
1:  ldp x0, x1, [x19, #TX_P]
    bl SYM(out_bytes)
    b 5f
2:  mov x20, #0
3:  ldp x9, x10, [x19, #TX_P]
    add x0, x9, x20
    sub x1, x10, x20
    bl SYM(k_line)
    add x21, x20, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #-1
    bl SYM(txt_out)
    ldr x10, [x19, #TX_N]
    cmp x21, x10
    b.hs 5f
    ADDR x0, vl_newline
    mov x1, #1
    bl SYM(out_bytes)
    add x20, x21, #1
    b 3b
5:  ADDR x0, vl_newline
    mov x1, #1
    bl SYM(out_bytes)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vl_detail(list, label, n, const STR *value) -> x0 the list's end: another line below the issue
vl_detail:
    stp x1, x2, [x0]
    ldp x9, x10, [x3]
    stp x9, x10, [x0, #16]
    add x0, x0, #32
    ret

// vl_day(issue, offset, STR *out) -> x0 1 if it has that date, 0 if not, NOT_MINE: the day of a date that rows.S leaves as text, in UTC
vl_day:
    add x9, x0, x1
    ldp x9, x10, [x9]
    cbz x9, 1f
    cmp x10, #20
    b.lo 1f
    mov x11, #10
    stp x9, x11, [x2]
    add x9, x9, x10
    ldurb w11, [x9, #-1]
    cmp w11, #'Z'
    b.eq 3f
    ldur w11, [x9, #-4]             // 0:00 behind +0
    movz w12, #0x3a30
    movk w12, #0x3030, lsl #16
    cmp w11, w12
    b.ne 2f
    ldurb w11, [x9, #-6]
    cmp w11, #'+'
    b.ne 2f
    ldurb w11, [x9, #-5]
    cmp w11, #'0'
    b.ne 2f
3:  mov x0, #1
    ret
1:  mov x0, #0
    cbz x10, 9f
2:  mov x0, #NOT_MINE
9:  ret

// vl_put_id(t, issue) -> x0 the columns that its id takes, or NOT_MINE
vl_put_id:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, x1
    mov x1, #I_ID
    add x2, sp, #32
    bl vw_field
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl SYM(txt_put)
    ldp x0, x1, [sp, #32]
    bl SYM(text_width)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t line_view(const ISSUE *issue, const STR *before, uint64_t flags): an issue in a line, as wide as the terminal, where view_mode isn't 0
// (format/text.rs format_issue_line_with, format_issue_long_with, format_issue_pretty_with; ready.rs format_ready_line). before, or 0, is what
// stands in front of it: the branches of a tree, or ready's number. flags: 1 --wrap, which cuts nothing. 2 --long and 4 --pretty: with lines
// below it. 8: a line of ready. 0 or NOT_MINE, and then nothing is printed
//   x19 the issue  x20 before  x21 flags  x22 the text  x23 the columns before the title  x24 the end of the list of lines below
#define LV_TEXT 80         // STR
#define LV_STATUS 96       // STR
#define LV_TYPE 112
#define LV_DAY 128
#define LV_LIST 144        // up to 9 lines: STR label, STR value
FN(line_view)
    stp x29, x30, [sp, #-448]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x23, #0
    ldr w9, [x19, #I_PRIORITY]
    cmp w9, #4
    b.hi 98f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    cbz x20, 1f
    ldp x1, x2, [x20]
    bl SYM(txt_put)
    ldp x0, x1, [x20]
    bl SYM(text_width)
    mov x23, x0
1:  mov x0, x19
    mov x1, #I_STATUS
    add x2, sp, #LV_STATUS
    bl SYM(issue_text)
    cbnz x0, 98f
    mov x0, x19
    mov x1, #I_TYPE
    add x2, sp, #LV_TYPE
    bl SYM(issue_text)
    cbnz x0, 98f
    tbnz x21, #3, 2f
    // The icon and the id
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]     // out_status_icon prints it: taken back
    ldp x0, x1, [sp, #LV_STATUS]
    bl SYM(out_status_icon)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x25, [x9, #CTX_OUT_LEN]
    ldr x9, [x9, #CTX_OUT_PTR]
    add x9, x9, x25
    sub x25, x10, x25               // 1 to 4 bytes
    add x0, sp, #LV_LIST
    stp x0, x25, [sp, #LV_TEXT]
    mov x10, #0
11: ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    add x10, x10, #1
    cmp x10, x25
    b.lo 11b
    mov x1, x25
    bl SYM(text_width)
    add x23, x23, x0
    ADDR x0, vw_line_states
    add x1, sp, #LV_STATUS
    bl vw_colored
    mov x1, x0
    mov x0, x22
    add x2, sp, #LV_TEXT
    bl vl_paint
    mov x0, x22
    mov x1, #1
    bl SYM(txt_spaces)
    mov x0, x22
    mov x1, x19
    bl vl_put_id
    tbnz x0, #63, 98f
    add x23, x23, x0
    ADDR x1, vl_bullet
    mov x2, #vl_bullet_len
    add x23, x23, #14               // two spaces around the id, "[● P0] ", the brackets of the type and " - "
    b 3f
2:  ADDR x1, vl_bullet
    add x1, x1, #1
    mov x2, #(vl_bullet_len - 1)
    add x23, x23, #12               // "[● P0] ", the brackets of the type, a space and ": "
3:  mov x0, x22
    bl SYM(txt_put)
    ldr w9, [x19, #I_PRIORITY]
    ADDR x10, vl_digits
    add x10, x10, x9, lsl #1
    mov x11, #2
    stp x10, x11, [sp, #LV_TEXT]
    ADDR x10, vw_line_priorities
    ldr w1, [x10, x9, lsl #2]
    mov x0, x22
    add x2, sp, #LV_TEXT
    bl vl_paint
    mov x0, x22
    ADDR x1, vl_type
    mov x2, #vl_type_len
    bl SYM(txt_put)
    ADDR x0, vw_line_types
    add x1, sp, #LV_TYPE
    bl vw_colored
    mov x25, x0
    add x0, sp, #LV_TYPE
    bl SYM(text_clean)
    ldp x0, x1, [sp, #LV_TYPE]
    bl SYM(text_width)
    add x23, x23, x0
    mov x0, x22
    mov x1, x25
    add x2, sp, #LV_TYPE
    bl vl_paint
    mov x0, x22
    tbnz x21, #3, 4f
    ADDR x1, vl_title
    mov x2, #vl_title_len
    bl SYM(txt_put)
    b 5f
4:  ADDR x1, vl_id
    mov x2, #vl_id_len
    bl SYM(txt_put)
    mov x0, x22
    mov x1, x19
    bl vl_put_id
    tbnz x0, #63, 98f
    add x23, x23, x0
    mov x0, x22
    ADDR x1, vl_colon
    mov x2, #vl_colon_len
    bl SYM(txt_put)
5:  mov x0, x19
    mov x1, #I_TITLE
    add x2, sp, #LV_TEXT
    bl vw_field
    cbnz x0, 98f
    tbnz x21, #0, 6f                // --wrap
    ADDR x9, SYM(vw_how)
    ldr x9, [x9, #16]
    cbz x9, 6f                      // no terminal
    bl SYM(view_width)
    tbnz x0, #63, 98f
    subs x1, x0, x23
    csel x1, x1, xzr, hs
    add x0, sp, #LV_TEXT
    add x2, sp, #LV_TEXT
    bl SYM(text_cut)
6:  mov x0, x22
    ldp x1, x2, [sp, #LV_TEXT]
    bl SYM(txt_put)
    tst x21, #(VL_LONG | VL_PRETTY)
    b.eq 90f
    // The lines below it: gathered first, because the last one looks different
    add x0, sp, #LV_STATUS
    bl SYM(text_clean)
    add x0, sp, #LV_LIST
    ADDR x1, vl_status
    mov x2, #vl_status_len
    add x3, sp, #LV_STATUS
    bl vl_detail
    ldr w9, [x19, #I_PRIORITY]
    ADDR x10, vl_digits
    add x10, x10, x9, lsl #1
    mov x11, #2
    stp x10, x11, [sp, #LV_TEXT]
    ADDR x1, vl_priority
    mov x2, #vl_priority_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    ADDR x1, vl_kind
    mov x2, #vl_kind_len
    add x3, sp, #LV_TYPE
    bl vl_detail
    mov x24, x0
    mov x0, x19
    mov x1, #I_ASSIGNEE
    add x2, sp, #LV_TEXT
    bl vw_field
    cbnz x0, 98f
    ldr x9, [sp, #(LV_TEXT + 8)]
    cbz x9, 11f
    mov x0, x24
    ADDR x1, vl_assignee
    mov x2, #vl_assignee_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
11: mov x0, x19
    mov x1, #I_OWNER
    add x2, sp, #LV_TEXT
    bl vw_field
    cbnz x0, 98f
    ldr x9, [sp, #(LV_TEXT + 8)]
    cbz x9, 12f
    mov x0, x24
    ADDR x1, vl_owner
    mov x2, #vl_owner_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
12: mov x0, x19
    mov x1, #I_DUE_AT
    add x2, sp, #LV_TEXT
    bl vl_day
    tbnz x0, #63, 98f
    cbz x0, 13f
    mov x0, x24
    ADDR x1, vl_due
    mov x2, #vl_due_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
13: mov x0, x19
    mov x1, #I_DEFER_UNTIL
    add x2, sp, #LV_TEXT
    bl vl_day
    tbnz x0, #63, 98f
    cbz x0, 14f
    mov x0, x24
    ADDR x1, vl_defer
    mov x2, #vl_defer_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
14: and x9, x21, #(VL_LONG | VL_PRETTY)
    cmp x9, #VL_PRETTY
    b.eq 20f                        // --pretty without --long
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, #10
    stp x0, x9, [sp, #LV_TEXT]
    mov x1, x0
    ldr x0, [x19, #I_CREATED_SEC]
    bl vw_day
    cbnz x0, 98f
    mov x0, x24
    ADDR x1, vl_created
    mov x2, #vl_created_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
    ldr x9, [sp, #LV_TEXT]
    add x1, x9, #16
    str x1, [sp, #LV_TEXT]
    ldr x0, [x19, #I_UPDATED_SEC]
    bl vw_day
    cbnz x0, 98f
    mov x0, x24
    ADDR x1, vl_updated
    mov x2, #vl_updated_len
    add x3, sp, #LV_TEXT
    bl vl_detail
    mov x24, x0
20: add x25, sp, #LV_LIST
21: cmp x25, x24
    b.hs 90f
    ADDR x1, vl_two
    mov x2, #vl_two_len
    tbz x21, #2, 22f
    ADDR x1, vl_more
    mov x2, #vl_more_len
    add x9, x25, #32
    cmp x9, x24
    b.lo 22f
    ADDR x1, vl_last
    mov x2, #vl_last_len
22: mov x0, x22
    bl SYM(txt_put)
    mov x0, x22
    ldp x1, x2, [x25]
    bl SYM(txt_put)
    mov x0, x22
    ldp x1, x2, [x25, #16]
    bl SYM(txt_put)
    add x25, x25, #32
    b 21b
90: mov x0, x22
    bl vl_out
    mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #448
    ret
END(line_view)

// int64_t ready_line(const ISSUE *issue, uint64_t number, uint64_t wraps): line_view with ready's number in front
FN(ready_line)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    add x9, sp, #61
    mov w10, #' '
    strb w10, [x9]
    mov w10, #'.'
    strb w10, [x9, #-1]!
    mov x11, #10
1:  udiv x12, x1, x11
    msub x10, x12, x11, x1
    add w10, w10, #'0'
    strb w10, [x9, #-1]!
    mov x1, x12
    cbnz x1, 1b
    add x10, sp, #62
    sub x10, x10, x9
    stp x9, x10, [sp, #16]
    cmp x2, #0
    cset x2, ne
    orr x2, x2, #VL_READY
    add x1, sp, #16
    bl SYM(line_view)
    ldp x29, x30, [sp], #64
    ret
END(ready_line)

// ---------------------------------------------------------------- blocked

// vb_next(at, STR *id): the next of what an issue waits for: at has a STR * and how many are left. The id ends at the last colon
vb_next:
    ldp x9, x10, [x0]
    ldp x11, x12, [x9], #16
    sub x10, x10, #1
    stp x9, x10, [x0]
    mov x13, x12
1:  cbz x13, 2f
    sub x13, x13, #1
    ldrb w14, [x11, x13]
    cmp w14, #':'
    b.ne 1b
    mov x12, x13
2:  stp x11, x12, [x1]
    ret

// vb_title(issue, args, width, taken) -> x0 0 or NOT_MINE: its priority and its title, which is cut to what is left of a width that isn't 0
vb_title:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldr w9, [x0, #I_PRIORITY]
    str x9, [x1, #(BA_PRIORITY * 8)]
    add x19, x1, #(BA_TITLE * 8)
    mov x20, x2
    subs x21, x2, x3
    csel x21, x21, xzr, hs
    mov x1, #I_TITLE
    mov x2, x19
    bl vw_field
    cbnz x0, 1f
    cbz x20, 1f
    mov x0, x19
    mov x1, x21
    mov x2, x19
    bl SYM(text_cut)
    mov x0, #0
1:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t blocked_view(const SET *set, const uint32_t *rows, uint64_t count, uint64_t total, const STR *const *waits, const uint32_t *nwaits,
// uint64_t flags): br blocked, at a terminal or not (cli/commands/blocked.rs). rows are the issues to show, of total ones. waits and nwaits
// have for each issue of the set what it waits for, as "id:status". flags: 1 --wrap, 2 --detailed. Behind setup_open
//   x19 the set  x20 the next row  x21 rows left  x22 waits  x23 nwaits  x24 flags  x25 0 for the rich lines, 1 for the plain ones  x26 the
//   width that titles are cut for, or 0  x27 the text of an issue  x28 the issue
#define BV_ARGS 96         // u64[9], BA_*
#define BV_REF 168         // STR *: what it waits for, and how many are left
#define BV_LEFT 176
.macro LINE rich, plain     // one of these behind what x27 has
    mov x0, x27
    ADDR x1, \rich
    ADDR x9, \plain
    cmp x25, #0
    csel x1, x9, x1, ne
    add x2, sp, #BV_ARGS
    bl SYM(txt_fmt)
.endm
FN(blocked_view)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x4
    mov x23, x5
    mov x24, x6
    str x3, [sp, #(BV_ARGS + BA_NUMBER * 8)]
    mov x26, #0
    bl SYM(view_mode)
    tbnz x0, #63, 98f
    sub x0, x0, #1
    cmp x0, #1
    cset x25, hi
    tbz x24, #0, 1f
    bl SYM(rich_width)
    tbnz x0, #63, 98f
    mov x26, x0
1:  ADDR x9, SYM(vw_how)
    str xzr, [x9, #8]               // no line here has crossterm's colors
    ldr x9, [sp, #(BV_ARGS + BA_NUMBER * 8)]
    cbnz x9, 2f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x27, x0
    LINE vb_none, vb_none_plain
    b 3f
2:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x27, x0
    LINE vb_head, vb_head_plain
3:  mov x0, x27
    bl vl_out
    cbz x21, 90f
    // An issue
10: ldr w9, [x20], #4
    ldr x10, [x19, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x28, x9, x11, x10
    ldr x10, [x22, x9, lsl #3]
    str x10, [sp, #BV_REF]
    ldr w10, [x23, x9, lsl #2]
    str x10, [sp, #BV_LEFT]
    str x10, [sp, #(BV_ARGS + BA_NUMBER * 8)]
    mov x11, #ST_RED                // 4 and more
    cmp x10, #4
    mov x12, #ST_COLOR(93, 0)
    csel x11, x12, x11, lo
    cmp x10, #1
    mov x12, #ST_YELLOW
    csel x11, x12, x11, eq
    str x11, [sp, #(BV_ARGS + BA_STYLE * 8)]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x27, x0
    mov x0, x28
    mov x1, #I_ID
    add x2, sp, #(BV_ARGS + BA_ID * 8)
    bl vw_field
    cbnz x0, 98f
    ldr x3, [sp, #(BV_ARGS + BA_ID * 8 + 8)]
    add x3, x3, #23                 // "[P2] ", ": " and " [N blockers]", as br counts them
    cbz x25, 11f
    sub x3, x3, #13                 // "[● P2] : "
11: mov x0, x28
    add x1, sp, #BV_ARGS
    mov x2, x26
    bl vb_title
    cbnz x0, 98f
    LINE vb_issue, vb_issue_plain
    tbnz x24, #1, 20f
    LINE vb_by, vb_by_plain
12: ldr x9, [sp, #BV_LEFT]
    cbz x9, 13f
    add x0, sp, #BV_REF
    add x1, sp, #(BV_ARGS + BA_ID * 8)
    bl vb_next
    add x0, sp, #(BV_ARGS + BA_ID * 8)
    bl SYM(text_clean)
    mov x0, x27
    ldp x1, x2, [sp, #(BV_ARGS + BA_ID * 8)]
    bl SYM(txt_put)
    ldr x9, [sp, #BV_LEFT]
    cbz x9, 13f
    mov x0, x27
    ADDR x1, vb_comma
    mov x2, #vb_comma_len
    bl SYM(txt_put)
    b 12b
13: mov x0, x27
    ADDR x1, vb_close
    mov x2, #vb_close_len
    bl SYM(txt_put)
    b 40f
    // --detailed: what it waits for, a line each
20: mov x0, x27
    ADDR x1, vb_more
    mov x2, #vb_more_len
    bl SYM(txt_put)
21: ldr x9, [sp, #BV_LEFT]
    cbz x9, 40f
    ldr x9, [sp, #BV_REF]
    ldp x9, x10, [x9]
    stp x9, x10, [sp, #(BV_ARGS + BA_STATUS * 8)]   // the whole of it, for a plain line where it isn't found
    add x0, sp, #BV_REF
    add x1, sp, #(BV_ARGS + BA_ID * 8)
    bl vb_next
    mov x0, x19
    ldp x1, x2, [sp, #(BV_ARGS + BA_ID * 8)]
    bl SYM(set_find)
    tbnz x0, #63, 30f
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x28, x0, x10, x9
    ldr w9, [x28, #I_BITS]
    tst w9, #IB_WISP
    b.ne 30f
    add x0, sp, #(BV_ARGS + BA_ID * 8)
    bl SYM(text_clean)
    LINE vb_each, vb_each_plain
    mov x0, x28
    add x1, sp, #BV_ARGS
    mov x2, x26
    mov x3, #40
    mov x9, #30
    cmp x25, #0
    csel x3, x9, x3, ne
    bl vb_title
    cbnz x0, 98f
    mov x0, x28
    mov x1, #I_STATUS
    add x2, sp, #(BV_ARGS + BA_STATUS * 8)
    bl vw_field
    cbnz x0, 98f
    LINE vb_found, vb_found_plain
    b 21b
30: cbz x25, 31f
    ldp x9, x10, [sp, #(BV_ARGS + BA_STATUS * 8)]
    stp x9, x10, [sp, #(BV_ARGS + BA_ID * 8)]
31: add x0, sp, #(BV_ARGS + BA_ID * 8)
    bl SYM(text_clean)
    LINE vb_each, vb_each_plain
    LINE vb_lost, vb_lost_plain
    b 21b
40: mov x0, x27
    bl vl_out
    subs x21, x21, #1
    b.ne 10b
90: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret
END(blocked_view)

NOTE_STACK
