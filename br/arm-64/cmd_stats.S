// cmd_stats.S (arm64): `br stats`, which is also `br status` (cli/commands/stats.rs).
#include "asm.h"
#include "layout.h"
#include "parts.h"
#include "line.h"
#include "panel.h"
#include "asked.h"
#include "git.h"

// The numbers of the summary, u64 each, in the order of the JSON
#define N_TOTAL 0
#define N_OPEN 8
#define N_PROGRESS 16
#define N_CLOSED 24
#define N_BLOCKED 32
#define N_DEFERRED 40
#define N_DRAFT 48
#define N_READY 56
#define N_TOMBSTONES 64
#define N_PINNED 72
#define N_EPICS 80
#define NUMBERS 11

#define SX_LINE 0
#define SX_SETUP L_SIZE
#define SX_SET (SX_SETUP + SU_SIZE)
#define SX_NUMBERS (SX_SET + SET_SIZE)
#define SX_LEAD (SX_NUMBERS + NUMBERS * 8)     // u64: 1 if there is a lead time, and then
#define SX_HOURS (SX_LEAD + 8)                 // its f64
#define SX_LEADS (SX_LEAD + 16)                // i64: all lead times together
#define SX_NLEADS (SX_LEAD + 24)               // u64
#define SX_BY (SX_LEAD + 32)                   // four times: TALLY *, or 0 if it wasn't asked for, and how many
#define SX_MARKS (SX_BY + 64)                  // u8[]: blocked_marks
#define SX_HAS_ACTIVITY (SX_MARKS + 8)         // u64
#define SX_ACTIVITY (SX_MARKS + 16)
#define SX_LIMITS (SX_ACTIVITY + AC_SIZE)     // the rows of limits.S, and how many
#define SX_SIZE (SX_LIMITS + 16)

// SX_BY, in the order in which they are printed
#define BY_TYPE 0
#define BY_PRIORITY 1
#define BY_ASSIGNEE 2
#define BY_LABEL 3
#define BYS 4

#define BAR 24             // cells
#define HOUR 3600
#define NAME_CELLS 12

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// A line of the text form: words, and where the number is
.macro SX_ROW label, at, always:vararg
    .quad \label
    .long \label\()_len
    .short \at, \always
.endm

RODATA
TEXT_LIT sx_open, "open"
TEXT_LIT sx_in_progress, "in_progress"
TEXT_LIT sx_closed, "closed"
TEXT_LIT sx_blocked, "blocked"
TEXT_LIT sx_deferred, "deferred"
TEXT_LIT sx_draft, "draft"
TEXT_LIT sx_tombstone, "tombstone"
TEXT_LIT sx_pinned, "pinned"
TEXT_LIT sx_epic, "epic"
TEXT_LIT sx_chore, "chore"
TEXT_LIT sx_unassigned, "(unassigned)"
TEXT_LIT sx_no_labels, "(no labels)"
sx_priorities: .ascii "P0P1P2P3P4"

TEXT_LIT sx_js_total, "{\"summary\":{\"total_issues\":"
TEXT_LIT sx_js_open, ",\"open_issues\":"
TEXT_LIT sx_js_progress, ",\"in_progress_issues\":"
TEXT_LIT sx_js_closed, ",\"closed_issues\":"
TEXT_LIT sx_js_blocked, ",\"blocked_issues\":"
TEXT_LIT sx_js_deferred, ",\"deferred_issues\":"
TEXT_LIT sx_js_draft, ",\"draft_issues\":"
TEXT_LIT sx_js_ready, ",\"ready_issues\":"
TEXT_LIT sx_js_tombstones, ",\"tombstone_issues\":"
TEXT_LIT sx_js_pinned, ",\"pinned_issues\":"
TEXT_LIT sx_js_epics, ",\"epics_eligible_for_closure\":"
TEXT_LIT sx_js_hours, ",\"average_lead_time_hours\":"
TEXT_LIT sx_js_brace, "}"
TEXT_LIT sx_js_parts, ",\"breakdowns\":["
TEXT_LIT sx_js_comma, ","
TEXT_LIT sx_js_part, "{\"dimension\":\""
TEXT_LIT sx_js_counts, "\",\"counts\":["
TEXT_LIT sx_js_key, "{\"key\":"
TEXT_LIT sx_js_count, ",\"count\":"
TEXT_LIT sx_js_part_end, "]}"
TEXT_LIT sx_js_parts_end, "]"
TEXT_LIT sx_js_activity, ",\"recent_activity\":"
TEXT_LIT sx_js_limits, ",\"capacity\":"
TEXT_LIT sx_js_end, "}\n"

