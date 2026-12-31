// cmd_defer.S (arm64): `br defer` and `br undefer` (SPEC.md S29.8-S29.10, S42, S92, DISC-068; fta-fyk.5.5).
// Uses write_run (write.S), change_issue / change_comment (tables.S), date_parse_flexible / date_emit_error (dates.S),
// id_resolve / id_emit_error (ids.S), errors.S, line.S, setup.S, store.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "panel.h"
#include "capacity.h"

// POLICY_MOVE_CTX offsets (matching policy.S & api.h)
#define PMC_ID          0
#define PMC_FROM        16
#define PMC_TO          32
#define PMC_TYPE        48
#define PMC_ACCEPT      64
#define PMC_PREREQ      80
#define PMC_DESC        96
#define PMC_DESIGN      112
#define PMC_NOTES       128
#define PMC_LABELS      144
#define PMC_NLABELS     152
#define PMC_PRIO        160
#define PMC_COMMENT     168
#define PMC_HAS_CMT     184
#define PMC_SIZE        192
#define PMF_CHECK_GRAPH         1
#define PMF_HAS_DB_GATE_HISTORY 2

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0       // SET *
#define WC_CHANGE       8       // CHANGE (64 bytes)
#define WC_CH_PAGER     8
#define WC_CH_DB        16
#define WC_CH_SETUP     24
#define WC_CH_ACTOR     32      // STR
#define WC_CH_NOW       48      // DATE
#define WC_CH_WISH      64      // WISH *
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88      // const ISSUE **
#define WC_NCHANGED     96
#define WC_TOUCHED      104     // STR
#define WC_NO_FLUSH     120

// WISH offsets (matching api.h & tables.S)
#define WH_IN           0
#define WH_OUT          16
#define WH_SET          32
#define WH_SETS         48
#define WH_TITLE        56
#define WH_WRITTEN      64
#define WH_COMMENT      72      // STR
#define WH_STATUS       88      // tables.S: WHB_*
#define WHB_DEFER       4
#define WH_SIZE         96

// ID_RES offsets (matching ids.S)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48

// DATE_ERR_* codes (matching api.h & dates.S)
#define DATE_OK          0
#define DATE_ERR_FORMAT  1
#define DATE_ERR_UNIT    2
#define DATE_ERR_RANGE   3
#define DATE_ERR_DST     4
#define DATE_ERR_YEAR    5
#define DATE_ERR_NO_ZONE 6

// Planned item DF_PLAN (80 bytes)
#define DP_ID           0       // STR
#define DP_TITLE        16      // STR (unescaped)
#define DP_PREV_STATUS  32      // STR (unescaped)
#define DP_SET_IDX      48      // u64
#define DP_WAS_DEFERRED 56      // u64 (1 if prev status == "deferred")
#define DP_BEFORE       64      // ISSUE *
#define DP_AFTER        72      // ISSUE *
#define DP_SIZE         80

// Skipped item DF_SKIP (32 bytes)
#define DS_ID           0       // STR
#define DS_REASON       16      // STR
#define DS_SIZE         32

// DF_CTX: context for `defer` / `undefer` (all fields < 504 bytes)
#define DF_IS_DEFER     0       // u64 (1 = defer, 0 = undefer)
#define DF_IS_JSON      8       // u64
#define DF_IS_QUIET     16      // u64
#define DF_HAS_UNTIL    24      // u64 (1 if --until provided)
#define DF_UNTIL_RAW    32      // STR
#define DF_UNTIL_DT     48      // DATE (16B)
#define DF_UNTIL_OOR    64      // u64 (1 if DATE_ERR_YEAR)
#define DF_UNTIL_PLUS   72      // STR (+00:00 formatted target)
#define DF_HAS_CMT      88      // u64 (1 if --transition-comment provided)
#define DF_CMT_RAW      96      // STR
#define DF_CMT_TRIM     112     // STR
#define DF_PLANNED      128     // DF_PLAN *
#define DF_NPLANNED     136     // u64
#define DF_SKIPPED      144     // DF_SKIP *
#define DF_NSKIPPED     152     // u64
#define DF_LINE         160     // LINE (32 bytes)
#define DF_SETUP        192     // SETUP (128 bytes)
#define DF_POLICY       320     // POLICY *
#define DF_IS_RICH      328     // u64 (1 = rich TTY panel)
#define DF_WARNS        336     // the soft limits of workflow.capacity that were reached
#define DF_NWARNS       344     // u64
#define DF_SIZE         352

RODATA
df_env_rust_log:    .asciz "RUST_LOG="
df_env_no_color:    .asciz "NO_COLOR="
df_env_term:        .asciz "TERM="
df_env_agent:       .asciz "BR_AGENT_NAME="
df_env_harness:     .asciz "BR_HARNESS="
df_env_model:       .asciz "BR_MODEL="
df_env_session:     .asciz "BR_SESSION="
df_lit_dumb:        .asciz "dumb"
df_lit_closed:      .ascii "closed"
df_lit_tombstone:   .ascii "tombstone"
df_lit_deferred:    .ascii "deferred"
df_lit_open:        .ascii "open"
df_lit_utc_plus:    .ascii "+00:00"
df_lit_table:       .ascii "table"
df_lit_ghist:       .ascii "gate_result_history"

// Error fields & messages (exact br 0.7.6)
df_f_ids:           .asciz "ids"
df_f_issue_ids:     .asciz "issue_ids"
df_f_status:        .asciz "status"
df_f_defer_until:   .asciz "defer_until"
df_f_updated_at:    .asciz "updated_at"
df_f_content:       .asciz "content"
df_f_author:        .asciz "author"
df_ec_val_failed:   .asciz "VALIDATION_FAILED"
df_k_field:         .asciz "field"
df_k_message:       .asciz "message"
df_k_errors:        .asciz "errors"

TEXT_LIT df_e_need_ids,     "at least one issue ID is required"
TEXT_LIT df_e_dup_batch,    "duplicate issue ID in atomic update batch: "
TEXT_LIT df_e_same1,        "issue "
TEXT_LIT df_e_same2,        ": transition comments and workflow-policy bypasses cannot be attached to a same-status update"
TEXT_LIT df_e_upd_before,   "cannot be before created_at"
TEXT_LIT df_e_db_full,      "database is full"
TEXT_LIT df_e_empty,        "cannot be empty"
TEXT_LIT df_e_nul,          "cannot contain NUL bytes"
TEXT_LIT df_e_auth_200,     "exceeds 200 characters"
TEXT_LIT df_e_ve_open,      "Validation errors: ["
TEXT_LIT df_e_ve_sep,       ", "
TEXT_LIT df_e_ve_item1,     "ValidationError { field: "
TEXT_LIT df_e_ve_item2,     ", message: "
TEXT_LIT df_e_ve_item3,     " }"
TEXT_LIT df_e_ve_close,     "]"

// Skip reason fragments
TEXT_LIT df_s_cant_def,     "cannot defer "
TEXT_LIT df_s_cant_undef,   "cannot undefer "
TEXT_LIT df_s_issue,        " issue"
TEXT_LIT df_s_already,      "already deferred"
TEXT_LIT df_s_not_def1,     "not deferred (status: "
TEXT_LIT df_s_rparen,       ")"

// JSON output literals
TEXT_LIT df_j_def_open,     "{\"deferred\":["
TEXT_LIT df_j_undef_open,   "{\"undeferred\":["
TEXT_LIT df_j_id,           "{\"id\":"
TEXT_LIT df_j_title,        ",\"title\":"
TEXT_LIT df_j_prev,         ",\"previous_status\":"
TEXT_LIT df_j_status,       ",\"status\":"
TEXT_LIT df_j_st_def,       ",\"status\":\"deferred\""
TEXT_LIT df_j_until,        ",\"defer_until\":"
TEXT_LIT df_j_rcu,          "}"
TEXT_LIT df_j_comma,        ","
TEXT_LIT df_j_rbr,          "]"
TEXT_LIT df_j_skip_open,    ",\"skipped\":["
TEXT_LIT df_j_reason,       ",\"reason\":"
TEXT_LIT df_j_end,          "}\n"
TEXT_LIT df_j_lbr,          "["

// Plain text output literals
TEXT_LIT df_t_deferred,     "\xe2\x8f\xb1 Deferred "
TEXT_LIT df_t_undeferred,   "\xe2\x9c\x93 Undeferred "
TEXT_LIT df_t_skipped,      "\xe2\x8a\x98 Skipped "
TEXT_LIT df_t_colsp,        ": "
TEXT_LIT df_t_indef,        " (indefinitely)\n"
TEXT_LIT df_t_until1,       " (until "
TEXT_LIT df_t_until2,       ")\n"

