// uni.S (arm64): what characters are: how many columns they take, alone and in a text, which ones are the same without case, their small and
// capital letters, and which ones Rust prints as they are. Every text here is UTF-8. The table is made by tools/uni_table.rs, from the crates that br is built with.
#include "asm.h"
#include "layout.h"
#include "uni.h"

// The kind of a character: its columns in bits 0 and 1, then these, then unicode-width's WidthInfo from bit 16 on
#define UN_EMOJI 4         /* an emoji if U+FE0F follows (starts_emoji_presentation_seq) */
#define UN_TEXT 8          /* one column if U+FE0E follows (starts_non_ideographic_text_presentation_seq) */
#define UN_BASE 16         /* is_emoji_modifier_base */
#define UN_LAM 32          /* is_joining_group_lam */
#define UN_LIGATES 64      /* is_ligature_transparent */
#define UN_ZERO 128        /* is_transparent_zero_width */
#define UN_CASED 512       /* is_cased */
#define UN_IGNORED 1024    /* is_case_ignorable */
#define UN_WORD 2048       /* \w of the crate regex */
#define UN_PLAIN 256       /* Debug doesn't escape it, if it is no quote and no backslash */

#define WI_LINE_FEED 1     /* WidthInfo */
#define WI_EMOJI_MODIFIER 2
#define WI_EMOJI 5
#define WI_ZWJ_EMOJI 0x1006
#define WI_ALEF 0x30ff
#define WI_LIGATES 0x2000  /* bits of it */
#define WI_VS16 0x8000

RODATA
.p2align 2
un_ranges: UNI_RANGES
un_kinds:  UNI_KINDS
un_folds:  UNI_FOLDS
un_lower:  UNI_LOWER
un_upper:  UNI_UPPER
un_special: UNI_SPECIAL

// What a character behind another one makes of it (lookup.rs width_in_generic): if the state is `info` and this character is from first to
// last, it takes so many columns, and `then` is the state for the one before it
.macro MEETS info, first, last, columns, then
    .long (\info) | (\then) << 16, \first, \last, \columns
