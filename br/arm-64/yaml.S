// yaml.S (arm64): YAML as serde_norway 0.9.42 reads it, with unsafe-libyaml-norway 0.2.15 behind it. This is the way of those crates, step by step, also
// where it is odd: scanner.rs and parser.rs, then loader.rs. A document is a list of events and, behind them, the first error: the crate reads a whole
// document before it looks at any type, but an error of a type in front comes before an error of the syntax behind it.
//
// In all of the first half: x19 is ym_s, x20 where it reads, x21 the mark (line << 32 | column, both from 0; columns are characters), x22 where the next
// text goes. A function here answers 0, or 1 if there is an error; the error's words are then in ym_s.
#include "asm.h"
#include "layout.h"
#include "yaml.h"

// ym_s. A vector is: where, how many, room for how many
#define YM_BASE 0
#define YM_END 8
#define YM_TOKS 16
#define YM_HEAD 40              // the first token that hasn't been taken
#define YM_TAKEN 48             // tokens taken so far
#define YM_READY 56             // the first token is certain
#define YM_KEYS 64              // simple keys, one for each flow level and one for the block
#define YM_NOKEY 88             // keys before this one are none any more
#define YM_INDS 96
#define YM_STATES 120
#define YM_MARKS 144
#define YM_FLOW 168
#define YM_INDENT 176
#define YM_KEYOK 184
#define YM_BEGUN 192
#define YM_STATE 200
#define YM_BREAKS 208           // room for the line breaks behind a line
#define YM_EVS 216
#define YM_NAMES 240            // anchors: name, number
#define YM_ALIAS 264            // number -> event
#define YM_TAGS 288             // %TAG: handle, prefix
#define YM_ERR 312              // STR
#define YM_UNSURE 328
#define YM_WS 336
#define YM_STATE_SIZE 352
BSS_SYM(ym_s, YM_STATE_SIZE, 4)

// a token
#define TK_KIND 0
#define TK_STYLE 8
#define TK_MARK 16
#define TK_END 24
#define TK_P 32
#define TK_N 40
#define TK_Q 48
#define TK_QN 56
#define TK_SIZE 64
#define T_STREAM_START 1
#define T_STREAM_END 2
#define T_VERSION 3
#define T_TAGDIR 4
#define T_DOC_START 5
#define T_DOC_END 6
#define T_BSEQ 7
#define T_BMAP 8
#define T_BEND 9
#define T_FSEQ 10
#define T_FSEQ_END 11
#define T_FMAP 12
#define T_FMAP_END 13
#define T_BENTRY 14
#define T_FENTRY 15
#define T_KEY 16
#define T_VALUE 17
#define T_ALIAS 18
#define T_ANCHOR 19
#define T_TAG 20
#define T_SCALAR 21

// a simple key
#define SK_MAYBE 0
#define SK_MUST 8
#define SK_NUMBER 16
#define SK_MARK 24
#define SK_AT 32
#define SK_SIZE 40

// the parser's states
#define S_STREAM 0
#define S_FIRST_DOC 1
#define S_DOC 2
#define S_CONTENT 3
#define S_DOC_END 4
#define S_NODE 5
#define S_BSEQ_FIRST 6
#define S_BSEQ 7
#define S_INDENTLESS 8
#define S_BMAP_FIRST 9
#define S_BMAP_KEY 10
#define S_BMAP_VALUE 11
#define S_FSEQ_FIRST 12
#define S_FSEQ 13
#define S_FSEQ_KEY 14
#define S_FSEQ_VALUE 15
#define S_FSEQ_END 16
#define S_FMAP_FIRST 17
#define S_FMAP_KEY 18
#define S_FMAP_VALUE 19
#define S_FMAP_EMPTY 20
#define S_END 21

// what a step of the parser gave
#define G_FAIL 0
#define G_EVENT 1
#define G_STREAM 2
#define G_STREAM_END 3
#define G_DOC 4
#define G_DOC_END 5

// an error at x21: context (or 0), the context's mark, problem
.macro YSAY context, mark, problem
    ADDR x0, \context
    mov x1, \mark
    ADDR x2, \problem
    mov x3, x21
    bl ym_fail
.endm

RODATA
WORDS yw_at, " at line "
WORDS yw_column, " column "
WORDS yw_position, " at position "
WORDS yw_comma, ", "
WORDS yc_next, "while scanning for the next token"
WORDS yc_key, "while scanning a simple key"
WORDS yc_directive, "while scanning a directive"
WORDS yc_version, "while scanning a %YAML directive"
WORDS yc_tagdir, "while scanning a %TAG directive"
WORDS yc_tagdir_s, "while scanning a tag directive"
WORDS yc_tagdir_p, "while parsing a tag directive"
WORDS yc_tagdir_pt, "while parsing a %TAG directive"
WORDS yc_anchor, "while scanning an anchor"
WORDS yc_alias, "while scanning an alias"
WORDS yc_tag, "while scanning a tag"
WORDS yc_tag_p, "while parsing a tag"
WORDS yc_block, "while scanning a block scalar"
WORDS yc_quoted, "while scanning a quoted scalar"
WORDS yc_quoted_p, "while parsing a quoted scalar"
WORDS yc_plain, "while scanning a plain scalar"
WORDS yc_node, "while parsing a node"
WORDS yc_bnode, "while parsing a block node"
WORDS yc_fnode, "while parsing a flow node"
WORDS yc_bcoll, "while parsing a block collection"
WORDS yc_bmap, "while parsing a block mapping"
WORDS yc_fseq, "while parsing a flow sequence"
WORDS yc_fmap, "while parsing a flow mapping"
WORDS yp_control, "control characters are not allowed"
WORDS yp_token, "found character that cannot start any token"
WORDS yp_colon, "could not find expected ':'"
WORDS yp_entry, "block sequence entries are not allowed in this context"
WORDS yp_key, "mapping keys are not allowed in this context"
WORDS yp_value, "mapping values are not allowed in this context"
WORDS yp_dir_name, "could not find expected directive name"
WORDS yp_dir_alpha, "found unexpected non-alphabetical character"
WORDS yp_dir_unknown, "found unknown directive name"
WORDS yp_comment, "did not find expected comment or line break"
WORDS yp_digit, "did not find expected digit or '.' character"
WORDS yp_long, "found extremely long version number"
WORDS yp_version, "did not find expected version number"
WORDS yp_white, "did not find expected whitespace"
WORDS yp_white_break, "did not find expected whitespace or line break"
WORDS yp_alnum, "did not find expected alphabetic or numeric character"
WORDS yp_bang, "did not find expected '!'"
WORDS yp_gt, "did not find the expected '>'"
WORDS yp_uri, "did not find expected tag URI"
WORDS yp_uri_octet, "did not find URI escaped octet"
WORDS yp_uri_lead, "found an incorrect leading UTF-8 octet"
WORDS yp_uri_trail, "found an incorrect trailing UTF-8 octet"
WORDS yp_indent0, "found an indentation indicator equal to 0"
WORDS yp_tab, "found a tab character where an indentation space is expected"
WORDS yp_tab_plain, "found a tab character that violates indentation"
WORDS yp_marker, "found unexpected document indicator"
WORDS yp_eof, "found unexpected end of stream"
WORDS yp_escape, "found unknown escape character"
WORDS yp_hex, "did not find expected hexadecimal number"
WORDS yp_code, "found invalid Unicode character escape code"
WORDS yp_flow_colon, "found unexpected ':'"
WORDS yp_doc_start, "did not find expected <document start>"
WORDS yp_dup_yaml, "found duplicate %YAML directive"
WORDS yp_dup_tag, "found duplicate %TAG directive"
WORDS yp_incompatible, "found incompatible YAML document"
WORDS yp_handle, "found undefined tag handle"
WORDS yp_content, "did not find expected node content"
WORDS yp_dash, "did not find expected '-' indicator"
WORDS yp_expected_key, "did not find expected key"
WORDS yp_fseq, "did not find expected ',' or ']'"
WORDS yp_fmap, "did not find expected ',' or '}'"
WORDS yp_anchor, "unknown anchor"
WORDS yh_bang, "!"
WORDS yh_bangs, "!!"
WORDS yh_core, "tag:yaml.org,2002:"
WORDS yh_YAML, "YAML"
WORDS yh_TAG, "TAG"
// \0 \a \b .. : the sign, and what it stands for; 0 ends it. The longer ones are done by hand
ym_escapes:
    .byte '0', 0, 'a', 7, 'b', 8, 't', 9, 9, 9, 'n', 10, 'v', 11, 'f', 12, 'r', 13, 'e', 27, ' ', ' ', '"', '"', '/', '/', '\\', '\\', 0, 0

TEXT
// ---- small things

