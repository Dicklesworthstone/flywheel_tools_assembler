// kern.S (x86-64): vectorized byte scans, Keiser-Lemire UTF-8 validator, compare, and hash.
// AVX2 32-byte loops with overlapping last vector when length allows, else XMM/scalar bytes.
// Never reads before p or past p + n. Every path using ymm executes vzeroupper before ret.
#include "asm.h"
#include "layout.h"

RODATA
.p2align 5
utf8_max_val32:
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF, 0xDF, 0xBF
.p2align 4
utf8_b1h:
    .byte 0x02, 0x02, 0x02, 0x02, 0x02, 0x02, 0x02, 0x02
    .byte 0x80, 0x80, 0x80, 0x80, 0x21, 0x01, 0x15, 0x49
utf8_b1l:
    .byte 0xE7, 0xA3, 0x83, 0x83, 0x8B, 0xCB, 0xCB, 0xCB
    .byte 0xCB, 0xCB, 0xCB, 0xCB, 0xCB, 0xDB, 0xCB, 0xCB
utf8_b2h:
    .byte 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01
    .byte 0xE6, 0xAE, 0xBA, 0xBA, 0x01, 0x01, 0x01, 0x01
.p2align 3
hash_k1: .quad 0x9E3779B97F4A7C15
hash_k2: .quad 0xBF58476D1CE4E5B9
hash_k3: .quad 0x94D049BB133111EB
c_10: .byte 10
c_31: .byte 31
c_34: .byte 34
c_92: .byte 92
c_0f: .byte 0x0f
c_df: .byte 0xdf
c_ef: .byte 0xef
c_80: .byte 0x80

TEXT

// uint64_t k_plain(const uint8_t *p, uint64_t n)
// Returns count of leading bytes that are not '"', '\\', or < 32.
// Exact machine code proved by Rattle AnTT in br/proofs/kernels/specs/Plain.antt (166 bytes, checked by br/proofs/check_bytes.py).
FN(k_plain)
    .byte 0xb8, 0x1f, 0x00, 0x00, 0x00             // mov eax, 31
    .byte 0xc5, 0xf9, 0x6e, 0xc8                   // vmovd xmm1, eax
    .byte 0xc4, 0xe2, 0x7d, 0x78, 0xc9             // vpbroadcastb ymm1, xmm1
    .byte 0xb8, 0x22, 0x00, 0x00, 0x00             // mov eax, 34
    .byte 0xc5, 0xf9, 0x6e, 0xd0                   // vmovd xmm2, eax
    .byte 0xc4, 0xe2, 0x7d, 0x78, 0xd2             // vpbroadcastb ymm2, xmm2
    .byte 0xb8, 0x5c, 0x00, 0x00, 0x00             // mov eax, 92
    .byte 0xc5, 0xf9, 0x6e, 0xd8                   // vmovd xmm3, eax
    .byte 0xc4, 0xe2, 0x7d, 0x78, 0xdb             // vpbroadcastb ymm3, xmm3
    .byte 0xb8, 0x00, 0x00, 0x00, 0x00             // mov eax, 0
    .byte 0x48, 0x8d, 0x48, 0x20                   // lea rcx, [rax + 32]
    .byte 0x48, 0x3b, 0xce                         // cmp rcx, rsi
    .byte 0x0f, 0x87, 0x33, 0x00, 0x00, 0x00       // ja singles
    .byte 0xc5, 0xfc, 0x10, 0x04, 0x07             // vmovups ymm0, [rdi + rax]
    .byte 0xc5, 0xfd, 0xda, 0xe1                   // vpminub ymm4, ymm0, ymm1
    .byte 0xc5, 0xdd, 0x74, 0xe0                   // vpcmpeqb ymm4, ymm4, ymm0
    .byte 0xc5, 0xfd, 0x74, 0xea                   // vpcmpeqb ymm5, ymm0, ymm2
    .byte 0xc5, 0xfd, 0x74, 0xf3                   // vpcmpeqb ymm6, ymm0, ymm3
    .byte 0xc5, 0xdc, 0x56, 0xe5                   // vorps ymm4, ymm4, ymm5
    .byte 0xc5, 0xdc, 0x56, 0xe6                   // vorps ymm4, ymm4, ymm6
    .byte 0xc5, 0xfd, 0xd7, 0xd4                   // vpmovmskb edx, ymm4
    .byte 0x48, 0x83, 0xfa, 0x00                   // cmp rdx, 0
    .byte 0x0f, 0x85, 0x08, 0x00, 0x00, 0x00       // jne singles
    .byte 0x48, 0x8b, 0xc1                         // mov rax, rcx
    .byte 0xe9, 0xc0, 0xff, 0xff, 0xff             // jmp blocks
    .byte 0x48, 0x3b, 0xc6                         // cmp rax, rsi
    .byte 0x0f, 0x83, 0x2a, 0x00, 0x00, 0x00       // jae finish
    .byte 0x0f, 0xb6, 0x0c, 0x07                   // movzx ecx, byte ptr [rdi + rax]
    .byte 0x48, 0x83, 0xf9, 0x20                   // cmp rcx, 32
    .byte 0x0f, 0x82, 0x1c, 0x00, 0x00, 0x00       // jb finish
    .byte 0x48, 0x83, 0xf9, 0x22                   // cmp rcx, 34
    .byte 0x0f, 0x84, 0x12, 0x00, 0x00, 0x00       // je finish
    .byte 0x48, 0x83, 0xf9, 0x5c                   // cmp rcx, 92
    .byte 0x0f, 0x84, 0x08, 0x00, 0x00, 0x00       // je finish
    .byte 0x48, 0xff, 0xc0                         // inc rax
    .byte 0xe9, 0xcd, 0xff, 0xff, 0xff             // jmp singles
    .byte 0xc5, 0xf8, 0x77                         // vzeroupper
    .byte 0xc3                                     // ret
