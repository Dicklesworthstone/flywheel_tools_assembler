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
FN(sys_statat)                     // of a name in a folder that is open: folder, name, STAT *. No link is followed
    mov ecx, AT_SYMLINK_NOFOLLOW
    CALL_LIBC32 _fstatat$INODE64
END(sys_statat)
FN(sys_geteuid)
    CALL_LIBC32 _geteuid
END(sys_geteuid)
FN(sys_isatty)                     // 1 if the file is a terminal
    CALL_LIBC32 _isatty
END(sys_isatty)
// sys_columns(fd): how many columns the terminal has, by TIOCGWINSZ
FN(sys_columns)
    push rbp
    mov rbp, rsp
    sub rsp, 16
    lea rdx, [rbp - 8]              // struct winsize: rows, columns, and two more, 16 bits each
    mov esi, 0x40087468
    xor eax, eax
    call _ioctl
    cmp eax, -1
    je 1f
    movzx eax, word ptr [rbp - 6]
    leave
    ret
1:  call ___error
    movsxd rax, dword ptr [rax]
    neg rax
    leave
    ret
END(sys_columns)
// sys_entries(fd, buf, cap): the next entries of a folder (DE_*), how many bytes, 0 at the end
FN(sys_entries)
    push rbp
    mov rbp, rsp
    sub rsp, 16
    lea rcx, [rbp - 8]
    mov qword ptr [rcx], 0
    call ___getdirentries64
    leave
    ret
END(sys_entries)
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
// ---- What a write needs. api.h says what each is
FN(sys_rename)
    CALL_LIBC32 _rename
END(sys_rename)
FN(sys_unlink)
    CALL_LIBC32 _unlink
END(sys_unlink)
FN(sys_mkdir)
    CALL_LIBC32 _mkdir
END(sys_mkdir)
FN(sys_chmod)
    CALL_LIBC32 _chmod
END(sys_chmod)
FN(sys_ftruncate)
    CALL_LIBC32 _ftruncate
END(sys_ftruncate)
FN(sys_pread)
    CALL_LIBC _pread
END(sys_pread)
FN(sys_pwrite)
    CALL_LIBC _pwrite
END(sys_pwrite)
FN(sys_flock)
    CALL_LIBC32 _flock
END(sys_flock)
FN(sys_readlink)
    CALL_LIBC _readlink
END(sys_readlink)
FN(sys_getpid)
    CALL_LIBC32 _getpid
END(sys_getpid)
FN(sys_stat)
    CALL_LIBC32 _stat$INODE64
END(sys_stat)
FN(sys_random)
    CALL_LIBC32 _getentropy
END(sys_random)
FN(sys_fsync)
    mov esi, F_FULLFSYNC
    xor edx, edx
    CALL_LIBC32 _fcntl
END(sys_fsync)
FN(sys_range_lock)                 // struct flock: start, n, pid (u32), kind (u16), from where (u16)
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov [rsp], rdx
    mov [rsp + 8], rcx
    mov dword ptr [rsp + 16], 0
    mov word ptr [rsp + 20], si
    mov word ptr [rsp + 22], 0
    mov esi, F_SETLK
    mov rdx, rsp
    xor eax, eax
    call _fcntl
    movsxd rax, eax
    cmp rax, -1
    jne 1f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
1:  leave
    ret
END(sys_range_lock)
FN(sys_sleep)
    push rbp
    mov rbp, rsp
    sub rsp, 16
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov [rsp], rax
    mov [rsp + 8], rdx
    mov rdi, rsp
    xor esi, esi
    call _nanosleep
    movsxd rax, eax
    leave
    ret
END(sys_sleep)
FN(sys_exit)
    and rsp, -16
    call __exit
    ud2
END(sys_exit)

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
FN(sys_statat)                     // of a name in a folder that is open: folder, name, STAT *. No link is followed
    mov r10d, AT_SYMLINK_NOFOLLOW
    CALL_KERNEL NR_newfstatat
END(sys_statat)
FN(sys_geteuid)
    CALL_KERNEL NR_geteuid
END(sys_geteuid)
FN(sys_isatty)                     // 1 if the file is a terminal
    sub rsp, 72
    mov esi, 0x5401                 // TCGETS
    mov rdx, rsp
    mov eax, NR_ioctl
    syscall
    add rsp, 72
    xor ecx, ecx
    test rax, rax
    sete cl
    mov eax, ecx
    ret
END(sys_isatty)
// sys_columns(fd): how many columns the terminal has, by TIOCGWINSZ
FN(sys_columns)
    sub rsp, 24
    mov esi, 0x5413
    mov rdx, rsp                    // struct winsize: rows, columns, and two more, 16 bits each
    mov eax, NR_ioctl
    syscall
    movzx ecx, word ptr [rsp + 2]
    test rax, rax
    cmove rax, rcx
    add rsp, 24
    ret
END(sys_columns)
// sys_entries(fd, buf, cap): the next entries of a folder (DE_*), how many bytes, 0 at the end
FN(sys_entries)
    CALL_KERNEL NR_getdents64
END(sys_entries)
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
// ---- What a write needs. api.h says what each is
FN(sys_stat)
    xor r10d, r10d
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, AT_FDCWD
    CALL_KERNEL NR_newfstatat
END(sys_stat)
FN(sys_rename)
    CALL_KERNEL NR_rename
END(sys_rename)
FN(sys_unlink)
    CALL_KERNEL NR_unlink
END(sys_unlink)
FN(sys_mkdir)
    CALL_KERNEL NR_mkdir
END(sys_mkdir)
FN(sys_chmod)
    CALL_KERNEL NR_chmod
END(sys_chmod)
FN(sys_readlink)
    CALL_KERNEL NR_readlink
END(sys_readlink)
FN(sys_pread)
    mov r10, rcx
    CALL_KERNEL NR_pread64
END(sys_pread)
FN(sys_pwrite)
    mov r10, rcx
    CALL_KERNEL NR_pwrite64
END(sys_pwrite)
FN(sys_fsync)
    CALL_KERNEL NR_fsync
END(sys_fsync)
FN(sys_ftruncate)
    CALL_KERNEL NR_ftruncate
END(sys_ftruncate)
FN(sys_flock)
    CALL_KERNEL NR_flock
END(sys_flock)
FN(sys_getpid)
    CALL_KERNEL NR_getpid
END(sys_getpid)
FN(sys_random)
    xor edx, edx
    mov eax, NR_getrandom
    syscall
    xor edx, edx                   // as many as asked for, up to 256: 0 for that
    test rax, rax
    cmovns rax, rdx
    ret
END(sys_random)
FN(sys_range_lock)                 // struct flock: kind (u16), from where (u16), start at 8, n at 16, pid at 24
    sub rsp, 40
    mov word ptr [rsp], si
    mov word ptr [rsp + 2], 0
    mov [rsp + 8], rdx
    mov [rsp + 16], rcx
    mov qword ptr [rsp + 24], 0
    mov esi, F_SETLK
    mov rdx, rsp
    mov eax, NR_fcntl
    syscall
    add rsp, 40
    ret
END(sys_range_lock)
FN(sys_sleep)
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 1000
    div rcx
    imul rdx, rdx, 1000000
    mov [rsp], rax
    mov [rsp + 8], rdx
    mov rdi, rsp
    xor esi, esi
    mov eax, NR_nanosleep
    syscall
    add rsp, 24
    ret
END(sys_sleep)
FN(sys_exit)
    mov eax, NR_exit_group
    syscall
    ud2
END(sys_exit)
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
