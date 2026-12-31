// regex.S (arm64): does a text match a pattern, and what is wrong with the pattern, as the crate regex 1.13.1 says it (Regex::new and is_match),
// with regex-syntax 0.8.11 and regex-automata 0.4.18. The steps are the crate's own, since a pattern has to be refused with its words, and at
// the same size:
//   rx_read     a pattern becomes a tree of nodes (ast/parse.rs), or it says where that ends
//   rx_form_of  forms of the tree (hir/translate.rs, hir/mod.rs): flags are gone, classes are ranges, neighbours are joined
//   rx_build    the states of an automaton (nfa/thompson/compiler.rs), counted as the crate counts their memory: over 10 MiB it refuses. It makes
//               one backwards, too, which can be the one that is too large. Of that one only the size is wanted
//   rx_walk     all states at once over the text. Only whether there is a match is asked, so greedy and lazy are the same
// A fault leaves all of it at once, for .Lrx_left in regex_match: nothing has to be put back, since the arena is never freed.
//
// x19 is the reader (RX_*) in all functions here. While a pattern is read, x20 is the place in it and x21 its end; the row or the class that is
// being read has its last node in x22, how many they are in x23, and in x24 where it begins (a row) or what it spans (a class).
// NOT_MINE: a pattern over 1 MiB, and a group's name with a character that Unicode 16 doesn't have yet.
#include "asm.h"
#include "layout.h"
#include "regex_data.h"

#define RX_TEXT 0               // the pattern, and its end
#define RX_END 8
#define RX_SP 16                // the stack to go back to at a fault
#define RX_SPACE 24             // 1 under (?x)
#define RX_OPEN 32              // the innermost open group or choice (O_*)
#define RX_LEVEL 40             // the innermost open class, or operator in one (L_*)
#define RX_NAMES 48             // the groups' names (NM_*)
#define RX_WORDS 56             // what is wrong, and how long that is
#define RX_SPAN 72              // where: the first byte, and in the upper half the one behind it. -1: nowhere
#define RX_OTHER 80             // the place before it that it clashes with, or 0
#define RX_FLAGS 88             // RF_*
#define RX_FOLDS 96             // RU_FOLD_PAIRS u64: a character, and in the lower half one that is the same without regard to case
#define RX_STATES 104           // S_*
#define RX_COUNT 112            // how many
#define RX_MORE 120             // bytes that they hold besides themselves
#define RX_BACK 128             // 1: the automaton is made backwards
#define RX_MADE 136             // states of the class that is being made, by what they do
#define RX_CLASSES 144          // the number of that class
#define RX_LOOKS 152            // all looks around that there are
#define RX_SEQ 160              // ranges of characters whose bytes are still to be found, and how many
#define RX_SEQ_N 168
#define RX_LOOSE 176            // the nodes of a class that is being made (W_*), and how many
#define RX_LOOSE_N 184
#define RX_GROUP_SPAN 192       // what rx_group found
#define RX_GROUPS 200           // how many groups became forms
#define RX_SIZE 208

#define RX_REFUSED -2
#define RX_LONGEST (1 << 20)
#define RX_LIMIT 10485760       // bytes of an automaton
#define RX_STATE 32             // what one state takes there
#define RX_ROOM (RX_LIMIT / RX_STATE + 2)
#define RX_DEEPEST 250

// a flag's bit, and 8 further whether it is named
#define RF_I 1
#define RF_M 2
#define RF_S 4
#define RF_SWAP 8               // U
#define RF_U 16
#define RF_R 32
#define RF_X 64

// a node of the tree
#define N_KIND 0                // u32
#define N_NOT 4                 // u32: negated; or greedy, or captured
#define N_SPAN 8
#define N_LINK 16               // the node behind it in a list (while that is read: the one before it)
#define N_A 24
#define N_B 32
#define N_C 40
#define N_D 48
#define N_SIZE 64
#define K_EMPTY 0
#define K_FLAGS 1               // A flags
#define K_LITERAL 2             // A the character, B 1 if it was written as \xNN
#define K_DOT 3
#define K_ANCHOR 4              // A which one (AN_*)
#define K_NAMED 5               // A 0 \d, 1 \s, 2 \w
#define K_PROPERTY 6            // A the name, C its length, B the value or 0, D its length
#define K_ASCII 7               // A ranges as pairs of bytes, B how many
#define K_RANGE 8               // A and B literals
#define K_CLASS 9               // A what it holds. This one and those behind it hold others
#define K_REPEAT 10             // A what is repeated, B at least, C at most or -1
#define K_GROUP 11              // A what it holds, B flags
#define K_ACTION 12             // A and B, C 0 &&, 1 --, 2 ~~
#define K_UNION 13              // A the first one, B how many
#define K_ROW 14
#define K_CHOICE 15

#define AN_LINE_START 0
#define AN_LINE_END 1
#define AN_TEXT_START 2
#define AN_TEXT_END 3
#define AN_EDGE 4               // from here on in the order of the looks LK_EDGE ..
#define AN_NO_EDGE 5
#define AN_WORD_START 6
#define AN_WORD_END 7
#define AN_HALF_START 8
#define AN_HALF_END 9

// an open group (1) or choice (2)
#define O_UP 0
#define O_KIND 8
#define O_LAST 16               // of the group: the row before it; of the choice: its branches
#define O_N 24
#define O_START 32
#define O_SPAN 40               // the opening bracket
#define O_FLAGS 48
#define O_CAPTURED 56
#define O_SPACE 64              // (?x) before it
#define O_SIZE 80

// an open class (1) or an operator (0)
#define L_UP 0
#define L_KIND 8
#define L_LAST 16               // what stands before it in the class around it. Of an operator: what is on its left
#define L_N 24
#define L_SIDE 32
#define L_SPAN 40
#define L_NOT 48                // and of an operator which one
#define L_SIZE 64

#define NM_NEXT 0
#define NM_TEXT 8
#define NM_LEN 16
#define NM_SPAN 24

// a form
#define F_KIND 0                // u32
#define F_FLAGS 4               // u32
#define F_LEAST 8               // the fewest bytes that it takes, or -1: it never matches
#define F_MOST 16               // the most, or -1: any number, or it never matches
#define F_LOOKS 24              // u32: all looks in it
#define F_FIRST 28              // u32: those that hold at its beginning
#define F_LAST 32               // u32: and at its end
#define F_NUMBER 36             // u32
#define F_PTR 40                // bytes, ranges (u64: the last character, and the first in the upper half), forms; the one form that it holds
#define F_N 48
#define F_MIN 56
#define F_MAX 64                // or -1
#define F_SIZE 80
#define FK_EMPTY 0
#define FK_LITERAL 1
#define FK_CLASS 2
#define FK_LOOK 3
#define FK_REPEAT 4
#define FK_CAPTURE 5
#define FK_ROW 6
#define FK_CHOICE 7
#define FF_CAPTURES 1
#define FF_LITERAL 2
#define FF_LITERALS 4           // a literal, or a choice of them
#define FF_UNICODE 8            // a class of characters, else of bytes
#define FF_GREEDY 16
#define FF_MUCH 0x7fffffffffffffff

#define LK_TEXT_START 1
#define LK_TEXT_END 2
#define LK_LF_START 4
#define LK_LF_END 8
#define LK_CRLF_START 16
#define LK_CRLF_END 32
#define LK_ASCII 6              // the six of a word's edge as bits from here on, for ASCII's words
#define LK_EDGE 12              // and for those of Unicode

// a state
#define S_KIND 0                // u8, and with it the lowest and the highest byte that it takes
#define S_NEXT 4                // u32: where it leads; of SK_BYTES how many ways it has
#define S_PTR 8                 // the ways: of SK_BYTES u64 (lowest byte, highest, and in the upper half where it leads), of SK_UNION cells. A look's bit
#define SK_GO 0
#define SK_BYTE 1
#define SK_LOOK 2               // up to here S_NEXT leads on
#define SK_BYTES 3
#define SK_UNION 4
#define SK_MATCH 5

#define W_WAYS 0
#define W_N 8
#define W_HAS 16                // 1 if the last one's way isn't known yet
#define W_LAST 24
#define W_SIZE 32
#define W_MOST 320              // ways of one: more than there are bytes
#define RX_MADE_MOST 10000
#define RX_BACK_MOST 1000

RODATA
.p2align 2
rx_name_begins: RU_NAME_BEGINS
rx_set_begins: RU_SET_BEGINS
rx_names: RU_NAMES
rx_set_bytes: RU_SET_BYTES
rx_fold_bytes: RU_FOLD_BYTES
rx_escapes:                         // the letter, the node's kind, A, negated
    .byte 'd', K_NAMED, 0, 0, 'D', K_NAMED, 0, 1, 's', K_NAMED, 1, 0, 'S', K_NAMED, 1, 1, 'w', K_NAMED, 2, 0, 'W', K_NAMED, 2, 1
    .byte 'a', K_LITERAL, 7, 0, 'f', K_LITERAL, 12, 0, 't', K_LITERAL, 9, 0, 'n', K_LITERAL, 10, 0, 'r', K_LITERAL, 13, 0
    .byte 'v', K_LITERAL, 11, 0, 'A', K_ANCHOR, AN_TEXT_START, 0, 'z', K_ANCHOR, AN_TEXT_END, 0, 'b', K_ANCHOR, AN_EDGE, 0
    .byte 'B', K_ANCHOR, AN_NO_EDGE, 0, '<', K_ANCHOR, AN_WORD_START, 0, '>', K_ANCHOR, AN_WORD_END, 0, 0
rx_edges:                           // \b{NAME}: length, which one, NAME
    .byte 5, AN_WORD_START
    .ascii "start"
    .byte 3, AN_WORD_END
    .ascii "end"
    .byte 10, AN_HALF_START
    .ascii "start-half"
    .byte 8, AN_HALF_END
    .ascii "end-half"
    .byte 0
rx_ascii:                           // [:NAME:]: length, how many ranges, NAME, the ranges
    .byte 5, 3
    .ascii "alnum"
    .byte 0x30, 0x39, 0x41, 0x5a, 0x61, 0x7a, 5, 2
    .ascii "alpha"
    .byte 0x41, 0x5a, 0x61, 0x7a, 5, 1
    .ascii "ascii"
    .byte 0, 0x7f, 5, 2
    .ascii "blank"
    .byte 9, 9, 0x20, 0x20, 5, 2
    .ascii "cntrl"
    .byte 0, 0x1f, 0x7f, 0x7f, 5, 1
    .ascii "digit"
rx_of_digit:
    .byte 0x30, 0x39, 5, 1
    .ascii "graph"
    .byte 0x21, 0x7e, 5, 1
    .ascii "lower"
    .byte 0x61, 0x7a, 5, 1
    .ascii "print"
    .byte 0x20, 0x7e, 5, 4
    .ascii "punct"
    .byte 0x21, 0x2f, 0x3a, 0x40, 0x5b, 0x60, 0x7b, 0x7e, 5, 2
    .ascii "space"
rx_of_space:
    .byte 9, 13, 0x20, 0x20, 5, 1
    .ascii "upper"
    .byte 0x41, 0x5a, 4, 4
    .ascii "word"
rx_of_word:
    .byte 0x30, 0x39, 0x41, 0x5a, 0x5f, 0x5f, 0x61, 0x7a, 6, 3
    .ascii "xdigit"
    .byte 0x30, 0x39, 0x41, 0x46, 0x61, 0x66, 0
rx_flag_letters: .ascii "imsUuRx"   // in the order of RF_*

TEXT_LIT rx_no_escape_end, "incomplete escape sequence, reached end of pattern prematurely"
TEXT_LIT rx_no_class_end, "unclosed character class"
TEXT_LIT rx_no_count_end, "unclosed counted repetition"
TEXT_LIT rx_no_group_end, "unclosed group"
TEXT_LIT rx_no_group, "unopened group"
TEXT_LIT rx_no_repeated, "repetition operator missing expression"
TEXT_LIT rx_no_scalar, "hexadecimal literal is not a Unicode scalar value"
TEXT_LIT rx_no_hex, "invalid hexadecimal digit"
TEXT_LIT rx_hex_empty, "hexadecimal literal empty"
TEXT_LIT rx_no_back, "backreferences are not supported"
TEXT_LIT rx_no_escape, "unrecognized escape sequence"
TEXT_LIT rx_too_deep, "exceed the maximum number of nested parentheses/brackets (250)"
TEXT_LIT rx_no_decimal, "repetition quantifier expects a valid decimal"
TEXT_LIT rx_bad_decimal, "decimal literal invalid"
TEXT_LIT rx_bad_count, "invalid repetition count range, the start must be <= the end"
TEXT_LIT rx_no_look, "look-around, including look-ahead and look-behind, is not supported"
TEXT_LIT rx_name_open, "unclosed capture group name"
TEXT_LIT rx_name_wrong, "invalid capture group character"
TEXT_LIT rx_name_empty, "empty capture group name"
TEXT_LIT rx_name_twice, "duplicate capture group name"
TEXT_LIT rx_no_flag, "unrecognized flag"
TEXT_LIT rx_flag_twice, "duplicate flag"
TEXT_LIT rx_minus_twice, "flag negation operator repeated"
TEXT_LIT rx_minus_last, "dangling flag negation operator"
TEXT_LIT rx_flag_end, "expected flag but got end of regex"
TEXT_LIT rx_edge_end, "found either the beginning of a special word boundary or a bounded repetition on a \\b with an opening brace, but no closing brace"
TEXT_LIT rx_edge_open, "special word boundary assertion is either unclosed or contains an invalid character"
TEXT_LIT rx_edge_name, "unrecognized special word boundary assertion, valid choices are: start, end, start-half or end-half"
TEXT_LIT rx_no_class_escape, "invalid escape sequence found in character class"
TEXT_LIT rx_no_literal, "invalid range boundary, must be a literal"
TEXT_LIT rx_bad_range, "invalid character class range, the start must be <= the end"
TEXT_LIT rx_no_class, "invalid Unicode character class"
TEXT_LIT rx_no_property, "Unicode property not found"
TEXT_LIT rx_no_value, "Unicode property value not found"
TEXT_LIT rx_no_utf8, "pattern can match invalid UTF-8"
TEXT_LIT rx_no_unicode, "Unicode not allowed here"
TEXT_LIT rx_too_big_words, "Compiled regex exceeds size limit of 10485760 bytes."
TEXT_LIT rx_w_head, "regex parse error:\n"
TEXT_LIT rx_w_error, "error: "
TEXT_LIT rx_w_line, "on line "
TEXT_LIT rx_w_column, " (column "
TEXT_LIT rx_w_through, ") through line "
TEXT_LIT rx_w_end, ")\n"
TEXT_LIT rx_w_colon, ": "
TEXT

// x0 = the place that is wrong
.macro FAULT words
    ADDR x1, \words
    mov x2, #\words\()_len
    b rx_fault
