// cmd_exempts.S (arm64): `br capacity exemptions` (cli/commands/capacity.rs, list_capacity_exemptions and get_capacity_exemption_history in
// storage/sqlite.rs): who may pass a limit, and with --history what was granted, renewed and revoked. It only reads. cmd_capacity.S has the
// commands that write, and calls this one.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "db.h"

// A row of either table
#define XR_NEXT 0
#define XR_ID 8            // i64: the history's
#define XR_STATE 16        // STR: active, or how it ended
#define XR_COLS 32         // STR for each column. An address of 0: it has none
#define XR_COL(n) (XR_COLS + 16 * (n))
#define XR_SIZE XR_COL(11)

// The columns of capacity_exemptions
#define EX_ISSUE XR_COL(0)
#define EX_KIND XR_COL(1)
#define EX_NAME XR_COL(2)
#define EX_PROVIDER XR_COL(3)
#define EX_REASON XR_COL(4)
#define EX_GRANTED_BY XR_COL(5)
#define EX_GRANTED_AT XR_COL(6)
#define EX_EXPIRES XR_COL(7)
#define EX_ENDED_AT XR_COL(8)
#define EX_ENDED_ACTION XR_COL(9)
#define EX_ENDED_BY XR_COL(10)

// and of capacity_exemption_history, behind its id
#define EH_ISSUE XR_COL(1)
#define EH_KIND XR_COL(2)
#define EH_NAME XR_COL(3)
#define EH_ACTION XR_COL(4)
#define EH_PROVIDER XR_COL(5)
#define EH_REASON XR_COL(6)
#define EH_ACTOR XR_COL(7)
#define EH_EXPIRES XR_COL(8)
#define EH_RECORDED XR_COL(9)

#define XC_LINE 0
#define XC_SETUP L_SIZE                 // SETUP *
#define XC_ISSUE (XC_SETUP + 8)         // ISSUE *, or 0 for all of them
#define XC_ALL (XC_ISSUE + 8)           // XR *: by issue, kind and name
#define XC_HISTORY (XC_ALL + 8)         // XR *: by id
#define XC_LAST (XC_HISTORY + 8)        // the last one of these
#define XC_ROOTS (XC_LAST + 8)          // u32 each: the two tables' first pages, 0 for one that isn't there
#define XC_WITH_HISTORY (XC_ROOTS + 8)
#define XC_RICH (XC_WITH_HISTORY + 8)
#define XC_OWN (XC_RICH + 8)            // SETUP, when no issue is asked for
#define XC_SET (XC_OWN + SU_SIZE)
#define XC_SIZE (XC_SET + SET_SIZE)

RODATA
TEXT_LIT xp_t_table, "table"
TEXT_LIT xp_t_all, "capacity_exemptions"
TEXT_LIT xp_t_history, "capacity_exemption_history"
TEXT_LIT xp_active, "active"
TEXT_LIT xp_expired, "expired"

TEXT_LIT xp_j_open, "{"
TEXT_LIT xp_j_asked, "\"issue_id\":"
TEXT_LIT xp_j_comma, ","
TEXT_LIT xp_j_all, "\"exemptions\":["
TEXT_LIT xp_j_history, "],\"history\":["
TEXT_LIT xp_j_end, "]}\n"
TEXT_LIT xp_j_close, "}"
TEXT_LIT xp_j_id, "{\"id\":"
TEXT_LIT xp_j_issue, "{\"issue_id\":"
TEXT_LIT xp_j_its_issue, ",\"issue_id\":"
TEXT_LIT xp_j_kind, ",\"capacity_kind\":"
TEXT_LIT xp_j_name, ",\"capacity_name\":"
TEXT_LIT xp_j_action, ",\"action\":"
TEXT_LIT xp_j_provider, ",\"provider\":"
TEXT_LIT xp_j_reason, ",\"reason\":"
TEXT_LIT xp_j_granted_by, ",\"granted_by\":"
TEXT_LIT xp_j_granted_at, ",\"granted_at\":"
TEXT_LIT xp_j_expires, ",\"expires_at\":"
TEXT_LIT xp_j_ended_at, ",\"ended_at\":"
TEXT_LIT xp_j_ended_action, ",\"ended_action\":"
TEXT_LIT xp_j_ended_by, ",\"ended_by\":"
TEXT_LIT xp_j_state, ",\"state\":"
TEXT_LIT xp_j_actor, ",\"actor\":"
TEXT_LIT xp_j_recorded, ",\"recorded_at\":"

