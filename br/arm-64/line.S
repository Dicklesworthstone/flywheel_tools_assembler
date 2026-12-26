// line.S (arm64): the command line. In doubt it says NOT_MINE, and br-full reads the line as clap does.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

TEXT

// line_read(): --now SECONDS (the harness's clock) or the system's clock, then the command word's index into CTX_CMD.
// 0, or NOT_MINE: any other option before the command isn't native yet.
FN(line_read)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, SYM(g_ctx)
    add x0, x19, #CTX_NOW_SEC
    bl SYM(sys_clock)
    ldp x20, x21, [x19, #CTX_ARGC]  // the count, and argv
    mov x22, #1
1:  cmp x22, x20
    b.ge 8f
    ldr x0, [x21, x22, lsl #3]
    ADDR x2, word_now
    bl SYM(c_equal)
    cbz x0, 2f
    add x22, x22, #1
    cmp x22, x20
    b.ge 8f
    ldr x0, [x21, x22, lsl #3]
    bl SYM(c_number)
    tbnz x0, #63, 8f
    stp x0, xzr, [x19, #CTX_NOW_SEC]
    add x22, x22, #1
    b 1b
2:  str x22, [x19, #CTX_CMD]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(line_read)

// c_number(C string of 1 to 18 digits): its value, or NOT_MINE
FN(c_number)
    mov x1, x0
    mov x0, #0
    mov x3, #0
    mov x5, #10
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 3f
    madd x0, x0, x5, x2
    add x3, x3, #1
    cmp x3, #18
    b.hi 3f
    b 1b
2:  cbz x3, 3f
    ret
3:  mov x0, #NOT_MINE
    ret
END(c_number)

RODATA
word_now: .asciz "--now"

NOTE_STACK
