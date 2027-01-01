// cmd_count.S (arm64): `br count` and `br stale` (cli/commands/count.rs, stale.rs).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "asked.h"

// What is asked for, and the tracker
#define CN_LINE 0
#define CN_SETUP L_SIZE
#define CN_SET (CN_SETUP + SU_SIZE)
#define CN_STATES (CN_SET + SET_SIZE)      // --status: STRs, and how many
#define CN_KINDS (CN_STATES + 16)          // --type
#define CN_NOT_LABELS (CN_KINDS + 16)      // --exclude-label
#define CN_ASSIGNEE (CN_NOT_LABELS + 16)   // --assignee: STRs, and how many
#define CN_TITLE (CN_ASSIGNEE + 16)        // --title-contains
#define CN_PRIOS (CN_TITLE + 16)           // u32: a bit for each priority that counts
#define CN_BITS (CN_PRIOS + 4)             // u32
#define CN_BY (CN_PRIOS + 8)               // u32: BY_*
#define CN_SIZE (CN_PRIOS + 16)

#define CN_CLOSED 1        // closed issues, too, and all that are deferred
#define CN_DEFERRED 2
#define CN_TEMPLATES 4
#define CN_NOBODY 8        // --unassigned

// --by, as clap's words
#define BY_NOTHING 0
#define BY_STATUS 1
#define BY_PRIORITY 2
#define BY_TYPE 3
#define BY_ASSIGNEE 4
#define BY_LABEL 5

#define DAY 86400
#define DAYS_MOST 36500
#define NS_SECOND 1000000000

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
TEXT_LIT cn_all, "all"
TEXT_LIT cn_inprogress, "inprogress"
TEXT_LIT cn_in_progress, "in_progress"
TEXT_LIT cn_closed, "closed"
TEXT_LIT cn_tombstone, "tombstone"
TEXT_LIT cn_deferred, "deferred"
TEXT_LIT cn_unassigned, "(unassigned)"
TEXT_LIT cn_no_labels, "(no labels)"
cn_priorities: .ascii "P0P1P2P3P4"
cn_by: .asciz "by"
cn_days: .asciz "days"
TEXT_LIT cn_only_one, "only one count grouping selector can be specified; got "
TEXT_LIT cn_wrong_days, "must be between 0 and 36500"
TEXT_LIT cn_js_count, "{\"count\":"
TEXT_LIT cn_js_total, "{\"total\":"
TEXT_LIT cn_js_groups, ",\"groups\":["
TEXT_LIT cn_js_group, "{\"group\":"
TEXT_LIT cn_js_of, ",\"count\":"
TEXT_LIT cn_js_next, ",{\"group\":"
TEXT_LIT cn_js_close, "}"
TEXT_LIT cn_js_end, "}\n"
TEXT_LIT cn_js_groups_end, "]}\n"
TEXT_LIT cn_total, "Total: "
TEXT_LIT cn_colon, ": "
TEXT_LIT cn_new_line, "\n"
TEXT_LIT cn_title_one, "Issue Count"
TEXT_LIT cn_title_status, "Issue Counts by Status"
TEXT_LIT cn_title_priority, "Issue Counts by Priority"
TEXT_LIT cn_title_type, "Issue Counts by Type"
TEXT_LIT cn_title_assignee, "Issue Counts by Assignee"
TEXT_LIT cn_title_label, "Issue Counts by Label"

TEXT_LIT cn_f_by, "--by"
TEXT_LIT cn_f_status, "--by-status"
TEXT_LIT cn_f_priority, "--by-priority"
TEXT_LIT cn_f_type, "--by-type"
TEXT_LIT cn_f_assignee, "--by-assignee"
TEXT_LIT cn_f_label, "--by-label"

cn_panel_total:            // words: the number
    T_STYLE ST_DIM
    .ascii "Total: "
    T_STYLE ST_BOLD
    T_NUMBER 0
    T_PLAIN
    .ascii "\n"
    T_END
cn_panel_group:
    T_PLAIN
    .ascii "  "
    T_STYLE ST_BOLD
    T_NUMBER 0
    T_PLAIN
    .ascii "\n"
    T_END