.endm
// the place as a number of bytes from the pattern's beginning. x9 is lost
.macro AT to
    ldr x9, [x19, #RX_TEXT]
    sub \to, x20, x9
.endm
// from START (the same number) to here
.macro SPAN_TO to, start
    ldr x9, [x19, #RX_TEXT]
    sub x9, x20, x9
    orr \to, \start, x9, lsl #32
.endm

// ============================================================================ faults
.p2align 2
rx_too_big:
    mov x0, #-1
    FAULT rx_too_big_words
rx_fault:                           // x0 the place, x1 the words, x2 their length
    str xzr, [x19, #RX_OTHER]
rx_fault_two:                       // and the other place is in RX_OTHER
    str x0, [x19, #RX_SPAN]
    stp x1, x2, [x19, #RX_WORDS]
rx_fault_known:
    mov x0, #RX_REFUSED
rx_leave:
    ldr x9, [x19, #RX_SP]
    mov sp, x9
    b .Lrx_left
rx_give_up:
    mov x0, #NOT_MINE
    b rx_leave

// ============================================================================ the pattern's characters
// rx_here() -> x0 the character at x20, or -1 at the end; x1 how many bytes it has. x2 is lost, x3 and x4 stay
.p2align 2
rx_here:
    mov x0, #-1
    mov x1, #0
    cmp x20, x21
    b.hs 9f
    mov x2, x20
rx_decode:                          // the same for the character at x2
    ldrb w0, [x2]
    mov x1, #1
    cmp w0, #0x80
    b.lo 9f
    mov x1, #2
    and w10, w0, #0x1f
    cmp w0, #0xe0
    b.lo 1f
    mov x1, #3
    and w10, w0, #0x0f
    cmp w0, #0xf0
    b.lo 1f
    mov x1, #4
    and w10, w0, #0x07
1:  mov x9, #1
2:  ldrb w11, [x2, x9]
    and w11, w11, #0x3f
    lsl w10, w10, #6
    orr w10, w10, w11
    add x9, x9, #1
    cmp x9, x1
    b.lo 2b
    mov w0, w10
9:  ret

// rx_space(w0 = a character) -> 1 for White_Space. x1..x4 stay
.p2align 2
rx_space:
    mov w9, w0
    mov x0, #1
    sub w10, w9, #9
    cmp w10, #4
    b.ls 9f
    cmp w9, #' '
    b.eq 9f
    cmp w9, #0x85
    b.eq 9f
    cmp w9, #0xa0
    b.eq 9f
    mov w11, #0x1680
    cmp w9, w11
    b.eq 9f
    mov w11, #0x2000
    sub w10, w9, w11
    cmp w10, #10
    b.ls 9f
    cmp w10, #0x28
    b.eq 9f
    cmp w10, #0x29
    b.eq 9f
    cmp w10, #0x2f
    b.eq 9f
    cmp w10, #0x5f
    b.eq 9f
    mov w11, #0x3000
    cmp w9, w11
    b.eq 9f
    mov x0, #0
9:  ret

// rx_step() -> 1, or 0 when that was the last character (or the end)
.p2align 2
rx_step:
    mov x15, x30
    bl rx_here
    mov x30, x15
    add x20, x20, x1
    cmp x20, x21
    cset x0, lo
    ret

// rx_skip(): over white space and comments, where (?x) says so
.p2align 2
rx_skip:
    ENTER 16
    ldr x9, [x19, #RX_SPACE]
    cbz x9, 8f
1:  bl rx_here
    tbnz x0, #63, 8f
    cmp w0, #'#'
    b.eq 3f
    bl rx_space
    cbz x0, 8f
    add x20, x20, x1
    b 1b
3:  cmp x20, x21
    b.hs 8f
    ldrb w9, [x20], #1
    cmp w9, #10
    b.ne 3b
    b 1b
8:  LEAVE 16

// rx_step_on() -> as rx_step, and over what rx_skip goes over
.p2align 2
rx_step_on:
    ENTER 16
    bl rx_step
    cbz x0, 9f
    bl rx_skip
    cmp x20, x21
    cset x0, lo
9:  LEAVE 16

// rx_next_on() -> x0 the character behind this one (which is ASCII), or -1; where white space is ignored the one behind that. In a comment the
// crate stops at the first character that is no white space
.p2align 2
rx_next_on:
    ENTER 48
    str x20, [sp, #16]
    add x20, x20, #1
    bl rx_here
    str x0, [sp, #24]
    str x0, [sp, #32]
    str xzr, [sp, #40]              // 1 in a comment
    ldr x9, [x19, #RX_SPACE]
    cbz x9, 8f
1:  bl rx_here
    tbnz x0, #63, 8f
    str x0, [sp, #32]
    bl rx_space
    add x20, x20, x1
    cbnz x0, 1b
    ldr x0, [sp, #32]
    cmp w0, #'#'
    b.ne 9f
    ldr x9, [sp, #40]
    cbnz x9, 9f
    mov x9, #1
    str x9, [sp, #40]
    b 1b
8:  ldr x0, [sp, #24]
9:  ldr x20, [sp, #16]
    LEAVE 48

// rx_this() -> x0 the place of this character. rx_nowhere() -> of none, here
.p2align 2
rx_this:
    mov x15, x30
    bl rx_here
    mov x30, x15
    AT x0
    add x1, x0, x1
    orr x0, x0, x1, lsl #32
    ret
.p2align 2
rx_nowhere:
    AT x0
    orr x0, x0, x0, lsl #32
    ret

// ============================================================================ nodes
// rx_node(x0 = K_*, x1 = its place) -> x0 the node
.p2align 2
rx_node:
    ENTER 32
    stp x0, x1, [sp, #16]
    mov x0, #N_SIZE
    bl SYM(arena_alloc)
    ldp x9, x1, [sp, #16]
    str w9, [x0, #N_KIND]
    str x1, [x0, #N_SPAN]
    LEAVE 32

// rx_push(x0 = node): behind the row in x22, x23
.p2align 2
rx_push:
    str x22, [x0, #N_LINK]
    mov x22, x0
    add x23, x23, #1
    ret

// rx_put(x0 = node): behind what the class in x22, x23, x24 holds
.p2align 2
rx_put:
    ldr x9, [x0, #N_SPAN]
    cbnz x23, 1f
    mov x24, x9
    b 2f
1:  lsr x9, x9, #32
    mov w24, w24
    orr x24, x24, x9, lsl #32
2:  str x22, [x0, #N_LINK]
    mov x22, x0
    add x23, x23, #1
    ret

// rx_list(x0 = K_*, x1 = place, x2 = the last node, x3 = how many) -> x0 one node of them: K_EMPTY of none, and one alone stays as it is
.p2align 2
rx_list:
    cmp x3, #1
    b.hi rx_list_many
    b.lo 1f
    mov x0, x2
    ret
1:  mov x0, #K_EMPTY
    b rx_node
.p2align 2
rx_list_many:
    ENTER 32
    str x3, [sp, #24]
    mov x9, #0                      // the links lead forwards from now on
1:  ldr x10, [x2, #N_LINK]
    str x9, [x2, #N_LINK]
    mov x9, x2
    mov x2, x10
    cbnz x2, 1b
    str x9, [sp, #16]
    bl rx_node
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #N_A]
    LEAVE 32

// ============================================================================ escapes and single characters
// rx_escape(at a backslash) -> x0 its node
.p2align 2
rx_escape:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] A and whether it is negated
    AT x22                          // where it begins
    bl rx_step
    cbnz x0, 1f
    SPAN_TO x0, x22
    FAULT rx_no_escape_end
1:  bl rx_here
    mov x23, x0                     // the letter
    sub w9, w23, #'0'
    cmp w9, #9
    b.hi 2f
    AT x9
    add x9, x9, #1
    orr x0, x22, x9, lsl #32
    FAULT rx_no_back
2:  cmp w23, #'x'
    b.eq 3f
    cmp w23, #'u'
    b.eq 3f
    cmp w23, #'U'
    b.ne 4f
3:  mov x0, x23
    bl rx_hex
    b 8f
4:  orr w9, w23, #0x20
    cmp w9, #'p'
    b.ne 5f
    cmp w23, #'P'
    cset x0, eq
    bl rx_property
    b 8f
5:  add x20, x20, x1
    ADDR x9, rx_escapes
6:  ldrb w10, [x9], #4
    cbz w10, 65f
    cmp w10, w23
    b.ne 6b
    ldurb w0, [x9, #-3]
    ldurb w10, [x9, #-2]
    ldurb w11, [x9, #-1]
    stp x10, x11, [sp, #40]
    bl rx_node
    ldp x10, x11, [sp, #40]
    str x10, [x0, #N_A]
    str w11, [x0, #N_NOT]
    cmp w23, #'b'
    b.ne 8f
    cmp x20, x21
    b.hs 8f
    ldrb w9, [x20]
    cmp w9, #'{'
    b.ne 8f
    mov x24, x0
    mov x0, x22
    bl rx_edge
    mov x9, x0
    mov x0, x24
    tbnz x9, #63, 8f                // it is a repetition
    str x9, [x0, #N_A]
    b 8f
65: cmp w23, #0x7f                  // any other sign of ASCII stands for itself
    b.hi 7f
    orr w9, w23, #0x20
    sub w9, w9, #'a'
    cmp w9, #25
    b.ls 7f
    mov x0, #K_LITERAL
    bl rx_node
    str x23, [x0, #N_A]
    b 8f
7:  SPAN_TO x0, x22
    FAULT rx_no_escape
8:  SPAN_TO x10, x22
    str x10, [x0, #N_SPAN]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_edge(x0 = where \b begins; at its {) -> x0 AN_* of \b{start} and its like, or -1 where it is a repetition, and then nothing is read
.p2align 2
rx_edge:
    ENTER 80
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] where \b begins  [sp, #48] the name, up to 16 of its letters
    str x0, [sp, #40]
    mov x22, x20
    bl rx_step_on
    cbnz x0, 1f
    ldr x10, [sp, #40]
    SPAN_TO x0, x10
    FAULT rx_edge_end
1:  AT x24                          // where the name begins
    mov x23, #0                     // its length
2:  cmp x20, x21
    b.hs 3f
    ldrb w9, [x20]
    cmp w9, #'-'
    b.eq 25f
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #25
    b.hi 3f
25: cmp x23, #16
    b.hs 26f
    add x10, sp, #48
    strb w9, [x10, x23]
26: add x23, x23, #1
    bl rx_step_on
    b 2b
3:  cbnz x23, 4f
    mov x20, x22
    mov x0, #-1
    b 9f
4:  cmp x20, x21
    b.hs 45f
    ldrb w9, [x20]
    cmp w9, #'}'
    b.eq 5f
45: ldr x9, [x19, #RX_TEXT]
    sub x10, x22, x9
    SPAN_TO x0, x10
    FAULT rx_edge_open
5:  SPAN_TO x24, x24
    add x20, x20, #1
    ADDR x10, rx_edges
6:  ldrb w9, [x10]
    cbz w9, 8f
    cmp x9, x23
    b.ne 7f
    mov x11, #0
65: cmp x11, x23
    b.hs 75f
    add x12, x10, x11
    ldrb w12, [x12, #2]
    add x13, sp, #48
    ldrb w13, [x13, x11]
    add x11, x11, #1
    cmp w12, w13
    b.eq 65b
7:  add x10, x10, x9
    add x10, x10, #2
    b 6b
75: ldrb w0, [x10, #1]
    b 9f
8:  mov x0, x24
    FAULT rx_edge_name
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 80

// rx_hex_digit() -> x0 what the digit here stands for
.p2align 2
rx_hex_digit:
    cmp x20, x21
    b.hs 8f
    ldrb w9, [x20]
    sub w0, w9, #'0'
    cmp w0, #9
    b.ls 7f
    orr w9, w9, #0x20
    sub w0, w9, #'a'
    cmp w0, #5
    b.hi 8f
    add w0, w0, #10
7:  ret
8:  bl rx_this                      // and never back
    FAULT rx_no_hex

// rx_scalar(x0 = a number) -> 1 if it is a character's
.p2align 2
rx_scalar:
    lsr x9, x0, #11
    cmp x9, #(0xd800 >> 11)
    b.eq 8f
    lsr x9, x0, #16
    cmp x9, #0x10
    cset x0, ls
    ret
8:  mov x0, #0
    ret

// rx_hex(x0 = x, u or U, which is here) -> x0 the node of the character
.p2align 2
rx_hex:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the letter  [sp, #48] where the braces begin  [sp, #56] and what is in them ends
    str x0, [sp, #40]
    bl rx_step_on
    cbnz x0, 1f
11: bl rx_nowhere
    FAULT rx_no_escape_end
1:  mov x22, #0                     // the number
    mov x23, #0                     // digits
    AT x24                          // where they begin
    ldrb w9, [x20]
    cmp w9, #'{'
    b.eq 5f
2:  cbz x23, 3f
    bl rx_step_on
    cbz x0, 11b
3:  bl rx_hex_digit
    orr x22, x0, x22, lsl #4
    add x23, x23, #1
    ldr x9, [sp, #40]
    mov x10, #2
    cmp x9, #'u'
    mov x11, #4
    csel x10, x11, x10, eq
    cmp x9, #'U'
    mov x11, #8
    csel x10, x11, x10, eq
    cmp x23, x10
    b.lo 2b
    bl rx_step_on
    mov x0, x22
    bl rx_scalar
    cbnz x0, 4f
    SPAN_TO x0, x24
    FAULT rx_no_scalar
4:  mov x0, #K_LITERAL
    bl rx_node
    ldr x9, [sp, #40]
    cmp x9, #'x'
    cset x9, eq
    stp x22, x9, [x0, #N_A]
    b 9f

5:  str x24, [sp, #48]
    add x24, x24, #1
6:  bl rx_step_on
    cbz x0, 7f
    ldrb w9, [x20]
    cmp w9, #'}'
    b.eq 7f
    bl rx_hex_digit
    orr x22, x0, x22, lsl #4
    lsr x9, x22, #32
    mov x10, #(1 << 40)             // too much stays too much
    cmp x9, #0
    csel x22, x10, x22, ne
    add x23, x23, #1
    b 6b
7:  ldr x10, [sp, #48]
    cmp x20, x21
    b.lo 75f
    SPAN_TO x0, x10
    FAULT rx_no_escape_end
75: AT x9
    str x9, [sp, #56]
    bl rx_step_on
    cbnz x23, 8f
    ldr x10, [sp, #48]
    SPAN_TO x0, x10
    FAULT rx_hex_empty
8:  mov x0, x22
    bl rx_scalar
    cbnz x0, 85f
    ldr x9, [sp, #56]
    orr x0, x24, x9, lsl #32
    FAULT rx_no_scalar
85: mov x0, #K_LITERAL
    bl rx_node
    str x22, [x0, #N_A]
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_property(x0 = 1 for \P; at the letter) -> x0 the node of \pL or \p{..}
.p2align 2
rx_property:
    ENTER 64
    stp x22, x23, [sp, #16]
    stp x24, x0, [sp, #32]
    // [sp, #40] 1 for \P  [sp, #48] the name's length
    bl rx_step_on
    cbnz x0, 1f
11: bl rx_nowhere
    FAULT rx_no_escape_end
1:  ldrb w9, [x20]
    cmp w9, #'{'
    b.eq 2f
    cmp w9, #'\\'
    b.ne 12f
    bl rx_this
    FAULT rx_no_class
12: mov x22, x20                    // one character
    bl rx_here
    mov x23, x1
    bl rx_step_on
    mov x0, #K_PROPERTY
    bl rx_node
    str x22, [x0, #N_A]
    str x23, [x0, #N_C]
    b 8f
2:  sub x0, x21, x20                // a copy, as (?x) can leave some of it out
    ldr x9, [x19, #RX_SPACE]
    cbnz x9, 22f
    mov x0, #0
21: add x9, x20, x0
    cmp x9, x21
    b.hs 22f
    ldrb w9, [x9]
    add x0, x0, #1
    cmp w9, #'}'
    b.ne 21b
22: add x0, x0, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
3:  bl rx_step_on
    cbz x0, 11b
    ldrb w9, [x20]
    cmp w9, #'}'
    b.eq 4f
    bl rx_here
    mov x9, #0
31: ldrb w10, [x20, x9]
    strb w10, [x22, x23]
    add x23, x23, #1
    add x9, x9, #1
    cmp x9, x1
    b.lo 31b
    b 3b
4:  add x20, x20, #1
    mov x24, #0                     // where the sign between name and value is
    mov x9, #0
5:  add x10, x9, #1                 // !=
    cmp x10, x23
    b.hs 51f
    ldrb w11, [x22, x9]
    ldrb w12, [x22, x10]
    mov x9, x10
    cmp w11, #'!'
    b.ne 5b
    cmp w12, #'='
    b.ne 5b
    sub x9, x10, #1
    mov x24, #2
    ldr x10, [sp, #40]
    eor x10, x10, #1
    str x10, [sp, #40]
    b 6f
51: mov w12, #':'
52: mov x9, #0
53: cmp x9, x23
    b.hs 54f
    ldrb w11, [x22, x9]
    cmp w11, w12
    mov x24, #1
    b.eq 6f
    add x9, x9, #1
    b 53b
54: mov x24, #0
    cmp w12, #'='
    mov w12, #'='
    b.ne 52b
    mov x9, x23
6:  str x9, [sp, #48]
    mov x0, #K_PROPERTY
    bl rx_node
    ldr x9, [sp, #48]
    str x22, [x0, #N_A]
    str x9, [x0, #N_C]
    cbz x24, 8f
    add x9, x9, x24
    add x10, x22, x9
    sub x11, x23, x9
    str x10, [x0, #N_B]
    str x11, [x0, #N_D]
8:  ldr x9, [sp, #40]
    str w9, [x0, #N_NOT]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_single() -> x0 the node of what stands here, which begins nothing
.p2align 2
rx_single:
    ldrb w9, [x20]
    cmp w9, #'\\'
    b.eq rx_escape
.p2align 2
rx_single_sign:
    ENTER 32
    bl rx_here
    str x0, [sp, #16]
    mov x3, #K_LITERAL
    cmp w0, #'.'
    b.ne 1f
    mov x3, #K_DOT
1:  cmp w0, #'^'
    b.ne 2f
    mov x3, #K_ANCHOR
    mov x9, #AN_LINE_START
    str x9, [sp, #16]
2:  cmp w0, #'$'
    b.ne 3f
    mov x3, #K_ANCHOR
    mov x9, #AN_LINE_END
    str x9, [sp, #16]
3:  str x3, [sp, #24]
    bl rx_this
    mov x1, x0
    ldr x0, [sp, #24]
    bl rx_node
    ldr x9, [sp, #16]
    str x9, [x0, #N_A]
    str x0, [sp, #16]
    bl rx_step
    ldr x0, [sp, #16]
    LEAVE 32

// ============================================================================ classes
// rx_unclosed(): the innermost class has no end
.p2align 2
rx_unclosed:
    ldr x9, [x19, #RX_LEVEL]
1:  cbz x9, 3f
    ldr x10, [x9, #L_KIND]
    cbnz x10, 2f
    ldr x9, [x9, #L_UP]
    b 1b
2:  ldr x0, [x9, #L_SPAN]
    b 4f
3:  bl rx_nowhere                   // and never back
4:  FAULT rx_no_class_end

// rx_plain_sign() -> x0 the node of the character here as a literal, and behind it
.p2align 2
rx_plain_sign:
    ENTER 32
    bl rx_here
    str x0, [sp, #16]
    bl rx_this
    mov x1, x0
    mov x0, #K_LITERAL
    bl rx_node
    ldr x9, [sp, #16]
    str x9, [x0, #N_A]
    str x0, [sp, #16]
    bl rx_step
    ldr x0, [sp, #16]
    LEAVE 32

// rx_item() -> x0 the node of one item of a class
.p2align 2
rx_item:
    cmp x20, x21
    b.hs rx_unclosed
    ldrb w9, [x20]
    cmp w9, #'\\'
    b.eq rx_escape
    b rx_plain_sign

// rx_range() -> x0 the node of an item, or of a range between two
.p2align 2
rx_range:
    ENTER 32
    stp x22, x23, [sp, #16]
    bl rx_item
    mov x22, x0
    bl rx_skip
    cmp x20, x21
    b.hs rx_unclosed
    ldrb w9, [x20]
    cmp w9, #'-'
    b.ne 1f
    bl rx_next_on
    cmp w0, #']'
    b.eq 1f
    cmp w0, #'-'
    b.eq 1f
    bl rx_step_on
    cbz x0, rx_unclosed
    bl rx_item
    mov x23, x0
    ldr w9, [x22, #N_KIND]
    ldr x0, [x22, #N_SPAN]
    cmp w9, #K_LITERAL
    b.ne 7f
    ldr w9, [x23, #N_KIND]
    ldr x0, [x23, #N_SPAN]
    cmp w9, #K_LITERAL
    b.ne 7f
    lsr x0, x0, #32
    ldr w9, [x22, #N_SPAN]
    orr x1, x9, x0, lsl #32
    ldr x9, [x22, #N_A]
    ldr x10, [x23, #N_A]
    mov x0, x1
    cmp x9, x10
    b.hi 8f
    mov x0, #K_RANGE
    bl rx_node
    stp x22, x23, [x0, #N_A]
    b 9f
1:  mov x0, x22
    ldr w9, [x22, #N_KIND]
    cmp w9, #K_LITERAL
    b.eq 9f
    cmp w9, #K_NAMED
    b.eq 9f
    cmp w9, #K_PROPERTY
    b.eq 9f
    ldr x0, [x22, #N_SPAN]
    FAULT rx_no_class_escape
7:  FAULT rx_no_literal
8:  FAULT rx_bad_range
9:  ldp x22, x23, [sp, #16]
    LEAVE 32

// rx_ascii_class(at a [) -> x0 the node of [:NAME:], or 0, and then nothing is read
.p2align 2
rx_ascii_class:
    ENTER 48
    add x9, x20, #1
    cmp x9, x21
    b.hs 8f
    ldrb w10, [x9]
    cmp w10, #':'
    b.ne 8f
    add x9, x9, #1                  // the name begins
    cmp x9, x21
    b.hs 8f
    ldrb w10, [x9]
    cmp w10, #'^'
    cset x3, eq
    add x9, x9, x3
    mov x4, x9
1:  cmp x4, x21                     // up to its end
    b.hs 8f
    ldrb w10, [x4]
    cmp w10, #':'
    b.eq 2f
    add x4, x4, #1
    b 1b
2:  add x10, x4, #1
    cmp x10, x21
    b.hs 8f
    ldrb w10, [x10]
    cmp w10, #']'
    b.ne 8f
    sub x4, x4, x9                  // its length
    ADDR x2, rx_ascii
3:  ldrb w10, [x2]
    cbz w10, 8f
    ldrb w11, [x2, #1]
    add x2, x2, #2
    cmp x10, x4
    b.ne 5f
    mov x12, #0
4:  cmp x12, x4
    b.hs 6f
    ldrb w13, [x2, x12]
    ldrb w14, [x9, x12]
    add x12, x12, #1
    cmp w13, w14
    b.eq 4b
5:  add x2, x2, x10
    add x2, x2, x11, lsl #1
    b 3b
6:  add x2, x2, x10                 // its ranges
    stp x2, x11, [sp, #16]
    str x3, [sp, #32]
    AT x10
    add x20, x20, x4
    add x20, x20, x3
    add x20, x20, #4
    SPAN_TO x1, x10
    mov x0, #K_ASCII
    bl rx_node
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #N_A]
    ldr x9, [sp, #32]
    str w9, [x0, #N_NOT]
    b 9f
8:  mov x0, #0
9:  LEAVE 48

// rx_close_action(x0 = what is on the right) -> x0 the operator's node, if one is open, else what it was given
.p2align 2
rx_close_action:
    ldr x9, [x19, #RX_LEVEL]
    cbz x9, 9f
    ldr x10, [x9, #L_KIND]
    cbz x10, rx_close_action_now
9:  ret
.p2align 2
rx_close_action_now:
    ENTER 48
    ldr x10, [x9, #L_UP]
    str x10, [x19, #RX_LEVEL]
    ldr x10, [x9, #L_LAST]
    ldr x11, [x9, #L_NOT]
    stp x10, x0, [sp, #16]
    str x11, [sp, #32]
    ldr w1, [x10, #N_SPAN]
    ldr x9, [x0, #N_SPAN]
    lsr x9, x9, #32
    orr x1, x1, x9, lsl #32
    mov x0, #K_ACTION
    bl rx_node
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #N_A]
    ldr x9, [sp, #32]
    str x9, [x0, #N_C]
    LEAVE 48

// rx_open_class(at a [): what stands before it is kept, and x22..x24 are the new class, with the - and the ] that mean themselves there
.p2align 2
rx_open_class:
    ENTER 48
    // [sp, #16] where it begins  [sp, #24] 1 for ^  [sp, #32] the level
    AT x9
    str x9, [sp, #16]
    str xzr, [sp, #24]
    bl rx_step_on
    cbz x0, 7f
    ldrb w9, [x20]
    cmp w9, #'^'
    b.ne 1f
    mov x9, #1
    str x9, [sp, #24]
    bl rx_step_on
    cbz x0, 7f
1:  mov x0, #L_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #32]
    stp x22, x23, [x0, #L_LAST]
    str x24, [x0, #L_SIDE]
    ldr x9, [sp, #24]
    str x9, [x0, #L_NOT]
    mov x9, #1
    str x9, [x0, #L_KIND]
    ldr x9, [x19, #RX_LEVEL]
    str x9, [x0, #L_UP]
    mov x22, #0
    mov x23, #0
    bl rx_nowhere
    mov x24, x0
2:  ldrb w9, [x20]
    cmp w9, #'-'
    b.ne 3f
    bl rx_plain_dash
    cbnz x0, 2b
    ldr x9, [sp, #16]
    orr x0, x9, x9, lsl #32
    FAULT rx_no_class_end
3:  cbnz x23, 4f
    cmp w9, #']'
    b.ne 4f
    bl rx_plain_dash
    cbz x0, 7f
4:  ldr x10, [sp, #16]
    SPAN_TO x0, x10
    ldr x9, [sp, #32]
    str x0, [x9, #L_SPAN]
    str x9, [x19, #RX_LEVEL]
    LEAVE 48
7:  ldr x10, [sp, #16]
    SPAN_TO x0, x10
    FAULT rx_no_class_end
.p2align 2
rx_plain_dash:                      // the sign here as a literal of the class -> as rx_step_on
    ENTER 32
    ldrb w9, [x20]
    str x9, [sp, #16]
    bl rx_this
    mov x1, x0
    mov x0, #K_LITERAL
    bl rx_node
    ldr x9, [sp, #16]
    str x9, [x0, #N_A]
    bl rx_put
    bl rx_step_on
    LEAVE 32

// rx_class(at a [) -> x0 its node
.p2align 2
rx_class:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] an operator  [sp, #48] a level
    mov x22, #0
    mov x23, #0
    bl rx_nowhere
    mov x24, x0
1:  bl rx_skip
    cmp x20, x21
    b.hs rx_unclosed
    ldrb w9, [x20]
    add x10, x20, #1
    cmp x10, x21
    b.hs 2f
    ldrb w10, [x10]
    cmp w9, w10
    b.ne 2f
    mov x11, #0
    cmp w9, #'&'
    b.eq 15f
    mov x11, #1
    cmp w9, #'-'
    b.eq 15f
    mov x11, #2
    cmp w9, #'~'
    b.ne 2f
15: str x11, [sp, #40]
    add x20, x20, #2
    mov x0, #K_UNION
    bl rx_class_list
    bl rx_close_action
    str x0, [sp, #48]
    mov x0, #L_SIZE
    bl SYM(arena_alloc)
    ldr x9, [sp, #48]
    str x9, [x0, #L_LAST]
    ldr x9, [sp, #40]
    str x9, [x0, #L_NOT]
    ldr x9, [x19, #RX_LEVEL]
    str x9, [x0, #L_UP]
    str x0, [x19, #RX_LEVEL]
    mov x22, #0
    mov x23, #0
    bl rx_nowhere
    mov x24, x0
    b 1b
2:  cmp w9, #'['
    b.ne 3f
    ldr x10, [x19, #RX_LEVEL]
    cbz x10, 25f
    bl rx_ascii_class
    cbnz x0, 6f
25: bl rx_open_class
    b 1b
3:  cmp w9, #']'
    b.ne 5f
    bl rx_class_list
    bl rx_close_action
    str x0, [sp, #40]
    ldr x9, [x19, #RX_LEVEL]
    str x9, [sp, #48]
    ldr x10, [x9, #L_UP]
    str x10, [x19, #RX_LEVEL]
    add x20, x20, #1
    ldr w10, [x9, #L_SPAN]
    SPAN_TO x1, x10
    mov x0, #K_CLASS
    bl rx_node
    ldp x9, x10, [sp, #40]
    str x9, [x0, #N_A]
    ldr x9, [x10, #L_NOT]
    str w9, [x0, #N_NOT]
    ldp x22, x23, [x10, #L_LAST]
    ldr x24, [x10, #L_SIDE]
    ldr x9, [x19, #RX_LEVEL]
    cbnz x9, 6f
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64
5:  bl rx_range
6:  bl rx_put
    b 1b
.p2align 2
rx_class_list:                      // -> x0 what the class in x22..x24 holds as one node
    mov x0, #K_UNION
    mov x1, x24
    mov x2, x22
    mov x3, x23
    b rx_list

// ============================================================================ repetitions
// rx_repeated() -> x0 the last node of the row, which is taken away to be repeated
.p2align 2
rx_repeated:
    cbz x23, 8f
    mov x0, x22
    ldr x22, [x0, #N_LINK]
    sub x23, x23, #1
    str xzr, [x0, #N_LINK]
    ldr w9, [x0, #N_KIND]
    cmp w9, #K_FLAGS                // or K_EMPTY
    b.ls 8f
    ret
8:  bl rx_nowhere                   // and never back
    FAULT rx_no_repeated

// rx_repeat_node(x0 = what is repeated, x1 = at least, x2 = at most, x3 = greedy): behind the row
.p2align 2
rx_repeat_node:
    ENTER 48
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    ldr w10, [x0, #N_SPAN]
    SPAN_TO x1, x10
    mov x0, #K_REPEAT
    bl rx_node
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #N_A]
    ldp x9, x10, [sp, #32]
    str x9, [x0, #N_C]
    str w10, [x0, #N_NOT]
    bl rx_push
    LEAVE 48

// rx_times(x0 = at least, x1 = at most, or -1; at ? * or +)
.p2align 2
rx_times:
    ENTER 48
    stp x0, x1, [sp, #16]
    bl rx_repeated
    str x0, [sp, #32]
    bl rx_step
    mov x3, #1
    cbz x0, 1f
    ldrb w9, [x20]
    cmp w9, #'?'
    b.ne 1f
    add x20, x20, #1
    mov x3, #0
1:  ldr x0, [sp, #32]
    ldp x1, x2, [sp, #16]
    bl rx_repeat_node
    LEAVE 48

// rx_decimal() -> x0 a number, or -1: what is wrong is in RX_WORDS and RX_SPAN then, and isn't said yet
.p2align 2
rx_decimal:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
1:  bl rx_here
    tbnz x0, #63, 2f
    bl rx_space
    cbz x0, 2f
    add x20, x20, x1
    b 1b
2:  AT x24
    mov x22, #0                     // the number
    mov x23, #0                     // digits
3:  cmp x20, x21
    b.hs 4f
    ldrb w9, [x20]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 4f
    mov x10, #10
    mul x22, x22, x10
    add x22, x22, x9
    lsr x9, x22, #32
    mov x10, #(1 << 40)             // too much stays too much
    cmp x9, #0
    csel x22, x10, x22, ne
    add x23, x23, #1
    bl rx_step_on
    b 3b
4:  SPAN_TO x24, x24
5:  bl rx_here
    tbnz x0, #63, 6f
    bl rx_space
    cbz x0, 6f
    bl rx_step_on
    b 5b
6:  mov x0, x22
    ADDR x9, rx_no_decimal
    mov x10, #rx_no_decimal_len
    cbz x23, 7f
    lsr x11, x22, #32
    cbz x11, 9f
    ADDR x9, rx_bad_decimal
    mov x10, #rx_bad_decimal_len
7:  stp x9, x10, [x19, #RX_WORDS]
    stp x24, xzr, [x19, #RX_SPAN]
    mov x0, #-1
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_count(at a {)
.p2align 2
rx_count:
    ENTER 64
    // [sp, #16] where it begins  [sp, #24] what is repeated  [sp, #32] at least  [sp, #40] at most  [sp, #48] greedy
    AT x9
    str x9, [sp, #16]
    bl rx_repeated
    str x0, [sp, #24]
    bl rx_step_on
    cbz x0, 7f
    bl rx_decimal
    str x0, [sp, #32]
    str x0, [sp, #40]
    cmp x20, x21
    b.hs 7f
    ldrb w9, [x20]
    cmp w9, #','
    b.ne 2f
    bl rx_step_on
    cbz x0, 7f
    ldr x9, [sp, #32]
    tbnz x9, #63, rx_fault_known
    mov x0, #-1
    ldrb w9, [x20]
    cmp w9, #'}'
    b.eq 1f
    bl rx_decimal
    tbnz x0, #63, rx_fault_known
1:  str x0, [sp, #40]
    b 3f
2:  ldr x9, [sp, #32]
    tbnz x9, #63, rx_fault_known
3:  cmp x20, x21
    b.hs 7f
    ldrb w9, [x20]
    cmp w9, #'}'
    b.ne 7f
    mov x9, #1
    str x9, [sp, #48]
    bl rx_step_on
    cbz x0, 4f
    ldrb w9, [x20]
    cmp w9, #'?'
    b.ne 4f
    str xzr, [sp, #48]
    add x20, x20, #1
4:  ldp x9, x10, [sp, #32]
    cmp x9, x10                     // no most is -1, the largest one
    b.ls 5f
    ldr x10, [sp, #16]
    SPAN_TO x0, x10
    FAULT rx_bad_count
5:  ldp x0, x1, [sp, #24]
    ldp x2, x3, [sp, #40]
    bl rx_repeat_node
    LEAVE 64
7:  ldr x10, [sp, #16]
    SPAN_TO x0, x10
    FAULT rx_no_count_end

// ============================================================================ groups
// rx_flags_of() -> x0 the flags up to a : or a ), x1 how many signs they are
.p2align 2
rx_flags_of:
    ENTER 112
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the place of a - with nothing behind it yet  [sp, #48] where each flag was, and the - as the eighth
    str xzr, [sp, #40]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    mov x22, #0                     // the flags
    mov x23, #0                     // signs
    mov x24, #1                     // 0 behind a -
1:  bl rx_here
    mov x3, x0
    mov x4, x1
    cmp w3, #':'
    b.eq 8f
    cmp w3, #')'
    b.eq 8f
    AT x9
    add x10, x9, x4
    orr x0, x9, x10, lsl #32        // its place
    add x12, sp, #48
    cmp w3, #'-'
    b.ne 2f
    str x0, [sp, #40]
    ldr x9, [x12, #56]
    str x0, [x12, #56]
    mov x24, #0
    cbz x9, 6f
    str x9, [x19, #RX_OTHER]
    ADDR x1, rx_minus_twice
    mov x2, #rx_minus_twice_len
    b rx_fault_two
2:  str xzr, [sp, #40]
    ADDR x9, rx_flag_letters
    mov x10, #0
3:  ldrb w11, [x9, x10]
    cmp w11, w3
    b.eq 4f
    add x10, x10, #1
    cmp x10, #7
    b.lo 3b
    FAULT rx_no_flag
4:  ldr x9, [x12, x10, lsl #3]
    cbz x9, 5f
    str x9, [x19, #RX_OTHER]
    ADDR x1, rx_flag_twice
    mov x2, #rx_flag_twice_len
    b rx_fault_two
5:  str x0, [x12, x10, lsl #3]
    mov x11, #0x100
    lsl x11, x11, x10
    orr x22, x22, x11
    lsl x11, x24, x10
    orr x22, x22, x11
6:  add x23, x23, #1
    add x20, x20, x4
    cmp x20, x21
    b.lo 1b
    bl rx_nowhere
    FAULT rx_flag_end
8:  ldr x0, [sp, #40]
    cbz x0, 9f
    FAULT rx_minus_last
9:  mov x0, x22
    mov x1, x23
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 112

// rx_name(): a group's name, up to its >
.p2align 2
rx_name:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x20                    // where it begins
1:  bl rx_here
    tbnz x0, #63, 3f
    cmp w0, #'>'
    b.eq 3f
    cmp w0, #'_'
    b.eq 25f
    mov x23, x0
    mov x24, x1
    mov x1, #RU_ALPHABETIC
    bl rx_is_in
    cbnz x0, 2f
    cmp x20, x22
    b.eq 15f
    cmp w23, #'.'
    b.eq 2f
    cmp w23, #'['
    b.eq 2f
    cmp w23, #']'
    b.eq 2f
    mov x0, x23
    mov x1, #RU_NUMBER_D
    bl rx_is_in
    cbnz x0, 2f
    mov x0, x23
    mov x1, #RU_NUMBER_L
    bl rx_is_in
    cbnz x0, 2f
    mov x0, x23
    mov x1, #RU_NUMBER_O
    bl rx_is_in
    cbnz x0, 2f
15: mov x0, x23
    mov x1, #RU_UNASSIGNED
    bl rx_is_in
    cbnz x0, rx_give_up
    bl rx_this
    FAULT rx_name_wrong
2:  mov x1, x24
25: add x20, x20, x1
    b 1b
3:  cmp x20, x21
    b.lo 4f
    bl rx_nowhere
    FAULT rx_name_open
4:  ldr x9, [x19, #RX_TEXT]
    sub x10, x22, x9
    SPAN_TO x24, x10                // its place
    sub x23, x20, x22               // its length
    add x20, x20, #1
    cbnz x23, 5f
    lsr x0, x24, #32
    orr x0, x0, x0, lsl #32
    FAULT rx_name_empty
5:  ldr x3, [x19, #RX_NAMES]
6:  cbz x3, 8f
    ldr x9, [x3, #NM_LEN]
    cmp x9, x23
    b.ne 7f
    ldr x10, [x3, #NM_TEXT]
    mov x11, #0
65: cmp x11, x23
    b.hs 75f
    ldrb w12, [x10, x11]
    ldrb w13, [x22, x11]
    add x11, x11, #1
    cmp w12, w13
    b.eq 65b
7:  ldr x3, [x3, #NM_NEXT]
    b 6b
75: ldr x9, [x3, #NM_SPAN]
    str x9, [x19, #RX_OTHER]
    mov x0, x24
    ADDR x1, rx_name_twice
    mov x2, #rx_name_twice_len
    b rx_fault_two
8:  mov x0, #32
    bl SYM(arena_alloc)
    ldr x9, [x19, #RX_NAMES]
    stp x9, x22, [x0, #NM_NEXT]
    stp x23, x24, [x0, #NM_LEN]
    str x0, [x19, #RX_NAMES]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_group(at an opening bracket) -> x0 the flags, x1 0 (?i), 1 a group, 2 a captured one. RX_GROUP_SPAN is the bracket's place, or all of (?i)
.p2align 2
rx_group:
    ENTER 32
    // [sp, #16] where it begins  [sp, #24] and what is in it
    AT x9
    str x9, [sp, #16]
    add x10, x9, #1
    orr x10, x9, x10, lsl #32
    str x10, [x19, #RX_GROUP_SPAN]
    add x20, x20, #1
    bl rx_skip
    AT x9
    str x9, [sp, #24]
    sub x11, x21, x20               // bytes that are left
    cbz x11, 7f
    ldrb w9, [x20]
    cmp w9, #'?'
    b.ne 7f
    mov x12, #2
    cmp x11, #2
    b.lo 4f
    ldrb w10, [x20, #1]
    cmp w10, #'='
    b.eq 3f
    cmp w10, #'!'
    b.eq 3f
    cmp w10, #'<'
    b.ne 2f
    cmp x11, #3
    b.lo 15f
    ldrb w10, [x20, #2]
    mov x12, #3
    cmp w10, #'='
    b.eq 3f
    cmp w10, #'!'
    b.eq 3f
15: add x20, x20, #2
    b 6f
2:  cmp w10, #'P'
    b.ne 4f
    cmp x11, #3
    b.lo 4f
    ldrb w10, [x20, #2]
    cmp w10, #'<'
    b.ne 4f
    add x20, x20, #3
    b 6f
3:  add x20, x20, x12
    ldr x10, [sp, #16]
    SPAN_TO x0, x10
    FAULT rx_no_look
4:  add x20, x20, #1
    cmp x20, x21
    b.lo 5f
    ldr x0, [x19, #RX_GROUP_SPAN]
    FAULT rx_no_group_end
5:  bl rx_flags_of
    ldrb w9, [x20], #1
    cmp w9, #')'
    mov x10, x1
    mov x1, #1
    b.ne 9f
    cbnz x10, 55f
    ldr x9, [sp, #24]
    orr x0, x9, x9, lsl #32
    FAULT rx_no_repeated
55: ldr x10, [sp, #16]
    SPAN_TO x11, x10
    str x11, [x19, #RX_GROUP_SPAN]
    mov x1, #0
    b 9f
6:  bl rx_name
7:  mov x0, #0
    mov x1, #2
9:  LEAVE 32

// rx_open(at an opening bracket): the row goes on behind (?i), or begins anew in a group
.p2align 2
rx_open:
    ENTER 32
    bl rx_group
    str x0, [sp, #16]
    cbnz x1, 2f
    tbz x0, #14, 1f                 // RF_X is named
    ubfx x9, x0, #6, #1
    str x9, [x19, #RX_SPACE]
1:  mov x0, #K_FLAGS
    ldr x1, [x19, #RX_GROUP_SPAN]
    bl rx_node
    ldr x9, [sp, #16]
    str x9, [x0, #N_A]
    bl rx_push
    b 9f
2:  str x1, [sp, #24]
    mov x0, #O_SIZE
    bl SYM(arena_alloc)
    ldr x9, [x19, #RX_OPEN]
    mov x10, #1
    stp x9, x10, [x0, #O_UP]
    stp x22, x23, [x0, #O_LAST]
    ldr x9, [x19, #RX_GROUP_SPAN]
    stp x24, x9, [x0, #O_START]
    ldp x9, x10, [sp, #16]
    sub x10, x10, #1
    stp x9, x10, [x0, #O_FLAGS]
    ldr x10, [x19, #RX_SPACE]
    str x10, [x0, #O_SPACE]
    str x0, [x19, #RX_OPEN]
    tbz x9, #14, 3f
    ubfx x9, x9, #6, #1
    str x9, [x19, #RX_SPACE]
3:  mov x22, #0
    mov x23, #0
    AT x24
9:  LEAVE 32

// rx_row_node(x0 = where the row ends) -> x0 the row in x22..x24 as one node
.p2align 2
rx_row_node:
    orr x1, x24, x0, lsl #32
    mov x2, x22
    mov x3, x23
    mov x0, #K_ROW
    b rx_list

// rx_bar(at a |)
.p2align 2
rx_bar:
    ENTER 32
    AT x0
    bl rx_row_node
    str x0, [sp, #16]
    ldr x9, [x19, #RX_OPEN]
    cbz x9, 1f
    ldr x10, [x9, #O_KIND]
    cmp x10, #2
    b.eq 2f
1:  mov x0, #O_SIZE
    bl SYM(arena_alloc)
    ldr x9, [x19, #RX_OPEN]
    mov x10, #2
    stp x9, x10, [x0, #O_UP]
    str x24, [x0, #O_START]
    str x0, [x19, #RX_OPEN]
    mov x9, x0
2:  ldr x0, [sp, #16]
    ldp x10, x11, [x9, #O_LAST]
    str x10, [x0, #N_LINK]
    add x11, x11, #1
    stp x0, x11, [x9, #O_LAST]
    add x20, x20, #1
    mov x22, #0
    mov x23, #0
    AT x24
    LEAVE 32

// rx_choice_node(x0 = its last branch, x1 = the choice, x2 = where it ends) -> x0 its node
.p2align 2
rx_choice_node:
    ldp x9, x10, [x1, #O_LAST]
    str x9, [x0, #N_LINK]
    ldr x9, [x1, #O_START]
    add x3, x10, #1
    orr x1, x9, x2, lsl #32
    mov x2, x0
    mov x0, #K_CHOICE
    b rx_list_many

// rx_close(at a closing bracket): the row before the group goes on with it
.p2align 2
rx_close:
    ENTER 48
    // [sp, #16] the choice in the group, or 0  [sp, #24] the group  [sp, #32] where its row ends
    str xzr, [sp, #16]
    ldr x9, [x19, #RX_OPEN]
    cbz x9, 7f
    ldr x10, [x9, #O_KIND]
    cmp x10, #2
    b.ne 1f
    str x9, [sp, #16]
    ldr x9, [x9, #O_UP]
    cbz x9, 7f
1:  str x9, [sp, #24]
    ldr x10, [x9, #O_UP]
    str x10, [x19, #RX_OPEN]
    ldr x10, [x9, #O_SPACE]
    str x10, [x19, #RX_SPACE]
    AT x0
    str x0, [sp, #32]
    add x20, x20, #1
    bl rx_row_node
    ldr x1, [sp, #16]
    cbz x1, 2f
    ldr x2, [sp, #32]
    bl rx_choice_node
2:  str x0, [sp, #16]
    ldr x9, [sp, #24]
    ldr w10, [x9, #O_SPAN]
    SPAN_TO x1, x10
    mov x0, #K_GROUP
    bl rx_node
    ldp x9, x10, [sp, #16]
    str x9, [x0, #N_A]
    ldp x11, x12, [x10, #O_FLAGS]
    str x11, [x0, #N_B]
    str w12, [x0, #N_NOT]
    ldp x22, x23, [x10, #O_LAST]
    ldr x24, [x10, #O_START]
    bl rx_push
    LEAVE 48
7:  bl rx_this
    FAULT rx_no_group

// rx_close_all(at the pattern's end) -> x0 the whole as one node
.p2align 2
rx_close_all:
    ENTER 32
    AT x0
    str x0, [sp, #16]
    bl rx_row_node
    ldr x1, [x19, #RX_OPEN]
    cbz x1, 9f
    ldr x9, [x1, #O_KIND]
    cmp x9, #2
    b.ne 8f
    ldr x9, [x1, #O_UP]
    cbnz x9, 7f
    ldr x2, [sp, #16]
    bl rx_choice_node
    b 9f
7:  mov x1, x9
8:  ldr x0, [x1, #O_SPAN]
    FAULT rx_no_group_end
9:  LEAVE 32

// rx_depth(x0 = node, x1 = how deep it stands): over 250 the crate refuses
.p2align 2
rx_depth:
    ldr w9, [x0, #N_KIND]
    cmp w9, #K_CLASS
    b.hs rx_depth_of
    ret
.p2align 2
rx_depth_of:
    ENTER 32
    stp x22, x23, [sp, #16]
    mov x22, x0
    add x23, x1, #1
    cmp x23, #RX_DEEPEST
    b.ls 1f
    ldr x0, [x22, #N_SPAN]
    FAULT rx_too_deep
1:  cmp w9, #K_ACTION
    b.hi 3f
    b.lo 2f
    ldr x0, [x22, #N_A]
    mov x1, x23
    bl rx_depth
    ldr x0, [x22, #N_B]
    b 25f
2:  ldr x0, [x22, #N_A]
25: mov x1, x23
    bl rx_depth
    b 9f
3:  ldr x22, [x22, #N_A]
4:  mov x0, x22
    mov x1, x23
    bl rx_depth
    ldr x22, [x22, #N_LINK]
    cbnz x22, 4b
9:  ldp x22, x23, [sp, #16]
    LEAVE 32

// rx_read() -> x0 the pattern's tree
.p2align 2
rx_read:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, #0
    mov x23, #0
    mov x24, #0
1:  bl rx_skip
    cmp x20, x21
    b.hs 9f
    ldrb w9, [x20]
    cmp w9, #'('
    b.ne 2f
    bl rx_open
    b 1b
2:  cmp w9, #')'
    b.ne 3f
    bl rx_close
    b 1b
3:  cmp w9, #'|'
    b.ne 4f
    bl rx_bar
    b 1b
4:  mov x0, #0
    mov x1, #1
    cmp w9, #'?'
    b.eq 5f
    mov x1, #-1
    cmp w9, #'*'
    b.eq 5f
    mov x0, #1
    cmp w9, #'+'
    b.ne 6f
5:  bl rx_times
    b 1b
6:  cmp w9, #'{'
    b.ne 7f
    bl rx_count
    b 1b
7:  cmp w9, #'['
    b.ne 8f
    bl rx_class
    bl rx_push
    b 1b
8:  bl rx_single
    bl rx_push
    b 1b
9:  bl rx_close_all
    mov x22, x0
    mov x1, #0
    bl rx_depth
    mov x0, x22
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// ============================================================================ sets of characters
// A set is x0 = ranges, x1 = how many: u64 with the first character in the upper half and the last in the lower, in order, with a gap between two

// rx_number(x10 = where) -> x11 the number there, x10 behind it. x0..x4 stay
.p2align 2
rx_number:
    mov x11, #0
    mov x12, #0
1:  ldrb w13, [x10], #1
    and w14, w13, #0x7f
    lsl x14, x14, x12
    orr x11, x11, x14
    add x12, x12, #7
    tbnz w13, #7, 1b
    ret

// rx_set(x0 = number) -> the set
.p2align 2
rx_set:
    ENTER 32
    ADDR x9, rx_set_begins
    add x9, x9, x0, lsl #2
    ldr w10, [x9]
    ldr w11, [x9, #4]
    stp x10, x11, [sp, #16]
    sub x0, x11, x10
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    ldp x10, x4, [sp, #16]
    ADDR x9, rx_set_bytes
    add x10, x9, x10
    add x4, x9, x4
    mov x1, #0
    mov x2, #0                      // the last character so far
1:  cmp x10, x4
    b.hs 9f
    bl rx_number
    add x2, x2, x11, lsr #1
    mov x3, x2
    tbz x11, #0, 2f
    bl rx_number
    add x2, x2, x11
2:  orr x3, x2, x3, lsl #32
    str x3, [x0, x1, lsl #3]
    add x1, x1, #1
    b 1b
9:  LEAVE 32

// rx_is_in(x0 = character, x1 = number of a set) -> 1 it is in, or 0
.p2align 2
rx_is_in:
    ENTER 16
    ADDR x9, rx_set_begins
    add x9, x9, x1, lsl #2
    ldr w10, [x9]
    ldr w4, [x9, #4]
    ADDR x9, rx_set_bytes
    add x10, x9, x10
    add x4, x9, x4
    mov x2, #0
1:  cmp x10, x4
    b.hs 8f
    bl rx_number
    add x2, x2, x11, lsr #1
    cmp x0, x2
    b.lo 8f
    tbz x11, #0, 2f
    bl rx_number
    add x2, x2, x11
2:  cmp x0, x2
    b.hi 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  LEAVE 16

// rx_of_bytes(x0 = pairs of bytes, x1 = how many) -> the set
.p2align 2
rx_of_bytes:
    ENTER 32
    stp x0, x1, [sp, #16]
    lsl x0, x1, #3
    bl SYM(arena_alloc)
    ldp x9, x1, [sp, #16]
    mov x10, #0
1:  cmp x10, x1
    b.hs 9f
    ldrb w11, [x9], #1
    ldrb w12, [x9], #1
    orr x11, x12, x11, lsl #32
    str x11, [x0, x10, lsl #3]
    add x10, x10, #1
    b 1b
9:  LEAVE 32

// rx_one(x0 = first, x1 = last) -> the set of this one range
.p2align 2
rx_one:
    ENTER 32
    orr x0, x1, x0, lsl #32
    str x0, [sp, #16]
    mov x0, #8
    bl SYM(arena_alloc)
    ldr x9, [sp, #16]
    str x9, [x0]
    mov x1, #1
    LEAVE 32

// rx_ordered(x0 = ranges in any order, x1 = how many) -> the set. They are changed where they lie
.p2align 2
rx_ordered:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x0
    mov x23, x1
    cmp x1, #2
    b.lo 9f
    mov x9, #1
1:  cmp x9, x23
    b.hs 5f
    add x10, x22, x9, lsl #3
    ldur x11, [x10, #-8]
    ldr x12, [x10]
    add x9, x9, #1
    cmp x11, x12
    b.ls 1b
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x24, x0
    mov x2, #1                      // runs of this length are in order
2:  mov x3, #0                      // two of them become one
3:  cmp x3, x23
    b.hs 4f
    mov x9, x3                      // the left one's next
    add x10, x3, x2
    cmp x10, x23
    csel x10, x10, x23, lo          // the right one's next
    mov x4, x10
    add x1, x10, x2
    cmp x1, x23
    csel x1, x1, x23, lo            // its end
31: cmp x3, x1
    b.hs 3b
    cmp x9, x4
    b.hs 33f
    ldr x11, [x22, x9, lsl #3]
    cmp x10, x1
    b.hs 32f
    ldr x12, [x22, x10, lsl #3]
    cmp x11, x12
    b.hi 33f
32: add x9, x9, #1
    b 34f
33: ldr x11, [x22, x10, lsl #3]
    add x10, x10, #1
34: str x11, [x24, x3, lsl #3]
    add x3, x3, #1
    b 31b
4:  mov x9, x22
    mov x22, x24
    mov x24, x9
    lsl x2, x2, #1
    cmp x2, x23
    b.lo 2b
5:  mov x9, #1                      // those that touch become one
    mov x10, #0                     // the last one that is done
6:  cmp x9, x23
    b.hs 8f
    ldr x1, [x22, x9, lsl #3]
    add x9, x9, #1
    ldr x2, [x22, x10, lsl #3]
    lsr x3, x1, #32
    mov w4, w2
    add x4, x4, #1
    cmp x3, x4
    b.hi 7f
    mov w3, w1
    mov w4, w2
    cmp x3, x4
    b.ls 6b
    sub x2, x2, x4
    add x2, x2, x3
    str x2, [x22, x10, lsl #3]
    b 6b
7:  add x10, x10, #1
    str x1, [x22, x10, lsl #3]
    b 6b
8:  add x23, x10, #1
9:  mov x0, x22
    mov x1, x23
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_joined(x0, x1 a set, x2, x3 another) -> what is in one of them
.p2align 2
rx_joined:
    ENTER 48
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    add x0, x1, x3
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    ldp x2, x3, [sp, #16]
    mov x1, #0
1:  cbz x3, 2f
    ldr x9, [x2], #8
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
    sub x3, x3, #1
    b 1b
2:  ldp x2, x3, [sp, #32]
3:  cbz x3, 4f
    ldr x9, [x2], #8
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
    sub x3, x3, #1
    b 3b
4:  bl rx_ordered
    LEAVE 48

// rx_up(x9 = a character) -> x9 the one behind it. rx_down -> the one before it. None is from U+D800 to U+DFFF
.p2align 2
rx_up:
    mov x10, #0xd7ff
    cmp x9, x10
    b.ne 1f
    add x9, x9, #0x800
1:  add x9, x9, #1
    ret
.p2align 2
rx_down:
    mov x10, #0xe000
    cmp x9, x10
    b.ne 1f
    sub x9, x9, #0x800
1:  sub x9, x9, #1
    ret

// rx_between(x9, x11 = two characters) -> x9 the range from the smaller one to the larger one, as the crate makes it
.p2align 2
rx_between:
    cmp x9, x11
    csel x10, x9, x11, ls
    csel x9, x11, x9, ls
    orr x9, x9, x10, lsl #32
    ret

// rx_negated(x0, x1 = a set, x2 = the last character of all) -> what isn't in it
.p2align 2
rx_negated:
    ENTER 48
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    add x0, x1, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    ldp x3, x4, [sp, #16]
    mov x1, #0
    mov x2, #-1                     // the last character of the range before
1:  cbz x4, 4f
    ldr x9, [x3]
    lsr x9, x9, #32
    cmn x2, #1
    b.ne 2f
    cbz x9, 3f
    bl rx_down
    str x9, [x0]
    mov x1, #1
    b 3f
2:  bl rx_down
    mov x11, x9
    mov x9, x2
    bl rx_up
    bl rx_between
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
3:  ldr w2, [x3], #8
    sub x4, x4, #1
    b 1b
4:  ldr x11, [sp, #32]
    cmn x2, #1
    b.ne 5f
    str x11, [x0]
    mov x1, #1
    b 9f
5:  cmp x2, x11
    b.hs 9f
    mov x9, x2
    bl rx_up
    bl rx_between
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
9:  LEAVE 48

// rx_shared(x0, x1 a set, x2, x3 another) -> what is in both
.p2align 2
rx_shared:
    ENTER 48
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    add x0, x1, x3
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x1, #0
    ldp x2, x3, [sp, #16]
    ldp x4, x12, [sp, #32]
1:  cbz x3, 9f
    ldr x9, [x2], #8
    sub x3, x3, #1
2:  cbz x12, 1b
    ldr x10, [x4]
    lsr x11, x9, #32
    lsr x13, x10, #32
    cmp x11, x13
    csel x11, x11, x13, hi          // the later beginning
    mov w13, w9
    mov w14, w10
    cmp x13, x14
    csel x13, x13, x14, lo          // the earlier end
    cmp x11, x13
    b.hi 3f
    orr x11, x13, x11, lsl #32
    str x11, [x0, x1, lsl #3]
    add x1, x1, #1
3:  cmp w9, w10
    b.lo 1b
    add x4, x4, #8
    sub x12, x12, #1
    b 2b
9:  LEAVE 48

// rx_without(x0, x1 a set, x2, x3 another) -> what is in the first and not in the second
.p2align 2
rx_without:
    ENTER 64
    stp x22, x23, [sp, #16]
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    add x0, x1, x3
    add x0, x0, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x1, #0
1:  ldp x2, x3, [sp, #32]
    cbz x3, 9f
    ldr x4, [x2], #8
    sub x3, x3, #1
    stp x2, x3, [sp, #32]
    ldp x22, x23, [sp, #48]
2:  cbz x23, 6f
    ldr x3, [x22], #8
    sub x23, x23, #1
    lsr x9, x4, #32
    cmp w3, w9
    b.lo 2b                         // it ends before
    lsr x2, x3, #32
    cmp w2, w4
    b.hi 6f                         // it begins behind
    cmp w2, w9
    b.ls 3f
    mov x11, x9
    mov x9, x2
    bl rx_down
    bl rx_between
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
3:  cmp w3, w4
    b.hs 1b                         // nothing is left
    mov w9, w3
    bl rx_up
    mov w11, w4
    bl rx_between
    mov x4, x9
    b 2b
6:  str x4, [x0, x1, lsl #3]
    add x1, x1, #1
    b 1b
9:  ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_unfold(): RX_FOLDS
.p2align 2
rx_unfold:
    ENTER 16
    NUMBER w0, (RU_FOLD_PAIRS * 8)
    bl SYM(arena_alloc)
    str x0, [x19, #RX_FOLDS]
    ADDR x10, rx_fold_bytes
    mov x1, #0
    mov x2, #0                      // the character
1:  bl rx_number
    add x2, x2, x11
    bl rx_number
    lsr x9, x11, #1
    neg x3, x9
    sub x3, x3, #1
    tst x11, #1
    csel x9, x9, x3, eq
    add x9, x9, x2
    orr x9, x9, x2, lsl #32
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
    mov x9, #RU_FOLD_PAIRS
    cmp x1, x9
    b.lo 1b
    LEAVE 16

// rx_fold_at(x9 = a character) -> x11 so many pairs are of a character before it. x0..x4 stay
.p2align 2
rx_fold_at:
    ldr x10, [x19, #RX_FOLDS]
    mov x11, #0
    mov x12, #RU_FOLD_PAIRS
1:  cmp x11, x12
    b.hs 9f
    add x13, x11, x12
    lsr x13, x13, #1
    ldr x14, [x10, x13, lsl #3]
    lsr x14, x14, #32
    cmp x14, x9
    b.lo 2f
    mov x12, x13
    b 1b
2:  add x11, x13, #1
    b 1b
9:  ret

// rx_folded(x0, x1 = a set) -> with the other cases of its characters
.p2align 2
rx_folded:
    ENTER 64
    stp x22, x23, [sp, #16]
    stp x0, x1, [sp, #32]
    ldr x9, [x19, #RX_FLAGS]
    tst x9, #RF_U
    b.eq 6f
    ldr x9, [x19, #RX_FOLDS]
    cbnz x9, 1f
    bl rx_unfold
1:  mov x23, #0                     // so many come
    ldp x2, x3, [sp, #32]
2:  cbz x3, 3f
    ldr x4, [x2], #8
    sub x3, x3, #1
    lsr x9, x4, #32
    bl rx_fold_at
    sub x23, x23, x11
    mov w9, w4
    add x9, x9, #1
    bl rx_fold_at
    add x23, x23, x11
    b 2b
3:  cbz x23, 8f
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, #0
    ldp x2, x3, [sp, #32]
4:  cbz x3, 7f
    ldr x4, [x2], #8
    sub x3, x3, #1
    lsr x9, x4, #32
    bl rx_fold_at
5:  mov x9, #RU_FOLD_PAIRS
    cmp x11, x9
    b.hs 4b
    ldr x9, [x10, x11, lsl #3]
    add x11, x11, #1
    lsr x12, x9, #32
    mov w13, w4
    cmp x12, x13
    b.hi 4b
    mov w9, w9
    orr x9, x9, x9, lsl #32
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
    b 5b
6:  lsl x0, x1, #4                  // only ASCII's letters
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, #0
    ldp x2, x3, [sp, #32]
61: cbz x3, 7f
    ldr x4, [x2], #8
    sub x3, x3, #1
    mov x9, #'A'
    mov x10, #32
    bl rx_other_case
    mov x9, #'a'
    mov x10, #-32
    bl rx_other_case
    b 61b
7:  mov x3, x1
    mov x2, x22
    ldp x0, x1, [sp, #32]
    bl rx_joined
    b 9f
8:  ldp x0, x1, [sp, #32]
9:  ldp x22, x23, [sp, #16]
    LEAVE 64
.p2align 2
rx_other_case:                      // of x4's letters from x9 on: as many further as x10 says, behind x0, x1
    add x11, x9, #25
    lsr x12, x4, #32
    cmp x12, x9
    csel x12, x12, x9, hi
    mov w13, w4
    cmp x13, x11
    csel x13, x13, x11, lo
    cmp x12, x13
    b.hi 9f
    add x12, x12, x10
    add x13, x13, x10
    orr x13, x13, x12, lsl #32
    str x13, [x0, x1, lsl #3]
    add x1, x1, #1
9:  ret

// ============================================================================ \p{..}
// rx_plain(x0 = a name, x1 = its length) -> x0, x1 as the crate looks it up: without its `is`, spaces, hyphens, underscores and capitals
.p2align 2
rx_plain:
    ENTER 32
    stp x0, x1, [sp, #16]
    add x0, x1, #4
    bl SYM(arena_alloc)
    ldp x3, x4, [sp, #16]
    mov x2, #0                      // 1 it began with `is`
    mov x1, #0
    cmp x4, #2
    b.lo 1f
    ldrb w9, [x3]
    ldrb w10, [x3, #1]
    orr w9, w9, #0x20
    orr w10, w10, #0x20
    cmp w9, #'i'
    b.ne 1f
    cmp w10, #'s'
    b.ne 1f
    mov x2, #1
    add x3, x3, #2
    sub x4, x4, #2
1:  cbz x4, 2f
    ldrb w9, [x3], #1
    sub x4, x4, #1
    cmp w9, #' '
    b.eq 1b
    cmp w9, #'_'
    b.eq 1b
    cmp w9, #'-'
    b.eq 1b
    cmp w9, #0x80
    b.hs 1b
    sub w10, w9, #'A'
    add w11, w9, #32
    cmp w10, #25
    csel w9, w11, w9, ls
    strb w9, [x0, x1]
    add x1, x1, #1
    b 1b
2:  cbz x2, 9f
    cmp x1, #1
    b.ne 9f
    ldrb w9, [x0]
    cmp w9, #'c'
    b.ne 9f
    strb w9, [x0, #2]
    mov w9, #'i'
    strb w9, [x0]
    mov w9, #'s'
    strb w9, [x0, #1]
    mov x1, #3
9:  LEAVE 32

// rx_look_up(x0 = kind of name, x1, x2 = a plain name) -> x0 what it stands for, or -1
.p2align 2
rx_look_up:
    ADDR x9, rx_name_begins
    add x9, x9, x0, lsl #2
    ldr w3, [x9]
    ldr w4, [x9, #4]
    ADDR x9, rx_names
    add x3, x9, x3
    add x4, x9, x4
1:  cmp x3, x4
    b.hs 8f
    ldrb w9, [x3]
    cmp x9, x2
    b.ne 3f
    mov x10, #0
2:  cmp x10, x2
    b.hs 7f
    add x11, x3, x10
    ldrb w11, [x11, #3]
    ldrb w12, [x1, x10]
    add x10, x10, #1
    cmp w11, w12
    b.eq 2b
3:  add x3, x3, x9
    add x3, x3, #3
    b 1b
7:  ldrb w0, [x3, #1]
    ldrb w9, [x3, #2]
    orr w0, w0, w9, lsl #8
    ret
8:  mov x0, #-1
    ret

// rx_property_set(x0 = a node K_PROPERTY) -> the set
.p2align 2
rx_property_set:
    ENTER 64
    stp x22, x23, [sp, #16]
    // [sp, #32] a set so far  [sp, #48] an age's number
    mov x22, x0
    ldr x0, [x22, #N_A]
    ldr x1, [x22, #N_C]
    bl rx_plain
    mov x2, x1
    mov x1, x0
    ldr x9, [x22, #N_B]
    cbnz x9, 1f
    mov x0, #0
    bl rx_look_up
    tbnz x0, #63, 7f
    b 2f
1:  mov x0, #RU_PROPERTIES
    bl rx_look_up
    tbnz x0, #63, 7f
    mov x9, #RU_NO_VALUE
    cmp x0, x9
    b.eq 8f
    mov x23, x0
    ldr x0, [x22, #N_B]
    ldr x1, [x22, #N_D]
    bl rx_plain
    mov x2, x1
    mov x1, x0
    mov x0, x23
    bl rx_look_up
    tbnz x0, #63, 8f
2:  mov x9, #RU_NO_PROPERTY
    cmp x0, x9
    b.eq 7f
    mov x9, #RU_NO_VALUE
    cmp x0, x9
    b.eq 8f
    tbz x0, #15, 5f                 // RU_AGE
    and x0, x0, #0x7fff             // all characters that were there at that age
    str x0, [sp, #48]
    stp xzr, xzr, [sp, #32]
    mov x23, #0
3:  mov x0, x23
    bl rx_set
    ldp x2, x3, [sp, #32]
    bl rx_joined
    stp x0, x1, [sp, #32]
    add x23, x23, #1
    ldr x9, [sp, #48]
    cmp x23, x9
    b.ls 3b
    b 9f
5:  bl rx_set
    b 9f
7:  ldr x0, [x22, #N_SPAN]
    FAULT rx_no_property
8:  ldr x0, [x22, #N_SPAN]
    FAULT rx_no_value
9:  ldp x22, x23, [sp, #16]
    LEAVE 64

// ============================================================================ classes as sets
// rx_byte_of(x0 = a literal's node) -> x0 its byte, without Unicode
.p2align 2
rx_byte_of:
    mov x9, x0
    ldr x0, [x9, #N_A]
    cmp x0, #0x80
    b.hs 1f
    ret
1:  ldr x0, [x9, #N_SPAN]
    ldr x10, [x9, #N_B]
    cbnz x10, 2f
    FAULT rx_no_unicode
2:  FAULT rx_no_utf8

// rx_finished(x0, x1 = a set, x2 = 1 negated, x3 = its place) -> the set, with other cases under (?i), and negated. rx_turned: only negated
.p2align 2
rx_finished:
    ldr x9, [x19, #RX_FLAGS]
    tst x9, #RF_I
    b.eq rx_turned
.p2align 2
rx_finished_cases:
    ENTER 32
    stp x2, x3, [sp, #16]
    bl rx_folded
    ldp x2, x3, [sp, #16]
    bl rx_turned
    LEAVE 32
.p2align 2
rx_turned:
    ENTER 32
    str x3, [sp, #16]
    cbz x2, 1f
    ldr x9, [x19, #RX_FLAGS]
    mov x10, #0xff
    NUMBER w2, 0x10ffff
    tst x9, #RF_U
    csel x2, x2, x10, ne
    bl rx_negated
1:  ldr x9, [x19, #RX_FLAGS]
    tst x9, #RF_U
    b.ne 9f
    cbz x1, 9f
    add x9, x0, x1, lsl #3
    ldur w9, [x9, #-8]
    cmp w9, #0x80
    b.lo 9f
    ldr x0, [sp, #16]
    FAULT rx_no_utf8
9:  LEAVE 32

// rx_ranges_of(x0 = the node of a class or of a part of one) -> the set
.p2align 2
rx_ranges_of:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x0
    ldr w9, [x22, #N_KIND]
    cmp w9, #K_LITERAL
    b.ne 1f
    ldr x0, [x22, #N_A]
    ldr x10, [x19, #RX_FLAGS]
    tst x10, #RF_U
    b.ne 11f
    mov x0, x22
    bl rx_byte_of
11: mov x1, x0
    bl rx_one
    b 99f
1:  cmp w9, #K_RANGE
    b.ne 2f
    ldp x0, x9, [x22, #N_A]
    ldr x10, [x19, #RX_FLAGS]
    tst x10, #RF_U
    b.eq 12f
    ldr x0, [x0, #N_A]
    ldr x1, [x9, #N_A]
    bl rx_one
    b 99f
12: bl rx_byte_of
    mov x23, x0
    ldr x0, [x22, #N_B]
    bl rx_byte_of
    mov x1, x0
    mov x0, x23
    bl rx_one
    b 99f
2:  cmp w9, #K_ASCII
    b.ne 3f
    ldp x0, x1, [x22, #N_A]
    bl rx_of_bytes
    b 97f
3:  cmp w9, #K_NAMED
    b.ne 5f
    ldr x9, [x22, #N_A]
    ldr x10, [x19, #RX_FLAGS]
    tst x10, #RF_U
    b.eq 31f
    mov x0, #RU_DIGIT
    cbz x9, 4f
    mov x0, #RU_SPACE
    cmp x9, #1
    b.eq 4f
    mov x0, #RU_WORD
4:  bl rx_set
    b 98f
31: ADDR x0, rx_of_digit
    mov x1, #1
    cbz x9, 32f
    ADDR x0, rx_of_space
    mov x1, #2
    cmp x9, #1
    b.eq 32f
    ADDR x0, rx_of_word
    mov x1, #4
32: bl rx_of_bytes
    b 98f
5:  cmp w9, #K_PROPERTY
    b.ne 6f
    ldr x10, [x19, #RX_FLAGS]
    tst x10, #RF_U
    b.ne 51f
    ldr x0, [x22, #N_SPAN]
    FAULT rx_no_unicode
51: mov x0, x22
    bl rx_property_set
    b 97f
6:  cmp w9, #K_CLASS
    b.ne 7f
    ldr x0, [x22, #N_A]
    bl rx_ranges_of
    b 97f
7:  cmp w9, #K_UNION
    b.ne 8f
    ldr x0, [x22, #N_B]             // the sets of its parts first
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0
    str x0, [sp, #40]
    str xzr, [sp, #48]              // so many ranges
    ldr x24, [x22, #N_A]
71: mov x0, x24
    bl rx_ranges_of
    stp x0, x1, [x23], #16
    ldr x9, [sp, #48]
    add x9, x9, x1
    str x9, [sp, #48]
    ldr x24, [x24, #N_LINK]
    cbnz x24, 71b
    lsl x0, x9, #3
    bl SYM(arena_alloc)
    ldr x2, [sp, #40]
    mov x1, #0
72: cmp x2, x23
    b.hs 74f
    ldp x3, x4, [x2], #16
73: cbz x4, 72b
    ldr x9, [x3], #8
    str x9, [x0, x1, lsl #3]
    add x1, x1, #1
    sub x4, x4, #1
    b 73b
74: bl rx_ordered
    b 99f
8:  mov x0, #0
    mov x1, #0
    cmp w9, #K_ACTION
    b.ne 99f
    ldr x0, [x22, #N_A]
    bl rx_ranges_of
    stp x0, x1, [sp, #40]
    ldr x0, [x22, #N_B]
    bl rx_ranges_of
    mov x23, x0
    mov x24, x1
    ldr x9, [x19, #RX_FLAGS]
    tst x9, #RF_I
    b.eq 81f
    bl rx_folded
    mov x23, x0
    mov x24, x1
    ldp x0, x1, [sp, #40]
    bl rx_folded
    stp x0, x1, [sp, #40]
81: ldr x9, [x22, #N_C]
    ldp x0, x1, [sp, #40]
    mov x2, x23
    mov x3, x24
    cbnz x9, 82f
    bl rx_shared
    b 99f
82: cmp x9, #1
    b.ne 83f
    bl rx_without
    b 99f
83: bl rx_shared                    // in one of them, and not in both
    ldp x2, x3, [sp, #40]
    stp x0, x1, [sp, #40]
    mov x0, x2
    mov x1, x3
    mov x2, x23
    mov x3, x24
    bl rx_joined
    ldp x2, x3, [sp, #40]
    bl rx_without
    b 99f
97: ldr w2, [x22, #N_NOT]
    ldr x3, [x22, #N_SPAN]
    bl rx_finished
    b 99f
98: ldr w2, [x22, #N_NOT]
    ldr x3, [x22, #N_SPAN]
    bl rx_turned
99: ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// ============================================================================ forms
// rx_utf8(x0 = a character) -> x0 its bytes, the first one lowest, x1 how many. x3 and x4 stay
.p2align 2
rx_utf8:
    mov x1, #1
    cmp x0, #0x80
    b.lo 9f
    mov x1, #2
    mov x9, #0xc0
    cmp x0, #0x800
    b.lo 1f
    mov x1, #3
    mov x9, #0xe0
    lsr x10, x0, #16
    cbz x10, 1f
    mov x1, #4
    mov x9, #0xf0
1:  mov x10, x1                     // from its last byte on
    mov x2, #0
2:  and x11, x0, #0x3f
    orr x11, x11, #0x80
    lsl x2, x2, #8
    orr x2, x2, x11
    lsr x0, x0, #6
    sub x10, x10, #1
    cmp x10, #1
    b.hi 2b
    orr x0, x0, x9
    orr x0, x0, x2, lsl #8
9:  ret

// rx_form(x0 = FK_*) -> x0 an empty form of that kind
.p2align 2
rx_form:
    ENTER 32
    str x0, [sp, #16]
    mov x0, #F_SIZE
    bl SYM(arena_alloc)
    ldr x9, [sp, #16]
    str w9, [x0, #F_KIND]
    LEAVE 32
.p2align 2
rx_empty:
    mov x0, #FK_EMPTY
    b rx_form

// rx_literal(x0 = bytes, x1 = how many) -> x0 the form
.p2align 2
rx_literal:
    ENTER 32
    stp x0, x1, [sp, #16]
    mov x0, #FK_LITERAL
    bl rx_form
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #F_PTR]
    stp x10, x10, [x0, #F_LEAST]
    mov w9, #(FF_LITERAL | FF_LITERALS)
    str w9, [x0, #F_FLAGS]
    LEAVE 32

// rx_char_form(x0 = a character) -> x0 the form
.p2align 2
rx_char_form:
    ENTER 32
    bl rx_utf8
    stp x0, x1, [sp, #16]
    mov x0, #8
    bl SYM(arena_alloc)
    ldp x9, x1, [sp, #16]
    str x9, [x0]
    bl rx_literal
    LEAVE 32

// rx_class_form(x0, x1 = a set, x2 = 1 of characters, 0 of bytes) -> x0 the form
.p2align 2
rx_class_form:
    ENTER 48
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    cbnz x1, 1f
    mov x0, #FK_CLASS               // never
    bl rx_form
    mov x9, #-1
    stp x9, x9, [x0, #F_LEAST]
    b 9f
1:  cmp x1, #1
    b.ne 2f
    ldr x9, [x0]
    lsr x0, x9, #32
    cmp w0, w9
    b.ne 2f
    bl rx_char_form                 // of one byte, where it is of bytes
    b 9f
2:  mov x0, #FK_CLASS
    bl rx_form
    ldp x3, x4, [sp, #16]
    stp x3, x4, [x0, #F_PTR]
    mov x9, #1
    stp x9, x9, [x0, #F_LEAST]
    ldr x9, [sp, #32]
    cbz x9, 9f
    mov w9, #FF_UNICODE
    str w9, [x0, #F_FLAGS]
    str x0, [sp, #16]
    ldr x0, [x3]
    lsr x0, x0, #32
    bl rx_utf8
    ldr x9, [sp, #16]
    str x1, [x9, #F_LEAST]
    add x10, x3, x4, lsl #3
    ldur w0, [x10, #-8]
    bl rx_utf8
    ldr x0, [sp, #16]
    str x1, [x0, #F_MOST]
9:  LEAVE 48

// rx_look_form(x0 = LK_*) -> x0 the form
.p2align 2
rx_look_form:
    ENTER 32
    str x0, [sp, #16]
    mov x0, #FK_LOOK
    bl rx_form
    ldr x9, [sp, #16]
    stp w9, w9, [x0, #F_LOOKS]
    str w9, [x0, #F_LAST]
    LEAVE 32

// rx_repeat_form(x0 = at least, x1 = at most or -1, x2 = greedy, x3 = a form) -> x0 the form
.p2align 2
rx_repeat_form:
    ENTER 48
    ldr x9, [x3, #F_MOST]
    cbnz x9, 1f
    cmp x0, #1                      // what is empty needn't be repeated
    cset x0, hs
    cmp x1, #1
    cset x1, hs
1:  cbnz x1, 2f
    bl rx_empty
    b 9f
2:  cmp x0, #1
    b.ne 3f
    cmp x1, #1
    b.ne 3f
    mov x0, x3
    b 9f
3:  stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    mov x0, #FK_REPEAT
    bl rx_form
    ldp x1, x2, [sp, #16]           // at least and at most
    ldp x3, x4, [sp, #32]           // greedy, and what is repeated
    str x4, [x0, #F_PTR]
    stp x1, x2, [x0, #F_MIN]
    ldr w9, [x4, #F_FLAGS]
    and w9, w9, #FF_CAPTURES
    mov w10, #FF_GREEDY
    cmp x3, #0
    csel w10, w10, wzr, ne
    orr w9, w9, w10
    str w9, [x0, #F_FLAGS]
    ldr w9, [x4, #F_LOOKS]
    str w9, [x0, #F_LOOKS]
    cbz x1, 4f
    ldp w9, w10, [x4, #F_FIRST]
    stp w9, w10, [x0, #F_FIRST]
4:  mov x12, #FF_MUCH
    ldr x9, [x4, #F_LEAST]          // the fewest
    tbnz x9, #63, 5f
    cbz x1, 45f
    udiv x10, x12, x1
    cmp x9, x10
    csel x9, x9, x12, ls
    b.hi 5f
45: mul x9, x9, x1
5:  str x9, [x0, #F_LEAST]
    mov x9, #-1                     // and the most
    tbnz x2, #63, 6f
    ldr x9, [x4, #F_MOST]
    tbnz x9, #63, 6f
    udiv x10, x12, x2
    cmp x9, x10
    b.hi 55f
    mul x9, x9, x2
    b 6f
55: mov x9, #-1
6:  str x9, [x0, #F_MOST]
9:  LEAVE 48

// rx_row_facts(x0 = a form FK_ROW): what is known of it. rx_choice_facts: of FK_CHOICE. Both leave x0
.p2align 2
rx_row_facts:
    ldp x9, x10, [x0, #F_PTR]
    mov x1, #0                      // the fewest bytes
    mov x2, #0                      // the most
    mov w3, #0                      // looks
    mov w4, #0                      // captures
    mov w11, #(FF_LITERAL | FF_LITERALS)
1:  ldr x12, [x9], #8
    ldr w13, [x12, #F_FLAGS]
    and w14, w13, #FF_CAPTURES
    orr w4, w4, w14
    and w11, w11, w13
    ldr w14, [x12, #F_LOOKS]
    orr w3, w3, w14
    ldp x13, x14, [x12, #F_LEAST]
    tbnz x1, #63, 2f
    tbnz x13, #63, 15f
    add x1, x1, x13
    tbz x1, #63, 2f
    mov x1, #FF_MUCH
    b 2f
15: mov x1, #-1
2:  tbnz x2, #63, 3f
    tbnz x14, #63, 25f
    add x2, x2, x14
    tbz x2, #63, 3f
25: mov x2, #-1
3:  sub x10, x10, #1
    cbnz x10, 1b
    orr w4, w4, w11
    str w4, [x0, #F_FLAGS]
    stp x1, x2, [x0, #F_LEAST]
    str w3, [x0, #F_LOOKS]
    ldp x9, x10, [x0, #F_PTR]       // what holds at the beginning: up to the first one that takes something
    add x10, x9, x10, lsl #3
    mov x11, x9
    mov w1, #0
4:  cmp x11, x10
    b.hs 5f
    ldr x12, [x11], #8
    ldr w13, [x12, #F_FIRST]
    orr w1, w1, w13
    ldr x13, [x12, #F_MOST]
    cbz x13, 4b
5:  mov w2, #0
6:  cmp x10, x9
    b.ls 7f
    ldr x12, [x10, #-8]!
    ldr w13, [x12, #F_LAST]
    orr w2, w2, w13
    ldr x13, [x12, #F_MOST]
    cbz x13, 6b
7:  stp w1, w2, [x0, #F_FIRST]
    ret
.p2align 2
rx_choice_facts:
    ldp x9, x10, [x0, #F_PTR]
    mov x1, #FF_MUCH
    mov x2, #0
    mov w3, #0
    mov w4, #0
    mov w11, #FF_LITERAL
    mov w5, #-1                     // looks at the beginning of all
    mov w6, #-1                     // and at the end
1:  ldr x12, [x9], #8
    ldr w13, [x12, #F_FLAGS]
    and w14, w13, #FF_CAPTURES
    orr w4, w4, w14
    and w11, w11, w13
    ldr w14, [x12, #F_LOOKS]
    orr w3, w3, w14
    ldp w13, w14, [x12, #F_FIRST]
    and w5, w5, w13
    and w6, w6, w14
    ldp x13, x14, [x12, #F_LEAST]
    tbnz x1, #63, 2f
    cmp x13, x1
    csel x1, x13, x1, lt            // -1 stays
2:  tbnz x2, #63, 3f
    cmp x14, x2
    csel x2, x14, x2, hi            // and here, too
3:  sub x10, x10, #1
    cbnz x10, 1b
    orr w4, w4, w11, lsl #1         // FF_LITERALS if each is a literal
    str w4, [x0, #F_FLAGS]
    stp x1, x2, [x0, #F_LEAST]
    str w3, [x0, #F_LOOKS]
    stp w5, w6, [x0, #F_FIRST]
    ret

// rx_flat(x0 = forms, x1 = how many, x2 = FK_ROW or FK_CHOICE) -> x0, x1 the same, with what those of that kind hold in their place
.p2align 2
rx_flat:
    ENTER 48
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    mov x3, #0
    mov x9, x0
    mov x10, x1
1:  cbz x10, 2f
    ldr x11, [x9], #8
    sub x10, x10, #1
    ldr w12, [x11, #F_KIND]
    ldr x13, [x11, #F_N]
    cmp w12, w2
    mov x14, #1
    csel x13, x13, x14, eq
    add x3, x3, x13
    b 1b
2:  lsl x0, x3, #3
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #16]
    ldr x2, [sp, #32]
    mov x1, #0
3:  cbz x10, 9f
    ldr x11, [x9], #8
    sub x10, x10, #1
    ldr w12, [x11, #F_KIND]
    cmp w12, w2
    b.eq 4f
    str x11, [x0, x1, lsl #3]
    add x1, x1, #1
    b 3b
4:  ldp x3, x4, [x11, #F_PTR]
5:  cbz x4, 3b
    ldr x11, [x3], #8
    sub x4, x4, #1
    str x11, [x0, x1, lsl #3]
    add x1, x1, #1
    b 5b
9:  LEAVE 48

// rx_row_form(x0 = forms, x1 = how many) -> x0 one form of them, one behind the other: literals that touch become one, what is empty goes
.p2align 2
rx_row_form:
    ENTER 80
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the literals' bytes that aren't a form yet  [sp, #48] how many  [sp, #56] the forms' end  [sp, #64] those that are made
    mov x2, #FK_ROW
    bl rx_flat
    mov x22, x0
    add x9, x0, x1, lsl #3
    str x9, [sp, #56]
    lsl x0, x1, #3
    bl SYM(arena_alloc)
    mov x23, x0
    str x0, [sp, #64]
    mov x0, #0
    ldr x10, [sp, #56]
    mov x9, x22
1:  cmp x9, x10
    b.hs 2f
    ldr x11, [x9], #8
    ldr w12, [x11, #F_KIND]
    cmp w12, #FK_LITERAL
    b.ne 1b
    ldr x12, [x11, #F_N]
    add x0, x0, x12
    b 1b
2:  bl SYM(arena_alloc)
    stp x0, xzr, [sp, #40]
3:  ldr x9, [sp, #56]
    cmp x22, x9
    b.hs 6f
    ldr x24, [x22], #8
    ldr w9, [x24, #F_KIND]
    cbz w9, 3b                      // FK_EMPTY
    cmp w9, #FK_LITERAL
    b.ne 5f
    ldp x1, x2, [x24, #F_PTR]
    ldp x3, x4, [sp, #40]
4:  cbz x2, 45f
    ldrb w9, [x1], #1
    strb w9, [x3, x4]
    add x4, x4, #1
    sub x2, x2, #1
    b 4b
45: str x4, [sp, #48]
    b 3b
5:  ldp x0, x1, [sp, #40]           // the bytes so far as a form
    cbz x1, 55f
    add x9, x0, x1
    stp x9, xzr, [sp, #40]
    bl rx_literal
    str x0, [x23], #8
55: str x24, [x23], #8
    b 3b
6:  ldp x0, x1, [sp, #40]
    cbz x1, 65f
    bl rx_literal
    str x0, [x23], #8
65: ldr x22, [sp, #64]
    sub x23, x23, x22
    cbnz x23, 61f
    bl rx_empty
    b 9f
61: ldr x0, [x22]
    cmp x23, #8
    b.eq 9f
    mov x0, #FK_ROW
    bl rx_form
    lsr x23, x23, #3
    stp x22, x23, [x0, #F_PTR]
    bl rx_row_facts
    b 9f
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 80

// rx_same(x0, x1 = two forms) -> 1 if they are the same, with all that they hold
.p2align 2
rx_same:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    cmp x0, x1
    b.eq 8f
    ldr w9, [x0, #F_KIND]
    ldr w10, [x1, #F_KIND]
    cmp w9, w10
    b.ne 7f
    cbz w9, 8f                      // FK_EMPTY
    ldp x22, x24, [x0, #F_PTR]
    ldp x23, x4, [x1, #F_PTR]
    cmp w9, #FK_LITERAL
    b.ne 2f
    cmp x24, x4
    b.ne 7f
1:  cbz x24, 8f
    sub x24, x24, #1
    ldrb w9, [x22, x24]
    ldrb w10, [x23, x24]
    cmp w9, w10
    b.eq 1b
    b 7f
2:  cmp w9, #FK_CLASS
    b.ne 4f
    cmp x24, x4
    b.ne 7f
    ldr w9, [x0, #F_FLAGS]
    ldr w10, [x1, #F_FLAGS]
    cmp w9, w10
    b.ne 7f
3:  cbz x24, 8f
    sub x24, x24, #1
    ldr x9, [x22, x24, lsl #3]
    ldr x10, [x23, x24, lsl #3]
    cmp x9, x10
    b.eq 3b
    b 7f
4:  cmp w9, #FK_LOOK
    b.ne 5f
    ldr w9, [x0, #F_LOOKS]
    ldr w10, [x1, #F_LOOKS]
    cmp w9, w10
    b.eq 8f
    b 7f
5:  cmp w9, #FK_CAPTURE
    b.hi 6f
    ldp x9, x10, [x0, #F_MIN]       // 0 of a captured one
    ldp x11, x12, [x1, #F_MIN]
    cmp x9, x11
    b.ne 7f
    cmp x10, x12
    b.ne 7f
    ldr w9, [x0, #F_NUMBER]
    ldr w10, [x1, #F_NUMBER]
    cmp w9, w10
    b.ne 7f
    ldr w9, [x0, #F_FLAGS]
    ldr w10, [x1, #F_FLAGS]
    eor w9, w9, w10
    tst w9, #FF_GREEDY
    b.ne 7f
    mov x0, x22
    mov x1, x23
    bl rx_same
    b 9f
6:  cmp x24, x4
    b.ne 7f
61: cbz x24, 8f
    sub x24, x24, #1
    ldr x0, [x22, x24, lsl #3]
    ldr x1, [x23, x24, lsl #3]
    bl rx_same
    cbnz x0, 61b
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_merged(x0 = forms, x1 = how many) -> x0, x1 the set of all if they are single characters or classes, and x2 1; else x2 0
.p2align 2
rx_merged:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x0
    add x23, x0, x1, lsl #3
    mov x24, #0                     // ranges
    ldr x9, [x0]
    ldr w3, [x9, #F_KIND]           // all are of one kind
    mov x4, x22
1:  ldr x12, [x4], #8
    ldr w9, [x12, #F_KIND]
    cmp w9, w3
    b.ne 8f
    ldp x2, x13, [x12, #F_PTR]
    cmp w9, #FK_CLASS
    b.eq 2f
    cmp w9, #FK_LITERAL
    b.ne 8f
    bl rx_decode
    cmp x1, x13
    b.ne 8f
    mov x13, #1
2:  add x24, x24, x13
    cmp x4, x23
    b.lo 1b
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x3, x0
    mov x24, #0
4:  ldr x12, [x22], #8
    ldr w9, [x12, #F_KIND]
    ldp x2, x13, [x12, #F_PTR]
    cmp w9, #FK_CLASS
    b.eq 5f
    bl rx_decode
    orr x9, x0, x0, lsl #32
    str x9, [x3, x24, lsl #3]
    add x24, x24, #1
    b 6f
5:  cbz x13, 6f
    ldr x9, [x2], #8
    sub x13, x13, #1
    str x9, [x3, x24, lsl #3]
    add x24, x24, #1
    b 5b
6:  cmp x22, x23
    b.lo 4b
    mov x0, x3
    mov x1, x24
    bl rx_ordered
    mov x2, #1
    b 9f
8:  mov x2, #0
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_lifted(x0 = forms, x1 = how many) -> x0 rows that begin alike, with what they share before the choice; or 0
.p2align 2
rx_lifted:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the first row's forms  [sp, #48] how many of them the others share  [sp, #56] one of the others
    mov x22, x0
    mov x23, x1
    mov x9, #0
1:  ldr x10, [x22, x9, lsl #3]
    ldr w10, [x10, #F_KIND]
    cmp w10, #FK_ROW
    b.ne 8f
    add x9, x9, #1
    cmp x9, x23
    b.lo 1b
    ldr x9, [x22]
    ldp x9, x10, [x9, #F_PTR]
    stp x9, x10, [sp, #40]
    mov x9, #1
2:  cmp x9, x23
    b.hs 4f
    str x9, [sp, #56]
    mov x24, #0                     // so many are the same
3:  ldr x9, [sp, #56]
    ldr x9, [x22, x9, lsl #3]
    ldp x1, x2, [x9, #F_PTR]
    ldp x0, x3, [sp, #40]
    cmp x24, x2
    b.hs 35f
    cmp x24, x3
    b.hs 35f
    ldr x0, [x0, x24, lsl #3]
    ldr x1, [x1, x24, lsl #3]
    bl rx_same
    cbz x0, 35f
    add x24, x24, #1
    b 3b
35: str x24, [sp, #48]
    ldr x9, [sp, #56]
    add x9, x9, #1
    b 2b
4:  ldr x9, [sp, #48]
    cbz x9, 8f
    lsl x0, x23, #3                 // what is left of each
    bl SYM(arena_alloc)
    str x0, [sp, #56]
    mov x24, #0
5:  ldr x9, [x22, x24, lsl #3]
    ldp x0, x1, [x9, #F_PTR]
    ldr x10, [sp, #48]
    add x0, x0, x10, lsl #3
    sub x1, x1, x10
    bl rx_row_form
    ldr x9, [sp, #56]
    str x0, [x9, x24, lsl #3]
    add x24, x24, #1
    cmp x24, x23
    b.lo 5b
    ldr x0, [sp, #56]
    mov x1, x23
    bl rx_choice_form
    mov x24, x0
    ldr x0, [sp, #48]
    add x0, x0, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #40]
    mov x11, #0
6:  ldr x12, [x9, x11, lsl #3]
    str x12, [x0, x11, lsl #3]
    add x11, x11, #1
    cmp x11, x10
    b.lo 6b
    str x24, [x0, x11, lsl #3]
    add x1, x11, #1
    bl rx_row_form
    b 9f
8:  mov x0, #0
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_choice_form(x0 = forms, x1 = how many) -> x0 one form: one of them
.p2align 2
rx_choice_form:
    ENTER 32
    mov x2, #FK_CHOICE
    bl rx_flat
    stp x0, x1, [sp, #16]
    cmp x1, #1
    b.hi 1f
    ldr x0, [x0]
    b.eq 9f
    mov x1, #0
    mov x2, #0
    bl rx_class_form
    b 9f
1:  bl rx_merged
    cbz x2, 2f
    bl rx_class_form                // x2 is 1
    b 9f
2:  ldp x0, x1, [sp, #16]
    bl rx_lifted
    cbnz x0, 9f
    mov x0, #FK_CHOICE
    bl rx_form
    ldp x9, x10, [sp, #16]
    stp x9, x10, [x0, #F_PTR]
    bl rx_choice_facts
9:  LEAVE 32

// rx_set_flags(x0 = flags): those that it names, the others stay
.p2align 2
rx_set_flags:
    ldr x9, [x19, #RX_FLAGS]
    lsr x10, x0, #8
    bic x9, x9, x10
    and x11, x0, x10
    orr x9, x9, x11
    str x9, [x19, #RX_FLAGS]
    ret

// rx_form_of(x0 = node) -> x0 its form
.p2align 2
rx_form_of:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x0
    ldr w9, [x22, #N_KIND]
    ldr x10, [x19, #RX_FLAGS]
    cmp w9, #K_FLAGS
    b.hi 2f
    b.lo 1f
    ldr x0, [x22, #N_A]
    bl rx_set_flags
1:  bl rx_empty
    b 99f
2:  cmp w9, #K_LITERAL
    b.ne 3f
    ldr x0, [x22, #N_A]
    tbnz x10, #4, 21f               // RF_U
    cmp x0, #0x80
    b.lo 21f
    ldr x11, [x22, #N_B]
    cbnz x11, 85f
    bl rx_char_form                 // without Unicode it has no other case
    b 99f
21: tbnz x10, #0, 22f               // RF_I
    bl rx_char_form
    b 99f
22: mov x1, x0
    bl rx_one
    bl rx_folded
    b 9f
3:  cmp w9, #K_DOT
    b.ne 4f
    tbz x10, #4, 85f
    mov x0, #64
    bl SYM(arena_alloc)
    ldr x10, [x19, #RX_FLAGS]
    NUMBER w9, 0x10ffff
    mov x1, #1
    str x9, [x0]
    tbnz x10, #2, 31f               // RF_S
    mov x11, #9
    str x11, [x0]
    mov x2, #11
    orr x2, x9, x2, lsl #32
    str x2, [x0, #8]
    mov x1, #2
    tbz x10, #5, 31f                // RF_R
    mov x3, #12
    mov x2, #11
    orr x2, x3, x2, lsl #32
    str x2, [x0, #8]
    mov x2, #14
    orr x2, x9, x2, lsl #32
    str x2, [x0, #16]
    mov x1, #3
31: mov x2, #1
    bl rx_class_form
    b 99f
4:  cmp w9, #K_ANCHOR
    b.ne 5f
    ldr x9, [x22, #N_A]
    cmp x9, #AN_EDGE
    b.hs 43f
    and x11, x9, #1                 // an end
    cmp x9, #AN_TEXT_START
    b.hs 41f
    tbz x10, #1, 41f                // RF_M
    mov x0, #LK_LF_START
    mov x12, #LK_CRLF_START
    tst x10, #RF_R
    csel x0, x12, x0, ne
    b 42f
41: mov x0, #LK_TEXT_START
42: lsl x0, x0, x11
    b 44f
43: sub x9, x9, #AN_EDGE
    mov x11, #LK_ASCII
    mov x12, #LK_EDGE
    tst x10, #RF_U
    csel x11, x12, x11, ne
    add x9, x9, x11
    mov x0, #1
    lsl x0, x0, x9
44: bl rx_look_form
    b 99f
5:  cmp w9, #K_REPEAT
    b.ne 6f
    ldr x0, [x22, #N_A]
    bl rx_form_of
    mov x3, x0
    ldr w2, [x22, #N_NOT]
    ldr x10, [x19, #RX_FLAGS]
    ubfx x10, x10, #3, #1           // RF_SWAP
    eor x2, x2, x10
    ldp x0, x1, [x22, #N_B]
    bl rx_repeat_form
    b 99f
6:  cmp w9, #K_GROUP
    b.ne 7f
    str x10, [sp, #40]
    ldr x0, [x22, #N_B]
    bl rx_set_flags
    ldr x23, [x19, #RX_GROUPS]
    add x23, x23, #1
    str x23, [x19, #RX_GROUPS]
    ldr x0, [x22, #N_A]
    bl rx_form_of
    ldr x10, [sp, #40]
    str x10, [x19, #RX_FLAGS]
    ldr w9, [x22, #N_NOT]
    cbz w9, 99f
    mov x24, x0
    mov x0, #FK_CAPTURE
    bl rx_form
    str x24, [x0, #F_PTR]
    str w23, [x0, #F_NUMBER]
    mov w9, #FF_CAPTURES
    str w9, [x0, #F_FLAGS]
    ldp x9, x10, [x24, #F_LEAST]
    stp x9, x10, [x0, #F_LEAST]
    ldp w9, w10, [x24, #F_LOOKS]
    stp w9, w10, [x0, #F_LOOKS]
    ldr w9, [x24, #F_LAST]
    str w9, [x0, #F_LAST]
    b 99f
7:  cmp w9, #K_ROW
    b.lo 8f
    ldp x23, x0, [x22, #N_A]
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #40]
    mov x24, #0
71: mov x0, x23
    bl rx_form_of
    ldr x9, [sp, #40]
    str x0, [x9, x24, lsl #3]
    add x24, x24, #1
    ldr x23, [x23, #N_LINK]
    cbnz x23, 71b
    ldr x0, [sp, #40]
    mov x1, x24
    ldr w9, [x22, #N_KIND]
    cmp w9, #K_ROW
    b.ne 72f
    bl rx_row_form
    b 99f
72: bl rx_choice_form
    b 99f
8:  mov x0, x22                     // a class of some kind
    bl rx_ranges_of
9:  ldr x2, [x19, #RX_FLAGS]
    ubfx x2, x2, #4, #1             // RF_U
    bl rx_class_form
    b 99f
85: ldr x0, [x22, #N_SPAN]
    FAULT rx_no_utf8
99: ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// ============================================================================ the automaton
// A part of it is x0 = its first state, x1 = its last one, whose way is still open

// rx_add(x0 = SK_* and with it the lowest byte << 8 and the highest << 16, x1 = S_NEXT, x2 = S_PTR, x3 = bytes that it holds) -> x0 its number.
// rx_add_go, rx_add_union: one of those without anything
.p2align 2
rx_add_go:
    mov x0, #SK_GO
    b 1f
rx_add_union:
    mov x0, #SK_UNION
1:  mov x1, #0
    mov x2, #0
    mov x3, #0
rx_add:
    ldr x9, [x19, #RX_COUNT]
    ldr x10, [x19, #RX_STATES]
    add x10, x10, x9, lsl #4
    str w0, [x10, #S_KIND]
    str w1, [x10, #S_NEXT]
    str x2, [x10, #S_PTR]
    mov x0, x9
    add x9, x9, #1
    str x9, [x19, #RX_COUNT]
    ldr x10, [x19, #RX_MORE]
    add x10, x10, x3
    str x10, [x19, #RX_MORE]
rx_check:                           // x9 states that hold x10 bytes: is that too much?
    add x9, x10, x9, lsl #5
    NUMBER w11, RX_LIMIT
    cmp x9, x11
    b.hi rx_too_big
    ret

// rx_join(x0 = from, x1 = to): the way of one state leads to another
.p2align 2
rx_join:
    ldr x9, [x19, #RX_STATES]
    add x9, x9, x0, lsl #4
    ldrb w10, [x9, #S_KIND]
    cmp w10, #SK_UNION
    b.eq rx_join_union
    cmp w10, #SK_LOOK
    b.hi 9f
    str w1, [x9, #S_NEXT]
9:  ret
.p2align 2
rx_join_union:
    ENTER 32
    ldr x10, [x19, #RX_BACK]
    cbnz x10, 1f
    stp x9, x1, [sp, #16]
    mov x0, #16
    bl SYM(arena_alloc)
    ldp x9, x1, [sp, #16]
    ldr x10, [x9, #S_PTR]           // where it leads, and the cell before it
    stp x1, x10, [x0]
    str x0, [x9, #S_PTR]
1:  ldr x9, [x19, #RX_COUNT]
    ldr x10, [x19, #RX_MORE]
    add x10, x10, #4
    str x10, [x19, #RX_MORE]
    bl rx_check
    LEAVE 32

// Parts one behind the other are collected in x23 and x24: rx_follow(x0, x1 = the next part), and rx_followed() -> x0, x1 all. x23 is -1 before
.p2align 2
rx_follow:
    ENTER 32
    tbz x23, #63, 1f
    mov x23, x0
    mov x24, x1
    b 9f
1:  str x1, [sp, #16]
    mov x1, x0
    mov x0, x24
    bl rx_join
    ldr x24, [sp, #16]
9:  LEAVE 32
.p2align 2
rx_followed:
    ENTER 16
    tbz x23, #63, 1f
    bl rx_add_go
    mov x1, x0
    b 9f
1:  mov x0, x23
    mov x1, x24
9:  LEAVE 16

// rx_part(x0 = a form) -> its part
.p2align 2
rx_part:
    ldr w9, [x0, #F_KIND]
    cbnz w9, rx_part_of
.p2align 2
rx_part_go:
    ENTER 16
    bl rx_add_go
    mov x1, x0
    LEAVE 16
.p2align 2
rx_part_of:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] what comes next in a row  [sp, #48] how many are left
    mov x22, x0
    mov x23, #-1
    cmp w9, #FK_LITERAL
    b.ne 2f
    ldp x9, x10, [x22, #F_PTR]
    stp x9, x10, [sp, #40]
1:  ldp x9, x10, [sp, #40]
    cbz x10, 98f
    sub x10, x10, #1
    str x10, [sp, #48]
    ldr x11, [x19, #RX_BACK]
    cbz x11, 11f
    ldrb w0, [x9, x10]              // from its end
    b 12f
11: ldrb w0, [x9], #1
    str x9, [sp, #40]
12: orr x0, x0, x0, lsl #8
    lsl x0, x0, #8
    orr x0, x0, #SK_BYTE
    mov x1, #0
    mov x2, #0
    mov x3, #0
    bl rx_add
    mov x1, x0
    bl rx_follow
    b 1b
2:  cmp w9, #FK_CLASS
    b.ne 4f
    ldp x9, x10, [x22, #F_PTR]
    cbz x10, 21f
    ldr w11, [x22, #F_FLAGS]
    tst w11, #FF_UNICODE
    b.eq 21f
    add x11, x9, x10, lsl #3
    ldur w11, [x11, #-8]
    cmp w11, #0x80
    b.lo 21f
    mov x0, x22
    ldr x9, [x19, #RX_BACK]
    cbnz x9, 20f
    bl rx_class_ahead
    b 99f
20: bl rx_class_back
    b 99f
21: bl rx_add_go                    // each character is one byte
    mov x24, x0
    ldr x0, [x22, #F_N]
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x2, x0
    ldp x9, x1, [x22, #F_PTR]
    mov x10, #0
22: cmp x10, x1
    b.hs 23f
    ldr x11, [x9, x10, lsl #3]
    lsr x12, x11, #32
    and x11, x11, #0xff
    orr x12, x12, x11, lsl #8
    orr x12, x12, x24, lsl #32
    str x12, [x2, x10, lsl #3]
    add x10, x10, #1
    b 22b
23: mov x0, #SK_BYTES
    lsl x3, x1, #3
    bl rx_add
    mov x1, x24
    b 99f
4:  cmp w9, #FK_LOOK
    b.ne 5f
    ldr w2, [x22, #F_LOOKS]
    ldr x9, [x19, #RX_LOOKS]
    orr x9, x9, x2
    str x9, [x19, #RX_LOOKS]
    mov x0, #SK_LOOK
    mov x1, #0
    mov x3, #0
    bl rx_add
    mov x1, x0
    b 99f
5:  cmp w9, #FK_CAPTURE
    b.ne 6f
    ldr x0, [x22, #F_PTR]
    bl rx_captured
    b 99f
6:  cmp w9, #FK_REPEAT
    b.ne 7f
    ldr x0, [x22, #F_PTR]
    ldp x1, x2, [x22, #F_MIN]
    tbz x2, #63, 61f
    bl rx_at_least
    b 99f
61: cbnz x1, 62f
    cmp x2, #1
    b.ne 62f
    bl rx_at_most_once
    b 99f
62: bl rx_bounded
    b 99f
7:  cmp w9, #FK_ROW
    b.eq 71f
    mov x0, x22
    bl rx_choice
    b 99f
71: ldp x9, x10, [x22, #F_PTR]
    stp x9, x10, [sp, #40]
72: ldp x9, x10, [sp, #40]
    cbz x10, 98f
    sub x10, x10, #1
    str x10, [sp, #48]
    ldr x11, [x19, #RX_BACK]
    cbz x11, 73f
    ldr x0, [x9, x10, lsl #3]
    b 74f
73: ldr x0, [x9], #8
    str x9, [sp, #40]
74: bl rx_part
    bl rx_follow
    b 72b
98: bl rx_followed
99: ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_captured(x0 = a form) -> its part between two states more, but not backwards
.p2align 2
rx_captured:
    ldr x9, [x19, #RX_BACK]
    cbnz x9, rx_part
.p2align 2
rx_captured_ahead:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x24, x0
    bl rx_add_go
    mov x22, x0
    mov x0, x24
    bl rx_part
    mov x23, x1
    mov x1, x0
    mov x0, x22
    bl rx_join
    bl rx_add_go
    mov x24, x0
    mov x1, x0
    mov x0, x23
    bl rx_join
    mov x0, x22
    mov x1, x24
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_exactly(x0 = a form, x1 = how many times) -> the part
.p2align 2
rx_exactly:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    stp x0, x1, [sp, #40]
    mov x23, #-1
1:  ldp x0, x1, [sp, #40]
    cbz x1, 9f
    sub x1, x1, #1
    str x1, [sp, #48]
    bl rx_part
    bl rx_follow
    b 1b
9:  bl rx_followed
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_bounded(x0 = a form, x1 = at least, x2 = at most) -> the part
.p2align 2
rx_bounded:
    ENTER 80
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the form  [sp, #48] how many needn't be there  [sp, #56] the end  [sp, #64] the last one's first state
    sub x2, x2, x1
    stp x0, x2, [sp, #40]
    bl rx_exactly
    mov x22, x0                     // the first state of all
    mov x23, x1                     // the last one so far
    ldr x9, [sp, #48]
    cbz x9, 9f
    bl rx_add_go
    str x0, [sp, #56]
1:  bl rx_add_union
    mov x24, x0
    ldr x0, [sp, #40]
    bl rx_part
    stp x0, x1, [sp, #64]
    mov x0, x23
    mov x1, x24
    bl rx_join
    mov x0, x24
    ldr x1, [sp, #64]
    bl rx_join
    mov x0, x24
    ldr x1, [sp, #56]
    bl rx_join
    ldr x23, [sp, #72]
    ldr x9, [sp, #48]
    sub x9, x9, #1
    str x9, [sp, #48]
    cbnz x9, 1b
    mov x0, x23
    ldr x1, [sp, #56]
    mov x23, x1
    bl rx_join
9:  mov x0, x22
    mov x1, x23
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 80

// rx_at_least(x0 = a form, x1 = how many times) -> the part
.p2align 2
rx_at_least:
    ENTER 64
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the form  [sp, #48] the last one's part, or the first state of all
    str x0, [sp, #40]
    cmp x1, #1
    b.hi 4f
    b.eq 3f
    ldr x9, [x0, #F_LEAST]
    cmp x9, #0
    b.le 2f
    bl rx_add_union                 // any number of what takes something
    mov x22, x0
    ldr x0, [sp, #40]
    bl rx_part
    mov x23, x1
    mov x1, x0
    mov x0, x22
    bl rx_join
    mov x0, x23
    mov x1, x22
    bl rx_join
    mov x0, x22
    mov x1, x22
    b 9f
2:  bl rx_part                      // or of what may be empty: (x+)?
    mov x22, x0
    mov x23, x1
    bl rx_add_union
    mov x24, x0
    mov x1, x0
    mov x0, x23
    bl rx_join
    mov x0, x24
    mov x1, x22
    bl rx_join
    bl rx_add_union
    str x0, [sp, #48]
    bl rx_add_go
    mov x23, x0                     // the end
    ldr x0, [sp, #48]
    mov x1, x22
    bl rx_join
    ldr x0, [sp, #48]
    mov x1, x23
    bl rx_join
    mov x0, x24
    mov x1, x23
    bl rx_join
    ldr x0, [sp, #48]
    mov x1, x23
    b 9f
3:  bl rx_part
    mov x22, x0
    mov x23, x1
    bl rx_add_union
    mov x24, x0
    mov x1, x0
    mov x0, x23
    bl rx_join
    mov x0, x24
    mov x1, x22
    bl rx_join
    mov x0, x22
    mov x1, x24
    b 9f
4:  sub x1, x1, #1
    bl rx_exactly
    mov x22, x0
    mov x23, x1
    ldr x0, [sp, #40]
    bl rx_part
    stp x0, x1, [sp, #48]
    bl rx_add_union
    mov x24, x0
    mov x0, x23
    ldr x1, [sp, #48]
    bl rx_join
    ldr x0, [sp, #56]
    mov x1, x24
    bl rx_join
    mov x0, x24
    ldr x1, [sp, #48]
    bl rx_join
    mov x0, x22
    mov x1, x24
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 64

// rx_at_most_once(x0 = a form) -> the part
.p2align 2
rx_at_most_once:
    ENTER 48
    stp x22, x23, [sp, #16]
    stp x24, x0, [sp, #32]
    bl rx_add_union
    mov x22, x0
    ldr x0, [sp, #40]
    bl rx_part
    mov x23, x1
    str x0, [sp, #40]
    bl rx_add_go
    mov x24, x0
    mov x0, x22
    ldr x1, [sp, #40]
    bl rx_join
    mov x0, x22
    mov x1, x24
    bl rx_join
    mov x0, x23
    mov x1, x24
    bl rx_join
    mov x0, x22
    mov x1, x24
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_choice(x0 = a form FK_CHOICE, which holds two or more) -> the part
.p2align 2
rx_choice:
    ENTER 80
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the next form  [sp, #48] and behind the last  [sp, #56] a part
    ldp x9, x10, [x0, #F_PTR]
    add x10, x9, x10, lsl #3
    stp x9, x10, [sp, #40]
1:  ldr x11, [x9], #8
    ldr w11, [x11, #F_KIND]
    cmp w11, #FK_LITERAL
    b.ne 2f
    cmp x9, x10
    b.lo 1b
    bl rx_literals
    b 99f
2:  mov x22, #-1                    // the first one's part, until there is a second one
    mov x24, #-1                    // where all begin
3:  ldp x9, x10, [sp, #40]
    cmp x9, x10
    b.hs 8f
    ldr x0, [x9], #8
    str x9, [sp, #40]
    bl rx_part
    tbz x24, #63, 5f
    tbz x22, #63, 4f
    mov x22, x0
    mov x23, x1
    b 3b
4:  stp x0, x1, [sp, #56]
    bl rx_add_union
    mov x24, x0
    bl rx_add_go
    str x0, [sp, #72]
    mov x0, x24
    mov x1, x22
    bl rx_join
    mov x0, x23
    ldr x1, [sp, #72]
    mov x23, x1                     // where all end
    bl rx_join
    ldp x0, x1, [sp, #56]
5:  stp x0, x1, [sp, #56]
    mov x1, x0
    mov x0, x24
    bl rx_join
    ldr x0, [sp, #64]
    mov x1, x23
    bl rx_join
    b 3b
8:  mov x0, x24
    mov x1, x23
99: ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 80

// ---------------------------------------------------------------------------- a choice of literals, as a tree of their bytes
// a twig: its ways (u64: the byte, and in the upper half the twig there), in runs that end where a literal ends
#define T_WAYS 0
#define T_N 8
#define T_ROOM 16
#define T_RUNS 24               // u32: so many ways are in the runs up to this one
#define T_RUN_N 32
#define T_RUN_ROOM 40
#define T_SIZE 48
// a twig on the way to its states
#define V_UP 0
#define V_TWIG 8
#define V_RUN 16
#define V_WAY 24                // the next way, and where the run ends
#define V_END 32
#define V_CELLS 40              // states so far: cells as a union has them, and how many
#define V_CELL_N 48
#define V_WAYS 56               // this run's ways as SK_BYTES has them, and how many
#define V_N 64
#define V_SIZE 80

// rx_room(x0 = items of 8 bytes, x1 = how many, x2 = for how many there is room) -> x0 the items with room for one more, x2 the room
.p2align 2
rx_room:
    cmp x1, x2
    b.hs rx_room_more
    ret
.p2align 2
rx_room_more:
    ENTER 48
    stp x0, x1, [sp, #16]
    lsl x2, x2, #1
    cmp x2, #4
    mov x9, #4
    csel x2, x2, x9, hi
    str x2, [sp, #32]
    lsl x0, x2, #3
    bl SYM(arena_alloc)
    ldp x9, x1, [sp, #16]
    ldr x2, [sp, #32]
    mov x10, #0
1:  cmp x10, x1
    b.hs 9f
    ldr x11, [x9, x10, lsl #3]
    str x11, [x0, x10, lsl #3]
    add x10, x10, #1
    b 1b
9:  LEAVE 48

// rx_literals(x0 = a form FK_CHOICE that holds only literals) -> the part
.p2align 2
rx_literals:
    ENTER 112
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the twigs  [sp, #48] how many  [sp, #56] the end state  [sp, #64] the next literal, [sp, #72] and behind the last
    // [sp, #80] bytes that are left of a literal  [sp, #88] the next one
    ldr x9, [x0, #F_PTR]
    ldr x10, [x0, #F_N]
    add x10, x9, x10, lsl #3
    stp x9, x10, [sp, #64]
    mov x0, #1
1:  ldr x11, [x9], #8
    ldr x11, [x11, #F_N]
    add x0, x0, x11
    cmp x9, x10
    b.lo 1b
    mov x9, #T_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    mov x9, #1
    stp x0, x9, [sp, #40]
2:  ldp x9, x10, [sp, #64]          // each literal
    cmp x9, x10
    b.hs 7f
    ldr x11, [x9], #8
    str x9, [sp, #64]
    ldp x9, x10, [x11, #F_PTR]
    stp x10, x9, [sp, #80]
    ldr x22, [sp, #40]              // from the root
3:  ldp x10, x9, [sp, #80]
    cbz x10, 6f
    sub x10, x10, #1
    str x10, [sp, #80]
    ldr x11, [x19, #RX_BACK]
    cbz x11, 31f
    ldrb w24, [x9, x10]
    b 32f
31: ldrb w24, [x9], #1
    str x9, [sp, #88]
32: ldp x9, x10, [x22, #T_WAYS]
    ldp x11, x12, [x22, #T_RUNS]
    mov x23, #0                     // where the open run begins
    cbz x12, 33f
    add x11, x11, x12, lsl #2
    ldur w23, [x11, #-4]
33: cmp x23, x10                    // where the byte is in it, or belongs
    b.hs 4f
    ldr x11, [x9, x23, lsl #3]
    cmp w11, w24
    b.hs 34f
    add x23, x23, #1
    b 33b
34: b.ne 4f
    lsr x11, x11, #32
    b 5f
4:  mov x0, x9                      // a new twig
    mov x1, x10
    ldr x2, [x22, #T_ROOM]
    bl rx_room
    str x0, [x22, #T_WAYS]
    str x2, [x22, #T_ROOM]
    ldr x10, [x22, #T_N]
    add x11, x10, #1
    str x11, [x22, #T_N]
41: cmp x10, x23                    // those behind it make room
    b.ls 42f
    sub x11, x10, #1
    ldr x12, [x0, x11, lsl #3]
    str x12, [x0, x10, lsl #3]
    mov x10, x11
    b 41b
42: ldr x11, [sp, #48]
    add x12, x11, #1
    str x12, [sp, #48]
    orr x12, x24, x11, lsl #32
    str x12, [x0, x23, lsl #3]
5:  ldr x9, [sp, #40]
    mov x10, #T_SIZE
    madd x22, x11, x10, x9
    b 3b
6:  ldp x9, x10, [x22, #T_RUNS]     // a literal ends here
    ldr x11, [x22, #T_N]
    cbnz x11, 61f
    cbnz x10, 2b
61: mov x0, x9
    add x1, x10, #1
    lsr x1, x1, #1                  // two to an item
    ldr x2, [x22, #T_RUN_ROOM]
    bl rx_room
    str x0, [x22, #T_RUNS]
    str x2, [x22, #T_RUN_ROOM]
    ldr x10, [x22, #T_RUN_N]
    ldr x11, [x22, #T_N]
    str w11, [x0, x10, lsl #2]
    add x10, x10, #1
    str x10, [x22, #T_RUN_N]
    b 2b

7:  bl rx_add_go
    str x0, [sp, #56]
    mov x22, #0                     // the visit (V_*), and none is above it
    ldr x0, [sp, #40]
    bl rx_visit
71: ldp x9, x10, [x22, #V_WAY]
    cmp x9, x10
    b.hs 73f
    ldr x11, [x22, #V_TWIG]
    ldr x11, [x11, #T_WAYS]
    ldr x11, [x11, x9, lsl #3]      // the byte and the twig there
    add x9, x9, #1
    str x9, [x22, #V_WAY]
    ldr x9, [sp, #56]
    and x12, x11, #0xff
    orr x12, x12, x12, lsl #8
    orr x12, x12, x9, lsl #32
    ldp x9, x10, [x22, #V_WAYS]
    str x12, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x22, #V_N]
    lsr x11, x11, #32
    ldr x9, [sp, #40]
    mov x10, #T_SIZE
    madd x0, x11, x10, x9
    ldr x9, [x0, #T_N]
    cbz x9, 71b
    bl rx_visit
    b 71b
73: ldr x1, [x22, #V_N]             // the run has ended: its ways are one state
    cbz x1, 76f
    ldr x9, [x22, #V_WAYS]
    cmp x1, #1
    b.ne 74f
    ldr x9, [x9]
    and x0, x9, #0xffff
    lsl x0, x0, #8
    orr x0, x0, #SK_BYTE
    lsr x1, x9, #32
    mov x2, #0
    mov x3, #0
    bl rx_add
    b 75f
74: lsl x0, x1, #3
    bl SYM(arena_alloc)
    mov x2, x0
    ldp x9, x1, [x22, #V_WAYS]
    mov x10, #0
741: ldr x11, [x9, x10, lsl #3]
    str x11, [x2, x10, lsl #3]
    add x10, x10, #1
    cmp x10, x1
    b.lo 741b
    mov x0, #SK_BYTES
    lsl x3, x1, #3
    bl rx_add
75: str xzr, [x22, #V_N]
    bl rx_visit_state
76: ldr x9, [x22, #V_RUN]
    add x9, x9, #1
    str x9, [x22, #V_RUN]
    ldr x11, [x22, #V_TWIG]
    ldp x12, x13, [x11, #T_RUNS]
    cmp x9, x13
    b.hi 78f
    ldr x10, [x11, #T_N]            // the open run is behind the others
    b.eq 77f
    ldr w10, [x12, x9, lsl #2]
77: add x12, x12, x9, lsl #2
    ldur w9, [x12, #-4]             // where the one before it ended
    stp x9, x10, [x22, #V_WAY]
    ldr x0, [sp, #56]
    bl rx_visit_state
    b 71b
78: mov x0, #SK_UNION
    mov x1, #0
    ldp x2, x3, [x22, #V_CELLS]
    lsl x3, x3, #2
    bl rx_add
    ldr x22, [x22, #V_UP]
    cbz x22, 9f
    ldp x9, x10, [x22, #V_WAYS]     // the way of the twig above leads there
    add x9, x9, x10, lsl #3
    stur w0, [x9, #-4]
    b 71b
9:  ldr x1, [sp, #56]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 112
.p2align 2
rx_visit:                           // x0 = a twig: x22 is its visit, with the one before above it
    ENTER 32
    str x0, [sp, #16]
    ldr x0, [x0, #T_N]
    lsl x0, x0, #3
    add x0, x0, #V_SIZE
    bl SYM(arena_alloc)
    ldr x9, [sp, #16]
    stp x22, x9, [x0, #V_UP]
    add x10, x0, #V_SIZE
    str x10, [x0, #V_WAYS]
    ldr x10, [x9, #T_N]
    ldp x11, x12, [x9, #T_RUNS]
    cbz x12, 1f
    ldr w10, [x11]
1:  str x10, [x0, #V_END]
    mov x22, x0
    LEAVE 32
.p2align 2
rx_visit_state:                     // x0 = a state: one more of the visit x22
    ENTER 32
    str x0, [sp, #16]
    mov x0, #16
    bl SYM(arena_alloc)
    ldr x9, [sp, #16]
    ldp x10, x11, [x22, #V_CELLS]
    stp x9, x10, [x0]
    add x11, x11, #1
    stp x0, x11, [x22, #V_CELLS]
    LEAVE 32

// ---------------------------------------------------------------------------- a class of characters as bytes (utf8.rs)
// rx_seq_push(x9 = first, x10 = last character): a range that is still to be done. x0..x4 stay
.p2align 2
rx_seq_push:
    orr x11, x10, x9, lsl #32
    ldr x12, [x19, #RX_SEQ_N]
    ldr x13, [x19, #RX_SEQ]
    str x11, [x13, x12, lsl #3]
    add x12, x12, #1
    str x12, [x19, #RX_SEQ_N]
    ret

// rx_seq_next() -> x0 how many bytes, 0 at the end; x1 the lowest ones, the first byte lowest, x2 the highest ones
.p2align 2
rx_seq_next:
    ENTER 32
1:  ldr x9, [x19, #RX_SEQ_N]
    mov x0, #0
    cbz x9, 9f
    sub x9, x9, #1
    str x9, [x19, #RX_SEQ_N]
    ldr x10, [x19, #RX_SEQ]
    ldr x4, [x10, x9, lsl #3]
    lsr x3, x4, #32                 // first
    mov w4, w4                      // last
2:  mov x9, #0xe000
    cmp x3, x9
    b.hs 3f
    mov x10, #0xd7ff
    cmp x4, x10
    b.ls 3f
    mov x10, x4
    bl rx_seq_push
    mov x4, #0xd7ff
    b 2b
3:  cmp x3, x4
    b.hi 1b
    mov x9, #0x80                   // characters of other lengths
    bl rx_seq_cut
    cbnz x9, 2b
    mov x9, #0x800
    bl rx_seq_cut
    cbnz x9, 2b
    mov x9, #0x10000
    bl rx_seq_cut
    cbnz x9, 2b
    cmp x4, #0x7f
    b.ls 5f
    mov x2, #0x3f                   // and those whose bytes behind the first aren't all there
4:  bic x9, x3, x2
    bic x10, x4, x2
    cmp x9, x10
    b.eq 43f
    tst x3, x2
    b.eq 41f
    orr x0, x3, x2
    add x9, x0, #1
    mov x10, x4
    bl rx_seq_push
    mov x4, x0
    b 2b
41: and x9, x4, x2
    cmp x9, x2
    b.eq 43f
    bic x9, x4, x2
    mov x10, x4
    bl rx_seq_push
    bic x4, x4, x2
    sub x4, x4, #1
    b 2b
43: orr x2, x2, x2, lsl #6
    lsr x9, x2, #18
    cbz x9, 4b
5:  mov x0, x4
    bl rx_utf8
    str x0, [sp, #16]
    mov x0, x3
    bl rx_utf8
    mov x9, x0
    mov x0, x1
    mov x1, x9
    ldr x2, [sp, #16]
9:  LEAVE 32
.p2align 2
rx_seq_cut:                         // x9 = a border: if x3 is before it and x4 isn't, the rest is for later, and x9 stays, else it is 0
    cmp x3, x9
    b.hs 8f
    cmp x4, x9
    b.lo 8f
    mov x10, x4
    sub x4, x9, #1
    orr x11, x10, x9, lsl #32
    ldr x12, [x19, #RX_SEQ_N]
    ldr x13, [x19, #RX_SEQ]
    str x11, [x13, x12, lsl #3]
    add x12, x12, #1
    str x12, [x19, #RX_SEQ_N]
    ret
8:  mov x9, #0
    ret

// rx_mixed(x9 = a hash, x10 = a number) -> x9 with it. x11 is lost
.p2align 2
rx_mixed:
    eor x9, x9, x10
    movz x11, #0x01b3
    movk x11, #0x0100, lsl #32
    mul x9, x9, x11
    ret
.macro HASH_SEED to
    movz \to, #0x2325
    movk \to, #0x8422, lsl #16
    movk \to, #0x9ce4, lsl #32
    movk \to, #0xcbf2, lsl #48
.endm

// rx_class_ahead(x0 = a form FK_CLASS) -> its part. States that do the same are made once, as far as the crate remembers them
.p2align 2
rx_class_ahead:
    ENTER 96
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the end  [sp, #48] the next range  [sp, #56] behind the last  [sp, #64] a sequence: its length, [sp, #72] the bytes
    ldp x9, x10, [x0, #F_PTR]
    add x10, x9, x10, lsl #3
    stp x9, x10, [sp, #48]
    bl rx_add_go
    str x0, [sp, #40]
    ldr x9, [x19, #RX_CLASSES]
    add x9, x9, #1
    str x9, [x19, #RX_CLASSES]
    ldr x22, [x19, #RX_LOOSE]
    str xzr, [x22, #W_N]
    str xzr, [x22, #W_HAS]
    mov x9, #1
    str x9, [x19, #RX_LOOSE_N]
1:  ldp x9, x10, [sp, #48]
    cmp x9, x10
    b.hs 8f
    ldr x10, [x9], #8
    str x9, [sp, #48]
    lsr x9, x10, #32
    mov w10, w10
    bl rx_seq_push
2:  bl rx_seq_next
    cbz x0, 1b
    stp x0, x1, [sp, #64]
    str x2, [sp, #80]
    mov x23, #0                     // so many of its bytes are where the last one's are
    ldr x3, [x19, #RX_LOOSE]
    ldr x4, [x19, #RX_LOOSE_N]
3:  cmp x23, x0
    b.hs 4f
    cmp x23, x4
    b.hs 4f
    ldr x9, [x3, #W_HAS]
    cbz x9, 4f
    lsl x10, x23, #3
    lsr x11, x1, x10
    lsr x12, x2, x10
    and x11, x11, #0xff
    and x12, x12, #0xff
    orr x11, x11, x12, lsl #8
    ldr x9, [x3, #W_LAST]
    cmp x9, x11
    b.ne 4f
    add x23, x23, #1
    add x3, x3, #W_SIZE
    b 3b
4:  mov x0, x23
    ldr x1, [sp, #40]
    bl rx_tie
    ldr x9, [x19, #RX_LOOSE_N]
    sub x9, x9, #1
    ldr x3, [x19, #RX_LOOSE]
    add x3, x3, x9, lsl #5          // the last node. The rest of the bytes, this one's and one for each new node
    ldp x0, x1, [sp, #64]
    ldr x2, [sp, #80]
    mov x24, #0
5:  cmp x23, x0
    b.hs 2b
    cbz x24, 6f
    add x3, x3, #W_SIZE
    str xzr, [x3, #W_N]
    ldr x9, [x19, #RX_LOOSE_N]
    add x9, x9, #1
    str x9, [x19, #RX_LOOSE_N]
6:  mov x24, #1
    lsl x10, x23, #3
    lsr x11, x1, x10
    lsr x12, x2, x10
    and x11, x11, #0xff
    and x12, x12, #0xff
    orr x11, x11, x12, lsl #8
    str x11, [x3, #W_LAST]
    str x24, [x3, #W_HAS]
    add x23, x23, #1
    b 5b
8:  mov x0, #0
    ldr x1, [sp, #40]
    bl rx_tie
    ldr x9, [x19, #RX_LOOSE]
    ldp x0, x1, [x9, #W_WAYS]
    bl rx_shared_state
    ldr x1, [sp, #40]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 96

// rx_tie(x0 = from, x1 = the end): the nodes behind the one at FROM become states
.p2align 2
rx_tie:
    ENTER 48
    stp x22, x23, [sp, #16]
    stp x24, x1, [sp, #32]
    mov x23, x0                     // x1, and [sp, #40], is where the last one's way leads
1:  ldr x9, [x19, #RX_LOOSE_N]
    sub x9, x9, #1
    ldr x22, [x19, #RX_LOOSE]
    add x22, x22, x9, lsl #5
    mov x24, x9
    ldr x9, [x22, #W_HAS]
    cbz x9, 2f
    str xzr, [x22, #W_HAS]
    ldr x9, [x22, #W_LAST]
    ldr x10, [sp, #40]
    orr x9, x9, x10, lsl #32
    ldp x10, x11, [x22, #W_WAYS]
    cmp x11, #W_MOST
    b.hs rx_give_up
    str x9, [x10, x11, lsl #3]
    add x11, x11, #1
    str x11, [x22, #W_N]
2:  cmp x23, x24
    b.hs 9f
    str x24, [x19, #RX_LOOSE_N]
    ldp x0, x1, [x22, #W_WAYS]
    bl rx_shared_state
    str x0, [sp, #40]
    b 1b
9:  ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_shared_state(x0 = ways, x1 = how many) -> x0 a state that does that
#define M_CLASS 0               // u32: the class that made it, and the state
#define M_STATE 4
#define M_WAYS 8
#define M_N 16
#define M_SIZE 24
.p2align 2
rx_shared_state:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x22, x0
    mov x23, x1
    HASH_SEED x9
    mov x3, #0
1:  cmp x3, x23
    b.hs 2f
    ldr x4, [x22, x3, lsl #3]
    and x10, x4, #0xff
    bl rx_mixed
    ubfx x10, x4, #8, #8
    bl rx_mixed
    lsr x10, x4, #32
    bl rx_mixed
    add x3, x3, #1
    b 1b
2:  mov x10, #RX_MADE_MOST
    udiv x11, x9, x10
    msub x9, x11, x10, x9
    mov x10, #M_SIZE
    ldr x11, [x19, #RX_MADE]
    madd x24, x9, x10, x11
    ldr w9, [x24, #M_CLASS]
    ldr x10, [x19, #RX_CLASSES]
    cmp w9, w10
    b.ne 4f
    ldp x9, x10, [x24, #M_WAYS]
    cmp x10, x23
    b.ne 4f
3:  cbz x10, 8f
    sub x10, x10, #1
    ldr x11, [x9, x10, lsl #3]
    ldr x12, [x22, x10, lsl #3]
    cmp x11, x12
    b.eq 3b
4:  lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x2, x0
    mov x10, #0
5:  cmp x10, x23
    b.hs 6f
    ldr x11, [x22, x10, lsl #3]
    str x11, [x2, x10, lsl #3]
    add x10, x10, #1
    b 5b
6:  stp x2, x23, [x24, #M_WAYS]
    ldr x9, [x19, #RX_CLASSES]
    str w9, [x24, #M_CLASS]
    mov x0, #SK_BYTES
    mov x1, x23
    lsl x3, x23, #3
    bl rx_add
    str w0, [x24, #M_STATE]
8:  ldr w0, [x24, #M_STATE]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// rx_class_back(x0 = a form FK_CLASS) -> its part, backwards
#define B_CLASS 0               // u32 each: the class, where the state leads, its bytes, and the state
#define B_NEXT 4
#define B_BYTES 8
#define B_STATE 12
.p2align 2
rx_class_back:
    ENTER 112
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    // [sp, #40] the end  [sp, #48] the next range  [sp, #56] behind the last  [sp, #64] a sequence: its length, [sp, #72] the bytes
    // [sp, #88] this state's bytes
    ldp x9, x10, [x0, #F_PTR]
    add x10, x9, x10, lsl #3
    stp x9, x10, [sp, #48]
    ldr x9, [x19, #RX_CLASSES]
    add x9, x9, #1
    str x9, [x19, #RX_CLASSES]
    bl rx_add_union
    mov x22, x0
    bl rx_add_go
    str x0, [sp, #40]
1:  ldp x9, x10, [sp, #48]
    cmp x9, x10
    b.hs 8f
    ldr x10, [x9], #8
    str x9, [sp, #48]
    lsr x9, x10, #32
    mov w10, w10
    bl rx_seq_push
2:  bl rx_seq_next
    cbz x0, 1b
    stp x0, x1, [sp, #64]
    str x2, [sp, #80]
    ldr x23, [sp, #40]              // where the next one leads
3:  ldp x0, x1, [sp, #64]
    cbz x0, 7f
    ldr x2, [sp, #80]
    sub x0, x0, #1
    and x3, x1, #0xff
    and x4, x2, #0xff
    lsr x1, x1, #8
    lsr x2, x2, #8
    stp x0, x1, [sp, #64]
    str x2, [sp, #80]
    HASH_SEED x9
    mov x10, x23
    bl rx_mixed
    mov x10, x3
    bl rx_mixed
    mov x10, x4
    bl rx_mixed
    orr x3, x3, x4, lsl #8
    str x3, [sp, #88]
    mov x10, #RX_BACK_MOST
    udiv x11, x9, x10
    msub x9, x11, x10, x9
    ldr x11, [x19, #RX_MADE]
    add x24, x11, x9, lsl #4
    ldp w9, w10, [x24, #B_CLASS]
    ldr x11, [x19, #RX_CLASSES]
    cmp w9, w11
    b.ne 4f
    cmp w10, w23
    b.ne 4f
    ldr w9, [x24, #B_BYTES]
    cmp w9, w3
    b.ne 4f
    ldr w23, [x24, #B_STATE]
    b 3b
4:  stp w11, w23, [x24, #B_CLASS]
    str w3, [x24, #B_BYTES]
    lsl x0, x3, #8
    orr x0, x0, #SK_BYTE
    mov x1, x23
    mov x2, #0
    mov x3, #0
    bl rx_add
    str w0, [x24, #B_STATE]
    mov x23, x0
    b 3b
7:  mov x0, x22
    mov x1, x23
    bl rx_join
    b 2b
8:  mov x0, x22
    ldr x1, [sp, #40]
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 112

// rx_build(x0 = the whole form, x1 = 1 backwards) -> x0 where it begins. The states take the place of those before
.p2align 2
rx_build:
    ENTER 48
    stp x22, x23, [sp, #16]
    str x24, [sp, #32]
    mov x24, x0
    str x1, [x19, #RX_BACK]
    str xzr, [x19, #RX_COUNT]
    str xzr, [x19, #RX_MORE]
    str xzr, [x19, #RX_CLASSES]
    str xzr, [x19, #RX_LOOKS]
    NUMBER w0, (RX_MADE_MOST * M_SIZE)
    mov x9, #(RX_BACK_MOST * 16)
    cmp x1, #0
    csel x0, x9, x0, ne
    bl SYM(arena_alloc)
    str x0, [x19, #RX_MADE]
    ldr x9, [x19, #RX_BACK]
    ldr w10, [x24, #F_FIRST]
    ldr w11, [x24, #F_LAST]
    lsr w11, w11, #1                // LK_TEXT_END is twice LK_TEXT_START
    cmp x9, #0
    csel w10, w11, w10, ne
    tbz w10, #0, 1f
    bl rx_add_go                    // each match is at the text's beginning, or its end
    mov x22, x0
    b 2f
1:  bl rx_add_union                 // else something goes over the text before it. rx_walk begins at each place instead
    mov x22, x0
    bl rx_add_go
    mov x23, x0
    mov x0, #8
    bl SYM(arena_alloc)
    mov x2, x0
    mov x9, #0xff00
    orr x9, x9, x23, lsl #32
    str x9, [x2]
    mov x0, #SK_BYTES
    mov x1, #1
    mov x3, #8
    bl rx_add
    mov x1, x0
    mov x0, x22
    bl rx_join
    mov x0, x23
    mov x1, x22
    bl rx_join
2:  mov x0, x24
    bl rx_captured
    mov x23, x0
    mov x24, x1
    mov x0, #SK_MATCH
    mov x1, #0
    mov x2, #0
    mov x3, #0
    bl rx_add
    mov x1, x0
    mov x0, x24
    bl rx_join
    mov x0, x22
    mov x1, x23
    bl rx_join
    mov x0, x23
    ldr x24, [sp, #32]
    ldp x22, x23, [sp, #16]
    LEAVE 48

// ============================================================================ the walk
// rx_looks_at(x20 the text, x21 its length, x22 a place in it) -> x0 all looks that hold there
.p2align 2
rx_looks_at:
    ENTER 48
    // [sp, #16] the character before, [sp, #24] and the one here, or -1
    mov x9, #-1
    stp x9, x9, [sp, #16]
    cbz x22, 2f
    add x2, x20, x22
1:  ldrb w9, [x2, #-1]!
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 1b
    bl rx_decode
    str x0, [sp, #16]
2:  cmp x22, x21
    b.hs 3f
    add x2, x20, x22
    bl rx_decode
    str x0, [sp, #24]
3:  ldp x3, x4, [sp, #16]
    mov x0, #0
    mov x9, #(LK_TEXT_START | LK_LF_START | LK_CRLF_START)
    cmn x3, #1
    csel x0, x9, x0, eq
    mov x9, #(LK_LF_START | LK_CRLF_START)
    cmp x3, #10
    csel x0, x9, x0, eq
    cmp x3, #13
    b.ne 4f
    cmp x4, #10
    b.eq 4f
    orr x0, x0, #LK_CRLF_START
4:  cmn x4, #1
    b.ne 5f
    mov x9, #(LK_TEXT_END | LK_LF_END | LK_CRLF_END)
    orr x0, x0, x9
5:  cmp x4, #13
    b.ne 6f
    orr x0, x0, #LK_CRLF_END
6:  cmp x4, #10
    b.ne 7f
    orr x0, x0, #LK_LF_END
    cmp x3, #13
    b.eq 7f
    orr x0, x0, #LK_CRLF_END
7:  str x0, [sp, #32]
    mov x0, x3
    bl rx_ascii_word
    mov x3, x0
    mov x0, x4
    bl rx_ascii_word
    mov x1, x0
    mov x0, x3
    bl rx_edges_of
    ldr x9, [sp, #32]
    orr x9, x9, x0, lsl #LK_ASCII
    str x9, [sp, #32]
    ldr x10, [x19, #RX_LOOKS]
    lsr x10, x10, #LK_EDGE
    cbz x10, 9f
    ldp x0, x4, [sp, #16]
    str xzr, [sp, #40]
    tbnz x0, #63, 8f
    mov x1, #RU_WORD
    bl rx_is_word
    str x0, [sp, #40]
8:  ldr x0, [sp, #24]
    mov x1, #0
    tbnz x0, #63, 85f
    mov x1, #RU_WORD
    bl rx_is_word
    mov x1, x0
85: ldr x0, [sp, #40]
    bl rx_edges_of
    ldr x9, [sp, #32]
    orr x9, x9, x0, lsl #LK_EDGE
9:  mov x0, x9
    LEAVE 48
.p2align 2
rx_is_word:                         // x0 = a character -> 1 for \w
    cmp x0, #0x80
    b.hs rx_is_in
.p2align 2
rx_ascii_word:                      // x0 = a character, or -1 -> 1 for a letter, digit or _ of ASCII. x3 and x4 stay
    mov x9, x0
    mov x0, #1
    cmp x9, #'_'
    b.eq 9f
    sub x10, x9, #'0'
    cmp x10, #9
    b.ls 9f
    orr x10, x9, #0x20
    sub x10, x10, #'a'
    cmp x10, #25
    b.ls 9f
    mov x0, #0
9:  ret
.p2align 2
rx_edges_of:                        // x0 = 1 a word's character is before, x1 = 1 one is here -> x0 the six of LK_ASCII or LK_EDGE. x3, x4 stay
    eor x9, x0, x1                  // an edge
    eor x10, x9, #1                 // none
    orr x9, x9, x10, lsl #1
    bic x10, x1, x0                 // a word begins
    orr x9, x9, x10, lsl #2
    bic x10, x0, x1                 // it ends
    orr x9, x9, x10, lsl #3
    eor x10, x0, #1
    orr x9, x9, x10, lsl #4
    eor x10, x1, #1
    orr x0, x9, x10, lsl #5
    ret

.macro WALK_ON                      // rx_walk: the state x0 is to be looked at behind this byte. x1..x3 and x9 are lost
    ldr x2, [sp, #88]
    add w3, w22, #2
    ldr w9, [x2, x0, lsl #2]
    cmp w9, w3
    b.eq 59f
    str w3, [x2, x0, lsl #2]
    ldr x1, [sp, #72]
    ldr x9, [sp, #104]
    str w0, [x1, x9, lsl #2]
    add x9, x9, #1
    str x9, [sp, #104]
59:
.endm

// rx_walk(x0 = where the automaton begins, x1 = text, x2 = its length) -> 1 there is a match, or 0
.p2align 2
rx_walk:
    ENTER 128
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    str x24, [sp, #48]
    // [sp, #56] where it begins  [sp, #64] the states to look at, [sp, #72] those behind this byte (u32 each)
    // [sp, #80] at which place each was put on the one, [sp, #88] and on the other list  [sp, #96] all looks that hold here
    // [sp, #104] so many are behind this byte
    str x0, [sp, #56]
    mov x20, x1
    mov x21, x2
    ldr x24, [x19, #RX_COUNT]
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    lsl x9, x24, #2
    add x10, x0, x9
    stp x0, x10, [sp, #64]
    add x0, x10, x9
    add x10, x0, x9
    stp x0, x10, [sp, #80]
    mov x22, #0                     // the place
    mov x23, #0                     // so many to look at
1:  cmp x22, x21
    b.hs 2f
    ldrb w9, [x20, x22]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 3f
2:  ldr x0, [sp, #56]               // a match can begin at each character
    add w3, w22, #1
    ldr x1, [sp, #64]
    ldr x2, [sp, #80]
    bl rx_walk_to
    ldr x9, [x19, #RX_LOOKS]
    cbz x9, 3f
    bl rx_looks_at
    str x0, [sp, #96]
3:  str xzr, [sp, #104]
4:  cbz x23, 7f
    sub x23, x23, #1
    ldr x9, [sp, #64]
    ldr w0, [x9, x23, lsl #2]
    ldr x9, [x19, #RX_STATES]
    add x24, x9, x0, lsl #4
    ldr w9, [x24, #S_KIND]
    ldr w0, [x24, #S_NEXT]
    and w10, w9, #0xff
    cmp w10, #SK_BYTE
    b.ne 5f
    cmp x22, x21
    b.hs 4b
    ldrb w11, [x20, x22]
    ubfx w12, w9, #8, #8
    cmp w11, w12
    b.lo 4b
    ubfx w12, w9, #16, #8
    cmp w11, w12
    b.hi 4b
    WALK_ON
    b 4b
5:  cmp w10, #SK_GO
    b.eq 57f
    cmp w10, #SK_LOOK
    b.ne 51f
    ldr x9, [sp, #96]
    ldr x10, [x24, #S_PTR]
    tst x9, x10
    b.eq 4b
57: add w3, w22, #1
    ldr x1, [sp, #64]
    ldr x2, [sp, #80]
    bl rx_walk_to
    b 4b
51: cmp w10, #SK_BYTES
    b.ne 54f
    cmp x22, x21
    b.hs 4b
    ldr x24, [x24, #S_PTR]
    mov w4, w0                      // so many ways
52: cbz w4, 4b
    ldrb w11, [x20, x22]
    ldr x9, [x24], #8
    sub w4, w4, #1
    and w12, w9, #0xff
    cmp w11, w12
    b.lo 52b
    ubfx x12, x9, #8, #8
    cmp w11, w12
    b.hi 52b
    lsr x0, x9, #32
    WALK_ON
    b 52b
54: cmp w10, #SK_MATCH
    b.eq 8f
    ldr x24, [x24, #S_PTR]          // a union
    add w3, w22, #1
    ldr x1, [sp, #64]
    ldr x2, [sp, #80]
55: cbz x24, 4b
    ldp x0, x24, [x24]
    bl rx_walk_to
    b 55b
7:  cmp x22, x21
    b.hs 79f
    ldp x9, x10, [sp, #64]          // the lists change places
    stp x10, x9, [sp, #64]
    ldp x9, x10, [sp, #80]
    stp x10, x9, [sp, #80]
    ldr x23, [sp, #104]
    add x22, x22, #1
    b 1b
79: mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x24, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    LEAVE 128
.p2align 2
rx_walk_to:                         // the state x0 is to be looked at, too, if it isn't on the list x1 of x23 states: x2 has the places, x3 is this one
    ldr w9, [x2, x0, lsl #2]
    cmp w9, w3
    b.eq 1f
    str w3, [x2, x0, lsl #2]
    str w0, [x1, x23, lsl #2]
    add x23, x23, #1
1:  ret

// ============================================================================ what is wrong
// rx_place(x0 = a number of bytes) -> x0 the line there, x1 the column. x2..x4 stay
.p2align 2
rx_place:
    ldr x9, [x19, #RX_TEXT]
    add x10, x9, x0
    mov x0, #1
    mov x1, #1
1:  cmp x9, x10
    b.hs 9f
    ldrb w11, [x9], #1
    and w12, w11, #0xc0
    cmp w12, #0x80
    b.eq 1b
    add x1, x1, #1
    cmp w11, #10
    b.ne 1b
    mov x1, #1
    add x0, x0, #1
    b 1b
9:  ret

// The words are put at x23, which moves on: rx_say(x0 = text, x1 = length), rx_say_run(w0 = a sign, x1 = how many), rx_say_number(x0)
.p2align 2
rx_say:
    cbz x1, 9f
    ldrb w9, [x0], #1
    strb w9, [x23], #1
    sub x1, x1, #1
    b rx_say
9:  ret
.p2align 2
rx_say_run:
    cbz x1, 9f
    strb w0, [x23], #1
    sub x1, x1, #1
    b rx_say_run
9:  ret
.p2align 2
rx_digits_of:                       // x0 -> x1 how many digits it has. x0 stays
    mov x1, #1
    mov x9, #10
    mov x10, x0
1:  cmp x10, #10
    b.lo 9f
    udiv x10, x10, x9
    add x1, x1, #1
    b 1b
9:  ret
.p2align 2
rx_say_number:
    mov x15, x30
    bl rx_digits_of
    mov x30, x15
    add x23, x23, x1
    mov x11, x23
    mov x9, #10
1:  udiv x10, x0, x9
    msub x12, x10, x9, x0
    add w12, w12, #'0'
    strb w12, [x11, #-1]!
    mov x0, x10
    cbnz x0, 1b
    ret
.macro SAY words
    ADDR x0, \words
    mov x1, #\words\()_len
    bl rx_say
.endm

// rx_worded() -> x0, x1 the crate's words for the fault in RX_WORDS (Formatter)
.p2align 2
rx_worded:
    ENTER 144
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    str x24, [sp, #48]
    // [sp, #56] the words' beginning  [sp, #64] two places, one behind the other: line and column where each begins, and where it ends
    // [sp, #128] how many places there are  [sp, #136] digits of a line's number, 0 where there is one line
    ldp x0, x1, [x19, #RX_WORDS]
    ldr x9, [x19, #RX_SPAN]
    cmn x9, #1
    b.eq 99f
    ldp x20, x21, [x19, #RX_TEXT]
    sub x0, x21, x20
    mov x9, #20
    mul x0, x0, x9
    add x0, x0, #2048
    bl SYM(arena_alloc)
    mov x23, x0
    str x0, [sp, #56]
    ldp x22, x24, [x19, #RX_SPAN]
    mov x9, #1
    cbz x24, 1f
    mov x9, #2
    ror x10, x22, #32
    ror x11, x24, #32
    cmp x10, x11
    b.ls 1f
    mov x10, x22
    mov x22, x24
    mov x24, x10
1:  str x9, [sp, #128]
    mov w0, w22
    bl rx_place
    stp x0, x1, [sp, #64]
    lsr x0, x22, #32
    bl rx_place
    stp x0, x1, [sp, #80]
    mov w0, w24
    bl rx_place
    stp x0, x1, [sp, #96]
    lsr x0, x24, #32
    bl rx_place
    stp x0, x1, [sp, #112]
    SAY rx_w_head
    sub x0, x21, x20                // so many lines
    bl rx_place
    str xzr, [sp, #136]
    cmp x0, #1
    b.eq 2f
    bl rx_digits_of
    str x1, [sp, #136]
    bl rx_say_wave
2:  mov x22, #1                     // each line
3:  cmp x20, x21
    b.hs 7f
    ldr x24, [sp, #136]
    cbnz x24, 31f
    mov w0, #' '
    mov x1, #4
    bl rx_say_run
    b 32f
31: mov x0, x22
    bl rx_digits_of
    sub x1, x24, x1
    mov w0, #' '
    bl rx_say_run
    mov x0, x22
    bl rx_say_number
    SAY rx_w_colon
32: mov x0, x20
4:  cmp x20, x21
    b.hs 45f
    ldrb w9, [x20], #1
    cmp w9, #10
    b.ne 4b
    sub x1, x20, x0                 // without its end, \n or \r\n
    sub x1, x1, #1
    cbz x1, 46f
    add x9, x0, x1
    ldurb w9, [x9, #-1]
    cmp w9, #13
    cset x9, eq
    sub x1, x1, x9
    b 46f
45: sub x1, x20, x0
46: bl rx_say
    mov w9, #10
    strb w9, [x23], #1
    mov x24, #0                     // the column behind the last mark, 0 before the first
    add x3, sp, #64
    ldr x4, [sp, #128]
5:  cbz x4, 6f
    ldp x9, x10, [x3], #16
    ldp x11, x12, [x3], #16
    sub x4, x4, #1
    cmp x9, x22
    b.ne 5b
    cmp x11, x22
    b.ne 5b
    cbnz x24, 53f
    mov x24, #1
    ldr x1, [sp, #136]
    add x9, x1, #2
    mov x2, #4
    cmp x1, #0
    csel x1, x9, x2, ne
    mov w0, #' '
    bl rx_say_run
53: subs x1, x10, x24
    csel x1, x1, xzr, hs
    add x24, x24, x1
    mov w0, #' '
    bl rx_say_run
    subs x1, x12, x10
    csel x1, x1, xzr, hs
    cmp x1, #1
    csinc x1, x1, xzr, hs
    add x24, x24, x1
    mov w0, #'^'
    bl rx_say_run
    b 5b
6:  cbz x24, 65f
    mov w9, #10
    strb w9, [x23], #1
65: add x22, x22, #1
    b 3b
7:  ldr x9, [sp, #136]
    cbz x9, 9f
    bl rx_say_wave
    add x22, sp, #64                // places of more than one line
    ldr x24, [sp, #128]
8:  cbz x24, 9f
    ldr x9, [x22]
    ldr x10, [x22, #16]
    cmp x9, x10
    b.eq 85f
    SAY rx_w_line
    ldr x0, [x22]
    bl rx_say_number
    SAY rx_w_column
    ldr x0, [x22, #8]
    bl rx_say_number
    SAY rx_w_through
    ldr x0, [x22, #16]
    bl rx_say_number
    SAY rx_w_column
    ldr x0, [x22, #24]
    sub x0, x0, #1
    bl rx_say_number
    SAY rx_w_end
85: add x22, x22, #32
    sub x24, x24, #1
    b 8b
9:  SAY rx_w_error
    ldp x0, x1, [x19, #RX_WORDS]
    bl rx_say
    ldr x0, [sp, #56]
    sub x1, x23, x0
99: ldr x24, [sp, #48]
    ldp x22, x23, [sp, #32]
    ldp x20, x21, [sp, #16]
    LEAVE 144
.p2align 2
rx_say_wave:
    mov x15, x30
    mov w0, #'~'
    mov x1, #79
    bl rx_say_run
    mov x30, x15
    mov w9, #10
    strb w9, [x23], #1
    ret

// int64_t regex_match(const uint8_t *pattern, uint64_t n, const uint8_t *text, uint64_t m, STR *why): 1 the text has a match, 0 it has none,
// -2 the crate refuses the pattern, with its words in WHY, or NOT_MINE. Both are sound UTF-8
FN(regex_match)
    ENTER 112
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x0, x1, [sp, #64]
    stp x2, x3, [sp, #80]
    str x4, [sp, #96]
    mov x0, #RX_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ldp x20, x1, [sp, #64]
    add x21, x20, x1
    stp x20, x21, [x19, #RX_TEXT]
    mov x9, sp
    str x9, [x19, #RX_SP]
    mov x0, #NOT_MINE
    cmp x1, #RX_LONGEST
    b.hi 99f
    bl rx_read
    mov x9, #RF_U
    str x9, [x19, #RX_FLAGS]
    bl rx_form_of
    mov x22, x0
    ldr w9, [x22, #F_KIND]          // so many literals the crate searches without an automaton, and so without its limit
    cmp w9, #FK_CHOICE
    b.ne 3f
    ldr x9, [x22, #F_N]
    mov x10, #3000
    cmp x9, x10
    b.lo 3f
    ldr w9, [x22, #F_FLAGS]
    mov w10, #(FF_LITERALS | FF_CAPTURES)
    and w9, w9, w10
    cmp w9, #FF_LITERALS
    b.ne 3f
    ldr w9, [x22, #F_LOOKS]
    cbnz w9, 3f
    ldp x23, x24, [x22, #F_PTR]
1:  ldr x9, [x23], #8
    ldp x0, x1, [x9, #F_PTR]
    ldp x2, x3, [sp, #80]
    bl rx_holds
    cbnz x0, 99f
    sub x24, x24, #1
    cbnz x24, 1b
    b 99f
3:  NUMBER w0, (RX_ROOM * 16)
    bl SYM(arena_alloc)
    str x0, [x19, #RX_STATES]
    mov x0, #(64 * 8 + 4 * W_SIZE)
    bl SYM(arena_alloc)
    str x0, [x19, #RX_SEQ]
    add x24, x0, #(64 * 8)
    str x24, [x19, #RX_LOOSE]
    mov x0, #(4 * W_MOST * 8)
    bl SYM(arena_alloc)
    mov x9, #0
4:  str x0, [x24]
    add x0, x0, #(W_MOST * 8)
    add x24, x24, #W_SIZE
    add x9, x9, #1
    cmp x9, #4
    b.lo 4b
    mov x0, x22
    mov x1, #1
    bl rx_build
    mov x0, x22
    mov x1, #0
    bl rx_build
    ldp x1, x2, [sp, #80]
    bl rx_walk
    b 99f
.Lrx_left:                          // x0 why, and the stack is as it was here
    mov x29, sp
    cmn x0, #1
    b.eq 99f
    bl rx_worded
    ldr x9, [sp, #96]
    stp x0, x1, [x9]
    mov x0, #RX_REFUSED
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    LEAVE 112
.p2align 2
rx_holds:                           // x0, x1 = some bytes, x2, x3 = a text -> 1 if they are in it
    cmp x1, x3
    b.hi 8f
    mov x9, #0
1:  cmp x9, x1
    b.hs 7f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    cmp w10, w11
    b.eq 1b
    add x2, x2, #1
    sub x3, x3, #1
    b rx_holds
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret
END(regex_match)

NOTE_STACK
