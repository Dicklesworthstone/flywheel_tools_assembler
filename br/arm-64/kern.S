// kern.S (arm64): vectorized byte scans, Keiser-Lemire UTF-8 validator, compare, and hash.
// NEON 4x16 (64 bytes/iter) loops with overlapping last vector when length allows, else scalar bytes.
// Never reads before p or past p + n.
#include "asm.h"
#include "layout.h"

RODATA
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
utf8_max_val:
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF
    .byte 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xEF, 0xDF, 0xBF
.p2align 3
hash_k1: .quad 0x9E3779B97F4A7C15
hash_k2: .quad 0xBF58476D1CE4E5B9
hash_k3: .quad 0x94D049BB133111EB

TEXT

// uint64_t k_plain(const uint8_t *p, uint64_t n)
// Returns count of leading bytes that are not '"', '\\', or < 32.
FN(k_plain)
    cmp x1, #16
    b.lo .Lplain_scalar
    movi v28.16b, #32
    movi v29.16b, #34
    movi v30.16b, #92
    cmp x1, #64
    b.lo .Lplain_16
    sub x6, x1, #64
    mov x3, #0
.Lplain_64_loop:
    add x9, x0, x3
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    cmhi v4.16b, v28.16b, v0.16b
    cmeq v16.16b, v0.16b, v29.16b
    cmeq v17.16b, v0.16b, v30.16b
    orr v4.16b, v4.16b, v16.16b
    orr v4.16b, v4.16b, v17.16b
    cmhi v5.16b, v28.16b, v1.16b
    cmeq v16.16b, v1.16b, v29.16b
    cmeq v17.16b, v1.16b, v30.16b
    orr v5.16b, v5.16b, v16.16b
    orr v5.16b, v5.16b, v17.16b
    cmhi v6.16b, v28.16b, v2.16b
    cmeq v16.16b, v2.16b, v29.16b
    cmeq v17.16b, v2.16b, v30.16b
    orr v6.16b, v6.16b, v16.16b
    orr v6.16b, v6.16b, v17.16b
    cmhi v7.16b, v28.16b, v3.16b
    cmeq v16.16b, v3.16b, v29.16b
    cmeq v17.16b, v3.16b, v30.16b
    orr v7.16b, v7.16b, v16.16b
    orr v7.16b, v7.16b, v17.16b
    orr v16.16b, v4.16b, v5.16b
    orr v17.16b, v6.16b, v7.16b
    orr v16.16b, v16.16b, v17.16b
    umaxp v16.16b, v16.16b, v16.16b
    fmov x7, d16
    cbnz x7, .Lplain_64_found
    cmp x3, x6
    b.eq .Lplain_all
    add x3, x3, #64
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lplain_64_loop
.Lplain_64_found:
    mov x0, x3
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lplain_idx
    add x0, x0, #16
    shrn v16.8b, v5.8h, #4
    fmov x7, d16
    cbnz x7, .Lplain_idx
    add x0, x0, #16
    shrn v16.8b, v6.8h, #4
    fmov x7, d16
    cbnz x7, .Lplain_idx
    add x0, x0, #16
    shrn v16.8b, v7.8h, #4
    fmov x7, d16
.Lplain_idx:
    rbit x7, x7
    clz x7, x7
    add x0, x0, x7, lsr #2
    ret
.Lplain_16:
    sub x6, x1, #16
    mov x3, #0
.Lplain_16_loop:
    ldr q0, [x0, x3]
    cmhi v4.16b, v28.16b, v0.16b
    cmeq v16.16b, v0.16b, v29.16b
    cmeq v17.16b, v0.16b, v30.16b
    orr v4.16b, v4.16b, v16.16b
    orr v4.16b, v4.16b, v17.16b
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lplain_16_found
    cmp x3, x6
    b.eq .Lplain_all
    add x3, x3, #16
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lplain_16_loop
.Lplain_16_found:
    mov x0, x3
    b .Lplain_idx
.Lplain_all:
    mov x0, x1
    ret
.Lplain_scalar:
    mov x3, #0
    cbz x1, .Lplain_s_done
.Lplain_s_loop:
    ldrb w4, [x0, x3]
    cmp w4, #32
    b.lo .Lplain_s_done
    cmp w4, #34
    b.eq .Lplain_s_done
    cmp w4, #92
    b.eq .Lplain_s_done
    add x3, x3, #1
    cmp x3, x1
    b.lo .Lplain_s_loop
