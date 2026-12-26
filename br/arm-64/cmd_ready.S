// cmd_ready.S (arm64): `br ready` and `br blocked`, JSON and plain text.
// Rules: specs/Graph.antt (S4.1-S4.2), specs/Answer.antt (S4.3-S4.4, S5.2-S5.3, S6.1-S6.2),
// specs/Sifting.antt (S23.7-S23.8), specs/SaidList.antt (S22.5-S22.6), specs/Filters.antt (S48.4-S48.5).
// In any doubt, restore CTX_OUT_LEN and return NOT_MINE so br-full answers identically to br.
#include "asm.h"
#include "layout.h"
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
#define RSTATE_SIZE       448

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

// 253402300799 = 9999-12-31T23:59:59Z (0x3afff4417f)
#define MAX_VALID_SEC_LO  0x417f
#define MAX_VALID_SEC_MID 0xfff4
#define MAX_VALID_SEC_HI  0x003a

RODATA
lit_list_open:  .ascii "["
lit_list_comma: .ascii ","
lit_list_close: .ascii "]"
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

// Env names
s_env_br_fmt:           .asciz "BR_OUTPUT_FORMAT="
s_env_toon_fmt:         .asciz "TOON_DEFAULT_FORMAT="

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
TEXT_LIT t_colon_sp,              ": "
TEXT_LIT t_nl,                    "\n"
TEXT_LIT t_no_blocked,            "\xe2\x9c\xa8 No blocked issues\n"
TEXT_LIT t_blocked_hdr,           "\n\xf0\x9f\x9a\xab Blocked issues ("
TEXT_LIT t_blocked_hdr_end,       "):\n\n"
TEXT_LIT t_blocked_p,             "[\xe2\x97\x8f P"
TEXT_LIT t_blocked_by_n,          "  Blocked by "
TEXT_LIT t_blocked_open_deps,     " open dependencies: ["
TEXT_LIT t_rbrack_nl,             "]\n"
TEXT_LIT t_comma_sp,              ", "
TEXT_LIT t_blocked_by_det,        "  Blocked by:\n"
TEXT_LIT t_bullet,                "    \xe2\x80\xa2 "
TEXT_LIT t_not_found_nl,          " (not found)\n"
TEXT_LIT t_det_p,                 " [P"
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
    .long 1, OPT_ASSIGNEE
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
    .quad 0
    .long 0, 0

