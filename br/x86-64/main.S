// main.S (x86-64): which command this is, its handler, and br-full for all that isn't native yet.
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
1:  movzx ecx, byte ptr [rdx]
    inc rdx
    test rsi, rsi
    je 2f
    movzx eax, byte ptr [rdi]
    inc rdi
    dec rsi
    test ecx, ecx
    je 3f
    cmp ecx, eax
    je 1b
3:  xor eax, eax
    ret
2:  xor eax, eax
    test ecx, ecx
    sete al
    ret
END(text_is)

// c_length(C string)
FN(c_length)
    xor eax, eax
1:  cmp byte ptr [rdi + rax], 0
    je 2f
    inc rax
    jmp 1b
2:  ret
END(c_length)

// c_equal(C string, C string)
FN(c_equal)
    xor eax, eax
1:  movzx ecx, byte ptr [rdi]
    movzx edx, byte ptr [rsi]
    inc rdi
    inc rsi
    cmp ecx, edx
    jne 2f
    test ecx, ecx
    jne 1b
    inc eax
2:  ret
END(c_equal)

// env_find(C string "NAME="): the value, a C string, or 0
FN(env_find)
    lea rcx, [rip + SYM(g_ctx)]
    mov rcx, [rcx + CTX_ENVP]
1:  mov rax, [rcx]
    add rcx, 8
    test rax, rax
    je 4f
    mov rsi, rdi
2:  movzx edx, byte ptr [rsi]
    test edx, edx
    je 4f
    cmp dl, [rax]
    jne 1b
    inc rsi
    inc rax
    jmp 2b
4:  ret
END(env_find)

// br_main(): the exit status
FN(br_main)
    push rbx
    push r12
    push r13
    lea rbx, [rip + SYM(g_ctx)]
    lea rdi, [rip + name_no_fallback]
    call SYM(env_find)
    mov [rbx + CTX_NO_FALLBACK], rax
    call SYM(line_read)             // the global options and the command, into g_ctx
    cmp rax, NOT_MINE
    je 8f
    mov rcx, [rbx + CTX_CMD]
    test rcx, rcx
    je 8f
    mov rax, [rbx + CTX_ARGV]
    mov r13, [rax + 8*rcx]          // the command word
    lea r12, [rip + handlers]
1:  mov rsi, [r12]
    test rsi, rsi
    je 8f
    mov rdi, r13
    call SYM(c_equal)
    test eax, eax
    jne 2f
    add r12, 16
    jmp 1b
2:  call qword ptr [r12 + 8]
    cmp rax, NOT_MINE
    je 8f
    mov r12, rax
    mov edi, 1
    mov rsi, [rbx + CTX_OUT_PTR]
    mov rdx, [rbx + CTX_OUT_LEN]
    call SYM(write_all)
    mov rax, r12
    jmp 9f
8:  call SYM(run_full)
9:  pop r13
    pop r12
    pop rbx
    ret
END(br_main)

// run_full(): the same line by br-full, beside this program or where BR_FULL says. It returns only if that can't run.
FN(run_full)
    push rbx
    push r12
    sub rsp, 8
    lea rbx, [rip + SYM(g_ctx)]
    cmp qword ptr [rbx + CTX_NO_FALLBACK], 0
    jne 7f
    lea rdi, [rip + name_full]
    call SYM(env_find)
    test rax, rax
    jne 5f
    mov edi, 4096
    call SYM(arena_alloc)
    mov r12, rax
    mov rdi, rax
    mov esi, 4000
    call SYM(sys_self)
    test rax, rax
    js 8f
1:  test rax, rax                   // back to the last slash
    je 2f
    cmp byte ptr [r12 + rax - 1], '/'
    je 2f
    dec rax
    jmp 1b
2:  add rax, r12
    lea rsi, [rip + full_program]
3:  mov cl, [rsi]
    mov [rax], cl
    inc rsi
    inc rax
    test cl, cl
    jne 3b
    mov rax, r12
5:  mov rdi, rax
    mov rsi, [rbx + CTX_ARGV]
    mov rdx, [rbx + CTX_ENVP]
    call SYM(sys_execve)
8:  lea rsi, [rip + no_full]
    mov edx, offset no_full_len
    mov r12d, 7
    jmp 6f
7:  lea rsi, [rip + not_native]
    mov edx, offset not_native_len
    mov r12d, 97
6:  mov edi, 2
    call SYM(write_all)
    mov rax, r12
    add rsp, 8
    pop r12
    pop rbx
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