.endm
un_meets:
    MEETS 2, 0x200d, 0x200d, 0, WI_ZWJ_EMOJI            // an emoji, or what looks like one, behind a joiner
    MEETS 4, 0x200d, 0x200d, 0, WI_ZWJ_EMOJI
    MEETS 5, 0x200d, 0x200d, 0, WI_ZWJ_EMOJI
    MEETS 0xa, 0x200d, 0x200d, 0, WI_ZWJ_EMOJI
    MEETS 0xb, 0x200d, 0x200d, 0, WI_ZWJ_EMOJI
    MEETS WI_ZWJ_EMOJI, 0x20e3, 0x20e3, 0, 0x1007
    MEETS WI_ZWJ_EMOJI, 0x1f3fb, 0x1f3ff, 0, WI_EMOJI_MODIFIER
    MEETS WI_ZWJ_EMOJI, 0x1f1e6, 0x1f1ff, 1, 9
    MEETS WI_ZWJ_EMOJI, 0xe007f, 0xe007f, 0, 0x10
    MEETS 3, 0x1f1e6, 0x1f1ff, 1, 4                     // flags: two letters
    MEETS 4, 0x1f1e6, 0x1f1ff, 1, 4
    MEETS 9, 0x1f1e6, 0x1f1ff, -1, 0xa
    MEETS 0xb, 0x1f1e6, 0x1f1ff, -1, 0xa
    MEETS 0xa, 0x1f1e6, 0x1f1ff, 3, 0xb
    MEETS 0x10, 0xe0061, 0xe007a, 0, 0x19               // flags: a name in tags
    MEETS 0x19, 0xe0061, 0xe007a, 0, 0x1a
    MEETS 0x1a, 0xe0061, 0xe007a, 0, 0x1b
    MEETS 0x1b, 0xe0061, 0xe007a, 0, 0x1c
    MEETS 0x1c, 0xe0061, 0xe007a, 0, 0x1d
    MEETS 0x1d, 0xe0061, 0xe007a, 0, 0x1e
    MEETS 0x10, 0xe0030, 0xe0039, 0, 0x11
    MEETS 0x19, 0xe0030, 0xe0039, 0, 0x11
    MEETS 0x1a, 0xe0030, 0xe0039, 0, 0x11
    MEETS 0x1b, 0xe0030, 0xe0039, 0, 0x11
    MEETS 0x1c, 0xe0030, 0xe0039, 0, 0x11
    MEETS 0x11, 0xe0030, 0xe0039, 0, 0x12
    MEETS 0x12, 0xe0030, 0xe0039, 0, 0x13
    MEETS 0x13, 0x1f3f4, 0x1f3f4, 0, WI_EMOJI
    MEETS 0x1b, 0x1f3f4, 0x1f3f4, 0, WI_EMOJI
    MEETS 0x1c, 0x1f3f4, 0x1f3f4, 0, WI_EMOJI
    MEETS 0x1d, 0x1f3f4, 0x1f3f4, 0, WI_EMOJI
    MEETS 0x1e, 0x1f3f4, 0x1f3f4, 0, WI_EMOJI
    MEETS 0x20, 0x16d63, 0x16d63, 0, 0                  // Kirat Rai vowels
    MEETS 0x20, 0x16d67, 0x16d67, 0, 0x21
    MEETS 0x20, 0x16d68, 0x16d68, 1, 0x20
    MEETS 0x20, 0x16d69, 0x16d69, 0, 0
    MEETS 0x21, 0x16d63, 0x16d63, 0, 0
    MEETS 0x3c00, 0x5d0, 0x5d0, 0, 0                    // Hebrew alef, a joiner, lamed
    MEETS 0x3c01, 0x1a17, 0x1a17, 0, 0x3c02             // Buginese
    MEETS 0x3c02, 0x1a15, 0x1a15, 0, 0
    MEETS 0x3803, 0x2d7f, 0x2d7f, 1, 0x3c04             // Tifinagh
    MEETS 0x3c03, 0x2d7f, 0x2d7f, 1, 0x3c04
    MEETS 0x3c03, 0x2d31, 0x2d65, 0, 0
    MEETS 0x3c03, 0x2d6f, 0x2d6f, 0, 0
    MEETS 0x3c04, 0x2d31, 0x2d65, -1, 0
    MEETS 0x3c04, 0x2d6f, 0x2d6f, -1, 0
    MEETS 0x3c05, 0xa4f8, 0xa4fb, 0, 0                  // Lisu
    MEETS 0x3c06, 0x10c32, 0x10c32, 0, 0                // Old Turkic
    MEETS 0x3c07, 0x17d2, 0x17d2, -1, 0                 // Khmer
    .long 0, 0, 0, 0                                    // no state is 0 here
un_dots: .ascii "..."

TEXT

// uint64_t uni_kind(uint32_t c): the word that the table has for a character. Changes x0 to x5
FN(uni_kind)
    lsl w0, w0, #8
    orr w0, w0, #255
    ADDR x1, un_ranges
    mov x2, #0                      // the last range that begins at or before it is in [x2, x3)
    mov x3, #UNI_NRANGES
