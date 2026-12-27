// sha1.S (arm64): SHA-1 of a text, for the names that git gives to files (cmd_vcs.S).
#include "asm.h"

#define S1_WORDS 16        // u32[80]
#define S1_LAST 336        // the last one or two blocks
#define S1_SAVED 464
#define S1_FRAME 496

RODATA
.p2align 4
s1_start: .long 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0

TEXT

// What is the same in each round: e += f + k + the next word + a rotated by 5, and b is rotated by 30. f is in w12, k in w11, the words at x10
.macro S1_SUM a, b, e
    add \e, \e, w12
    ror w13, \a, #27
    add \e, \e, w13
    ldr w12, [x10], #4
    add \e, \e, w11
    ror \b, \b, #2
    add \e, \e, w12
.endm
.macro S1_CHOOSE a, b, c, d, e
    eor w12, \c, \d
    and w12, w12, \b
    eor w12, w12, \d
    S1_SUM \a, \b, \e
.endm
.macro S1_PARITY a, b, c, d, e
    eor w12, \b, \c
    eor w12, w12, \d
    S1_SUM \a, \b, \e
.endm
.macro S1_MOST a, b, c, d, e
    orr w13, \b, \c
    and w13, w13, \d
    and w12, \b, \c
    orr w12, w12, w13
    S1_SUM \a, \b, \e
.endm
// Twenty rounds
.macro S1_TWENTY round, low, high
    movz w11, #\low
    movk w11, #\high, lsl #16
    mov x9, #4
1:  \round w3, w4, w5, w6, w7
    \round w7, w3, w4, w5, w6
    \round w6, w7, w3, w4, w5
    \round w5, w6, w7, w3, w4
    \round w4, w5, w6, w7, w3
    subs x9, x9, #1
    b.ne 1b
.endm

// s1_blocks(u32 state[5], const uint8_t *p, uint64_t blocks, u32 words[80]): leaf
.p2align 4
s1_blocks:
    cbz x2, 9f
    mov x14, x3
0:  mov x9, #0
1:  ldr w12, [x1], #4
    rev w12, w12
    str w12, [x14, x9, lsl #2]
    add x9, x9, #1
    cmp x9, #16
    b.lo 1b
    mov x10, x14
    mov x9, #64
2:  ldr w12, [x10, #52]
    ldr w13, [x10, #32]
    eor w12, w12, w13
    ldr w13, [x10, #8]
    eor w12, w12, w13
    ldr w13, [x10]
    eor w12, w12, w13
    ror w12, w12, #31
    str w12, [x10, #64]
    add x10, x10, #4
    subs x9, x9, #1
    b.ne 2b
    mov x10, x14
    ldp w3, w4, [x0]
    ldp w5, w6, [x0, #8]
    ldr w7, [x0, #16]
    S1_TWENTY S1_CHOOSE, 0x7999, 0x5a82
    S1_TWENTY S1_PARITY, 0xeba1, 0x6ed9
    S1_TWENTY S1_MOST, 0xbcdc, 0x8f1b
    S1_TWENTY S1_PARITY, 0xc1d6, 0xca62
    ldp w12, w13, [x0]
    add w3, w3, w12
    add w4, w4, w13
    stp w3, w4, [x0]
    ldp w12, w13, [x0, #8]
    add w5, w5, w12
    add w6, w6, w13
    stp w5, w6, [x0, #8]
    ldr w12, [x0, #16]
    add w7, w7, w12
    str w7, [x0, #16]
    subs x2, x2, #1
    b.ne 0b
9:  ret

// void sha1(const uint8_t *p, uint64_t n, uint8_t out[20])
//   x19 p  x20 n  x21 out, where the state is meanwhile  x22 how many bytes are in the last blocks
FN(sha1)
    sub sp, sp, #S1_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #S1_SAVED]
    stp x21, x22, [sp, #(S1_SAVED + 16)]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x9, s1_start
    ldp w10, w11, [x9]
    stp w10, w11, [x21]
    ldp w10, w11, [x9, #8]
    stp w10, w11, [x21, #8]
    ldr w10, [x9, #16]
    str w10, [x21, #16]
    mov x0, x21
    mov x1, x19
    lsr x2, x20, #6
    add x3, sp, #S1_WORDS
    bl s1_blocks
    // What is left, a bit, zeros and the length in bits
    and x9, x20, #63
    sub x10, x20, x9
    add x10, x19, x10
    add x11, sp, #S1_LAST
    mov x12, #0
1:  cmp x12, x9
    b.hs 2f
    ldrb w13, [x10, x12]
    strb w13, [x11, x12]
    add x12, x12, #1
    b 1b
2:  mov w13, #0x80
    strb w13, [x11, x12]
    add x12, x12, #1
    mov x13, #64
    mov x22, #128
    cmp x9, #56
    csel x22, x13, x22, lo
    sub x13, x22, #8
3:  cmp x12, x13
    b.hs 4f
    strb wzr, [x11, x12]
    add x12, x12, #1
    b 3b
4:  lsl x9, x20, #3
    rev x9, x9
    str x9, [x11, x13]
    mov x0, x21
    mov x1, x11
    lsr x2, x22, #6
    add x3, sp, #S1_WORDS
    bl s1_blocks
    mov x9, #0
5:  ldr w10, [x21, x9]
    rev w10, w10
    str w10, [x21, x9]
    add x9, x9, #4
    cmp x9, #20
    b.lo 5b
    ldp x21, x22, [sp, #(S1_SAVED + 16)]
    ldp x19, x20, [sp, #S1_SAVED]
    ldp x29, x30, [sp]
    add sp, sp, #S1_FRAME
    ret
END(sha1)

NOTE_STACK
