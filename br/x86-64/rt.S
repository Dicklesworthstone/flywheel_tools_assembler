// rt.S (x86-64): the start, system calls, memory and output. Nothing else in the program talks to the kernel.
// Each sys_* returns the result, or -errno, on both systems. macOS goes through libSystem, whose numbers may not change
// under us; Linux through syscall.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

BSS_SYM(g_ctx, CTX_SIZE, 6)
BSS_SYM(rt_changed, 8, 3)           // not 0 once this program has changed something, started a program, or read its standard input
BSS_SYM(rt_files, 8, 3)             // a bit for each file that is open, of the first 64

.macro CHANGES
    lea rax, [rip + SYM(rt_changed)]
    mov [rax], rax
.endm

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
rt_open:
    or esi, O_CLOEXEC               // no program that we start gets it
    CALL_LIBC32 _open
FN(sys_read)
    test rdi, rdi
    jnz 3f
    CHANGES                         // what was read there is gone
3:
    CALL_LIBC _read
END(sys_read)
FN(sys_write)
    CHANGES
    CALL_LIBC _write
END(sys_write)
rt_close:
    CALL_LIBC32 _close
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
// sys_rows(fd): and how many rows
FN(sys_rows)
    push rbp
    mov rbp, rsp
    sub rsp, 16
    lea rdx, [rbp - 8]
    mov esi, 0x40087468
    xor eax, eax
    call _ioctl
    xor ecx, ecx
    cmp eax, -1
    movzx eax, word ptr [rbp - 8]
    cmove eax, ecx
    leave
    ret
END(sys_rows)
// sys_entries(fd, buf, cap): the next entries of a folder (DE_*), how many bytes, 0 at the end
FN(sys_entries)
    push rbp
    mov rbp, rsp
    sub rsp, 16
    lea rcx, [rbp - 8]
    mov qword ptr [rcx], 0
    call ___getdirentries64
    cmp rax, -1
    jne 1f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
1:  leave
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
FN(sys_mmap_at)                    // where, length, prot, flags
    mov r8, -1
    xor r9d, r9d
    CALL_LIBC _mmap
END(sys_mmap_at)
// sys_clock(two u64): seconds and nanoseconds since 1970
FN(sys_clock)
    mov rsi, rdi
    xor edi, edi
    CALL_LIBC32 _clock_gettime
END(sys_clock)
// ---- What a write needs. api.h says what each is
FN(sys_rename)
    CHANGES
    CALL_LIBC32 _rename
END(sys_rename)
FN(sys_rename_ex)
    CHANGES
    CALL_LIBC32 _renamex_np
END(sys_rename_ex)
FN(sys_unlink)
    CHANGES
    CALL_LIBC32 _unlink
END(sys_unlink)
FN(sys_mkdir)
    CHANGES
    CALL_LIBC32 _mkdir
END(sys_mkdir)
FN(sys_chmod)
    CHANGES
    CALL_LIBC32 _chmod
END(sys_chmod)
FN(sys_ftruncate)
    CHANGES
    CALL_LIBC32 _ftruncate
END(sys_ftruncate)
FN(sys_pread)
    CALL_LIBC _pread
END(sys_pread)
FN(sys_pwrite)
    CHANGES
    CALL_LIBC _pwrite
END(sys_pwrite)
FN(sys_flock)
    CALL_LIBC32 _flock
END(sys_flock)
FN(sys_readlink)
    CALL_LIBC _readlink
END(sys_readlink)
FN(sys_symlink)
    CHANGES
    CALL_LIBC32 _symlink
END(sys_symlink)
// sys_self_exe(char *buf, uint64_t cap): NUL-terminated own executable path, returns len or -errno
FN(sys_self_exe)
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 24
    cmp rsi, 2
    jb 2f
    mov rbx, rdi
    mov eax, 0x7fffffff
    cmp rsi, rax
    cmova rsi, rax
    mov dword ptr [rsp], esi
    mov rsi, rsp
    call __NSGetExecutablePath
    test eax, eax
    jnz 3f
    xor eax, eax