1:  sub x4, x3, x2
    cmp x4, #1
    b.ls 2f
    add x4, x2, x4, lsr #1
    ldr w5, [x1, x4, lsl #2]
    cmp w5, w0
    csel x2, x4, x2, ls
    csel x3, x3, x4, ls
    b 1b
2:  ldr w2, [x1, x2, lsl #2]
    and x2, x2, #255
    ADDR x1, un_kinds
    ldr w0, [x1, x2, lsl #2]
    ret
END(uni_kind)

// uint64_t uni_columns(uint32_t c): the columns of a character by itself, 0 for a control character (UnicodeWidthChar::width, or 0)
FN(uni_columns)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp w0, #32
    b.lo 1f
    cmp w0, #127
    b.lo 2f
    cmp w0, #160
    b.lo 1f
    bl SYM(uni_kind)
    and x0, x0, #3
    b 3f
1:  mov x0, #0
    b 3f
2:  mov x0, #1
3:  ldp x29, x30, [sp], #16
    ret
END(uni_columns)

// uint64_t uni_is_plain(uint32_t c): 1 if Rust's Debug prints it as it is and doesn't escape it. The quotes and the backslash are plain here
FN(uni_is_plain)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(uni_kind)
    lsr x0, x0, #8
    and x0, x0, #1
    ldp x29, x30, [sp], #16
    ret
END(uni_is_plain)

// un_run(w0 = a character, x1 = runs of uni.h, x3 = how many): w0 = what it becomes, or itself. Changes x0 to x7. Leaf
un_run:
    lsl w6, w0, #11
    mov w7, #0x7ff
    orr w6, w6, w7
    mov x2, #0                      // the last run that begins at or before it is in [x2, x3)
2:  sub x4, x3, x2
    cmp x4, #1
    b.ls 3f
    add x4, x2, x4, lsr #1
    lsl x5, x4, #3
    ldr w5, [x1, x5]
    cmp w5, w6
    csel x2, x4, x2, ls
    csel x3, x3, x4, ls
    b 2b
3:  add x1, x1, x2, lsl #3
    ldp w2, w3, [x1]
    lsr w4, w2, #11
    subs w4, w0, w4
    b.lo 9f
    tbz w2, #0, 4f                  // every second one?
    tbnz w4, #0, 9f
    lsr w4, w4, #1
4:  lsr w2, w2, #1
    and w2, w2, #0x3ff
    cmp w4, w2
    b.hs 9f
    add w0, w0, w3
9:  ret

// uint32_t uni_fold(uint32_t c): the first of all characters that are the same without case, as the crate regex counts them: two characters
// are the same if this gives the same for both. Changes x0 to x7
FN(uni_fold)
    sub w1, w0, #'a'
    cmp w1, #25
    b.hi 1f
    sub w0, w0, #32
    ret
1:  cmp w0, #128
    b.lo 9f
    ADDR x1, un_folds
    mov x3, #UNI_NFOLDS
    b un_run
9:  ret
END(uni_fold)

// int64_t text_width(const uint8_t *p, uint64_t n): the columns that a text takes, where a character's depend on what is behind it
// (UnicodeWidthStr::width). A control character counts 1. The crate goes from the end to the beginning, and so does this.
//   x19 where it begins  x20 here  x21 the columns so far  w22 the state (WidthInfo)  w23 the character  w24 its kind
FN(text_width)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x20, x0, x1
    mov x21, #0
    mov w22, #0
1:  cmp x20, x19
    b.ls 90f
    sub x20, x20, #1
    ldrb w23, [x20]
    tbnz w23, #7, 2f
    cbnz w22, 10f
    add x21, x21, #1                // most characters end here
    cmp w23, #'\n'
    cset w22, eq
    b 1b
2:  mov w9, #0                      // more bytes: the last one first
    mov w10, #0
3:  tbnz w23, #6, 4f                // the first one
    and w11, w23, #63
    lsl w11, w11, w10
    orr w9, w9, w11
    add w10, w10, #6
    cmp x20, x19
    b.ls 90f
    sub x20, x20, #1
    ldrb w23, [x20]
    b 3b
4:  mov w11, #63                    // 5, 4 or 3 bits of it
    mov w12, #6
    udiv w12, w10, w12
    lsr w11, w11, w12
    and w23, w23, w11
    lsl w23, w23, w10
    orr w23, w23, w9
10: mov w0, w23
    bl SYM(uni_kind)
    mov w24, w0
    tbz w22, #15, 20f               // is_emoji_presentation
    tbz w24, #2, 11f                // UN_EMOJI
    mov w9, #0xb000
    and w9, w22, w9
    mov w10, #0x9000
    cmp w9, w10
    mov x9, #2
    csel x9, xzr, x9, eq
    add x21, x21, x9
    mov w22, #WI_EMOJI
    b 1b
11: and w9, w22, #0x7fff
    tst w22, #WI_LIGATES
    csel w22, w9, wzr, ne
20: cmp w23, #0xa0
    b.hi 30f
    cmp w23, #'\n'
    b.ne 21f
    mov w22, #WI_LINE_FEED
    b 22f
21: cmp w23, #'\r'
    mov w9, w22
    mov w22, #0
    b.ne 22f
    cmp w9, #WI_LINE_FEED
    b.eq 1b
22: add x21, x21, #1
    b 1b
30: cbz w22, 80f
    and w12, w22, #WI_LIGATES
    mov w9, #0xfe0f
    cmp w23, w9
    b.ne 31f
    mov w9, #0x9000                 // set_emoji_presentation
    and w9, w22, w9
    mov w10, #0x1000
    cmp w9, w10
    mov w10, #WI_VS16
    orr w11, w22, w10
    csel w10, w11, w10, eq
    cmp w12, #0
    csel w22, w11, w10, ne
    b 1b
31: mov w9, #0xfe01
    cmp w23, w9
    mov w10, #0x200                 // set_vs1_2_3
    b.eq 32f
    mov w9, #0xfe0e
    cmp w23, w9
    mov w10, #0x4000                // set_text_presentation
    b.ne 33f
32: orr w11, w22, w10
    cmp w12, #0
    csel w22, w11, w10, ne
    b 1b
33: tbz w22, #14, 34f               // is_text_presentation
    tbnz w24, #3, 60f               // UN_TEXT: 1, and nothing special
    and w22, w22, #0xffffbfff
34: tbz w22, #9, 35f                // is_vs1_2_3: the four quotation marks
    mov w9, #0x2018
    sub w9, w23, w9
    and w9, w9, #0xfffffffb         // 2018, 2019, 201c, 201d
    cmp w9, #1
    b.ls 61f
    and w22, w22, #0xfffffdff
35: tbz w22, #11, 36f               // is_ligature_transparent
    mov w9, #0x200d
    cmp w23, w9
    b.ne 351f
    orr w22, w22, #0x400            // set_zwj_bit
    b 1b
351: tbnz w24, #6, 1b               // UN_LIGATES
36: mov w9, #WI_ALEF
    cmp w22, w9
    b.ne 37f
    tbnz w24, #5, 62f               // UN_LAM: together they are one
    tbnz w24, #7, 1b                // UN_ZERO
    b 80f
37: cmp w22, #WI_EMOJI_MODIFIER
    b.ne 38f
    tbnz w24, #4, 63f               // UN_BASE
38: mov w9, #WI_ZWJ_EMOJI
    cmp w22, w9
    b.ne 39f
    lsr w9, w24, #16
    cmp w9, #WI_EMOJI
    b.eq 63f
39: ADDR x9, un_meets
40: ldr w10, [x9]
    cbz w10, 80f
    and w11, w10, #0xffff
    cmp w11, w22
    b.ne 41f
    ldp w11, w12, [x9, #4]
    cmp w23, w11
    b.lo 41f
    cmp w23, w12
    b.ls 42f
41: add x9, x9, #16
    b 40b
42: ldrsw x11, [x9, #12]
    add x21, x21, x11
    lsr w22, w10, #16
    b 1b
60: add x21, x21, #1
    mov w22, #0
    b 1b
61: add x21, x21, #2
62: mov w22, #0
    b 1b
63: mov w22, #WI_EMOJI
    b 1b
80: and x9, x24, #3
    add x21, x21, x9
    lsr w22, w24, #16
    b 1b
90: mov x0, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(text_width)

// uint64_t uni_char(const uint8_t *p): the character that begins there in bits 0 to 31, and how many bytes it has from bit 32 on.
// Changes x0 to x3
FN(uni_char)
    ldrb w1, [x0]
    mov x2, #1
    cmp w1, #0xc0
    b.lo 4f
    ldrb w3, [x0, #1]
    and w3, w3, #63
    mov x2, #2
    cmp w1, #0xe0
    b.hs 1f
    and w1, w1, #31
    orr w1, w3, w1, lsl #6
    b 4f
1:  orr w1, w3, w1, lsl #6
    ldrb w3, [x0, #2]
    and w3, w3, #63
    orr w1, w3, w1, lsl #6
    mov x2, #3
    tbnz w1, #16, 2f                // of the first byte 111xxxxx are left there, and bit 4 of them says that a fourth byte follows
    and w1, w1, #0xffff
    b 4f
2:  ldrb w3, [x0, #3]
    and w3, w3, #63
    orr w1, w3, w1, lsl #6
    and w1, w1, #0x1fffff
    mov x2, #4
4:  mov w1, w1
    orr x0, x1, x2, lsl #32
    ret
END(uni_char)

// uint64_t uni_step(const uint8_t *p): uni_char, and from bit 40 on how many columns the character takes. A control character takes none
FN(uni_step)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(uni_char)
    mov x19, x0
    bl SYM(uni_columns)
    orr x0, x19, x0, lsl #40
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(uni_step)

// uint64_t text_cells(const uint8_t *p, uint64_t n): the columns of a text, each character for itself (rich_rust's cells.rs cell_len)
FN(text_cells)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, #0
1:  cmp x19, x20
    b.hs 3f
    ldrb w9, [x19]
    tbnz w9, #7, 2f
    add x19, x19, #1
    sub w9, w9, #32
    cmp w9, #95
    cinc x21, x21, lo
    b 1b
2:  mov x0, x19
    bl SYM(uni_step)
    lsr x9, x0, #40
    add x21, x21, x9
    lsr x0, x0, #32
    and x0, x0, #7
    add x19, x19, x0
    b 1b
3:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_cells)

// uint64_t text_fits(const uint8_t *p, uint64_t n, uint64_t width): how many bytes from the start fit into so many columns
FN(text_fits)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    mov x22, x0
1:  cmp x19, x20
    b.hs 2f
    mov x0, x19
    bl SYM(uni_step)
    lsr x9, x0, #40
    cmp x9, x21
    b.hi 2f
    sub x21, x21, x9
    lsr x0, x0, #32
    and x0, x0, #7
    add x19, x19, x0
    b 1b
2:  sub x0, x19, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_fits)

// void text_cut(const STR *text, uint64_t width, STR *out): a title for so many columns, with "..." at the end if it was longer
// (format/text.rs truncate_title). The text is clean already
FN(text_cut)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]
    mov x21, x1
    mov x22, x2
    cbz x21, 3f
    mov x0, x19
    mov x1, x20
    bl SYM(text_width)
    cmp x0, x21
    b.ls 4f
    cmp x21, #3
    b.ls 2f
    mov x0, x19
    mov x1, x20
    sub x2, x21, #3
    bl SYM(text_fits)
    mov x20, x0
    add x0, x20, #3
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, x20
1:  cbz x10, 11f
    ldrb w11, [x19], #1
    strb w11, [x9], #1
    sub x10, x10, #1
    b 1b
11: mov w11, #'.'
    strb w11, [x9]
    strb w11, [x9, #1]
    strb w11, [x9, #2]
    mov x19, x0
    add x20, x20, #3
    b 4f
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(text_fits)
    mov x20, x0
    b 4f
3:  mov x20, #0
4:  stp x19, x20, [x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_cut)

// un_put(x0 = where, w1 = a character): writes it there as UTF-8. x0 = behind it. Changes x0 to x2. Leaf
un_put:
    cmp w1, #0x80
    b.hs 1f
    strb w1, [x0], #1
    ret
1:  cmp w1, #0x800
    b.hs 2f
    lsr w2, w1, #6
    orr w2, w2, #0xc0
    strb w2, [x0], #1
    b 5f
2:  lsr w2, w1, #16
    cbnz w2, 3f
    lsr w2, w1, #12
    orr w2, w2, #0xe0
    strb w2, [x0], #1
    b 4f
3:  lsr w2, w1, #18
    orr w2, w2, #0xf0
    strb w2, [x0], #1
    lsr w2, w1, #12
    and w2, w2, #63
    orr w2, w2, #0x80
    strb w2, [x0], #1
4:  lsr w2, w1, #6
    and w2, w2, #63
    orr w2, w2, #0x80
    strb w2, [x0], #1
5:  and w2, w1, #63
    orr w2, w2, #0x80
    strb w2, [x0], #1
    ret

// void text_lower(const STR *text, STR *out): in small letters, all of Unicode, as Rust's str::to_lowercase does it. There is a NUL behind it
//   x19 here  x20 the end  x21 what is written next  x22 where the text begins  x23 where the answer begins  x24 out  x25 bytes of the character
FN(text_lower)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ldp x19, x20, [x0]
    mov x24, x1
    lsl x0, x20, #1                 // two bytes become three at the most
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x23, x0
    mov x22, x19
    add x20, x19, x20
1:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    tbnz w9, #7, 2f
    add x19, x19, #1
    sub w10, w9, #'A'
    add w11, w9, #32
    cmp w10, #26
    csel w9, w11, w9, lo
    strb w9, [x21], #1
    b 1b
2:  mov x0, x19
    bl SYM(uni_char)
    lsr x25, x0, #32
    mov w0, w0
    mov w9, #0x3a3
    cmp w0, w9
    b.eq 5f
    cmp w0, #0x130                  // the only one that becomes two
    b.eq 4f
    ADDR x1, un_lower
    mov x3, #UNI_NLOWER
    bl un_run
3:  mov w1, w0
    mov x0, x21
    bl un_put
    mov x21, x0
    add x19, x19, x25
    b 1b
4:  mov w9, #'i'
    strb w9, [x21], #1
    mov w0, #0x307
    b 3b
    // A sigma is another one at the end of a word: a letter before it and none behind it, whatever stands between that is ignored
5:  mov x25, x19
51: cmp x25, x22
    b.ls 58f
52: sub x25, x25, #1
    ldrb w9, [x25]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 52b
    mov x0, x25
    bl SYM(uni_char)
    mov w0, w0
    bl SYM(uni_kind)
    tbnz x0, #10, 51b               // UN_IGNORED
    tbz x0, #9, 58f                 // UN_CASED
    add x25, x19, #2
53: cmp x25, x20
    b.hs 57f
    mov x0, x25
    bl SYM(uni_char)
    lsr x9, x0, #32
    add x25, x25, x9
    mov w0, w0
    bl SYM(uni_kind)
    tbnz x0, #10, 53b
    tbnz x0, #9, 58f
57: mov w0, #0x3c2
    mov x25, #2
    b 3b
58: mov w0, #0x3c3
    mov x25, #2
    b 3b
9:  sub x21, x21, x23
    stp x23, x21, [x24]
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(text_lower)

// void text_upper(const STR *text, STR *out): in capital letters, all of Unicode, as Rust's str::to_uppercase does it. There is a NUL behind it
//   x19 here  x20 the end  x21 what is written next  x22 the answer  x23 out  x24 the characters of a letter that becomes more than one
FN(text_upper)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0]
    mov x23, x1
    add x0, x20, x20, lsl #1        // two bytes become six at the most
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, x0
    add x20, x19, x20
1:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    tbnz w9, #7, 2f
    add x19, x19, #1
    sub w10, w9, #'a'
    sub w11, w9, #32
    cmp w10, #26
    csel w9, w11, w9, lo
    strb w9, [x21], #1
    b 1b
2:  mov x0, x19
    bl SYM(uni_char)
    lsr x9, x0, #32
    add x19, x19, x9
    mov w0, w0
    ADDR x24, un_special
    mov w10, #UNI_NSPECIAL
3:  ldr w9, [x24], #16
    cmp w9, w0
    b.eq 5f
    b.hi 4f
    subs w10, w10, #1
    b.ne 3b
4:  ADDR x1, un_upper
    mov x3, #UNI_NUPPER
    bl un_run
    mov w1, w0
    mov x0, x21
    bl un_put
    mov x21, x0
    b 1b
5:  sub x24, x24, #12
    mov x0, x21
    ldr w1, [x24]
    bl un_put
    ldr w1, [x24, #4]
    bl un_put
    ldr w1, [x24, #8]
    cbz w1, 6f
    bl un_put
6:  mov x21, x0
    b 1b
9:  sub x21, x21, x22
    stp x22, x21, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(text_upper)

// void text_fold(const STR *text, STR *out): each character as the first that is the same without case, those of ASCII in small letters. Two
// texts are the same for the crate regex, with case_insensitive, if they are the same afterwards. There is a NUL behind it
FN(text_fold)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0]
    mov x23, x1
    lsl x0, x20, #1
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, x0
    add x20, x19, x20
1:  cmp x19, x20
    b.hs 9f
    ldrb w1, [x19]
    tbnz w1, #7, 2f
    add x19, x19, #1
    b 3f
2:  mov x0, x19
    bl SYM(uni_char)
    lsr x9, x0, #32
    add x19, x19, x9
    mov w0, w0
    bl SYM(uni_fold)
    mov w1, w0
3:  sub w9, w1, #'A'
    add w10, w1, #32
    cmp w9, #26
    csel w1, w10, w1, lo
    mov x0, x21
    bl un_put
    mov x21, x0
    b 1b
9:  sub x21, x21, x22
    stp x22, x21, [x23]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(text_fold)

// uint64_t text_ask(const STR *text, ASKED *out): what `br search` looks for, for text_has: without case, and behind it if any of its letters is
// outside ASCII, which is the answer, too. After that it may be ASCII: the Kelvin sign is a k
FN(text_ask)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    bl SYM(k_ascii)
    ldr x9, [x19, #8]
    cmp x0, x9
    cset x9, ne
    str x9, [x20, #16]
    mov x0, x19
    mov x1, x20
    bl SYM(text_fold)
    ldr x0, [x20, #16]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(text_ask)

// uint64_t text_has(const uint8_t *p, uint64_t n, const ASKED *asked): 1 if what is asked for is in it, as `br search` sees it. If that was
// ASCII, only the letters of ASCII are the same without case
FN(text_has)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    ldr x9, [x19, #16]
    cbz x9, 1f
    stp x0, x1, [sp, #32]
    add x0, sp, #32
    add x1, sp, #32
    bl SYM(text_fold)
    ldp x0, x1, [sp, #32]
1:  ldp x2, x3, [x19]
    bl SYM(k_has)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_has)

// void text_trim(STR *text): without the white space at both ends, as str::trim takes it off
FN(text_trim)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x0
    ldp x19, x20, [x0]
    add x20, x19, x20
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  mov x21, x20                    // back to where the last character begins
2:  cmp x21, x19
    b.ls 3f
    sub x21, x21, #1
    ldrb w9, [x21]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 2b
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbz x0, 3f
    mov x20, x21
    b 1b
3:  sub x20, x20, x19
    stp x19, x20, [x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_trim)

NOTE_STACK
