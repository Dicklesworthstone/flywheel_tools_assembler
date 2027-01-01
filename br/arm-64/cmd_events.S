// cmd_events.S (arm64): `br audit log` and `br audit summary` (cli/commands/audit.rs, storage/events.rs): what the database's `events` say.
// cmd_audit.S has the rest of `br audit`, and calls these two.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "db.h"

// An event
#define EV_NEXT 0          // the next older one
#define EV_DATE 8          // DATE
#define EV_ID 24           // i64
#define EV_TYPE 32         // STRs from here on. An address of 0: it has none
#define EV_ACTOR 48
#define EV_OLD 64
#define EV_NEW 80
#define EV_COMMENT 96
#define EV_AGENT 112
#define EV_HARNESS 128
#define EV_MODEL 144
#define EV_SIZE 160

// Somebody, and how often
#define AC_NEXT 0          // in the table: the next with a hash like this one's. Then: the next in the answer
#define AC_NAME 8          // STR
#define AC_NUMBERS 24      // u64 each: created, updated, closed, comments, all
#define NUMBERS 5
#define AC_ALL (AC_NUMBERS + 8 * (NUMBERS - 1))
#define AC_LATER 64        // the one that was seen next
#define AC_SIZE 80

// audit log
#define LG_LINE 0
#define LG_SETUP L_SIZE            // SETUP *
#define LG_ISSUE (LG_SETUP + 8)    // ISSUE *
#define LG_FIRST (LG_ISSUE + 8)    // EV *: the newest
#define LG_SIZE (LG_FIRST + 16)

// audit summary
#define SM_LINE 0
#define SM_SETUP L_SIZE
#define SM_DB (SM_SETUP + SU_SIZE)
#define SM_DAYS (SM_DB + DB_SIZE)
#define SM_SINCE (SM_DAYS + 8)                 // seconds, nanoseconds
#define SM_FIRST (SM_SINCE + 16)               // AC *: who was seen first, and then who comes first
#define SM_LAST (SM_FIRST + 8)
#define SM_ALL (SM_LAST + 8)                   // AC
#define SM_TABLE (SM_ALL + AC_SIZE)            // AC *, by the hash of the name
#define BUCKETS 1024
#define SM_SIZE (SM_TABLE + 8 * BUCKETS)

#define DAY 86400
#define FIRST_DAY 96465292 // days from the first date that br can have, -262143-01-01, to 1970. It panics if --days leads behind that

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// a piece of the panel's text, x19, in this style
.macro PIECE label, style:vararg
    mov x0, x19
    mov x1, #\style
    ADDR x2, \label
    mov x3, #\label\()_len
    bl SYM(txt_add)
.endm

// more of the same piece
.macro MORE label
    mov x0, x19
    ADDR x1, \label
    mov x2, #\label\()_len
    bl SYM(txt_put)
.endm

RODATA
TEXT_LIT ev_created, "created"
TEXT_LIT sm_no_day, "src/cli/commands/audit.rs:246:18:\n`DateTime - TimeDelta` overflowed"
TEXT_LIT ev_closed, "closed"
TEXT_LIT ev_updated, "updated"
TEXT_LIT ev_commented, "commented"

TEXT_LIT ev_j_issue, "{\"issue_id\":"
TEXT_LIT ev_j_events, ",\"events\":["
TEXT_LIT ev_j_id, "{\"id\":"
TEXT_LIT ev_j_next, ",{\"id\":"
TEXT_LIT ev_j_type, ",\"event_type\":"
TEXT_LIT ev_j_actor, ",\"actor\":"
TEXT_LIT ev_j_time, ",\"timestamp\":\""
TEXT_LIT ev_j_quote, "\""
TEXT_LIT ev_j_old, ",\"old_value\":"
TEXT_LIT ev_j_new, ",\"new_value\":"
TEXT_LIT ev_j_comment, ",\"comment\":"
TEXT_LIT ev_j_agent, ",\"agent_name\":"
TEXT_LIT ev_j_harness, ",\"harness\":"
TEXT_LIT ev_j_model, ",\"model\":"
TEXT_LIT ev_j_close, "}"
TEXT_LIT ev_j_end, "]}\n"

TEXT_LIT ev_title, "Audit Log: "
TEXT_LIT ev_line, "\n----------------------------------------\n"
TEXT_LIT ev_at, "@"
TEXT_LIT ev_two, "  "
TEXT_LIT ev_in, "   "
TEXT_LIT ev_arrow, " -> "
TEXT_LIT ev_arrow_rich, " \342\206\222 "       // →
TEXT_LIT ev_removed, "   Removed: "
TEXT_LIT ev_set, "   Set: "
TEXT_LIT ev_quote, "   \""
TEXT_LIT ev_quote_end, "\"\n"
TEXT_LIT ev_via, "   via"
TEXT_LIT ev_t_agent, " agent="
TEXT_LIT ev_t_harness, " harness="
TEXT_LIT ev_t_model, " model="
TEXT_LIT ev_nl, "\n"