1:  cmp byte ptr [rbx + rax], 0
    je 4f
    inc rax
    jmp 1b
2:  mov rax, -22
    jmp 4f
3:  mov rax, -63
4:  add rsp, 24
    pop rbx
    pop rbp
    ret
END(sys_self_exe)
// sys_realpath(path, 1024 bytes): 0 or -errno
FN(sys_realpath)
    push rbp
    mov rbp, rsp
    call _realpath$DARWIN_EXTSN
    test rax, rax
    jz 1f
    xor eax, eax
    pop rbp
    ret
1:  call ___error
    movsxd rax, dword ptr [rax]
    neg rax
    pop rbp
    ret
END(sys_realpath)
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
FN(sys_range_taken)
    push rbp
    mov rbp, rsp
    sub rsp, 32
    mov [rsp], rdx
    mov [rsp + 8], rcx
    mov dword ptr [rsp + 16], 0
    mov word ptr [rsp + 20], si
    mov word ptr [rsp + 22], 0
    mov esi, F_GETLK
    mov rdx, rsp
    xor eax, eax
    call _fcntl
    movsxd rax, eax
    cmp rax, -1
    jne 1f
    call ___error
    movsxd rax, dword ptr [rax]
    neg rax
    jmp 2f
1:  xor eax, eax
    cmp word ptr [rsp + 20], F_UNLCK
    setne al
2:  leave
    ret
END(sys_range_taken)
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
// ---- Starting a program. spawn.S is the one that calls these
// sys_spawn(name, argv, envp, folder, i32 fds[3]): its pid, or -errno if it can't be started. The name is looked for in PATH. fds become its
// first three files, -1 leaves one as it is; none may be below 3. folder may be 0
FN(sys_spawn)
    CHANGES
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                     // the actions at 0, the attributes at 8, the pid at 16, a set of signals at 20, which file at 24
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rdi, rsp
    call _posix_spawn_file_actions_init
    test eax, eax
    jnz 8f
    lea rdi, [rsp + 8]
    call _posix_spawnattr_init
    test eax, eax
    jnz 8f
    mov qword ptr [rsp + 24], 0
1:  mov rdx, [rsp + 24]
    mov esi, [rbx + 4*rdx]
    test esi, esi
    js 2f
    mov rdi, rsp
    call _posix_spawn_file_actions_adddup2
    test eax, eax
    jnz 8f
2:  inc qword ptr [rsp + 24]
    cmp qword ptr [rsp + 24], 3
    jb 1b
    test r15, r15
    jz 3f
    mov rdi, rsp
    mov rsi, r15
    call _posix_spawn_file_actions_addchdir_np
    test eax, eax
    jnz 8f
3:  mov dword ptr [rsp + 20], (1 << (SIG_PIPE - 1)) // that signal ends it, whatever we were told
    lea rdi, [rsp + 8]
    lea rsi, [rsp + 20]
    call _posix_spawnattr_setsigdefault
    test eax, eax
    jnz 8f
    lea rdi, [rsp + 8]
    mov esi, 4                      // POSIX_SPAWN_SETSIGDEF
    call _posix_spawnattr_setflags
    test eax, eax
    jnz 8f
    lea rdi, [rsp + 16]
    mov rsi, r12
    mov rdx, rsp
    lea rcx, [rsp + 8]
    mov r8, r13
    mov r9, r14
    call _posix_spawnp
    test eax, eax
    jnz 8f
    movsxd rax, dword ptr [rsp + 16]
    jmp 9f
8:  movsxd rax, eax
    neg rax