TEXT_LIT st_open, "Stale issues ("
TEXT_LIT st_middle, " not updated in "
TEXT_LIT st_end, "+ days):\n"
TEXT_LIT st_dot, ". ["
TEXT_LIT st_bracket, "] "
TEXT_LIT st_d, "d "
TEXT_LIT st_space, " "
TEXT_LIT st_who, " ("
TEXT_LIT st_who_end, ")\n"
TEXT_LIT st_js_open, "["
TEXT_LIT st_js_first, "{\"created_at\":\""
TEXT_LIT st_js_next, ",{\"created_at\":\""
TEXT_LIT st_js_id, "\",\"id\":"
TEXT_LIT st_js_type, ",\"issue_type\":"
TEXT_LIT st_js_priority, ",\"priority\":"
TEXT_LIT st_js_status, ",\"status\":"
TEXT_LIT st_js_title, ",\"title\":"
TEXT_LIT st_js_updated, ",\"updated_at\":\""
TEXT_LIT st_js_quote, "\""
TEXT_LIT st_js_assignee, ",\"assignee\":"
TEXT_LIT st_js_end, "]\n"

st_none:                   // words: the days
    T_STYLE ST_SUCCESS
    .ascii "\342\234\250 "         // ✨
    T_STYLE ST_SUCCESS
    .ascii "No stale issues (threshold: "
    T_NUMBER 0
    .ascii "+ days)"
    T_END
st_head:                   // how many, and the days
    T_STYLE ST_WARNING
    .ascii "\342\217\263 "         // ⏳
    T_STYLE ST_WARNING
    .ascii "Stale issues"
    T_STYLE ST_DIM
    .ascii " ("
    T_NUMBER 0
    .ascii " not updated in "
    T_NUMBER 1
    .ascii "+ days)"
    T_END
st_line:                   // STR status, u64 its style, -, STR id, STR title
    .ascii "d "
    T_STYLE_ARG 2
    .ascii "["
    T_ARG 0
    .ascii "] "
    T_STYLE ST_SECTION
    T_ARG 4
    T_PLAIN
    .ascii " "
    T_STYLE ST_BOLD
    T_ARG 6
    T_END
st_line_who:               // STR
    T_STYLE ST_DIM
    .ascii " (@"
    T_ARG 0
    .ascii ")"
    T_END

.macro CN_FLAG name, slot, by
    .quad \name
    .long \name\()_len
    .short \slot, \by
.endm

RELRO
.p2align 3
cn_flags:                  // in the order in which `br` names them: the text, its length, the option, what it groups by
    CN_FLAG cn_f_by, OPT_BY, BY_NOTHING
    CN_FLAG cn_f_status, OPT_BY_STATUS, BY_STATUS
    CN_FLAG cn_f_priority, OPT_BY_PRIORITY, BY_PRIORITY
    CN_FLAG cn_f_type, OPT_BY_TYPE, BY_TYPE
    CN_FLAG cn_f_assignee, OPT_BY_ASSIGNEE, BY_ASSIGNEE
    CN_FLAG cn_f_label, OPT_BY_LABEL, BY_LABEL
cn_flags_end:
cn_titles:                 // by BY_*
    .quad cn_title_one, cn_title_one_len
    .quad cn_title_status, cn_title_status_len
    .quad cn_title_priority, cn_title_priority_len
    .quad cn_title_type, cn_title_type_len
    .quad cn_title_assignee, cn_title_assignee_len
    .quad cn_title_label, cn_title_label_len

TEXT

// cn_is(p, n, q, m) -> 1 if they are the same text
cn_is:
    cmp x1, x3
    b.eq 1f
    mov x0, #0
    ret
1:  mov x9, x1
    mov x1, x2
    mov x2, x9
    b SYM(k_equal)

