// plain.S (arm64): text for people: how wide it is, cleaned of control characters, and broken into lines (specs/SaidShow.antt, S21.3)
#include "asm.h"
#include "layout.h"

RODATA
pl_newline: .ascii "\n"
pl_space:   .ascii " "

TEXT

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