// Rich TTY panel literals (defer.rs)
TEXT_LIT df_p_def_1,        "Issue Deferred"
TEXT_LIT df_p_def_n,        "Defer Results"
TEXT_LIT df_p_undef_1,      "Issue Undeferred"
TEXT_LIT df_p_undef_n,      "Undefer Results"
TEXT_LIT df_p_no_def,       "No issues to defer.\n"
TEXT_LIT df_p_no_undef,     "No issues to undefer.\n"
TEXT_LIT df_p_icon_def,     "\xe2\x8f\xb1 "
TEXT_LIT df_p_word_def,     "Deferred "
TEXT_LIT df_p_icon_undef,   "\xe2\x9c\x93 "
TEXT_LIT df_p_word_undef,   "Undeferred "
TEXT_LIT df_p_icon_skip,    "\xe2\x8a\x98 "
TEXT_LIT df_p_word_skip,    "Skipped "
TEXT_LIT df_p_l_status,     "  Status: "
TEXT_LIT df_p_l_until,      "  Until:  "
TEXT_LIT df_p_arrow,        " \xe2\x86\x92 "
TEXT_LIT df_p_unchanged,    " (unchanged)"
TEXT_LIT df_p_indef_w,      "indefinitely"
TEXT_LIT df_t_now1,         " (now "
TEXT_LIT df_t_nl,           "\n"

.macro DPUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

TEXT

// ============================================================================
// SECTION 1: Helpers
// ============================================================================

// df_c_len(x0 = const char *s) -> x0 = length. Leaf.
.p2align 2
df_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// df_str_eq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> x0 = 1 if equal, else 0.
.p2align 2
df_str_eq:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
    mov x3, x1
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// df_cstr_eq_lower(x0 = cstr, x1 = lower_cstr) -> x0 = 1 or 0. Leaf.
.p2align 2
df_cstr_eq_lower:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    sub w4, w2, #'A'
    cmp w4, #25
    b.hi 2f
    add w2, w2, #32
2:  cmp w2, w3
    b.ne 9f
    cbnz w2, 1b
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// df_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims Unicode White_Space.
.p2align 2
df_trim_utf8:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    cbz x1, 5f
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  cmp x19, x20
    b.hs 5f
    sub x9, x20, x19
    cmp x9, #3
    b.lo 2f
    sub x0, x20, #3
    mov x1, x20
    bl SYM(white)
    cmp x0, #3
    b.ne 2f
    sub x20, x20, #3
    b 1b
2:  sub x9, x20, x19
    cmp x9, #2
    b.lo 3f
    sub x0, x20, #2
    mov x1, x20
    bl SYM(white)
    cmp x0, #2
    b.ne 3f
    sub x20, x20, #2
    b 1b
3:  sub x0, x20, #1
    mov x1, x20
    bl SYM(white)
    cmp x0, #1
    b.ne 5f
    sub x20, x20, #1
    b 1b
5:  sub x9, x20, x19
    stp x19, x9, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// df_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates into arena (NUL-terminated).
.p2align 2
df_cat:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    add x10, x19, x9, lsl #4
    ldr x11, [x10, #8]
    add x22, x22, x11
    add x9, x9, #1
    b 1b
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x21]
    mov x9, x0
    mov x10, #0
3:  cmp x10, x20
    b.hs 5f
    add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    mov x14, #0
4:  cmp x14, x13
    b.hs 45f
    ldrb w15, [x12, x14]
    strb w15, [x9], #1
    add x14, x14, #1
    b 4b
45: add x10, x10, #1
    b 3b
5:  strb wzr, [x9]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// df_is_terminal_str(x0 = p, x1 = n) -> x0 = 1 if "closed" or "tombstone", else 0.
.p2align 2
df_is_terminal_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, df_lit_closed
    mov x3, #6
    bl df_str_eq
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, df_lit_tombstone
    mov x3, #9
    bl df_str_eq
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// df_copy_issue(x0 = const ISSUE *src, x1 = ISSUE *dst). Leaf.
.p2align 2
df_copy_issue:
    mov x2, #0
1:  add x3, x0, x2
    ldp q0, q1, [x3]
    add x4, x1, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// df_load_full_issue(x0 = WRITE_CTX *wc, x1 = u64 set_idx, x2 = ISSUE *out) -> 0 or NOT_MINE.