TEXT_LIT sx_t_head, "\360\237\223\212 Issue Database Status\n\nSummary:\n"   // 📊
TEXT_LIT sx_t_total, "  Total Issues:           "
TEXT_LIT sx_t_open, "  Open:                   "
TEXT_LIT sx_t_progress, "  In Progress:            "
TEXT_LIT sx_t_blocked, "  Blocked:                "
TEXT_LIT sx_t_closed, "  Closed:                 "
TEXT_LIT sx_t_ready, "  Ready to Work:          "
TEXT_LIT sx_t_deferred, "  Deferred:               "
TEXT_LIT sx_t_tombstones, "  Tombstones:             "
TEXT_LIT sx_t_pinned, "  Pinned:                 "
TEXT_LIT sx_t_epics, "  Epics ready to close:   "
TEXT_LIT sx_t_extended, "\nExtended:\n"
TEXT_LIT sx_t_lead, "  Avg Lead Time:          "
TEXT_LIT sx_t_days, " days\n"
TEXT_LIT sx_t_hours, " hours\n"
TEXT_LIT sx_t_deleted, "  Deleted:                "
TEXT_LIT sx_t_deleted_end, " (tombstones)\n"
TEXT_LIT sx_t_by, "\nBy "
TEXT_LIT sx_t_by_end, ":\n"
TEXT_LIT sx_t_indent, "  "
TEXT_LIT sx_t_colon, ": "
TEXT_LIT sx_new_line, "\n"
TEXT_LIT sx_t_activity, "\nRecent Activity (last "
TEXT_LIT sx_t_activity_end, " hours):\n"
TEXT_LIT sx_t_commits, "  Commits:                "
TEXT_LIT sx_t_changes, "  Total Changes:          "
TEXT_LIT sx_t_created, "  Issues Created:         "
TEXT_LIT sx_t_done, "  Issues Closed:          "
TEXT_LIT sx_t_reopened, "  Issues Reopened:        "
TEXT_LIT sx_t_updated, "  Issues Updated:         "
TEXT_LIT sx_t_foot, "\nFor more details, use 'br list' to see individual issues.\n"

TEXT_LIT sx_type, "type"
TEXT_LIT sx_priority, "priority"
TEXT_LIT sx_assignee, "assignee"
TEXT_LIT sx_label, "label"

TEXT_LIT sx_title, "Project Health"
sx_overview:               // how many issues are there, ready, blocked
    T_STYLE ST_SECTION
    .ascii "\360\237\223\212 Overview\n"           // 📊
    T_STYLE ST_DIM
    .ascii "   Total: "
    T_STYLE ST_BOLD
    T_NUMBER 0
    T_STYLE ST_DIM
    .ascii "    Ready: "
    T_STYLE ST_SUCCESS
    T_NUMBER 1
    T_STYLE ST_SUCCESS
    .ascii " \342\234\223"                         // ✓
    T_STYLE ST_DIM
    .ascii "    Blocked: "
    T_STYLE ST_WARNING
    T_NUMBER 2
    T_END
sx_warned:
    T_STYLE ST_WARNING
    .ascii " \342\232\240"                         // ⚠
    T_END
sx_by_status:
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_SECTION
    .ascii "\360\237\223\210 By Status\n"          // 📈
    T_END
sx_by:                     // STR what
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_SECTION
    .ascii "\360\237\223\210 By "
    T_ARG 0
    .ascii "\n"
    T_END
sx_after_bar:              // u64 how many. spaces before it are out already
    T_NUMBER 0
    .ascii " ("
    T_NUMBER 1
    .ascii "%)"
    T_PLAIN
    .ascii "\n"
    T_END
sx_act:                    // the hours, commits
    T_STYLE ST_SECTION
    .ascii "\360\237\223\205 Activity (last "      // 📅
    T_NUMBER 0
    .ascii " hours)\n"
    T_STYLE ST_DIM
    .ascii "   Commits: "
    T_PLAIN
    T_NUMBER 1
    T_END
sx_act_changes:
    T_STYLE ST_DIM
    .ascii "    Changes: "
    T_PLAIN
    T_NUMBER 0
    T_END
sx_health:
    T_STYLE ST_WARNING
    .ascii "\342\232\240 Health Warnings\n"
    T_END
sx_many_blocked:
    T_STYLE ST_WARNING
    .ascii "   \342\200\242 "                      // •
    T_PLAIN
    T_NUMBER 0
    .ascii " issues blocked\n"
    T_END
sx_one_epic:
    T_STYLE ST_WARNING
    .ascii "   \342\200\242 "
    T_PLAIN
    .ascii "1 epic ready to close\n"
    T_END
sx_many_epics:
    T_STYLE ST_WARNING
    .ascii "   \342\200\242 "
    T_PLAIN
    T_NUMBER 0
    .ascii " epics ready to close\n"
    T_END
sx_many_deferred:
    T_STYLE ST_WARNING
    .ascii "   \342\200\242 "
    T_PLAIN
    T_NUMBER 0
    .ascii " issues deferred\n"
    T_END

TEXT_LIT sx_b_open, "Open"
TEXT_LIT sx_b_progress, "In Progress"
TEXT_LIT sx_b_blocked, "Blocked"
TEXT_LIT sx_b_closed, "Closed"
sx_full: .ascii "\342\226\210"                     // █
sx_empty: .ascii "\342\226\221"                    // ░

RELRO
.p2align 3
sx_states:                 // a status, and which number it is
    SX_ROW sx_open, N_OPEN, 0
    SX_ROW sx_in_progress, N_PROGRESS, 0
    SX_ROW sx_closed, N_CLOSED, 0
    SX_ROW sx_blocked, N_BLOCKED, 0
    SX_ROW sx_deferred, N_DEFERRED, 0
    SX_ROW sx_draft, N_DRAFT, 0
    SX_ROW sx_tombstone, N_TOMBSTONES, 0
    SX_ROW sx_pinned, N_PINNED, 0
sx_states_end:
sx_json:
    SX_ROW sx_js_total, N_TOTAL, 0
    SX_ROW sx_js_open, N_OPEN, 0
    SX_ROW sx_js_progress, N_PROGRESS, 0
    SX_ROW sx_js_closed, N_CLOSED, 0
    SX_ROW sx_js_blocked, N_BLOCKED, 0
    SX_ROW sx_js_deferred, N_DEFERRED, 0
    SX_ROW sx_js_draft, N_DRAFT, 0
    SX_ROW sx_js_ready, N_READY, 0
    SX_ROW sx_js_tombstones, N_TOMBSTONES, 0
    SX_ROW sx_js_pinned, N_PINNED, 0
    SX_ROW sx_js_epics, N_EPICS, 0
