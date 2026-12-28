// regex.S (arm64): does a text match a pattern, as the crate regex 1.13 with its defaults says it (Regex::new and is_match). Written from
// regex-syntax 0.8.11: src/ast/parse.rs, src/hir/translate.rs, src/unicode_tables. Unicode is on: \w, \d, \s and \b are those of all scripts.
//
// The pattern becomes a program whose jumps are relative, so that a repetition can copy what it repeats. All its states are followed at once: the
// time is at most (length of the text) x (length of the program). Only whether there is a match is asked, so greedy and lazy are the same.
//
// NOT_MINE: a pattern that the crate refuses (its words for that aren't here), and what isn't here: \p, \x, \u, classes in classes and their
// operators, flags x, R and -u, letters outside ASCII under (?i), more than one named group, a program that is too long.
#include "asm.h"
#include "layout.h"
#include "word_data.h"

// one step of the program
#define RI_OP 0                 // u32
#define RI_X 4                  // i32: where to go on, counted from here
#define RI_Y 8                  // i64: the other way to go on, a character, a class, an assertion
#define RI_SIZE 16
#define RO_CHAR 0
#define RO_FOLD 1               // Y in small letters, ASCII: both cases of it
#define RO_ANY 2                // all but \n
#define RO_ALL 3
#define RO_CLASS 4
#define RO_LAST_EATS 4          // up to here a step takes a character
#define RO_SPLIT 5
#define RO_JUMP 6
#define RO_ASSERT 7
#define RO_MATCH 8

#define RA_START 0
#define RA_END 1
#define RA_LINE_START 2
#define RA_LINE_END 3
#define RA_WORD 4
#define RA_NOT_WORD 5
#define RA_WORD_START 6
#define RA_WORD_END 7

// a class: flags, how many ranges, then the ranges (u32 first, u32 last)
#define RC_FLAGS 0
#define RC_COUNT 8
#define RC_RANGES 16
#define RC_NOT 1
#define RC_FOLD 2
#define RC_DIGIT 4
#define RC_NOT_DIGIT 8
#define RC_WORD 16
#define RC_NOT_WORD 32
#define RC_SPACE 64
#define RC_NOT_SPACE 128

// the reader of a pattern
#define RX_P 0
#define RX_END 8
#define RX_CODE 16
#define RX_COUNT 24
#define RX_FLAGS 32
#define RX_NAMED 40
#define RX_DEPTH 48
#define RX_SIZE 64
#define RF_I 1
#define RF_M 2
#define RF_S 4

#define RX_MOST 4095            // steps
#define RX_MOST_CLASSES 100     // steps with \w and the like are large in the crate, whose programs may have 10 MB
#define RX_LONGEST 2048         // bytes of a pattern
#define RX_DEEPEST 100

// what an escape can be
#define RE_LITERAL 0
#define RE_CLASS 1
#define RE_ASSERT 2

RODATA
.p2align 2
rx_words: WORD_POINTS
rx_digits: DIGIT_POINTS
TEXT

// rx_char(x0 = u64 *place, which has at least one character of sound UTF-8) -> the character. The place moves on
.p2align 2
rx_char:
    ldr x9, [x0]
    ldrb w10, [x9], #1
    cmp w10, #0x80
    b.lo 9f
    mov w11, #1
    and w12, w10, #0x1f
    cmp w10, #0xe0
    b.lo 1f
    mov w11, #2
    and w12, w10, #0x0f
    cmp w10, #0xf0
    b.lo 1f
    mov w11, #3
    and w12, w10, #0x07
1:  ldrb w10, [x9], #1
    and w10, w10, #0x3f
    lsl w12, w12, #6
    orr w12, w12, w10
    subs w11, w11, #1
    b.ne 1b
    mov w10, w12
9:  str x9, [x0]
    mov w0, w10
    ret

// rx_table(x0 = points, x1 = how many, w2 = a character) -> 1 it is in, 0 out
.p2align 2
rx_table:
    mov x9, #0                      // so many points are at or before the character
    mov x10, x1
