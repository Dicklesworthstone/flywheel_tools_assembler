// rt.S (arm64): the start, system calls, memory and output. Nothing else in the program talks to the kernel.
// Each sys_* returns the result, or -errno, on both systems. macOS goes through libSystem, whose numbers may not change
// under us; Linux through svc 0.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

BSS_SYM(g_ctx, CTX_SIZE, 6)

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
FN(sys_open)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    sub sp, sp, #16
    str x2, [sp]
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
FN(sys_entries)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x3, sp, #16
    str xzr, [x3]
    bl ___getdirentries64
    ldp x29, x30, [sp], #32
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
// sys_clock(two u64): seconds and nanoseconds since 1970
FN(sys_clock)
    mov x1, x0
    mov w0, #0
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
FN(sys_open)
    mov x3, x2
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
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
    mov x3, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    mov x2, #AT_FDCWD
    CALL_KERNEL NR_renameat
END(sys_rename)
FN(sys_unlink)
    mov x2, #0
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_unlinkat
END(sys_unlink)
FN(sys_mkdir)
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    CALL_KERNEL NR_mkdirat
END(sys_mkdir)
FN(sys_chmod)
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
FN(sys_fsync)
    CALL_KERNEL NR_fsync
END(sys_fsync)
FN(sys_ftruncate)
    CALL_KERNEL NR_ftruncate
END(sys_ftruncate)
FN(sys_pread)
    CALL_KERNEL NR_pread64
END(sys_pread)
FN(sys_pwrite)
    CALL_KERNEL NR_pwrite64
END(sys_pwrite)
FN(sys_flock)
    CALL_KERNEL NR_flock
END(sys_flock)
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
FN(sys_exit)
    mov x8, #NR_exit_group
    svc #0
    brk #1
END(sys_exit)
#endif

// rt_init(argc, argv, envp): the context, and address space for the arena and the answer. Pages come as they are touched.
FN(rt_init)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    stp x0, x1, [x19, #CTX_ARGC]
    str x2, [x19, #CTX_ENVP]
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