9:  add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
END(sys_spawn)
FN(sys_pipe)                       // i32 fds[2]: the end to read from, and the one to write to
    push rbp
    mov rbp, rsp
    push rbx
    push rbx
    mov rbx, rdi
    call _pipe
    test eax, eax
    jnz 1f
    mov edi, [rbx]
    mov esi, 2                      // F_SETFD, FD_CLOEXEC
    mov edx, 1
    xor eax, eax
    call _fcntl
    cmp eax, -1
    je 1f
    mov edi, [rbx + 4]
    mov esi, 2
    mov edx, 1
    xor eax, eax
    call _fcntl
    cmp eax, -1
    je 1f
    xor eax, eax
    jmp 2f
1:  call ___error
    movsxd rax, dword ptr [rax]
    neg rax
2:  pop rbx
    pop rbx
    pop rbp
    ret
END(sys_pipe)
FN(sys_pipe_signal)                // 1: SIGPIPE is ignored, 0: it ends us
    mov rsi, rdi
    mov edi, SIG_PIPE
    CALL_LIBC _signal
END(sys_pipe_signal)
FN(sys_poll)                       // struct pollfd *, how many, milliseconds or -1
    CALL_LIBC32 _poll
END(sys_poll)
FN(sys_wait)                       // pid, i32 *status, WAIT_NOHANG or 0: the pid, or 0 if it runs on
    CALL_LIBC32 _waitpid
END(sys_wait)
FN(sys_kill)                       // pid, signal
    CALL_LIBC32 _kill
END(sys_kill)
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
rt_open:
    mov r10, rdx
    mov edx, esi
    or edx, O_CLOEXEC               // no program that we start gets it
    mov rsi, rdi
    mov rdi, AT_FDCWD
    CALL_KERNEL NR_openat
FN(sys_read)
    test rdi, rdi
    jnz 3f
    CHANGES                         // what was read there is gone
3:
    CALL_KERNEL NR_read
END(sys_read)
FN(sys_write)
    CHANGES
    CALL_KERNEL NR_write
END(sys_write)
rt_close:
    CALL_KERNEL NR_close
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
// sys_rows(fd): and how many rows
FN(sys_rows)
    sub rsp, 24
    mov esi, 0x5413
    mov rdx, rsp
    mov eax, NR_ioctl
    syscall
    movzx ecx, word ptr [rsp]
    test rax, rax
    cmove rax, rcx
    add rsp, 24
    ret
END(sys_rows)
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
FN(sys_mmap_at)                    // where, length, prot, flags
    mov r8, -1
    xor r9d, r9d
    mov r10, rcx
    CALL_KERNEL NR_mmap
END(sys_mmap_at)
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
    CHANGES
    CALL_KERNEL NR_rename
END(sys_rename)
FN(sys_rename_ex)
    CHANGES
    mov r8, rdx
    mov r10, rsi
    mov rsi, rdi
    mov rdi, AT_FDCWD
    mov rdx, AT_FDCWD
    CALL_KERNEL NR_renameat2
END(sys_rename_ex)
FN(sys_unlink)
    CHANGES
    CALL_KERNEL NR_unlink
END(sys_unlink)
FN(sys_mkdir)
    CHANGES
    CALL_KERNEL NR_mkdir
END(sys_mkdir)
FN(sys_chmod)
    CHANGES
    CALL_KERNEL NR_chmod
END(sys_chmod)
FN(sys_readlink)
    CALL_KERNEL NR_readlink
END(sys_readlink)
FN(sys_symlink)
    CHANGES
    CALL_KERNEL NR_symlink
END(sys_symlink)
RODATA
rt_proc_self_exe: .asciz "/proc/self/exe"
TEXT
FN(sys_self_exe)
    cmp rsi, 2
    jb 2f
    lea rdx, [rsi - 1]
    mov rsi, rdi
    lea rdi, [rip + rt_proc_self_exe]
    mov eax, NR_readlink
    syscall
    test rax, rax
    js 4f
    cmp rax, rdx
    jae 3f
    mov byte ptr [rsi + rax], 0
    ret
2:  mov rax, -22
    ret
