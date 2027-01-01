// engine.S (arm64): the files that the engine leaves beside a database, as `br info` and `br doctor` name them
// (cli/commands/doctor_subsystems/engine.rs), and the lease of those who have it open (sync/mod.rs).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "engine.h"

#define MAX_ARTIFACTS 50
#define S_IFMT 0xF000
#define S_IFDIR 0x4000
#define S_IFREG 0x8000
#define RECORD 40                   // the engine's record of whose files these are
#define ENTRIES 8192

// A list that grows
#define VE_P 0
#define VE_N 8
#define VE_CAP 16
#define VE_SIZE 24

RODATA
en_suffixes:                        // in this order, each with its length
    .byte 4
    .ascii "-wal"
    .byte 4
    .ascii "-shm"
    .byte 9
    .ascii "-wal-cert"
    .byte 14
    .ascii "-wal-cert-head"
    .byte 3
    .ascii "-ns"
    .byte 8
    .ascii "-journal"
    .byte 16
    .ascii "-fsqlite-ns-gate"
    .byte 15
    .ascii "-fsqlite-ns-use"
    .byte 0
TEXT_LIT en_lease_name, ".br-db-openers-"
TEXT_LIT en_lock, ".lock"
TEXT_LIT en_tag, "beads-rust-database-openers-v1\0"
TEXT_LIT en_recovery, ".br_recovery"
TEXT_LIT en_gate, "-fsqlite-ns-gate"
TEXT_LIT en_use, "-fsqlite-ns-use"
TEXT_LIT en_record, "FSQLNS01\001\001"

TEXT

