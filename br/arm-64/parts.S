// parts.S (arm64): a command whose ids lead to other trackers (.beads/routes.jsonl and mayor/town.json). It runs once for each tracker, every time
// as if it were the whole program, and leaves the answers here. Nobody has been locked out and nothing is written until the last run has its
// answer: only then the parts are settled, in br's order, and the answers become one, in the order in which the ids were asked for.
//
// As br does it (cli/commands/show.rs, execute_routed): the ids are grouped by tracker, in the order of their first ids. The first error is all that is said,
// and later trackers aren't looked at. A tracker that isn't the line's own is opened under its .write.lock, never read-only.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "hold.h"
#include "parts.h"

#define PARTS_RUNS 20

BSS_SYM(g_part, 24, 3)              // PART *: the one that runs now, or 0. u64: CTX_OUT_LEN before a run. u64: what part_leads says

RODATA
TEXT_LIT pt_list, "["
TEXT_LIT pt_comma, ","
TEXT_LIT pt_list_end, "]\n"
TEXT_LIT pt_line, "\n"
TEXT_LIT pt_db_name, "beads.db"
// What br's main says of the line's own tracker only
TEXT_LIT pt_gate_1, "warning: could not prove that no sync merge is pending"
TEXT_LIT pt_gate_2, "warning: pending sync merge is "
TEXT_LIT pt_gate_3, "{\"level\":\"warning\",\"code\":\"sync_merge_pending"
TEXT_LIT pt_busy_1, "Routed external workspace is busy: target write lock at "
TEXT_LIT pt_busy_2, SEP_S ".write.lock could not be acquired: "

TEXT

