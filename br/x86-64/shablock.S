// shablock.S (x86-64): the rounds of SHA-256, with the SHA instructions where the processor has them, else without.
// Many processors with AVX2 have none: Intel's before Ice Lake, and Rosetta.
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
sh_swap:
    .byte 3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12

BSS_SYM(sha_how, 4, 2)              // 0: not asked yet, 1: with the instructions, 2: without

TEXT

// Four rounds with the words in m0. With `more`, m0 becomes the words sixteen rounds later.
.macro ROUNDS at, m0, m1, m2, m3, more
    movdqa xmm0, \m0
    paddd xmm0, [rax + 16*\at]
    sha256rnds2 xmm2, xmm1
    pshufd xmm0, xmm0, 0x0e
    sha256rnds2 xmm1, xmm2
.if \more
    sha256msg1 \m0, \m1
    movdqa xmm7, \m3
    palignr xmm7, \m2, 4
    paddd \m0, xmm7
    sha256msg2 \m0, \m3
.endif
.endm

// void sha_blocks(uint32_t state[8], const uint8_t *p, uint64_t blocks): at least one block of 64 bytes goes into the state
FN(sha_blocks)
    mov eax, [rip + SYM(sha_how)]
    cmp eax, 1
    je 2f
    cmp eax, 2
    je sh_plain
    push rbx
    mov r8, rdx
    mov eax, 7
    xor ecx, ecx
    cpuid
    mov rdx, r8
    mov eax, 1
    mov ecx, 2
    bt ebx, 29
    cmovnc eax, ecx
    pop rbx
    mov [rip + SYM(sha_how)], eax
    cmp eax, 2
    je sh_plain
2:  lea rax, [rip + sh_k]
    movdqa xmm11, [rip + sh_swap]
    movdqu xmm1, [rdi]              // the instructions want ABEF and CDGH
    movdqu xmm2, [rdi + 16]
    pshufd xmm8, xmm1, 0xb1
    pshufd xmm2, xmm2, 0x1b
    movdqa xmm1, xmm8
    palignr xmm1, xmm2, 8
    pblendw xmm2, xmm8, 0xf0
1:  movdqa xmm9, xmm1
    movdqa xmm10, xmm2
    movdqu xmm3, [rsi]
    movdqu xmm4, [rsi + 16]
    movdqu xmm5, [rsi + 32]
    movdqu xmm6, [rsi + 48]
    pshufb xmm3, xmm11
    pshufb xmm4, xmm11
    pshufb xmm5, xmm11
    pshufb xmm6, xmm11
    ROUNDS 0, xmm3, xmm4, xmm5, xmm6, 1
    ROUNDS 1, xmm4, xmm5, xmm6, xmm3, 1
    ROUNDS 2, xmm5, xmm6, xmm3, xmm4, 1
    ROUNDS 3, xmm6, xmm3, xmm4, xmm5, 1
    ROUNDS 4, xmm3, xmm4, xmm5, xmm6, 1
    ROUNDS 5, xmm4, xmm5, xmm6, xmm3, 1
    ROUNDS 6, xmm5, xmm6, xmm3, xmm4, 1
    ROUNDS 7, xmm6, xmm3, xmm4, xmm5, 1
    ROUNDS 8, xmm3, xmm4, xmm5, xmm6, 1
    ROUNDS 9, xmm4, xmm5, xmm6, xmm3, 1
    ROUNDS 10, xmm5, xmm6, xmm3, xmm4, 1
    ROUNDS 11, xmm6, xmm3, xmm4, xmm5, 1
    ROUNDS 12, xmm3, xmm4, xmm5, xmm6, 0
    ROUNDS 13, xmm4, xmm5, xmm6, xmm3, 0
    ROUNDS 14, xmm5, xmm6, xmm3, xmm4, 0
    ROUNDS 15, xmm6, xmm3, xmm4, xmm5, 0
    paddd xmm1, xmm9
    paddd xmm2, xmm10
    add rsi, 64
    dec rdx
    jnz 1b
    pshufd xmm8, xmm1, 0x1b
    pshufd xmm2, xmm2, 0xb1
    movdqa xmm1, xmm8
    pblendw xmm1, xmm2, 0xf0
    palignr xmm2, xmm8, 8
    movdqu [rdi], xmm1
    movdqu [rdi + 16], xmm2
    ret

