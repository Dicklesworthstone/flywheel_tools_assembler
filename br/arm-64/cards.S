// cards.S (arm64): what `br show`, `br comments` and `br dep` draw at a terminal (output/components/issue_panel.rs, cli/commands/comments.rs, dep.rs).
// Ask view_mode or rich_mode first. Nothing is put out before it is sure: 0, or NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "panel.h"
#include "cards.h"

#define CARD_DASHES 35     /* columns of the line between two parts of show's panel */
#define DASHES 40          /* between two comments, at most */

// The words that the formats below take, by 8 bytes
#define CA_ID 0            /* STR */
#define CA_PRIORITY 2
#define CA_PRIORITY_STYLE 3
#define CA_STATUS 4        /* STR */
#define CA_STATUS_STYLE 6
#define CA_TYPE_STYLE 7
#define CA_TYPE 8          /* STR */
#define CA_TITLE 10        /* STR */
#define CA_WORDS 12
#define CA_DATE CA_ID      /* STR: 2026-01-31 */
#define CA_TIME CA_STATUS  /* STR: 12:30 */
#define CA_AUTHOR CA_TYPE  /* STR */
#define CA_TEXT CA_TITLE   /* STR */
#define CA_COUNT CA_PRIORITY
#define CA_WHEN CA_STATUS  /* STR: 3 days ago */

RODATA
cd_head:
    T_STYLE ST_SECTION
    T_ARG CA_ID
    .ascii "  "
    T_STYLE_ARG CA_PRIORITY_STYLE
    .ascii "[P"
    T_NUMBER CA_PRIORITY
    .ascii "]  "
    T_STYLE_ARG CA_STATUS_STYLE
    T_ARG CA_STATUS
    .ascii "  "
    T_STYLE_ARG CA_TYPE_STYLE
    T_ARG CA_TYPE
    .ascii "\n\n"
    T_STYLE ST_BOLD
    T_ARG CA_TITLE
    T_PLAIN
    .ascii "\n"
    T_END
cd_plain_text:
    T_PLAIN
    .ascii "\n"
    T_ARG CA_TEXT
    .ascii "\n"
    T_END
cd_prerequisites:
    T_STYLE ST_BOLD
    .ascii "\nPrerequisites:\n"
    T_PLAIN
    T_ARG CA_TEXT
    .ascii "\n"
    T_END
cd_acceptance:
    T_STYLE ST_BOLD
    .ascii "\nAcceptance Criteria:\n"
    T_PLAIN
    T_ARG CA_TEXT
    .ascii "\n"
    T_END
cd_line:
    T_STYLE ST_DIM
    .ascii "\n"
    .rept CARD_DASHES
    .ascii "\342\224\200"          // ─
    .endr
    .ascii "\n"
    T_END
cd_assignee:
    T_STYLE ST_DIM
    .ascii "Assignee: "
    T_STYLE ST_GREEN
    T_ARG CA_TEXT
    .ascii "\n"
    T_END
cd_labels:
    T_STYLE ST_DIM
    .ascii "Labels:   "
    T_END
cd_label:
    T_STYLE ST_LABEL
    T_ARG CA_TEXT
    T_END
cd_comma:
    T_PLAIN
    .ascii ", "
    T_END
cd_newline:
    T_PLAIN
    .ascii "\n"
    T_END
cd_two_newlines:
    T_PLAIN
    .ascii "\n\n"
    T_END
cd_created:
    T_STYLE ST_DIM
    .ascii "Created:  "
    T_STYLE ST_MUTED
    T_ARG CA_DATE
    .ascii " "
    T_ARG CA_TIME
    .ascii "\n"
    T_END
cd_updated:
    T_STYLE ST_DIM
    .ascii "Updated:  "
    T_STYLE ST_MUTED
    T_ARG CA_DATE
    .ascii " "
    T_ARG CA_TIME
    .ascii "\n"
    T_END
cd_rollup:
    T_STYLE ST_DIM
    .ascii "Rollup:   "
    T_STYLE_ARG CA_STATUS_STYLE
    T_ARG CA_STATUS
    T_STYLE ST_DIM
    .ascii " ("
    T_END
cd_dependencies:
    T_STYLE ST_BOLD
    .ascii "Dependencies:\n"
    T_END
cd_dependents:
    T_STYLE ST_BOLD
    .ascii "Dependents:\n"
    T_END
cd_out:
    T_STYLE ST_DIM
    .ascii "  \342\206\222 "          // →
    T_END
cd_in:
    T_STYLE ST_DIM
    .ascii "  \342\206\220 "          // ←
    T_END
cd_tie:
    T_STYLE ST_SECTION
    T_ARG CA_ID
    T_PLAIN
    .ascii " "
    T_STYLE_ARG CA_STATUS_STYLE
    .ascii "["
    T_ARG CA_STATUS
    .ascii "]"
    T_PLAIN
    .ascii " "
    T_STYLE ST_BOLD
    T_ARG CA_TITLE
    T_PLAIN
    .ascii " "
    T_STYLE ST_MUTED
    .ascii "("
    T_ARG CA_TYPE
    .ascii ")"
    T_PLAIN
    .ascii "\n"
    T_END