.p2align 2
df_load_full_issue:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x20, x10, x9
    ldr x10, [x19, #WC_IS_NO_DB]
    cbz x10, 1f
    mov x0, x9
    mov x1, x21
    bl df_copy_issue
    mov x0, #0
    b 9f
1:  ldr x0, [x19, #WC_CH_SETUP]
    ldp x1, x2, [x9, #I_ID]
    mov x3, x21
    bl SYM(issue_one)
    cbz x0, 9f
    mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// df_set_updated_now(x0 = ISSUE *iss, x1 = const DATE *now).
.p2align 2
df_set_updated_now:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    add x1, x19, #I_UPDATED_AT
    bl SYM(write_date_str)
    ldr x9, [x19, #I_RAW]
    mov x10, #(1 << 13)
    bic x9, x9, x10
    str x9, [x19, #I_RAW]
    ldr x9, [x20]
    ldr w10, [x20, #8]
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// df_fmt_rfc3339_plus(x0 = const DATE *d, x1 = STR *out): formats YYYY-MM-DDTHH:MM:SS[.frac]+00:00 in arena.
.p2align 2
df_fmt_rfc3339_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, df_lit_utc_plus
    mov x1, #6
    bl SYM(out_bytes)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x19]
    ldr x9, [x20, #CTX_OUT_PTR]
    add x9, x9, x21
    mov x10, #0
1:  cmp x10, x22
    b.hs 2f
    ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    add x10, x10, #1
    b 1b
2:  strb wzr, [x0, x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// df_append_comment(x0 = ISSUE *iss, x1 = const COMMENT *cmt): appends cmt to iss->I_COMMENTS in arena.
.p2align 2
df_append_comment:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // iss
    mov x20, x1                     // cmt
    ldr w21, [x19, #I_NCOMMENTS]
    add w22, w21, #1
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #0
    mov x11, #COMMENT_SIZE
    mul x12, x21, x11
1:  cmp x10, x12
    b.hs 2f
    add x13, x9, x10
    ldp q0, q1, [x13]
    add x14, x0, x10
    stp q0, q1, [x14]
    add x10, x10, #32
    b 1b
2:  add x14, x0, x12
    ldp q0, q1, [x20]
    ldp q2, q3, [x20, #32]
    ldp q4, q5, [x20, #64]
    stp q0, q1, [x14]
    stp q2, q3, [x14, #32]
    stp q4, q5, [x14, #64]
    str x0, [x19, #I_COMMENTS]
    str w22, [x19, #I_NCOMMENTS]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// df_is_rich_tty(void) -> x0 = 1 if rich TTY panel would be printed (or mixed-case TERM=DUMB), else 0.
.p2align 2
df_is_rich_tty:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, 8f                 // F_NO_COLOR
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 8f
    ADDR x0, df_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ADDR x0, df_env_term
    bl SYM(env_find)
    cbz x0, 2f
    ADDR x1, df_lit_dumb
    bl SYM(c_equal)
    cbnz x0, 8f                     // exact lowercase "dumb" -> plain
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// df_emit_val_errors(x0 = const char **fields, x1 = const STR *msgs, x2 = count) -> exit status (4).
.p2align 2
df_emit_val_errors:
    cmp x2, #1
    b.ne 10f
    ldr x0, [x0]
    ldp x1, x2, [x1]
    b SYM(error_validation)
10: stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR tmp1
    // [sp, #96..111]  = STR tmp2
    // [sp, #112..127] = STR ctx_str
    // [sp, #128..143] = STR msg_str
    mov x19, x0                     // fields
    mov x20, x1                     // msgs
    mov x21, x2                     // count
    mov x9, #6
    mul x0, x21, x9
    add x0, x0, #2
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // mparts
    add x0, x21, x21
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // rparts
    ADDR x9, df_e_ve_open
    mov x10, #df_e_ve_open_len
    stp x9, x10, [x22]
    mov x23, #1
    ADDR x9, df_j_lbr
    mov x10, #1
    stp x9, x10, [x24]
    mov x25, #1
    mov x26, #0
1:  cmp x26, x21
    b.hs 5f
    cbz x26, 2f
    ADDR x9, df_e_ve_sep
    mov x10, #df_e_ve_sep_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, df_j_comma
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
2:  ADDR x9, df_e_ve_item1
    mov x10, #df_e_ve_item1_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ldr x0, [x19, x26, lsl #3]
    bl df_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, df_e_ve_item2
    mov x10, #df_e_ve_item2_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, df_e_ve_item3
    mov x10, #df_e_ve_item3_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    // JSON object {"field":...,"message":...}
    ldr x0, [x19, x26, lsl #3]
    bl df_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80
    bl SYM(err_jtext)
    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl SYM(err_jtext)
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, df_k_field
    ADDR x10, df_k_message
    stp x9, x10, [x0]
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #112]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
    add x26, x26, #1
    b 1b
5:  ADDR x9, df_e_ve_close
    mov x10, #df_e_ve_close_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, df_j_rbr
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
    mov x0, x22
    mov x1, x23
    add x2, sp, #128
    bl df_cat
    mov x0, x24
    mov x1, x25
    add x2, sp, #80
    bl df_cat
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, df_k_errors
    str x9, [x0]
    add x1, sp, #80
    mov x2, #1
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ADDR x0, df_ec_val_failed
    add x1, sp, #128
    mov x2, #1
    mov x3, #0
    add x4, sp, #112
    bl SYM(error_put)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// df_check_comment(x0 = const STR *actor, x1 = const STR *trimmed_cmt) -> 0 ok, else emits validation_errors and returns 4.
.p2align 2
df_check_comment:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79]   = const char *fields[4] (32B)
    // [sp, #80..143]  = STR msgs[4] (64B)
    mov x19, x0                     // actor
    mov x20, x1                     // trimmed_cmt
    mov x21, #0                     // count

    ldp x0, x1, [x20]
    bl SYM(write_is_blank)
    cbz x0, 1f
    ADDR x9, df_f_content
    add x10, sp, #48
    str x9, [x10, x21, lsl #3]
    ADDR x9, df_e_empty
    mov x10, #df_e_empty_len
    add x11, sp, #80
    add x11, x11, x21, lsl #4
    stp x9, x10, [x11]
    add x21, x21, #1

1:  ldp x9, x10, [x20]
    mov x11, #0
2:  cmp x11, x10
    b.hs 3f
    ldrb w12, [x9, x11]
    cbnz w12, 25f
    ADDR x9, df_f_content
    add x10, sp, #48
    str x9, [x10, x21, lsl #3]
    ADDR x9, df_e_nul
    mov x10, #df_e_nul_len
    add x11, sp, #80
    add x11, x11, x21, lsl #4
    stp x9, x10, [x11]
    add x21, x21, #1
    b 3f
25: add x11, x11, #1
    b 2b

3:  ldp x0, x1, [x19]
    bl SYM(write_is_blank)
    cbz x0, 4f
    ADDR x9, df_f_author
    add x10, sp, #48
    str x9, [x10, x21, lsl #3]
    ADDR x9, df_e_empty
    mov x10, #df_e_empty_len
    add x11, sp, #80
    add x11, x11, x21, lsl #4
    stp x9, x10, [x11]
    add x21, x21, #1

4:  ldr x9, [x19, #8]
    cmp x9, #200
    b.ls 5f
    ADDR x9, df_f_author
    add x10, sp, #48
    str x9, [x10, x21, lsl #3]
    ADDR x9, df_e_auth_200
    mov x10, #df_e_auth_200_len
    add x11, sp, #80
    add x11, x11, x21, lsl #4
    stp x9, x10, [x11]
    add x21, x21, #1

5:  cbz x21, 8f
    add x0, sp, #48
    add x1, sp, #80
    mov x2, x21
    bl df_emit_val_errors
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// df_max_comment_id(x0 = const SET *set) -> x0 = max C_NUMBER across all issues (0 if none). Leaf.
.p2align 2
df_max_comment_id:
    ldp x1, x2, [x0, #S_ISSUES]
    mov x0, #0
1:  cbz x2, 4f
    ldr x3, [x1, #I_COMMENTS]
    ldr w4, [x1, #I_NCOMMENTS]
2:  cbz w4, 3f
    ldr x5, [x3, #C_NUMBER]
    cmp x5, x0
    csel x0, x5, x0, hi
    add x3, x3, #COMMENT_SIZE
    sub w4, w4, #1
    b 2b
3:  add x1, x1, #ISSUE_SIZE
    sub x2, x2, #1
    b 1b
4:  ret

// df_own(x0 = SETUP *, x1 = ctx): what df_write_cb has against the line alone (setup_words)
.p2align 2
df_own:
    mov x0, #0
    b df_write_cb

// df_open_setup(x0 = DF_CTX *ctx) -> 0 or NOT_MINE.
// Calls setup_open first to preserve all standard faults; if policy_setup_compat refused a valid policy.yaml,
// falls back to setup_open_base and verifies routes.jsonl has no external targets for positional IDs.
.p2align 2
df_open_setup:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]      = ROUTES *rt
    // [sp, #72..87]  = STR word
    // [sp, #88..103] = STR target_dir
    // [sp, #104]     = u64 is_local
    mov x19, x0                     // ctx
    add x0, x19, #DF_SETUP
    bl SYM(setup_open)
    cbz x0, 80f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 95f
    add x0, x19, #DF_SETUP
    bl SYM(setup_open_base)
    cbnz x0, 95f
    // Validate routes: if any routes configured, every positional ID must resolve locally
    str xzr, [sp, #64]
    add x0, x19, #DF_SETUP
    add x1, sp, #64
    bl SYM(routes_load)
    cbnz x0, 95f
    ldr x20, [sp, #64]              // rt
    cbz x20, 80f
    ldr w21, [x19, #(DF_LINE + L_NWORDS)]
    cbz w21, 80f                    // empty IDs fails validation before routing
    ldr x22, [x19, #(DF_LINE + L_WORDS)]
    mov x23, #0
1:  cmp x23, x21
    b.hs 80f
    ldr x24, [x22, x23, lsl #3]
    mov x0, x24
    bl df_c_len
    stp x24, x0, [sp, #72]
    mov x0, x20
    add x1, sp, #72
    add x2, sp, #88
    add x3, sp, #104
    bl SYM(routes_resolve_one)
    cbnz x0, 95f
    ldr x9, [sp, #104]
    cbz x9, 95f                     // external route -> NOT_MINE
    add x23, x23, #1
    b 1b
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// df_master_ghist_cb(x0 = const DB_ROW *row, x1 = uint32_t *root_out) -> 1 when table 'gate_result_history' found.
.p2align 2
df_master_ghist_cb:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #120
    b.lo 0b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, df_lit_table
    mov x3, #5
    bl df_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, df_lit_ghist
    mov x3, #19
    bl df_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// df_check_policy_batch(x0 = WRITE_CTX *wc, x1 = DF_CTX *ctx) -> 0 ok, >0 emitted err, or NOT_MINE.
// Enforces br's exact enforce_workflow_transition_batch_in_tx order on planned[0..nplanned-1]:
// per item: policy_validate_status (if explicit target status), same-status --transition-comment rejection,
// then policy_check_move (transitions, class_transitions, required_fields, gates). Behind that, workflow.capacity for all that move.
.p2align 2
df_check_policy_batch:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = POLICY_MOVE_CTX (192B)
    // [sp, #288..335] = STR parts[3] (48B)
    // [sp, #336..351] = STR msg (16B)
    // [sp, #352]      = pm_flags
    // [sp, #360]      = root / last scratch
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    ldr x21, [x20, #DF_POLICY]      // pol (may be 0)
    ldr x22, [x20, #DF_PLANNED]
    ldr x23, [x20, #DF_NPLANNED]

    mov x24, #PMF_CHECK_GRAPH
    cbz x21, 5f
    // Detect DB gate_result_history rows when workflow.gates is non-empty
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 5f
    mov x0, x21
    bl SYM(policy_has_gates)
    cbz x0, 5f
    ldr x0, [x19, #WC_CH_DB]
    cbz x0, 5f
    str wzr, [sp, #360]
    mov w1, #1
    ADDR x2, df_master_ghist_cb
    add x3, sp, #360
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr w1, [sp, #360]
    cbz w1, 5f
    ldr x0, [x19, #WC_CH_PAGER]
    add x2, sp, #368
    bl SYM(table_last)
    cbnz x0, 95f
    ldr x9, [sp, #368]
    cbz x9, 5f
    orr x24, x24, #PMF_HAS_DB_GATE_HISTORY

5:  str x24, [sp, #352]
    ldr x0, [x19, #WC_CH_DB]
    bl SYM(policy_results_in)
    mov x25, #0                     // i
10: cmp x25, x23
    b.hs 60f
    mov x9, #DP_SIZE
    madd x26, x25, x9, x22          // DF_PLAN *pl
    ldr x9, [x20, #DF_IS_DEFER]
    cbz x9, 30f

    // ---- defer: target status is always "deferred" ----
    cbz x21, 12f
    mov x0, x21
    ADDR x1, df_lit_deferred
    mov x2, #8
    bl SYM(policy_validate_status)
    cbnz x0, 99f
12: ldr x9, [x26, #DP_WAS_DEFERRED]
    cbz x9, 20f
    // Already deferred -> same-status update: reject --transition-comment, skip transition rules
    ldr x9, [x20, #DF_HAS_CMT]
    cbz x9, 50f
    ADDR x9, df_e_same1
    mov x10, #df_e_same1_len
    stp x9, x10, [sp, #288]
    ldp x9, x10, [x26, #DP_ID]
    stp x9, x10, [sp, #304]
    ADDR x9, df_e_same2
    mov x10, #df_e_same2_len
    stp x9, x10, [sp, #320]
    add x0, sp, #288
    mov x1, #3
    add x2, sp, #336
    bl df_cat
    ADDR x0, df_f_status
    ldp x1, x2, [sp, #336]
    bl SYM(error_validation)
    b 99f

20: // Real transition: DP_PREV_STATUS -> "deferred"
    cbz x21, 50f
    ADDR x27, df_lit_deferred
    mov x28, #8
    b 40f

30: // ---- undefer: target status is "open" iff DP_WAS_DEFERRED == 1 ----
    ldr x9, [x26, #DP_WAS_DEFERRED]
    cbnz x9, 32f
    b 50f                           // only the date goes, and br hands --transition-comment on only with a change of the status
32: cbz x21, 50f
    mov x0, x21
    ADDR x1, df_lit_open
    mov x2, #4
    bl SYM(policy_validate_status)
    cbnz x0, 99f
    ADDR x27, df_lit_open
    mov x28, #4

40: // Build POLICY_MOVE_CTX at [sp, #96..287] for target (x27, x28)
    add x9, sp, #96
    mov x10, #0
41: add x11, x9, x10
    stp xzr, xzr, [x11]
    add x10, x10, #16
    cmp x10, #PMC_SIZE
    b.lo 41b

    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    ldr x10, [x26, #DP_SET_IDX]
    mov x11, #ISSUE_SIZE
    madd x24, x10, x11, x9          // const ISSUE *iss

    ldp x9, x10, [x26, #DP_ID]
    stp x9, x10, [sp, #(96 + PMC_ID)]
    ldp x9, x10, [x26, #DP_PREV_STATUS]
    stp x9, x10, [sp, #(96 + PMC_FROM)]
    stp x27, x28, [sp, #(96 + PMC_TO)]

    mov x0, x24
    mov x1, #I_TYPE
    add x2, sp, #(96 + PMC_TYPE)
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_ACCEPTANCE
    add x2, sp, #(96 + PMC_ACCEPT)
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_PREREQUISITES
    add x2, sp, #(96 + PMC_PREREQ)
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_DESCRIPTION
    add x2, sp, #(96 + PMC_DESC)
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_DESIGN
    add x2, sp, #(96 + PMC_DESIGN)
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_NOTES
    add x2, sp, #(96 + PMC_NOTES)
    bl SYM(issue_text)
    cbnz x0, 95f

    ldr x9, [x24, #I_LABELS]
    ldr w10, [x24, #I_NLABELS]
    str x9, [sp, #(96 + PMC_LABELS)]
    str x10, [sp, #(96 + PMC_NLABELS)]
    ldr w9, [x24, #I_PRIORITY]
    str x9, [sp, #(96 + PMC_PRIO)]
    ldr x9, [x20, #DF_HAS_CMT]
    str x9, [sp, #(96 + PMC_HAS_CMT)]
    cbz x9, 42f
    ldp x9, x10, [x20, #DF_CMT_RAW]
    stp x9, x10, [sp, #(96 + PMC_COMMENT)]
42: mov x0, x21
    add x1, sp, #96
    ldr x2, [sp, #352]              // pm_flags
    mov x3, #0
    mov x4, #0
    bl SYM(policy_check_move)
    cbnz x0, 99f

50: add x25, x25, #1
    b 10b

60: stp xzr, xzr, [x20, #DF_WARNS]
    cbz x21, 80f
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    stp x0, xzr, [sp, #(96 + CQ_ISSUES)]
    ldr x9, [x20, #DF_IS_DEFER]
    ldr x10, [x19, #WC_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    mov x12, #0
61: cbz x23, 63f
    sub x23, x23, #1
    ldr x13, [x22, #DP_WAS_DEFERRED]
    cmp x13, x9
    b.eq 62f                        // it keeps its status
    ldr x13, [x22, #DP_SET_IDX]
    madd x13, x13, x11, x10
    str x13, [x0, x12, lsl #3]
    add x12, x12, #1
62: add x22, x22, #DP_SIZE
    b 61b
63: str x12, [sp, #(96 + CQ_COUNT)]
    stp x19, x21, [sp, #(96 + CQ_WC)]
    add x10, x20, #DF_LINE
    mov x11, #3
    stp x10, x11, [sp, #(96 + CQ_LINE)]
    add x10, x19, #WC_CH_ACTOR
    ldr x11, [x19, #WC_CH_NOW]
    stp x10, x11, [sp, #(96 + CQ_ACTOR)]
    ADDR x10, df_lit_deferred
    mov x11, #8
    cbnz x9, 64f
    ADDR x10, df_lit_open
    mov x11, #4
64: stp x10, x11, [sp, #288]
    add x10, sp, #288
    str x10, [sp, #(96 + CQ_TO)]
    add x0, sp, #96
    bl SYM(capacity_check)
    ldp x9, x10, [sp, #(96 + CQ_WARNS)]
    stp x9, x10, [x20, #DF_WARNS]
    b 99f

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret

// ============================================================================
// SECTION 2: Shared write_run callback for `defer` and `undefer`
// ============================================================================

// df_write_cb(x0 = WRITE_CTX *wc or 0 for the arguments alone, x1 = DF_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
df_write_cb:
    sub sp, sp, #528
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..143]  = ID_RES (48B)
    // [sp, #144..223] = STR parts[5] (80B)
    // [sp, #224..239] = STR msg/tmp1 (16B)
    // [sp, #240..255] = STR tmp2 (16B)
    // [sp, #256..271] = DATE old_defer_dt (16B)
    // [sp, #272..287] = DATE whole_now (16B)
    // [sp, #288..303] = STR whole_now_str (16B)
    // [sp, #304..399] = COMMENT new_cmt (96B)
    // [sp, #400..407] = u64 new_cmt_id / max_cmt_id
    // [sp, #408..415] = u64 resolved_cnt
    // [sp, #416..423] = u64 *resolved_idxs
    // [sp, #424..431] = STR *resolved_ids
    // [sp, #432..439] = WISH *wish
    // [sp, #440..447] = const ISSUE **after_ptrs
    // [sp, #448..511] = STR attr4[4] (64B)
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    // 1. Require at least one issue ID
    ldr w21, [x20, #(DF_LINE + L_NWORDS)]
    cbnz w21, 1f
    ADDR x0, df_f_ids
    ADDR x1, df_e_need_ids
    mov x2, #df_e_need_ids_len
    bl SYM(error_validation)
    b .dwc_ret

1:  mov x0, #0
    cbz x19, .dwc_ret               // WRF_ARGS
    // 1b. Load & validate policy.yaml (emits GH #515 unknown-key warning once)
    str xzr, [x20, #DF_POLICY]
    add x0, x20, #DF_SETUP
    add x1, x20, #DF_POLICY
    bl SYM(policy_load)
    cbnz x0, .dwc_ret

    // 2. For `defer`, parse --until if given (before resolving IDs, matching br)
    ldr x9, [x20, #DF_IS_DEFER]
    cbz x9, 5f
    ldr x9, [x20, #DF_HAS_UNTIL]
    cbz x9, 5f
    ldp x0, x1, [x20, #DF_UNTIL_RAW]
    add x2, x19, #WC_CH_NOW
    mov x3, #0                      // auto-load TZ if needed
    add x4, x20, #DF_UNTIL_DT
    bl SYM(date_parse_flexible)
    cbz x0, 2f
    cmp x0, #DATE_ERR_YEAR
    b.ne 15f
    mov x9, #1
    str x9, [x20, #DF_UNTIL_OOR]
    b 5f
15: ADDR x1, df_f_defer_until
    add x2, x20, #DF_UNTIL_DT
    bl SYM(date_emit_error)
    b .dwc_ret
2:  // Format DF_UNTIL_PLUS (+00:00) for JSON/plain output
    add x0, x20, #DF_UNTIL_DT
    add x1, x20, #DF_UNTIL_PLUS
    bl df_fmt_rfc3339_plus

5:  // 3. Resolve all issue IDs in CLI order
    str x21, [sp, #408]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    str x0, [sp, #416]              // resolved_idxs
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [sp, #424]              // resolved_ids

    ldr x22, [x20, #(DF_LINE + L_WORDS)]
    mov x23, #0
6:  cmp x23, x21
    b.hs 10f
    ldr x24, [x22, x23, lsl #3]
    mov x0, x24
    bl df_c_len
    mov x3, x0
    ldr x0, [x19, #WC_SET]
    ldr x1, [x19, #WC_CH_SETUP]
    add x1, x1, #SU_PREFIX
    mov x2, x24
    add x4, sp, #96
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .dwc_not_mine
    cbz x0, 7f
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .dwc_ret
7:  ldr x9, [sp, #416]
    ldr x10, [sp, #(96 + IDR_INDEX)]
    str x10, [x9, x23, lsl #3]
    ldr x9, [sp, #424]
    add x9, x9, x23, lsl #4
    ldp x10, x11, [sp, #(96 + IDR_ID)]
    stp x10, x11, [x9]
    add x23, x23, #1
    b 6b

10: // 4. Partition resolved IDs into planned[] and skipped[]
    mov x9, #DP_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    str x0, [x20, #DF_PLANNED]
    str xzr, [x20, #DF_NPLANNED]
    mov x9, #DS_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    str x0, [x20, #DF_SKIPPED]
    str xzr, [x20, #DF_NSKIPPED]

    mov x23, #0                     // i = 0..nids-1
11: cmp x23, x21
    b.hs 20f
    ldr x9, [sp, #416]
    ldr x24, [x9, x23, lsl #3]      // set_idx
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x25, x24, x10, x9          // const ISSUE *iss

    // Extract unescaped status, title, defer_until
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #224                // status STR
    bl SYM(issue_text)
    cbnz x0, .dwc_not_mine
    mov x0, x25
    mov x1, #I_DEFER_UNTIL
    add x2, sp, #240                // defer_until STR
    bl SYM(issue_text)
    cbnz x0, .dwc_not_mine

    ldp x0, x1, [sp, #224]
    ADDR x2, df_lit_deferred
    mov x3, #8
    bl df_str_eq
    mov x26, x0                     // was_deferred (0 or 1)

    ldr x9, [x20, #DF_IS_DEFER]
    cbz x9, .dwc_part_undefer

    // ---- defer partition ----
    ldp x0, x1, [sp, #224]
    bl df_is_terminal_str
    cbz x0, 12f
    // Skip: "cannot defer <status> issue"
    ADDR x9, df_s_cant_def
    mov x10, #df_s_cant_def_len
    stp x9, x10, [sp, #144]
    ldp x9, x10, [sp, #224]
    stp x9, x10, [sp, #160]
    ADDR x9, df_s_issue
    mov x10, #df_s_issue_len
    stp x9, x10, [sp, #176]
    add x0, sp, #144
    mov x1, #3
    add x2, sp, #240
    bl df_cat
    b .dwc_add_skip

12: // If already deferred (and not DATE_ERR_YEAR), skip if same defer_until
    cbz x26, .dwc_add_plan
    ldr x9, [x20, #DF_UNTIL_OOR]
    cbnz x9, .dwc_add_plan
    ldr x27, [sp, #248]             // old_defer_until.n
    ldr x28, [x20, #DF_HAS_UNTIL]
    cbnz x27, 13f
    cbnz x28, .dwc_add_plan         // old none, new some -> change
    // Both none -> already deferred!
    ADDR x9, df_s_already
    mov x10, #df_s_already_len
    stp x9, x10, [sp, #240]
    b .dwc_add_skip
13: cbz x28, .dwc_add_plan          // old some, new none -> change
    ldp x0, x1, [sp, #240]
    add x2, sp, #256                // old_defer_dt
    bl SYM(date_read)
    cbnz x0, .dwc_not_mine
    ldr x9, [sp, #256]
    ldr x10, [x20, #DF_UNTIL_DT]
    cmp x9, x10
    b.ne .dwc_add_plan
    ldr w9, [sp, #264]
    ldr w10, [x20, #(DF_UNTIL_DT + 8)]
    cmp w9, w10
    b.ne .dwc_add_plan
    ADDR x9, df_s_already
    mov x10, #df_s_already_len
    stp x9, x10, [sp, #240]
    b .dwc_add_skip

.dwc_part_undefer:
    // ---- undefer partition (exact order: not-deferred check BEFORE terminal check!) ----
    ldr x27, [sp, #248]             // old_defer_until.n
    orr x9, x26, x27
    cbnz x9, 15f
    // Neither status=="deferred" nor defer_until set -> "not deferred (status: <status>)"
    ADDR x9, df_s_not_def1
    mov x10, #df_s_not_def1_len
    stp x9, x10, [sp, #144]
    ldp x9, x10, [sp, #224]
    stp x9, x10, [sp, #160]
    ADDR x9, df_s_rparen
    mov x10, #df_s_rparen_len
    stp x9, x10, [sp, #176]
    add x0, sp, #144
    mov x1, #3
    add x2, sp, #240
    bl df_cat
    b .dwc_add_skip
15: ldp x0, x1, [sp, #224]
    bl df_is_terminal_str
    cbz x0, .dwc_add_plan
    // Terminal issue with defer_until set -> "cannot undefer <status> issue"
    ADDR x9, df_s_cant_undef
    mov x10, #df_s_cant_undef_len
    stp x9, x10, [sp, #144]
    ldp x9, x10, [sp, #224]
    stp x9, x10, [sp, #160]
    ADDR x9, df_s_issue
    mov x10, #df_s_issue_len
    stp x9, x10, [sp, #176]
    add x0, sp, #144
    mov x1, #3
    add x2, sp, #240
    bl df_cat

.dwc_add_skip:
    ldr x9, [x20, #DF_SKIPPED]
    ldr x10, [x20, #DF_NSKIPPED]
    mov x11, #DS_SIZE
    madd x9, x10, x11, x9
    add x10, x10, #1
    str x10, [x20, #DF_NSKIPPED]
    ldr x11, [sp, #424]
    add x11, x11, x23, lsl #4
    ldp x12, x13, [x11]
    stp x12, x13, [x9, #DS_ID]
    ldp x12, x13, [sp, #240]
    stp x12, x13, [x9, #DS_REASON]
    b 18f

.dwc_add_plan:
    ldr x9, [x20, #DF_PLANNED]
    ldr x10, [x20, #DF_NPLANNED]
    mov x11, #DP_SIZE
    madd x27, x10, x11, x9          // DF_PLAN *pl
    add x10, x10, #1
    str x10, [x20, #DF_NPLANNED]
    ldr x11, [sp, #424]
    add x11, x11, x23, lsl #4
    ldp x12, x13, [x11]
    stp x12, x13, [x27, #DP_ID]
    ldp x12, x13, [sp, #224]
    stp x12, x13, [x27, #DP_PREV_STATUS]
    str x24, [x27, #DP_SET_IDX]
    str x26, [x27, #DP_WAS_DEFERRED]
    mov x0, x25
    mov x1, #I_TITLE
    add x2, x27, #DP_TITLE
    bl SYM(issue_text)
    cbnz x0, .dwc_not_mine

18: add x23, x23, #1
    b 11b

20: // 5. Validate planned[] (if empty -> clean no-op, no last-touched!)
    ldr x21, [x20, #DF_PLANNED]
    ldr x22, [x20, #DF_NPLANNED]
    cbnz x22, 21f
    str xzr, [x19, #WC_CHANGED]
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .dwc_ret

21: // 5a. Duplicate issue ID in planned[]
    mov x23, #0
22: cmp x23, x22
    b.hs 25f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    ldr x25, [x24, #DP_SET_IDX]
    mov x26, #0
23: cmp x26, x23
    b.hs 24f
    mov x9, #DP_SIZE
    madd x10, x26, x9, x21
    ldr x11, [x10, #DP_SET_IDX]
    cmp x11, x25
    b.ne 235f
    ADDR x9, df_e_dup_batch
    mov x10, #df_e_dup_batch_len
    stp x9, x10, [sp, #144]
    ldp x9, x10, [x24, #DP_ID]
    stp x9, x10, [sp, #160]
    add x0, sp, #144
    mov x1, #2
    add x2, sp, #224
    bl df_cat
    ADDR x0, df_f_issue_ids
    ldp x1, x2, [sp, #224]
    bl SYM(error_validation)
    b .dwc_ret
235:
    add x26, x26, #1
    b 23b
24: add x23, x23, #1
    b 22b

25: // 5b. Policy status/transition/gate/required-field checks + same-status comment check (before comment validation!)
    mov x0, x19
    mov x1, x20
    bl df_check_policy_batch
    cbnz x0, .dwc_ret

28: // 5c. Per-target comment validation + comment ID room + updated_at >= created_at
    ldr x0, [x19, #WC_SET]
    bl df_max_comment_id
    str x0, [sp, #400]              // max_cmt_id
    mov x27, #0                     // comments_added
    mov x23, #0
29: cmp x23, x22
    b.hs 34f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    ldr x9, [x20, #DF_HAS_CMT]
    cbz x9, 32f
    // Transition comment applies iff status actually changes:
    //   defer: !was_deferred; undefer: was_deferred
    ldr x9, [x20, #DF_IS_DEFER]
    ldr x10, [x24, #DP_WAS_DEFERRED]
    eor x9, x9, x10                 // 1 iff status transitions!
    cbz x9, 32f
    add x0, x19, #WC_CH_ACTOR
    add x1, x20, #DF_CMT_TRIM
    bl df_check_comment
    cbnz x0, .dwc_ret
    add x27, x27, #1
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 32f                     // DB mode checks autoincrement overflow in change_comment
    mov x9, #0x7fffffffffffffff
    ldr x10, [sp, #400]
    sub x9, x9, x10
    cmp x27, x9
    b.ls 32f
    ADDR x0, df_e_db_full
    mov x1, #df_e_db_full_len
    bl SYM(error_database)
    b .dwc_ret

32: // Check clock >= created_at
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    ldr x10, [x24, #DP_SET_IDX]
    mov x11, #ISSUE_SIZE
    madd x25, x10, x11, x9
    ldr x9, [x19, #WC_CH_NOW]       // now.sec
    ldr x10, [x25, #I_CREATED_SEC]
    cmp x9, x10
    b.gt 33f
    b.lt 325f
    ldr w9, [x19, #(WC_CH_NOW + 8)] // now.ns
    ldr w10, [x25, #I_CREATED_NS]
    cmp w9, w10
    b.hs 33f
325:
    ADDR x0, df_f_updated_at
    ADDR x1, df_e_upd_before
    mov x2, #df_e_upd_before_len
    bl SYM(error_validation)
    b .dwc_ret
33: add x23, x23, #1
    b 29b

34: // 5d. Out-of-range --until year (DATE_ERR_YEAR):
    // - In --no-db mode: emit CONFIG_ERROR immediately (no JSONL written).
    // - In DB mode: br writes the chrono string into SQLite `issues.defer_until` + `dirty_issues` + `events`,
    //   commits DB, and then fails reading back the row (no auto-flush, no last-touched). Support single-issue cleanly.
    ldr x9, [x20, #DF_UNTIL_OOR]
    cbz x9, 35f
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 345f
    mov x0, #DATE_ERR_YEAR
    ADDR x1, df_f_defer_until
    add x2, x20, #DF_UNTIL_DT
    bl SYM(date_emit_error)
    b .dwc_ret
345: cmp x22, #1
    b.ne .dwc_not_mine

35: // 6. Hydrate all before & after ISSUEs BEFORE any DB mutation
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #440]              // after_ptrs
    mov x28, x0

    // Prepare whole_now & whole_now_str for transition comments
    ldr x9, [x19, #WC_CH_NOW]
    str x9, [sp, #272]
    str xzr, [sp, #280]
    add x0, sp, #272
    add x1, sp, #288
    bl SYM(write_date_str)

    mov x23, #0
36: cmp x23, x22
    b.hs 42f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x25, x0                     // before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // after
    mov x0, x19
    ldr x1, [x24, #DP_SET_IDX]
    mov x2, x25
    bl df_load_full_issue
    cbnz x0, .dwc_not_mine
    mov x0, x25
    mov x1, x26
    bl df_copy_issue

    // Mutate status & defer_until on `after`
    ldr x9, [x20, #DF_IS_DEFER]
    cbz x9, 38f
    // defer: status = "deferred", defer_until = target (or clear)
    ADDR x9, df_lit_deferred
    mov x10, #8
    stp x9, x10, [x26, #I_STATUS]
    ldr x9, [x20, #DF_HAS_UNTIL]
    cbz x9, 37f
    ldr x10, [x20, #DF_UNTIL_OOR]
    cbnz x10, 365f
    add x0, x20, #DF_UNTIL_DT
    add x1, x26, #I_DEFER_UNTIL
    bl SYM(write_date_str)
    b 366f
365: add x0, x20, #DF_UNTIL_DT
    add x1, x26, #I_DEFER_UNTIL
    bl SYM(date_format_chrono)
366: ldr x9, [x20, #DF_UNTIL_DT]
    str x9, [x26, #I_DEFER_SEC]
    b 39f
37: stp xzr, xzr, [x26, #I_DEFER_UNTIL]
    mov x9, #0x8000000000000000     // INT64_MIN
    str x9, [x26, #I_DEFER_SEC]
    b 39f

38: // undefer: if was_deferred -> status = "open"; always clear defer_until
    ldr x9, [x24, #DP_WAS_DEFERRED]
    cbz x9, 385f
    ADDR x9, df_lit_open
    mov x10, #4
    stp x9, x10, [x26, #I_STATUS]
385:
    stp xzr, xzr, [x26, #I_DEFER_UNTIL]
    mov x9, #0x8000000000000000
    str x9, [x26, #I_DEFER_SEC]

39: // Clear I_RAW bits for I_STATUS (bit 7) and I_DEFER_UNTIL (bit 18), clear IB_TERMINAL, update updated_at
    ldr x9, [x26, #I_RAW]
    mov x10, #(1 << 7)
    orr x10, x10, #(1 << 18)
    bic x9, x9, x10
    str x9, [x26, #I_RAW]
    ldr w9, [x26, #I_BITS]
    tst w9, #IB_TERMINAL
    b.eq 391f
    str xzr, [x26, #I_BYPASS]       // reopened: what is known of its close goes
391:
    bic w9, w9, #IB_TERMINAL
    str w9, [x26, #I_BITS]
    mov x0, x26
    add x1, x19, #WC_CH_NOW
    bl df_set_updated_now

    str x25, [x24, #DP_BEFORE]
    str x26, [x24, #DP_AFTER]
    str x26, [x28, x23, lsl #3]
    add x23, x23, #1
    b 36b

42: // 7. Apply DB mutations (or --no-db comment appends)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 55f

    add x0, x20, #DF_LINE
    mov x1, #3
    add x2, sp, #448
    bl SYM(change_resolve_attr)
    add x0, sp, #448
    bl SYM(change_set_attribution)

    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #432]              // WISH *wish
    mov x9, #WHB_DEFER
    str x9, [x0, #WH_STATUS]

    mov x23, #0
43: cmp x23, x22
    b.hs 50f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    ldr x25, [x24, #DP_BEFORE]
    ldr x26, [x24, #DP_AFTER]
    ldr x27, [sp, #432]             // wish
    stp xzr, xzr, [x27, #WH_COMMENT]

    // Does a transition comment apply to this target?
    mov x28, #0
    ldr x9, [x20, #DF_HAS_CMT]
    cbz x9, 44f
    ldr x9, [x20, #DF_IS_DEFER]
    ldr x10, [x24, #DP_WAS_DEFERRED]
    eor x28, x9, x10
    cbz x28, 44f
    ldp x9, x10, [x20, #DF_CMT_TRIM]
    stp x9, x10, [x27, #WH_COMMENT]

44: str x27, [x19, #WC_CH_WISH]
    add x0, x19, #WC_CHANGE
    mov x1, x25
    mov x2, x26
    bl SYM(change_issue)
    cbnz x0, .dwc_not_mine

    cbz x28, 46f
    // Insert comment row via change_comment (skips duplicate 'commented' event because WH_COMMENT != 0!)
    add x9, sp, #304
    str xzr, [x9, #C_NUMBER]
    ldp x10, x11, [x26, #I_ID]
    stp x10, x11, [x9, #C_ISSUE_ID]
    ldp x10, x11, [x19, #WC_CH_ACTOR]
    stp x10, x11, [x9, #C_AUTHOR]
    ldp x10, x11, [x20, #DF_CMT_TRIM]
    stp x10, x11, [x9, #C_TEXT]
    ldp x10, x11, [sp, #288]
    stp x10, x11, [x9, #C_CREATED_AT]
    ldr x10, [sp, #272]
    str x10, [x9, #C_ORDER]
    str xzr, [x9, #(C_ORDER + 8)]
    add x0, x19, #WC_CHANGE
    mov x1, x26
    add x2, sp, #304
    add x3, sp, #400
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .dwc_full
    cbnz x0, .dwc_not_mine
    ldr x10, [sp, #400]
    str x10, [sp, #(304 + C_NUMBER)]
    mov x0, x26
    add x1, sp, #304
    bl df_append_comment

46: add x23, x23, #1
    b 43b
50: mov x0, #0
    bl SYM(change_set_attribution)
    str xzr, [x19, #WC_CH_WISH]
    b 60f

55: // --no-db mode: append transition comments where status transitions
    ldr x9, [x20, #DF_HAS_CMT]
    cbz x9, 60f
    mov x23, #0
56: cmp x23, x22
    b.hs 60f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    ldr x9, [x20, #DF_IS_DEFER]
    ldr x10, [x24, #DP_WAS_DEFERRED]
    eor x9, x9, x10
    cbz x9, 57f
    ldr x26, [x24, #DP_AFTER]
    ldr x10, [sp, #400]
    add x10, x10, #1
    str x10, [sp, #400]
    add x9, sp, #304
    str x10, [x9, #C_NUMBER]
    ldp x10, x11, [x26, #I_ID]
    stp x10, x11, [x9, #C_ISSUE_ID]
    ldp x10, x11, [x19, #WC_CH_ACTOR]
    stp x10, x11, [x9, #C_AUTHOR]
    ldp x10, x11, [x20, #DF_CMT_TRIM]
    stp x10, x11, [x9, #C_TEXT]
    ldp x10, x11, [sp, #288]
    stp x10, x11, [x9, #C_CREATED_AT]
    ldr x10, [sp, #272]
    str x10, [x9, #C_ORDER]
    str xzr, [x9, #(C_ORDER + 8)]
    mov x0, x26
    add x1, sp, #304
    bl df_append_comment
57: add x23, x23, #1
    b 56b

60: // Set WC_CHANGED, WC_NCHANGED, and WC_TOUCHED = last planned ID (or DB-only commit if DF_UNTIL_OOR)
    ldr x9, [sp, #440]
    str x9, [x19, #WC_CHANGED]
    str x22, [x19, #WC_NCHANGED]
    ldr x9, [x20, #DF_UNTIL_OOR]
    cbz x9, 61f
    mov x9, #1
    str x9, [x19, #WC_NO_FLUSH]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .dwc_ret
61: sub x9, x22, #1
    mov x10, #DP_SIZE
    madd x9, x9, x10, x21
    ldp x10, x11, [x9, #DP_ID]
    stp x10, x11, [x19, #WC_TOUCHED]
    mov x0, #0
    b .dwc_ret

.dwc_full:
    mov x0, #0
    bl SYM(change_set_attribution)
    str xzr, [x19, #WC_CH_WISH]
    ADDR x0, df_e_db_full
    mov x1, #df_e_db_full_len
    bl SYM(error_database)
    b .dwc_ret
.dwc_not_mine:
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, #NOT_MINE
.dwc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #528
    ret

// ============================================================================
// SECTION 3: Shared command driver & output rendering
// ============================================================================

// df_check_attr_opt(x0 = LINE *, w1 = opt_slot) -> x0 = 1 if present & non-blank, else 0.
.p2align 2
df_check_attr_opt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(line_value)
    cbz x0, 8f
    mov x19, x0
    bl df_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// df_check_attr_env(x0 = const char *name_eq) -> x0 = 1 if env set & non-blank, else 0.
.p2align 2
df_check_attr_env:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    bl df_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// df_run(x0 = is_defer [1 or 0]) -> exit status or NOT_MINE.
.p2align 2
df_run:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = DATE precheck tmp
    mov x19, x0                     // is_defer

    ADDR x0, df_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .dfr_not_mine

1:  mov x0, #DF_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // DF_CTX *ctx
    str x19, [x20, #DF_IS_DEFER]

    mov x9, #CMD_DEFER
    mov x10, #CMD_UNDEFER
    cmp x19, #0
    csel x0, x9, x10, ne
    add x1, x20, #DF_LINE
    bl SYM(line_command)
    cbnz x0, .dfr_not_mine

    // Extract --until (defer only)
    cbz x19, 2f
    add x0, x20, #DF_LINE
    mov w1, #OPT_UNTIL
    bl SYM(line_value)
    cbz x0, 2f
    mov x21, x0
    bl df_c_len
    stp x21, x0, [x20, #DF_UNTIL_RAW]
    mov x9, #1
    str x9, [x20, #DF_HAS_UNTIL]

2:  // Extract --transition-comment
    add x0, x20, #DF_LINE
    mov w1, #OPT_TRANSITION_COMMENT
    bl SYM(line_value)
    cbz x0, 3f
    mov x21, x0
    bl df_c_len
    stp x21, x0, [x20, #DF_CMT_RAW]
    mov x9, #1
    str x9, [x20, #DF_HAS_CMT]
    mov x0, x21
    ldr x1, [x20, #(DF_CMT_RAW + 8)]
    add x2, x20, #DF_CMT_TRIM
    bl df_trim_utf8

3:  // Output & DB flags
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    ubfx x10, x21, #0, #1           // F_JSON
    str x10, [x20, #DF_IS_JSON]
    mov x11, #0
    cbnz x10, 4f
    ubfx x11, x21, #2, #1           // F_QUIET (only if not JSON)
4:  str x11, [x20, #DF_IS_QUIET]

5:  // Pre-check --until date before locking so DATE_ERR_NO_ZONE / DB DATE_ERR_YEAR never touch locks
    cbz x19, 55f
    ldr x9, [x20, #DF_HAS_UNTIL]
    cbz x9, 55f
    ldp x0, x1, [x20, #DF_UNTIL_RAW]
    mov x2, #0                      // g_ctx clock
    mov x3, #0                      // auto-load TZ
    add x4, sp, #64
    bl SYM(date_parse_flexible)
    cmp x0, #DATE_ERR_NO_ZONE
    b.eq .dfr_not_mine

55: ADDR x0, df_own
    mov x1, x20
    bl SYM(setup_words)
    mov x0, x20
    bl df_open_setup
    cbnz x0, .dfr_not_mine

    // Detect rich TTY panel mode BEFORE taking locks or mutating files
    ldr x9, [x20, #DF_IS_JSON]
    ldr x10, [x20, #DF_IS_QUIET]
    orr x9, x9, x10
    cbnz x9, 6f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_TOON
    b.ne 6f
    bl SYM(rich_mode)
    tbnz x0, #63, .dfr_not_mine
    cbz x0, 6f
    bl SYM(rich_width)
    tbnz x0, #63, .dfr_not_mine
    mov x9, #1
    str x9, [x20, #DF_IS_RICH]

6:  add x0, x20, #DF_SETUP
    mov x1, #WRF_ARGS
    ADDR x2, df_write_cb
    mov x3, x20
    bl SYM(write_run)
    cbnz x0, .dfr_ret

    // If DB-mode DATE_ERR_YEAR updated the DB row, emit br's exact CONFIG_ERROR now (no auto-flush/last-touched)
    ldr x9, [x20, #DF_UNTIL_OOR]
    cbz x9, 65f
    ldr x9, [x20, #DF_NPLANNED]
    cbz x9, 65f
    mov x0, #DATE_ERR_YEAR
    ADDR x1, df_f_defer_until
    add x2, x20, #DF_UNTIL_DT
    bl SYM(date_emit_error)
    mov x21, x0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    mov x0, x21
    b .dfr_ret

65: // ---- Render output ----
    ldr x9, [x20, #DF_IS_QUIET]
    cbnz x9, .dfr_ok
    ldr x21, [x20, #DF_PLANNED]
    ldr x22, [x20, #DF_NPLANNED]

    ldr x9, [x20, #DF_IS_JSON]
    cbz x9, 40f

    // JSON output
    cbz x19, 10f
    DPUT df_j_def_open
    b 11f
10: DPUT df_j_undef_open
11: mov x23, #0
12: cmp x23, x22
    b.hs 20f
    cbz x23, 13f
    DPUT df_j_comma
13: mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    DPUT df_j_id
    ldp x0, x1, [x24, #DP_ID]
    bl SYM(out_quoted)
    DPUT df_j_title
    ldp x0, x1, [x24, #DP_TITLE]
    bl SYM(out_quoted)
    DPUT df_j_prev
    ldp x0, x1, [x24, #DP_PREV_STATUS]
    bl SYM(out_quoted)
    cbz x19, 15f
    DPUT df_j_st_def
    ldr x9, [x20, #DF_HAS_UNTIL]
    cbz x9, 17f
    DPUT df_j_until
    ldp x0, x1, [x20, #DF_UNTIL_PLUS]
    bl SYM(out_quoted)
    b 17f
15: DPUT df_j_status
    ldr x9, [x24, #DP_WAS_DEFERRED]
    cbz x9, 16f
    ADDR x0, df_lit_open
    mov x1, #4
    b 165f
16: ldp x0, x1, [x24, #DP_PREV_STATUS]
165:
    bl SYM(out_quoted)
17: DPUT df_j_rcu
    add x23, x23, #1
    b 12b

20: DPUT df_j_rbr
    ldr x21, [x20, #DF_SKIPPED]
    ldr x22, [x20, #DF_NSKIPPED]
    cbz x22, 25f
    DPUT df_j_skip_open
    mov x23, #0
21: cmp x23, x22
    b.hs 24f
    cbz x23, 22f
    DPUT df_j_comma
22: mov x9, #DS_SIZE
    madd x24, x23, x9, x21
    DPUT df_j_id
    ldp x0, x1, [x24, #DS_ID]
    bl SYM(out_quoted)
    DPUT df_j_reason
    ldp x0, x1, [x24, #DS_REASON]
    bl SYM(out_quoted)
    DPUT df_j_rcu
    add x23, x23, #1
    b 21b
24: DPUT df_j_rbr
25: ldp x0, x1, [x20, #DF_WARNS]
    bl SYM(capacity_json)
    DPUT df_j_end
    b .dfr_ok

40: // Plain text or Rich TTY panel output
    ldr x9, [x20, #DF_IS_RICH]
    cbnz x9, 60f
    mov x23, #0
41: cmp x23, x22
    b.hs 50f
    mov x9, #DP_SIZE
    madd x24, x23, x9, x21
    cbz x19, 44f
    DPUT df_t_deferred
    ldp x0, x1, [x24, #DP_ID]
    bl SYM(out_bytes)
    DPUT df_t_colsp
    ldp x0, x1, [x24, #DP_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x20, #DF_HAS_UNTIL]
    cbnz x9, 42f
    DPUT df_t_indef
    b 47f
42: DPUT df_t_until1
    ldp x0, x1, [x20, #DF_UNTIL_PLUS]
    bl SYM(out_bytes)
    DPUT df_t_until2
    b 47f
44: DPUT df_t_undeferred
    ldp x0, x1, [x24, #DP_ID]
    bl SYM(out_bytes)
    DPUT df_t_colsp
    ldp x0, x1, [x24, #DP_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    DPUT df_t_now1
    ldr x9, [x24, #DP_WAS_DEFERRED]
    cbz x9, 45f
    ADDR x0, df_lit_open
    mov x1, #4
    b 46f
45: ldp x0, x1, [x24, #DP_PREV_STATUS]
46: bl SYM(out_bytes)
    DPUT df_t_until2
47: add x23, x23, #1
    b 41b

50: ldr x21, [x20, #DF_SKIPPED]
    ldr x22, [x20, #DF_NSKIPPED]
    mov x23, #0
51: cmp x23, x22
    b.hs 70f
    mov x9, #DS_SIZE
    madd x24, x23, x9, x21
    DPUT df_t_skipped
    ldp x0, x1, [x24, #DS_ID]
    bl SYM(out_bytes)
    DPUT df_t_colsp
    ldp x0, x1, [x24, #DS_REASON]
    bl SYM(out_bytes)
    DPUT df_t_nl
    add x23, x23, #1
    b 51b

60: // Rich TTY panel output (defer.rs render_defer_rich / render_undefer_rich, border = ST_NONE)
    mov x0, x20
    bl df_emit_rich
70: ldp x0, x1, [x20, #DF_WARNS]
    ldr x2, [x20, #DF_IS_RICH]
    bl SYM(capacity_say)
    b .dfr_ok

.dfr_ok:
    mov x0, #0
    b .dfr_ret
.dfr_not_mine:
    mov x0, #NOT_MINE
.dfr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t cmd_defer(void)
FN(cmd_defer)
    mov x0, #1
    b df_run
END(cmd_defer)

// int64_t cmd_undefer(void)
FN(cmd_undefer)
    mov x0, #0
    b df_run
END(cmd_undefer)

// df_clean_str(x0 = p, x1 = n, x2 = STR *out): sanitizes text via out_clean into arena.
.p2align 2
df_clean_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    add x0, x22, #1
    bl SYM(arena_alloc)
    ldr x9, [x20, #CTX_OUT_PTR]
    add x9, x9, x21
    mov x10, #0
1:  cmp x10, x22
    b.hs 2f
    ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    add x10, x10, #1
    b 1b
2:  strb wzr, [x0, x22]
    str x21, [x20, #CTX_OUT_LEN]
    stp x0, x22, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// df_emit_rich(x0 = DF_CTX *ctx): renders Defer Results / Issue Deferred / Undefer Results / Issue Undeferred panel.
.p2align 2
df_emit_rich:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR cleaned
    mov x19, x0                     // ctx
    ldr x20, [x19, #DF_IS_DEFER]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0                     // body TXT *

    ldr x22, [x19, #DF_NPLANNED]
    ldr x23, [x19, #DF_NSKIPPED]
    orr x9, x22, x23
    cbnz x9, 10f
    mov x0, x21
    mov x1, #PC_PLAIN
    cbz x20, 1f
    ADDR x2, df_p_no_def
    mov x3, #df_p_no_def_len
    b 2f
1:  ADDR x2, df_p_no_undef
    mov x3, #df_p_no_undef_len
2:  bl SYM(txt_add)
    b 50f

10: // Loop planned items
    ldr x24, [x19, #DF_PLANNED]
    mov x25, #0
11: cmp x25, x22
    b.hs 30f
    mov x9, #DP_SIZE
    madd x26, x25, x9, x24
    cbz x20, 20f
    // Deferred item
    mov x0, x21
    mov x1, #ST_WARNING
    ADDR x2, df_p_icon_def
    mov x3, #df_p_icon_def_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_WARNING
    ADDR x2, df_p_word_def
    mov x3, #df_p_word_def_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_BOLD
    ldp x2, x3, [x26, #DP_ID]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_colsp
    mov x3, #df_t_colsp_len
    bl SYM(txt_add)
    ldp x0, x1, [x26, #DP_TITLE]
    add x2, sp, #80
    bl df_clean_str
    mov x0, x21
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_l_status
    mov x3, #df_p_l_status_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_SUCCESS
    ldp x2, x3, [x26, #DP_PREV_STATUS]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_p_arrow
    mov x3, #df_p_arrow_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_WARNING
    ADDR x2, df_lit_deferred
    mov x3, #8
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_l_until
    mov x3, #df_p_l_until_len
    bl SYM(txt_add)
    ldr x9, [x19, #DF_HAS_UNTIL]
    cbz x9, 12f
    mov x0, x21
    mov x1, #ST_ACCENT
    ldp x2, x3, [x19, #DF_UNTIL_PLUS]
    bl SYM(txt_add)
    b 13f
12: mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_indef_w
    mov x3, #df_p_indef_w_len
    bl SYM(txt_add)
13: mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
    b 29f

20: // Undeferred item
    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, df_p_icon_undef
    mov x3, #df_p_icon_undef_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, df_p_word_undef
    mov x3, #df_p_word_undef_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_BOLD
    ldp x2, x3, [x26, #DP_ID]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_colsp
    mov x3, #df_t_colsp_len
    bl SYM(txt_add)
    ldp x0, x1, [x26, #DP_TITLE]
    add x2, sp, #80
    bl df_clean_str
    mov x0, x21
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_l_status
    mov x3, #df_p_l_status_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_WARNING
    ldp x2, x3, [x26, #DP_PREV_STATUS]
    bl SYM(txt_add)
    ldr x9, [x26, #DP_WAS_DEFERRED]
    cbnz x9, 21f
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_unchanged
    mov x3, #df_p_unchanged_len
    bl SYM(txt_add)
    b 22f
21: mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_p_arrow
    mov x3, #df_p_arrow_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, df_lit_open
    mov x3, #4
    bl SYM(txt_add)
22: mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
29: add x25, x25, #1
    b 11b

30: // Loop skipped items
    ldr x24, [x19, #DF_SKIPPED]
    mov x25, #0
31: cmp x25, x23
    b.hs 50f
    mov x9, #DS_SIZE
    madd x26, x25, x9, x24
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_icon_skip
    mov x3, #df_p_icon_skip_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, df_p_word_skip
    mov x3, #df_p_word_skip_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_BOLD
    ldp x2, x3, [x26, #DS_ID]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_colsp
    mov x3, #df_t_colsp_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ldp x2, x3, [x26, #DS_REASON]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, df_t_nl
    mov x3, #1
    bl SYM(txt_add)
    add x25, x25, #1
    b 31b

50: // Pick title
    cmp x22, #1
    b.ne 52f
    cbnz x23, 52f
    cbz x20, 51f
    ADDR x1, df_p_def_1
    mov x2, #df_p_def_1_len
    b 54f
51: ADDR x1, df_p_undef_1
    mov x2, #df_p_undef_1_len
    b 54f
52: cbz x20, 53f
    ADDR x1, df_p_def_n
    mov x2, #df_p_def_n_len
    b 54f
53: ADDR x1, df_p_undef_n
    mov x2, #df_p_undef_n_len
54: mov x0, #ST_BOLD
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x21
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

NOTE_STACK
