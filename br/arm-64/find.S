// find.S (arm64): whether a text has a part, as `br search` asks it (specs/Search.antt `is_in`: S4.11.1)
#include "asm.h"
#include "layout.h"

TEXT

// HAS_AT at, no: 1 is the answer if all of `part` is at \at, else on to \no. Changes x14 to x17
.macro HAS_AT at, no
    add x14, x0, \at
    mov x15, #0
77: ldrb w16, [x14, x15]
    sub w17, w16, #'A'
    cmp w17, #26
    add w17, w16, #32
    csel w16, w17, w16, lo
    ldrb w17, [x2, x15]
    cmp w16, w17
    b.ne \no
    add x15, x15, #1
    cmp x15, x3
    b.lo 77b
    mov x0, #1
    ret
.endm

// uint64_t k_has(const uint8_t *p, uint64_t n, const uint8_t *part, uint64_t m)
// 1 if `part` is somewhere in the text, where A to Z count as a to z, else 0. `part` is in small letters, and isn't empty.
//   x4 the last place where it can begin  x6 where the last block begins  x7 m - 1  x8 the place  x11 the places of a block that are left
FN(k_has)
    cmp x1, x3
    b.lo .Lhas_no
    sub x4, x1, x3
    sub x7, x3, #1
    mov x8, #0
    cmp x4, #15
    b.lo .Lhas_few
    ldrb w5, [x2]                   // blocks by the first byte and the last
    ldrb w6, [x2, x7]
    dup v16.16b, w5
    dup v17.16b, w6
    mov w12, #32
    sub w9, w5, #'a'
    cmp w9, #26
    csel w9, w12, wzr, lo           // a letter: whether it is great or small doesn't count
    sub w10, w6, #'a'
    cmp w10, #26
    csel w10, w12, wzr, lo
    dup v18.16b, w9
    dup v19.16b, w10
    add x13, x0, x7
    sub x6, x4, #15
.Lhas_block:
    ldr q0, [x0, x8]
    ldr q1, [x13, x8]
    orr v0.16b, v0.16b, v18.16b
    orr v1.16b, v1.16b, v19.16b
    cmeq v0.16b, v0.16b, v16.16b
    cmeq v1.16b, v1.16b, v17.16b
    and v0.16b, v0.16b, v1.16b
    shrn v0.8b, v0.8h, #4
    fmov x11, d0
    ands x11, x11, #0x8888888888888888
    b.ne .Lhas_try
.Lhas_next:
    cmp x8, x6
    b.eq .Lhas_no
    add x8, x8, #16
    cmp x8, x6
    csel x8, x6, x8, hi
    b .Lhas_block
.Lhas_try:
    rbit x9, x11
    clz x9, x9
    add x9, x8, x9, lsr #2
    HAS_AT x9, .Lhas_other
.Lhas_other:
    sub x9, x11, #1
    ands x11, x11, x9
    b.ne .Lhas_try
    b .Lhas_next
.Lhas_few:
    HAS_AT x8, .Lhas_step
.Lhas_step:
    add x8, x8, #1
    cmp x8, x4
    b.ls .Lhas_few
.Lhas_no:
    mov x0, #0
    ret
END(k_has)

NOTE_STACK