.Lplain_s_done:
    mov x0, x3
    ret
END(k_plain)

// uint64_t k_ascii(const uint8_t *p, uint64_t n)
// Returns count of leading bytes < 128.
FN(k_ascii)
    cmp x1, #16
    b.lo .Lascii_scalar
    cmp x1, #64
    b.lo .Lascii_16
    sub x6, x1, #64
    mov x3, #0
.Lascii_64_loop:
    add x9, x0, x3
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    orr v4.16b, v0.16b, v1.16b
    orr v5.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmlt v4.16b, v4.16b, #0
    umaxp v4.16b, v4.16b, v4.16b
    fmov x7, d4
    cbnz x7, .Lascii_64_found
    cmp x3, x6
    b.eq .Lascii_all
    add x3, x3, #64
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lascii_64_loop
.Lascii_64_found:
    mov x0, x3
    cmlt v4.16b, v0.16b, #0
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lascii_idx
    add x0, x0, #16
    cmlt v4.16b, v1.16b, #0
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lascii_idx
    add x0, x0, #16
    cmlt v4.16b, v2.16b, #0
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lascii_idx
    add x0, x0, #16
    cmlt v4.16b, v3.16b, #0
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
.Lascii_idx:
    rbit x7, x7
    clz x7, x7
    add x0, x0, x7, lsr #2
    ret
.Lascii_16:
    sub x6, x1, #16
    mov x3, #0
.Lascii_16_loop:
    ldr q0, [x0, x3]
    cmlt v4.16b, v0.16b, #0
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lascii_16_found
    cmp x3, x6
    b.eq .Lascii_all
    add x3, x3, #16
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lascii_16_loop
.Lascii_16_found:
    mov x0, x3
    b .Lascii_idx
.Lascii_all:
    mov x0, x1
    ret
.Lascii_scalar:
    mov x3, #0
    cbz x1, .Lascii_s_done
.Lascii_s_loop:
    ldrb w4, [x0, x3]
    tbnz w4, #7, .Lascii_s_done
    add x3, x3, #1
    cmp x3, x1
    b.lo .Lascii_s_loop
.Lascii_s_done:
    mov x0, x3
    ret
END(k_ascii)

// uint64_t k_line(const uint8_t *p, uint64_t n)
// Returns count of leading bytes != '\n' (10).
FN(k_line)
    cmp x1, #16
    b.lo .Lline_scalar
    movi v28.16b, #10
    cmp x1, #64
    b.lo .Lline_16
    sub x6, x1, #64
    mov x3, #0
.Lline_64_loop:
    add x9, x0, x3
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    cmeq v4.16b, v0.16b, v28.16b
    cmeq v5.16b, v1.16b, v28.16b
    cmeq v6.16b, v2.16b, v28.16b
    cmeq v7.16b, v3.16b, v28.16b
    orr v16.16b, v4.16b, v5.16b
    orr v17.16b, v6.16b, v7.16b
    orr v16.16b, v16.16b, v17.16b
    umaxp v16.16b, v16.16b, v16.16b
    fmov x7, d16
    cbnz x7, .Lline_64_found
    cmp x3, x6
    b.eq .Lline_all
    add x3, x3, #64
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lline_64_loop
.Lline_64_found:
    mov x0, x3
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lline_idx
    add x0, x0, #16
    shrn v16.8b, v5.8h, #4
    fmov x7, d16
    cbnz x7, .Lline_idx
    add x0, x0, #16
    shrn v16.8b, v6.8h, #4
    fmov x7, d16
    cbnz x7, .Lline_idx
    add x0, x0, #16
    shrn v16.8b, v7.8h, #4
    fmov x7, d16
.Lline_idx:
    rbit x7, x7
    clz x7, x7
    add x0, x0, x7, lsr #2
    ret
.Lline_16:
    sub x6, x1, #16
    mov x3, #0
.Lline_16_loop:
    ldr q0, [x0, x3]
    cmeq v4.16b, v0.16b, v28.16b
    shrn v16.8b, v4.8h, #4
    fmov x7, d16
    cbnz x7, .Lline_16_found
    cmp x3, x6
    b.eq .Lline_all
    add x3, x3, #16
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lline_16_loop
.Lline_16_found:
    mov x0, x3
    b .Lline_idx
