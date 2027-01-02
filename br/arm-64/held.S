// held.S (arm64): the locks that `br` holds while a command reads (main.rs, startup), and a second run for a command that somebody's commit came into.
// `br` takes its locks first and reads then. Here nothing may be locked before it is sure that there is an answer: so the command reads, main.S
// takes the locks (read_settle), and if the database isn't what it was, the command runs once more, now under them. They stay until the
// program ends, as br's do.
//   Most reads (br's "fast open") hold the lease of those who have the database open, .br-db-openers-*.lock, and never wait for a writer.
//   The others hold .write.lock and .br-db-write-*.lock, too: they wait for a writer, as long as --lock-timeout says, and then end with br's error.
//   A command that isn't a read begins anew as well, as long as it has changed nothing (rt_changed, in rt.S): then all that this program knows is as
// it was before the first run, and no file is open. br holds its locks from the start, so there nobody can come in between.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "hold.h"

#define HE_FLAGS 0         // CTX_FLAGS, CTX_OUT_LEN and CTX_NOTE before the first run
#define HE_OUT 8
#define HE_NOTE 16
#define HE_RUNS 32         // u64: how often it has run again
#define HE_HELD 40         // u64: what HE_HOLD holds, of HOLD_*
#define HE_SETUP 48        // SETUP *: whose database read_watch looks at, or 0
#define HE_DOUBTS 56       // u64: 1 once it has run again only because it had no answer
#define HE_HOLD 64
#define HE_LOOK (HE_HOLD + H_SIZE)
#define HE_NOW (HE_LOOK + LOOK_SIZE)
#define HE_TRACKER (HE_NOW + LOOK_SIZE)    // SETUP *: whose locks hold_take was asked for last
#define HE_SNAP (HE_TRACKER + 8)           // CTX_SNAP as it was when hold_take was called first: the look that the command began with
#define HE_COPY (HE_TRACKER + 16)          // u8 *: what the program knew before the first run (rt_state)
#define HE_STATE (HE_TRACKER + 24)         // u8 *, u64: where that belongs, and its length
#define HE_SIZE (HE_TRACKER + 48)

#define RUNS_MOST 20
#define READ_AGAIN -2

// How a command opens the database
#define HE_FAST 1          // with the lease only
#define HE_ACTIVITY 2      // so with --no-activity, or with both --no-auto-import and --no-auto-flush
#define HE_LOCKED 3        // never so
#define HE_WORDS 4         // so without words, or with both --no-auto-import and --no-auto-flush
#define HE_LABEL_LIST 5    // so without words, and never with one
#define HE_ORPHANS 6       // so with both --no-auto-import and --no-auto-flush, but not with --fix

RODATA
he_env: .asciz "BR_DISABLE_READ_ONLY_FAST_OPEN="
he_yes: .asciz "yes"
he_true: .asciz "true"
he_on: .asciz "on"
TEXT_LIT he_lock, SEP_S ".write.lock"
he_table:
    .byte CMD_LIST, HE_FAST, CMD_SEARCH, HE_FAST, CMD_SHOW, HE_FAST, CMD_READY, HE_FAST, CMD_BLOCKED, HE_FAST, CMD_COUNT, HE_FAST
    .byte CMD_STALE, HE_FAST, CMD_COMMENTS, HE_FAST, CMD_COMMENTS_LIST, HE_FAST, CMD_DEP_LIST, HE_FAST, CMD_DEP_TREE, HE_FAST
    .byte CMD_DEP_CYCLES, HE_FAST, CMD_STATS, HE_ACTIVITY, CMD_STATUS, HE_ACTIVITY, CMD_WHERE, HE_LOCKED, CMD_INFO, HE_LOCKED
    .byte CMD_CHANGELOG, HE_FAST
    .byte CMD_AUDIT_LOG, HE_LOCKED, CMD_AUDIT_SUMMARY, HE_LOCKED, CMD_LINT, HE_WORDS
    .byte CMD_COORDINATION, HE_FAST, CMD_COORDINATION_STATUS, HE_FAST, CMD_SCHEDULER, HE_FAST
    .byte CMD_EPIC_STATUS, HE_FAST, CMD_LABEL_LIST_ALL, HE_FAST, CMD_LABEL_LIST, HE_LABEL_LIST
    .byte CMD_QUERY_LIST, HE_FAST, CMD_QUERY_RUN, HE_FAST
    .byte CMD_CONFIG_LIST, HE_LOCKED, CMD_CONFIG_GET, HE_LOCKED, CMD_GATE_LIST, HE_LOCKED, CMD_GRAPH, HE_FAST
    .byte CMD_CAPACITY_EXEMPTIONS, HE_LOCKED
    .byte CMD_ORPHANS, HE_ORPHANS, 0xff