END(k_plain)

// uint64_t k_ascii(const uint8_t *p, uint64_t n)
// Returns count of leading bytes < 128.
// Exact machine code proved by Rattle AnTT in br/proofs/kernels/specs/Ascii.antt (83 bytes, checked by br/proofs/check_bytes.py).
FN(k_ascii)
    .byte 0xb8, 0x00, 0x00, 0x00, 0x00             // mov eax, 0
    .byte 0x48, 0x8d, 0x48, 0x20                   // lea rcx, [rax + 32]
    .byte 0x48, 0x3b, 0xce                         // cmp rcx, rsi
    .byte 0x0f, 0x87, 0x1b, 0x00, 0x00, 0x00       // ja singles
    .byte 0xc5, 0xfc, 0x10, 0x04, 0x07             // vmovups ymm0, [rdi + rax]
    .byte 0xc5, 0xfd, 0xd7, 0xd0                   // vpmovmskb edx, ymm0
    .byte 0x48, 0x83, 0xfa, 0x00                   // cmp rdx, 0
    .byte 0x0f, 0x85, 0x08, 0x00, 0x00, 0x00       // jne singles
    .byte 0x48, 0x8b, 0xc1                         // mov rax, rcx
    .byte 0xe9, 0xd8, 0xff, 0xff, 0xff             // jmp blocks
    .byte 0x48, 0x3b, 0xc6                         // cmp rax, rsi
    .byte 0x0f, 0x83, 0x19, 0x00, 0x00, 0x00       // jae finish
    .byte 0x0f, 0xb6, 0x0c, 0x07                   // movzx ecx, byte ptr [rdi + rax]
    .byte 0x48, 0x81, 0xf9, 0x80, 0x00, 0x00, 0x00 // cmp rcx, 128
    .byte 0x0f, 0x83, 0x08, 0x00, 0x00, 0x00       // jae finish
    .byte 0x48, 0xff, 0xc0                         // inc rax
    .byte 0xe9, 0xde, 0xff, 0xff, 0xff             // jmp singles
    .byte 0xc5, 0xf8, 0x77                         // vzeroupper
    .byte 0xc3                                     // ret
END(k_ascii)

