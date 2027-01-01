// elsewhere.S (arm64): a command whose ids all lead to one other tracker (.beads/routes.jsonl, mayor/town.json) does its work there, as if it had been
// given in that folder.
//
// As br does it (cli/commands/update.rs and the others): main opens the line's own tracker, under its locks, and keeps it open. The command groups its ids
// by tracker, takes the other one's .write.lock, opens it with its own settings, and reads, checks, changes and exports it. Only .beads/last-touched is
// written in the line's own folder.
//
// Here the command has come to nothing first: the handlers return NOT_MINE for an id that isn't their tracker's, before they write anything. Then main.S asks
// elsewhere_try. If the own tracker is as br wants it, so that br would leave it as it is, the same handler runs again, and setup.S opens the other
// folder for it.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "hold.h"
#include "db.h"
#include "parts.h"

#define READ_AGAIN -2

// g_elsewhere
#define EL_DIR 0            // const char *: the other tracker's folder, or 0
#define EL_TRIED 8          // 1: this has been asked before
#define EL_PATH 16          // STR: the own last-touched
#define EL_ACTOR 32         // STR: who writes there
#define EL_ID 48            // STR: the id that stands there now
#define EL_WHO 64           // STR: and by whom
#define EL_STATE 80         // what run_state gave, if the own tracker still has something to write, else 0
#define EL_HOLD 88          // HOLD *: its locks, or 0
#define EL_OWN 96           // SETUP *: its rows wait for an export, which comes behind a command that ends well. Else 0
#define EL_GATED 104        // 1: br has turned off import and export for the whole line, since it can't know of the own tracker whether a merge is pending
#define EL_SAID 112         // so much of g_notice is about the own tracker
#define EL_LOCKED 120       // 1: this run has had the other tracker's locks
#define EL_SIZE 128
BSS_SYM(g_elsewhere, EL_SIZE, 3)

RODATA
// The commands that can do this, and which of their words are ids
#define EW_ALL 1            // all
#define EW_FIRST 2          // the first
#define EW_LABELS 4         // all, but for the labels behind them
#define EW_TOUCHED 8        // without a word the one that was touched last
#define EW_CHANGES 16       // br holds the own tracker's locks meanwhile
#define EW_ALONE 64         // br never opens the own tracker's database for it
#define EW_LINK 32          // two issues, or an issue and an external: target, of one project
el_table:
    .byte CMD_UPDATE, EW_ALL | EW_TOUCHED | EW_CHANGES, CMD_CLOSE, EW_ALL | EW_TOUCHED | EW_CHANGES, CMD_REOPEN, EW_ALL | EW_TOUCHED | EW_CHANGES
    .byte CMD_DEFER, EW_ALL | EW_CHANGES, CMD_UNDEFER, EW_ALL | EW_CHANGES, CMD_DELETE, EW_ALL | EW_CHANGES
    .byte CMD_COMMENTS_ADD, EW_FIRST | EW_CHANGES, CMD_COMMENTS, EW_FIRST, CMD_COMMENTS_LIST, EW_FIRST
    .byte CMD_LABEL_ADD, EW_LABELS | EW_CHANGES, CMD_LABEL_REMOVE, EW_LABELS | EW_CHANGES, CMD_LABEL_LIST, EW_FIRST
    .byte CMD_DEP_ADD, EW_ALL | EW_CHANGES | EW_LINK, CMD_DEP_REMOVE, EW_ALL | EW_CHANGES | EW_LINK, CMD_DEP_LIST, EW_FIRST, CMD_DEP_TREE, EW_FIRST
    .byte CMD_GRAPH, EW_FIRST, CMD_LINT, EW_ALL, CMD_AUDIT_LOG, EW_FIRST | EW_ALONE
    .byte 255, 255
TEXT_LIT el_needs_flush, "needs_flush"
TEXT_LIT el_true, "true"
el_env_cache: .asciz "BEADS_CACHE_DIR="
el_depends_on: .asciz "depends_on"
TEXT_LIT el_external, "external:"
TEXT_LIT el_two_1, "issue '"
TEXT_LIT el_two_2, "' and dependency target '"
TEXT_LIT el_two_3, "' resolve to different projects; use an explicit external:... dependency for cross-project links"