3:  mov rax, -36
4:  ret
END(sys_self_exe)
FN(sys_pread)
    mov r10, rcx
    CALL_KERNEL NR_pread64
END(sys_pread)
FN(sys_pwrite)
    CHANGES
    mov r10, rcx
    CALL_KERNEL NR_pwrite64
END(sys_pwrite)
FN(sys_fsync)
    CALL_KERNEL NR_fsync
END(sys_fsync)
FN(sys_ftruncate)
    CHANGES
    CALL_KERNEL NR_ftruncate
END(sys_ftruncate)
FN(sys_flock)
    CALL_KERNEL NR_flock
END(sys_flock)
FN(sys_getcwd)
    CALL_KERNEL NR_getcwd
END(sys_getcwd)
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
FN(sys_range_taken)
    sub rsp, 40
    mov word ptr [rsp], si
    mov word ptr [rsp + 2], 0
    mov [rsp + 8], rdx
    mov [rsp + 16], rcx
    mov qword ptr [rsp + 24], 0
    mov esi, F_GETLK
    mov rdx, rsp
    mov eax, NR_fcntl
    syscall
    test rax, rax
    jnz 1f
    cmp word ptr [rsp], F_UNLCK
    setne al
1:  add rsp, 40
    ret
END(sys_range_taken)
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
// ---- Starting a program. spawn.S is the one that calls these
// sys_spawn(paths, argv, envp, folder, i32 fds[3]): its pid, or -errno if it can't be started. paths are C strings, one behind the other, and an
// empty one: the first that can be run is it (glibc's execvpe). fds become its first three files, -1 leaves one as it is; none may be
// below 3. folder may be 0. The child runs in our memory, on this very frame, until it is the program (or has written why it can't be).
// Under qemu it has a copy of our memory, so the reason comes through a pipe, too, which is closed once it is the program
FN(sys_spawn)
    CHANGES
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    xor eax, eax
    mov [rsp], rax                  // struct sigaction: the default
    mov [rsp + 8], rax
    mov [rsp + 16], rax
    mov [rsp + 24], rax
    mov [rsp + 32], rax             // why it can't be started. The pipe is at 40
    lea rdi, [rsp + 40]
    mov esi, O_CLOEXEC
    mov eax, NR_pipe2
    syscall
    test rax, rax
    jns 20f
    mov qword ptr [rsp + 40], -1    // without one, then
20: mov edi, CLONE_LIKE_VFORK
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov eax, NR_clone
    syscall
    test rax, rax
    jz 3f
    mov rbx, rax
    movsxd rdi, dword ptr [rsp + 44]
    mov eax, NR_close
    syscall
    test rbx, rbx
    js 22f
21: movsxd rdi, dword ptr [rsp + 40]
    lea rsi, [rsp + 32]
    mov edx, 8
    mov eax, NR_read
    syscall
    cmp rax, -E_INTR
    je 21b
22: movsxd rdi, dword ptr [rsp + 40]
    mov eax, NR_close
    syscall
    mov rax, rbx
    test rbx, rbx
    js 2f
    cmp qword ptr [rsp + 32], 0
    je 2f
1:  mov rdi, rbx
    xor esi, esi
    xor edx, edx
    xor r10d, r10d
    mov eax, NR_wait4
    syscall
    cmp rax, -E_INTR
    je 1b
    mov rax, [rsp + 32]
2:  add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
3:  mov edi, SIG_PIPE               // that signal ends it, whatever we were told
    mov rsi, rsp
    xor edx, edx
    mov r10d, 8
    mov eax, NR_rt_sigaction
    syscall
    xor r8d, r8d
4:  movsxd rdi, dword ptr [rbx + 4*r8]
    test rdi, rdi
    js 5f
    mov esi, r8d
    xor edx, edx
    mov eax, NR_dup3
    syscall
    test rax, rax
    js 9f
5:  inc r8d
    cmp r8d, 3
    jb 4b
    test r15, r15
    jz 6f
    mov rdi, r15
    mov eax, NR_chdir
    syscall
    test rax, rax
    js 9f