1:  cmp x9, x10
    b.hs 3f
    add x11, x9, x10
    lsr x11, x11, #1
    ldr w12, [x0, x11, lsl #2]
    cmp w12, w2
    b.hi 2f
    add x9, x11, #1
    b 1b
2:  mov x10, x11
    b 1b
3:  and x0, x9, #1
    ret

// rx_word(w0 = a character) -> 1 for \w
.p2align 2
rx_word:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w2, w0
    ADDR x0, rx_words
    mov x1, #WORD_COUNT
    bl rx_table
    ldp x29, x30, [sp], #16
    ret

// rx_digit(w0 = a character) -> 1 for \d
.p2align 2
rx_digit:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w2, w0
    ADDR x0, rx_digits
    mov x1, #DIGIT_COUNT
    bl rx_table
    ldp x29, x30, [sp], #16
    ret

// rx_space(w0 = a character) -> 1 for \s: White_Space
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

// rx_in_set(x0 = class, w1 = a character) -> 1 it is one of those that are written there, without regard to ^ and (?i)
.p2align 2
rx_in_set:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov w20, w1
    ldr x9, [x19, #RC_COUNT]
    add x10, x19, #RC_RANGES
1:  cbz x9, 2f
    ldr w11, [x10]
    ldr w12, [x10, #4]
    add x10, x10, #8
    sub x9, x9, #1
    cmp w20, w11
    b.lo 1b
    cmp w20, w12
    b.hi 1b
    b 8f
2:  ldr x21, [x19, #RC_FLAGS]
    tst x21, #(RC_DIGIT | RC_NOT_DIGIT)
    b.eq 3f
    mov w0, w20
    bl rx_digit
    mov x9, #RC_DIGIT
    mov x10, #RC_NOT_DIGIT
    cmp x0, #0
    csel x9, x9, x10, ne
    tst x21, x9
    b.ne 8f
3:  tst x21, #(RC_WORD | RC_NOT_WORD)
    b.eq 4f
    mov w0, w20
    bl rx_word
    mov x9, #RC_WORD
    mov x10, #RC_NOT_WORD
    cmp x0, #0
    csel x9, x9, x10, ne
    tst x21, x9
    b.ne 8f
4:  tst x21, #(RC_SPACE | RC_NOT_SPACE)
    b.eq 7f
    mov w0, w20
    bl rx_space
    mov x9, #RC_SPACE
    mov x10, #RC_NOT_SPACE
    cmp x0, #0
    csel x9, x9, x10, ne
    tst x21, x9
    b.ne 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rx_in_class(x0 = class, w1 = a character) -> 1 the class takes it
.p2align 2
rx_in_class:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w20, w1
    bl rx_in_set
    cbnz x0, 8f
    ldr x9, [x19, #RC_FLAGS]
    tst x9, #RC_FOLD
    b.eq 8f
    // Its other cases. Only K (U+212A) and long s (U+017F) belong to letters of ASCII, and only such letters stand in a class with (?i)
    mov w1, #'k'
    mov w11, #0x212a
    cmp w20, w11
    b.eq 1f
    mov w1, #'s'
    cmp w20, #0x17f
    b.eq 1f
    orr w9, w20, #0x20
    sub w9, w9, #'a'
    cmp w9, #25
    b.hi 8f
    eor w1, w20, #0x20
    mov x0, x19
    bl rx_in_set
    b 8f
1:  mov w20, w1
    mov x0, x19
    bl rx_in_set
    cbnz x0, 8f
    sub w1, w20, #0x20
    mov x0, x19
    bl rx_in_set
8:  ldr x9, [x19, #RC_FLAGS]
    and x9, x9, #RC_NOT
    eor x0, x0, x9
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rx_emit(x0 = rx, w1 = op, x2 = Y) -> 0, or NOT_MINE when the program is too long
.p2align 2
rx_emit:
    ldr x9, [x0, #RX_COUNT]
    cmp x9, #RX_MOST
    b.hs 9f
    ldr x10, [x0, #RX_CODE]
    add x10, x10, x9, lsl #4
    str w1, [x10, #RI_OP]
    str wzr, [x10, #RI_X]
    str x2, [x10, #RI_Y]
    add x9, x9, #1
    str x9, [x0, #RX_COUNT]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// rx_split_at(x0 = rx, x1 = index, x2 = Y) -> 0 or NOT_MINE: what stands from index on moves up one step, and a split comes before it
.p2align 2
rx_split_at:
    ldr x9, [x0, #RX_COUNT]
    cmp x9, #RX_MOST
    b.hs 9f
    ldr x10, [x0, #RX_CODE]
    add x11, x10, x9, lsl #4        // the end
    add x10, x10, x1, lsl #4
    add x9, x9, #1
    str x9, [x0, #RX_COUNT]
1:  cmp x11, x10
    b.ls 2f
    sub x11, x11, #RI_SIZE
    ldr x9, [x11]
    str x9, [x11, #RI_SIZE]
    ldr x9, [x11, #8]
    str x9, [x11, #(RI_SIZE + 8)]
    b 1b
2:  mov w9, #RO_SPLIT
    str w9, [x10, #RI_OP]
    mov w9, #1
    str w9, [x10, #RI_X]
    str x2, [x10, #RI_Y]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// rx_copy(x0 = rx, x1 = steps, x2 = how many) -> 0 or NOT_MINE: they come behind what is there
.p2align 2
rx_copy:
    ldr x9, [x0, #RX_COUNT]
    add x10, x9, x2
    cmp x10, #RX_MOST
    b.hi 9f
    str x10, [x0, #RX_COUNT]
    ldr x10, [x0, #RX_CODE]
    add x10, x10, x9, lsl #4
1:  cbz x2, 2f
    ldr x9, [x1], #8
    str x9, [x10], #8
    ldr x9, [x1], #8
    str x9, [x10], #8
    sub x2, x2, #1
    b 1b
2:  mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// rx_repeat(x0 = rx, x1 = where what is repeated begins, x2 = at least, x3 = at most, or -1) -> 0 or NOT_MINE
.p2align 2
rx_repeat:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x9, [x19, #RX_COUNT]
    sub x23, x9, x20                // so many steps are repeated
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // a copy of them
    ldr x10, [x19, #RX_CODE]
    add x10, x10, x20, lsl #4
    lsl x12, x23, #1
    mov x9, #0
1:  cmp x9, x12
    b.hs 2f
    ldr x11, [x10, x9, lsl #3]
    str x11, [x24, x9, lsl #3]
    add x9, x9, #1
    b 1b
2:  str x20, [x19, #RX_COUNT]
    mov x25, x21
3:  cbz x25, 4f                     // those that have to be there
    mov x0, x19
    mov x1, x24
    mov x2, x23
    bl rx_copy
    cbnz x0, 9f
    sub x25, x25, #1
    b 3b
4:  cmn x22, #1
    b.ne 6f
    cbz x21, 5f
    neg x2, x23                     // +: from behind the last one back to its beginning, or on
    mov x0, x19
    mov w1, #RO_SPLIT
    bl rx_emit
    cbnz x0, 9f
    ldr x9, [x19, #RX_COUNT]
    ldr x10, [x19, #RX_CODE]
    add x10, x10, x9, lsl #4
    mov w9, #1
    str w9, [x10, #(RI_X - RI_SIZE)]
    b 8f
5:  mov x0, x19                     // *: a split, the steps, and back to the split
    ldr x1, [x19, #RX_COUNT]
    add x2, x23, #2
    bl rx_split_at
    cbnz x0, 9f
    mov x0, x19
    mov x1, x24
    mov x2, x23
    bl rx_copy
    cbnz x0, 9f
    mov x0, x19
    mov w1, #RO_JUMP
    mov x2, #0
    bl rx_emit
    cbnz x0, 9f
    ldr x9, [x19, #RX_COUNT]
    ldr x10, [x19, #RX_CODE]
    add x10, x10, x9, lsl #4
    mvn w9, w23                     // -(steps + 1)
    str w9, [x10, #(RI_X - RI_SIZE)]
    b 8f
6:  sub x25, x22, x21               // those that may be there
7:  cbz x25, 8f
    mov x0, x19
    ldr x1, [x19, #RX_COUNT]
    add x2, x23, #1
    bl rx_split_at
    cbnz x0, 9f
    mov x0, x19
    mov x1, x24
    mov x2, x23
    bl rx_copy
    cbnz x0, 9f
    sub x25, x25, #1
    b 7b
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rx_escape(x0 = rx, at a backslash) -> x0 RE_*, x1 the character, the class's flag or the assertion; or NOT_MINE
.p2align 2
rx_escape:
    ldp x9, x10, [x0, #RX_P]
    add x9, x9, #1
    cmp x9, x10
    b.hs 9f
    ldrb w11, [x9], #1
    cmp w11, #0x80
    b.hs 9f
    str x9, [x0, #RX_P]
    mov x1, #RC_DIGIT
    cmp w11, #'d'
    b.eq 5f
    mov x1, #RC_NOT_DIGIT
    cmp w11, #'D'
    b.eq 5f
    mov x1, #RC_WORD
    cmp w11, #'w'
    b.eq 5f
    mov x1, #RC_NOT_WORD
    cmp w11, #'W'
    b.eq 5f
    mov x1, #RC_SPACE
    cmp w11, #'s'
    b.eq 5f
    mov x1, #RC_NOT_SPACE
    cmp w11, #'S'
    b.eq 5f
    mov x1, #RA_START
    cmp w11, #'A'
    b.eq 6f
    mov x1, #RA_END
    cmp w11, #'z'
    b.eq 6f
    mov x1, #RA_NOT_WORD
    cmp w11, #'B'
    b.eq 6f
    mov x1, #RA_WORD_START
    cmp w11, #'<'
    b.eq 6f
    mov x1, #RA_WORD_END
    cmp w11, #'>'
    b.eq 6f
    mov x1, #RA_WORD
    cmp w11, #'b'
    b.ne 1f
    cmp x9, x10                     // \b{start} and its like, and \b{2}
    b.hs 6f
    ldrb w12, [x9]
    cmp w12, #'{'
    b.eq 9f
    b 6f
1:  mov x1, #7
    cmp w11, #'a'
    b.eq 4f
    mov x1, #12
    cmp w11, #'f'
    b.eq 4f
    mov x1, #9
    cmp w11, #'t'
    b.eq 4f
    mov x1, #10
    cmp w11, #'n'
    b.eq 4f
    mov x1, #13
    cmp w11, #'r'
    b.eq 4f
    mov x1, #11
    cmp w11, #'v'
    b.eq 4f
    sub w12, w11, #'0'              // other letters and digits aren't escapes, all other signs stand for themselves
    cmp w12, #9
    b.ls 9f
    orr w12, w11, #0x20
    sub w12, w12, #'a'
    cmp w12, #25
    b.ls 9f
    mov w1, w11
4:  mov x0, #RE_LITERAL
    ret
5:  mov x0, #RE_CLASS
    ret
6:  mov x0, #RE_ASSERT
    ret
9:  mov x0, #NOT_MINE
    ret

// rx_item(x0 = rx) -> x0 RE_*, x1 as rx_escape gives them: one item of a class, or NOT_MINE
.p2align 2
rx_item:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #RX_P]
    ldrb w10, [x9]
    cmp w10, #'\\'
    b.eq 1f
    bl rx_char
    mov x1, x0
    mov x0, #RE_LITERAL
    b 9f
1:  bl rx_escape
9:  ldp x29, x30, [sp], #16
    ret

// rx_class(x0 = rx, at [) -> 0 or NOT_MINE
.p2align 2
rx_class:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x9, x10, [x19, #RX_P]
    sub x0, x10, x9
    lsl x0, x0, #3
    add x0, x0, #RC_RANGES
    bl SYM(arena_alloc)
    mov x20, x0                     // the class
    ldp x21, x22, [x19, #RX_P]      // x22: the pattern's end
    add x21, x21, #1
    cmp x21, x22
    b.hs 95f
    ldrb w9, [x21]
    cmp w9, #'^'
    b.ne 1f
    mov x9, #RC_NOT
    str x9, [x20, #RC_FLAGS]
    add x21, x21, #1
1:  cmp x21, x22                    // any number of - at the beginning
    b.hs 95f
    ldrb w9, [x21]
    cmp w9, #'-'
    b.ne 2f
    bl rx_add_self
    b 1b
2:  ldr x10, [x20, #RC_COUNT]
    cbnz x10, 3f
    cmp w9, #']'                    // and ] as the first one
    b.ne 3f
    bl rx_add_self
3:  cmp x21, x22
    b.hs 95f
    ldrb w9, [x21]
    cmp w9, #']'
    b.eq 7f
    cmp w9, #'['
    b.eq 95f
    add x10, x21, #1
    cmp x10, x22
    b.hs 95f
    ldrb w10, [x10]
    cmp w9, w10
    b.ne 31f
    cmp w9, #'&'
    b.eq 95f
    cmp w9, #'-'
    b.eq 95f
    cmp w9, #'~'
    b.eq 95f
31: str x21, [x19, #RX_P]
    mov x0, x19
    bl rx_item
    tbnz x0, #63, 95f
    cmp x0, #RE_ASSERT
    b.eq 95f
    mov x23, x1
    ldr x21, [x19, #RX_P]
    cmp x21, x22
    b.hs 95f
    cmp x0, #RE_CLASS
    cset x11, eq
    ldrb w9, [x21]
    cmp w9, #'-'
    b.ne 5f
    add x10, x21, #1
    cmp x10, x22
    b.hs 95f
    ldrb w10, [x10]
    cmp w10, #']'
    b.eq 5f
    cmp w10, #'-'
    b.eq 5f
    cbnz x11, 95f                   // a range
    add x21, x21, #1
    str x21, [x19, #RX_P]
    mov x0, x19
    bl rx_item
    cbnz x0, 95f
    ldr x21, [x19, #RX_P]
    cmp w23, w1
    b.hi 95f
    mov w9, w23
    mov w10, w1
    bl rx_add
    b 3b
5:  cbnz x11, 6f
    mov w9, w23
    mov w10, w23
    bl rx_add
    b 3b
6:  ldr x9, [x20, #RC_FLAGS]
    orr x9, x9, x23
    str x9, [x20, #RC_FLAGS]
    b 3b
7:  add x21, x21, #1
    str x21, [x19, #RX_P]
    ldr x9, [x19, #RX_FLAGS]
    tst x9, #RF_I
    b.eq 8f
    ldr x9, [x20, #RC_FLAGS]
    orr x9, x9, #RC_FOLD
    str x9, [x20, #RC_FLAGS]
    ldr x9, [x20, #RC_COUNT]        // under (?i) only ASCII
    add x10, x20, #RC_RANGES
71: cbz x9, 8f
    ldr w11, [x10, #4]
    add x10, x10, #8
    sub x9, x9, #1
    cmp w11, #0x80
    b.lo 71b
    b 95f
8:  mov x0, x19
    mov w1, #RO_CLASS
    mov x2, x20
    bl rx_emit
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
rx_add_self:                        // the sign at x21, which is ASCII, and on
    mov w10, w9
    add x21, x21, #1
rx_add:                             // the range from w9 to w10
    ldr x11, [x20, #RC_COUNT]
    add x12, x20, #RC_RANGES
    add x12, x12, x11, lsl #3
    str w9, [x12]
    str w10, [x12, #4]
    add x11, x11, #1
    str x11, [x20, #RC_COUNT]
    ret

// rx_group(x0 = rx, at an opening bracket) -> 0 a group, 1 flags for what follows, or NOT_MINE
.p2align 2
rx_group:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x9, x10, [x19, #RX_P]
    ldr x20, [x19, #RX_FLAGS]       // those of the surroundings come back behind the group
    add x9, x9, #1
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #'?'
    b.ne 7f
    add x9, x9, #1
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #'P'
    b.ne 1f
    add x9, x9, #1
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #'<'
    b.ne 95f
1:  cmp w11, #'<'
    b.ne 3f
    ldr x11, [x19, #RX_NAMED]       // two with the same name are an error
    cbnz x11, 95f
    mov x11, #1
    str x11, [x19, #RX_NAMED]
    mov x12, #0                     // so long is the name
2:  add x9, x9, #1
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #'>'
    b.eq 25f
    add x12, x12, #1
    cmp w11, #'_'
    b.eq 2b
    orr w13, w11, #0x20
    sub w13, w13, #'a'
    cmp w13, #25
    b.ls 2b
    cmp x12, #1
    b.eq 95f
    sub w13, w11, #'0'
    cmp w13, #9
    b.ls 2b
    b 95f
25: cbz x12, 95f
    add x9, x9, #1
    b 7f
3:  mov x21, x20                    // flags
    mov x12, #0                     // 1 behind a -
    mov x13, #0                     // those that were named, and 256 for the -
4:  cmp x9, x10
    b.hs 95f
    ldrb w11, [x9], #1
    cmp w11, #')'
    b.eq 6f
    cmp w11, #':'
    b.eq 6f
    cmp w11, #'-'
    b.ne 41f
    cbnz x12, 95f
    mov x12, #1
    mov x14, #0
    b 4b
41: mov x14, #RF_I
    cmp w11, #'i'
    b.eq 5f
    mov x14, #RF_M
    cmp w11, #'m'
    b.eq 5f
    mov x14, #RF_S
    cmp w11, #'s'
    b.eq 5f
    mov x14, #8
    cmp w11, #'U'
    b.eq 5f
    mov x14, #16
    cmp w11, #'u'
    b.ne 95f
    cbnz x12, 95f                   // without Unicode
5:  tst x13, x14
    b.ne 95f
    orr x13, x13, x14
    orr x21, x21, x14
    cbz x12, 4b
    bic x21, x21, x14
    b 4b
6:  cbz x12, 61f                    // a - with nothing behind it
    cbz x14, 95f
61: cmp w11, #')'
    b.ne 62f
    cbz x13, 95f
    str x9, [x19, #RX_P]
    str x21, [x19, #RX_FLAGS]
    mov x0, #1
    b 99f
62: str x21, [x19, #RX_FLAGS]
7:  str x9, [x19, #RX_P]
    mov x0, x19
    bl rx_branches
    cbnz x0, 95f
    ldp x9, x10, [x19, #RX_P]
    cmp x9, x10
    b.hs 95f                        // there is no closing bracket
    add x9, x9, #1
    str x9, [x19, #RX_P]
    str x20, [x19, #RX_FLAGS]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rx_number(x0 = rx) -> a number up to 99999, or NOT_MINE where there is none
.p2align 2
rx_number:
    ldp x9, x10, [x0, #RX_P]
    mov x11, #0
    mov x12, #0
1:  cmp x9, x10
    b.hs 2f
    ldrb w13, [x9]
    sub w13, w13, #'0'
    cmp w13, #9
    b.hi 2f
    mov x14, #10
    mul x11, x11, x14
    add x11, x11, x13
    add x9, x9, #1
    add x12, x12, #1
    cmp x12, #5
    b.ls 1b
    mov x12, #0
2:  str x9, [x0, #RX_P]
    mov x0, #NOT_MINE
    cbz x12, 3f
    mov x0, x11
3:  ret

// rx_branches(x0 = rx) -> 0 or NOT_MINE: all up to a closing bracket or the end, which stays where it is
.p2align 2
rx_branches:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] this step's op
    mov x19, x0
    ldr x9, [x19, #RX_DEPTH]
    add x9, x9, #1
    str x9, [x19, #RX_DEPTH]
    cmp x9, #RX_DEEPEST
    b.hi 95f
    ldr x20, [x19, #RX_COUNT]       // this branch begins here
    mov x21, #-1                    // the last jump that goes to the end, once that is known. Each names the one before it
    mov x22, #-1                    // what was read last begins here
1:  ldp x9, x10, [x19, #RX_P]
    cmp x9, x10
    b.hs 8f
    ldrb w11, [x9]
    cmp w11, #')'
    b.eq 8f
    cmp w11, #'|'
    b.ne 2f
    add x9, x9, #1
    str x9, [x19, #RX_P]
    ldr x9, [x19, #RX_COUNT]
    sub x2, x9, x20
    add x2, x2, #2
    mov x0, x19
    mov x1, x20
    bl rx_split_at
    cbnz x0, 95f
    mov x0, x19
    mov w1, #RO_JUMP
    mov x2, x21
    bl rx_emit
    cbnz x0, 95f
    ldr x20, [x19, #RX_COUNT]
    sub x21, x20, #1
    mov x22, #-1
    b 1b

2:  cmp w11, #'*'                   // repetitions
    b.eq 3f
    cmp w11, #'+'
    b.eq 3f
    cmp w11, #'?'
    b.eq 3f
    cmp w11, #'{'
    b.ne 5f
    add x9, x9, #1
    str x9, [x19, #RX_P]
    mov x0, x19
    bl rx_number
    tbnz x0, #63, 95f
    mov x23, x0
    mov x24, x0
    ldp x9, x10, [x19, #RX_P]
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #','
    b.ne 25f
    add x9, x9, #1
    str x9, [x19, #RX_P]
    mov x24, #-1
    cmp x9, x10
    b.hs 95f
    ldrb w11, [x9]
    cmp w11, #'}'
    b.eq 25f
    mov x0, x19
    bl rx_number
    tbnz x0, #63, 95f
    mov x24, x0
    cmp x23, x24
    b.hi 95f
    ldp x9, x10, [x19, #RX_P]
    cmp x9, x10
    b.hs 95f
25: ldrb w11, [x9]
    cmp w11, #'}'
    b.ne 95f
    b 4f
3:  mov x23, #0
    mov x24, #-1
    cmp w11, #'*'
    b.eq 4f
    mov x23, #1
    cmp w11, #'+'
    b.eq 4f
    mov x23, #0
    mov x24, #1
4:  add x9, x9, #1                  // ? behind it makes it lazy
    cmp x9, x10
    b.hs 41f
    ldrb w11, [x9]
    cmp w11, #'?'
    cinc x9, x9, eq
41: str x9, [x19, #RX_P]
    tbnz x22, #63, 95f              // there is nothing to repeat
    mov x0, x19
    mov x1, x22
    mov x2, x23
    mov x3, x24
    bl rx_repeat
    cbnz x0, 95f
    b 1b

5:  ldr x22, [x19, #RX_COUNT]
    mov x0, x19
    cmp w11, #'('
    b.ne 51f
    bl rx_group
    cbz x0, 1b
    mov x22, #-1
    cmp x0, #1
    b.eq 1b
    b 95f
51: cmp w11, #'['
    b.ne 52f
    bl rx_class
    cbnz x0, 95f
    b 1b
52: cmp w11, #'\\'
    b.ne 53f
    bl rx_escape
    tbnz x0, #63, 95f
    cbz x0, 7f
    mov x2, x1
    mov w1, #RO_ASSERT
    cmp x0, #RE_ASSERT
    b.eq 6f
    str x2, [sp, #64]               // \w and the like: a class with nothing else
    mov x0, #RC_RANGES
    bl SYM(arena_alloc)
    ldr x9, [sp, #64]
    str x9, [x0, #RC_FLAGS]
    mov x2, x0
    mov w1, #RO_CLASS
    b 6f
53: ldr x12, [x19, #RX_FLAGS]
    cmp w11, #'.'
    b.ne 54f
    mov w1, #RO_ANY
    mov w9, #RO_ALL
    tst x12, #RF_S
    csel w1, w1, w9, eq
    mov x2, #0
    b 55f
54: mov x2, #RA_START
    mov x9, #RA_LINE_START
    cmp w11, #'^'
    b.eq 541f
    mov x2, #RA_END
    mov x9, #RA_LINE_END
    cmp w11, #'$'
    b.ne 56f
541:
    tst x12, #RF_M
    csel x2, x2, x9, eq
    mov w1, #RO_ASSERT
55: ldr x9, [x19, #RX_P]
    add x9, x9, #1
    str x9, [x19, #RX_P]
6:  mov x0, x19
    bl rx_emit
    cbnz x0, 95f
    b 1b
56: bl rx_char                      // RX_P stands first in rx
    mov x1, x0
7:  mov x2, x1                      // a character as it is
    mov w1, #RO_CHAR
    ldr x12, [x19, #RX_FLAGS]
    tst x12, #RF_I
    b.eq 6b
    cmp x2, #0x80
    b.hs 95f
    orr w9, w2, #0x20
    sub w10, w9, #'a'
    cmp w10, #25
    b.hi 6b
    mov w1, #RO_FOLD
    mov w2, w9
    b 6b

8:  ldr x9, [x19, #RX_CODE]         // the jumps behind the branches
    ldr x10, [x19, #RX_COUNT]
81: tbnz x21, #63, 82f
    add x11, x9, x21, lsl #4
    sub x12, x10, x21
    str w12, [x11, #RI_X]
    ldr x21, [x11, #RI_Y]
    b 81b
82: ldr x9, [x19, #RX_DEPTH]
    sub x9, x9, #1
    str x9, [x19, #RX_DEPTH]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rx_holds(x0 = assertion, x1 = the character before, x2 = the one here; -1 where there is none) -> 1 or 0
.p2align 2
rx_holds:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x2
    cmp x19, #RA_WORD
    b.hs 3f
    cmp x19, #RA_LINE_START
    b.hi 2f
    b.eq 1f
    cmp x19, #RA_START
    csel x1, x1, x2, eq
    b 21f
1:  mov x20, x1                     // the beginning of a line
2:  mov x1, x20
    mov x0, #1
    cmp x20, #10
    b.eq 9f
21: cmn x1, #1
    cset x0, eq
    b 9f
3:  mov x21, #0
    tbnz x1, #63, 31f
    mov x0, x1
    bl rx_word
    mov x21, x0                     // before
31: mov x0, #0
    tbnz x20, #63, 32f
    mov x0, x20
    bl rx_word                      // here
32: eor x9, x0, x21
    cmp x19, #RA_WORD_START
    b.eq 4f
    b.hi 5f
    and x10, x19, #1                // RA_NOT_WORD is odd
    eor x0, x9, x10
    b 9f
4:  and x0, x9, x0
    b 9f
5:  and x0, x9, x21
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rx_takes(x0 = step, x1 = character) -> 1 the step takes it
.p2align 2
rx_takes:
    ldr w9, [x0, #RI_OP]
    ldr x10, [x0, #RI_Y]
    cmp w9, #RO_CLASS
    b.eq 4f
    cmp w9, #RO_ALL
    b.eq 3f
    cmp w9, #RO_ANY
    b.eq 2f
    cbz w9, 1f
    mov w11, #0x212a                // (?i)
    cmp w1, w11
    mov w11, #'k'
    csel w1, w11, w1, eq
    cmp w1, #0x17f
    mov w11, #'s'
    csel w1, w11, w1, eq
    sub w11, w1, #'A'
    cmp w11, #25
    b.hi 1f
    add w1, w1, #0x20
1:  cmp x1, x10
    cset x0, eq
    ret
2:  cmp x1, #10
    cset x0, ne
    ret
3:  mov x0, #1
    ret
4:  mov x0, x10
    b rx_in_class

// int64_t regex_match(const uint8_t *pattern, uint64_t n, const uint8_t *text, uint64_t m): 1 the text has a match, 0 it has none, or NOT_MINE.
// Both are sound UTF-8.
#define RM_FRAME (160 + RX_SIZE)
FN(regex_match)
    sub sp, sp, #RM_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] where the text is read  [sp, #104] its end  [sp, #112] the character before  [sp, #120] the one here, or -1
    // [sp, #128] this place's number  [sp, #160] the reader
    add x3, x2, x3
    stp x2, x3, [sp, #96]
    mov x9, #RX_LONGEST
    cmp x1, x9
    b.hi 95f
    add x19, sp, #160
    add x1, x0, x1
    stp x0, x1, [x19, #RX_P]
    str xzr, [x19, #RX_COUNT]
    stp xzr, xzr, [x19, #RX_FLAGS]
    str xzr, [x19, #RX_DEPTH]
    mov x0, #((RX_MOST + 1) * RI_SIZE)
    bl SYM(arena_alloc)
    str x0, [x19, #RX_CODE]
    mov x0, x19
    bl rx_branches
    cbnz x0, 95f
    ldp x9, x10, [x19, #RX_P]
    cmp x9, x10
    b.lo 95f                        // a closing bracket too many
    ldr x20, [x19, #RX_CODE]
    ldr x21, [x19, #RX_COUNT]
    add x9, x20, x21, lsl #4
    mov w10, #RO_MATCH
    str w10, [x9, #RI_OP]
    add x21, x21, #1                // steps
    mov x9, #0                      // large ones
    mov x10, x20
    mov x11, x21
1:  ldr w12, [x10], #RI_SIZE
    sub w12, w12, #RO_ANY
    cmp w12, #(RO_CLASS - RO_ANY)
    cinc x9, x9, ls
    subs x11, x11, #1
    b.ne 1b
    cmp x9, #RX_MOST_CLASSES
    b.hi 95f

    lsl x0, x21, #4                 // four lists of u32: the steps to look at, those that wait for a character, those behind it, and when each was seen
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x22, x21, lsl #2
    add x24, x23, x21, lsl #2
    add x25, x24, x21, lsl #2
    mov x26, #0                     // so many go on from the last character
    mov x9, #-1
    str x9, [sp, #112]
    str xzr, [sp, #128]

2:  mov x0, #-1                     // the next character
    ldp x9, x10, [sp, #96]
    cmp x9, x10
    b.hs 21f
    add x0, sp, #96
    bl rx_char
    mov w0, w0
21: str x0, [sp, #120]
    ldr x9, [sp, #128]
    add x9, x9, #1
    str x9, [sp, #128]
    str wzr, [x22]                  // a match can begin at each place
    str w9, [x25]
    mov x27, #1                     // so many to look at
    mov x28, #0                     // so many wait
    mov x10, #0
22: cmp x10, x26
    b.hs 3f
    ldr w11, [x24, x10, lsl #2]
    add x10, x10, #1
    ldr w12, [x25, x11, lsl #2]
    cmp w12, w9
    b.eq 22b
    str w9, [x25, x11, lsl #2]
    str w11, [x22, x27, lsl #2]
    add x27, x27, #1
    b 22b
3:  cbz x27, 5f
    sub x27, x27, #1
    ldr w19, [x22, x27, lsl #2]
    add x10, x20, x19, lsl #4
    ldr w11, [x10, #RI_OP]
    cmp w11, #RO_LAST_EATS
    b.hi 31f
    str w19, [x23, x28, lsl #2]
    add x28, x28, #1
    b 3b
31: cmp w11, #RO_MATCH
    b.eq 8f
    cmp w11, #RO_ASSERT
    b.eq 32f
    ldrsw x9, [x10, #RI_X]
    add x9, x9, x19
    cmp w11, #RO_JUMP
    b.eq 33f
    ldr x11, [x10, #RI_Y]
    add x19, x11, x19               // a split: both ways
    ldr x11, [sp, #128]
    bl rx_look
    mov x9, x19
    b 33f
32: ldr x0, [x10, #RI_Y]
    ldr x1, [sp, #112]
    ldr x2, [sp, #120]
    bl rx_holds
    cbz x0, 3b
    add x9, x19, #1
33: ldr x11, [sp, #128]
    bl rx_look
    b 3b

5:  ldr x27, [sp, #120]
    str x27, [sp, #112]
    tbnz x27, #63, 7f               // the text's end, and no match
    mov x26, #0
    mov x19, #0
51: cmp x19, x28
    b.hs 2b
    ldr w9, [x23, x19, lsl #2]
    add x0, x20, x9, lsl #4
    mov x1, x27
    bl rx_takes
    ldr w9, [x23, x19, lsl #2]
    add x19, x19, #1
    cbz x0, 51b
    add w9, w9, #1
    str w9, [x24, x26, lsl #2]
    add x26, x26, #1
    b 51b

7:  mov x0, #0
    b 99f
8:  mov x0, #1
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RM_FRAME
    ret
rx_look:                            // the step x9 is looked at, too, if it hasn't been at the place with the number x11
    ldr w10, [x25, x9, lsl #2]
    cmp w10, w11
    b.eq 1f
    str w11, [x25, x9, lsl #2]
    str w9, [x22, x27, lsl #2]
    add x27, x27, #1
1:  ret
END(regex_match)

NOTE_STACK
