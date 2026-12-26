// rt.S (x86-64): the start, system calls, memory and output. Nothing else in the program talks to the kernel.
// Each sys_* returns the result, or -errno, on both systems. macOS goes through libSystem, whose numbers may not change
// under us; Linux through syscall.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

BSS_SYM(g_ctx, CTX_SIZE, 6)

TEXT

#ifdef __APPLE__
// int main(argc, argv, envp), called by dyld
FN(main)
    push rbp
    mov rbp, rsp
    movsxd rdi, edi
    call SYM(rt_init)
    call SYM(br_main)
    mov rdi, rax
    call SYM(sys_exit)
END(main)

.macro ERRNO
    cmp rax, -1
    jne 1f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
1:  pop rbp
    ret
.endm
.macro CALL_LIBC name
    push rbp
    mov rbp, rsp
    xor eax, eax
    call \name
    ERRNO
.endm
.macro CALL_LIBC32 name
    push rbp
    mov rbp, rsp
    xor eax, eax
    call \name
    movsxd rax, eax
    ERRNO
.endm
FN(sys_open)
    CALL_LIBC32 _open
END(sys_open)
FN(sys_read)
    CALL_LIBC _read
END(sys_read)
FN(sys_write)
    CALL_LIBC _write
END(sys_write)
FN(sys_close)
    CALL_LIBC32 _close
END(sys_close)
FN(sys_fstat)
    CALL_LIBC32 _fstat$INODE64
END(sys_fstat)
FN(sys_execve)
    CALL_LIBC32 _execve
END(sys_execve)
// sys_mmap(length, prot, flags, fd): from offset 0, anywhere
FN(sys_mmap)
    xor r9d, r9d
    mov r8, rcx
    mov rcx, rdx
    mov rdx, rsi
    mov rsi, rdi
    xor edi, edi
    CALL_LIBC _mmap
END(sys_mmap)
// sys_clock(two u64): seconds and nanoseconds since 1970
FN(sys_clock)
    mov rsi, rdi
    xor edi, edi
    CALL_LIBC32 _clock_gettime
END(sys_clock)
FN(sys_exit)
    and rsp, -16
    call __exit
    ud2
END(sys_exit)
// sys_self(buf, cap): the path of this program, its length, or a negative number
FN(sys_self)
    push rbx
    sub rsp, 16
    mov rbx, rdi
    mov dword ptr [rsp], esi
    mov rsi, rsp
    call __NSGetExecutablePath
    test eax, eax
    jne 2f
    xor eax, eax
1:  cmp byte ptr [rbx + rax], 0
    je 3f
    inc rax
    jmp 1b
2:  mov rax, -1
3:  add rsp, 16
    pop rbx
    ret
END(sys_self)

#else
FN(_start)
    xor ebp, ebp
    mov rdi, [rsp]
    lea rsi, [rsp + 8]
    lea rdx, [rsi + 8*rdi + 8]
    and rsp, -16
    call rt_init
    call br_main
    mov rdi, rax
    jmp sys_exit
END(_start)

.macro CALL_KERNEL number
    mov eax, \number
    syscall
    ret
.endm
FN(sys_open)
    mov r10, rdx
    mov edx, esi
    mov rsi, rdi
    mov rdi, AT_FDCWD
    CALL_KERNEL NR_openat
END(sys_open)
FN(sys_read)
    CALL_KERNEL NR_read
END(sys_read)
FN(sys_write)
    CALL_KERNEL NR_write
END(sys_write)
FN(sys_close)
    CALL_KERNEL NR_close
END(sys_close)
FN(sys_fstat)
    CALL_KERNEL NR_fstat
END(sys_fstat)
FN(sys_execve)
    CALL_KERNEL NR_execve
END(sys_execve)
FN(sys_mmap)
    xor r9d, r9d
    mov r8, rcx
    mov r10, rdx
    mov rdx, rsi
    mov rsi, rdi
    xor edi, edi
    CALL_KERNEL NR_mmap
END(sys_mmap)
FN(sys_clock)
    mov rsi, rdi
    xor edi, edi
    CALL_KERNEL NR_clock_gettime
END(sys_clock)
FN(sys_exit)
    mov eax, NR_exit_group
    syscall
    ud2
END(sys_exit)
FN(sys_self)
    mov r10, rsi
    mov rdx, rdi
    lea rsi, [rip + self_path]
    mov rdi, AT_FDCWD
    CALL_KERNEL NR_readlinkat
END(sys_self)
RODATA
self_path: .asciz "/proc/self/exe"
TEXT
#endif

