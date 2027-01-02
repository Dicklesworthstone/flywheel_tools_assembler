// inplace.S (arm64): a commit into the database's own file, as `br` and SQLite do it: through the -wal, with SQLite's own locks.
//
// Another program may have beads.db open with plain SQLite: the sqlite3 shell, a browser for databases, a script. It knows nothing of br's leases. If a new file took
// the place of the old one, that program would go on with a file that has no name any more, and what it writes would be lost, or its pages would land in the new file.
//
//   alone     nobody else has used the database so far (the whole range of SQLite's locks on beads.db is ours). The changed pages go into the -wal, then to the disk,
//             then into beads.db, then to the disk. Then the -wal and the -shm can go. Wherever the machine stops: before the -wal's last frame is on the disk
//             it is the old database, after that the new one.
//   together  somebody has it open. The pages go behind the last frame of the -wal, and the -shm says so. The others see them at their next read.
//
// Whoever has written since our pages were read has made them old. Then nothing is written, and the command runs once more (held.S::read_again).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "line.h"
#include "inplace.h"

#define S_IFMT         0xF000
#define S_IFREG        0x8000
#define E_IO           5

// SQLite's locks. On beads.db: PENDING, RESERVED, and 510 bytes for SHARED. On the -shm: who writes, and who has it open at all
#define SQ_PENDING     0x40000000
#define SQ_SHARED      0x40000002
#define SQ_SHARED_N    510
#define SQ_ALL_N       512
#define SHM_WRITER     120
#define LOG_MOST       1000           // frames: SQLite's wal_autocheckpoint
#define SHM_OPEN       128

// The index of the -wal (WalIndexHdr), twice, and what is behind it
#define WI_VERSION     0            // u32
#define WI_CHANGE      8            // u32
#define WI_INIT        12           // u8
#define WI_BIG         13           // u8
#define WI_PAGE        14           // u16, 1 for 65536
#define WI_FRAMES      16           // u32: the last frame of a commit
#define WI_PAGES       20           // u32
#define WI_SUM         24           // u32[2]: of the last frame
#define WI_SALT        32           // u8[8], as in the -wal
#define WI_OWN_SUM     40           // u32[2]
#define WI_SIZE        48
#define WI_DONE        96           // u32: up to which frame the pages are in beads.db, too
#define WI_MARKS       100          // u32[5]
#define WI_TRIED       128          // u32
#define WI_VERSION_IS  3007000
#define IX_BLOCK       32768
#define IX_HASH        16384
#define IX_FIRST       136          // where the page numbers of the first block begin

// How often we ask for the lock, every 10 ms, until we say as br does that the database is busy:
#define WAIT_OPEN      2970         // 30 s: the -wal has no head yet, so br waits where it opens the database, and stops there, a read too
#define WAIT_WRITE     1415         // 14.3 s: br's 8 tries of one transaction. An import before the command is one of its own

#define PL_PAGER 0
#define PL_SETUP 8
#define PL_PATH 16                  // char *, with room behind it
#define PL_PLEN 24
#define PL_DIR 32
#define PL_FILE 40                  // CF_* of commit.S, or 0
#define PL_DB 48                    // fds
#define PL_WAL 56
#define PL_SHM 64
#define PL_PS 72
#define PL_OLD 80                   // DB *: what is there now
#define PL_ALONE 88                 // 1: nobody else has beads.db open. 2: somebody has, but there is no index yet, and we have all locks of the -shm
#define PL_MADE 96                  // 1: the -wal is new, so its name has to get to the disk, too
#define PL_ROLL 104                 // 1: beads.db says that it has no -wal (journal mode 1)
#define PL_LIST 112                 // u32 *
#define PL_N 120
#define PL_DIFF 128                 // 1: the pages are all of another image, so each is compared
#define PL_BASE 136                 // STAMP *: what our pages were read from
#define PL_FIRST 144                // how many frames are before ours
#define PL_BUF 152
#define PL_BUF_N 160                // for how many frames
#define PL_PAGE1 168                // u8 *: page 1 as it is written
#define PL_ZERO 176                 // u8 *: a page of zeros
#define PL_MODE 184                 // the rights of beads.db
#define PL_HDR 192                  // u8[48]
#define PL_ALSO 240                 // STAMP *: another one of the same file, or 0
#define PL_LIMIT 248                // how often we ask
#define PL_NOW 256                  // STAMP
#define PL_STAT (PL_NOW + ST_SIZE)
#define PL_SIZE (PL_STAT + STAT_STRUCT)

#define STAMPS 32
#define OWN_MOST 256                // if more pages change, all of a map becomes our own at once
#define MAP_FIXED 0x10
#ifdef BR_FOR_X64
#define OS_PAGE 4096
#elif defined(OS_MAC)
#define OS_PAGE 16384
#else
#define OS_PAGE 65536               // the largest that Linux has for arm64
#endif
BSS_SYM(g_stamps, (STAMPS * ST_SIZE + 16), 3)      // the last ones, and how many there have been
#define ST_NEXT (STAMPS * ST_SIZE)
BSS_SYM(g_inplace, 8, 3)            // IP * whose files are open
BSS_SYM(g_commit_moved, 8, 3)       // 1: a commit has found that somebody else wrote meanwhile
BSS_SYM(g_commit_busy, 8, 3)        // somebody else has kept the database for too long. 2: br ends there, whatever the command is
BSS_SYM(g_beside, 8, 3)             // 1: another br has registered as an opener, so the lease is ours only beside it (commit.S)
BSS_SYM(g_ahead, 16, 3)             // 1 in a commit_ahead; IP * with the locks that it has got, for the commit behind it

RODATA
ip_magic:   .ascii "SQLite format 3\0"
ip_wal:     .asciz "-wal"
ip_shm:     .asciz "-shm"
ip_tmp:     .asciz ".br_put.tmp."
ip_digits:  .ascii "0123456789abcdef"

TEXT