BSS_SYM(g_held, HE_SIZE, 4)
// 1: a write came to a hurt page, and heal_startup makes the database anew of issues.jsonl when the command runs once more; 3: that, if nothing of the old
// one has to come along; 4: heal_startup has seen it
BSS_SYM(g_hurt_anew, 8, 3)
BSS_SYM(g_read_unlocked, 8, 3)      // 1: br has warned that it can't look for a pending merge. It goes on without a lock then
BSS_SYM(clock_given, 8, 3)          // not 0 with --now (line.S): then the time stands still

TEXT

// he_how() -> HE_* of the command, or 0 if it isn't one of these (leaf but for line_cmd_id)
.p2align 2
he_how:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x9, he_table
1:  ldrb w10, [x9], #2
    cmp w10, #0xff
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    ldrb w0, [x9, #-1]
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// he_is_fast() -> 1 if this command opens the database with the lease only
//   x19 HE_*
.p2align 2
he_is_fast:
    stp x29, x30, [sp, #-(48 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    // [sp, #48] = LINE
    bl he_how
    mov x19, x0
    cmp x19, #HE_LOCKED
    b.eq 7f
    bl SYM(part_is_abroad)
    cbnz x0, 7f
    ADDR x0, he_env
    bl SYM(env_find)
    cbz x0, 2f
    str x0, [sp, #32]
    bl SYM(c_length)
    str x0, [sp, #40]
    add x0, sp, #32
    bl SYM(text_trim)
    add x0, sp, #32
    add x1, sp, #32
    bl SYM(text_lower)
    ldp x9, x1, [sp, #32]
    cmp x1, #1
    b.ne 1f
    ldrb w9, [x9]
    cmp w9, #'1'
    b.eq 7f
1:  ldp x0, x1, [sp, #32]
    ADDR x2, he_yes
    bl SYM(text_is)
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    ADDR x2, he_true
    bl SYM(text_is)
    cbnz x0, 7f
    ldp x0, x1, [sp, #32]
    ADDR x2, he_on
    bl SYM(text_is)
    cbnz x0, 7f
2:  cmp x19, #HE_FAST
    b.eq 8f
    cmp x19, #HE_LABEL_LIST
    b.ne 25f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, #CMD_LABEL_LIST
    add x1, sp, #48
    bl SYM(line_command)
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_FLAGS]
    cbnz x0, 7f
    ldr w9, [sp, #(48 + L_NWORDS)]
    cbz w9, 8f
    b 7f
25: mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbz x0, 3f
    mov w0, #OPT_NO_AUTO_FLUSH
    bl SYM(line_global)
    cbz x0, 3f
    cmp x19, #HE_ORPHANS
    b.ne 8f
    mov x0, #CMD_ORPHANS
    add x1, sp, #48
    bl SYM(line_command)
    cbnz x0, 7f
    add x0, sp, #48
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    cbnz x0, 7f
    b 8f
3:  cmp x19, #HE_ORPHANS
    b.eq 7f
    bl SYM(line_cmd_id)
    add x1, sp, #48
    bl SYM(line_command)
    cbnz x0, 7f
    cmp x19, #HE_WORDS
    b.ne 4f
    ldr w9, [sp, #(48 + L_NWORDS)]
    cbz w9, 8f
    b 7f
4:  add x0, sp, #48
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cbnz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + L_SIZE)
    ret

// he_moved() -> 1 if the database isn't what it was before the first read
//   x19 HELD
.p2align 2
he_moved:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x19, SYM(g_held)
    ldr x0, [x19, #HE_SETUP]
    cbz x0, 1f
    add x1, x19, #HE_NOW
    bl SYM(store_look)
    add x0, x19, #HE_LOOK
    add x1, x19, #HE_NOW
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    cbz x0, 7f
1:  bl SYM(store_unchanged)
    cbnz x0, 7f
    mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// he_copy(to, from, n) (leaf)
.p2align 2
he_copy:
    cmp x2, #8
    b.lo 2f
1:  ldr x9, [x1], #8
    str x9, [x0], #8
    sub x2, x2, #8
    cmp x2, #8
    b.hs 1b
2:  cbz x2, 9f
    ldrb w9, [x1], #1
    strb w9, [x0], #1
    sub x2, x2, #1
    b 2b
9:  ret

// he_place(x0 = the address of a BSS_SYM) -> where the copy has it (leaf)
.p2align 2
he_place:
    ADDR x9, SYM(g_held)
    ldr x10, [x9, #HE_STATE]
    ldr x11, [x9, #HE_COPY]
    sub x0, x0, x10
    add x0, x0, x11
    ret

// void run_keep(void *place, uint64_t n): what stands in this BSS_SYM now outlasts another run of the command, too. For what can be had only once,
// as what was typed. n is a multiple of 8
FN(run_keep)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_held)
    ldr x9, [x9, #HE_COPY]
    cbz x9, 9f
    bl he_place
    mov x1, x19
    mov x2, x20
    bl he_copy
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(run_keep)

// he_anew() -> 1, and everything is as it was before the first run; or 0 if it has run often enough
.p2align 2
he_anew:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_held)
    ldr x10, [x9, #HE_RUNS]
    cmp x10, #RUNS_MOST
    b.hs 8f
    add x10, x10, #1
    str x10, [x9, #HE_RUNS]
    bl he_back
    bl SYM(clock_anew)
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// int64_t run_anew(void): READ_AGAIN, and everything is as it was before the first run, with no lock held; or NOT_MINE if it has run often enough
FN(run_anew)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl he_close_all
    bl he_anew
    mov x9, #NOT_MINE
    cmp x0, #0
    mov x0, #READ_AGAIN
    csel x0, x9, x0, eq
    ldp x29, x30, [sp], #16
    ret
END(run_anew)

// he_back(): everything is as it was before the first run, but for what this module knows, what is taken of the arena, and which files are open
.p2align 2
he_back:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_held)
    str xzr, [x9, #HE_SETUP]
    str xzr, [x9, #HE_TRACKER]
    str xzr, [x9, #HE_SNAP]
    ADDR x0, SYM(g_held)            // what stays goes into the copy: this,
    bl he_place
    ADDR x1, SYM(g_held)
    mov x2, #HE_SIZE
    bl he_copy
    ADDR x0, SYM(g_ctx)             // what is taken of the arena,
    bl he_place
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_ARENA_CUR]
    str x10, [x0, #CTX_ARENA_CUR]
    ADDR x0, SYM(rt_files)          // and which files are open
    bl he_place
    ADDR x9, SYM(rt_files)
    ldr x10, [x9]
    str x10, [x0]
    ADDR x9, SYM(g_held)
    ldr x1, [x9, #HE_COPY]
    ldr x0, [x9, #HE_STATE]
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    ldp x29, x30, [sp], #16
    ret

// he_close_all(): no file is open any more, and so no lock is held
//   x19 the bits  x20 the file
.p2align 2
he_close_all:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(rt_files)
    ldr x19, [x9]
    mov x20, #0
1:  cbz x19, 9f
    tbz x19, #0, 2f
    mov x0, x20
    bl SYM(sys_close)
2:  lsr x19, x19, #1
    add x20, x20, #1
    b 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// SETUP *open_tracker(void): the tracker whose database is open, for a read or under a write's locks, or 0
FN(open_tracker)
    ADDR x9, SYM(g_ctx)
    ldr x0, [x9, #CTX_SNAP]
    cbz x0, 1f
    ldr x0, [x0]                    // rows.S: SN_SETUP is the first word
    b 2f
1:  ADDR x9, SYM(g_held)
    ldr x0, [x9, #HE_TRACKER]
    cbz x0, 3f
2:  ldr x9, [x0, #SU_OPENED]
    cmp x9, #0
    csel x0, x0, xzr, ne
3:  ret
END(open_tracker)

// void clock_anew(void): the time of this command is now. br holds its lock before it looks at anything, so all that it writes down has a time
// behind the wait, and behind what others wrote meanwhile
FN(clock_anew)
    ADDR x9, SYM(clock_given)
    ldr x9, [x9]
    cbnz x9, 1f
    ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOW_SEC
    b SYM(sys_clock)
1:  ret
END(clock_anew)

// void read_begin(void): main.S, before the command runs
FN(read_begin)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ADDR x10, SYM(g_held)
    ldr x11, [x9, #CTX_FLAGS]
    ldr x12, [x9, #CTX_OUT_LEN]
    stp x11, x12, [x10, #HE_FLAGS]
    ldp x11, x12, [x9, #CTX_NOTE]
    stp x11, x12, [x10, #HE_NOTE]
    add x0, x10, #HE_STATE
    bl SYM(rt_state)
    ADDR x9, SYM(g_held)
    ldr x0, [x9, #(HE_STATE + 8)]
    bl SYM(arena_alloc)
    ADDR x9, SYM(g_held)
    str x0, [x9, #HE_COPY]
    ldr x1, [x9, #HE_STATE]
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    ldp x29, x30, [sp], #16
    ret
END(read_begin)

// void changes_done(void): what this command has changed so far is whole in itself, as an old database that was rebuilt, so it may begin anew after it.
// What g_notice says of it stays
FN(changes_done)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(rt_changed)
    str xzr, [x9]
    ADDR x0, SYM(g_notice)
    bl he_place
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    ldp x29, x30, [sp], #16
    ret
END(changes_done)

// void read_watch(SETUP *setup): a command that reads the database without rows_open says so here, before its first read, also if there is none
FN(read_watch)
    ADDR x9, SYM(g_held)
    str x0, [x9, #HE_SETUP]
    add x1, x9, #HE_LOOK
    b SYM(store_look)
END(read_watch)

// he_setup() -> SETUP *: the tracker whose database this command has read, or 0
.p2align 2
he_setup:
    ADDR x9, SYM(g_held)
    ldr x0, [x9, #HE_SETUP]
    cbnz x0, 1f
    ADDR x9, SYM(g_ctx)
    ldr x0, [x9, #CTX_SNAP]
    cbz x0, 1f                      // no database, or --no-db
    ldr x0, [x0]                    // rows.S: SN_SETUP is the first word
1:  ret

// he_writer(SETUP *) -> 1 if somebody holds .write.lock now. Nothing is made for that, and nothing stays locked
//   x19 SETUP, and then the fd  x20 the answer
.p2align 2
he_writer:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #(SU_DIR + 8)]
    add x0, x0, #(he_lock_len + 1)
    bl SYM(arena_alloc)
    ldp x1, x2, [x19, #SU_DIR]
    mov x3, x0
1:  cbz x2, 2f
    ldrb w9, [x1], #1
    strb w9, [x3], #1
    sub x2, x2, #1
    b 1b
2:  ADDR x1, he_lock
    mov x2, #he_lock_len
3:  ldrb w9, [x1], #1
    strb w9, [x3], #1
    subs x2, x2, #1
    b.ne 3b
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    mov x1, #(LOCK_SH | LOCK_NB)
    bl SYM(sys_flock)
    cmp x0, #0
    cset x20, ne
    mov x0, x19
    bl SYM(sys_close)
    mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// he_error() -> x0 as it was: br's error is all that there is to say
.p2align 2
he_error:
    ADDR x9, SYM(note_first)
    str xzr, [x9]
    ADDR x9, SYM(g_held)
    str xzr, [x9, #HE_SETUP]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    str xzr, [x9, #CTX_FAULT]
    ret

// he_unread(x0 = the status of br's error for a lock that can't be had, or NOT_MINE; x1 = SETUP *) -> x0 as it was, or NOT_MINE. br has looked for a pending merge
// before it waits: if the line's own beads.db can't be read, it has said so
//   x19 the status  x20 SETUP
.p2align 2
he_unread:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: STR
    mov x19, x0
    mov x20, x1
    cmp x0, #0
    b.le 9f
    bl SYM(part_is_abroad)
    cbnz x0, 9f
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 9f                         // one that changes something looks behind the lock, and a few never look
    mov x0, x20
    add x1, sp, #32
    bl SYM(file_db_unreadable)
    cbz x0, 9f
    mov x0, x20
    mov x1, #(1 | 8)                // REFUSE_KIND_CONFLICT | REFUSE_WARN_ONLY
    add x2, sp, #32
    bl SYM(open_refused)
    cbz x0, 9f
    mov x19, #NOT_MINE
9:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t command_again(void): for a command that ends with NOT_MINE. READ_AGAIN if somebody else's commit may be the reason, and it has changed nothing
// so far: then it has to run once more. Else NOT_MINE, or the status of br's error where a writer goes on for longer than --lock-timeout
//   x19 HELD  x20 SETUP
FN(command_again)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(g_commit_moved)    // he_moved sees that, too
    str xzr, [x9]
    ADDR x9, SYM(g_commit_busy)
    ldr x9, [x9]
    cbz x9, 0f
    cmp x9, #2
    b.ne 8f
    bl SYM(error_busy)              // `br` doesn't get as far as the command
    bl he_error
    b 9f
0:  ADDR x19, SYM(g_held)
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    ldr x9, [x19, #HE_SNAP]         // it has let go of its look, or taken another one, once it had the locks
    cbz x9, 1f
    ADDR x10, SYM(g_ctx)
    str x9, [x10, #CTX_SNAP]
1:  bl he_setup
    mov x20, x0
    cbnz x20, 2f
    ldr x20, [x19, #HE_TRACKER]
    cbz x20, 8f                     // it has nothing to do with a tracker
2:  ldr x9, [x19, #HE_HELD]
    cbz x9, 3f
    str xzr, [x19, #HE_HELD]
    add x0, x19, #HE_HOLD
    bl SYM(hold_drop)
3:  bl he_close_all
    bl he_moved
    cbnz x0, 6f
    mov x0, x20
    bl he_writer
    cbz x0, 5f
    mov x0, #HOLD_TWO
    mov x1, x20
    bl he_take
    cbz x0, 6f
    bl he_error
    mov x1, x20
    bl he_unread
    b 9f
5:  ldr x9, [x19, #HE_DOUBTS]
    cbnz x9, 8f
    mov x9, #1
    str x9, [x19, #HE_DOUBTS]
6:  bl he_anew
    cbz x0, 8f
    mov x0, #READ_AGAIN
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(command_again)

// int64_t read_again(int64_t status): main.S, behind the command, with what it returned. READ_AGAIN if somebody's commit came into it:
// then an error or a NOT_MINE of this run counts for nothing. Else what the command returned, or the status of br's error in its place.
//   A read without an answer may have come between a writer's commit and its new issues.jsonl: the two don't belong together then. `br` waits for
// the writer there, with the writer's locks, and looks again.
//   x19 the status  x20 HELD  x21 SETUP
FN(read_again)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x20, SYM(g_held)
    ADDR x9, SYM(g_commit_moved)    // somebody without our locks has written since this one read, so it has written nothing
    ldr x10, [x9]
    cbz x10, 14f
    str xzr, [x9]
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    ldr x9, [x20, #HE_HELD]
    cbz x9, 13f
    str xzr, [x20, #HE_HELD]
    add x0, x20, #HE_HOLD
    bl SYM(hold_drop)
    b 13f
14: cmn x19, #1
    b.ne 1f
    bl he_setup
    mov x21, x0
    bl SYM(hurt_touched)
    cbz x0, 1f
    cmp x0, #2
    b.ne 13f
    ldr x9, [x20, #HE_HELD]
    tst x9, #HOLD_WRITE
    b.ne 12f
    bl SYM(elsewhere_dir)           // that has the other tracker's locks
    cbnz x0, 12f
    mov x0, #HOLD_TWO
    mov x1, x21
    bl he_take
    cbz x0, 12f
    bl he_error
    b 9f
12: mov x0, x21
    bl SYM(hurt_seen)
    cbnz x0, 13f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    b 1f
13: bl he_close_all
    bl he_anew
    cbz x0, 8f
    mov x0, #READ_AGAIN
    b 9f
1:  bl he_how
    cbz x0, 7f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 7f                     // it has read what an import made, in memory: pending_settle looks after that
    bl he_moved
    cbnz x0, 6f
    cmn x19, #1
    b.ne 8f
    bl he_setup
    cbz x0, 71f                     // an import before it came to nothing, perhaps
    mov x21, x0
    ldr x9, [x20, #HE_HELD]
    tst x9, #HOLD_WRITE
    b.ne 8f                         // nobody can have written meanwhile
    mov x0, x21
    bl he_writer
    cbz x0, 5f
    mov x0, #HOLD_TWO
    mov x1, x21
    bl he_take
    cbz x0, 6f
    bl he_error
    mov x1, x21
    bl he_unread
    b 9f
5:  ldr x9, [x20, #HE_DOUBTS]
    cbnz x9, 8f
    mov x9, #1
    str x9, [x20, #HE_DOUBTS]
6:  bl he_anew
    cbz x0, 8f
    mov x0, #READ_AGAIN
    b 9f
7:  cmn x19, #1
    b.eq 71f
    bl SYM(store_unchanged)
    cbz x0, 8f
71: bl SYM(command_again)
    b 9f
8:  mov x0, x19
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(read_again)

// he_take(kind, SETUP *) -> 0 and these locks are held, too; or what hold_take returned: NOT_MINE, or the status of br's error, which is put out
// in the place of the answer. Then nothing is held
//   x19 HELD  x20 how long the answer is  x21, x22 the note  x23 the kind
.p2align 2
he_take:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x1, [sp, #48]
    // [sp, #64]: STR
    ADDR x19, SYM(g_held)
    mov x23, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    ldp x21, x22, [x9, #CTX_NOTE]
    ldr x10, [x19, #HE_OUT]
    str x10, [x9, #CTX_OUT_LEN]
    ldp x10, x11, [x19, #HE_NOTE]
    stp x10, x11, [x9, #CTX_NOTE]
    cbnz x11, 2f
    ldr x9, [x9, #CTX_FAULT]        // what this run says of a pending merge br has said before it waits
    cbz x9, 2f
    ldp x10, x11, [x9, #FT_NOTE]
    stp x10, x11, [sp, #64]
    add x0, sp, #64
    bl SYM(part_gate_lines)
    ldp x10, x11, [sp, #64]
    ADDR x9, SYM(g_ctx)
    stp x10, x11, [x9, #CTX_NOTE]
2:  ldr x0, [sp, #56]
    ldr x9, [x19, #HE_HELD]
    str xzr, [x19, #HE_HELD]        // or hold_take lets go of them
    orr x23, x23, x9
    mov x1, x23
    cbz x9, 1f
    orr x1, x1, #HOLD_ADD
1:  add x2, x19, #HE_HOLD
    bl SYM(hold_take)
    cbnz x0, 3f
    str x23, [x19, #HE_HELD]
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_OUT_LEN]
    stp x21, x22, [x9, #CTX_NOTE]
    b 9f
3:  tbnz x0, #63, 9f
    mov x20, x0
    ldr x0, [sp, #56]
    bl SYM(file_lease_left)
    mov x0, x20
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// he_lack(kind, SETUP *): he_take, if these aren't held yet
.p2align 2
he_lack:
    ADDR x9, SYM(g_held)
    ldr x9, [x9, #HE_HELD]
    and x9, x9, x0
    cmp x9, x0
    b.ne he_take
    mov x0, #0
    ret

// uint64_t read_would_lock(void): 1 if br holds the line's own .write.lock from the start on for this reading command, else 0. For one that reads another
// tracker, once the own one has been opened to look
FN(read_would_lock)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl he_how
    cbz x0, 8f
    bl SYM(setup_no_db)
    cbnz x0, 8f
    bl he_is_fast
    cbnz x0, 8f
    ADDR x9, SYM(g_read_unlocked)
    ldr x9, [x9]
    cmp x9, #0
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(read_would_lock)

// int64_t read_settle(int64_t status): main.S, once a read has its answer: br's locks. -> the status; or that of br's error, which is put out in the
// place of the answer, if a lock can't be had; READ_AGAIN if the command has to run once more; or NOT_MINE
//   x20 the status  x21 SETUP
FN(read_settle)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    mov x20, x0
    bl he_how
    cbz x0, 8f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 8f
    bl he_setup
    cbz x0, 8f
    mov x21, x0
    bl SYM(setup_no_db)
    cbnz x0, 8f
    bl he_is_fast
    cbnz x0, 2f
    ADDR x9, SYM(g_read_unlocked)
    ldr x9, [x9]
    cbnz x9, 8f
    ADDR x9, SYM(g_heal_warned)
    ldr x9, [x9]
    cbnz x9, 2f
    mov x0, #HOLD_TWO
    mov x1, x21
    bl he_lack
    cbz x0, 2f
    cmn x0, #1
    b.eq 9f
    bl he_error
    b 9f
2:  ldr w9, [x21, #SU_HAS_DB]
    cbz w9, 4f
    mov x0, #HOLD_OPENERS_SH
    mov x1, x21
    bl he_lack
    cbnz x0, 6f                     // `br` warns, and goes on without its database, or ends with an error of the engine
4:  bl he_moved
    cbz x0, 8f
    bl he_anew
    cbz x0, 6f
    mov x0, #READ_AGAIN
    b 9f
6:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, x20
9:  ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(read_settle)

// void read_release(SETUP *setup): lets go of what read_settle took. hold_take does this first: what comes now has locks of its own, for this tracker
FN(read_release)
    ADDR x9, SYM(g_held)
    str x0, [x9, #HE_TRACKER]
    ldr x10, [x9, #HE_SNAP]
    cbnz x10, 2f
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_SNAP]
    str x10, [x9, #HE_SNAP]
2:
    ldr x10, [x9, #HE_HELD]
    cbz x10, 1f
    str xzr, [x9, #HE_HELD]
    add x0, x9, #HE_HOLD
    b SYM(hold_drop)
1:  ret
END(read_release)

// uint64_t read_has_write_lock(void): non-zero if g_held currently holds HOLD_WRITE (across he_anew retries).
FN(read_has_write_lock)
    ADDR x9, SYM(g_held)
    ldr x0, [x9, #HE_HELD]
    and x0, x0, #HOLD_WRITE
    ret
END(read_has_write_lock)

// A command that runs once for each tracker (parts.S) puts away what it knows, and takes it up again.
BSS_SYM(g_first, 8, 3)              // u8 *: how everything was before the command's first run, or 0 before run_fresh

TEXT

// uint8_t *run_state(void): a copy of all that this program knows now, but for the arena
FN(run_state)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_held)
    ldr x0, [x9, #(HE_STATE + 8)]
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x9, SYM(g_held)
    ldr x1, [x9, #HE_STATE]
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    mov x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(run_state)

// void run_from(const uint8_t *state): what run_state gave is true again. What was taken of the arena since then stays, and so do x25 to x28: on x86-64
// they lie in this memory
//   x19 state  x20 CTX_ARENA_CUR  x21 rt_changed
FN(run_from)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_ARENA_CUR]
    ADDR x9, SYM(rt_changed)
    ldr x21, [x9]
    ADDR x9, SYM(g_held)
    ldr x0, [x9, #HE_STATE]
    ldr x2, [x9, #(HE_STATE + 8)]
    mov x1, x19
    bl he_copy
    ADDR x9, SYM(g_ctx)
    str x20, [x9, #CTX_ARENA_CUR]
    ADDR x9, SYM(rt_changed)
    ldr x10, [x9]
    orr x10, x10, x21
    str x10, [x9]
    ldp x27, x28, [sp, #64]
    ldp x25, x26, [sp, #48]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(run_from)

// void run_over(void): everything is as it was before this run of the command, for one that had to look first what it is about. How often it has run, the
// locks that it has, the open files, the time and rt_changed stay
FN(run_over)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x25, x26, [sp, #16]
    stp x27, x28, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    stp x10, x11, [sp, #48]
    ADDR x9, SYM(rt_changed)
    ldr x10, [x9]
    str x10, [sp, #64]
    bl he_back
    ADDR x9, SYM(rt_changed)
    ldr x10, [sp, #64]
    str x10, [x9]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [sp, #48]
    stp x10, x11, [x9, #CTX_NOW_SEC]
    ldp x27, x28, [sp, #32]
    ldp x25, x26, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(run_over)

// void run_fresh(uint64_t elsewhere): everything is as it was before the command's first run. The files that are open belong to the runs before:
// this one doesn't close them. elsewhere: it is for another tracker, so the locks that this program holds aren't that one's
//   x19 the copy that this run gets  x20 elsewhere
FN(run_fresh)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x25, x26, [sp, #32]
    stp x27, x28, [sp, #48]
    mov x20, x0
    ADDR x9, SYM(g_first)
    ldr x9, [x9]
    cbnz x9, 1f
    ADDR x9, SYM(g_held)            // the first time: the copy that read_begin made, with the locks of now
    ldr x0, [x9, #(HE_STATE + 8)]
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x9, SYM(g_held)
    ldr x1, [x9, #HE_COPY]
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    ADDR x9, SYM(g_held)
    str x19, [x9, #HE_COPY]
    ADDR x0, SYM(g_held)
    bl he_place
    ADDR x1, SYM(g_held)
    mov x2, #HE_SIZE
    bl he_copy
    ADDR x9, SYM(g_first)
    str x19, [x9]
1:  ADDR x9, SYM(g_held)
    ldr x0, [x9, #(HE_STATE + 8)]
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x9, SYM(g_first)
    ldr x1, [x9]
    ADDR x9, SYM(g_held)
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    ADDR x9, SYM(g_held)
    str x19, [x9, #HE_COPY]
    ADDR x0, SYM(g_held)
    bl he_place
    str x19, [x0, #HE_COPY]
    str xzr, [x0, #HE_RUNS]
    str xzr, [x0, #HE_SETUP]
    str xzr, [x0, #HE_DOUBTS]
    str xzr, [x0, #HE_TRACKER]
    str xzr, [x0, #HE_SNAP]
    cbz x20, 2f
    str xzr, [x0, #HE_HELD]
2:  ADDR x0, SYM(g_first)
    bl he_place
    ADDR x9, SYM(g_first)
    ldr x9, [x9]
    str x9, [x0]
    ADDR x0, SYM(rt_files)
    bl he_place
    str xzr, [x0]
    ADDR x0, SYM(rt_changed)
    bl he_place
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    str x9, [x0]
    ADDR x0, SYM(g_ctx)
    bl he_place
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ARENA_CUR]
    str x9, [x0, #CTX_ARENA_CUR]
    ADDR x9, SYM(g_held)
    mov x1, x19
    ldr x0, [x9, #HE_STATE]
    ldr x2, [x9, #(HE_STATE + 8)]
    bl he_copy
    ldp x27, x28, [sp, #48]
    ldp x25, x26, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(run_fresh)
