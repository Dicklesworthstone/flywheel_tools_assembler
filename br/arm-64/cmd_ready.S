// cmd_ready.S (arm64): `br ready` and `br blocked`, JSON and plain text.
// Rules: specs/Graph.antt (S4.1-S4.2), specs/Answer.antt (S4.3-S4.4, S5.2-S5.3, S6.1-S6.2),
// specs/Sifting.antt (S23.7-S23.8), specs/SaidList.antt (S22.5-S22.6), specs/Filters.antt (S48.4-S48.5).
// What isn't ported yet: restore CTX_OUT_LEN and return NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "parts.h"
#include "sysdef.h"

// Local RSTATE struct (allocated zeroed in arena)
#define RS_IS_BLOCKED     0     // u32: 0=ready, 1=blocked
#define RS_IS_JSON        4     // u32
#define RS_IS_QUIET       8     // u32
#define RS_SORT           12    // u32: 0=hybrid, 1=priority, 2=oldest
#define RS_DEFERRED_TOO   16    // u32
#define RS_UNASSIGNED     20    // u32
#define RS_BRIEF          24    // u32
#define RS_DETAILED       28    // u32
#define RS_WRAP           32    // u32
#define RS_HAS_PRIO       36    // u32
#define RS_PRIO_MASK      40    // u32 (bits 0..4)
#define RS_RESTRICTIVE    44    // u32
#define RS_LIMIT          48    // u64
#define RS_NOW_SEC        56    // i64
#define RS_ASSIGNEE_P     64    // ptr
#define RS_ASSIGNEE_N     72    // u64
#define RS_LABELS         80    // STR*
#define RS_NLABELS        88    // u32
#define RS_NLABEL_ANY     92    // u32
#define RS_LABEL_ANY      96    // STR*
#define RS_EXCL_LABELS    104   // STR*
#define RS_NEXCL_LABELS   112   // u32
#define RS_NTYPES         116   // u32
#define RS_TYPES          120   // STR*
#define RS_SET            128   // SET (SET_SIZE = 64)
#define RS_SETUP          192   // SETUP (SU_SIZE = 128)
#define RS_LINE           320   // LINE (L_SIZE = 32)
#define RS_MARKS          352   // u8[N]
#define RS_HOLDS          360   // u8[N]
#define RS_IS_EPIC        368   // u8[N]
#define RS_HAS_OPEN_CHILD 376   // u8[N]
#define RS_TERM           384   // u8[N]
#define RS_PC_HEAD        392   // u32[N] (edge index + 1)
#define RS_PC_CHILD       400   // u32[E]
#define RS_PC_NEXT        408   // u32[E] (edge index + 1)
#define RS_REASONS_PTR    416   // STR*[N]
#define RS_REASONS_CNT    424   // u32[N]
#define RS_WAITS          432   // WAIT*: the rows of blocked_issues_cache
#define RS_WAIT_OF        440   // u32[N] (row + 1), or 0 where `br` doesn't ask them
#define RS_RAW_PRIOS      448   // char**, and how many: --priority
#define RS_LOCAL          464   // u8[N]: RS_MARKS without what waits for another project, which blocked_issues_cache doesn't know. 0 if nothing does
#define RS_EXT            472   // u8[N]: who waits for another project itself, 0 if nobody
#define RS_ONLY_LOCAL     480   // u64: build_reasons_for leaves other projects out
#define RS_NWAITS         488   // u64: how many rows blocked_issues_cache has
#define RS_PARENT         496   // char*: --parent or --epic
#define RS_MEMBERS        504   // u8[N]: who is below it, 0 without a parent
#define RS_STATUSES       512   // STR*, and how many: the policy's workflow.status_groups.ready, or `open`
#define RS_NSTATUSES      520   // u64
#define RS_RECURSIVE      528   // u32
#define RS_ACTOR          532   // u32: --assignee without a value: whoever asks
#define RS_DONE_WAITS     536   // u8[N]: which done issues blocked_issues_cache has, too
#define RS_OPEN           544   // u8[N]: who waits itself for another project that isn't as far, 0 if nobody
#define RS_BY_TIME        552   // u64: 1 where `br` sorts itself, by the times that the dates name, and not SQL by their texts
#define RSTATE_SIZE       560

// Option slots
#define OPT_LIMIT            1
#define OPT_SORT             2
#define OPT_INCLUDE_DEFERRED 3
#define OPT_ASSIGNEE         4
#define OPT_UNASSIGNED       5
#define OPT_LABEL            6
#define OPT_LABEL_ANY        7
#define OPT_EXCLUDE_LABEL    8
#define OPT_TYPE             9
#define OPT_PRIORITY         10
#define OPT_BRIEF            11
#define OPT_WRAP             12
#define OPT_STATS            13
#define OPT_DETAILED         14
#define OPT_FORMAT           15    // format_flags (toon.S) has read it
#define OPT_ROBOT            16    // line_options sets F_JSON for it
#define OPT_PARENT           17
#define OPT_EPIC             18
#define OPT_RECURSIVE        19

RODATA
rd_s_wisp:      .ascii "-wisp-"
lit_list_open:  .ascii "["
lit_list_comma: .ascii ","
lit_list_close: .ascii "]"
lit_external:   .ascii "external:"
// Option names (NUL-terminated for line_options)
s_opt_limit:            .asciz "--limit"
s_opt_sort:             .asciz "--sort"
s_opt_inc_def:          .asciz "--include-deferred"
s_opt_assignee:         .asciz "--assignee"
s_opt_unassigned:       .asciz "--unassigned"
s_opt_label:            .asciz "--label"
s_opt_l:                .asciz "-l"
s_opt_label_any:        .asciz "--label-any"
s_opt_exclude_label:    .asciz "--exclude-label"
s_opt_type:             .asciz "--type"
s_opt_t:                .asciz "-t"
s_opt_priority:         .asciz "--priority"
s_opt_p:                .asciz "-p"
s_opt_brief:            .asciz "--brief"
s_opt_wrap:             .asciz "--wrap"
s_opt_stats:            .asciz "--stats"
s_opt_detailed:         .asciz "--detailed"
s_opt_format:           .asciz "--format"
s_opt_robot:            .asciz "--robot"
s_opt_parent:           .asciz "--parent"
s_opt_epic:             .asciz "--epic"
s_opt_recursive:        .asciz "--recursive"
s_opt_r:                .asciz "-r"

// Empty NUL-terminated dummy for out_quoted(p, 0)
s_empty:                .byte 0

// Keywords & literals
TEXT_LIT lit_hybrid,              "hybrid"
TEXT_LIT lit_priority,            "priority"
TEXT_LIT lit_oldest,              "oldest"
TEXT_LIT lit_blocks,              "blocks"
TEXT_LIT lit_waits_for,           "waits-for"
TEXT_LIT lit_parent_child,        "parent-child"
TEXT_LIT lit_cond_blocks,         "conditional-blocks"
TEXT_LIT lit_closed,              "closed"
TEXT_LIT lit_tombstone,           "tombstone"
TEXT_LIT lit_parent_blocked,      "parent-blocked"
TEXT_LIT lit_child_open,          "child-open"
TEXT_LIT lit_blocked_word,        "blocked"

// JSON fragments
TEXT_LIT j_lbrack,                "["
TEXT_LIT j_rbrack_nl,             "]\n"
TEXT_LIT j_lbrace,                "{"
TEXT_LIT j_rbrace,                "}"
TEXT_LIT j_comma,                 ","
TEXT_LIT j_quote,                 "\""
TEXT_LIT j_k_acceptance,          "\"acceptance_criteria\":"
TEXT_LIT j_k_prereq,              "\"prerequisites\":"
TEXT_LIT j_k_assignee,            "\"assignee\":"
TEXT_LIT j_k_created_at_q,        "\"created_at\":\""
TEXT_LIT j_k_c_created_at_q,      ",\"created_at\":\""
TEXT_LIT j_k_created_by,          ",\"created_by\":"
TEXT_LIT j_k_description,         ",\"description\":"
TEXT_LIT j_k_est_min,             ",\"estimated_minutes\":"
TEXT_LIT j_k_id,                  ",\"id\":"
TEXT_LIT j_k_issue_type,          ",\"issue_type\":"
TEXT_LIT j_k_labels_open,         ",\"labels\":["
TEXT_LIT j_rbrack,                "]"
TEXT_LIT j_k_notes,               ",\"notes\":"
TEXT_LIT j_k_owner,               ",\"owner\":"
TEXT_LIT j_k_priority,            ",\"priority\":"
TEXT_LIT j_k_status,              ",\"status\":"
TEXT_LIT j_k_title,               ",\"title\":"
TEXT_LIT j_k_updated_at_q,        ",\"updated_at\":\""
TEXT_LIT j_blocked_head,          "{\"issues\":["
TEXT_LIT j_blocked_row_head,      "{\"blocked_by\":["
TEXT_LIT j_blocked_count,         "],\"blocked_by_count\":"
TEXT_LIT j_blocked_tail_total,    "],\"total\":"
TEXT_LIT j_blocked_tail_limit,    ",\"limit\":"
TEXT_LIT j_blocked_tail_true,     ",\"offset\":0,\"has_more\":true}\n"
TEXT_LIT j_blocked_tail_false,    ",\"offset\":0,\"has_more\":false}\n"

// Text fragments
TEXT_LIT t_all_complete,          "\xe2\x9c\xa8 All work complete \xe2\x80\x94 no issues to work on\n"
TEXT_LIT t_no_ready,              "\xe2\x9c\xa8 No ready issues \xe2\x80\x94 remaining work is not currently actionable\n"
TEXT_LIT t_no_ready_filt,         "\xe2\x9c\xa8 No ready issues match the requested filters or configured ready status group\n"
TEXT_LIT t_ready_hdr,             "\xf0\x9f\x93\x8b Ready work ("
TEXT_LIT t_ready_one,             " issue with no blockers):\n\n"
TEXT_LIT t_ready_many,            " issues with no blockers):\n\n"
TEXT_LIT t_ready_mid1,            ". [\xe2\x97\x8f P"
TEXT_LIT t_mid_bracket,           "] ["
TEXT_LIT t_rbrack_sp,             "] "
TEXT_LIT t_note_1,                "[note] Showing "
TEXT_LIT t_note_2,                " of "
TEXT_LIT t_note_ready,            " ready issues. Use --limit 0 for all results.\n"
TEXT_LIT t_note_blocked,          " blocked issues. Use --limit 0 for all results.\n"
TEXT_LIT t_colon_sp,              ": "
TEXT_LIT t_nl,                    "\n"
TEXT_LIT t_esc_t,                 "\\t"
TEXT_LIT t_esc_n,                 "\\n"
TEXT_LIT t_esc_r,                 "\\r"
TEXT_LIT hex_chars,               "0123456789abcdef"

RELRO
.p2align 3
ready_opts:
    .quad s_opt_limit
    .long 1, OPT_LIMIT
    .quad s_opt_sort
    .long 1, OPT_SORT
    .quad s_opt_inc_def
    .long 0, OPT_INCLUDE_DEFERRED
    .quad s_opt_assignee
    .long 2, OPT_ASSIGNEE               // its value may be missing
    .quad s_opt_robot
    .long 0, OPT_ROBOT
    .quad s_opt_parent
    .long 1, OPT_PARENT
    .quad s_opt_epic
    .long 1, OPT_EPIC
    .quad s_opt_recursive
    .long 0, OPT_RECURSIVE
    .quad s_opt_r
    .long 0, OPT_RECURSIVE
    .quad s_opt_unassigned
    .long 0, OPT_UNASSIGNED
    .quad s_opt_label
    .long 1, OPT_LABEL
    .quad s_opt_l
    .long 1, OPT_LABEL
    .quad s_opt_label_any
    .long 1, OPT_LABEL_ANY
    .quad s_opt_exclude_label
    .long 1, OPT_EXCLUDE_LABEL
    .quad s_opt_type
    .long 1, OPT_TYPE
    .quad s_opt_t
    .long 1, OPT_TYPE
    .quad s_opt_priority
    .long 1, OPT_PRIORITY
    .quad s_opt_p
    .long 1, OPT_PRIORITY
    .quad s_opt_brief
    .long 0, OPT_BRIEF
    .quad s_opt_wrap
    .long 0, OPT_WRAP
    .quad s_opt_stats
    .long 0, OPT_STATS
    .quad s_opt_format
    .long 1, OPT_FORMAT
    .quad 0
    .long 0, 0

.p2align 3
blocked_opts:
    .quad s_opt_robot
    .long 0, OPT_ROBOT
    .quad s_opt_limit
    .long 1, OPT_LIMIT
    .quad s_opt_detailed
    .long 0, OPT_DETAILED
    .quad s_opt_wrap
    .long 0, OPT_WRAP
    .quad s_opt_stats
    .long 0, OPT_STATS
    .quad s_opt_format
    .long 1, OPT_FORMAT
    .quad s_opt_type
    .long 1, OPT_TYPE
    .quad s_opt_t
    .long 1, OPT_TYPE
    .quad s_opt_priority
    .long 1, OPT_PRIORITY
    .quad s_opt_p
    .long 1, OPT_PRIORITY
    .quad s_opt_label
    .long 1, OPT_LABEL
    .quad s_opt_l
    .long 1, OPT_LABEL
    .quad 0
    .long 0, 0

TEXT

// int64_t cmd_ready(void): handles `br ready`. Returns 0 on success or NOT_MINE.
FN(cmd_ready)
    mov w0, #0
    b cmd_common
END(cmd_ready)

// int64_t cmd_blocked(void): handles `br blocked`. Returns 0 on success or NOT_MINE.
FN(cmd_blocked)
    mov w0, #1
    b cmd_common
END(cmd_blocked)