// ip_name(IP *, suffix) -> the path with it
.p2align 2
ip_name:
    ldp x2, x3, [x0, #PL_PATH]
    add x3, x2, x3
1:  ldrb w4, [x1], #1
    strb w4, [x3], #1
    cbnz w4, 1b
    mov x0, x2
    ret

// ip_four(stat, u64 out[4]): which file, how long, when changed
.p2align 2
ip_four:
    ldr x2, [x0, #STAT_INO_OFF]
    ldr x3, [x0, #STAT_SIZE_OFF]
    stp x2, x3, [x1]
    ldr x2, [x0, #STAT_MTIME_OFF]
    ldr x3, [x0, #(STAT_MTIME_OFF + 8)]
    stp x2, x3, [x1, #16]
    ret

// ip_sum(p, n = a multiple of 8, s0, s1) -> s0, s1: the checksum of a -wal in this machine's order
.p2align 2
ip_sum:
    cbz x1, 2f
1:  ldp w4, w5, [x0], #8
    add w2, w2, w4
    add w2, w2, w3
    add w3, w3, w5
    add w3, w3, w2
    subs x1, x1, #8
    b.ne 1b
2:  mov w0, w2
    mov w1, w3
    ret

// ip_index_ok(the first 96 bytes of a -shm) -> 1 if both copies of the header are the same and whole
.p2align 2
ip_index_ok:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x9, #0
1:  add x10, x19, x9
    ldr x11, [x10]
    ldr x12, [x10, #WI_SIZE]
    cmp x11, x12
    b.ne 8f
    add x9, x9, #8
    cmp x9, #WI_SIZE
    b.lo 1b
    ldr w9, [x19, #WI_VERSION]
    NUMBER w10, WI_VERSION_IS
    cmp w9, w10
    b.ne 8f
    ldrb w9, [x19, #WI_INIT]
    cbz w9, 8f
    mov x0, x19
    mov x1, #WI_OWN_SUM
    mov w2, #0
    mov w3, #0
    bl ip_sum
    ldp w9, w10, [x19, #WI_OWN_SUM]
    cmp w9, w0
    b.ne 8f
    cmp w10, w1
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// What a database was read from
// ============================================================================

// void stamp_db(DB *db, const char *path, const STR *image): db_open_image, before it opens the file: which one it is, or that it is an image
//   x19 db  x20 path  x21 STAMP  x22 its length
FN(stamp_db)
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x22, x2
    ADDR x9, SYM(g_stamps)
    ldr x10, [x9, #ST_NEXT]
    and x11, x10, #(STAMPS - 1)
    add x10, x10, #1
    str x10, [x9, #ST_NEXT]
    mov x12, #ST_SIZE
    madd x21, x11, x12, x9
    mov x9, #0
1:  add x10, x21, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ST_SIZE
    b.lo 1b
    str x19, [x21, #ST_DB]
    cbz x22, 2f
    mov x9, #1
    str x9, [x21, #ST_IMAGE]
    b 9f
2:  mov x22, #0
3:  ldrb w9, [x20, x22]
    cbz w9, 4f
    add x22, x22, #1
    b 3b
4:  add x0, x22, #16
    bl SYM(arena_alloc)
    str x0, [x21, #ST_PATH]
    mov x9, #0
5:  ldrb w10, [x20, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x22
    b.ls 5b
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    cbnz x0, 9f
    add x0, sp, #48
    add x1, x21, #ST_MAIN
    bl ip_four
    ldr x0, [x21, #ST_PATH]
    add x9, x0, x22
    ADDR x10, ip_wal
6:  ldrb w11, [x10], #1
    strb w11, [x9], #1
    cbnz w11, 6b
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #48
    bl SYM(sys_statat)
    mov x20, x0
    ldr x9, [x21, #ST_PATH]
    strb wzr, [x9, x22]
    cbnz x20, 9f
    add x0, sp, #48
    add x1, x21, #ST_WAL
    bl ip_four
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret
END(stamp_db)

// void stamp_index(DB *db): db_open_image, at its end: where it is mapped, and the header of the -shm that went with it
FN(stamp_index)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x1, #0
    bl stamp_find
    cbz x0, 9f
    mov x20, x0
    ldr x9, [x20, #ST_IMAGE]
    cbnz x9, 1f
    ldp x9, x10, [x19, #DB_MAIN]
    stp x9, x10, [x20, #ST_MAP]
1:  ldp x0, x9, [x19, #DB_SHM]
    cbz x0, 9f
    cmp x9, #IX_FIRST
    b.lo 9f
    mov x19, x0
    bl ip_index_ok
    cbz x0, 9f
    str x0, [x20, #ST_INDEX_OK]
    mov x0, x19
    add x1, x20, #ST_INDEX
    bl ip_48
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(stamp_index)

// ip_48(from, to)
.p2align 2
ip_48:
    ldp x2, x3, [x0]
    stp x2, x3, [x1]
    ldp x2, x3, [x0, #16]
    stp x2, x3, [x1, #16]
    ldp x2, x3, [x0, #32]
    stp x2, x3, [x1, #32]
    ret

// stamp_find(DB *db, path) -> the newest STAMP of this DB, or with db 0 the newest one of this file, or 0. A leaf
.p2align 2
stamp_find:
    ADDR x9, SYM(g_stamps)
    ldr x10, [x9, #ST_NEXT]
    mov x11, #0                     // how many we have looked at
1:  cbz x10, 8f
    cmp x11, #STAMPS
    b.hs 8f
    sub x10, x10, #1
    add x11, x11, #1
    and x12, x10, #(STAMPS - 1)
    mov x13, #ST_SIZE
    madd x12, x12, x13, x9
    cbz x0, 2f
    ldr x13, [x12, #ST_DB]
    cmp x13, x0
    b.ne 1b
    b 9f
2:  ldr x13, [x12, #ST_PATH]
    cbz x13, 1b
    mov x14, #0
3:  ldrb w2, [x13, x14]
    ldrb w3, [x1, x14]
    cmp w2, w3
    b.ne 1b
    add x14, x14, #1
    cbnz w2, 3b
    b 9f
8:  mov x12, #0
9:  mov x0, x12
    ret

// ip_equal(STAMP *a, STAMP *b) -> 1 if it is the same database with the same content. The -shm's header counts each commit. Without one, the two files do
.p2align 2
ip_equal:
    ldr x2, [x0, #ST_INDEX_OK]
    cbz x2, 3f
    ldr x3, [x1, #ST_INDEX_OK]
    cbz x3, 8f
    mov x2, #ST_INDEX
    mov x3, #(ST_INDEX + WI_SIZE)
    b 4f
3:  mov x2, #ST_MAIN
    mov x3, #(ST_WAL + 32)
4:  ldr x4, [x0, x2]
    ldr x5, [x1, x2]
    cmp x4, x5
    b.ne 8f
    add x2, x2, #8
    cmp x2, x3
    b.lo 4b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

#ifndef OS_WIN
// ip_state(IP *, STAMP *out): what is there now. With the files that are open: to close another handle would give the locks back
//   x19 IP  x20 STAMP
.p2align 2
ip_state:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = 96 bytes of the -shm
    mov x19, x0
    mov x20, x1
    mov x9, #0
1:  add x10, x20, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ST_SIZE
    b.lo 1b
    ldr x0, [x19, #PL_DB]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 2f
    add x0, x19, #PL_STAT
    add x1, x20, #ST_MAIN
    bl ip_four
2:  mov x0, x19
    ADDR x1, ip_wal
    bl ip_name
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, x19, #PL_STAT
    bl SYM(sys_statat)
    cbnz x0, 3f
    add x0, x19, #PL_STAT
    add x1, x20, #ST_WAL
    bl ip_four
3:  ldr x0, [x19, #PL_SHM]
    tbnz x0, #63, 9f
    add x1, sp, #32
    mov x2, #96
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #96
    b.ne 9f
    add x0, sp, #32
    bl ip_index_ok
    cbz x0, 9f
    str x0, [x20, #ST_INDEX_OK]
    add x0, sp, #32
    add x1, x20, #ST_INDEX
    bl ip_48
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ip_open(IP *, suffix, more flags) -> fd or -errno. If it has to be made, the umask says for whom, also beside a beads.db that only its owner may read
.p2align 2
ip_open:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x2
    bl ip_name
    mov x21, x0
1:  mov x0, x21
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    orr w1, w1, w20
    mov w2, #0666
    bl SYM(sys_open)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ip_index_new(IP *) -> the -shm's fd, or -errno: the one that is there, or a new one. That gets its name when it has its length: beside one of 0
// bytes, from somebody who was killed in between, br and this port say that the database is busy, and nobody ever mends it
//   x19 IP  x20 the name until then  x21 fd
.p2align 2
ip_index_new:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40..47] random  [sp, #48..71] digits
    mov x19, x0
1:  mov x0, x19
    ADDR x1, ip_shm
    mov x2, #0
    bl ip_open
    cmn x0, #E_NOENT
    b.ne 9f
    ldr x0, [x19, #(PL_PATH + 8)]
    add x0, x0, #64
    bl SYM(arena_alloc)
    mov x20, x0
    add x0, sp, #40
    mov x1, #8
    bl SYM(sys_random)
    bl SYM(sys_getpid)
    ldp x9, x10, [x19, #PL_PATH]    // the folder
    mov x11, #0
    mov x12, #0                     // behind its last separator
2:  cmp x11, x10
    b.hs 3f
    ldrb w13, [x9, x11]
    strb w13, [x20, x11]
    add x11, x11, #1
    CMP_SEP w13
    b.ne 2b
    mov x12, x11
    b 2b
3:  add x9, x20, x12
    ADDR x10, ip_tmp
4:  ldrb w11, [x10], #1
    cbz w11, 5f
    strb w11, [x9], #1
    b 4b
5:  add x10, sp, #72                // the process
    mov x11, #10
6:  udiv x12, x0, x11
    msub x13, x12, x11, x0
    add w13, w13, #'0'
    strb w13, [x10, #-1]!
    mov x0, x12
    cbnz x0, 6b
    add x11, sp, #72
7:  ldrb w12, [x10], #1
    strb w12, [x9], #1
    cmp x10, x11
    b.lo 7b
    mov w12, #'.'
    strb w12, [x9], #1
    mov w12, #'x'
    strb w12, [x9], #1
    ldr x10, [sp, #40]
    ADDR x11, ip_digits
    mov x12, #16
71: and x13, x10, #15
    ldrb w13, [x11, x13]
    strb w13, [x9], #1
    lsr x10, x10, #4
    sub x12, x12, #1
    cbnz x12, 71b
    strb wzr, [x9]
    mov x0, x20
    NUMBER w1, (O_RDWR | O_CREAT | O_EXCL | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov w2, #0666
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x21, x0
    mov x1, #IX_BLOCK
    bl SYM(sys_ftruncate)
    cbnz x0, 75f
    mov x0, x19
    ADDR x1, ip_shm
    bl ip_name
    mov x1, x0
    mov x0, x20
    NUMBER w2, RENAME_F_NOREPLACE
    bl SYM(sys_rename_ex)
    cbnz x0, 75f
    mov x0, x21
    b 9f
75: str x0, [sp, #40]
    mov x0, x21
    bl SYM(sys_close)
    mov x0, x20
    bl SYM(sys_unlink)
    ldr x0, [sp, #40]
    cmn x0, #E_EXIST
    b.eq 1b                         // somebody was faster
8:  mov x0, x19                     // a file system that can't do that
    ADDR x1, ip_shm
    NUMBER w2, O_CREAT
    bl ip_open
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ip_close(IP *): what is open, beads.db last. With it go the locks
.p2align 2
ip_close:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PL_WAL]
    tbnz x0, #63, 1f
    bl SYM(sys_close)
1:  ldr x0, [x19, #PL_SHM]
    tbnz x0, #63, 2f
    bl SYM(sys_close)
2:  ldr x0, [x19, #PL_DB]
    tbnz x0, #63, 3f
    bl SYM(sys_close)
3:  mov x9, #-1
    stp x9, x9, [x19, #PL_DB]
    str x9, [x19, #PL_SHM]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_has_index(IP *) -> 1 if the open -shm has a whole header
.p2align 2
ip_has_index:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    ldr x0, [x0, #PL_SHM]
    add x1, sp, #16
    mov x2, #96
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #96
    b.ne 8f
    add x0, sp, #16
    bl ip_index_ok
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #112
    ret

// ip_try(IP *) -> 0: the locks are ours, PL_ALONE says which. -E_WOULDBLOCK: not now, and none is held. Another -errno: never
//   x19 IP  x20 fd
.p2align 2
ip_try:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #PL_DB]
    str xzr, [x19, #PL_ALONE]
    ADDR x9, SYM(g_beside)
    ldr x9, [x9]
    cbz x9, 11f
    ldr x9, [x19, #PL_ROLL]
    cbz x9, 21f                     // a br is there, and has perhaps read the -wal: that one stays
11: mov x0, x20
    mov x1, #F_WRLCK
    NUMBER x2, SQ_PENDING
    mov x3, #SQ_ALL_N
    bl SYM(sys_range_lock)
    cbnz x0, 2f
    mov x9, #1
    str x9, [x19, #PL_ALONE]
    mov x0, x19
    ADDR x1, ip_shm
    mov x2, #0
    bl ip_open
    str x0, [x19, #PL_SHM]          // or there is none
    tbz x0, #63, 1f
    cmn x0, #E_NOENT
    b.ne 9f
1:  mov x0, #0
    b 9f
2:  cmn x0, #E_WOULDBLOCK
    b.eq 21f
    cmn x0, #E_ACCES
    b.ne 9f
21: ldr x9, [x19, #PL_ROLL]
    cbnz x9, 8f                     // without a -wal nobody can read while somebody writes
    mov x0, x20
    mov x1, #F_RDLCK
    NUMBER x2, SQ_PENDING
    mov x3, #1
    bl SYM(sys_range_lock)
    cbnz x0, 8f
    mov x0, x20
    mov x1, #F_RDLCK
    NUMBER x2, SQ_SHARED
    mov x3, #SQ_SHARED_N
    bl SYM(sys_range_lock)
    mov x21, x0
    mov x0, x20
    mov x1, #F_UNLCK
    NUMBER x2, SQ_PENDING
    mov x3, #1
    bl SYM(sys_range_lock)
    cbnz x21, 8f
    mov x0, x19
    bl ip_index_new
    tbnz x0, #63, 7f
    str x0, [x19, #PL_SHM]
    mov x1, #F_WRLCK
    mov x2, #SHM_OPEN
    mov x3, #1
    bl SYM(sys_range_lock)
    mov x21, x0                     // 0: nobody has the -shm open, so what it says may be old
    cbz x0, 3f
    ldr x0, [x19, #PL_SHM]
    mov x1, #F_RDLCK
    mov x2, #SHM_OPEN
    mov x3, #1
    bl SYM(sys_range_lock)
    cbnz x0, 6f
3:  ldr x0, [x19, #PL_SHM]
    mov x1, #F_WRLCK
    mov x2, #SHM_WRITER
    mov x3, #1
    bl SYM(sys_range_lock)
    cbnz x0, 6f
    cbz x21, 4f
    mov x0, x19
    bl ip_has_index
    cbz x0, 4f
    mov x0, #0
    b 9f
4:  ldr x0, [x19, #PL_SHM]          // who comes first makes it, and nobody reads until then. The others may be waiting for a lock of ours
    mov x1, #F_WRLCK
    mov x2, #(SHM_WRITER + 1)
    mov x3, #7
    bl SYM(sys_range_lock)
    cbnz x0, 6f
    ldr x0, [x19, #PL_SHM]
    mov x1, #F_RDLCK
    mov x2, #SHM_OPEN
    mov x3, #1
    bl SYM(sys_range_lock)
    cbnz x0, 6f
    mov x9, #2
    str x9, [x19, #PL_ALONE]
    mov x0, #0
    b 9f
6:  ldr x0, [x19, #PL_SHM]
    bl SYM(sys_close)
    mov x9, #-1
    str x9, [x19, #PL_SHM]
7:  mov x0, x20
    mov x1, #F_UNLCK
    NUMBER x2, SQ_PENDING
    mov x3, #SQ_ALL_N
    bl SYM(sys_range_lock)
8:  mov x0, #-E_WOULDBLOCK
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ip_page(IP *, number) -> the page as it is to be. A page that the pager doesn't know is empty, as in commit.S
.p2align 2
ip_page:
    cmp x1, #1
    b.ne 1f
    ldr x0, [x0, #PL_PAGE1]
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PL_PAGER]
    bl SYM(pager_read)
    cbnz x0, 2f
    ldr x0, [x19, #PL_ZERO]
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_pages(IP *) -> 0 or -E_IO: which pages are written, and page 1 as it is to be. Once more after the pager has changed
//   x19 IP  x20 PAGER  x21 how many pages  x22 the list  x23 how many are in it  x24 which
.p2align 2
ip_pages:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldr x20, [x19, #PL_PAGER]
    ldr w21, [x20, #PG_PAGE_COUNT]
    mov x0, x20
    mov x1, #1
    bl SYM(pager_read)
    cbz x0, 8f
    mov x1, x0
    ldr x0, [x19, #PL_PAGE1]
    ldr x2, [x19, #PL_PS]
    bl ip_copy
    ldr x0, [x19, #PL_PAGE1]
    mov x1, x21
    mov x2, x20
    bl SYM(commit_first_page)
    ldr x9, [x19, #PL_PAGE1]
    mov w10, #2                     // it goes on with a -wal
    strb w10, [x9, #18]
    strb w10, [x9, #19]
    ldr x0, [x19, #PL_DB]           // who reads meanwhile knows a commit by this count
    add x1, sp, #72
    mov x2, #4
    mov x3, #24
    bl SYM(sys_pread)
    cmp x0, #4
    b.ne 8f
    ldr x9, [x19, #PL_PAGE1]
    ldr w10, [sp, #72]
    rev w10, w10
    ldr w11, [x9, #24]
    rev w11, w11
    cmp w11, w10
    b.hi 1f
    add w11, w10, #1
1:  rev w11, w11
    str w11, [x9, #24]
    str w11, [x9, #92]

    ldr x9, [x19, #PL_DIFF]
    cbnz x9, 4f
    ldr w0, [x20, #PG_NDIRTY]
    add x0, x0, #2
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x22, x0
    mov w9, #1
    str w9, [x22]
    mov x23, #1
    ldr x9, [x20, #PG_DIRTY]
    ldr w10, [x20, #PG_NDIRTY]
2:  cbz w10, 7f
    ldr w11, [x9], #4
    sub w10, w10, #1
    cmp w11, #1
    b.ls 2b
    cmp w11, w21
    b.hi 2b
    str w11, [x22, x23, lsl #2]
    add x23, x23, #1
    b 2b

4:  add x0, x21, #2
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x22, x0
    mov w9, #1
    str w9, [x22]
    mov x23, #1
    mov x24, #2
5:  cmp x24, x21
    b.hi 7f
    ldr x0, [x19, #PL_OLD]
    mov x1, x24
    bl SYM(db_page)
    mov x25, x0
    cbz x25, 6f
    mov x0, x19
    mov x1, x24
    bl ip_page
    mov x1, x25
    ldr x2, [x19, #PL_PS]
    bl SYM(k_equal)
    cbnz x0, 61f
6:  str w24, [x22, x23, lsl #2]
    add x23, x23, #1
61: add x24, x24, #1
    b 5b
7:  stp x22, x23, [x19, #PL_LIST]
    mov x0, #0
    b 9f
8:  mov x0, #-E_IO
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ip_copy(to, from, n = a multiple of 16)
.p2align 2
ip_copy:
1:  ldp x3, x4, [x1], #16
    stp x3, x4, [x0], #16
    subs x2, x2, #16
    b.hi 1b
    ret

// ip_write(fd, p, n, where) -> 0 or -errno
.p2align 2
ip_write:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x21, 3f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl SYM(sys_pwrite)
    cmn x0, #E_INTR
    b.eq 1b
    tbnz x0, #63, 4f
    cbz x0, 2f
    add x20, x20, x0
    sub x21, x21, x0
    add x22, x22, x0
    b 1b
2:  mov x0, #-E_IO
    b 4f
3:  mov x0, #0
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ip_sync(fd) -> 0 or -errno
.p2align 2
ip_sync:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  mov x0, x19
    bl SYM(sys_fsync)
    cmn x0, #E_INTR
    b.eq 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_sync_dir(IP *) -> 0 or -errno: the names in the folder. Some file systems can't, and lose none
.p2align 2
ip_sync_dir:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x0, [x0, #PL_DIR]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 1f
    mov x19, x0
    bl ip_sync
    mov x0, x19
    bl SYM(sys_close)
1:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_frames(IP *, 1: the last one ends the commit) -> 0 or -errno: the pages behind frame PL_FIRST of the -wal, and its header before the first one. The
// checksum of the last one is then in PL_HDR
//   x19 IP  x20 which of the list  x21 in the buffer: how many  x22 where it goes  x23 the frame  x24, x25 the checksum  x26 the page's size  x27 commit
.p2align 2
ip_frames:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x27, x1
    ldr x26, [x19, #PL_PS]
    ldr x22, [x19, #PL_FIRST]
    add x9, x26, #24
    mul x22, x22, x9
    add x22, x22, #32
    ldp w24, w25, [x19, #(PL_HDR + WI_SUM)]
    ldr x9, [x19, #PL_FIRST]
    cbnz x9, 1f

    mov x0, x19
    bl ip_wal_head
    cbnz x0, 9f
    ldp w24, w25, [x19, #(PL_HDR + WI_SUM)]

1:  mov x20, #0
    mov x21, #0
2:  ldp x9, x10, [x19, #PL_LIST]
    cmp x20, x10
    b.hs 4f
    ldr w1, [x9, x20, lsl #2]
    add x20, x20, #1
    add x11, x26, #24
    ldr x12, [x19, #PL_BUF]
    madd x23, x21, x11, x12
    rev w13, w1
    cmp x20, x10
    mov w14, #0
    b.lo 3f
    cbz x27, 3f
    ldr x14, [x19, #PL_PAGER]
    ldr w14, [x14, #PG_PAGE_COUNT]
    rev w14, w14
3:  stp w13, w14, [x23]
    ldr x9, [x19, #(PL_HDR + WI_SALT)]
    str x9, [x23, #8]
    mov x0, x19
    bl ip_page
    mov x1, x0
    add x0, x23, #24
    mov x2, x26
    bl ip_copy
    mov x0, x23
    mov x1, #8
    mov w2, w24
    mov w3, w25
    bl ip_sum
    mov w2, w0
    mov w3, w1
    add x0, x23, #24
    mov x1, x26
    bl ip_sum
    mov w24, w0
    mov w25, w1
    rev w9, w24
    rev w10, w25
    stp w9, w10, [x23, #16]
    add x21, x21, #1
    ldr x9, [x19, #PL_BUF_N]
    cmp x21, x9
    b.lo 2b
4:  cbz x21, 5f
    add x9, x26, #24
    mul x2, x21, x9
    ldr x0, [x19, #PL_WAL]
    ldr x1, [x19, #PL_BUF]
    mov x3, x22
    add x22, x22, x2
    bl ip_write
    cbnz x0, 9f
    mov x21, #0
    b 2b
5:  str w24, [x19, #(PL_HDR + WI_SUM)]
    str w25, [x19, #(PL_HDR + WI_SUM + 4)]
    mov x0, #0
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ip_header(IP *) -> 0 or -errno: PL_HDR into the -shm. Both copies at once: a reader takes them only if they are the same, and who dies here leaves
// the old ones or the new ones
.p2align 2
ip_header:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = 96 bytes
    mov x19, x0
    add x1, sp, #32
    bl ip_header_twice
    ldr x0, [x19, #PL_SHM]
    add x1, sp, #32
    mov x2, #(2 * WI_SIZE)
    mov x3, #0
    bl ip_write
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ip_header_twice(IP *, u8 out[96]): PL_HDR with its next count and its checksum
.p2align 2
ip_header_twice:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr w9, [x19, #(PL_HDR + WI_CHANGE)]
    add w9, w9, #1
    str w9, [x19, #(PL_HDR + WI_CHANGE)]
    add x0, x19, #PL_HDR
    mov x1, #WI_OWN_SUM
    mov w2, #0
    mov w3, #0
    bl ip_sum
    str w0, [x19, #(PL_HDR + WI_OWN_SUM)]
    str w1, [x19, #(PL_HDR + WI_OWN_SUM + 4)]
    add x0, x19, #PL_HDR
    mov x1, x20
    bl ip_48
    add x0, x19, #PL_HDR
    add x1, x20, #WI_SIZE
    bl ip_48
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_head_all(IP *) -> 0 or -errno: the same, and what is behind it: nothing is in beads.db yet, and nobody reads. For WI_FRAMES frames, whose number of
// pages, checksum and salts are in PL_HDR. With all locks of the -shm
.p2align 2
ip_head_all:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = 136 bytes: both headers, done, five marks, eight locks, tried, nothing
    mov x19, x0
    NUMBER w9, WI_VERSION_IS
    str w9, [x19, #(PL_HDR + WI_VERSION)]
    str wzr, [x19, #(PL_HDR + WI_VERSION + 4)]
    mov w9, #1
    strh w9, [x19, #(PL_HDR + WI_INIT)]
    mov x0, x19
    bl ip_page_size
    mov x0, x19
    add x1, sp, #32
    bl ip_header_twice
    ldr w9, [x19, #(PL_HDR + WI_FRAMES)]
    mov w10, #-1
    str wzr, [sp, #(32 + WI_DONE)]
    str wzr, [sp, #(32 + WI_MARKS)]
    str w9, [sp, #(32 + WI_MARKS + 4)]
    str w10, [sp, #(32 + WI_MARKS + 8)]
    str w10, [sp, #(32 + WI_MARKS + 12)]
    str w10, [sp, #(32 + WI_MARKS + 16)]
    str xzr, [sp, #(32 + WI_MARKS + 20)]
    str w9, [sp, #(32 + WI_TRIED)]
    str wzr, [sp, #(32 + WI_TRIED + 4)]
    ldr x0, [x19, #PL_SHM]
    add x1, sp, #32
    mov x2, #IX_FIRST
    mov x3, #0
    bl ip_write
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ip_index(IP *) -> 0 or -errno: our frames into the -shm's tables, and then its header, from which on they count
.p2align 2
ip_index:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl ip_tables
    cbnz x0, 9f
    ldr x9, [x19, #PL_PAGER]
    ldr w9, [x9, #PG_PAGE_COUNT]
    str w9, [x19, #(PL_HDR + WI_PAGES)]
    mov x0, x19
    bl ip_page_size                 // a -shm that was made for an empty -wal doesn't say it yet
    mov x0, x19
    bl ip_header
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_tables(IP *) -> 0 or -errno: the frames behind PL_FIRST, whose pages are PL_LIST, into the -shm's tables. How many there are then is in PL_HDR
//   x19 IP  x20 which of the list  x21 the frame  x22 the block in memory  x23 which one that is, or -1  x24 the frames before this block  x25 where its page numbers are
.p2align 2
ip_tables:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x0, #IX_BLOCK
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #-1
    mov x20, #0
1:  ldr x9, [x19, #PL_N]
    cmp x20, x9
    b.hs 7f
    ldr x21, [x19, #PL_FIRST]
    add x21, x21, x20
    add x21, x21, #1
    add x9, x21, #33
    lsr x9, x9, #12                 // 4,096 frames each, the first block has 34 less
    cmp x9, x23
    b.eq 5f
    mov x26, x9
    bl ip_block_out
    cbnz x0, 9f
    mov x23, x26
    mov x24, #0
    mov x25, #IX_FIRST
    cbz x23, 2f
    lsl x24, x23, #12
    sub x24, x24, #34
    mov x25, #0
2:  ldr x0, [x19, #PL_SHM]          // as long as this block needs it
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 9f
    ldr x9, [x19, #(PL_STAT + STAT_SIZE_OFF)]
    add x1, x23, #1
    lsl x1, x1, #15
    cmp x9, x1
    b.hs 3f
    ldr x0, [x19, #PL_SHM]
    bl SYM(sys_ftruncate)
    cbnz x0, 9f
3:  ldr x0, [x19, #PL_SHM]
    mov x1, x22
    mov x2, #IX_BLOCK
    lsl x3, x23, #15
    bl SYM(sys_pread)
    tbnz x0, #63, 9f
    cmp x0, #IX_BLOCK
    b.ne 8f
    // What a writer left there without a commit goes, and in a new block everything
    ldr x9, [x19, #PL_FIRST]
    subs x9, x9, x24                // the last frame of this block that counts
    csel x9, x9, xzr, hi
    mov x10, #IX_HASH
4:  add x11, x22, x10
    ldrh w12, [x11]
    cmp w12, w9
    b.ls 41f
    strh wzr, [x11]
41: add x10, x10, #2
    cmp x10, #IX_BLOCK
    b.lo 4b
    add x10, x25, x9, lsl #2
42: cmp x10, #IX_HASH
    b.hs 5f
    str wzr, [x22, x10]
    add x10, x10, #4
    b 42b
5:  ldr x9, [x19, #PL_LIST]
    ldr w9, [x9, x20, lsl #2]
    sub x10, x21, x24               // its number in this block, from 1
    add x11, x22, x25
    sub x12, x10, #1
    str w9, [x11, x12, lsl #2]
    mov w11, #383
    mul w11, w9, w11
6:  and x11, x11, #8191
    add x12, x22, #IX_HASH
    add x12, x12, x11, lsl #1
    ldrh w13, [x12]
    add x11, x11, #1
    cbnz w13, 6b
    strh w10, [x12]
    add x20, x20, #1
    b 1b
7:  bl ip_block_out
    cbnz x0, 9f
    str w21, [x19, #(PL_HDR + WI_FRAMES)]
    b 9f
8:  mov x0, #-E_IO
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ip_block_out() -> 0 or -errno: the block x23 of ip_index from x22 into the -shm, without the header and the locks before the first one's numbers
.p2align 2
ip_block_out:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x0, #0
    tbnz x23, #63, 1f
    ldr x0, [x19, #PL_SHM]
    add x1, x22, x25
    mov x2, #IX_BLOCK
    sub x2, x2, x25
    lsl x3, x23, #15
    add x3, x3, x25
    bl ip_write
1:  ldp x29, x30, [sp], #16
    ret

// ip_page_size(IP *): into PL_HDR. 65,536 is 1
.p2align 2
ip_page_size:
    ldr x9, [x0, #PL_PS]
    lsr x10, x9, #16
    orr x9, x9, x10
    strh w9, [x0, #(PL_HDR + WI_PAGE)]
    ret

// ip_no_frames(IP *) -> 0 or -errno: the -shm says that no frame of the -wal counts. It's as long as it has to be
.p2align 2
ip_no_frames:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PL_SHM]
    tbz x0, #63, 1f
    mov x0, x19
    bl ip_index_new
    str x0, [x19, #PL_SHM]
    tbnz x0, #63, 9f
1:  ldr x0, [x19, #PL_SHM]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 9f
    ldr x9, [x19, #(PL_STAT + STAT_SIZE_OFF)]
    mov x1, #IX_BLOCK
    cmp x9, x1
    b.hs 2f
    ldr x0, [x19, #PL_SHM]
    bl SYM(sys_ftruncate)
    cbnz x0, 9f
2:  str wzr, [x19, #(PL_HDR + WI_FRAMES)]
    str wzr, [x19, #(PL_HDR + WI_PAGES)]
    str xzr, [x19, #(PL_HDR + WI_SUM)]
    mov x0, x19
    bl ip_head_all
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_leave(IP *) -> 0 or -errno: all is in beads.db and on the disk. The -wal keeps its header only, as br leaves it: an empty one, or one that SQLite makes
// where there is none, stops br for as long as somebody has it open. First the index: until the frames are gone, too, it says that they don't count
.p2align 2
ip_leave:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl ip_no_frames
    cbnz x0, 9f
    mov x0, #IX_BLOCK
    bl SYM(arena_alloc)
    mov x1, x0
    ldr x0, [x19, #PL_SHM]
    mov x2, #(IX_BLOCK - IX_FIRST)
    mov x3, #IX_FIRST
    bl ip_write
    cbnz x0, 9f
    ldr x0, [x19, #PL_WAL]
    mov x1, #32
    bl SYM(sys_ftruncate)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_wal_head(IP *) -> 0 or -errno: the -wal has a header with the salts that PL_HDR has, or that has none and gets them. Its checksum goes to WI_SUM.
// One that is good stays: what is behind it doesn't count, and each frame's checksum begins with it
//   x19 IP  x20 the header  x21 how often the -wal began anew
.p2align 2
ip_wal_head:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #64]
    // [sp, #32] = 32 bytes
    mov x19, x0
    add x20, sp, #32
    mov x21, #0
    ldr x0, [x19, #PL_WAL]
    mov x1, x20
    mov x2, #32
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #32
    b.ne 3f
    ldr w9, [x20]
    rev w9, w9
    NUMBER w10, 0x377f0682
    cmp w9, w10
    b.ne 3f
    ldr w9, [x20, #4]
    rev w9, w9
    NUMBER w10, WI_VERSION_IS
    cmp w9, w10
    b.ne 3f
    ldr w9, [x20, #8]
    rev w9, w9
    ldr x10, [x19, #PL_PS]
    cmp x9, x10
    b.ne 3f
    mov x0, x20
    mov x1, #24
    mov w2, #0
    mov w3, #0
    bl ip_sum
    rev w9, w0
    rev w10, w1
    ldp w11, w12, [x20, #24]
    cmp w9, w11
    b.ne 3f
    cmp w10, w12
    b.ne 3f
    ldr x9, [x20, #16]
    ldr x10, [x19, #(PL_HDR + WI_SALT)]
    cbz x10, 2f
    cmp x9, x10
    b.eq 2f
    ldr w9, [x20, #12]
    rev w9, w9
    add w9, w9, #1
    mov x21, x9
    b 3f
2:  str x9, [x19, #(PL_HDR + WI_SALT)]
    str w0, [x19, #(PL_HDR + WI_SUM)]
    str w1, [x19, #(PL_HDR + WI_SUM + 4)]
    mov x0, #0
    b 9f
3:  ldr x9, [x19, #(PL_HDR + WI_SALT)]
    cbnz x9, 4f
    mov x0, x19
    bl ip_salt
    cbnz x0, 9f
4:  NUMBER w9, 0x377f0682
    rev w9, w9
    str w9, [x20]
    NUMBER w9, WI_VERSION_IS
    rev w9, w9
    str w9, [x20, #4]
    ldr x9, [x19, #PL_PS]
    rev w9, w9
    str w9, [x20, #8]
    mov x9, x21
    rev w9, w9
    str w9, [x20, #12]
    ldr x9, [x19, #(PL_HDR + WI_SALT)]
    str x9, [x20, #16]
    mov x0, x20
    mov x1, #24
    mov w2, #0
    mov w3, #0
    bl ip_sum
    str w0, [x19, #(PL_HDR + WI_SUM)]
    str w1, [x19, #(PL_HDR + WI_SUM + 4)]
    rev w0, w0
    rev w1, w1
    stp w0, w1, [x20, #24]
    ldr x0, [x19, #PL_WAL]
    mov x1, x20
    mov x2, #32
    mov x3, #0
    bl ip_write
9:  ldr x21, [sp, #64]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ip_recover(IP *) -> 0: the -shm is made anew for the frames that are in the -wal, and ours go behind them (PL_FIRST). 1: there is none that counts.
// -E_BUSY_DB: this isn't for us. Another -errno. As SQLite's first opener does it, with all locks of the -shm; but no further than the index of
// before says, as what our pages come from was read with that one
//   x19 IP  x20 which frame  x21 how many fit  x22 their pages  x23 the buffer  x24, x25 the checksum  x26 the page's size  x27 the last one that may count
.p2align 2
ip_recover:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    ldr x26, [x19, #PL_PS]
    str wzr, [x19, #(PL_HDR + WI_FRAMES)]
    ldr x0, [x19, #PL_WAL]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 9f
    ldr x9, [x19, #(PL_STAT + STAT_SIZE_OFF)]
    subs x9, x9, #32
    b.ls 7f
    add x10, x26, #24
    udiv x21, x9, x10
    cbz x21, 7f
    mov x27, x21
    ldr x9, [x19, #(PL_NOW + ST_INDEX_OK)]
    cbz x9, 1f
    ldr w9, [x19, #(PL_NOW + ST_INDEX + WI_FRAMES)]
    cbz w9, 7f
    cmp x9, x21
    b.hi 8f
    mov x27, x9
1:  add x0, x26, #64
    bl SYM(arena_alloc)
    mov x23, x0
    add x0, x21, #2
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x0, [x19, #PL_WAL]
    mov x1, x23
    mov x2, #32
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #32
    b.ne 7f
    ldr w9, [x23]
    rev w9, w9
    NUMBER w10, 0x377f0682
    cmp w9, w10
    b.eq 2f
    add w10, w10, #1
    cmp w9, w10
    b.eq 8f                         // from a machine that has the bytes the other way round
    b 7f
2:  ldr w9, [x23, #8]
    rev w9, w9
    cmp w9, w26
    b.ne 7f
    mov x0, x23
    mov x1, #24
    mov w2, #0
    mov w3, #0
    bl ip_sum
    mov w24, w0
    mov w25, w1
    rev w9, w24
    rev w10, w25
    ldp w11, w12, [x23, #24]
    cmp w9, w11
    b.ne 7f
    cmp w10, w12
    b.ne 7f
    ldr x9, [x23, #16]
    str x9, [x19, #(PL_HDR + WI_SALT)]
    mov x20, #0
3:  cmp x20, x27
    b.hs 5f
    ldr x0, [x19, #PL_WAL]
    mov x1, x23
    add x2, x26, #24
    mul x3, x20, x2
    add x3, x3, #32
    bl SYM(sys_pread)
    add x9, x26, #24
    cmp x0, x9
    b.ne 5f
    ldr w9, [x23]
    cbz w9, 5f
    rev w9, w9
    str w9, [x22, x20, lsl #2]
    ldr x9, [x23, #8]
    ldr x10, [x19, #(PL_HDR + WI_SALT)]
    cmp x9, x10
    b.ne 5f
    mov x0, x23
    mov x1, #8
    mov w2, w24
    mov w3, w25
    bl ip_sum
    mov w2, w0
    mov w3, w1
    add x0, x23, #24
    mov x1, x26
    bl ip_sum
    mov w24, w0
    mov w25, w1
    rev w9, w24
    rev w10, w25
    ldp w11, w12, [x23, #16]
    cmp w9, w11
    b.ne 5f
    cmp w10, w12
    b.ne 5f
    add x20, x20, #1
    ldr w9, [x23, #4]
    cbz w9, 3b
    rev w9, w9                      // a commit ends here
    str w9, [x19, #(PL_HDR + WI_PAGES)]
    str w20, [x19, #(PL_HDR + WI_FRAMES)]
    str w24, [x19, #(PL_HDR + WI_SUM)]
    str w25, [x19, #(PL_HDR + WI_SUM + 4)]
    b 3b
5:  ldr w20, [x19, #(PL_HDR + WI_FRAMES)]
    ldr x9, [x19, #PL_OLD]
    ldr x10, [x9, #DB_WAL_TABLE]
    cbnz x10, 51f
    cbnz w20, 8f                    // what our pages come from didn't count them
    b 7f
51: cbz w20, 8f
    ldr x9, [x9, #DB_PAGE_COUNT]
    ldr w10, [x19, #(PL_HDR + WI_PAGES)]
    cmp x9, x10
    b.ne 8f
    ldr x9, [x19, #(PL_NOW + ST_INDEX_OK)]
    cbz x9, 52f
    cmp x20, x27
    b.ne 8f
52:
    ldp x23, x24, [x19, #PL_LIST]
    stp x22, x20, [x19, #PL_LIST]
    str xzr, [x19, #PL_FIRST]
    mov x0, x19
    bl ip_tables
    stp x23, x24, [x19, #PL_LIST]
    str x20, [x19, #PL_FIRST]
    cbnz x0, 9f
    mov x0, x19                     // the tables say the same as before, if there were any: until here the old header is still right
    bl ip_head_all
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #-E_BUSY_DB
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ip_salt(IP *) -> 0 or -errno: new ones, so that no frame of before fits
.p2align 2
ip_salt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #(PL_HDR + WI_SALT + 4)
    mov x1, #4
    bl SYM(sys_random)
    tbnz x0, #63, 9f
    ldr w9, [x19, #(PL_HDR + WI_SALT)]
    rev w9, w9
    add w9, w9, #1
    rev w9, w9
    str w9, [x19, #(PL_HDR + WI_SALT)]
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_wal_long(IP *) -> 1 if something is behind the -wal's header, 0, or -errno
.p2align 2
ip_wal_long:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PL_WAL]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 9f
    ldr x9, [x19, #(PL_STAT + STAT_SIZE_OFF)]
    cmp x9, #32
    cset x0, hi
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_cut(IP *) -> 0 or -errno: the frames of before are gone, and that is on the disk. If the power went while ours are written over them, their first
// transactions could count again, and beads.db has the later ones, too
.p2align 2
ip_cut:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl ip_wal_long
    cmp x0, #1
    b.ne 9f
    ldr x0, [x19, #PL_WAL]
    mov x1, #32
    bl SYM(sys_ftruncate)
    cbnz x0, 9f
    ldr x0, [x19, #PL_WAL]
    bl ip_sync
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_void(IP *) -> 0 or -errno: the same beside others, who may have the -wal open: a header with a new salt, on the disk
.p2align 2
ip_void:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl ip_wal_long
    tbnz x0, #63, 9f
    mov x20, x0
    ldr x9, [x19, #(PL_HDR + WI_SALT)]
    cbz x9, 1f
    cbz x20, 8f
1:  mov x0, x19
    bl ip_salt
    cbnz x0, 9f
    cbz x20, 8f
    mov x0, x19
    bl ip_wal_head
    cbnz x0, 9f
    ldr x0, [x19, #PL_WAL]
    bl ip_sync
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ip_settle_old(IP *) -> 0 or -errno: what others committed into the -wal goes into beads.db, so that the -wal can begin anew. Alone, or with all locks
// of the -shm
//   x19 IP  x20 DB *  x21 which page  x22 how many
.p2align 2
ip_settle_old:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #PL_OLD]
    ldr x9, [x20, #DB_WAL_TABLE]
    cbz x9, 7f
    ldr x0, [x19, #PL_WAL]
    bl ip_sync
    cbnz x0, 9f
    mov x21, #1
    ldr x22, [x20, #DB_PAGE_COUNT]
1:  cmp x21, x22
    b.hi 2f
    ldr x9, [x20, #DB_WAL_TABLE]
    ldr x1, [x9, x21, lsl #3]
    add x21, x21, #1
    cbz x1, 1b
    ldr x0, [x19, #PL_DB]
    ldr x2, [x19, #PL_PS]
    sub x3, x21, #2
    mul x3, x3, x2
    bl ip_write
    cbnz x0, 9f
    b 1b
2:  ldr x0, [x19, #PL_DB]
    bl ip_sync
    b 9f
7:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ip_own(IP *) -> 0 or -errno: what this command has mapped of beads.db stays as it is, also where the file changes now or gets shorter: texts of its answer
// may be in there. So the pages that change become this program's own, at the same address
//   x19 IP  x20 STAMP  x21 how many are left  x22 its map  x23 how long  x24 which of the list  x25, x26 what was done last  x27 a buffer
.p2align 2
ip_own:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x0, #65536
    bl SYM(arena_alloc)
    mov x27, x0
    ADDR x20, SYM(g_stamps)
    mov x21, #STAMPS
1:  ldr x22, [x20, #ST_MAP]
    cbz x22, 7f
    ldr x9, [x20, #ST_MAIN]
    ldr x10, [x19, #(PL_NOW + ST_MAIN)]
    cmp x9, x10
    b.ne 7f                         // of another file
    ldr x23, [x20, #ST_MAP_N]
    ldr x9, [x19, #PL_N]
    cmp x9, #OWN_MOST
    b.hi 2f
    ldr x9, [x19, #PL_PAGER]
    ldr w9, [x9, #PG_PAGE_COUNT]
    ldr x10, [x19, #PL_PS]
    mul x9, x9, x10
    cmp x9, x23
    b.hs 3f
2:  str xzr, [x20, #ST_MAP]         // all of it, once and for all
    mov x0, #0
    mov x1, x23
    bl ip_own_range
    cbnz x0, 9f
    b 7f
3:  mov x24, #0
    mov x25, #0
    mov x26, #0
4:  ldp x9, x10, [x19, #PL_LIST]
    cmp x24, x10
    b.hs 7f
    ldr w9, [x9, x24, lsl #2]
    add x24, x24, #1
    ldr x10, [x19, #PL_PS]
    mul x1, x9, x10
    sub x0, x1, x10
    cmp x0, x23
    b.hs 4b                         // a new one
    and x0, x0, #-OS_PAGE
    add x1, x1, #OS_PAGE            // less one: in one step it's too much for an immediate
    sub x1, x1, #1
    and x1, x1, #-OS_PAGE
    cmp x1, x23
    csel x1, x1, x23, lo
    cmp x0, x25
    b.lo 6f
    cmp x0, x26
    b.hs 6f
    cmp x1, x26
    b.ls 4b
    mov x0, x26                     // the first part is done
6:  mov x25, x0
    mov x26, x1
    bl ip_own_range
    cbnz x0, 9f
    b 4b
7:  add x20, x20, #ST_SIZE
    sub x21, x21, #1
    cbnz x21, 1b
    mov x0, #0
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ip_own_range(from, to) of ip_own's map x22, with its buffer x27 -> 0 or -errno
.p2align 2
ip_own_range:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
1:  ldp x9, x10, [sp, #16]
    subs x10, x10, x9
    b.ls 8f
    mov x11, #65536
    cmp x10, x11
    csel x10, x10, x11, lo
    str x10, [sp, #32]
    mov x0, x27
    add x1, x22, x9
    mov x2, x10
    bl ip_copy
    ldr x9, [sp, #16]
    add x0, x22, x9
    ldr x1, [sp, #32]
    mov x2, #(PROT_READ | PROT_WRITE)
    mov x3, #(MAP_PRIVATE | MAP_ANON | MAP_FIXED)
    bl SYM(sys_mmap_at)
    tbnz x0, #63, 9f
    ldr x2, [sp, #32]
    mov x1, x27
    bl ip_copy
    ldr x9, [sp, #16]
    ldr x10, [sp, #32]
    add x9, x9, x10
    str x9, [sp, #16]
    b 1b
8:  mov x0, #0
9:  ldp x29, x30, [sp], #48
    ret

// ip_main(IP *) -> 0 or -errno: the pages into beads.db. They are in the -wal and on the disk
//   x19 IP  x20 which of the list  x21 the page
.p2align 2
ip_main:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl ip_own
    cbnz x0, 9f
    mov x20, #0
2:  ldp x9, x10, [x19, #PL_LIST]
    cmp x20, x10
    b.hs 3f
    ldr w21, [x9, x20, lsl #2]
    add x20, x20, #1
    mov x0, x19
    mov x1, x21
    bl ip_page
    mov x1, x0
    ldr x0, [x19, #PL_DB]
    ldr x2, [x19, #PL_PS]
    sub x3, x21, #1
    mul x3, x3, x2
    bl ip_write
    cbnz x0, 9f
    b 2b
3:  ldr x0, [x19, #PL_DB]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 9f
    ldr x9, [x19, #PL_PAGER]
    ldr w9, [x9, #PG_PAGE_COUNT]
    ldr x10, [x19, #PL_PS]
    mul x1, x9, x10
    ldr x9, [x19, #(PL_STAT + STAT_SIZE_OFF)]
    cmp x9, x1
    b.eq 4f
    ldr x0, [x19, #PL_DB]
    bl SYM(sys_ftruncate)
    cbnz x0, 9f
4:  ldr x0, [x19, #PL_DB]
    bl ip_sync
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ip_begin(PAGER *, SETUP *, char *path, dir) -> x0: 0 and x1 = IP *, whose beads.db is open and a database. 1: this isn't a way for it. -errno
//   x19 IP  x20 the first 100 bytes
.p2align 2
ip_begin:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = 100 bytes
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    mov x0, #PL_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x19, #PL_PAGER]
    ldr x11, [x10, #(SU_DB + 8)]
    ldp x12, x13, [sp, #48]
    stp x12, x11, [x19, #PL_PATH]
    str x13, [x19, #PL_DIR]
    ldr x11, [x9, #PG_PAGE_SIZE]
    str x11, [x19, #PL_PS]
    mov x9, #-1
    stp x9, x9, [x19, #PL_DB]
    str x9, [x19, #PL_SHM]
    ldp x9, x10, [x19, #PL_PATH]
    strb wzr, [x9, x10]
    mov x0, x9
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    tbz x0, #63, 1f
    cmn x0, #E_ACCES
    b.eq 9f
    b 8f                            // there is none
1:  str x0, [x19, #PL_DB]
    add x1, x19, #PL_STAT
    bl SYM(sys_fstat)
    cbnz x0, 7f
    add x9, x19, #PL_STAT
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w11, w10, #0777
    str w11, [x19, #PL_MODE]
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    ldr x0, [x19, #PL_DB]
    add x1, sp, #32
    mov x2, #100
    mov x3, #0
    bl SYM(sys_pread)
    cmp x0, #100
    b.ne 7f
    add x0, sp, #32
    ADDR x1, ip_magic
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, 7f
    add x20, sp, #32
    ldrh w9, [x20, #16]
    rev16 w9, w9
    cmp w9, #1
    b.ne 2f
    mov w9, #65536
2:  ldr x10, [x19, #PL_PS]
    cmp x9, x10
    b.ne 7f
    ldrb w9, [x20, #18]
    ldrb w10, [x20, #19]
    cmp w9, w10
    b.ne 7f
    cmp w9, #2
    b.eq 3f
    cmp w9, #1
    b.ne 7f
    mov x9, #1
    str x9, [x19, #PL_ROLL]
3:  mov x0, #0
    mov x1, x19
    b 10f
7:  mov x0, x19
    bl ip_close
8:  mov x0, #1
9:  mov x1, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ip_base(IP *) -> 0: PL_OLD, PL_DIFF and PL_BASE are there. 1: it can't be read. 2: it isn't any more what our pages come from
//   x19 IP  x20 PG_DB  x21 STAMP or 0
.p2align 2
ip_base:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #PL_PAGER]
    ldr x20, [x9, #PG_DB]
    mov x21, #0
    cbz x20, 2f
    ldr x9, [x20, #DB_MAIN]
    cbz x9, 2f
    mov x0, x20
    mov x1, #0
    bl stamp_find
    mov x21, x0
    cbz x21, 2f
    ldr x9, [x21, #ST_IMAGE]
    cbnz x9, 2f
    ldr x9, [x21, #ST_PATH]         // of this file?
    ldr x10, [x19, #PL_PATH]
1:  ldrb w11, [x9], #1
    ldrb w12, [x10], #1
    cmp w11, w12
    b.ne 2f
    cbnz w11, 1b
    str x21, [x19, #PL_BASE]
    ldr x9, [x21, #ST_OWN]
    cbnz x9, 3f                     // its -wal is one of ours, and gone
    str x20, [x19, #PL_OLD]
    mov x0, #0
    b 9f
2:  mov x9, #1
    str x9, [x19, #PL_DIFF]
    mov x0, #0
    ldr x1, [x19, #PL_PATH]
    bl stamp_find
    mov x21, x0
3:  str x21, [x19, #PL_ALSO]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #PL_OLD]
    mov x1, x0
    ldr x0, [x19, #PL_PATH]
    mov x2, #0
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_FAULT]
    bl SYM(db_open_image)
    ADDR x9, SYM(g_ctx)
    str x22, [x9, #CTX_FAULT]
    cbnz x0, 7f
    ldr x0, [x19, #PL_OLD]
    mov x1, #0
    bl stamp_find
    cbz x0, 7f
    str x0, [x19, #PL_BASE]
    cbz x21, 4f
    mov x1, x0
    mov x0, x21
    bl ip_equal
    cbz x0, 8f
4:  mov x0, #0
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #2
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
#endif

// int64_t commit_in_place(PAGER *pager, SETUP *setup, char *path, const char *dir, const void *file): the pager's pages into beads.db itself. `path` has room for a suffix,
// `file` is commit.S's CF_* or 0: issues.jsonl, which goes into its place in between.
//   0  done, and nobody else has the database open, or nobody reads it just now: the -wal is empty but for its header. The caller takes away what else belonged to it, and calls
//      commit_in_place_end
//   1  there is no database that this could go into: a new file is the way
//   2  done, and the -wal is needed: others have it open, or the pages couldn't all be written into beads.db. commit_in_place_end follows, too
//   3  in a commit_ahead: the locks are ours, and nobody has written since we read. The files stay open for the commit
//   -E_BUSY_DB  somebody else writes for too long, or has written since we read (then g_commit_moved is 1). Another -errno. Nothing has been changed
//   x19 IP  x20 how long we have waited  x21 what is returned
FN(commit_in_place)
#ifdef OS_WIN
    mov x0, #1
    ret
#else
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x4
    ADDR x9, SYM(g_ahead)
    ldr x19, [x9, #8]
    cbz x19, 0f
    str xzr, [x9, #8]
    ldr x10, [x19, #PL_PAGER]
    cmp x10, x0
    b.ne 0f                         // for another database
    str x1, [x19, #PL_SETUP]
    str x2, [x19, #PL_PATH]
    str x3, [x19, #PL_DIR]
    str x22, [x19, #PL_FILE]
    b 1f
0:  bl ip_begin
    mov x21, x0
    cbnz x0, .Lip_ret
    mov x19, x1
    str x22, [x19, #PL_FILE]
    mov x0, x19
    bl ip_base
    mov x21, x0
    cbz x0, 1f
    cmp x0, #2
    b.eq .Lip_moved
    b .Lip_close                    // 1

1:  mov x20, #0
2:  mov x0, x19
    bl ip_try
    mov x21, x0
    cbz x0, 4f
    cmn x0, #E_WOULDBLOCK
    b.ne .Lip_close
3:  cbnz x20, 32f
    mov x0, x19
    add x1, x19, #PL_NOW
    bl ip_state
    mov x9, #WAIT_OPEN
    ldr x10, [x19, #(PL_NOW + ST_WAL + 8)]
    cmp x10, #32
    b.lo 31f
    mov x9, #WAIT_WRITE
    str x9, [x19, #PL_LIMIT]
    ADDR x10, SYM(g_mend_alone)
    ldr x10, [x10]
    cbnz x10, 32f
    ADDR x10, SYM(g_pending)
    ldr x10, [x10, #PN_IMAGE]
    cbnz x10, 30f
    bl SYM(mend_due)
    cbz x0, 32f
30: mov x9, #(2 * WAIT_WRITE)
31: str x9, [x19, #PL_LIMIT]
32: ldr x9, [x19, #PL_LIMIT]
    cmp x20, x9
    b.hs .Lip_late
    add x20, x20, #1
    mov x0, #10
    bl SYM(sys_sleep)
    b 2b

4:  mov x0, x19
    add x1, x19, #PL_NOW
    bl ip_state
    ldr x0, [x19, #PL_BASE]
    add x1, x19, #PL_NOW
    bl ip_equal
    cbz x0, .Lip_moved

    // Beside others only a -wal that is as it should be
    ldr x9, [x19, #PL_ALONE]
    cbnz x9, 41f
    ldr x9, [x19, #PL_OLD]
    ldr w9, [x9, #DB_FLAGS]
    tst w9, #6                      // wal.S has read another -wal than the -shm has
    b.ne .Lip_moved
    ldrb w9, [x19, #(PL_NOW + ST_INDEX + WI_BIG)]
    cbnz w9, .Lip_busy
41: ADDR x9, SYM(g_ahead)
    ldr x10, [x9]
    cbz x10, 42f
    str x19, [x9, #8]
    mov x21, #3
    b .Lip_ret
42:
    // Room for the pages
    ldr x9, [x19, #PL_PS]
    add x9, x9, #24
    mov x10, #65536
    udiv x10, x10, x9
    cmp x10, #1
    cinc x10, x10, lo
    str x10, [x19, #PL_BUF_N]
    mul x0, x10, x9
    bl SYM(arena_alloc)
    str x0, [x19, #PL_BUF]
    ldr x0, [x19, #PL_PS]
    bl SYM(arena_alloc)
    str x0, [x19, #PL_PAGE1]
    ldr x0, [x19, #PL_PS]
    bl SYM(arena_alloc)
    str x0, [x19, #PL_ZERO]
    mov x0, x19
    bl ip_pages
    mov x21, x0
    cbnz x0, .Lip_close

    ldr x9, [x19, #(PL_NOW + ST_INDEX_OK)]
    cbz x9, 5f
    add x0, x19, #(PL_NOW + ST_INDEX)
    add x1, x19, #PL_HDR
    bl ip_48
5:  ldr x9, [x19, #PL_ALONE]
    cmp x9, #1
    b.eq 6f
    cmp x9, #2
    b.eq 55f
    ldr w9, [x19, #(PL_HDR + WI_FRAMES)]
    str x9, [x19, #PL_FIRST]
    mov x0, x19
    ADDR x1, ip_wal
    NUMBER w2, O_CREAT
    bl ip_open
    str x0, [x19, #PL_WAL]
    mov x21, x0
    tbnz x0, #63, .Lip_close
    ldr x9, [x19, #PL_FIRST]
    cbnz x9, 10f
    mov x0, x19
    bl ip_void
    mov x21, x0
    cbnz x0, .Lip_close
    b 10f

55: // No index yet: with the frames that are there, or with none
    ldr x9, [x19, #(PL_NOW + ST_WAL)]
    cmp x9, #0
    cset x9, eq
    str x9, [x19, #PL_MADE]
    mov x0, x19
    ADDR x1, ip_wal
    NUMBER w2, O_CREAT
    bl ip_open
    str x0, [x19, #PL_WAL]
    mov x21, x0
    tbnz x0, #63, .Lip_close
    mov x0, x19
    bl ip_recover
    mov x21, x0
    cbz x0, 9f
    cmn x0, #E_BUSY_DB
    b.eq .Lip_busy
    tbnz x0, #63, .Lip_close
    str xzr, [x19, #PL_FIRST]
    b 8f

6:  // Alone: a -wal from the start
    mov x0, x19
    ADDR x1, ip_wal
    mov x2, #0
    bl ip_open
    tbz x0, #63, 7f
    cmn x0, #E_NOENT
    mov x21, x0
    b.ne .Lip_close
    mov x9, #1
    str x9, [x19, #PL_MADE]
    mov x0, x19
    ADDR x1, ip_wal
    NUMBER w2, O_CREAT
    bl ip_open
    mov x21, x0
    tbnz x0, #63, .Lip_close
7:  str x0, [x19, #PL_WAL]
    mov x0, x19
    bl ip_settle_old
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x9, [x19, #PL_ROLL]
    cbz x9, 8f
    mov w9, #0x0202                 // the same database, which may have a -wal from now on
    strh w9, [x19, #PL_STAT]
    ldr x0, [x19, #PL_DB]
    add x1, x19, #PL_STAT
    mov x2, #2
    mov x3, #18
    bl ip_write
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x0, [x19, #PL_DB]
    bl ip_sync
    mov x21, x0
    cbnz x0, .Lip_close
8:  mov x0, x19
    bl ip_wal_head
    mov x21, x0
    cbnz x0, .Lip_close
    mov x0, x19
    bl ip_no_frames
    mov x21, x0
    cbnz x0, .Lip_close
    mov x0, x19
    bl ip_cut
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x9, [x19, #PL_ALONE]
    cmp x9, #1
    b.eq 10f
9:  str xzr, [x19, #PL_ALONE]       // from here on they may read
    ldr x0, [x19, #PL_SHM]
    mov x1, #F_UNLCK
    mov x2, #(SHM_WRITER + 1)
    mov x3, #7
    bl SYM(sys_range_lock)

10: ldr x9, [x19, #PL_FILE]
    cbz x9, 12f
    ldr x9, [x19, #(PL_HDR + WI_SUM)]
    str x9, [x19, #(PL_NOW + ST_INDEX + WI_SUM)]
    mov x0, x19                     // all of it once without an end: then there is room, and issues.jsonl may change
    mov x1, #0
    bl ip_frames
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x9, [x19, #(PL_NOW + ST_INDEX + WI_SUM)]
    str x9, [x19, #(PL_HDR + WI_SUM)]
    ldr x0, [x19, #PL_FILE]
    mov x1, #0
    ldr x2, [x19, #PL_PAGER]
    mov x3, #0
    bl SYM(commit_put_file)
    mov x21, x0
    cbnz x0, .Lip_close
    mov x0, x19
    bl ip_pages
    mov x21, x0
    cbnz x0, .Lip_close
12: mov x0, x19
    mov x1, #1
    bl ip_frames
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x9, [x19, #PL_ALONE]        // frames behind others' wait for the next checkpoint's sync, as br's do: each has its checksum, and beads.db
    ldr x10, [x19, #PL_FILE]        // changes only then
    orr x9, x9, x10
    cbnz x9, 121f
    ldr x9, [x19, #PL_FIRST]
    cbnz x9, 13f
121: ldr x0, [x19, #PL_WAL]
    bl ip_sync
    mov x21, x0
    cbnz x0, .Lip_close
    ldr x9, [x19, #PL_MADE]
    cbz x9, 13f
    mov x0, x19
    bl ip_sync_dir
13: mov x0, x19
    bl ip_index
    mov x21, x0
    cbnz x0, .Lip_close

    // From here on it is done
    ADDR x9, SYM(g_inplace)
    str x19, [x9]
    mov x21, #2
    ldr x9, [x19, #PL_ALONE]
    cbnz x9, 15f

    // Beside others: once the log is as long as SQLite lets it get, it goes into beads.db, if none of them reads just now, and no br is registered. Else it
    // would grow with each write for as long as somebody has the database open. br does that each time, but it also fails if somebody else does it while it
    // looks at the log
    ldr w9, [x19, #(PL_HDR + WI_FRAMES)]
    cmp w9, #LOG_MOST
    b.lo .Lip_ret
    ADDR x9, SYM(g_beside)
    ldr x9, [x9]
    cbnz x9, .Lip_ret
    ldr x9, [x19, #PL_FIRST]
    cbz x9, 14f
    ldr x9, [x19, #PL_OLD]
    ldr x9, [x9, #DB_WAL_TABLE]
    cbz x9, .Lip_ret                // there are frames that we haven't seen
14: ldr x0, [x19, #PL_SHM]
    mov x1, #F_WRLCK
    mov x2, #(SHM_WRITER + 1)
    mov x3, #7
    bl SYM(sys_range_lock)
    cbnz x0, .Lip_ret
    mov x0, x19
    bl ip_settle_old                // syncs the -wal first, with our frames in it
    cbnz x0, .Lip_ret
15: mov x0, x19
    bl ip_main
    cbnz x0, .Lip_ret               // whoever comes next finds these pages in the -wal
    mov x0, x19
    bl ip_leave
    cbnz x0, .Lip_ret               // .. or that none of them counts any more
    mov x21, #0
    b .Lip_ret

.Lip_late:
    ldr x9, [x19, #(PL_NOW + ST_WAL + 8)]
    mov x10, #2
    cmp x9, #32
    b.lo 1f
    mov x10, #1
1:  ADDR x9, SYM(g_commit_busy)
    str x10, [x9]
    b .Lip_busy
.Lip_moved:
    ADDR x9, SYM(g_commit_moved)
    mov x10, #1
    str x10, [x9]
.Lip_busy:
    mov x21, #-E_BUSY_DB
.Lip_close:
    mov x0, x19
    bl ip_close
.Lip_ret:
    mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
#endif
END(commit_in_place)

// void commit_new_log(PAGER *pager, SETUP *setup, char *path, const char *dir): a new beads.db is in its place. It gets a -wal without frames and its index,
// as br's has them. Without, br waits for half a minute as soon as somebody has it open. If somebody was faster, or if it can't be done, there is none
//   x19 IP
FN(commit_new_log)
#ifdef OS_WIN
    ret
#else
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl ip_begin
    cbnz x0, 9f
    mov x19, x1
    ldr x9, [x19, #PL_ROLL]
    cbnz x9, 8f
    ldr x0, [x19, #PL_DB]
    mov x1, #F_WRLCK
    NUMBER x2, SQ_PENDING
    mov x3, #SQ_ALL_N
    bl SYM(sys_range_lock)
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, ip_wal
    NUMBER w2, (O_CREAT | O_EXCL)
    bl ip_open
    tbnz x0, #63, 8f
    str x0, [x19, #PL_WAL]
    mov x0, x19
    bl ip_wal_head
    cbnz x0, 8f
    mov x0, x19
    bl ip_no_frames
8:  mov x0, x19
    bl ip_close
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
#endif
END(commit_new_log)

// void commit_in_place_end(void): behind it, once what had to go is gone. What this command reads from now on it knows as its own
FN(commit_in_place_end)
#ifdef OS_WIN
    ret
#else
    ADDR x9, SYM(g_inplace)
    ldr x0, [x9]
    cbnz x0, 1f
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str xzr, [x9]
    mov x19, x0
2:  mov x0, x19
    add x1, x19, #PL_NOW
    bl ip_state
    ldr x20, [x19, #PL_BASE]
3:  mov x9, #ST_MAIN
31: add x10, x19, #PL_NOW
    ldr x11, [x10, x9]
    str x11, [x20, x9]
    add x9, x9, #8
    cmp x9, #ST_IMAGE
    b.lo 31b
    ldr x9, [x19, #(PL_NOW + ST_INDEX_OK)]
    str x9, [x20, #ST_INDEX_OK]
    mov x9, #1
    str x9, [x20, #ST_OWN]
    ldr x20, [x19, #PL_ALSO]
    str xzr, [x19, #PL_ALSO]
    cbnz x20, 3b
    mov x0, x19
    bl ip_close
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
#endif
END(commit_in_place_end)

NOTE_STACK