// uint64_t k_line(const uint8_t *p, uint64_t n)
// Returns count of leading bytes != '\n' (10).
// Exact machine code proved by Rattle AnTT in br/proofs/kernels/specs/Line.antt (94 bytes, checked by br/proofs/check_bytes.py).
FN(k_line)
    .byte 0xb8, 0x0a, 0x00, 0x00, 0x00             // mov eax, 10
    .byte 0xc5, 0xf9, 0x6e, 0xc8                   // vmovd xmm1, eax
    .byte 0xc4, 0xe2, 0x7d, 0x78, 0xc9             // vpbroadcastb ymm1, xmm1
    .byte 0xb8, 0x00, 0x00, 0x00, 0x00             // mov eax, 0
    .byte 0x48, 0x8d, 0x48, 0x20                   // lea rcx, [rax + 32]
    .byte 0x48, 0x3b, 0xce                         // cmp rcx, rsi
    .byte 0x0f, 0x87, 0x1b, 0x00, 0x00, 0x00       // ja singles
    .byte 0xc5, 0xf5, 0x74, 0x04, 0x07             // vpcmpeqb ymm0, ymm1, [rdi + rax]
    .byte 0xc5, 0xfd, 0xd7, 0xd0                   // vpmovmskb edx, ymm0
    .byte 0x48, 0x83, 0xfa, 0x00                   // cmp rdx, 0
    .byte 0x0f, 0x85, 0x08, 0x00, 0x00, 0x00       // jne singles
    .byte 0x48, 0x8b, 0xc1                         // mov rax, rcx
    .byte 0xe9, 0xd8, 0xff, 0xff, 0xff             // jmp blocks
    .byte 0x48, 0x3b, 0xc6                         // cmp rax, rsi
    .byte 0x0f, 0x83, 0x16, 0x00, 0x00, 0x00       // jae finish
    .byte 0x0f, 0xb6, 0x0c, 0x07                   // movzx ecx, byte ptr [rdi + rax]
    .byte 0x48, 0x83, 0xf9, 0x0a                   // cmp rcx, 10
    .byte 0x0f, 0x84, 0x08, 0x00, 0x00, 0x00       // je finish
    .byte 0x48, 0xff, 0xc0                         // inc rax
    .byte 0xe9, 0xe1, 0xff, 0xff, 0xff             // jmp singles
    .byte 0xc5, 0xf8, 0x77                         // vzeroupper
    .byte 0xc3                                     // ret
END(k_line)

// Keiser-Lemire 32-byte AVX2 UTF-8 validation step on ymm0.
// State: ymm5=prev, ymm6=error, ymm7=prev_incomplete.
// Tables: ymm8=b1h, ymm9=b1l, ymm10=b2h, ymm11=max_val32, ymm12=0x0f, ymm13=0xdf, ymm14=0xef, ymm15=0x80.
// Clobbers: ymm1, ymm2, ymm3, ymm4.
.macro UTF8_STEP_AVX2
    vperm2i128 ymm1, ymm5, ymm0, 0x21
    vpalignr ymm2, ymm0, ymm1, 15
    vpsrlw ymm3, ymm2, 4
    vpand ymm3, ymm3, ymm12
    vpshufb ymm3, ymm8, ymm3
    vpand ymm2, ymm2, ymm12
    vpshufb ymm2, ymm9, ymm2
    vpand ymm3, ymm3, ymm2
    vpsrlw ymm4, ymm0, 4
    vpand ymm4, ymm4, ymm12
    vpshufb ymm4, ymm10, ymm4
    vpand ymm3, ymm3, ymm4
    vpalignr ymm2, ymm0, ymm1, 14
    vpalignr ymm4, ymm0, ymm1, 13
    vpsubusb ymm2, ymm2, ymm13
    vpsubusb ymm4, ymm4, ymm14
    vpor ymm2, ymm2, ymm4
    vpxor ymm4, ymm4, ymm4
    vpcmpeqb ymm2, ymm2, ymm4
    vpandn ymm2, ymm2, ymm15
    vpxor ymm3, ymm3, ymm2
    vpor ymm6, ymm6, ymm3
    vpsubusb ymm7, ymm0, ymm11
    vmovdqa ymm5, ymm0
.endm

// uint64_t k_utf8(const uint8_t *p, uint64_t n)
// Returns 1 if valid UTF-8 (RFC 3629 / Rust str), else 0.
FN(k_utf8)
    test rsi, rsi
    jz .Lutf8_ok
    sub rsp, 32
    vbroadcasti128 ymm8, xmmword ptr [rip + utf8_b1h]
    vbroadcasti128 ymm9, xmmword ptr [rip + utf8_b1l]
    vbroadcasti128 ymm10, xmmword ptr [rip + utf8_b2h]
    vmovdqu ymm11, ymmword ptr [rip + utf8_max_val32]
    vpbroadcastb ymm12, byte ptr [rip + c_0f]
    vpbroadcastb ymm13, byte ptr [rip + c_df]
    vpbroadcastb ymm14, byte ptr [rip + c_ef]
    vpbroadcastb ymm15, byte ptr [rip + c_80]
    vpxor ymm5, ymm5, ymm5
    vpxor ymm6, ymm6, ymm6
    vpxor ymm7, ymm7, ymm7
    cmp rsi, 32
    jb .Lutf8_tail