.Lline_all:
    mov x0, x1
    ret
.Lline_scalar:
    mov x3, #0
    cbz x1, .Lline_s_done
.Lline_s_loop:
    ldrb w4, [x0, x3]
    cmp w4, #10
    b.eq .Lline_s_done
    add x3, x3, #1
    cmp x3, x1
    b.lo .Lline_s_loop
.Lline_s_done:
    mov x0, x3
    ret
END(k_line)

// Keiser-Lemire 16-byte UTF-8 validation step.
// State: v20=prev, v21=error, v22=prev_incomplete.
// Tables: v24=b1h, v25=b1l, v26=b2h, v27=max_val, v28=0x0f, v29=0xdf, v30=0xef.
// Clobbers: v4, v5, v6, v7, v16, v17.
.macro UTF8_STEP curr
    ext v4.16b, v20.16b, \curr\().16b, #15
    ext v5.16b, v20.16b, \curr\().16b, #14
    ext v6.16b, v20.16b, \curr\().16b, #13
    ushr v7.16b, v4.16b, #4
    tbl v7.16b, {v24.16b}, v7.16b
    and v16.16b, v4.16b, v28.16b
    tbl v16.16b, {v25.16b}, v16.16b
    ushr v17.16b, \curr\().16b, #4
    tbl v17.16b, {v26.16b}, v17.16b
    and v7.16b, v7.16b, v16.16b
    and v7.16b, v7.16b, v17.16b
    cmhi v5.16b, v5.16b, v29.16b
    cmhi v6.16b, v6.16b, v30.16b
    orr v5.16b, v5.16b, v6.16b
    shl v5.16b, v5.16b, #7
    eor v7.16b, v7.16b, v5.16b
    orr v21.16b, v21.16b, v7.16b
    uqsub v22.16b, \curr\().16b, v27.16b
    mov v20.16b, \curr\().16b
.endm