sx_json_end:
sx_rows:                   // 1: also if it is 0
    SX_ROW sx_t_total, N_TOTAL, 1
    SX_ROW sx_t_open, N_OPEN, 1
    SX_ROW sx_t_progress, N_PROGRESS, 1
    SX_ROW sx_t_blocked, N_BLOCKED, 1
    SX_ROW sx_t_closed, N_CLOSED, 1
    SX_ROW sx_t_ready, N_READY, 1
    SX_ROW sx_t_deferred, N_DEFERRED, 0
    SX_ROW sx_t_tombstones, N_TOMBSTONES, 0
    SX_ROW sx_t_pinned, N_PINNED, 0
    SX_ROW sx_t_epics, N_EPICS, 0
sx_rows_end:
sx_act_rows:
    SX_ROW sx_t_commits, AC_COMMITS, 1
    SX_ROW sx_t_changes, AC_TOTAL, 1
    SX_ROW sx_t_created, AC_CREATED, 1
    SX_ROW sx_t_done, AC_CLOSED, 1
    SX_ROW sx_t_reopened, AC_REOPENED, 1
    SX_ROW sx_t_updated, AC_UPDATED, 1
sx_act_rows_end:
sx_bys:                    // by BY_*: what it is called, and the option
    SX_ROW sx_type, OPT_BY_TYPE, 0
    SX_ROW sx_priority, OPT_BY_PRIORITY, 0
    SX_ROW sx_assignee, OPT_BY_ASSIGNEE, 0
    SX_ROW sx_label, OPT_BY_LABEL, 0
sx_bars:                   // words, and the number. The style is in sx_styles
    SX_ROW sx_b_open, N_OPEN, ST_GREEN
    SX_ROW sx_b_progress, N_PROGRESS, ST_WARNING
    SX_ROW sx_b_blocked, N_BLOCKED, ST_RED
    SX_ROW sx_b_closed, N_CLOSED, ST_MUTED
sx_bars_end:

TEXT

// sx_is(p, n, q, m) -> 1 if they are the same text
sx_is:
    cmp x1, x3
    b.eq 1f
    mov x0, #0
    ret
1:  mov x9, x1
    mov x1, x2
    mov x2, x9
    b SYM(k_equal)

// sx_state(const ISSUE *) -> which number counts this status, or -1
.p2align 2
sx_state:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0, #I_STATUS]
    ADDR x21, sx_states
