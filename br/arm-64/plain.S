// plain.S (arm64): text for people: how wide it is, cleaned of control characters, and broken into lines (specs/SaidShow.antt, S21.3)
#include "asm.h"
#include "layout.h"
#include "width.h"

RODATA
.p2align 2
pl_widths: WIDTH_WORDS
pl_newline: .ascii "\n"
pl_space:   .ascii " "

TEXT

// int64_t text_width(const uint8_t *p, uint64_t n): the columns that a text takes, or NOT_MINE where a character's width depends on its
// neighbours, or isn't in our table. A control character below 0xa1 counts 1, as in unicode-width.
FN(text_width)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1                 // the end
    mov x21, #0                     // so far
1:  mov x0, x19
    sub x1, x20, x19
    cbz x1, 8f
    bl SYM(k_ascii)
    add x21, x21, x0
    add x19, x19, x0
2:  cmp x19, x20
    b.hs 8f
    ldrb w9, [x19], #1
    tbz w9, #7, 7f
    sub x10, x20, x19               // what is behind it
    cmp w9, #0xc2
    b.lo 9f
    cmp w9, #0xe0
    b.lo 3f
    cmp w9, #0xf0
    b.lo 4f
    cmp w9, #0xf4
    b.hi 9f
    and w9, w9, #0x07
    mov x11, #3
    b 5f
3:  and w9, w9, #0x1f
    mov x11, #1
    b 5f
4:  and w9, w9, #0x0f
    mov x11, #2
5:  cmp x10, x11
    b.lo 9f
6:  ldrb w12, [x19], #1
    and w13, w12, #0xc0
    cmp w13, #0x80
    b.ne 9f
    and w12, w12, #0x3f
    orr w9, w12, w9, lsl #6
    subs x11, x11, #1
    b.ne 6b
    // The last range that begins at or before it
    lsl w9, w9, #4
    orr w9, w9, #15
    ADDR x10, pl_widths
    mov x11, #0
    mov x12, #WIDTH_COUNT
61: sub x13, x12, x11               // the answer is in [x11, x12)
    cmp x13, #1
    b.ls 62f
    add x13, x11, x13, lsr #1
    ldr w14, [x10, x13, lsl #2]
    cmp w14, w9
    csel x11, x13, x11, ls
    csel x12, x12, x13, ls
    b 61b
62: ldr w14, [x10, x11, lsl #2]
    and w14, w14, #15
    cmp w14, #15
    b.eq 9f
    add x21, x21, x14
    b 2b
7:  sub x19, x19, #1                // plain again
    b 1b
8:  mov x0, x21
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(text_width)

// white(x0 = p, x1 = end) -> x0 = how many bytes the white character has that begins at p, 0 if it isn't white. Changes x9 to x11.
FN(white)
    cmp x0, x1
    b.hs 8f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 1f
    sub w10, w9, #9
    cmp w10, #4
    b.ls 1f
    tbz w9, #7, 8f
    sub x11, x1, x0
    cmp x11, #2
    b.lo 8f
    ldrb w10, [x0, #1]
    cmp w9, #194
    b.ne 2f
    cmp w10, #133
    b.eq 3f
    cmp w10, #160
    b.eq 3f
    b 8f
1:  mov x0, #1
    ret
3:  mov x0, #2
    ret
2:  cmp x11, #3
    b.lo 8f
    ldrb w11, [x0, #2]
    orr w10, w11, w10, lsl #8
    orr w10, w10, w9, lsl #16
    mov w9, #0x9a80
    movk w9, #0xe1, lsl #16
    cmp w10, w9
    b.eq 4f
    mov w9, #0x8080
    movk w9, #0xe3, lsl #16
    cmp w10, w9
    b.eq 4f
    mov w9, #0x819f
    movk w9, #0xe2, lsl #16
    cmp w10, w9
    b.eq 4f
    mov w9, #0x8080
    movk w9, #0xe2, lsl #16
    sub w10, w10, w9                // from U+2000
    cmp w10, #0x0a
    b.ls 4f
    cmp w10, #0x28
    b.eq 4f
    cmp w10, #0x29
    b.eq 4f
    cmp w10, #0x2f
    b.ne 8f
4:  mov x0, #3
    ret
8:  mov x0, #0
    ret
END(white)

// skip_white(x0 = p, x1 = end) -> x0 = the first character that isn't white
FN(skip_white)
    mov x15, x30
    mov x14, x0
1:  mov x0, x14
    bl SYM(white)
    add x14, x14, x0
    cbnz x0, 1b
    mov x0, x14
    ret x15
END(skip_white)

// int64_t out_wrapped(const uint8_t *p, uint64_t n, uint64_t width): a clean text with a new line where the next word would go beyond the
// width, behind the line's own indent. Width 0 leaves it as it is. 0 or NOT_MINE
//   x19 the line  x20 the end of all  x21 the width  x22 the line's end  x23 the length of the indent  x24 room behind the indent
//   x25 the word  x26 its end  x27 columns in this line so far  x28 columns of the word
FN(out_wrapped)
    cbnz x2, 1f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(out_bytes)
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret
1:  stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
10: mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x22, x19, x0
    cmp x0, x21
    b.ls 12f                        // no more bytes than columns
    mov x1, x0
    mov x0, x19
    bl SYM(text_width)
    tbnz x0, #63, 90f
    cmp x0, x21
    b.hi 20f
12: mov x0, x19                     // it fits
    sub x1, x22, x19
    bl SYM(out_bytes)
15: cmp x22, x20
    b.hs 80f
    ADDR x0, pl_newline
    mov x1, #1
    bl SYM(out_bytes)
    add x19, x22, #1
    b 10b
20: mov x0, x19                     // the indent
    mov x1, x22
    bl SYM(skip_white)
    mov x25, x0
    sub x23, x0, x19
    mov x0, x19
    mov x1, x23
    bl SYM(text_width)
    tbnz x0, #63, 90f
    subs x24, x21, x0
    csel x24, x24, xzr, hs
    mov x0, x19
    mov x1, x23
    bl SYM(out_bytes)
    bl pl_word                      // the first word stands where it is
    tbnz x28, #63, 90f
    mov x27, x28
    mov x0, x25
    sub x1, x26, x25
    bl SYM(out_bytes)
21: cmp x26, x22
    b.hs 15b
    add x25, x26, #1
    bl pl_word
    tbnz x28, #63, 90f
    cbz x27, 22f
    add x9, x27, x28
    cmp x9, x24                     // with the space it is one more
    b.lo 22f
    ADDR x0, pl_newline
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x23
    bl SYM(out_bytes)
    mov x27, x28
    b 23f
22: ADDR x0, pl_space
    mov x1, #1
    bl SYM(out_bytes)
    add x27, x27, #1
    add x27, x27, x28
23: mov x0, x25
    sub x1, x26, x25
    bl SYM(out_bytes)
    b 21b
80: mov x0, #0
    b 91f
90: mov x0, #NOT_MINE
91: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(out_wrapped)

// The word at x25: its end in x26 (a space, or the line's end x22), its columns in x28, or NOT_MINE
pl_word:
    mov x26, x25
1:  cmp x26, x22
    b.hs 2f
    ldrb w9, [x26]
    cmp w9, #' '
    b.eq 2f
    add x26, x26, #1
    b 1b
2:  stp x29, x30, [sp, #-16]!
    mov x0, x25
    sub x1, x26, x25
    bl SYM(text_width)
    mov x28, x0
    ldp x29, x30, [sp], #16
    ret

NOTE_STACK