.p2align 3
blocked_opts:
    .quad s_opt_limit
    .long 1, OPT_LIMIT
    .quad s_opt_detailed
    .long 0, OPT_DETAILED
    .quad s_opt_wrap
    .long 0, OPT_WRAP
    .quad s_opt_stats
    .long 0, OPT_STATS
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

    // Non-JSON safety checks: env format overrides and TTY
    cbnz w10, .Lcc_clock
    ADDR x0, s_env_br_fmt
    bl local_env_find
    cbnz x0, .Lcc_not_mine
    ADDR x0, s_env_toon_fmt
    bl local_env_find
    cbnz x0, .Lcc_not_mine
    ldr w11, [x19, #RS_IS_QUIET]
    cbnz w11, .Lcc_clock
    bl stdout_is_plain
    cbz x0, .Lcc_not_mine

.Lcc_clock:
    // Ready needs clock; reject outside [0, 253402300799] or last ms (SQLite f64 rounding)
    cbnz w21, .Lcc_opts
    ldr x9, [x20, #CTX_NOW_SEC]
    tbnz x9, #63, .Lcc_not_mine
    movz x10, #MAX_VALID_SEC_LO
    movk x10, #MAX_VALID_SEC_MID, lsl #16
    movk x10, #MAX_VALID_SEC_HI, lsl #32
    cmp x9, x10
    b.gt .Lcc_not_mine
    ldr x11, [x20, #CTX_NOW_NSEC]
    // 999000000 = 0x3b8b87c0
    movz x12, #0x87c0
    movk x12, #0x3b8b, lsl #16
    cmp x11, x12
    b.hs .Lcc_not_mine
    str x9, [x19, #RS_NOW_SEC]

.Lcc_opts:
    // Neither ready nor blocked accepts positional words
    ldr w9, [x19, #(RS_LINE + L_NWORDS)]
    cbnz w9, .Lcc_not_mine

    mov x0, x19
    bl parse_opts
    tbnz x0, #63, .Lcc_not_mine

    // Blocked text + --wrap -> NOT_MINE (Unicode width truncation)
    cbz w21, .Lcc_open
    ldr w9, [x19, #RS_IS_JSON]
    cbnz w9, .Lcc_open
    ldr w9, [x19, #RS_IS_QUIET]
    cbnz w9, .Lcc_open
    ldr w9, [x19, #RS_WRAP]
    cbnz w9, .Lcc_not_mine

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

    mov x0, x19
    cbnz w21, 3f
    bl run_ready
    b 4f
3:  bl run_blocked
4:  tbnz x0, #63, .Lcc_not_mine
    mov x0, #0
    b .Lcc_done

.Lcc_not_mine:
    str x22, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcc_done:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// local_env_find(const char *prefix_eq): returns value pointer or 0. Safe if CTX_ENVP == 0.
local_env_find:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ENVP]
    cbz x9, 4f
1:  ldr x10, [x9], #8
    cbz x10, 4f
    mov x11, x0
2:  ldrb w12, [x11], #1
    cbz w12, 3f
    ldrb w13, [x10], #1
    cmp w12, w13
    b.eq 2b
    b 1b
3:  mov x0, x10
    ret
4:  mov x0, #0
    ret

// stdout_is_plain(): 1 if fd 1 is S_IFIFO (pipe) or S_IFREG (file), else 0.
stdout_is_plain:
    stp x29, x30, [sp, #-(16 + STAT_STRUCT)]!
    mov x29, sp
    mov x0, #1
    add x1, sp, #16
    bl SYM(sys_fstat)
    tbnz x0, #63, 2f
#ifdef __APPLE__
    ldrh w9, [sp, #(16 + STAT_MODE_OFF)]
#else
    ldr w9, [sp, #(16 + STAT_MODE_OFF)]
#endif
    and w9, w9, #0xf000
    cmp w9, #0x1000                     // S_IFIFO
    b.eq 1f
    cmp w9, #0x8000                     // S_IFREG
    b.ne 2f
1:  mov x0, #1
    b 3f
2:  mov x0, #0
3:  ldp x29, x30, [sp], #(16 + STAT_STRUCT)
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

// parse_u64_dec(const char *s, uint64_t *out): 0 on success, NOT_MINE on error.
// Exact 0..18446744073709551615 (UINT64_MAX), digits only, non-empty.
parse_u64_dec:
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

// parse_one_prio_tok(const uint8_t *p, uint64_t n): returns 0..4 or NOT_MINE.
// Accepts optional 'P'/'p' followed by single digit '0'..'4'.
parse_one_prio_tok:
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'P'
    b.eq 1f
    cmp w2, #'p'
    b.ne 2f
1:  add x0, x0, #1
    sub x1, x1, #1
2:  cmp x1, #1
    b.ne 9f
    ldrb w2, [x0]
    sub w2, w2, #'0'
    cmp w2, #4
    b.hi 9f
    mov x0, x2
    ret
9:  mov x0, #NOT_MINE
    ret

// trim_ascii_ws(const uint8_t *p, uint64_t n) -> x0=new_p, x1=new_n (space & tab only)
trim_ascii_ws:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 2f
    cmp w2, #9
    b.ne 3f
2:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
3:  cbz x1, 5f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #' '
    b.eq 4f
    cmp w2, #9
    b.ne 5f
4:  sub x1, x1, #1
    b 3b
5:  ret

// parse_prio_filter(const char *s, uint32_t *mask_inout): ORs bits 0..4 into *mask_inout.
// Comma-separated tokens, each non-empty after ASCII trim; single or lo-hi range.
parse_prio_filter:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    mov x19, x0                         // cur ptr
    mov x20, x1                         // mask ptr
    ldrb w9, [x19]
    cbz w9, .Lppf_bad                   // empty value -> NOT_MINE
    ldr w21, [x20]                      // mask

.Lppf_tok:
    // Find comma or NUL
    mov x22, x19                        // tok start
    mov x23, #0                         // tok len
1:  ldrb w9, [x22, x23]
    cbz w9, 2f
    cmp w9, #','
    b.eq 2f
    cmp w9, #127
    b.hi .Lppf_bad                      // non-ASCII -> NOT_MINE
    add x23, x23, #1
    b 1b
2:  // Save next start in x24 (0 if NUL)
    cbz w9, 3f
    add x24, x22, x23
    add x24, x24, #1
    // Trailing comma -> empty next token -> bad
    ldrb w10, [x24]
    cbz w10, .Lppf_bad
    b 4f
3:  mov x24, #0
4:  mov x0, x22
    mov x1, x23
    bl trim_ascii_ws
    mov x22, x0
    mov x23, x1
    cbz x23, .Lppf_bad                  // empty token -> NOT_MINE

    // Search for '-' inside trimmed token
    mov x9, #0
5:  cmp x9, x23
    b.hs .Lppf_single
    ldrb w10, [x22, x9]
    cmp w10, #'-'
    b.eq .Lppf_range
    add x9, x9, #1
    b 5b

.Lppf_single:
    mov x0, x22
    mov x1, x23
    bl parse_one_prio_tok
    tbnz x0, #63, .Lppf_bad
    mov w9, #1
    lsl w9, w9, w0
    orr w21, w21, w9
    b .Lppf_next

.Lppf_range:
    // Left side: [x22, x9), Right side: [x22+x9+1, x23-x9-1)
    mov x19, x9                         // save dash idx
    mov x0, x22
    mov x1, x19
    bl trim_ascii_ws
    bl parse_one_prio_tok
    tbnz x0, #63, .Lppf_bad
    mov w11, w0                         // lo (save in x19? no, use stack or callee-saved)
    // Compute right slice before clobbering x19
    add x0, x22, x19
    add x0, x0, #1
    sub x1, x23, x19
    sub x1, x1, #1
    mov w19, w11                        // x19 = lo
    bl trim_ascii_ws
    bl parse_one_prio_tok
    tbnz x0, #63, .Lppf_bad
    cmp w19, w0
    b.hi .Lppf_bad                      // lo > hi -> invalid
6:  mov w9, #1
    lsl w9, w9, w19
    orr w21, w21, w9
    cmp w19, w0
    b.eq .Lppf_next
    add w19, w19, #1
    b 6b

.Lppf_next:
    cbz x24, .Lppf_ok
    mov x19, x24
    b .Lppf_tok

.Lppf_ok:
    str w21, [x20]
    mov x0, #0
    b .Lppf_ret
.Lppf_bad:
    mov x0, #NOT_MINE
.Lppf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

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
    b .Lpo_bad

.Lpo_limit:
    tbnz w24, #OPT_LIMIT, .Lpo_bad
    orr w24, w24, #(1 << OPT_LIMIT)
    mov x0, x26
    add x1, x19, #RS_LIMIT
    bl parse_u64_dec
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
    // Reject empty (bare --assignee uses actor) or leading '-' (clap Maybe / dash rules)
    ldrb w9, [x26]
    cbz w9, .Lpo_bad
    cmp w9, #'-'
    b.eq .Lpo_bad
    mov x0, x26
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
    // Reject "-x" (keep "-" alone); require pure ASCII for exact ASCII lowercase == uni_lower
    ldrb w9, [x26]
    cmp w9, #'-'
    b.ne 1f
    ldrb w10, [x26, #1]
    cbnz w10, .Lpo_bad
1:  mov x0, x26
    bl local_strlen
    mov x21, x0
    mov x0, x26
    mov x1, x21
    bl SYM(k_ascii)
    cmp x0, x21
    b.ne .Lpo_bad
    // Lowercase copy into arena
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x9, #0
2:  cmp x9, x21
    b.hs 3f
    ldrb w10, [x26, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 4f
    add w10, w10, #32
4:  strb w10, [x0, x9]
    add x9, x9, #1
    b 2b
3:  ldr x9, [x19, #RS_TYPES]
    ldr w10, [x19, #RS_NTYPES]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    stp x0, x21, [x16]
    add w10, w10, #1
    str w10, [x19, #RS_NTYPES]
    mov w9, #1
    str w9, [x19, #RS_RESTRICTIVE]
    b .Lpo_next

.Lpo_priority:
    ldrb w9, [x26]
    cmp w9, #'-'
    b.eq .Lpo_bad                       // "-x" or "-0" -> NOT_MINE
    mov x0, x26
    add x1, x19, #RS_PRIO_MASK
    bl parse_prio_filter
    tbnz x0, #63, .Lpo_bad
    mov w9, #1
    str w9, [x19, #RS_HAS_PRIO]
    str w9, [x19, #RS_RESTRICTIVE]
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

// classify_dep_type(const uint8_t *p, uint64_t n) -> 1=blocking, 2=parent-child, 0=other.
// ASCII case-insensitive, '_' treated as '-'.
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

// is_external_exact(const uint8_t *p, uint64_t n) -> 1 if starts with "external:", else 0.
is_external_exact:
    cmp x1, #9
    b.lo 1f
    ldr x2, [x0]
    // "external" little-endian: 0x6c616e7265747865
    movz x3, #0x7865
    movk x3, #0x6574, lsl #16
    movk x3, #0x6e72, lsl #32
    movk x3, #0x6c61, lsl #48
    cmp x2, x3
    b.ne 1f
    ldrb w4, [x0, #8]
    cmp w4, #':'
    cset x0, eq
    ret
1:  mov x0, #0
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
    tbnz w25, #2, .Lbg_p1_next          // IB_WISP -> skip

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
    tbnz w9, #2, .Lbg_p2_next           // IB_WISP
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
1:  // Also check external: prefix (Graph.antt: is_held || is_ext_held_edges)
    ldp x0, x1, [x21, #D_TARGET]
    bl is_external_exact
    cbz x0, .Lbg_dep_next
    ldr x9, [x19, #RS_MARKS]
    mov w10, #1
    strb w10, [x9, x22]
    b .Lbg_dep_next

.Lbg_dep_pc:
    // kind == 2 (parent-child: i is child, j is parent)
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
    ldr x14, [x11, #I_CREATED_SEC]
    ldr x15, [x12, #I_CREATED_SEC]
    cmp x14, x15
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

// out_issue_date_created(const ISSUE *it) -> 0 or NOT_MINE (rejects leap ns >= 1e9)
out_issue_date_created:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #I_CREATED_SEC]
    ldr w10, [x0, #I_CREATED_NS]
    movz w11, #0xca00
    movk w11, #0x3b9a, lsl #16          // 1000000000
    cmp w10, w11
    b.hs 9f
    str x9, [sp, #16]
    str w10, [sp, #24]
    str wzr, [sp, #28]
    add x0, sp, #16
    bl SYM(out_date)
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x29, x30, [sp], #32
    ret

// out_issue_date_updated(const ISSUE *it) -> 0 or NOT_MINE.
// S2.6.4: max(updated_at, created_at).
out_issue_date_updated:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #I_UPDATED_SEC]
    ldr w10, [x0, #I_UPDATED_NS]
    ldr x11, [x0, #I_CREATED_SEC]
    ldr w12, [x0, #I_CREATED_NS]
    cmp x9, x11
    b.gt 1f
    b.lt 2f
    cmp w10, w12
    b.hs 1f
2:  mov x9, x11
    mov w10, w12
1:  movz w13, #0xca00
    movk w13, #0x3b9a, lsl #16          // 1000000000
    cmp w10, w13
    b.hs 9f
    str x9, [sp, #16]
    str w10, [sp, #24]
    str wzr, [sp, #28]
    add x0, sp, #16
    bl SYM(out_date)
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x29, x30, [sp], #32
    ret

// run_ready(RSTATE *st) -> 0 or NOT_MINE.
run_ready:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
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

    // 2. Not blocked (marks[i] == 0 && !(is_epic[i] && has_open_child[i]))
    ldr x9, [x19, #RS_MARKS]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrr_next
    ldr x9, [x19, #RS_IS_EPIC]
    ldrb w10, [x9, x24]
    cbz w10, 1f
    ldr x9, [x19, #RS_HAS_OPEN_CHILD]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrr_next

1:  // 3. Status == "open" || (deferred_too && status == "deferred")
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lrr_bad
    ldp x9, x10, [sp, #80]
    cmp x10, #4
    b.ne 2f
    ldr w11, [x9]
    // "open" = 0x6e65706f
    movz w12, #0x706f
    movk w12, #0x6e65, lsl #16
    cmp w11, w12
    b.eq 3f
2:  cbz w26, .Lrr_next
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
1:  ldr w10, [x19, #RS_IS_JSON]
    cbnz w10, .Lrr_json
    ldr w10, [x19, #RS_IS_QUIET]
    cbnz w10, .Lrr_ok                   // quiet text prints nothing
    // If truncated in non-quiet text mode, br writes stderr note -> NOT_MINE
    cmp x23, x22
    b.lo .Lrr_bad
    mov x0, x19
    mov x1, x21
    mov x2, x23
    bl emit_ready_text
    b .Lrr_ret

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
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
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
    tst w13, #(IB_WISP | IB_TEMPLATE)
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
    ldp x0, x1, [x26, #D_TARGET]
    bl is_external_exact
    cbz x0, .Lbrf_dep_next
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

// strip_last_colon(const uint8_t *p, uint64_t n) -> length before last ':' (or 0).
strip_last_colon:
    mov x2, x1
1:  cbz x2, 2f
    sub x2, x2, #1
    ldrb w3, [x0, x2]
    cmp w3, #':'
    b.ne 1b
    mov x0, x2
    ret
2:  mov x0, #0
    ret

// check_waits(RSTATE *st) -> 0 or NOT_MINE: `br` reads who waits from blocked_issues_cache (S13.3.5). Its rows have to name the same
// issues as the graph, without those that are done, and then either gives the same answer. RS_WAITS and RS_WAIT_OF stay 0 where
// `br` works it out by itself.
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
    cmp x0, #1
    b.eq 7f
    cbnz x0, 9f
    ldp x20, x21, [sp, #64]             // WAIT *, how many
    str x20, [x19, #RS_WAITS]
    ldr x22, [x19, #(RS_SET + S_COUNT)]
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    mov x23, x0                         // u32[N]: the row of the issue + 1
    str x23, [x19, #RS_WAIT_OF]
    mov x24, #0
1:  cmp x24, x21
    b.hs 3f
    add x0, x19, #RS_SET
    ldp x1, x2, [x20], #32
    bl SYM(set_find)
    tbnz x0, #63, 9f
    add x24, x24, #1
    ldr x9, [x19, #RS_TERM]
    cbz x22, 9f
    ldrb w9, [x9, x0]
    cbnz w9, 1b
    ldr w9, [x23, x0, lsl #2]
    cbnz w9, 9f                         // twice
    str w24, [x23, x0, lsl #2]
    b 1b
3:  mov x24, #0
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

    // Not wisp, not terminal
    ldr w9, [x23, #I_BITS]
    tbnz w9, #2, .Lrb_next              // IB_WISP
    ldr x9, [x19, #RS_TERM]
    ldrb w10, [x9, x24]
    cbnz w10, .Lrb_next

    // Must have at least one blocker reason
    ldr x9, [x19, #RS_MARKS]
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

    // Build sorted deduplicated reasons for issue i
    mov x0, x19
    mov x1, x24
    bl build_reasons_for
    tbnz x0, #63, .Lrb_bad
    ldr x9, [x19, #RS_REASONS_CNT]
    mov x0, x19
    mov x1, x24
    bl check_reasons
    cbnz x0, .Lrb_bad
    ldr x9, [x19, #RS_REASONS_CNT]
    ldr w10, [x9, x24, lsl #2]
    cbz w10, .Lrb_next

    str w24, [x21, x22, lsl #2]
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
    b.lo .Lrb_bad                       // truncated text needs stderr note -> NOT_MINE
    mov x0, x19
    mov x1, x21
    mov x2, x23
    mov x3, x22
    bl emit_blocked_text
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

// emit_blocked_text(RSTATE *st, uint32_t *items, uint64_t shown, uint64_t total) -> 0 or NOT_MINE.
emit_blocked_text:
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

    cbnz x22, .Lebt_nonempty
    ADDR x0, t_no_blocked
    mov x1, #t_no_blocked_len
    bl SYM(out_bytes)
    mov x0, #0
    b .Lebt_ret

.Lebt_nonempty:
    ADDR x0, t_blocked_hdr
    mov x1, #t_blocked_hdr_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, t_blocked_hdr_end
    mov x1, #t_blocked_hdr_end_len
    bl SYM(out_bytes)

    mov x23, #0                         // k = 0
.Lebt_row:
    cmp x23, x21
    b.hs .Lebt_ok
    ldr w24, [x20, x23, lsl #2]         // idx
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x25, x24, x10, x9              // ISSUE*

    ADDR x0, t_blocked_p
    mov x1, #t_blocked_p_len
    bl SYM(out_bytes)
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    ADDR x0, t_rbrack_sp
    mov x1, #t_rbrack_sp_len
    bl SYM(out_bytes)

    mov x0, x25
    mov x1, #I_ID
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebt_bad
    ldp x0, x1, [sp, #80]
    cbz x1, 1f
    bl SYM(out_bytes)
1:  ADDR x0, t_colon_sp
    mov x1, #t_colon_sp_len
    bl SYM(out_bytes)

    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #80
    bl get_issue_str
    tbnz x0, #63, .Lebt_bad
    ldp x0, x1, [sp, #80]
    bl out_clean
    ADDR x0, t_nl
    mov x1, #t_nl_len
    bl SYM(out_bytes)

    ldr x9, [x19, #RS_REASONS_CNT]
    ldr w26, [x9, x24, lsl #2]          // rcnt
    ldr w9, [x19, #RS_DETAILED]
    cbnz w9, .Lebt_detailed

    // Compact: "  Blocked by N open dependencies: [id1, id2]\n"
    ADDR x0, t_blocked_by_n
    mov x1, #t_blocked_by_n_len
    bl SYM(out_bytes)
    uxtw x0, w26
    bl SYM(out_u64)
    ADDR x0, t_blocked_open_deps
    mov x1, #t_blocked_open_deps_len
    bl SYM(out_bytes)

    ldr x9, [x19, #RS_REASONS_PTR]
    ldr x9, [x9, x24, lsl #3]
    sub sp, sp, #16
    str x9, [sp]
    str wzr, [sp, #8]                   // r = 0
2:  ldr w10, [sp, #8]
    cmp w10, w26
    b.hs 3f
    cbz w10, 4f
    ADDR x0, t_comma_sp
    mov x1, #t_comma_sp_len
    bl SYM(out_bytes)
    ldr w10, [sp, #8]
4:  ldr x9, [sp]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    ldp x0, x1, [x16]
    bl strip_last_colon
    mov x1, x0
    cbz x1, 5f
    ldr w10, [sp, #8]
    ldr x9, [sp]
    uxtw x11, w10
    lsl x11, x11, #4
    ldr x0, [x9, x11]
    bl SYM(out_bytes)
5:  ldr w10, [sp, #8]
    add w10, w10, #1
    str w10, [sp, #8]
    b 2b
3:  add sp, sp, #16
    ADDR x0, t_rbrack_nl
    mov x1, #t_rbrack_nl_len
    bl SYM(out_bytes)
    b .Lebt_next

.Lebt_detailed:
    ADDR x0, t_blocked_by_det
    mov x1, #t_blocked_by_det_len
    bl SYM(out_bytes)

    ldr x9, [x19, #RS_REASONS_PTR]
    ldr x9, [x9, x24, lsl #3]
    sub sp, sp, #32
    str x9, [sp]                        // reasons ptr
    str wzr, [sp, #8]                   // r = 0
6:  ldr w10, [sp, #8]
    cmp w10, w26
    b.hs 9f
    ADDR x0, t_bullet
    mov x1, #t_bullet_len
    bl SYM(out_bytes)

    ldr w10, [sp, #8]
    ldr x9, [sp]
    uxtw x11, w10
    lsl x11, x11, #4
    add x16, x9, x11
    ldp x0, x1, [x16]
    stp x0, x1, [sp, #16]               // save full reason STR
    bl strip_last_colon
    mov x2, x0                          // bid len
    ldr x1, [sp, #16]                   // bid ptr
    add x0, x19, #RS_SET
    bl SYM(set_find)
    tbnz x0, #63, 7f
    ldr x9, [x19, #(RS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x25, x0, x10, x9               // blocker ISSUE* (reuses x25 safely; reloaded next row)
    ldr w9, [x25, #I_BITS]
    tbnz w9, #2, 7f                     // wisp -> not found

    // Found: "id: clean(title) [Pprio] [clean(status)]\n"
    mov x0, x25
    mov x1, #I_ID
    add x2, sp, #(32 + 80)
    bl get_issue_str
    tbnz x0, #63, .Lebt_det_bad
    ldp x0, x1, [sp, #(32 + 80)]
    cbz x1, 10f
    bl SYM(out_bytes)
10: ADDR x0, t_colon_sp
    mov x1, #t_colon_sp_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #(32 + 80)
    bl get_issue_str
    tbnz x0, #63, .Lebt_det_bad
    ldp x0, x1, [sp, #(32 + 80)]
    bl out_clean
    ADDR x0, t_det_p
    mov x1, #t_det_p_len
    bl SYM(out_bytes)
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    ADDR x0, t_mid_bracket
    mov x1, #t_mid_bracket_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #(32 + 80)
    bl get_issue_str
    tbnz x0, #63, .Lebt_det_bad
    ldp x0, x1, [sp, #(32 + 80)]
    bl out_clean
    ADDR x0, t_rbrack_nl
    mov x1, #t_rbrack_nl_len
    bl SYM(out_bytes)
    b 8f

7:  // Not found (e.g. external:): "clean(reason) (not found)\n"
    ldp x0, x1, [sp, #16]
    bl out_clean
    ADDR x0, t_not_found_nl
    mov x1, #t_not_found_nl_len
    bl SYM(out_bytes)

8:  ldr w10, [sp, #8]
    add w10, w10, #1
    str w10, [sp, #8]
    b 6b

.Lebt_det_bad:
    add sp, sp, #32
    b .Lebt_bad

9:  add sp, sp, #32

.Lebt_next:
    add x23, x23, #1
    b .Lebt_row

.Lebt_ok:
    mov x0, #0
    b .Lebt_ret
.Lebt_bad:
    mov x0, #NOT_MINE
.Lebt_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

NOTE_STACK
