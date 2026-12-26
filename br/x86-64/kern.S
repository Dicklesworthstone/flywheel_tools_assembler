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
FN(k_plain)
    cmp rsi, 32
    jb .Lplain_lt32
    vpbroadcastb ymm1, byte ptr [rip + c_31]
    vpbroadcastb ymm2, byte ptr [rip + c_34]
    vpbroadcastb ymm3, byte ptr [rip + c_92]
    lea rdx, [rsi - 32]
    xor ecx, ecx
.Lplain_32_loop:
    vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vpminub ymm4, ymm0, ymm1
    vpcmpeqb ymm4, ymm4, ymm0
    vpcmpeqb ymm5, ymm0, ymm2
    vpcmpeqb ymm6, ymm0, ymm3
    vpor ymm4, ymm4, ymm5
    vpor ymm4, ymm4, ymm6
    vpmovmskb eax, ymm4
    test eax, eax
    jnz .Lplain_32_found
    cmp rcx, rdx
    je .Lplain_32_all
    add rcx, 32
    cmp rcx, rdx
    cmova rcx, rdx
    jmp .Lplain_32_loop
.Lplain_32_found:
    tzcnt eax, eax
    add rax, rcx
    vzeroupper
    ret
.Lplain_32_all:
    mov rax, rsi
    vzeroupper
    ret
.Lplain_lt32:
    cmp rsi, 16
    jb .Lplain_scalar
    vpbroadcastb xmm1, byte ptr [rip + c_31]
    vpbroadcastb xmm2, byte ptr [rip + c_34]
    vpbroadcastb xmm3, byte ptr [rip + c_92]
    lea rdx, [rsi - 16]
    xor ecx, ecx
.Lplain_16_loop:
    vmovdqu xmm0, xmmword ptr [rdi + rcx]
    vpminub xmm4, xmm0, xmm1
    vpcmpeqb xmm4, xmm4, xmm0
    vpcmpeqb xmm5, xmm0, xmm2
    vpcmpeqb xmm6, xmm0, xmm3
    vpor xmm4, xmm4, xmm5
    vpor xmm4, xmm4, xmm6
    vpmovmskb eax, xmm4
    test eax, eax
    jnz .Lplain_16_found
    cmp rcx, rdx
    je .Lplain_all
    mov rcx, rdx
    jmp .Lplain_16_loop
.Lplain_16_found:
    tzcnt eax, eax
    add rax, rcx
    ret
.Lplain_all:
    mov rax, rsi
    ret
.Lplain_scalar:
    xor eax, eax
    test rsi, rsi
    jz .Lplain_s_ret
.Lplain_s_loop:
    movzx ecx, byte ptr [rdi + rax]
    cmp ecx, 32
    jb .Lplain_s_ret
    cmp ecx, 34
    je .Lplain_s_ret
    cmp ecx, 92
    je .Lplain_s_ret
    inc rax
    cmp rax, rsi
    jb .Lplain_s_loop
.Lplain_s_ret:
    ret
END(k_plain)

// uint64_t k_ascii(const uint8_t *p, uint64_t n)
// Returns count of leading bytes < 128.
FN(k_ascii)
    cmp rsi, 32
    jb .Lascii_lt32
    lea rdx, [rsi - 32]
    xor ecx, ecx
.Lascii_32_loop:
    vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vpmovmskb eax, ymm0
    test eax, eax
    jnz .Lascii_32_found
    cmp rcx, rdx
    je .Lascii_32_all
    add rcx, 32
    cmp rcx, rdx
    cmova rcx, rdx
    jmp .Lascii_32_loop
.Lascii_32_found:
    tzcnt eax, eax
    add rax, rcx
    vzeroupper
    ret
.Lascii_32_all:
    mov rax, rsi
    vzeroupper
    ret
.Lascii_lt32:
    cmp rsi, 16
    jb .Lascii_scalar
    lea rdx, [rsi - 16]
    xor ecx, ecx
.Lascii_16_loop:
    vmovdqu xmm0, xmmword ptr [rdi + rcx]
    vpmovmskb eax, xmm0
    test eax, eax
    jnz .Lascii_16_found
    cmp rcx, rdx
    je .Lascii_all
    mov rcx, rdx
    jmp .Lascii_16_loop
.Lascii_16_found:
    tzcnt eax, eax
    add rax, rcx
    ret
.Lascii_all:
    mov rax, rsi
    ret
.Lascii_scalar:
    xor eax, eax
    test rsi, rsi
    jz .Lascii_s_ret
.Lascii_s_loop:
    test byte ptr [rdi + rax], 0x80
    jnz .Lascii_s_ret
    inc rax
    cmp rax, rsi
    jb .Lascii_s_loop
.Lascii_s_ret:
    ret
END(k_ascii)

// uint64_t k_line(const uint8_t *p, uint64_t n)
// Returns count of leading bytes != '\n' (10).
FN(k_line)
    cmp rsi, 32
    jb .Lline_lt32
    vpbroadcastb ymm1, byte ptr [rip + c_10]
    lea rdx, [rsi - 32]
    xor ecx, ecx
.Lline_32_loop:
    vmovdqu ymm0, ymmword ptr [rdi + rcx]
    vpcmpeqb ymm0, ymm0, ymm1
    vpmovmskb eax, ymm0
    test eax, eax
    jnz .Lline_32_found
    cmp rcx, rdx
    je .Lline_32_all
    add rcx, 32
    cmp rcx, rdx
    cmova rcx, rdx
    jmp .Lline_32_loop
.Lline_32_found:
    tzcnt eax, eax
    add rax, rcx
    vzeroupper
    ret
.Lline_32_all:
    mov rax, rsi
    vzeroupper
    ret
.Lline_lt32:
    cmp rsi, 16
    jb .Lline_scalar
    vpbroadcastb xmm1, byte ptr [rip + c_10]
    lea rdx, [rsi - 16]
    xor ecx, ecx
.Lline_16_loop:
    vmovdqu xmm0, xmmword ptr [rdi + rcx]
    vpcmpeqb xmm0, xmm0, xmm1
    vpmovmskb eax, xmm0
    test eax, eax
    jnz .Lline_16_found
    cmp rcx, rdx
    je .Lline_all
    mov rcx, rdx
    jmp .Lline_16_loop
.Lline_16_found:
    tzcnt eax, eax
    add rax, rcx
    ret
.Lline_all:
    mov rax, rsi
    ret
.Lline_scalar:
    xor eax, eax
    test rsi, rsi
    jz .Lline_s_ret
.Lline_s_loop:
    cmp byte ptr [rdi + rax], 10
    je .Lline_s_ret
    inc rax
    cmp rax, rsi
    jb .Lline_s_loop
.Lline_s_ret:
    ret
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
