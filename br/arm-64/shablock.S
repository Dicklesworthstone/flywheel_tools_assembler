// shablock.S (arm64): the rounds of SHA-256, with ARMv8 SHA2 instructions when available, else base ARMv8-A scalar.
// By hand for each machine: a2x.py does not translate this one.
#include "asm.h"

RODATA
.p2align 6
sh_k:
    .long 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5
    .long 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174
    .long 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da
    .long 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967
    .long 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85
    .long 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070
    .long 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3
    .long 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2

BSS_SYM(sha_how, 4, 2)              // 0: default (HW on macOS, scalar on Linux unless rt_init saw HWCAP_SHA2), 1: ARMv8 SHA2, 2: scalar

TEXT

// Four rounds with ARMv8 SHA2. The words of the next sixteen are made on the way, but for the last four times.
.macro ROUNDS m0, m1, m2, m3, more
    ldr q17, [x3], #16
    add v17.4s, v17.4s, \m0\().4s
.if \more
    sha256su0 \m0\().4s, \m1\().4s
.endif
    mov v16.16b, v0.16b
    sha256h q0, q1, v17.4s
    sha256h2 q1, q16, v17.4s
.if \more
    sha256su1 \m0\().4s, \m2\().4s, \m3\().4s
.endif
.endm

// One scalar round (base ARMv8-A, zero crypto/NEON). Rotating register names avoid moves.
.macro SROUND off, a, b, c, d, e, f, g, h
    ldr w8, [x14, #(4*\off)]
    ldr w9, [x15, #(4*\off)]
    add \h, \h, w8
    add \h, \h, w9
    ror w8, \e, #6
    eor w8, w8, \e, ror #11
    eor w8, w8, \e, ror #25
    add \h, \h, w8
    eor w8, \f, \g
    and w8, w8, \e
    eor w8, w8, \g
    add \h, \h, w8
    add \d, \d, \h
    ror w8, \a, #2
    eor w8, w8, \a, ror #13
    eor w8, w8, \a, ror #22
    add \h, \h, w8
    and w8, \a, \b
    orr w9, \a, \b
    and w9, w9, \c
    orr w8, w8, w9
    add \h, \h, w8
.endm

// void sha_blocks(uint32_t state[8], const uint8_t *p, uint64_t blocks): at least one block of 64 bytes goes into the state
FN(sha_blocks)
    ADDR x9, SYM(sha_how)
    ldr w10, [x9]
#ifdef OS_MAC
    cmp w10, #2
    b.eq sh_plain
#else
    cmp w10, #1
    b.ne sh_plain
#endif
    ADDR x4, sh_k
    ldp q0, q1, [x0]
1:  mov x3, x4
    mov v2.16b, v0.16b
    mov v3.16b, v1.16b
    ld1 {v4.16b, v5.16b, v6.16b, v7.16b}, [x1], #64
    rev32 v4.16b, v4.16b
    rev32 v5.16b, v5.16b
    rev32 v6.16b, v6.16b
    rev32 v7.16b, v7.16b
.rept 3
    ROUNDS v4, v5, v6, v7, 1
    ROUNDS v5, v6, v7, v4, 1
    ROUNDS v6, v7, v4, v5, 1
    ROUNDS v7, v4, v5, v6, 1
.endr
    ROUNDS v4, v5, v6, v7, 0
    ROUNDS v5, v6, v7, v4, 0
    ROUNDS v6, v7, v4, v5, 0
    ROUNDS v7, v4, v5, v6, 0
    add v0.4s, v0.4s, v2.4s
    add v1.4s, v1.4s, v3.4s
    subs x2, x2, #1
    b.ne 1b
    stp q0, q1, [x0]
    ret

// Base ARMv8-A scalar fallback for arm64 CPUs without crypto (e.g. Raspberry Pi 4 / Cortex-A72).
sh_plain:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // state
    mov x20, x1                     // p
    mov x21, x2                     // blocks
    ADDR x22, sh_k                  // K[0..63]
    add x23, sp, #96                // W[0..63] (256 bytes)
10: mov x13, #0
11: ldr w8, [x20, x13, lsl #2]
    rev w8, w8
    str w8, [x23, x13, lsl #2]
    add x13, x13, #1
    cmp x13, #16
    b.lo 11b
12: add x14, x23, x13, lsl #2       // &W[i] for i = 16..63
    ldur w8, [x14, #-60]            // W[i-15]
    ror w9, w8, #7
    eor w9, w9, w8, ror #18
    eor w9, w9, w8, lsr #3          // s0
    ldur w10, [x14, #-8]            // W[i-2]
    ror w11, w10, #17
    eor w11, w11, w10, ror #19
    eor w11, w11, w10, lsr #10      // s1
    ldur w8, [x14, #-64]            // W[i-16]
    ldur w10, [x14, #-28]           // W[i-7]
    add w8, w8, w9
    add w10, w10, w11
    add w8, w8, w10
    str w8, [x14]
    add x13, x13, #1
    cmp x13, #64
    b.lo 12b
    ldp w0, w1, [x19]
    ldp w2, w3, [x19, #8]
    ldp w4, w5, [x19, #16]
    ldp w6, w7, [x19, #24]
    mov x14, x23
    mov x15, x22
    mov x13, #8
13: SROUND 0, w0, w1, w2, w3, w4, w5, w6, w7
    SROUND 1, w7, w0, w1, w2, w3, w4, w5, w6
    SROUND 2, w6, w7, w0, w1, w2, w3, w4, w5
    SROUND 3, w5, w6, w7, w0, w1, w2, w3, w4
    SROUND 4, w4, w5, w6, w7, w0, w1, w2, w3
    SROUND 5, w3, w4, w5, w6, w7, w0, w1, w2
    SROUND 6, w2, w3, w4, w5, w6, w7, w0, w1
    SROUND 7, w1, w2, w3, w4, w5, w6, w7, w0
    add x14, x14, #32
    add x15, x15, #32
    subs x13, x13, #1
    b.ne 13b
    ldp w8, w9, [x19]
    add w0, w0, w8
    add w1, w1, w9
    stp w0, w1, [x19]
    ldp w8, w9, [x19, #8]
    add w2, w2, w8
    add w3, w3, w9
    stp w2, w3, [x19, #8]
    ldp w8, w9, [x19, #16]
    add w4, w4, w8
    add w5, w5, w9
    stp w4, w5, [x19, #16]
    ldp w8, w9, [x19, #24]
    add w6, w6, w8
    add w7, w7, w9
    stp w6, w7, [x19, #24]
    add x20, x20, #64
    subs x21, x21, #1
    b.ne 10b
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret
END(sha_blocks)

NOTE_STACK