TEXT_LIT sm_j_days, "{\"period_days\":"
TEXT_LIT sm_j_totals, ",\"totals\":{\"created\":"
TEXT_LIT sm_j_updated, ",\"updated\":"
TEXT_LIT sm_j_closed, ",\"closed\":"
TEXT_LIT sm_j_comments, ",\"comments\":"
TEXT_LIT sm_j_total, ",\"total\":"
TEXT_LIT sm_j_actors, "},\"actors\":["
TEXT_LIT sm_j_actor, "{\"actor\":"
TEXT_LIT sm_j_next, ",{\"actor\":"
TEXT_LIT sm_j_created, ",\"created\":"
TEXT_LIT ev_f_issue, "events row missing issue_id"
TEXT_LIT ev_f_type, "events row missing event_type for "
TEXT_LIT ev_f_actor, "events row missing actor for "
TEXT_LIT ev_f_date, "events row missing created_at for "
TEXT_LIT ev_f_bad, "Invalid event timestamp: "
TEXT_LIT sm_title, "Audit Summary (last "
TEXT_LIT sm_title_end, " days)"
TEXT_LIT sm_head, "Actor            Created  Updated   Closed Comments    Total\n"
TEXT_LIT sm_line, "-----------------------------------------------------------------\n"
TEXT_LIT sm_dash, "\342\224\200"               // ─
TEXT_LIT sm_total, "TOTAL"
TEXT_LIT sm_space, " "
TEXT

// ---- One row

// int64_t row_text(const DB_ROW *, uint64_t column, STR *out) -> 1 and the text, 0 and an address of 0 if there is none (or no text), or NOT_MINE
FN(row_text)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = DB_VAL
    mov x19, x2
    stp xzr, xzr, [x19]
    add x2, sp, #32
    bl SYM(record_column)
    tbnz x0, #63, 8f
    cbnz x0, 7f                     // a row from before this column was made
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    cbz x1, 1f
    stp x0, x1, [x19]
    bl SYM(k_utf8)
    cbz x0, 8f
    b 9f
1:  ADDR x0, ev_nl                  // an empty one is one, too
    stp x0, xzr, [x19]
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(row_text)