6:  mov rax, -E_NOENT
    xor r8d, r8d                    // 1: one was there that we may not run
7:  cmp byte ptr [r12], 0
    je 8f
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov eax, NR_execve
    syscall
    cmp rax, -E_ACCES
    jne 70f
    mov r8d, 1
    jmp 71f
70: cmp rax, -E_NOENT
    je 71f
    cmp rax, -E_NOTDIR
    je 71f
    cmp rax, -E_NODEV
    je 71f
    cmp rax, -E_STALE
    je 71f
    cmp rax, -E_TIMEDOUT
    jne 9f
71: inc r12
    cmp byte ptr [r12 - 1], 0
    jne 71b
    jmp 7b
8:  test r8d, r8d
    jz 9f
    mov rax, -E_ACCES
9:  mov [rsp + 32], rax
    movsxd rdi, dword ptr [rsp + 44]
    cmp rdi, 3                      // below that it may be one of the program's own files by now
    jl 91f
    lea rsi, [rsp + 32]
    mov edx, 8
    mov eax, NR_write
    syscall
91: mov edi, 127
    mov eax, NR_exit_group
    syscall
    ud2
END(sys_spawn)
FN(sys_pipe)                       // i32 fds[2]: the end to read from, and the one to write to
    mov esi, O_CLOEXEC
    CALL_KERNEL NR_pipe2
END(sys_pipe)
FN(sys_pipe_signal)                // 1: SIGPIPE is ignored, 0: it ends us
    sub rsp, 40
    xor eax, eax
    mov [rsp], rdi                  // struct sigaction
    mov [rsp + 8], rax
    mov [rsp + 16], rax
    mov [rsp + 24], rax
    mov edi, SIG_PIPE
    mov rsi, rsp
    xor edx, edx
    mov r10d, 8
    mov eax, NR_rt_sigaction
    syscall
    add rsp, 40
    ret
END(sys_pipe_signal)
FN(sys_poll)                       // struct pollfd *, how many, milliseconds or -1
    CALL_KERNEL NR_poll
END(sys_poll)
FN(sys_wait)                       // pid, i32 *status, WAIT_NOHANG or 0: the pid, or 0 if it runs on
    xor r10d, r10d
    CALL_KERNEL NR_wait4
END(sys_wait)
FN(sys_kill)                       // pid, signal
    CALL_KERNEL NR_kill
END(sys_kill)
FN(sys_exit)
    mov eax, NR_exit_group
    syscall
    ud2
END(sys_exit)
#endif

// sys_open(path, flags, mode). To make a file that has to be new, or to empty one, is a change. A lock's file isn't: who comes next makes it, too
FN(sys_open)
    push rbp
    mov rbp, rsp
    test esi, (O_TRUNC | O_EXCL)
    jz 1f
    CHANGES
1:  call rt_open
    test rax, rax
    js 3f
    cmp rax, 64
    jae 2f
    bts qword ptr [rip + SYM(rt_files)], rax
    jmp 3f
2:  mov rcx, rax                    // nobody will know that it is open
    CHANGES
    mov rax, rcx
3:  pop rbp
    ret
END(sys_open)
FN(sys_close)
    cmp rdi, 64
    jae 1f
    btr qword ptr [rip + SYM(rt_files)], rdi
1:  jmp rt_close
END(sys_close)

// rt_state(u64 out[2]): where the memory of all BSS_SYMs begins, and its length. It is all that the program keeps from one step to the next, but for
// the arena
FN(rt_state)
#ifdef __APPLE__
    lea rax, [rip + section$start$__DATA$__common]
    lea rcx, [rip + section$end$__DATA$__common]
#else
    lea rax, [rip + __bss_start]
    lea rcx, [rip + _end]
#endif
    sub rcx, rax
    mov [rdi], rax
    mov [rdi + 8], rcx
    ret
END(rt_state)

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