// PART *part_now(void): the part that this run is for, or 0 if it is the whole command
FN(part_now)
    ADDR x9, SYM(g_part)
    ldr x0, [x9]
    cbz x0, 1f
    ldr x9, [x0, #PT_FLAGS]
    tst x9, #PTF_ALONE
    csel x0, xzr, x0, ne
1:  ret
END(part_now)

// PART *part_running(void): the same, but also where it is the whole command (projects.S)
FN(part_running)
    ADDR x9, SYM(g_part)
    ldr x0, [x9]
    ret
END(part_running)

// void part_may_lead(void): an id of the line may belong to another tracker, and nobody has looked yet
FN(part_may_lead)
    ADDR x9, SYM(g_part)
    mov x10, #1
    str x10, [x9, #16]
    ret
END(part_may_lead)

// uint64_t part_leads(void): 1 behind that. Then br may never open the line's own tracker, and no database is made for it unless br wants an import
FN(part_leads)
    ADDR x9, SYM(g_part)
    ldr x0, [x9, #16]
    ret
END(part_leads)

// uint64_t part_is_abroad(void): 1 if this run reads another tracker than the line's own: br opens that one never read-only
FN(part_is_abroad)
    ADDR x9, SYM(g_elsewhere)
    ldr x9, [x9]                    // EL_DIR
    cbnz x9, 2f
    ADDR x9, SYM(g_part)
    ldr x9, [x9]
    cbz x9, 1f
    ldr x9, [x9, #PT_DIR]
    cmp x9, #0
    cset x0, ne
    ret
1:  mov x0, #0
    ret
2:  mov x0, #1
    ret
END(part_is_abroad)

// uint64_t part_gated(STR *said or 0): 1 if br's main has said that a sync merge is pending, or that it can't know, in front of an error, too: then it
// neither imports nor exports, and opens the line's own tracker only when an id leads there. said: what it has said in all
//   x19 said
FN(part_gated)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR, those lines of g_notice  [sp, #48] = STR, those of the error
    mov x19, x0
    ADDR x9, SYM(g_notice)
    ldp x9, x10, [x9]
    stp x9, x10, [sp, #32]
    cbz x19, 1f
    stp x9, x10, [x19]
1:  stp xzr, xzr, [sp, #48]
    add x0, sp, #32
    mov x1, #1
    bl pt_gates
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 2f
    ldp x9, x10, [x9, #FT_NOTE]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    bl pt_gates
    cbz x19, 2f
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl pt_more
2:  ldr x9, [sp, #40]
    ldr x10, [sp, #56]
    adds x9, x9, x10
    cset x0, ne
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(part_gated)

// void part_hush(STR *text): without the lines that br says of the line's own tracker only
FN(part_hush)
    mov x1, #0
    b pt_gates
END(part_hush)

// uint64_t part_no_sync(void): 1 if this run neither imports nor exports: br has turned that off, for every tracker of the line
FN(part_no_sync)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(elsewhere_gated)
    cbnz x0, 1f
    ADDR x9, SYM(g_part)
    ldr x9, [x9]
    cbz x9, 1f
    ldr x9, [x9, #PT_FLAGS]
    ubfx x0, x9, #2, #1             // PTF_NO_SYNC
1:  ldp x29, x30, [sp], #16
    ret
END(part_no_sync)

// void part_opened(SETUP *setup): the tracker of this run is open. What is said on standard error from now on is the command's own
FN(part_opened)
    ADDR x9, SYM(g_part)
    ldr x9, [x9]
    cbz x9, 1f
    mov x10, #1
    str x10, [x9, #PT_OPENED]
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #(CTX_NOTE + 8)]
    str x10, [x9, #PT_NOTED]
1:  ret
END(part_opened)

// uint64_t part_piece(uint64_t i): what this run has put out so far is what its id i gives
FN(part_piece)
    ADDR x9, SYM(g_part)
    ldp x9, x10, [x9]
    ldr x9, [x9, #PT_PIECES]
    add x1, x9, x0, lsl #4
    mov x0, x10
    b SYM(out_taken)
END(part_piece)

// pt_more(STR *text, const uint8_t *p, uint64_t n): p goes behind the text, in a new place
//   x19 text  x20 p  x21 n
.p2align 2
FN(text_more)
pt_more:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x2, 9f
    ldr x9, [x19, #8]
    add x0, x9, x2
    bl SYM(arena_alloc)
    ldp x10, x11, [x19]
    add x12, x11, x21
    stp x0, x12, [x19]
1:  cbz x11, 2f
    ldrb w9, [x10], #1
    strb w9, [x0], #1
    sub x11, x11, #1
    b 1b
2:  ldrb w9, [x20], #1
    strb w9, [x0], #1
    subs x21, x21, #1
    b.ne 2b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pt_begins(p, n, const uint8_t *with, m) -> 1 if this text begins with that one, else 0
.p2align 2
pt_begins:
    cmp x1, x3
    b.lo 8f
1:  cbz x3, 7f
    sub x3, x3, #1
    ldrb w9, [x0, x3]
    ldrb w10, [x2, x3]
    cmp w9, w10
    b.eq 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// pt_gates(STR *text, uint64_t only): the text without the lines that br says of the line's own tracker only. only 1: nothing but these
//   x19 text  x20 the line  x21 the end  x22 behind the line  x23, x24 the new text  x25 only
.p2align 2
pt_gates:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x25, x1
    ldp x20, x21, [x19]
    cbz x21, 9f
    mov x0, x21
    add x21, x20, x21
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
1:  mov x22, x20
2:  cmp x22, x21
    b.hs 3f
    ldrb w9, [x22], #1
    cmp w9, #10
    b.ne 2b
3:  mov x0, x20
    sub x1, x22, x20
    ADDR x2, pt_gate_1
    mov x3, #pt_gate_1_len
    bl pt_begins
    cbnz x0, 31f
    mov x0, x20
    sub x1, x22, x20
    ADDR x2, pt_gate_2
    mov x3, #pt_gate_2_len
    bl pt_begins
    cbnz x0, 31f
    mov x0, x20
    sub x1, x22, x20
    ADDR x2, pt_gate_3
    mov x3, #pt_gate_3_len
    bl pt_begins
31: cmp x0, x25
    b.ne 5f
4:  cmp x20, x22
    b.hs 5f
    ldrb w9, [x20], #1
    strb w9, [x23, x24]
    add x24, x24, #1
    b 4b
5:  mov x20, x22
    cmp x20, x21
    b.lo 1b
    stp x23, x24, [x19]
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// void part_gate_lines(STR *text): only what br's main has said in it of the line's own tracker, before the command began
FN(part_gate_lines)
    mov x1, #1
    b pt_gates
END(part_gate_lines)

// pt_gather(PART *part, uint64_t out): what this run has said, and all that the program knows behind it. out: its answer is new, too
//   x19 part
.p2align 2
pt_gather:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cbz x1, 2f
    stp xzr, xzr, [x19, #PT_OUT]
    ADDR x9, SYM(g_part)
    ldr x9, [x9, #8]
    ADDR x10, SYM(g_ctx)
    ldp x1, x2, [x10, #CTX_OUT_PTR]
    add x1, x1, x9
    subs x2, x2, x9
    b.ls 2f
    add x0, x19, #PT_OUT
    bl pt_more
2:  ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOTE]
    stp x10, x11, [x19, #PT_NOTE]
    ldr x10, [x9, #CTX_FAULT]
    str x10, [x19, #PT_FAULT]
    ldr x10, [x9, #CTX_FLAGS]
    str x10, [x19, #PT_RUN]
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [x9]
    ldr x12, [x19, #PT_SAID]        // the beginning belongs to the whole command
    cmp x12, x11
    csel x12, x12, x11, lo
    add x10, x10, x12
    sub x11, x11, x12
    stp x10, x11, [x19, #PT_NOTICE]
    ldr x9, [x19, #PT_DIR]
    ldr x10, [x19, #PT_FLAGS]
    and x10, x10, #PTF_NO_SYNC      // or it is said already
    orr x9, x9, x10
    cbz x9, 3f
    add x0, x19, #PT_NOTICE
    mov x1, #0
    bl pt_gates
    ldr x9, [x19, #PT_FAULT]
    cbz x9, 3f
    add x0, x9, #FT_NOTE
    mov x1, #0
    bl pt_gates
3:  ADDR x9, SYM(note_first)
    ldr x10, [x9]
    str x10, [x19, #PT_FIRST]
    bl SYM(run_state)
    str x0, [x19, #PT_STATE]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// pt_go(PART *part, handler): the command runs, and again as long as somebody's commit came into it
//   x19 part  x20 handler
.p2align 2
pt_go:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  ldr x9, [x19, #PT_ASKS]
    cmp x9, #PTA_ASKS
    b.ne 2f
    mov x0, x19                     // it needs what other projects have: they come first
    bl SYM(projects_look)
    cbnz x0, 8f
2:  str xzr, [x19, #PT_OPENED]
    str xzr, [x19, #PT_SETUP]
    str xzr, [x19, #PT_NOTED]
    blr x20
    ldr x9, [x19, #PT_ASKS]
    cmp x9, #PTA_ASKS
    b.eq 1b
    bl SYM(read_again)
    cmn x0, #2
    b.eq 2b
    b 9f
8:  ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    mov x0, #NOT_MINE
9:  str x0, [x19, #PT_STATUS]
    mov x0, x19
    mov x1, #1
    bl pt_gather
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// pt_fresh(PART *part or 0): as before the command's first run, for this part
//   x19 part
.p2align 2
pt_fresh:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #0
    cbz x19, 1f
    ldr x9, [x19, #PT_DIR]
    cmp x9, #0
    cset x0, ne
1:  bl SYM(run_fresh)
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    ADDR x0, SYM(g_part)
    stp x19, x10, [x0]
    mov x1, #16
    bl SYM(run_keep)
    cbz x19, 2f
    ADDR x9, SYM(g_notice)
    ldr x9, [x9, #8]
    str x9, [x19, #PT_SAID]
2:
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// The same three for projects.S
FN(part_fresh)
    b pt_fresh
END(part_fresh)
FN(part_go)
    b pt_go
END(part_go)
FN(part_settle)
    b pt_settle
END(part_settle)

BSS_SYM(parts_failed, 8, 3)         // 1: this line has run in parts, and that came to nothing. Then elsewhere.S has nothing to try either
BSS_SYM(g_said_busy, 8, 3)          // 1: hold_take's error has these words already (part_says_busy)

// pt_busy(PART *part): br's error where hold_take gave one for this part's tracker -> its status
//   x19 part
.p2align 2
pt_busy:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR, the error of the lock  [sp, #48] = STR, the message
    mov x19, x0
    ADDR x9, SYM(g_said_busy)
    ldr x9, [x9]
    mov x0, #7
    cbnz x9, 8f
    add x0, sp, #32
    bl SYM(error_words)
    stp xzr, xzr, [sp, #48]
    add x0, sp, #48
    ADDR x1, pt_busy_1
    mov x2, #pt_busy_1_len
    bl pt_more
    ldr x0, [x19, #PT_DIR]
    bl SYM(c_length)
    mov x2, x0
    ldr x1, [x19, #PT_DIR]
    add x0, sp, #48
    bl pt_more
    add x0, sp, #48
    ADDR x1, pt_busy_2
    mov x2, #pt_busy_2_len
    bl pt_more
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    bl pt_more
    ADDR x9, SYM(g_ctx)
    ADDR x10, SYM(g_part)
    ldr x10, [x10, #8]
    str x10, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    str xzr, [x9, #CTX_FAULT]
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t part_busy(const char *dir): a command came to nothing in this other tracker (elsewhere.S). br's error and its status if its locks are the reason.
// NOT_MINE if not: with what setup.S has kept, if its settings are
//   x19 a PART for it  x20 SETUP  x21 dir  x22 run_state as the command has left it
FN(part_busy)
    stp x29, x30, [sp, #-(80 + L_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR  [sp, #64] = STR, the answer so far: with --json the command's error is there  [sp, #80] = LINE
    mov x21, x0
    stp xzr, xzr, [sp, #64]
    ADDR x9, SYM(g_ctx)
    ldp x1, x2, [x9, #CTX_OUT_PTR]
    add x0, sp, #64
    bl pt_more
    bl SYM(run_state)
    mov x22, x0
    mov x0, #PT_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    str x21, [x19, #PT_DIR]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    mov x0, #1
    bl SYM(run_fresh)
    bl SYM(line_cmd_id)
    add x1, sp, #80
    bl SYM(line_command)            // its --no-db
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    bl SYM(setup_open_abroad)
    cbz x0, 2f
    ldr x9, [x20, #SU_DB]
    cbz x9, 9f                      // its settings can't be read: br looks at them before its locks
2:  ADDR x9, SYM(g_ctx)             // and at everything else behind them
    str xzr, [x9, #CTX_FAULT]
    mov x0, x20
    add x1, sp, #48
    bl pt_locks
    tbnz x0, #63, 8f
    cbz x0, 3f
    cmp x0, #1
    b.ne 1f
    ldp x0, x1, [sp, #48]
    bl SYM(error_config)
    b 1f
3:  mov x0, #1
    bl SYM(run_fresh)
    bl SYM(line_cmd_id)
    add x1, sp, #80
    bl SYM(line_command)
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    bl SYM(setup_open_abroad)
    cbnz x0, 9f
    mov x0, x22                     // neither: then it is what the command itself has kept, if it has
    bl SYM(run_from)
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [sp, #64]
    cbz x1, 9f
    bl SYM(out_bytes)
    b 9f
1:  mov x0, x19
    bl pt_busy
    b 10f
8:  ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(80 + L_SIZE)
    ret
END(part_busy)

// int64_t part_says_busy(const char *dir): hold_take has given its error for this other tracker: as br words it there -> its status
FN(part_says_busy)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #PT_SIZE
    bl SYM(arena_alloc)
    str x19, [x0, #PT_DIR]
    ADDR x9, SYM(g_said_busy)
    str xzr, [x9]
    bl pt_busy
    ADDR x9, SYM(g_said_busy)
    mov x10, #1
    str x10, [x9]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(part_says_busy)

// pt_shut(const PART *part, STR *words): 1 with br's words if nothing in the folder of this other tracker can be looked at, else 0
//   x19 words  x20 the folder  x21 a SETUP
.p2align 2
pt_shut:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    ldr x20, [x0, #PT_DIR]
    cbz x20, 8f
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x20
    bl SYM(c_length)
    stp x20, x0, [x21, #SU_DIR]
    ldp x0, x1, [x21, #SU_DIR]
    ADDR x2, pt_db_name
    mov x3, #pt_db_name_len
    add x4, x21, #SU_DB
    bl SYM(path_join)
    ldr x0, [x21, #SU_DB]
    add x1, sp, #48
    bl SYM(sys_stat)
    cmn x0, #E_ACCES
    b.ne 8f
    mov x0, x21
    mov x1, x19
    bl SYM(file_check_db_leaf_err)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// pt_has_db(SETUP *): whether its database is there, also when the command reads without it
//   x19 SETUP
.p2align 2
pt_has_db:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #SU_DB]
    add x1, sp, #32
    bl SYM(sys_stat)
    cmp x0, #0
    cset w9, eq
    str w9, [x19, #SU_HAS_DB]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// pt_locks(SETUP *, STR *words): br's locks on another tracker, in its order: taken, and let go. 0 if it gets them; 1 if it doesn't, with the reason in words;
// 2 if the reason is in the output already; or NOT_MINE
//   x19 SETUP *  x20 words
.p2align 2
pt_locks:
    sub sp, sp, #(32 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = HOLD
    mov x19, x0
    mov x20, x1
    bl SYM(file_check_db_leaf_err)  // what isn't a plain file br refuses before it locks
    cbnz x0, 9f
    bl SYM(setup_db_folder_gone)    // then the first lock is all that it gets
    cbz x0, 1f
    mov x0, x19
    mov x1, #HOLD_WRITE
    add x2, sp, #32
    bl SYM(hold_take)
    tbnz x0, #63, 9f
    cbnz x0, 7f
    add x0, sp, #32
    bl SYM(hold_drop)
    b 7f                            // the error of its opening is the last one
1:  mov x0, x19
    mov x1, #HOLD_TWO
    add x2, sp, #32
    bl SYM(hold_take)
    tbnz x0, #63, 9f
    cbnz x0, 7f
    mov x0, x19                     // and behind its two locks it opens the database
    bl pt_has_db
    mov x0, x19
    mov x1, x20
    bl SYM(file_check_db_lock_err)
    mov x19, x0
    add x0, sp, #32
    bl SYM(hold_drop)
    mov x0, x19
    b 9f
7:  mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(32 + H_SIZE)
    ret

// int64_t setup_can_lock(SETUP *): 0 if br gets its locks on this other tracker, 1 if it doesn't, or NOT_MINE. They are let go again
FN(setup_can_lock)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, sp, #16
    bl pt_locks
    tbnz x0, #63, 9f
    cmp x0, #0
    cset x0, ne
9:  ldp x29, x30, [sp], #32
    ret
END(setup_can_lock)

// pt_settle(PART *part, handler): what main.S does behind a command, for this part. 0, 1 if its status is another one now, or NOT_MINE
//   x19 part  x20 handler  x21 the status before  x22 the status  x23 how often it may run again  x24 1 once its .write.lock is there
#define PS_WORDS 64
#define PS_HOLD 80
.p2align 2
pt_settle:
    sub sp, sp, #(PS_HOLD + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #PT_STATUS]
    mov x23, #PARTS_RUNS
    mov x24, #0
    ldr x0, [x19, #PT_STATE]
    bl SYM(run_from)
1:  ldr x22, [x19, #PT_STATUS]
    ldr x0, [x19, #PT_SETUP]
    cbnz x0, 14f
    cmn x22, #1
    b.ne 2f
    mov x0, x19
    add x1, sp, #PS_WORDS
    bl pt_shut
    cbnz x0, 12f
    b 2f
14: cbnz x24, 2f
    mov x24, #1
    add x1, sp, #PS_WORDS
    bl pt_locks
    tbnz x0, #63, 9f
    cbz x0, 2f
    cmp x0, #1
    b.ne 13f
12: ldp x0, x1, [sp, #PS_WORDS]
    bl SYM(error_config)
13: mov x0, x19
    bl pt_busy
    mov x22, x0
    b 7f
2:  cmn x22, #1                     // an error before the command's own work: there is nothing more to settle
    b.ne 3f
    ldr x9, [x19, #PT_SETUP]        // but another tracker has its database by then
    cbz x9, 8f
    bl SYM(pending_settle)
    cbz x0, 8f
    b 9f
3:
    mov x0, x22
    bl SYM(read_settle)
    cmn x0, #2
    b.eq 5f
    cmn x0, #1
    b.eq 6f
    mov x22, x0
    bl SYM(wal_settle)
    cbnz x0, 6f
    mov x0, x22
    bl SYM(sync_settle)
    cbnz x0, 4f
    mov x0, x22
    bl SYM(mend_settle)
    cbnz x0, 4f
    mov x0, x22
    bl SYM(autosync_settle)
    cbnz x0, 6f
    bl SYM(pending_settle)
    cbz x0, 7f
4:  bl SYM(command_again)           // somebody else's commit was faster
    cmn x0, #2
    b.eq 5f
    cmn x0, #1
    b.eq 6f
    mov x22, x0
    b 7f
5:  subs x23, x23, #1
    b.eq 9f
    mov x0, x19
    mov x1, x20
    bl pt_go
    ldr x9, [x19, #PT_STATUS]
    cmn x9, #1
    b.ne 1b
    ldr x9, [x19, #PT_FAULT]
    cbz x9, 9f
    b 1b
6:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 9f
    mov x22, #-1
7:  str x22, [x19, #PT_STATUS]
    mov x0, x19
    cmp x22, x21
    cset x1, ne
    bl pt_gather
8:  mov x9, #1
    str x9, [x19, #PT_DONE]
    ldr x9, [x19, #PT_DIR]          // br lets go of another tracker here. The next part may look into the same one, as a project
    cbz x9, 81f
    ldr x0, [x19, #PT_SETUP]
    bl SYM(read_release)
81: cmp x22, x21
    cset x0, ne
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(PS_HOLD + H_SIZE)
    ret

// pt_close(PART *part, handler): pt_settle, and then the projects that this part has looked into. If one of these says something else by then, the
// command runs for this part once more. 0, 1 if its status is another one now, or NOT_MINE
//   x19 part  x20 handler  x21 the status before
.p2align 2
pt_close:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #PT_STATUS]
1:  mov x0, x19
    mov x1, x20
    bl pt_settle
    tbnz x0, #63, 9f
    mov x0, x19
    bl SYM(projects_settle)
    tbnz x0, #63, 9f
    cbz x0, 7f
    str xzr, [x19, #PT_DONE]
    mov x0, x19
    bl pt_fresh
    mov x0, x19
    mov x1, x20
    bl pt_go
    ldr x9, [x19, #PT_STATUS]
    cmn x9, #1
    b.ne 1b
    ldr x9, [x19, #PT_FAULT]
    cbnz x9, 1b
    mov x0, #NOT_MINE
    b 9f
7:  ldr x9, [x19, #PT_STATUS]
    cmp x9, x21
    cset x0, ne
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pt_join(parts, before or 0, last, nwords): the one answer. last: the part with the error, or the last one of all -> its status
//   x19 parts  x20 before  x21 last  x22 how many ids, their pieces  x23 a part, a FAULT, how many are left  x24 the status
.p2align 2
pt_join:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = u64, how many ids
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    str x3, [sp, #64]
    mov x0, #0
    bl pt_fresh
    ADDR x9, SYM(g_ctx)
    ldr x10, [x21, #PT_RUN]
    str x10, [x9, #CTX_FLAGS]
    ldr x24, [x21, #PT_STATUS]
    // what was said on standard error, in the order in which br came to it
    cbz x20, 2f
    ldp x1, x2, [x20, #PT_NOTICE]
    ADDR x0, SYM(g_notice)
    bl pt_more
    ldp x1, x2, [x20, #PT_NOTE]
    ldr x9, [x20, #PT_NOTED]
    ldr x10, [x20, #PT_OPENED]
    cbz x10, 1f
    cmp x2, x9
    csel x2, x2, x9, lo
1:  ADDR x9, SYM(g_ctx)
    add x0, x9, #CTX_NOTE
    bl pt_more
    ldr x10, [x20, #PT_FIRST]
    ADDR x9, SYM(note_first)
    str x10, [x9]
    ldr x9, [x20, #PT_FLAGS]        // it is the last one, and belongs to no id: then no other part has run
    tst x9, #PTF_NOTHING
    b.eq 15f
    cmp x20, x21
    b.eq 4f
    b 2f
15: cmp x20, x21                    // or it couldn't be opened
    b.ne 2f
    ldr x9, [x20, #PT_OPENED]
    cbz x9, 4f
2:  mov x23, x19
3:  ldp x1, x2, [x23, #PT_NOTE]
    cmp x23, x20
    b.ne 31f
    ldr x9, [x23, #PT_NOTED]        // the beginning is there already
    cmp x9, x2
    csel x9, x9, x2, lo
    add x1, x1, x9
    sub x2, x2, x9
    b 32f
31: ldr x9, [x23, #PT_DIR]
    cbnz x9, 33f
    cbz x20, 33f
    ldp x0, x1, [x23, #PT_NOTICE]
    ldp x2, x3, [x20, #PT_NOTICE]   // br says it once, and the line's own tracker is asked a second time here
    bl pt_begins
    cbz x0, 33f
    ldp x1, x2, [x23, #PT_NOTICE]
    ldr x9, [x20, #(PT_NOTICE + 8)]
    add x1, x1, x9
    sub x2, x2, x9
    b 34f
33: ldp x1, x2, [x23, #PT_NOTICE]
34: ADDR x0, SYM(g_notice)
    bl pt_more
    ldr x10, [x23, #PT_FIRST]
    ADDR x9, SYM(note_first)
    ldr x11, [x9]
    orr x10, x10, x11
    str x10, [x9]
    ldp x1, x2, [x23, #PT_NOTE]
32: ADDR x9, SYM(g_ctx)
    add x0, x9, #CTX_NOTE
    bl pt_more
    cmp x23, x21
    b.eq 4f
    add x23, x23, #PT_SIZE
    b 3b
4:  cbz x24, 6f
    cmn x24, #1
    b.eq 5f
    ldp x0, x1, [x21, #PT_OUT]
    bl SYM(out_bytes)
    b 9f
5:  mov x0, #FT_SIZE                // an error before the command's own work: main.S says it
    bl SYM(arena_alloc)
    mov x23, x0
    ldr x9, [x21, #PT_FAULT]
    ldr x10, [x9, #FT_STATUS]
    str x10, [x23, #FT_STATUS]
    ldp x10, x11, [x9, #FT_OUT]
    stp x10, x11, [x23, #FT_OUT]
    ADDR x10, SYM(g_ctx)
    str x23, [x10, #CTX_FAULT]
    ldp x11, x12, [x10, #CTX_NOTE]
    stp x11, x12, [x23, #FT_NOTE]
    stp xzr, xzr, [x10, #CTX_NOTE]
    ldp x1, x2, [x9, #FT_NOTE]
    add x0, x23, #FT_NOTE
    bl pt_more
    b 9f

6:  ldr x9, [x21, #PT_HOW]
    cmp x9, #PTH_QUIET
    b.eq 9f
    cbnz x9, 60f
    ldp x0, x1, [x21, #PT_OUT]
    bl SYM(out_bytes)
    b 9f
60:
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, x19
61: ldr x10, [x9, #PT_NWORDS]       // each piece to its place
    ldr x11, [x9, #PT_PLACES]
    ldr x12, [x9, #PT_PIECES]
    cbz x10, 63f
62: ldr x13, [x11], #8
    add x13, x22, x13, lsl #4
    ldp x14, x15, [x12], #16
    stp x14, x15, [x13]
    subs x10, x10, #1
    b.ne 62b
63: cmp x9, x21
    b.eq 64f
    add x9, x9, #PT_SIZE
    b 61b
64: ldr x9, [x21, #PT_HOW]
    cmp x9, #PTH_LIST
    b.ne 65f
    ADDR x0, pt_list
    mov x1, #pt_list_len
    bl SYM(out_bytes)
65: ldr x23, [sp, #64]
66: ldp x0, x1, [x22], #16
    bl SYM(out_bytes)
    subs x23, x23, #1
    b.eq 68f
    ldr x9, [x21, #PT_HOW]
    cmp x9, #PTH_LIST
    b.ne 67f
    ADDR x0, pt_comma
    mov x1, #pt_comma_len
    bl SYM(out_bytes)
    b 66b
67: ADDR x0, pt_line
    mov x1, #pt_line_len
    bl SYM(out_bytes)
    b 66b
68: ldr x9, [x21, #PT_HOW]
    cmp x9, #PTH_LIST
    b.ne 9f
    ADDR x0, pt_list_end
    mov x1, #pt_list_end_len
    bl SYM(out_bytes)
9:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// pt_run(parts, n, before or 0, handler, nwords): the whole command -> its status, with the answer in CTX, or NOT_MINE (perhaps with an error kept)
//   x19 parts  x20 behind the last one  x21 before  x22 handler  x23 a part  x24 the last one that counts
.p2align 2
pt_run:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x4, [sp, #64]
    mov x19, x0
    mov x9, #PT_SIZE
    madd x20, x1, x9, x0
    mov x21, x2
    mov x22, x3
    cbz x21, 1f
    ldr x9, [x21, #PT_RAN]          // br has only looked at it
    cbnz x9, 1f
    mov x0, x21
    bl pt_fresh
    mov x0, x21
    mov x1, x22
    bl pt_go
    mov x9, #1
    str x9, [x21, #PT_RAN]
    mov x24, x21
    ldr x9, [x21, #PT_OPENED]
    cbnz x9, 1f
    ldr x9, [x21, #PT_STATUS]
    cbz x9, 9f                      // it says that it is well, and never opened its tracker
    cmn x9, #1
    b.ne 7f
    ldr x9, [x21, #PT_FAULT]
    cbz x9, 9f
    b 7f

1:  mov x23, x19                    // each part's answer
2:  ldr x9, [x23, #PT_RAN]
    cbnz x9, 21f
    mov x0, x23
    bl pt_fresh
    mov x0, x23
    mov x1, x22
    bl pt_go
    mov x9, #1
    str x9, [x23, #PT_RAN]
21: mov x24, x23
    ldr x9, [x23, #PT_STATUS]
    cbz x9, 22f
    cmn x9, #1
    b.ne 3f
    ldr x9, [x23, #PT_FAULT]
    cbz x9, 9f
    b 3f
22: add x23, x23, #PT_SIZE
    cmp x23, x20
    b.lo 2b

3:  ldr x9, [x24, #PT_STATUS]       // --format toon can still fail
    cbnz x9, 31f
    ldr x9, [x24, #PT_RUN]
    tst x9, #F_TOON
    b.eq 31f
    mov x0, x19
    mov x1, x21
    mov x2, x24
    ldr x3, [sp, #64]
    bl pt_join
    bl SYM(toon_finish)
    cbnz x0, 9f
31: cbz x21, 4f
    ldr x9, [x21, #PT_DONE]
    cbnz x9, 4f
    mov x0, x21
    mov x1, x22
    bl pt_close
    tbnz x0, #63, 9f
    ldr x9, [x21, #PT_FLAGS]
    tst x9, #PTF_NOTHING
    b.eq 4f
    cbz x0, 4f
    mov x24, x21                    // br came no further than this
    b 7f
4:  mov x23, x19
5:  ldr x9, [x23, #PT_DONE]
    cbnz x9, 51f
    mov x0, x23
    mov x1, x22
    bl pt_close
    tbnz x0, #63, 9f
51: ldr x9, [x23, #PT_STATUS]
    cbnz x9, 6f
    cmp x23, x24
    b.eq 6f
    add x23, x23, #PT_SIZE
    b 5b
6:  mov x24, x23
    ldr x9, [x24, #PT_STATUS]       // an error that is gone with the second run: then the other parts count
    cbnz x9, 7f
    add x9, x24, #PT_SIZE
    cmp x9, x20
    b.lo 1b
7:  mov x0, x19
    mov x1, x21
    mov x2, x24
    ldr x3, [sp, #64]
    bl pt_join
    b 10f
9:  mov x0, #0
    bl pt_fresh
    ADDR x0, SYM(parts_failed)
    mov x9, #1
    str x9, [x0]
    mov x1, #8
    bl SYM(run_keep)
    mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t parts_alone(PART *part, int64_t (*handler)(void)): the whole command runs again as this one part, which has other projects to look into.
// PARTS_DONE | its status, or NOT_MINE
FN(parts_alone)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x3, x1
    mov x1, #1
    mov x2, #0
    mov x4, #0
    bl pt_run
    tbnz x0, #63, 9f
    orr x0, x0, #PARTS_DONE
9:  ldp x29, x30, [sp], #16
    ret
END(parts_alone)

// int64_t parts_ask(const SETUP *local, const char *const *words, uint64_t nwords, int64_t (*handler)(void), uint64_t before): 0 if all ids belong to the
// line's own tracker. Else the command has run, as many times as there are trackers, and it is done: PARTS_DONE | its status, or NOT_MINE.
// before: what br has done with the line's own tracker by now (parts.h, "how")
//   x19 words  x20 how many  x21 handler  x22 before, that part  x23 groups, the ids  x24 the parts  x25 a counter  x26 a part
FN(parts_ask)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = ROUTES *, ROUTE_GROUP *  [sp, #88] = u64, how many  [sp, #96] = STR, what br's look at the own one has said, or 0
    mov x19, x1
    mov x20, x2
    mov x21, x3
    mov x22, x4
    stp xzr, xzr, [sp, #96]
    cmp x22, #PARTS_ONLY_ASK
    b.ls 11f
    ldp x9, x10, [x22]
    cmp x9, #0
    csel x9, x22, x9, eq            // never 0 then
    stp x9, x10, [sp, #96]
    mov x22, #0
11: add x1, sp, #80
    bl SYM(routes_load)
    cbnz x0, 8f
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x23, x0
    mov x25, #0
1:  cmp x25, x20
    b.hs 2f
    ldr x0, [x19, x25, lsl #3]
    bl SYM(c_length)
    ldr x9, [x19, x25, lsl #3]
    add x10, x23, x25, lsl #4
    stp x9, x0, [x10]
    add x25, x25, #1
    b 1b
2:  ldr x0, [sp, #80]
    mov x1, x23
    mov x2, x20
    add x3, sp, #80
    add x4, sp, #88
    bl SYM(routes_group_ids)
    cbnz x0, 8f
    ldp x23, x25, [sp, #80]
3:  cbz x25, 9f
    ldr x9, [x23, #RG_IS_LOCAL]
    cbz x9, 4f
    add x23, x23, #RG_SIZE
    sub x25, x25, #1
    b 3b
4:  mov x0, #1
    cmp x22, #PARTS_ONLY_ASK
    b.eq 10f
    ADDR x9, SYM(g_part)            // somebody has changed the routes since the command began
    ldr x9, [x9]
    mov x0, #NOT_MINE
    cbnz x9, 10f
    ldp x23, x25, [sp, #80]         // one of them isn't
    add x0, x25, #1
    mov x9, #PT_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x26, x0
5:  ldr x9, [x23, #RG_IS_LOCAL]
    cbnz x9, 51f
    ldr x9, [x23, #RG_DIR]
    str x9, [x26, #PT_DIR]
    b 52f
51: cmp x22, #1                     // the first one of the line's own
    b.ne 52f
    mov x9, #PTF_BEFORE
    str x9, [x26, #PT_FLAGS]
    mov x22, x26
52: ldr x9, [sp, #96]
    cbz x9, 54f
    mov x9, #PTF_NO_SYNC
    str x9, [x26, #PT_FLAGS]
54: ldp x9, x10, [x23, #RG_INDICES]
    str x9, [x26, #PT_PLACES]
    str x10, [x26, #PT_NWORDS]
    lsl x0, x10, #4
    bl SYM(arena_alloc)
    str x0, [x26, #PT_PIECES]
    ldr x10, [x26, #PT_NWORDS]
    lsl x0, x10, #3
    bl SYM(arena_alloc)
    str x0, [x26, #PT_WORDS]
    ldr x9, [x26, #PT_PLACES]
    ldr x10, [x26, #PT_NWORDS]
53: ldr x11, [x9], #8
    ldr x11, [x19, x11, lsl #3]
    str x11, [x0], #8
    subs x10, x10, #1
    b.ne 53b
    add x23, x23, #RG_SIZE
    add x26, x26, #PT_SIZE
    subs x25, x25, #1
    b.ne 5b
    ldp x0, x1, [sp, #96]
    cbz x0, 56f
    stp x0, x1, [x26, #PT_NOTICE]
    mov x9, #1
    str x9, [x26, #PT_OPENED]
    str x9, [x26, #PT_RAN]
    str x9, [x26, #PT_DONE]
    b 57f
56: cmp x22, #1
    b.ne 6f
57: mov x9, #(PTF_BEFORE | PTF_NOTHING)
    str x9, [x26, #PT_FLAGS]
    mov x22, x26
6:  mov x0, x24
    ldr x1, [sp, #88]
    mov x2, x22
    mov x3, x21
    mov x4, x20
    bl pt_run
8:  tbnz x0, #63, 10f
    orr x0, x0, #PARTS_DONE
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(parts_ask)

NOTE_STACK