// One round without them (baseline x86-64, no BMI2/AVX2 so pre-Haswell CPUs like Westmere run cleanly).
.macro ROUND at, a, b, c, d, e, f, g, h
    add \h, [rsp + 4*r14 + 4*\at]
    add \h, [rbp + 4*r14 + 4*\at]
    mov r12d, \e
    ror r12d, 6
    mov r13d, \e
    ror r13d, 11
    xor r12d, r13d
    mov r13d, \e
    ror r13d, 25
    xor r12d, r13d
    add \h, r12d
    mov r12d, \f
    xor r12d, \g
    and r12d, \e
    xor r12d, \g
    add \h, r12d
    add \d, \h
    mov r12d, \a
    ror r12d, 2
    mov r13d, \a
    ror r13d, 13
    xor r12d, r13d
    mov r13d, \a
    ror r13d, 22
    xor r12d, r13d
    add \h, r12d
    mov r12d, \a
    mov r13d, \a
    and r12d, \b
    or r13d, \b
    and r13d, \c
    or r12d, r13d
    add \h, r12d
.endm

#define P_STATE 256
#define P_AT 264
#define P_LEFT 272
#define P_FRAME 280
sh_plain:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, P_FRAME
    mov [rsp + P_STATE], rdi
    mov [rsp + P_AT], rsi
    mov [rsp + P_LEFT], rdx
    lea rbp, [rip + sh_k]
1:  mov rsi, [rsp + P_AT]
    xor r14d, r14d
2:  mov eax, [rsi + 4*r14]          // sixteen words of the block
    bswap eax
    mov [rsp + 4*r14], eax
    inc r14d
    cmp r14d, 16
    jne 2b
3:  mov eax, [rsp + 4*r14 - 60]     // and 48 made from them
    mov ecx, eax
    ror ecx, 7
    mov edx, eax
    ror edx, 18
    shr eax, 3
    xor eax, ecx
    xor eax, edx
    mov ebx, [rsp + 4*r14 - 8]
    mov ecx, ebx
    ror ecx, 17
    mov edx, ebx
    ror edx, 19
    shr ebx, 10
    xor ebx, ecx
    xor ebx, edx
    add eax, ebx
    add eax, [rsp + 4*r14 - 28]
    add eax, [rsp + 4*r14 - 64]
    mov [rsp + 4*r14], eax
    inc r14d
    cmp r14d, 64
    jne 3b
    mov r15, [rsp + P_STATE]
    mov eax, [r15]
    mov ebx, [r15 + 4]
    mov ecx, [r15 + 8]
    mov edx, [r15 + 12]
    mov r8d, [r15 + 16]
    mov r9d, [r15 + 20]
    mov r10d, [r15 + 24]
    mov r11d, [r15 + 28]
    xor r14d, r14d
4:  ROUND 0, eax, ebx, ecx, edx, r8d, r9d, r10d, r11d
    ROUND 1, r11d, eax, ebx, ecx, edx, r8d, r9d, r10d
    ROUND 2, r10d, r11d, eax, ebx, ecx, edx, r8d, r9d
    ROUND 3, r9d, r10d, r11d, eax, ebx, ecx, edx, r8d
    ROUND 4, r8d, r9d, r10d, r11d, eax, ebx, ecx, edx
    ROUND 5, edx, r8d, r9d, r10d, r11d, eax, ebx, ecx
    ROUND 6, ecx, edx, r8d, r9d, r10d, r11d, eax, ebx
    ROUND 7, ebx, ecx, edx, r8d, r9d, r10d, r11d, eax
    add r14d, 8
    cmp r14d, 64
    jne 4b
    add [r15], eax
    add [r15 + 4], ebx
    add [r15 + 8], ecx
    add [r15 + 12], edx
    add [r15 + 16], r8d
    add [r15 + 20], r9d
    add [r15 + 24], r10d
    add [r15 + 28], r11d
    add qword ptr [rsp + P_AT], 64
    dec qword ptr [rsp + P_LEFT]
    jnz 1b
    add rsp, P_FRAME
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
END(sha_blocks)

NOTE_STACK