cd_comments:
    T_STYLE ST_BOLD
    .ascii "\nComments:\n"
    T_END
cd_comment:
    T_PLAIN
    .ascii "  "
    T_STYLE ST_MUTED
    T_ARG CA_DATE
    .ascii " "
    T_ARG CA_TIME
    .ascii " UTC"
    T_PLAIN
    .ascii " "
    T_STYLE ST_GREEN
    T_ARG CA_AUTHOR
    T_STYLE ST_DIM
    .ascii ": "
    T_STYLE ST_ITALIC
    T_ARG CA_TEXT
    T_PLAIN
    .ascii "\n"
    T_END
cd_said:                            // a comment in the panel of br comments
    T_STYLE ST_GREEN
    .ascii "@"
    T_ARG CA_AUTHOR
    T_STYLE ST_DIM
    .ascii " \342\200\242 "          // •
    T_STYLE ST_MUTED
    T_ARG CA_WHEN
    T_PLAIN
    .ascii "\n"
    T_ARG CA_TEXT
    .ascii "\n\n"
    T_END
cd_heading:
    .ascii "Comments: "
    T_ARG CA_ID
    .ascii " ("
    T_NUMBER CA_COUNT
    .ascii ")"
    T_END
cd_none:
    T_STYLE ST_DIM
    .ascii "\360\237\222\255 "       // a thought balloon
    T_STYLE ST_DIM
    .ascii "No comments for "
    T_ARG CA_ID
    .ascii "."
    T_END
.p2align 2
cd_spans:                           // seconds in it, and its name
    .long 31536000, 0
    .ascii "year    "
    .long 2592000, 0
    .ascii "month   "
    .long 86400, 0
    .ascii "day     "
    .long 3600, 0
    .ascii "hour    "
    .long 60, 0
    .ascii "minute  "
TEXT_LIT cd_just_now, "just now"
TEXT_LIT cd_ago, " ago"
TEXT_LIT cd_dash, "\342\224\200"   // ─
TEXT_LIT cd_between, ", "
TEXT_LIT cd_close, ")\n"
TEXT_LIT cd_from_now, " from now"

TEXT
// cd_marked(p, n) -> 1 if br takes the text for markdown (format/markdown.rs contains_markdown)
.p2align 2
cd_marked:
    add x1, x0, x1
    mov w3, #0                      // the two characters before
    mov w4, #0
1:  cmp x0, x1
    b.hs 8f
    ldrb w2, [x0], #1
    cmp w2, #'*'
    b.eq 7f
    cmp w2, #'_'
    b.eq 7f
    cmp w2, #'`'
    b.eq 7f
    cmp w2, #'['
    b.eq 7f
    cmp w2, #'~'
    b.eq 2f
    cmp w2, #'#'
    b.eq 2f
    cmp w2, #'.'
    b.eq 3f
    cmp w2, #'('
    b.eq 4f
    cmp w2, #'-'
    b.eq 5f
    cmp w2, #' '
    b.ne 6f
    cmp w3, #'#'                    // "# ", "> ", "- "
    b.eq 7f
    cmp w3, #'>'
    b.eq 7f
    cmp w3, #'-'
    b.eq 7f
    b 6f
2:  cmp w3, w2                      // ~~ and ##
    b.eq 7f
    b 6f
3:  cmp w3, #'1'                    // 1.
    b.eq 7f
    b 6f
4:  cmp w3, #']'                    // ](
    b.eq 7f
    b 6f
5:  cmp w3, w2                      // ---
    b.ne 6f
    cmp w4, w2
    b.eq 7f
