// markdown.S (arm64): Markdown as pulldown-cmark 0.13.4 reads it, with the options that rich_rust 0.2.3 gives it: tables, strikethrough, footnotes
// and tasks. This is that crate's algorithm, step by step, also where it is odd: firstpass.rs, scanners.rs, linklabel.rs, tree.rs, parse.rs.
//
// In all of this module: x27 is the text, x26 its end (a number of bytes; made smaller for a while where the crate looks at a part), x28 is md_s.
// A position is the number of bytes before it, in the whole text. What isn't known sets MD_BAD, and then nothing is drawn.
#include "asm.h"
#include "layout.h"
#include "panel.h"

// a line's beginning: how far it has been read, where a tab counts from, columns of a tab that are left, below which place no rule can be, where it begins
#define LS_IX 0
#define LS_TAB 8
#define LS_REM 16
#define LS_HR 24
#define LS_BASE 32
#define LS_SIZE 40

// a node of the tree. Number 0 is no node
#define ND_CHILD 0
#define ND_NEXT 4
#define ND_START 8
#define ND_END 12
#define ND_BODY 16
#define ND_A 17
#define ND_B 18
#define ND_C 20
#define ND_D 24
#define ND_SIZE 32

// bodies: 1 to 6 have to be looked at by the second pass, up to 20 are inline, up to 23 may stand between a table and its texts
#define B_M_EMPH 1              // C: how many of the run from here on, A: can open, B: can close
#define B_M_CODE 2              // C: how many, A: behind a backslash
#define B_M_HTML 3
#define B_M_OPEN 4
#define B_M_CLOSE 5             // A: what stands before it may be a reference
#define B_M_IMAGE 6
#define B_EMPH 7
#define B_STRONG 8
#define B_STRIKE 9
#define B_CODE 10               // D, C: the text
#define B_LINK 11               // D, C: where to
#define B_IMAGE 12
#define B_FNREF 13
#define B_TASK 14               // A: checked
#define B_INHTML 15
#define B_SYNTH 16              // D, C: the text
#define B_HTML 17
#define B_TEXT 18               // A: behind a backslash
#define B_SOFT 19
#define B_HARD 20               // A: it was a backslash
#define B_THEAD 21
#define B_TROW 22
#define B_TCELL 23
#define B_TABLE 24              // C: columns, D: a byte for each: 0 none, 1 left, 2 center, 3 right
#define B_PARA 25
#define B_TIGHT 26
#define B_RULE 27
#define B_HEADING 28            // A: 1 to 6
#define B_CODEBLOCK 29
#define B_HTMLBLOCK 30
#define B_QUOTE 31
#define B_LIST 32               // A: tight, B: its sign, D: its first number
#define B_ITEM 33               // C: columns to its text
#define B_FNDEF 34

// md_s
#define MD_NODES 0              // each of these: where, how many, room for how many
#define MD_SPINE 24
#define MD_REFS 48              // 32 bytes: label, folded, and where to
#define MD_NOTES 72             // 16 bytes: label, folded
#define MD_CUR 96
#define MD_BEGIN 104            // begin_list_item and 1 more, or 0
#define MD_BLANK 112            // last_line_blank
#define MD_BAD 120
#define MD_MISSING 128          // cells that a table's rows didn't have
#define MD_BK_HAS 136           // what ended a line
#define MD_BK_START 144
#define MD_BK_END 152
#define MD_BK_BODY 160
#define MD_BK_A 168
#define MD_BK_C 176
#define MD_BK_D 184
#define MD_LABEL 192            // STR: the label that was read last
#define MD_DEST 208             // STR: where a link goes
#define MD_ENT 224              // STR: what an entity stands for
#define MD_LM_CH 240            // a list's marker
#define MD_LM_NR 248
#define MD_LM_IND 256
#define MD_LINKS 264            // 16 bytes: a node, and what it is
#define MD_LINKS_OFF 288
#define MD_CODES 296            // 16 bytes: how many, a node
#define MD_CODES_SEEN 320
#define MD_INL 328              // 40 bytes
#define MD_BOUNDS 448           // 9 numbers
#define MD_G_CDATA 520
#define MD_G_PROC 528
#define MD_G_DECL 536
#define MD_G_COMMENT 544
#define MD_LIMIT 552            // how many bytes of references may still be put in
#define MD_ENTS 560             // the names of characters, unpacked
#define MD_TITLE_N 568
#define EM_TXT 576              // what is drawn
#define EM_WIDTH 584
#define EM_SEGS 592             // something was drawn, if only an empty piece
#define EM_FLAGS 600
#define EM_STYLES 352           // vectors: a style with those below it; 16 bytes: numbered, its number; 16 bytes: columns of an item's marker, no paragraph yet
#define EM_LISTS 376
#define EM_ITEMS 400
#define EM_BUF 608              // TXT: a block of code, or a cell
#define EM_CELLS 424            // 16 bytes
#define EM_COLS 616
#define EM_ALIGN 624
#define EM_CODE_AT 632          // behind the last code within a line
#define MD_STATE 640

#define EF_LIST 1               // an item's columns come before the next text
#define EF_QUOTE 2
#define EF_BAR 4                // a quote's bar comes before the next text
#define EF_FIRST 8              // no paragraph in the quote yet
#define EF_CODE 16
#define EF_TABLE 32

// an element of the stack of delimiters
#define EL_START 0
#define EL_COUNT 8
#define EL_RUN 16
#define EL_C 24
#define EL_BOTH 32
#define EL_SIZE 40
BSS_SYM(md_s, MD_STATE, 4)

#define MODE_SCAN 0
#define MODE_ACTIVE 1
#define MODE_OFF 2

