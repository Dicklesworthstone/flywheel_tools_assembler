// sha256.S (arm64): SHA-256 of a text, the content hash of issues.jsonl, and hex.
#include "asm.h"
#include "layout.h"

// A hash that is under way: the state, the bytes that don't fill a block yet, and how many bytes came.
#define SH_STATE 0
#define SH_BUF 32
#define SH_TOTAL 96
#define SH_SIZE 112

RODATA
.p2align 4
sh_start:
    .long 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
sh_hex:
    .ascii "0123456789abcdef"
sh_newline:
    .ascii "\n"

TEXT

// sh_begin(x0 = hash)
sh_begin:
    ADDR x9, sh_start
    ldp q0, q1, [x9]
    stp q0, q1, [x0]
    str xzr, [x0, #SH_TOTAL]
    ret

// sh_add(x0 = hash, x1 = p, x2 = n)
sh_add:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #SH_TOTAL]
    add x10, x9, x21
    str x10, [x19, #SH_TOTAL]
    ands x9, x9, #63                // so many wait in the buffer
    b.eq 3f
    add x11, x19, #SH_BUF
1:  cbz x21, 9f
    ldrb w12, [x20], #1
    strb w12, [x11, x9]
    sub x21, x21, #1
    add x9, x9, #1
    cmp x9, #64
    b.ne 1b
    mov x0, x19
    mov x1, x11
    mov x2, #1
    bl SYM(sha_blocks)
3:  lsr x2, x21, #6
    cbz x2, 4f
    mov x0, x19
    mov x1, x20
    and x9, x21, #~63
    add x20, x20, x9
    and x21, x21, #63
    bl SYM(sha_blocks)
4:  mov x9, #0
    add x11, x19, #SH_BUF
5:  cmp x9, x21
    b.hs 9f
    ldrb w12, [x20, x9]
    strb w12, [x11, x9]
    add x9, x9, #1
    b 5b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_end(x0 = hash, x1 = where the 32 bytes go)
sh_end:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #SH_TOTAL]
    and x9, x9, #63
    add x11, x19, #SH_BUF
    mov w12, #0x80
    strb w12, [x11, x9]
    add x9, x9, #1
    cmp x9, #56
    b.ls 2f
1:  cmp x9, #64                     // no room for the length: one more block
    b.hs 15f
    strb wzr, [x11, x9]
    add x9, x9, #1
    b 1b
15: mov x0, x19
    mov x1, x11
    mov x2, #1
    bl SYM(sha_blocks)
    add x11, x19, #SH_BUF
    mov x9, #0
2:  cmp x9, #56
    b.hs 3f
    strb wzr, [x11, x9]
    add x9, x9, #1
    b 2b
3:  ldr x9, [x19, #SH_TOTAL]
    lsl x9, x9, #3
    rev x9, x9
    str x9, [x11, #56]
    mov x0, x19
    mov x1, x11
    mov x2, #1
    bl SYM(sha_blocks)
    ldp q0, q1, [x19]
    rev32 v0.16b, v0.16b
    rev32 v1.16b, v1.16b
    stp q0, q1, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void sha256(const uint8_t *p, uint64_t n, uint8_t out[32])
FN(sha256)
    stp x29, x30, [sp, #-(48 + SH_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, sp, #48
    bl sh_begin
    add x0, sp, #48
    mov x1, x19
    mov x2, x20
    bl sh_add
    add x0, sp, #48
    mov x1, x21
    bl sh_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + SH_SIZE)
    ret
END(sha256)

// Goes to `place` if w9 is none of space, \t, \n, \x0c, \r. Only the flags change.
.macro NO_SPACE_TO place
    cmp w9, #' '
    ccmp w9, #9, #4, ne
    ccmp w9, #10, #4, ne
    ccmp w9, #12, #4, ne
    ccmp w9, #13, #4, ne
    b.ne \place
.endm

// void jsonl_content_hash(const uint8_t *p, uint64_t n, uint8_t out[32])
// Of each line that isn't blank: its bytes without the ASCII white space around them, and \n. Lines that are so already
// are hashed in one run, where they are.
FN(jsonl_content_hash)
    stp x29, x30, [sp, #-(80 + SH_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // the line
    add x20, x0, x1                 // the end of all
    mov x21, x2
    mov x22, x0                     // from here on nothing is hashed yet, and all before x19 is as it has to be
    add x0, sp, #80
    bl sh_begin
1:  cmp x19, x20
    b.hs 8f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x23, x19, x0                // the line's end
    mov x24, x19                    // without its white space: from x24 to x25
    mov x25, x23
2:  cmp x24, x25
    b.hs 4f
    ldrb w9, [x24]
    NO_SPACE_TO 3f
    add x24, x24, #1
    b 2b
3:  ldrb w9, [x25, #-1]
    NO_SPACE_TO 4f
    sub x25, x25, #1
    b 3b
4:  cmp x24, x25
    b.hs 5f                         // blank
    cmp x24, x19
    b.ne 5f
    cmp x25, x23
    b.ne 5f
    cmp x23, x20
    b.hs 5f                         // the last line, without \n
    add x19, x23, #1
    b 1b
5:  add x0, sp, #80                 // the run in front of this line, then the line by itself
    mov x1, x22
    sub x2, x19, x22
    bl sh_add
    subs x2, x25, x24
    b.ls 6f
    add x0, sp, #80
    mov x1, x24
    bl sh_add
    add x0, sp, #80
    ADDR x1, sh_newline
    mov x2, #1
    bl sh_add
6:  add x19, x23, #1
    cmp x19, x20
    csel x19, x19, x20, lo
    mov x22, x19
    b 1b
8:  add x0, sp, #80
    mov x1, x22
    sub x2, x20, x22
    bl sh_add
    add x0, sp, #80
    mov x1, x21
    bl sh_end
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(80 + SH_SIZE)
    ret
END(jsonl_content_hash)

// void hex32(const uint8_t in[32], uint8_t out[64])
FN(hex32)
    ADDR x9, sh_hex
    ldr q16, [x9]
    ldp q0, q1, [x0]
    movi v17.16b, #15
    ushr v2.16b, v0.16b, #4
    ushr v3.16b, v1.16b, #4
    and v0.16b, v0.16b, v17.16b
    and v1.16b, v1.16b, v17.16b
    tbl v2.16b, {v16.16b}, v2.16b
    tbl v3.16b, {v16.16b}, v3.16b
    tbl v0.16b, {v16.16b}, v0.16b
    tbl v1.16b, {v16.16b}, v1.16b
    zip1 v4.16b, v2.16b, v0.16b
    zip2 v5.16b, v2.16b, v0.16b
    zip1 v6.16b, v3.16b, v1.16b
    zip2 v7.16b, v3.16b, v1.16b
    stp q4, q5, [x1]
    stp q6, q7, [x1, #32]
    ret
END(hex32)

NOTE_STACK