// uint64_t k_utf8(const uint8_t *p, uint64_t n)
// Returns 1 if valid UTF-8 (RFC 3629 / Rust str), else 0.
FN(k_utf8)
    cbz x1, .Lutf8_ok
    sub sp, sp, #16
    ADDR x9, utf8_b1h
    ldp q24, q25, [x9]
    ldp q26, q27, [x9, #32]
    movi v28.16b, #0x0f
    movi v29.16b, #0xdf
    movi v30.16b, #0xef
    movi v20.16b, #0
    movi v21.16b, #0
    movi v22.16b, #0
    cmp x1, #64
    b.lo .Lutf8_16_check
.Lutf8_64_loop:
    ldp q0, q1, [x0]
    ldp q2, q3, [x0, #32]
    add x0, x0, #64
    sub x1, x1, #64
    orr v4.16b, v0.16b, v1.16b
    orr v5.16b, v2.16b, v3.16b
    orr v4.16b, v4.16b, v5.16b
    cmlt v4.16b, v4.16b, #0
    umaxp v4.16b, v4.16b, v4.16b
    fmov x9, d4
    cbnz x9, .Lutf8_64_nonascii
    orr v21.16b, v21.16b, v22.16b
    movi v22.16b, #0
    movi v20.16b, #0
    cmp x1, #64
    b.hs .Lutf8_64_loop
    b .Lutf8_16_check
.Lutf8_64_nonascii:
    UTF8_STEP v0
    UTF8_STEP v1
    UTF8_STEP v2
    UTF8_STEP v3
    cmp x1, #64
    b.hs .Lutf8_64_loop
.Lutf8_16_check:
    cmp x1, #16
    b.lo .Lutf8_tail
.Lutf8_16_loop:
    ldr q0, [x0], #16
    sub x1, x1, #16
    cmlt v4.16b, v0.16b, #0
    umaxp v4.16b, v4.16b, v4.16b
    fmov x9, d4
    cbnz x9, .Lutf8_16_nonascii
    orr v21.16b, v21.16b, v22.16b
    movi v22.16b, #0
    movi v20.16b, #0
    cmp x1, #16
    b.hs .Lutf8_16_loop
    b .Lutf8_tail
.Lutf8_16_nonascii:
    UTF8_STEP v0
    cmp x1, #16
    b.hs .Lutf8_16_loop
.Lutf8_tail:
    cbz x1, .Lutf8_done
    stp xzr, xzr, [sp]
    mov x9, #0
.Lutf8_copy:
    ldrb w10, [x0, x9]
    strb w10, [sp, x9]
    add x9, x9, #1
    cmp x9, x1
    b.lo .Lutf8_copy
    ldr q0, [sp]
    UTF8_STEP v0
.Lutf8_done:
    orr v21.16b, v21.16b, v22.16b
    umaxp v21.16b, v21.16b, v21.16b
    fmov x9, d21
    cmp x9, #0
    cset x0, eq
    add sp, sp, #16
    ret
.Lutf8_ok:
    mov x0, #1
    ret
END(k_utf8)

// uint64_t k_equal(const uint8_t *p, const uint8_t *q, uint64_t n)
// Returns 1 if p[0..n] == q[0..n], else 0.
FN(k_equal)
    cmp x2, #16
    b.lo .Leq_small
    cmp x2, #64
    b.lo .Leq_16
    sub x6, x2, #64
    mov x3, #0
.Leq_64_loop:
    add x9, x0, x3
    add x10, x1, x3
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    orr v0.16b, v0.16b, v1.16b
    orr v2.16b, v2.16b, v3.16b
    orr v0.16b, v0.16b, v2.16b
    umaxp v0.16b, v0.16b, v0.16b
    fmov x7, d0
    cbnz x7, .Leq_no
    cmp x3, x6
    b.eq .Leq_yes
    add x3, x3, #64
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Leq_64_loop
.Leq_16:
    sub x6, x2, #16
    mov x3, #0
.Leq_16_loop:
    ldr q0, [x0, x3]
    ldr q1, [x1, x3]
    eor v0.16b, v0.16b, v1.16b
    umaxp v0.16b, v0.16b, v0.16b
    fmov x7, d0
    cbnz x7, .Leq_no
    cmp x3, x6
    b.eq .Leq_yes
    add x3, x3, #16
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Leq_16_loop
.Leq_small:
    cmp x2, #8
    b.lo .Leq_lt8
    ldr x4, [x0]
    ldr x5, [x1]
    cmp x4, x5
    b.ne .Leq_no
    sub x6, x2, #8
    ldr x4, [x0, x6]
    ldr x5, [x1, x6]
    cmp x4, x5
    cset x0, eq
    ret
.Leq_lt8:
    cmp x2, #4
    b.lo .Leq_lt4
    ldr w4, [x0]
    ldr w5, [x1]
    cmp w4, w5
    b.ne .Leq_no
    sub x6, x2, #4
    ldr w4, [x0, x6]
    ldr w5, [x1, x6]
    cmp w4, w5
    cset x0, eq
    ret
.Leq_lt4:
    mov x3, #0
    cbz x2, .Leq_yes
.Leq_s_loop:
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne .Leq_no
    add x3, x3, #1
    cmp x3, x2
    b.lo .Leq_s_loop
.Leq_yes:
    mov x0, #1
    ret
.Leq_no:
    mov x0, #0
    ret
END(k_equal)

// int64_t k_compare(const STR *a, const STR *b)
// Unsigned byte-order comparison, then length. Returns < 0, 0, or > 0.
FN(k_compare)
    ldp x2, x3, [x0]                // x2 = a->p, x3 = a->n
    ldp x4, x5, [x1]                // x4 = b->p, x5 = b->n
    cmp x3, x5
    csel x6, x3, x5, lo             // x6 = min_n
    cmp x6, #16
    b.lo .Lcmp_scalar
    cmp x6, #64
    b.lo .Lcmp_16
    sub x7, x6, #64
    mov x8, #0
.Lcmp_64_loop:
    add x9, x2, x8
    add x10, x4, x8
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x10]
    ldp q6, q7, [x10, #32]
    eor v0.16b, v0.16b, v4.16b
    eor v1.16b, v1.16b, v5.16b
    eor v2.16b, v2.16b, v6.16b
    eor v3.16b, v3.16b, v7.16b
    orr v16.16b, v0.16b, v1.16b
    orr v17.16b, v2.16b, v3.16b
    orr v16.16b, v16.16b, v17.16b
    umaxp v16.16b, v16.16b, v16.16b
    fmov x11, d16
    cbnz x11, .Lcmp_64_diff
    cmp x8, x7
    b.eq .Lcmp_len
    add x8, x8, #64
    cmp x8, x7
    csel x8, x7, x8, hi
    b .Lcmp_64_loop
.Lcmp_64_diff:
    cmtst v16.16b, v0.16b, v0.16b
    shrn v16.8b, v16.8h, #4
    fmov x11, d16
    cbnz x11, .Lcmp_byte
    add x8, x8, #16
    cmtst v16.16b, v1.16b, v1.16b
    shrn v16.8b, v16.8h, #4
    fmov x11, d16
    cbnz x11, .Lcmp_byte
    add x8, x8, #16
    cmtst v16.16b, v2.16b, v2.16b
    shrn v16.8b, v16.8h, #4
    fmov x11, d16
    cbnz x11, .Lcmp_byte
    add x8, x8, #16
    cmtst v16.16b, v3.16b, v3.16b
    shrn v16.8b, v16.8h, #4
    fmov x11, d16
.Lcmp_byte:
    rbit x11, x11
    clz x11, x11
    add x8, x8, x11, lsr #2
    ldrb w0, [x2, x8]
    ldrb w1, [x4, x8]
    sub x0, x0, x1
    ret
.Lcmp_16:
    sub x7, x6, #16
    mov x8, #0
.Lcmp_16_loop:
    ldr q0, [x2, x8]
    ldr q1, [x4, x8]
    eor v0.16b, v0.16b, v1.16b
    cmtst v16.16b, v0.16b, v0.16b
    shrn v16.8b, v16.8h, #4
    fmov x11, d16
    cbnz x11, .Lcmp_byte
    cmp x8, x7
    b.eq .Lcmp_len
    add x8, x8, #16
    cmp x8, x7
    csel x8, x7, x8, hi
    b .Lcmp_16_loop
.Lcmp_scalar:
    mov x8, #0
    cbz x6, .Lcmp_len
.Lcmp_s_loop:
    ldrb w0, [x2, x8]
    ldrb w1, [x4, x8]
    subs x0, x0, x1
    b.ne .Lcmp_ret
    add x8, x8, #1
    cmp x8, x6
    b.lo .Lcmp_s_loop
.Lcmp_len:
    cmp x3, x5
    b.lo .Lcmp_lt
    b.hi .Lcmp_gt
    mov x0, #0
.Lcmp_ret:
    ret
.Lcmp_lt:
    mov x0, #-1
    ret
.Lcmp_gt:
    mov x0, #1
    ret
END(k_compare)

// uint32_t k_hash(const uint8_t *p, uint64_t n)
// Fast 32-bit hash using 128-bit multiply-fold (identical on arm64 and x86-64).
FN(k_hash)
    ADDR x9, hash_k1
    ldp x10, x11, [x9]              // x10 = K1, x11 = K2
    ldr x12, [x9, #16]              // x12 = K3
    eor x2, x1, x10                 // h = n ^ K1
    cmp x1, #8
    b.lo .Lhash_lt8
    sub x6, x1, #8
    mov x3, #0
.Lhash_8_loop:
    ldr x4, [x0, x3]
    eor x4, x2, x4
    mul x5, x4, x11
    umulh x4, x4, x11
    eor x2, x5, x4
    cmp x3, x6
    b.eq .Lhash_fin
    add x3, x3, #8
    cmp x3, x6
    csel x3, x6, x3, hi
    b .Lhash_8_loop
.Lhash_lt8:
    cmp x1, #4
    b.lo .Lhash_lt4
    ldr w4, [x0]
    sub x3, x1, #4
    ldr w5, [x0, x3]
    orr x4, x4, x5, lsl #32
    eor x4, x2, x4
    mul x5, x4, x11
    umulh x4, x4, x11
    eor x2, x5, x4
    b .Lhash_fin
.Lhash_lt4:
    cbz x1, .Lhash_fin
    ldrb w4, [x0]
    lsr x3, x1, #1
    ldrb w5, [x0, x3]
    sub x3, x1, #1
    ldrb w6, [x0, x3]
    orr x4, x4, x5, lsl #8
    orr x4, x4, x6, lsl #16
    eor x4, x2, x4
    mul x5, x4, x11
    umulh x4, x4, x11
    eor x2, x5, x4
.Lhash_fin:
    eor x4, x2, x1
    mul x5, x4, x12
    umulh x4, x4, x12
    eor x2, x5, x4
    eor x0, x2, x2, lsr #32
    mov w0, w0
    ret
END(k_hash)

NOTE_STACK