.macro MD_IN size
    stp x29, x30, [sp, #-\size]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
.endm
.macro MD_OUT size
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #\size
    ret
.endm
// one line's beginning from another, both on the stack
.macro LS_COPY to, from
    ldp x9, x10, [sp, #\from]
    stp x9, x10, [sp, #\to]
    ldp x9, x10, [sp, #(\from + 16)]
    stp x9, x10, [sp, #(\to + 16)]
    ldr x9, [sp, #(\from + 32)]
    str x9, [sp, #(\to + 32)]
.endm
.macro MD_NODE out, ix
    ldr \out, [x28, #MD_NODES]
    add \out, \out, \ix, lsl #5
.endm

RODATA
#include "fold_data.h"
.p2align 2
md_folds: FOLD_ROWS
.p2align 3
md_special:                             // \n \r ! & * <, and [ \ ] _ ` | ~
    .quad (1 << 10 | 1 << 13 | 1 << 33 | 1 << 38 | 1 << 42 | 1 << 60)
    .quad (1 << 27 | 1 << 28 | 1 << 29 | 1 << 31 | 1 << 32 | 1 << 60 | 1 << 62)
#include "md_data.h"
#include "entities_data.h"
TEXT_LIT md_l_spaces, "   "
TEXT_LIT md_l_pre, "pre"
TEXT_LIT md_l_style, "style"
TEXT_LIT md_l_script, "script"
TEXT_LIT md_l_textarea, "textarea"
TEXT_LIT md_e_pre, "</pre>"
TEXT_LIT md_e_style, "</style>"
TEXT_LIT md_e_script, "</script>"
TEXT_LIT md_e_textarea, "</textarea>"
TEXT_LIT md_e_comment, "-->"
TEXT_LIT md_e_question, "?>"
TEXT_LIT md_e_cdata, "]]>"
TEXT_LIT md_e_letter, ">"
TEXT_LIT md_l_cdata, "CDATA["
TEXT_LIT md_l_bang, "!"
TEXT_LIT md_l_backslash, "\\"
TEXT_LIT md_l_nl, "\n"
TEXT_LIT md_l_nl2, "\n\n"
TEXT_LIT md_l_tick, "`"
TEXT_LIT md_l_bar, "\342\224\202 "
TEXT_LIT md_l_rule, "\342\224\200"
TEXT_LIT md_l_bullet, "\342\200\242 "
TEXT_LIT md_l_dot, ". "
TEXT_LIT md_l_on, "\342\230\221 "
TEXT_LIT md_l_off, "\342\230\220 "
TEXT_LIT md_l_image, "\360\237\214\206 "
TEXT_LIT md_e_arrow, "->"
md_corners:                             // the lines of a table: left, between two, right
    .ascii "\342\224\214\342\224\254\342\224\220"
    .ascii "\342\224\234\342\224\274\342\224\244"
    .ascii "\342\224\224\342\224\264\342\224\230"
md_mail:                                // signs that an address may have before its @
    .asciz ".!#$%&'*+/=?^_`{|}~-"
TEXT

// ---- vectors and the tree ----

// md_grow(x0 = one of the vectors, x1 = bytes of one): room for one more
.p2align 2
md_grow:
    ldp x9, x10, [x0, #8]
    cmp x9, x10
    b.hs 1f
    ret
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    lsl x21, x10, #1
    cbnz x21, 2f
    mov x21, #256
2:  str x21, [x19, #16]
    mul x0, x21, x20
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    str x0, [x19]
    mul x10, x10, x20
    cbz x10, 4f
    mov x11, #0
3:  ldr x12, [x9, x11]
    str x12, [x0, x11]
    add x11, x11, #8
    cmp x11, x10
    b.lo 3b
4:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// md_new(x0 = start, x1 = end, x2 = body) -> x0 its number, x1 the node itself
.p2align 2
md_new:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x28, #MD_NODES
    mov x1, #ND_SIZE
    bl md_grow
    ldp x9, x0, [x28, #MD_NODES]
    add x10, x0, #1
    str x10, [x28, #(MD_NODES + 8)]
    add x1, x9, x0, lsl #5
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    str w19, [x1, #ND_START]
    str w20, [x1, #ND_END]
    strb w21, [x1, #ND_BODY]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// md_append: the same, behind the current node or as the first child, and it is the current one then
.p2align 2
md_append:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl md_new
    ldr x10, [x28, #MD_NODES]
    ldr x9, [x28, #MD_CUR]
    cbz x9, 1f
    add x11, x10, x9, lsl #5
    str w0, [x11, #ND_NEXT]
    b 2f
1:  ldr x12, [x28, #(MD_SPINE + 8)]
    cbz x12, 2f
    ldr x11, [x28, #MD_SPINE]
    sub x12, x12, #1
    ldr w12, [x11, x12, lsl #2]
    add x11, x10, x12, lsl #5
    str w0, [x11, #ND_CHILD]
2:  str x0, [x28, #MD_CUR]
    ldp x29, x30, [sp], #16
    ret

// md_text(x0 = start, x1 = end, x2 = behind a backslash): Tree::append_text
.p2align 2
md_text:
    cmp x1, x0
    b.ls 9f
    ldr x9, [x28, #MD_CUR]
    cbz x9, 1f
    MD_NODE x10, x9
    ldrb w11, [x10, #ND_BODY]
    cmp w11, #B_TEXT
    b.ne 1f
    ldr w11, [x10, #ND_END]
    cmp x11, x0
    b.ne 1f
    str w1, [x10, #ND_END]
9:  ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    mov x2, #B_TEXT
    bl md_append
    ldr x9, [sp, #16]
    strb w9, [x1, #ND_A]
    ldp x29, x30, [sp], #32
    ret

// md_push(): down into the current node
.p2align 2
md_push:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x28, #MD_SPINE
    mov x1, #4
    bl md_grow
    ldp x9, x10, [x28, #MD_SPINE]
    ldr x11, [x28, #MD_CUR]
    str w11, [x9, x10, lsl #2]
    add x10, x10, #1
    str x10, [x28, #(MD_SPINE + 8)]
    MD_NODE x9, x11
    ldr w9, [x9, #ND_CHILD]
    str x9, [x28, #MD_CUR]
    ldp x29, x30, [sp], #16
    ret

// md_up() -> the node that we are in, or 0
.p2align 2
md_up:
    ldp x9, x0, [x28, #MD_SPINE]
    cbz x0, 1f
    sub x0, x0, #1
    ldr w0, [x9, x0, lsl #2]
1:  ret

// md_pop0() -> the node that we were in, and it is the current one: Tree::pop
.p2align 2
md_pop0:
    ldp x9, x0, [x28, #MD_SPINE]
    cbz x0, 1f
    sub x0, x0, #1
    str x0, [x28, #(MD_SPINE + 8)]
    ldr w0, [x9, x0, lsl #2]
    str x0, [x28, #MD_CUR]
    ret
1:  mov x9, #1
    str x9, [x28, #MD_BAD]
    ret

// md_pop(x0 = where it ends): FirstPass::pop. The paragraphs of a tight list aren't paragraphs
.p2align 2
md_pop:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl md_pop0
    ldr x9, [x28, #MD_NODES]
    add x10, x9, x0, lsl #5
    str w19, [x10, #ND_END]
    ldrb w11, [x10, #ND_BODY]
    cmp w11, #B_LIST
    b.ne 9f
    ldrb w11, [x10, #ND_A]
    cbz w11, 9f
    ldr w10, [x10, #ND_CHILD]
1:  cbz w10, 5f
    add x10, x9, x10, lsl #5
    ldr w11, [x10, #ND_CHILD]
2:  cbz w11, 4f
    add x11, x9, x11, lsl #5
    ldrb w12, [x11, #ND_BODY]
    cmp w12, #B_PARA
    b.ne 3f
    mov w12, #B_TIGHT
    strb w12, [x11, #ND_BODY]
3:  ldr w11, [x11, #ND_NEXT]
    b 2b
4:  ldr w10, [x10, #ND_NEXT]
    b 1b
5:  str xzr, [x28, #MD_BEGIN]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// md_in_table() -> 1 if we are in a table: Tree::is_in_table
.p2align 2
md_in_table:
    ldp x9, x10, [x28, #MD_SPINE]
    ldr x11, [x28, #MD_NODES]
1:  cbz x10, 8f
    sub x10, x10, #1
    ldr w12, [x9, x10, lsl #2]
    add x12, x11, x12, lsl #5
    ldrb w12, [x12, #ND_BODY]
    cmp w12, #B_TABLE
    b.eq 7f
    sub w12, w12, #1
    cmp w12, #B_TCELL
    b.lo 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ---- scanners: scanners.rs ----

// ms_ws(x0 = at) -> behind spaces, tabs, \v and \f
.p2align 2
ms_ws:
1:  cmp x0, x26
    b.hs 2f
    ldrb w9, [x27, x0]
    cmp w9, #' '
    b.eq 3f
    cmp w9, #9
    b.eq 3f
    sub w9, w9, #11
    cmp w9, #2
    b.hs 2f
3:  add x0, x0, #1
    b 1b
2:  ret

// ms_ws_back(x0 = at, x1 = not before) -> how many such signs stand before it
.p2align 2
ms_ws_back:
    mov x2, x0
1:  cmp x0, x1
    b.ls 2f
    sub x9, x0, #1
    ldrb w10, [x27, x9]
    cmp w10, #' '
    b.eq 3f
    cmp w10, #9
    b.eq 3f
    sub w10, w10, #11
    cmp w10, #2
    b.hs 2f
3:  mov x0, x9
    b 1b
2:  sub x0, x2, x0
    ret

// ms_eol(x0 = at) -> how many bytes end the line there: 0 at the end of the text, 1 or 2, or -1
.p2align 2
ms_eol:
    cmp x0, x26
    b.hs 7f
    ldrb w9, [x27, x0]
    cmp w9, #10
    b.eq 8f
    cmp w9, #13
    b.ne 9f
    add x10, x0, #1
    cmp x10, x26
    b.hs 8f
    ldrb w9, [x27, x10]
    cmp w9, #10
    b.ne 8f
    mov x0, #2
    ret
7:  mov x0, #0
    ret
8:  mov x0, #1
    ret
9:  mov x0, #-1
    ret

// ms_blank(x0 = at) -> how many bytes to the next line if nothing but white space is there, or -1
.p2align 2
ms_blank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl ms_ws
    sub x20, x0, x19
    bl ms_eol
    tbnz x0, #63, 1f
    add x0, x0, x20
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ms_nextline(x0 = at) -> behind the next \n, or the end
.p2align 2
ms_nextline:
1:  cmp x0, x26
    b.hs 2f
    ldrb w9, [x27, x0]
    add x0, x0, #1
    cmp w9, #10
    b.ne 1b
2:  ret

// ms_repeat(x0 = at, x1 = a sign) -> how many of it stand there
.p2align 2
ms_repeat:
    mov x9, x0
1:  cmp x0, x26
    b.hs 2f
    ldrb w10, [x27, x0]
    cmp w10, w1
    b.ne 2f
    add x0, x0, #1
    b 1b
2:  sub x0, x0, x9
    ret

// ms_new(x0 = LS *, x1 = at)
.p2align 2
ms_new:
    stp x1, x1, [x0, #LS_IX]
    stp xzr, xzr, [x0, #LS_REM]
    str x1, [x0, #LS_BASE]
    ret

// ms_space(x0 = LS *, x1 = columns) -> how many of them aren't there
.p2align 2
ms_space:
    ldp x9, x10, [x0, #LS_IX]
    ldr x11, [x0, #LS_REM]
    cmp x11, x1
    csel x12, x11, x1, lo
    sub x11, x11, x12
    sub x1, x1, x12
1:  cbz x1, 3f
    cmp x9, x26
    b.hs 3f
    ldrb w12, [x27, x9]
    cmp w12, #' '
    b.ne 2f
    add x9, x9, #1
    sub x1, x1, #1
    b 1b
2:  cmp w12, #9
    b.ne 3f
    sub x13, x9, x10
    and x13, x13, #3
    mov x14, #4
    sub x13, x14, x13
    add x9, x9, #1
    mov x10, x9
    cmp x13, x1
    csel x14, x13, x1, lo
    sub x1, x1, x14
    sub x11, x13, x14
    b 1b
3:  stp x9, x10, [x0, #LS_IX]
    str x11, [x0, #LS_REM]
    mov x0, x1
    ret

// ms_upto(x0 = LS *, x1 = columns) -> how many of them are there
.p2align 2
ms_upto:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x1, [sp, #16]
    bl ms_space
    ldr x9, [sp, #16]
    sub x0, x9, x0
    ldp x29, x30, [sp], #32
    ret

// ms_all_space(x0 = LS *): behind all spaces and tabs
.p2align 2
ms_all_space:
    str xzr, [x0, #LS_REM]
    ldr x9, [x0, #LS_IX]
1:  cmp x9, x26
    b.hs 2f
    ldrb w10, [x27, x9]
    cmp w10, #' '
    b.eq 3f
    cmp w10, #9
    b.ne 2f
3:  add x9, x9, #1
    b 1b
2:  str x9, [x0, #LS_IX]
    ret

// ms_at_eol(x0 = LS *) -> 1 or 0
.p2align 2
ms_at_eol:
    ldr x9, [x0, #LS_IX]
    cmp x9, x26
    b.hs 1f
    ldrb w9, [x27, x9]
    cmp w9, #10
    b.eq 1f
    cmp w9, #13
    b.eq 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// ms_quote(x0 = LS *) -> 1 behind a > and a space, or 0
.p2align 2
ms_quote:
    ldr x9, [x0, #LS_IX]
    cmp x9, x26
    b.hs 1f
    ldrb w10, [x27, x9]
    cmp w10, #'>'
    b.ne 1f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x9, x9, #1
    str x9, [x0, #LS_IX]
    mov x1, #1
    bl ms_space
    mov x0, #1
    ldp x29, x30, [sp], #16
    ret
1:  mov x0, #0
    ret

// ms_containers(x0 = LS *) -> how many of the nodes that we are in go on in this line: scan_containers
#define CO_SAVE 72
.p2align 2
ms_containers:
    MD_IN 112
    mov x19, x0
    ldp x20, x21, [x28, #MD_SPINE]
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    ldr w9, [x20, x22, lsl #2]
    MD_NODE x23, x9
    ldrb w9, [x23, #ND_BODY]
    cmp w9, #B_QUOTE
    b.eq 2f
    mov x1, #4
    cmp w9, #B_FNDEF
    b.eq 3f
    ldr w1, [x23, #ND_C]
    cmp w9, #B_ITEM
    b.eq 3f
    b 7f
2:  bl ms_save
    mov x0, x19
    mov x1, #3
    bl ms_space
    mov x0, x19
    bl ms_quote
    cbnz x0, 7f
    b 8f
3:  mov x24, x1
    bl ms_save
    mov x0, x19
    mov x1, x24
    bl ms_space
    cbz x0, 7f
    mov x0, x19
    bl ms_at_eol
    cbz x0, 8f
7:  add x22, x22, #1
    b 1b
8:  ldp x9, x10, [sp, #CO_SAVE]     // as it was before this one
    stp x9, x10, [x19]
    ldp x9, x10, [sp, #(CO_SAVE + 16)]
    stp x9, x10, [x19, #16]
9:  mov x0, x22
    MD_OUT 112
ms_save:                                // LS_BASE never changes
    ldp x9, x10, [x19]
    stp x9, x10, [x29, #CO_SAVE]
    ldp x9, x10, [x19, #16]
    stp x9, x10, [x29, #(CO_SAVE + 16)]
    ret

// ms_skip(x0 = at) -> behind what the containers have at the beginning of a line: skip_container_prefixes
.p2align 2
ms_skip:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    mov x1, x0
    add x0, sp, #16
    bl ms_new
    add x0, sp, #16
    bl ms_containers
    ldr x0, [sp, #(16 + LS_IX)]
    ldp x29, x30, [sp], #64
    ret

// ms_hrule(x0 = at) -> how long the rule there is, or -1, and x1 then the place in it that can't be in one
.p2align 2
ms_hrule:
    sub x9, x26, x0
    mov x11, #0                     // signs
    mov x12, #0                     // bytes
    cmp x9, #3
    b.lt 8f
    ldrb w10, [x27, x0]
    cmp w10, #'*'
    b.eq 1f
    cmp w10, #'-'
    b.eq 1f
    cmp w10, #'_'
    b.ne 8f
1:  cmp x12, x9
    b.hs 5f
    add x13, x0, x12
    ldrb w14, [x27, x13]
    cmp w14, #10
    b.eq 4f
    cmp w14, #13
    b.eq 3f
    cmp w14, w10
    b.ne 2f
    add x11, x11, #1
    add x12, x12, #1
    b 1b
2:  cmp w14, #' '
    b.eq 22f
    cmp w14, #9
    b.ne 8f
22: add x12, x12, #1
    b 1b
3:  add x12, x12, #1
    cmp x12, x9
    b.hs 5f
    add x13, x0, x12
    ldrb w14, [x27, x13]
    cmp w14, #10
    b.ne 5f
4:  add x12, x12, #1
5:  cmp x11, #3
    b.lo 8f
    mov x0, x12
    mov x1, #0
    ret
8:  mov x0, #-1
    mov x1, x12
    ret

// ms_atx(x0 = at) -> the level of the heading that begins there, or 0
.p2align 2
ms_atx:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #'#'
    bl ms_repeat
    sub x9, x0, #1
    cmp x9, #6
    b.hs 8f
    add x9, x19, x0
    cmp x9, x26
    b.hs 9f
    ldrb w9, [x27, x9]
    cmp w9, #' '
    b.eq 9f
    sub w9, w9, #9
    cmp w9, #5
    b.lo 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ms_setext(x0 = at) -> how long the line below a heading is, or 0; x1 = its level
.p2align 2
ms_setext:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    cmp x0, x26
    b.hs 8f
    ldrb w1, [x27, x0]
    mov x20, #1
    cmp w1, #'='
    b.eq 1f
    mov x20, #2
    cmp w1, #'-'
    b.ne 8f
1:  bl ms_repeat
    mov x21, x0
    add x0, x19, x0
    bl ms_blank
    tbnz x0, #63, 8f
    add x0, x0, x21
    mov x1, x20
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ms_fence(x0 = at) -> how many signs open a block of code there, or 0; x1 = the sign
.p2align 2
ms_fence:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    cmp x0, x26
    b.hs 8f
    ldrb w20, [x27, x0]
    cmp w20, #'`'
    b.eq 1f
    cmp w20, #'~'
    b.ne 8f
1:  mov x1, x20
    bl ms_repeat
    cmp x0, #3
    b.lo 8f
    mov x21, x0
    cmp w20, #'`'
    b.ne 7f
    add x19, x19, x0
2:  cmp x19, x26
    b.hs 7f
    ldrb w9, [x27, x19]
    cmp w9, #10
    b.eq 7f
    cmp w9, #'`'
    b.eq 8f
    add x19, x19, #1
    b 2b
7:  mov x0, x21
    mov x1, x20
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ms_indent(x0 = at, x1 = most columns) -> x0 bytes, x1 columns: calc_indent. The last byte of the text counts as not read, whatever it is
.p2align 2
ms_indent:
    mov x9, #0
    mov x10, #0
    mov x11, #0
1:  add x12, x0, x11
    cmp x12, x26
    b.hs 9f
    mov x10, x11
    ldrb w13, [x27, x12]
    cmp w13, #' '
    b.ne 2f
    add x9, x9, #1
    cmp x9, x1
    b.eq 9f
    b 3f
2:  cmp w13, #9
    b.ne 9f
    and x13, x9, #3
    sub x13, x9, x13
    add x13, x13, #4
    cmp x13, x1
    b.hi 9f
    mov x9, x13
3:  add x11, x11, #1
    b 1b
9:  mov x0, x10
    mov x1, x9
    ret

// ms_listitem(x0 = at) -> x0 1 if an item begins there, x1 = where its text does, x2 = its sign, x3 = its number: scan_listitem
.p2align 2
ms_listitem:
    MD_IN 80
    mov x19, x0
    mov x21, #0                     // the number
    cmp x0, x26
    b.hs 8f
    ldrb w20, [x27, x0]             // the sign
    add x22, x0, #1                 // behind the marker
    cmp w20, #'-'
    b.eq 3f
    cmp w20, #'+'
    b.eq 3f
    cmp w20, #'*'
    b.eq 3f
    mov x9, x0
    add x10, x0, #9
1:  cmp x9, x26
    b.hs 8f
    ldrb w20, [x27, x9]
    cmp x9, x10
    b.hs 2f
    sub w11, w20, #'0'
    cmp w11, #10
    b.hs 2f
    mov x12, #10
    madd x21, x21, x12, x11
    add x9, x9, #1
    b 1b
2:  cmp x9, x19
    b.eq 8f
    add x22, x9, #1
    cmp w20, #'.'
    b.eq 3f
    cmp w20, #')'
    b.ne 8f
3:  mov x0, x22
    mov x1, #5
    bl ms_indent
    mov x23, x0
    cbnz x1, 4f
    mov x0, x22
    bl ms_eol
    tbnz x0, #63, 8f
    b 5f
4:  cmp x1, #4
    b.ls 5f
    mov x23, #1
5:  mov x0, x22
    bl ms_blank
    tbnz x0, #63, 6f
    mov x23, #0
6:  add x1, x22, x23
    mov x2, x20
    mov x3, x21
    mov x0, #1
    b 9f
8:  mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
9:  MD_OUT 80

// ms_marker(x0 = LS *, x1 = columns before it) -> 1 behind an item's marker, with MD_LM_*, or 0: scan_list_marker_with_indent
#define MK_LS 72
#define MK_SAVE 112
.p2align 2
ms_marker:
    MD_IN 160
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #MK_LS]
    ldp x9, x10, [x19, #16]
    stp x9, x10, [sp, #(MK_LS + 16)]
    ldr x21, [x19, #LS_IX]
    cmp x21, x26
    b.hs 8f
    ldrb w22, [x27, x21]
    cmp w22, #'-'
    b.eq 1f
    cmp w22, #'+'
    b.eq 1f
    cmp w22, #'*'
    b.ne 3f
1:  ldr x9, [x19, #LS_BASE]
    sub x9, x21, x9
    ldr x10, [x19, #LS_HR]
    cmp x9, x10
    b.lo 2f
    mov x0, x21
    bl ms_hrule
    tbz x0, #63, 8f                 // it is a rule
    str x1, [x19, #LS_HR]
2:  add x9, x21, #1
    str x9, [x19, #LS_IX]
    mov x23, #0                     // its number
    add x24, x20, #2                // columns
    b 6f
3:  sub w9, w22, #'0'
    cmp w9, #10
    b.hs 8f
    mov x23, x9
    add x24, x21, #1
4:  cmp x24, x26
    b.hs 8f
    sub x9, x24, x21
    cmp x9, #10
    b.hs 8f
    ldrb w22, [x27, x24]
    add x24, x24, #1
    sub w9, w22, #'0'
    cmp w9, #10
    b.hs 5f
    mov x10, #10
    madd x23, x23, x10, x9
    b 4b
5:  cmp w22, #')'
    b.eq 55f
    cmp w22, #'.'
    b.ne 8f
55: str x24, [x19, #LS_IX]
    sub x24, x24, x21
    add x24, x24, x20
    add x24, x24, #1
6:  mov x0, x19
    mov x1, #1
    bl ms_space
    cbz x0, 7f
    mov x0, x19
    bl ms_at_eol
    cbz x0, 8f
7:  ldr x0, [x19, #LS_IX]           // finish_list_marker
    bl ms_blank
    tbz x0, #63, 77f
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #MK_SAVE]
    ldp x9, x10, [x19, #16]
    stp x9, x10, [sp, #(MK_SAVE + 16)]
    mov x0, x19
    mov x1, #4
    bl ms_upto
    cmp x0, #4
    b.hs 76f
    add x24, x24, x0
    b 77f
76: ldp x9, x10, [sp, #MK_SAVE]
    stp x9, x10, [x19]
    ldp x9, x10, [sp, #(MK_SAVE + 16)]
    stp x9, x10, [x19, #16]
77: str x22, [x28, #MD_LM_CH]
    str x23, [x28, #MD_LM_NR]
    str x24, [x28, #MD_LM_IND]
    mov x0, #1
    b 9f
8:  ldp x9, x10, [sp, #MK_LS]
    stp x9, x10, [x19]
    ldp x9, x10, [sp, #(MK_LS + 16)]
    stp x9, x10, [x19, #16]
    mov x0, #0
9:  MD_OUT 160

// ms_task(x0 = LS *) -> 0 or 1 behind [ ] or [x], or -1
.p2align 2
ms_task:
    MD_IN 112
    mov x19, x0
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #72]
    ldp x9, x10, [x19, #16]
    stp x9, x10, [sp, #88]
    mov x1, #3
    bl ms_upto
    ldr x9, [x19, #LS_IX]
    add x10, x9, #3                 // one more sign has to be there
    cmp x10, x26
    b.hs 8f
    ldrb w11, [x27, x9]
    cmp w11, #'['
    b.ne 8f
    add x9, x9, #1
    ldrb w11, [x27, x9]
    mov x20, #1
    orr w12, w11, #0x20
    cmp w12, #'x'
    b.eq 2f
    mov x20, #0
    cmp w11, #' '
    b.eq 2f
    cmp w11, #9
    b.eq 2f
    sub w11, w11, #11
    cmp w11, #2
    b.hs 8f
2:  add x9, x9, #1
    ldrb w11, [x27, x9]
    cmp w11, #']'
    b.ne 8f
    add x9, x9, #1
    str x9, [x19, #LS_IX]
    ldrb w11, [x27, x9]
    cmp w11, #' '
    b.eq 3f
    sub w11, w11, #9
    cmp w11, #5
    b.hs 8f
3:  mov x0, x20
    b 9f
8:  ldp x9, x10, [sp, #72]
    stp x9, x10, [x19]
    ldp x9, x10, [sp, #88]
    stp x9, x10, [x19, #16]
    mov x0, #-1
9:  MD_OUT 112

// ms_table_head(x0 = at, x1 = bytes for the columns' alignments, or 0) -> x0 how long the line below a table's head is, or 0; x1 = its columns
.p2align 2
ms_table_head:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    cmp x0, x26
    b.hs 8f
    mov x1, #4
    bl ms_indent
    cmp x1, #3
    b.hi 8f
    add x21, x19, x0                // at
    mov x22, #0                     // columns
    mov x23, #0                     // this one's: 1 left, 2 center, 3 right
    mov x24, #1                     // 1: it begins, 2: a | was there, 4: a -, 8: a - in this one
    ldrb w9, [x27, x21]
    cmp w9, #'|'
    b.ne 1f
    add x21, x21, #1
    orr x24, x24, #2
1:  cmp x21, x26
    b.hs 6f
    mov x0, x21
    bl ms_eol
    tbnz x0, #63, 2f
    add x21, x21, x0
    b 6f
2:  ldrb w9, [x27, x21]
    add x21, x21, #1
    cmp w9, #' '
    b.eq 1b
    cmp w9, #'-'
    b.eq 4f
    cmp w9, #':'
    b.eq 3f
    cmp w9, #'|'
    b.ne 8f
    orr x24, x24, #3
    cbz x20, 25f
    strb w23, [x20, x22]
25: add x22, x22, #1
    mov x23, #0
    tbz x24, #3, 8f
    and x24, x24, #7
    b 1b
3:  tbz x24, #0, 35f
    and x24, x24, #14
    cbnz x23, 1b
    mov x23, #1
    b 1b
35: cmp x23, #1
    b.hi 1b
    mov x9, #2
    mov x10, #3
    csel x23, x9, x10, eq
    b 1b
4:  and x24, x24, #14
    orr x24, x24, #12
    b 1b
6:  tbnz x24, #0, 65f
    cbz x20, 64f
    strb w23, [x20, x22]
64: add x22, x22, #1
65: and x9, x24, #6
    cmp x9, #6
    b.ne 8f
    sub x0, x21, x19
    mov x1, x22
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  MD_OUT 80

// ms_same(x0 = at, x1 = small letters, x2 = how many) -> 1 if they stand there, in small or capital letters
.p2align 2
ms_same:
    add x9, x0, x2
    cmp x9, x26
    b.hi 8f
    add x9, x27, x0
1:  cbz x2, 7f
    ldrb w10, [x9], #1
    ldrb w11, [x1], #1
    orr w10, w10, #0x20
    sub x2, x2, #1
    cmp w10, w11
    b.eq 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ms_begins(x0 = at, x1 = a text, x2 = its length) -> 1 if exactly that stands there
.p2align 2
ms_begins:
    add x9, x0, x2
    cmp x9, x26
    b.hi 8f
    add x9, x27, x0
1:  cbz x2, 7f
    ldrb w10, [x9], #1
    ldrb w11, [x1], #1
    sub x2, x2, #1
    cmp w10, w11
    b.eq 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ms_letters(x0 = a byte) -> 1 a letter, 2 a digit, 0 neither, in ASCII
.p2align 2
ms_letters:
    orr w9, w0, #0x20
    sub w9, w9, #'a'
    cmp w9, #26
    b.lo 1f
    sub w9, w0, #'0'
    cmp w9, #10
    b.lo 2f
    mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  mov x0, #2
    ret

// ms_html_end(x0 = behind a <) -> what ends the block of HTML that begins there, x1 its length, or 0: get_html_end_tag
.p2align 2
ms_html_end:
    MD_IN 80
    mov x19, x0
.macro MD_TAG begin, end, n, m
    mov x0, x19
    ADDR x1, \begin
    mov x2, #\n
    bl ms_same
    cbz x0, 1f
    ADDR x20, \end
    mov x21, #\m
    add x9, x19, #\n
    cmp x9, x26
    b.hs 7f
    ldrb w9, [x27, x9]
    cmp w9, #'>'
    b.eq 7f
    cmp w9, #' '
    b.eq 7f
    sub w9, w9, #9
    cmp w9, #5
    b.lo 7f
1:
.endm
    MD_TAG md_l_pre, md_e_pre, 3, 6
    MD_TAG md_l_style, md_e_style, 5, 8
    MD_TAG md_l_script, md_e_script, 6, 9
    MD_TAG md_l_textarea, md_e_textarea, 8, 11
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    ADDR x20, md_e_question
    mov x21, #md_e_question_len
    cmp w9, #'?'
    b.eq 7f
    cmp w9, #'!'
    b.ne 8f
    add x10, x19, #1
    cmp x10, x26
    b.hs 8f
    ldrb w0, [x27, x10]
    ADDR x20, md_e_letter
    mov x21, #md_e_letter_len
    bl ms_letters
    cmp x0, #1
    b.eq 7f
    ldrb w9, [x27, x10]
    cmp w9, #'['
    b.eq 5f
    cmp w9, #'-'
    b.ne 8f
    add x10, x10, #1
    cmp x10, x26
    b.hs 8f
    ldrb w9, [x27, x10]
    ADDR x20, md_e_comment
    mov x21, #md_e_comment_len
    cmp w9, #'-'
    b.eq 7f
    b 8f
5:  add x0, x10, #1
    ADDR x1, md_l_cdata
    mov x2, #md_l_cdata_len
    ADDR x20, md_e_cdata
    mov x21, #md_e_cdata_len
    bl ms_begins
    cbz x0, 8f
7:  mov x0, x20
    mov x1, x21
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  MD_OUT 80

// ms_html6(x0 = behind a <) -> 1 if one of HTML's blocks begins or ends there: starts_html_block_type_6
.p2align 2
ms_html6:
    MD_IN 80
    mov x19, x0
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #'/'
    b.ne 1f
    add x19, x19, #1
1:  mov x20, x19
2:  cmp x20, x26
    b.hs 3f
    ldrb w0, [x27, x20]
    bl ms_letters
    cbz x0, 3f
    add x20, x20, #1
    b 2b
3:  sub x21, x20, x19
    ADDR x22, md_tags
4:  ldrb w23, [x22], #1
    cbz w23, 8f
    cmp x23, x21
    b.ne 5f
    mov x0, x19
    mov x1, x22
    mov x2, x23
    bl ms_same
    cbnz x0, 6f
5:  add x22, x22, x23
    b 4b
6:  cmp x20, x26
    b.hs 7f
    ldrb w9, [x27, x20]
    cmp w9, #' '
    b.eq 7f
    cmp w9, #'>'
    b.eq 7f
    cmp w9, #9
    b.eq 7f
    cmp w9, #10
    b.eq 7f
    cmp w9, #13
    b.eq 7f
    cmp w9, #'/'
    b.ne 8f
    add x20, x20, #1
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #'>'
    b.ne 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  MD_OUT 80

// ms_ws_nl(x0 = at, x1 = lines may end) -> behind all white space, or -1
.p2align 2
ms_ws_nl:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cmp x19, x26
    b.hs 7f
    ldrb w9, [x27, x19]
    cmp w9, #' '
    b.eq 2f
    sub w9, w9, #9
    cmp w9, #5
    b.hs 7f
2:  mov x0, x19
    bl ms_eol
    tbnz x0, #63, 3f
    cbz x20, 8f
    add x0, x19, x0
    bl ms_skip
    mov x19, x0
    b 1b
3:  add x19, x19, #1
    b 1b
7:  mov x0, x19
    b 9f
8:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ms_attribute(x0 = at, x1 = lines may end) -> behind an attribute of a tag, or -1
.p2align 2
ms_attribute:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    cmp x19, x26
    b.hs 8f
    ldrb w0, [x27, x19]
    cmp w0, #'_'
    b.eq 1f
    cmp w0, #':'
    b.eq 1f
    bl ms_letters
    cmp x0, #1
    b.ne 8f
1:  add x19, x19, #1
    cmp x19, x26
    b.hs 2f
    ldrb w0, [x27, x19]
    cmp w0, #'_'
    b.eq 1b
    cmp w0, #'.'
    b.eq 1b
    cmp w0, #':'
    b.eq 1b
    cmp w0, #'-'
    b.eq 1b
    bl ms_letters
    cbnz x0, 1b
2:  mov x0, x19
    mov x1, x20
    bl ms_ws_nl
    tbnz x0, #63, 8f
    cmp x0, x26
    b.hs 7f
    ldrb w9, [x27, x0]
    cmp w9, #'='
    b.ne 7f
    add x0, x0, #1
    mov x1, x20
    bl ms_ws_nl
    tbnz x0, #63, 8f
    mov x19, x0
    cmp x19, x26
    b.hs 8f
    ldrb w21, [x27, x19]
    cmp w21, #'"'
    b.eq 4f
    cmp w21, #'\''
    b.eq 4f
    mov x22, x19
3:  cmp x19, x26                    // a value without quotes
    b.hs 35f
    ldrb w9, [x27, x19]
    cmp w9, #'\''
    b.eq 35f
    cmp w9, #'"'
    b.eq 35f
    cmp w9, #' '
    b.eq 35f
    cmp w9, #'='
    b.eq 35f
    cmp w9, #'>'
    b.eq 35f
    cmp w9, #'<'
    b.eq 35f
    cmp w9, #'`'
    b.eq 35f
    cmp w9, #10
    b.eq 35f
    cmp w9, #13
    b.eq 35f
    add x19, x19, #1
    b 3b
35: cmp x19, x22
    b.eq 8f
    b 7f
4:  add x19, x19, #1
5:  cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, w21
    b.eq 6f
    mov x0, x19
    bl ms_eol
    tbnz x0, #63, 4b
    cbz x20, 8f
    add x0, x19, x0
    bl ms_skip
    mov x19, x0
    b 5b
6:  add x19, x19, #1
7:  mov x0, x19
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80

// ms_tag(x0 = at a <, x1 = lines may end in it) -> behind a tag, or -1: scan_html_block_inner
.p2align 2
ms_tag:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    add x19, x19, #1
    mov x21, #0                     // it closes
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #'/'
    b.ne 1f
    mov x21, #1
    add x19, x19, #1
1:  mov x22, x19
2:  cmp x19, x26
    b.hs 3f
    ldrb w0, [x27, x19]
    bl ms_letters
    cmp x0, #1
    b.ne 3f
    add x19, x19, #1
    b 2b
3:  cmp x19, x22
    b.eq 8f
4:  cmp x19, x26
    b.hs 5f
    ldrb w0, [x27, x19]
    cmp w0, #'-'
    b.eq 45f
    bl ms_letters
    cbz x0, 5f
45: add x19, x19, #1
    b 4b
5:  cbnz x21, 7f
    mov x22, x19                    // where this attribute's white space begins
6:  mov x0, x19
    bl ms_ws
    mov x19, x0
    bl ms_eol
    tbnz x0, #63, 65f
    cbz x0, 8f
    cbz x20, 8f
    add x0, x19, x0
    bl ms_skip
    mov x19, x0
    b 6b
65: ldrb w9, [x27, x19]
    cmp w9, #'/'
    b.eq 7f
    cmp w9, #'>'
    b.eq 7f
    cmp x19, x22
    b.eq 8f
    mov x0, x19
    mov x1, x20
    bl ms_attribute
    tbnz x0, #63, 8f
    mov x19, x0
    b 5b
7:  mov x0, x19
    bl ms_ws
    mov x19, x0
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cbnz x21, 75f
    cmp w9, #'/'
    b.ne 75f
    add x19, x19, #1
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
75: cmp w9, #'>'
    b.ne 8f
    add x0, x19, #1
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80

// ms_punct(x0 = a character's number) -> 1 if it is punctuation or a symbol: puncttable.rs
.p2align 2
ms_punct:
    cmp x0, #128
    b.hs 2f
    sub w9, w0, #33                 // all signs of ASCII that are neither letters nor digits
    cmp w9, #94
    b.hs 8f
    sub w9, w0, #'0'
    cmp w9, #10
    b.lo 8f
    orr w9, w0, #0x20
    sub w9, w9, #'a'
    cmp w9, #26
    b.lo 8f
7:  mov x0, #1
    ret
2:  mov x9, #0xfbca
    movk x9, #1, lsl #16
    cmp x0, x9
    b.hi 8f
    lsr x9, x0, #4
    ADDR x10, md_punct_at
    mov x11, #0
    mov x12, #MD_NPUNCT
3:  cmp x11, x12
    b.hs 8f
    add x13, x11, x12
    lsr x13, x13, #1
    ldrh w14, [x10, x13, lsl #1]
    cmp x14, x9
    b.eq 5f
    b.hi 4f
    add x11, x13, #1
    b 3b
4:  mov x12, x13
    b 3b
5:  ADDR x10, md_punct_of
    ldrh w14, [x10, x13, lsl #1]
    and x9, x0, #15
    lsr x14, x14, x9
    tbnz x14, #0, 7b
8:  mov x0, #0
    ret

// ms_sign(x0 = a byte) -> 1 if it is one of ASCII's 32 signs
.p2align 2
ms_sign:
    cmp x0, #128
    b.lo ms_punct
    mov x0, #0
    ret

// ms_white(x0 = a character's number) -> 1 if it is white space for Unicode
.p2align 2
ms_white:
    cmp x0, #' '
    b.eq 7f
    sub x9, x0, #9
    cmp x9, #5
    b.lo 7f
    cmp x0, #128
    b.lo 8f
    cmp x0, #0x85
    b.eq 7f
    cmp x0, #0xa0
    b.eq 7f
    mov x9, #0x1680
    cmp x0, x9
    b.eq 7f
    mov x9, #0x2000
    sub x9, x0, x9
    cmp x9, #11
    b.lo 7f
    cmp x9, #0x28
    b.eq 7f
    cmp x9, #0x29
    b.eq 7f
    cmp x9, #0x2f
    b.eq 7f
    cmp x9, #0x5f
    b.eq 7f
    mov x9, #0x3000
    cmp x0, x9
    b.eq 7f
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ms_char(x0 = at) -> the character there. The text is UTF-8
.p2align 2
ms_char:
    add x9, x27, x0
    ldrb w0, [x9]
    cmp w0, #0x80
    b.lo 1f
    ldrb w10, [x9, #1]
    and w10, w10, #63
    cmp w0, #0xe0
    b.hs 2f
    and w0, w0, #31
    lsl w0, w0, #6
    orr w0, w0, w10
1:  ret
2:  ldrb w11, [x9, #2]
    and w11, w11, #63
    lsl w10, w10, #6
    orr w10, w10, w11
    cmp w0, #0xf0
    b.hs 3f
    and w0, w0, #15
    lsl w0, w0, #12
    orr w0, w0, w10
    ret
3:  ldrb w11, [x9, #3]
    and w11, w11, #63
    lsl w10, w10, #6
    orr w10, w10, w11
    and w0, w0, #7
    lsl w0, w0, #18
    orr w0, w0, w10
    ret

// ms_char_before(x0 = at) -> the character before it
.p2align 2
ms_char_before:
1:  sub x0, x0, #1
    ldrb w9, [x27, x0]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 1b
    b ms_char

// ms_entity(x0 = at an &) -> how long the entity there is, with MD_ENT, or 0: scan_entity
.p2align 2
ms_entity:
    MD_IN 80
    mov x19, x0
    add x20, x0, #1                 // at
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #'#'
    b.ne 5f
    add x20, x20, #1
    cmp x20, x26
    b.hs 8f
    mov x21, #0                     // the number
    mov x22, #7                     // most digits
    mov x23, #10
    ldrb w9, [x27, x20]
    orr w9, w9, #0x20
    cmp w9, #'x'
    b.ne 1f
    add x20, x20, #1
    mov x22, #6
    mov x23, #16
1:  mov x24, x20
2:  cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cbz x22, 4f
    sub w10, w9, #'0'
    cmp w10, #10
    b.lo 3f
    cmp x23, #16
    b.ne 4f
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #6
    b.hs 4f
    add w10, w10, #10
3:  madd x21, x21, x23, x10
    add x20, x20, #1
    sub x22, x22, #1
    b 2b
4:  cmp x20, x24
    b.eq 8f
    cmp w9, #';'
    b.ne 8f
    mov x0, #16
    bl SYM(arena_alloc)
    str x0, [x28, #MD_ENT]
    mov x9, #0xfffd
    cmp x21, #0
    csel x21, x9, x21, eq
    lsr x10, x21, #11               // half of a pair
    cmp x10, #27
    csel x21, x9, x21, eq
    lsr x10, x21, #16
    cmp x10, #16
    csel x21, x9, x21, hi
    cmp x21, #128
    b.hs 41f
    strb w21, [x0]
    mov x9, #1
    b 44f
41: mov x9, #0x800
    cmp x21, x9
    b.hs 42f
    lsr w10, w21, #6
    orr w10, w10, #0xc0
    strb w10, [x0]
    and w10, w21, #63
    orr w10, w10, #0x80
    strb w10, [x0, #1]
    mov x9, #2
    b 44f
42: lsr w10, w21, #6
    and w10, w10, #63
    orr w10, w10, #0x80
    and w11, w21, #63
    orr w11, w11, #0x80
    lsr w12, w21, #12
    lsr x9, x21, #16
    cbnz x9, 43f
    orr w12, w12, #0xe0
    strb w12, [x0]
    strb w10, [x0, #1]
    strb w11, [x0, #2]
    mov x9, #3
    b 44f
43: and w12, w12, #63
    orr w12, w12, #0x80
    lsr w13, w21, #18
    orr w13, w13, #0xf0
    strb w13, [x0]
    strb w12, [x0, #1]
    strb w10, [x0, #2]
    strb w11, [x0, #3]
    mov x9, #4
44: str x9, [x28, #(MD_ENT + 8)]
    b 7f
5:  cmp x20, x26                    // a name
    b.hs 8f
    ldrb w0, [x27, x20]
    mov w10, w0
    bl ms_letters
    cbz x0, 55f
    add x20, x20, #1
    b 5b
55: cmp w10, #';'
    b.ne 8f
    add x21, x19, #1
    sub x22, x20, x21               // the name's length
    cbz x22, 8f
    ldr x23, [x28, #MD_ENTS]
    cbnz x23, 56f
    ADDR x9, entities_off
    ldr w0, [x9, #4]
    add x0, x0, #64
    bl SYM(arena_alloc)
    mov x23, x0
    str x0, [x28, #MD_ENTS]
    mov x1, x0
    ADDR x0, entities_packed
    ADDR x9, entities_off
    ldr w2, [x9, #4]
    bl SYM(unpack)
56: ADDR x9, entities_off
    ldr w24, [x9, #4]
    add x24, x24, x23               // its end
    add x21, x27, x21
57: cmp x23, x24
    b.hs 8f
    mov x9, #0
58: ldrb w10, [x23, x9]             // name, tab, text, \n
    cmp x9, x22
    b.eq 59f
    ldrb w11, [x21, x9]
    cmp w10, w11
    b.ne 60f
    add x9, x9, #1
    b 58b
59: cmp w10, #9
    b.eq 62f
60: ldrb w10, [x23], #1             // the next line
    cmp w10, #10
    b.ne 60b
    b 57b
62: add x23, x23, x22
    add x23, x23, #1
    mov x9, #0
63: ldrb w10, [x23, x9]
    cmp w10, #10
    b.eq 64f
    add x9, x9, #1
    b 63b
64: stp x23, x9, [x28, #MD_ENT]
    cmp x9, #2                      // \n and \t are written with a backslash
    b.ne 7f
    ldrb w10, [x23]
    cmp w10, #'\\'
    b.ne 7f
    ldrb w10, [x23, #1]
    mov w11, #10
    mov w12, #9
    cmp w10, #'n'
    csel w21, w11, w12, eq
    mov x0, #16
    bl SYM(arena_alloc)
    strb w21, [x0]
    mov x9, #1
    stp x0, x9, [x28, #MD_ENT]
7:  add x0, x20, #1
    sub x0, x0, x19
    b 9f
8:  mov x0, #0
9:  MD_OUT 80

// md_unescape(x0 = start, x1 = end of a part of the text) -> MD_DEST: what it stands for: unescape
.p2align 2
md_unescape:
    MD_IN 80
    str x26, [sp, #72]
    mov x19, x0
    mov x26, x1
    sub x0, x1, x0
    lsl x0, x0, #1
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x20, x0
    str x0, [x28, #MD_DEST]
    bl md_in_table
    mov x21, x0
1:  cmp x19, x26
    b.hs 9f
    ldrb w22, [x27, x19]
    cmp w22, #'\\'
    b.eq 2f
    cmp w22, #'&'
    b.eq 4f
    add x19, x19, #1
    cmp w22, #13
    b.eq 1b
    strb w22, [x20], #1
    b 1b
2:  add x9, x19, #1
    cmp x9, x26
    b.hs 3f
    ldrb w0, [x27, x9]
    cbz x21, 25f
    cmp w0, #'\\'
    b.ne 25f
    add x10, x19, #2
    cmp x10, x26
    b.hs 25f
    ldrb w10, [x27, x10]
    cmp w10, #'|'
    b.ne 25f
    strb w10, [x20], #1             // \\| in a table
    add x19, x19, #3
    b 1b
25: mov w23, w0
    bl ms_sign
    cbz x0, 3f
    strb w23, [x20], #1
    add x19, x19, #2
    b 1b
3:  strb w22, [x20], #1
    add x19, x19, #1
    b 1b
4:  mov x0, x19
    bl ms_entity
    cbz x0, 3b
    add x19, x19, x0
    ldp x9, x10, [x28, #MD_ENT]
5:  cbz x10, 1b
    ldrb w11, [x9], #1
    strb w11, [x20], #1
    sub x10, x10, #1
    b 5b
9:  ldr x9, [x28, #MD_DEST]
    sub x9, x20, x9
    str x9, [x28, #(MD_DEST + 8)]
    ldr x26, [sp, #72]
    MD_OUT 80

// ms_link_dest(x0 = at) -> x0 how long it is, or -1, x1 and x2 where the link's place begins and ends: scan_link_dest
.p2align 2
ms_link_dest:
    MD_IN 80
    mov x19, x0
    mov x20, x0                     // at
    mov x21, #0                     // open (
    cmp x20, x26
    b.hs 6f
    ldrb w9, [x27, x20]
    cmp w9, #'<'
    b.ne 3f
1:  add x20, x20, #1
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #10
    b.eq 8f
    cmp w9, #13
    b.eq 8f
    cmp w9, #'<'
    b.eq 8f
    cmp w9, #'>'
    b.eq 2f
    cmp w9, #'\\'
    b.ne 1b
    add x9, x20, #1
    cmp x9, x26
    b.hs 1b
    ldrb w0, [x27, x9]
    bl ms_sign
    add x20, x20, x0
    b 1b
2:  add x0, x20, #1
    sub x0, x0, x19
    add x1, x19, #1
    mov x2, x20
    b 9f
3:  cmp x20, x26
    b.hs 6f
    ldrb w9, [x27, x20]
    cmp w9, #' '
    b.ls 6f
    cmp w9, #'('
    b.eq 4f
    cmp w9, #')'
    b.eq 5f
    cmp w9, #'\\'
    b.ne 35f
    add x9, x20, #1
    cmp x9, x26
    b.hs 35f
    ldrb w0, [x27, x9]
    bl ms_sign
    add x20, x20, x0
35: add x20, x20, #1
    b 3b
4:  cmp x21, #32
    b.hi 8f
    add x21, x21, #1
    b 35b
5:  cbz x21, 6f
    sub x21, x21, #1
    b 35b
6:  cbnz x21, 8f
    sub x0, x20, x19
    mov x1, x19
    mov x2, x20
    b 9f
8:  mov x0, #-1
    mov x1, #0
    mov x2, #0
9:  MD_OUT 80

// ms_label(x0 = at, behind the [, x1 = what a line's end is: 0 no label then, 1 as in a definition, 2 only the containers are skipped)
// -> how many bytes to behind the ], with MD_LABEL, or 0: scan_link_label_rest
#define LB_OUT 72
#define LB_N 80
.p2align 2
ms_label:
    MD_IN 96
    mov x19, x0                     // at
    mov x20, x0
    mov x21, x1
    mov x22, #0                     // characters, as it counts them
    mov x23, #1                     // only white space
    stp xzr, xzr, [sp, #LB_OUT]
    bl md_in_table
    mov x24, x0
    mov x9, x20                     // where a ] is at all: so long can it be
1:  cmp x9, x26
    b.hs 8f
    ldrb w10, [x27, x9]
    add x9, x9, #1
    cmp w10, #']'
    b.ne 1b
    // an escaped ] may stand before the last one: the room is for all that is read
    mov x9, x20
    mov x10, #0
2:  cmp x9, x26
    b.hs 3f
    ldrb w11, [x27, x9]
    add x9, x9, #1
    cmp w11, #'['
    b.eq 25f
    cmp w11, #']'
    b.eq 25f
    cmp w11, #'\\'
    b.ne 2b
    add x9, x9, #1
    b 2b
25: mov x10, x9
3:  sub x0, x9, x20
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [sp, #LB_OUT]
    mov x25, x0                     // the label, as far as it is written
4:  cmp x22, #1000
    b.hs 8f
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #'['
    b.eq 8f
    cmp w9, #']'
    b.eq 7f
    cmp w9, #'|'
    b.eq 45f
    cmp w9, #'\\'
    b.eq 5f
    cmp w9, #' '
    b.eq 6f
    sub w10, w9, #9
    cmp w10, #5
    b.lo 6f
42: strb w9, [x25], #1
    add x19, x19, #1
    mov x23, #0
    tbz w9, #7, 4b
    add x22, x22, #1
    b 4b
45: cbz x24, 42b
    cmp x19, x20
    b.eq 42b
    sub x10, x19, #1
    ldrb w10, [x27, x10]
    cmp w10, #'\\'
    b.ne 42b
    strb w9, [x25, #-1]             // for the backslash
    add x19, x19, #1
    mov x23, #0
    b 4b
5:  add x10, x19, #1
    cmp x10, x26
    b.hs 8f
    ldrb w0, [x27, x10]
    cbz x24, 55f
    cmp w0, #'|'
    b.ne 55f
    strb w0, [x25], #1
    add x19, x19, #2
    add x22, x22, #1
    mov x23, #0
    b 4b
55: bl ms_sign
    ldrb w9, [x27, x19]
    cbz x0, 42b
    strb w9, [x25], #1
    add x19, x19, #1
    ldrb w9, [x27, x19]
    strb w9, [x25], #1
    add x19, x19, #1
    add x22, x22, #2
    mov x23, #0
    b 4b
6:  str x19, [sp, #LB_N]            // white space: one space for all of it
    mov w9, #' '
    strb w9, [x25], #1
    mov x10, #0                     // ends of lines
61: cmp x19, x26
    b.hs 65f
    ldrb w9, [x27, x19]
    cmp w9, #' '
    b.eq 62f
    sub w9, w9, #9
    cmp w9, #5
    b.hs 65f
62: mov x0, x19
    mov x11, x10
    bl ms_eol
    tbz x0, #63, 63f
    mov x10, x11
    add x19, x19, #1
    b 61b
63: cbnz x11, 8f
    cbz x21, 8f
    add x0, x19, x0
    cmp x21, #1
    b.eq 64f
    bl ms_skip
    b 645f
64: bl md_refdef_line
    tbnz x0, #63, 8f
645: mov x19, x0
    mov x10, #1
    b 61b
65: ldr x9, [sp, #LB_N]
    sub x9, x19, x9
    add x22, x22, x9
    b 4b
7:  cbnz x23, 8f
    ldr x9, [sp, #LB_OUT]           // without the spaces at its ends
71: cmp x9, x25
    b.hs 73f
    ldrb w10, [x9]
    cmp w10, #' '
    b.ne 72f
    add x9, x9, #1
    b 71b
72: ldrb w10, [x25, #-1]
    cmp w10, #' '
    b.ne 73f
    sub x25, x25, #1
    cmp x25, x9
    b.hi 72b
73: sub x10, x25, x9
    stp x9, x10, [x28, #MD_LABEL]
    add x0, x19, #1
    sub x0, x0, x20
    b 9f
8:  mov x0, #0
9:  MD_OUT 96

// ---- what ends a paragraph ----

// md_interrupt0(x0 = at, x1 = the containers go on) -> 1 or 0: scan_paragraph_interrupt_no_table
.p2align 2
md_interrupt0:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    bl ms_eol
    tbz x0, #63, 7f
    mov x0, x19
    bl ms_hrule
    tbz x0, #63, 7f
    mov x0, x19
    bl ms_atx
    cbnz x0, 7f
    mov x0, x19
    bl ms_fence
    cbnz x0, 7f
    ldrb w21, [x27, x19]
    cmp w21, #'>'
    b.eq 7f
    mov x0, x19
    bl ms_listitem
    cbz x0, 3f
    cbz x20, 7f
    mov x22, x1
    mov x23, x2
    mov x24, x3
    bl md_in_table
    cbnz x0, 7f
    cmp w23, #'*'
    b.eq 1f
    cmp w23, #'-'
    b.eq 1f
    cmp w23, #'+'
    b.eq 1f
    cmp x24, #1
    b.ne 3f
1:  mov x0, x22
    bl ms_blank
    tbnz x0, #63, 7f
3:  cmp w21, #'<'
    b.ne 4f
    add x0, x19, #1
    bl ms_html_end
    cbnz x0, 7f
    add x0, x19, #1
    bl ms_html6
    b 9f
4:  cmp w21, #'['
    b.ne 8f
    add x9, x19, #1
    cmp x9, x26
    b.hs 8f
    ldrb w9, [x27, x9]
    cmp w9, #'^'
    b.ne 8f
    add x0, x19, #2
    mov x1, #0
    bl ms_label
    cbz x0, 8f
    add x0, x0, x19
    add x0, x0, #2
    cmp x0, x26
    b.hs 8f
    ldrb w9, [x27, x0]
    cmp w9, #':'
    b.ne 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  MD_OUT 80

// md_columns(x0 = start, x1 = signs |, x2 = where the last one is) -> how many columns a table's head has: count_header_cols
.p2align 2
md_columns:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    bl ms_ws
    ldrb w9, [x27, x0]
    cmp w9, #'|'
    b.ne 1f
    sub x19, x19, #1
1:  add x0, x20, #1
    bl ms_blank
    tbz x0, #63, 2f
    add x19, x19, #1
2:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// md_interrupt(x0 = at, x1 = the containers go on) -> 1 or 0: scan_paragraph_interrupt, also a table that begins with |
#define IT_LS 72
.p2align 2
md_interrupt:
    MD_IN 128
    mov x19, x0
    bl md_interrupt0
    cbnz x0, 9f
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #'|'
    b.ne 8f
    mov x20, #0                     // signs
    mov x21, #0                     // behind a backslash
    mov x22, #0                     // the last one
    mov x23, x19
1:  cmp x23, x26
    b.hs 8f                         // no line below it
    ldrb w9, [x27, x23]
    cmp w9, #'\\'
    b.ne 2f
    mov x21, #1
    add x23, x23, #1
    b 1b
2:  cmp w9, #10
    b.eq 5f
    cmp w9, #13
    b.eq 5f
    cmp w9, #'|'
    b.ne 3f
    cbnz x21, 3f
    add x20, x20, #1
    mov x22, x23
3:  mov x21, #0
    add x23, x23, #1
    b 1b
5:  mov x0, x23
    bl ms_eol
    add x1, x23, x0
    add x0, sp, #IT_LS
    bl ms_new
    add x0, sp, #IT_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.ne 8f
    ldr x0, [sp, #(IT_LS + LS_IX)]
    mov x1, #0
    bl ms_table_head
    cbz x0, 8f
    mov x24, x1
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl md_columns
    cmp x0, x24
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  MD_OUT 128

// md_refdef_line(x0 = at the beginning of a line) -> where a definition's label goes on there, or -1: parse_refdef_label
.p2align 2
md_refdef_line:
    MD_IN 128
    mov x1, x0
    add x0, sp, #IT_LS
    bl ms_new
    add x0, sp, #IT_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    cset x19, eq
    add x0, sp, #IT_LS
    mov x1, #4
    bl ms_space
    ldr x20, [sp, #(IT_LS + LS_IX)]
    cbz x0, 7f
    mov x0, x20
    mov x1, x19
    bl md_interrupt
    cbnz x0, 8f
    cbz x19, 7f
    mov x0, x20
    bl ms_setext
    cbnz x0, 8f
7:  mov x0, x20
    b 9f
8:  mov x0, #-1
9:  MD_OUT 128

// md_lazy(x0 = at the beginning of a line, x1 = LS * for it) -> 1 if the paragraph may go on there: scan_next_line_or_lazy_continuation
.p2align 2
md_lazy:
    MD_IN 80
    mov x19, x1
    mov x1, x0
    mov x0, x19
    bl ms_new
    mov x0, x19
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    cset x20, eq
    mov x0, x19
    mov x1, #4
    bl ms_space
    cbz x0, 1f
    ldr x0, [x19, #LS_IX]
    mov x1, x20
    bl md_interrupt
    cbz x0, 1f
    mov x0, #0
    b 9f
1:  mov x0, x19
    bl ms_all_space
    mov x0, #1
9:  MD_OUT 80

// ---- lists ----

// md_finish_empty(): an item with nothing behind its marker ends at a blank line: finish_empty_list_item
.p2align 2
md_finish_empty:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x28, #MD_BEGIN]
    cbz x9, 9f
    ldr x10, [x28, #MD_BLANK]
    cbz x10, 8f
    bl md_up
    cbz x0, 8f
    MD_NODE x10, x0
    ldrb w10, [x10, #ND_BODY]
    cmp w10, #B_ITEM
    b.ne 8f
    ldr x0, [x28, #MD_BEGIN]
    sub x0, x0, #1
    bl md_pop
8:  str xzr, [x28, #MD_BEGIN]
9:  ldp x29, x30, [sp], #16
    ret

// md_finish_list(x0 = where)
.p2align 2
md_finish_list:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl md_finish_empty
    bl md_up
    cbz x0, 1f
    MD_NODE x9, x0
    ldrb w9, [x9, #ND_BODY]
    cmp w9, #B_LIST
    b.ne 1f
    mov x0, x19
    bl md_pop
1:  ldr x9, [x28, #MD_BLANK]
    cbz x9, 9f
    str xzr, [x28, #MD_BLANK]
    ldp x9, x10, [x28, #MD_SPINE]
    cmp x10, #2
    b.lo 9f
    sub x10, x10, #2
    ldr w10, [x9, x10, lsl #2]
    MD_NODE x9, x10
    ldrb w10, [x9, #ND_BODY]
    cmp w10, #B_LIST
    b.ne 9f
    strb wzr, [x9, #ND_A]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// md_continue_list(x0 = where, x1 = the marker's sign, x2 = its number)
.p2align 2
md_continue_list:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl md_finish_empty
    bl md_up
    cbz x0, 2f
    MD_NODE x9, x0
    ldrb w10, [x9, #ND_BODY]
    cmp w10, #B_LIST
    b.ne 1f
    ldrb w10, [x9, #ND_B]
    cmp w10, w20
    b.ne 1f
    ldr x10, [x28, #MD_BLANK]
    cbz x10, 9f
    strb wzr, [x9, #ND_A]
    str xzr, [x28, #MD_BLANK]
    b 9f
1:  mov x0, x19
    bl md_finish_list
2:  mov x0, x19
    mov x1, #0
    mov x2, #B_LIST
    bl md_append
    mov w9, #1
    strb w9, [x1, #ND_A]
    strb w20, [x1, #ND_B]
    str x21, [x1, #ND_D]
    bl md_push
    str xzr, [x28, #MD_BLANK]
9:  MD_OUT 80

// ---- blocks ----

// md_code_text(x0 = columns of a tab that are left, x1 = start, x2 = end): a line of code: append_code_text
.p2align 2
md_code_text:
    MD_IN 80
    mov x19, x1
    mov x20, x2
    cbz x0, 1f
    bl md_some_space
1:  sub x9, x20, #2
    ldrb w9, [x27, x9]
    cmp w9, #13
    b.ne 2f
    mov x0, x19
    sub x1, x20, #2
    mov x2, #0
    bl md_text
    sub x19, x20, #1
2:  mov x0, x19
    mov x1, x20
    mov x2, #0
    bl md_text
    MD_OUT 80
md_some_space:                          // x0 = how many, x1 = where: a text of so many spaces
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    mov x0, x1
    mov x2, #B_SYNTH
    bl md_append
    ldr x9, [sp, #16]
    str w9, [x1, #ND_C]
    ADDR x9, md_l_spaces
    str x9, [x1, #ND_D]
    ldp x29, x30, [sp], #32
    ret

// md_indented(x0 = at, x1 = columns of a tab that are left) -> where it ends
#define IC_LS 80
.p2align 2
md_indented:
    MD_IN 128
    mov x19, x0
    mov x20, x1
    mov x1, #0
    mov x2, #B_CODEBLOCK
    bl md_append
    bl md_push
    str xzr, [x28, #MD_BLANK]
    mov x21, #0                     // the last node with a line that isn't blank, and where that ends
    mov x22, #0
1:  mov x23, x19
    mov x0, x19
    bl ms_nextline
    mov x19, x0
    mov x0, x20
    mov x1, x23
    mov x2, x19
    bl md_code_text
    ldr x9, [x28, #MD_BLANK]
    cbnz x9, 2f
    ldr x21, [x28, #MD_CUR]
    mov x22, x19
2:  add x0, sp, #IC_LS
    mov x1, x19
    bl ms_new
    add x0, sp, #IC_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.lo 5f
    add x0, sp, #IC_LS
    mov x1, #4
    bl ms_space
    cbz x0, 3f
    add x0, sp, #IC_LS
    bl ms_at_eol
    cbz x0, 5f
3:  ldr x9, [sp, #(IC_LS + LS_IX)]
    cmp x9, x26
    b.hs 5f
    mov x19, x9
    ldr x20, [sp, #(IC_LS + LS_REM)]
    mov x0, x19
    bl ms_blank
    mvn x0, x0
    lsr x0, x0, #63
    str x0, [x28, #MD_BLANK]
    b 1b
5:  cbz x21, 6f
    MD_NODE x9, x21
    str wzr, [x9, #ND_NEXT]
    str w22, [x9, #ND_END]
6:  mov x0, x22
    bl md_pop
    mov x0, x19
    MD_OUT 128

// md_fenced(x0 = at, x1 = its columns, x2 = the sign, x3 = how many) -> where it ends
#define FE_LS 80
#define FE_CLOSE 120
.p2align 2
md_fenced:
    MD_IN 160
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x1, #0
    mov x2, #B_CODEBLOCK
    bl md_append
    bl md_push
    add x0, x19, x22
    bl ms_ws
    bl ms_nextline
    mov x19, x0
1:  add x0, sp, #FE_LS
    mov x1, x19
    bl ms_new
    add x0, sp, #FE_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.hs 2f
    mov x0, x19
    bl md_pop
    mov x0, x19
    b 9f
2:  add x0, sp, #FE_LS
    mov x1, x20
    bl ms_space
    LS_COPY FE_CLOSE, FE_LS
    add x0, sp, #FE_CLOSE
    mov x1, #4
    sub x1, x1, x20
    bl ms_space
    cbz x0, 4f
    ldr x23, [sp, #(FE_CLOSE + LS_IX)]
    cmp x23, x26                    // scan_closing_code_fence
    b.hs 3f
    mov x0, x23
    mov x1, x21
    bl ms_repeat
    cmp x0, x22
    b.lo 4f
    add x23, x23, x0
    mov x0, x23
    mov x1, #' '
    bl ms_repeat
    add x23, x23, x0
    mov x0, x23
    bl ms_eol
    tbnz x0, #63, 4f
3:  mov x0, x23
    bl md_pop
    mov x0, x23
    bl ms_blank
    bic x0, x0, x0, asr #63
    add x0, x0, x23
    b 9f
4:  ldr x19, [sp, #(FE_LS + LS_IX)]
    mov x0, x19
    bl ms_nextline
    mov x23, x0
    ldr x0, [sp, #(FE_LS + LS_REM)]
    mov x1, x19
    mov x2, x23
    bl md_code_text
    mov x19, x23
    b 1b
9:  MD_OUT 160

// md_html(x0 = at, x1 = what ends it or 0, x2 = its length, x3 = columns of a tab that are left, x4 = columns before it) -> where to go on
#define HB_LS 88
#define HB_TAG 72
.p2align 2
md_html:
    MD_IN 128
    mov x19, x0
    stp x1, x2, [sp, #HB_TAG]
    cmp x3, x4
    csel x20, x3, x4, hi
    mov x1, #0
    mov x2, #B_HTMLBLOCK
    bl md_append
    bl md_push
1:  mov x21, x19
    mov x0, x19
    bl ms_nextline
    mov x19, x0
    cbz x20, 2f                     // append_html_line
    mov x0, x20
    mov x1, x21
    bl md_some_space
2:  mov x0, x21
    mov x1, x19
    mov x2, #B_HTML
    bl md_append
    add x0, sp, #HB_LS
    mov x1, x19
    bl ms_new
    add x0, sp, #HB_LS
    bl ms_containers
    mov x23, x19                    // where it ends
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.lo 8f
    ldp x9, x10, [sp, #HB_TAG]
    cbz x9, 5f
3:  add x11, x21, x10               // is it in this line?
    cmp x11, x19
    b.hi 6f
    mov x11, #0
    add x12, x27, x21
4:  ldrb w13, [x12, x11]
    ldrb w14, [x9, x11]
    cmp w13, w14
    b.ne 45f
    add x11, x11, #1
    cmp x11, x10
    b.lo 4b
    b 8f
45: add x21, x21, #1
    b 3b
5:  add x0, sp, #HB_LS
    bl ms_at_eol
    cbnz x0, 8f
    ldr x0, [sp, #(HB_LS + LS_IX)]
    bl ms_blank
    tbnz x0, #63, 6f
    ldr x23, [sp, #(HB_LS + LS_IX)]
    b 8f
6:  ldr x24, [sp, #(HB_LS + LS_IX)]
    cmp x24, x26
    b.lo 7f
    mov x23, x24
    b 8f
7:  mov x19, x24
    ldr x20, [sp, #(HB_LS + LS_REM)]
    b 1b
8:  mov x0, x23
    bl md_pop
    mov x0, x19
    MD_OUT 128

// md_atx(x0 = at, x1 = level) -> where it ends: parse_atx_heading
.p2align 2
md_atx:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x1, #0
    mov x2, #B_HEADING
    bl md_append
    strb w20, [x1, #ND_A]
    mov x21, x0
    add x19, x19, x20
    mov x0, x19
    bl ms_eol
    tbnz x0, #63, 1f
    add x0, x0, x19
    MD_NODE x9, x21
    str w0, [x9, #ND_END]
    b 9f
1:  mov x0, x19
    bl ms_ws
    mov x19, x0                     // where its text begins
    bl md_push
    mov x0, x19
    mov x1, #MODE_OFF
    bl md_line
    mov x22, x0                     // where it ends
    ldr x9, [x28, #MD_BK_HAS]
    cbz x9, 2f
    ldr x9, [x28, #MD_BK_BODY]
    cmp x9, #B_HARD
    b.ne 2f
    ldr x9, [x28, #MD_BK_A]
    cbz x9, 2f
    ldr x0, [x28, #MD_BK_START]
    ldr x1, [x28, #MD_BK_END]
    mov x2, #0
    bl md_text
2:  MD_NODE x9, x21
    str w22, [x9, #ND_END]
    ldr x23, [x28, #MD_CUR]
    cbz x23, 7f
    mov x9, x22                     // without the signs # that close it
3:  cmp x9, x19
    b.ls 6f
    sub x10, x9, #1
    ldrb w11, [x27, x10]
    cmp w11, #' '
    b.eq 35f
    cmp w11, #10
    b.eq 35f
    cmp w11, #13
    b.ne 4f
35: mov x9, x10
    b 3b
4:  mov x10, x9
5:  cmp x10, x19
    b.ls 6f
    sub x11, x10, #1
    ldrb w12, [x27, x11]
    cmp w12, #'#'
    b.ne 55f
    mov x10, x11
    b 5b
55: mov x11, x10
56: cmp x11, x19
    b.ls 57f
    sub x12, x11, #1
    ldrb w13, [x27, x12]
    cmp w13, #' '
    b.ne 57f
    mov x11, x12
    b 56b
57: cmp x11, x10                    // no space before them: they belong to the text
    csel x9, x11, x9, ne
    MD_NODE x10, x23
    str w9, [x10, #ND_END]
    cmp x9, x19
    b.eq 65f
    b 7f
6:  MD_NODE x10, x23
    str w19, [x10, #ND_END]
65: ldr x9, [x28, #(MD_NODES + 8)]  // nothing but such signs: Tree::remove_node
    sub x9, x9, #1
    str x9, [x28, #(MD_NODES + 8)]
    bl md_pop0
    MD_NODE x9, x0
    str wzr, [x9, #ND_CHILD]
    b 8f
7:  bl md_pop0
8:  mov x0, x22
9:  MD_OUT 80

// md_footnote(x0 = at) -> behind [^label]: and its white space, in a new container, or 0: parse_footnote
.p2align 2
md_footnote:
    MD_IN 80
    mov x19, x0
    add x9, x0, #2
    cmp x9, x26
    b.hs 8f
    ldrb w10, [x27, x0]
    cmp w10, #'['
    b.ne 8f
    add x10, x0, #1
    ldrb w10, [x27, x10]
    cmp w10, #'^'
    b.ne 8f
    mov x0, x9
    mov x1, #0
    bl ms_label
    cbz x0, 8f
    add x20, x19, x0
    add x20, x20, #2
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #':'
    b.ne 8f
    add x20, x20, #1
    add x0, x28, #MD_LABEL
    mov x1, x0
    bl md_fold
    ldp x21, x22, [x28, #MD_LABEL]
    mov x0, x19
    bl md_finish_list
    bl md_up
    cbz x0, 1f
    MD_NODE x9, x0
    ldrb w9, [x9, #ND_BODY]
    cmp w9, #B_FNDEF
    b.ne 1f
    mov x0, x19
    bl md_pop
1:  add x0, x28, #MD_NOTES
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #MD_NOTES]
    add x9, x9, x10, lsl #4
    stp x21, x22, [x9]
    add x10, x10, #1
    str x10, [x28, #(MD_NOTES + 8)]
    mov x0, x19
    mov x1, #0
    mov x2, #B_FNDEF
    bl md_append
    bl md_push
    mov x0, x20
    bl ms_ws
    b 9f
8:  mov x0, #0
9:  MD_OUT 80

// ---- definitions of links ----

// md_ref_space(x0 = at) -> x0 behind white space with one line's end at most, or -1; x1 = how many: scan_refdef_space
.p2align 2
md_ref_space:
    MD_IN 128
    mov x19, x0
    mov x20, #0
1:  mov x0, x19
    bl ms_ws
    mov x19, x0
    bl ms_eol
    tbnz x0, #63, 7f
    add x19, x19, x0
    add x20, x20, #1
    cmp x20, #1
    b.hi 8f
    mov x0, x19
    bl md_ref_line
    tbnz x0, #63, 8f
    mov x19, x0
    b 1b
7:  mov x0, x19
    mov x1, x20
    b 9f
8:  mov x0, #-1
    mov x1, #0
9:  MD_OUT 128
// md_ref_line(x0 = at the beginning of a line) -> behind what the containers and four columns have there, or -1 if the definition ends before it
.p2align 2
md_ref_line:
    MD_IN 128
    mov x1, x0
    add x0, sp, #IT_LS
    bl ms_new
    add x0, sp, #IT_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    cset x19, eq
    add x0, sp, #IT_LS
    mov x1, #4
    bl ms_space
    ldr x20, [sp, #(IT_LS + LS_IX)]
    cbz x0, 7f
    mov x0, x20
    mov x1, x19
    bl md_interrupt
    cbnz x0, 8f
    mov x0, x20
    bl ms_setext
    cbnz x0, 8f
7:  mov x0, x20
    b 9f
8:  mov x0, #-1
9:  MD_OUT 128

// md_ref_title(x0 = at) -> behind a title, or -1: scan_refdef_title
.p2align 2
md_ref_title:
    MD_IN 80
    mov x19, x0
    cmp x0, x26
    b.hs 8f
    ldrb w20, [x27, x0]
    cmp w20, #'"'
    b.eq 1f
    cmp w20, #'\''
    b.eq 1f
    cmp w20, #'('
    b.ne 8f
    mov w20, #')'
1:  add x19, x19, #1
2:  cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #'('
    b.ne 3f
    cmp w20, #')'
    b.eq 8f
3:  cmp w9, #10
    b.eq 4f
    cmp w9, #13
    b.eq 4f
    cmp w9, #'\\'
    b.eq 5f
    cmp w9, w20
    b.ne 1b
    add x0, x19, #1
    b 9f
4:  mov x0, x19
    bl ms_eol
    add x0, x0, x19
    bl md_ref_line
    tbnz x0, #63, 8f
5:  cmp w9, #'\\'
    b.eq 6f
    b 7f
6:  add x19, x19, #1
    cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #13
    b.eq 2b
    cmp w9, #10
    b.eq 2b
    b 1b
7:  mov x19, x0                     // the rest of the line's white space
75: cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, #' '
    b.eq 76f
    cmp w9, #9
    b.ne 77f
76: add x19, x19, #1
    b 75b
77: mov x0, x19
    bl ms_blank
    tbnz x0, #63, 2b
8:  mov x0, #-1
9:  MD_OUT 80

// md_refdef(x0 = at) -> how long the definition of a link there is, or 0: parse_refdef_total. The first one with a label is kept
#define RF_LABEL 72
#define RF_DEST 88
.p2align 2
md_refdef:
    MD_IN 112
    mov x19, x0
    cmp x0, x26
    b.hs 8f
    ldrb w9, [x27, x0]
    cmp w9, #'['
    b.ne 8f
    add x0, x0, #1
    mov x1, #1
    bl ms_label
    cbz x0, 8f
    add x20, x19, x0
    add x20, x20, #1
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #':'
    b.ne 8f
    ldp x9, x10, [x28, #MD_LABEL]
    stp x9, x10, [sp, #RF_LABEL]
    add x0, x20, #1
    bl md_ref_space                 // scan_refdef
    tbnz x0, #63, 8f
    mov x20, x0
    bl ms_link_dest
    tbnz x0, #63, 8f
    cbz x0, 8f
    add x20, x20, x0
    mov x0, x1
    mov x1, x2
    bl md_unescape
    ldp x9, x10, [x28, #MD_DEST]
    stp x9, x10, [sp, #RF_DEST]
    mov x21, x20                    // it may end here
    mov x22, #0                     // the title's length
    mov x0, x20
    bl md_ref_space
    tbnz x0, #63, 7f
    mov x23, x0
    mov x24, x1
    cmp x20, x26
    cinc x24, x24, hs
    cmp x23, x20
    b.ne 1f
    cbz x24, 8f
1:  cmp x24, #1
    b.hi 7f
    mov x0, x23
    bl md_ref_title
    tbnz x0, #63, 5f
    mov x25, x0
    bl ms_blank
    tbnz x0, #63, 5f
    mov x21, x25
    sub x22, x25, x23
    b 7f
5:  cbz x24, 8f
7:  add x0, sp, #RF_LABEL
    add x1, x28, #MD_REFS
    mov x2, #32
    bl md_find_label
    cbnz x0, 75f
    add x0, x28, #MD_REFS
    mov x1, #32
    bl md_grow
    ldp x9, x10, [x28, #MD_REFS]
    add x9, x9, x10, lsl #5
    add x10, x10, #1
    str x10, [x28, #(MD_REFS + 8)]
    ldp x11, x12, [sp, #RF_LABEL]
    stp x11, x12, [x9]
    ldp x11, x12, [sp, #RF_DEST]
    stp x11, x12, [x9, #16]
    ldr x9, [x28, #MD_TITLE_N]      // no more than so much can one of them put in
    cmp x9, x22
    csel x9, x9, x22, hi
    str x9, [x28, #MD_TITLE_N]
75: sub x0, x21, x19
    b 9f
8:  mov x0, #0
9:  MD_OUT 112

// md_find_label(x0 = STR *, which it folds, x1 = one of the vectors, whose elements begin with a folded label, x2 = bytes of one) -> the element, or 0.
// Labels are equal if Unicode's full case folding makes them equal
.p2align 2
md_find_label:
    MD_IN 112
    mov x20, x1
    mov x21, x2
    mov x19, x0
    mov x1, x0
    bl md_fold
    ldp x24, x25, [x19]
    ldp x22, x23, [x20]             // the elements
1:  cbz x23, 8f
    ldp x1, x9, [x22]
    cmp x25, x9
    b.ne 2f
    mov x0, x24
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, 2f
    mov x0, x22
    b 9f
2:  add x22, x22, x21
    sub x23, x23, #1
    b 1b
8:  mov x0, #0
9:  MD_OUT 112
// md_fold(x0 = const STR *, x1 = STR *): the letters that are more than one without case are written out first (fold_data.h), then text_fold does the others
//   x19 from  x20 how many bytes  x21 out  x22 to  x23 where the result goes
.p2align 2
md_fold:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64]: STR
    ldp x19, x20, [x0]
    mov x23, x1
    mov x9, #0
1:  cmp x9, x20
    b.hs 7f                         // ASCII
    ldrb w10, [x19, x9]
    add x9, x9, #1
    tbz w10, #7, 1b
    add x0, x20, x20, lsl #1        // three bytes become seven at most, and two six
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, x0
2:  cbz x20, 6f
    ldrb w9, [x19]
    mov x10, #1                     // how many bytes this one has, and its number
    mov w11, w9
    cmp w9, #0xc0
    b.lo 5f
    cmp w9, #0xf0
    b.hs 5f
    cmp x20, #3
    b.lo 3f
    cmp w9, #0xe0
    b.lo 3f
    and w11, w9, #15
    ldrb w12, [x19, #1]
    and w12, w12, #63
    orr w11, w12, w11, lsl #6
    ldrb w12, [x19, #2]
    and w12, w12, #63
    orr w11, w12, w11, lsl #6
    mov x10, #3
    b 4f
3:  cmp x20, #2
    b.lo 5f
    and w11, w9, #31
    ldrb w12, [x19, #1]
    and w12, w12, #63
    orr w11, w12, w11, lsl #6
    mov x10, #2
4:  ADDR x13, md_folds
    mov x14, #FOLDS_TO_MORE
41: ldr w12, [x13]
    cmp w12, w11
    b.eq 45f
    b.hi 5f
    add x13, x13, #12
    subs x14, x14, #1
    b.ne 41b
    b 5f
45: add x19, x19, x10
    sub x20, x20, x10
    ldrb w14, [x13, #4]
    add x13, x13, #5
46: ldrb w12, [x13], #1
    strb w12, [x22], #1
    subs x14, x14, #1
    b.ne 46b
    b 2b
5:  ldrb w12, [x19], #1             // as it is
    strb w12, [x22], #1
    sub x20, x20, #1
    subs x10, x10, #1
    b.ne 5b
    b 2b
6:  sub x9, x22, x21
    stp x21, x9, [sp, #64]
    b 8f
7:  stp x19, x20, [sp, #64]
8:  add x0, sp, #64
    mov x1, x23
    bl SYM(text_fold)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- lines of text ----

// ms_delims(x0 = at, x1 = how many signs, x2 = where the text began, x3 = mode) -> 1: the run can open, 2: it can close: delim_run_can_open and _close
.p2align 2
ms_delims:
    MD_IN 112
    mov x19, x0
    mov x20, x1
    stp x2, x3, [sp, #72]
    ldrb w21, [x27, x0]             // the sign
    mov x22, #0                     // the character before: 1 white, 2 punctuation, 4 a |, 8 the same sign, 16 there is one
    mov x23, #0                     // the one behind
    cmp x0, x2
    b.ls 2f
    bl ms_char_before
    bl ms_kind
    orr x22, x0, #16
    cmp w1, w21
    b.ne 1f
    orr x22, x22, #8
1:  tbz x22, #2, 2f                 // only one that isn't behind a backslash
    sub x9, x19, #2
    ldr x10, [sp, #72]
    cmp x9, x10
    b.lt 2f
    ldrb w9, [x27, x9]
    cmp w9, #'\\'
    b.ne 2f
    bic x22, x22, #4
2:  add x0, x19, x20
    cmp x0, x26
    b.hs 3f
    bl ms_char
    bl ms_kind
    orr x23, x0, #16
3:  mov x24, #0
    cmp x21, #'~'                   // * and ~~ may stand within a word
    cset x25, eq
    cmp x20, #1
    csel x25, x25, xzr, hi
    cmp x21, #'*'
    cinc x25, x25, eq
    ldr x9, [sp, #80]
    cmp x9, #MODE_ACTIVE
    b.eq 31f
    bic x22, x22, #4
    bic x23, x23, #4
31: tbz x23, #4, 5f                 // can it open?
    tbnz x23, #0, 5f
    tbz x22, #4, 4f
    tbnz x22, #2, 4f
    tbnz x23, #2, 5f
    cbz x25, 33f
    cmp x21, #'~'
    b.eq 4f
    tbz x23, #1, 4f
33: cmp x21, #'~'
    b.ne 34f
    tbz x22, #3, 34f
    tbz x23, #1, 4f
34: tst x22, #3
    b.eq 5f
4:  orr x24, x24, #1
5:  tbz x22, #4, 9f                 // can it close?
    tbnz x22, #0, 9f
    tbz x23, #4, 7f
    tbnz x22, #2, 9f
    tbnz x23, #2, 7f
    cbz x25, 6f
    tbz x22, #1, 7f
6:  cmp x21, #'~'
    b.ne 65f
    tbnz x22, #3, 7f
65: tst x23, #3
    b.eq 9f
7:  orr x24, x24, #2
9:  mov x0, x24
    MD_OUT 112
ms_kind:                                // x0 = a character -> 1 white, 2 punctuation, 4 a |, and x1 = the character
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, xzr, [sp, #16]
    bl ms_white
    str x0, [sp, #24]
    ldr x0, [sp, #16]
    bl ms_punct
    ldp x1, x9, [sp, #16]
    orr x0, x9, x0, lsl #1
    cmp x1, #'|'
    b.ne 1f
    orr x0, x0, #4
1:  ldp x29, x30, [sp], #32
    ret

// md_line(x0 = start, x1 = mode) -> where it ends, with MD_BK_* what ended it: parse_line
#define LN_LS 72
#define LN_END 112
.p2align 2
md_line:
    MD_IN 128
    mov x19, x0
    mov x20, x1
    mov x21, x0                     // at
    mov x22, x0                     // where the text begins that isn't in the tree yet
    mov x23, #0                     // it is behind a backslash
    mov x24, #0                     // signs |
    mov x25, x0                     // the last one
    str xzr, [x28, #MD_BK_HAS]
1:  cmp x21, x26
    b.hs 80f
    ldrb w9, [x27, x21]
    cmp w9, #127
    b.hi 2f
    ADDR x10, md_special
    lsr x11, x9, #6
    ldr x11, [x10, x11, lsl #3]
    and x10, x9, #63
    lsr x11, x11, x10
    tbnz x11, #0, 3f
2:  add x21, x21, #1
    b 1b
3:  cmp w9, #'\\'
    b.eq 20f
    cmp w9, #'`'
    b.eq 30f
    cmp w9, #'['
    b.eq 40f
    cmp w9, #']'
    b.eq 41f
    cmp w9, #'<'
    b.eq 42f
    cmp w9, #'!'
    b.eq 44f
    cmp w9, #'&'
    b.eq 46f
    cmp w9, #'|'
    b.eq 48f
    cmp w9, #10
    b.eq 10f
    cmp w9, #13
    b.eq 10f
    mov w1, w9                      // * _ ~
    mov x0, x21
    bl ms_repeat
    str x0, [sp, #LN_END]
    mov x1, x0
    mov x0, x21
    mov x2, x19
    mov x3, x20
    bl ms_delims
    ldr x9, [sp, #LN_END]
    cbz x0, 6f
    ldrb w10, [x27, x21]
    cmp w10, #'~'
    b.ne 4f
    cmp x9, #2
    b.hi 6f
4:  str x0, [sp, #LN_LS]
    mov x0, x21
    bl ln_text
    ldr x22, [sp, #LN_END]          // so many are left
5:  mov x0, x21
    add x1, x21, #1
    mov x2, #B_M_EMPH
    bl md_append
    str w22, [x1, #ND_C]
    ldr x9, [sp, #LN_LS]
    and w10, w9, #1
    strb w10, [x1, #ND_A]
    lsr w10, w9, #1
    strb w10, [x1, #ND_B]
    add x21, x21, #1
    subs x22, x22, #1
    b.ne 5b
    mov x22, x21
    b 1b
6:  add x21, x21, x9
    b 1b
10: cmp x20, #MODE_ACTIVE           // the line's end
    b.eq 81f
    mov x0, x21
    bl ms_eol
    add x0, x0, x21
    str x0, [sp, #LN_END]
    mov x9, x21
11: cbz x9, 12f
    sub x10, x9, #1
    ldrb w11, [x27, x10]
    cmp w11, #'\\'
    b.ne 12f
    mov x9, x10
    b 11b
12: sub x9, x21, x9
    tbz x9, #0, 13f
    cmp x0, x26
    b.hs 13f
    sub x0, x21, #1
    bl ln_text
    sub x0, x21, #1
    mov x2, #B_HARD
    mov x3, #1
    b 18f
13: cmp x20, #MODE_SCAN
    b.ne 16f
    cbz x24, 16f
    ldr x1, [sp, #LN_END]           // is a table's head below it?
    add x0, sp, #LN_LS
    bl ms_new
    add x0, sp, #LN_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.ne 16f
    ldr x0, [sp, #(LN_LS + LS_IX)]
    mov x1, #0
    bl ms_table_head
    cbz x0, 16f
    str x1, [sp, #(LN_LS + 16)]
    mov x0, x19
    mov x1, x24
    mov x2, x25
    bl md_columns
    ldr x9, [sp, #(LN_LS + 16)]
    cmp x0, x9
    b.ne 16f
    bl SYM(arena_alloc)
    str x0, [x28, #MD_BK_D]
    mov x1, x0
    ldr x0, [sp, #(LN_LS + LS_IX)]
    bl ms_table_head
    str x1, [x28, #MD_BK_C]
    ldr x9, [sp, #(LN_LS + LS_IX)]
    add x9, x9, x0
    str x9, [sp, #LN_END]
    mov x9, #B_TABLE
    str x9, [x28, #MD_BK_BODY]
    mov x9, #1
    str x9, [x28, #MD_BK_HAS]
    b 82f
16: mov x0, x21
    mov x1, #0
    bl ms_ws_back
    sub x9, x21, x0
    str x9, [sp, #LN_LS]
    cmp x0, #2
    b.hs 17f
    mov x0, x9
    bl ln_text
    mov x0, x21
    mov x2, #B_SOFT
    mov x3, #0
    b 18f
17: mov x0, x9
    bl ln_text
    ldr x0, [sp, #LN_LS]
    mov x2, #B_HARD
    mov x3, #0
18: str x0, [x28, #MD_BK_START]
    ldr x1, [sp, #LN_END]
    str x1, [x28, #MD_BK_END]
    str x2, [x28, #MD_BK_BODY]
    str x3, [x28, #MD_BK_A]
    str xzr, [x28, #MD_BK_C]
    str xzr, [x28, #MD_BK_D]
    mov x9, #1
    str x9, [x28, #MD_BK_HAS]
    b 82f
20: add x10, x21, #1                // a backslash
    cmp x10, x26
    b.hs 2b
    ldrb w0, [x27, x10]
    bl ms_sign
    cbz x0, 2b
    mov x0, x21
    bl ln_text
    add x22, x21, #1
    ldrb w9, [x27, x22]
    cmp w9, #'`'
    b.ne 21f
    mov x0, x22
    mov x1, #'`'
    bl ms_repeat
    mov x21, x0
    add x1, x22, x0
    mov x0, x22
    mov x2, #B_M_CODE
    bl md_append
    str w21, [x1, #ND_C]
    mov w9, #1
    strb w9, [x1, #ND_A]
    add x22, x22, x21
    mov x21, x22
    b 1b
21: mov x23, #1
    cmp x20, #MODE_ACTIVE
    b.ne 23f
    cmp w9, #'|'
    b.ne 22f
    mov x23, #0
    b 23f
22: cmp w9, #'\\'
    b.ne 23f
    add x10, x22, #1
    cmp x10, x26
    b.hs 23f
    ldrb w9, [x27, x10]
    cmp w9, #'|'
    b.ne 23f
    mov x22, x10
23: add x21, x22, #1
    b 1b
30: mov x0, x21
    bl ln_text
    mov x0, x21
    mov x1, #'`'
    bl ms_repeat
    str x0, [sp, #LN_END]
    add x22, x21, x0
    mov x0, x21
    mov x1, x22
    mov x2, #B_M_CODE
    bl md_append
    ldr x9, [sp, #LN_END]
    str w9, [x1, #ND_C]
    mov x21, x22
    b 1b
40: mov x9, #B_M_OPEN
    b 43f
41: mov x9, #B_M_CLOSE
    b 43f
42: add x10, x21, #1
    cmp x10, x26
    b.hs 425f
    ldrb w10, [x27, x10]
    cmp w10, #'\\'
    b.eq 2b
425: mov x9, #B_M_HTML
43: str x9, [sp, #LN_END]
    mov x0, x21
    bl ln_text
    add x22, x21, #1
45: mov x0, x21
    mov x1, x22
    ldr x2, [sp, #LN_END]
    bl md_append
    mov w9, #1
    strb w9, [x1, #ND_A]
    mov x21, x22
    b 1b
44: add x10, x21, #1
    cmp x10, x26
    b.hs 2b
    ldrb w10, [x27, x10]
    cmp w10, #'['
    b.ne 2b
    mov x9, #B_M_IMAGE
    str x9, [sp, #LN_END]
    mov x0, x21
    bl ln_text
    add x22, x21, #2
    b 45b
46: mov x0, x21
    bl ms_entity
    cbz x0, 2b
    str x0, [sp, #LN_END]
    mov x0, x21
    bl ln_text
    ldr x9, [sp, #LN_END]
    add x22, x21, x9
    mov x0, x21
    mov x1, x22
    mov x2, #B_SYNTH
    bl md_append
    ldp x9, x10, [x28, #MD_ENT]
    str x9, [x1, #ND_D]
    str w10, [x1, #ND_C]
    mov x21, x22
    b 1b
48: cbz x21, 49f
    sub x10, x21, #1
    ldrb w10, [x27, x10]
    cmp w10, #'\\'
    b.eq 2b
49: cmp x20, #MODE_ACTIVE
    b.eq 81f
    mov x25, x21
    add x24, x24, #1
    b 2b
80: mov x21, x26                    // nothing ended it
81: str x21, [sp, #LN_END]
    mov x0, x21
    mov x1, x22
    bl ms_ws_back
    sub x0, x21, x0
    bl ln_text
82: ldr x0, [sp, #LN_END]
    MD_OUT 128
ln_text:                                // the text up to x0
    mov x1, x0
    mov x0, x22
    mov x2, x23
    mov x23, #0
    b md_text

// md_setext(x0 = at, x1 = the paragraph, x2 = a backslash ended it) -> where the line below the heading ends, or 0: parse_setext_heading
.p2align 2
md_setext:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl ms_setext
    cbz x0, 9f
    add x19, x19, x0
    mov x22, x1
    ldr x23, [x28, #MD_CUR]
    cbz x23, 2f
    cbnz x21, 2f
    bl md_up
    MD_NODE x9, x0
    ldr w1, [x9, #ND_START]
    MD_NODE x9, x23
    ldr w24, [x9, #ND_END]
    mov x0, x24
    bl ms_ws_back
    sub x0, x24, x0
    MD_NODE x9, x23
    str w0, [x9, #ND_END]
2:  MD_NODE x9, x20
    mov w10, #B_HEADING
    strb w10, [x9, #ND_BODY]
    strb w22, [x9, #ND_A]
    mov x0, x19
9:  MD_OUT 80

// md_paragraph(x0 = at, x1 = 0, or 1 and 2 for an open and a done task, x2 = where its marker begins, x3 = and ends) -> where it ends
#define PA_LS 72
.p2align 2
md_paragraph:
    MD_IN 128
    mov x19, x0
    mov x21, x1
    mov x22, x2
    mov x23, x3
    bl md_finish_list
    mov x0, x19
    mov x1, #0
    mov x2, #B_PARA
    bl md_append
    mov x20, x0
    bl md_push
    cbz x21, 1f
    mov x0, x22
    mov x1, x23
    mov x2, #B_TASK
    bl md_append
    sub w21, w21, #1
    strb w21, [x1, #ND_A]
1:  mov x21, x19                    // at
    mov x1, #MODE_SCAN
2:  mov x0, x21
    bl md_line
    mov x22, x0
    mov x23, #-1                    // where a backslash ended it
    ldr x9, [x28, #MD_BK_HAS]
    cbz x9, 4f
    ldr x9, [x28, #MD_BK_BODY]
    cmp x9, #B_TABLE
    b.eq 8f
    cmp x9, #B_HARD
    b.ne 4f
    ldr x9, [x28, #MD_BK_A]
    cbz x9, 4f
    ldr x10, [x28, #MD_BK_START]
    ldrb w9, [x27, x10]
    cmp w9, #'\\'
    csel x23, x10, x23, eq
4:  add x0, sp, #PA_LS
    mov x1, x22
    bl ms_new
    add x0, sp, #PA_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    cset x24, eq
    add x0, sp, #PA_LS
    mov x1, #4
    bl ms_space
    cbz x0, 6f
    cbz x24, 5f
    ldr x0, [sp, #(PA_LS + LS_IX)]
    mov x1, x20
    mvn x2, x23
    lsr x2, x2, #63
    bl md_setext
    cbz x0, 5f
    mov x22, x0
    bl pa_slash
    b 7f
5:  ldr x0, [sp, #(PA_LS + LS_IX)]
    mov x1, x24
    bl md_interrupt
    cbz x0, 6f
    bl pa_slash
    b 7f
6:  add x0, sp, #PA_LS
    bl ms_all_space
    add x0, sp, #PA_LS
    bl ms_at_eol
    cbz x0, 65f
    bl pa_slash
    b 7f
65: ldr x21, [sp, #(PA_LS + LS_IX)]
    ldr x9, [x28, #MD_BK_HAS]
    cbz x9, 66f
    ldr x0, [x28, #MD_BK_START]
    ldr x1, [x28, #MD_BK_END]
    ldr x2, [x28, #MD_BK_BODY]
    bl md_append
    ldr x9, [x28, #MD_BK_A]
    strb w9, [x1, #ND_A]
66: mov x1, #MODE_OFF
    b 2b
7:  mov x0, x22
    bl md_pop
    mov x0, x22
    b 9f
8:  MD_NODE x9, x20                 // it is a table
    mov w10, #B_TABLE
    strb w10, [x9, #ND_BODY]
    str wzr, [x9, #ND_CHILD]
    ldr x0, [x28, #MD_BK_C]
    str w0, [x9, #ND_C]
    ldr x10, [x28, #MD_BK_D]
    str x10, [x9, #ND_D]
    str xzr, [x28, #MD_CUR]
    mov x1, x21
    mov x2, x22
    bl md_table
9:  MD_OUT 128
pa_slash:                               // the backslash that ended the last line stands for itself
    tbnz x23, #63, 1f
    mov x0, x23
    add x1, x23, #1
    mov x2, #0
    b md_text
1:  ret

// md_table(x0 = columns, x1 = where its head begins, x2 = where its rows do) -> where it ends: parse_table
.p2align 2
md_table:
    MD_IN 80
    mov x19, x0
    mov x20, x2
    mov x0, x1
    mov x1, x19
    bl md_row_inner
    tbnz x0, #63, 8f
    MD_NODE x9, x1
    mov w10, #B_THEAD
    strb w10, [x9, #ND_BODY]
1:  mov x0, x20
    mov x1, x19
    bl md_row
    tbnz x0, #63, 2f
    mov x20, x0
    b 1b
2:  mov x0, x20
    bl md_pop
    mov x0, x20
    b 9f
8:  mov x9, #1                      // too many cells
    str x9, [x28, #MD_BAD]
    mov x0, x26
9:  MD_OUT 80

// md_row(x0 = at, x1 = columns) -> x0 where the row ends, or -1, x1 its node: parse_table_row
.p2align 2
md_row:
    MD_IN 128
    mov x19, x1
    mov x1, x0
    add x0, sp, #PA_LS
    bl ms_new
    add x0, sp, #PA_LS
    bl ms_containers
    ldr x9, [x28, #(MD_SPINE + 8)]
    cmp x0, x9
    b.ne 8f
    add x0, sp, #PA_LS
    bl ms_all_space
    ldr x20, [sp, #(PA_LS + LS_IX)]
    mov x0, x20
    mov x1, #1
    bl md_interrupt0
    cbnz x0, 8f
    mov x0, x20
    mov x1, x19
    bl md_row_inner
    b 9f
8:  mov x0, #-1
    mov x1, #0
9:  MD_OUT 128

// md_row_inner(x0 = at, x1 = columns) -> the same: parse_table_row_inner
#define RW_OLD 72
#define RW_FROM 80
.p2align 2
md_row_inner:
    MD_IN 96
    mov x19, x0
    mov x20, x1
    ldr x9, [x28, #MD_CUR]
    str x9, [sp, #RW_OLD]
    mov x1, #0
    mov x2, #B_TROW
    bl md_append
    mov x21, x0
    bl md_push
    mov x22, #0                     // cells
    mov x23, #0                     // the last one that counts
1:  cmp x19, x26
    b.hs 2f
    ldrb w9, [x27, x19]
    cmp w9, #'|'
    cinc x19, x19, eq
2:  str x19, [sp, #RW_FROM]
    mov x0, x19
    bl ms_ws
    mov x19, x0
    bl ms_eol
    tbz x0, #63, 4f
    ldr x0, [sp, #RW_FROM]
    mov x1, x19
    mov x2, #B_TCELL
    bl md_append
    mov x24, x0
    bl md_push
    mov x0, x19
    mov x1, #MODE_ACTIVE
    bl md_line
    mov x19, x0
    MD_NODE x9, x24
    str w0, [x9, #ND_END]
    bl md_pop0
    add x22, x22, #1
    cmp x22, x20
    csel x23, x24, x23, eq
    b 1b
4:  add x19, x19, x0
    cbnz x22, 5f
    ldr x9, [sp, #RW_OLD]
    cbz x9, 5f
    mov x0, x19
    bl md_pop
    ldr x10, [sp, #RW_OLD]
    MD_NODE x9, x10
    str wzr, [x9, #ND_NEXT]
    b 8f
5:  cmp x22, x20
    b.hs 6f
    ldr x9, [x28, #MD_MISSING]
    add x10, x9, #1
    str x10, [x28, #MD_MISSING]
    lsr x9, x9, #18
    cbnz x9, 7f
    mov x0, x19
    mov x1, x19
    mov x2, #B_TCELL
    bl md_append
    add x22, x22, #1
    b 5b
6:  cbz x23, 65f
    MD_NODE x9, x23
    str wzr, [x9, #ND_NEXT]
65: mov x0, x19
    bl md_pop
    mov x0, x19
    mov x1, x21
    b 9f
7:  mov x9, #1
    str x9, [x28, #MD_BAD]
8:  mov x0, #-1
    mov x1, #0
9:  MD_OUT 96

// md_block(x0 = at the beginning of a line) -> where the next block begins: parse_block
#define BL_LS 72
#define BL_SAVE 112
#define BL_TAG 152
.p2align 2
md_block:
    MD_IN 176
    mov x19, x0
    mov x1, x0
    add x0, sp, #BL_LS
    bl ms_new
    add x0, sp, #BL_LS
    bl ms_containers
    ldr x20, [x28, #(MD_SPINE + 8)]
    sub x20, x20, x0
1:  cbz x20, 2f
    mov x0, x19
    bl md_pop
    sub x20, x20, #1
    b 1b
2:  LS_COPY BL_SAVE, BL_LS          // containers that begin
    add x0, sp, #BL_LS
    mov x1, #4
    bl ms_upto
    mov x21, x0                     // columns before it
    cmp x0, #4
    b.hs 6f
    ldr x22, [sp, #(BL_LS + LS_IX)]
    mov x0, x22
    bl md_footnote
    cbz x0, 3f
    mov x19, x0
    mov x1, x0
    add x0, sp, #BL_LS
    bl ms_new
    b 2b
3:  add x0, sp, #BL_LS
    mov x1, x21
    bl ms_marker
    cbz x0, 5f
    ldr x23, [sp, #(BL_LS + LS_IX)] // behind the marker
    sub x0, x22, x21
    ldr x1, [x28, #MD_LM_CH]
    ldr x2, [x28, #MD_LM_NR]
    bl md_continue_list
    sub x0, x22, x21
    mov x1, x23
    mov x2, #B_ITEM
    bl md_append
    ldr x9, [x28, #MD_LM_IND]
    str w9, [x1, #ND_C]
    bl md_push
    mov x0, x23
    bl ms_blank
    tbnz x0, #63, 4f
    add x0, x0, x23
    b 45f
4:  add x0, sp, #BL_LS
    bl ms_task
    tbnz x0, #63, 2b
    mov x24, x0
    ldr x25, [sp, #(BL_LS + LS_IX)]
    mov x0, x25
    bl ms_blank
    tbz x0, #63, 42f
    add x0, sp, #BL_LS
    bl ms_all_space
    ldr x0, [sp, #(BL_LS + LS_IX)]
    add x1, x24, #1
    mov x2, x23
    mov x3, x25
    bl md_paragraph
    b 9f
42: str x0, [sp, #BL_TAG]
    mov x0, x23
    mov x1, x25
    mov x2, #B_TASK
    bl md_append
    strb w24, [x1, #ND_A]
    ldr x0, [sp, #BL_TAG]
    add x0, x0, x25
45: add x9, x0, #1
    str x9, [x28, #MD_BEGIN]
    b 9f
5:  add x0, sp, #BL_LS
    bl ms_quote
    cbz x0, 6f
    mov x0, x19
    bl md_finish_list
    mov x0, x22
    mov x1, #0
    mov x2, #B_QUOTE
    bl md_append
    bl md_push
    b 2b
6:  LS_COPY BL_LS, BL_SAVE
    ldr x22, [sp, #(BL_LS + LS_IX)]
    mov x0, x22
    bl ms_blank
    tbnz x0, #63, 7f
    add x22, x22, x0                // a blank line
    bl md_up
    cbz x0, 62f
    MD_NODE x9, x0
    ldrb w10, [x9, #ND_BODY]
    cmp w10, #B_QUOTE
    b.eq 63f
    cmp w10, #B_ITEM
    b.ne 62f
    ldr x10, [x28, #MD_BEGIN]
    cbz x10, 62f
    str wzr, [x9, #ND_C]
62: mov x9, #1
    str x9, [x28, #MD_BLANK]
63: mov x0, x22
    b 9f
7:  ldr x20, [sp, #(BL_LS + LS_REM)]
    add x0, sp, #BL_LS
    mov x1, #4
    bl ms_upto
    mov x21, x0                     // columns before it
    ldr x22, [sp, #(BL_LS + LS_IX)]
    cmp x0, #4
    b.ne 71f
    mov x0, x19
    bl md_finish_list
    mov x0, x22
    ldr x1, [sp, #(BL_LS + LS_REM)]
    bl md_indented
    b 9f
71: ldrb w9, [x27, x22]
    cmp w9, #'<'
    b.ne 75f
    add x0, x22, #1
    bl ms_html_end
    stp x0, x1, [sp, #BL_TAG]
    cbnz x0, 74f
    add x0, x22, #1
    bl ms_html6
    cbnz x0, 74f
    mov x0, x22
    mov x1, #0
    bl ms_tag
    tbnz x0, #63, 75f
    bl ms_blank
    tbnz x0, #63, 75f
74: mov x0, x19
    bl md_finish_list
    mov x0, x22
    ldp x1, x2, [sp, #BL_TAG]
    mov x3, x20
    mov x4, x21
    bl md_html
    b 9f
75: mov x0, x22
    bl ms_hrule
    tbnz x0, #63, 76f
    add x23, x22, x0
    mov x0, x19
    bl md_finish_list
    mov x0, x22
    mov x1, x23
    mov x2, #B_RULE
    bl md_append
    mov x0, x23
    b 9f
76: mov x0, x22
    bl ms_atx
    cbz x0, 77f
    mov x23, x0
    mov x0, x19
    bl md_finish_list
    mov x0, x22
    mov x1, x23
    bl md_atx
    b 9f
77: mov x0, x22
    bl ms_fence
    cbz x0, 78f
    mov x23, x0
    mov x24, x1
    mov x0, x19
    bl md_finish_list
    mov x0, x22
    mov x1, x21
    mov x2, x24
    mov x3, x23
    bl md_fenced
    b 9f
78: ldr x22, [sp, #(BL_LS + LS_IX)] // definitions of links
    mov x0, x22
    bl md_refdef
    cbz x0, 8f
    add x23, x22, x0
    mov x0, x23
    bl ms_blank
    tbnz x0, #63, 79f
    add x23, x23, x0
    mov x0, x23
    add x1, sp, #BL_LS
    bl md_lazy
    cbz x0, 79f
    mov x19, x23
    b 78b
79: mov x0, x19
    bl md_finish_list
    mov x0, x23
    b 9f
8:  mov x0, x22
    mov x1, #0
    bl md_paragraph
9:  MD_OUT 176

// md_blocks(): the first pass
.p2align 2
md_blocks:
    MD_IN 80
    mov x19, #0
    mov x0, #0
    mov x1, #0
    mov x2, #0
    bl md_new                       // number 0 is none
1:  cmp x19, x26
    b.hs 2f
    mov x0, x19
    bl md_block
    mov x19, x0
    ldr x9, [x28, #MD_BAD]
    cbz x9, 1b
2:  ldr x9, [x28, #(MD_SPINE + 8)]
    cbz x9, 9f
    mov x0, x19
    bl md_pop
    b 2b
9:  MD_OUT 80

// ---- within a block: parse.rs ----

// ms_nodes_to(x0 = a node or 0, x1 = at) -> the first from there on that ends behind it, or 0: scan_nodes_to_ix
.p2align 2
ms_nodes_to:
    ldr x9, [x28, #MD_NODES]
1:  cbz x0, 2f
    add x10, x9, x0, lsl #5
    ldr w11, [x10, #ND_END]
    cmp x11, x1
    b.hi 2f
    ldr w0, [x10, #ND_NEXT]
    b 1b
2:  ret

// ms_find(x0 = at, x1 = a sign) -> where it stands next, or the end
.p2align 2
ms_find:
1:  cmp x0, x26
    b.hs 2f
    ldrb w9, [x27, x0]
    cmp w9, w1
    b.eq 2f
    add x0, x0, #1
    b 1b
2:  ret

// ms_is(x0 = at, x1 = a sign) -> 1 if it stands there
.p2align 2
ms_is:
    cmp x0, x26
    b.hs 1f
    ldrb w9, [x27, x0]
    cmp w9, w1
    cset x0, eq
    ret
1:  mov x0, #0
    ret

// ms_autolink(x0 = behind a <) -> behind the > of a link or an address, or -1: scan_autolink
.p2align 2
ms_autolink:
    MD_IN 80
    mov x19, x0
    mov x20, x0
    cmp x0, x26
    b.hs 4f
    ldrb w0, [x27, x20]
    bl ms_letters
    cmp x0, #1
    b.ne 4f
1:  add x20, x20, #1
    cmp x20, x26
    b.hs 4f
    ldrb w0, [x27, x20]
    cmp w0, #':'
    b.eq 2f
    cmp w0, #'.'
    b.eq 1b
    cmp w0, #'-'
    b.eq 1b
    cmp w0, #'+'
    b.eq 1b
    bl ms_letters
    cbnz x0, 1b
    b 4f
2:  sub x9, x20, x19                // 2 to 32 letters
    sub x9, x9, #2
    cmp x9, #30
    b.hi 4f
3:  add x20, x20, #1
    cmp x20, x26
    b.hs 4f
    ldrb w9, [x27, x20]
    cmp w9, #'>'
    b.eq 7f
    cmp w9, #' '
    b.ls 4f
    cmp w9, #'<'
    b.ne 3b
4:  mov x20, x19                    // an address: scan_email
5:  cmp x20, x26
    b.hs 8f
    ldrb w21, [x27, x20]
    cmp w21, #'@'
    b.eq 51f
    mov w0, w21
    bl ms_letters
    cbnz x0, 50f
    ADDR x10, md_mail
52: ldrb w9, [x10], #1
    cbz w9, 8f
    cmp w9, w21
    b.ne 52b
50: add x20, x20, #1
    b 5b
51: cmp x20, x19
    b.eq 8f
    add x20, x20, #1
53: mov x21, x20                    // a part of the host's name
54: cmp x20, x26
    b.hs 56f
    ldrb w0, [x27, x20]
    cmp w0, #'-'
    b.ne 55f
    cmp x20, x21
    b.eq 8f
    b 57f
55: bl ms_letters
    cbz x0, 56f
57: add x20, x20, #1
    b 54b
56: sub x9, x20, x21
    cbz x9, 8f
    cmp x9, #63
    b.hi 8f
    sub x9, x20, #1
    ldrb w9, [x27, x9]
    cmp w9, #'-'
    b.eq 8f
    cmp x20, x26
    b.hs 8f
    ldrb w9, [x27, x20]
    cmp w9, #'.'
    b.ne 58f
    add x20, x20, #1
    b 53b
58: cmp w9, #'>'
    b.ne 8f
7:  add x0, x20, #1
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80

// ms_inline_html(x0 = behind a <) -> behind the > that ends it, or -1: scan_inline_html
.p2align 2
ms_inline_html:
    MD_IN 80
    mov x19, x0
    cmp x0, x26
    b.hs 8f
    ldrb w9, [x27, x0]
    cmp w9, #'!'
    b.eq 1f
    cmp w9, #'?'
    b.eq 6f
    sub x0, x0, #1
    mov x1, #1
    bl ms_tag
    b 9f
1:  add x19, x19, #1
    cmp x19, x26
    b.hs 8f
    ldrb w0, [x27, x19]
    add x19, x19, #1
    cmp w0, #'-'
    b.eq 2f
    cmp w0, #'['
    b.eq 4f
    bl ms_letters
    cmp x0, #1
    b.ne 8f
    ldr x9, [x28, #MD_G_DECL]
    cmp x19, x9
    b.ls 8f
    mov x0, x19
    mov x1, #'>'
    bl ms_find
    add x9, x0, #1
    cmp x0, x26
    b.lo 7f
    str x0, [x28, #MD_G_DECL]
    b 8f
2:  ldr x9, [x28, #MD_G_COMMENT]
    cmp x19, x9
    b.ls 8f
    mov x0, x19
    mov x1, #'-'
    bl ms_is
    cbz x0, 8f
    sub x19, x19, #1
3:  mov x0, x19
    mov x1, #'-'
    bl ms_find
    cmp x0, x26
    b.hs 8f
    add x19, x0, #1
    str x19, [x28, #MD_G_COMMENT]
    mov x0, x19
    ADDR x1, md_e_arrow
    mov x2, #2
    bl ms_begins
    cbz x0, 3b
    add x9, x19, #2
    b 7f
4:  ldr x9, [x28, #MD_G_CDATA]
    cmp x19, x9
    b.ls 8f
    mov x0, x19
    ADDR x1, md_l_cdata
    mov x2, #6
    bl ms_begins
    cbz x0, 8f
    add x0, x19, #6
    mov x1, #']'
    bl ms_find
    mov x19, x0
    mov x1, #']'
    bl ms_repeat
    add x19, x19, x0
    cbz x0, 5f
    mov x0, x19
    mov x1, #'>'
    bl ms_is
    add x9, x19, #1
    cbnz x0, 7f
5:  str x19, [x28, #MD_G_CDATA]
    b 8f
6:  add x19, x19, #1                // <? .. ?>
    ldr x9, [x28, #MD_G_PROC]
    cmp x19, x9
    b.ls 8f
65: mov x0, x19
    mov x1, #'?'
    bl ms_find
    cmp x0, x26
    b.hs 66f
    add x19, x0, #1
    mov x0, x19
    mov x1, #'>'
    bl ms_is
    cbz x0, 65b
    add x9, x19, #1
    b 7f
66: str x19, [x28, #MD_G_PROC]
    b 8f
7:  mov x0, x9
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80

// ms_title(x0 = at, x1 = the node there) -> behind the title of a link, or -1: scan_link_title
.p2align 2
ms_title:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    cmp x0, x26
    b.hs 8f
    ldrb w21, [x27, x0]             // what opens it
    mov w22, w21                    // and closes it
    cmp w21, #'"'
    b.eq 1f
    cmp w21, #'\''
    b.eq 1f
    cmp w21, #'('
    b.ne 8f
    mov w22, #')'
1:  bl md_in_table
    mov x23, x0
    add x19, x19, #1
2:  cmp x19, x26
    b.hs 8f
    ldrb w9, [x27, x19]
    cmp w9, w22
    b.eq 7f
    cmp w9, w21
    b.eq 8f
    cmp w9, #10
    b.eq 3f
    cmp w9, #13
    b.eq 3f
    cmp w9, #'&'
    b.eq 4f
    cmp w9, #'\\'
    b.eq 5f
25: add x19, x19, #1
    b 2b
3:  mov x0, x20
    add x1, x19, #1
    bl ms_nodes_to
    cbz x0, 25b
    MD_NODE x9, x0
    ldr w9, [x9, #ND_START]
    cmp x9, x19
    b.ls 25b
    mov x19, x9
    b 2b
4:  mov x0, x19
    bl ms_entity
    cbz x0, 25b
    add x19, x19, x0
    b 2b
5:  cbz x23, 55f
    add x9, x19, #2
    cmp x9, x26
    b.hs 55f
    ldrb w10, [x27, x9]
    cmp w10, #'|'
    b.ne 55f
    sub x10, x9, #1
    ldrb w10, [x27, x10]
    cmp w10, #'\\'
    b.ne 55f
    mov x19, x9
55: add x9, x19, #1
    cmp x9, x26
    b.hs 25b
    ldrb w0, [x27, x9]
    bl ms_sign
    add x19, x19, x0
    b 25b
7:  add x0, x19, #1
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80

// ms_inline_link(x0 = behind a ], x1 = the node there) -> behind (where "title"), with MD_DEST, or -1: scan_inline_link
.p2align 2
ms_inline_link:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x1, #'('
    bl ms_is
    cbz x0, 8f
    add x19, x19, #1
    bl il_apart
    mov x0, x19
    bl ms_link_dest
    tbnz x0, #63, 8f
    add x19, x19, x0
    mov x0, x1
    mov x1, x2
    bl md_unescape
    bl il_apart
    mov x0, x19
    mov x1, x20
    bl ms_title
    tbnz x0, #63, 1f
    mov x19, x0
    bl il_apart
1:  mov x0, x19
    mov x1, #')'
    bl ms_is
    cbz x0, 8f
    add x0, x19, #1
    b 9f
8:  mov x0, #-1
9:  MD_OUT 80
il_apart:                               // x19 behind white space with one line's end at most
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, x19
    bl ms_ws
    mov x19, x0
    bl ms_eol
    tbnz x0, #63, 1f
    add x0, x0, x19
    bl ms_skip
    mov x19, x0
1:  mov x0, x19
    bl ms_ws
    mov x19, x0
    ldp x29, x30, [sp], #16
    ret

// ms_reflabel(x0 = at) -> x0 behind the ] of a label there, with MD_LABEL, or 0, x1 = 1 if it is a footnote's: scan_link_label
.p2align 2
ms_reflabel:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x9, x0, #1
    cmp x9, x26
    b.hs 8f
    ldrb w10, [x27, x0]
    cmp w10, #'['
    b.ne 8f
    ldrb w10, [x27, x9]
    cmp w10, #'^'
    b.ne 2f
    add x0, x19, #2
    mov x1, #']'
    bl ms_is
    cbnz x0, 2f
    add x0, x19, #2
    mov x1, #0
    bl ms_label
    cbz x0, 2f
    add x0, x0, x19
    add x0, x0, #2
    mov x1, #1
    b 9f
2:  add x0, x19, #1
    mov x1, #2
    bl ms_label
    cbz x0, 8f
    add x0, x0, x19
    add x0, x0, #1
    mov x1, #0
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// md_code_span(x0 = the node that opens it, x1 = the one that closes it, x2 = a backslash is before it): make_code_span
.p2align 2
md_code_span:
    MD_IN 96
    str x26, [sp, #72]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    MD_NODE x9, x0
    ldr w22, [x9, #ND_END]          // at
    MD_NODE x9, x1
    ldr w26, [x9, #ND_START]
    bl md_in_table
    mov x25, x0
    sub x0, x26, x22
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, x0
1:  cmp x22, x26
    b.hs 4f
    ldrb w9, [x27, x22]
    add x22, x22, #1
    cmp w9, #10
    b.eq 2f
    cmp w9, #13
    b.eq 2f
    cmp w9, #'\\'
    b.ne 15f
    cbz x25, 15f
    cmp x22, x26
    b.hs 15f
    ldrb w10, [x27, x22]
    cmp w10, #'|'
    b.ne 15f
    mov w9, w10
    add x22, x22, #1
15: strb w9, [x24], #1
    b 1b
2:  mov w9, #' '
    strb w9, [x24], #1
    mov x0, x22
    bl ms_skip
    mov x22, x0
    b 1b
4:  mov x9, x23                     // only spaces?
5:  cmp x9, x24
    b.hs 6f
    ldrb w10, [x9], #1
    cmp w10, #' '
    b.eq 5b
    ldrb w9, [x23]
    cmp w9, #' '
    b.ne 6f
    ldrb w9, [x24, #-1]
    cmp w9, #' '
    b.ne 6f
    add x23, x23, #1
    sub x24, x24, #1
6:  sub x24, x24, x23
    MD_NODE x9, x19
    MD_NODE x10, x20
    mov w11, #B_CODE
    cbz x21, 7f
    mov w12, #B_TEXT
    strb w12, [x9, #ND_BODY]
    mov w12, #1
    strb w12, [x9, #ND_A]
    ldr w12, [x9, #ND_START]
    add w12, w12, #1
    str w12, [x9, #ND_END]
    str w12, [x10, #ND_START]
    str w20, [x9, #ND_NEXT]
    mov x9, x10
    b 8f
7:  ldr w12, [x10, #ND_END]
    str w12, [x9, #ND_END]
    ldr w12, [x10, #ND_NEXT]
    str w12, [x9, #ND_NEXT]
8:  strb w11, [x9, #ND_BODY]
    str x23, [x9, #ND_D]
    str w24, [x9, #ND_C]
    ldr x26, [sp, #72]
    MD_OUT 96

// md_inline1(): links, code and HTML in the current node and those behind it: handle_inline_pass1
#define IN_TEXT_END 72
#define IN_TO 80
#define IN_AFTER 88
#define IN_BLOCK_END 96
.p2align 2
md_inline1:
    MD_IN 112
    str x26, [sp, #IN_TEXT_END]
    bl md_up
    MD_NODE x9, x0
    ldr w26, [x9, #ND_END]
    ldr x19, [x28, #MD_CUR]
    mov x20, #0                     // the one before it
1:  cbz x19, 90f
    MD_NODE x21, x19
    ldrb w9, [x21, #ND_BODY]
    cmp w9, #B_M_CODE
    b.eq 20f
    cmp w9, #B_M_HTML
    b.eq 10f
    cmp w9, #B_M_OPEN
    b.eq 30f
    cmp w9, #B_M_IMAGE
    b.eq 31f
    cmp w9, #B_M_CLOSE
    b.eq 40f
2:  mov x20, x19
    MD_NODE x21, x19
    ldr w19, [x21, #ND_NEXT]
    b 1b
3:  MD_NODE x21, x19                // it is only text
    mov w9, #B_TEXT
    strb w9, [x21, #ND_BODY]
    strb wzr, [x21, #ND_A]
    b 2b
10: ldr w22, [x21, #ND_NEXT]        // a <
    cbz x22, 3b
    MD_NODE x9, x22
    ldr w23, [x9, #ND_START]
    mov x0, x23
    bl ms_autolink
    tbnz x0, #63, 12f
    mov x24, x0
    mov x1, x0
    mov x0, x22
    bl ms_nodes_to
    mov x25, x0
    MD_NODE x21, x19
    ldr w0, [x21, #ND_START]
    add x0, x0, #1
    sub x1, x24, #1
    mov x2, #B_TEXT
    bl md_new
    MD_NODE x21, x19
    str w0, [x21, #ND_CHILD]
    mov w9, #B_LINK
    add x10, x27, x23
    str x10, [x21, #ND_D]
    sub x10, x24, x23
    sub x10, x10, #1
    str w10, [x21, #ND_C]
11: strb w9, [x21, #ND_BODY]
    str w24, [x21, #ND_END]
    str w25, [x21, #ND_NEXT]
    mov x20, x19
    mov x19, x25
    cbz x19, 90f
    MD_NODE x9, x19
    ldr w10, [x9, #ND_START]
    cmp x10, x24
    b.hs 1b
    str w24, [x9, #ND_START]
    b 1b
12: mov x0, x23
    bl ms_inline_html
    tbnz x0, #63, 3b
    mov x24, x0
    mov x1, x0
    mov x0, x22
    bl ms_nodes_to
    mov x25, x0
    MD_NODE x21, x19
    mov w9, #B_INHTML
    b 11b
20: ldr w22, [x21, #ND_C]           // signs `
    ldrb w23, [x21, #ND_A]
    sub x22, x22, x23
    cbz x22, 3b
    ldr x9, [x28, #(MD_CODES + 8)]
    cbnz x9, 25f
    ldr w24, [x21, #ND_NEXT]
21: cbz x24, 3b
    MD_NODE x9, x24
    ldrb w10, [x9, #ND_BODY]
    cmp w10, #B_M_CODE
    b.ne 24f
    ldr w25, [x9, #ND_C]
    cmp x25, x22
    b.eq 23f
    ldr x9, [x28, #MD_CODES_SEEN]
    cbnz x9, 22f
    mov x9, #1
    str x9, [x28, #MD_CODES_SEEN]
    b 24f
22: add x0, x28, #MD_CODES
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #MD_CODES]
    add x9, x9, x10, lsl #4
    stp x25, x24, [x9]
    add x10, x10, #1
    str x10, [x28, #(MD_CODES + 8)]
24: MD_NODE x9, x24
    ldr w24, [x9, #ND_NEXT]
    b 21b
23: mov x0, x19
    mov x1, x24
    mov x2, x23
    bl md_code_span
    str xzr, [x28, #(MD_CODES + 8)]
    str xzr, [x28, #MD_CODES_SEEN]
    b 2b
25: ldp x9, x10, [x28, #MD_CODES]   // the next one with as many
26: cbz x10, 3b
    ldp x11, x12, [x9]
    cmp x11, x22
    b.ne 27f
    str xzr, [x9]
    cmp x12, x19
    b.hi 28f
27: add x9, x9, #16
    sub x10, x10, #1
    b 26b
28: mov x0, x19
    mov x1, x12
    mov x2, x23
    bl md_code_span
    b 2b
30: mov x22, #1                     // a [
    b 32f
31: mov x22, #2                     // a ![
32: add x0, x28, #MD_LINKS
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #MD_LINKS]
    add x9, x9, x10, lsl #4
    stp x19, x22, [x9]
    add x10, x10, #1
    str x10, [x28, #(MD_LINKS + 8)]
    b 3b
40: ldrb w25, [x21, #ND_A]          // a ]
    mov w9, #B_TEXT
    strb w9, [x21, #ND_BODY]
    strb wzr, [x21, #ND_A]
    ldp x9, x10, [x28, #MD_LINKS]
    cbz x10, 2b
    sub x10, x10, #1
    str x10, [x28, #(MD_LINKS + 8)]
    ldr x11, [x28, #MD_LINKS_OFF]
    cmp x11, x10
    csel x11, x11, x10, lo
    str x11, [x28, #MD_LINKS_OFF]
    add x9, x9, x10, lsl #4
    ldp x22, x23, [x9]              // what opened it: 1 a link, 2 an image, 0 a link around another one
    cmp x23, #2
    b.eq 41f
    bl md_up
    MD_NODE x9, x0
    ldrb w9, [x9, #ND_BODY]
    cmp w9, #B_LINK
    b.eq 2b
    cbz x23, 2b
41: MD_NODE x21, x19
    ldr w24, [x21, #ND_NEXT]
    ldr w0, [x21, #ND_END]
    mov x1, x24
    bl ms_inline_link
    tbnz x0, #63, 50f
    str x0, [sp, #IN_TO]
    mov x1, x0
    mov x0, x24
    bl ms_nodes_to
    mov x24, x0
    cbz x20, 42f
    MD_NODE x9, x20
    str wzr, [x9, #ND_NEXT]
42: mov x19, x22
    MD_NODE x21, x19
    ldp x9, x10, [x28, #MD_DEST]
    str x9, [x21, #ND_D]
    str w10, [x21, #ND_C]
    ldr w9, [x21, #ND_NEXT]
    str w9, [x21, #ND_CHILD]
    str w24, [x21, #ND_NEXT]
    ldr x9, [sp, #IN_TO]
    cbz x24, 43f
    MD_NODE x10, x24
    ldr w11, [x10, #ND_START]
    cmp x11, x9
    b.hs 43f
    str w9, [x10, #ND_START]
43: MD_NODE x21, x19
    ldr x9, [sp, #IN_TO]
    str w9, [x21, #ND_END]
    mov w9, #B_LINK
    cmp x23, #2
    b.ne 44f
    mov w9, #B_IMAGE
    strb w9, [x21, #ND_BODY]
    b 2b
44: strb w9, [x21, #ND_BODY]
    ldp x9, x10, [x28, #MD_LINKS]   // no link around this one
    ldr x11, [x28, #MD_LINKS_OFF]
    str x10, [x28, #MD_LINKS_OFF]
45: cmp x11, x10
    b.hs 2b
    add x12, x9, x11, lsl #4
    ldr x13, [x12, #8]
    cmp x13, #1
    csel x13, xzr, x13, eq
    str x13, [x12, #8]
    add x11, x11, #1
    b 45b
50: str x24, [sp, #IN_AFTER]        // is it a reference? scan_reference
    cbz x24, 55f
    MD_NODE x9, x24
    ldr w0, [x9, #ND_START]
    ldr w10, [x9, #ND_NEXT]
    add x11, x0, #1
    cmp x11, x26
    b.hs 55f
    ldrb w12, [x27, x0]
    cmp w12, #'['
    b.ne 55f
    ldrb w12, [x27, x11]
    cmp w12, #']'
    b.ne 51f
    MD_NODE x9, x10
    ldr w9, [x9, #ND_NEXT]
    str x9, [sp, #IN_AFTER]
    b 55f
51: bl ms_reflabel
    cbz x0, 55f
    cbnz x1, 55f
    str x0, [sp, #IN_TO]
    sub x1, x0, #1
    mov x0, x24
    bl ms_nodes_to
    cbz x0, 2b
    MD_NODE x9, x0
    mov w10, #B_M_CLOSE
    strb w10, [x9, #ND_BODY]
    strb wzr, [x9, #ND_A]
    ldr w10, [x9, #ND_NEXT]
    str x10, [sp, #IN_AFTER]
    b 60f
55: cbz x25, 2b                     // its own text is the label
    MD_NODE x9, x22
    ldr w0, [x9, #ND_END]
    sub x0, x0, #1
    str x26, [sp, #IN_BLOCK_END]
    MD_NODE x21, x19
    ldr w26, [x21, #ND_END]
    bl ms_reflabel
    mov x9, x26
    ldr x26, [sp, #IN_BLOCK_END]
    cbz x0, 2b
    cmp x0, x9
    b.ne 2b
    str x0, [sp, #IN_TO]
    cbnz x1, 70f
60: add x0, x28, #MD_LABEL
    add x1, x28, #MD_REFS
    mov x2, #32
    bl md_find_label
    cbz x0, 2b
    ldp x9, x10, [x0, #16]
    MD_NODE x21, x22
    str x9, [x21, #ND_D]
    str w10, [x21, #ND_C]
    ldr x11, [x28, #MD_LIMIT]
    ldr x12, [x28, #MD_TITLE_N]
    add x12, x12, x10
    subs x11, x11, x12
    b.hi 61f
    mov x9, #1                      // near br's limit
    str x9, [x28, #MD_BAD]
    b 90f
61: str x11, [x28, #MD_LIMIT]
    ldr w10, [x21, #ND_NEXT]
    ldr x11, [sp, #IN_AFTER]
    str w11, [x21, #ND_NEXT]
    cmp x10, x19
    b.eq 62f
    str w10, [x21, #ND_CHILD]
    cbz x20, 62f
    MD_NODE x9, x20
    str wzr, [x9, #ND_NEXT]
62: mov x19, x22
    b 43b
70: add x0, x28, #MD_LABEL          // a footnote's number
    add x1, x28, #MD_NOTES
    mov x2, #16
    bl md_find_label
    cbz x0, 2b
    cmp x23, #2
    b.ne 72f
    MD_NODE x9, x22
    MD_NODE x10, x19
    str w19, [x9, #ND_NEXT]
    str wzr, [x9, #ND_CHILD]
    mov w11, #B_SYNTH
    strb w11, [x9, #ND_BODY]
    ADDR x11, md_l_bang
    str x11, [x9, #ND_D]
    mov w11, #1
    str w11, [x9, #ND_C]
    ldr w11, [x9, #ND_START]
    add w11, w11, #1
    str w11, [x9, #ND_END]
    str w11, [x10, #ND_START]
    mov x22, x19
72: MD_NODE x9, x22
    str w24, [x9, #ND_NEXT]
    str wzr, [x9, #ND_CHILD]
    mov w11, #B_FNREF
    strb w11, [x9, #ND_BODY]
    ldr x11, [sp, #IN_TO]
    str w11, [x9, #ND_END]
    mov x20, x22
    mov x19, x24
    str xzr, [x28, #(MD_LINKS + 8)]
    str xzr, [x28, #MD_LINKS_OFF]
    b 1b
90: str xzr, [x28, #(MD_LINKS + 8)]
    str xzr, [x28, #MD_LINKS_OFF]
    str xzr, [x28, #(MD_CODES + 8)]
    str xzr, [x28, #MD_CODES_SEEN]
    ldr x26, [sp, #IN_TEXT_END]
    MD_OUT 112

// md_as_text(x0 = the first node of a run, x1 = how many)
.p2align 2
md_as_text:
    MD_NODE x9, x0
    mov w10, #B_TEXT
1:  cbz x1, 2f
    strb w10, [x9, #ND_BODY]
    strb wzr, [x9, #ND_A]
    add x9, x9, #ND_SIZE
    sub x1, x1, #1
    b 1b
2:  ret

// md_bound(x0 = a sign, x1 = length of its run) -> x0 the lower bound for a run that can both open and close, x1 the other one, or the same: addresses
.p2align 2
md_bound:
    add x9, x28, #MD_BOUNDS
    cmp x0, #'~'
    b.eq 1f
    mov x10, #3
    udiv x11, x1, x10
    msub x11, x11, x10, x1
    mov x12, #6
    mov x13, #2
    cmp x0, #'_'
    csel x12, x12, x13, eq
    cset x13, ne                    // 0 for _, 1 for *
    add x11, x11, x12
    add x0, x9, x11, lsl #3
    add x1, x9, x13, lsl #3
    ret
1:  add x0, x9, #40
    mov x1, x0
    ret

// md_match(x0 = a sign, x1 = length of its run, x2 = it can both open and close, x3 = EL * for the answer) -> 1 if something matches: find_match
.p2align 2
md_match:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl md_bound
    ldr x9, [x0]
    ldr x10, [x1]
    cmp x9, x10
    csel x10, x9, x10, lo
    cmp x21, #0
    csel x23, x9, x10, ne
    ldp x9, x24, [x28, #MD_INL]
    cmp x23, x24
    csel x23, x23, x24, lo
    mov x25, x24
1:  cmp x25, x23
    b.ls 7f
    sub x25, x25, #1
    mov x10, #EL_SIZE
    madd x10, x25, x10, x9
    ldr x11, [x10, #EL_C]
    cmp x11, x19
    b.ne 1b
    ldr x11, [x10, #EL_RUN]
    cmp x19, #'~'
    b.ne 2f
    cmp x11, x20
    b.ne 1b
2:  ldr x12, [x10, #EL_BOTH]
    orr x12, x12, x21
    cbz x12, 3f
    mov x13, #3
    add x11, x11, x20
    udiv x12, x11, x13
    msub x12, x12, x13, x11
    cbnz x12, 3f
    udiv x12, x20, x13
    msub x12, x12, x13, x20
    cbnz x12, 1b
3:  ldp x11, x12, [x10]             // it is this one
    stp x11, x12, [x22]
    ldp x11, x12, [x10, #16]
    stp x11, x12, [x22, #16]
    ldr x11, [x10, #32]
    str x11, [x22, #32]
    add x21, x10, #EL_SIZE          // those above it are text
    sub x23, x24, x25
4:  sub x23, x23, #1
    cbz x23, 5f
    ldp x0, x1, [x21]
    add x21, x21, #EL_SIZE
    bl md_as_text
    b 4b
5:  str x25, [x28, #(MD_INL + 8)]
    add x9, x28, #MD_BOUNDS
    mov x10, #9
6:  ldr x11, [x9]
    cmp x11, x25
    csel x11, x11, x25, lo
    str x11, [x9], #8
    subs x10, x10, #1
    b.ne 6b
    mov x0, #1
    b 9f
7:  mov x0, x19
    mov x1, x20
    bl md_bound
    cmp x19, #'_'
    b.ne 75f
    cmp x21, #0
    csel x0, x0, x1, ne
    str x24, [x0]
    b 8f
75: str x24, [x0]
    cbnz x21, 8f
    str x24, [x1]
8:  mov x0, #0
9:  MD_OUT 80

// md_opens(x0 = node, x1 = how many, x2 = length of the run, x3 = sign, x4 = it can both open and close): InlineStack::push
.p2align 2
md_opens:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    ldr x10, [x28, #(MD_INL + 8)]
    cmp x3, #'~'
    b.ne 1f
    ldr x9, [x28, #(MD_BOUNDS + 40)]
    cmp x9, x10
    csel x9, x9, x10, lo
    str x9, [x28, #(MD_BOUNDS + 40)]
1:  add x0, x28, #MD_INL
    mov x1, #EL_SIZE
    bl md_grow
    ldp x9, x10, [x28, #MD_INL]
    mov x11, #EL_SIZE
    madd x9, x10, x11, x9
    stp x19, x20, [x9]
    stp x21, x22, [x9, #16]
    str x23, [x9, #32]
    add x10, x10, #1
    str x10, [x28, #(MD_INL + 8)]
    MD_OUT 80

// md_inline2(): emphasis: handle_emphasis_and_hard_break
#define IE_OPENS 72
#define IE_EL 80
.p2align 2
md_inline2:
    MD_IN 128
    ldr x19, [x28, #MD_CUR]
    mov x20, #0
1:  cbz x19, 9f
    MD_NODE x9, x19
    ldrb w10, [x9, #ND_BODY]
    cmp w10, #B_M_EMPH
    b.eq 3f
    cmp w10, #B_HARD
    b.ne 2f
    ldrb w11, [x9, #ND_A]
    cbz w11, 2f
    ldr w11, [x9, #ND_NEXT]
    cbnz w11, 2f
    mov w11, #B_SYNTH
    strb w11, [x9, #ND_BODY]
    mov w11, #1
    str w11, [x9, #ND_C]
    ADDR x11, md_l_backslash
    str x11, [x9, #ND_D]
2:  mov x20, x19
    ldr w19, [x9, #ND_NEXT]
    b 1b
3:  ldr w21, [x9, #ND_C]            // how many are left
    mov x22, x21                    // the run
    ldr w10, [x9, #ND_START]
    ldrb w23, [x27, x10]
    ldrb w10, [x9, #ND_A]
    str x10, [sp, #IE_OPENS]
    ldrb w11, [x9, #ND_B]
    and x24, x10, x11
    cbz x11, 8f
4:  mov x0, x23
    mov x1, x22
    mov x2, x24
    add x3, sp, #IE_EL
    bl md_match
    cbz x0, 8f
    ldr x9, [x28, #MD_NODES]
    cbz x20, 41f
    add x10, x9, x20, lsl #5
    str wzr, [x10, #ND_NEXT]
41: ldp x10, x11, [sp, #IE_EL]
    cmp x21, x11
    csel x25, x21, x11, lo          // so many match
    add x11, x11, x10               // where it begins, for the next one from inside
    sub x20, x11, x25               // and in the end
    sub x12, x19, #1                // where it ends
5:  cmp x11, x20
    b.ls 6f
    sub x14, x11, x20
    mov x13, #1
    cmp x14, #1
    cinc x13, x13, hi               // two of them, or one
    add x14, x13, #(B_EMPH - 1)
    mov x10, #B_STRIKE
    cmp x23, #'~'
    csel x14, x10, x14, eq
    add x12, x12, x13
    sub x13, x11, x13
    add x10, x9, x12, lsl #5
    ldr w0, [x10, #ND_END]
    add x10, x9, x13, lsl #5
    strb w14, [x10, #ND_BODY]
    str w0, [x10, #ND_END]
    str w11, [x10, #ND_CHILD]
    str wzr, [x10, #ND_NEXT]
    mov x11, x13
    b 5b
6:  add x10, x19, x25
    sub x10, x10, #1
    add x10, x9, x10, lsl #5
    ldr w19, [x10, #ND_NEXT]
    add x10, x9, x20, lsl #5
    str w19, [x10, #ND_NEXT]
    ldp x0, x1, [sp, #IE_EL]
    cmp x1, x25
    b.ls 7f
    sub x1, x1, x25
    ldp x2, x3, [sp, #(IE_EL + 16)]
    ldr x4, [sp, #(IE_EL + 32)]
    bl md_opens
7:  sub x21, x21, x25
    cbnz x21, 4b
    b 1b
8:  mov x0, x19
    mov x1, x21
    ldr x9, [sp, #IE_OPENS]
    cbz x9, 85f
    mov x2, x22
    mov x3, x23
    mov x4, x24
    bl md_opens
    b 86f
85: bl md_as_text
86: add x20, x19, x21
    sub x20, x20, #1
    MD_NODE x9, x20
    ldr w19, [x9, #ND_NEXT]
    b 1b
9:  ldp x19, x20, [x28, #MD_INL]    // what is still open is text
10: cbz x20, 11f
    ldp x0, x1, [x19]
    add x19, x19, #EL_SIZE
    bl md_as_text
    sub x20, x20, #1
    b 10b
11: str xzr, [x28, #(MD_INL + 8)]
    add x9, x28, #MD_BOUNDS
    mov x10, #9
12: str xzr, [x9], #8
    subs x10, x10, #1
    b.ne 12b
    MD_OUT 128

// ---- drawing: rich_rust's renderables/markdown.rs ----

// em_put(x0 = style, x1 = p, x2 = n): one piece
.p2align 2
em_put:
    mov x9, #1
    str x9, [x28, #EM_SEGS]
    mov x3, x2
    mov x2, x1
    mov x1, x0
    ldr x0, [x28, #EM_TXT]
    b SYM(txt_add)
.macro EM_SAY style, label
    mov x0, #\style
    ADDR x1, \label
    mov x2, #\label\()_len
    bl em_put
.endm

// em_apart(): a line's end, if anything was drawn
.p2align 2
em_apart:
    ldr x9, [x28, #EM_SEGS]
    cbz x9, 1f
    mov x0, #PC_PLAIN
    ADDR x1, md_l_nl
    mov x2, #1
    b em_put
1:  ret

// em_style() -> the style now, or PC_PLAIN
.p2align 2
em_style:
    ldp x9, x10, [x28, #EM_STYLES]
    mov x0, #PC_PLAIN
    cbz x10, 1f
    add x9, x9, x10, lsl #3
    ldr x0, [x9, #-8]
1:  ret

// em_begin(x0 = a style): over the one now: style.rs combine
.p2align 2
em_begin:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    add x0, x28, #EM_STYLES
    mov x1, #8
    bl md_grow
    bl em_style
    cmn x0, #1
    csel x0, xzr, x0, eq
    ldr x1, [sp, #16]
    and x9, x0, #31
    orr x9, x9, x1
    and x10, x0, #0xff00
    tst x1, #0xff00
    csel x10, x10, xzr, eq
    orr x9, x9, x10
    and x10, x0, #0xff0000
    tst x1, #0xff0000
    csel x10, x10, xzr, eq
    orr x9, x9, x10
    ubfx x11, x1, #24, #16
    ubfx x10, x0, #24, #16
    cmp x11, #0
    csel x10, x10, xzr, eq
    orr x9, x9, x10, lsl #24
    ldp x10, x11, [x28, #EM_STYLES]
    str x9, [x10, x11, lsl #3]
    add x11, x11, #1
    str x11, [x28, #(EM_STYLES + 8)]
    ldp x29, x30, [sp], #32
    ret

// em_pop(x0 = one of the vectors): without its last element
.p2align 2
em_pop:
    ldr x9, [x0, #8]
    cbz x9, 1f
    sub x9, x9, #1
    str x9, [x0, #8]
1:  ret

// em_bar(): a quote's bar, if it is due
.p2align 2
em_bar:
    ldr x9, [x28, #EM_FLAGS]
    and x10, x9, #(EF_QUOTE | EF_BAR)
    cmp x10, #(EF_QUOTE | EF_BAR)
    b.ne 1f
    bic x9, x9, #EF_BAR
    str x9, [x28, #EM_FLAGS]
    mov x0, #ST_COLOR(90, ST_ITALIC)
    ADDR x1, md_l_bar
    mov x2, #4
    b em_put
1:  ret

// em_before(): what comes before a text at the beginning of a line
.p2align 2
em_before:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    bl em_bar
    ldr x9, [x28, #EM_FLAGS]
    tbz x9, #0, 1f
    bic x9, x9, #EF_LIST
    str x9, [x28, #EM_FLAGS]
    ldp x9, x10, [x28, #EM_ITEMS]
    cbz x10, 1f
    add x9, x9, x10, lsl #4
    ldr x9, [x9, #-16]
    str x9, [sp, #16]
    mov x9, #1
    str x9, [x28, #EM_SEGS]
    ldr x0, [x28, #EM_TXT]
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    ldr x0, [x28, #EM_TXT]
    ldr x1, [sp, #16]
    bl SYM(txt_spaces)
1:  ldp x29, x30, [sp], #32
    ret

// em_due(): a new line begins: what is due before its text
.p2align 2
em_due:
    ldr x9, [x28, #EM_FLAGS]
    tbz x9, #1, 1f
    orr x9, x9, #EF_BAR
1:  ldr x10, [x28, #(EM_ITEMS + 8)]
    cbz x10, 2f
    orr x9, x9, #EF_LIST
2:  str x9, [x28, #EM_FLAGS]
    ret

// em_cell(x0 = p, x1 = n): more of a cell, with spaces for the ends of lines
.p2align 2
em_cell:
    MD_IN 80
    mov x19, x0
    add x20, x0, x1
1:  mov x21, x19
2:  cmp x19, x20
    b.hs 3f
    ldrb w9, [x19]
    cmp w9, #10
    b.eq 3f
    add x19, x19, #1
    b 2b
3:  ldr x0, [x28, #EM_BUF]
    mov x1, x21
    sub x2, x19, x21
    bl SYM(txt_put)
    cmp x19, x20
    b.hs 9f
    ldr x0, [x28, #EM_BUF]
    mov x1, #1
    bl SYM(txt_spaces)
    add x19, x19, #1
    b 1b
9:  MD_OUT 80

// em_text(x0 = p, x1 = n)
.p2align 2
em_text:
    ldr x9, [x28, #EM_FLAGS]
    tbnz x9, #5, em_cell
    MD_IN 80
    mov x19, x0
    mov x20, x1
    tbnz x9, #4, 1f
    bl em_before
    bl em_style
    mov x1, x19
    mov x2, x20
    bl em_put
    b 9f
1:  ldr x0, [x28, #EM_BUF]
    mov x1, x19
    mov x2, x20
    bl SYM(txt_put)
9:  MD_OUT 80

// em_code(x0 = p, x1 = n): code within a line
.p2align 2
em_code:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    ldr x9, [x28, #EM_FLAGS]
    tbz x9, #5, 1f
    ADDR x0, md_l_tick
    mov x1, #1
    bl em_cell
    mov x0, x19
    mov x1, x20
    bl em_cell
    ADDR x0, md_l_tick
    mov x1, #1
    bl em_cell
    b 9f
1:  bl em_before
    mov x0, #ST_GREEN
    mov x1, x19
    mov x2, x20
    bl em_put
    ldr x9, [x28, #EM_TXT]
    ldr x9, [x9, #TX_N]
    str x9, [x28, #EM_CODE_AT]
9:  MD_OUT 80

// em_leaf(x0 = a node without others in it)
.p2align 2
em_leaf:
    MD_IN 80
    mov x19, x0
    ldrb w20, [x0, #ND_BODY]
    ldr x21, [x28, #EM_FLAGS]
    cmp w20, #B_TEXT
    b.eq 1f
    cmp w20, #B_SOFT
    b.eq 3f
    cmp w20, #B_CODE
    b.eq 2f
    cmp w20, #B_SYNTH
    b.eq 15f
    cmp w20, #B_HARD
    b.eq 4f
    cmp w20, #B_TASK
    b.eq 5f
    cmp w20, #B_RULE
    b.eq 6f
    b 9f
1:  ldr w9, [x19, #ND_START]
    ldr w1, [x19, #ND_END]
    sub x1, x1, x9
    add x0, x27, x9
    bl em_text
    b 9f
15: ldr x0, [x19, #ND_D]
    ldr w1, [x19, #ND_C]
    bl em_text
    b 9f
2:  ldr x0, [x19, #ND_D]
    ldr w1, [x19, #ND_C]
    bl em_code
    b 9f
3:  tbz x21, #5, 35f                // a line's end within the text
    ADDR x0, md_l_spaces
    mov x1, #1
    bl em_cell
    b 9f
35: mov x0, #PC_PLAIN
    ADDR x1, md_l_spaces
    mov x2, #1
    bl em_put
    b 9f
4:  tbnz x21, #5, 3b
    EM_SAY PC_PLAIN, md_l_nl
    bl em_due
    b 9f
5:  ldrb w9, [x19, #ND_A]
    cbz w9, 55f
    EM_SAY ST_GREEN, md_l_on
    b 9f
55: EM_SAY ST_MUTED, md_l_off
    b 9f
6:  EM_SAY PC_PLAIN, md_l_nl
    ldr x22, [x28, #EM_WIDTH]
    ldr x0, [x28, #EM_TXT]
    mov x1, #ST_MUTED
    bl SYM(txt_open)
7:  cbz x22, 8f
    ldr x0, [x28, #EM_TXT]
    ADDR x1, md_l_rule
    mov x2, #3
    bl SYM(txt_put)
    sub x22, x22, #1
    b 7b
8:  EM_SAY PC_PLAIN, md_l_nl
9:  MD_OUT 80

// em_link(x0 = a link's or an image's node) -> a style that leads there
.p2align 2
em_link:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr w1, [x0, #ND_C]
    ldr x0, [x0, #ND_D]
    bl SYM(style_link)
    cbnz x0, 1f
    mov x9, #1                      // too many
    str x9, [x28, #MD_BAD]
1:  ldp x29, x30, [sp], #16
    ret

// em_open(x0 = a node with others in it)
.p2align 2
em_open:
    MD_IN 80
    mov x19, x0
    ldrb w20, [x0, #ND_BODY]
    ldr x21, [x28, #EM_FLAGS]
    cmp w20, #B_PARA
    b.eq 10f
    cmp w20, #B_EMPH
    b.eq 20f
    cmp w20, #B_STRONG
    b.eq 21f
    cmp w20, #B_STRIKE
    b.eq 22f
    cmp w20, #B_LINK
    b.eq 23f
    cmp w20, #B_IMAGE
    b.eq 24f
    cmp w20, #B_HEADING
    b.eq 30f
    cmp w20, #B_CODEBLOCK
    b.eq 40f
    cmp w20, #B_QUOTE
    b.eq 45f
    cmp w20, #B_LIST
    b.eq 50f
    cmp w20, #B_ITEM
    b.eq 60f
    cmp w20, #B_TABLE
    b.eq 70f
    cmp w20, #B_TCELL
    b.eq 75f
    b 9f
10: ldp x9, x10, [x28, #EM_ITEMS]   // a paragraph
    mov x23, #1                     // is it the item's first one?
    cbz x10, 11f
    add x9, x9, x10, lsl #4
    sub x22, x9, #8
    ldr x23, [x22]
11: tbz x21, #1, 13f
    tbnz x21, #3, 12f
    EM_SAY PC_PLAIN, md_l_nl
12: orr x21, x21, #EF_BAR
    bic x21, x21, #EF_FIRST
    cbnz x23, 125f
    orr x21, x21, #EF_LIST
125: str x21, [x28, #EM_FLAGS]
    b 15f
13: ldr x9, [x28, #EM_SEGS]
    cbz x9, 9f
    tbnz x21, #5, 9f
    ldr x10, [x28, #(EM_ITEMS + 8)]
    cbz x10, 14f
    cbnz x23, 15f
    EM_SAY PC_PLAIN, md_l_nl
    orr x21, x21, #EF_LIST
    str x21, [x28, #EM_FLAGS]
    b 15f
14: EM_SAY PC_PLAIN, md_l_nl2
    b 9f
15: ldr x10, [x28, #(EM_ITEMS + 8)]
    cbz x10, 9f
    str xzr, [x22]
    b 9f
20: mov x0, #ST_ITALIC
    b 8f
21: mov x0, #ST_BOLD
    b 8f
22: mov x0, #ST_STRIKE
    b 8f
23: mov x0, x19
    bl em_link
    mov x9, #ST_COLOR(34, ST_UNDERLINE)
    orr x0, x0, x9
    b 8f
24: bl em_before
    EM_SAY PC_PLAIN, md_l_image
    mov x0, x19
    bl em_link
    b 8f
30: ldr x9, [x28, #EM_SEGS]         // a heading
    cbz x9, 31f
    EM_SAY PC_PLAIN, md_l_nl2
31: ldrb w9, [x19, #ND_A]
    mov x0, #ST_COLOR(96, ST_BOLD | ST_UNDERLINE)
    cmp w9, #1
    b.eq 8f
    mov x0, #ST_COLOR(36, ST_BOLD)
    cmp w9, #2
    b.eq 8f
    mov x0, #ST_COLOR(34, ST_BOLD)
    cmp w9, #3
    b.eq 8f
    mov x0, #ST_COLOR(94, ST_BOLD)
    b 8f
40: orr x21, x21, #EF_CODE
    str x21, [x28, #EM_FLAGS]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [x28, #EM_BUF]
    bl em_apart
    mov x0, #0x2500                 // white on bright black
    movk x0, #100, lsl #16
    b 8f
45: orr x21, x21, #(EF_QUOTE | EF_BAR | EF_FIRST)
    str x21, [x28, #EM_FLAGS]
    bl em_apart
    mov x0, #ST_COLOR(90, ST_ITALIC)
    b 8f
50: bl em_apart
    add x0, x28, #EM_LISTS
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #EM_LISTS]
    add x9, x9, x10, lsl #4
    add x10, x10, #1
    str x10, [x28, #(EM_LISTS + 8)]
    ldrb w12, [x19, #ND_B]
    mov x11, #1                     // it has numbers
    cmp w12, #'.'
    b.eq 51f
    cmp w12, #')'
    cset x11, eq
51: ldr x12, [x19, #ND_D]
    stp x11, x12, [x9]
    b 9f
60: bl em_bar                       // an item
    ldp x9, x22, [x28, #EM_LISTS]
    add x9, x9, x22, lsl #4
    sub x23, x9, #16
    lsl x22, x22, #1
    mov x9, #1
    str x9, [x28, #EM_SEGS]
    ldr x0, [x28, #EM_TXT]
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    ldr x0, [x28, #EM_TXT]
    mov x1, x22
    bl SYM(txt_spaces)
    ldr x9, [x23]
    cbnz x9, 61f
    EM_SAY PC_PLAIN, md_l_bullet
    add x22, x22, #2
    b 62f
61: ldr x0, [x28, #EM_TXT]
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    ldr x0, [x28, #EM_TXT]
    ldr x24, [x0, #TX_N]
    ldr x1, [x23, #8]
    add x9, x1, #1
    str x9, [x23, #8]
    bl SYM(txt_number)
    ldr x0, [x28, #EM_TXT]
    ADDR x1, md_l_dot
    mov x2, #2
    bl SYM(txt_put)
    ldr x0, [x28, #EM_TXT]
    ldr x9, [x0, #TX_N]
    sub x9, x9, x24
    add x22, x22, x9
62: add x0, x28, #EM_ITEMS
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #EM_ITEMS]
    add x9, x9, x10, lsl #4
    add x10, x10, #1
    str x10, [x28, #(EM_ITEMS + 8)]
    mov x11, #1
    stp x22, x11, [x9]
    b 9f
70: orr x21, x21, #EF_TABLE
    str x21, [x28, #EM_FLAGS]
    str xzr, [x28, #(EM_CELLS + 8)]
    ldr w9, [x19, #ND_C]
    str x9, [x28, #EM_COLS]
    ldr x9, [x19, #ND_D]
    str x9, [x28, #EM_ALIGN]
    bl em_apart
    b 9f
75: mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [x28, #EM_BUF]
    b 9f
8:  bl em_begin
9:  MD_OUT 80

// em_close(x0 = a node with others in it)
.p2align 2
em_close:
    MD_IN 80
    ldrb w20, [x0, #ND_BODY]
    ldr x21, [x28, #EM_FLAGS]
    cmp w20, #B_IMAGE
    b.ls 8f                         // emphasis, links, images
    cmp w20, #B_HEADING
    b.eq 8f
    cmp w20, #B_CODEBLOCK
    b.eq 1f
    cmp w20, #B_QUOTE
    b.eq 2f
    cmp w20, #B_LIST
    b.eq 3f
    cmp w20, #B_ITEM
    b.eq 4f
    cmp w20, #B_TCELL
    b.eq 5f
    cmp w20, #B_TABLE
    b.eq 6f
    b 9f
1:  bic x21, x21, #EF_CODE
    str x21, [x28, #EM_FLAGS]
    bl em_code_block
    b 8f
2:  bic x21, x21, #(EF_QUOTE | EF_BAR | EF_FIRST)
    str x21, [x28, #EM_FLAGS]
    b 8f
3:  add x0, x28, #EM_LISTS
    bl em_pop
    b 9f
4:  EM_SAY PC_PLAIN, md_l_nl
    add x0, x28, #EM_ITEMS
    bl em_pop
    bic x21, x21, #EF_LIST
    tbz x21, #1, 45f
    orr x21, x21, #EF_BAR
45: str x21, [x28, #EM_FLAGS]
    b 9f
5:  add x0, x28, #EM_CELLS
    mov x1, #16
    bl md_grow
    ldp x9, x10, [x28, #EM_CELLS]
    add x9, x9, x10, lsl #4
    add x10, x10, #1
    str x10, [x28, #(EM_CELLS + 8)]
    ldr x11, [x28, #EM_BUF]
    ldp x11, x12, [x11, #TX_P]
    stp x11, x12, [x9]
    b 9f
6:  bl em_table
    bic x21, x21, #EF_TABLE
    str x21, [x28, #EM_FLAGS]
    b 9f
8:  add x0, x28, #EM_STYLES
    bl em_pop
9:  MD_OUT 80

// em_code_block(): the lines in EM_BUF
.p2align 2
em_code_block:
    MD_IN 80
    ldr x9, [x28, #EM_BUF]
    ldp x19, x20, [x9, #TX_P]
    add x20, x20, x19
1:  cmp x19, x20
    b.hs 9f
    bl em_before
    mov x21, x19
2:  ldrb w9, [x21]
    cmp w9, #10
    b.eq 3f
    add x21, x21, #1
    cmp x21, x20
    b.lo 2b
    mov x22, x21
    mov x23, x21
    b 4f
3:  add x23, x21, #1                // the next line
    mov x22, x21
    cmp x21, x19
    b.eq 4f
    ldrb w9, [x21, #-1]
    cmp w9, #13
    b.ne 4f
    sub x22, x22, #1
4:  bl em_style
    mov x1, x0
    ldr x0, [x28, #EM_TXT]
    bl SYM(txt_open)
    ldr x0, [x28, #EM_TXT]
    mov x1, #2
    bl SYM(txt_spaces)
    ldr x0, [x28, #EM_TXT]
    mov x1, x19
    sub x2, x22, x19
    bl SYM(txt_put)
    EM_SAY PC_PLAIN, md_l_nl
    bl em_due
    mov x19, x23
    b 1b
9:  MD_OUT 80

// em_table(): the cells in EM_CELLS: render_table
.p2align 2
em_table:
    MD_IN 96
    ldr x19, [x28, #EM_COLS]
    cbz x19, 9f
    ldp x20, x21, [x28, #EM_CELLS]
    lsl x0, x19, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // each column's width
    mov x23, #0
1:  mov x9, #3
    str x9, [x22, x23, lsl #3]
    add x23, x23, #1
    cmp x23, x19
    b.lo 1b
    mov x23, #0                     // a cell
2:  cmp x23, x21
    b.hs 3f
    add x9, x20, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(text_cells)
    udiv x9, x23, x19
    msub x9, x9, x19, x23
    ldr x10, [x22, x9, lsl #3]
    cmp x10, x0
    csel x10, x10, x0, hi
    str x10, [x22, x9, lsl #3]
    add x23, x23, #1
    b 2b
3:  mov x0, #0
    bl et_border
    mov x23, #0
4:  cmp x23, x21
    b.hs 8f
    bl et_bar
    mov x24, #0                     // the column
5:  bl et_space
    add x9, x20, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(text_cells)
    ldr x9, [x22, x24, lsl #3]
    mov x25, #0
    cmp x9, x0
    b.ls 51f
    sub x25, x9, x0                 // spaces
51: ldr x9, [x28, #EM_ALIGN]
    ldrb w9, [x9, x24]
    mov x10, #0                     // so many of them before it
    cmp w9, #2
    b.lo 53f
    b.eq 52f
    mov x10, x25
    b 53f
52: lsr x10, x25, #1
53: sub x25, x25, x10
    str x10, [sp, #72]
    ldr x0, [x28, #EM_TXT]
    mov x1, #PC_PLAIN
    cmp x23, x19
    b.hs 54f
    mov x1, #ST_COLOR(97, ST_BOLD)
54: bl SYM(txt_open)
    ldr x0, [x28, #EM_TXT]
    ldr x1, [sp, #72]
    bl SYM(txt_spaces)
    add x9, x20, x23, lsl #4
    ldp x1, x2, [x9]
    ldr x0, [x28, #EM_TXT]
    bl SYM(txt_put)
    ldr x0, [x28, #EM_TXT]
    mov x1, x25
    bl SYM(txt_spaces)
    bl et_space
    bl et_bar
    add x23, x23, #1
    add x24, x24, #1
    cmp x24, x19
    b.lo 5b
    EM_SAY PC_PLAIN, md_l_nl
    cmp x23, x19
    b.ne 4b
    mov x0, #9
    bl et_border
    b 4b
8:  mov x0, #18
    bl et_border
9:  MD_OUT 96
et_space:
    mov x0, #PC_PLAIN
    ADDR x1, md_l_spaces
    mov x2, #1
    b em_put
et_bar:
    mov x0, #ST_MUTED
    ADDR x1, md_l_bar
    mov x2, #3
    b em_put
et_border:                              // x0 = 0 above, 9 below the head, 18 at the end
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    ADDR x1, md_corners
    add x1, x1, x0
    str x1, [sp, #16]
    mov x0, #ST_MUTED
    mov x2, #3
    bl em_put
    mov x24, #0
1:  ldr x0, [x28, #EM_TXT]
    mov x1, #ST_MUTED
    bl SYM(txt_open)
    ldr x9, [x22, x24, lsl #3]
    add x9, x9, #2
    str x9, [sp, #24]
2:  ldr x0, [x28, #EM_TXT]
    ADDR x1, md_l_rule
    mov x2, #3
    bl SYM(txt_put)
    ldr x9, [sp, #24]
    sub x9, x9, #1
    str x9, [sp, #24]
    cbnz x9, 2b
    add x24, x24, #1
    ldr x1, [sp, #16]
    add x1, x1, #3
    cmp x24, x19
    b.lo 3f
    add x1, x1, #3
3:  mov x0, #ST_MUTED
    mov x2, #3
    bl em_put
    cmp x24, x19
    b.lo 1b
    EM_SAY PC_PLAIN, md_l_nl
    ldp x29, x30, [sp], #48
    ret

// md_draw(): all nodes, in the order in which the crate gives its events
.p2align 2
md_draw:
    MD_IN 80
    str xzr, [x28, #(MD_SPINE + 8)]
    ldr x9, [x28, #(MD_NODES + 8)]
    cmp x9, #1
    cset x9, hi
    str x9, [x28, #MD_CUR]
1:  ldr x9, [x28, #MD_BAD]
    cbnz x9, 9f
    ldr x19, [x28, #MD_CUR]
    cbnz x19, 3f
    ldr x9, [x28, #(MD_SPINE + 8)]
    cbz x9, 9f
    bl md_pop0
    mov x19, x0
    MD_NODE x10, x19
    mov x0, x10
    ldrb w9, [x0, #ND_BODY]
    cmp w9, #B_TIGHT
    b.eq 2f
    bl em_close
2:  MD_NODE x9, x19
    ldr w9, [x9, #ND_NEXT]
    str x9, [x28, #MD_CUR]
    b 1b
3:  MD_NODE x20, x19
    ldrb w9, [x20, #ND_BODY]
    cmp w9, #B_TIGHT
    b.ne 4f
    ldr w9, [x20, #ND_CHILD]
    cbz w9, 8f
    bl md_push
    b 1b
4:  sub w9, w9, #1
    cmp w9, #B_M_IMAGE
    b.hs 5f
    bl md_inline1
    ldr x9, [x28, #MD_BAD]
    cbnz x9, 9f
    bl md_inline2
    MD_NODE x20, x19
5:  mov x0, x20
    ldrb w9, [x20, #ND_BODY]
    cmp w9, #B_RULE
    b.eq 6f
    cmp w9, #B_CODE
    b.eq 6f
    cmp w9, #B_FNREF
    b.lo 7f
    cmp w9, #B_HARD
    b.hi 7f
6:  bl em_leaf
    b 2b
7:  bl em_open
    bl md_push
    b 1b
8:  mov x9, #1
    str x9, [x28, #MD_BAD]
9:  MD_OUT 80

// ---- br's own layer: issue_panel.rs markdown_description_text ----

// md_line_end(x0 = TXT *, x1 = at) -> where the line ends
.p2align 2
md_line_end:
    ldp x9, x10, [x0, #TX_P]
    mov x0, x1
1:  cmp x0, x10
    b.hs 2f
    ldrb w11, [x9, x0]
    cmp w11, #10
    b.eq 2f
    add x0, x0, #1
    b 1b
2:  ret

// md_hanging(x0 = TXT *, x1 = start, x2 = end of a line, x3 = TXT * for what the lines that go on have before them) -> where the line's own text
// begins: markdown_hanging_prefix
.p2align 2
md_hanging:
    MD_IN 80
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x23, [x0, #TX_P]
    mov x24, #0                     // a marker was there
1:  cmp x20, x21
    b.hs 9f
    ldrb w9, [x23, x20]
    cmp w9, #' '
    b.ne 2f
    mov x25, #1
    mov x9, #1
    b 7f
2:  cmp w9, #0xe2
    b.ne 4f
    add x10, x20, #4
    cmp x10, x21
    b.hi 9f
    add x10, x23, x20
    ldrb w9, [x10, #3]
    cmp w9, #' '
    b.ne 9f
    ldrb w9, [x10, #1]
    ldrb w10, [x10, #2]
    lsl w9, w9, #8
    orr w9, w9, w10
    mov w10, #0x9482                // a bar
    cmp w9, w10
    b.eq 3f
    mov x25, #2
    mov w10, #0x80a2                // a dot
    cmp w9, w10
    b.eq 25f
    mov w10, #0x9890                // boxes
    cmp w9, w10
    b.eq 25f
    mov w10, #0x9891
    cmp w9, w10
    b.ne 9f
25: mov x24, #1
    mov x9, #4
    b 7f
3:  cbnz x24, 9f
    mov x0, x22
    mov x1, x19
    mov x2, x20
    add x3, x20, #4
    bl SYM(txt_append)
    add x20, x20, #4
    b 1b
4:  cbnz x24, 9f
    mov x25, #0                     // digits, a dot and a space
5:  add x10, x20, x25
    cmp x10, x21
    b.hs 9f
    ldrb w9, [x23, x10]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 6f
    add x25, x25, #1
    b 5b
6:  cbz x25, 9f
    add x9, x10, #2
    cmp x9, x21
    b.hi 9f
    add x10, x23, x10
    ldrb w9, [x10]
    cmp w9, #'.'
    b.ne 9f
    ldrb w9, [x10, #1]
    cmp w9, #' '
    b.ne 9f
    mov x24, #1
    add x25, x25, #2
    mov x9, x25
7:  add x20, x20, x9                // spaces for it
    mov x0, x22
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x22
    mov x1, x25
    bl SYM(txt_spaces)
    b 1b
9:  mov x0, x20
    MD_OUT 80

// md_lines(x0 = TXT * for the panel, x1 = TXT * that was drawn, x2 = width, x3 = long lines are wrapped)
#define LI_WIDTH 72
#define LI_WRAPS 80
#define LI_CONT 88
#define LI_BODY 96
.p2align 2
md_lines:
    MD_IN 112
    mov x19, x0
    mov x20, x1
    stp x2, x3, [sp, #LI_WIDTH]
    mov x21, #0
1:  mov x0, x20
    mov x1, x21
    bl md_line_end
    mov x22, x0                     // the line's end
    mov x23, x0                     // without spaces there
    ldr x9, [x20, #TX_P]
2:  cmp x23, x21
    b.ls 3f
    sub x10, x23, #1
    ldrb w11, [x9, x10]
    cmp w11, #' '
    b.ne 3f
    mov x23, x10
    b 2b
3:  ldr x9, [sp, #LI_WRAPS]
    cbz x9, 7f
    ldr x0, [x20, #TX_P]
    add x0, x0, x21
    sub x1, x23, x21
    bl SYM(text_cells)
    ldr x9, [sp, #LI_WIDTH]
    cmp x0, x9
    b.ls 7f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [sp, #LI_CONT]
    mov x3, x0
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl md_hanging
    mov x24, x0
    ldr x9, [sp, #LI_CONT]
    ldp x0, x1, [x9, #TX_P]
    bl SYM(text_cells)
    ldr x9, [sp, #LI_WIDTH]
    subs x25, x9, x0
    b.lo 7f
    cmp x25, #8                     // MIN_HANGING_BODY_WIDTH
    b.lo 7f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [sp, #LI_BODY]
    mov x1, x20
    mov x2, x24
    mov x3, x23
    bl SYM(txt_append)
    ldr x0, [sp, #LI_BODY]
    mov x1, x25
    bl SYM(txt_wrap)
    str x0, [sp, #LI_BODY]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x24
    bl SYM(txt_append)
    mov x24, #0
4:  ldr x0, [sp, #LI_BODY]
    mov x1, x24
    bl md_line_end
    mov x25, x0
    mov x0, x19
    ldr x1, [sp, #LI_BODY]
    mov x2, x24
    mov x3, x25
    bl SYM(txt_append)
    ldr x9, [sp, #LI_BODY]
    ldr x9, [x9, #TX_N]
    cmp x25, x9
    b.hs 8f
    add x24, x25, #1
    bl li_newline
    ldr x1, [sp, #LI_CONT]
    ldr x3, [x1, #TX_N]
    mov x0, x19
    mov x2, #0
    bl SYM(txt_append)
    b 4b
7:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x23
    bl SYM(txt_append)
8:  ldr x9, [x20, #TX_N]
    cmp x22, x9
    b.hs 9f
    add x21, x22, #1
    bl li_newline
    b 1b
9:  MD_OUT 112
li_newline:
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, md_l_nl
    mov x3, #1
    b SYM(txt_add)

// int64_t md_description(TXT *out, const uint8_t *p, uint64_t n, uint64_t width, uint64_t wraps): an issue's description as Markdown, between two ends
// of lines. NOT_MINE if it isn't sure how br draws it: then `out` isn't fit for anything
FN(md_description)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x27, x1
    mov x26, x2
    mov x20, x3
    mov x21, x4
    lsr x9, x2, #31
    cbnz x9, 8f
    ADDR x28, SYM(md_s)
    ldr x10, [x28, #MD_ENTS]
    mov x9, #0
1:  str xzr, [x28, x9]
    add x9, x9, #8
    cmp x9, #MD_STATE
    b.lo 1b
    str x10, [x28, #MD_ENTS]
    str x20, [x28, #EM_WIDTH]
    mov x9, #0x86a0                 // 100,000
    movk x9, #1, lsl #16
    cmp x26, x9
    csel x9, x26, x9, hi
    str x9, [x28, #MD_LIMIT]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    str x0, [x28, #EM_TXT]
    bl md_blocks
    bl md_draw
    ldr x9, [x28, #MD_BAD]
    cbnz x9, 8f
    ldr x22, [x28, #EM_TXT]         // each line ends, also the last one if anything in it is seen
    ldp x9, x10, [x22, #TX_P]
    mov x23, x10
2:  cbz x23, 3f
    sub x11, x23, #1
    ldrb w12, [x9, x11]
    cmp w12, #10
    b.eq 3f
    mov x23, x11
    b 2b
3:  ldr x11, [x28, #EM_CODE_AT]
    cmp x11, x23
    b.hi 4f
    add x0, x9, x23
    sub x1, x10, x23
    bl SYM(text_cells)
    cbz x0, 5f
4:  EM_SAY PC_PLAIN, md_l_nl
5:  bl li_newline
    mov x0, x19
    mov x1, x22
    mov x2, x20
    mov x3, x21
    bl md_lines
    bl li_newline
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(md_description)
NOTE_STACK