// int64_t cmd_common(uint32_t is_blocked)
cmd_common:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    mov w21, w0                         // is_blocked
    ADDR x20, SYM(g_ctx)
    ldr x22, [x20, #CTX_OUT_LEN]        // save orig out_len for clean rollback

    mov x0, #RSTATE_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                         // x19 = RSTATE*
    str w21, [x19, #RS_IS_BLOCKED]

    // Default limit: 0 for ready, 50 for blocked
    mov x9, #50
    cmp w21, #0
    csel x9, x9, xzr, ne
    str x9, [x19, #RS_LIMIT]

    // The line first: it adds the flags that stand behind the command
    cbnz w21, 1f
    ADDR x0, ready_opts
    b 2f
1:  ADDR x0, blocked_opts
2:  mov x1, #0
    add x2, x19, #RS_LINE
    bl SYM(line_options)
    cbnz x0, .Lcc_not_mine

    // Read global flags
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #RS_IS_JSON]
    tst x9, #F_QUIET
    cset w11, ne
    str w11, [x19, #RS_IS_QUIET]

    cbnz w10, .Lcc_clock
    ldr w11, [x19, #RS_IS_QUIET]
    cbnz w11, .Lcc_clock

.Lcc_clock:
    // Ready needs the clock, as the database rounds it: close to its end a second is the next one
    cbnz w21, .Lcc_opts
    mov x0, #0
    add x1, x19, #RS_NOW_SEC
    bl SYM(date_database_second)
    cbnz x0, .Lcc_not_mine

.Lcc_opts:
    // Neither ready nor blocked accepts positional words
    ldr w9, [x19, #(RS_LINE + L_NWORDS)]
    cbnz w9, .Lcc_not_mine

    mov x0, x19
    bl parse_opts
    tbnz x0, #63, .Lcc_not_mine

.Lcc_open:
    add x0, x19, #RS_SETUP
    bl SYM(setup_open)
    cbnz x0, .Lcc_not_mine

    add x0, x19, #RS_SETUP
    add x1, x19, #RS_SET
    bl SYM(issue_all)
    cbnz x0, .Lcc_not_mine

    mov x0, x19
    bl build_graph
    tbnz x0, #63, .Lcc_not_mine
    mov x0, x19
    bl check_waits
    cbnz x0, .Lcc_not_mine
    ldr w9, [x19, #RS_IS_BLOCKED]       // `blocked` loads the whole configuration first, unless it answers with JSON
    cbz w9, 12f
    ldr w9, [x19, #RS_IS_JSON]
    cbnz w9, 11f
    add x0, x19, #RS_SETUP
    bl SYM(config_refused)
    tbnz x0, #63, .Lcc_not_mine
    cbnz x0, .Lcc_done
    b 1f
11: ldr x9, [x19, #RS_EXT]
    cbz x9, 1f
    add x0, x19, #RS_SETUP
    bl SYM(config_refused)
    tbnz x0, #63, .Lcc_not_mine
    cbnz x0, .Lcc_done
    b 1f
12: mov x0, x19
    bl ready_asks
    tbnz x0, #63, .Lcc_not_mine
    cbnz x0, .Lcc_done
1:  cbz w21, 15f                    // `blocked` looks at the other projects before it reads what it was asked for
    ldr x9, [x19, #RS_EXT]
    cbz x9, 15f
    add x0, x19, #RS_SETUP
    ADDR x1, SYM(cmd_blocked)
    bl SYM(projects_ask)
    tbnz x0, #63, .Lcc_not_mine
    cbnz x0, .Lcc_parts
15: mov x0, x19
    bl check_priorities
    tbnz x0, #63, .Lcc_not_mine
    cbnz x0, .Lcc_done

    mov x0, x19
    cbnz w21, 3f
    bl run_ready
    b 4f
3:  bl run_blocked
4:  tbnz x0, #63, .Lcc_not_mine
.Lcc_parts:
    and x0, x0, #(PARTS_DONE - 1)   // the command has run again for that, perhaps
    b .Lcc_done

.Lcc_not_mine:
    str x22, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcc_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ready_asks(RSTATE *): what `br ready` finds out between the tracker and the issues, in its order: who --assignee without a value is, the
// parent, and which statuses the policy calls ready. 0, a status after the message, or NOT_MINE
#define IDR_INDEX 16                // ids.S: ID_RES
#define IDR_SIZE  48
#define RA_FRAME (48 + IDR_SIZE)
ready_asks:
    stp x29, x30, [sp, #-RA_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] the policy  [sp, #40] is it the default  [sp, #48] ID_RES
    mov x19, x0
    ldr x9, [x19, #RS_PARENT]       // the first two ask for the whole configuration
    ldr w10, [x19, #RS_ACTOR]
    orr x9, x9, x10
    cbz x9, 4f
    add x0, x19, #RS_SETUP
    bl SYM(config_refused)
    cbnz x0, 9f

    ldr w9, [x19, #RS_ACTOR]
    cbz w9, 2f
    add x0, x19, #RS_SETUP
    mov x1, #0
    add x2, x19, #RS_ASSIGNEE_P
    bl SYM(write_actor)
    cbnz x0, 8f

2:  ldr x20, [x19, #RS_PARENT]
    cbz x20, 4f
    mov x0, x20
    bl local_strlen
    mov x3, x0
    add x0, x19, #RS_SET
    add x1, x19, #(RS_SETUP + SU_PREFIX)
    mov x2, x20
    add x4, sp, #48
    bl SYM(id_resolve)
    cbz x0, 3f
    tbnz x0, #63, 8f
    add x1, sp, #48
    bl SYM(id_emit_error)
    b 9f
3:  mov x0, x19
    ldr x1, [sp, #(48 + IDR_INDEX)]
    bl ready_members

4:  add x0, x19, #RS_SETUP
    add x1, sp, #32
    bl SYM(policy_load_quiet)       // setup_open has read it once and said what was to be said
    cbnz x0, 8f
    ldr x0, [sp, #32]
    add x1, x19, #RS_STATUSES
    add x2, x19, #RS_NSTATUSES
    add x3, sp, #40
    bl SYM(policy_ready_statuses)
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cbnz x9, 7f
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    mov x20, #0
5:  ldr x9, [x19, #RS_NSTATUSES]
    cmp x20, x9
    b.hs 7f
    ldr x9, [x19, #RS_STATUSES]
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    cmp x1, #9                      // tombstone
    b.eq 8f
    bl is_terminal_str
    cbnz x0, 6f
51: add x20, x20, #1
    b 5b
6:  // Done issues, too. Whether `br` holds one of them for waiting isn't known here, so none may wait, in the graph or in the database
    ldr x10, [x19, #(RS_SET + S_COUNT)]
    ldr x11, [x19, #RS_TERM]
    ldr x12, [x19, #RS_MARKS]
    ldr x13, [x19, #RS_IS_EPIC]
    ldr x14, [x19, #RS_HAS_OPEN_CHILD]
    mov x9, #0
61: cmp x9, x10
    b.hs 63f
    ldrb w0, [x11, x9]
    cbz w0, 62f
    ldrb w0, [x12, x9]
    ldrb w1, [x13, x9]
    ldrb w2, [x14, x9]
    and w1, w1, w2
    orr w0, w0, w1
    cbnz w0, 8f
62: add x9, x9, #1
    b 61b
63: ldr x20, [x19, #RS_WAITS]
    ldr x9, [x19, #RS_NWAITS]
    str x9, [sp, #40]
64: ldr x9, [sp, #40]
    cbz x9, 7f
    sub x9, x9, #1
    str x9, [sp, #40]
    add x0, x19, #RS_SET
    ldp x1, x2, [x20], #32
    bl SYM(set_find)
    tbnz x0, #63, 8f
    ldr x9, [x19, #RS_TERM]
    ldrb w9, [x9, x0]
    cbz w9, 64b
    b 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #RA_FRAME
    ret

// ready_members(RSTATE *, u64 parent): RS_MEMBERS says who is a child of it or, with --recursive, anywhere below. Unlike in build_graph,
// wisps count between the two, and the parent isn't its own child.
ready_members:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x28, x1                     // the parent
    ldr x20, [x19, #(RS_SET + S_COUNT)]
    ldr x21, [x19, #(RS_SET + S_ISSUES)]
    mov x9, x21
    mov x10, x20
    mov x22, #0                     // how many links
1:  cbz x10, 2f
    ldr w11, [x9, #I_NDEPS]
    add x22, x22, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  add x0, x20, x20, lsl #3        // a byte for each, and two numbers
    add x0, x0, x22, lsl #3         // and two for each link
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x23, x0                     // u32 head[N]: a link + 1
    add x24, x23, x20, lsl #2       // u32 queue[N]
    add x25, x24, x20, lsl #2       // u32 child[E], and next[E] behind it
    add x26, x25, x22, lsl #3       // u8 members[N]
    str x26, [x19, #RS_MEMBERS]

    mov x27, #0                     // the links so far
    mov x9, #0
3:  cmp x9, x20                     // each issue's links to a parent
    b.hs 6f
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x21
    ldr w11, [x10, #I_NDEPS]
    ldr x10, [x10, #I_DEPS]
4:  cbz w11, 5f
    stp x9, x10, [sp, #-32]!
    str x11, [sp, #16]
    ldp x0, x1, [x10, #D_TYPE]
    bl classify_dep_type
    cmp x0, #2
    b.ne 41f
    ldr x10, [sp, #8]
    add x0, x19, #RS_SET
    ldp x1, x2, [x10, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 41f
    ldr x9, [sp]
    ldr w10, [x23, x0, lsl #2]
    str w9, [x25, x27, lsl #2]
    add x11, x25, x22, lsl #2
    str w10, [x11, x27, lsl #2]
    add x27, x27, #1
    str w27, [x23, x0, lsl #2]
41: ldr x11, [sp, #16]
    ldp x9, x10, [sp], #32
    add x10, x10, #DEP_SIZE
    sub w11, w11, #1
    b 4b
5:  add x9, x9, #1
    b 3b

6:  add x11, x25, x22, lsl #2       // next
    str w28, [x24]
    mov x9, #0                      // the queue's first, and its end
    mov x10, #1
    mov w15, #1
    ldr w16, [x19, #RS_RECURSIVE]
7:  cmp x9, x10
    b.hs 9f
    ldr w12, [x24, x9, lsl #2]
    add x9, x9, #1
    ldr w13, [x23, x12, lsl #2]
8:  cbz w13, 85f
    sub w13, w13, #1
    ldr w14, [x25, x13, lsl #2]
    ldr w13, [x11, x13, lsl #2]
    cmp x14, x28
    b.eq 8b
    ldrb w12, [x26, x14]
    cbnz w12, 8b
    strb w15, [x26, x14]
    str w14, [x24, x10, lsl #2]
    add x10, x10, #1
    b 8b
85: cbnz w16, 7b
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rs_others_refused(x19 = RSTATE *): NOT_MINE if `br` loads the configuration for the other projects, and wouldn't take it. Else 0
rs_others_refused:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x0, #0
    ldr x9, [x19, #RS_EXT]
    cbz x9, 9f
    add x0, x19, #RS_SETUP
    add x1, sp, #16
    bl SYM(config_is_refused)
    cmp x0, #0
    csetm x0, ne
9:  ldp x29, x30, [sp], #32
    ret

// check_priorities(RSTATE *): --priority. 0, a status after the message, or NOT_MINE
check_priorities:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #RS_RAW_PRIOS]
    cbz x1, 8f
    ldr w9, [x19, #RS_IS_BLOCKED]   // as JSON, `blocked` reads it only if anything may be blocked
    ldr w10, [x19, #RS_IS_JSON]
    tst w9, w10
    b.eq 1f
    ldr x9, [x19, #RS_EXT]
    cbnz x9, 1f
    ldr x9, [x19, #(RS_SET + S_FROM_DB)]
    cbnz x9, 12f
    ldr x11, [x19, #(RS_SET + S_COUNT)]     // `br` has just made its rows from the file: also for done ones
    ldr x13, [x19, #RS_MARKS]
    ldr x14, [x19, #RS_IS_EPIC]
    ldr x15, [x19, #RS_HAS_OPEN_CHILD]
    mov x9, #0
11: cmp x9, x11
    b.hs 8f
    ldrb w10, [x14, x9]
    ldrb w12, [x15, x9]
    and w10, w10, w12
    ldrb w12, [x13, x9]
    orr w10, w10, w12
    add x9, x9, #1
    cbz w10, 11b
    add x2, x19, #RS_PRIO_MASK
    bl SYM(priority_filter)
    cbnz x0, 9f
    b 13f
12:
    ldr x9, [x19, #RS_WAIT_OF]
    cbz x9, 1f
    ldr x9, [x19, #RS_NWAITS]
    cbz x9, 8f
1:  add x2, x19, #RS_PRIO_MASK
    bl SYM(priority_filter)
    cbnz x0, 2f
13: ldr w9, [x19, #RS_PRIO_MASK]    // nothing asked for: any for `ready`, and none for `blocked`
    ldr w10, [x19, #RS_IS_BLOCKED]
    orr w10, w9, w10
    cmp w10, #0
    cset w10, ne
    str w10, [x19, #RS_HAS_PRIO]
    cbz w9, 8f
    mov w10, #1
    str w10, [x19, #RS_RESTRICTIVE]
    b 8f
2:  ldr w9, [x19, #RS_IS_BLOCKED]   // and if the port can't tell whether `br` sees anything in its rows, it has to be there
    ldr w10, [x19, #RS_IS_JSON]
    tst w9, w10
    b.eq 9f
    ldr x9, [x19, #RS_EXT]
    ldr x10, [x19, #RS_WAIT_OF]
    orr x9, x9, x10
    cbnz x9, 9f
    ldr x11, [x19, #(RS_SET + S_COUNT)]
    ldr x12, [x19, #RS_TERM]
    ldr x13, [x19, #RS_MARKS]
    ldr x14, [x19, #RS_IS_EPIC]
    ldr x15, [x19, #RS_HAS_OPEN_CHILD]
    mov x9, #0
3:  cmp x9, x11
    b.hs 7f
    ldrb w10, [x12, x9]
    cbnz w10, 4f
    ldrb w10, [x13, x9]
    cbnz w10, 9f
    ldrb w10, [x14, x9]
    ldrb w16, [x15, x9]
    tst w10, w16
    b.ne 9f
4:  add x9, x9, #1
    b 3b
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// local_strlen(const char *s): length of C string
local_strlen:
    mov x1, x0
1:  ldrb w2, [x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:  sub x0, x1, x0
    ret

// natural_read(const char *s, uint64_t *out): 0 on success, NOT_MINE on error.
// Exact 0..18446744073709551615 (UINT64_MAX), digits only, non-empty, and perhaps a + before them, as Rust reads a number.
FN(natural_read)
    ldrb w6, [x0]
    cmp w6, #'+'
    cinc x0, x0, eq
    mov x2, #0                          // acc
    mov x3, #0                          // count
    // limit_div10 = 1844674407370955161 = 0x1999999999999999
    movz x4, #0x9999
    movk x4, #0x9999, lsl #16
    movk x4, #0x9999, lsl #32
    movk x4, #0x1999, lsl #48
    mov x5, #10
1:  ldrb w6, [x0], #1
    cbz w6, 2f
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    cmp x2, x4
    b.hi 9f
    b.lo 3f
    cmp w6, #5
    b.hi 9f
3:  madd x2, x2, x5, x6
    add x3, x3, #1
    b 1b
2:  cbz x3, 9f
    str x2, [x1]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret
END(natural_read)

// parse_opts(RSTATE *st): parses L_OPTIONS into RSTATE. 0 or NOT_MINE.
parse_opts:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                         // RSTATE*
    ldr w20, [x19, #(RS_LINE + L_NOPTIONS)]
    cbz w20, .Lpo_ok

    // Pre-allocate worst-case STR arrays for repeatable filters: 4 * nopts * 16 bytes
    uxtw x21, w20
    lsl x0, x21, #6                     // nopts * 64
    bl SYM(arena_alloc)
    str x0, [x19, #RS_LABELS]
    lsl x9, x21, #4
    add x0, x0, x9
    str x0, [x19, #RS_LABEL_ANY]
    add x0, x0, x9
    str x0, [x19, #RS_EXCL_LABELS]
    add x0, x0, x9
    str x0, [x19, #RS_TYPES]

    ldr x22, [x19, #(RS_LINE + L_OPTIONS)]
    mov w23, #0                         // index i
    mov w24, #0                         // seen_mask for non-repeatable slots

.Lpo_loop:
    cmp w23, w20
    b.hs .Lpo_after
    uxtw x9, w23
    lsl x9, x9, #4
    ldr x25, [x22, x9]                  // slot
    add x9, x9, #8
    ldr x26, [x22, x9]                  // value C string
    cbz x26, .Lpo_bad

    cmp x25, #OPT_LIMIT
    b.eq .Lpo_limit
    cmp x25, #OPT_SORT
    b.eq .Lpo_sort
    cmp x25, #OPT_INCLUDE_DEFERRED
    b.eq .Lpo_inc_def
    cmp x25, #OPT_ASSIGNEE
    b.eq .Lpo_assignee
    cmp x25, #OPT_UNASSIGNED
    b.eq .Lpo_unassigned
    cmp x25, #OPT_LABEL
    b.eq .Lpo_label
    cmp x25, #OPT_LABEL_ANY
    b.eq .Lpo_label_any
    cmp x25, #OPT_EXCLUDE_LABEL
    b.eq .Lpo_excl_label
    cmp x25, #OPT_TYPE
    b.eq .Lpo_type
    cmp x25, #OPT_PRIORITY
    b.eq .Lpo_priority
    cmp x25, #OPT_BRIEF
    b.eq .Lpo_brief
    cmp x25, #OPT_WRAP
    b.eq .Lpo_wrap
    cmp x25, #OPT_STATS
    b.eq .Lpo_stats
    cmp x25, #OPT_DETAILED
    b.eq .Lpo_detailed
    cmp x25, #OPT_FORMAT
    b.eq .Lpo_next
    cmp x25, #OPT_ROBOT
    b.eq .Lpo_next
    cmp x25, #OPT_RECURSIVE
    b.eq .Lpo_recursive
    cmp x25, #OPT_PARENT
    b.eq .Lpo_parent
    cmp x25, #OPT_EPIC
    b.eq .Lpo_epic
    b .Lpo_bad

.Lpo_epic:                              // --parent with --recursive
    mov w9, #1
    str w9, [x19, #RS_RECURSIVE]
.Lpo_parent:
    ldr x9, [x19, #RS_PARENT]           // once, and one of the two
    cbnz x9, .Lpo_bad
    str x26, [x19, #RS_PARENT]
    mov x0, x26
    bl local_strlen
    mov x1, x0
    mov x0, x26
    bl SYM(k_utf8)
    cbz x0, .Lpo_bad
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_recursive:
    mov w9, #1
    str w9, [x19, #RS_RECURSIVE]
    b .Lpo_next

.Lpo_limit:
    tbnz w24, #OPT_LIMIT, .Lpo_bad
    orr w24, w24, #(1 << OPT_LIMIT)
    mov x0, x26
    add x1, x19, #RS_LIMIT
    bl SYM(natural_read)
    tbnz x0, #63, .Lpo_bad
    b .Lpo_next

.Lpo_sort:
    tbnz w24, #OPT_SORT, .Lpo_bad
    orr w24, w24, #(1 << OPT_SORT)
    mov x0, x26
    bl local_strlen
    mov x21, x0
    mov x16, #lit_hybrid_len
    cmp x21, x16
    b.ne 1f
    mov x0, x26
    ADDR x1, lit_hybrid
    mov x2, #lit_hybrid_len
    bl SYM(k_equal)
    cbz x0, 1f
    str wzr, [x19, #RS_SORT]
    b .Lpo_next
1:
    mov x16, #lit_priority_len
    cmp x21, x16
    b.ne 2f
    mov x0, x26
    ADDR x1, lit_priority
    mov x2, #lit_priority_len
    bl SYM(k_equal)
    cbz x0, 2f
    mov w9, #1
    str w9, [x19, #RS_SORT]
    b .Lpo_next
2:
    mov x16, #lit_oldest_len
    cmp x21, x16
    b.ne .Lpo_bad
    mov x0, x26
    ADDR x1, lit_oldest
    mov x2, #lit_oldest_len
    bl SYM(k_equal)
    cbz x0, .Lpo_bad
    mov w9, #2
    str w9, [x19, #RS_SORT]
    b .Lpo_next

.Lpo_inc_def:
    tbnz w24, #OPT_INCLUDE_DEFERRED, .Lpo_bad
    orr w24, w24, #(1 << OPT_INCLUDE_DEFERRED)
    mov w9, #1
    str w9, [x19, #RS_DEFERRED_TOO]
    b .Lpo_next

.Lpo_assignee:
    tbnz w24, #OPT_ASSIGNEE, .Lpo_bad
    orr w24, w24, #(1 << OPT_ASSIGNEE)
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    ldrb w9, [x26]
    cbnz w9, 1f
    mov w9, #1                          // without a value: ready_asks finds out who it is
    str w9, [x19, #RS_ACTOR]
    b .Lpo_next
1:  mov x0, x26
    bl local_strlen
    mov x21, x0
    mov x0, x26
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, .Lpo_bad
    str x26, [x19, #RS_ASSIGNEE_P]
    str x21, [x19, #RS_ASSIGNEE_N]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_unassigned:
    tbnz w24, #OPT_UNASSIGNED, .Lpo_bad
    orr w24, w24, #(1 << OPT_UNASSIGNED)
    mov w9, #1
    str w9, [x19, #RS_UNASSIGNED]
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_label:
    bl check_non_dash_utf8
    tbnz x0, #63, .Lpo_bad
    ldr x9, [x19, #RS_LABELS]
    ldr w10, [x19, #RS_NLABELS]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    stp x26, x0, [x16]
    add w10, w10, #1
    str w10, [x19, #RS_NLABELS]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_label_any:
    bl check_non_dash_utf8
    tbnz x0, #63, .Lpo_bad
    ldr x9, [x19, #RS_LABEL_ANY]
    ldr w10, [x19, #RS_NLABEL_ANY]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    stp x26, x0, [x16]
    add w10, w10, #1
    str w10, [x19, #RS_NLABEL_ANY]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_excl_label:
    bl check_non_dash_utf8
    tbnz x0, #63, .Lpo_bad
    ldr x9, [x19, #RS_EXCL_LABELS]
    ldr w10, [x19, #RS_NEXCL_LABELS]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    stp x26, x0, [x16]
    add w10, w10, #1
    str w10, [x19, #RS_NEXCL_LABELS]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_type:
    mov x0, x26
    bl local_strlen
    ldr x9, [x19, #RS_TYPES]
    ldr w10, [x19, #RS_NTYPES]
    add x9, x9, x10, lsl #4
    stp x26, x0, [x9]
    mov x0, x9
    mov x1, x9
    bl SYM(text_lower)
    ldr w10, [x19, #RS_NTYPES]
    add w10, w10, #1
    str w10, [x19, #RS_NTYPES]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_priority:                      // read behind the database
    ldr x9, [x19, #RS_RAW_PRIOS]
    cbnz x9, 1f
    uxtw x0, w20
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x19, #RS_RAW_PRIOS]
    mov x9, x0
1:  ldr x10, [x19, #(RS_RAW_PRIOS + 8)]
    str x26, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x19, #(RS_RAW_PRIOS + 8)]
    b .Lpo_next

.Lpo_brief:
    tbnz w24, #OPT_BRIEF, .Lpo_bad
    orr w24, w24, #(1 << OPT_BRIEF)
    mov w9, #1
    str w9, [x19, #RS_BRIEF]
    b .Lpo_next

.Lpo_wrap:
    tbnz w24, #OPT_WRAP, .Lpo_bad
    orr w24, w24, #(1 << OPT_WRAP)
    mov w9, #1
    str w9, [x19, #RS_WRAP]
    b .Lpo_next

.Lpo_stats:
    tbnz w24, #OPT_STATS, .Lpo_bad
    orr w24, w24, #(1 << OPT_STATS)
    b .Lpo_next

.Lpo_detailed:
    tbnz w24, #OPT_DETAILED, .Lpo_bad
    orr w24, w24, #(1 << OPT_DETAILED)
    mov w9, #1
    str w9, [x19, #RS_DETAILED]
    b .Lpo_next

.Lpo_next:
    add w23, w23, #1
    b .Lpo_loop

.Lpo_after:
    // Conflict: --assignee and --unassigned cannot be combined
    ldr x9, [x19, #RS_ASSIGNEE_P]
    ldr w10, [x19, #RS_ACTOR]
    orr x9, x9, x10
    cbz x9, .Lpo_ok
    ldr w10, [x19, #RS_UNASSIGNED]
    cbnz w10, .Lpo_bad

.Lpo_ok:
    mov x0, #0
    b .Lpo_ret
.Lpo_bad:
    mov x0, #NOT_MINE
.Lpo_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Helper called from parse_opts with x26 = C string: rejects "-x" (allows "-"), checks k_utf8.
// Returns length in x0, or NOT_MINE. Clobbers x0-x2, x9-x10, x21.
check_non_dash_utf8:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldrb w9, [x26]
    cmp w9, #'-'
    b.ne 1f
    ldrb w10, [x26, #1]
    cbnz w10, 9f
1:  mov x0, x26
    bl local_strlen
    mov x21, x0
    mov x0, x26
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x21
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x29, x30, [sp], #16
    ret

// get_issue_str(const ISSUE *it, uint64_t field_off, STR *out) -> 0 or NOT_MINE.
// Unescapes via json_unescape if I_RAW bit (field_off >> 4) is set.
get_issue_str:
    add x16, x0, x1                // p, n
    ldp x3, x4, [x16]
    cbz x3, .Lgis_empty
    cbz x4, .Lgis_empty
    ldr x5, [x0, #I_RAW]
    lsr x6, x1, #4
    lsr x5, x5, x6
    tbnz x5, #0, .Lgis_raw
    stp x3, x4, [x2]
    mov x0, #0
    ret
.Lgis_empty:
    stp xzr, xzr, [x2]
    mov x0, #0
    ret
.Lgis_raw:
    mov x0, x3
    mov x1, x4
    b SYM(json_unescape)

// uint64_t link_kind(const uint8_t *p, uint64_t n) -> 1=blocking, 2=parent-child, 0=other.
// ASCII case-insensitive, '_' treated as '-'.
FN(link_kind)
classify_dep_type:
    cmp x1, #6
    b.eq .Lcdt_blocks
    cmp x1, #9
    b.eq .Lcdt_waits
    cmp x1, #12
    b.eq .Lcdt_parent
    cmp x1, #18
    b.eq .Lcdt_cond
    mov x0, #0
    ret
.Lcdt_blocks:
    ADDR x2, lit_blocks
    mov x3, #1
    b .Lcdt_cmp
.Lcdt_waits:
    ADDR x2, lit_waits_for
    mov x3, #1
    b .Lcdt_cmp
.Lcdt_parent:
    ADDR x2, lit_parent_child
    mov x3, #2
    b .Lcdt_cmp
.Lcdt_cond:
    ADDR x2, lit_cond_blocks
    mov x3, #1
.Lcdt_cmp:
    mov x4, #0
1:  cmp x4, x1
    b.hs 3f
    ldrb w5, [x0, x4]
    sub w6, w5, #'A'
    cmp w6, #25
    b.hi 2f
    add w5, w5, #32
2:  cmp w5, #'_'
    b.ne 4f
    mov w5, #'-'
4:  ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 5f
    add x4, x4, #1
    b 1b
3:  mov x0, x3
    ret
5:  mov x0, #0
    ret
END(link_kind)

// is_external(const uint8_t *p, uint64_t n) -> 1 if it begins with "external:", 2 if it does with other letters than small ones, else 0
is_external:
    cmp x1, #9
    b.lo 3f
    ADDR x2, lit_external
    mov x3, #0
    mov x6, #1
1:  ldrb w4, [x0, x3]
    ldrb w5, [x2, x3]
    cmp w4, w5
    b.eq 2f
    sub w7, w5, #32
    cmp w4, w7
    b.ne 3f
    mov x6, #2
2:  add x3, x3, #1
    cmp x3, #9
    b.lo 1b
    mov x0, x6
    ret
3:  mov x0, #0
    ret

// is_terminal_str(const uint8_t *p, uint64_t n) -> 1 if "closed" or "tombstone", else 0.
is_terminal_str:
    cmp x1, #6
    b.eq 1f
    cmp x1, #9
    b.eq 2f
    mov x0, #0
    ret
1:  ADDR x2, lit_closed
    b 3f
2:  ADDR x2, lit_tombstone
3:  mov x3, #0
4:  cmp x3, x1
    b.hs 5f
    ldrb w4, [x0, x3]
    ldrb w5, [x2, x3]
    cmp w4, w5
    b.ne 6f
    add x3, x3, #1
    b 4b
5:  mov x0, #1
    ret
6:  mov x0, #0
    ret

// build_graph(RSTATE *st) -> 0 or NOT_MINE.
// Computes marks, holds, is_epic, has_open_child, term, parent->child adjacency, and BFS propagation.
build_graph:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = scratch STR

    mov x19, x0                         // RSTATE*
    ldr x20, [x19, #(RS_SET + S_COUNT)]
    cbz x20, .Lbg_ok
    ldr x21, [x19, #(RS_SET + S_ISSUES)]

    // Allocate 5 * N bytes for marks, holds, is_epic, has_open_child, term
    add x0, x20, x20, lsl #2            // 5 * N
    bl SYM(arena_alloc)
    str x0, [x19, #RS_MARKS]
    add x0, x0, x20
    str x0, [x19, #RS_HOLDS]
    add x0, x0, x20
    str x0, [x19, #RS_IS_EPIC]
    add x0, x0, x20
    str x0, [x19, #RS_HAS_OPEN_CHILD]
    add x0, x0, x20
    str x0, [x19, #RS_TERM]

    // Pass 1: classify each issue and sum total deps
    mov x22, #0                         // i = 0
    mov x23, #0                         // total_deps = 0
    mov x24, x21                        // cur ISSUE*
.Lbg_p1:
    cmp x22, x20
    b.hs .Lbg_p1_done
    ldr w9, [x24, #I_NDEPS]
    add x23, x23, x9
    ldr w25, [x24, #I_BITS]

    // Check terminal: IB_TERMINAL or status == "closed"|"tombstone"
    mov w26, #0
    tbnz w25, #4, 1f                    // IB_TERMINAL = 16
    mov x0, x24
    mov x1, #I_STATUS
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lbg_bad
    ldp x0, x1, [sp, #80]
    bl is_terminal_str
    cbz x0, 2f
1:  mov w26, #1
    ldr x9, [x19, #RS_TERM]
    strb w26, [x9, x22]
2:  // holds[i] = !term && !template
    cbnz w26, 3f
    tbnz w25, #1, 3f                    // IB_TEMPLATE = 2
    mov w10, #1
    ldr x9, [x19, #RS_HOLDS]
    strb w10, [x9, x22]
3:  // is_epic[i] = (type == "epic")
    mov x0, x24
    mov x1, #I_TYPE
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lbg_bad
    ldp x9, x10, [sp, #80]
    cmp x10, #4
    b.ne .Lbg_p1_next
    ldr w11, [x9]
    // "epic" = 0x63697065
    movz w12, #0x7065
    movk w12, #0x6369, lsl #16
    cmp w11, w12
    b.ne .Lbg_p1_next
    mov w10, #1
    ldr x9, [x19, #RS_IS_EPIC]
    strb w10, [x9, x22]

.Lbg_p1_next:
    add x22, x22, #1
    add x24, x24, #ISSUE_SIZE
    b .Lbg_p1

.Lbg_p1_done:
    // Allocate pc_head[N], queue[N], and (if total_deps > 0) pc_child[total_deps], pc_next[total_deps]
    lsl x0, x20, #3                     // 2 * 4 * N (pc_head + queue)
    bl SYM(arena_alloc)
    str x0, [x19, #RS_PC_HEAD]
    add x26, x0, x20, lsl #2            // x26 = BFS queue (u32[N])

    cbz x23, .Lbg_ok                    // no deps at all -> done!
    lsl x0, x23, #3                     // 2 * 4 * total_deps
    bl SYM(arena_alloc)
    str x0, [x19, #RS_PC_CHILD]
    add x0, x0, x23, lsl #2
    str x0, [x19, #RS_PC_NEXT]

    // Pass 2: scan dependencies, set direct/external marks and build parent->child adjacency
    mov x22, #0                         // i = 0
    mov x23, #0                         // pc_count = 0
    mov x24, x21                        // cur ISSUE*
.Lbg_p2:
    cmp x22, x20
    b.hs .Lbg_bfs
    ldr w9, [x24, #I_BITS]
    ldr w25, [x24, #I_NDEPS]
    cbz w25, .Lbg_p2_next
    ldr x21, [x24, #I_DEPS]             // reuse x21 temporarily for DEP*
    // Note: restore x21 not needed since we use x24 for ISSUE*

.Lbg_dep_loop:
    ldp x0, x1, [x21, #D_TYPE]
    bl classify_dep_type
    cbz x0, .Lbg_dep_next
    cmp x0, #2
    b.eq .Lbg_dep_pc

    // kind == 1 (blocking)
    add x0, x19, #RS_SET
    ldp x1, x2, [x21, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 1f
    ldr x9, [x19, #RS_HOLDS]
    ldrb w10, [x9, x0]
    cbz w10, 1f
    ldr x9, [x19, #RS_MARKS]
    mov w10, #1
    strb w10, [x9, x22]
1:  // Another project's? For these `br` looks behind the others (Graph.antt: is_held || is_ext_held_edges)
    ldp x0, x1, [x21, #D_TARGET]
    bl is_external
    cbz x0, .Lbg_dep_next
    cmp x0, #1
    b.ne .Lbg_bad
    ldr x0, [x19, #RS_EXT]
    cbnz x0, 12f
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #RS_EXT]
12: mov w10, #1
    strb w10, [x0, x22]
    bl SYM(projects_known)
    cbz x0, .Lbg_dep_next           // `br` looks at them later
    ldp x0, x1, [x21, #D_TARGET]
    bl SYM(project_has)
    cbnz x0, .Lbg_dep_next
    ldr x0, [x19, #RS_OPEN]
    cbnz x0, 13f
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #RS_OPEN]
13: mov w10, #1
    strb w10, [x0, x22]
    b .Lbg_dep_next

.Lbg_dep_pc:
    // kind == 2 (parent-child: i is child, j is parent)
    ldp x0, x1, [x24, #I_ID]
    bl is_external
    cbnz x0, .Lbg_bad
    add x0, x19, #RS_SET
    ldp x1, x2, [x21, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .Lbg_dep_next
    // Skip if parent j is a wisp
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_BITS]
    tbnz w10, #2, .Lbg_dep_next

    // Push edge parent=x0 -> child=x22
    ldr x9, [x19, #RS_PC_HEAD]
    ldr x10, [x19, #RS_PC_CHILD]
    ldr x11, [x19, #RS_PC_NEXT]
    ldr w12, [x9, x0, lsl #2]           // old head
    str w22, [x10, x23, lsl #2]         // pc_child[e] = i
    str w12, [x11, x23, lsl #2]         // pc_next[e] = old head
    add w13, w23, #1
    str w13, [x9, x0, lsl #2]           // pc_head[j] = e + 1
    add x23, x23, #1

    // If holds[i] == 1, mark has_open_child[j] = 1
    ldr x9, [x19, #RS_HOLDS]
    ldrb w10, [x9, x22]
    cbz w10, .Lbg_dep_next
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    mov w10, #1
    strb w10, [x9, x0]

.Lbg_dep_next:
    add x21, x21, #DEP_SIZE
    subs w25, w25, #1
    b.ne .Lbg_dep_loop

.Lbg_p2_next:
    add x22, x22, #1
    add x24, x24, #ISSUE_SIZE
    b .Lbg_p2

.Lbg_bfs:
    // Seed queue with all initially marked nodes
    ldr x9, [x19, #RS_MARKS]
    mov x10, #0                         // i
    mov x11, #0                         // q_tail
1:  cmp x10, x20
    b.hs 2f
    ldrb w12, [x9, x10]
    cbz w12, 3f
    str w10, [x26, x11, lsl #2]
    add x11, x11, #1
3:  add x10, x10, #1
    b 1b

2:  // BFS loop: propagate marks from parent u to child v
    mov x10, #0                         // q_head
    ldr x12, [x19, #RS_PC_HEAD]
    ldr x13, [x19, #RS_PC_CHILD]
    ldr x14, [x19, #RS_PC_NEXT]
    mov w15, #1
4:  cmp x10, x11
    b.hs .Lbg_ok
    ldr w0, [x26, x10, lsl #2]          // u
    add x10, x10, #1
    ldr w1, [x12, x0, lsl #2]           // e1 = pc_head[u]
5:  cbz w1, 4b
    sub w2, w1, #1                      // e = e1 - 1
    ldr w3, [x13, x2, lsl #2]           // v = pc_child[e]
    ldr w1, [x14, x2, lsl #2]           // e1 = pc_next[e]
    ldrb w4, [x9, x3]
    cbnz w4, 5b
    strb w15, [x9, x3]
    str w3, [x26, x11, lsl #2]
    add x11, x11, #1
    b 5b

.Lbg_ok:
    mov x0, #0
    ldr x9, [x19, #RS_OPEN]
    cbz x9, .Lbg_ret
    mov x0, x19
    mov x1, x26
    bl add_external
    b .Lbg_ret
.Lbg_bad:
    mov x0, #NOT_MINE
.Lbg_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// add_external(RSTATE *, u32 *room for all): RS_MARKS gets who waits for another project and all of their children, and RS_LOCAL what it was.
// 0 or NOT_MINE
add_external:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x21, x1
    ldp x9, x20, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #0
1:  cmp x10, x20                    // `br` goes through wisps here, and the graph doesn't
    b.hs 2f
    ldr w11, [x9, #I_BITS]
    tbnz w11, #2, 9f
    add x9, x9, #ISSUE_SIZE
    add x10, x10, #1
    b 1b
2:  mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #RS_LOCAL]
    ldr x22, [x19, #RS_MARKS]
    ldr x23, [x19, #RS_OPEN]
    mov x10, #0
    mov x11, #0                     // how many are in the room
3:  ldrb w12, [x22, x10]
    strb w12, [x0, x10]
    ldrb w13, [x23, x10]
    cbz w13, 4f
    mov w12, #1
    strb w12, [x22, x10]
    str w10, [x21, x11, lsl #2]
    add x11, x11, #1
4:  add x10, x10, #1
    cmp x10, x20
    b.lo 3b
    ldr x12, [x19, #RS_PC_HEAD]
    ldr x13, [x19, #RS_PC_CHILD]
    ldr x14, [x19, #RS_PC_NEXT]
    mov w15, #1
    mov x10, #0
5:  cmp x10, x11
    b.hs 8f
    ldr w0, [x21, x10, lsl #2]
    add x10, x10, #1
    ldr w1, [x12, x0, lsl #2]
6:  cbz w1, 5b
    sub w2, w1, #1
    ldr w3, [x13, x2, lsl #2]
    ldr w1, [x14, x2, lsl #2]
    ldrb w4, [x22, x3]
    cbnz w4, 6b
    strb w15, [x22, x3]
    str w3, [x21, x11, lsl #2]
    add x11, x11, #1
    b 6b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// has_label(const ISSUE *it, const uint8_t *p, uint64_t n) -> 1 if present in I_LABELS, else 0.
has_label:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldr w19, [x0, #I_NLABELS]
    cbz w19, 8f
    ldr x20, [x0, #I_LABELS]
    mov x21, x1
    mov x22, x2
1:  ldp x0, x3, [x20], #16
    cmp x3, x22
    b.ne 2f
    cbz x22, 7f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 7f
2:  subs w19, w19, #1
    b.ne 1b
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// issue_matches_filters(RSTATE *st, const ISSUE *it) -> 1=match, 0=no, NOT_MINE=error.
issue_matches_filters:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = scratch STR

    mov x19, x0                         // RSTATE*
    mov x20, x1                         // ISSUE*

    // 1. Priority filter
    ldr w9, [x19, #RS_HAS_PRIO]
    cbz w9, .Limf_type
    ldr w10, [x20, #I_PRIORITY]
    cmp w10, #4
    b.hi .Limf_no
    ldr w11, [x19, #RS_PRIO_MASK]
    lsr w11, w11, w10
    tbz w11, #0, .Limf_no

.Limf_type:
    // 2. Type filter (RS_TYPES are already ASCII-lowercased; compare ASCII-CI against I_TYPE)
    ldr w21, [x19, #RS_NTYPES]
    cbz w21, .Limf_labels
    mov x0, x20
    mov x1, #I_TYPE
    add x2, sp, #48
    bl get_issue_str
    tbnz x0, #63, .Limf_bad
    ldr x22, [x19, #RS_TYPES]
1:  ldp x9, x10, [x22], #16             // req p, n
    ldp x11, x12, [sp, #48]             // issue type p, n
    cmp x10, x12
    b.ne 3f
    mov x13, #0
2:  cmp x13, x10
    b.hs .Limf_labels                   // matched!
    ldrb w14, [x11, x13]
    sub w15, w14, #'A'
    cmp w15, #25
    b.hi 4f
    add w14, w14, #32
4:  ldrb w15, [x9, x13]
    cmp w14, w15
    b.ne 3f
    add x13, x13, #1
    b 2b
3:  subs w21, w21, #1
    b.ne 1b
    b .Limf_no

.Limf_labels:
    // 3. --label (AND: every required label must be present)
    ldr w21, [x19, #RS_NLABELS]
    cbz w21, .Limf_label_any
    ldr x22, [x19, #RS_LABELS]
1:  ldp x1, x2, [x22], #16
    mov x0, x20
    bl has_label
    cbz x0, .Limf_no
    subs w21, w21, #1
    b.ne 1b

.Limf_label_any:
    // 4. --label-any (OR: at least one must be present)
    ldr w21, [x19, #RS_NLABEL_ANY]
    cbz w21, .Limf_excl
    ldr x22, [x19, #RS_LABEL_ANY]
1:  ldp x1, x2, [x22], #16
    mov x0, x20
    bl has_label
    cbnz x0, .Limf_excl
    subs w21, w21, #1
    b.ne 1b
    b .Limf_no

.Limf_excl:
    // 5. --exclude-label (NONE may be present)
    ldr w21, [x19, #RS_NEXCL_LABELS]
    cbz w21, .Limf_asn
    ldr x22, [x19, #RS_EXCL_LABELS]
1:  ldp x1, x2, [x22], #16
    mov x0, x20
    bl has_label
    cbnz x0, .Limf_no
    subs w21, w21, #1
    b.ne 1b

.Limf_asn:
    // 6. --assignee / --unassigned (ready only)
    ldr w9, [x19, #RS_IS_BLOCKED]
    cbnz w9, .Limf_yes
    ldr x21, [x19, #RS_ASSIGNEE_P]
    ldr w22, [x19, #RS_UNASSIGNED]
    cbnz x21, 1f
    cbz w22, .Limf_yes
    // --unassigned: I_ASSIGNEE must be empty
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, sp, #48
    bl get_issue_str
    tbnz x0, #63, .Limf_bad
    ldr x9, [sp, #56]                   // n
    cbnz x9, .Limf_no
    b .Limf_yes
1:  // --assignee: exact match
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, sp, #48
    bl get_issue_str
    tbnz x0, #63, .Limf_bad
    ldp x0, x2, [sp, #48]
    ldr x9, [x19, #RS_ASSIGNEE_N]
    cmp x2, x9
    b.ne .Limf_no
    cbz x2, .Limf_yes
    mov x1, x21
    bl SYM(k_equal)
    cbz x0, .Limf_no

.Limf_yes:
    mov x0, #1
    b .Limf_ret
.Limf_no:
    mov x0, #0
    b .Limf_ret
.Limf_bad:
    mov x0, #NOT_MINE
.Limf_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rs_by_time(RSTATE *): sets RS_BY_TIME. Text and what has no limit is read without one, and then `br` sorts the hybrid order itself, as it does when it
// takes away what has a label of --exclude-label, or when links lead to another project. 0, or NOT_MINE below a parent with so many issues that `br`
// asks for them in parts.
rs_by_time:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ADDR x9, SYM(g_dates_raw)
    ldr x9, [x9]
    cbz x9, 8f
    ldp x20, x21, [x19, #(RS_SET + S_ISSUES)]
    ldr x9, [x19, #RS_MEMBERS]
    cbz x9, 1f
    cmp x21, #800
    b.hs 9f
1:  ldr w9, [x19, #RS_SORT]
    cbnz w9, 8f
    ldr w9, [x19, #RS_IS_JSON]
    cbz w9, 7f
    ldr x9, [x19, #RS_LIMIT]
    cbz x9, 7f
2:  cbz x21, 8f
    ldr x22, [x19, #RS_EXCL_LABELS]
    ldr w23, [x19, #RS_NEXCL_LABELS]
3:  cbz w23, 4f
    ldp x1, x2, [x22], #16
    mov x0, x20
    bl has_label
    cbnz x0, 7f
    sub w23, w23, #1
    b 3b
4:  ldr x22, [x20, #I_DEPS]
    ldr w23, [x20, #I_NDEPS]
5:  cbz w23, 6f
    ldp x0, x1, [x22, #D_TYPE]
    bl classify_dep_type
    cmp x0, #1                      // one that blocks
    b.ne 51f
    ldp x0, x1, [x22, #D_TARGET]
    bl is_external
    cmp x0, #1
    b.eq 7f
51: add x22, x22, #DEP_SIZE
    sub w23, w23, #1
    b 5b
6:  add x20, x20, #ISSUE_SIZE
    sub x21, x21, #1
    b 2b
7:  mov x9, #1
    str x9, [x19, #RS_BY_TIME]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cmp_ready(RSTATE *st, uint32_t idx_a, uint32_t idx_b) -> <0 if a before b, >0 if b before a, 0 if eq.
cmp_ready:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    mov w19, w1
    mov w20, w2
    ldr x9, [x0, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    uxtw x11, w1
    uxtw x12, w2
    madd x11, x11, x10, x9              // a
    madd x12, x12, x10, x9              // b

    ldr w13, [x0, #RS_SORT]
    cmp w13, #2                         // oldest: skip priority
    b.eq .Lcr_date
    ldr w14, [x11, #I_PRIORITY]
    ldr w15, [x12, #I_PRIORITY]
    cbnz w13, .Lcr_prio
    // Hybrid: bucket 0 for priority <= 1, bucket 1 for priority > 1
    cmp w14, #1
    cset w14, hi
    cmp w15, #1
    cset w15, hi
    b .Lcr_cmp_p
.Lcr_prio:
    and w14, w14, #255
    and w15, w15, #255
.Lcr_cmp_p:
    cmp w14, w15
    b.lo .Lcr_lt
    b.hi .Lcr_gt

.Lcr_date:
    // created_at ascending (signed sec, unsigned ns)
    ldr x13, [x0, #RS_BY_TIME]
    cbz x13, 1f
    ldr x14, [x11, #I_CREATED_SEC]
    ldr x15, [x12, #I_CREATED_SEC]
    b 2f
1:
    ISSUE_ORDER x14, x11, I_CREATED_SEC, I_CREATED_ORDER, x13
    ISSUE_ORDER x15, x12, I_CREATED_SEC, I_CREATED_ORDER, x13
2:  cmp x14, x15
    b.lt .Lcr_lt
    b.gt .Lcr_gt
    ldr w14, [x11, #I_CREATED_NS]
    ldr w15, [x12, #I_CREATED_NS]
    cmp w14, w15
    b.lo .Lcr_lt
    b.hi .Lcr_gt

    // id ascending (I_ID is at offset 0)
    mov x0, x11
    mov x1, x12
    bl SYM(k_compare)
    cbnz x0, .Lcr_ret
    cmp w19, w20
    b.lo .Lcr_lt
    b.hi .Lcr_gt
    mov x0, #0
    b .Lcr_ret
.Lcr_lt:
    mov x0, #-1
    b .Lcr_ret
.Lcr_gt:
    mov x0, #1
.Lcr_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cmp_blocked(RSTATE *st, uint32_t idx_a, uint32_t idx_b) -> <0 if a before b.
// Priority asc, blocked_by_count desc, created_at desc, id asc.
cmp_blocked:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]

    mov w19, w1
    mov w20, w2
    ldr x9, [x0, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    uxtw x11, w1
    uxtw x12, w2
    madd x11, x11, x10, x9              // a
    madd x12, x12, x10, x9              // b

    // 1. priority ascending
    ldr w14, [x11, #I_PRIORITY]
    ldr w15, [x12, #I_PRIORITY]
    and w14, w14, #255
    and w15, w15, #255
    cmp w14, w15
    b.lo .Lcb_lt
    b.hi .Lcb_gt

    // 2. blocked_by_count DESCENDING
    ldr x13, [x0, #RS_REASONS_CNT]
    ldr w14, [x13, x19, lsl #2]
    ldr w15, [x13, x20, lsl #2]
    cmp w14, w15
    b.hi .Lcb_lt
    b.lo .Lcb_gt

    // 3. created_at DESCENDING (newest first)
    ldr x14, [x11, #I_CREATED_SEC]
    ldr x15, [x12, #I_CREATED_SEC]
    cmp x14, x15
    b.gt .Lcb_lt
    b.lt .Lcb_gt
    ldr w14, [x11, #I_CREATED_NS]
    ldr w15, [x12, #I_CREATED_NS]
    cmp w14, w15
    b.hi .Lcb_lt
    b.lo .Lcb_gt

    // 4. id ASCENDING
    mov x0, x11
    mov x1, x12
    bl SYM(k_compare)
    cbnz x0, .Lcb_ret
    cmp w19, w20
    b.lo .Lcb_lt
    b.hi .Lcb_gt
    mov x0, #0
    b .Lcb_ret
.Lcb_lt:
    mov x0, #-1
    b .Lcb_ret
.Lcb_gt:
    mov x0, #1
.Lcb_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sort_indices(RSTATE *st, uint32_t *arr, uint64_t count, cmp_fn)
// Bottom-up iterative stable mergesort, O(N log N).
sort_indices:
    cmp x2, #1
    b.ls .Lsi_trivial
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                         // st
    mov x20, x1                         // arr (src)
    mov x21, x2                         // count
    mov x22, x3                         // cmp_fn

    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x23, x0                         // tmp (dst)
    mov x24, #1                         // width = 1

.Lsi_pass:
    cmp x24, x21
    b.hs .Lsi_done
    mov x25, #0                         // left = 0

.Lsi_chunk:
    cmp x25, x21
    b.hs .Lsi_copy_back
    add x26, x25, x24                   // mid = min(left + width, count)
    cmp x26, x21
    csel x26, x21, x26, hi
    add x27, x26, x24                   // right = min(mid + width, count)
    cmp x27, x21
    csel x27, x21, x27, hi

    mov x28, x25                        // out_k = left
    // Use stack-spilled? No: we need i (starts at x25), j (starts at x26).
    // Save x25 (we only need x27 after chunk to advance left = x27!)
    mov x9, x25                         // i
    mov x10, x26                        // j -> wait, cmp_fn clobbers x9-x15!
    // Save i and j across cmp_fn in x25 and a stack slot? Better: keep mid in stack, i in x25, j in x26!
    sub sp, sp, #16
    str x26, [sp]                       // [sp] = mid

.Lsi_merge:
    ldr x9, [sp]                        // mid
    cmp x25, x9
    b.hs .Lsi_tail_j
    cmp x26, x27
    b.hs .Lsi_tail_i
    mov x0, x19
    ldr w1, [x20, x25, lsl #2]
    ldr w2, [x20, x26, lsl #2]
    blr x22
    cmp x0, #0
    b.gt .Lsi_take_j
    ldr w9, [x20, x25, lsl #2]
    str w9, [x23, x28, lsl #2]
    add x25, x25, #1
    add x28, x28, #1
    b .Lsi_merge
.Lsi_take_j:
    ldr w9, [x20, x26, lsl #2]
    str w9, [x23, x28, lsl #2]
    add x26, x26, #1
    add x28, x28, #1
    b .Lsi_merge

.Lsi_tail_i:
    ldr x9, [sp]
1:  cmp x25, x9
    b.hs .Lsi_chunk_end
    ldr w10, [x20, x25, lsl #2]
    str w10, [x23, x28, lsl #2]
    add x25, x25, #1
    add x28, x28, #1
    b 1b

.Lsi_tail_j:
2:  cmp x26, x27
    b.hs .Lsi_chunk_end
    ldr w10, [x20, x26, lsl #2]
    str w10, [x23, x28, lsl #2]
    add x26, x26, #1
    add x28, x28, #1
    b 2b

.Lsi_chunk_end:
    add sp, sp, #16
    mov x25, x27                        // left = right
    b .Lsi_chunk

.Lsi_copy_back:
    // Copy tmp back to arr
    mov x9, #0
3:  cmp x9, x21
    b.hs 4f
    ldr w10, [x23, x9, lsl #2]
    str w10, [x20, x9, lsl #2]
    add x9, x9, #1
    b 3b
4:  lsl x24, x24, #1
    b .Lsi_pass

.Lsi_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
.Lsi_trivial:
    ret

// sort_dedup_strs(STR *arr, uint64_t count) -> new unique count.
// Bottom-up mergesort via k_compare, then in-place dedup.
sort_dedup_strs:
    cmp x1, #1
    b.hi 1f
    mov x0, x1
    ret
1:  stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                         // arr
    mov x20, x1                         // count
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x21, x0                         // tmp
    mov x22, #1                         // width

.Lsds_pass:
    cmp x22, x20
    b.hs .Lsds_dedup
    mov x23, #0                         // left

.Lsds_chunk:
    cmp x23, x20
    b.hs .Lsds_copy
    add x24, x23, x22                   // mid
    cmp x24, x20
    csel x24, x20, x24, hi
    add x25, x24, x22                   // right
    cmp x25, x20
    csel x25, x20, x25, hi
    mov x26, x23                        // out_k
    sub sp, sp, #16
    str x24, [sp]                       // save mid; x23=i, x24=j

.Lsds_merge:
    ldr x9, [sp]
    cmp x23, x9
    b.hs .Lsds_tj
    cmp x24, x25
    b.hs .Lsds_ti
    add x0, x19, x23, lsl #4
    add x1, x19, x24, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.gt .Lsds_take_j
    lsl x9, x23, #4
    add x16, x19, x9
    ldp x10, x11, [x16]
    lsl x9, x26, #4
    add x16, x21, x9
    stp x10, x11, [x16]
    add x23, x23, #1
    add x26, x26, #1
    b .Lsds_merge
.Lsds_take_j:
    lsl x9, x24, #4
    add x16, x19, x9
    ldp x10, x11, [x16]
    lsl x9, x26, #4
    add x16, x21, x9
    stp x10, x11, [x16]
    add x24, x24, #1
    add x26, x26, #1
    b .Lsds_merge
.Lsds_ti:
    ldr x9, [sp]
2:  cmp x23, x9
    b.hs .Lsds_cend
    lsl x12, x23, #4
    add x16, x19, x12
    ldp x10, x11, [x16]
    lsl x12, x26, #4
    add x16, x21, x12
    stp x10, x11, [x16]
    add x23, x23, #1
    add x26, x26, #1
    b 2b
.Lsds_tj:
3:  cmp x24, x25
    b.hs .Lsds_cend
    lsl x12, x24, #4
    add x16, x19, x12
    ldp x10, x11, [x16]
    lsl x12, x26, #4
    add x16, x21, x12
    stp x10, x11, [x16]
    add x24, x24, #1
    add x26, x26, #1
    b 3b
.Lsds_cend:
    add sp, sp, #16
    mov x23, x25
    b .Lsds_chunk

.Lsds_copy:
    mov x9, #0
4:  cmp x9, x20
    b.hs 5f
    lsl x12, x9, #4
    add x16, x21, x12
    ldp x10, x11, [x16]
    add x16, x19, x12
    stp x10, x11, [x16]
    add x9, x9, #1
    b 4b
5:  lsl x22, x22, #1
    b .Lsds_pass

.Lsds_dedup:
    mov x23, #1                         // write idx (arr[0] always kept)
    mov x24, #1                         // read idx
6:  cmp x24, x20
    b.hs 8f
    sub x9, x23, #1
    add x0, x19, x9, lsl #4
    add x1, x19, x24, lsl #4
    bl SYM(k_compare)
    cbz x0, 7f
    lsl x9, x24, #4
    add x16, x19, x9
    ldp x10, x11, [x16]
    lsl x9, x23, #4
    add x16, x19, x9
    stp x10, x11, [x16]
    add x23, x23, #1
7:  add x24, x24, #1
    b 6b
8:  mov x0, x23
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// concat_reason(const uint8_t *a, uint64_t an, const uint8_t *b, uint64_t bn, STR *out)
// Allocates `a + ":" + b` in arena and writes STR to out.
concat_reason:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]

    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4

    add x0, x20, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0                          // dst
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x19, x10]
    strb w11, [x9, x10]
    add x10, x10, #1
    b 1b
2:  mov w11, #':'
    strb w11, [x9, x20]
    add x12, x9, x20
    add x12, x12, #1
    mov x10, #0
3:  cmp x10, x22
    b.hs 4f
    ldrb w11, [x21, x10]
    strb w11, [x12, x10]
    add x10, x10, #1
    b 3b
4:  add x10, x20, x22
    add x10, x10, #1
    stp x9, x10, [x23]

    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// out_quoted_safe(const uint8_t *p, uint64_t n): safe if p == 0 && n == 0.
out_quoted_safe:
    cbnz x1, 1f
    ADDR x0, s_empty
1:  b SYM(out_quoted)

// out_clean(const uint8_t *p, uint64_t n): S14.13 push_clean for text output.
// Escapes <32, 0x7f, and UTF-8 C1 controls (0xC2 0x80..0x9F) via Rust escape_default.
out_clean:
    cbz x1, .Loc_trivial
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = small escape scratch buffer (8 bytes)

    mov x19, x0                         // p
    mov x20, x1                         // n
    mov x21, #0                         // cur index
    mov x22, #0                         // run start

.Loc_loop:
    cmp x21, x20
    b.hs .Loc_flush_end
    ldrb w9, [x19, x21]
    cmp w9, #32
    b.lo .Loc_ctrl
    cmp w9, #127
    b.eq .Loc_ctrl
    cmp w9, #0xc2
    b.eq .Loc_check_c1
    add x21, x21, #1
    b .Loc_loop

.Loc_check_c1:
    add x10, x21, #1
    cmp x10, x20
    b.hs .Loc_adv1
    ldrb w11, [x19, x10]
    cmp w11, #0x80
    b.lo .Loc_adv1
    cmp w11, #0x9f
    b.hi .Loc_adv1
    // Flush plain run [x22, x21)
    cmp x21, x22
    b.ls 1f
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
1:  // Emit \u{xx} for byte w11 (0x80..0x9f)
    add x10, x21, #1
    ldrb w0, [x19, x10]
    bl out_u_brace_hex
    add x21, x21, #2
    mov x22, x21
    b .Loc_loop

.Loc_adv1:
    add x21, x21, #1
    b .Loc_loop

.Loc_ctrl:
    // Flush plain run [x22, x21)
    cmp x21, x22
    b.ls 2f
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
2:  ldrb w9, [x19, x21]
    cmp w9, #9
    b.eq 3f
    cmp w9, #10
    b.eq 4f
    cmp w9, #13
    b.eq 5f
    mov w0, w9
    bl out_u_brace_hex
    b 6f
3:  ADDR x0, t_esc_t
    mov x1, #t_esc_t_len
    bl SYM(out_bytes)
    b 6f
4:  ADDR x0, t_esc_n
    mov x1, #t_esc_n_len
    bl SYM(out_bytes)
    b 6f
5:  ADDR x0, t_esc_r
    mov x1, #t_esc_r_len
    bl SYM(out_bytes)
6:  add x21, x21, #1
    mov x22, x21
    b .Loc_loop

.Loc_flush_end:
    cmp x21, x22
    b.ls .Loc_done
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
.Loc_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
.Loc_trivial:
    ret

// out_u_brace_hex(uint8_t code): emits `\u{x}` (code < 16) or `\u{xx}` (code >= 16).
out_u_brace_hex:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x9, sp, #16
    mov w10, #'\\'
    strb w10, [x9]
    mov w10, #'u'
    strb w10, [x9, #1]
    mov w10, #'{'
    strb w10, [x9, #2]
    ADDR x11, hex_chars
    mov x12, #3
    cmp w0, #16
    b.lo 1f
    lsr w13, w0, #4
    ldrb w14, [x11, x13]
    strb w14, [x9, x12]
    add x12, x12, #1
1:  and w13, w0, #15
    ldrb w14, [x11, x13]
    strb w14, [x9, x12]
    add x12, x12, #1
    mov w10, #'}'
    strb w10, [x9, x12]
    add x1, x12, #1
    mov x0, x9
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #32
    ret

// out_issue_date_created(const ISSUE *it) -> 0
out_issue_date_created:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #I_CREATED_SEC]
    ldr w10, [x0, #I_CREATED_NS]
    str x9, [sp, #16]
    str w10, [sp, #24]
    str wzr, [sp, #28]
    add x0, sp, #16
    bl SYM(out_date)
    mov x0, #0
    ldp x29, x30, [sp], #32
    ret

// out_issue_date_updated(const ISSUE *it) -> 0
// S2.6.4: max(updated_at, created_at).
out_issue_date_updated:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #I_UPDATED_SEC]
    ldr w10, [x0, #I_UPDATED_NS]
    ldr x11, [x0, #I_CREATED_SEC]
    ldr w12, [x0, #I_CREATED_NS]
    ldr w13, [x0, #I_BITS]
    tbnz w13, #6, 1f                    // IB_ODD: a row's date as it is
    cmp x9, x11
    b.gt 1f
    b.lt 2f
    cmp w10, w12
    b.hs 1f
2:  mov x9, x11
    mov w10, w12
1:  str x9, [sp, #16]
    str w10, [sp, #24]
    str wzr, [sp, #28]
    add x0, sp, #16
    bl SYM(out_date)
    mov x0, #0
    ldp x29, x30, [sp], #32
    ret

// run_ready(RSTATE *st) -> 0 or NOT_MINE.
run_ready:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #96]
    // [sp, #80..95] = scratch STR

    mov x19, x0                         // RSTATE*
    ldr x20, [x19, #(RS_SET + S_COUNT)]
    mov x21, #0                         // items ptr
    mov x22, #0                         // M = count of ready issues
    cbz x20, .Lrr_emit

    lsl x0, x20, #2
    bl SYM(arena_alloc)
    mov x21, x0                         // uint32_t items[N]

    ldr x23, [x19, #(RS_SET + S_ISSUES)]
    mov x24, #0                         // i = 0
    ldr x25, [x19, #RS_NOW_SEC]
    ldr w26, [x19, #RS_DEFERRED_TOO]

.Lrr_scan:
    cmp x24, x20
    b.hs .Lrr_sort

    // 1. Not wisp, pinned, or template
    ldr w9, [x23, #I_BITS]
    tst w9, #(IB_PINNED | IB_TEMPLATE | IB_WISP)
    b.ne .Lrr_next
    ldp x0, x1, [x23, #I_ID]        // a wisp by its name alone, in the database
    cmp x1, #6
    b.lo 11f
    ADDR x2, rd_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, .Lrr_next
11: ldr x9, [x19, #RS_MEMBERS]      // below --parent
    cbz x9, 12f
    ldrb w10, [x9, x24]
    cbz w10, .Lrr_next
12:

    // 2. Not blocked: trust blocked_issues_cache directly when fresh and no external deps
    ldr x9, [x19, #RS_WAIT_OF]
    cbz x9, 12f
    ldr x10, [x19, #RS_LOCAL]
    cbnz x10, 12f
    ldr w10, [x9, x24, lsl #2]
    cbnz w10, .Lrr_next
    b 1f
12: ldr x9, [x19, #RS_MARKS]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrr_next
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x24]
    cbz w10, 1f
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrr_next

1:  // 3. One of the policy's ready statuses, or (deferred_too && status == "deferred")
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lrr_bad
    ldr x27, [x19, #RS_STATUSES]
    ldr x28, [x19, #RS_NSTATUSES]
13: cbz x28, 2f
    ldp x1, x2, [x27], #16
    sub x28, x28, #1
    ldp x0, x9, [sp, #80]
    cmp x9, x2
    b.ne 13b
    bl SYM(k_equal)
    cbz x0, 13b
    b 3f
2:  ldp x9, x10, [sp, #80]
    cbz w26, .Lrr_next
    cmp x10, #8
    b.ne .Lrr_next
    ldr x11, [x9]
    // "deferred" = 0x6465727265666564
    movz x12, #0x6564
    movk x12, #0x6566, lsl #16
    movk x12, #0x7272, lsl #32
    movk x12, #0x6465, lsl #48
    cmp x11, x12
    b.ne .Lrr_next

3:  // 4. Deferral check: deferred_too || I_DEFER_SEC <= now (signed)
    cbnz w26, 4f
    ldr x9, [x23, #I_DEFER_SEC]
    cmp x9, x25
    b.gt .Lrr_next

4:  // 5. CLI filters
    mov x0, x19
    mov x1, x23
    bl issue_matches_filters
    tbnz x0, #63, .Lrr_bad
    cbz x0, .Lrr_next

    str w24, [x21, x22, lsl #2]
    add x22, x22, #1

.Lrr_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lrr_scan

.Lrr_sort:
    cbz x22, .Lrr_emit
    bl SYM(rows_check_labels_corrupt)
    cbnz x0, .Lrr_bad
    mov x0, x19
    bl rs_by_time
    cbnz x0, .Lrr_bad
    mov x0, x19
    mov x1, x21
    mov x2, x22
    ADDR x3, cmp_ready
    bl sort_indices

.Lrr_emit:
    // Apply --limit (0 = no limit)
    mov x23, x22                        // shown = total
    ldr x9, [x19, #RS_LIMIT]
    cbz x9, 1f
    cmp x9, x23
    b.hs 1f
    mov x23, x9                         // truncated!
1:  bl rs_others_refused
    cbnz x0, .Lrr_ret
    cbz x22, 12f                    // nothing left that could wait for another project
    ldr x9, [x19, #RS_EXT]
    cbz x9, 12f
    add x0, x19, #RS_SETUP
    ADDR x1, SYM(cmd_ready)
    bl SYM(projects_ask)
    cbnz x0, .Lrr_ret
12: ldr w10, [x19, #RS_IS_JSON]
    cbnz w10, .Lrr_json
    ldr w10, [x19, #RS_IS_QUIET]
    cbnz w10, .Lrr_ok                   // quiet text prints nothing
    add x0, x19, #RS_SETUP              // the whole configuration, for the text alone
    bl SYM(config_refused)
    cbnz x0, .Lrr_ret
    mov x0, x19
    mov x1, x21
    mov x2, x23
    bl emit_ready_text
    cbnz x0, .Lrr_ret
    cmp x23, x22
    b.hs .Lrr_ok
    mov x0, x23
    mov x1, x22
    mov x2, #0
    bl rs_note
    b .Lrr_ok

.Lrr_json:
    mov x0, x19
    mov x1, x21
    mov x2, x23
    bl emit_ready_json
    b .Lrr_ret

.Lrr_ok:
    mov x0, #0
    b .Lrr_ret
.Lrr_bad:
    mov x0, #NOT_MINE
.Lrr_ret:
    ldp x27, x28, [sp, #96]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// emit_ready_json(RSTATE *st, uint32_t *items, uint64_t shown) -> 0 or NOT_MINE.
emit_ready_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = scratch STR

    mov x19, x0                         // RSTATE*
    mov x20, x1                         // items
    mov x21, x2                         // shown

    ADDR x0, j_lbrack
    mov x1, #j_lbrack_len
    bl SYM(out_bytes)

    mov x22, #0                         // k = 0
.Lerj_row:
    cmp x22, x21
    b.hs .Lerj_end
    cbz x22, 1f
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)
1:  ldr w9, [x20, x22, lsl #2]
    ldr x10, [x19, #(RS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10              // x23 = ISSUE*

    ADDR x0, j_lbrace
    mov x1, #j_lbrace_len
    bl SYM(out_bytes)

    ldr w24, [x19, #RS_BRIEF]
    cbnz w24, .Lerj_created

    // before: acceptance_criteria
    mov x0, x23
    mov x1, #I_ACCEPTANCE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, 2f
    ADDR x0, j_k_acceptance
    mov x1, #j_k_acceptance_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)

2:  // before: prerequisites
    mov x0, x23
    mov x1, #I_PREREQUISITES
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, 3f
    ADDR x0, j_k_prereq
    mov x1, #j_k_prereq_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)

3:  // before: assignee
    mov x0, x23
    mov x1, #I_ASSIGNEE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, .Lerj_created
    ADDR x0, j_k_assignee
    mov x1, #j_k_assignee_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)

.Lerj_created:
    // always: created_at
    ADDR x0, j_k_created_at_q
    mov x1, #j_k_created_at_q_len
    bl SYM(out_bytes)
    mov x0, x23
    bl out_issue_date_created
    tbnz x0, #63, .Lerj_bad
    ADDR x0, j_quote
    mov x1, #j_quote_len
    bl SYM(out_bytes)

    cbnz w24, .Lerj_id

    // behind: created_by
    mov x0, x23
    mov x1, #I_CREATED_BY
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, 4f
    ADDR x0, j_k_created_by
    mov x1, #j_k_created_by_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

4:  // behind: description
    mov x0, x23
    mov x1, #I_DESCRIPTION
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, 5f
    ADDR x0, j_k_description
    mov x1, #j_k_description_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

5:  // behind: estimated_minutes (if IB_MINUTES)
    ldr w9, [x23, #I_BITS]
    tbz w9, #3, .Lerj_id                // IB_MINUTES = 8
    ADDR x0, j_k_est_min
    mov x1, #j_k_est_min_len
    bl SYM(out_bytes)
    ldr x0, [x23, #I_MINUTES]
    bl SYM(out_i64)

.Lerj_id:
    // always: id
    ADDR x0, j_k_id
    mov x1, #j_k_id_len
    bl SYM(out_bytes)
    mov x0, x23
    mov x1, #I_ID
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

    // always: issue_type
    ADDR x0, j_k_issue_type
    mov x1, #j_k_issue_type_len
    bl SYM(out_bytes)
    mov x0, x23
    mov x1, #I_TYPE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

    // always: labels
    ADDR x0, j_k_labels_open
    mov x1, #j_k_labels_open_len
    bl SYM(out_bytes)
    ldr w9, [x23, #I_NLABELS]
    cbz w9, .Lerj_labels_close
    sub sp, sp, #16
    ldr x10, [x23, #I_LABELS]
    str x10, [sp]
    str w9, [sp, #8]
    str wzr, [sp, #12]                  // idx
6:  ldr w9, [sp, #12]
    ldr w10, [sp, #8]
    cmp w9, w10
    b.hs 7f
    cbz w9, 8f
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)
    ldr w9, [sp, #12]
8:  ldr x10, [sp]
    uxtw x11, w9
    lsl x11, x11, #4
    add x16, x10, x11
    ldp x0, x1, [x16]
    bl out_quoted_safe
    ldr w9, [sp, #12]
    add w9, w9, #1
    str w9, [sp, #12]
    b 6b
7:  add sp, sp, #16
.Lerj_labels_close:
    ADDR x0, j_rbrack
    mov x1, #j_rbrack_len
    bl SYM(out_bytes)

    cbnz w24, .Lerj_prio

    // behind: notes
    mov x0, x23
    mov x1, #I_NOTES
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, 9f
    ADDR x0, j_k_notes
    mov x1, #j_k_notes_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

9:  // behind: owner
    mov x0, x23
    mov x1, #I_OWNER
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldr x9, [sp, #72]
    cbz x9, .Lerj_prio
    ADDR x0, j_k_owner
    mov x1, #j_k_owner_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

.Lerj_prio:
    // always: priority
    ADDR x0, j_k_priority
    mov x1, #j_k_priority_len
    bl SYM(out_bytes)
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)

    // always: status
    ADDR x0, j_k_status
    mov x1, #j_k_status_len
    bl SYM(out_bytes)
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

    // always: title
    ADDR x0, j_k_title
    mov x1, #j_k_title_len
    bl SYM(out_bytes)
    mov x0, x23
    mov x1, #I_TITLE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lerj_bad
    ldp x0, x1, [sp, #64]
    bl out_quoted_safe

    // always: updated_at
    ADDR x0, j_k_updated_at_q
    mov x1, #j_k_updated_at_q_len
    bl SYM(out_bytes)
    mov x0, x23
    bl out_issue_date_updated
    tbnz x0, #63, .Lerj_bad
    ADDR x0, j_quote
    mov x1, #j_quote_len
    bl SYM(out_bytes)

    ADDR x0, j_rbrace
    mov x1, #j_rbrace_len
    bl SYM(out_bytes)

    add x22, x22, #1
    b .Lerj_row

.Lerj_end:
    ADDR x0, j_rbrack_nl
    mov x1, #j_rbrack_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b .Lerj_ret
.Lerj_bad:
    mov x0, #NOT_MINE
.Lerj_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// emit_ready_text(RSTATE *st, uint32_t *items, uint64_t shown) -> 0 or NOT_MINE.
emit_ready_text:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = scratch STR

    mov x19, x0
    mov x20, x1
    mov x21, x2

    cbnz x21, .Lert_nonempty

    // Check has_active across all kept issues: !wisp && !template && !term
    ldr x9, [x19, #(RS_SET + S_COUNT)]
    ldr x10, [x19, #(RS_SET + S_ISSUES)]
    ldr x11, [x19, #RS_TERM]
    mov x12, #0
1:  cmp x12, x9
    b.hs .Lert_all_done
    ldr w13, [x10, #I_BITS]
    tst w13, #IB_TEMPLATE
    b.ne 2f
    ldrb w14, [x11, x12]
    cbz w14, .Lert_has_active
2:  add x12, x12, #1
    add x10, x10, #ISSUE_SIZE
    b 1b

.Lert_all_done:
    ADDR x0, t_all_complete
    mov x1, #t_all_complete_len
    bl SYM(out_bytes)
    b .Lert_ok

.Lert_has_active:
    ldr w9, [x19, #RS_RESTRICTIVE]
    cbnz w9, 3f
    ADDR x0, t_no_ready
    mov x1, #t_no_ready_len
    bl SYM(out_bytes)
    b .Lert_ok
3:  ADDR x0, t_no_ready_filt
    mov x1, #t_no_ready_filt_len
    bl SYM(out_bytes)
    b .Lert_ok

.Lert_nonempty:
    bl SYM(view_mode)
    tbnz x0, #63, .Lert_bad
    mov x24, x0
    sub x0, x0, #1
    cmp x0, #1
    b.hi .Lert_lines
    add x0, x19, #RS_SET            // a rich terminal: a table
    mov x1, x20
    mov x2, x21
    ldr w3, [x19, #RS_WRAP]
    bl SYM(ready_view)
    b .Lert_ret
.Lert_lines:
    ADDR x0, t_ready_hdr
    mov x1, #t_ready_hdr_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    cmp x21, #1
    b.ne 4f
    ADDR x0, t_ready_one
    mov x1, #t_ready_one_len
    b 5f
4:  ADDR x0, t_ready_many
    mov x1, #t_ready_many_len
5:  bl SYM(out_bytes)

    mov x22, #0                         // k = 0
.Lert_row:
    cmp x22, x21
    b.hs .Lert_ok
    ldr w9, [x20, x22, lsl #2]
    ldr x10, [x19, #(RS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10
    cbz x24, .Lert_plain
    mov x0, x23
    add x1, x22, #1
    ldr w2, [x19, #RS_WRAP]
    bl SYM(ready_line)
    cbnz x0, .Lert_ret
    add x22, x22, #1
    b .Lert_row

.Lert_plain:
    add x0, x22, #1
    bl SYM(out_u64)
    ADDR x0, t_ready_mid1
    mov x1, #t_ready_mid1_len
    bl SYM(out_bytes)
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)
    ADDR x0, t_mid_bracket
    mov x1, #t_mid_bracket_len
    bl SYM(out_bytes)

    mov x0, x23
    mov x1, #I_TYPE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lert_bad
    ldp x0, x1, [sp, #64]
    bl out_clean

    ADDR x0, t_rbrack_sp
    mov x1, #t_rbrack_sp_len
    bl SYM(out_bytes)

    mov x0, x23
    mov x1, #I_ID
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lert_bad
    ldp x0, x1, [sp, #64]
    cbz x1, 6f
    bl SYM(out_bytes)
6:  ADDR x0, t_colon_sp
    mov x1, #t_colon_sp_len
    bl SYM(out_bytes)

    mov x0, x23
    mov x1, #I_TITLE
    add x2, sp, #64
    bl get_issue_str
    tbnz x0, #63, .Lert_bad
    ldp x0, x1, [sp, #64]
    bl out_clean

    ADDR x0, t_nl
    mov x1, #t_nl_len
    bl SYM(out_bytes)

    add x22, x22, #1
    b .Lert_row

.Lert_ok:
    mov x0, #0
    b .Lert_ret
.Lert_bad:
    mov x0, #NOT_MINE
.Lert_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// build_reasons_for(RSTATE *st, uint64_t idx) -> 0 or NOT_MINE.
// Builds sorted deduplicated reason STRs for issue idx and stores into RS_REASONS_PTR[idx], RS_REASONS_CNT[idx].
build_reasons_for:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]  = STR tmp1 (id)
    // [sp, #96..111] = STR tmp2 (status)

    mov x19, x0                         // RSTATE*
    mov x20, x1                         // idx
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x21, x20, x10, x9              // ISSUE*

    // Compute upper bound cap = 2 * I_NDEPS + (epic ? num_children : 0)
    ldr w22, [x21, #I_NDEPS]
    lsl x22, x22, #1
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x20]
    cbz w10, 2f
    ldr x11, [x19, #RS_PC_HEAD]
    ldr x12, [x19, #RS_PC_NEXT]
    ldr w13, [x11, x20, lsl #2]
1:  cbz w13, 2f
    add x22, x22, #1
    sub w13, w13, #1
    ldr w13, [x12, x13, lsl #2]
    b 1b

2:  cbz x22, .Lbrf_zero
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x23, x0                         // STR *arr
    mov x24, #0                         // count = 0

    // Walk deps of issue idx
    ldr w25, [x21, #I_NDEPS]
    cbz w25, .Lbrf_epic
    ldr x26, [x21, #I_DEPS]

.Lbrf_dep:
    ldp x0, x1, [x26, #D_TYPE]
    bl classify_dep_type
    cbz x0, .Lbrf_dep_next
    cmp x0, #2
    b.eq .Lbrf_dep_pc

    // kind == 1 (blocking)
    add x0, x19, #RS_SET
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .Lbrf_dep_ext
    ldr x9, [x19, #RS_HOLDS]
    ldrb w10, [x9, x0]
    cbz w10, .Lbrf_dep_ext
    // reason: issues[j].id + ":" + issues[j].status
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x22, x0, x10, x9               // reuse x22 = blocker ISSUE*
    mov x0, x22
    mov x1, #I_ID
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lbrf_bad
    mov x0, x22
    mov x1, #I_STATUS
    add x2, sp, #96
    bl get_issue_str
    tbnz x0, #63, .Lbrf_bad
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [sp, #96]
    add x4, x23, x24, lsl #4
    bl concat_reason
    add x24, x24, #1

.Lbrf_dep_ext:
    ldr x9, [x19, #RS_ONLY_LOCAL]
    cbnz x9, .Lbrf_dep_next
    ldp x0, x1, [x26, #D_TARGET]
    bl is_external
    cbz x0, .Lbrf_dep_next
    ldp x0, x1, [x26, #D_TARGET]
    bl SYM(project_has)
    cbnz x0, .Lbrf_dep_next
    ldp x0, x1, [x26, #D_TARGET]
    ADDR x2, lit_blocked_word
    mov x3, #lit_blocked_word_len
    add x4, x23, x24, lsl #4
    bl concat_reason
    add x24, x24, #1
    b .Lbrf_dep_next

.Lbrf_dep_pc:
    // kind == 2 (parent-child)
    add x0, x19, #RS_SET
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .Lbrf_dep_next
    ldr x9, [x19, #RS_MARKS]
    ldr x10, [x19, #RS_ONLY_LOCAL]
    ldr x11, [x19, #RS_LOCAL]
    cmp x10, #0
    csel x9, x9, x11, eq
    ldrb w10, [x9, x0]
    cbz w10, .Lbrf_dep_next
    // Check parent not wisp (marks[wisp] is always 0 anyway)
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x22, x0, x10, x9
    mov x0, x22
    mov x1, #I_ID
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lbrf_bad
    ldp x0, x1, [sp, #80]
    ADDR x2, lit_parent_blocked
    mov x3, #lit_parent_blocked_len
    add x4, x23, x24, lsl #4
    bl concat_reason
    add x24, x24, #1

.Lbrf_dep_next:
    add x26, x26, #DEP_SIZE
    subs w25, w25, #1
    b.ne .Lbrf_dep

.Lbrf_epic:
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x20]
    cbz w10, .Lbrf_sort
    ldr x9, [x19, #RS_PC_HEAD]
    ldr w25, [x9, x20, lsl #2]          // e1
.Lbrf_child_loop:
    cbz w25, .Lbrf_sort
    sub w26, w25, #1                    // e
    ldr x9, [x19, #RS_PC_NEXT]
    ldr w25, [x9, x26, lsl #2]          // next e1
    ldr x9, [x19, #RS_PC_CHILD]
    ldr w10, [x9, x26, lsl #2]          // child c
    ldr x9, [x19, #RS_HOLDS]
    ldrb w11, [x9, x10]
    cbz w11, .Lbrf_child_loop
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x22, x10, x11, x9
    mov x0, x22
    mov x1, #I_ID
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lbrf_bad
    ldp x0, x1, [sp, #80]
    ADDR x2, lit_child_open
    mov x3, #lit_child_open_len
    add x4, x23, x24, lsl #4
    bl concat_reason
    add x24, x24, #1
    b .Lbrf_child_loop

.Lbrf_sort:
    mov x0, x23
    mov x1, x24
    bl sort_dedup_strs
    mov x24, x0
    ldr x9, [x19, #RS_REASONS_PTR]
    str x23, [x9, x20, lsl #3]
    ldr x9, [x19, #RS_REASONS_CNT]
    str w24, [x9, x20, lsl #2]
    b .Lbrf_ok

.Lbrf_zero:
    ldr x9, [x19, #RS_REASONS_CNT]
    str wzr, [x9, x20, lsl #2]
.Lbrf_ok:
    mov x0, #0
    b .Lbrf_ret
.Lbrf_bad:
    mov x0, #NOT_MINE
.Lbrf_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// strip_last_colon(const uint8_t *p, uint64_t n) -> length before last ':' (or n if none).
strip_last_colon:
    mov x2, x1
1:  cbz x2, 2f
    sub x2, x2, #1
    ldrb w3, [x0, x2]
    cmp w3, #':'
    b.ne 1b
    mov x0, x2
    ret
2:  mov x0, x1
    ret

// check_waits(RSTATE *st) -> 0 or NOT_MINE: `br` reads who waits from blocked_issues_cache (S13.3.5).
// When fresh and no external deps (RS_LOCAL == 0), RS_WAIT_OF maps each non-terminal issue to its cache row + 1
// and ready/blocked/stats read it directly. When RS_LOCAL != 0, require agreement with the local graph.
check_waits:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x0, x19, #RS_SETUP
    add x1, sp, #64
    add x2, sp, #72
    bl SYM(store_waits)
    mov x20, x0
    add x0, x19, #RS_SET
    bl SYM(set_lost_waits)
    cbz x0, 5f
    cmp x0, #2
    b.eq 9f
    cbnz x20, 9f                        // `br` goes on through issues that aren't there, and this graph has no place for them
    ldr x9, [x19, #RS_LOCAL]
    ldr x10, [x19, #RS_EXT]
    orr x9, x9, x10
    cbnz x9, 9f
5:  cmp x20, #1
    b.eq 7f
    cbnz x20, 9f
    ldp x20, x21, [sp, #64]             // WAIT *, how many
    str x20, [x19, #RS_WAITS]
    str x21, [x19, #RS_NWAITS]
    ldr x22, [x19, #(RS_SET + S_COUNT)]
    add x0, x22, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x23, x0                         // u32[N]: the row of the issue + 1
    str x23, [x19, #RS_WAIT_OF]
    add x0, x22, #1
    bl SYM(arena_alloc)
    str x0, [x19, #RS_DONE_WAITS]
    mov x24, #0
1:  cmp x24, x21
    b.hs 3f
    add x0, x19, #RS_SET
    ldp x1, x2, [x20], #32
    bl SYM(set_find)
    add x24, x24, #1
    tbnz x0, #63, 1b                    // orphan cache id not in issues -> ignore (SQL JOIN / NOT IN)
    cbz x22, 1b
    ldr x9, [x19, #RS_TERM]
    ldrb w9, [x9, x0]
    cbnz w9, 2f
    ldr w9, [x23, x0, lsl #2]
    cbnz w9, 9f                         // twice
    str w24, [x23, x0, lsl #2]
    b 1b
2:  ldr x9, [x19, #RS_DONE_WAITS]       // done, and among those who wait all the same
    mov w10, #1
    strb w10, [x9, x0]
    b 1b
3:  ldr x9, [x19, #RS_LOCAL]
    cbz x9, 7f                          // no external deps: trust blocked_issues_cache directly
    mov x24, #0
4:  cmp x24, x22
    b.hs 7f
    ldr x9, [x19, #RS_TERM]
    ldrb w9, [x9, x24]
    cbnz w9, 6f
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x24]
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    ldrb w11, [x9, x24]
    and w10, w10, w11
    ldr x9, [x19, #RS_MARKS]
    ldr x11, [x19, #RS_LOCAL]
    cmp x11, #0
    csel x9, x9, x11, eq
    ldrb w11, [x9, x24]
    orr w10, w10, w11
    cmp w10, #0
    cset w10, ne
    ldr w11, [x23, x24, lsl #2]
    cmp w11, #0
    cset w11, ne
    cmp w10, w11
    b.ne 9f
6:  add x24, x24, #1
    b 4b
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// check_reasons(RSTATE *st, uint64_t idx) -> 0 or NOT_MINE: the row's list has to be the one of build_reasons_for, as `br` writes it
check_reasons:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    ldr x9, [x0, #RS_WAIT_OF]
    cbz x9, 8f
    ldr w10, [x9, x1, lsl #2]
    cbz w10, 9f
    sub w10, w10, #1
    ldr x11, [x0, #RS_WAITS]
    add x19, x11, x10, lsl #5           // WAIT
    ldr x9, [x0, #RS_REASONS_PTR]
    ldr x20, [x9, x1, lsl #3]           // STR *
    ldr x9, [x0, #RS_REASONS_CNT]
    ldr w21, [x9, x1, lsl #2]
    cbz w21, 9f
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]        // written behind the answer, and taken away again
    ADDR x24, lit_list_open
1:  mov x0, x24
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x24, lit_list_comma
    ldp x0, x1, [x20], #16
    bl SYM(out_quoted)
    subs w21, w21, #1
    b.ne 1b
    ADDR x0, lit_list_close
    mov x1, #1
    bl SYM(out_bytes)
    ldr x2, [x22, #CTX_OUT_LEN]
    str x23, [x22, #CTX_OUT_LEN]
    sub x2, x2, x23
    ldp x0, x9, [x19, #16]
    cmp x2, x9
    b.ne 9f
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    bl SYM(k_equal)
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// parse_cached_reasons(RSTATE *st, uint64_t idx) -> 0 or NOT_MINE.
// Parses blocked_issues_cache.blocked_by JSON array of strings into RS_REASONS_PTR[idx] / RS_REASONS_CNT[idx].
parse_cached_reasons:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] = JSONV root (24 bytes)
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #RS_WAIT_OF]
    cbz x9, 9f
    ldr w10, [x9, x20, lsl #2]
    cbz w10, 9f
    sub w10, w10, #1
    ldr x11, [x19, #RS_WAITS]
    add x11, x11, x10, lsl #5           // WAIT*
    ldp x0, x1, [x11, #16]              // reasons JSON string
    add x2, sp, #64
    mov x3, #0
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cmp x9, #6                          // JV_ARRAY
    b.ne 9f
    ldp x21, x22, [sp, #72]             // elems (JSONV*), nelems
    mov x23, #0
    cbz x22, 2f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
1:  cmp x24, x22
    b.hs 2f
    mov x9, #24
    madd x10, x24, x9, x21
    ldr x11, [x10]
    cmp x11, #5                         // JV_STR
    b.ne 9f
    ldp x11, x12, [x10, #8]
    add x13, x23, x24, lsl #4
    stp x11, x12, [x13]
    add x24, x24, #1
    b 1b
2:  ldr x9, [x19, #RS_REASONS_PTR]
    str x23, [x9, x20, lsl #3]
    ldr x9, [x19, #RS_REASONS_CNT]
    str w22, [x9, x20, lsl #2]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// run_blocked(RSTATE *st) -> 0 or NOT_MINE.
run_blocked:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0
    ldr x20, [x19, #(RS_SET + S_COUNT)]
    mov x21, #0                         // items ptr
    mov x22, #0                         // total count
    cbz x20, .Lrb_emit

    // Allocate items[N], reasons_ptr[N], reasons_cnt[N]
    lsl x0, x20, #4                     // 16 * N (8 ptr + 4 cnt + 4 items)
    bl SYM(arena_alloc)
    str x0, [x19, #RS_REASONS_PTR]
    add x0, x0, x20, lsl #3
    str x0, [x19, #RS_REASONS_CNT]
    add x21, x0, x20, lsl #2            // items

    ldr x23, [x19, #(RS_SET + S_ISSUES)]
    mov x24, #0                         // i = 0
.Lrb_scan:
    cmp x24, x20
    b.hs .Lrb_sort

    // Not terminal
    ldr x9, [x19, #RS_TERM]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrb_next

    // Must have at least one blocker reason (or be in blocked_issues_cache when fresh without external deps)
    ldr x9, [x19, #RS_WAIT_OF]
    cbz x9, 10f
    ldr x10, [x19, #RS_LOCAL]
    cbnz x10, 10f
    ldr w10, [x9, x24, lsl #2]
    cbz w10, .Lrb_next
    b 1f
10: ldr x9, [x19, #RS_MARKS]
    ldrb w10, [x9, x24]
    cbnz w10, 1f
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x24]
    cbz w10, .Lrb_next
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    ldrb w10, [x9, x24]
    cbz w10, .Lrb_next

1:  // Apply blocked CLI filters (type, priority, label)
    mov x0, x19
    mov x1, x23
    bl issue_matches_filters
    tbnz x0, #63, .Lrb_bad
    cbz x0, .Lrb_next

    // When blocked_issues_cache is fresh and no external deps, parse cached blocked_by directly
    ldr x9, [x19, #RS_WAIT_OF]
    cbz x9, 11f
    ldr x10, [x19, #RS_LOCAL]
    cbnz x10, 11f
    mov x0, x19
    mov x1, x24
    bl parse_cached_reasons
    cbnz x0, .Lrb_bad
    b 5f

11: // Build sorted deduplicated reasons for issue i. Those that `br` has stored don't know about other projects
    ldr x9, [x19, #RS_LOCAL]
    cbz x9, 2f
    ldrb w10, [x9, x24]
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w11, [x9, x24]
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    ldrb w12, [x9, x24]
    and w11, w11, w12
    orr w10, w10, w11
    cbz w10, 3f                     // it waits for another project, and for nothing else
    mov x9, #1
    str x9, [x19, #RS_ONLY_LOCAL]
2:  mov x0, x19
    mov x1, x24
    bl build_reasons_for
    tbnz x0, #63, .Lrb_bad
    mov x0, x19
    mov x1, x24
    bl check_reasons
    cbnz x0, .Lrb_bad
    ldr x9, [x19, #RS_ONLY_LOCAL]
    cbz x9, 4f
    str xzr, [x19, #RS_ONLY_LOCAL]
3:  mov x0, x19
    mov x1, x24
    bl build_reasons_for
    tbnz x0, #63, .Lrb_bad
4:
    ldr x9, [x19, #RS_REASONS_CNT]
    ldr w10, [x9, x24, lsl #2]
    cbz w10, .Lrb_next

5:  str w24, [x21, x22, lsl #2]
    add x22, x22, #1

.Lrb_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lrb_scan

.Lrb_sort:
    mov x0, x19
    mov x1, x21
    mov x2, x22
    ADDR x3, cmp_blocked
    bl sort_indices

.Lrb_emit:
    mov x23, x22                        // shown = total
    ldr x9, [x19, #RS_LIMIT]
    cbz x9, 1f
    cmp x9, x23
    b.hs 1f
    mov x23, x9
1:  ldr w10, [x19, #RS_IS_JSON]
    cbnz w10, .Lrb_json
    ldr w10, [x19, #RS_IS_QUIET]
    cbnz w10, .Lrb_ok
    cmp x23, x22
    b.hs 2f
    mov x0, x23
    mov x1, x22
    mov x2, #1
    bl rs_note
2:
    add x0, x19, #RS_SET
    mov x1, x21
    mov x2, x23
    mov x3, x22
    ldr x4, [x19, #RS_REASONS_PTR]
    ldr x5, [x19, #RS_REASONS_CNT]
    ldr w6, [x19, #RS_WRAP]
    ldr w9, [x19, #RS_DETAILED]
    orr x6, x6, x9, lsl #1
    bl SYM(blocked_view)
    b .Lrb_ret

.Lrb_json:
    mov x0, x19
    mov x1, x21
    mov x2, x23
    mov x3, x22
    bl emit_blocked_json
    b .Lrb_ret

.Lrb_ok:
    mov x0, #0
    b .Lrb_ret
.Lrb_bad:
    mov x0, #NOT_MINE
.Lrb_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// emit_blocked_json(RSTATE *st, uint32_t *items, uint64_t shown, uint64_t total) -> 0 or NOT_MINE.
emit_blocked_json:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = scratch STR

    mov x19, x0                         // RSTATE*
    mov x20, x1                         // items
    mov x21, x2                         // shown
    mov x22, x3                         // total

    ADDR x0, j_blocked_head
    mov x1, #j_blocked_head_len
    bl SYM(out_bytes)

    mov x23, #0                         // k = 0
.Lebj_row:
    cmp x23, x21
    b.hs .Lebj_tail
    cbz x23, 1f
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)
1:  ldr w24, [x20, x23, lsl #2]         // idx
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x25, x24, x10, x9              // ISSUE*

    ADDR x0, j_blocked_row_head
    mov x1, #j_blocked_row_head_len
    bl SYM(out_bytes)

    // blocked_by array
    ldr x9, [x19, #RS_REASONS_CNT]
    ldr w26, [x9, x24, lsl #2]          // rcnt
    ldr x9, [x19, #RS_REASONS_PTR]
    ldr x9, [x9, x24, lsl #3]           // STR* reasons
    sub sp, sp, #16
    str x9, [sp]
    str wzr, [sp, #8]                   // r = 0
2:  ldr w10, [sp, #8]
    cmp w10, w26
    b.hs 3f
    cbz w10, 4f
    ADDR x0, j_comma
    mov x1, #j_comma_len
    bl SYM(out_bytes)
    ldr w10, [sp, #8]
4:  ldr x9, [sp]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    ldp x0, x1, [x16]
    bl strip_last_colon
    mov x1, x0
    ldr w10, [sp, #8]
    ldr x9, [sp]
    uxtw x11, w10
    lsl x11, x11, #4
    ldr x0, [x9, x11]
    bl out_quoted_safe
    ldr w10, [sp, #8]
    add w10, w10, #1
    str w10, [sp, #8]
    b 2b
3:  add sp, sp, #16

    // blocked_by_count
    ADDR x0, j_blocked_count
    mov x1, #j_blocked_count_len
    bl SYM(out_bytes)
    uxtw x0, w26
    bl SYM(out_u64)

    // created_at
    ADDR x0, j_k_c_created_at_q
    mov x1, #j_k_c_created_at_q_len
    bl SYM(out_bytes)
    mov x0, x25
    bl out_issue_date_created
    tbnz x0, #63, .Lebj_bad
    ADDR x0, j_quote
    mov x1, #j_quote_len
    bl SYM(out_bytes)

    // behind: created_by
    mov x0, x25
    mov x1, #I_CREATED_BY
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldr x9, [sp, #88]
    cbz x9, 5f
    ADDR x0, j_k_created_by
    mov x1, #j_k_created_by_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

5:  // behind: description
    mov x0, x25
    mov x1, #I_DESCRIPTION
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldr x9, [sp, #88]
    cbz x9, 6f
    ADDR x0, j_k_description
    mov x1, #j_k_description_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

6:  // always: id
    ADDR x0, j_k_id
    mov x1, #j_k_id_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_ID
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

    // always: issue_type
    ADDR x0, j_k_issue_type
    mov x1, #j_k_issue_type_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_TYPE
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

    // always: priority
    ADDR x0, j_k_priority
    mov x1, #j_k_priority_len
    bl SYM(out_bytes)
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)

    // always: status
    ADDR x0, j_k_status
    mov x1, #j_k_status_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

    // always: title
    ADDR x0, j_k_title
    mov x1, #j_k_title_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebj_bad
    ldp x0, x1, [sp, #80]
    bl out_quoted_safe

    // always: updated_at
    ADDR x0, j_k_updated_at_q
    mov x1, #j_k_updated_at_q_len
    bl SYM(out_bytes)
    mov x0, x25
    bl out_issue_date_updated
    tbnz x0, #63, .Lebj_bad
    ADDR x0, j_quote
    mov x1, #j_quote_len
    bl SYM(out_bytes)

    ADDR x0, j_rbrace
    mov x1, #j_rbrace_len
    bl SYM(out_bytes)

    add x23, x23, #1
    b .Lebj_row

.Lebj_tail:
    ADDR x0, j_blocked_tail_total
    mov x1, #j_blocked_tail_total_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, j_blocked_tail_limit
    mov x1, #j_blocked_tail_limit_len
    bl SYM(out_bytes)
    ldr x0, [x19, #RS_LIMIT]
    bl SYM(out_u64)
    ldr x9, [x19, #RS_LIMIT]
    cbz x9, 7f
    cmp x9, x22
    b.hs 7f
    ADDR x0, j_blocked_tail_true
    mov x1, #j_blocked_tail_true_len
    b 8f
7:  ADDR x0, j_blocked_tail_false
    mov x1, #j_blocked_tail_false_len
8:  bl SYM(out_bytes)
    mov x0, #0
    b .Lebj_ret
.Lebj_bad:
    mov x0, #NOT_MINE
.Lebj_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rs_note(shown, total, is_blocked): the note on standard error that --limit cut the list. blocked's comes before the answer, ready's behind it
rs_note:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]
    ADDR x0, t_note_1
    mov x1, #t_note_1_len
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_u64)
    ADDR x0, t_note_2
    mov x1, #t_note_2_len
    bl SYM(out_bytes)
    mov x0, x20
    bl SYM(out_u64)
    cbnz x21, 1f
    ADDR x0, t_note_ready
    mov x1, #t_note_ready_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_as_note)
    b 2f
1:  ADDR x0, t_note_blocked
    mov x1, #t_note_blocked_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_as_note_first)
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t blocked_marks(const SETUP *setup, const SET *set, uint8_t **out): who can't be worked on, a byte for each issue of the set. Bit 0:
// `br` has it among its blocked ones, done ones as well. Bit 1: ready leaves it out, since it, or what it is a part of,
// waits for another project. 0 or NOT_MINE. Behind issue_all
FN(blocked_marks)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x0, #RSTATE_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    add x9, x19, #RS_SETUP
    mov x10, #0
1:  ldr x11, [x20, x10]
    str x11, [x9, x10]
    add x10, x10, #8
    cmp x10, #SU_SIZE
    b.lo 1b
    add x9, x19, #RS_SET
    mov x10, #0
2:  ldr x11, [x21, x10]
    str x11, [x9, x10]
    add x10, x10, #8
    cmp x10, #SET_SIZE
    b.lo 2b
    mov x0, x19
    bl build_graph
    cbnz x0, 9f
    mov x0, x19
    bl check_waits
    cbnz x0, 9f
    ldr x20, [x19, #(RS_SET + S_COUNT)]
    add x0, x20, #1
    bl SYM(arena_alloc)
    str x0, [x22]
    ldr x11, [x19, #RS_WAIT_OF]
    cbz x11, 30f
    ldr x10, [x19, #RS_LOCAL]
    cbnz x10, 30f
    mov x13, #0
31: cmp x13, x20
    b.hs 8f
    ldr w14, [x11, x13, lsl #2]
    ldr x10, [x19, #RS_DONE_WAITS]
    ldrb w15, [x10, x13]
    orr w14, w14, w15
    cmp w14, #0
    mov w15, #3
    csel w14, w15, wzr, ne
    strb w14, [x0, x13]
    add x13, x13, #1
    b 31b
30: ldr x9, [x19, #RS_MARKS]
    ldr x10, [x19, #RS_LOCAL]
    cmp x10, #0
    csel x10, x9, x10, eq
    ldr x11, [x19, #RS_IS_EPIC]
    ldr x12, [x19, #RS_HAS_OPEN_CHILD]
    mov x13, #0
3:  cmp x13, x20
    b.hs 8f
    ldrb w14, [x11, x13]
    ldrb w15, [x12, x13]
    and w14, w14, w15
    ldrb w15, [x10, x13]
    orr w14, w14, w15
    ldrb w15, [x9, x13]
    orr w14, w14, w15, lsl #1
    strb w14, [x0, x13]
    add x13, x13, #1
    b 3b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(blocked_marks)

NOTE_STACK