.Lutf8_32_loop:
    vmovdqu ymm0, ymmword ptr [rdi]
    add rdi, 32
    sub rsi, 32
    vpmovmskb eax, ymm0
    test eax, eax
    jnz .Lutf8_nonascii
    vpor ymm6, ymm6, ymm7
    vpxor ymm7, ymm7, ymm7
    vpxor ymm5, ymm5, ymm5
    cmp rsi, 32
    jae .Lutf8_32_loop
    jmp .Lutf8_tail
.Lutf8_nonascii:
    UTF8_STEP_AVX2
    cmp rsi, 32
    jae .Lutf8_32_loop
.Lutf8_tail:
    test rsi, rsi
    jz .Lutf8_done
    vpxor ymm0, ymm0, ymm0
    vmovdqu ymmword ptr [rsp], ymm0
    xor ecx, ecx
.Lutf8_copy:
    mov al, byte ptr [rdi + rcx]
    mov byte ptr [rsp + rcx], al
    inc rcx
    cmp rcx, rsi
    jb .Lutf8_copy
    vmovdqu ymm0, ymmword ptr [rsp]
    UTF8_STEP_AVX2
.Lutf8_done:
    vpor ymm6, ymm6, ymm7
    vptest ymm6, ymm6
    sete al
    movzx eax, al
    vzeroupper
    add rsp, 32
    ret
.Lutf8_ok:
    mov eax, 1
    ret
END(k_utf8)

// uint64_t k_equal(const uint8_t *p, const uint8_t *q, uint64_t n)
// Returns 1 if p[0..n] == q[0..n], else 0.
FN(k_equal)
    cmp rdx, 32
    jb .Leq_lt32
    lea r8, [rdx - 32]
    xor ecx, ecx
.Leq_32_loop:
    vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vpcmpeqb ymm0, ymm0, ymmword ptr [rsi + rcx]
    vpmovmskb eax, ymm0
    cmp eax, -1
    jne .Leq_32_no
    cmp rcx, r8
    je .Leq_32_yes
    add rcx, 32
    cmp rcx, r8
    cmova rcx, r8
    jmp .Leq_32_loop
.Leq_32_yes:
    mov eax, 1
    vzeroupper
    ret
.Leq_32_no:
    xor eax, eax
    vzeroupper
    ret
.Leq_lt32:
    cmp rdx, 16
    jb .Leq_lt16
    vmovdqu xmm0, xmmword ptr [rdi]
    vpcmpeqb xmm0, xmm0, xmmword ptr [rsi]
    vpmovmskb eax, xmm0
    cmp eax, 0xffff
    jne .Leq_no
    vmovdqu xmm0, xmmword ptr [rdi + rdx - 16]
    vpcmpeqb xmm0, xmm0, xmmword ptr [rsi + rdx - 16]
    vpmovmskb eax, xmm0
    cmp eax, 0xffff
    sete al
    movzx eax, al
    ret
.Leq_lt16:
    cmp rdx, 8
    jb .Leq_lt8
    mov rax, [rdi]
    cmp rax, [rsi]
    jne .Leq_no
    mov rax, [rdi + rdx - 8]
    cmp rax, [rsi + rdx - 8]
    sete al
    movzx eax, al
    ret
.Leq_lt8:
    cmp rdx, 4
    jb .Leq_lt4
    mov eax, [rdi]
    cmp eax, [rsi]
    jne .Leq_no
    mov eax, [rdi + rdx - 4]
    cmp eax, [rsi + rdx - 4]
    sete al
    movzx eax, al
    ret
.Leq_lt4:
    xor ecx, ecx
    test rdx, rdx
    jz .Leq_yes
.Leq_s_loop:
    mov al, [rdi + rcx]
    cmp al, [rsi + rcx]
    jne .Leq_no
    inc rcx
    cmp rcx, rdx
    jb .Leq_s_loop
.Leq_yes:
    mov eax, 1
    ret
.Leq_no:
    xor eax, eax
    ret
END(k_equal)

// int64_t k_compare(const STR *a, const STR *b)
// Unsigned byte-order comparison, then length. Returns < 0, 0, or > 0.
FN(k_compare)
    mov r8, [rdi]                   // a->p
    mov r9, [rdi + 8]               // a->n
    mov r10, [rsi]                  // b->p
    mov r11, [rsi + 8]              // b->n
    mov rdx, r9
    cmp r9, r11
    cmova rdx, r11                  // min_n
    cmp rdx, 32
    jb .Lcmp_lt32
    lea rsi, [rdx - 32]
    xor ecx, ecx