// ev_date(STR *, DATE *out) -> 0, NOT_MINE, or another number for what `br` can't read, which is also a text without a letter
.p2align 2
ev_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    // [sp, #16] = DB_VAL
    mov x9, #DB_VAL_TEXT
    ldp x10, x11, [x0]
    stp x9, x10, [sp, #16]
    str x11, [sp, #32]
    add x0, sp, #16
    bl SYM(row_date_of)
    ldp x29, x30, [sp], #48
    ret

// ev_stops(text, n, STR *): `br` ends with this text and that one, a configuration error. NOT_MINE, and main.S finds the error
//   x19 STR  x20 where it begins
.p2align 2
ev_stops:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    mov x19, x2
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    mov x0, x20
    add x1, sp, #32
    bl SYM(out_taken)
    ldp x0, x1, [sp, #32]
    bl SYM(error_config)
    mov x1, x20
    bl SYM(fault_keep)
    mov x0, #NOT_MINE
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

.macro STOPS text, str
    ADDR x0, \text
    mov x1, #\text\()_len
    add x2, sp, #\str
    bl ev_stops
.endm

// ev_kind(STR *): the kind of an event, in small letters
.p2align 2
ev_kind:
    ldp x9, x10, [x0]
1:  cbz x10, 9f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    cmp w11, #'_'
    b.eq 1b
    sub w12, w11, #'a'
    cmp w12, #25
    b.ls 1b
    mov x2, x0
    ldp x0, x1, [x2]
    b SYM(policy_uni_lower)
9:  ret

// ev_is(STR *, text, n) -> 1 if it is that text
.p2align 2
ev_is:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.ne 7f
    mov x0, x9
    b SYM(k_equal)
7:  mov x0, #0
    ret

// ev_log_row(row, LG): keeps the events of the issue, the newest first, and of the same moment the one with the higher number
//   x19 row  x20 LG  x21 EV
.p2align 2
ev_log_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR, [sp, #64] = STR of the issue
    mov x19, x0
    mov x20, x1
    mov x1, #1
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 9f
    cbz x0, 9f                      // it isn't the issue's
    ldr x9, [x20, #LG_ISSUE]
    ldp x1, x2, [x9, #I_ID]
    add x0, sp, #48
    bl ev_is
    cbz x0, 9f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #64]
    mov x0, #EV_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #EV_ID]
    mov x0, x19
    mov x1, #2
    add x2, x21, #EV_TYPE
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 71f
    mov x0, x19
    mov x1, #3
    add x2, x21, #EV_ACTOR
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 72f
    mov x0, x19
    mov x1, #7
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 73f
    add x0, sp, #48
    add x1, x21, #EV_DATE
    bl ev_date
    tbnz x0, #63, 8f
    cbnz x0, 74f
    mov x0, x19
    mov x1, #4
    add x2, x21, #EV_OLD
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, x19
    mov x1, #5
    add x2, x21, #EV_NEW
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, x19
    mov x1, #6
    add x2, x21, #EV_COMMENT
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, x19
    mov x1, #8
    add x2, x21, #EV_AGENT
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, x19
    mov x1, #9
    add x2, x21, #EV_HARNESS
    bl SYM(row_text)
    tbnz x0, #63, 8f
    mov x0, x19
    mov x1, #10
    add x2, x21, #EV_MODEL
    bl SYM(row_text)
    tbnz x0, #63, 8f
    add x0, x21, #EV_TYPE
    bl ev_kind
    // The rows come by their numbers: so it stands before the first one that isn't newer
    ldr x9, [x21, #EV_DATE]
    ldr w10, [x21, #(EV_DATE + 8)]
    add x11, x20, #LG_FIRST         // where the address of the next one stands
1:  ldr x12, [x11]
    cbz x12, 2f
    ldr x13, [x12, #EV_DATE]
    ldr w14, [x12, #(EV_DATE + 8)]
    cmp x13, x9
    b.lt 2f
    b.gt 11f
    cmp w14, w10
    b.ls 2f
11: add x11, x12, #EV_NEXT
    b 1b
2:  str x12, [x21, #EV_NEXT]
    str x21, [x11]
    mov x0, #0
    b 9f
71: STOPS ev_f_type, 64
    b 9f
72: STOPS ev_f_actor, 64
    b 9f
73: STOPS ev_f_date, 64
    b 9f
74: STOPS ev_f_bad, 48
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- br audit log

// int64_t cmd_audit_log(void)
//   x19 LG  x20 the issue  x21 EV
FN(cmd_audit_log)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x0, #LG_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_AUDIT_LOG
    add x1, x19, #LG_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    ldr w9, [x19, #(LG_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne 8f
    bl SYM(elsewhere_first)
    cbnz x0, 8f                     // elsewhere.S runs it there
    ldr x9, [x19, #(LG_LINE + L_WORDS)]
    ldr x0, [x9]
    add x1, x19, #LG_SETUP
    add x2, x19, #LG_ISSUE
    bl SYM(issue_asked)
    cbnz x0, 9f
    ldr x20, [x19, #LG_ISSUE]
    ADDR x9, SYM(g_ctx)             // with --no-db `br` makes a database of the file in memory, and that one has no events
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 1f
    ldr x0, [x19, #LG_SETUP]
    bl SYM(rows_open)
    cbnz x0, 8f
    ldr x9, [x19, #LG_SETUP]
    ldr x0, [x9, #SU_OPENED]
    ldr w1, [x0, #DB_ROOT_EVENTS]
    ADDR x2, ev_log_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 8f
1:  ldr x21, [x19, #LG_FIRST]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 3f
    tst x9, #F_QUIET
    b.ne 7f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbz x0, 2f
    add x0, x20, #I_ID
    mov x1, x21
    bl ev_panel
    b 9f
2:  add x0, x20, #I_ID
    mov x1, x21
    bl ev_plain
    b 7f
3:  add x0, x20, #I_ID
    mov x1, x21
    bl ev_json
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_audit_log)

// ev_field(STR *, name, n): `name` and the text as JSON, if there is one
.p2align 2
ev_field:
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

.macro FIELD at, name
    add x0, x20, #\at
    ADDR x1, \name
    mov x2, #\name\()_len
    bl ev_field
.endm

// ev_json(STR *id, EV *)
//   x19 id  x20 EV  x21 the first one
.p2align 2
ev_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x1
    SAY ev_j_issue
    ldp x0, x1, [x19]
    bl SYM(out_quoted)
    SAY ev_j_events
1:  cbz x20, 8f
    cmp x20, x21
    b.ne 2f
    SAY ev_j_id
    b 3f
2:  SAY ev_j_next
3:  ldr x0, [x20, #EV_ID]
    bl SYM(out_i64)
    FIELD EV_TYPE, ev_j_type
    FIELD EV_ACTOR, ev_j_actor
    SAY ev_j_time
    add x0, x20, #EV_DATE
    bl SYM(out_date)
    SAY ev_j_quote
    FIELD EV_OLD, ev_j_old
    FIELD EV_NEW, ev_j_new
    FIELD EV_COMMENT, ev_j_comment
    FIELD EV_AGENT, ev_j_agent
    FIELD EV_HARNESS, ev_j_harness
    FIELD EV_MODEL, ev_j_model
    SAY ev_j_close
    ldr x20, [x20, #EV_NEXT]
    b 1b
8:  SAY ev_j_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ev_when(DATE *, STR *out): 2026-01-02 03:04
.p2align 2
ev_when:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    bl SYM(write_date_str)          // a text of its own
    ldr x9, [x19]
    mov w10, #' '
    strb w10, [x9, #10]
    mov x10, #16
    str x10, [x19, #8]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ev_room(STR *, width) -> how many blanks fill it up to that many characters (leaf)
.p2align 2
ev_room:
    ldp x9, x10, [x0]
    mov x0, x1
1:  cbz x10, 9f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    and w11, w11, #0xc0
    cmp w11, #0x80
    b.eq 1b                         // not the first byte of a character
    cbz x0, 9f
    sub x0, x0, #1
    b 1b
9:  ret

// ev_blanks(n)
.p2align 2
ev_blanks:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  cbz x19, 9f
    SAY sm_space
    sub x19, x19, #1
    b 1b
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ev_clean(EV *): its texts without control characters, all but the kind
.p2align 2
ev_clean:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x0, x19, #EV_ACTOR
    bl SYM(text_clean)
    mov x20, #EV_OLD
1:  ldr x9, [x19, x20]
    cbz x9, 3f
    add x0, x19, x20
    cmp x20, #EV_COMMENT            // that one may have lines
    b.eq 2f
    bl SYM(text_clean)
    b 3f
2:  bl SYM(text_clean_lines)
3:  add x20, x20, #16
    cmp x20, #EV_SIZE
    b.lo 1b
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

.macro OUT at
    ldp x0, x1, [x20, #\at]
    bl SYM(out_bytes)
.endm

// ev_plain(STR *id, EV *)
//   x20 EV
.p2align 2
ev_plain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    mov x20, x1
    SAY ev_title
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    SAY ev_line
1:  cbz x20, 9f
    mov x0, x20
    bl ev_clean
    add x0, x20, #EV_DATE
    add x1, sp, #32
    bl ev_when
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    SAY ev_two
    SAY ev_at
    OUT EV_ACTOR
    add x0, x20, #EV_ACTOR
    mov x1, #10
    bl ev_room
    bl ev_blanks
    SAY ev_two
    OUT EV_TYPE
    SAY ev_nl
    ldr x9, [x20, #EV_OLD]
    cbz x9, 3f
    ldr x9, [x20, #EV_NEW]
    cbz x9, 2f
    SAY ev_in
    OUT EV_OLD
    SAY ev_arrow
    OUT EV_NEW
    SAY ev_nl
    b 4f
2:  SAY ev_removed
    OUT EV_OLD
    SAY ev_nl
    b 4f
3:  ldr x9, [x20, #EV_NEW]
    cbz x9, 4f
    SAY ev_set
    OUT EV_NEW
    SAY ev_nl
4:  ldr x9, [x20, #EV_COMMENT]
    cbz x9, 5f
    SAY ev_quote
    OUT EV_COMMENT
    SAY ev_quote_end
5:  ldr x9, [x20, #EV_AGENT]
    ldr x10, [x20, #EV_HARNESS]
    ldr x11, [x20, #EV_MODEL]
    orr x9, x9, x10
    orr x9, x9, x11
    cbz x9, 8f
    SAY ev_via
    ldr x9, [x20, #EV_AGENT]
    cbz x9, 6f
    SAY ev_t_agent
    OUT EV_AGENT
6:  ldr x9, [x20, #EV_HARNESS]
    cbz x9, 7f
    SAY ev_t_harness
    OUT EV_HARNESS
7:  ldr x9, [x20, #EV_MODEL]
    cbz x9, 71f
    SAY ev_t_model
    OUT EV_MODEL
71: SAY ev_nl
8:  SAY ev_nl
    ldr x20, [x20, #EV_NEXT]
    b 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ev_is_clean(STR *) -> 1 if it has no control characters. `br` gives some texts to the panel as they are, and what that does with such a
// character isn't ported
.p2align 2
ev_is_clean:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #40]
    ldp x19, x10, [x0]
    stp x19, x10, [sp, #16]
    add x0, sp, #16
    bl SYM(text_clean)              // such a text stays where it is
    ldr x9, [sp, #16]
    cmp x9, x19
    cset x0, eq
    ldr x19, [sp, #40]
    ldp x29, x30, [sp], #48
    ret

.macro PUT at
    mov x0, x19
    ldp x1, x2, [x20, #\at]
    bl SYM(txt_put)
.endm

// ev_panel(STR *id, EV *) -> 0 or NOT_MINE
//   x19 TXT  x20 EV  x21 id
.p2align 2
ev_panel:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    mov x21, x0
    mov x20, x1
    bl ev_is_clean
    cbz x0, 98f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    PIECE ev_nl, PC_PLAIN
1:  cbz x20, 8f
    add x0, x20, #EV_TYPE
    bl ev_is_clean
    cbz x0, 98f
    mov x0, x20
    bl ev_clean
    add x0, x20, #EV_DATE
    add x1, sp, #48
    bl ev_when
    mov x0, x19
    mov x1, #ST_DIM
    ldp x2, x3, [sp, #48]
    bl SYM(txt_add)
    PIECE ev_two, PC_PLAIN
    PIECE ev_at, ST_ACCENT
    PUT EV_ACTOR
    add x0, x20, #EV_ACTOR
    mov x1, #10
    bl ev_room
    mov x1, x0
    mov x0, x19
    bl SYM(txt_spaces)
    PIECE ev_two, PC_PLAIN
    add x0, x20, #EV_TYPE
    bl ev_style
    mov x1, x0
    mov x0, x19
    bl SYM(txt_open)
    PUT EV_TYPE
    add x0, x20, #EV_TYPE
    mov x1, #15
    bl ev_room
    mov x1, x0
    mov x0, x19
    bl SYM(txt_spaces)
    PIECE ev_nl, PC_PLAIN
    ldr x9, [x20, #EV_OLD]
    cbz x9, 3f
    ldr x9, [x20, #EV_NEW]
    cbz x9, 2f
    PIECE ev_in, ST_DIM
    PUT EV_OLD
    MORE ev_arrow_rich
    PUT EV_NEW
    b 31f
2:  PIECE ev_removed, ST_DIM
    PUT EV_OLD
    b 31f
3:  ldr x9, [x20, #EV_NEW]
    cbz x9, 4f
    PIECE ev_set, ST_DIM
    PUT EV_NEW
31: PIECE ev_nl, PC_PLAIN
4:  ldr x9, [x20, #EV_COMMENT]
    cbz x9, 5f
    PIECE ev_quote, ST_ITALIC
    PUT EV_COMMENT
    MORE ev_quote_end
5:  ldr x9, [x20, #EV_AGENT]
    ldr x10, [x20, #EV_HARNESS]
    ldr x11, [x20, #EV_MODEL]
    orr x9, x9, x10
    orr x9, x9, x11
    cbz x9, 72f
    PIECE ev_via, ST_DIM
    ldr x9, [x20, #EV_AGENT]
    cbz x9, 6f
    MORE ev_t_agent
    PUT EV_AGENT
6:  ldr x9, [x20, #EV_HARNESS]
    cbz x9, 7f
    MORE ev_t_harness
    PUT EV_HARNESS
7:  ldr x9, [x20, #EV_MODEL]
    cbz x9, 71f
    MORE ev_t_model
    PUT EV_MODEL
71: MORE ev_nl
72: PIECE ev_nl, PC_PLAIN
    ldr x20, [x20, #EV_NEXT]
    b 1b
8:  mov x20, x19                    // the title, one piece
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    MORE ev_title
    mov x0, x19
    ldp x1, x2, [x21]
    bl SYM(txt_put)
    mov x0, #ST_BOLD
    ldp x1, x2, [x19, #TX_P]
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 99f
98: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ev_style(STR *kind) -> ST_*, or PC_PLAIN
.p2align 2
ev_style:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ev_created
    mov x2, #ev_created_len
    bl ev_is
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, ev_closed
    mov x2, #ev_closed_len
    bl ev_is
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, ev_updated
    mov x2, #ev_updated_len
    bl ev_is
    cbnz x0, 3f
    mov x0, x19
    ADDR x1, ev_commented
    mov x2, #ev_commented_len
    bl ev_is
    cbnz x0, 4f
    mov x0, #PC_PLAIN
    b 9f
1:  mov x0, #ST_GREEN
    b 9f
2:  mov x0, #ST_INFO                // blue
    b 9f
3:  mov x0, #ST_YELLOW
    b 9f
4:  mov x0, #ST_DIM
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- br audit summary

// int64_t cmd_audit_summary(void). `br` doesn't look whether issues.jsonl has changed since: it counts what the database has
//   x19 SM
FN(cmd_audit_summary)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x0, #SM_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_AUDIT_SUMMARY
    add x1, x19, #SM_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    ldr w9, [x19, #(SM_LINE + L_NWORDS)]
    cbnz w9, 8f
    mov x0, x19
    bl sm_days
    cbnz x0, 9f
    add x0, x19, #SM_SETUP
    bl SYM(setup_open)
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 1f
    mov x0, #SET_SIZE               // a database in memory, made of the file: without events. But the file has to be one
    bl SYM(arena_alloc)
    mov x1, x0
    add x0, x19, #SM_SETUP
    bl SYM(issue_all)
    cbz x0, 2f
    add x0, x19, #SM_SETUP
    bl SYM(read_failed)
    b 9f
1:  mov x0, x19
    bl sm_read
    cbnz x0, 9f
2:  ldr x9, [x19, #SM_DAYS]
    cmn x9, #1
    b.ne 21f
    ADDR x0, sm_no_day
    mov x1, #sm_no_day_len
    bl SYM(panic_later)
    b 9f
21: mov x0, x19
    bl sm_sort
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 4f
    tst x9, #F_QUIET
    b.ne 7f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbz x0, 3f
    mov x0, x19
    bl sm_panel
    b 9f
3:  mov x0, x19
    bl sm_plain
    b 7f
4:  mov x0, x19
    bl sm_json
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(cmd_audit_summary)

// sm_days(SM) -> 0 or NOT_MINE: --days, and since when that is
.p2align 2
sm_days:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #SM_LINE
    mov w1, #OPT_DAYS
    bl SYM(line_value)
    mov x9, #30
    cbz x0, 4f
    ldrb w10, [x0]
    cmp w10, #'+'
    b.ne 1f
    add x0, x0, #1
1:  ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_NOW_SEC]
    tbnz x10, #63, 8f
    NUMBER w12, DAY
    udiv x12, x10, x12
    NUMBER w9, FIRST_DAY
    add x12, x12, x9                // the most
    mov x9, #0
    mov x11, #10
    ldrb w10, [x0]
    cbz w10, 8f
2:  ldrb w10, [x0], #1
    cbz w10, 3f
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 8f
    madd x9, x9, x11, x10
    lsr x10, x9, #32
    cbz x10, 2b
    b 8f
3:  cmp x9, x12
    b.ls 4f
    mov x9, #-1                     // chrono has no such day, and br asks for it when it has read the events
    str x9, [x19, #SM_DAYS]
    mov x0, #0
    b 9f
4:  str x9, [x19, #SM_DAYS]
    ADDR x10, SYM(g_ctx)
    ldp x10, x11, [x10, #CTX_NOW_SEC]
    NUMBER w12, DAY
    msub x10, x9, x12, x10
    add x12, x19, #SM_SINCE
    stp x10, x11, [x12]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_read(SM) -> 0 or NOT_MINE: the database as it is
//   x19 SM  x20 DB
.p2align 2
sm_read:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x20, x19, #SM_DB
    add x0, x19, #SM_SETUP
    bl SYM(read_watch)
    ldr x0, [x19, #(SM_SETUP + SU_DB)]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 8f
    mov x0, x20
    bl SYM(db_unmerged)
    cbnz x0, 8f
    mov x0, x20                     // and loads its settings before it answers
    ldr w1, [x20, #DB_ROOT_CONFIG]
    bl SYM(damage_is_zero_page)
    cbnz x0, 8f
    mov x0, x20                     // `br` opens these two at its start
    ldr w1, [x20, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x20
    add x1, x19, #SM_SETUP
    bl SYM(mend_look)
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_EVENTS]
    ADDR x2, sm_row
    mov x3, x19
    bl SYM(tree_walk)
    cbz x0, 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_row(row, SM): counts it
//   x19 row  x20 SM  x21 AC
.p2align 2
sm_row:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = kind, [sp, #64] = actor, [sp, #80] = a text, [sp, #96] = DATE, [sp, #112] = the issue
    mov x19, x0
    mov x20, x1
    mov x1, #1                      // an event without one of these stops `br`, whenever it was
    add x2, sp, #112
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 70f
    mov x0, x19
    mov x1, #2
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 71f
    mov x0, x19
    mov x1, #3
    add x2, sp, #64
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 72f
    mov x0, x19
    mov x1, #7
    add x2, sp, #80
    bl SYM(row_text)
    tbnz x0, #63, 8f
    cbz x0, 73f
    add x0, sp, #80
    add x1, sp, #96
    bl ev_date
    tbnz x0, #63, 8f
    cbnz x0, 74f
    add x9, x20, #SM_SINCE
    ldp x9, x10, [x9]
    ldr x11, [sp, #96]
    ldr w12, [sp, #104]
    cmp x11, x9
    b.lt 7f
    b.gt 1f
    cmp x12, x10
    b.lo 7f
1:  add x0, sp, #48
    bl ev_kind
    mov x0, x20
    add x1, sp, #64
    bl sm_actor
    mov x21, x0
    mov x19, #0                     // which number counts it
    add x0, sp, #48
    ADDR x1, ev_created
    mov x2, #ev_created_len
    bl ev_is
    cbnz x0, 2f
    mov x19, #2
    add x0, sp, #48
    ADDR x1, ev_closed
    mov x2, #ev_closed_len
    bl ev_is
    cbnz x0, 2f
    mov x19, #3
    add x0, sp, #48
    ADDR x1, ev_commented
    mov x2, #ev_commented_len
    bl ev_is
    cbnz x0, 2f
    mov x19, #1
2:  mov x0, x21
    bl sm_one_more
    mov x0, x21
    mov x21, x19
    mov x19, #(NUMBERS - 1)
    bl sm_one_more
    add x0, x20, #SM_ALL
    bl sm_one_more
    mov x19, x21
    add x0, x20, #SM_ALL
    bl sm_one_more
7:  mov x0, #0
    b 9f
70: STOPS ev_f_issue, 112
    b 9f
71: STOPS ev_f_type, 112
    b 9f
72: STOPS ev_f_actor, 112
    b 9f
73: STOPS ev_f_date, 112
    b 9f
74: STOPS ev_f_bad, 80
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// sm_one_more(AC), x19 = which number (leaf)
.p2align 2
sm_one_more:
    add x9, x0, #AC_NUMBERS
    ldr x10, [x9, x19, lsl #3]
    add x10, x10, #1
    str x10, [x9, x19, lsl #3]
    ret

// sm_actor(SM, STR *name) -> AC *
//   x19 SM  x20 name  x21 AC  x22 where its address stands
.p2align 2
sm_actor:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x20]
    bl SYM(k_hash)
    and x9, x0, #(BUCKETS - 1)
    NUMBER w10, SM_TABLE
    add x22, x19, x10
    add x22, x22, x9, lsl #3
1:  ldr x21, [x22]
    cbz x21, 2f
    add x0, x21, #AC_NAME
    ldp x1, x2, [x20]
    bl ev_is
    cbnz x0, 9f
    add x22, x21, #AC_NEXT
    b 1b
2:  mov x0, #AC_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x21, [x22]
    ldp x9, x10, [x20]
    stp x9, x10, [x21, #AC_NAME]
    add x9, x19, #SM_FIRST
    ldp x10, x11, [x9]              // the first, and the last
    cbz x10, 3f
    str x21, [x11, #AC_LATER]
    stp x10, x21, [x9]
    b 9f
3:  stp x21, x21, [x9]
9:  mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sm_sort(SM): who has the most comes first. Those with as many as another `br` has in no order at all, since they come from a HashMap: here
// they stand as they were seen (leaf)
.p2align 2
sm_sort:
    add x0, x0, #SM_FIRST
    ldr x9, [x0]
    str xzr, [x0]
1:  cbz x9, 9f
    ldr x10, [x9, #AC_LATER]
    ldr x11, [x9, #AC_ALL]
    mov x12, x0                     // where the address of the next one stands
2:  ldr x13, [x12]
    cbz x13, 3f
    ldr x14, [x13, #AC_ALL]
    cmp x14, x11
    b.lo 3f
    add x12, x13, #AC_NEXT
    b 2b
3:  str x13, [x9, #AC_NEXT]
    str x9, [x12]
    mov x9, x10
    b 1b
9:  ret

// sm_numbers_json(u64[NUMBERS]): the last four, behind the name of the first
.p2align 2
sm_numbers_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19]
    bl SYM(out_u64)
    SAY sm_j_updated
    ldr x0, [x19, #8]
    bl SYM(out_u64)
    SAY sm_j_closed
    ldr x0, [x19, #16]
    bl SYM(out_u64)
    SAY sm_j_comments
    ldr x0, [x19, #24]
    bl SYM(out_u64)
    SAY sm_j_total
    ldr x0, [x19, #32]
    bl SYM(out_u64)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_json(SM)
//   x19 SM, then the first  x20 AC
.p2align 2
sm_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY sm_j_days
    ldr x0, [x19, #SM_DAYS]
    bl SYM(out_u64)
    SAY sm_j_totals
    add x0, x19, #(SM_ALL + AC_NUMBERS)
    bl sm_numbers_json
    SAY sm_j_actors
    ldr x20, [x19, #SM_FIRST]
    mov x19, x20
1:  cbz x20, 8f
    cmp x20, x19
    b.ne 2f
    SAY sm_j_actor
    b 3f
2:  SAY sm_j_next
3:  ldp x0, x1, [x20, #AC_NAME]
    bl SYM(out_quoted)
    SAY sm_j_created
    add x0, x20, #AC_NUMBERS
    bl sm_numbers_json
    SAY ev_j_close
    ldr x20, [x20, #AC_NEXT]
    b 1b
8:  SAY ev_j_end
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_cells(u64 *, count, to) -> behind them: each a blank, and the number at the right end of eight places (leaf)
.p2align 2
sm_cells:
    mov x15, #10
1:  cbz x1, 9f
    ldr x9, [x0], #8
    sub x1, x1, #1
    mov x10, #1                     // its digits
    mov x11, x9
2:  udiv x11, x11, x15
    cbz x11, 3f
    add x10, x10, #1
    b 2b
3:  mov w12, #' '
    strb w12, [x2], #1
    mov x13, x10
4:  cmp x13, #8
    b.hs 5f
    strb w12, [x2], #1
    add x13, x13, #1
    b 4b
5:  add x2, x2, x10
    mov x13, x2
6:  udiv x11, x9, x15
    msub x14, x11, x15, x9
    add w14, w14, #'0'
    sub x13, x13, #1
    strb w14, [x13]
    mov x9, x11
    cbnz x9, 6b
    b 1b
9:  mov x0, x2
    ret

// sm_plain(SM)
//   x19 SM  x20 AC
.p2align 2
sm_plain:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    SAY sm_title
    ldr x0, [x19, #SM_DAYS]
    bl SYM(out_u64)
    SAY sm_title_end
    SAY ev_nl
    SAY sm_head
    SAY sm_line
    ldr x20, [x19, #SM_FIRST]
1:  cbz x20, 2f
    mov x0, x20
    bl sm_plain_row
    ldr x20, [x20, #AC_NEXT]
    b 1b
2:  SAY sm_line
    add x0, x19, #SM_ALL
    ADDR x9, sm_total
    mov x10, #sm_total_len
    stp x9, x10, [x0, #AC_NAME]
    bl sm_plain_row
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_plain_row(AC)
.p2align 2
sm_plain_row:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    str x20, [sp, #16]
    // [sp, #32] = the numbers
    mov x20, x0
    OUT AC_NAME
    add x0, x20, #AC_NAME
    mov x1, #15
    bl ev_room
    bl ev_blanks
    add x0, x20, #AC_NUMBERS
    mov x1, #NUMBERS
    add x2, sp, #32
    bl sm_cells
    mov w9, #'\n'
    strb w9, [x0], #1
    add x9, sp, #32
    sub x1, x0, x9
    mov x0, x9
    bl SYM(out_bytes)
    ldr x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// sm_panel(SM) -> 0 or NOT_MINE
//   x19 TXT  x20 AC  x21 SM
.p2align 2
sm_panel:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = the numbers
    mov x21, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    PIECE sm_head, ST_BOLD
    mov x0, x19
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x20, #60
1:  MORE sm_dash
    subs x20, x20, #1
    b.ne 1b
    MORE ev_nl
    ldr x20, [x21, #SM_FIRST]
2:  cbz x20, 3f
    add x0, x20, #AC_NAME           // `br` gives it to the panel as it is
    bl ev_is_clean
    cbz x0, 98f
    mov x0, x19
    mov x1, #ST_ACCENT
    bl SYM(txt_open)
    PUT AC_NAME
    add x0, x20, #AC_NAME
    mov x1, #15
    bl ev_room
    mov x1, x0
    mov x0, x19
    bl SYM(txt_spaces)
    add x0, x20, #AC_NUMBERS
    mov x1, #(NUMBERS - 1)
    add x2, sp, #48
    bl sm_cells
    mov w9, #' '
    strb w9, [x0], #1
    add x2, sp, #48
    sub x3, x0, x2
    mov x0, x19
    mov x1, #PC_PLAIN
    bl SYM(txt_add)
    add x0, x20, #AC_ALL
    mov x1, #1
    add x2, sp, #48
    bl sm_cells
    mov w9, #'\n'
    strb w9, [x0], #1
    add x2, sp, #49                 // without its blank
    sub x3, x0, x2
    mov x0, x19
    mov x1, #ST_BOLD
    bl SYM(txt_add)
    ldr x20, [x20, #AC_NEXT]
    b 2b
3:  PIECE ev_nl, PC_PLAIN
    PIECE sm_total, ST_BOLD
    mov x0, x19
    mov x1, #(15 - sm_total_len)
    bl SYM(txt_spaces)
    add x0, x21, #(SM_ALL + AC_NUMBERS)
    mov x1, #NUMBERS
    add x2, sp, #48
    bl sm_cells
    add x2, sp, #48
    sub x3, x0, x2
    mov x0, x19
    mov x1, #ST_BOLD
    bl SYM(txt_add)
    mov x20, x19                    // the title, one piece
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    MORE sm_title
    mov x0, x19
    ldr x1, [x21, #SM_DAYS]
    bl SYM(txt_number)
    MORE sm_title_end
    mov x0, #ST_BOLD
    ldp x1, x2, [x19, #TX_P]
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 99f
98: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
