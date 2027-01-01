// store.S (arm64): the issues that a command asks for. With --no-db they come from issues.jsonl, read once.
// Beside a database they come from its rows: rows.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

RODATA
st_tmpdir: .asciz "TMPDIR="
st_tmp:    .asciz "/tmp"
st_leftovers:                       // an empty name ends them
    .ascii SEP_S "beads.db-wal\0"
    .ascii SEP_S "beads.db-journal\0"
    .ascii SEP_S "beads.db-shm\0"
    .ascii SEP_S "beads.db-wal-cert\0"
    .ascii SEP_S "beads.db-wal-cert-head\0"
    .ascii SEP_S "beads.db-fsqlite-ns-gate\0"
    .ascii SEP_S "beads.db-fsqlite-ns-use\0"
    .ascii SEP_S ".br_recovery\0"
    .ascii SEP_S ".fsqlite-migration-state\0"
    .byte 0

TEXT

// st_set(x0 = SETUP *): the SET of the file in x0, or 0 for NOT_MINE. The first call reads the file.
st_set:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x20, [x0, #SU_CACHE]
    cbnz x20, 8f
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 1f                  // F_NO_DB
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 05f
    bl SYM(open_refused_disposition)
    cmp x0, #1                      // RF_DISP_REFUSE (mutating command)
    b.ne 05f
    mov x0, x19
    mov x1, #2                      // DMG_NO_DB
    bl SYM(damage_open_failed)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
05: bl st_has_temp
    cbz x0, 8f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 2f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    b 7f
1:  ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 11f
    mov x0, x19
    bl SYM(rows_set)
    mov x20, x0
    cbz x0, 8f
    b 7f
11: ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    mov x0, x19
    bl st_has_leftovers
    cbnz x0, 8f
2:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 8f                     // x20 is 0
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x0
    add x0, sp, #32
    bl SYM(jsonl_read)
    cbz x0, 7f
    mov x0, x19
    add x1, sp, #32
    mov x2, #0
    bl SYM(nodb_refused)
    mov x20, #0
    b 8f
7:  str x20, [x19, #SU_CACHE]
8:  mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// st_has_leftovers(x0 = SETUP *): 1 if files of a database lie in the folder without it, or the locks are odd (S13.7.7), else 0.
// `br` moves them away or stops there. Whatever can be opened counts, and so does every error but "no such file".
st_has_leftovers:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x20, x21, [x0, #SU_DIR]
    add x0, x21, #64
    bl SYM(arena_alloc)
    mov x19, x0
    mov x9, #0
1:  cmp x9, x21                     // the folder
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x19, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x22, st_leftovers
3:  ldrb w10, [x22]
    cbz w10, 7f
    add x11, x19, x21
4:  ldrb w10, [x22], #1             // and the name, with its NUL
    strb w10, [x11], #1
    cbnz w10, 4b
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 3b
    tbnz x0, #63, 6f
    bl SYM(sys_close)
6:  mov x0, #1
    b 8f
7:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// st_has_temp(): 1 if there is a folder for temporary files that can be written, or 0. With --no-db `br` keeps its database there,
// and fails without one (SPEC.md S77.6). A folder that can't be read counts as none, which is only NOT_MINE.
st_has_temp:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, st_tmpdir
    bl SYM(env_find)
    cbz x0, 10f
    ldrb w9, [x0]
    cbnz w9, 1f
10: ADDR x0, st_tmp
1:  NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #32
    bl SYM(sys_fstat)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cbnz x20, 8f
    ldrh w9, [sp, #(32 + STAT_MODE_OFF)]
    and w10, w9, #0300
    cmp w10, #0300
    b.eq 2f
    and w10, w9, #3
    cmp w10, #3
    b.ne 8f
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// int64_t issue_all(SETUP *, SET *out)
FN(issue_all)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    bl st_set
    cbz x0, 1f
    ldp q0, q1, [x0]
    ldp q2, q3, [x0, #32]
    stp q0, q1, [x19]
    stp q2, q3, [x19, #32]
    mov x0, #0
    b 2f
1:  mov x0, #NOT_MINE
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(issue_all)

// st_is_rows(x0 = SETUP *): 1 if the database answers, 0 if the file does. It changes only x9 and x10.
st_is_rows:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ldr w10, [x0, #SU_HAS_DB]
    tst x9, #F_NO_DB
    csel w10, wzr, w10, ne
    cmp w10, #0
    cset w10, ne
    ret

// int64_t issue_said(SETUP *, const SET *, const ASKED *part, uint8_t *marks): 1 in the byte of each issue that has a comment with `part` in
// it, which is in small letters, and that `br` finds by it (saidset.S; it looks for a part with letters outside ASCII in another way). The SET is issue_all's. 0 or NOT_MINE
FN(issue_said)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    bl st_is_rows
    cbz w10, 1f
    bl SYM(rows_said)
    b 9f
1:  mov x20, x2
    mov x21, x3
    str xzr, [sp, #64]              // the hits: {number, the issue's id}, or 0
    ldr x9, [x20, #16]              // ASKED's wide
    cbnz x9, 13f
    stp x1, x3, [sp, #80]
    ldp x9, x10, [x1, #S_ISSUES]
    mov x11, #0
11: cbz x10, 12f
    ldr w12, [x9, #I_NCOMMENTS]
    add x11, x11, x12
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 11b
12: str x11, [sp, #96]
    lsl x0, x11, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    stp x0, x0, [sp, #64]           // the first and the next one
    ldr x1, [sp, #80]
13: ldp x19, x22, [x1, #S_ISSUES]
2:  cbz x22, 6f
    ldr x23, [x19, #I_COMMENTS]
    ldr w24, [x19, #I_NCOMMENTS]
3:  cbz w24, 5f
    ldp x0, x1, [x23, #C_TEXT]
    mov x2, x20
    bl SYM(text_has)
    cbz x0, 31f
    ldr x9, [sp, #64]
    cbz x9, 4f                      // one is enough
    strb w0, [x21]
    ldr x9, [sp, #72]
    ldr x10, [x23, #C_NUMBER]
    add x11, x19, #I_ID
    stp x10, x11, [x9], #16
    str x9, [sp, #72]
31: add x23, x23, #COMMENT_SIZE
    sub w24, w24, #1
    b 3b
4:  strb w0, [x21]
5:  add x19, x19, #ISSUE_SIZE
    add x21, x21, #1
    sub x22, x22, #1
    b 2b
6:  ldp x19, x9, [sp, #64]
    cbz x19, 8f
    sub x20, x9, x19
    lsr x20, x20, #4
    cbz x20, 8f
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl SYM(said_sort)
    mov x19, x0
    mov x0, #4096                   // a database in memory
    bl SYM(said_new)
    mov x21, x0
7:  mov x0, x21
    ldr x1, [x19, #8]
    bl SYM(said_add)
    cbnz x0, 9f
    add x19, x19, #16
    subs x20, x20, #1
    b.ne 7b
    mov x0, x21
    ldp x1, x2, [sp, #80]
    bl SYM(said_prune)
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(issue_said)

// comments_sort(COMMENT *, uint64_t count, int64_t (*compare)(const COMMENT *, const COMMENT *)): by insertion, since they mostly
// come in order
FN(comments_sort)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov w20, w1
    mov x21, x2
    mov x22, #1                     // those before it are in order
1:  cmp x22, x20
    b.hs 5f
    mov x9, #COMMENT_SIZE
    madd x23, x22, x9, x19
2:  cmp x23, x19
    b.ls 4f
    sub x0, x23, #COMMENT_SIZE
    mov x1, x23
    blr x21
    cmp x0, #0
    b.le 4f
    sub x9, x23, #COMMENT_SIZE      // the two change places
    ldp q0, q1, [x9]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x9, #64]
    ldp q16, q17, [x23]
    ldp q18, q19, [x23, #32]
    ldp q20, q21, [x23, #64]
    stp q16, q17, [x9]
    stp q18, q19, [x9, #32]
    stp q20, q21, [x9, #64]
    stp q0, q1, [x23]
    stp q2, q3, [x23, #32]
    stp q4, q5, [x23, #64]
    mov x23, x9
    b 2b
4:  add x22, x22, #1
    b 1b
5:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(comments_sort)

// st_cmp_comment(x0, x1 = COMMENT *): by date, then by number (S6.4)
st_cmp_comment:
    ldr x9, [x0, #C_ORDER]
    ldr x10, [x1, #C_ORDER]
    cmp x9, x10
    b.ne 1f
    ldr w9, [x0, #(C_ORDER + 8)]
    ldr w10, [x1, #(C_ORDER + 8)]
    cmp x9, x10
    b.ne 1f
    ldr x9, [x0, #C_NUMBER]
    ldr x10, [x1, #C_NUMBER]
    cmp x9, x10
1:  cset x0, gt
    csinv x0, x0, xzr, ge
    ret

// int64_t issue_brief(SETUP *, const uint8_t *id, uint64_t n, ISSUE *out): as issue_one, but perhaps without labels, links and comments
FN(issue_brief)
    mov x15, x30
    bl st_is_rows
    mov x30, x15
    cbnz w10, 1f
    b st_one_file
1:
    mov x4, #1
    b SYM(row_one)
END(issue_brief)

// int64_t issue_one(SETUP *, const uint8_t *id, uint64_t n, ISSUE *out): 0, 1 if there is none, or NOT_MINE. Everything of it, and the
// comments in the order in which `br` prints them
FN(issue_one)
    mov x15, x30
    bl st_is_rows
    mov x30, x15
    cbnz w10, 1f
    b st_one_file
1:
    mov x4, #0
    b SYM(row_one)
END(issue_one)

st_one_file:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl st_set
    cbz x0, 3f
    mov x19, x0
    ldr x9, [x19, #S_COUNT]
    cbz x9, 2f
    mov x1, x20
    mov x2, x21
    bl SYM(set_find)
    tbnz x0, #63, 2f
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    mov x10, #0
1:  add x11, x9, x10
    ldp q0, q1, [x11]
    add x11, x22, x10
    stp q0, q1, [x11]
    add x10, x10, #32
    cmp x10, #ISSUE_SIZE
    b.lo 1b
    ldr x0, [x22, #I_COMMENTS]
    ldr w1, [x22, #I_NCOMMENTS]
    ADDR x2, st_cmp_comment
    bl SYM(comments_sort)
    mov x0, #0
    b 4f
2:  mov x0, #1
    b 4f
3:  mov x0, #NOT_MINE
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t issue_dependents(SETUP *, const uint8_t *id, uint64_t n, DEP **out, uint64_t *count)
// The DEPs whose target is the id, in the order of the file. Two passes: count, then copy.
FN(issue_dependents)
    mov x15, x30
    bl st_is_rows
    mov x30, x15
    cbz w10, 1f
    b SYM(row_dependents)
1:  stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    bl st_set
    cbz x0, 9f
    mov x19, x0
    str xzr, [x22]
    str xzr, [x23]
    mov x27, #0                     // where the next one goes: 0 while they are counted
    mov x28, #0                     // how many
1:  ldp x24, x25, [x19, #S_ISSUES]  // the issue, and how many are left
2:  cbz x25, 6f
    ldr x26, [x24, #I_DEPS]
    ldr w9, [x24, #I_NDEPS]
    str x9, [sp, #96]
3:  ldr x9, [sp, #96]
    cbz x9, 5f
    sub x9, x9, #1
    str x9, [sp, #96]
    ldp x0, x9, [x26, #D_TARGET]
    cmp x9, x21
    b.ne 4f
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbz x0, 4f
    add x28, x28, #1
    cbz x27, 4f
    ldp q0, q1, [x26]
    ldp q2, q3, [x26, #32]
    ldp q4, q5, [x26, #64]
    ldp q6, q7, [x26, #96]
    stp q0, q1, [x27], #32
    stp q2, q3, [x27], #32
    stp q4, q5, [x27], #32
    stp q6, q7, [x27], #32
4:  add x26, x26, #DEP_SIZE
    b 3b
5:  add x24, x24, #ISSUE_SIZE
    sub x25, x25, #1
    b 2b
6:  cbnz x27, 7f
    cbz x28, 8f
    lsl x0, x28, #7                 // DEP_SIZE is 128
    bl SYM(arena_alloc)
    str x0, [x22]
    mov x27, x0
    mov x28, #0
    b 1b
7:  str x28, [x23]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(issue_dependents)

NOTE_STACK