TEXT

// uint64_t elsewhere_looks(void): 1 while elsewhere_try asks whether the line can run in another tracker, else 0
FN(elsewhere_looks)
    ADDR x9, SYM(g_elsewhere)
    ldr x10, [x9, #EL_TRIED]
    ldr x9, [x9, #EL_DIR]
    cmp x9, #0
    csel x0, x10, xzr, eq
    ret
END(elsewhere_looks)

// const char *elsewhere_dir(void): the folder of the other tracker that this run is for, or 0
FN(elsewhere_dir)
    ADDR x9, SYM(g_elsewhere)
    ldr x0, [x9, #EL_DIR]
    ret
END(elsewhere_dir)

// uint64_t elsewhere_gated(void): 1 if that run neither imports nor exports
FN(elsewhere_gated)
    ADDR x9, SYM(g_elsewhere)
    ldr x0, [x9, #EL_GATED]
    ret
END(elsewhere_gated)

// uint64_t elsewhere_first(void): for a command (EW_ALONE) whose own tracker br doesn't open where the id leads elsewhere: 1 if it does. All is as before
//   x19 a state  x20 SETUP, and then the answer
FN(elsewhere_first)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(g_elsewhere)
    ldr x10, [x9, #EL_DIR]
    cbnz x10, 8f
    ldr x10, [x9, #EL_TRIED]
    cbnz x10, 8f
    bl SYM(run_state)
    mov x19, x0
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    bl SYM(setup_settings)
    mov x9, x20
    mov x20, #0
    cbnz x0, 1f                     // the command says why
    str x9, [sp, #32]
    bl SYM(setup_dir_shut)
    cbnz x0, 1f
    ldr x0, [sp, #32]
    bl SYM(routes_elsewhere)
    mov x20, x0
1:  mov x0, x19
    bl SYM(run_from)
    mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(elsewhere_first)

// uint64_t elsewhere_unseen(const SETUP *setup): 1 if br never looks at the files of the own tracker: it runs without a database, or takes nothing in, and an id of the line leads to
// another one
//   x19 setup
FN(elsewhere_unseen)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_no_db)
    cbnz x0, 1f
    bl SYM(setup_no_auto_import)
    cbz x0, 9f
1:  ADDR x9, SYM(g_elsewhere)
    ldr x9, [x9, #EL_DIR]
    cbnz x9, 8f
    bl SYM(part_now)
    cbnz x0, 8f
    bl el_how
    tbnz x0, #6, 8f                 // EW_ALONE: this one has read the prefix
    cbnz x0, 2f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW               // with --no-db it has a way of its own
    b.ne 8f
    bl SYM(setup_no_db)
    cbnz x0, 8f
2:  mov x0, x19
    bl SYM(routes_elsewhere)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(elsewhere_unseen)

// uint64_t elsewhere_unopened(const SETUP *setup): 1 if br doesn't make the own tracker's database where there is none: an id of the line leads to another one,
// and nothing is taken in or put out here
//   x19 setup
FN(elsewhere_unopened)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(elsewhere_unseen)
    cbz x0, 9f
    bl el_how
    cbz x0, 9f                      // `show`
    bl el_unopened
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(elsewhere_unopened)

// int64_t elsewhere_locks(const SETUP *setup): br has the other tracker's locks before it opens it, also for a command that only looks there with --no-db.
// 0 if there is nothing to do, or if it got them: they are let go at once. Else the status of its error, or NOT_MINE
//   x19 setup
FN(elsewhere_locks)
    stp x29, x30, [sp, #-(32 + H_SIZE)]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_elsewhere)
    ldr x10, [x9, #EL_DIR]
    cbz x10, 8f
    ldr x10, [x9, #EL_LOCKED]
    cbnz x10, 8f
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_FLAGS]
    tst x10, #F_NO_DB
    b.eq 8f
    mov x10, #1
    str x10, [x9, #EL_LOCKED]
    mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #32
    bl SYM(hold_take)
    cbnz x0, 9f
    add x0, sp, #32
    bl SYM(hold_drop)
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #(32 + H_SIZE)
    ret
END(elsewhere_locks)

// void elsewhere_hush(void): of a merge that is or may be pending br speaks only for the line's own tracker, never for the other one
FN(elsewhere_hush)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR, what is said of the other tracker
    ADDR x19, SYM(g_elsewhere)
    ldr x9, [x19, #EL_DIR]
    cbz x9, 9f
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [x9]
    ldr x12, [x19, #EL_SAID]
    cmp x11, x12
    b.ls 1f
    str x12, [x9, #8]
    add x10, x10, x12
    sub x11, x11, x12
    stp x10, x11, [sp, #32]
    add x0, sp, #32
    bl SYM(part_hush)
    ldp x1, x2, [sp, #32]
    ADDR x0, SYM(g_notice)
    bl SYM(text_more)
1:  ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOTE
    bl SYM(part_hush)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(elsewhere_hush)

// int64_t elsewhere_touched(STR *id, STR *actor): 1 with what the own last-touched says, if this run is for another tracker, else 0
FN(elsewhere_touched)
    ADDR x9, SYM(g_elsewhere)
    ldr x10, [x9, #EL_DIR]
    cbz x10, 8f
    ldp x10, x11, [x9, #EL_ID]
    stp x10, x11, [x0]
    ldp x10, x11, [x9, #EL_WHO]
    stp x10, x11, [x1]
    mov x0, #1
    ret
8:  mov x0, #0
    ret
END(elsewhere_touched)

// int64_t elsewhere_place(STR *path, STR *actor): 1 with the place of the own last-touched and who writes there, if this run is for another tracker, else 0
FN(elsewhere_place)
    ADDR x9, SYM(g_elsewhere)
    ldr x10, [x9, #EL_DIR]
    cbz x10, 8f
    ldp x10, x11, [x9, #EL_PATH]
    stp x10, x11, [x0]
    ldp x10, x11, [x9, #EL_ACTOR]
    stp x10, x11, [x1]
    mov x0, #1
    ret
8:  mov x0, #0
    ret
END(elsewhere_place)

// el_how() -> EW_* of the command, or 0
.p2align 2
el_how:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    ADDR x9, el_table
1:  ldrb w10, [x9], #2
    cmp w10, #255
    b.eq 8f
    cmp x10, x0
    b.ne 1b
    ldrb w0, [x9, #-1]
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// el_row(const DB_ROW *, uint64_t *): the first row is enough
.p2align 2
el_row:
    mov x0, #1
    ret

// el_flush_row(const DB_ROW *, void *) -> 1 at the row needs_flush "true", 0, or NOT_MINE
//   x19 the row
.p2align 2
el_flush_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = DB_VAL
    mov x19, x0
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 7f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    mov x10, #el_needs_flush_len
    cmp x9, x10
    b.ne 8f
    ADDR x1, el_needs_flush
    mov x2, #el_needs_flush_len
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 7f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    mov x10, #el_true_len
    cmp x9, x10
    b.ne 8f
    ADDR x1, el_true
    mov x2, #el_true_len
    bl SYM(k_equal)
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// el_nothing(WRITE_CTX *, void *): the change that changes nothing, for what waits for its export
.p2align 2
el_nothing:
    mov x0, #0
    ret

// el_unopened(uint64_t how) -> 1 if br doesn't open the own tracker's database at all: nothing is taken in there, and nothing put out behind a change
.p2align 2
el_unopened:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_no_auto_import)
    cbz x0, 9f
    tbz x19, #4, 9f                 // EW_CHANGES
    bl SYM(setup_no_auto_flush)
9:  cmp x0, #0
    cset x0, ne
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// el_rests(SETUP *own, uint64_t how) -> 0 if br would leave this tracker as it is, but for an import that is due (then g_pending has it). 1 if a command that
// ends well exports something there, or may. Else NOT_MINE
//   x19 own  x20 how, and then DB *
.p2align 2
el_rests:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, the file with --no-db
    mov x19, x0
    mov x20, x1
    bl SYM(setup_no_db)
    cbnz x0, 7f
    mov x0, x20
    bl el_unopened
    cbnz x0, 6f
    mov x0, x19
    bl SYM(write_makes_db)
    cbnz x0, 8f
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 8f
    mov x0, x19
    bl SYM(hurt_keys)
    cbnz x0, 8f
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbz x9, 11f
    mov x0, x19
    bl SYM(hurt_any)                // what br does with such a tracker meanwhile isn't measured
    cbnz x0, 8f
11:
    tbz x20, #4, 6f                 // EW_CHANGES
    bl SYM(setup_no_auto_flush)
    cbnz x0, 6f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 5f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 8f
    ldr w1, [x20, #DB_ROOT_DIRTY]
    cbz w1, 8f
    mov x0, x20
    ADDR x2, el_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 4f
    ldr w1, [x20, #DB_ROOT_METADATA]
    cbz w1, 8f
    mov x0, x20
    ADDR x2, el_flush_row
    mov x3, #0
    bl SYM(tree_walk)
    cbz x0, 9f
4:  tbnz x0, #63, 8f
5:  mov x0, x19
    bl SYM(hurt_any)
    cbnz x0, 8f
    mov x0, #1
    b 9f
6:  mov x0, #0
    b 9f
7:  ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 6b
    ldr x0, [x19, #SU_JSONL]        // br reads the whole file for itself then, and makes nothing of it
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 8f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x1, x0
    add x0, sp, #32
    bl SYM(jsonl_read)
    cbz x0, 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// el_owes(SETUP *own, uint64_t how) -> for a command that ends with an error: 0 if br leaves the own tracker as it is, or what run_state gives where an import
// is still to be stored there. Else NOT_MINE
.p2align 2
el_owes:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    tbnz x1, #6, 7f                 // EW_ALONE
    bl el_rests
    tbnz x0, #63, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #(CTX_NOTE + 8)]
    cbnz x9, 8f                     // that would come before the error
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 1f
    bl SYM(mend_due)
    cbz x0, 9f
1:  bl SYM(run_state)
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #16
    ret

// el_words(const LINE *line, uint64_t how, STR **ids, uint64_t *count) -> 0 with the ids of the line, or NOT_MINE
//   x19 line  x20 how  x21 ids  x22 count  x23 the words  x24 how many  x25 the texts
.p2align 2
el_words:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80] the id
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr w24, [x19, #L_NWORDS]
    ldr x23, [x19, #L_WORDS]
    cbnz x24, 1f
    tbz x20, #3, 8f                 // EW_TOUCHED
    ADDR x9, SYM(g_elsewhere)
    ldp x9, x10, [x9, #EL_ID]
    cbz x10, 8f
    str x9, [sp, #80]
    add x23, sp, #80
    mov x24, #1
1:  tbz x20, #1, 11f                // EW_FIRST
    mov x24, #1
    b 2f
11: tbz x20, #5, 14f                // EW_LINK
    cmp x24, #2
    b.ne 8f
    ldr x9, [x23, #8]
    ADDR x10, el_external
    mov x11, #0
13: ldrb w12, [x10, x11]
    ldrb w13, [x9, x11]
    cmp w12, w13
    b.ne 2f
    add x11, x11, #1
    cmp x11, #9
    b.lo 13b
    mov x24, #1                     // it names no tracker
    b 2f
14: tbz x20, #2, 2f                 // EW_LABELS
    mov x0, x19
    mov w1, #OPT_LABEL
    bl SYM(line_flag)
    cbnz x0, 2f                     // they have an option of their own
    cmp x24, #2
    b.lo 8f
12: sub x24, x24, #1                // the last is a label, and so is each before it that can't be an id. The first is an id
    cmp x24, #1
    b.ls 2f
    add x9, x23, x24, lsl #3
    ldr x25, [x9, #-8]
    mov x0, x25
    bl SYM(c_length)
    mov x1, x0
    mov x0, x25
    bl SYM(label_id_like)
    cbz x0, 12b
2:  str x24, [x22]
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x25, x0
3:  cbz x24, 7f
    sub x24, x24, #1
    ldr x0, [x23], #8
    str x0, [x25], #8
    bl SYM(c_length)
    str x0, [x25], #8
    b 3b
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// el_two_projects(const STR ids[2]) -> the status of br's error for a link between two projects
//   x19 ids
.p2align 2
el_two_projects:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    stp xzr, xzr, [sp, #32]
    add x0, sp, #32
    ADDR x1, el_two_1
    mov x2, #el_two_1_len
    bl SYM(text_more)
    add x0, sp, #32
    ldp x1, x2, [x19]
    bl SYM(text_more)
    add x0, sp, #32
    ADDR x1, el_two_2
    mov x2, #el_two_2_len
    bl SYM(text_more)
    add x0, sp, #32
    ldp x1, x2, [x19, #16]
    bl SYM(text_more)
    add x0, sp, #32
    ADDR x1, el_two_3
    mov x2, #el_two_3_len
    bl SYM(text_more)
    ADDR x0, el_depends_on
    ldp x1, x2, [sp, #32]
    bl SYM(error_validation)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t elsewhere_try(void): main.S, behind a command that came to nothing. READ_AGAIN if all its ids lead to one other tracker: it has to run once more, and
// that one is its tracker then. The status of br's error if a tracker's locks can't be had. Else NOT_MINE
//   x19 g_elsewhere, and then the other folder  x20 EW_*, or a state  x21 SETUP own  x22 HOLD *, or a status
FN(elsewhere_try)
    stp x29, x30, [sp, #-(144 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #128] LINE  [sp, #64] STR *ids  [sp, #72] how many  [sp, #80] ROUTES *  [sp, #88] ROUTE_GROUP *  [sp, #96] how many  [sp, #104] POLICY *  [sp, #112] rows wait  [sp, #120] a state
    // [sp, #(128 + L_SIZE)] STR, what br says of the own tracker before an EW_ALONE
    ADDR x19, SYM(g_elsewhere)
    ldr x9, [x19, #EL_DIR]
    cbnz x9, 7f
    ldr x9, [x19, #EL_TRIED]
    cbnz x9, 8f
    ADDR x9, SYM(parts_failed)
    ldr x9, [x9]
    cbnz x9, 8f
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 8f
    ADDR x0, el_env_cache
    bl SYM(env_find)
    cbnz x0, 8f
    bl el_how
    mov x20, x0
    cbz x20, 8f
    mov x9, #1
    str x9, [x19, #EL_TRIED]
    mov x0, x19
    mov x1, #EL_SIZE
    bl SYM(run_keep)
    bl SYM(run_over)
    bl SYM(line_cmd_id)
    add x1, sp, #128
    bl SYM(line_command)            // its --no-db counts for everything below
    cbnz x0, 6f
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    tbz x20, #6, 12f                // EW_ALONE: only br's main has looked at the own tracker
    mov x9, #1
    str x9, [x19, #EL_GATED]        // it isn't brought up to date
    bl SYM(part_may_lead)
    mov x0, x21
    bl SYM(setup_open_fault)
    str x0, [sp, #112]
    bl SYM(setup_fell_back)
    cbnz x0, 6f
    mov x0, x21
    bl SYM(setup_file_odd)
    cbnz x0, 6f
    add x0, sp, #(128 + L_SIZE)
    bl SYM(part_gated)
    ldr x9, [sp, #112]
    str x0, [sp, #112]
    cbz x9, 14f
    cbnz x0, 14f
    ldr w9, [x21, #SU_HAS_DB]
    cbnz w9, 6f                     // what br does with that one isn't known
14: bl SYM(read_would_lock)
    str x0, [sp, #120]
    bl SYM(run_over)
    bl SYM(line_cmd_id)
    add x1, sp, #128
    bl SYM(line_command)
    cbnz x0, 6f
    ldr x9, [sp, #112]
    str x9, [x19, #EL_GATED]
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [sp, #(128 + L_SIZE)]
    stp x10, x11, [x9]
    mov x0, x21
    bl SYM(setup_settings)
    cbnz x0, 6f
    ldr x9, [sp, #120]
    cbz x9, 13f
    mov x0, #H_SIZE                 // held until br ends
    bl SYM(arena_alloc)
    mov x2, x0
    mov x0, x21
    mov x1, #HOLD_TWO
    bl SYM(hold_take)
    cmp x0, #0
    b.gt 9f
    b 13f
12: bl SYM(setup_open_fault)
13: cbnz x0, 6f
    mov x0, x21
    add x1, x19, #EL_ID
    add x2, x19, #EL_WHO
    bl SYM(touched_read)
    add x0, sp, #128
    mov x1, x20
    add x2, sp, #64
    add x3, sp, #72
    bl el_words
    cbnz x0, 6f
    tbz x20, #2, 15f                // EW_LABELS: br looks at the labels before it asks where the ids lead
    bl SYM(label_words)
    tbnz x0, #63, 6f
    cbnz x0, 4f
15: str xzr, [sp, #80]
    mov x0, x21
    add x1, sp, #80
    bl SYM(routes_load)
    cbz x0, 16f
    tbz x20, #6, 6f
    tbnz x0, #63, 6f
    b 4f                            // nobody has said that yet
16:
    ldr x0, [sp, #80]
    cbz x0, 61f
    ldr x1, [sp, #64]
    ldr x2, [sp, #72]
    add x3, sp, #88
    add x4, sp, #96
    bl SYM(routes_group_ids)
    cmp x0, #0
    b.lt 6f
    b.gt 4f
    ldr x9, [sp, #96]
    cmp x9, #1
    b.ne 5f
    ldr x9, [sp, #88]
    ldr x10, [x9, #RG_IS_LOCAL]
    cbnz x10, 61f
    ldr x19, [x9, #RG_DIR]
    str xzr, [sp, #112]
    tbnz x20, #6, 11f               // EW_ALONE
    mov x0, x21
    mov x1, x20
    bl el_rests                     // an import takes its locks by itself
    tbnz x0, #63, 6f
    str x0, [sp, #112]
    mov x0, x21
    add x1, sp, #104
    bl SYM(policy_load)
    cbnz x0, 6f
    ldr x9, [sp, #112]
    cbz x9, 11f
    bl SYM(run_state)
    str x0, [sp, #120]
    mov x0, x21
    mov x1, #WRF_TRIAL
    ADDR x2, el_nothing
    mov x3, #0
    bl SYM(write_run)
    cmp x0, #0
    b.lt 6f
    b.gt 9f
    ldr x0, [sp, #120]
    bl SYM(run_from)
11: mov x22, #0
    tbnz x20, #4, 17f               // EW_CHANGES
    tbnz x20, #6, 1f                // EW_ALONE has done it
    bl SYM(setup_no_db)
    cbnz x0, 1f
    mov x0, x20
    bl el_unopened
    cbz x0, 1f
    bl SYM(read_would_lock)         // br has these for the whole line, though it doesn't open what they are for
    cbz x0, 1f
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x0, x21
    mov x1, #HOLD_TWO
    mov x2, x22
    bl SYM(hold_take)
    cbnz x0, 9f
    b 1f
17:
    mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    bl SYM(setup_no_db)
    mov x9, #(HOLD_TWO | HOLD_OPENERS_SH)
    mov x1, #HOLD_NO_DB
    cmp x0, #0
    csel x1, x1, x9, ne
    mov x0, x21
    mov x2, x22
    bl SYM(hold_take)
    cbnz x0, 9f
1:  str x20, [sp, #104]
    ADDR x20, SYM(g_elsewhere)
    str x22, [x20, #EL_HOLD]
    mov x0, x21
    add x1, x20, #EL_PATH
    bl SYM(touched_path)
    mov x0, x21
    add x1, x20, #EL_ACTOR
    bl SYM(touched_actor)
    ADDR x9, SYM(g_ctx)             // what br has said of the own tracker comes first
    ldp x1, x2, [x9, #CTX_NOTE]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ADDR x0, SYM(g_notice)
    bl SYM(text_more)
    ADDR x0, SYM(g_notice)
    ldr x9, [x0, #8]
    str x9, [x20, #EL_SAID]
    mov x1, #16
    bl SYM(run_keep)
    ldr x9, [sp, #104]
    tbnz x9, #6, 3f                 // EW_ALONE
    ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 2f
    ldr x9, [sp, #112]
    cbnz x9, 2f
    ldr x0, [sp, #104]
    bl el_unopened
    cbnz x0, 3f
    bl SYM(mend_due)
    cbz x0, 3f
2:  bl SYM(run_state)
    str x0, [x20, #EL_STATE]
    ldr x9, [sp, #112]
    cmp x9, #0
    csel x9, x21, xzr, ne
    str x9, [x20, #EL_OWN]
3:  str x19, [x20, #EL_DIR]
    mov x0, x20
    mov x1, #EL_SIZE
    bl SYM(run_keep)
    mov x0, #1
    bl SYM(run_fresh)
    mov x0, #READ_AGAIN
    b 9f
4:  mov x22, x0                     // the route leads nowhere: br's own error
    bl SYM(run_state)
    str x0, [sp, #120]
    ADDR x9, SYM(g_ctx)
    stp xzr, xzr, [x9, #CTX_NOTE]
    mov x0, x21
    mov x1, x20
    bl el_owes
    tbnz x0, #63, 6f
    mov x20, x0
    ldr x0, [sp, #120]
    bl SYM(run_from)
    ADDR x9, SYM(g_elsewhere)
    str x20, [x9, #EL_STATE]
    mov x0, x22
    b 9f
5:  tbz x20, #5, 6f                 // EW_LINK: br refuses two projects before it opens anything but the line's own tracker
    mov x0, x21
    mov x1, x20
    bl el_owes
    tbnz x0, #63, 6f
    mov x20, x0
    bl SYM(run_over)
    ADDR x9, SYM(g_elsewhere)
    str x20, [x9, #EL_STATE]
    ldr x0, [sp, #64]
    bl el_two_projects
    b 9f
61: tbnz x20, #6, 6f                // EW_ALONE
    bl SYM(run_over)                // all of them are the own tracker's: main asks refused_why about that one
    mov x0, x21
    bl SYM(refused_of)
    b 62f
6:  bl SYM(run_over)
62: ADDR x9, SYM(g_ctx)             // what it could say isn't br's word yet
    str xzr, [x9, #CTX_FAULT]
    b 8f
7:  ADDR x9, SYM(rt_changed)        // why has it come to nothing there?
    ldr x9, [x9]
    cbnz x9, 8f
    ldr x0, [x19, #EL_DIR]
    bl SYM(part_busy)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(144 + L_SIZE)
    ret
END(elsewhere_try)

// void elsewhere_settle(uint64_t status): main.S, once the command has its answer and the other tracker has all that it gets. What the own one still had to
// write is written now: its import, and behind a command that ended well its export. If that can't be done, it stays due for the next command, and the answer
// is right all the same
//   x19 g_elsewhere, and then the own SETUP for its export, or 0  x20 run_state as it is
FN(elsewhere_settle)
    stp x29, x30, [sp, #-80]!
    // [sp, #32] = CTX_OUT_*, three words  [sp, #64] = STR, what is said meanwhile
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x0
    bl SYM(elsewhere_hush)
    ADDR x19, SYM(g_elsewhere)
    ldr x9, [x19, #EL_STATE]
    cbz x9, 9f
    ldr x10, [x19, #EL_OWN]
    cmp x20, #0
    csel x10, x10, xzr, eq
    str x10, [sp, #56]
    ldr x0, [x19, #EL_HOLD]
    cbz x0, 1f
    bl SYM(hold_drop)
1:  bl SYM(run_state)
    mov x20, x0
    ADDR x9, SYM(g_ctx)             // the answer stands there already: what is written now goes behind it
    ldp x10, x11, [x9, #CTX_OUT_PTR]
    ldr x12, [x9, #CTX_OUT_CAP]
    stp x10, x11, [sp, #32]
    str x12, [sp, #48]
    ldr x0, [x19, #EL_STATE]
    ldr x19, [sp, #56]
    bl SYM(run_from)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [sp, #32]
    ldr x12, [sp, #48]
    stp x10, x11, [x9, #CTX_OUT_PTR]
    str x12, [x9, #CTX_OUT_CAP]
    cbz x19, 3f
    mov x0, x19
    mov x1, #0
    ADDR x2, el_nothing
    mov x3, #0
    bl SYM(write_run)
3:  mov x0, #0
    bl SYM(mend_settle)
    cbnz x0, 2f
    mov x0, #0
    bl SYM(autosync_settle)
    cbnz x0, 2f
    bl SYM(pending_settle)
2:  ADDR x9, SYM(g_ctx)
    ldp x9, x10, [x9, #CTX_NOTE]
    stp x9, x10, [sp, #64]
    mov x0, x20
    bl SYM(run_from)
    ldp x1, x2, [sp, #64]
    cbz x2, 9f
    ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOTE
    bl SYM(text_more)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(elsewhere_settle)

NOTE_STACK