// ym_room(x0 = vector, x1 = bytes of an element, a multiple of 8) -> its new last element, not cleared
ym_room:
    ldp x9, x10, [x0]
    ldr x11, [x0, #16]
    cmp x10, x11
    b.hs 1f
    add x11, x10, #1
    str x11, [x0, #8]
    madd x0, x10, x1, x9
    ret
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    lsl x11, x11, #1
    mov x9, #16
    cmp x11, x9
    csel x11, x11, x9, hi
    str x11, [x19, #16]
    mul x0, x11, x20
    bl SYM(arena_alloc)
    ldp x1, x10, [x19]
    str x0, [x19]
    mul x2, x10, x20
2:  cbz x2, 3f
    ldr x9, [x1], #8
    str x9, [x0], #8
    sub x2, x2, #8
    b 2b
3:  mov x0, x19
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    b ym_room

// ym_words(x0 = a text with 0 behind it): puts it at x22
ym_words:
    ldrb w9, [x0], #1
    cbz w9, 1f
    strb w9, [x22], #1
    b ym_words
1:  ret

// ym_number(x0): in decimal, at x22
ym_number:
    mov x9, #10
    mov x10, #1
1:  udiv x11, x0, x10               // the highest place
    cmp x11, x9
    b.lo 2f
    mul x10, x10, x9
    b 1b
2:  udiv x11, x0, x10
    msub x0, x11, x10, x0
    add w11, w11, #'0'
    strb w11, [x22], #1
    udiv x10, x10, x9
    cbnz x10, 2b
    ret

// ym_where(x0 = mark): " at line L column C" at x22
ym_where:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ADDR x0, yw_at
    bl ym_words
    ldr x0, [sp, #16]
    lsr x0, x0, #32
    add x0, x0, #1
    bl ym_number
    ADDR x0, yw_column
    bl ym_words
    ldr w0, [sp, #16]
    add x0, x0, #1
    bl ym_number
    ldp x29, x30, [sp], #32
    ret

// ym_fail(x0 = context or 0, x1 = its mark, x2 = problem, x3 = its mark) -> 1. A mark of 0 is the very start, and isn't said
ym_fail:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    str x22, [sp, #48]
    mov x0, x2
    bl ym_words
    ldr x0, [sp, #40]
    cbz x0, 1f
    bl ym_where
1:  ldr x0, [sp, #16]
    cbz x0, 2f
    ADDR x0, yw_comma
    bl ym_words
    ldr x0, [sp, #16]
    bl ym_words
    ldp x0, x9, [sp, #24]
    ldr x9, [sp, #40]
    cbz x0, 2f
    cmp x0, x9
    b.eq 2f
    bl ym_where
2:  ldr x9, [sp, #48]
    sub x10, x22, x9
    stp x9, x10, [x19, #YM_ERR]
    mov x0, #1
    ldp x29, x30, [sp], #64
    ret

// ym_break(x0 = where) -> the bytes of the line break there, or 0. Of CR LF it sees only the first
ym_break:
    ldrb w9, [x0]
    cmp w9, #13
    b.hi 1f
    cmp w9, #10
    b.eq 4f
    cmp w9, #13
    b.eq 4f
0:  mov x0, #0
    ret
1:  cmp w9, #0xC2
    b.lo 0b
    b.eq 2f
    cmp w9, #0xE2
    b.ne 0b
    ldrb w9, [x0, #1]
    cmp w9, #0x80
    b.ne 0b
    ldrb w9, [x0, #2]
    and w9, w9, #0xFE
    cmp w9, #0xA8
    b.ne 0b
    mov x0, #3
    ret
2:  ldrb w9, [x0, #1]
    cmp w9, #0x85
    b.ne 0b
    mov x0, #2
    ret
4:  mov x0, #1
    ret

// ym_blankz(x0 = where) -> not 0 if there is a blank, a line break or the end
ym_blankz:
    ldrb w9, [x0]
    cmp w9, #32
    b.ls 1f                         // of the signs below it only tab, LF and CR are let in
    cmp w9, #0xC2
    b.hs ym_break
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// ym_blank() -> 1 if a space or a tab is at x20
ym_blank:
    ldrb w9, [x20]
    cmp w9, #32
    b.eq 1f
    cmp w9, #9
    b.eq 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// ym_skip(): one character on
ym_skip:
    ldrb w9, [x20], #1
    add x21, x21, #1
    cmp w9, #0xC0
    b.lo 1f
    add x20, x20, #1
    cmp w9, #0xE0
    b.lo 1f
    add x20, x20, #1
    cmp w9, #0xF0
    b.lo 1f
    add x20, x20, #1
1:  ret

// ym_line(): behind the line break at x20. It changes only x9
ym_line:
    ldrb w9, [x20], #1
    cmp w9, #13
    b.eq 2f
    cmp w9, #0xC2
    b.lo 3f
    b.eq 1f
    add x20, x20, #1
1:  add x20, x20, #1
    b 3f
2:  ldrb w9, [x20]
    cmp w9, #10
    b.eq 1b
3:  lsr x9, x21, #32
    add x9, x9, #1
    lsl x21, x9, #32
    ret

// ym_read(): the character at x20 goes to x22
ym_read:
    ldrb w9, [x20], #1
    strb w9, [x22], #1
    add x21, x21, #1
    cmp w9, #0xC0
    b.lo 2f
1:  ldrb w9, [x20]
    and w10, w9, #0xC0
    cmp w10, #0x80
    b.ne 2f
    strb w9, [x22], #1
    add x20, x20, #1
    b 1b
2:  ret

// ym_break_code() -> the line break at x20 as it is kept: LF, or the three bytes of U+2028 or U+2029, the first lowest. It goes behind it
ym_break_code:
    ldrb w9, [x20]
    mov x0, #10
    cmp w9, #0xE2
    b.ne ym_line
    ldrb w0, [x20, #2]
    lsl x0, x0, #16
    mov w9, #0x80E2
    orr x0, x0, x9
    b ym_line

// ym_put_code(x0 = such a code or 0, x1 = to) -> x0 = behind it
ym_put_code:
    cbz x0, 1f
    strb w0, [x1], #1
    lsr x0, x0, #8
    b ym_put_code
1:  mov x0, x1
    ret

// ym_join(x0 = end of the line breaks kept in YM_BREAKS): puts them at x22
ym_join:
    ldr x9, [x19, #YM_BREAKS]
1:  cmp x9, x0
    b.hs 2f
    ldrb w10, [x9], #1
    strb w10, [x22], #1
    b 1b
2:  ret

// ym_alpha() -> 1 if a letter, a digit, _ or - is at x20
ym_alpha:
    ldrb w9, [x20]
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #26
    b.lo 1f
    sub w10, w9, #'0'
    cmp w10, #10
    b.lo 1f
    cmp w9, #'_'
    b.eq 1f
    cmp w9, #'-'
    b.eq 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// ym_hex(x0 = where) -> the hexadecimal digit there, or -1
ym_hex:
    ldrb w9, [x0]
    sub w0, w9, #'0'
    cmp w0, #10
    b.lo 1f
    orr w9, w9, #0x20
    sub w9, w9, #'a'
    add w0, w9, #10
    cmp w9, #6
    b.lo 1f
    mov x0, #-1
1:  ret

// ym_marker() -> 1 if --- is at x20, 2 if ... is, 0 otherwise: at a line's start, with a blank, a break or the end behind it
ym_marker:
    mov x0, #0
    cbnz w21, 9f
    ldrb w9, [x20]
    mov x11, #1
    cmp w9, #'-'
    b.eq 1f
    mov x11, #2
    cmp w9, #'.'
    b.ne 9f
1:  ldrb w10, [x20, #1]
    cmp w10, w9
    b.ne 9f
    ldrb w10, [x20, #2]
    cmp w10, w9
    b.ne 9f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x11, [sp, #16]
    add x0, x20, #3
    bl ym_blankz
    ldr x11, [sp, #16]
    ldp x29, x30, [sp], #32
    cbz x0, 9f
    mov x0, x11
9:  ret

// ---- tokens

// ym_token(x0 = kind, x1 = mark, x2 = end) -> it, behind the others
ym_token:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    add x0, x19, #YM_TOKS
    mov x1, #TK_SIZE
    bl ym_room
    ldp x9, x10, [sp, #16]
    ldr x11, [sp, #32]
    stp x9, xzr, [x0, #TK_KIND]
    stp x10, x11, [x0, #TK_MARK]
    stp xzr, xzr, [x0, #TK_P]
    stp xzr, xzr, [x0, #TK_Q]
    ldp x29, x30, [sp], #48
    ret

// ym_token_at(x0 = kind, x1 = mark, x2 = number): one that comes before those that are there from this number on
ym_token_at:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    mov x2, x1
    bl ym_token
    ldr x9, [sp, #16]
    ldr x10, [x19, #YM_TAKEN]
    ldr x11, [x19, #YM_HEAD]
    sub x9, x9, x10
    add x9, x9, x11                 // its place
    ldr x10, [x19, #YM_TOKS]
    add x9, x10, x9, lsl #6
    mov x12, x0                     // from here down to there
1:  cmp x12, x9
    b.ls 3f
    mov x11, #TK_SIZE
2:  sub x11, x11, #8                // change places with the one before
    sub x13, x12, #TK_SIZE
    ldr x14, [x12, x11]
    ldr x10, [x13, x11]
    str x10, [x12, x11]
    str x14, [x13, x11]
    cbnz x11, 2b
    sub x12, x12, #TK_SIZE
    b 1b
3:  ldp x29, x30, [sp], #32
    ret

// ym_drop_key(): what begins here ends the key that was possible on this level
ym_drop_key:
    ldp x9, x10, [x19, #YM_KEYS]
    mov x11, #SK_SIZE
    madd x9, x10, x11, x9
    sub x9, x9, #SK_SIZE
    ldp x10, x11, [x9, #SK_MAYBE]
    str xzr, [x9, #SK_MAYBE]
    mov x0, #0
    and x10, x10, x11
    cbnz x10, 1f
    ret
1:  stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x10, [x9, #SK_MARK]
    YSAY yc_key, x10, yp_colon
    ldp x29, x30, [sp], #16
    ret

// ym_save_key(): what begins here may be a key
ym_save_key:
    ldr x9, [x19, #YM_KEYOK]
    mov x0, #0
    cbz x9, 9f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl ym_drop_key
    cbnz x0, 8f
    ldp x9, x10, [x19, #YM_KEYS]
    ldr x12, [x19, #YM_NOKEY]
    cmp x12, x10
    b.ne 1f
    sub x12, x12, #1
    str x12, [x19, #YM_NOKEY]
1:  mov x11, #SK_SIZE
    madd x9, x10, x11, x9
    sub x9, x9, #SK_SIZE
    mov x12, #0                     // must it be one? In a block, where the lines of this level begin
    ldr x10, [x19, #YM_FLOW]
    cbnz x10, 2f
    ldr x10, [x19, #YM_INDENT]
    mov w11, w21
    cmp x10, x11
    cset x12, eq
2:  mov x10, #1
    stp x10, x12, [x9, #SK_MAYBE]
    ldr x10, [x19, #YM_TAKEN]
    ldr x11, [x19, #(YM_TOKS + 8)]
    ldr x12, [x19, #YM_HEAD]
    sub x11, x11, x12
    add x10, x10, x11
    stp x10, x21, [x9, #SK_NUMBER]
    ldr x10, [x19, #YM_BASE]
    sub x10, x20, x10
    str x10, [x9, #SK_AT]
    mov x0, #0
8:  ldp x29, x30, [sp], #16
9:  ret

// ym_stale(): keys on an earlier line, or more than 1024 bytes back, are none
ym_stale:
    ldp x9, x10, [x19, #YM_KEYS]
    ldr x11, [x19, #YM_NOKEY]
    ldr x12, [x19, #YM_BASE]
    sub x12, x20, x12
    lsr x13, x21, #32
    mov x14, #SK_SIZE
    madd x9, x11, x14, x9
1:  cmp x11, x10
    b.hs 8f
    ldr x14, [x9, #SK_MAYBE]
    cbz x14, 5f
    ldr x14, [x9, #SK_MARK]
    lsr x14, x14, #32
    cmp x14, x13
    b.lo 2f
    ldr x14, [x9, #SK_AT]
    add x14, x14, #1024
    cmp x14, x12
    b.hs 5f
2:  ldr x14, [x9, #SK_MUST]
    cbnz x14, 9f
    str xzr, [x9, #SK_MAYBE]
    ldr x14, [x19, #YM_NOKEY]
    cmp x14, x11
    b.ne 5f
    add x14, x14, #1
    str x14, [x19, #YM_NOKEY]
5:  add x9, x9, #SK_SIZE
    add x11, x11, #1
    b 1b
8:  mov x0, #0
    ret
9:  stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x10, [x9, #SK_MARK]
    YSAY yc_key, x10, yp_colon
    ldp x29, x30, [sp], #16
    ret

// ym_roll(x0 = column, x1 = the token's number or -1, x2 = kind, x3 = mark): a block collection begins if this column is further in
ym_roll:
    ldr x9, [x19, #YM_FLOW]
    cbnz x9, 9f
    ldr x9, [x19, #YM_INDENT]
    cmp x9, x0
    b.ge 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x1, x2, [sp, #16]
    stp x3, x9, [sp, #32]
    str x0, [x19, #YM_INDENT]
    add x0, x19, #YM_INDS
    mov x1, #8
    bl ym_room
    ldr x9, [sp, #40]
    str x9, [x0]
    ldp x2, x0, [sp, #16]
    ldr x1, [sp, #32]
    cmn x2, #1
    b.eq 1f
    bl ym_token_at
    b 2f
1:  mov x2, x1
    bl ym_token
2:  ldp x29, x30, [sp], #48
9:  ret

// ym_unroll(x0 = column, or -1): the block collections that end here
ym_unroll:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ldr x9, [x19, #YM_FLOW]
    cbnz x9, 2f
1:  ldr x9, [x19, #YM_INDENT]
    ldr x10, [sp, #16]
    cmp x9, x10
    b.le 2f
    mov x0, #T_BEND
    mov x1, x21
    mov x2, x21
    bl ym_token
    ldp x9, x10, [x19, #YM_INDS]
    sub x10, x10, #1
    str x10, [x19, #(YM_INDS + 8)]
    ldr x9, [x9, x10, lsl #3]
    str x9, [x19, #YM_INDENT]
    b 1b
2:  ldp x29, x30, [sp], #32
    ret

// ym_no_key(): a key on a new, empty level
ym_no_key:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x19, #YM_KEYS
    mov x1, #SK_SIZE
    bl ym_room
    stp xzr, xzr, [x0]
    stp xzr, xzr, [x0, #16]
    str xzr, [x0, #32]
    ldp x29, x30, [sp], #16
    ret

// ym_to_next(): over blanks, comments and empty lines
ym_to_next:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
1:  cbnz w21, 2f
    ldrb w9, [x20]                  // a byte order mark at a line's start
    cmp w9, #0xEF
    b.ne 2f
    ldrb w9, [x20, #1]
    cmp w9, #0xBB
    b.ne 2f
    ldrb w9, [x20, #2]
    cmp w9, #0xBF
    b.ne 2f
    add x20, x20, #3
    add x21, x21, #1
2:  ldrb w9, [x20]
    cmp w9, #' '
    b.eq 3f
    cmp w9, #9
    b.ne 4f
    ldr x10, [x19, #YM_FLOW]
    cbnz x10, 3f
    ldr x10, [x19, #YM_KEYOK]
    cbnz x10, 4f
3:  add x20, x20, #1
    add x21, x21, #1
    b 2b
4:  cmp w9, #'#'
    b.ne 6f
5:  mov x0, x20
    ldrb w9, [x0]
    cbz w9, 6f
    bl ym_break
    cbnz x0, 6f
    bl ym_skip
    b 5b
6:  mov x0, x20
    bl ym_break
    cbz x0, 9f
    bl ym_line
    ldr x10, [x19, #YM_FLOW]
    cbnz x10, 1b
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
    b 1b
9:  ldp x29, x30, [sp], #16
    ret

// ym_more(): tokens, until the first is certain
ym_more:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
1:  ldr x9, [x19, #YM_HEAD]
    ldr x10, [x19, #(YM_TOKS + 8)]
    cmp x9, x10
    b.eq 5f
    bl ym_stale
    cbnz x0, 9f
    ldp x9, x10, [x19, #YM_KEYS]
    ldr x11, [x19, #YM_NOKEY]
    ldr x13, [x19, #YM_TAKEN]
    mov x14, #SK_SIZE
    madd x9, x11, x14, x9
2:  cmp x11, x10
    b.hs 8f
    ldr x14, [x9, #SK_MAYBE]
    cbz x14, 3f
    ldr x14, [x9, #SK_NUMBER]
    cmp x14, x13
    b.eq 5f
3:  add x9, x9, #SK_SIZE
    add x11, x11, #1
    b 2b
5:  bl ym_fetch
    cbz x0, 1b
    b 9f
8:  mov x9, #1
    str x9, [x19, #YM_READY]
    mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// ym_peek() -> the next token, or 0 if there is an error
ym_peek:
    ldr x9, [x19, #YM_READY]
    cbnz x9, 1f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl ym_more
    ldp x29, x30, [sp], #16
    cbz x0, 1f
    mov x0, #0
    ret
1:  ldr x9, [x19, #YM_TOKS]
    ldr x10, [x19, #YM_HEAD]
    add x0, x9, x10, lsl #6
    ret

// ym_take(): the next token is done with. It changes only x9 and x10
ym_take:
    str xzr, [x19, #YM_READY]
    ldr x9, [x19, #YM_TAKEN]
    add x9, x9, #1
    str x9, [x19, #YM_TAKEN]
    ldr x9, [x19, #YM_HEAD]
    add x9, x9, #1
    ldr x10, [x19, #(YM_TOKS + 8)]
    cmp x9, x10
    b.ne 1f
    mov x9, #0
    str x9, [x19, #(YM_TOKS + 8)]
1:  str x9, [x19, #YM_HEAD]
    ret

// ym_fetch(): one token more, or several
ym_fetch:
    YIN 80
    ldr x9, [x19, #YM_BEGUN]
    cbnz x9, 1f
    mov x9, #1
    str x9, [x19, #YM_BEGUN]
    str x9, [x19, #YM_KEYOK]
    str x9, [x19, #YM_NOKEY]
    mov x9, #-1
    str x9, [x19, #YM_INDENT]
    bl ym_no_key
    mov x0, #T_STREAM_START
    mov x1, x21
    mov x2, x21
    bl ym_token
    b 88f
1:  bl ym_to_next
    bl ym_stale
    cbnz x0, 99f
    mov w0, w21
    bl ym_unroll
    ldrb w23, [x20]
    cbz w23, 10f
    cbnz w21, 2f
    cmp w23, #'%'
    b.eq 11f
    bl ym_marker
    cbnz x0, 12f
2:  cmp w23, #'['
    b.eq 13f
    cmp w23, #'{'
    b.eq 13f
    cmp w23, #']'
    b.eq 14f
    cmp w23, #'}'
    b.eq 14f
    cmp w23, #','
    b.eq 15f
    add x0, x20, #1
    bl ym_blankz
    mov x24, x0                     // is nothing behind it?
    ldr x25, [x19, #YM_FLOW]
    orr x26, x24, x25
    cmp w23, #'-'
    b.ne 3f
    cbnz x24, 16f
    b 30f
3:  cmp w23, #'?'
    b.ne 4f
    cbnz x26, 17f
    b 30f
4:  cmp w23, #':'
    b.ne 5f
    cbnz x26, 18f
    b 30f
5:  cmp w23, #'*'
    b.eq 20f
    cmp w23, #'&'
    b.eq 20f
    cmp w23, #'!'
    b.eq 21f
    cmp w23, #'|'
    b.eq 6f
    cmp w23, #'>'
    b.ne 7f
6:  cbz x25, 22f
    b 40f
7:  cmp w23, #'\''
    b.eq 23f
    cmp w23, #'"'
    b.eq 23f
    cmp w23, #'#'
    b.eq 40f
    cmp w23, #'%'
    b.eq 40f
    cmp w23, #'@'
    b.eq 40f
    cmp w23, #'`'
    b.eq 40f
    cmp w23, #9
    b.eq 40f
    b 30f

10: // the end
    cbz w21, 101f
    lsr x9, x21, #32
    add x9, x9, #1
    lsl x21, x9, #32
101: mov x0, #-1
    bl ym_unroll
    bl ym_drop_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    mov x0, #T_STREAM_END
    mov x1, x21
    mov x2, x21
    bl ym_token
    b 88f

11: // %
    mov x0, #-1
    bl ym_unroll
    bl ym_drop_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    bl ym_directive
    b 99f

12: // --- or ...
    add x24, x0, #(T_DOC_START - 1)
    mov x0, #-1
    bl ym_unroll
    bl ym_drop_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    mov x1, x21
    add x20, x20, #3
    add x21, x21, #3
    mov x0, x24
    mov x2, x21
    bl ym_token
    b 88f

13: // [ or {
    bl ym_save_key
    cbnz x0, 99f
    bl ym_no_key
    ldr x9, [x19, #YM_FLOW]
    add x9, x9, #1
    str x9, [x19, #YM_FLOW]
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
    mov x0, #T_FSEQ
    cmp w23, #'['
    b.eq 80f
    mov x0, #T_FMAP
    b 80f

14: // ] or }
    bl ym_drop_key
    cbnz x0, 99f
    ldr x9, [x19, #YM_FLOW]
    cbz x9, 141f
    sub x9, x9, #1
    str x9, [x19, #YM_FLOW]
    ldr x9, [x19, #(YM_KEYS + 8)]
    ldr x10, [x19, #YM_NOKEY]
    cmp x9, x10
    b.ne 140f
    sub x10, x10, #1
    str x10, [x19, #YM_NOKEY]
140: sub x9, x9, #1
    str x9, [x19, #(YM_KEYS + 8)]
141: str xzr, [x19, #YM_KEYOK]
    mov x0, #T_FSEQ_END
    cmp w23, #']'
    b.eq 80f
    mov x0, #T_FMAP_END
    b 80f

15: // ,
    bl ym_drop_key
    cbnz x0, 99f
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
    mov x0, #T_FENTRY
    b 80f

16: // - with nothing behind it
    cbnz x25, 161f
    ldr x9, [x19, #YM_KEYOK]
    ADDR x2, yp_entry
    cbz x9, 41f
    mov w0, w21
    mov x1, #-1
    mov x2, #T_BSEQ
    mov x3, x21
    bl ym_roll
161: bl ym_drop_key
    cbnz x0, 99f
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
    mov x0, #T_BENTRY
    b 80f

17: // ?
    cbnz x25, 171f
    ldr x9, [x19, #YM_KEYOK]
    ADDR x2, yp_key
    cbz x9, 41f
    mov w0, w21
    mov x1, #-1
    mov x2, #T_BMAP
    mov x3, x21
    bl ym_roll
171: bl ym_drop_key
    cbnz x0, 99f
    cmp x25, #0
    cset x9, eq
    str x9, [x19, #YM_KEYOK]
    mov x0, #T_KEY
    b 80f

18: // :
    ldp x9, x10, [x19, #YM_KEYS]
    mov x11, #SK_SIZE
    madd x9, x10, x11, x9
    sub x24, x9, #SK_SIZE
    ldr x10, [x24, #SK_MAYBE]
    cbz x10, 181f
    mov x0, #T_KEY                  // what stood before it was a key
    ldp x2, x1, [x24, #SK_NUMBER]
    bl ym_token_at
    ldp x1, x3, [x24, #SK_NUMBER]
    mov w0, w3
    mov x2, #T_BMAP
    bl ym_roll
    str xzr, [x24, #SK_MAYBE]
    str xzr, [x19, #YM_KEYOK]
    b 183f
181: cbnz x25, 182f
    ldr x9, [x19, #YM_KEYOK]
    ADDR x2, yp_value
    cbz x9, 41f
    mov w0, w21
    mov x1, #-1
    mov x2, #T_BMAP
    mov x3, x21
    bl ym_roll
182: cmp x25, #0
    cset x9, eq
    str x9, [x19, #YM_KEYOK]
183: mov x0, #T_VALUE
    b 80f

20: // * or &
    bl ym_save_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    mov x0, #T_ALIAS
    cmp w23, #'*'
    b.eq 201f
    mov x0, #T_ANCHOR
201: bl ym_anchor
    b 99f
21: // !
    bl ym_save_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    bl ym_tag
    b 99f
22: // | or >
    bl ym_drop_key
    cbnz x0, 99f
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
    cmp w23, #'|'
    cset x0, eq
    bl ym_block
    b 99f
23: // ' or "
    bl ym_save_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    mov w0, w23
    bl ym_quoted
    b 99f
30: bl ym_save_key
    cbnz x0, 99f
    str xzr, [x19, #YM_KEYOK]
    bl ym_plain
    b 99f
40: YSAY yc_next, x21, yp_token
    b 99f
41: // a problem without a context
    mov x0, #0
    mov x1, #0
    mov x3, x21
    bl ym_fail
    b 99f

80: // a token of one sign
    mov x1, x21
    add x20, x20, #1
    add x21, x21, #1
    mov x2, x21
    bl ym_token
88: mov x0, #0
99: YOUT 80

// ym_anchor(x0 = kind)
ym_anchor:
    YIN 80
    mov x23, x0
    mov x24, x21
    bl ym_skip
    mov x25, x20
1:  bl ym_alpha
    cbz x0, 2f
    add x20, x20, #1
    add x21, x21, #1
    b 1b
2:  cmp x20, x25
    b.eq 8f
    mov x0, x20
    bl ym_blankz
    cbnz x0, 3f
    ldrb w9, [x20]
    cmp w9, #'?'
    b.eq 3f
    cmp w9, #':'
    b.eq 3f
    cmp w9, #','
    b.eq 3f
    cmp w9, #']'
    b.eq 3f
    cmp w9, #'}'
    b.eq 3f
    cmp w9, #'%'
    b.eq 3f
    cmp w9, #'@'
    b.eq 3f
    cmp w9, #'`'
    b.ne 8f
3:  mov x0, x23
    mov x1, x24
    mov x2, x21
    bl ym_token
    sub x9, x20, x25
    stp x25, x9, [x0, #TK_P]
    mov x0, #0
    b 9f
8:  ADDR x0, yc_anchor
    cmp x23, #T_ANCHOR
    b.eq 81f
    ADDR x0, yc_alias
81: mov x1, x24
    ADDR x2, yp_alnum
    mov x3, x21
    bl ym_fail
9:  YOUT 80

// ym_handle(x0 = in a directive, x1 = the beginning's mark, x2 = STR *out): ! !! or !name!
ym_handle:
    YIN 80
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x20
    ldrb w9, [x20]
    cmp w9, #'!'
    b.ne 8f
    add x20, x20, #1
    add x21, x21, #1
1:  bl ym_alpha
    cbz x0, 2f
    add x20, x20, #1
    add x21, x21, #1
    b 1b
2:  ldrb w9, [x20]
    cmp w9, #'!'
    b.ne 3f
    add x20, x20, #1
    add x21, x21, #1
    b 4f
3:  cbz x23, 4f
    sub x9, x20, x26
    cmp x9, #1
    b.eq 4f
    YSAY yc_tagdir_p, x24, yp_bang
    b 9f
4:  sub x9, x20, x26
    stp x26, x9, [x25]
    mov x0, #0
    b 9f
8:  ADDR x0, yc_tag
    cbz x23, 81f
    ADDR x0, yc_tagdir_s
81: mov x1, x24
    ADDR x2, yp_bang
    mov x3, x21
    bl ym_fail
9:  YOUT 80

// ym_uri(x0 = , [ and ] may be in it, x1 = in a directive, x2 = STR *head or 0, x3 = the beginning's mark, x4 = STR *out)
ym_uri:
    YIN 96
    stp x0, x1, [sp, #64]
    str x4, [sp, #80]
    mov x23, x3
    mov x24, x22                    // the text begins
    mov x25, #0                     // how much there is of it, counted as the crate counts
    cbz x2, 1f
    ldp x9, x25, [x2]
    mov x10, #1
12: cmp x10, x25
    b.hs 1f
    ldrb w11, [x9, x10]
    strb w11, [x22], #1
    add x10, x10, #1
    b 12b
1:  bl ym_alpha
    cbnz x0, 3f
    ldrb w9, [x20]
    cmp w9, #'%'
    b.eq 4f
    cmp w9, #','
    b.eq 2f
    cmp w9, #'['
    b.eq 2f
    cmp w9, #']'
    b.ne 21f
2:  ldr x10, [sp, #64]
    cbnz x10, 3f
    b 6f
21: cbz w9, 6f
    ADDR x10, ym_uri_signs
22: ldrb w11, [x10], #1
    cbz w11, 6f
    cmp w11, w9
    b.ne 22b
3:  ldrb w9, [x20], #1
    add x21, x21, #1
    strb w9, [x22], #1
    add x25, x25, #1
    b 1b
4:  mov x26, #0                     // bytes of this character that are missing
41: ldrb w9, [x20]
    cmp w9, #'%'
    b.ne 45f
    add x0, x20, #1
    bl ym_hex
    tbnz x0, #63, 45f
    lsl x27, x0, #4
    add x0, x20, #2
    bl ym_hex
    tbnz x0, #63, 45f
    orr x27, x27, x0
    cbnz x26, 43f
    mov x26, #1
    cmp x27, #0x80
    b.lo 44f
    mov x26, #2
    cmp x27, #0xC0
    ADDR x2, yp_uri_lead
    b.lo 46f
    cmp x27, #0xE0
    b.lo 44f
    mov x26, #3
    cmp x27, #0xF0
    b.lo 44f
    mov x26, #4
    cmp x27, #0xF8
    b.lo 44f
    b 46f
43: and x9, x27, #0xC0
    cmp x9, #0x80
    ADDR x2, yp_uri_trail
    b.ne 46f
44: strb w27, [x22], #1
    cbnz x27, 440f
    mov x9, #1                      // what such a tag is cut to isn't looked into here
    str x9, [x19, #YM_UNSURE]
440: add x20, x20, #3
    add x21, x21, #3
    subs x26, x26, #1
    b.ne 41b
    add x25, x25, #1
    b 1b
45: ADDR x2, yp_uri_octet
46: ADDR x0, yc_tag_p
    ldr x9, [sp, #72]
    cbz x9, 47f
    ADDR x0, yc_tagdir_pt
47: mov x1, x23
    mov x3, x21
    bl ym_fail
    b 9f
6:  ADDR x2, yp_uri
    cbz x25, 46b
    ldr x9, [sp, #80]
    sub x10, x22, x24
    stp x24, x10, [x9]
    mov x0, #0
9:  YOUT 96

// ym_tag()
ym_tag:
    YIN 112
    // [sp, #64] handle, [sp, #80] suffix
    mov x23, x21
    ldrb w9, [x20, #1]
    cmp w9, #'<'
    b.ne 1f
    add x20, x20, #2
    add x21, x21, #2
    mov x9, #1                      // a handle that is there, and empty
    stp x20, xzr, [sp, #64]
    mov x0, #1
    mov x1, #0
    mov x2, #0
    mov x3, x23
    add x4, sp, #80
    bl ym_uri
    cbnz x0, 9f
    ldrb w9, [x20]
    cmp w9, #'>'
    b.eq 11f
    YSAY yc_tag, x23, yp_gt
    b 9f
11: add x20, x20, #1
    add x21, x21, #1
    b 5f
1:  mov x0, #0
    mov x1, x23
    add x2, sp, #64
    bl ym_handle
    cbnz x0, 9f
    ldp x9, x10, [sp, #64]
    cmp x10, #1
    b.ls 2f
    sub x11, x10, #1
    ldrb w11, [x9, x11]
    cmp w11, #'!'
    b.ne 2f
    mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, x23
    add x4, sp, #80
    bl ym_uri
    cbnz x0, 9f
    b 5f
2:  mov x0, #0
    mov x1, #0
    add x2, sp, #64
    mov x3, x23
    add x4, sp, #80
    bl ym_uri
    cbnz x0, 9f
    ADDR x9, yh_bang
    mov x10, #1
    ldp x11, x12, [sp, #80]
    stp x9, x10, [sp, #64]
    cbnz x12, 5f
    stp x9, x10, [sp, #80]          // only !
    stp x11, x12, [sp, #64]
5:  mov x0, x20
    bl ym_blankz
    cbnz x0, 6f
    ldr x9, [x19, #YM_FLOW]
    cbz x9, 51f
    ldrb w9, [x20]
    cmp w9, #','
    b.eq 6f
51: YSAY yc_tag, x23, yp_white_break
    b 9f
6:  mov x0, #T_TAG
    mov x1, x23
    mov x2, x21
    bl ym_token
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x0, #TK_P]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0, #TK_Q]
    mov x0, #0
9:  YOUT 112

// ym_blanks(): over spaces and tabs
ym_blanks:
    ldrb w9, [x20]
    cmp w9, #' '
    b.eq 1f
    cmp w9, #9
    b.ne 2f
1:  add x20, x20, #1
    add x21, x21, #1
    b ym_blanks
2:  ret

// ym_line_rest(x0 = context, x1 = its mark): blanks, a comment, and the line's end
ym_line_rest:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    bl ym_blanks
    ldrb w9, [x20]
    cmp w9, #'#'
    b.ne 2f
1:  ldrb w9, [x20]
    cbz w9, 3f
    mov x0, x20
    bl ym_break
    cbnz x0, 3f
    bl ym_skip
    b 1b
2:  cbz w9, 3f
    mov x0, x20
    bl ym_break
    cbnz x0, 3f
    ldp x0, x1, [sp, #16]
    ADDR x2, yp_comment
    mov x3, x21
    bl ym_fail
    b 9f
3:  mov x0, x20
    bl ym_break
    cbz x0, 9f
    bl ym_line
    mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// ym_version(x0 = the directive's mark) -> 0 and the number in x1, or 1
ym_version:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x10, #0
    mov x11, #0
    mov x12, x0
1:  ldrb w9, [x20]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 2f
    add x11, x11, #1
    ADDR x2, yp_long
    cmp x11, #9
    b.hi 8f
    mov x13, #10
    madd x10, x10, x13, x9
    add x20, x20, #1
    add x21, x21, #1
    b 1b
2:  ADDR x2, yp_version
    cbz x11, 8f
    mov x1, x10
    mov x0, #0
    b 9f
8:  ADDR x0, yc_version
    mov x1, x12
    mov x3, x21
    bl ym_fail
9:  ldp x29, x30, [sp], #16
    ret

// ym_directive(): %YAML or %TAG
ym_directive:
    YIN 112
    // [sp, #64] handle, [sp, #80] prefix
    mov x23, x21
    bl ym_skip
    mov x24, x20
1:  bl ym_alpha
    cbz x0, 2f
    add x20, x20, #1
    add x21, x21, #1
    b 1b
2:  ADDR x2, yp_dir_name
    cmp x20, x24
    b.eq 8f
    mov x0, x20
    bl ym_blankz
    ADDR x2, yp_dir_alpha
    cbz x0, 8f
    sub x25, x20, x24
    cmp x25, #4
    b.ne 3f
    ldr w9, [x24]
    ADDR x10, yh_YAML
    ldr w10, [x10]
    cmp w9, w10
    b.ne 7f
    bl ym_blanks
    mov x0, x23
    bl ym_version
    cbnz x0, 9f
    mov x26, x1
    ldrb w9, [x20]
    cmp w9, #'.'
    b.eq 21f
    YSAY yc_version, x23, yp_digit
    b 9f
21: add x20, x20, #1
    add x21, x21, #1
    mov x0, x23
    bl ym_version
    cbnz x0, 9f
    mov x27, x1
    mov x0, #T_VERSION
    mov x1, x23
    mov x2, x21
    bl ym_token
    stp x26, x27, [x0, #TK_P]
    b 6f
3:  cmp x25, #3
    b.ne 7f
    ldrb w9, [x24]
    cmp w9, #'T'
    b.ne 7f
    ldrb w9, [x24, #1]
    cmp w9, #'A'
    b.ne 7f
    ldrb w9, [x24, #2]
    cmp w9, #'G'
    b.ne 7f
    bl ym_blanks
    mov x0, #1
    mov x1, x23
    add x2, sp, #64
    bl ym_handle
    cbnz x0, 9f
    bl ym_blank
    cbnz x0, 31f
    YSAY yc_tagdir, x23, yp_white
    b 9f
31: bl ym_blanks
    mov x0, #1
    mov x1, #1
    mov x2, #0
    mov x3, x23
    add x4, sp, #80
    bl ym_uri
    cbnz x0, 9f
    mov x0, x20
    bl ym_blankz
    cbnz x0, 32f
    YSAY yc_tagdir, x23, yp_white_break
    b 9f
32: mov x0, #T_TAGDIR
    mov x1, x23
    mov x2, x21
    bl ym_token
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x0, #TK_P]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0, #TK_Q]
6:  ADDR x0, yc_directive
    mov x1, x23
    bl ym_line_rest
    b 9f
7:  ADDR x2, yp_dir_unknown
8:  ADDR x0, yc_directive
    mov x1, x23
    mov x3, x21
    bl ym_fail
9:  YOUT 112

// ym_scalar(x0 = style, x1 = mark, x2 = end, x3 = where the text begins; it ends at x22) -> 0
ym_scalar:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x3, [sp, #16]
    mov x0, #T_SCALAR
    bl ym_token
    ldp x9, x10, [sp, #16]
    str x9, [x0, #TK_STYLE]
    sub x11, x22, x10
    stp x10, x11, [x0, #TK_P]
    mov x0, #0
    ldp x29, x30, [sp], #32
    ret

// ym_block(x0 = 1 for |, 0 for >)
// x23 literal, x24 mark, x25 indent, x26 end of the line breaks kept, x27 the last break, x28 a blank began the last line
#define YB_CHOMP 64
#define YB_STEP 72
#define YB_TEXT 80
#define YB_END 88
ym_block:
    YIN 96
    mov x23, x0
    mov x24, x21
    stp xzr, xzr, [sp, #YB_CHOMP]
    add x20, x20, #1
    add x21, x21, #1
    mov x10, #2                     // a sign and a digit, in any order
1:  ldrb w9, [x20]
    ldp x11, x12, [sp, #YB_CHOMP]
    cmp w9, #'+'
    b.eq 11f
    cmp w9, #'-'
    b.eq 12f
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 2f
    cbnz x12, 2f
    cbnz w9, 13f
    YSAY yc_block, x24, yp_indent0
    b 9f
11: mov x9, #1
    b 121f
12: mov x9, #-1
121: cbnz x11, 2f
    str x9, [sp, #YB_CHOMP]
    b 14f
13: str x9, [sp, #YB_STEP]
14: add x20, x20, #1
    add x21, x21, #1
    subs x10, x10, #1
    b.ne 1b
2:  ADDR x0, yc_block
    mov x1, x24
    bl ym_line_rest
    cbnz x0, 9f
    str x21, [sp, #YB_END]
    str x22, [sp, #YB_TEXT]
    ldr x25, [sp, #YB_STEP]
    cbz x25, 3f
    ldr x9, [x19, #YM_INDENT]
    cmp x9, #0
    csel x9, x9, xzr, ge
    add x25, x25, x9
3:  ldr x26, [x19, #YM_BREAKS]
    mov x27, #0
    mov x28, #0
    mov x0, x24
    add x1, sp, #YB_END
    bl ym_block_breaks
    cbnz x0, 9f
4:  mov w9, w21                     // a line of it
    cmp x9, x25
    b.ne 6f
    ldrb w9, [x20]
    cbz w9, 6f
    bl ym_blank
    cbnz x23, 41f
    cmp x27, #10
    b.ne 41f
    orr x9, x0, x28
    cbnz x9, 41f
    ldr x9, [x19, #YM_BREAKS]
    cmp x26, x9
    b.ne 42f
    mov w9, #' '
    strb w9, [x22], #1
    b 42f
41: mov x0, x27
    mov x1, x22
    bl ym_put_code
    mov x22, x0
42: mov x0, x26
    bl ym_join
    ldr x26, [x19, #YM_BREAKS]
    bl ym_blank
    mov x28, x0
5:  ldrb w9, [x20]
    cbz w9, 51f
    mov x0, x20
    bl ym_break
    cbnz x0, 52f
    bl ym_read
    b 5b
51: mov x27, #0                     // the end: no break is read
    b 53f
52: bl ym_break_code
    mov x27, x0
53: mov x0, x24
    add x1, sp, #YB_END
    bl ym_block_breaks
    cbz x0, 4b
    b 9f
6:  ldr x9, [sp, #YB_CHOMP]
    cmn x9, #1
    b.eq 7f
    mov x0, x27
    mov x1, x22
    bl ym_put_code
    mov x22, x0
    ldr x9, [sp, #YB_CHOMP]
    cmp x9, #1
    b.ne 7f
    mov x0, x26
    bl ym_join
7:  mov x0, #YAML_LITERAL
    cbnz x23, 71f
    mov x0, #YAML_FOLDED
71: mov x1, x24
    ldr x2, [sp, #YB_END]
    ldr x3, [sp, #YB_TEXT]
    bl ym_scalar
9:  YOUT 96

// ym_block_breaks(x0 = the scalar's mark, x1 = u64 *end): the empty lines before the next one; x25 the indent, found out here if it is 0; x26 as above
ym_block_breaks:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    str xzr, [sp, #32]              // the widest line of blanks
    str x21, [x1]
1:  ldrb w9, [x20]
    cmp w9, #' '
    b.ne 2f
    cbz x25, 11f
    mov w10, w21
    cmp x10, x25
    b.hs 2f
11: add x20, x20, #1
    add x21, x21, #1
    b 1b
2:  mov w10, w21
    ldr x11, [sp, #32]
    cmp x10, x11
    b.ls 21f
    str x10, [sp, #32]
21: cmp w9, #9
    b.ne 3f
    cbz x25, 22f
    cmp x10, x25
    b.hs 3f
22: ldr x9, [sp, #16]
    YSAY yc_block, x9, yp_tab
    b 9f
3:  mov x0, x20
    bl ym_break
    cbz x0, 4f
    bl ym_break_code
    mov x1, x26
    bl ym_put_code
    mov x26, x0
    ldr x9, [sp, #24]
    str x21, [x9]
    b 1b
4:  cbnz x25, 8f
    ldr x25, [sp, #32]
    ldr x9, [x19, #YM_INDENT]
    add x9, x9, #1
    cmp x25, x9
    csel x25, x25, x9, ge
    cbnz x25, 8f
    mov x25, #1
8:  mov x0, #0
9:  ldp x29, x30, [sp], #48
    ret

// ym_folded(): between two pieces of a quoted or a plain text there were line breaks: x26 the end of those kept, x27 the first
ym_folded:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x27, #10
    b.ne 1f
    ldr x9, [x19, #YM_BREAKS]
    cmp x26, x9
    b.ne 2f
    mov w9, #' '
    strb w9, [x22], #1
    b 3f
1:  mov x0, x27
    mov x1, x22
    bl ym_put_code
    mov x22, x0
2:  mov x0, x26
    bl ym_join
3:  ldr x26, [x19, #YM_BREAKS]
    mov x27, #0
    ldp x29, x30, [sp], #16
    ret

// ym_white(x0 = where the blanks begin): what was skipped goes into the text
ym_white:
    cmp x0, x20
    b.hs 1f
    ldrb w9, [x0], #1
    strb w9, [x22], #1
    b ym_white
1:  ret

// ym_quoted(w0 = its quote)
// x23 the quote, x24 mark, x25 where the text begins, x26 and x27 as above, x28 a line break was seen
ym_quoted:
    YIN 80
    mov w23, w0
    mov x24, x21
    mov x25, x22
    ldr x26, [x19, #YM_BREAKS]
    mov x27, #0
    add x20, x20, #1
    add x21, x21, #1
1:  bl ym_marker
    cbz x0, 11f
    YSAY yc_quoted, x24, yp_marker
    b 9f
11: ldrb w9, [x20]
    cbnz w9, 12f
    YSAY yc_quoted, x24, yp_eof
    b 9f
12: mov x28, #0
2:  mov x0, x20
    bl ym_blankz
    cbnz x0, 5f
    ldrb w9, [x20]
    cmp w9, w23
    b.ne 3f
    cmp w23, #'\''
    b.ne 7f
    ldrb w10, [x20, #1]
    cmp w10, #'\''
    b.ne 7f
    strb w9, [x22], #1
    add x20, x20, #2
    add x21, x21, #2
    b 2b
3:  cmp w9, #'\\'
    b.ne 4f
    cmp w23, #'"'
    b.ne 4f
    add x0, x20, #1
    bl ym_break
    cbz x0, 31f
    add x20, x20, #1
    add x21, x21, #1
    bl ym_line
    mov x28, #1
    b 5f
31: mov x0, x24
    bl ym_escape
    cbz x0, 2b
    b 9f
4:  bl ym_read
    b 2b
5:  // behind a piece
    ldrb w9, [x20]
    cmp w9, w23
    b.eq 7f
    str x20, [sp, #64]
6:  bl ym_blank
    cbz x0, 61f
    add x20, x20, #1
    add x21, x21, #1
    b 6b
61: mov x0, x20
    bl ym_break
    cbz x0, 65f
    bl ym_break_code
    cbnz x28, 62f
    mov x27, x0
    mov x28, #1
    b 6b
62: mov x1, x26
    bl ym_put_code
    mov x26, x0
    b 6b
65: cbz x28, 66f
    bl ym_folded
    b 1b
66: ldr x0, [sp, #64]
    bl ym_white
    b 1b
7:  add x20, x20, #1
    add x21, x21, #1
    mov x0, #YAML_SINGLE
    cmp w23, #'\''
    b.eq 71f
    mov x0, #YAML_DOUBLE
71: mov x1, x24
    mov x2, x21
    mov x3, x25
    bl ym_scalar
9:  YOUT 80

// ym_escape(x0 = the scalar's mark): what stands behind the backslash at x20
ym_escape:
    YIN 80
    mov x24, x0
    ldrb w9, [x20, #1]
    cbz w9, 8f
    ADDR x10, ym_escapes
1:  ldrb w11, [x10], #1
    ldrb w12, [x10], #1
    cbz w11, 2f
    cmp w11, w9
    b.ne 1b
    strb w12, [x22], #1
    add x20, x20, #2
    add x21, x21, #2
    b 7f
2:  mov x25, #0                     // digits
    mov x26, #0x85
    cmp w9, #'N'
    b.eq 5f
    mov x26, #0xA0
    cmp w9, #'_'
    b.eq 5f
    mov x26, #0x2028
    cmp w9, #'L'
    b.eq 5f
    mov x26, #0x2029
    cmp w9, #'P'
    b.eq 5f
    mov x26, #0
    mov x25, #2
    cmp w9, #'x'
    b.eq 5f
    mov x25, #4
    cmp w9, #'u'
    b.eq 5f
    mov x25, #8
    cmp w9, #'U'
    b.ne 8f
5:  add x20, x20, #2
    add x21, x21, #2
    mov x23, #0
51: cmp x23, x25
    b.hs 52f
    add x0, x20, x23
    bl ym_hex
    tbz x0, #63, 510f
    YSAY yc_quoted_p, x24, yp_hex
    b 9f
510: lsl w26, w26, #4
    orr x26, x26, x0
    add x23, x23, #1
    b 51b
52: lsr x9, x26, #11
    cmp x9, #(0xD800 >> 11)
    b.eq 53f
    lsr x9, x26, #16
    cmp x9, #0x10
    b.ls 54f
53: YSAY yc_quoted_p, x24, yp_code
    b 9f
54: add x20, x20, x25
    add x21, x21, x25
    cmp x26, #0x80
    b.hs 55f
    strb w26, [x22], #1
    b 7f
55: mov w10, #0x80
    cmp x26, #0x800
    b.hs 56f
    lsr w9, w26, #6
    orr w9, w9, #0xC0
    strb w9, [x22], #1
    b 59f
56: lsr x9, x26, #16
    cbnz x9, 57f
    lsr w9, w26, #12
    orr w9, w9, #0xE0
    strb w9, [x22], #1
    b 58f
57: lsr w9, w26, #18
    orr w9, w9, #0xF0
    strb w9, [x22], #1
    ubfx w9, w26, #12, #6
    orr w9, w9, w10
    strb w9, [x22], #1
58: ubfx w9, w26, #6, #6
    orr w9, w9, w10
    strb w9, [x22], #1
59: and w9, w26, #63
    orr w9, w9, w10
    strb w9, [x22], #1
7:  mov x0, #0
    b 9f
8:  YSAY yc_quoted_p, x24, yp_escape
9:  YOUT 80

// ym_plain()
// x23 the mark of its end, x24 its beginning's, x25 where the text begins, x26 and x27 as above, x28 a line break was seen
ym_plain:
    YIN 80
    mov x23, x21
    mov x24, x21
    mov x25, x22
    ldr x26, [x19, #YM_BREAKS]
    mov x27, #0
    mov x28, #0
    str xzr, [sp, #64]              // where blanks before the next piece begin, or 0
1:  bl ym_marker
    cbnz x0, 8f
    ldrb w9, [x20]
    cmp w9, #'#'
    b.eq 8f
2:  mov x0, x20
    bl ym_blankz
    cbnz x0, 5f
    ldrb w9, [x20]
    ldr x10, [x19, #YM_FLOW]
    cmp w9, #':'
    b.ne 22f
    ldrb w11, [x20, #1]
    cbz x10, 21f
    cmp w11, #','
    b.eq 20f
    cmp w11, #'?'
    b.eq 20f
    cmp w11, #'['
    b.eq 20f
    cmp w11, #']'
    b.eq 20f
    cmp w11, #'{'
    b.eq 20f
    cmp w11, #'}'
    b.ne 21f
20: YSAY yc_plain, x24, yp_flow_colon
    b 9f
21: add x0, x20, #1
    bl ym_blankz
    cbnz x0, 8f                     // nothing blank is here, so the whole text ends
    b 3f
22: cbz x10, 3f
    cmp w9, #','
    b.eq 8f
    cmp w9, #'['
    b.eq 8f
    cmp w9, #']'
    b.eq 8f
    cmp w9, #'{'
    b.eq 8f
    cmp w9, #'}'
    b.eq 8f
3:  cbz x28, 31f
    bl ym_folded
    mov x28, #0
    b 32f
31: ldr x0, [sp, #64]
    cbz x0, 32f
    bl ym_white
32: str xzr, [sp, #64]
    bl ym_read
    mov x23, x21
    b 2b
5:  bl ym_blank
    cbnz x0, 50f
    mov x0, x20
    bl ym_break
    cbz x0, 8f
50: str x20, [sp, #64]
6:  ldrb w9, [x20]
    cmp w9, #9
    b.ne 60f
    cbz x28, 60f
    mov w10, w21                    // a tab in a line's beginning
    ldr x11, [x19, #YM_INDENT]
    cmp x10, x11
    b.gt 60f
    YSAY yc_plain, x24, yp_tab_plain
    b 9f
60: bl ym_blank
    cbz x0, 61f
    add x20, x20, #1
    add x21, x21, #1
    b 6b
61: mov x0, x20
    bl ym_break
    cbz x0, 7f
    bl ym_break_code
    cbnz x28, 62f
    mov x27, x0
    mov x28, #1
    b 6b
62: mov x1, x26
    bl ym_put_code
    mov x26, x0
    b 6b
7:  ldr x9, [x19, #YM_FLOW]
    cbnz x9, 1b
    mov w10, w21
    ldr x11, [x19, #YM_INDENT]
    cmp x10, x11
    b.gt 1b
8:  mov x0, #YAML_PLAIN
    mov x1, x24
    mov x2, x23
    mov x3, x25
    bl ym_scalar
    cbz x28, 9f
    mov x9, #1
    str x9, [x19, #YM_KEYOK]
9:  YOUT 80

// ---- the parser

// ym_event(x0 = kind, x1 = mark) -> it, with nothing else in it
ym_event:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, x19, #YM_EVS
    mov x1, #YV_SIZE
    bl ym_room
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #YV_KIND]
    stp xzr, xzr, [x0, #YV_P]
    stp xzr, xzr, [x0, #YV_TAG]
    stp xzr, xzr, [x0, #YV_STYLE]
    ldp x29, x30, [sp], #32
    ret

// ym_nothing(x0 = mark, x1 = the next state) -> G_EVENT: an empty scalar
ym_nothing:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    str x1, [x19, #YM_STATE]
    mov x1, x0
    mov x0, #YAML_EV_SCALAR
    bl ym_event
    str x19, [x0, #YV_P]
    mov x0, #G_EVENT
    ldp x29, x30, [sp], #16
    ret

// ym_push(x0 = state): where to go on behind what comes next
ym_push:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    add x0, x19, #YM_STATES
    mov x1, #8
    bl ym_room
    ldr x9, [sp, #16]
    str x9, [x0]
    ldp x29, x30, [sp], #32
    ret

// ym_pop(): the state that was put away last. It changes only x9 and x10
ym_pop:
    ldp x9, x10, [x19, #YM_STATES]
    sub x10, x10, #1
    str x10, [x19, #(YM_STATES + 8)]
    ldr x9, [x9, x10, lsl #3]
    str x9, [x19, #YM_STATE]
    ret

// ym_open(): a collection's first token: its mark is kept for an error. -> 0, or 1 on an error
ym_open:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    bl ym_peek
    cbz x0, 8f
    ldr x9, [x0, #TK_MARK]
    str x9, [sp, #16]
    add x0, x19, #YM_MARKS
    mov x1, #8
    bl ym_room
    ldr x9, [sp, #16]
    str x9, [x0]
    bl ym_take
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x29, x30, [sp], #32
    ret

// ym_mark() -> the mark of the collection that is open; it is taken away. It changes only x9 and x10
ym_mark:
    ldp x9, x10, [x19, #YM_MARKS]
    sub x10, x10, #1
    str x10, [x19, #(YM_MARKS + 8)]
    ldr x0, [x9, x10, lsl #3]
    ret

// ym_close(x0 = kind of the event, x1 = the token): a collection ends -> G_EVENT
ym_close:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x1, [x1, #TK_MARK]
    bl ym_event
    bl ym_pop
    bl ym_mark
    bl ym_take
    mov x0, #G_EVENT
    ldp x29, x30, [sp], #16
    ret

// ym_equal(x0 = p, x1 = n, x2 = q, x3 = m) -> 1 if they are the same
ym_equal:
    cmp x1, x3
    b.ne 2f
1:  cbz x1, 3f
    sub x1, x1, #1
    ldrb w9, [x0, x1]
    ldrb w10, [x2, x1]
    cmp w9, w10
    b.eq 1b
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// ym_name(x0 = p, x1 = n): the event made last has this anchor. The number is how many names there are, so a name used twice makes two anchors with one number
ym_name:
    YIN 80
    mov x23, x0
    mov x24, x1
    ldp x25, x26, [x19, #YM_NAMES]
    mov x27, x26
1:  cbz x26, 2f
    sub x26, x26, #1
    add x28, x25, x26, lsl #5
    ldp x0, x1, [x28]
    mov x2, x23
    mov x3, x24
    bl ym_equal
    cbz x0, 1b
    str x27, [x28, #16]
    b 3f
2:  add x0, x19, #YM_NAMES
    mov x1, #32
    bl ym_room
    stp x23, x24, [x0]
    stp x27, xzr, [x0, #16]
3:  ldr x9, [x19, #(YM_ALIAS + 8)]
    cmp x27, x9
    b.lo 4f
    add x0, x19, #YM_ALIAS
    mov x1, #8
    bl ym_room
4:  ldr x9, [x19, #YM_ALIAS]
    ldr x10, [x19, #(YM_EVS + 8)]
    sub x10, x10, #1
    str x10, [x9, x27, lsl #3]
    YOUT 80

// ym_full_tag(x0 = STR *handle, x1 = STR *suffix, x2 = STR *out) -> 0, or 1 if nobody has said what the handle stands for
ym_full_tag:
    YIN 80
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ldr x9, [x23, #8]
    ldp x10, x11, [x24]
    cbz x9, 8f
    ldp x26, x27, [x19, #YM_TAGS]
1:  cbz x27, 7f
    ldp x0, x1, [x26]
    ldp x2, x3, [x23]
    bl ym_equal
    cbnz x0, 2f
    add x26, x26, #32
    sub x27, x27, #1
    b 1b
2:  ldp x23, x28, [x26, #16]
    ldr x9, [x24, #8]
    add x0, x28, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x10, x0
    mov x12, x0
21: cbz x28, 22f
    ldrb w9, [x23], #1
    strb w9, [x12], #1
    sub x28, x28, #1
    b 21b
22: ldp x23, x28, [x24]
23: cbz x28, 24f
    ldrb w9, [x23], #1
    strb w9, [x12], #1
    sub x28, x28, #1
    b 23b
24: sub x11, x12, x10
8:  stp x10, x11, [x25]
    mov x0, #0
    b 9f
7:  mov x0, #1
9:  YOUT 80

// ym_node(x0 = in a block, x1 = a sequence may stand as far out as its key) -> a G_ number
// x23 and x24 these, x25 the token, x26 the node's mark
#define YN_ANCHOR 64
#define YN_HANDLE 80
#define YN_SUFFIX 96
#define YN_TAG 112
#define YN_TAGMARK 128
#define YN_HAS_TAG 136
ym_node:
    YIN 144
    mov x23, x0
    mov x24, x1
    stp xzr, xzr, [sp, #YN_ANCHOR]
    stp xzr, xzr, [sp, #YN_TAG]
    str xzr, [sp, #YN_HAS_TAG]
    bl ym_peek
    cbz x0, 99f
    mov x25, x0
    ldr x9, [x25, #TK_KIND]
    ldr x26, [x25, #TK_MARK]
    cmp x9, #T_ALIAS
    b.eq 10f
    mov x28, #0                     // 1: an anchor was there, 2: a tag
1:  cmp x9, #T_ANCHOR
    b.ne 2f
    tbnz x28, #0, 3f
    orr x28, x28, #1
    ldp x9, x10, [x25, #TK_P]
    stp x9, x10, [sp, #YN_ANCHOR]
    b 21f
2:  cmp x9, #T_TAG
    b.ne 3f
    tbnz x28, #1, 3f
    orr x28, x28, #2
    ldp x9, x10, [x25, #TK_P]
    stp x9, x10, [sp, #YN_HANDLE]
    ldp x9, x10, [x25, #TK_Q]
    stp x9, x10, [sp, #YN_SUFFIX]
    ldr x9, [x25, #TK_MARK]
    str x9, [sp, #YN_TAGMARK]
21: bl ym_take
    bl ym_peek
    cbz x0, 99f
    mov x25, x0
    ldr x9, [x25, #TK_KIND]
    b 1b
3:  tbz x28, #1, 4f
    add x0, sp, #YN_HANDLE
    add x1, sp, #YN_SUFFIX
    add x2, sp, #YN_TAG
    bl ym_full_tag
    cbz x0, 4f
    ADDR x0, yc_node
    mov x1, x26
    ADDR x2, yp_handle
    ldr x3, [sp, #YN_TAGMARK]
    bl ym_fail
    b 99f
4:  ldr x9, [x25, #TK_KIND]
    cmp x9, #T_BENTRY
    b.ne 41f
    cbz x24, 41f
    mov x27, #S_INDENTLESS
    mov x0, #YAML_EV_SEQ
    b 7f
41: cmp x9, #T_SCALAR
    b.eq 6f
    mov x27, #S_FSEQ_FIRST
    mov x0, #YAML_EV_SEQ
    cmp x9, #T_FSEQ
    b.eq 7f
    mov x27, #S_FMAP_FIRST
    mov x0, #YAML_EV_MAP
    cmp x9, #T_FMAP
    b.eq 7f
    cbz x23, 5f
    mov x27, #S_BSEQ_FIRST
    mov x0, #YAML_EV_SEQ
    cmp x9, #T_BSEQ
    b.eq 7f
    mov x27, #S_BMAP_FIRST
    mov x0, #YAML_EV_MAP
    cmp x9, #T_BMAP
    b.eq 7f
5:  cbz x28, 9f
    bl ym_pop                       // an anchor or a tag, and nothing else
    ldr x27, [x19, #YM_STATE]
    mov x0, #YAML_EV_SCALAR
    b 7f
6:  bl ym_pop
    mov x0, #YAML_EV_SCALAR
    mov x1, x26
    bl ym_event
    ldr x9, [x25, #TK_STYLE]
    str x9, [x0, #YV_STYLE]
    ldp x9, x10, [x25, #TK_P]
    stp x9, x10, [x0, #YV_P]
    ldp x9, x10, [sp, #YN_TAG]
    stp x9, x10, [x0, #YV_TAG]
    bl ym_take
    b 8f
7:  str x27, [x19, #YM_STATE]
    mov x1, x26
    bl ym_event
    str x19, [x0, #YV_P]
    ldp x9, x10, [sp, #YN_TAG]
    stp x9, x10, [x0, #YV_TAG]
8:  tbz x28, #0, 81f
    ldp x0, x1, [sp, #YN_ANCHOR]
    bl ym_name
81: mov x0, #G_EVENT
    b 100f
9:  ADDR x0, yc_bnode
    cbnz x23, 91f
    ADDR x0, yc_fnode
91: mov x1, x26
    ADDR x2, yp_content
    ldr x3, [x25, #TK_MARK]
    bl ym_fail
    b 99f
10: // *name
    ldp x27, x28, [x19, #YM_NAMES]
11: cbz x28, 13f
    ldp x0, x1, [x27]
    ldp x2, x3, [x25, #TK_P]
    bl ym_equal
    cbnz x0, 12f
    add x27, x27, #32
    sub x28, x28, #1
    b 11b
12: bl ym_pop
    mov x0, #YAML_EV_ALIAS
    mov x1, x26
    bl ym_event
    ldr x9, [x27, #16]
    str x9, [x0, #YV_P]
    bl ym_take
    b 81b
13: mov x0, #0
    mov x1, #0
    ADDR x2, yp_anchor
    mov x3, x26
    bl ym_fail
99: mov x0, #G_FAIL
100: YOUT 144

// ym_tag_known(x0 = STR *handle, x1 = STR *prefix, x2 = an earlier one stays, x3 = mark) -> 0, or 1 on an error
ym_tag_known:
    YIN 96
    mov x23, x0
    mov x24, x1
    stp x2, x3, [sp, #64]
    ldp x25, x26, [x19, #YM_TAGS]
1:  cbz x26, 3f
    ldp x0, x1, [x25]
    ldp x2, x3, [x23]
    bl ym_equal
    cbnz x0, 2f
    add x25, x25, #32
    sub x26, x26, #1
    b 1b
2:  ldp x9, x3, [sp, #64]
    cbnz x9, 8f
    mov x0, #0
    mov x1, #0
    ADDR x2, yp_dup_tag
    bl ym_fail
    b 9f
3:  add x0, x19, #YM_TAGS
    mov x1, #32
    bl ym_room
    ldp x9, x10, [x23]
    stp x9, x10, [x0]
    ldp x9, x10, [x24]
    stp x9, x10, [x0, #16]
8:  mov x0, #0
9:  YOUT 96

// ym_directives() -> 0, or 1 on an error: those before a document, and the two handles that are always known
ym_directives:
    YIN 112
    mov x23, #0                     // %YAML was there
1:  bl ym_peek
    cbz x0, 8f
    mov x24, x0
    ldr x9, [x24, #TK_KIND]
    cmp x9, #T_VERSION
    b.ne 2f
    ADDR x2, yp_dup_yaml
    cbnz x23, 7f
    mov x23, #1
    ADDR x2, yp_incompatible
    ldp x9, x10, [x24, #TK_P]
    cmp x9, #1
    b.ne 7f
    sub x10, x10, #1
    cmp x10, #1
    b.hi 7f
    b 3f
2:  cmp x9, #T_TAGDIR
    b.ne 4f
    add x0, x24, #TK_P
    add x1, x24, #TK_Q
    mov x2, #0
    ldr x3, [x24, #TK_MARK]
    bl ym_tag_known
    cbnz x0, 8f
3:  bl ym_take
    b 1b
4:  ADDR x9, yh_bang
    mov x10, #1
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    add x1, sp, #64
    mov x2, #1
    mov x3, #0
    bl ym_tag_known
    ADDR x9, yh_bangs
    mov x10, #2
    stp x9, x10, [sp, #64]
    ADDR x9, yh_core
    mov x10, #18
    stp x9, x10, [sp, #80]
    add x0, sp, #64
    add x1, sp, #80
    mov x2, #1
    mov x3, #0
    bl ym_tag_known
    mov x0, #0
    b 9f
7:  mov x0, #0
    mov x1, #0
    ldr x3, [x24, #TK_MARK]
    bl ym_fail
8:  mov x0, #1
9:  YOUT 112

// ym_kind() -> the kind of the next token, and the token in x1; 0 on an error
ym_kind:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl ym_peek
    mov x1, x0
    cbz x0, 1f
    ldr x0, [x1, #TK_KIND]
1:  ldp x29, x30, [sp], #16
    ret

// ym_step() -> a G_ number: the next event of the parser
ym_step:
    YIN 80
    ldr x23, [x19, #YM_STATE]
    cmp x23, #S_NODE
    b.hi 20f
    b.eq 15f
    cmp x23, #S_DOC
    b.eq 11f
    b.hi 13f
    cbnz x23, 12f

    bl ym_kind                      // the beginning
    cbz x0, 99f
    mov x9, #S_FIRST_DOC
    str x9, [x19, #YM_STATE]
    bl ym_take
    mov x0, #G_STREAM
    b 100f

11: // a document, if it isn't the first: over ...
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_DOC_END
    b.ne 121f
    bl ym_take
    b 11b
12: bl ym_kind
    cbz x0, 99f
    cmp x0, #T_STREAM_END
    b.eq 122f
    cmp x0, #T_VERSION
    b.eq 121f
    cmp x0, #T_TAGDIR
    b.eq 121f
    cmp x0, #T_DOC_START
    b.eq 121f
    bl ym_directives                // without ---
    cbnz x0, 99f
    mov x0, #S_DOC_END
    bl ym_push
    mov x9, #S_NODE
    str x9, [x19, #YM_STATE]
    mov x0, #G_DOC
    b 100f
121: cmp x0, #T_STREAM_END
    b.eq 122f
    bl ym_directives
    cbnz x0, 99f
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_DOC_START
    b.eq 123f
    ldr x3, [x1, #TK_MARK]
    mov x0, #0
    mov x1, #0
    ADDR x2, yp_doc_start
    bl ym_fail
    b 99f
123: mov x0, #S_DOC_END
    bl ym_push
    mov x9, #S_CONTENT
    str x9, [x19, #YM_STATE]
    bl ym_take
    mov x0, #G_DOC
    b 100f
122: mov x9, #S_END
    str x9, [x19, #YM_STATE]
    ldr x9, [x1, #TK_MARK]
    str x9, [x19, #YM_WS]           // where the end was
    bl ym_take
    mov x0, #G_STREAM_END
    b 100f

13: cmp x23, #S_DOC_END
    b.eq 14f
    bl ym_kind                      // behind ---
    cbz x0, 99f
    cmp x0, #T_STREAM_END
    b.eq 131f
    cmp x0, #T_VERSION
    b.lo 15f
    cmp x0, #T_DOC_END
    b.hi 15f
131: ldr x0, [x1, #TK_MARK]
    bl ym_pop
    ldr x1, [x19, #YM_STATE]
    bl ym_nothing
    b 100f

14: // a document's end
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_DOC_END
    b.ne 141f
    bl ym_take
141: str xzr, [x19, #(YM_TAGS + 8)]
    mov x9, #S_DOC
    str x9, [x19, #YM_STATE]
    mov x0, #G_DOC_END
    b 100f

15: mov x0, #1
    mov x1, #0
    bl ym_node
    b 100f

20: cmp x23, #S_INDENTLESS
    b.hi 30f
    b.eq 25f
    cmp x23, #S_BSEQ
    b.eq 21f
    bl ym_open
    cbnz x0, 99f
21: bl ym_kind                      // - in a block
    cbz x0, 99f
    cmp x0, #T_BENTRY
    b.ne 23f
    ldr x24, [x1, #TK_END]
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_BENTRY
    b.eq 22f
    cmp x0, #T_BEND
    b.eq 22f
    mov x0, #S_BSEQ
    bl ym_push
    b 15b
22: mov x0, x24
    mov x1, #S_BSEQ
    bl ym_nothing
    b 100f
23: cmp x0, #T_BEND
    b.ne 24f
    mov x0, #YAML_EV_SEQ_END
    bl ym_close
    b 100f
24: ADDR x23, yc_bcoll
    ADDR x24, yp_dash
    b 90f

25: bl ym_kind                      // - as far out as the key
    cbz x0, 99f
    cmp x0, #T_BENTRY
    b.ne 27f
    ldr x24, [x1, #TK_END]
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_BENTRY
    b.eq 26f
    cmp x0, #T_KEY
    b.eq 26f
    cmp x0, #T_VALUE
    b.eq 26f
    cmp x0, #T_BEND
    b.eq 26f
    mov x0, #S_INDENTLESS
    bl ym_push
    b 15b
26: mov x0, x24
    mov x1, #S_INDENTLESS
    bl ym_nothing
    b 100f
27: ldr x1, [x1, #TK_MARK]
    mov x0, #YAML_EV_SEQ_END
    bl ym_event
    bl ym_pop
    mov x0, #G_EVENT
    b 100f

30: cmp x23, #S_BMAP_VALUE
    b.hi 40f
    b.eq 35f
    cmp x23, #S_BMAP_KEY
    b.eq 31f
    bl ym_open
    cbnz x0, 99f
31: bl ym_kind                      // a key in a block
    cbz x0, 99f
    cmp x0, #T_KEY
    b.ne 33f
    mov x25, #S_BMAP_VALUE
311: ldr x24, [x1, #TK_END]
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_KEY
    b.eq 32f
    cmp x0, #T_VALUE
    b.eq 32f
    cmp x0, #T_BEND
    b.eq 32f
    mov x0, x25
    bl ym_push
    mov x0, #1
    mov x1, #1
    bl ym_node
    b 100f
32: mov x0, x24
    mov x1, x25
    bl ym_nothing
    b 100f
33: cmp x0, #T_BEND
    b.ne 34f
    mov x0, #YAML_EV_MAP_END
    bl ym_close
    b 100f
34: ADDR x23, yc_bmap
    ADDR x24, yp_expected_key
    b 90f
35: bl ym_kind                      // its value
    cbz x0, 99f
    mov x25, #S_BMAP_KEY
    cmp x0, #T_VALUE
    b.eq 311b
    ldr x0, [x1, #TK_MARK]
    mov x1, x25
    bl ym_nothing
    b 100f

40: cmp x23, #S_FSEQ_END
    b.hi 60f
    b.eq 57f
    cmp x23, #S_FSEQ_KEY
    b.eq 50f
    b.hi 55f
    cmp x23, #S_FSEQ
    b.eq 41f
    bl ym_open
    cbnz x0, 99f
41: bl ym_kind                      // in [ ]
    cbz x0, 99f
    cmp x0, #T_FSEQ_END
    b.eq 45f
    cmp x23, #S_FSEQ
    b.ne 43f
    cmp x0, #T_FENTRY
    b.eq 42f
    ADDR x23, yc_fseq
    ADDR x24, yp_fseq
    b 90f
42: bl ym_take
    bl ym_kind
    cbz x0, 99f
43: cmp x0, #T_KEY
    b.ne 44f
    mov x9, #S_FSEQ_KEY
    str x9, [x19, #YM_STATE]
    ldr x1, [x1, #TK_MARK]
    mov x0, #YAML_EV_MAP
    bl ym_event
    str x19, [x0, #YV_P]
    bl ym_take
    mov x0, #G_EVENT
    b 100f
44: cmp x0, #T_FSEQ_END
    b.eq 45f
    mov x0, #S_FSEQ
    b 80f
45: mov x0, #YAML_EV_SEQ_END
    bl ym_close
    b 100f

50: bl ym_kind                      // the key of a pair in [ ]
    cbz x0, 99f
    cmp x0, #T_VALUE
    b.eq 51f
    cmp x0, #T_FENTRY
    b.eq 51f
    cmp x0, #T_FSEQ_END
    b.eq 51f
    mov x0, #S_FSEQ_VALUE
    b 80f
51: ldr x24, [x1, #TK_END]          // the crate takes the token away here, too
    bl ym_take
    mov x0, x24
    mov x1, #S_FSEQ_VALUE
    bl ym_nothing
    b 100f
55: bl ym_kind                      // its value
    cbz x0, 99f
    cmp x0, #T_VALUE
    b.ne 56f
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_FENTRY
    b.eq 56f
    cmp x0, #T_FSEQ_END
    b.eq 56f
    mov x0, #S_FSEQ_END
    b 80f
56: ldr x0, [x1, #TK_MARK]
    mov x1, #S_FSEQ_END
    bl ym_nothing
    b 100f
57: bl ym_kind                      // its end
    cbz x0, 99f
    mov x9, #S_FSEQ
    str x9, [x19, #YM_STATE]
    ldr x1, [x1, #TK_MARK]
    mov x0, #YAML_EV_MAP_END
    bl ym_event
    mov x0, #G_EVENT
    b 100f

60: cmp x23, #S_FMAP_KEY
    b.hi 70f
    b.eq 61f
    bl ym_open
    cbnz x0, 99f
61: bl ym_kind                      // in { }
    cbz x0, 99f
    cmp x0, #T_FMAP_END
    b.eq 65f
    cmp x23, #S_FMAP_KEY
    b.ne 63f
    cmp x0, #T_FENTRY
    b.eq 62f
    ADDR x23, yc_fmap
    ADDR x24, yp_fmap
    b 90f
62: bl ym_take
    bl ym_kind
    cbz x0, 99f
63: cmp x0, #T_KEY
    b.ne 64f
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_VALUE
    b.eq 631f
    cmp x0, #T_FENTRY
    b.eq 631f
    cmp x0, #T_FMAP_END
    b.eq 631f
    mov x0, #S_FMAP_VALUE
    b 80f
631: ldr x0, [x1, #TK_MARK]
    mov x1, #S_FMAP_VALUE
    bl ym_nothing
    b 100f
64: cmp x0, #T_FMAP_END
    b.eq 65f
    mov x0, #S_FMAP_EMPTY
    b 80f
65: mov x0, #YAML_EV_MAP_END
    bl ym_close
    b 100f

70: cmp x23, #S_END
    b.eq 98f
    bl ym_kind                      // a value in { }
    cbz x0, 99f
    cmp x23, #S_FMAP_EMPTY
    b.eq 71f
    cmp x0, #T_VALUE
    b.ne 71f
    bl ym_take
    bl ym_kind
    cbz x0, 99f
    cmp x0, #T_FENTRY
    b.eq 71f
    cmp x0, #T_FMAP_END
    b.eq 71f
    mov x0, #S_FMAP_KEY
    b 80f
71: ldr x0, [x1, #TK_MARK]
    mov x1, #S_FMAP_KEY
    bl ym_nothing
    b 100f

80: // a node within brackets, and then the state x0
    bl ym_push
    mov x0, #0
    mov x1, #0
    bl ym_node
    b 100f
90: // the error x24 at the token x1, in the collection x23
    ldr x25, [x1, #TK_MARK]
    bl ym_mark
    mov x1, x0
    mov x0, x23
    mov x2, x24
    mov x3, x25
    bl ym_fail
    b 99f
98: mov x0, #G_STREAM_END
    b 100f
99: mov x0, #G_FAIL
100: YOUT 80

// ---- the document

// int64_t yaml_read(const uint8_t *p, uint64_t n, YAML_DOC *out): the first document of a text that is UTF-8. 0, or -1 if this module isn't sure of it
FN(yaml_read)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    ADDR x19, SYM(ym_s)
    mov x9, #0
1:  add x10, x19, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #YM_STATE_SIZE
    b.lo 1b
    stp xzr, xzr, [x25]
    stp xzr, xzr, [x25, #16]
    stp xzr, xzr, [x25, #32]
    mov x9, #0x1000000              // 16 MiB: more has nobody
    cmp x24, x9
    b.hi 98f
    add x0, x24, #16                // the text, with 0 behind it
    bl SYM(arena_alloc)
    mov x20, x0
    str x20, [x19, #YM_BASE]
    mov x9, #0
2:  sub x10, x24, x9
    cmp x10, #8
    b.lo 21f
    ldr x11, [x23, x9]
    str x11, [x20, x9]
    add x9, x9, #8
    b 2b
21: cmp x9, x24
    b.hs 22f
    ldrb w11, [x23, x9]
    strb w11, [x20, x9]
    add x9, x9, #1
    b 21b
22: add x9, x20, x24
    str x9, [x19, #YM_END]
    add x0, x24, #16
    bl SYM(arena_alloc)
    str x0, [x19, #YM_BREAKS]
    lsl x0, x24, #1
    add x0, x0, #512
    bl SYM(arena_alloc)
    mov x22, x0
    mov x21, #0

    mov x9, #0                      // signs that no YAML may hold
3:  cmp x9, x24
    b.hs 5f
    ldrb w10, [x20, x9]
    sub w11, w10, #0x20
    cmp w11, #(0x7F - 0x20)
    b.lo 38f
    cmp w10, #0x7F
    b.hi 32f
    cmp w10, #9
    b.eq 38f
    cmp w10, #10
    b.eq 38f
    cmp w10, #13
    b.eq 38f
31: cbz x9, 311f                    // here is one. The crate looks at 16 KiB at a time, before it reads them
    mov x11, #(16384 - 4)
    cmp x9, x11
    b.hs 98f
311: mov x23, x9
    mov x24, x22
    ADDR x0, yp_control
    bl ym_words
    cbz x23, 312f
    ADDR x0, yw_position
    bl ym_words
    mov x0, x23
    bl ym_number
312: sub x9, x22, x24
    stp x24, x9, [x19, #YM_ERR]
    b 7f
32: cmp w10, #0xC2
    b.ne 33f
    add x11, x9, #1                 // U+0080 to U+009F, but not U+0085
    ldrb w11, [x20, x11]
    cmp w11, #0xA0
    b.hs 38f
    cmp w11, #0x85
    b.ne 31b
    b 38f
33: cmp w10, #0xEF
    b.ne 38f
    add x11, x9, #1                 // U+FFFE and U+FFFF
    ldrb w11, [x20, x11]
    cmp w11, #0xBF
    b.ne 38f
    add x11, x9, #2
    ldrb w11, [x20, x11]
    cmp w11, #0xBE
    b.hs 31b
38: add x9, x9, #1
    b 3b

5:  bl ym_step
    cmp x0, #G_EVENT
    b.eq 5b
    b.lo 7f
    cmp x0, #G_DOC_END
    b.eq 6f
    cmp x0, #G_STREAM_END
    b.ne 5b
    mov x0, #YAML_EV_VOID           // there is none
    ldr x1, [x19, #YM_WS]
    bl ym_event
    b 7f
6:  ldp x9, x10, [x19, #YM_EVS]     // is there one more?
    stp x9, x10, [x25, #YD_EVENTS]
    bl ym_step
    cmp x0, #G_STREAM_END
    cset x9, ne
    str x9, [x25, #YD_MORE]
    b 8f
7:  ldp x9, x10, [x19, #YM_EVS]
    stp x9, x10, [x25, #YD_EVENTS]
    ldp x9, x10, [x19, #YM_ERR]
    stp x9, x10, [x25, #YD_ERR]
8:  ldr x9, [x19, #YM_ALIAS]
    str x9, [x25, #YD_ALIASES]
    ldr x9, [x19, #YM_UNSURE]
    cbnz x9, 98f
    mov x0, #0
    b 99f
98: mov x0, #-1
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(yaml_read)

RODATA
WORDS ym_uri_signs, ";/?:@&=+$.!~*'()"

// ---- values: what serde_norway makes of the events when nobody tells it a type (value/de.rs, de.rs `deserialize_any`)
//
// From here on x22 is where an error's words go, and only while it is made.

// who reads the events
#define YC_DOC 0
#define YC_JUMPS 8              // over aliases, so far
#define YC_ERR 16               // STR
#define YC_TAGS 32              // 1: each value with a tag becomes a node of its own. 0: only a list or map does, and ym_tagged says that there was one
#define YC_WANTS 40             // where a number of more than 64 bits stands: what was wanted there
#define YC_SIZE 48
#define YC_CONTENT 2            // YC_TAGS: for serde's `Content`, which takes no tag, but a key twice
// a place in the document, for the words of an error
#define PA_KIND 0
#define PA_PARENT 8
#define PA_P 16                 // a key's text, or an index
#define PA_N 24
#define PA_SIZE 32
#define PA_ROOT 0
#define PA_SEQ 1
#define PA_MAP 2
#define PA_ALIAS 3
#define PA_UNKNOWN 4
#define YL_DEPTH 128
#define YL_TAGGED 256           // beside the levels left: the tag of this value has been seen

BSS_SYM(ym_tagged, 8, 3)        // 1: something had a tag of its own

RODATA
WORDS yv_eof, "EOF while parsing a value"
WORDS yv_more, "deserializing from YAML containing more than one document is not supported"
WORDS yv_deep, "recursion limit exceeded"
WORDS yv_often, "repetition limit exceeded"
WORDS yv_twice, "duplicate entry "
WORDS yv_with_key, "with key "
WORDS yv_with_null, "with null key"
WORDS yv_in_map, "in YAML map"
WORDS yv_type, "invalid type: "
WORDS yv_value_is, "invalid value: string "
WORDS yv_integer, "integer `"
WORDS yv_as_u128, "` as u128"
WORDS yv_as_i128, "` as i128"
WORDS yv_any_yaml, "any YAML value"
WORDS yv_wants, ", expected "
WORDS yv_a_bool, "a boolean"
WORDS yv_an_int, "an integer"
WORDS yv_a_float, "a float"
WORDS yv_null, "null"
WORDS yv_true, "true"
WORDS yv_false, "false"
WORDS yv_inf, ".inf"
WORDS yv_ninf, "-.inf"
WORDS yv_nan, ".nan"
// what counts as the same word: one with each spelling, up to an empty one
WORDS yv_nulls, "null\0Null\0NULL\0~\0"
WORDS yv_trues, "true\0True\0TRUE\0"
WORDS yv_falses, "false\0False\0FALSE\0"
WORDS yv_infs, ".inf\0.Inf\0.INF\0"
WORDS yv_ninfs, "-.inf\0-.Inf\0-.INF\0"
WORDS yv_nans, ".nan\0.NaN\0.NAN\0"

TEXT
// ym_bytes(x0 = p, x1 = n): puts them at x22
ym_bytes:
    cbz x1, 1f
    ldrb w9, [x0], #1
    strb w9, [x22], #1
    sub x1, x1, #1
    b ym_bytes
1:  ret

// ym_one_of(x0 = p, x1 = n, x2 = words, each with 0 behind it, and an empty one at the end) -> 1 if it is one of them
ym_one_of:
1:  ldrb w9, [x2]
    cbz w9, 8f
    mov x10, #0
2:  ldrb w9, [x2], #1
    cbz w9, 4f
    cmp x10, x1
    b.hs 3f
    ldrb w11, [x0, x10]
    add x10, x10, #1
    cmp w9, w11
    b.eq 2b
3:  ldrb w9, [x2], #1               // not this one: behind it
    cbnz w9, 3b
    b 1b
4:  cmp x10, x1
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ym_place(x0 = path): as the crate shows it, at x22
ym_place:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ldr x9, [x0, #PA_KIND]
    cbnz x9, 1f
    mov w9, #'.'
    strb w9, [x22], #1
    b 9f
1:  ldr x0, [x0, #PA_PARENT]
    cmp x9, #PA_SEQ
    b.eq 2f
    cmp x9, #PA_ALIAS
    b.eq 3f
    ldr x10, [x0, #PA_KIND]
    cbz x10, 4f
    bl ym_place
    mov w9, #'.'
    strb w9, [x22], #1
4:  ldr x9, [sp, #16]
    ldr x10, [x9, #PA_KIND]
    ldp x0, x1, [x9, #PA_P]
    cmp x10, #PA_MAP
    b.ne 5f
    bl ym_bytes
    b 9f
5:  mov w9, #'?'
    strb w9, [x22], #1
    b 9f
2:  bl ym_place
    mov w9, #'['
    strb w9, [x22], #1
    ldr x9, [sp, #16]
    ldr x0, [x9, #PA_P]
    bl ym_number
    mov w9, #']'
    strb w9, [x22], #1
    b 9f
3:  bl ym_place
9:  ldp x29, x30, [sp], #32
    ret

// ym_say(x0 = the reader, x1 = path or 0, x2 = how much more than 512 bytes there will be): an error begins, with its place. x22 is set
ym_say:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, x2, #512
1:  cbz x1, 3f
    ldr x9, [x1, #PA_KIND]
    cbz x9, 3f
    add x0, x0, #24
    cmp x9, #PA_MAP
    b.ne 2f
    ldr x10, [x1, #PA_N]
    add x0, x0, x10
2:  ldr x1, [x1, #PA_PARENT]
    b 1b
3:  bl SYM(arena_alloc)
    mov x22, x0
    ldp x9, x1, [sp, #16]
    str x22, [x9, #YC_ERR]
    cbz x1, 9f
    ldr x9, [x1, #PA_KIND]
    cbz x9, 9f
    mov x0, x1
    bl ym_place
    mov w9, #':'
    strb w9, [x22], #1
    mov w9, #' '
    strb w9, [x22], #1
9:  ldp x29, x30, [sp], #32
    ret

// ym_said(x0 = the reader, x1 = mark or 0) -> 1: the error ends
ym_said:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    cbz x1, 1f
    mov x0, x1
    bl ym_where
1:  ldr x9, [sp, #16]
    ldr x10, [x9, #YC_ERR]
    sub x10, x22, x10
    str x10, [x9, #(YC_ERR + 8)]
    mov x0, #1
    ldp x29, x30, [sp], #32
    ret

// ym_next(x0 = the reader, x1 = u64 *position) -> the event there, or 0: then the error is what the document ends with
ym_next:
    ldr x9, [x0, #YC_DOC]
    ldp x10, x11, [x9, #YD_EVENTS]
    ldr x12, [x1]
    cmp x12, x11
    b.hs 1f
    add x0, x10, x12, lsl #6
    ret
1:  ldp x10, x11, [x9, #YD_ERR]
    cbnz x10, 2f
    ADDR x10, yv_eof
    mov x11, #25
2:  stp x10, x11, [x0, #YC_ERR]
    mov x0, #0
    ret

// ym_digits(x0 = p, x1 = n, x2 = base) -> 0 and the number in x1 (low) and x2 (high), 1 if it has more than 128 bits, 2 if these aren't digits
ym_digits:
    mov x9, #0
    mov x10, #0
    mov x11, #0                     // too much
    cbz x1, 8f
1:  cbz x1, 5f
    ldrb w12, [x0], #1
    sub x1, x1, #1
    sub w13, w12, #'0'
    cmp w13, #10
    b.lo 2f
    orr w12, w12, #0x20
    sub w12, w12, #'a'
    cmp w12, #6
    b.hs 8f
    add w13, w12, #10
2:  cmp x13, x2
    b.hs 8f
    cbnz x11, 1b
    umulh x14, x9, x2
    umulh x15, x10, x2
    mul x9, x9, x2
    mul x10, x10, x2
    cbnz x15, 4f
    add x10, x10, x14
    cmp x10, x14
    b.lo 4f
    add x9, x9, x13
    cmp x9, x13
    b.hs 1b
    add x10, x10, #1
    cbnz x10, 1b
4:  mov x11, #1
    b 1b
5:  mov x0, x11
    mov x1, x9
    mov x2, x10
    ret
8:  mov x0, #2
    ret

// ym_zeros(x0 = p, x1 = n) -> 1 if it is digits with a 0 before them, which YAML 1.2 reads as text
ym_zeros:
    cbz x1, 8f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'+'
    b.ne 2f
1:  add x0, x0, #1
    sub x1, x1, #1
2:  cmp x1, #1
    b.ls 8f
    ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 8f
3:  sub x1, x1, #1
    cbz x1, 7f
    ldrb w9, [x0, #1]!
    sub w9, w9, #'0'
    cmp w9, #10
    b.lo 3b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ym_int(x0 = p, x1 = n, x2 = YAML_NODE *to) -> 0 an integer, 1 not one. One of more than 64 bits: 2, or 3 below 0, with its size in x1 (low) and x2 (high)
ym_int:
    YIN 80
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, #0                     // below 0
    cbz x1, 8f
    ldrb w9, [x0]
    cmp w9, #'-'
    cset x26, eq
    b.eq 1f
    cmp w9, #'+'
    b.ne 2f
1:  add x0, x0, #1
    subs x1, x1, #1
    b.eq 8f
2:  cmp x1, #2
    b.lo 3f
    ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 3f
    ldrb w9, [x0, #1]
    mov x2, #16
    cmp w9, #'x'
    b.eq 25f
    mov x2, #8
    cmp w9, #'o'
    b.eq 25f
    mov x2, #2
    cmp w9, #'b'
    b.ne 3f
25: add x0, x0, #2
    sub x1, x1, #2
    b 4f
3:  mov x27, x0
    mov x28, x1
    mov x0, x23
    mov x1, x24
    bl ym_zeros
    cbnz x0, 8f
    mov x0, x27
    mov x1, x28
    mov x2, #10
4:  bl ym_digits
    cbnz x0, 8f
    cbnz x26, 5f
    mov x0, #2
    cbnz x2, 9f
    mov x27, x1
    b 6f
5:  mov x9, #(1 << 63)
    cbnz x2, 51f
    mov x27, x1
    cmp x1, x9
    b.ls 6f
    mov x0, #3
    b 9f
51: mov x0, #3
    cmp x2, x9
    b.lo 9f
    b.hi 8f
    cbz x1, 9f
    b 8f
6:  cmp x27, #0                     // -0 is 0
    csel x26, x26, x27, ne
    mov x28, x22
    mov x0, #32
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, x0
    cbz x26, 7f
    mov w9, #'-'
    strb w9, [x22], #1
7:  mov x0, x27
    bl ym_number
    sub x9, x22, x23
    mov x22, x28
    mov x10, #YAML_SCALAR
    stp x10, x23, [x25, #YN_KIND]
    stp x9, xzr, [x25, #YN_LEN]
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  YOUT 80

// ym_float(x0 = p, x1 = n, x2 = YAML_NODE *to) -> 0, or 1 if it is none, or not a finite one
ym_float:
    YIN 80
    // [sp, #64] its bits
    mov x23, x0
    mov x24, x1
    mov x25, x2
    cbz x1, 8f
    ldrb w9, [x0]
    cmp w9, #'+'
    b.ne 1f
    add x23, x23, #1
    subs x24, x24, #1
    b.eq 8f
    ldrb w9, [x23]
    cmp w9, #'+'
    b.eq 8f
    cmp w9, #'-'
    b.eq 8f
    b 2f
1:  ADDR x2, yv_ninfs               // without a plus sign before it only
    bl ym_one_of
    ADDR x26, yv_ninf
    mov x27, #5
    cbnz x0, 7f
    mov x0, x23
    mov x1, x24
    ADDR x2, yv_nans
    bl ym_one_of
    ADDR x26, yv_nan
    mov x27, #4
    cbnz x0, 7f
2:  mov x0, x23
    mov x1, x24
    ADDR x2, yv_infs
    bl ym_one_of
    ADDR x26, yv_inf
    mov x27, #4
    cbnz x0, 7f
    // Rust takes .5 and 5. and 005, f64_parse as JSON has it doesn't: into its form
    add x0, x24, #16
    bl SYM(arena_alloc)
    mov x26, x0
    mov x12, x0                     // to
    add x13, x23, x24               // end
    ldrb w9, [x23]
    cmp w9, #'-'
    b.ne 3f
    strb w9, [x12], #1
    add x23, x23, #1
3:  mov x10, #0                     // digits before the point
    mov x11, #0                     // and behind it
    mov x14, x12
31: cmp x23, x13
    b.hs 34f
    ldrb w9, [x23]
    sub w15, w9, #'0'
    cmp w15, #10
    b.hs 34f
    add x23, x23, #1
    add x10, x10, #1
    cbnz w15, 33f
    cmp x12, x14                    // a 0 in front says nothing
    b.eq 31b
33: strb w9, [x12], #1
    b 31b
34: cmp x12, x14
    b.ne 35f
    mov w15, #'0'
    strb w15, [x12], #1
35: cmp x23, x13
    b.hs 4f
    cmp w9, #'.'
    b.ne 4f
    add x23, x23, #1
    mov x14, x12
    strb w9, [x12], #1
36: cmp x23, x13
    b.hs 37f
    ldrb w9, [x23]
    sub w15, w9, #'0'
    cmp w15, #10
    b.hs 37f
    strb w9, [x12], #1
    add x23, x23, #1
    add x11, x11, #1
    b 36b
37: cmp x11, #0
    csel x12, x12, x14, ne
4:  orr x9, x10, x11
    cbz x9, 8f
41: cmp x23, x13                    // the exponent as it is
    b.hs 42f
    ldrb w9, [x23], #1
    strb w9, [x12], #1
    b 41b
42: sub x27, x12, x26
    mov x0, x26
    mov x1, x27
    add x2, sp, #64
    bl SYM(f64_parse)
    cbnz x0, 8f
    mov x0, #40
    bl SYM(arena_alloc)
    mov x26, x0
    mov x1, x0
    ldr x0, [sp, #64]
    bl SYM(f64_format)
    mov x27, x0
    cbz x0, 8f
    mov x9, #0                      // this crate has no + in 1e16
43: cmp x9, x27
    b.hs 7f
    ldrb w10, [x26, x9]
    add x9, x9, #1
    cmp w10, #'+'
    b.ne 43b
44: cmp x9, x27
    b.hs 45f
    ldrb w10, [x26, x9]
    add x11, x26, x9
    strb w10, [x11, #-1]
    add x9, x9, #1
    b 44b
45: sub x27, x27, #1
7:  mov x9, #YAML_SCALAR
    stp x9, x26, [x25, #YN_KIND]
    stp x27, xzr, [x25, #YN_LEN]
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  YOUT 80

// ym_big(x0 = low, x1 = high): this number in decimal, at x22
ym_big:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    lsr x9, x0, #32
    stp w0, w9, [sp, #16]
    lsr x9, x1, #32
    stp w1, w9, [sp, #24]
    add x13, sp, #80                // its digits, from behind
    mov x14, #10
1:  mov x9, #4
    mov x10, #0                     // rest
    mov x15, #0                     // is anything left?
2:  sub x9, x9, #1
    add x12, sp, #16
    ldr w11, [x12, x9, lsl #2]
    orr x11, x11, x10, lsl #32
    udiv x0, x11, x14
    msub x10, x0, x14, x11
    str w0, [x12, x9, lsl #2]
    orr x15, x15, x0
    cbnz x9, 2b
    add w10, w10, #'0'
    strb w10, [x13, #-1]!
    cbnz x15, 1b
    add x12, sp, #80
3:  ldrb w9, [x13], #1
    strb w9, [x22], #1
    cmp x13, x12
    b.lo 3b
    ldp x29, x30, [sp], #80
    ret

// ym_same(x0, x1 = YAML_NODE *) -> 1 if the crate takes them for the same value
ym_same:
    YIN 80
    mov x23, x0
    mov x24, x1
    ldr x9, [x23, #YN_KIND]
    ldr x10, [x24, #YN_KIND]
    cmp x9, x10
    b.ne 8f
    ldp x25, x26, [x23, #YN_DATA]
    ldp x27, x28, [x24, #YN_DATA]
    cbz x9, 7f
    cmp x9, #YAML_SCALAR
    b.eq 2f
    b.hi 3f
    cmp x25, x27                    // true or false
    b.ne 8f
    b 7f
2:  ldr x9, [x23, #YN_FLAGS]
    ldr x10, [x24, #YN_FLAGS]
    cmp x9, x10
    b.ne 8f
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, x28
    bl ym_equal
    cbnz x0, 7f
    ldr x9, [x23, #YN_FLAGS]        // 0.0 and -0.0
    cbnz x9, 8f
    add x9, x26, x28
    cmp x9, #7
    b.ne 8f
    cmp x26, #4
    csel x0, x25, x27, eq
    csel x2, x27, x25, eq
    ldrb w9, [x0], #1
    cmp w9, #'-'
    b.ne 8f
    mov x1, #3
    mov x3, #3
    mov x23, x0
    bl ym_equal
    cbz x0, 8f
    ldrb w9, [x23]
    cmp w9, #'0'
    b.ne 8f
    ldrb w9, [x23, #2]
    cmp w9, #'0'
    b.ne 8f
    b 7f
3:  cmp x9, #YAML_MAP
    b.eq 5f
    b.hi 6f
    cmp x26, x28
    b.ne 8f
4:  cbz x26, 7f
    mov x0, x25
    mov x1, x27
    bl ym_same
    cbz x0, 8f
    add x25, x25, #YN_SIZE
    add x27, x27, #YN_SIZE
    sub x26, x26, #1
    b 4b
5:  cmp x26, x28                    // maps are the same in any order
    b.ne 8f
51: cbz x26, 7f
    mov x23, x27
    mov x24, x28
52: cbz x24, 8f
    ldr x0, [x25, #YE_KEY]
    ldr x1, [x23, #YE_KEY]
    bl ym_same
    cbnz x0, 53f
    add x23, x23, #YE_SIZE
    sub x24, x24, #1
    b 52b
53: add x0, x25, #YE_VAL
    add x1, x23, #YE_VAL
    bl ym_same
    cbz x0, 8f
    add x25, x25, #YE_SIZE
    sub x26, x26, #1
    b 51b
6:  ldp x0, x1, [x26]               // with a tag
    ldp x2, x3, [x28]
    bl ym_equal
    cbz x0, 8f
    mov x0, x25
    mov x1, x27
    bl ym_same
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  YOUT 80

// ym_text(x0 = YAML_NODE *) -> x0 = p, x1 = n: a scalar's text
ym_text:
    ldr x9, [x0, #YN_KIND]
    cmp x9, #YAML_SCALAR
    b.ne 1f
    ldp x0, x1, [x0, #YN_DATA]
    ret
1:  cmp x9, #YAML_BOOL
    b.ne 3f
    ldr x9, [x0, #YN_DATA]
    ADDR x0, yv_true
    mov x1, #4
    cbnz x9, 2f
    ADDR x0, yv_false
    mov x1, #5
2:  ret
3:  mov x1, #0
    ret

// ym_scalar_value(x0 = the reader, x1 = event, x2 = path, x3 = its tag has been seen, x4 = YAML_NODE *to) -> 0 or 1. What stands in `to` is 0 before
ym_scalar_value:
    YIN 112
    // [sp, #64] an STR, [sp, #80] a number's size, [sp, #96] x22
    str x22, [sp, #96]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x4
    cbnz x3, 5f
    ldp x27, x28, [x24, #YV_TAG]
    cbz x27, 5f
    cmp x28, #21                    // from tag:yaml.org,2002:int
    b.lo 4f
    cmp x28, #23                    // to tag:yaml.org,2002:float
    b.hi 4f
    mov x0, x27
    mov x1, #18
    ADDR x2, yh_core
    mov x3, #18
    bl ym_equal
    cbz x0, 4f
    add x27, x27, #18
    sub x28, x28, #18
    mov x0, x27
    mov x1, x28
    ADDR x2, yv_nulls
    bl ym_one_of
    cbz x0, 11f
    ldrb w9, [x27]
    cmp w9, #'n'
    b.ne 11f
    ldp x0, x1, [x24, #YV_P]        // !!null
    ADDR x2, yv_nulls
    bl ym_one_of
    ADDR x27, yv_null
    cbnz x0, 8f
    b 7f
11: mov x0, x27
    mov x1, x28
    ADDR x2, ym_tag_bool
    bl ym_one_of
    cbz x0, 2f
    mov x28, #1                     // !!bool
    b 6f
2:  mov x0, x27
    mov x1, x28
    ADDR x2, ym_tag_int
    bl ym_one_of
    cbz x0, 3f
    ldp x0, x1, [x24, #YV_P]
    mov x2, x26
    bl ym_int
    ADDR x27, yv_an_int
    cbz x0, 8f
    cmp x0, #1
    b.eq 7f
    b 65f
3:  mov x0, x27
    mov x1, x28
    ADDR x2, ym_tag_float
    bl ym_one_of
    cbz x0, 4f
    ldp x0, x1, [x24, #YV_P]
    mov x2, x26
    bl ym_float
    ADDR x27, yv_a_float
    cbz x0, 8f
    b 7f
4:  // a text
    ldp x9, x10, [x24, #YV_P]
    mov x11, #YAML_SCALAR
    mov x12, #1
    stp x11, x9, [x26, #YN_KIND]
    stp x10, x12, [x26, #YN_LEN]
    b 8f
5:  ldr x9, [x24, #YV_STYLE]
    cbnz x9, 4b
    ldp x0, x1, [x24, #YV_P]
    cbz x1, 8f
    ADDR x2, yv_nulls
    bl ym_one_of
    cbnz x0, 8f
    mov x28, #0
6:  ldp x0, x1, [x24, #YV_P]
    ADDR x2, yv_trues
    bl ym_one_of
    mov x9, #YAML_BOOL
    mov x10, #1
    cbnz x0, 61f
    ldp x0, x1, [x24, #YV_P]
    ADDR x2, yv_falses
    bl ym_one_of
    mov x9, #YAML_BOOL
    mov x10, #0
    cbz x0, 62f
61: stp x9, x10, [x26, #YN_KIND]
    b 8f
62: ADDR x27, yv_a_bool
    cbnz x28, 7f
    ldp x0, x1, [x24, #YV_P]
    mov x2, x26
    bl ym_int
    cbz x0, 8f
    cmp x0, #1
    b.ne 65f
    ldp x0, x1, [x24, #YV_P]
    bl ym_zeros
    cbnz x0, 4b
    ldp x0, x1, [x24, #YV_P]
    mov x2, x26
    bl ym_float
    cbnz x0, 4b
    b 8f
65: // more than 64 bits
    mov x27, x0
    stp x1, x2, [sp, #80]
    mov x0, x23
    mov x1, x25
    mov x2, #0
    bl ym_say
    ADDR x0, yv_type
    bl ym_words
    ADDR x0, yv_integer
    bl ym_words
    cmp x27, #3
    b.ne 66f
    mov w9, #'-'
    strb w9, [x22], #1
66: ldp x0, x1, [sp, #80]
    bl ym_big
    ADDR x0, yv_as_u128
    cmp x27, #3
    b.ne 67f
    ADDR x0, yv_as_i128
67: bl ym_words
    ADDR x0, yv_wants
    bl ym_words
    ldr x0, [x23, #YC_WANTS]
    bl ym_words
    b 75f
7:  // the tag says what it isn't: the words for that are x27
    ldp x0, x1, [x24, #YV_P]
    add x2, sp, #64
    bl SYM(err_debug_quote)
    mov x0, x23
    mov x1, x25
    ldr x2, [sp, #72]
    bl ym_say
    ADDR x0, yv_value_is
    bl ym_words
    ldp x0, x1, [sp, #64]
    bl ym_bytes
    ADDR x0, yv_wants
    bl ym_words
    mov x0, x27
    bl ym_words
75: mov x0, x23
    ldr x1, [x24, #YV_MARK]
    bl ym_said
    b 9f
8:  mov x0, #0
9:  ldr x22, [sp, #96]
    YOUT 112

// ym_jump(x0 = the reader, x1 = the alias, x2 = path, x3 = the path to be, x4 = u64 *position to be) -> 0, or 1 for an error
ym_jump:
    ldr x9, [x0, #YC_JUMPS]
    add x9, x9, #1
    str x9, [x0, #YC_JUMPS]
    ldr x10, [x0, #YC_DOC]
    ldr x11, [x10, #YD_COUNT]
    mov x12, #100
    mul x11, x11, x12
    cmp x9, x11
    b.hi 1f
    ldr x9, [x10, #YD_ALIASES]
    ldr x10, [x1, #YV_P]
    ldr x9, [x9, x10, lsl #3]
    str x9, [x4]
    mov x9, #PA_ALIAS
    stp x9, x2, [x3]
    mov x0, #0
    ret
1:  ADDR x9, yv_often
    mov x10, #25
    stp x9, x10, [x0, #YC_ERR]
    mov x0, #1
    ret

// ym_value(x0 = the reader, x1 = u64 *position, x2 = path, x3 = levels left, perhaps with YL_TAGGED, x4 = YAML_NODE *to) -> 0, or 1 for an error
#define YF_REST 96
#define YF_PATH 112
#define YF_ITEMS 144
#define YF_POS 168
#define YF_KEYTAGS 176
ym_value:
    YIN 192
    stp x19, x20, [sp, #64]
    stp x21, x22, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x23, x3
    mov x24, x4
    stp xzr, xzr, [x24]
    stp xzr, xzr, [x24, #16]
    bl ym_next
    cbz x0, 98f
    mov x25, x0
    ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
    ldr x26, [x25, #YV_KIND]
    cmp x26, #YAML_EV_ALIAS
    b.eq 10f
    tbnz x23, #8, 2f
    ldp x9, x10, [x25, #YV_TAG]
    cbz x9, 2f
    cbz x10, 2f
    ldrb w11, [x9]
    cmp w11, #'!'
    b.ne 2f
    ldr x11, [x20]                  // a tag of its own: the same value once more, behind the tag
    sub x11, x11, #1
    str x11, [x20]
    orr x3, x23, #YL_TAGGED
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x11, [x19, #YC_TAGS]
    cmp x11, #YC_CONTENT
    b.eq 13f
    cbnz x11, 1f
    ADDR x12, SYM(ym_tagged)
    mov x13, #1
    str x13, [x12]
    cmp x26, #YAML_EV_SCALAR
    b.ne 1f
    mov x4, x24
    bl ym_value
    b 99f
1:  mov x13, #2                     // without a !, twice, but for a single one
11: cmp x10, #1
    b.eq 12f
    ldrb w11, [x9]
    cmp w11, #'!'
    b.ne 12f
    add x9, x9, #1
    sub x10, x10, #1
    sub x13, x13, #1
    cbnz x13, 11b
12: stp x9, x10, [sp, #YF_REST]
    mov x0, #(YN_SIZE + 16)
    bl SYM(arena_alloc)
    mov x27, x0
    ldp x9, x10, [sp, #YF_REST]
    stp x9, x10, [x27, #YN_SIZE]
    mov x9, #YAML_TAGGED
    stp x9, x27, [x24, #YN_KIND]
    add x9, x27, #YN_SIZE
    str x9, [x24, #YN_LEN]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    orr x3, x23, #YL_TAGGED
    mov x4, x27
    bl ym_value
    b 99f
13: mov x1, x21
    mov x2, #0
    bl ym_say
    ADDR x0, yt_enum
    bl ym_words
    mov x0, x19
    ldr x1, [x25, #YV_MARK]
    bl ym_said
    b 99f
2:  cmp x26, #YAML_EV_VOID
    b.eq 97f
    cmp x26, #YAML_EV_SCALAR
    b.ne 3f
    mov x0, x19
    mov x1, x25
    mov x2, x21
    and x3, x23, #YL_TAGGED
    mov x4, x24
    bl ym_scalar_value
    b 99f
3:  and x23, x23, #(YL_TAGGED - 1)
    cbnz x23, 4f
    mov x0, x19                     // too deep. No place is said
    mov x1, #0
    mov x2, #0
    bl ym_say
    ADDR x0, yv_deep
    bl ym_words
    mov x0, x19
    ldr x1, [x25, #YV_MARK]
    bl ym_said
    b 99f
4:  sub x23, x23, #1
    stp xzr, xzr, [sp, #YF_ITEMS]
    str xzr, [sp, #(YF_ITEMS + 16)]
    cmp x26, #YAML_EV_SEQ
    b.ne 6f
5:  mov x0, x19
    mov x1, x20
    bl ym_next
    cbz x0, 98f
    ldr x9, [x0, #YV_KIND]
    cmp x9, #YAML_EV_SEQ_END
    b.eq 55f
    mov x9, #PA_SEQ
    stp x9, x21, [sp, #YF_PATH]
    ldr x9, [sp, #(YF_ITEMS + 8)]
    str x9, [sp, #(YF_PATH + PA_P)]
    add x0, sp, #YF_ITEMS
    mov x1, #YN_SIZE
    bl ym_room
    mov x4, x0
    mov x0, x19
    mov x1, x20
    add x2, sp, #YF_PATH
    mov x3, x23
    bl ym_value
    cbnz x0, 99f
    b 5b
55: mov x9, #YAML_SEQ
56: str x9, [x24, #YN_KIND]
    ldp x9, x10, [sp, #YF_ITEMS]
    stp x9, x10, [x24, #YN_DATA]
    ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
    b 97f

6:  // a map
    mov x0, x19
    mov x1, x20
    bl ym_next
    cbz x0, 98f
    mov x26, x0                     // the key's event
    ldr x9, [x26, #YV_KIND]
    mov x10, #YAML_MAP
    cmp x9, #YAML_EV_MAP_END
    b.ne 61f
    mov x9, x10
    b 56b
61: mov x0, #YN_SIZE
    bl SYM(arena_alloc)
    mov x27, x0
    ldr x9, [x19, #YC_TAGS]         // of a key the tag is always kept: two keys may differ in nothing else
    str x9, [sp, #YF_KEYTAGS]
    cmp x9, #YC_CONTENT
    b.eq 62f
    mov x9, #1
    str x9, [x19, #YC_TAGS]
62:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x23
    mov x4, x27
    bl ym_value
    ldr x9, [sp, #YF_KEYTAGS]
    str x9, [x19, #YC_TAGS]
    cbnz x0, 99f
    cmp x9, #YC_CONTENT
    b.eq 7f
    ldp x9, x28, [sp, #YF_ITEMS]
    str x9, [sp, #YF_REST]
63: cbz x28, 7f
    ldr x9, [sp, #YF_REST]
    ldr x0, [x9, #YE_KEY]
    mov x1, x27
    bl ym_same
    cbnz x0, 8f
    ldr x9, [sp, #YF_REST]
    add x9, x9, #YE_SIZE
    str x9, [sp, #YF_REST]
    sub x28, x28, #1
    b 63b
7:  add x0, sp, #YF_ITEMS
    mov x1, #YE_SIZE
    bl ym_room
    mov x28, x0
    str x27, [x28, #YE_KEY]
71: ldr x9, [x27, #YN_KIND]
    cmp x9, #YAML_TAGGED
    b.ne 72f
    ldr x27, [x27, #YN_DATA]
    ADDR x12, SYM(ym_tagged)
    mov x13, #1
    str x13, [x12]
    b 71b
72: ldr x10, [x27, #YN_FLAGS]
    cmp x9, #YAML_SCALAR
    csel x10, x10, xzr, eq
    str x10, [x28, #YE_IS_STR]
    mov x0, x27
    bl ym_text
    stp x0, x1, [x28, #YE_KEY_P]
    mov x9, #PA_UNKNOWN
    ldr x10, [x26, #YV_KIND]
    cbnz x10, 73f
    mov x9, #PA_MAP
    ldp x10, x11, [x26, #YV_P]
    stp x10, x11, [sp, #(YF_PATH + PA_P)]
73: stp x9, x21, [sp, #YF_PATH]
    mov x0, x19
    mov x1, x20
    add x2, sp, #YF_PATH
    mov x3, x23
    add x4, x28, #YE_VAL
    bl ym_value
    cbnz x0, 99f
    b 6b
8:  // this key was there before
    ldr x9, [sp, #YF_REST]
    ldr x27, [x9, #YE_KEY]
    stp xzr, xzr, [sp, #YF_PATH]
    ldr x9, [x27, #YN_KIND]
    ldr x10, [x27, #YN_FLAGS]
    cmp x9, #YAML_SCALAR
    b.ne 81f
    cbz x10, 81f
    ldp x0, x1, [x27, #YN_DATA]
    add x2, sp, #YF_PATH
    bl SYM(err_debug_quote)
81: mov x0, x19
    mov x1, x21
    ldr x2, [sp, #(YF_PATH + 8)]
    bl ym_say
    ADDR x0, yv_twice
    bl ym_words
    ldr x9, [x27, #YN_KIND]
    ADDR x0, yv_with_null
    cbz x9, 86f
    ADDR x0, yv_in_map
    cmp x9, #YAML_SCALAR
    b.hi 86f
    ADDR x0, yv_with_key
    bl ym_words
    ldp x0, x1, [sp, #YF_PATH]
    cbnz x0, 85f
    ldr x9, [x27, #YN_KIND]
    cmp x9, #YAML_BOOL
    b.ne 84f
    mov w9, #'`'
    strb w9, [x22], #1
    mov x0, x27
    bl ym_text
    bl ym_bytes
    mov w9, #'`'
    strb w9, [x22], #1
    b 87f
84: ldp x0, x1, [x27, #YN_DATA]
85: bl ym_bytes
    b 87f
86: bl ym_words
87: mov x0, x19
    ldr x1, [x25, #YV_MARK]
    bl ym_said
    b 99f

10: mov x0, x19                     // *name: what the anchor stands before, read once more
    mov x1, x25
    mov x2, x21
    add x3, sp, #YF_PATH
    add x4, sp, #YF_POS
    bl ym_jump
    cbnz x0, 99f
    mov x0, x19
    add x1, sp, #YF_POS
    add x2, sp, #YF_PATH
    and x3, x23, #(YL_TAGGED - 1)
    mov x4, x24
    bl ym_value
    b 99f

97: mov x0, #0
    b 99f
98: mov x0, #1
99: ldp x21, x22, [sp, #80]
    ldp x19, x20, [sp, #64]
    YOUT 192

// ---- types: what serde makes of the events for a type of br's own (serde_derive's visitors, over de.rs)
//
// A shape says what a type is: YT_ in yaml.h. What fits it becomes a tree, with a struct's known fields only, each number in decimal and each text as it
// stands, whatever YAML would take it for. Where serde gives an error only its words, whoever reads the value around it gives it a place: yt_value returns 2.

RODATA
WORDS yt_any, "any value"
WORDS yt_a_text, "a string"
WORDS yt_a_list, "a sequence"
WORDS yt_a_map, "a map"
WORDS yt_a_field, "field identifier"
WORDS yt_a_unit, "unit"
WORDS yt_a_tag, "a YAML tag starting with '!'"
WORDS yt_is_list, "sequence"
WORDS yt_is_map, "map"
WORDS yt_is_unit, "unit value"
WORDS yt_is_bool, "boolean `"
WORDS yt_is_float, "floating point `"
WORDS yt_is_text, "string "
WORDS yt_number, "invalid value: integer `"
WORDS yt_again, "duplicate field `"
WORDS yt_lacks, "missing field `"
WORDS yt_new_field, "unknown field `"
WORDS yt_new_variant, "unknown variant `"
WORDS yt_wants, "`, expected "
WORDS yt_one_of, "one of "
WORDS yt_or, " or "
WORDS yt_enum, "untagged and internally tagged enums do not support enum input"
WORDS yt_nan, "NaN"
WORDS yt_tag_null, "null\0"

TEXT
// yt_float(x0 = p, x1 = n: a number in the crate's form): as Rust displays it, and .0 behind a whole one, at x22
yt_float:
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 1f
    strb w9, [x22], #1
    add x0, x0, #1
    sub x1, x1, #1
1:  ldrb w9, [x0]
    cmp w9, #'.'
    b.ne 2f
    add x0, x0, #1                  // .inf or .nan
    mov x1, #3
    ldrb w9, [x0]
    cmp w9, #'i'
    b.eq ym_bytes
    ADDR x0, yt_nan
    b ym_bytes
2:  mov x10, #0                     // up to its exponent
    mov x11, #0                     // is there a point?
21: cmp x10, x1
    b.hs 3f
    ldrb w9, [x0, x10]
    cmp w9, #'e'
    b.eq 4f
    add x10, x10, #1
    cmp w9, #'.'
    b.ne 21b
    mov x11, #1
    b 21b
3:  cbz x1, 31f
    ldrb w9, [x0], #1
    strb w9, [x22], #1
    sub x1, x1, #1
    b 3b
31: cbnz x11, 9f
    mov w9, #'.'
    strb w9, [x22], #1
33: mov w9, #'0'
    strb w9, [x22], #1
9:  ret
4:  add x12, x10, #1                // d.ddd, and by how many places its point moves
    mov x11, #0
    mov x13, #0
    ldrb w9, [x0, x12]
    cmp w9, #'-'
    b.ne 41f
    mov x13, #1
    add x12, x12, #1
41: cmp x12, x1
    b.hs 42f
    ldrb w9, [x0, x12]
    add x12, x12, #1
    sub w9, w9, #'0'
    mov x14, #10
    madd x11, x11, x14, x9
    b 41b
42: add x1, x0, x10                 // the end of its digits
    cbz x13, 5f
    mov w9, #'0'
    strb w9, [x22], #1
    mov w9, #'.'
    strb w9, [x22], #1
43: subs x11, x11, #1
    b.eq 44f
    mov w9, #'0'
    strb w9, [x22], #1
    b 43b
44: cmp x0, x1
    b.hs 9b
    ldrb w9, [x0], #1
    cmp w9, #'.'
    b.eq 44b
    strb w9, [x22], #1
    b 44b
5:  ldrb w9, [x0], #1
    strb w9, [x22], #1
    cmp x0, x1
    b.hs 51f
    add x0, x0, #1                  // the point
51: cbz x11, 53f
    sub x11, x11, #1
    mov w9, #'0'
    cmp x0, x1
    b.hs 52f
    ldrb w9, [x0], #1
52: strb w9, [x22], #1
    b 51b
53: mov w9, #'.'
    strb w9, [x22], #1
    cmp x0, x1
    b.hs 33b
54: ldrb w9, [x0], #1
    strb w9, [x22], #1
    cmp x0, x1
    b.lo 54b
    ret

// yt_names(x0 = char *names[], up to a 0, x1 = from one to the next): `a`, or `a` or `b`, or one of `a`, `b`, `c`, at x22
yt_names:
    YIN 64
    mov x23, x0
    mov x24, x1
    mov x25, #0
    mov x9, x0
1:  ldr x10, [x9]
    cbz x10, 2f
    add x9, x9, x24
    add x25, x25, #1
    b 1b
2:  mov x26, x25                    // how many are left
    cmp x25, #3
    b.lo 3f
    ADDR x0, yt_one_of
    bl ym_words
3:  cbz x26, 9f
    cmp x26, x25
    b.eq 5f
    cmp x25, #2
    b.ne 4f
    ADDR x0, yt_or
    bl ym_words
    b 5f
4:  mov w9, #','
    strb w9, [x22], #1
    mov w9, #' '
    strb w9, [x22], #1
5:  mov w9, #'`'
    strb w9, [x22], #1
    ldr x0, [x23]
    bl ym_words
    mov w9, #'`'
    strb w9, [x22], #1
    add x23, x23, x24
    sub x26, x26, #1
    b 3b
9:  YOUT 64

// yt_place(x0 = the reader, x1 = path, x2 = mark) -> 1: the words of an error get their place
yt_place:
    YIN 80
    str x22, [sp, #64]
    mov x23, x0
    mov x24, x2
    ldp x25, x26, [x0, #YC_ERR]
    mov x2, x26
    bl ym_say
    mov x0, x25
    mov x1, x26
    bl ym_bytes
    mov x0, x23
    mov x1, x24
    bl ym_said
    ldr x22, [sp, #64]
    YOUT 80

// yt_core(x0 = event, x1 = a name with 0 behind it, and another one) -> 1 if its tag is that one of YAML's own
yt_core:
    YIN 64
    mov x25, x1
    ldp x23, x24, [x0, #YV_TAG]
    cbz x23, 8f
    cmp x24, #18
    b.ls 8f
    mov x0, x23
    mov x1, #18
    ADDR x2, yh_core
    mov x3, #18
    bl ym_equal
    cbz x0, 9f
    add x0, x23, #18
    sub x1, x24, #18
    mov x2, x25
    bl ym_one_of
    b 9f
8:  mov x0, #0
9:  YOUT 64

// yt_plain(x0 = event, x1 = as for yt_core) -> 1 if a bool or number may stand there: a plain scalar, or a literal one with this tag
yt_plain:
    ldr x9, [x0, #YV_KIND]
    cbnz x9, 1f
    ldr x9, [x0, #YV_STYLE]
    cmp x9, #YAML_LITERAL
    b.eq yt_core
    cbnz x9, 1f
    mov x0, #1
    ret
1:  mov x0, #0
    ret

// yt_not_null(x0 = the reader, x1 = event, x2 = path or 0) -> 1, or 2 without a path: invalid value: string "x", expected null
yt_not_null:
    YIN 96
    stp x22, x0, [sp, #64]
    mov x23, x1
    mov x24, x2
    ldp x0, x1, [x23, #YV_P]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldr x0, [sp, #72]
    mov x1, x24
    ldr x2, [sp, #88]
    bl ym_say
    ADDR x0, yv_value_is
    bl ym_words
    ldp x0, x1, [sp, #80]
    bl ym_bytes
    ADDR x0, yv_wants
    bl ym_words
    ADDR x0, yv_null
    bl ym_words
    ldr x0, [sp, #72]
    mov x1, #0
    cbz x24, 1f
    ldr x1, [x23, #YV_MARK]
1:  bl ym_said
    cmp x24, #0
    cinc x0, x0, eq
    ldr x22, [sp, #64]
    YOUT 96

// yt_wrong(x0 = the reader, x1 = event, x2 = path, x3 = what was wanted) -> 1: invalid type: map, expected a string
yt_wrong:
    YIN 128
    // [sp, #64] YAML_NODE, [sp, #96] a text in quotes
    str x22, [sp, #112]
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    str x3, [x0, #YC_WANTS]
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    ldr x9, [x24, #YV_KIND]
    ADDR x27, yt_is_list
    cmp x9, #YAML_EV_SEQ
    b.eq 2f
    ADDR x27, yt_is_map
    cmp x9, #YAML_EV_MAP
    b.eq 2f
    cbz x9, 1f
    ADDR x9, yv_eof
    mov x10, #25
    stp x9, x10, [x23, #YC_ERR]
    mov x0, #1
    b 9f
1:  ldp x9, x10, [x24, #YV_TAG]
    mov x3, #0
    cbz x9, 11f
    cbz x10, 11f
    ldrb w9, [x9]
    cmp w9, #'!'
    cset x3, eq
11: add x4, sp, #64
    bl ym_scalar_value
    cbnz x0, 9f
    ldr x9, [sp, #(64 + YN_KIND)]
    ADDR x27, yt_is_unit
    cbz x9, 2f
    ADDR x27, yt_is_bool
    cmp x9, #YAML_BOOL
    b.eq 2f
    ldr x9, [sp, #(64 + YN_FLAGS)]
    cbz x9, 13f
    ADDR x27, yt_is_text
    ldp x0, x1, [sp, #(64 + YN_DATA)]
    add x2, sp, #96
    bl SYM(err_debug_quote)
    b 2f
13: ADDR x27, yv_integer            // only digits, but for a sign
    ldp x10, x11, [sp, #(64 + YN_DATA)]
14: cbz x11, 2f
    ldrb w9, [x10], #1
    sub x11, x11, #1
    sub w12, w9, #'0'
    cmp w12, #10
    b.lo 14b
    cmp w9, #'-'
    b.eq 14b
    ADDR x27, yt_is_float
2:  mov x0, x23
    mov x1, x25
    ldr x2, [sp, #104]
    add x2, x2, #400
    bl ym_say
    ADDR x0, yv_type
    bl ym_words
    mov x0, x27
    bl ym_words
    ldr x9, [sp, #(64 + YN_KIND)]
    cbz x9, 4f                      // a list, a map, or nothing
    ldp x0, x1, [sp, #96]
    cbnz x0, 3f
    add x0, sp, #64
    bl ym_text
    ADDR x9, yt_is_float
    cmp x27, x9
    b.eq 25f
    bl ym_bytes
    b 26f
25: bl yt_float
26: mov w9, #'`'
    strb w9, [x22], #1
    b 4f
3:  bl ym_bytes
4:  ADDR x0, yv_wants
    bl ym_words
    mov x0, x26
    bl ym_words
    mov x0, x23
    ldr x1, [x24, #YV_MARK]
    bl ym_said
9:  ldr x22, [sp, #112]
    YOUT 128

// yt_key(x0 = the reader, x1 = u64 *position, x2 = path, x3 = what is wanted, x4 = STR *to, and behind it goes the event) -> 0 or 1
yt_key:
    YIN 112
    mov x23, x0
    mov x24, x1
    mov x25, x2
    mov x26, x3
    mov x27, x4
    bl ym_next
    cbz x0, 8f
    ldr x9, [x24]
    add x9, x9, #1
    str x9, [x24]
    ldr x9, [x0, #YV_KIND]
    cmp x9, #YAML_EV_ALIAS
    b.eq 2f
    cbnz x9, 1f
    ldp x9, x10, [x0, #YV_P]
    stp x9, x10, [x27]
    str x0, [x27, #16]
    mov x0, #0
    b 9f
1:  mov x1, x0
    mov x0, x23
    mov x2, x25
    mov x3, x26
    bl yt_wrong
    b 9f
2:  mov x1, x0
    mov x0, x23
    mov x2, x25
    add x3, sp, #64
    add x4, sp, #96
    bl ym_jump
    cbnz x0, 9f
    mov x0, x23
    add x1, sp, #96
    add x2, sp, #64
    mov x3, x26
    mov x4, x27
    bl yt_key
    b 9f
8:  mov x0, #1
9:  YOUT 112

// yt_skip(x0 = the reader, x1 = u64 *position) -> 0 or 1: over a value that nobody asks for
yt_skip:
    YIN 64
    mov x23, x0
    mov x24, x1
    mov x25, #0
1:  mov x0, x23
    mov x1, x24
    bl ym_next
    cbz x0, 8f
    ldr x9, [x24]
    add x9, x9, #1
    str x9, [x24]
    ldr x9, [x0, #YV_KIND]
    cmp x9, #YAML_EV_SEQ
    cinc x25, x25, eq
    cmp x9, #YAML_EV_MAP
    cinc x25, x25, eq
    cmp x9, #YAML_EV_SEQ_END
    b.eq 2f
    cmp x9, #YAML_EV_MAP_END
    b.ne 3f
2:  sub x25, x25, #1
3:  cbnz x25, 1b
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  YOUT 64

// yt_named(x0 = p, x1 = n, x2 = char *names[], up to a 0, x3 = from one to the next) -> where it stands there, or 0
yt_named:
1:  ldr x9, [x2]
    cbz x9, 8f
    mov x10, #0
2:  ldrb w11, [x9, x10]
    cmp x10, x1
    b.eq 3f
    cbz w11, 4f
    ldrb w12, [x0, x10]
    add x10, x10, #1
    cmp w11, w12
    b.eq 2b
    b 4f
3:  cbz w11, 7f
4:  add x2, x2, x3
    b 1b
7:  mov x0, x2
    ret
8:  mov x0, #0
    ret

// yt_value(x0 = the reader, x1 = u64 *position, x2 = path, x3 = levels left, x4 = shape, x5 = YAML_NODE *to) -> 0, 1 an error, 2 an error without its place
#define YG_PATH 96
#define YG_POS 128
#define YG_ITEMS 136
#define YG_KEY 160              // p, n, event
#define YG_NODE 192
yt_value:
    YIN 224
    stp x19, x20, [sp, #64]
    stp x21, x22, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x23, x3
    mov x26, x4
    mov x24, x5
    stp xzr, xzr, [x24]
    stp xzr, xzr, [x24, #16]
    stp xzr, xzr, [sp, #YG_ITEMS]
    str xzr, [sp, #(YG_ITEMS + 16)]
    bl ym_next
    cbz x0, 98f
    mov x25, x0
    ldr x9, [x25, #YV_KIND]
    ldr x10, [x26, #YT_KIND]
    cmp x9, #YAML_EV_ALIAS
    b.eq 10f
    cmp x10, #YT_OPT
    b.eq 2f
    cmp x10, #YT_OWN
    b.eq 3f
    ldr x11, [x20]
    add x11, x11, #1
    str x11, [x20]
    cmp x10, #YT_BOOL
    b.eq 4f
    cmp x10, #YT_TEXT
    b.eq 5f
    cmp x10, #YT_LIST
    b.eq 6f
    cmp x10, #YT_ENUM
    b.eq 8f
    b.lo 7f

    // a number
    mov x0, x25
    ADDR x1, ym_tag_int
    bl yt_plain
    ldr x3, [x26, #YT_OF]
    cbz x0, 90f
    ldp x0, x1, [x25, #YV_P]
    cbz x1, 90f
    ldr x10, [x26, #YT_KIND]
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 11f
    cmp x10, #YT_I32                // not even -0
    b.ne 90f
11: mov x2, x24
    bl ym_int
    ldr x3, [x26, #YT_OF]
    cbnz x0, 90f
    ldp x9, x10, [x24, #YN_DATA]
    mov x11, #0
    ldrb w13, [x9]
    cmp w13, #'-'
    b.ne 12f
    add x9, x9, #1
    sub x10, x10, #1
12: cbz x10, 13f
    ldrb w12, [x9], #1
    sub x10, x10, #1
    sub w12, w12, #'0'
    mov x14, #10
    madd x11, x11, x14, x12
    b 12b
13: ldr x10, [x26, #YT_KIND]
    cmp x10, #YT_U64
    b.eq 97f
    cmp x10, #YT_U32
    b.eq 14f
    mov x12, #0x80000000
    cmp w13, #'-'
    b.eq 15f
    tbnz x11, #63, 90f              // serde asks for an i64 first
    sub x12, x12, #1
    b 15f
14: mov x12, #0xFFFFFFFF
15: cmp x11, x12
    b.ls 97f
    mov x0, x19
    mov x1, x21
    mov x2, #0
    bl ym_say
    ADDR x0, yt_number
    bl ym_words
    ldp x0, x1, [x24, #YN_DATA]
    bl ym_bytes
    ADDR x0, yt_wants
    bl ym_words
    ldr x0, [x26, #YT_OF]
    bl ym_words
    b 96f

2:  // Option: null and nothing are None
    cbnz x9, 25f
    ldr x9, [x25, #YV_STYLE]
    cbnz x9, 25f
    ldr x9, [x25, #YV_TAG]
    cbz x9, 22f
    mov x0, x25
    ADDR x1, yt_tag_null
    bl yt_core
    cbz x0, 25f
    ldp x0, x1, [x25, #YV_P]
    ADDR x2, yv_nulls
    bl ym_one_of
    cbnz x0, 26f
    mov x0, x19
    mov x1, x25
    mov x2, #0
    bl yt_not_null
    b 99f
22: ldp x0, x1, [x25, #YV_P]
    cbz x1, 26f
    ADDR x2, yv_nulls
    bl ym_one_of
    cbnz x0, 26f
25: mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x23
    ldr x4, [x26, #YT_OF]
    mov x5, x24
    bl yt_value
    b 99f
26: ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
    b 97f

3:  // its own function looks at what stands there
    ldr x27, [x19, #YC_TAGS]
    mov x9, #YC_CONTENT
    str x9, [x19, #YC_TAGS]
    ADDR x9, yt_any
    str x9, [x19, #YC_WANTS]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x23
    add x4, sp, #YG_NODE
    bl ym_value
    str x27, [x19, #YC_TAGS]
    cbnz x0, 99f
    add x0, sp, #YG_NODE
    mov x1, x24
    add x2, x19, #YC_ERR
    ldr x9, [x26, #YT_OF]
    blr x9
    cmp x0, #0
    cinc x0, x0, ne                 // 1 -> 2
    b 99f

4:  mov x0, x25                     // bool
    ADDR x1, ym_tag_bool
    bl yt_plain
    ADDR x3, yv_a_bool
    cbz x0, 90f
    mov x9, #YAML_BOOL
    mov x10, #1
    stp x9, x10, [x24]
    ldp x0, x1, [x25, #YV_P]
    ADDR x2, yv_trues
    bl ym_one_of
    cbnz x0, 97f
    str xzr, [x24, #YN_DATA]
    ldp x0, x1, [x25, #YV_P]
    ADDR x2, yv_falses
    bl ym_one_of
    ADDR x3, yv_a_bool
    cbz x0, 90f
    b 97f

5:  ADDR x3, yt_a_text
    cbnz x9, 90f
    ldp x10, x11, [x25, #YV_P]
51: mov x9, #YAML_SCALAR
    mov x12, #1
    stp x9, x10, [x24]
    stp x11, x12, [x24, #YN_LEN]
    b 97f

6:  // a list
    ADDR x3, yt_a_list
    cmp x9, #YAML_EV_VOID
    b.eq 65f
    cmp x9, #YAML_EV_SEQ
    b.eq 61f
    cbnz x9, 90f
    ldr x9, [x25, #YV_STYLE]        // nothing at all is an empty one
    ldr x10, [x25, #YV_N]
    orr x9, x9, x10
    cbnz x9, 90f
    b 65f
61: sub x23, x23, #1                // the shapes aren't deep enough for a limit
62: mov x0, x19
    mov x1, x20
    bl ym_next
    cbz x0, 98f
    ldr x9, [x0, #YV_KIND]
    cmp x9, #YAML_EV_SEQ_END
    b.eq 64f
    mov x9, #PA_SEQ
    stp x9, x21, [sp, #YG_PATH]
    ldr x9, [sp, #(YG_ITEMS + 8)]
    str x9, [sp, #(YG_PATH + PA_P)]
    add x0, sp, #YG_ITEMS
    mov x1, #YN_SIZE
    bl ym_room
    mov x5, x0
    mov x0, x19
    mov x1, x20
    add x2, sp, #YG_PATH
    mov x3, x23
    ldr x4, [x26, #YT_OF]
    bl yt_value
    cbz x0, 62b
63: cmp x0, #1
    b.eq 99f
    mov x0, x19                     // here is its place
    mov x1, x21
    ldr x2, [x25, #YV_MARK]
    bl yt_place
    b 99f
64: ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
65: mov x9, #YAML_SEQ
66: ldp x10, x11, [sp, #YG_ITEMS]
    stp x9, x10, [x24]
    str x11, [x24, #YN_LEN]
    b 97f

7:  // a map or struct
    ADDR x3, yt_a_map
    ldr x11, [x26, #YT_OF]
    cmp x10, #YT_STRUCT
    csel x3, x11, x3, eq
    cmp x9, #YAML_EV_VOID
    b.eq 77f
    cmp x9, #YAML_EV_MAP
    b.eq 71f
    cbnz x9, 90f
    ldr x9, [x25, #YV_STYLE]
    ldr x10, [x25, #YV_N]
    orr x9, x9, x10
    cbnz x9, 90f
    b 77f
71: sub x23, x23, #1
72: mov x0, x19
    mov x1, x20
    bl ym_next
    cbz x0, 98f
    mov x27, x0                     // the key's event
    ldr x9, [x27, #YV_KIND]
    cmp x9, #YAML_EV_MAP_END
    b.eq 76f
    ldr x10, [x26, #YT_KIND]
    ADDR x3, yt_a_text
    ADDR x9, yt_a_field
    cmp x10, #YT_STRUCT
    csel x3, x9, x3, eq
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x4, sp, #YG_KEY
    bl yt_key
    cbnz x0, 99f
    ldr x10, [x26, #YT_KIND]
    cmp x10, #YT_STRUCT
    b.ne 74f
    ldp x0, x1, [sp, #YG_KEY]
    add x2, x26, #YT_FIELDS
    mov x3, #16
    bl yt_named
    cbnz x0, 73f
    ldr x9, [x26, #YT_FLAGS]
    tbz x9, #0, 721f
    ADDR x27, yt_new_field
    mov x28, x21
    ldr x25, [sp, #(YG_KEY + 16)]
    add x9, x26, #YT_FIELDS
    mov x10, #16
    b 92f
721: mov x0, x19
    mov x1, x20
    bl yt_skip
    cbnz x0, 99f
    b 72b
73: ldp x9, x28, [x0]               // the field's name and shape
    str x9, [sp, #YG_KEY]
    ldp x10, x11, [sp, #YG_ITEMS]
731: cbz x11, 75f
    ldr x12, [x10, #YE_KEY_P]
    add x10, x10, #YE_SIZE
    sub x11, x11, #1
    cmp x12, x9
    b.ne 731b
    ADDR x27, yt_again
    b 94f
74: ldr x28, [x26, #YT_OF]          // of two equal keys the last one counts
    ldp x9, x10, [sp, #YG_ITEMS]
    stp x9, x10, [sp, #YG_NODE]
741: ldp x9, x10, [sp, #YG_NODE]
    cbz x10, 75f
    ldp x0, x1, [x9, #YE_KEY_P]
    ldp x2, x3, [sp, #YG_KEY]
    bl ym_equal
    mov x11, x0
    ldp x0, x10, [sp, #YG_NODE]
    cbnz x11, 751f
    add x0, x0, #YE_SIZE
    sub x10, x10, #1
    stp x0, x10, [sp, #YG_NODE]
    b 741b
75: add x0, sp, #YG_ITEMS
    mov x1, #YE_SIZE
    bl ym_room
    ldp x9, x10, [sp, #YG_KEY]
    stp x9, x10, [x0, #YE_KEY_P]
    mov x9, #1
    stp x9, xzr, [x0, #YE_IS_STR]
751: add x5, x0, #YE_VAL
    mov x9, #PA_UNKNOWN
    ldr x10, [x27, #YV_KIND]
    cbnz x10, 752f
    mov x9, #PA_MAP
    ldp x10, x11, [x27, #YV_P]
    stp x10, x11, [sp, #(YG_PATH + PA_P)]
752: stp x9, x21, [sp, #YG_PATH]
    mov x0, x19
    mov x1, x20
    add x2, sp, #YG_PATH
    mov x3, x23
    mov x4, x28
    bl yt_value
    cbz x0, 72b
    b 63b
76: ldr x9, [x20]
    add x9, x9, #1
    str x9, [x20]
77: ldr x10, [x26, #YT_KIND]
    cmp x10, #YT_STRUCT
    b.ne 79f
    ldr x9, [x26, #YT_FLAGS]
    tbz x9, #1, 79f
    add x28, x26, #YT_FIELDS        // each field has to be there
78: ldr x9, [x28], #16
    cbz x9, 79f
    str x9, [sp, #YG_KEY]
    ldp x10, x11, [sp, #YG_ITEMS]
    ADDR x27, yt_lacks
781: cbz x11, 94f
    ldr x12, [x10, #YE_KEY_P]
    add x10, x10, #YE_SIZE
    sub x11, x11, #1
    cmp x12, x9
    b.ne 781b
    b 78b
79: mov x9, #YAML_MAP
    b 66b

8:  // an enum of single words
    mov x28, x21
    ldp x10, x11, [x25, #YV_TAG]
    cbz x10, 82f
    cbz x11, 82f
    ldrb w12, [x10]
    cmp w12, #'!'
    b.ne 82f
    mov x28, #0                     // !off
    cmp x11, #1
    b.eq 83f
    add x10, x10, #1
    sub x11, x11, #1
    b 83f
82: ADDR x3, yt_a_tag
    cbnz x9, 90f
    ldp x10, x11, [x25, #YV_P]
83: stp x10, x11, [sp, #YG_KEY]
    mov x0, x10
    mov x1, x11
    add x2, x26, #YT_NAMES
    mov x3, #8
    bl yt_named
    ADDR x27, yt_new_variant
    add x9, x26, #YT_NAMES
    mov x10, #8
    cbz x0, 92f
    ldr x27, [x0]
    cbnz x28, 85f
    ldr x9, [x25, #YV_KIND]         // nothing may stand behind the tag
    ADDR x3, yt_a_unit
    cbnz x9, 90f
    ldr x9, [x25, #YV_STYLE]
    cbnz x9, 84f
    ldp x0, x1, [x25, #YV_P]
    cbz x1, 85f
    ADDR x2, yv_nulls
    bl ym_one_of
    cbnz x0, 85f
84: mov x0, x19
    mov x1, x25
    mov x2, x21
    bl yt_not_null
    b 99f
85: mov x10, x27
    mov x11, #0
86: ldrb w9, [x10, x11]
    cbz w9, 51b
    add x11, x11, #1
    b 86b

10: // *name
    ldr x11, [x20]
    add x11, x11, #1
    str x11, [x20]
    mov x0, x19
    mov x1, x25
    mov x2, x21
    add x3, sp, #YG_PATH
    add x4, sp, #YG_POS
    bl ym_jump
    cbnz x0, 99f
    mov x0, x19
    add x1, sp, #YG_POS
    add x2, sp, #YG_PATH
    mov x3, x23
    mov x4, x26
    mov x5, x24
    bl yt_value
    cbz x0, 99f
    ldr x10, [x26, #YT_KIND]
    cmp x10, #YT_ENUM
    b.eq 63b
    b 99f

90: mov x0, x19                     // invalid type. x3 is what was wanted
    mov x1, x25
    mov x2, x21
    bl yt_wrong
    b 99f
92: // x27: unknown what, at x28 or without a place, x9 and x10: the names there are
    stp x9, x10, [sp, #YG_NODE]
    mov x0, x19
    mov x1, x28
    ldr x2, [sp, #(YG_KEY + 8)]
    bl ym_say
    mov x0, x27
    bl ym_words
    ldp x0, x1, [sp, #YG_KEY]
    bl ym_bytes
    ADDR x0, yt_wants
    bl ym_words
    ldp x0, x1, [sp, #YG_NODE]
    bl yt_names
    cbnz x28, 96f
    mov x0, x19
    mov x1, #0
    bl ym_said
    mov x0, #2
    b 99f
94: // x27: what is wrong with this field
    mov x0, x19
    mov x1, x21
    mov x2, #0
    bl ym_say
    mov x0, x27
    bl ym_words
    ldr x0, [sp, #YG_KEY]
    bl ym_words
    mov w9, #'`'
    strb w9, [x22], #1
96: mov x0, x19
    ldr x1, [x25, #YV_MARK]
    bl ym_said
    b 99f
97: mov x0, #0
    b 99f
98: mov x0, #1
99: ldp x21, x22, [sp, #80]
    ldp x19, x20, [sp, #64]
    YOUT 224

// int64_t yaml_twice(const YAML_NODE *value): is there a map in it with a key twice?
FN(yaml_twice)
    YIN 64
    ldr x9, [x0, #YN_KIND]
    ldp x23, x24, [x0, #YN_DATA]
    cmp x9, #YAML_SEQ
    b.eq 1f
    cmp x9, #YAML_MAP
    b.eq 2f
    b 8f
1:  cbz x24, 8f
    mov x0, x23
    bl SYM(yaml_twice)
    cbnz x0, 9f
    add x23, x23, #YN_SIZE
    sub x24, x24, #1
    b 1b
2:  mov x25, x23
    mov x26, #0
3:  cmp x26, x24
    b.hs 8f
    mov x27, x23
    mov x28, x26
4:  cbz x28, 5f
    ldr x0, [x27, #YE_KEY]
    ldr x1, [x25, #YE_KEY]
    bl ym_same
    cbnz x0, 9f
    add x27, x27, #YE_SIZE
    sub x28, x28, #1
    b 4b
5:  ldr x0, [x25, #YE_KEY]
    bl SYM(yaml_twice)
    cbnz x0, 9f
    add x0, x25, #YE_VAL
    bl SYM(yaml_twice)
    cbnz x0, 9f
    add x25, x25, #YE_SIZE
    add x26, x26, #1
    b 3b
8:  mov x0, #0
9:  YOUT 64
END(yaml_twice)

// ym_document(x0 = p, x1 = n, x2 = YC_TAGS, x3 = YAML_NODE *to, x4 = STR *err, x5 = shape or 0) -> 0, 1 and what the crate says, -1 if this module isn't sure
ym_document:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #176]
    // [sp, #32] YAML_DOC, [sp, #80] the reader, [sp, #128] position, [sp, #144] path, and behind it [sp, #160] p, n
    mov x19, x3
    mov x20, x4
    mov x21, x5
    str x2, [sp, #(80 + YC_TAGS)]
    ADDR x9, SYM(ym_tagged)
    str xzr, [x9]
    stp x0, x1, [sp, #160]
    cbz x1, 1f
    bl SYM(k_utf8)
    mov x9, x0
    mov x0, #-1
    cbz x9, 9f
1:  ldp x0, x1, [sp, #160]
    add x2, sp, #32
    bl SYM(yaml_read)
    cbnz x0, 9f
    add x9, sp, #32
    stp x9, xzr, [sp, #80]
    stp xzr, xzr, [sp, #(80 + YC_ERR)]
    ADDR x9, yv_any_yaml
    str x9, [sp, #(80 + YC_WANTS)]
    str xzr, [sp, #128]
    stp xzr, xzr, [sp, #144]
    add x0, sp, #80
    add x1, sp, #128
    add x2, sp, #144
    mov x3, #YL_DEPTH
    cbnz x21, 2f
    mov x4, x19
    bl ym_value
    b 3f
2:  mov x4, x21
    mov x5, x19
    bl yt_value
3:  ldp x9, x10, [sp, #(80 + YC_ERR)]
    cbnz x0, 8f
    ldp x9, x10, [sp, #(32 + YD_ERR)]
    cbnz x9, 8f
    ldr x11, [sp, #(32 + YD_MORE)]
    cbz x11, 9f
    ADDR x9, yv_more
    mov x10, #74
8:  stp x9, x10, [x20]
    mov x0, #1
9:  ldr x21, [sp, #176]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// int64_t yaml_value(const uint8_t *p, uint64_t n, uint64_t tags, YAML_NODE *out, STR *err): as serde_norway::from_str::<Value> reads it.
// 0, or 1 and in err what the crate says, or -1 if this module isn't sure. tags: YC_TAGS above
FN(yaml_value)
    mov x5, #0
    b ym_document
END(yaml_value)

// int64_t yaml_typed(const uint8_t *p, uint64_t n, const uint64_t *shape, YAML_NODE *out, STR *err): as from_str reads it for the type of this shape
FN(yaml_typed)
    mov x5, x2
    mov x2, #0
    b ym_document
END(yaml_typed)

// int64_t yaml_parse(const uint8_t *p, uint64_t n, YAML_NODE *out): for a file of settings. 0, or -1 if it is broken or this module isn't sure
FN(yaml_parse)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x3, x2
    mov x2, #0
    add x4, sp, #16
    bl SYM(yaml_value)
    cbz x0, 2f
    mov x0, #-1
2:  ldp x29, x30, [sp], #32
    ret
END(yaml_parse)

// int64_t yaml_has_tags(void): did the text that was read last have a value or a key with a tag of its own? br's `flatten_yaml` leaves a list or map with
// one out, `get` and `as_mapping` look behind it, and `to_string` writes it again
FN(yaml_has_tags)
    ADDR x9, SYM(ym_tagged)
    ldr x0, [x9]
    ret
END(yaml_has_tags)

// int64_t yaml_diagnose_error(const uint8_t *p, uint64_t n, STR *out): 1 and what the crate says if it doesn't take this text, else 0
FN(yaml_diagnose_error)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    mov x4, x2
    mov x2, #0
    add x3, sp, #16
    bl SYM(yaml_value)
    cmp x0, #1
    cset x0, eq
    ldp x29, x30, [sp], #48
    ret
END(yaml_diagnose_error)

RODATA
WORDS ym_tag_bool, "bool\0"
WORDS ym_tag_int, "int\0"
WORDS ym_tag_float, "float\0"

NOTE_STACK
