// unpack.S (arm64): an LZ4 block, as tools/pack.py makes it from br's fixed texts. The input is ours, so nothing checks it.
#include "asm.h"

TEXT
// void unpack(const uint8_t *from, uint8_t *to, uint64_t want): at least `want` bytes to `to`. It stops behind the first piece that reaches
// them, so `to` needs room for the whole text and 16 bytes more. It reads up to 15 bytes behind the block.
// x3 the token, x4 a count, x9 and x10 what is copied from and to.
FN(unpack)
    add x2, x1, x2
1:  ldrb w3, [x0], #1
    lsr w4, w3, #4                  // texts: as many as the high half says, and 15 means that more bytes add to it
    cmp w4, #15
    b.ne 3f
2:  ldrb w5, [x0], #1
    add x4, x4, x5
    cmp w5, #255
    b.eq 2b
3:  mov x9, x0
    mov x10, x1
    add x0, x0, x4
    add x1, x1, x4
4:  ldr q0, [x9], #16
    str q0, [x10], #16
    cmp x10, x1
    b.lo 4b
    cmp x1, x2                      // the last piece has no copy
    b.hs 9f
    ldrh w5, [x0], #2               // how far back the copy begins
    and w4, w3, #15
    cmp w4, #15
    b.ne 6f
5:  ldrb w3, [x0], #1
    add x4, x4, x3
    cmp w3, #255
    b.eq 5b
6:  sub x9, x1, x5
    mov x10, x1
    add x1, x1, x4
    add x1, x1, #4
    cmp x5, #16
    b.lo 8f
7:  ldr q0, [x9], #16
    str q0, [x10], #16
    cmp x10, x1
    b.lo 7b
    cmp x1, x2
    b.lo 1b
    ret
8:  ldrb w3, [x9], #1               // nearer than 16 bytes: it copies what it wrote itself
    strb w3, [x10], #1
    cmp x10, x1
    b.lo 8b
    cmp x1, x2
    b.lo 1b
9:  ret
END(unpack)
NOTE_STACK
