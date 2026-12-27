// shablock.S (arm64): the rounds of SHA-256, with the ARMv8 instructions. By hand for each machine: a2x.py does not translate this one.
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

TEXT

// Four rounds. The words of the next sixteen are made on the way, but for the last four times.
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

// void sha_blocks(uint32_t state[8], const uint8_t *p, uint64_t blocks): at least one block of 64 bytes goes into the state
FN(sha_blocks)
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
END(sha_blocks)

NOTE_STACK
