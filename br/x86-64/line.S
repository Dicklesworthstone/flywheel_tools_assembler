// line.S (x86-64): the command line. In doubt it says NOT_MINE, and br-full reads the line as clap does.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

TEXT

// line_read(): --now SECONDS (the harness's clock) or the system's clock, then the command word's index into CTX_CMD.
// 0, or NOT_MINE: any other option before the command isn't native yet.
FN(line_read)
    push rbx
    push r12
    push r13
    lea rbx, [rip + SYM(g_ctx)]
    lea rdi, [rbx + CTX_NOW_SEC]
    call SYM(sys_clock)
    mov r12d, 1
1:  cmp r12, [rbx + CTX_ARGC]
    jge 8f
    mov r13, [rbx + CTX_ARGV]
    mov rdi, [r13 + 8*r12]
    lea rsi, [rip + word_now]
    call SYM(c_equal)
    test eax, eax
    je 2f
    inc r12
    cmp r12, [rbx + CTX_ARGC]
    jge 8f
    mov rdi, [r13 + 8*r12]
    call SYM(c_number)
    test rax, rax
    js 8f
    mov [rbx + CTX_NOW_SEC], rax
    mov qword ptr [rbx + CTX_NOW_NSEC], 0
    inc r12
    jmp 1b
2:  mov [rbx + CTX_CMD], r12
    xor eax, eax
    jmp 9f
8:  mov rax, NOT_MINE
9:  pop r13
    pop r12
    pop rbx
    ret
END(line_read)

// c_number(C string of 1 to 18 digits): its value, or NOT_MINE
FN(c_number)
    xor eax, eax
    xor ecx, ecx
1:  movzx edx, byte ptr [rdi + rcx]
    test edx, edx
    je 2f
    sub edx, '0'
    cmp edx, 9
    ja 3f
    lea rax, [rax + 4*rax]
    lea rax, [rdx + 2*rax]
    inc rcx
    cmp rcx, 18
    ja 3f
    jmp 1b
2:  test rcx, rcx
    je 3f
    ret
3:  mov rax, NOT_MINE
    ret
END(c_number)

RODATA
word_now: .asciz "--now"

NOTE_STACK