TEXT_LIT xp_none, "No capacity exemptions recorded for "
TEXT_LIT xp_here, "this workspace"
TEXT_LIT xp_dot, ".\n"
TEXT_LIT xp_title, "Capacity exemptions:\n"
TEXT_LIT xp_no_history, "No exemption history recorded.\n"
TEXT_LIT xp_history_title, "Exemption history (append-only):\n"
TEXT_LIT xp_in, "  "
TEXT_LIT xp_space, " "
TEXT_LIT xp_on, " on "
TEXT_LIT xp_quote, " '"
TEXT_LIT xp_is, "': "
TEXT_LIT xp_by, "' by "
TEXT_LIT xp_from, " (provider "
TEXT_LIT xp_no_expiry, ", no expiry)"
TEXT_LIT xp_until, ", expires "
TEXT_LIT xp_close, ")"
TEXT_LIT xp_dash, " \342\200\224 "              // —
TEXT_LIT xp_nl, "\n"

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// a column of the row x20, as text for one line
.macro CLEAN at
    ldp x0, x1, [x20, #(\at)]
    mov x2, #0
    bl SYM(out_clean)
.endm

// a column of the row x20 as JSON, if it has it
.macro FIELD at, name
    add x0, x20, #(\at)
    ADDR x1, \name
    mov x2, #\name\()_len
    bl xp_field
.endm

TEXT

// int64_t cmd_capacity_exemptions(void)
//   x19 XC
FN(cmd_capacity_exemptions)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x0, #XC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_CAPACITY_EXEMPTIONS
    add x1, x19, #XC_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    add x0, x19, #XC_LINE
    mov w1, #OPT_HISTORY
    bl SYM(line_flag)
    str x0, [x19, #XC_WITH_HISTORY]
    ldr w9, [x19, #(XC_LINE + L_NWORDS)]
    cbz w9, 1f
    cmp w9, #1
    b.ne 8f
    ldr x9, [x19, #(XC_LINE + L_WORDS)]
    ldr x0, [x9]
    add x1, x19, #XC_SETUP
    add x2, x19, #XC_ISSUE
    bl SYM(issue_asked)
    cbnz x0, 9f
    b 2f
1:  add x0, x19, #XC_OWN
    str x0, [x19, #XC_SETUP]
    add x1, x19, #XC_SET
    bl SYM(asked_set)               // the file has to be one, even if nothing of it is told
    cbnz x0, 9f
2:  ADDR x9, SYM(g_ctx)             // with --no-db `br` makes a database of the file in memory, and that one has no exemptions
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 3f
    mov x0, x19
    bl xp_load
    cbnz x0, 9f
3:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 4f
    tst x9, #F_QUIET
    b.ne 7f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    str x0, [x19, #XC_RICH]
    mov x0, x19
    bl xp_text
    b 9f
4:  mov x0, x19
    bl xp_json
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(cmd_capacity_exemptions)

// ---- The two tables

// xp_load(XC) -> 0 or NOT_MINE
//   x19 XC  x20 DB
.p2align 2
xp_load:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #XC_SETUP]
    bl SYM(rows_open)
    cbnz x0, 8f
    ldr x9, [x19, #XC_SETUP]
    ldr x20, [x9, #SU_OPENED]
    mov x0, x20
    mov w1, #1                      // sqlite_master
    ADDR x2, xp_table_row
    add x3, x19, #XC_ROOTS
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr w1, [x19, #XC_ROOTS]
    cbz w1, 1f                      // `br` takes a table that isn't there for an empty one
    mov x0, x20
    ADDR x2, xp_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
1:  ldr x9, [x19, #XC_WITH_HISTORY]
    cbz x9, 7f
    ldr w1, [x19, #(XC_ROOTS + 4)]
    cbz w1, 7f
    mov x0, x20
    ADDR x2, xp_history_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// xp_is(STR *, text, n) -> 1 if it is that text
.p2align 2
xp_is_text:
    mov x9, x0
    ldr x10, [x9, #8]
    mov x0, #0
    cmp x10, x2
    b.ne 9f
    ldr x0, [x9]
    b SYM(k_equal)
9:  ret

// xp_table_row(DB_ROW *, u32 roots[2]): a row of sqlite_master
//   x19 row  x20 roots
.p2align 2
xp_table_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, [sp, #48] = DB_VAL
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(row_text)
    tbnz x0, #63, 9f
    add x0, sp, #32
    ADDR x1, xp_t_table
    mov x2, #xp_t_table_len
    bl xp_is_text
    cbz x0, 9f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(row_text)
    tbnz x0, #63, 9f
    add x0, sp, #32
    ADDR x1, xp_t_all
    mov x2, #xp_t_all_len
    bl xp_is_text
    cbnz x0, 1f
    add x20, x20, #4
    add x0, sp, #32
    ADDR x1, xp_t_history
    mov x2, #xp_t_history_len
    bl xp_is_text
    cbz x0, 9f
1:  mov x0, x19
    mov x1, #3
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(48 + DV_INT)]
    str w9, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// xp_read(DB_ROW *, XR *, first column, how many `br` can't do without, columns) -> 1, 0 if it hasn't got one of these, or NOT_MINE
//   x19 row  x20 XR  x21 the column  x22 where the needed ones end  x23 columns
.p2align 2
xp_read:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x22, x2, x3
    mov x23, x4
1:  cmp x21, x23
    b.hs 7f
    mov x0, x19
    mov x1, x21
    add x2, x20, #XR_COLS
    add x2, x2, x21, lsl #4
    bl SYM(row_text)
    tbnz x0, #63, 9f
    cbnz x0, 2f
    cmp x21, x22
    b.lo 9f
2:  add x21, x21, #1
    b 1b
7:  mov x0, #1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// xp_asked(XC, STR *id) -> 1 if this issue is asked for
.p2align 2
xp_asked:
    ldr x9, [x0, #XC_ISSUE]
    mov x0, #1
    cbz x9, 9f
    mov x0, x1
    ldp x1, x2, [x9, #I_ID]
    b xp_is_text
9:  ret

// xp_or_empty(STR *): a column that isn't there, or is no text, is an empty text for `br` (leaf)
.p2align 2
xp_or_empty:
    ldr x9, [x0]
    cbnz x9, 9f
    ADDR x9, xp_nl
    stp x9, xzr, [x0]
9:  ret

// xp_row(DB_ROW *, XC): a row of capacity_exemptions, into its place
//   x19 row, then where the address of the next one stands  x20 XC  x21 XR
.p2align 2
xp_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = DATE
    mov x19, x0
    mov x20, x1
    mov x0, #XR_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x19
    mov x1, x21
    mov x2, #0
    mov x3, #4
    mov x4, #11
    bl xp_read
    tbnz x0, #63, 9f
    cbz x0, 9f
    mov x0, x20
    add x1, x21, #EX_ISSUE
    bl xp_asked
    cbz x0, 9f
    add x0, x21, #EX_REASON
    bl xp_or_empty
    add x0, x21, #EX_GRANTED_BY
    bl xp_or_empty
    add x0, x21, #EX_GRANTED_AT
    bl xp_or_empty
    ldp x9, x10, [x21, #EX_ENDED_ACTION]
    cbnz x9, 3f
    ldp x0, x1, [x21, #EX_EXPIRES]
    cbz x0, 2f
    add x2, sp, #48
    bl SYM(date_parse_rfc3339)
    cbnz x0, 1f                     // no date: it has expired
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    ldr x12, [sp, #48]
    ldr w13, [sp, #56]
    cmp x12, x10
    b.gt 2f
    b.lt 1f
    cmp x13, x11
    b.hi 2f
1:  ADDR x9, xp_expired
    mov x10, #xp_expired_len
    b 3f
2:  ADDR x9, xp_active
    mov x10, #xp_active_len
3:  stp x9, x10, [x21, #XR_STATE]
    add x19, x20, #XC_ALL
4:  ldr x20, [x19]
    cbz x20, 6f
    add x0, x21, #EX_ISSUE
    add x1, x20, #EX_ISSUE
    bl SYM(k_compare)
    cbnz x0, 5f
    add x0, x21, #EX_KIND
    add x1, x20, #EX_KIND
    bl SYM(k_compare)
    cbnz x0, 5f
    add x0, x21, #EX_NAME
    add x1, x20, #EX_NAME
    bl SYM(k_compare)
5:  tbnz x0, #63, 6f
    mov x19, x20                    // XR_NEXT is 0
    b 4b
6:  str x20, [x21, #XR_NEXT]
    str x21, [x19]
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// xp_history_row(DB_ROW *, XC): a row of capacity_exemption_history, behind the others: they come by their ids
//   x19 row  x20 XC  x21 XR
.p2align 2
xp_history_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #XR_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x0, x19
    mov x1, x21
    mov x2, #1
    mov x3, #4
    mov x4, #10
    bl xp_read
    tbnz x0, #63, 9f
    cbz x0, 9f
    mov x0, x20
    add x1, x21, #EH_ISSUE
    bl xp_asked
    cbz x0, 9f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #XR_ID]
    add x0, x21, #EH_PROVIDER
    bl xp_or_empty
    add x0, x21, #EH_ACTOR
    bl xp_or_empty
    add x0, x21, #EH_RECORDED
    bl xp_or_empty
    ldr x9, [x20, #XC_LAST]
    str x21, [x20, #XC_LAST]
    cbnz x9, 1f
    add x9, x20, #XC_HISTORY
1:  str x21, [x9]                   // XR_NEXT is 0
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- The answer

// xp_field(STR *, name, n): `name` and the text as JSON, if there is one
.p2align 2
xp_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x9, [x0]
    cbz x9, 9f
    mov x19, x0
    mov x0, x1
    mov x1, x2
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// xp_json(XC)
//   x19 XC  x20 XR
.p2align 2
xp_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY xp_j_open
    ldr x20, [x19, #XC_ISSUE]
    cbz x20, 1f
    FIELD I_ID, xp_j_asked
    SAY xp_j_comma
1:  SAY xp_j_all
    ldr x20, [x19, #XC_ALL]
2:  cbz x20, 3f
    FIELD EX_ISSUE, xp_j_issue
    FIELD EX_KIND, xp_j_kind
    FIELD EX_NAME, xp_j_name
    FIELD EX_PROVIDER, xp_j_provider
    FIELD EX_REASON, xp_j_reason
    FIELD EX_GRANTED_BY, xp_j_granted_by
    FIELD EX_GRANTED_AT, xp_j_granted_at
    FIELD EX_EXPIRES, xp_j_expires
    FIELD EX_ENDED_AT, xp_j_ended_at
    FIELD EX_ENDED_ACTION, xp_j_ended_action
    FIELD EX_ENDED_BY, xp_j_ended_by
    FIELD XR_STATE, xp_j_state
    SAY xp_j_close
    ldr x20, [x20, #XR_NEXT]
    cbz x20, 3f
    SAY xp_j_comma
    b 2b
3:  ldr x9, [x19, #XC_WITH_HISTORY]
    cbz x9, 8f
    SAY xp_j_history
    ldr x20, [x19, #XC_HISTORY]
4:  cbz x20, 8f
    SAY xp_j_id
    ldr x0, [x20, #XR_ID]
    bl SYM(out_i64)
    FIELD EH_ISSUE, xp_j_its_issue
    FIELD EH_KIND, xp_j_kind
    FIELD EH_NAME, xp_j_name
    FIELD EH_ACTION, xp_j_action
    FIELD EH_PROVIDER, xp_j_provider
    FIELD EH_REASON, xp_j_reason
    FIELD EH_ACTOR, xp_j_actor
    FIELD EH_EXPIRES, xp_j_expires
    FIELD EH_RECORDED, xp_j_recorded
    SAY xp_j_close
    ldr x20, [x20, #XR_NEXT]
    cbz x20, 8f
    SAY xp_j_comma
    b 4b
8:  SAY xp_j_end
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// xp_info(XC): what stands before a message of ctx.info, at a rich terminal
.p2align 2
xp_info:
    ldr x9, [x0, #XC_RICH]
    cbz x9, 9f
    b SYM(out_info)
9:  ret

// xp_text(XC) -> 0 or NOT_MINE. At a terminal the lines are the same, without colors
//   x19 XC  x20 XR
.p2align 2
xp_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x20, [x19, #XC_ALL]
    ldr x9, [x19, #XC_RICH]
    cbz x9, 24f
21: cbz x20, 24f                    // what rich does with a tab or a new line isn't ported, and only this column keeps them
    ldp x9, x10, [x20, #EX_EXPIRES]
    cbz x9, 23f
22: cbz x10, 23f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w11, w11, #9
    cmp w11, #1
    b.hi 22b
    mov x0, #NOT_MINE
    b 9f
23: ldr x20, [x20, #XR_NEXT]
    b 21b
24: ldr x20, [x19, #XC_ALL]
    cbnz x20, 2f
    mov x0, x19
    bl xp_info
    SAY xp_none
    ldr x20, [x19, #XC_ISSUE]
    cbz x20, 1f
    CLEAN I_ID
    SAY xp_dot
    b 5f
1:  SAY xp_here
    SAY xp_dot
    b 5f
2:  SAY xp_title
3:  SAY xp_in
    CLEAN EX_ISSUE
    SAY xp_on
    CLEAN EX_KIND
    SAY xp_quote
    CLEAN EX_NAME
    SAY xp_is
    CLEAN XR_STATE
    SAY xp_from
    CLEAN EX_PROVIDER
    ldr x9, [x20, #EX_EXPIRES]
    cbnz x9, 31f
    SAY xp_no_expiry
    b 32f
31: SAY xp_until
    ldp x0, x1, [x20, #EX_EXPIRES]
    mov x2, #1                      // this one is cleaned with the whole line, where tabs and new lines stay
    bl SYM(out_clean)
    SAY xp_close
32: ldr x9, [x20, #(EX_REASON + 8)]
    cbz x9, 33f
    SAY xp_dash
    CLEAN EX_REASON
33: SAY xp_nl
    ldr x20, [x20, #XR_NEXT]
    cbnz x20, 3b
5:  ldr x9, [x19, #XC_WITH_HISTORY]
    cbz x9, 8f
    SAY xp_nl
    ldr x20, [x19, #XC_HISTORY]
    cbnz x20, 6f
    mov x0, x19
    bl xp_info
    SAY xp_no_history
    b 8f
6:  SAY xp_history_title
7:  SAY xp_in
    CLEAN EH_RECORDED
    SAY xp_space
    CLEAN EH_ACTION
    SAY xp_on
    CLEAN EH_KIND
    SAY xp_quote
    CLEAN EH_NAME
    SAY xp_by
    CLEAN EH_ACTOR
    SAY xp_from
    CLEAN EH_PROVIDER
    SAY xp_close
    ldr x9, [x20, #EH_REASON]
    cbz x9, 71f                     // an empty one is told, too
    SAY xp_dash
    CLEAN EH_REASON
71: SAY xp_nl
    ldr x20, [x20, #XR_NEXT]
    cbnz x20, 7b
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

NOTE_STACK