.Lcmp_32_loop:
    vmovdqu ymm0, ymmword ptr [r8 + rcx]
    vpcmpeqb ymm0, ymm0, ymmword ptr [r10 + rcx]
    vpmovmskb eax, ymm0
    not eax
    test eax, eax
    jnz .Lcmp_32_diff
    cmp rcx, rsi
    je .Lcmp_32_len
    add rcx, 32
    cmp rcx, rsi
    cmova rcx, rsi
    jmp .Lcmp_32_loop
.Lcmp_32_diff:
    tzcnt eax, eax
    add rcx, rax
    movzx eax, byte ptr [r8 + rcx]
    movzx edx, byte ptr [r10 + rcx]
    sub rax, rdx
    vzeroupper
    ret
.Lcmp_32_len:
    vzeroupper
    jmp .Lcmp_len
.Lcmp_lt32:
    cmp rdx, 16
    jb .Lcmp_scalar
    lea rsi, [rdx - 16]
    xor ecx, ecx
.Lcmp_16_loop:
    vmovdqu xmm0, xmmword ptr [r8 + rcx]
    vpcmpeqb xmm0, xmm0, xmmword ptr [r10 + rcx]
    vpmovmskb eax, xmm0
    xor eax, 0xffff
    test eax, eax
    jnz .Lcmp_16_diff
    cmp rcx, rsi
    je .Lcmp_len
    mov rcx, rsi
    jmp .Lcmp_16_loop
.Lcmp_16_diff:
    tzcnt eax, eax
    add rcx, rax
    movzx eax, byte ptr [r8 + rcx]
    movzx edx, byte ptr [r10 + rcx]
    sub rax, rdx
    ret
.Lcmp_scalar:
    xor ecx, ecx
    test rdx, rdx
    jz .Lcmp_len
.Lcmp_s_loop:
    movzx eax, byte ptr [r8 + rcx]
    movzx edi, byte ptr [r10 + rcx]
    sub rax, rdi
    jne .Lcmp_ret
    inc rcx
    cmp rcx, rdx
    jb .Lcmp_s_loop
.Lcmp_len:
    xor eax, eax
    cmp r9, r11
    jb .Lcmp_lt
    ja .Lcmp_gt
.Lcmp_ret:
    ret
.Lcmp_lt:
    mov rax, -1
    ret
.Lcmp_gt:
    mov eax, 1
    ret
END(k_compare)

// uint32_t k_hash(const uint8_t *p, uint64_t n)
// Fast 32-bit hash using 128-bit multiply-fold (identical on arm64 and x86-64).
FN(k_hash)
    mov r8, [rip + hash_k1]
    mov r9, [rip + hash_k2]
    mov r10, [rip + hash_k3]
    mov r11, rsi
    xor r11, r8
    cmp rsi, 8
    jb .Lhash_lt8
    lea r8, [rsi - 8]
    xor ecx, ecx
.Lhash_8_loop:
    mov rax, [rdi + rcx]
    xor rax, r11
    mul r9
    xor rax, rdx
    mov r11, rax
    cmp rcx, r8
    je .Lhash_fin
    add rcx, 8
    cmp rcx, r8
    cmova rcx, r8
    jmp .Lhash_8_loop
.Lhash_lt8:
    cmp rsi, 4
    jb .Lhash_lt4
    mov eax, [rdi]
    mov ecx, [rdi + rsi - 4]
    shl rcx, 32
    or rax, rcx
    xor rax, r11
    mul r9
    xor rax, rdx
    mov r11, rax
    jmp .Lhash_fin
.Lhash_lt4:
    test rsi, rsi
    jz .Lhash_fin
    movzx eax, byte ptr [rdi]
    mov rcx, rsi
    shr rcx, 1
    movzx edx, byte ptr [rdi + rcx]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [rdi + rsi - 1]
    shl edx, 16
    or eax, edx
    xor rax, r11
    mul r9
    xor rax, rdx
    mov r11, rax
.Lhash_fin:
    mov rax, r11
    xor rax, rsi
    mul r10
    xor rax, rdx
    mov rdx, rax
    shr rdx, 32
    xor eax, edx
    ret
END(k_hash)

NOTE_STACK