1:  mov x0, x19
    mov x1, x20
    ldr x2, [x21]
    ldr w3, [x21, #8]
    bl sx_is
    cbnz x0, 2f
    add x21, x21, #16
    ADDR x9, sx_states_end
    cmp x21, x9
    b.lo 1b
    mov x0, #-1
    b 9f
2:  ldrh w0, [x21, #12]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sx_lead(STATS *, const ISSUE *) -> 0 or NOT_MINE: the whole hours from its making to its closing
.p2align 2
sx_lead:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = DATE
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #I_UPDATED_SEC]   // a closed one without that date was closed when it was changed last (sync/mod.rs normalize_issue)
    ldr w10, [x20, #I_UPDATED_NS]
    ldp x0, x1, [x20, #I_CLOSED_AT]
    cbnz x1, .Lsx_date
    ldr w11, [x20, #I_BITS]
    tbz w11, #6, 0f                 // IB_ODD: a row without the date doesn't count
    mov x0, #0
    b 9f
.Lsx_date:
    add x2, sp, #32
    bl SYM(date_read)
    cbnz x0, 7f
    ldr x9, [sp, #32]
    ldr w10, [sp, #40]
0:  ldr x11, [x20, #I_CREATED_SEC]
    ldr w12, [x20, #I_CREATED_NS]
    subs x9, x9, x11
    b.lt 1f
    cmp w10, w12                    // from earlier to later: a part of a second doesn't count
    b.hs 2f
    cbz x9, 2f
    sub x9, x9, #1
    b 2f
1:  cmp w10, w12                    // and the other way round, too
    b.ls 2f
    add x9, x9, #1
2:  cmp x9, #0
    cneg x10, x9, lt
    mov x11, #HOUR
    udiv x10, x10, x11
    cmp x9, #0
    cneg x10, x10, lt
    ldp x11, x12, [x19, #SX_LEADS]
    add x11, x11, x10
    add x12, x12, #1
    stp x11, x12, [x19, #SX_LEADS]
    mov x0, #0
    b 9f
7:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sx_is_later(const ISSUE *) -> 1 if it is deferred to a later moment than now, 0, or NOT_MINE
.p2align 2
sx_is_later:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldp x9, x10, [x0, #I_DEFER_UNTIL]
    cbz x10, 1f
    mov x0, x9
    mov x1, x10
    add x2, sp, #16
    bl SYM(date_read)
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldp x9, x10, [x9, #CTX_NOW_SEC]
    ldr x11, [sp, #16]
    ldr w12, [sp, #24]
    cmp x11, x9
    b.lt 1f
    b.gt 2f
    cmp x12, x10
    b.hi 2f
1:  mov x0, #0
    b 9f
2:  mov x0, #1
    b 9f
7:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #32
    ret

// sx_count(STATS *) -> 0 or NOT_MINE: the summary
//   x19 STATS  x20 the issue  x21 how many are left  x22 marks  x23 could any be ready?  x24 epics: u32 children, u32 closed ones
.p2align 2
sx_count:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    add x0, x19, #SX_SETUP
    add x1, x19, #SX_SET
    add x2, x19, #SX_MARKS
    bl SYM(blocked_marks)
    cbnz x0, 9f
    ldr x22, [x19, #SX_MARKS]
    ldp x20, x21, [x19, #(SX_SET + S_ISSUES)]
    cbz x21, 8f
    mov x0, x19
    bl sx_children
    mov x24, x0
    mov x23, #0
1:  mov x0, x20
    bl sx_state
    mov x25, x0
    tbnz x0, #63, 2f
    cmp x25, #N_BLOCKED             // these are counted below, and who is blocked by another issue
    b.eq 2f
    cmp x25, #N_PINNED              // these too
    b.eq 2f
    add x9, x19, #SX_NUMBERS
    ldr x10, [x9, x25]
    add x10, x10, #1
    str x10, [x9, x25]
2:  add x9, x19, #SX_NUMBERS
    ldr w11, [x20, #I_BITS]
    cmp x25, #N_TOMBSTONES
    b.eq 3f
    ldr x10, [x9, #N_TOTAL]
    add x10, x10, #1
    str x10, [x9, #N_TOTAL]
3:  cmp x25, #N_PINNED
    b.eq 31f
    tst w11, #IB_PINNED
    b.eq 4f
31: ldr x10, [x9, #N_PINNED]
    add x10, x10, #1
    str x10, [x9, #N_PINNED]
4:  tst w11, #IB_TERMINAL
    b.ne 5f
    ldrb w12, [x22]
    and w12, w12, #1
    cmp x25, #N_BLOCKED
    csinc w12, w12, wzr, ne
    ldr x10, [x9, #N_BLOCKED]
    add x10, x10, x12
    str x10, [x9, #N_BLOCKED]
    tst w11, #IB_TEMPLATE
    b.ne 5f
    ldp w12, w13, [x24]             // an epic whose children are all closed
    cbz w12, 5f
    cmp w12, w13
    b.ne 5f
    ldp x0, x1, [x20, #I_TYPE]
    ADDR x2, sx_epic
    mov x3, #sx_epic_len
    bl sx_is
    add x9, x19, #SX_NUMBERS
    ldr x10, [x9, #N_EPICS]
    add x10, x10, x0
    str x10, [x9, #N_EPICS]
5:  cmp x25, #N_CLOSED
    b.ne 6f
    mov x0, x19
    mov x1, x20
    bl sx_lead
    cbnz x0, 9f
6:  cmp x25, #N_OPEN
    b.ne 7f
    ldr w11, [x20, #I_BITS]
    tst w11, #(IB_WISP | IB_PINNED | IB_TEMPLATE)
    b.ne 7f
    mov x0, x20
    bl sx_is_later
    tbnz x0, #63, 9f
    cbnz x0, 7f
    mov x23, #1
    ldrb w12, [x22]
    cbnz w12, 7f
    ldr x10, [x19, #(SX_NUMBERS + N_READY)]
    add x10, x10, #1
    str x10, [x19, #(SX_NUMBERS + N_READY)]
7:  add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    add x24, x24, #8
    subs x21, x21, #1
    b.ne 1b
    cbz x23, 8f
    bl SYM(line_cmd_id)             // what do other projects say?
    ADDR x1, SYM(cmd_stats)
    ADDR x9, SYM(cmd_status)
    cmp x0, #CMD_STATUS
    csel x1, x9, x1, eq
    add x0, x19, #SX_SETUP
    bl SYM(projects_ask)
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sx_children(STATS *) -> for each issue: u32 how many children it has that aren't templates, u32 how many of these are closed
//   x19 STATS  x20 the issue  x21 how many are left  x22 the numbers  x23 DEP  x24 how many are left
.p2align 2
sx_children:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #(SX_SET + S_ISSUES)]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0
1:  ldr x23, [x20, #I_DEPS]
    ldr w24, [x20, #I_NDEPS]
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    csel w24, w24, wzr, eq
2:  cbz w24, 4f
    sub w24, w24, #1
    ldp x0, x1, [x23, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2
    b.ne 3f
    add x0, x19, #SX_SET
    ldp x1, x2, [x23, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 3f
    add x9, x22, x0, lsl #3
    ldp w10, w11, [x9]
    add w10, w10, #1
    ldr w12, [x20, #I_BITS]
    ubfx w12, w12, #4, #1           // IB_TERMINAL
    add w11, w11, w12
    stp w10, w11, [x9]
3:  add x23, x23, #DEP_SIZE
    b 2b
4:  add x20, x20, #ISSUE_SIZE
    subs x21, x21, #1
    b.ne 1b
    mov x0, x22
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sx_part(STATS *, uint64_t by) -> 0 or NOT_MINE: how many issues there are of each type, and so on. Tombstones don't count
//   x19 STATS  x20 the issue  x21 how many are left  x22 the names  x23 how many  x24 by  x25 issues without a label
.p2align 2
sx_part:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = TALLY *
    mov x19, x0
    mov x24, x1
    mov x25, #0
    mov x26, #0
    ldp x9, x10, [x19, #(SX_SET + S_ISSUES)]
    add x0, x10, #1
1:  cbz x10, 2f
    ldr w11, [x9, #I_NLABELS]
    add x0, x0, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    ldp x20, x21, [x19, #(SX_SET + S_ISSUES)]
3:  cbz x21, 7f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, sx_tombstone
    mov x3, #sx_tombstone_len
    bl sx_is
    cbnz x0, 6f
    cmp x24, #BY_LABEL
    b.eq 5f
    add x2, x22, x23, lsl #4
    add x23, x23, #1
    ldp x9, x10, [x20, #I_TYPE]
    cmp x24, #BY_TYPE
    b.eq 4f
    ldr w9, [x20, #I_PRIORITY]
    ADDR x10, sx_priorities
    add x9, x10, x9, lsl #1
    mov x10, #2
    cmp x24, #BY_PRIORITY
    b.eq 4f
    mov x25, x2
    mov x0, x20
    mov x1, #I_ASSIGNEE
    bl SYM(issue_text)
    cbnz x0, 9f
    ldr x9, [x25, #8]
    cbnz x9, 6f
    mov x2, x25
    ADDR x9, sx_unassigned
    mov x10, #sx_unassigned_len
4:  stp x9, x10, [x2]
    b 6f
5:  ldr w9, [x20, #I_NLABELS]
    ldr x10, [x20, #I_LABELS]
    cmp w9, #0
    cinc x26, x26, eq
51: cbz w9, 6f
    ldp x11, x12, [x10], #16
    add x13, x22, x23, lsl #4
    stp x11, x12, [x13]
    add x23, x23, #1
    sub w9, w9, #1
    b 51b
6:  add x20, x20, #ISSUE_SIZE
    sub x21, x21, #1
    b 3b
7:  cbz x26, 8f                     // "(no labels)" takes the place of a label with that name
    mov x20, #0
    mov x21, #0
71: cmp x20, x23
    b.hs 72f
    add x9, x22, x20, lsl #4
    ldp x0, x1, [x9]
    ADDR x2, sx_no_labels
    mov x3, #sx_no_labels_len
    bl sx_is
    add x9, x22, x20, lsl #4
    ldp x10, x11, [x9]
    add x9, x22, x21, lsl #4
    stp x10, x11, [x9]
    cmp x0, #0
    cinc x21, x21, eq
    add x20, x20, #1
    b 71b
72: ADDR x9, sx_no_labels
    mov x10, #sx_no_labels_len
    add x11, x22, x21, lsl #4
    stp x9, x10, [x11]
    add x23, x21, #1
8:  mov x0, x22
    mov x1, x23
    add x2, sp, #80
    bl SYM(strs_tally)
    add x9, x19, #SX_BY
    add x9, x9, x24, lsl #4
    ldr x10, [sp, #80]
    stp x10, x0, [x9]
    cbz x26, 82f
81: ldp x11, x12, [x10, #TL_NAME]
    ADDR x9, sx_no_labels           // the one that was put in, by its address
    cmp x11, x9
    b.eq 83f
    add x10, x10, #TL_SIZE
    b 81b
83: str x26, [x10, #TL_COUNT]
82: mov x0, #0
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sx_hours(STATS *) -> how long the last hours are: --activity-hours, 24 without it. clap has read it as a u32
.p2align 2
sx_hours:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x0, #SX_LINE
    mov w1, #OPT_ACTIVITY_HOURS
    bl SYM(line_value)
    mov x9, x0
    mov x0, #24
    cbz x9, 9f
    mov x0, #0
    mov x11, #10
    ldrb w10, [x9]
    cmp w10, #'+'                   // or -0, which clap takes for a 0
    cinc x9, x9, eq
    cmp w10, #'-'
    cinc x9, x9, eq
1:  ldrb w10, [x9], #1
    cbz w10, 9f
    sub w10, w10, #'0'
    madd x0, x0, x11, x10
    b 1b
9:  ldp x29, x30, [sp], #16
    ret

// int64_t cmd_stats(void), cmd_status(void): `br stats` and `br status`, which are the same but for their names
FN(cmd_stats)
    mov x0, #CMD_STATS
    b sx_command
END(cmd_stats)
FN(cmd_status)
    mov x0, #CMD_STATUS
    b sx_command
END(cmd_status)

// sx_command(uint64_t command) -> a status, or NOT_MINE
//   x19 STATS  x20 the flags, and first the command  x21 by
.p2align 2
sx_command:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x0
    mov x0, #SX_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, x20
    add x1, x19, #SX_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    add x0, x19, #SX_SETUP
    add x1, x19, #SX_SET
    bl SYM(asked_set)
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    mov x0, x19
    bl sx_count
    cbz x0, 10f
    tbnz x0, #63, 9f
    and x0, x0, #(PARTS_DONE - 1)   // it has run again, with what they say
    b 9f
10:
    add x0, x19, #SX_SETUP
    add x1, x19, #SX_SET
    add x2, x19, #SX_LIMITS
    bl SYM(limits_read)
    cbnz x0, 9f
    ldr x1, [x19, #SX_NLEADS]
    cbz x1, 1f
    mov x9, #1
    str x9, [x19, #SX_LEAD]
    ldr x0, [x19, #SX_LEADS]
    bl SYM(f64_ratio)
    str x0, [x19, #SX_HOURS]
1:  mov x21, #0
2:  ADDR x9, sx_bys
    add x9, x9, x21, lsl #4
    ldrh w1, [x9, #12]
    add x0, x19, #SX_LINE
    bl SYM(line_flag)
    cbz x0, 3f
    mov x0, x19
    mov x1, x21
    bl sx_part
    cbnz x0, 9f
3:  add x21, x21, #1
    cmp x21, #BYS
    b.lo 2b
    tst x20, #F_JSON
    b.ne 4f
    tst x20, #F_QUIET
    b.ne 8f
4:  add x0, x19, #SX_LINE
    mov w1, #OPT_NO_ACTIVITY
    bl SYM(line_flag)
    cbnz x0, 5f
    add x0, x19, #SX_LINE
    bl SYM(git_clock)
    mov x0, x19
    bl sx_hours
    mov x1, x0
    add x0, x19, #SX_SETUP
    add x2, x19, #SX_ACTIVITY
    bl SYM(activity_read)
    tbnz x0, #63, 9f
    str x0, [x19, #SX_HAS_ACTIVITY]
5:  tst x20, #F_JSON
    b.ne 7f
    add x0, x19, #SX_SETUP          // for the text it loads the whole configuration
    bl SYM(config_refused)
    cbnz x0, 9f
    bl SYM(view_mode)
    tbnz x0, #63, 9f
    sub x9, x0, #1
    cmp x9, #1
    b.hi 51f
    mov x0, x19
    bl sx_panel
    b 9f
51: mov x0, x19
    bl sx_text
    b 8f
7:  mov x0, x19
    bl sx_say_json
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sx_say_json(STATS *)
//   x19 STATS  x20 the row, then TALLY  x21 its end, then how many are left  x22 by
.p2align 2
sx_say_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = the f64 as a text
    mov x19, x0
    ADDR x20, sx_json
    ADDR x21, sx_json_end
1:  ldr x0, [x20]
    ldr w1, [x20, #8]
    bl SYM(out_bytes)
    ldrh w9, [x20, #12]
    add x10, x19, #SX_NUMBERS
    ldr x0, [x10, x9]
    bl SYM(out_u64)
    add x20, x20, #16
    cmp x20, x21
    b.lo 1b
    ldr x9, [x19, #SX_LEAD]
    cbz x9, 2f
    SAY sx_js_hours
    ldr x0, [x19, #SX_HOURS]
    add x1, sp, #48
    bl SYM(f64_format)
    mov x1, x0
    add x0, sp, #48
    bl SYM(out_bytes)
2:  SAY sx_js_brace

    mov x22, #0
3:  add x9, x19, #SX_BY
    add x9, x9, x22, lsl #4
    ldp x20, x21, [x9]
    cbz x20, 7f
    cmp x22, #0
    b.eq 4f
    mov x0, x19
    mov x1, x22
    bl sx_was_one
    cbz x0, 4f
    SAY sx_js_comma
    b 5f
4:  SAY sx_js_parts
5:  SAY sx_js_part
    ADDR x9, sx_bys
    add x9, x9, x22, lsl #4
    ldr x0, [x9]
    ldr w1, [x9, #8]
    bl SYM(out_bytes)
    SAY sx_js_counts
    cbz x21, 62f
    b 61f
6:  SAY sx_js_comma
61: SAY sx_js_key
    ldp x0, x1, [x20, #TL_NAME]
    bl SYM(out_quoted)
    SAY sx_js_count
    ldr x0, [x20, #TL_COUNT]
    bl SYM(out_u64)
    SAY sx_js_brace
    add x20, x20, #TL_SIZE
    subs x21, x21, #1
    b.ne 6b
62: SAY sx_js_part_end
7:  add x22, x22, #1
    cmp x22, #BYS
    b.lo 3b
    mov x0, x19
    mov x1, #BYS
    bl sx_was_one
    cbz x0, 8f
    SAY sx_js_parts_end
8:  ldr x9, [x19, #SX_HAS_ACTIVITY]
    cbz x9, 9f
    SAY sx_js_activity
    add x0, x19, #SX_ACTIVITY
    bl SYM(activity_json)
9:  ldr x9, [x19, #(SX_LIMITS + 8)]
    cbz x9, 91f
    SAY sx_js_limits
    ldp x0, x1, [x19, #SX_LIMITS]
    bl SYM(limits_json)
91: SAY sx_js_end
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sx_was_one(const STATS *, uint64_t by) -> 1 if there is one of SX_BY before this one
sx_was_one:
    add x9, x0, #SX_BY
    mov x0, #0
1:  cbz x1, 2f
    ldr x10, [x9], #16
    sub x1, x1, #1
    cmp x10, #0
    csinc x0, x0, xzr, eq
    b 1b
2:  ret

// sx_say_rows(const uint64_t *numbers, const ROW *, const ROW *end)
.p2align 2
sx_say_rows:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  ldrh w9, [x20, #12]
    ldrh w10, [x20, #14]
    ldr x9, [x19, x9]
    orr x10, x10, x9
    cbz x10, 2f
    ldr x0, [x20]
    ldr w1, [x20, #8]
    bl SYM(out_bytes)
    ldrh w9, [x20, #12]
    ldr x0, [x19, x9]
    bl SYM(out_u64)
    SAY sx_new_line
2:  add x20, x20, #16
    cmp x20, x21
    b.lo 1b
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sx_text(STATS *): in plain words
//   x19 STATS  x20 TALLY  x21 how many are left  x22 by
.p2align 2
sx_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    SAY sx_t_head
    add x0, x19, #SX_NUMBERS
    ADDR x1, sx_rows
    ADDR x2, sx_rows_end
    bl sx_say_rows
    ldr x9, [x19, #SX_LEAD]
    ldr x10, [x19, #(SX_NUMBERS + N_TOMBSTONES)]
    orr x9, x9, x10
    cbz x9, 4f
    SAY sx_t_extended
    ldr x9, [x19, #SX_LEAD]
    cbz x9, 3f
    SAY sx_t_lead
    ldr x0, [x19, #SX_HOURS]
    tbnz x0, #63, 1f
    movz x9, #0x4038, lsl #48       // 24.0
    cmp x0, x9
    b.lo 1f
    mov x1, #24
    bl SYM(f64_part)
    bl SYM(out_tenths)
    SAY sx_t_days
    b 3f
1:  bl SYM(out_tenths)
    SAY sx_t_hours
3:  ldr x9, [x19, #(SX_NUMBERS + N_TOMBSTONES)]
    cbz x9, 4f
    SAY sx_t_deleted
    ldr x0, [x19, #(SX_NUMBERS + N_TOMBSTONES)]
    bl SYM(out_u64)
    SAY sx_t_deleted_end

4:  mov x22, #0
5:  add x9, x19, #SX_BY
    add x9, x9, x22, lsl #4
    ldp x20, x21, [x9]
    cbz x20, 7f
    SAY sx_t_by
    ADDR x9, sx_bys
    add x9, x9, x22, lsl #4
    ldr x0, [x9]
    ldr w1, [x9, #8]
    bl SYM(out_bytes)
    SAY sx_t_by_end
6:  cbz x21, 7f
    SAY sx_t_indent
    ldp x0, x1, [x20, #TL_NAME]
    mov x2, #0
    bl SYM(out_clean)
    SAY sx_t_colon
    ldr x0, [x20, #TL_COUNT]
    bl SYM(out_u64)
    SAY sx_new_line
    add x20, x20, #TL_SIZE
    sub x21, x21, #1
    b 6b
7:  add x22, x22, #1
    cmp x22, #BYS
    b.lo 5b
    ldr x9, [x19, #SX_HAS_ACTIVITY]
    cbz x9, 8f
    SAY sx_t_activity
    ldr x0, [x19, #(SX_ACTIVITY + AC_HOURS)]
    bl SYM(out_u64)
    SAY sx_t_activity_end
    add x0, x19, #SX_ACTIVITY
    ADDR x1, sx_act_rows
    ADDR x2, sx_act_rows_end
    bl sx_say_rows
8:  ldp x0, x1, [x19, #SX_LIMITS]
    bl SYM(limits_text)
    SAY sx_t_foot
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---------------------------------------------------------------- at a rich terminal

// sx_bar(TXT *, const STR *name, uint64_t count, uint64_t total, uint64_t style): name, a bar of 24 cells, how many, and how many of a hundred
//   x19 TXT  x20 count  x21 the f64 count / total  x22 style  x23 cells that are full  x24 what is left of them
.p2align 2
sx_bar:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR name, and then the two numbers
    mov x19, x0
    mov x20, x2
    mov x22, x4
    ldp x9, x10, [x1]
    stp x9, x10, [sp, #64]
    cmp x3, #0
    cinc x1, x3, eq
    mov x0, x20
    bl SYM(f64_ratio)
    mov x21, x0
    mov x0, x19
    mov x1, x22
    bl SYM(txt_open)
    mov x0, x19
    mov x1, #3
    bl SYM(txt_spaces)
    mov x0, x19
    ldp x1, x2, [sp, #64]
    bl SYM(txt_put)
    ldp x9, x10, [sp, #64]          // to 12 characters
    mov x1, #NAME_CELLS
1:  cbz x10, 2f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    and w11, w11, #0xc0
    cmp w11, #0x80
    b.eq 1b
    cbz x1, 1b
    sub x1, x1, #1
    b 1b
2:  mov x0, x19
    bl SYM(txt_spaces)
    mov x0, x19                     // a piece of its own
    mov x1, x22
    bl SYM(txt_open)
    mov x0, x21
    mov x1, #BAR
    bl SYM(f64_times)
    mov x1, #1                      // a half goes up
    bl SYM(f64_round)
    mov x23, x0
    mov x24, x0
3:  cbz x24, 4f
    mov x0, x19
    ADDR x1, sx_full
    mov x2, #3
    bl SYM(txt_put)
    sub x24, x24, #1
    b 3b
4:  mov x0, x19
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x24, #BAR
    subs x24, x24, x23
    csel x24, x24, xzr, hs
5:  cbz x24, 6f
    mov x0, x19
    ADDR x1, sx_empty
    mov x2, #3
    bl SYM(txt_put)
    sub x24, x24, #1
    b 5b
6:  mov x0, x19
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x1, #3                      // " {:>3}"
    cmp x20, #10
    b.lo 7f
    mov x1, #2
    cmp x20, #100
    b.lo 7f
    mov x1, #1
7:  mov x0, x19
    bl SYM(txt_spaces)
    mov x0, x21
    mov x1, #100
    bl SYM(f64_times)
    mov x1, #0                      // a half goes to the even number
    bl SYM(f64_round)
    stp x20, x0, [sp, #64]
    mov x0, x19
    ADDR x1, sx_after_bar
    add x2, sp, #64
    bl SYM(txt_fmt)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sx_panel(STATS *) -> 0 or NOT_MINE
//   x19 STATS  x20 TXT  x21 the row, or TALLY  x22 how many are left  x23 by  x24 are there warnings
.p2align 2
sx_panel:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] = numbers or a STR, [sp, #96..111] = STR
    mov x19, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0
    add x9, x19, #SX_NUMBERS
    ldr x10, [x9, #N_TOTAL]
    ldr x11, [x9, #N_READY]
    ldr x12, [x9, #N_BLOCKED]
    stp x10, x11, [sp, #64]
    str x12, [sp, #80]
    ADDR x1, sx_overview
    add x2, sp, #64
    bl SYM(txt_fmt)
    ldr x9, [sp, #80]
    cbz x9, 1f
    mov x0, x20
    ADDR x1, sx_warned
    mov x2, #0
    bl SYM(txt_fmt)
1:  mov x0, x20
    ADDR x1, sx_by_status
    mov x2, #0
    bl SYM(txt_fmt)
    ADDR x21, sx_bars
2:  ldrh w9, [x21, #12]
    add x10, x19, #SX_NUMBERS
    ldr x2, [x10, x9]
    cbz x2, 3f
    ldr x9, [x21]
    ldr w10, [x21, #8]
    stp x9, x10, [sp, #96]
    mov x0, x20
    add x1, sp, #96
    ldr x3, [x19, #(SX_NUMBERS + N_TOTAL)]
    ldrh w4, [x21, #14]
    bl sx_bar
3:  add x21, x21, #16
    ADDR x9, sx_bars_end
    cmp x21, x9
    b.lo 2b

    mov x23, #0
4:  add x9, x19, #SX_BY
    add x9, x9, x23, lsl #4
    ldp x21, x22, [x9]
    cbz x21, 7f
    ADDR x9, sx_bys
    add x9, x9, x23, lsl #4
    ldr x10, [x9]
    ldr w11, [x9, #8]
    ldrb w12, [x10]                 // with a capital
    sub w12, w12, #32
    str x12, [sp, #64]
    mov x0, x11
    stp x10, x11, [sp, #96]
    bl SYM(arena_alloc)
    ldp x10, x11, [sp, #96]
    str x0, [sp, #96]
    mov x9, x0
41: ldrb w12, [x10], #1
    strb w12, [x9], #1
    subs x11, x11, #1
    b.ne 41b
    ldr x12, [sp, #64]
    strb w12, [x0]
    mov x0, x20
    ADDR x1, sx_by
    add x2, sp, #96
    bl SYM(txt_fmt)
5:  cbz x22, 7f
    ldp x9, x10, [x21, #TL_NAME]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_clean)
    add x0, sp, #64
    mov x1, #NAME_CELLS
    add x2, sp, #96
    bl SYM(text_cut)
    add x0, x21, #TL_NAME
    mov x4, #ST_ACCENT
    cmp x23, #BY_ASSIGNEE
    b.hs 6f
    cmp x23, #BY_PRIORITY
    b.eq 51f
    bl sx_type_style
    mov x4, x0
    b 6f
51: ldr x9, [x0]                    // P and a digit
    ldrb w0, [x9, #1]
    sub w0, w0, #'0'
    bl SYM(style_priority)
    mov x4, x0
6:  mov x0, x20
    add x1, sp, #96
    ldr x2, [x21, #TL_COUNT]
    ldr x3, [x19, #(SX_NUMBERS + N_TOTAL)]
    bl sx_bar
    add x21, x21, #TL_SIZE
    sub x22, x22, #1
    b 5b
7:  add x23, x23, #1
    cmp x23, #BYS
    b.lo 4b
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, sx_new_line
    mov x3, #1
    bl SYM(txt_add)

    ldr x9, [x19, #SX_HAS_ACTIVITY]
    cbz x9, 9f
    ldr x9, [x19, #(SX_ACTIVITY + AC_HOURS)]
    ldr x10, [x19, #(SX_ACTIVITY + AC_COMMITS)]
    stp x9, x10, [sp, #64]
    mov x0, x20
    ADDR x1, sx_act
    add x2, sp, #64
    bl SYM(txt_fmt)
    ldr x9, [x19, #(SX_ACTIVITY + AC_TOTAL)]
    cbz x9, 8f
    str x9, [sp, #64]
    mov x0, x20
    ADDR x1, sx_act_changes
    add x2, sp, #64
    bl SYM(txt_fmt)
8:  mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, sx_new_line
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    ADDR x1, sx_new_line
    mov x2, #1
    bl SYM(txt_put)

9:  mov x0, x20
    ldp x1, x2, [x19, #SX_LIMITS]
    bl SYM(limits_panel)
    mov x24, #0
    mov x0, x19
    mov x1, x20
    ldr x2, [x19, #(SX_NUMBERS + N_BLOCKED)]
    mov x4, #5
    ADDR x3, sx_many_blocked
    bl sx_warn
    mov x0, x19
    mov x1, x20
    ldr x2, [x19, #(SX_NUMBERS + N_EPICS)]
    mov x4, #0
    ADDR x3, sx_many_epics
    ADDR x9, sx_one_epic
    cmp x2, #1
    csel x3, x9, x3, eq
    bl sx_warn
    mov x0, x19
    mov x1, x20
    ldr x2, [x19, #(SX_NUMBERS + N_DEFERRED)]
    mov x4, #10
    ADDR x3, sx_many_deferred
    bl sx_warn

    ADDR x1, sx_title
    mov x2, #sx_title_len
    mov x0, #ST_BOLD
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sx_warn(-, TXT *, uint64_t number, format, uint64_t most): a line below "Health Warnings" if there are more. x24 of sx_panel: is the head out?
.p2align 2
sx_warn:
    cmp x2, x4
    b.hi 1f
    ret
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x3
    str x2, [sp, #32]
    cbnz x24, 2f
    mov x24, #1
    mov x0, x19
    ADDR x1, sx_health
    mov x2, #0
    bl SYM(txt_fmt)
2:  mov x0, x19
    mov x1, x20
    add x2, sp, #32
    bl SYM(txt_fmt)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sx_type_style(const STR *type) -> ST_*: a type that isn't one of br's own is dim here, and not gray as elsewhere
.p2align 2
sx_type_style:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(style_type)
    mov x9, #ST_MUTED
    cmp x0, x9
    b.ne 9f
    ldp x0, x1, [x19]
    ADDR x2, sx_chore
    mov x3, #sx_chore_len
    bl sx_is
    mov x9, #ST_MUTED
    mov x10, #ST_DIM
    cmp x0, #0
    csel x0, x9, x10, ne
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

NOTE_STACK