// rt_init(argc, argv, envp): the context, and address space for the arena and the answer. Pages come as they are touched.
FN(rt_init)
    push rbx
    push r12
    push r13
    lea rbx, [rip + SYM(g_ctx)]
    mov [rbx + CTX_ARGC], rdi
    mov [rbx + CTX_ARGV], rsi
    mov [rbx + CTX_ENVP], rdx
    mov r12, 1 << 36
1:  mov rdi, r12
    call SYM(rt_reserve)
    test rax, rax
    jns 2f
    shr r12, 2                      // less, where the system doesn't lend that much
    cmp r12, 1 << 24
    ja 1b
    mov edi, 70
    call SYM(sys_exit)
2:  mov [rbx + CTX_ARENA_CUR], rax
    shr r12, 1                      // the upper half is the answer's
    add rax, r12
    mov [rbx + CTX_ARENA_END], rax
    mov [rbx + CTX_OUT_PTR], rax
    mov qword ptr [rbx + CTX_OUT_LEN], 0
    mov [rbx + CTX_OUT_CAP], r12
    pop r13
    pop r12
    pop rbx
    ret
END(rt_init)

FN(rt_reserve)
    mov esi, PROT_READ | PROT_WRITE
    mov edx, MAP_PRIVATE | MAP_NORESERVE | MAP_ANON
    mov rcx, -1
    jmp SYM(sys_mmap)
END(rt_reserve)

// arena_alloc(size): zeroed memory, aligned to 16. It ends the program if there is none left, before anything is printed.
FN(arena_alloc)
    lea rcx, [rip + SYM(g_ctx)]
    mov rax, [rcx + CTX_ARENA_CUR]
    add rdi, 15
    and rdi, -16
    add rdi, rax
    cmp rdi, [rcx + CTX_ARENA_END]
    ja 1f
    mov [rcx + CTX_ARENA_CUR], rdi
    ret
1:  mov edi, 70
    jmp SYM(sys_exit)
END(arena_alloc)

// out_bytes(address, length): behind the answer
FN(out_bytes)
    lea r8, [rip + SYM(g_ctx)]
    mov rcx, [r8 + CTX_OUT_LEN]
    lea rax, [rcx + rsi]
    cmp rax, [r8 + CTX_OUT_CAP]
    ja 9f
    mov [r8 + CTX_OUT_LEN], rax
    add rcx, [r8 + CTX_OUT_PTR]
    sub rsi, 32
    jb 2f
1:  vmovdqu ymm0, ymmword ptr [rdi]
    vmovdqu ymmword ptr [rcx], ymm0
    add rdi, 32
    add rcx, 32
    sub rsi, 32
    jae 1b
    vzeroupper
2:  add rsi, 32
    je 4f
3:  mov al, [rdi]
    mov [rcx], al
    inc rdi
    inc rcx
    dec rsi
    jne 3b
4:  ret
9:  mov edi, 70
    jmp SYM(sys_exit)
END(out_bytes)

// write_all(fd, address, length): 0, or -errno
FN(write_all)
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
1:  test r13, r13
    je 2f
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call SYM(sys_write)
    cmp rax, -4                     // EINTR
    je 1b
    test rax, rax
    js 3f
    add r12, rax
    sub r13, rax
    jmp 1b
2:  xor eax, eax
3:  pop r13
    pop r12
    pop rbx
    ret
END(write_all)

// file_map(path with NUL, STR *out): the file's bytes, read-only. 0, or -errno. An empty file is a STR of length 0.
FN(file_map)
    push rbx
    push r12
    push r13
    sub rsp, STAT_STRUCT
    mov rbx, rsi
    mov qword ptr [rbx], 0
    mov qword ptr [rbx + 8], 0
    mov esi, O_RDONLY | O_NONBLOCK
    xor edx, edx
    call SYM(sys_open)
    test rax, rax
    js 9f
    mov r12, rax
    mov rdi, rax
    mov rsi, rsp
    call SYM(sys_fstat)
    test rax, rax
    js 8f
    mov r13, [rsp + STAT_SIZE_OFF]
    xor eax, eax
    test r13, r13
    je 8f
    mov rdi, r13
    mov esi, PROT_READ
    mov edx, MAP_PRIVATE
    mov rcx, r12
    call SYM(sys_mmap)
    test rax, rax
    js 8f
    mov [rbx], rax
    mov [rbx + 8], r13
    xor eax, eax
8:  mov r13, rax
    mov rdi, r12
    call SYM(sys_close)
    mov rax, r13
9:  add rsp, STAT_STRUCT
    pop r13
    pop r12
    pop rbx
    ret
END(file_map)

NOTE_STACK
