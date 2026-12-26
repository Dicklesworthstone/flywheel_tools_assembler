// main.S (arm64): which command this is, its handler, and br-full for all that isn't native yet.
// A handler returns its status (0..255), or NOT_MINE. Nothing is written before that, so br-full always starts clean.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

RODATA
TEXT_LIT no_full, "br: br-full isn't beside this program, and this command needs it\n"
TEXT_LIT not_native, "br: not native yet\n"

TEXT

// text_is(address, length, C string): 1 if they are the same
FN(text_is)
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cbz w3, 3f
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret
END(text_is)

// c_length(C string)
FN(c_length)
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret
END(c_length)

// env_find(C string "NAME="): the value, a C string, or 0
FN(env_find)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ENVP]
1:  ldr x10, [x9], #8
    cbz x10, 4f
    mov x11, x0
2:  ldrb w12, [x11], #1
    cbz w12, 3f
    ldrb w13, [x10], #1
    cmp w12, w13
    b.eq 2b
    b 1b
3:  mov x0, x10
    ret
4:  mov x0, #0
    ret
END(env_find)

// br_main(): the exit status
FN(br_main)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ADDR x0, name_no_fallback
    bl SYM(env_find)
    str x0, [x19, #CTX_NO_FALLBACK]
    bl SYM(line_read)               // the global options and the command, into g_ctx
    cmn x0, #1
    b.eq 8f
    // each handler in the table: name, function
    ADDR x20, handlers
    ldr x21, [x19, #CTX_CMD]
    cbz x21, 8f
    ldr x0, [x19, #CTX_ARGV]
    ldr x21, [x0, x21, lsl #3]      // the command word
1:  ldr x2, [x20]
    cbz x2, 8f
    mov x0, x21
    bl SYM(c_equal)
    cbnz x0, 2f
    add x20, x20, #16
    b 1b
2:  ldr x1, [x20, #8]
    blr x1
    cmn x0, #1
    b.eq 8f
    mov x20, x0
    bl SYM(store_unchanged)         // a commit came between two pages: br-full reads it again, with br's locks
    cbnz x0, 8f
    ldp x1, x2, [x19, #CTX_OUT_PTR]
    mov x0, #1
    bl SYM(write_all)
    ldp x1, x2, [x19, #CTX_NOTE]
    cbz x2, 3f
    mov x0, #2
    bl SYM(write_all)
3:  mov x0, x20
    b 9f
8:  bl SYM(run_full)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(br_main)

// out_as_note(x0 = a length of the answer): what stands behind it goes to standard error
FN(out_as_note)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ldp x20, x21, [x19, #CTX_OUT_PTR]
    str x0, [x19, #CTX_OUT_LEN]
    add x20, x20, x0
    sub x21, x21, x0
    mov x0, x21
    bl SYM(arena_alloc)
    stp x0, x21, [x19, #CTX_NOTE]
1:  cbz x21, 2f
    ldrb w9, [x20], #1
    strb w9, [x0], #1
    sub x21, x21, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(out_as_note)

// c_equal(C string, -, C string)
FN(c_equal)
1:  ldrb w3, [x0], #1
    ldrb w4, [x2], #1
    cmp w3, w4
    b.ne 2f
    cbnz w3, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret
END(c_equal)

// run_full(): the same line by br-full, beside this program or where BR_FULL says. It returns only if that can't run.
FN(run_full)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_ctx)
    ldr x0, [x19, #CTX_NO_FALLBACK]
    cbnz x0, 7f
    ADDR x0, name_full
    bl SYM(env_find)
    cbnz x0, 5f
    mov x0, #4096
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, #4000
    bl SYM(sys_self)
    tbnz x0, #63, 8f
1:  cbz x0, 2f                      // back to the last slash
    sub x1, x0, #1
    ldrb w2, [x20, x1]
    cmp w2, #'/'
    b.eq 2f
    mov x0, x1
    b 1b
2:  add x0, x20, x0
    ADDR x1, full_program
3:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 3b
    mov x0, x20
5:  ldp x1, x2, [x19, #CTX_ARGV]
    bl SYM(sys_execve)
8:  mov x0, #2
    ADDR x1, no_full
    mov x2, #no_full_len
    bl SYM(write_all)
    mov x0, #7
    b 9f
7:  mov x0, #2
    ADDR x1, not_native
    mov x2, #not_native_len
    bl SYM(write_all)
    mov x0, #97
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(run_full)

RODATA
// The addresses of name and handler; a 0 ends it. include/handlers.h has the list for both machines.
.macro ENTRY text, function
    .quad \text
    .quad \function
.endm
.macro NAME label, text
\label: .asciz "\text"
.endm
#define HANDLER(id, text, function) NAME h_##id, text
#include "handlers.h"
#undef HANDLER
RELRO
.p2align 3
handlers:
#define HANDLER(id, text, function) ENTRY h_##id, SYM(function)
#include "handlers.h"
    .quad 0
RODATA
name_no_fallback: .asciz "BR_ASM_NO_FALLBACK="
name_full: .asciz "BR_FULL="
full_program: .asciz "br-full"

NOTE_STACK
