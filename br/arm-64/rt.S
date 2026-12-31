// rt.S (arm64): the start, system calls, memory and output. Nothing else in the program talks to the kernel.
// Each sys_* returns the result, or -errno, on both systems. macOS goes through libSystem, whose numbers may not change
// under us; Linux through svc 0.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

BSS_SYM(g_ctx, CTX_SIZE, 6)
BSS_SYM(rt_changed, 8, 3)           // not 0 once this program has changed something, started a program, or read its standard input
BSS_SYM(rt_files, 8, 3)             // a bit for each file that is open, of the first 64
#ifndef __APPLE__
.bss
.weak sha_how
.p2align 2
.type sha_how, %object
sha_how: .zero 4
.size sha_how, 4
.text
#endif

.macro CHANGES
    ADDR x9, SYM(rt_changed)
    str x9, [x9]
.endm

TEXT

#ifdef __APPLE__
// int main(argc, argv, envp), called by dyld
FN(main)
    ENTER 16
    bl SYM(rt_init)
    bl SYM(br_main)
    b SYM(sys_exit)
END(main)

// Turns libSystem's -1 into -errno.
.macro CALL_LIBC name
    ENTER 16
    bl \name
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  LEAVE 16
.endm
.macro CALL_LIBC32 name
    ENTER 16
    bl \name
    sxtw x0, w0
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  LEAVE 16
.endm

// sys_open(path, flags, mode): a variadic argument goes on the stack here
rt_open:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    sub sp, sp, #16
    str x2, [sp]
    orr w1, w1, #O_CLOEXEC         // no program that we start gets it
    bl _open
    add sp, sp, #16
    sxtw x0, w0
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  ldp x29, x30, [sp], #32
    ret
FN(sys_read)
    cbnz x0, 3f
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
    CALL_LIBC32 _fstat
END(sys_fstat)
FN(sys_statat)                     // of a name in a folder that is open: folder, name, STAT *. No link is followed
    mov w3, #AT_SYMLINK_NOFOLLOW
    CALL_LIBC32 _fstatat
END(sys_statat)
FN(sys_geteuid)
    CALL_LIBC32 _geteuid
END(sys_geteuid)
// sys_entries(fd, buf, cap): the next entries of a folder (DE_*), how many bytes, 0 at the end
FN(sys_isatty)                     // 1 if the file is a terminal
    CALL_LIBC32 _isatty
