/* sysdef.h: numbers that differ between Linux on x86-64, Linux on arm64, and macOS. Only rt.S makes system calls. */
#ifndef BR_SYSDEF_H
#define BR_SYSDEF_H

#if defined(__APPLE__) && !defined(OS_MAC)      /* as in asm.h, for the tests in C */
#define OS_MAC 1
#endif
#if defined(_WIN32) && !defined(OS_WIN)
#define OS_WIN 1
#endif

#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define DE_LENGTH 16
#define DT_DIR 4
#define DT_REG 8
#define PROT_READ 1
#define PROT_WRITE 2
#define MAP_PRIVATE 2
#define AT_ENOENT 2
#define E_NOENT 2
#define E_INTR 4
#define E_ACCES 13
#define E_EXIST 17
#define E_NODEV 19
#define E_NOTDIR 20
#define E_ISDIR 21
#define E_INVAL 22
#define SIG_KILL 9
#define SIG_PIPE 13
#define WAIT_NOHANG 1
#define LOCK_SH 1
#define LOCK_EX 2
#define LOCK_NB 4
#define LOCK_UN 8

#ifdef OS_MAC
#define O_NONBLOCK 0x4
#define O_APPEND 0x8
#define O_CREAT 0x200
#define O_TRUNC 0x400
#define O_EXCL 0x800
#define O_NOFOLLOW 0x100
#define O_DIRECTORY 0x100000
#define O_ENTER 0x40000000       /* O_SEARCH: a folder that may be entered, though perhaps not read */
#define O_CLOEXEC 0x1000000
#define MAP_ANON 0x1000
#define MAP_NORESERVE 0x40
#define STAT_SIZE_OFF 96
#define STAT_INO_OFF 8     /* st_dev is at 0: i32 here, u64 on Linux */
#define STAT_MTIME_OFF 48  /* seconds, then nanoseconds, i64 both */
#define STAT_CTIME_OFF 64
#define STAT_MODE_OFF 4    /* u16 */
#define STAT_LINKS_OFF 6   /* u16 */
#define STAT_UID_OFF 16    /* u32 */
#define STAT_GID_OFF 20
#define AT_SYMLINK_NOFOLLOW 0x20
#define AT_FDCWD (-2)
#define E_WOULDBLOCK 35
#define F_SETLK 8
#define F_GETLK 7
#define F_FULLFSYNC 51
#define F_RDLCK 1
#define F_UNLCK 2
#define F_WRLCK 3
#define DE_INO 0           /* an entry of a folder: u64 inode, u16 length at 16, u8 type, name */
#define DE_TYPE 20
#define DE_NAME 21
#define STAT_STRUCT 144
#define RENAME_F_EXCHANGE 2
#define RENAME_F_NOREPLACE 4
#define E_NOSYS 78
#else
#define O_NONBLOCK 0x800
#define O_APPEND 0x400
#define O_CREAT 0x40
#define O_TRUNC 0x200
#define O_EXCL 0x80
#define O_CLOEXEC 0x80000
#define MAP_ANON 0x20
#define MAP_NORESERVE 0x4000
#define STAT_SIZE_OFF 48
#define STAT_INO_OFF 8
#define STAT_MTIME_OFF 88
#define STAT_CTIME_OFF 104
#define STAT_STRUCT 144
#define AT_SYMLINK_NOFOLLOW 0x100
#define E_WOULDBLOCK 11
#define E_TIMEDOUT 110
#define E_STALE 116
#define CLONE_LIKE_VFORK 0x4111  /* CLONE_VM, CLONE_VFORK and SIGCHLD */
#define F_SETLK 6
#define F_GETLK 5
#define F_RDLCK 0
#define F_WRLCK 1
#define F_UNLCK 2
#define DE_INO 0
#define DE_TYPE 18
#define DE_NAME 19
#define RENAME_F_NOREPLACE 1
#define RENAME_F_EXCHANGE 2
#define E_NOSYS 38
#if defined(__aarch64__) && !defined(BR_FOR_X64)
#define O_DIRECTORY 0x4000
#define O_ENTER 0x200000          /* O_PATH */
#define O_NOFOLLOW 0x8000
#define STAT_MODE_OFF 16   /* u32 */
#define STAT_LINKS_OFF 20  /* u32 */
#define STAT_UID_OFF 24
#define STAT_GID_OFF 28
#define NR_newfstatat 79
#define NR_dup3 24
#define NR_chdir 49
#define NR_pipe2 59
#define NR_ppoll 73
#define NR_kill 129
#define NR_rt_sigaction 134
#define NR_clone 220
#define NR_wait4 260
#define NR_geteuid 175
#define NR_getcwd 17
#define NR_fcntl 25
#define NR_ioctl 29
#define NR_flock 32
#define NR_mkdirat 34
#define NR_unlinkat 35
#define NR_symlinkat 36
#define NR_renameat 38
#define NR_ftruncate 46
#define NR_fchmodat 53
#define NR_openat 56
#define NR_close 57
#define NR_getdents64 61
#define NR_lseek 62
#define NR_read 63
#define NR_write 64
#define NR_pread64 67
#define NR_pwrite64 68
#define NR_readlinkat 78
#define NR_fstat 80
#define NR_fsync 82
#define NR_exit_group 94
#define NR_nanosleep 101
#define NR_clock_gettime 113
#define NR_getpid 172
#define NR_munmap 215
#define NR_execve 221
#define NR_mmap 222
#define NR_renameat2 276
#define NR_getrandom 278
#else
#define O_DIRECTORY 0x10000
#define O_ENTER 0x200000
#define O_NOFOLLOW 0x20000
#define STAT_MODE_OFF 24   /* u32 */
#define STAT_LINKS_OFF 16  /* u64 */
#define STAT_UID_OFF 28
#define STAT_GID_OFF 32
#define NR_geteuid 107
#define NR_newfstatat 262
#define NR_poll 7
#define NR_rt_sigaction 13
#define NR_clone 56
#define NR_wait4 61
#define NR_kill 62
#define NR_chdir 80
#define NR_dup3 292
#define NR_pipe2 293
#define NR_read 0
#define NR_write 1
#define NR_close 3
#define NR_fstat 5
#define NR_lseek 8
#define NR_mmap 9
#define NR_munmap 11
#define NR_ioctl 16
#define NR_pread64 17
#define NR_pwrite64 18
#define NR_nanosleep 35
#define NR_getpid 39
#define NR_execve 59
#define NR_fcntl 72
#define NR_getcwd 79
#define NR_flock 73
#define NR_fsync 74
#define NR_ftruncate 77
#define NR_rename 82
#define NR_mkdir 83
#define NR_unlink 87
#define NR_symlink 88
#define NR_readlink 89
#define NR_chmod 90
#define NR_getdents64 217
#define NR_clock_gettime 228
#define NR_exit_group 231
#define NR_openat 257
#define NR_mkdirat 258
#define NR_unlinkat 263
#define NR_renameat 264
#define NR_readlinkat 267
#define NR_renameat2 316
#define NR_getrandom 318
#endif
#define AT_FDCWD (-100)
#endif

#endif