6:  mov w4, w3
    mov w3, w2
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// cd_when(t, date p, n) -> 0 or NOT_MINE: how long ago that is, or from now, behind what the text has (util/time.rs format_relative_time)
.p2align 2
cd_when:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #56
    bl SYM(date_read)
    cbnz x0, 99f
    ADDR x9, SYM(g_ctx)
    ldp x9, x10, [x9, #CTX_NOW_SEC]
    ldr x11, [sp, #56]
    ldr w12, [sp, #64]
    ADDR x22, cd_ago
    mov x23, #cd_ago_len
    sub x20, x9, x11
    cmp w10, w12
    cset w13, lo
    cmp x11, x9
    b.gt 1f
    b.lt 2f
    cmp w12, w10
    b.ls 2f
1:  ADDR x22, cd_from_now
    mov x23, #cd_from_now_len
    sub x20, x11, x9
    cmp w12, w10
    cset w13, lo
2:  sub x20, x20, w13, uxtw         // whole seconds
    cmp x20, #60
    b.ge 3f
    mov x0, x19
    ADDR x1, cd_just_now
    mov x2, #cd_just_now_len
    bl SYM(txt_put)
    b 9f
3:  ADDR x21, cd_spans
4:  ldr w9, [x21]
    udiv x10, x20, x9
    cbnz x10, 5f
    add x21, x21, #16
    b 4b
5:  ADDR x11, cd_spans
    sub x11, x21, x11
    cmp x11, #16
    b.ne 6f
    ldr w9, [x21, #16]              // months: days / 30.44, to the nearest. It never lies in the middle between two
    udiv x10, x20, x9
    mov x9, #200
    mov x11, #3044
    madd x10, x10, x9, x11
    mov x9, #6088
    udiv x10, x10, x9
    cmp x10, #12
    b.lo 6f
    mov x10, #1
    ADDR x21, cd_spans
6:  mov x20, x10
    mov x0, x19
    mov x1, x20
    bl SYM(txt_number)
    mov x0, x19
    mov x1, #1
    bl SYM(txt_spaces)
    mov x0, x19
    add x1, x21, #8
    mov x2, #0
7:  ldrb w9, [x1, x2]
    cmp w9, #' '
    b.eq 8f
    add x2, x2, #1
    b 7b
8:  bl SYM(txt_put)
    cmp x20, #1
    b.eq 81f
    mov w9, #'s'
    strb w9, [sp, #72]
    mov x0, x19
    add x1, sp, #72
    mov x2, #1
    bl SYM(txt_put)
81: mov x0, x19
    mov x1, x22
    mov x2, x23
    bl SYM(txt_put)
9:  mov x0, #0
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

#define AT(word) (96 + 8 * (word))   /* the words of the formats, behind the frame's registers */
#define CARD_FRAME (96 + 8 * CA_WORDS)
.macro SAID format                  // more of the text in x19, with the words at sp + 96
    mov x0, x19
    ADDR x1, \format
    add x2, sp, #AT(0)
    bl SYM(txt_fmt)
.endm

// cd_field(issue, offset, STR *) -> 0 or NOT_MINE: a text of one line, without control characters
.p2align 2
cd_field:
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

// cd_panel(t, title, border, columns inside, wraps) -> 0 or NOT_MINE
.p2align 2
cd_panel:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    cbz x4, 1f
    cmp x3, #1
    cinc x1, x3, lo
    bl SYM(txt_wrap)
1:  mov x1, x19
    mov x2, x20
    bl SYM(panel_out)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cd_inside() -> x0 the terminal's columns without the panel's border and the space beside it, or NOT_MINE
.p2align 2
cd_inside:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(rich_width)
    tbnz x0, #63, 1f
    subs x0, x0, #4
    csel x0, x0, xzr, hs
1:  ldp x29, x30, [sp], #16
    ret

// int64_t comments_view(const ISSUE *issue, uint64_t wraps): br comments ID
FN(comments_view)
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x22, x1
    ldr x20, [x0, #I_COMMENTS]
    ldr w21, [x0, #I_NCOMMENTS]
    ldp x9, x10, [x0, #I_ID]
    stp x9, x10, [sp, #AT(CA_ID)]
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    cbnz w21, 1f
    SAID cd_none
    mov x0, x19
    bl SYM(txt_print)
    mov x0, #0
    b 99f
1:  bl cd_inside
    tbnz x0, #63, 99f
    mov x24, x0
    str x21, [sp, #AT(CA_COUNT)]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0
    ADDR x1, cd_heading
    add x2, sp, #AT(0)
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD                // one style over all of it: when it is cut, the dots are a segment of their own
    ldp x1, x2, [x23, #TX_P]
    bl SYM(txt_styled)
    mov x23, x0
2:  ldp x9, x10, [x20, #C_AUTHOR]
    stp x9, x10, [sp, #AT(CA_AUTHOR)]
    add x0, sp, #AT(CA_AUTHOR)
    bl SYM(text_clean)
    ldp x9, x10, [x20, #C_TEXT]     // without the new lines at its end
3:  cbz x10, 4f
    add x11, x9, x10
    ldurb w11, [x11, #-1]
    cmp w11, #'\n'
    b.ne 4f
    sub x10, x10, #1
    b 3b
4:  stp x9, x10, [sp, #AT(CA_TEXT)]
    add x0, sp, #AT(CA_TEXT)
    bl SYM(text_clean_lines)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x25, x0
    ldp x1, x2, [x20, #C_CREATED_AT]
    bl cd_when
    cbnz x0, 99f
    ldp x9, x10, [x25, #TX_P]
    stp x9, x10, [sp, #AT(CA_WHEN)]
    SAID cd_said
    add x20, x20, #COMMENT_SIZE
    subs w21, w21, #1
    b.eq 7f
    mov x0, x19                     // a line, and an empty one
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x25, #DASHES
    cmp x24, x25
    csel x25, x24, x25, lo
5:  cbz x25, 6f
    mov x0, x19
    ADDR x1, cd_dash
    mov x2, #cd_dash_len
    bl SYM(txt_put)
    sub x25, x25, #1
    b 5b
6:  SAID cd_two_newlines
    b 2b
7:  mov x0, x19
    mov x1, x23
    mov x2, #ST_NONE
    mov x3, x24
    mov x4, x22
    bl cd_panel
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret
END(comments_view)

.macro FIELD offset, word           // a text of one line of the issue in x20
    mov x0, x20
    mov x1, #\offset
    add x2, sp, #AT(\word)
    bl cd_field
    cbnz x0, 99f
.endm
.macro LINES offset, word           // one of several lines. x9 is its length
    mov x0, x20
    mov x1, #\offset
    add x2, sp, #AT(\word)
    bl SYM(issue_text)
    cbnz x0, 99f
    add x0, sp, #AT(\word)
    bl SYM(text_clean_lines)
    ldr x9, [sp, #(AT(\word) + 8)]
.endm
.macro STYLED function, word, style // the style of a name, and then the name without control characters
    add x0, sp, #AT(\word)
    bl SYM(\function)
    str x0, [sp, #AT(\style)]
    add x0, sp, #AT(\word)
    bl SYM(text_clean)
.endm
.macro DATE_OF from, offset         // the day and the minute of a date that is written 2026-01-02T03:04:05Z
    ldr x9, [\from, #\offset]
    mov x10, #10
    stp x9, x10, [sp, #AT(CA_DATE)]
    add x9, x9, #11
    mov x10, #5
    stp x9, x10, [sp, #AT(CA_TIME)]
.endm

// int64_t show_view(const ISSUE *issue, const CARD *card): br show ID
FN(show_view)
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x0
    mov x21, x1
    bl cd_inside
    tbnz x0, #63, 99f
    mov x24, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    FIELD I_ID, CA_ID
    mov x0, #ST_BOLD
    ldp x1, x2, [sp, #AT(CA_ID)]
    bl SYM(txt_styled)
    mov x26, x0
    ldr w0, [x20, #I_PRIORITY]
    str x0, [sp, #AT(CA_PRIORITY)]
    bl SYM(style_priority)
    str x0, [sp, #AT(CA_PRIORITY_STYLE)]
    mov x0, x20
    mov x1, #I_STATUS
    add x2, sp, #AT(CA_STATUS)
    bl SYM(issue_text)
    cbnz x0, 99f
    STYLED style_state, CA_STATUS, CA_STATUS_STYLE
    mov x0, x20
    mov x1, #I_TYPE
    add x2, sp, #AT(CA_TYPE)
    bl SYM(issue_text)
    cbnz x0, 99f
    STYLED style_type, CA_TYPE, CA_TYPE_STYLE
    FIELD I_TITLE, CA_TITLE
    SAID cd_head
    LINES I_DESCRIPTION, CA_TEXT
    cbz x9, 1f
    ldp x0, x1, [sp, #AT(CA_TEXT)]
    bl cd_marked
    cbz x0, 101f
    mov x0, x19
    ldp x1, x2, [sp, #AT(CA_TEXT)]
    mov x3, #1
    cmp x24, #1
    csel x3, x24, x3, hs
    ldr x4, [x21, #CD_WRAPS]
    bl SYM(md_description)
    cbnz x0, 98f
    b 1f
101:
    SAID cd_plain_text
1:  LINES I_PREREQUISITES, CA_TEXT
    cbz x9, 2f
    SAID cd_prerequisites
2:  LINES I_ACCEPTANCE, CA_TEXT
    cbz x9, 3f
    SAID cd_acceptance
3:  SAID cd_line
    FIELD I_ASSIGNEE, CA_TEXT
    ldr x9, [sp, #(AT(CA_TEXT) + 8)]
    cbz x9, 4f
    SAID cd_assignee
4:  ldr x22, [x20, #I_LABELS]
    ldr w23, [x20, #I_NLABELS]
    cbz w23, 7f
    SAID cd_labels
5:  ldp x9, x10, [x22], #16
    stp x9, x10, [sp, #AT(CA_TEXT)]
    add x0, sp, #AT(CA_TEXT)
    bl SYM(text_clean)
    SAID cd_label
    subs w23, w23, #1
    b.eq 6f
    SAID cd_comma
    b 5b
6:  SAID cd_newline
7:  DATE_OF x20, I_CREATED_AT
    SAID cd_created
    DATE_OF x20, I_UPDATED_AT
    SAID cd_updated
    ldp x22, x23, [x21, #CD_COUNTS]
    cbz x23, 10f
    ldp x9, x10, [x21, #CD_ROLLUP]
    stp x9, x10, [sp, #AT(CA_STATUS)]
    STYLED style_state, CA_STATUS, CA_STATUS_STYLE
    SAID cd_rollup
8:  ldp x9, x10, [x22, #RI_STATUS]
    stp x9, x10, [sp, #AT(CA_STATUS)]
    add x0, sp, #AT(CA_STATUS)
    bl SYM(text_clean)
    mov x0, x19
    ldr x1, [x22, #RI_COUNT]
    bl SYM(txt_number)
    mov x0, x19
    mov x1, #1
    bl SYM(txt_spaces)
    mov x0, x19
    ldp x1, x2, [sp, #AT(CA_STATUS)]
    bl SYM(txt_put)
    add x22, x22, #RI_SIZE
    mov x0, x19
    subs x23, x23, #1
    b.eq 9f
    ADDR x1, cd_between
    mov x2, #cd_between_len
    bl SYM(txt_put)
    b 8b
9:  ADDR x1, cd_close
    mov x2, #cd_close_len
    bl SYM(txt_put)
10: mov x25, #0                     // what it depends on, and what depends on it
11: add x9, x21, x25, lsl #3
    ldr x9, [x9, #CD_OUT]
    ldp x22, x23, [x9, #TS_ITEMS]
    cbz x23, 15f
    SAID cd_line
    ADDR x1, cd_dependencies
    ADDR x9, cd_dependents
    cmp x25, #0
    csel x1, x1, x9, eq
    mov x0, x19
    bl SYM(txt_fmt)
12: ADDR x1, cd_out
    ADDR x9, cd_in
    cmp x25, #0
    csel x1, x1, x9, eq
    mov x0, x19
    bl SYM(txt_fmt)
    ldr x9, [x22], #8
    ldp x10, x11, [x9, #TI_ID]
    stp x10, x11, [sp, #AT(CA_ID)]
    ldp x10, x11, [x9, #TI_STATUS]
    stp x10, x11, [sp, #AT(CA_STATUS)]
    ldp x10, x11, [x9, #TI_TITLE]
    stp x10, x11, [sp, #AT(CA_TITLE)]
    ldp x10, x11, [x9, #TI_TYPE]
    stp x10, x11, [sp, #AT(CA_TYPE)]
    STYLED style_state, CA_STATUS, CA_STATUS_STYLE
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    add x0, sp, #AT(CA_TITLE)
    bl SYM(text_clean)
    add x0, sp, #AT(CA_TYPE)
    bl SYM(text_clean)
    SAID cd_tie
    subs x23, x23, #1
    b.ne 12b
15: add x25, x25, #1
    cmp x25, #2
    b.lo 11b
    ldr x22, [x20, #I_COMMENTS]
    ldr w23, [x20, #I_NCOMMENTS]
    cbz w23, 20f
    SAID cd_comments
16: DATE_OF x22, C_CREATED_AT
    ldp x9, x10, [x22, #C_AUTHOR]
    stp x9, x10, [sp, #AT(CA_AUTHOR)]
    add x0, sp, #AT(CA_AUTHOR)
    bl SYM(text_clean)
    ldp x9, x10, [x22, #C_TEXT]
    stp x9, x10, [sp, #AT(CA_TEXT)]
    add x0, sp, #AT(CA_TEXT)
    bl SYM(text_clean_lines)
    SAID cd_comment
    add x22, x22, #COMMENT_SIZE
    subs w23, w23, #1
    b.ne 16b
20: mov x0, x19
    mov x1, x26
    mov x2, #ST_MUTED
    mov x3, x24
    ldr x4, [x21, #CD_WRAPS]
    bl cd_panel
    b 99f
98: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret
END(show_view)

// ---- br dep list, tree and cycles (cli/commands/dep.rs)

RODATA
.p2align 2
.macro PREFIX text, n
    .ascii "\text"
    .rept 28 - \n
    .byte 0
    .endr
    .long \n
.endm
cd_prefixes:                        // of the title, by direction
    PREFIX "Dependencies for ", 17
    PREFIX "Dependents for ", 15
    PREFIX "Dependency relations for ", 25
cd_title:
    T_ARG CA_TEXT
    T_ARG CA_ID
    T_END
cd_down:
    T_STYLE ST_BOLD
    .ascii "Dependencies ("
    T_NUMBER CA_COUNT
    .ascii "):\n"
    T_END
cd_up:
    T_STYLE ST_BOLD
    .ascii "Dependents ("
    T_NUMBER CA_COUNT
    .ascii "):\n"
    T_END
cd_branch:
    T_STYLE ST_DIM
    .ascii "\342\224\234\342\224\200\342\224\200 "   // ├──
    T_END
cd_last:
    T_STYLE ST_DIM
    .ascii "\342\224\224\342\224\200\342\224\200 "   // └──
    T_END
cd_link:
    T_STYLE ST_SECTION
    T_ARG CA_ID
    T_PLAIN
    .ascii " "
    T_STYLE ST_MUTED
    .ascii "("
    T_ARG CA_TYPE
    .ascii ") "
    T_STYLE_ARG CA_STATUS_STYLE
    T_ARG CA_STATUS
    T_PLAIN
    .ascii " "
    T_STYLE ST_BOLD
    T_ARG CA_TITLE
    T_PLAIN
    .ascii "\n"
    T_END
.p2align 2
.macro LINK_STATE name, n, style, label, m   // dep_list_status_label, append_dep_list_status
    .ascii "\name"
    .rept 12 - \n
    .byte 0
    .endr
    .long \style
    .ascii "\label"
    .rept 15 - \m
    .byte 0
    .endr
    .byte \m
.endm
cd_link_states:
    LINK_STATE "open", 4, ST_GREEN, "[open]", 6
    LINK_STATE "in_progress", 11, ST_WARNING, "[in-progress]", 13
    LINK_STATE "closed", 6, ST_MUTED, "[closed] \342\234\223", 12
    LINK_STATE "blocked", 7, ST_RED, "[blocked]", 9
    .byte 0
cd_node:
    T_STYLE ST_SECTION
    T_ARG CA_ID
    T_PLAIN
    .ascii " ["
    T_STYLE_ARG CA_STATUS_STYLE
    T_ARG CA_STATUS
    T_PLAIN
    .ascii "]"
    T_STYLE_ARG CA_STATUS_STYLE
    T_ARG CA_TYPE                   // the sign behind some of them
    T_PLAIN
    .ascii " "
    T_STYLE ST_BOLD
    T_ARG CA_TITLE
    T_END
cd_truncated:
    T_STYLE ST_DIM
    .ascii " (truncated)"
    T_END
cd_repeated:
    T_STYLE ST_DIM
    .ascii " (shown above)"
    T_END
cd_word_closed:  .asciz "closed"
cd_word_blocked: .asciz "blocked"
cd_word_draft:   .asciz "draft"
cd_word_pinned:  .asciz "pinned"
TEXT_LIT cd_check, " \342\234\223"  // ✓
TEXT_LIT cd_warn, " \342\232\240"   // ⚠
TEXT_LIT cd_guide_more, "\342\224\202   "                         // │
TEXT_LIT cd_guide_none, "    "
TEXT_LIT cd_guide_branch, "\342\224\234\342\224\200\342\224\200 "   // ├──
TEXT_LIT cd_guide_last, "\342\225\260\342\224\200\342\224\200 "     // ╰──
TEXT_LIT cd_line_end, "\n"
cd_found:
    T_STYLE ST_ERROR
    .ascii "\342\232\240 "
    T_NUMBER CA_COUNT
    .ascii " "
    T_ARG CA_TEXT
    .ascii " cycle(s) detected:\n\n"
    T_END
cd_cycle:
    T_STYLE ST_BOLD
    .ascii "Cycle "
    T_NUMBER CA_COUNT
    .ascii ":\n"
    T_PLAIN
    .ascii "  "
    T_END
cd_ring_id:
    T_STYLE ST_ERROR
    T_ARG CA_ID
    T_END
cd_ring_arrow:
    T_STYLE ST_ERROR
    .ascii " \342\206\222 "         // →
    T_END
cd_under:
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_ERROR
    .ascii "  "
    T_END
cd_advice:
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Suggestion: Remove one dependency from each cycle to break it."
    T_END
TEXT_LIT cd_scope, "blocking dependency"
TEXT_LIT cd_cycles_title, "Blocking Dependency Cycles"
#define BLOCKING 9                 /* "blocking " */
TEXT_LIT cd_done, "\342\234\223"    // ✓

TEXT
// cd_is(const STR *, word) -> x0 1 if they are the same
.p2align 2
cd_is:
    ldp x2, x3, [x0]
    mov x4, #0
1:  ldrb w5, [x1, x4]
    cmp x4, x3
    b.eq 2f
    cbz w5, 3f
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 3f
    add x4, x4, #1
    b 1b
2:  cbnz w5, 3f
    mov x0, #1
    ret
3:  mov x0, #0
    ret

// void out_success(void): what stands before a message of ctx.success at a rich terminal
FN(out_success)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #ST_SUCCESS
    ADDR x1, cd_done
    mov x2, #cd_done_len
    bl SYM(out_styled)
    mov x0, #1
    bl SYM(out_spaces)
    ldp x29, x30, [sp], #16
    ret
END(out_success)

// cd_links(t, rows, count): its lines. A row is four STRs: the other issue's id, the kind of the link, the status and the title
.p2align 2
cd_links:
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 9f
    sub x21, x21, #1
    mov x0, x19
    ADDR x1, cd_branch
    ADDR x9, cd_last
    cmp x21, #0
    csel x1, x1, x9, ne
    bl SYM(txt_fmt)
    ldp x9, x10, [x20]
    stp x9, x10, [sp, #AT(CA_ID)]
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    ldp x9, x10, [x20, #16]
    stp x9, x10, [sp, #AT(CA_TYPE)]
    add x0, sp, #AT(CA_TYPE)
    bl SYM(text_clean)
    ldp x9, x10, [x20, #48]
    stp x9, x10, [sp, #AT(CA_TITLE)]
    add x0, sp, #AT(CA_TITLE)
    bl SYM(text_clean)
    ADDR x22, cd_link_states
2:  ldrb w9, [x22]
    cbz w9, 3f
    add x0, x20, #32
    mov x1, x22
    bl cd_is
    cbnz x0, 4f
    add x22, x22, #32
    b 2b
3:  ldp x9, x10, [x20, #32]
    stp x9, x10, [sp, #AT(CA_STATUS)]
    add x0, sp, #AT(CA_STATUS)
    bl SYM(text_clean)
    mov x9, #ST_DIM
    b 5f
4:  add x9, x22, #16
    ldrb w10, [x22, #31]
    stp x9, x10, [sp, #AT(CA_STATUS)]
    ldr w9, [x22, #12]
5:  str x9, [sp, #AT(CA_STATUS_STYLE)]
    SAID cd_link
    add x20, x20, #64
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret

// int64_t dep_list_view(const STR *id, uint64_t direction, const STR *down, uint64_t ndown, const STR *up, uint64_t nup): br dep list ID, with
// four STRs for each link: the other issue's id, the kind, the status and the title. direction: 0 what it depends on, 1 what depends on it, 2 both
FN(dep_list_view)
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x20, x2
    mov x21, x3
    mov x22, x4
    mov x23, x5
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #AT(CA_ID)]
    ADDR x9, cd_prefixes
    add x9, x9, x1, lsl #5
    ldr w10, [x9, #28]
    stp x9, x10, [sp, #AT(CA_TEXT)]
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x24, x0
    ADDR x1, cd_title
    add x2, sp, #AT(0)
    bl SYM(txt_fmt)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    cbz x21, 2f
    str x21, [sp, #AT(CA_COUNT)]
    SAID cd_down
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl cd_links
    cbz x23, 3f
    SAID cd_newline
2:  cbz x23, 3f
    str x23, [sp, #AT(CA_COUNT)]
    SAID cd_up
    mov x0, x19
    mov x1, x22
    mov x2, x23
    bl cd_links
3:  mov x0, x19
    mov x1, x24
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret
END(dep_list_view)

// The rows of a tree, 64 bytes each: STRs for id, status and title, then its depth, and TR_ flags
#define TR_ID 0
#define TR_STATUS 16
#define TR_TITLE 32
#define TR_DEPTH 48
#define TR_FLAGS 56
#define TR_SIZE 64
#define TR_TRUNCATED 1
#define TR_REPEATED 2

// int64_t dep_tree_view(const void *rows, uint64_t count): br dep tree ID. Each row stands behind the one that it hangs on (tree.rs render)
FN(dep_tree_view)
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x0
    mov x21, x1
    mov x9, #0                      // the deepest
    mov x10, x20
    mov x11, x21
1:  cbz x11, 2f
    ldr x12, [x10, #TR_DEPTH]
    cmp x12, x9
    csel x9, x12, x9, hi
    add x10, x10, #TR_SIZE
    sub x11, x11, #1
    b 1b
2:  add x0, x9, #2
    bl SYM(arena_alloc)
    mov x22, x0                     // by depth: 1 if more hangs there further down
    mov x0, x21
    bl SYM(arena_alloc)
    mov x23, x0                     // by row: 1 if there is one more beside it
    mov x11, x21                    // from the end
    mov x13, #TR_SIZE
3:  cbz x11, 4f
    sub x11, x11, #1
    madd x10, x11, x13, x20
    ldr x12, [x10, #TR_DEPTH]
    ldrb w9, [x22, x12]
    strb w9, [x23, x11]
    mov w9, #1
    strb w9, [x22, x12]
    add x12, x12, #1
    strb wzr, [x22, x12]
    b 3b
4:  mov x24, #0                     // row
5:  cmp x24, x21
    b.hs 20f
    ldr x26, [x20, #TR_DEPTH]
    cbz x26, 10f
    ldrb w9, [x23, x24]
    strb w9, [x22, x26]
    mov x25, #1
6:  cmp x25, x26
    b.hs 8f
    ldrb w9, [x22, x25]
    ADDR x1, cd_guide_more
    mov x2, #cd_guide_more_len
    cbnz w9, 7f
    ADDR x1, cd_guide_none
    mov x2, #cd_guide_none_len
7:  mov x0, #ST_DIM
    bl SYM(out_styled)
    add x25, x25, #1
    b 6b
8:  ldrb w9, [x23, x24]
    ADDR x1, cd_guide_branch
    mov x2, #cd_guide_branch_len
    cbnz w9, 9f
    ADDR x1, cd_guide_last
    mov x2, #cd_guide_last_len
9:  mov x0, #ST_DIM
    bl SYM(out_styled)
10: mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    ldp x9, x10, [x20, #TR_ID]
    stp x9, x10, [sp, #AT(CA_ID)]
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    ldp x9, x10, [x20, #TR_STATUS]
    stp x9, x10, [sp, #AT(CA_STATUS)]
    stp xzr, xzr, [sp, #AT(CA_TYPE)]
    add x0, sp, #AT(CA_STATUS)
    ADDR x1, cd_word_closed
    bl cd_is
    ADDR x9, cd_check
    mov x10, #cd_check_len
    cbnz x0, 11f
    add x0, sp, #AT(CA_STATUS)
    ADDR x1, cd_word_blocked
    bl cd_is
    cbz x0, 12f
    ADDR x9, cd_warn
    mov x10, #cd_warn_len
11: stp x9, x10, [sp, #AT(CA_TYPE)]
12: mov x9, #ST_MUTED               // here draft and pinned have no style of their own
    str x9, [sp, #AT(CA_STATUS_STYLE)]
    add x0, sp, #AT(CA_STATUS)
    ADDR x1, cd_word_draft
    bl cd_is
    cbnz x0, 13f
    add x0, sp, #AT(CA_STATUS)
    ADDR x1, cd_word_pinned
    bl cd_is
    cbnz x0, 13f
    add x0, sp, #AT(CA_STATUS)
    bl SYM(style_state)
    str x0, [sp, #AT(CA_STATUS_STYLE)]
13: add x0, sp, #AT(CA_STATUS)
    bl SYM(text_clean)
    ldp x9, x10, [x20, #TR_TITLE]
    stp x9, x10, [sp, #AT(CA_TITLE)]
    add x0, sp, #AT(CA_TITLE)
    bl SYM(text_clean)
    ldr x25, [x20, #TR_FLAGS]
    mov x1, #40
    tst x25, #TR_TRUNCATED
    b.eq 14f
    mov x1, #35
14: add x0, sp, #AT(CA_TITLE)
    add x2, sp, #AT(CA_TITLE)
    bl SYM(text_cut)
    SAID cd_node
    tbz x25, #0, 15f                // TR_TRUNCATED
    SAID cd_truncated
15: tbz x25, #1, 16f                // TR_REPEATED
    SAID cd_repeated
16: mov x0, x19
    mov x1, #0
    ldr x2, [x19, #TX_N]
    mov x3, #(1 << 40)
    bl SYM(txt_out)
    ADDR x0, cd_line_end
    mov x1, #1
    bl SYM(out_bytes)
    add x20, x20, #TR_SIZE
    add x24, x24, #1
    b 5b
20: mov x0, #0
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret
END(dep_tree_view)

// int64_t dep_cycles_view(const STR *const *rings, const uint32_t *lengths, uint64_t count, uint64_t blocking): the ids of each cycle
FN(dep_cycles_view)
    stp x29, x30, [sp, #-CARD_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x23, #0
    mov x27, #BLOCKING              // the words without "blocking "
    cmp x3, #0
    csel x27, xzr, x27, ne
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    str x22, [sp, #AT(CA_COUNT)]
    ADDR x9, cd_scope
    add x9, x9, x27
    mov x10, #cd_scope_len
    sub x10, x10, x27
    stp x9, x10, [sp, #AT(CA_TEXT)]
    SAID cd_found
1:  add x9, x23, #1
    str x9, [sp, #AT(CA_COUNT)]
    SAID cd_cycle
    ldr x24, [x20, x23, lsl #3]
    ldr w25, [x21, x23, lsl #2]
    mov x26, #0                     // characters of the way, with " -> " between two
    b 3f
2:  SAID cd_ring_arrow
    add x26, x26, #4
3:  ldp x9, x10, [x24], #16
    stp x9, x10, [sp, #AT(CA_ID)]
    add x0, sp, #AT(CA_ID)
    bl SYM(text_clean)
    SAID cd_ring_id
    ldp x9, x10, [sp, #AT(CA_ID)]
4:  cbz x10, 5f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    and w11, w11, #0xc0
    cmp w11, #0x80
    cinc x26, x26, ne
    b 4b
5:  subs w25, w25, #1
    b.gt 2b
    SAID cd_under
    mov x9, #60
    cmp x26, x9
    csel x26, x26, x9, lo
    mov w9, #'^'
    strb w9, [sp, #AT(CA_ID)]
6:  cbz x26, 7f
    mov x0, x19
    add x1, sp, #AT(CA_ID)
    mov x2, #1
    bl SYM(txt_put)
    sub x26, x26, #1
    b 6b
7:  mov x0, x19
    ADDR x1, cd_line_end
    mov x2, #1
    bl SYM(txt_put)
    add x23, x23, #1
    cmp x23, x22
    b.hs 8f
    SAID cd_newline
    b 1b
8:  SAID cd_advice
    ADDR x1, cd_cycles_title
    add x1, x1, x27
    mov x2, #cd_cycles_title_len
    sub x2, x2, x27
    mov x0, #ST_NONE
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_ERROR
    bl SYM(panel_out)
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #CARD_FRAME
    ret
END(dep_cycles_view)
