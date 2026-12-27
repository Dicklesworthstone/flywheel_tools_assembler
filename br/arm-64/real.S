// real.S (arm64): what `br` works out in f64, bit for bit, with whole numbers: shares of a hundred, means. An f64 is here its 64 bits in a
// register. Each result is rounded as IEEE 754 says, to the nearest one, and from the middle to the even one.
#include "asm.h"
#include "layout.h"

#define BIAS 1023
#define FRACTION 52

TEXT

// uint64_t f64_ratio(int64_t a, uint64_t b): a / b. Both below 2^53, so that they are exact, and b isn't 0
//   x9 a  x10 b, both shifted to bit 62  x11 the quotient  x12 the exponent  x13 how many bits are left to find
FN(f64_ratio)
    cbz x0, 9f
    cmp x0, #0
    cneg x9, x0, lt
    and x14, x0, #0x8000000000000000
    clz x12, x1
    clz x13, x9
    lsl x9, x9, x13
    lsr x9, x9, #1
    lsl x10, x1, x12
    lsr x10, x10, #1
    sub x12, x12, x13               // a / b = x9 / x10 * 2^x12
    cmp x9, x10
    b.hs 1f
    lsl x9, x9, #1
    sub x12, x12, #1
1:  sub x9, x9, x10                 // the first bit is 1
    mov x11, #1
    mov x13, #55
2:  lsl x9, x9, #1
    lsl x11, x11, #1
    cmp x9, x10
    b.lo 3f
    sub x9, x9, x10
    add x11, x11, #1
3:  subs x13, x13, #1
    b.ne 2b
    cmp x9, #0                      // 53 bits and 3 more, and if anything is behind these
    cset x9, ne
    and x10, x11, #7
    lsr x11, x11, #3
    orr x9, x9, x10, lsl #1         // above 8, or 8 and odd: up
    and x10, x11, #1
    add x9, x9, x10
    cmp x9, #8
    cinc x11, x11, hi
    add x12, x12, #(BIAS - 1)       // the first bit of x11 adds the 1
    add x0, x11, x12, lsl #FRACTION
    orr x0, x0, x14
9:  ret
END(f64_ratio)

// uint64_t f64_times(uint64_t x, uint64_t n): x * n, for x from 0 on and not very small or large, and n from 1 to 1024
FN(f64_times)
    cbz x0, 9f
    lsr x9, x0, #FRACTION           // the exponent
    and x10, x0, #0xfffffffffffff
    orr x10, x10, #0x10000000000000
    mul x10, x10, x1
    clz x11, x10
    mov x12, #11
    subs x11, x12, x11              // how many bits are too many
    b.eq 1f
    sub x12, x11, #1
    mov x13, #1
    lsl x13, x13, x12               // half of the last bit that stays
    lsl x14, x13, #1
    sub x14, x14, #1
    and x14, x10, x14               // what is cut off
    lsr x10, x10, x11
    cmp x14, x13
    b.lo 1f
    cset x14, hi
    and x13, x10, #1
    orr x14, x14, x13
    add x10, x10, x14
1:  add x9, x9, x11
    sub x9, x9, #1
    add x0, x10, x9, lsl #FRACTION
9:  ret
END(f64_times)

// uint64_t f64_part(uint64_t x, uint64_t n): x / n, for x above 0 and not very small, and n as in f64_ratio
FN(f64_part)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    lsr x9, x0, #FRACTION
    sub x9, x9, #(BIAS + FRACTION)
    str x9, [sp, #16]
    and x0, x0, #0xfffffffffffff
    orr x0, x0, #0x10000000000000
    bl SYM(f64_ratio)
    ldr x9, [sp, #16]
    add x0, x0, x9, lsl #FRACTION
    ldp x29, x30, [sp], #32
    ret
END(f64_part)

// rl_whole(x9 the f64, x1 times that, x2 0: from the middle to the even one, 1: up) -> x0 the whole number that is nearest to |x| * x1.
// |x| below 2^52, x1 up to 1024. Changes x9 to x13
rl_whole:
    and x10, x9, #0xfffffffffffff
    ubfx x9, x9, #FRACTION, #11
    cbz x9, 8f                      // 0, or nearly
    orr x10, x10, #0x10000000000000
    mul x10, x10, x1
    mov x11, #(BIAS + FRACTION)
    sub x11, x11, x9                // so many bits are behind the point
    cmp x11, #63
    b.hi 8f
    lsr x0, x10, x11
    lsl x12, x0, x11
    sub x10, x10, x12
    mov x12, #1
    sub x11, x11, #1
    lsl x12, x12, x11
    cmp x10, x12
    b.lo 9f
    cset x13, hi
    orr x13, x13, x2
    and x12, x0, #1
    orr x13, x13, x12
    add x0, x0, x13
9:  ret
8:  mov x0, #0
    ret

// uint64_t f64_round(uint64_t x, uint64_t up): the nearest whole number, for x from 0 to below 2^52. From the middle: up as f64::round does
// it, or with up 0 to the even one as {:.0} does it
FN(f64_round)
    mov x9, x0
    mov x2, x1
    mov x1, #1
    b rl_whole
END(f64_round)

// void out_tenths(uint64_t x): prints x as {:.1}, |x| below 2^52
FN(out_tenths)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    tbz x19, #63, 1f
    mov w0, #'-'
    strb w0, [sp, #24]
    add x0, sp, #24
    mov x1, #1
    bl SYM(out_bytes)
1:  mov x9, x19
    mov x1, #10
    mov x2, #0
    bl rl_whole
    mov x9, #10
    udiv x10, x0, x9
    msub x19, x10, x9, x0
    mov x0, x10
    bl SYM(out_u64)
    mov w9, #'.'
    add w10, w19, #'0'
    orr w9, w9, w10, lsl #8
    strh w9, [sp, #24]
    add x0, sp, #24
    mov x1, #2
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(out_tenths)

NOTE_STACK