// int64_t lease_path(const STR *real, STR *out): the lease of this database, whose path has no links in it. 0, or NOT_MINE without a folder
//   x19 real  x20 out  x21 the text that is hashed, then the path  x22 how long the folder is, with its slash
FN(lease_path)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = the hash, [sp, #80] = as text
    mov x19, x0
    mov x20, x1
    ldp x9, x22, [x19]
1:  cbz x22, 8f
    sub x10, x22, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.eq 2f
    mov x22, x10
    b 1b
2:  ldr x0, [x19, #8]
    add x0, x0, #64
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, en_tag
    mov x2, #en_tag_len
    bl en_copy
    ldp x1, x2, [x19]
    bl en_copy
    mov x1, x0
    mov x0, x21
    sub x1, x1, x21
    add x2, sp, #48
    LOCK_SHA256 #en_tag_len
    add x0, sp, #48
    add x1, sp, #80
    bl SYM(hex32)
    add x0, x22, #64
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x1, [x19]
    mov x2, x22
    bl en_copy
    ADDR x1, en_lease_name
    mov x2, #en_lease_name_len
    bl en_copy
    add x1, sp, #80
    mov x2, #24
    bl en_copy
    ADDR x1, en_lock
    mov x2, #en_lock_len
    bl en_copy
    strb wzr, [x0]
    sub x9, x0, x21
    stp x21, x9, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(lease_path)

// en_copy(to, p, n) -> x0 behind it (leaf)
.p2align 2
en_copy:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// en_push(VE *, size) -> room for one more, all zero
//   x19 VE  x20 size
.p2align 2
en_push:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #VE_N]
    cmp x9, x10
    b.lo 3f
    lsl x10, x10, #1
    mov x11, #8
    cmp x10, x11
    csel x10, x10, x11, hi
    str x10, [x19, #VE_CAP]
    mul x0, x10, x20
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    str x0, [x19]
    mul x10, x10, x20
1:  cbz x10, 3f                     // sizes are multiples of 16
    ldp x11, x12, [x9], #16
    stp x11, x12, [x0], #16
    sub x10, x10, #16
    b 1b
3:  ldp x9, x10, [x19]
    add x11, x10, #1
    str x11, [x19, #VE_N]
    mul x10, x10, x20
    add x0, x9, x10
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// en_beside(folder, n, name, m, STR *out): folder/name with a NUL behind it. en_with: the same without a slash
//   x19..x22 the two texts  x23 out  x24 1 with a slash
.p2align 2
en_with:
    mov x5, #0
    b en_put
en_beside:
    mov x5, #1
    cbz x1, en_put
    sub x9, x1, #1
    ldrb w9, [x0, x9]
    CMP_SEP w9
    csel x5, xzr, x5, eq
en_put:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov x24, x5
    add x0, x1, x3
    add x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [x23]
    mov x1, x19
    mov x2, x20
    bl en_copy
    cbz x24, 1f
    mov w9, #SEP
    strb w9, [x0], #1
1:  mov x1, x21
    mov x2, x22
    bl en_copy
    strb wzr, [x0]
    ldr x9, [x23]
    sub x9, x0, x9
    str x9, [x23, #8]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// en_age(stat) -> whole seconds since it was changed, or -1 if that is before 1970 or to come (leaf)
.p2align 2
en_age:
    ldr x1, [x0, #STAT_MTIME_OFF]
    ldr x2, [x0, #(STAT_MTIME_OFF + 8)]
    ADDR x9, SYM(g_ctx)
    ldr x3, [x9, #CTX_NOW_SEC]
    ldr x4, [x9, #CTX_NOW_NSEC]
    tbnz x1, #63, 8f
    subs x0, x3, x1
    b.lt 8f
    cmp x4, x2
    b.hs 1f
    cbz x0, 8f
    sub x0, x0, #1
1:  ret
8:  mov x0, #-1
    ret

// en_new() -> the age of what is made just now: 0. With --now it may be another day
.p2align 2
en_new:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x0, sp, #16
    bl SYM(sys_clock)
    ldr x9, [sp, #16]
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_NOW_SEC]
    subs x10, x10, x9
    csel x0, x10, xzr, gt
    cmn x10, #60
    mov x12, #-1
    csel x0, x12, x0, lt
    ldp x29, x30, [sp], #32
    ret

// en_file(STR *path, VE *out): that file, if it is there. Links are followed
//   x19 path  x20 out
.p2align 2
en_file:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = stat
    mov x19, x0
    mov x20, x1
    ldr x0, [x19]
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    mov x0, x20
    mov x1, #EF_SIZE
    bl en_push
    mov x20, x0
    ldp x9, x10, [x19]
    stp x9, x10, [x20, #EF_FILE_P]
    ldr x9, [sp, #(32 + STAT_SIZE_OFF)]
    str x9, [x20, #EF_BYTES]
    add x0, sp, #32
    bl en_age
    str x0, [x20, #EF_AGE_S]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// en_names(path, VE *out): the names of a folder, STR[], in no order. 0 or -errno
//   x19 out  x20 fd  x21 entries  x22 this one  x23 the end
.p2align 2
en_names:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
1:  mov x0, #ENTRIES                // the names stay there
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x0
    mov x0, x20
    mov x2, #ENTRIES
    bl SYM(sys_entries)
    cmp x0, #0
    b.le 8f                         // at an error `br` has what it got before it
    mov x22, x21
    add x23, x21, x0
2:  cmp x22, x23
    b.hs 1b
    add x9, x22, #DE_NAME
    ldrb w10, [x9]
    cmp w10, #'.'
    b.ne 3f
    ldrb w10, [x9, #1]
    cbz w10, 5f
    cmp w10, #'.'
    b.ne 3f
    ldrb w10, [x9, #2]
    cbz w10, 5f
3:  mov x0, x19
    mov x1, #16
    bl en_push
    add x9, x22, #DE_NAME
    mov x10, #0
4:  ldrb w11, [x9, x10]
    cbz w11, 41f
    add x10, x10, #1
    b 4b
41: stp x9, x10, [x0]
5:  ldrh w9, [x22, #DE_LENGTH]
    add x22, x22, x9
    b 2b
8:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// en_is_lease(p, n) -> 1 if it is the name of one: ".br-db-openers-" at its start, and ".lock" in any case at its end (leaf)
.p2align 2
en_is_lease:
    ADDR x9, en_lease_name
    mov x10, #en_lease_name_len
    mov x11, #en_lock_len
    add x11, x11, x10
    cmp x1, x11
    b.lo 8f
    mov x11, x0
1:  ldrb w12, [x11], #1
    ldrb w13, [x9], #1
    cmp w12, w13
    b.ne 8f
    subs x10, x10, #1
    b.ne 1b
    mov x10, #en_lock_len
    add x11, x0, x1
    sub x11, x11, x10
    ADDR x9, en_lock
2:  ldrb w12, [x11], #1
    ldrb w13, [x9], #1
    sub w14, w12, #'A'
    cmp w14, #26
    b.hs 3f
    add w12, w12, #32
3:  cmp w12, w13
    b.ne 8f
    subs x10, x10, #1
    b.ne 2b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// en_lease(ENGINE *, const STR *made): the first lease in the database's folder, or `made`, which counts as there
//   x19 ENGINE  x20 made  x21 the first so far: STR *  x22 this name  x23 how many are left  x24 the folder's length
.p2align 2
en_lease:
    stp x29, x30, [sp, #-(128 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = VE, [sp, #96] = STR, [sp, #112] = STR of `made`'s name, [sp, #128] = stat
    mov x19, x0
    mov x20, x1
    mov x21, #0
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    ldp x9, x24, [x19, #ENG_DB_P]
1:  cbz x24, 9f                     // a path without a folder has none for Path::parent, either
    sub x24, x24, #1
    ldrb w10, [x9, x24]
    CMP_SEP w10
    b.ne 1b
    mov x0, x9
    cmp x24, #0
    csinc x24, x24, xzr, ne         // "/"
    mov x1, x24
    ADDR x2, en_lock
    mov x3, #0
    add x4, sp, #96
    bl en_with
    ldr x0, [sp, #96]
    add x1, sp, #64
    bl en_names
    tbnz x0, #63, 9f                // `br` finds the lease in that folder, or none
    ldp x22, x23, [sp, #64]
2:  cbz x23, 4f
    ldp x0, x1, [x22]
    bl en_is_lease
    cbz x0, 3f
    cbz x21, 21f
    mov x0, x22
    mov x1, x21
    bl SYM(k_compare)
    tbz x0, #63, 3f
21: mov x21, x22
3:  add x22, x22, #16
    sub x23, x23, #1
    b 2b
4:  cbz x20, 5f
    ldp x9, x10, [x20]              // the one that `br` would have made: is it the first?
    cbz x9, 5f
    add x11, x24, #1
    cmp x24, #1
    csel x11, x11, x24, ne
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [sp, #112]
    cbz x21, 41f
    add x0, sp, #112
    mov x1, x21
    bl SYM(k_compare)
    tbz x0, #63, 5f
41: add x21, sp, #112
5:  cbz x21, 9f
    mov x9, #1
    str x9, [x19, #ENG_HAS_LEASE]
    ldp x0, x1, [sp, #96]
    ldp x2, x3, [x21]
    add x4, x19, #(ENG_LEASE + OL_FILE_P)
    bl en_beside
    mov x9, #1
    str x9, [x19, #(ENG_LEASE + OL_HELD)]
    ldr x0, [x19, #(ENG_LEASE + OL_FILE_P)]
    add x1, sp, #128
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    add x0, sp, #128
    bl en_age
    str x0, [x19, #(ENG_LEASE + OL_AGE_S)]
#ifdef OS_WIN
    mov x9, #0                      // br doesn't ask there
    b 6f
#endif
    ldr x0, [x19, #(ENG_LEASE + OL_FILE_P)]
    mov x1, #O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    mov x9, #0                      // nobody knows
    tbnz x0, #63, 6f
    mov x22, x0
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
    mov x23, x0
    mov x0, x22
    bl SYM(sys_close)
    mov x9, #1
    cbz x23, 6f
    mov x9, #0
    cmn x23, #E_WOULDBLOCK
    b.ne 6f
    mov x9, #2
6:  str x9, [x19, #(ENG_LEASE + OL_HELD)]
    b 9f
7:  cmn x0, #E_ACCES
    b.ne 71f
    str xzr, [x19, #(ENG_LEASE + OL_HELD)]      // only its name can be read: nobody knows
    mov x9, #-1
    str x9, [x19, #(ENG_LEASE + OL_AGE_S)]
    b 9f
71: bl en_new
    str x0, [x19, #(ENG_LEASE + OL_AGE_S)]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(128 + STAT_STRUCT)
    ret

// en_artifacts(ENGINE *, const STR *beads): what lies in .br_recovery, one folder deep, the first 50
//   x19 ENGINE  x20 this name  x21 how many are left  x22 in the folder below: this name  x23 how many are left
.p2align 2
en_artifacts:
    stp x29, x30, [sp, #-(208 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64] = STR .br_recovery, [sp, #80] = VE its names, [sp, #112] = VE paths, [sp, #144] = STR an entry, [sp, #160] = VE its names,
    // [sp, #208] = stat
    mov x19, x0
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    ldp x0, x1, [x1]
    ADDR x2, en_recovery
    mov x3, #en_recovery_len
    add x4, sp, #64
    bl en_beside
    ldr x0, [sp, #64]
    add x1, sp, #80
    bl en_names
    ldp x20, x21, [sp, #80]
1:  cbz x21, 5f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x20]
    add x4, sp, #144
    bl en_beside
    ldr x0, [sp, #144]
    add x1, sp, #208
    bl SYM(sys_stat)
    tbnz x0, #63, 3f
#ifdef OS_MAC
    ldrh w9, [sp, #(208 + STAT_MODE_OFF)]
#else
    ldr w9, [sp, #(208 + STAT_MODE_OFF)]
#endif
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.ne 3f
    stp xzr, xzr, [sp, #160]
    str xzr, [sp, #176]
    ldr x0, [sp, #144]
    add x1, sp, #160
    bl en_names
    cbnz x0, 3f                     // a folder that can't be read is named itself
    ldp x22, x23, [sp, #160]
2:  cbz x23, 4f
    add x0, sp, #112
    mov x1, #16
    bl en_push
    mov x4, x0
    ldp x0, x1, [sp, #144]
    ldp x2, x3, [x22]
    bl en_beside
    add x22, x22, #16
    sub x23, x23, #1
    b 2b
3:  add x0, sp, #112
    mov x1, #16
    bl en_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
4:  add x20, x20, #16
    sub x21, x21, #1
    b 1b
5:  ldp x0, x1, [sp, #112]
    cbz x1, 9f
    mov w2, #SEP                    // a Path is compared name by name: as if the slash came before all other bytes
    mov w3, #0
    bl en_change
    ldp x0, x1, [sp, #112]
    bl SYM(strs_sort)
    ldp x0, x1, [sp, #112]
    mov w2, #0
    mov w3, #SEP
    bl en_change
    ldp x20, x21, [sp, #112]
    cmp x21, #MAX_ARTIFACTS
    b.ls 6f
    mov x9, #1
    str x9, [x19, #ENG_TRUNCATED]
    mov x21, #MAX_ARTIFACTS
6:  mov x0, x20
    add x1, x19, #ENG_RECOVERY
    bl en_file
    add x20, x20, #16
    subs x21, x21, #1
    b.ne 6b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(208 + STAT_STRUCT)
    ret

// en_change(STR *list, count, from, to): in all these texts, one byte for another (leaf)
.p2align 2
en_change:
    cbz x1, 9f
1:  ldp x9, x10, [x0], #16
2:  cbz x10, 3f
    ldrb w11, [x9]
    cmp w11, w2
    csel w11, w3, w11, eq
    strb w11, [x9], #1
    sub x10, x10, #1
    b 2b
3:  subs x1, x1, #1
    b.ne 1b
9:  ret

// en_guarded(path, const stat *db) -> 1 if this file of the engine's is one that the engine opens (validate_secure_lock_file): no link, and open to
// nobody who may not open the database. 0 if there is none, or NOT_MINE
//   x19 path  x20 db
.p2align 2
en_guarded:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = stat
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #8
    bl SYM(sys_readlink)
    tbz x0, #63, 8f
    mov x0, x19
    add x1, sp, #32
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    b.eq 7f
    cbnz x0, 8f
#ifdef OS_MAC
    ldrh w9, [sp, #(32 + STAT_MODE_OFF)]
    ldrh w10, [x20, #STAT_MODE_OFF]
    ldrh w11, [sp, #(32 + STAT_LINKS_OFF)]
#else
    ldr w9, [sp, #(32 + STAT_MODE_OFF)]
    ldr w10, [x20, #STAT_MODE_OFF]
    ldr w11, [sp, #(32 + STAT_LINKS_OFF)]
#endif
    and w12, w9, #S_IFMT
    mov w13, #S_IFREG
    cmp w12, w13
    b.ne 8f
    cmp w11, #1
    b.ne 8f
    ldr w11, [sp, #(32 + STAT_UID_OFF)]
    ldr w12, [x20, #STAT_UID_OFF]
    cmp w11, w12
    b.ne 8f
    and w9, w9, #0x3f
    cbz w9, 6f
    and w10, w10, #0x3f
    orr w11, w9, w10
    cmp w11, w10
    b.ne 8f
    ldr w11, [sp, #(32 + STAT_GID_OFF)]
    ldr w12, [x20, #STAT_GID_OFF]
    cmp w11, w12
    b.ne 8f
6:  mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// en_number(to, x) -> behind the eight bytes, the highest first (leaf)
.p2align 2
en_number:
    mov x9, #64
1:  sub x9, x9, #8
    lsr x10, x1, x9
    strb w10, [x0], #1
    cbnz x9, 1b
    ret

// en_own(db, record[48], STR *use) -> 0 if the engine's record beside this database names this very file, or if there is none, 1 if not, or NOT_MINE.
// `record` is what would have to stand there, `use` where
//   x19 db  x20 record  x21 use  x22 fd
.p2align 2
en_own:
    stp x29, x30, [sp, #-(112 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR, [sp, #64] = what stands there, [sp, #112] = stat of the database
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x0, [x19]
    add x1, sp, #112
    bl SYM(sys_stat)
    cbnz x0, 8f
    ldp x0, x1, [x19]
    ADDR x2, en_gate
    mov x3, #en_gate_len
    add x4, sp, #48
    bl en_with
    ldr x0, [sp, #48]
    add x1, sp, #112
    bl en_guarded
    tbnz x0, #63, 8f
    mov x22, x0
    ldp x0, x1, [x19]
    ADDR x2, en_use
    mov x3, #en_use_len
    mov x4, x21
    bl en_with
    ldr x0, [x21]
    add x1, sp, #112
    bl en_guarded
    tbnz x0, #63, 8f
    cbz x0, 7f                      // without both of them the engine reads without its locks
    cbz x22, 7f
    mov x0, x20                     // the record: its name, a version, the kind, and then the device and the inode
    ADDR x1, en_record
    mov x2, #en_record_len
    bl en_copy
#ifdef OS_WIN
    str xzr, [x20, #32]             // behind the 25 bytes of the file's identity
    ldr x0, [x19]
    add x1, x20, #9
    bl SYM(sys_win_file_id)
    cbnz x0, 8f
#else
#ifdef OS_MAC
    ldr w1, [sp, #112]
    lsl x1, x1, #32                 // i32, made longer with its sign
    asr x1, x1, #32
#else
    ldr x1, [sp, #112]
#endif
    bl en_number
    ldr x1, [sp, #(112 + STAT_INO_OFF)]
    bl en_number
    str xzr, [x0]
    str xzr, [x0, #8]
#endif
    ldr x0, [x21]
    NUMBER w1, (O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x22, x0
    add x1, sp, #64
    mov x2, #48
    mov x3, #0
    bl SYM(sys_pread)
    mov x9, x0
    mov x0, x22
    mov x22, x9
    bl SYM(sys_close)
    cmp x22, #RECORD
    b.hi 8f                         // a ledger of files that took each other's place, or an error
    b.lo 1f
    add x0, sp, #64
    mov x1, x20
    mov x2, #RECORD
    bl SYM(k_equal)
    cbnz x0, 7f
1:
#ifdef OS_MAC
    ldrh w9, [sp, #(112 + STAT_LINKS_OFF)]
#else
    ldr w9, [sp, #(112 + STAT_LINKS_OFF)]
#endif
    cmp w9, #1
    b.ne 8f                         // a database with two names is none for the engine
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(112 + STAT_STRUCT)
    ret

// int64_t engine_is_own(const STR *db): whether the engine's record beside this database names this very file. In a tracker that was copied it names
// the other one, and the engine writes it anew as soon as it opens the database. 1, 0 if engine_own has something to do, or NOT_MINE
FN(engine_is_own)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    // [sp, #16] = record, [sp, #64] = STR
    add x1, sp, #16
    add x2, sp, #64
    bl en_own
    tbnz x0, #63, 9f
    eor x0, x0, #1
9:  ldp x29, x30, [sp], #80
    ret
END(engine_is_own)

// int64_t engine_own(const STR *db): writes that record anew, if it has to be, as the engine does it: with both its locks. 0 or NOT_MINE
//   x19 db  x20 the gate's fd  x21 the record's
FN(engine_own)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = record, [sp, #96] = STR, [sp, #112] = STR of the gate
    mov x19, x0
    mov x20, #-1
    mov x21, #-1
    add x1, sp, #48
    add x2, sp, #96
    bl en_own
    cbz x0, 7f
    tbnz x0, #63, 8f
    ldp x0, x1, [x19]
    ADDR x2, en_gate
    mov x3, #en_gate_len
    add x4, sp, #112
    bl en_with
    ldr x0, [sp, #112]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x20, x0
#ifdef OS_WIN
    mov x1, #F_WRLCK
    mov x2, #-1
    mov x3, #1
    bl SYM(sys_range_lock)
#else
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
#endif
    cbnz x0, 8f
    ldr x0, [sp, #96]
    NUMBER w1, (O_RDWR | O_NOFOLLOW | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x21, x0
#ifdef OS_WIN
    mov x1, #F_WRLCK
    mov x2, #-1
    mov x3, #1
    bl SYM(sys_range_lock)
#else
    mov x1, #(LOCK_EX | LOCK_NB)
    bl SYM(sys_flock)
#endif
    cbnz x0, 8f
    mov x0, x19                     // again, now that nobody else can
    add x1, sp, #48
    add x2, sp, #96
    bl en_own
    cbz x0, 7f
    tbnz x0, #63, 8f
    mov x0, x21
    add x1, sp, #48
    mov x2, #RECORD
    mov x3, #0
    bl SYM(sys_pwrite)              // it was that long at most
    cmp x0, #RECORD
    b.ne 8f
    mov x0, x21
    bl SYM(sys_fsync)
7:  mov x19, #0
    b 9f
8:  mov x19, #NOT_MINE
9:  tbnz x21, #63, 91f              // closing gives the locks back
    mov x0, x21
    bl SYM(sys_close)
91: tbnz x20, #63, 92f
    mov x0, x20
    bl SYM(sys_close)
92: mov x0, x19
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(engine_own)

// void engine_look(const STR *beads, const STR *db, const STR *lease, ENGINE *out, uint64_t own): what is there now. `lease`, or 0: a lease that
// counts as there, since `br` would have made it by then. Its address may be 0 as well. `own` 0: engine_own is still to come, and counts as done
//   x19 beads  x20 db  x21 lease  x22 out  x23 the suffix  x24 own
FN(engine_look)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x24, x4
    mov x9, #0
1:  add x10, x22, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ENG_SIZE
    b.lo 1b
    ldp x9, x10, [x20]
    stp x9, x10, [x22, #ENG_DB_P]
    ADDR x23, en_suffixes
2:  ldrb w3, [x23], #1
    cbz w3, 3f
    mov x2, x23
    add x23, x23, x3
    ldp x0, x1, [x20]
    add x4, sp, #64
    bl en_with
    add x0, sp, #64
    add x1, x22, #ENG_SIDECARS
    bl en_file
    b 2b
3:  cbnz x24, 4f
    bl en_new
    ldp x9, x10, [x22, #ENG_SIDECARS]
    sub x10, x10, #1                // the last one
    mov x11, #EF_SIZE
    mul x10, x10, x11
    add x9, x9, x10
    str x0, [x9, #EF_AGE_S]
    mov x10, #RECORD
    str x10, [x9, #EF_BYTES]
4:  mov x0, x22
    mov x1, x21
    bl en_lease
    mov x0, x22
    mov x1, x19
    bl en_artifacts
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(engine_look)

NOTE_STACK