// cn_states(COUNT *, how): reads --status (S23.1): CN_STATES, and CN_CLOSED and CN_DEFERRED if one of them asks for such issues
.p2align 2
cn_states:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x2, x1
    add x0, x19, #CN_LINE
    mov w1, #OPT_STATUS
    add x3, x19, #CN_STATES
    bl SYM(asked_list)
    str x0, [x19, #(CN_STATES + 8)]
    mov x21, x0
    ldr x20, [x19, #CN_STATES]
1:  cbz x21, 9f
    ldp x0, x1, [x20]
    ADDR x2, cn_inprogress
    mov x3, #cn_inprogress_len
    bl cn_is
    cbz x0, 2f
    ADDR x9, cn_in_progress
    mov x10, #cn_in_progress_len
    stp x9, x10, [x20]
2:  ldp x0, x1, [x20]
    ADDR x2, cn_closed
    mov x3, #cn_closed_len
    bl cn_is
    cbnz x0, 3f
    ldp x0, x1, [x20]
    ADDR x2, cn_tombstone
    mov x3, #cn_tombstone_len
    bl cn_is
    cbz x0, 4f
3:  ldr w9, [x19, #CN_BITS]
    orr w9, w9, #CN_CLOSED
    str w9, [x19, #CN_BITS]
4:  ldp x0, x1, [x20], #16
    ADDR x2, cn_deferred
    mov x3, #cn_deferred_len
    bl cn_is
    cbz x0, 5f
    ldr w9, [x19, #CN_BITS]
    orr w9, w9, #CN_DEFERRED
    str w9, [x19, #CN_BITS]
5:  sub x21, x21, #1
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cn_shown(const COUNT *, const ISSUE *) -> 1 if this issue is asked for, 0, or NOT_MINE
.p2align 2
cn_shown:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr w21, [x19, #CN_BITS]
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.eq 1f
    tst w21, #CN_TEMPLATES
    b.eq 8f
1:  tst w9, #IB_TERMINAL
    b.eq 2f
    tst w21, #CN_CLOSED
    b.eq 8f
    ldr x9, [x19, #(CN_STATES + 8)]
    cbnz x9, 3f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, cn_tombstone
    mov x3, #cn_tombstone_len
    bl cn_is
    cbnz x0, 8f
    b 3f
2:  tst w21, #(CN_CLOSED | CN_DEFERRED)
    b.ne 3f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, cn_deferred
    mov x3, #cn_deferred_len
    bl cn_is
    cbnz x0, 8f
3:  ldp x0, x1, [x19, #CN_STATES]
    cbz x1, 31f
    ldp x2, x3, [x20, #I_STATUS]
    bl SYM(strs_has)
    cbz x0, 9f
31: ldp x0, x1, [x19, #CN_KINDS]
    cbz x1, 32f
    ldp x2, x3, [x20, #I_TYPE]
    bl SYM(strs_has)
    cbz x0, 9f
32: ldr w9, [x20, #I_PRIORITY]
    ldr w10, [x19, #CN_PRIOS]
    lsr w10, w10, w9
    tbz w10, #0, 8f
    tst w21, #CN_NOBODY
    b.eq 4f
    ldr x9, [x20, #(I_ASSIGNEE + 8)]
    cbnz x9, 8f
4:  ldp x22, x9, [x19, #CN_ASSIGNEE]
    cbz x9, 5f
    ldp x9, x10, [x20, #I_ASSIGNEE]
    cbz x9, 8f                      // --assignee "" finds only who is "" there
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x22]
    cmp x1, x3
    b.ne 8f
    cbz x1, 5f
    bl cn_is
    cbz x0, 9f
5:  ldp x22, x9, [x19, #CN_TITLE]
    cbz x9, 6f
    ldr x9, [x22, #8]
    cbz x9, 6f
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x22]
    bl SYM(k_has)
    cbz x0, 9f
6:  ldr x22, [x20, #I_LABELS]
    ldr w23, [x20, #I_NLABELS]
    ldr x9, [x19, #(CN_NOT_LABELS + 8)]
    cbz x9, 7f
61: cbz w23, 7f
    ldp x0, x1, [x19, #CN_NOT_LABELS]
    ldp x2, x3, [x22], #16
    sub w23, w23, #1
    bl SYM(strs_has)
    cbz x0, 61b
    b 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cn_grouping(COUNT *): CN_BY. 0, a status after the message that only one is allowed, or NOT_MINE
//   x19  x20 the flags that are left  x21 what is asked for  x22 how many are  x23 the message, and x24 its bytes
.p2align 2
cn_grouping:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ADDR x20, cn_flags
    mov x21, #BY_NOTHING
    mov x22, #0
    mov x0, #256                    // more than all of the names
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
    ADDR x1, cn_only_one
    mov x2, #cn_only_one_len
    bl cn_more
1:  add x0, x19, #CN_LINE
    ldrh w1, [x20, #12]
    bl SYM(line_flag)
    cbz x0, 3f
    ldrh w21, [x20, #14]
    cbnz w21, 2f
    add x0, x19, #CN_LINE
    mov w1, #OPT_BY
    bl SYM(line_value)              // status, priority, type, assignee or label
    ldrb w9, [x0]
    mov x21, #BY_STATUS
    cmp w9, #'s'
    b.eq 2f
    mov x21, #BY_PRIORITY
    cmp w9, #'p'
    b.eq 2f
    mov x21, #BY_TYPE
    cmp w9, #'t'
    b.eq 2f
    mov x21, #BY_ASSIGNEE
    cmp w9, #'a'
    b.eq 2f
    mov x21, #BY_LABEL
2:  cbz x22, 21f
    mov w9, #','
    strb w9, [x23, x24]
    add x24, x24, #1
    mov w9, #' '
    strb w9, [x23, x24]
    add x24, x24, #1
21: add x22, x22, #1
    ldr x1, [x20]
    ldr w2, [x20, #8]
    bl cn_more
3:  add x20, x20, #16
    ADDR x9, cn_flags_end
    cmp x20, x9
    b.lo 1b
    str w21, [x19, #CN_BY]
    mov x0, #0
    cmp x22, #2
    b.lo 9f
    ADDR x0, cn_by
    mov x1, x23
    mov x2, x24
    bl SYM(error_validation)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cn_more(-, p, n): behind the x24 bytes at x23
cn_more:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x23, x24]
    add x24, x24, #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// cn_option(COUNT *, slot, how, offset): the values of this option, and how many
cn_option:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    add x19, x0, x3
    add x0, x0, #CN_LINE
    mov x3, x19
    bl SYM(asked_list)
    str x0, [x19, #8]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cn_switch(COUNT *, slot, bit): the bit into CN_BITS if this flag is there
cn_switch:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    add x0, x0, #CN_LINE
    bl SYM(line_flag)
    cbz x0, 1f
    ldr w9, [x19, #CN_BITS]
    orr w9, w9, w20
    str w9, [x19, #CN_BITS]
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t cmd_count(void): `br count` (S27.5)
//   x19 COUNT  x20 what it groups by  x21 the issue  x22 how many issues are left  x23 names  x24 how many  x25 issues that are shown
//   x26 groups  x27 how many  x28 the flags
FN(cmd_count)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x0, #CN_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_COUNT
    add x1, x19, #CN_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    add x0, x19, #CN_SETUP
    add x1, x19, #CN_SET
    bl SYM(asked_set)
    cbnz x0, 99f

    mov x0, x19
    mov x1, #(ASKED_PARTS | ASKED_TRIM | ASKED_LOWER)
    bl cn_states
    ldp x0, x1, [x19, #CN_STATES]
    ADDR x2, cn_all
    mov x3, #cn_all_len
    bl SYM(strs_has)
    cbz x0, 1f
    str xzr, [x19, #(CN_STATES + 8)]    // --status all: whatever else is there
    mov w9, #(CN_CLOSED | CN_DEFERRED)
    str w9, [x19, #CN_BITS]
1:  mov x0, x19
    mov w1, #OPT_TYPE
    mov x2, #(ASKED_PARTS | ASKED_TRIM | ASKED_LOWER)
    mov x3, #CN_KINDS
    bl cn_option
    add x0, x19, #CN_LINE
    mov w1, #OPT_PRIORITY
    add x2, sp, #96
    bl SYM(line_values)
    mov x1, x0
    ldr x0, [sp, #96]
    add x2, x19, #CN_PRIOS
    bl SYM(priority_filter)
    cbnz x0, 99f
    ldr w9, [x19, #CN_PRIOS]
    cbnz w9, 2f
    mov w9, #0x1f                   // nothing asked for: all of them
    str w9, [x19, #CN_PRIOS]
2:  mov x0, x19
    mov w1, #OPT_ASSIGNEE
    mov x2, #0
    mov x3, #CN_ASSIGNEE
    bl cn_option
    mov x0, x19
    mov w1, #OPT_TITLE_CONTAINS
    mov x2, #ASKED_ASCII
    mov x3, #CN_TITLE
    bl cn_option
    mov x0, x19
    mov w1, #OPT_EXCLUDE_LABEL
    mov x2, #0
    mov x3, #CN_NOT_LABELS
    bl cn_option
    mov x0, x19
    mov w1, #OPT_UNASSIGNED
    mov x2, #CN_NOBODY
    bl cn_switch
    mov x0, x19
    mov w1, #OPT_INCLUDE_CLOSED
    mov x2, #CN_CLOSED
    bl cn_switch
    mov x0, x19
    mov w1, #OPT_INCLUDE_TEMPLATES
    mov x2, #CN_TEMPLATES
    bl cn_switch
    mov x0, x19
    bl cn_grouping
    cbnz x0, 99f
    ldr w20, [x19, #CN_BY]

    // Room for a name of each issue, or for all of their labels
    ldp x21, x22, [x19, #(CN_SET + S_ISSUES)]
    add x0, x22, #1
    cmp x20, #BY_LABEL
    b.ne 7f
    mov x9, x21
    mov x10, x22
6:  cbz x10, 7f
    ldr w11, [x9, #I_NLABELS]
    add x0, x0, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 6b
7:  lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
    mov x25, #0

10: cbz x22, 20f
    mov x0, x19
    mov x1, x21
    bl cn_shown
    tbnz x0, #63, 98f
    cbz x0, 19f
    add x25, x25, #1
    add x28, x23, x24, lsl #4       // where its name goes
    cmp x20, #BY_LABEL
    b.eq 14f
    cbz x20, 19f
    add x24, x24, #1
    cmp x20, #BY_PRIORITY
    b.eq 11f
    cmp x20, #BY_ASSIGNEE
    b.eq 12f
    ldp x9, x10, [x21, #I_STATUS]
    cmp x20, #BY_STATUS
    b.eq 18f
    ldp x9, x10, [x21, #I_TYPE]
    b 18f
11: ldr w9, [x21, #I_PRIORITY]
    ADDR x10, cn_priorities
    add x9, x10, x9, lsl #1
    mov x10, #2
    b 18f
12: mov x0, x21
    mov x1, #I_ASSIGNEE
    mov x2, x28
    bl SYM(issue_text)
    cbnz x0, 98f
    ldr x9, [x28, #8]
    cbnz x9, 19f
    ADDR x9, cn_unassigned
    mov x10, #cn_unassigned_len
    b 18f
14: ldr x26, [x21, #I_LABELS]
    ldr w27, [x21, #I_NLABELS]
    cbnz w27, 15f
    add x24, x24, #1
    ADDR x9, cn_no_labels
    mov x10, #cn_no_labels_len
    b 18f
15: ADDR x9, cn_no_labels           // if a label comes before these words, or is the same, what `br` shows depends on its way there
    mov x10, #cn_no_labels_len
    stp x9, x10, [sp, #96]
    mov x0, x26
    add x1, sp, #96
    bl SYM(k_compare)
    cmp x0, #0
    b.le 98f
    ldp x9, x10, [x26], #16
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    sub w27, w27, #1
    cbnz w27, 15b
    b 19f
18: stp x9, x10, [x28]
19: add x21, x21, #ISSUE_SIZE
    sub x22, x22, #1
    b 10b

20: mov x0, x23
    mov x1, x24
    add x2, sp, #96
    bl SYM(strs_tally)
    mov x27, x0
    ldr x26, [sp, #96]
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_FLAGS]
    tst x28, #F_JSON
    b.ne 30f
    tst x28, #F_QUIET
    b.ne 97f
    bl SYM(rich_mode)
    tbnz x0, #63, 99f
    cbnz x0, 40f
    cbz x20, 21f
    SAY cn_total
21: mov x0, x25
    bl SYM(out_u64)
    SAY cn_new_line
22: cbz x27, 97f
    ldp x0, x1, [x26, #TL_NAME]
    mov x2, #0
    bl SYM(out_clean)
    SAY cn_colon
    ldr x0, [x26, #TL_COUNT]
    bl SYM(out_u64)
    SAY cn_new_line
    add x26, x26, #TL_SIZE
    sub x27, x27, #1
    b 22b

30: cbnz x20, 31f
    SAY cn_js_count
    mov x0, x25
    bl SYM(out_u64)
    SAY cn_js_end
    b 97f
31: SAY cn_js_total
    mov x0, x25
    bl SYM(out_u64)
    SAY cn_js_groups
    cbz x27, 34f
    SAY cn_js_group
    b 33f
32: SAY cn_js_next
33: ldp x0, x1, [x26, #TL_NAME]
    bl SYM(out_quoted)
    SAY cn_js_of
    ldr x0, [x26, #TL_COUNT]
    bl SYM(out_u64)
    SAY cn_js_close
    add x26, x26, #TL_SIZE
    subs x27, x27, #1
    b.ne 32b
34: SAY cn_js_groups_end
    b 97f

40: mov x0, x20
    mov x1, x25
    mov x2, x26
    mov x3, x27
    bl cn_panel
    b 99f
97: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(cmd_count)

// cn_panel(by, total, TALLY *, count) -> 0 or NOT_MINE: at a rich terminal
//   x19 the text  x20 by  x21 groups  x22 how many  x23 the longest name's bytes  x24 characters of this one
.p2align 2
cn_panel:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x20, x0
    mov x21, x2
    mov x22, x3
    str x1, [sp, #80]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    ADDR x1, cn_panel_total
    add x2, sp, #80
    bl SYM(txt_fmt)
    cbz x20, 9f
    mov x0, x19
    ADDR x1, cn_new_line
    mov x2, #1
    bl SYM(txt_put)
    mov x23, #0
    mov x24, #0
1:  cmp x24, x22
    b.hs 2f
    add x25, x21, x24, lsl #5       // TL_SIZE
    add x0, x25, #TL_NAME
    bl SYM(text_clean)
    ldr x9, [x25, #(TL_NAME + 8)]
    cmp x9, x23
    csel x23, x9, x23, hi
    add x24, x24, #1
    b 1b
2:  cbz x22, 9f
    mov x0, x19
    mov x1, #ST_ACCENT
    ldp x2, x3, [x21, #TL_NAME]
    bl SYM(txt_add)
    ldp x9, x10, [x21, #TL_NAME]
    mov x24, #0
3:  cbz x10, 4f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    and w11, w11, #0xc0
    cmp w11, #0x80
    cinc x24, x24, ne
    b 3b
4:  mov x0, x19
    sub x1, x23, x24
    bl SYM(txt_spaces)
    ldr x9, [x21, #TL_COUNT]
    str x9, [sp, #80]
    mov x0, x19
    ADDR x1, cn_panel_group
    add x2, sp, #80
    bl SYM(txt_fmt)
    add x21, x21, #TL_SIZE
    sub x22, x22, #1
    b 2b
9:  ADDR x9, cn_titles
    add x9, x9, x20, lsl #4
    ldp x1, x2, [x9]
    mov x0, #ST_BOLD
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// st_days(const COUNT *) -> --days, 30 without it, or -1 if it is out of bounds. clap has read it as an i64
.p2align 2
st_days:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x0, x0, #CN_LINE
    mov w1, #OPT_DAYS
    bl SYM(line_value)
    mov x9, x0
    mov x0, #30
    cbz x9, 9f
    ldrb w11, [x9]                  // a sign
    cmp w11, #'-'
    b.eq 1f
    cmp w11, #'+'
    b.ne 2f
1:  add x9, x9, #1
2:  mov x0, #0
    mov x12, #10
    NUMBER w13, DAYS_MOST
3:  ldrb w10, [x9], #1
    cbz w10, 4f
    sub w10, w10, #'0'
    madd x0, x0, x12, x10
    cmp x0, x13
    b.hi 8f
    b 3b
4:  cbz x0, 9f
    cmp w11, #'-'
    b.ne 9f
8:  mov x0, #-1
9:  ldp x29, x30, [sp], #16
    ret

// int64_t cmd_stale(void): `br stale` (S27.7): issues that nobody has touched for so many days, the oldest first
//   x19 COUNT  x20 days  x21 the issue  x22 how many are left  x23 keys  x24 how many  x25 the flags, and then the number of a line
//   x26 and x27 the seconds and nanoseconds of now  x28 the last moment
FN(cmd_stale)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x0, #CN_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_STALE
    add x1, x19, #CN_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    mov x0, x19
    bl st_days                      // before `br` looks for a tracker, but not before it takes over a file that has changed
    mov x20, x0
    tbz x0, #63, 1f
    add x0, x19, #CN_SETUP
    add x1, x19, #CN_SET
    bl SYM(asked_set)
    cmn x0, #1
    b.eq 99f
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ADDR x0, cn_days
    ADDR x1, cn_wrong_days
    mov x2, #cn_wrong_days_len
    bl SYM(error_validation)
    b 99f
1:  add x0, x19, #CN_SETUP
    add x1, x19, #CN_SET
    bl SYM(asked_set)
    cbnz x0, 99f
    mov w9, #0x1f
    str w9, [x19, #CN_PRIOS]
    mov x0, x19
    mov x1, #(ASKED_PARTS | ASKED_LOWER)    // " open" is no status
    bl cn_states
    ldr x9, [x19, #(CN_STATES + 8)]
    cbnz x9, 2f
    mov w9, #CN_DEFERRED
    str w9, [x19, #CN_BITS]
2:  ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_FLAGS]
    ldr x26, [x9, #CTX_NOW_SEC]
    ldr x27, [x9, #CTX_NOW_NSEC]
    NUMBER w9, DAY
    msub x28, x20, x9, x26
    ldp x21, x22, [x19, #(CN_SET + S_ISSUES)]
    lsl x0, x22, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
3:  cbz x22, 5f
    mov x0, x19
    mov x1, x21
    bl cn_shown
    tbnz x0, #63, 98f
    cbz x0, 4f
    ldr w10, [x21, #I_UPDATED_NS]
    NUMBER w11, NS_SECOND
    cmp w10, w11
    b.hs 98f                        // a leap second
    ldr x9, [x21, #I_UPDATED_SEC]
    ADDR x12, SYM(g_dates_raw)
    ldr x12, [x12]
    cbnz x12, 31f
    cmp x9, x28
    b.gt 4f
    b.lt 32f
    cmp x10, x27
    b.hi 4f
    b 32f
31: mov x0, x28                     // a row holds a date that `br` didn't write: SQL compares what stands there
    cmp x27, #0
    mov x1, #2
    csel x1, x1, xzr, ne
    mov x2, #1
    bl SYM(row_date_place)
    ldr x9, [x21, #I_UPDATED_ORDER]
    ldr w10, [x21, #I_UPDATED_NS]
    cmp x9, x0
    b.gt 4f
    b.lt 32f
    cmp x10, x27
    b.hi 4f
32: mov x12, #1
    add x9, x9, x12, lsl #63        // so that they are in order without a sign
    add x11, x23, x24, lsl #4
    str x9, [x11, #K_HIGH]
    str w10, [x11, #K_LOW]
    ldr x12, [x19, #(CN_SET + S_COUNT)]
    sub x12, x12, x22
    str w12, [x11, #K_INDEX]
    add x24, x24, #1
4:  add x21, x21, #ISSUE_SIZE
    sub x22, x22, #1
    b 3b
5:  mov x0, x23
    mov x1, x24
    ldr x2, [x19, #(CN_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    mov x23, x0
    tst x25, #F_JSON
    b.ne 20f
    tst x25, #F_QUIET
    b.ne 97f
    bl SYM(rich_mode)
    tbnz x0, #63, 99f
    cbnz x0, 40f

    SAY st_open
    mov x0, x24
    bl SYM(out_u64)
    SAY st_middle
    mov x0, x20
    bl SYM(out_u64)
    SAY st_end
    mov x25, #0
10: cmp x25, x24
    b.hs 97f
    mov x0, x25
    bl st_issue
    mov x21, x0
    add x25, x25, #1
    mov x0, x25
    bl SYM(out_u64)
    SAY st_dot
    ldp x0, x1, [x21, #I_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    SAY st_bracket
    bl st_age
    bl SYM(out_u64)
    SAY st_d
    ldp x0, x1, [x21, #I_ID]
    mov x2, #0
    bl SYM(out_clean)
    SAY st_space
    mov x0, x21
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x21, #(I_ASSIGNEE + 8)]
    cbz x9, 11f
    mov x0, x21
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    SAY st_who
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    SAY st_who_end
    b 10b
11: SAY cn_new_line
    b 10b

20: SAY st_js_open
    mov x25, #0
21: cmp x25, x24
    b.hs 29f
    mov x0, x25
    bl st_issue
    mov x21, x0
    ADDR x0, st_js_first
    mov x1, #st_js_first_len
    cbz x25, 22f
    ADDR x0, st_js_next
    mov x1, #st_js_next_len
22: bl SYM(out_bytes)
    ldp x0, x1, [x21, #I_CREATED_AT]
    bl SYM(out_bytes)
    SAY st_js_id
    ldp x0, x1, [x21, #I_ID]
    bl SYM(out_quoted)
    SAY st_js_type
    ldp x0, x1, [x21, #I_TYPE]
    bl SYM(out_quoted)
    SAY st_js_priority
    ldr w0, [x21, #I_PRIORITY]
    bl SYM(out_u64)
    SAY st_js_status
    ldp x0, x1, [x21, #I_STATUS]
    bl SYM(out_quoted)
    SAY st_js_title
    mov x0, x21
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    SAY st_js_updated
    ldp x0, x1, [x21, #I_UPDATED_AT]
    bl SYM(out_bytes)
    SAY st_js_quote
    ldr x9, [x21, #(I_ASSIGNEE + 8)]
    cbz x9, 23f
    mov x0, x21
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    SAY st_js_assignee
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
23: SAY cn_js_close
    add x25, x25, #1
    b 21b
29: SAY st_js_end
    b 97f

40: mov x0, #ST_NONE                // a rich terminal. `br` ends only the first line
    bl SYM(txt_new)
    mov x22, x0
    stp x24, x20, [sp, #96]
    ADDR x1, st_head
    add x2, sp, #96
    cbnz x24, 41f
    ADDR x1, st_none
    add x2, sp, #104
41: bl SYM(txt_fmt)
    mov x0, x22
    bl SYM(txt_print)
    cbz x24, 97f
    SAY cn_new_line
    mov x25, #0
42: cmp x25, x24
    b.hs 97f
    mov x0, x25
    bl st_issue
    mov x21, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    bl st_age
    mov x20, x0
    mov x1, #ST_ERROR               // more than 30 days, 7, or fewer
    cmp x20, #30
    b.hi 43f
    mov x1, #ST_WARNING
    cmp x20, #7
    b.hi 43f
    mov x1, #ST_DIM
43: mov x0, x22
    bl SYM(txt_open)
    mov x1, #0                      // at least three digits wide
    cmp x20, #100
    cinc x1, x1, lo
    cmp x20, #10
    cinc x1, x1, lo
    mov x0, x22
    bl SYM(txt_spaces)
    mov x0, x22
    mov x1, x20
    bl SYM(txt_number)
    ldp x9, x10, [x21, #I_STATUS]
    stp x9, x10, [sp, #96]
    add x0, x21, #I_STATUS
    bl SYM(style_state)
    str x0, [sp, #112]
    add x0, sp, #96
    bl SYM(text_clean)
    ldp x9, x10, [x21, #I_ID]
    stp x9, x10, [sp, #128]
    add x0, sp, #128
    bl SYM(text_clean)
    mov x0, x21
    mov x1, #I_TITLE
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, 98f
    add x0, sp, #144
    bl SYM(text_clean)
    mov x0, x22
    ADDR x1, st_line
    add x2, sp, #96
    bl SYM(txt_fmt)
    ldr x9, [x21, #(I_ASSIGNEE + 8)]
    cbz x9, 44f
    mov x0, x21
    mov x1, #I_ASSIGNEE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    add x0, sp, #96
    bl SYM(text_clean)
    mov x0, x22
    ADDR x1, st_line_who
    add x2, sp, #96
    bl SYM(txt_fmt)
44: mov x0, x22
    bl SYM(txt_print)
    add x25, x25, #1
    b 42b
97: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(cmd_stale)

// st_issue(i) -> the issue of cmd_stale's key i
st_issue:
    add x9, x23, x0, lsl #4
    ldr w9, [x9, #K_INDEX]
    ldr x10, [x19, #(CN_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    ret

// st_age() -> whole days from the update of cmd_stale's issue x21 until now, which is never before it
st_age:
    ldr x9, [x21, #I_UPDATED_SEC]
    ldr w10, [x21, #I_UPDATED_NS]
    sub x0, x26, x9
    cmp x27, x10
    b.hs 1f
    sub x0, x0, #1
1:  NUMBER w9, DAY
    udiv x0, x0, x9
    ret

NOTE_STACK
