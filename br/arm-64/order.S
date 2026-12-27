// order.S (arm64): issues in the order of S6.3: a key of 16 bytes for each, and a merge sort of the keys.
#include "asm.h"
#include "layout.h"

TEXT

// ks_less: is the key at x9 before the one at x10? lo if so; with equal dates the id decides, which are never the same.
// It takes the issues in x22, and changes x0 to x8 and x11 to x16.
.macro KEY_LESS otherwise
    ldr x11, [x9]
    ldr x12, [x10]
    cmp x11, x12
    b.ne \otherwise\()f
    ldr w11, [x9, #K_LOW]
    ldr w12, [x10, #K_LOW]
    cmp w11, w12
    b.ne \otherwise\()f
    bl ks_by_id
    cmp w0, #1                      // lo if it is less
\otherwise:
.endm

// KEY *keys_sorted(KEY *keys, uint64_t count, const ISSUE *issues): the same keys in order, there or in a new place
FN(keys_sorted)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // where they are
    mov x20, x1
    mov x22, x2
    cmp x20, #2
    b.lo 90f
    // In order already?
    mov x9, x19
    add x23, x19, x20, lsl #4
1:  add x10, x9, #16
    cmp x10, x23
    b.hs 90f
    KEY_LESS 2
2:  b.hs 3f
    add x9, x9, #16
    b 1b
3:  lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x21, x0                     // where they go
    mov x24, #16                    // the length of a run in bytes
10: mov x25, #0                     // the pair of runs that is merged
    lsl x26, x20, #4                // all of them
    mov x28, x21                    // the next place
11: cmp x25, x26
    b.hs 30f
    add x9, x19, x25                // the first run's next, and its end
    add x13, x25, x24
    cmp x13, x26
    csel x13, x13, x26, lo
    add x10, x19, x13               // the second one's, which begins where the first ends
    mov x23, x10
    add x25, x13, x24
    cmp x25, x26
    csel x25, x25, x26, lo
    add x27, x19, x25
20: cmp x9, x23
    b.hs 24f
    cmp x10, x27
    b.hs 25f
    KEY_LESS 21
21: b.lo 22f
    ldr q0, [x10], #16
    str q0, [x28], #16
    b 20b
22: ldr q0, [x9], #16
    str q0, [x28], #16
    b 20b
24: cmp x10, x27                    // the rest of the second
    b.hs 11b
    ldr q0, [x10], #16
    str q0, [x28], #16
    b 24b
25: ldr q0, [x9], #16               // of the first
    str q0, [x28], #16
    cmp x9, x23
    b.lo 25b
    b 11b
30: mov x9, x19
    mov x19, x21
    mov x21, x9
    lsl x24, x24, #1
    cmp x24, x26
    b.lo 10b
90: mov x0, x19
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(keys_sorted)

// w0 = 0 if the id behind the key at x9 is less than that at x10, else 1. Keeps both.
ks_by_id:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x9, x10, [sp, #16]
    mov x13, #ISSUE_SIZE
    ldr w0, [x9, #K_INDEX]
    ldr w1, [x10, #K_INDEX]
    madd x0, x0, x13, x22
    madd x1, x1, x13, x22
    bl SYM(k_compare)               // of the STR at I_ID, which is the first field
    ldp x9, x10, [sp, #16]
    ldp x29, x30, [sp], #32
    cmp x0, #0
    cset w0, ge
    ret

NOTE_STACK