END(sys_isatty)
// sys_columns(fd): how many columns the terminal has, by TIOCGWINSZ
FN(sys_columns)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x9, sp, #16                // struct winsize: rows, columns, and two more, 16 bits each
    str x9, [sp, #-16]!            // a variadic argument goes on the stack here
    NUMBER w1, 0x40087468
    bl _ioctl
    add sp, sp, #16
    cmn w0, #1
    b.eq 1f
    ldrh w0, [sp, #18]
    b 2f
1:  bl ___error
    ldrsw x0, [x0]
    neg x0, x0
2:  ldp x29, x30, [sp], #32
    ret
END(sys_columns)
// sys_rows(fd): and how many rows
FN(sys_rows)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x9, sp, #16
    str x9, [sp, #-16]!
    NUMBER w1, 0x40087468
    bl _ioctl
    add sp, sp, #16
    cmn w0, #1
    ldrh w0, [sp, #16]
    csel w0, wzr, w0, eq
    ldp x29, x30, [sp], #32
    ret
END(sys_rows)
FN(sys_entries)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x3, sp, #16
    str xzr, [x3]
    bl ___getdirentries64
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  ldp x29, x30, [sp], #32
    ret
END(sys_entries)
// sys_mmap(length, prot, flags, fd): from offset 0, anywhere
FN(sys_mmap)
    mov x5, #0
    mov x4, x3
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, #0
    CALL_LIBC _mmap
END(sys_mmap)
FN(sys_mmap_at)                    // where, length, prot, flags
    mov x4, #-1
    mov x5, #0
    CALL_LIBC _mmap
END(sys_mmap_at)
// sys_clock(two u64): seconds and nanoseconds since 1970
FN(sys_clock)
    mov x1, x0
    mov w0, #0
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
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    cmp x1, #2
    b.lo 2f
    mov x19, x0
    mov w9, #0x7fffffff
    cmp x1, x9
    csel x1, x9, x1, hi
    str w1, [sp, #32]
    add x1, sp, #32
    bl __NSGetExecutablePath
    cbnz w0, 3f
    mov x0, #0
1:  ldrb w9, [x19, x0]
    cbz w9, 4f
    add x0, x0, #1
    b 1b
2:  mov x0, #-22
    b 4f
3:  mov x0, #-63
4:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(sys_self_exe)
// sys_realpath(path, 1024 bytes): 0 or -errno
FN(sys_realpath)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl _realpath$DARWIN_EXTSN
    cbz x0, 1f
    mov x0, #0
    b 2f
1:  bl ___error
    ldrsw x0, [x0]
    neg x0, x0
2:  ldp x29, x30, [sp], #16
    ret
END(sys_realpath)
FN(sys_getpid)
    CALL_LIBC32 _getpid
END(sys_getpid)
FN(sys_stat)
    CALL_LIBC32 _stat
END(sys_stat)
FN(sys_random)
    CALL_LIBC32 _getentropy
END(sys_random)
// x0 = fd, x1 = the command, x2 = its argument: variadic, so it goes on the stack here
rt_fcntl:
    sub sp, sp, #32
    stp x29, x30, [sp, #16]
    add x29, sp, #16
    str x2, [sp]
    bl _fcntl
    sxtw x0, w0
    cmn x0, #1
    b.ne 1f
    bl ___error
    ldrsw x0, [x0]
    neg x0, x0
1:  ldp x29, x30, [sp, #16]
    add sp, sp, #32
    ret
FN(sys_fsync)
    mov x1, #F_FULLFSYNC
    mov x2, #0
    b rt_fcntl
END(sys_fsync)
FN(sys_range_lock)                 // struct flock: start, n, pid (u32), kind (u16), from where (u16)
    ENTER 48
    stp x2, x3, [sp, #16]
    str wzr, [sp, #32]
    strh w1, [sp, #36]
    strh wzr, [sp, #38]
    mov x1, #F_SETLK
    add x2, sp, #16
    bl rt_fcntl
    LEAVE 48
END(sys_range_lock)
FN(sys_range_taken)
    ENTER 48
    stp x2, x3, [sp, #16]
    str wzr, [sp, #32]
    strh w1, [sp, #36]
    strh wzr, [sp, #38]
    mov x1, #F_GETLK
    add x2, sp, #16
    bl rt_fcntl
    cbnz x0, 1f
    ldrh w9, [sp, #36]
    cmp w9, #F_UNLCK
    cset x0, ne
1:  LEAVE 48
END(sys_range_taken)
FN(sys_sleep)
    ENTER 32
    mov x9, #1000
    udiv x10, x0, x9
    msub x11, x10, x9, x0
    movz x9, #0x4240               // 1,000,000
    movk x9, #0xf, lsl #16
    mul x11, x11, x9
    stp x10, x11, [sp, #16]
    add x0, sp, #16
    mov x1, #0
    bl _nanosleep
    sxtw x0, w0
    LEAVE 32
END(sys_sleep)
// ---- Starting a program. spawn.S is the one that calls these
// sys_spawn(name, argv, envp, folder, i32 fds[3]): its pid, or -errno if it can't be started. The name is looked for in PATH. fds become its
// first three files, -1 leaves one as it is; none may be below 3. folder may be 0
FN(sys_spawn)
    CHANGES
    ENTER 96                       // the actions at 64, the attributes at 72, the pid at 80, a set of signals at 84
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x0, sp, #64
    bl _posix_spawn_file_actions_init
    cbnz w0, 8f
    add x0, sp, #72
    bl _posix_spawnattr_init
    cbnz w0, 8f
    mov x24, #0
1:  ldr w1, [x23, x24, lsl #2]
    tbnz w1, #31, 2f
    add x0, sp, #64
    mov w2, w24
    bl _posix_spawn_file_actions_adddup2
    cbnz w0, 8f
2:  add x24, x24, #1
    cmp x24, #3
    b.lo 1b
    cbz x22, 3f
    add x0, sp, #64
    mov x1, x22
    bl _posix_spawn_file_actions_addchdir_np
    cbnz w0, 8f
3:  mov w9, #(1 << (SIG_PIPE - 1)) // that signal ends it, whatever we were told
    str w9, [sp, #84]
    add x0, sp, #72
    add x1, sp, #84
    bl _posix_spawnattr_setsigdefault
    cbnz w0, 8f
    add x0, sp, #72
    mov w1, #4                     // POSIX_SPAWN_SETSIGDEF
    bl _posix_spawnattr_setflags
    cbnz w0, 8f
    add x0, sp, #80
    mov x1, x19
    add x2, sp, #64
    add x3, sp, #72
    mov x4, x20
    mov x5, x21
    bl _posix_spawnp
    cbnz w0, 8f
    ldrsw x0, [sp, #80]
    b 9f
8:  sxtw x0, w0
    neg x0, x0
9:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    LEAVE 96
END(sys_spawn)
FN(sys_pipe)                       // i32 fds[2]: the end to read from, and the one to write to
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl _pipe
    sxtw x0, w0
    cbnz x0, 1f
    ldr w0, [x19]
    mov x1, #2                     // F_SETFD, FD_CLOEXEC
    mov x2, #1
    bl rt_fcntl
    cbnz x0, 2f
    ldr w0, [x19, #4]
    mov x1, #2
    mov x2, #1
    bl rt_fcntl
    b 2f
1:  bl ___error
    ldrsw x0, [x0]
    neg x0, x0
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(sys_pipe)
FN(sys_pipe_signal)                // 1: SIGPIPE is ignored, 0: it ends us
    mov x1, x0
    mov w0, #SIG_PIPE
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
    bl __exit
    brk #1
END(sys_exit)

#else
FN(_start)
    mov x29, #0
    mov x30, #0
    ldr x0, [sp]
    add x1, sp, #8
    add x2, x1, x0, lsl #3
    add x2, x2, #8
    and x9, x1, #~15
    mov sp, x9
    // argv lies above sp and stays: the frames grow down
    bl SYM(rt_init)
    bl SYM(br_main)
    b SYM(sys_exit)
END(_start)

.macro CALL_KERNEL number
    mov x8, #\number
    svc #0
    ret
.endm
rt_open:
    mov x3, x2
    orr w2, w1, #O_CLOEXEC         // no program that we start gets it
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_openat
FN(sys_read)
    cbnz x0, 3f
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
    mov x3, #AT_SYMLINK_NOFOLLOW
    CALL_KERNEL NR_newfstatat
END(sys_statat)
FN(sys_geteuid)
    CALL_KERNEL NR_geteuid
END(sys_geteuid)
FN(sys_isatty)                     // 1 if the file is a terminal
    sub sp, sp, #64
    mov x1, #0x5401                // TCGETS
    mov x2, sp
    mov x8, #NR_ioctl
    svc #0
    add sp, sp, #64
    cmp x0, #0
    cset x0, eq
    ret
END(sys_isatty)
// sys_columns(fd): how many columns the terminal has, by TIOCGWINSZ
FN(sys_columns)
    sub sp, sp, #16
    mov x1, #0x5413
    mov x2, sp                     // struct winsize: rows, columns, and two more, 16 bits each
    mov x8, #NR_ioctl
    svc #0
    ldrh w1, [sp, #2]
    cmp x0, #0
    csel x0, x1, x0, eq
    add sp, sp, #16
    ret
END(sys_columns)
// sys_rows(fd): and how many rows
FN(sys_rows)
    sub sp, sp, #16
    mov x1, #0x5413
    mov x2, sp
    mov x8, #NR_ioctl
    svc #0
    ldrh w1, [sp]
    cmp x0, #0
    csel x0, x1, x0, eq
    add sp, sp, #16
    ret
END(sys_rows)
FN(sys_entries)
    CALL_KERNEL NR_getdents64
END(sys_entries)
FN(sys_mmap)
    mov x5, #0
    mov x4, x3
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, #0
    CALL_KERNEL NR_mmap
END(sys_mmap)
FN(sys_mmap_at)                    // where, length, prot, flags
    mov x4, #-1
    mov x5, #0
    CALL_KERNEL NR_mmap
END(sys_mmap_at)
FN(sys_clock)
    mov x1, x0
    mov x0, #0
    CALL_KERNEL NR_clock_gettime
END(sys_clock)
// ---- What a write needs. api.h says what each is
FN(sys_stat)
    mov x3, #0
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_newfstatat
END(sys_stat)
FN(sys_rename)
    CHANGES
    mov x3, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    mov x2, #AT_FDCWD
    CALL_KERNEL NR_renameat
END(sys_rename)
FN(sys_rename_ex)
    CHANGES
    mov x4, x2
    mov x3, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    mov x2, #AT_FDCWD
    CALL_KERNEL NR_renameat2
END(sys_rename_ex)
FN(sys_unlink)
    CHANGES
    mov x2, #0
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_unlinkat
END(sys_unlink)
FN(sys_mkdir)
    CHANGES
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_mkdirat
END(sys_mkdir)
FN(sys_chmod)
    CHANGES
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_fchmodat
END(sys_chmod)
FN(sys_readlink)
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_readlinkat
END(sys_readlink)
FN(sys_symlink)
    CHANGES
    mov x2, x1
    mov x1, #AT_FDCWD
    CALL_KERNEL NR_symlinkat
END(sys_symlink)
RODATA
rt_proc_self_exe: .asciz "/proc/self/exe"
TEXT
FN(sys_self_exe)
    cmp x1, #2
    b.lo 2f
    sub x3, x1, #1
    mov x2, x0
    ADDR x1, rt_proc_self_exe
    mov x0, #AT_FDCWD
    mov x8, #NR_readlinkat
    svc #0
    tbnz x0, #63, 4f
    cmp x0, x3
    b.hs 3f
    strb wzr, [x2, x0]
    ret
2:  mov x0, #-22
    ret
3:  mov x0, #-36
4:  ret
END(sys_self_exe)
FN(sys_fsync)
    CALL_KERNEL NR_fsync
END(sys_fsync)
FN(sys_ftruncate)
    CHANGES
    CALL_KERNEL NR_ftruncate
END(sys_ftruncate)
FN(sys_pread)
    CALL_KERNEL NR_pread64
END(sys_pread)
FN(sys_pwrite)
    CHANGES
    CALL_KERNEL NR_pwrite64
END(sys_pwrite)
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
    mov x2, #0
    mov x8, #NR_getrandom
    svc #0
    cmp x0, #0                     // as many as asked for, up to 256: 0 for that
    csel x0, x0, xzr, lt
    ret
END(sys_random)
FN(sys_range_lock)                 // struct flock: kind (u16), from where (u16), start at 8, n at 16, pid at 24
    sub sp, sp, #32
    strh w1, [sp]
    strh wzr, [sp, #2]
    stp x2, x3, [sp, #8]
    str xzr, [sp, #24]
    mov x1, #F_SETLK
    mov x2, sp
    mov x8, #NR_fcntl
    svc #0
    add sp, sp, #32
    ret
END(sys_range_lock)
FN(sys_range_taken)
    sub sp, sp, #32
    strh w1, [sp]
    strh wzr, [sp, #2]
    stp x2, x3, [sp, #8]
    str xzr, [sp, #24]
    mov x1, #F_GETLK
    mov x2, sp
    mov x8, #NR_fcntl
    svc #0
    ldrh w9, [sp]
    add sp, sp, #32
    cbnz x0, 1f
    cmp w9, #F_UNLCK
    cset x0, ne
1:  ret
END(sys_range_taken)
FN(sys_sleep)
    sub sp, sp, #16
    mov x9, #1000
    udiv x10, x0, x9
    msub x11, x10, x9, x0
    movz x9, #0x4240               // 1,000,000
    movk x9, #0xf, lsl #16
    mul x11, x11, x9
    stp x10, x11, [sp]
    mov x0, sp
    mov x1, #0
    mov x8, #NR_nanosleep
    svc #0
    add sp, sp, #16
    ret
END(sys_sleep)
// ---- Starting a program. spawn.S is the one that calls these
// sys_spawn(paths, argv, envp, folder, i32 fds[3]): its pid, or -errno if it can't be started. paths are C strings, one behind the other, and an
// empty one: the first that can be run is it (glibc's execvpe). fds become its first three files, -1 leaves one as it is; none may be
// below 3. folder may be 0. The child runs in our memory, on this very frame, until it is the program (or has written why it can't be).
// Under qemu it has a copy of our memory, so the reason comes through a pipe, too, which is closed once it is the program
FN(sys_spawn)
    CHANGES
    sub sp, sp, #48
    stp xzr, xzr, [sp]             // struct sigaction: the default
    stp xzr, xzr, [sp, #16]
    str xzr, [sp, #32]             // why it can't be started. The pipe is at 40
    mov x9, x0
    mov x10, x1
    mov x11, x2
    mov x12, x3
    mov x13, x4
    add x0, sp, #40
    mov x1, #O_CLOEXEC
    mov x8, #NR_pipe2
    svc #0
    tbz x0, #63, 20f
    mov x0, #-1                    // without one, then
    str x0, [sp, #40]
20: mov x0, #CLONE_LIKE_VFORK
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x8, #NR_clone
    svc #0
    cbz x0, 3f
    mov x9, x0
    ldrsw x0, [sp, #44]
    mov x8, #NR_close
    svc #0
    tbnz x9, #63, 22f
21: ldrsw x0, [sp, #40]
    add x1, sp, #32
    mov x2, #8
    mov x8, #NR_read
    svc #0
    cmn x0, #E_INTR
    b.eq 21b
22: ldrsw x0, [sp, #40]
    mov x8, #NR_close
    svc #0
    mov x0, x9
    tbnz x9, #63, 2f
    ldr x10, [sp, #32]
    cbz x10, 2f
1:  mov x0, x9
    mov x1, #0
    mov x2, #0
    mov x3, #0
    mov x8, #NR_wait4
    svc #0
    cmn x0, #E_INTR
    b.eq 1b
    mov x0, x10
2:  add sp, sp, #48
    ret
3:  mov x0, #SIG_PIPE              // that signal ends it, whatever we were told
    mov x1, sp
    mov x2, #0
    mov x3, #8
    mov x8, #NR_rt_sigaction
    svc #0
    mov x14, #0
4:  ldrsw x0, [x13, x14, lsl #2]
    tbnz x0, #63, 5f
    mov x1, x14
    mov x2, #0
    mov x8, #NR_dup3
    svc #0
    tbnz x0, #63, 9f
5:  add x14, x14, #1
    cmp x14, #3
    b.lo 4b
    cbz x12, 6f
    mov x0, x12
    mov x8, #NR_chdir
    svc #0
    tbnz x0, #63, 9f
6:  mov x0, #-E_NOENT
    mov x14, #0                    // 1: one was there that we may not run
7:  ldrb w1, [x9]
    cbz w1, 8f
    mov x0, x9
    mov x1, x10
    mov x2, x11
    mov x8, #NR_execve
    svc #0
    cmn x0, #E_ACCES
    csinc x14, x14, xzr, ne
    b.eq 71f
    cmn x0, #E_NOENT
    b.eq 71f
    cmn x0, #E_NOTDIR
    b.eq 71f
    cmn x0, #E_NODEV
    b.eq 71f
    cmn x0, #E_STALE
    b.eq 71f
    cmn x0, #E_TIMEDOUT
    b.ne 9f
71: ldrb w1, [x9], #1
    cbnz w1, 71b
    b 7b
8:  cbz x14, 9f
    mov x0, #-E_ACCES
9:  str x0, [sp, #32]
    ldrsw x0, [sp, #44]
    cmp x0, #3                     // below that it may be one of the program's own files by now
    b.lt 91f
    add x1, sp, #32
    mov x2, #8
    mov x8, #NR_write
    svc #0
91: mov x0, #127
    mov x8, #NR_exit_group
    svc #0
    brk #1
END(sys_spawn)
FN(sys_pipe)                       // i32 fds[2]: the end to read from, and the one to write to
    mov x1, #O_CLOEXEC
    CALL_KERNEL NR_pipe2
END(sys_pipe)
FN(sys_pipe_signal)                // 1: SIGPIPE is ignored, 0: it ends us
    sub sp, sp, #32
    stp x0, xzr, [sp]              // struct sigaction
    stp xzr, xzr, [sp, #16]
    mov x0, #SIG_PIPE
    mov x1, sp
    mov x2, #0
    mov x3, #8
    mov x8, #NR_rt_sigaction
    svc #0
    add sp, sp, #32
    ret
END(sys_pipe_signal)
FN(sys_poll)                       // struct pollfd *, how many, milliseconds or -1
    sub sp, sp, #16
    mov x9, #1000
    udiv x10, x2, x9
    msub x11, x10, x9, x2
    movz x9, #0x4240               // 1,000,000
    movk x9, #0xf, lsl #16
    mul x11, x11, x9
    stp x10, x11, [sp]
    cmp x2, #0
    mov x9, sp
    csel x2, x9, xzr, ge
    mov x3, #0
    mov x4, #0
    mov x8, #NR_ppoll
    svc #0
    add sp, sp, #16
    ret
END(sys_poll)
FN(sys_wait)                       // pid, i32 *status, WAIT_NOHANG or 0: the pid, or 0 if it runs on
    mov x3, #0
    CALL_KERNEL NR_wait4
END(sys_wait)
FN(sys_kill)                       // pid, signal
    CALL_KERNEL NR_kill
END(sys_kill)
FN(sys_exit)
    mov x8, #NR_exit_group
    svc #0
    brk #1
END(sys_exit)
#endif

// sys_open(path, flags, mode). To make a file that has to be new, or to empty one, is a change. A lock's file isn't: who comes next makes it, too
FN(sys_open)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    NUMBER w9, (O_TRUNC | O_EXCL)
    tst w1, w9
    b.eq 1f
    CHANGES
1:  bl rt_open
    tbnz x0, #63, 3f
    cmp x0, #64
    b.hs 2f
    ADDR x9, SYM(rt_files)
    ldr x10, [x9]
    mov x11, #1
    lsl x11, x11, x0
    orr x10, x10, x11
    str x10, [x9]
    b 3f
2:  CHANGES                         // nobody will know that it is open
3:  ldp x29, x30, [sp], #16
    ret
END(sys_open)
FN(sys_close)
    cmp x0, #64
    b.hs 1f
    ADDR x9, SYM(rt_files)
    ldr x10, [x9]
    mov x11, #1
    lsl x11, x11, x0
    bic x10, x10, x11
    str x10, [x9]
1:  b rt_close
END(sys_close)

// rt_state(u64 out[2]): where the memory of all BSS_SYMs begins, and its length. It is all that the program keeps from one step to the next, but for
// the arena
FN(rt_state)
#ifdef __APPLE__
    ADDR x9, section$start$__DATA$__common
    ADDR x10, section$end$__DATA$__common
#else
    ADDR x9, __bss_start
    ADDR x10, _end
#endif
    sub x10, x10, x9
    stp x9, x10, [x0]
    ret
END(rt_state)

// rt_init(argc, argv, envp): the context, and address space for the arena and the answer. Pages come as they are touched.
FN(rt_init)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    stp x0, x1, [x19, #CTX_ARGC]
    str x2, [x19, #CTX_ENVP]
#ifndef __APPLE__
    // Detect ARMv8 SHA2 from ELF auxv (AT_HWCAP = 16, HWCAP_SHA2 = 1 << 6) so CPUs without crypto never SIGILL
    mov w11, #2
    cbz x2, 5f
3:  ldr x9, [x2], #8
    cbnz x9, 3b
4:  ldp x9, x10, [x2], #16
    cbz x9, 5f
    cmp x9, #16
    b.ne 4b
    tst x10, #(1 << 6)
    mov w9, #1
    csel w11, w9, w11, ne
5:  ADDR x9, SYM(sha_how)
    str w11, [x9]
#endif
    mov x20, #(1 << 36)
1:  mov x0, x20
    bl SYM(rt_reserve)
    tbz x0, #63, 2f
    lsr x20, x20, #2                // less, where the system doesn't lend that much
    lsr x9, x20, #24
    cbnz x9, 1b
    mov x0, #70
    bl SYM(sys_exit)
2:  add x1, x0, x20
    stp x0, x1, [x19, #CTX_ARENA_CUR]
    lsr x21, x20, #1                // the upper half is the answer's
    add x0, x0, x21
    str x0, [x19, #CTX_ARENA_END]
    stp x0, xzr, [x19, #CTX_OUT_PTR]
    str x21, [x19, #CTX_OUT_CAP]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(rt_init)

FN(rt_reserve)
    mov x1, #(PROT_READ | PROT_WRITE)
    mov x2, #(MAP_PRIVATE | MAP_NORESERVE)
    mov x3, #MAP_ANON
    orr x2, x2, x3
    mov x3, #-1
    b SYM(sys_mmap)
END(rt_reserve)

// arena_alloc(size): zeroed memory, aligned to 16. It ends the program if there is none left, before anything is printed.
FN(arena_alloc)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_ARENA_CUR]
    add x0, x0, #15
    and x0, x0, #~15
    add x12, x10, x0
    cmp x12, x11
    b.hi 1f
    str x12, [x9, #CTX_ARENA_CUR]
    mov x0, x10
    ret
1:  mov x0, #70
    b SYM(sys_exit)
END(arena_alloc)

// out_bytes(address, length): behind the answer
FN(out_bytes)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_OUT_PTR]
    ldr x12, [x9, #CTX_OUT_CAP]
    add x13, x11, x1
    cmp x13, x12
    b.hi 9f
    add x10, x10, x11
    str x13, [x9, #CTX_OUT_LEN]
    subs x1, x1, #32
    b.lo 2f
1:  ldp q0, q1, [x0], #32
    stp q0, q1, [x10], #32
    subs x1, x1, #32
    b.hs 1b
2:  adds x1, x1, #32
    b.eq 4f
3:  ldrb w2, [x0], #1
    strb w2, [x10], #1
    subs x1, x1, #1
    b.ne 3b
4:  ret
9:  mov x0, #70
    b SYM(sys_exit)
END(out_bytes)

// write_all(fd, address, length): 0, or -errno
FN(write_all)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 2f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(sys_write)
    cmn x0, #4                      // EINTR
    b.eq 1b
    tbnz x0, #63, 3f
    add x20, x20, x0
    sub x21, x21, x0
    b 1b
2:  mov x0, #0
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(write_all)

// file_map(path with NUL, STR *out): the file's bytes, read-only. 0, or -errno. An empty file is a STR of length 0.
FN(file_map)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    stp xzr, xzr, [x19]
    mov w1, #(O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 8f
    ldr x21, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x21, 7f
    mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, 8f
    stp x0, x21, [x19]
7:  mov x0, #0
8:  mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    mov x0, x21
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(file_map)

NOTE_STACK
