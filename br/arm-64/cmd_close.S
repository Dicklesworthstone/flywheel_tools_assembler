// cmd_close.S (arm64): `br close` and `br reopen` (SPEC.md S16, S19; Close.antt, Reopen.antt; fta-fyk.5.2).
// Uses write_run / write_actor / write_is_blank / write_date_str (write.S),
// change_issue / change_comment (tables.S), id_resolve / id_emit_error / id_is_wisp (ids.S),
// errors.S, line.S, setup.S, store.S, jsonv.S, order.S, toon.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "hold.h"
#include "panel.h"
#include "capacity.h"
#include "closeq.h"

#define CL_MOST_TEXT     10485760

// WRITE_CTX offsets (matching write.S)
#define WC_SET           0       // SET *
#define WC_CHANGE        8       // CHANGE (64 bytes)
#define WC_CH_PAGER      8
#define WC_CH_DB         16
#define WC_CH_SETUP      24
#define WC_CH_ACTOR      32
#define WC_CH_NOW        48
#define WC_CH_WISH       64
#define WC_IS_NO_DB      72      // u64
#define WC_HAS_WISP      80      // u64
#define WC_CHANGED       88      // const ISSUE **
#define WC_NCHANGED      96      // u64
#define WC_TOUCHED       104     // STR (16)
#define WC_NO_FLUSH      120     // u64

// WISH struct offsets (matching api.h & tables.S)
#define WH_IN            0
#define WH_OUT           16
#define WH_SET           32
#define WH_SETS          48
#define WH_TITLE         56
#define WH_WRITTEN       64
#define WH_COMMENT       72      // STR (16)
#define WH_STATUS        88      // tables.S: WHB_*
#define WHB_DEFER        4
#define WHB_CLOSED       8
#define WHB_DELETED      16
#define WH_SIZE          96

// ID_RES struct offsets (matching ids.S)
#define IDR_ID           0
#define IDR_INDEX        16
#define IDR_MATCHES      24
#define IDR_NMATCHES     32
#define IDR_FLAGS        40
#define IDR_SIZE         48

// JSONV constants (matching api.h & jsonv.S)
#define CL_JV_STR        5
#define CL_JV_ARRAY      6
#define CL_JV_SIZE       24
#define CL_JERR_SIZE     32

// CL_SKIP (32 bytes, shift 5): one skipped issue (id, reason)
#define CS_ID            0       // STR (16)
#define CS_WHY           16      // STR (16)
#define CS_SIZE          32

// CL_CAND (64 bytes, shift 6): one Phase-1 close candidate
#define CC_ID            0       // STR (16)
#define CC_SET_IDX       16      // u64
#define CC_INT_PTR       24      // STR *
#define CC_INT_CNT       32      // u64
#define CC_EXT_PTR       40      // STR *
#define CC_EXT_CNT       48      // u64
#define CC_CLOSABLE      56      // u64 (0 or 1)
#define CC_SIZE          64

// CL_CTX flags (stored in CCX_FLAGS)
#define CLF_IS_REOPEN    (1 << 0)
#define CLF_IS_JSON      (1 << 1)
#define CLF_IS_TOON      (1 << 2)
#define CLF_IS_QUIET     (1 << 3)
#define CLF_IS_NO_DB     (1 << 4)
#define CLF_FORCE        (1 << 5)
#define CLF_NEXT         (1 << 6)
#define CLF_HAS_REASON   (1 << 7)
#define CLF_HAS_SESSION  (1 << 8)
#define CLF_HAS_TCMT     (1 << 9)
#define CLF_BYPASS       (1 << 10)
#define CLF_BYPASS_RSN   (1 << 11)   // non-blank --bypass-reason
#define CLF_IS_RICH      (1 << 12)   // rich TTY output mode

#define CLB_IS_REOPEN    0
#define CLB_IS_JSON      1
#define CLB_IS_TOON      2
#define CLB_IS_QUIET     3
#define CLB_IS_NO_DB     4
#define CLB_FORCE        5
#define CLB_NEXT         6
#define CLB_HAS_REASON   7
#define CLB_HAS_SESSION  8
#define CLB_HAS_TCMT     9
#define CLB_BYPASS       10
#define CLB_BYPASS_RSN   11
#define CLB_IS_RICH      12

// CL_CTX (allocated in arena; keep fields < 504 bytes for ldp/stp immediates)
#define CCX_FLAGS        0       // u64 (CLF_*)
#define CCX_LINE         8       // LINE * (32B in arena)
#define CCX_SETUP        16      // SETUP * (128B in arena)
#define CCX_RAW_IDS      24      // STR *
#define CCX_NRAW_IDS     32      // u64
#define CCX_REASON       40      // STR (raw --reason; default "done" for close)
#define CCX_SESSION      56      // STR (--session)
#define CCX_TCMT_RAW     72      // STR (raw --transition-comment)
#define CCX_TCMT_TRIM    88      // STR (trimmed comment text: tcmt or "Reopened: <r>")
#define CCX_ACTOR        104     // STR
#define CCX_NOW          120     // DATE (16)
#define CCX_NOW_STR      136     // STR (Z suffix, for JSONL/DB)
#define CCX_NOW_PLUS     152     // STR (+00:00 suffix, for close JSON output)
#define CCX_WHOLE_NOW    168     // STR (whole second Z, for comment created_at)
#define CCX_PRE_ERR_F    184     // const char * (Step 0 validation field, or 0)
#define CCX_PRE_ERR_M    192     // STR (Step 0 validation message)
#define CCX_DONE_ISS     208     // const ISSUE ** (closed or reopened issues for Step 5 output)
#define CCX_NDONE        216     // u64
#define CCX_SKIPS        224     // CL_SKIP *
#define CCX_NSKIPS       232     // u64
#define CCX_FREED_ISS    240     // const ISSUE ** (unblocked issues for --suggest-next)
#define CCX_NFREED       248     // u64
#define CCX_EXIT_STATUS  256     // u64 (0 or 3)
#define CCX_USE_CACHE    264     // u64 (1 if blocked_issues_cache was used)
#define CCX_WAITS        272     // WAIT *
#define CCX_NWAITS       280     // u64
#define CCX_NEXT_CMT_ID  288     // u64 (for --no-db)
#define CCX_POLICY       304     // POLICY *
#define CCX_BYPASS_RAW   312     // STR (raw --bypass-reason)
#define CCX_BYPASS_TRIM  328     // STR (trimmed --bypass-reason)
#define CCX_CAND_GATES   344     // { STR *ptr; u64 cnt; } * (16B per cand)
#define CCX_BYP_TEXT     368     // STR: the warnings about a bypass on a terminal, which stand before the answer
#define CCX_BYP_SAID     384     // u64: 1 if they were made
#define CCX_WARNS        392     // the soft limits of workflow.capacity that were reached
#define CCX_NWARNS       400     // u64
#define CCX_ELSEWHERE       416     // u64: its ids lead to another tracker (elsewhere.S). What br says before it looks there comes first
#define CCX_SIZE         432

// POLICY_MOVE_CTX (192B), POLICY_CLOSE_CTX (72B), POLICY_CAP_* (matching api.h)
#define PMC_ID           0
#define PMC_FROM         16
#define PMC_TO           32
#define PMC_TYPE         48
#define PMC_ACCEPT       64
#define PMC_PREREQ       80
#define PMC_DESC         96
#define PMC_DESIGN       112
#define PMC_NOTES        128
#define PMC_LABELS       144
#define PMC_NLABELS      152
#define PMC_PRIORITY     160
#define PMC_COMMENT      168
#define PMC_HAS_CMT      184
#define PMC_SIZE         192

#define PLC_MOVE         0
#define PLC_REASON       8
#define PLC_ACTOR        24
#define PLC_IP_ACTOR     40
#define PLC_DEF_DEPS     56
#define PLC_NDEF_DEPS    64
#define PLC_SIZE         72

#define PCI_HAS_ACTING   56
#define PCI_SIZE         88

#define PMF_CHECK_GRAPH         1
#define PMF_HAS_DB_GATE_HISTORY 2
#define PMF_CHECK_SAME_COMMENT  4

RODATA
cl_env_rust_log:    .asciz "RUST_LOG="
cl_env_no_color:    .asciz "NO_COLOR="
cl_env_term:        .asciz "TERM="
cl_env_agent:       .asciz "BR_AGENT_NAME="
cl_env_harness:     .asciz "BR_HARNESS="
cl_env_model:       .asciz "BR_MODEL="
cl_env_session:     .asciz "BR_SESSION="
cl_lit_dumb:        .asciz "dumb"

cl_f_bypass_rsn:    .asciz "bypass-reason"
cl_f_bypass_pol:    .asciz "bypass-policy"
cl_f_suggest:       .asciz "suggest-next"
cl_f_ids:           .asciz "ids"
cl_f_issue_ids:     .asciz "issue_ids"
cl_f_content:       .asciz "content"
cl_f_author:        .asciz "author"
cl_f_updated_at:    .asciz "updated_at"
cl_ec_val_failed:   .asciz "VALIDATION_FAILED"

cl_s_open:          .ascii "open"
cl_s_in_progress:   .ascii "in_progress"
cl_s_closed:        .ascii "closed"
cl_s_tombstone:     .ascii "tombstone"
cl_s_done:          .ascii "done"
cl_s_epic:          .ascii "epic"
cl_s_par_blocked:   .ascii "parent-blocked"
cl_s_col_par_blk:   .ascii ":parent-blocked"
cl_s_external:      .ascii "external:"
cl_s_cmd_close:     .ascii "close"
cl_s_cmd_reopen:    .ascii "reopen"
cl_s_reopened_pfx:  .ascii "Reopened: "
cl_s_table:         .ascii "table"
cl_s_ghist:         .ascii "gate_result_history"
cl_s_cap_ex:        .ascii "capacity_exemptions"
cl_s_status_chg:    .ascii "status_changed"
cl_s_deferred:      .ascii "deferred"
cl_s_blocks:        .ascii "blocks"
cl_s_task:          .ascii "task"

TEXT_LIT cl_e_byp_need_r,   "--bypass-policy requires --bypass-reason \"<text>\""
TEXT_LIT cl_e_byp_need_p,   "--bypass-reason was set without --bypass-policy"
TEXT_LIT cl_e_byp_dis,      ".beads/policy.yaml has allow_bypass: false; --bypass-policy is disabled"
TEXT_LIT cl_e_next_one,     "--suggest-next only works with a single issue ID"
TEXT_LIT cl_e_no_ids,       "no issue IDs provided and no last-touched issue"
TEXT_LIT cl_e_noid_j1,      "refusing id-less `br "
TEXT_LIT cl_e_noid_j2,      "` in --json/robot mode: automation must name its target; pass the issue id explicitly (the last-touched issue is "
TEXT_LIT cl_e_noid_j3,      ")"
TEXT_LIT cl_e_noid_a1,      "refusing id-less `br "
TEXT_LIT cl_e_noid_a2,      "`: the last-touched issue "
TEXT_LIT cl_e_noid_a3,      " was touched by actor '"
TEXT_LIT cl_e_noid_a4,      "', not by you ('"
TEXT_LIT cl_e_noid_a5,      "'); pass the issue id explicitly"
TEXT_LIT cl_e_dup_batch,    "duplicate issue ID in atomic update batch: "
TEXT_LIT cl_e_v_empty,      "cannot be empty"
TEXT_LIT cl_e_v_nul,        "cannot contain NUL bytes"
TEXT_LIT cl_e_v_200,        "exceeds 200 characters"
TEXT_LIT cl_e_v_10m,        "exceeds maximum size of 10MB"
TEXT_LIT cl_e_v_upd_bef,    "cannot be before created_at"
TEXT_LIT cl_e_db_full,      "database is full"
TEXT_LIT cl_e_cls_bef_msg,  "Validation errors: [ValidationError { field: \"updated_at\", message: \"cannot be before created_at\" }, ValidationError { field: \"closed_at\", message: \"cannot be before created_at\" }]"
TEXT_LIT cl_e_cls_bef_ctx,  "{\"errors\":[{\"field\":\"updated_at\",\"message\":\"cannot be before created_at\"},{\"field\":\"closed_at\",\"message\":\"cannot be before created_at\"}]}"
TEXT_LIT cl_e_ve_open,      "Validation errors: ["
TEXT_LIT cl_e_ve_sep,       ", "
TEXT_LIT cl_e_ve_item1,     "ValidationError { field: "
TEXT_LIT cl_e_ve_item2,     ", message: "
TEXT_LIT cl_e_ve_item3,     " }"
TEXT_LIT cl_e_ve_close,     "]"
TEXT_LIT cl_e_ve_ctx1,      "{\"errors\":["
TEXT_LIT cl_e_ve_ctx2,      "{\"field\":"
TEXT_LIT cl_e_ve_ctx3,      ",\"message\":"
TEXT_LIT cl_e_ve_ctx4,      "}"
TEXT_LIT cl_e_ve_ctx5,      "]}"

TEXT_LIT cl_sk_already,     "already "
TEXT_LIT cl_sk_tomb,        "cannot reopen tombstone issue"
TEXT_LIT cl_sk_epic,        "epic"
TEXT_LIT cl_sk_parent,      "parent issue"
TEXT_LIT cl_sk_has,         " has "
TEXT_LIT cl_sk_slash,       "/"
TEXT_LIT cl_sk_open_ch,     " open children (use --force to close anyway)"
TEXT_LIT cl_sk_dot1,        " open dot-notation child issue(s): "
TEXT_LIT cl_sk_dot2,        " (use --force to close anyway)"
TEXT_LIT cl_sk_more_c,      ", +"
TEXT_LIT cl_sk_more_s,      "; +"
TEXT_LIT cl_sk_more_end,    " more"
TEXT_LIT cl_sk_blk_none,    "blocked by dependencies \xe2\x80\x94 close the open blocker(s) first, or use --force to close anyway"
TEXT_LIT cl_sk_blk_p1,      "blocked by: "
TEXT_LIT cl_sk_blk_p2,      " \xe2\x80\x94 close the open blocker(s) first, or use --force to close anyway"
TEXT_LIT cl_sk_all1,        "all "
TEXT_LIT cl_sk_all2,        " issue(s) skipped \xe2\x80\x94 "
TEXT_LIT cl_sk_semi,        "; "
TEXT_LIT cl_sk_colsp,       ": "
TEXT_LIT cl_sk_commasp,     ", "
TEXT_LIT cl_warn_skip,      "Warning: Skipped "
TEXT_LIT cl_b_warning,      "Warning: "
TEXT_LIT cl_b_closing,      "Closing "
TEXT_LIT cl_b_despite,      " despite policy violation(s) (--bypass-policy): "
TEXT_LIT cl_b_fired,        " gates fired:"
TEXT_LIT cl_b_item,         "\n- "

TEXT_LIT cl_j_lbr,          "["
TEXT_LIT cl_j_rbr,          "]"
TEXT_LIT cl_j_rbr_nl,       "]\n"
TEXT_LIT cl_j_comma,        ","
TEXT_LIT cl_j_id,           "{\"id\":"
TEXT_LIT cl_j_title,        ",\"title\":"
TEXT_LIT cl_j_st_closed,    ",\"status\":\"closed\",\"closed_at\":"
TEXT_LIT cl_j_cr,           ",\"close_reason\":"
TEXT_LIT cl_j_st_open,      ",\"status\":\"open\"}"
TEXT_LIT cl_j_prio,         ",\"priority\":"
TEXT_LIT cl_j_reason,       ",\"reason\":"
TEXT_LIT cl_j_rbrace,       "}"
TEXT_LIT cl_j_closed_obj,   "{\"closed\":["
TEXT_LIT cl_j_unblk_mid,    "],\"unblocked\":["
TEXT_LIT cl_j_skip_mid,     "],\"skipped\":["
TEXT_LIT cl_j_obj_end,      "]}\n"
TEXT_LIT cl_j_brace_nl,     "}\n"
TEXT_LIT cl_j_unblk_empty,  "],\"unblocked\":[]}\n"
TEXT_LIT cl_j_reopen_obj,   "{\"reopened\":["
TEXT_LIT cl_t_closed,       "\xe2\x9c\x93 Closed "
TEXT_LIT cl_t_reopened,     "\xe2\x9c\x93 Reopened "
TEXT_LIT cl_t_skipped,      "\xe2\x8a\x98 Skipped "
TEXT_LIT cl_t_lparen,       " ("
TEXT_LIT cl_t_rparen_nl,    ")\n"
TEXT_LIT cl_t_nl,           "\n"
TEXT_LIT cl_t_unblk1,       "\nUnblocked "
TEXT_LIT cl_t_unblk2,       " issue(s):\n"
TEXT_LIT cl_t_indent2,      "  "
TEXT_LIT cl_t_closed_body,  "Closed "
TEXT_LIT cl_t_unblk1_rich,  "Unblocked "
TEXT_LIT cl_r_warn_icon,    "\xe2\x9a\xa0"
TEXT_LIT cl_r_space,        " "
TEXT_LIT cl_r_skip_pfx,     "Skipped "
TEXT_LIT cl_r_chk,          "\xe2\x9c\x93 "
TEXT_LIT cl_r_reopened,     "Reopened "
TEXT_LIT cl_r_rparen,       ")"
TEXT_LIT cl_r_status_lbl,   "  Status: "
TEXT_LIT cl_r_arrow,        " \xe2\x86\x92 "
TEXT_LIT cl_r_skip_icon,    "\xe2\x8a\x98 "
TEXT_LIT cl_r_none,         "No issues to reopen.\n"
TEXT_LIT cl_r_title_one,    "Issue Reopened"
TEXT_LIT cl_r_title_many,   "Reopen Results"
TEXT_LIT cl_lit_plus00,     "+00:00"

TEXT

// ============================================================================
// Small leaf & utility helpers
// ============================================================================

.macro CPUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

// cl_c_len(x0 = const char *) -> x0 = length. Leaf.
.p2align 2
cl_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// cl_str_eq(x0 = a.p, x1 = a.n, x2 = b.p, x3 = b.n) -> x0 (1 equal, 0 not). Leaf.
.p2align 2
cl_str_eq:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
1:  ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    cmp w4, w5
    b.ne 9f
    subs x1, x1, #1
    b.ne 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cl_cstr_eq_ci(x0 = cstr, x1 = lower_cstr) -> x0 (1 if ASCII case-insensitive equal). Leaf.
.p2align 2
cl_cstr_eq_ci:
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

// cl_memcpy(x0 = dst, x1 = src, x2 = n). Leaf.
.p2align 2
cl_memcpy:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// cl_has_nul(x0 = p, x1 = n) -> x0 (1 if any 0 byte). Leaf.
.p2align 2
cl_has_nul:
    cbz x1, 9f
1:  ldrb w2, [x0], #1
    cbz w2, 8f
    subs x1, x1, #1
    b.ne 1b
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// cl_utf8_chars(x0 = p, x1 = n) -> x0 = count of UTF-8 scalar values. Leaf.
.p2align 2
cl_utf8_chars:
    mov x2, #0
    cbz x1, 2f
1:  ldrb w3, [x0], #1
    and w3, w3, #0xc0
    cmp w3, #0x80
    cinc x2, x2, ne
    subs x1, x1, #1
    b.ne 1b
2:  mov x0, x2
    ret

// cl_is_terminal(x0 = p, x1 = n) -> x0 (1 if "closed" or "tombstone", else 0). Leaf.
.p2align 2
cl_is_terminal:
    cmp x1, #6
    b.eq 1f
    cmp x1, #9
    b.ne 9f
    ADDR x2, cl_s_tombstone
    mov x3, #9
    b cl_str_eq
1:  ADDR x2, cl_s_closed
    mov x3, #6
    b cl_str_eq
9:  mov x0, #0
    ret

// cl_is_closed(x0 = p, x1 = n) -> x0 (1 if "closed"). Leaf.
.p2align 2
cl_is_closed:
    ADDR x2, cl_s_closed
    mov x3, #6
    b cl_str_eq

// cl_is_tombstone(x0 = p, x1 = n) -> x0 (1 if "tombstone"). Leaf.
.p2align 2
cl_is_tombstone:
    ADDR x2, cl_s_tombstone
    mov x3, #9
    b cl_str_eq

// cl_is_active(x0 = p, x1 = n) -> x0 (1 if "open" or "in_progress"). Leaf.
.p2align 2
cl_is_active:
    cmp x1, #4
    b.eq 1f
    cmp x1, #11
    b.ne 9f
    ADDR x2, cl_s_in_progress
    mov x3, #11
    b cl_str_eq
1:  ADDR x2, cl_s_open
    mov x3, #4
    b cl_str_eq
9:  mov x0, #0
    ret

// cl_is_epic(x0 = const ISSUE *) -> x0 (1 if I_TYPE == "epic"). Leaf.
.p2align 2
cl_is_epic:
    ldp x0, x1, [x0, #I_TYPE]
    ADDR x2, cl_s_epic
    mov x3, #4
    b cl_str_eq

// cl_holds(x0 = const ISSUE *) -> x0 (1 if !is_terminal && !is_template). Leaf.
.p2align 2
cl_holds:
    ldr w9, [x0, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 9f
    ldp x0, x1, [x0, #I_STATUS]
    mov x15, x30
    bl cl_is_terminal
    mov x30, x15
    eor x0, x0, #1
    ret
9:  mov x0, #0
    ret

// cl_is_external_exact(x0 = p, x1 = n) -> x0 (1 if starts with exact "external:"). Leaf.
.p2align 2
cl_is_external_exact:
    cmp x1, #9
    b.lo 9f
    ADDR x2, cl_s_external
    mov x3, #9
    mov x1, #9
    b cl_str_eq
9:  mov x0, #0
    ret

// cl_is_dotted_child(x0 = parent.p, x1 = parent.n, x2 = id.p, x3 = id.n) -> x0 (1 if id == parent + "." + no-dots). Leaf.
.p2align 2
cl_is_dotted_child:
    add x4, x1, #2                  // must have at least parent + '.' + 1 char? Wait: Close.antt allows "parent." too (no dots after '.')!
    // Check Close.antt: is_dotted_child [] (byte :: rest) = eqb byte 46 && no (contains [46] rest) -> id.n >= parent.n + 1!
    add x4, x1, #1
    cmp x3, x4
    b.lo 9f
    mov x5, #0
1:  cmp x5, x1
    b.hs 2f
    ldrb w6, [x0, x5]
    ldrb w7, [x2, x5]
    cmp w6, w7
    b.eq 11f
    eor w8, w6, w7                  // br asks with LIKE: great and small letters are the same
    cmp w8, #32
    b.ne 9f
    orr w8, w6, #32
    sub w8, w8, #'a'
    cmp w8, #26
    b.hs 9f
11: add x5, x5, #1
    b 1b
2:  ldrb w6, [x2, x1]
    cmp w6, #'.'
    b.ne 9f
    add x5, x1, #1
3:  cmp x5, x3
    b.hs 8f
    ldrb w6, [x2, x5]
    cmp w6, #'.'
    b.eq 9f
    add x5, x5, #1
    b 3b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cl_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading/trailing Unicode White_Space.
.p2align 2
cl_trim_utf8:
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

// cl_cat(x0 = const STR *parts, x1 = count, x2 = STR *out): concatenates STRs into NUL-terminated arena buffer.
.p2align 2
cl_cat:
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
    mov x21, x0
    mov x9, #0
3:  cmp x9, x20
    b.hs 4f
    add x10, x19, x9, lsl #4
    ldp x1, x2, [x10]
    mov x0, x21
    add x21, x21, x2
    mov x11, x9
    bl cl_memcpy
    mov x9, x11
    add x9, x9, #1
    b 3b
4:  strb wzr, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_u64_str(x0 = uint64_t val, x1 = STR *out): formats u64 into arena buffer.
.p2align 2
cl_u64_str:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = digit scratch
    mov x19, x0
    mov x20, x1
    add x9, sp, #80
    mov x10, #10
    cbnz x19, 1f
    mov w11, #'0'
    sub x9, x9, #1
    strb w11, [x9]
    b 2f
1:  cbz x19, 2f
    udiv x12, x19, x10
    msub x11, x12, x10, x19
    add w11, w11, #'0'
    sub x9, x9, #1
    strb w11, [x9]
    mov x19, x12
    b 1b
2:  add x10, sp, #80
    sub x19, x10, x9                // len
    mov x21, x9                     // start ptr in digit scratch
    add x0, x19, #1
    bl SYM(arena_alloc)
    mov x1, x21
    mov x2, x19
    str x0, [x20]
    str x19, [x20, #8]
    bl cl_memcpy
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cl_date_plus_str(x0 = const STR *z_str, x1 = STR *out): replaces trailing 'Z' with "+00:00" in arena.
.p2align 2
cl_date_plus_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0]              // p, n
    mov x21, x1                     // out
    cbz x20, 1f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'Z'
    b.ne 1f
    mov x20, x9                     // strip 'Z'
1:  add x0, x20, #7                 // + "+00:00" + NUL
    bl SYM(arena_alloc)
    add x9, x20, #6
    stp x0, x9, [x21]
    mov x21, x0
    mov x1, x19
    mov x2, x20
    bl cl_memcpy
    add x0, x21, x20
    ADDR x1, cl_lit_plus00
    mov x2, #6
    bl cl_memcpy
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cl_copy_issue(x0 = ISSUE *dst, x1 = const ISSUE *src): copies ISSUE_SIZE (640B). Leaf.
.p2align 2
cl_copy_issue:
    mov x2, #0
1:  add x3, x1, x2
    ldp q0, q1, [x3]
    add x4, x0, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// cl_append_comment(x0 = ISSUE *iss, x1 = const COMMENT *cmt): appends 1 COMMENT to iss->I_COMMENTS in arena.
.p2align 2
cl_append_comment:
    stp x29, x30, [sp, #-48]!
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
    ldr x1, [x19, #I_COMMENTS]
    mov x9, #COMMENT_SIZE
    mul x2, x21, x9
    str x0, [x19, #I_COMMENTS]
    str w22, [x19, #I_NCOMMENTS]
    mov x21, x0                     // new arr
    mov x22, x2                     // old bytes
    bl cl_memcpy
    add x0, x21, x22
    mov x1, x20
    mov x2, #COMMENT_SIZE
    bl cl_memcpy
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cl_is_rich() -> x0 = 1 if stdout would use rich panels (panels.rt::tty_info), else 0.
.p2align 2
cl_is_rich:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, 8f                 // F_NO_COLOR
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 8f
    ADDR x0, cl_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ADDR x0, cl_env_term
    bl SYM(env_find)
    cbz x0, 7f
    ADDR x1, cl_lit_dumb
    bl cl_cstr_eq_ci
    cbnz x0, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// cl_one_env_nonblank(x0 = "NAME=") -> x0 = 1 if set and non-blank, else 0.
.p2align 2
cl_one_env_nonblank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    bl SYM(env_find)
    cbz x0, 8f
    mov x19, x0
    bl cl_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(write_is_blank)
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_has_attr_env() -> x0 = 1 if any of BR_AGENT_NAME/BR_HARNESS/BR_MODEL/BR_SESSION is set & non-blank.
.p2align 2
cl_has_attr_env:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, cl_env_agent
    bl cl_one_env_nonblank
    cbnz x0, 9f
    ADDR x0, cl_env_harness
    bl cl_one_env_nonblank
    cbnz x0, 9f
    ADDR x0, cl_env_model
    bl cl_one_env_nonblank
    cbnz x0, 9f
    ADDR x0, cl_env_session
    bl cl_one_env_nonblank
9:  ldp x29, x30, [sp], #16
    ret

// cl_has_attr_cli(x0 = const LINE *) -> x0 = 1 if any of --agent-name/--harness/--model is non-blank.
.p2align 2
cl_has_attr_cli:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w1, #OPT_AGENT_NAME
    bl SYM(line_value)
    cbz x0, 1f
    mov x20, x0
    bl cl_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
1:  mov x0, x19
    mov w1, #OPT_HARNESS
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    bl cl_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
2:  mov x0, x19
    mov w1, #OPT_MODEL
    bl SYM(line_value)
    cbz x0, 9f
    mov x20, x0
    bl cl_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(write_is_blank)
    cbz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cl_str_among(x0 = p, x1 = n, x2 = const STR *arr, x3 = count) -> x0 (1 if present, else 0). Leaf.
.p2align 2
cl_str_among:
    mov x4, #0
1:  cmp x4, x3
    b.hs 9f
    add x5, x2, x4, lsl #4
    ldp x6, x7, [x5]
    cmp x7, x1
    b.ne 2f
    mov x8, #0
11: cmp x8, x1
    b.hs 8f
    ldrb w9, [x0, x8]
    ldrb w10, [x6, x8]
    cmp w9, w10
    b.ne 2f
    add x8, x8, #1
    b 11b
2:  add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cl_sort_dedup_strs(x0 = STR *arr, x1 = count) -> x0 = new unique sorted count. Insertion sort + dedup.
.p2align 2
cl_sort_dedup_strs:
    cmp x1, #2
    b.lo 99f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, #1                     // i
1:  cmp x21, x20
    b.hs 4f
    mov x22, x21                    // j
2:  cbz x22, 3f
    sub x23, x22, #1
    add x0, x19, x23, lsl #4
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.le 3f
    add x9, x19, x23, lsl #4
    add x10, x19, x22, lsl #4
    ldp x11, x12, [x9]
    ldp x13, x14, [x10]
    stp x13, x14, [x9]
    stp x11, x12, [x10]
    mov x22, x23
    b 2b
3:  add x21, x21, #1
    b 1b
4:  // Dedup in place
    mov x21, #1                     // write idx
    mov x22, #1                     // read idx
5:  cmp x22, x20
    b.hs 8f
    sub x9, x21, #1
    add x0, x19, x9, lsl #4
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cbz x0, 6f
    add x9, x19, x22, lsl #4
    add x10, x19, x21, lsl #4
    ldp x11, x12, [x9]
    stp x11, x12, [x10]
    add x21, x21, #1
6:  add x22, x22, #1
    b 5b
8:  mov x0, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
99: mov x0, x1
    ret

// cl_join_strs(x0 = const STR *arr, x1 = count, x2 = sep.p, x3 = sep.n, x4 = STR *out)
.p2align 2
cl_join_strs:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // count
    mov x21, x2                     // sep.p
    mov x22, x3                     // sep.n
    mov x23, x4                     // out
    stp xzr, xzr, [x23]
    cbz x20, 9f
    mov x24, #0                     // total len
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    cbz x9, 11f
    add x24, x24, x22
11: add x10, x19, x9, lsl #4
    ldr x11, [x10, #8]
    add x24, x24, x11
    add x9, x9, #1
    b 1b
2:  add x0, x24, #1
    bl SYM(arena_alloc)
    stp x0, x24, [x23]
    mov x23, x0                     // cur dst
    mov x24, #0                     // i
3:  cmp x24, x20
    b.hs 9f
    cbz x24, 31f
    mov x0, x23
    mov x1, x21
    mov x2, x22
    add x23, x23, x22
    bl cl_memcpy
31: add x9, x19, x24, lsl #4
    ldp x1, x2, [x9]
    mov x0, x23
    add x23, x23, x2
    bl cl_memcpy
    add x24, x24, #1
    b 3b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cl_prepend_out(x0 = prefix.p, x1 = prefix.n): prepends prefix before current g_ctx out buffer contents.
.p2align 2
cl_prepend_out:
    cbz x1, 99f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // prefix.p
    mov x20, x1                     // prefix.n
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]    // tail_len
    mov x23, #0                     // tail_copy
    cbz x22, 1f
    mov x0, x22
    bl SYM(arena_alloc)
    mov x23, x0
    ldr x1, [x21, #CTX_OUT_PTR]
    mov x2, x22
    bl cl_memcpy
1:  str xzr, [x21, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    cbz x22, 2f
    mov x0, x23
    mov x1, x22
    bl SYM(out_bytes)
2:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
99: ret

// ============================================================================
// Validation & Error helpers
// ============================================================================

// cl_check_idless(x0 = CL_CTX *ctx): resolves empty L_WORDS from .beads/last-touched or records Step-0 error.
.p2align 2
cl_check_idless:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR lt_id
    // [sp, #80..95]  = STR lt_actor
    // [sp, #96..111] = STR cmd_name
    mov x19, x0                     // ctx
    ldr x20, [x19, #CCX_FLAGS]
    tbnz x20, #CLB_IS_REOPEN, 1f
    ADDR x9, cl_s_cmd_close
    mov x10, #5
    b 2f
1:  ADDR x9, cl_s_cmd_reopen
    mov x10, #6
2:  stp x9, x10, [sp, #96]

    ldr x0, [x19, #CCX_SETUP]
    add x1, sp, #64
    add x2, sp, #80
    bl SYM(touched_read)
    ldp x21, x22, [sp, #64]         // lt_id
    cbnz x22, 10f
    ADDR x9, cl_f_ids
    str x9, [x19, #CCX_PRE_ERR_F]
    ADDR x9, cl_e_no_ids
    mov x10, #cl_e_no_ids_len
    stp x9, x10, [x19, #CCX_PRE_ERR_M]
    b 99f

10: // Refused under --json / --robot / toon
    tst x20, #(CLF_IS_JSON | CLF_IS_TOON)
    b.eq 20f
    mov x0, #(5 * 16)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x9, cl_e_noid_j1
    mov x10, #cl_e_noid_j1_len
    stp x9, x10, [x23]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x23, #16]
    ADDR x9, cl_e_noid_j2
    mov x10, #cl_e_noid_j2_len
    stp x9, x10, [x23, #32]
    stp x21, x22, [x23, #48]
    ADDR x9, cl_e_noid_j3
    mov x10, #cl_e_noid_j3_len
    stp x9, x10, [x23, #64]
    mov x0, x23
    mov x1, #5
    add x2, x19, #CCX_PRE_ERR_M
    bl cl_cat
    ADDR x9, cl_f_ids
    str x9, [x19, #CCX_PRE_ERR_F]
    b 99f

20: // Check recorded actor vs current actor
    ldp x0, x1, [sp, #80]           // lt_actor
    cbz x1, 30f
    ldp x2, x3, [x19, #CCX_ACTOR]
    bl cl_str_eq
    cbnz x0, 30f
    mov x0, #(9 * 16)
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x9, cl_e_noid_a1
    mov x10, #cl_e_noid_a1_len
    stp x9, x10, [x23]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x23, #16]
    ADDR x9, cl_e_noid_a2
    mov x10, #cl_e_noid_a2_len
    stp x9, x10, [x23, #32]
    stp x21, x22, [x23, #48]
    ADDR x9, cl_e_noid_a3
    mov x10, #cl_e_noid_a3_len
    stp x9, x10, [x23, #64]
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x23, #80]
    ADDR x9, cl_e_noid_a4
    mov x10, #cl_e_noid_a4_len
    stp x9, x10, [x23, #96]
    ldp x9, x10, [x19, #CCX_ACTOR]
    stp x9, x10, [x23, #112]
    ADDR x9, cl_e_noid_a5
    mov x10, #cl_e_noid_a5_len
    stp x9, x10, [x23, #128]
    mov x0, x23
    mov x1, #9
    add x2, x19, #CCX_PRE_ERR_M
    bl cl_cat
    ADDR x9, cl_f_ids
    str x9, [x19, #CCX_PRE_ERR_F]
    b 99f

30: mov x0, #16
    bl SYM(arena_alloc)
    stp x21, x22, [x0]
    mov x9, #1
    stp x0, x9, [x19, #CCX_RAW_IDS]

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cl_check_comment_err(x0 = const STR *actor, x1 = const STR *body_trim) -> 0 ok, or emitted br error status (>0) / NOT_MINE.
.p2align 2
cl_check_comment_err:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]  = const char *fields[4]
    // [sp, #112..175] = STR msgs[4]
    // [sp, #176..191] = STR scratch1
    // [sp, #192..207] = STR scratch2
    // [sp, #208..223] = STR msg_all
    // [sp, #224..239] = STR ctx_all
    mov x19, x0                     // actor STR*
    mov x20, x1                     // body STR*
    mov x21, #0                     // nerrs

    // 1. content empty
    ldp x0, x1, [x20]
    bl SYM(write_is_blank)
    cbz x0, 1f
    ADDR x9, cl_f_content
    add x10, sp, #80
    str x9, [x10, x21, lsl #3]
    add x10, sp, #112
    add x10, x10, x21, lsl #4
    ADDR x11, cl_e_v_empty
    mov x12, #cl_e_v_empty_len
    stp x11, x12, [x10]
    add x21, x21, #1

1:  // 2. content NUL
    ldp x0, x1, [x20]
    bl cl_has_nul
    cbz x0, 2f
    ADDR x9, cl_f_content
    add x10, sp, #80
    str x9, [x10, x21, lsl #3]
    add x10, sp, #112
    add x10, x10, x21, lsl #4
    ADDR x11, cl_e_v_nul
    mov x12, #cl_e_v_nul_len
    stp x11, x12, [x10]
    add x21, x21, #1

2:  // 3. content > 10MB
    ldr x9, [x20, #8]
    movz x10, #0x0000
    movk x10, #0x00a0, lsl #16      // 10485760
    cmp x9, x10
    b.ls 3f
    ADDR x9, cl_f_content
    add x10, sp, #80
    str x9, [x10, x21, lsl #3]
    add x10, sp, #112
    add x10, x10, x21, lsl #4
    ADDR x11, cl_e_v_10m
    mov x12, #cl_e_v_10m_len
    stp x11, x12, [x10]
    add x21, x21, #1

3:  // 4. author empty or > 200 chars
    ldp x0, x1, [x19]
    bl SYM(write_is_blank)
    cbz x0, 4f
    ADDR x9, cl_f_author
    add x10, sp, #80
    str x9, [x10, x21, lsl #3]
    add x10, sp, #112
    add x10, x10, x21, lsl #4
    ADDR x11, cl_e_v_empty
    mov x12, #cl_e_v_empty_len
    stp x11, x12, [x10]
    add x21, x21, #1
4:  ldr x9, [x19, #8]               // S12.3: author must be <= 200 bytes
    cmp x9, #200
    b.ls 5f
    ADDR x9, cl_f_author
    add x10, sp, #80
    str x9, [x10, x21, lsl #3]
    add x10, sp, #112
    add x10, x10, x21, lsl #4
    ADDR x11, cl_e_v_200
    mov x12, #cl_e_v_200_len
    stp x11, x12, [x10]
    add x21, x21, #1

5:  cbz x21, .cce_ok
    cmp x21, #1
    b.ne .cce_multi
    ldr x0, [sp, #80]
    ldp x1, x2, [sp, #112]
    bl SYM(error_validation)
    b .cce_ret

.cce_multi:
    // Build multi-error message & context JSON in arena
    mov x0, #(40 * 16)
    bl SYM(arena_alloc)
    mov x22, x0                     // msg parts
    mov x23, #0                     // nmsg
    mov x0, #(40 * 16)
    bl SYM(arena_alloc)
    mov x24, x0                     // ctx parts
    mov x25, #0                     // nctx

    ADDR x9, cl_e_ve_open
    mov x10, #cl_e_ve_open_len
    stp x9, x10, [x22]
    mov x23, #1
    ADDR x9, cl_e_ve_ctx1
    mov x10, #cl_e_ve_ctx1_len
    stp x9, x10, [x24]
    mov x25, #1

    mov x26, #0
10: cmp x26, x21
    b.hs 20f
    cbz x26, 11f
    ADDR x9, cl_e_ve_sep
    mov x10, #cl_e_ve_sep_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, cl_j_comma
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
11: ADDR x9, cl_e_ve_item1
    mov x10, #cl_e_ve_item1_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    add x9, sp, #80
    ldr x0, [x9, x26, lsl #3]
    bl cl_c_len
    mov x1, x0
    add x9, sp, #80
    ldr x0, [x9, x26, lsl #3]
    add x2, sp, #176
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #176]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, cl_e_ve_item2
    mov x10, #cl_e_ve_item2_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    add x9, sp, #112
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #176
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #176]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, cl_e_ve_item3
    mov x10, #cl_e_ve_item3_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    // ctx item: {"field":...,"message":...}
    ADDR x9, cl_e_ve_ctx2
    mov x10, #cl_e_ve_ctx2_len
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    add x9, sp, #80
    ldr x0, [x9, x26, lsl #3]
    bl cl_c_len
    mov x1, x0
    add x9, sp, #80
    ldr x0, [x9, x26, lsl #3]
    add x2, sp, #176
    bl SYM(err_jtext)
    ldp x9, x10, [sp, #176]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    ADDR x9, cl_e_ve_ctx3
    mov x10, #cl_e_ve_ctx3_len
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    add x9, sp, #112
    add x9, x9, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #176
    bl SYM(err_jtext)
    ldp x9, x10, [sp, #176]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    ADDR x9, cl_e_ve_ctx4
    mov x10, #cl_e_ve_ctx4_len
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    add x26, x26, #1
    b 10b

20: ADDR x9, cl_e_ve_close
    mov x10, #cl_e_ve_close_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, cl_e_ve_ctx5
    mov x10, #cl_e_ve_ctx5_len
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    mov x0, x22
    mov x1, x23
    add x2, sp, #208
    bl cl_cat
    mov x0, x24
    mov x1, x25
    add x2, sp, #224
    bl cl_cat

    ADDR x0, cl_ec_val_failed
    add x1, sp, #208
    mov x2, #1
    mov x3, #0
    add x4, sp, #224
    bl SYM(error_put)
    b .cce_ret

.cce_ok:
    mov x0, #0
.cce_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// cl_emit_nodb_pre_err(x0 = CL_CTX *ctx): emits Step-0 validation error in --no-db mode under HOLD_TWO (before HOLD_JSONL!).
.p2align 2
cl_emit_nodb_pre_err:
    sub sp, sp, #(48 + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // ctx
    ldr x20, [x19, #CCX_SETUP]      // su

    // Validate clock range
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    tbnz x10, #63, 95f
    movz x12, #0x417f
    movk x12, #0xfff4, lsl #16
    movk x12, #0x003a, lsl #32
    cmp x10, x12
    b.hi 95f
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16
    cmp x11, x12
    b.hs 95f

    // If beads.db exists beside --no-db, require it to be O_RDWR openable
    bl SYM(setup_no_db)
    cbz x0, 1f
    ldr w9, [x20, #SU_HAS_DB]
    cbz w9, 1f
    ldr x0, [x20, #SU_DB]
    NUMBER w1, (O_RDWR | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 95f
    bl SYM(sys_close)

1:  // Take HOLD_TWO only (NO HOLD_JSONL before Step-0 validation!)
    mov x0, x20
    mov x1, #HOLD_TWO
    add x2, sp, #48
    bl SYM(hold_take)
    cbnz x0, 99f

    ldr x0, [x19, #CCX_PRE_ERR_F]
    ldp x1, x2, [x19, #CCX_PRE_ERR_M]
    bl SYM(error_validation)
    mov x21, x0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    add x0, sp, #48
    bl SYM(hold_drop)
    mov x0, x21
    b 99f

95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + H_SIZE)
    ret

// cl_emit_created_err_close() -> br error status (4) or NOT_MINE.
.p2align 2
cl_emit_created_err_close:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    ADDR x9, cl_e_cls_bef_msg
    mov x10, #cl_e_cls_bef_msg_len
    stp x9, x10, [sp, #16]
    ADDR x9, cl_e_cls_bef_ctx
    mov x10, #cl_e_cls_bef_ctx_len
    stp x9, x10, [sp, #32]
    ADDR x0, cl_ec_val_failed
    add x1, sp, #16
    mov x2, #1
    mov x3, #0
    add x4, sp, #32
    bl SYM(error_put)
    ldp x29, x30, [sp], #48
    ret

// cl_is_earlier(x0 = const DATE *now, x1 = const ISSUE *it) -> x0 (1 if now < it->created). Leaf.
.p2align 2
cl_is_earlier:
    ldr x2, [x0]                    // now.sec
    ldr x3, [x1, #I_CREATED_SEC]
    cmp x2, x3
    b.lt 8f
    b.gt 9f
    ldr w2, [x0, #8]                // now.ns
    ldr w3, [x1, #I_CREATED_NS]
    cmp w2, w3
    b.lo 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// cl_max_comment_id(x0 = const SET *set) -> x0 = max C_NUMBER across all issues (0 if none). Leaf.
.p2align 2
cl_max_comment_id:
    ldp x1, x2, [x0, #S_ISSUES]     // issues, count
    mov x0, #0                      // max_id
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

// ============================================================================
// Graph, blocked_issues_cache & --suggest-next helpers
// ============================================================================

// cl_parse_wait_refs(x0 = p, x1 = n, x2 = STR **out_arr, x3 = uint64_t *out_cnt) -> 0 ok (valid JSON string array), 1 invalid.
.p2align 2
cl_parse_wait_refs:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]  = JSONV (24B)
    // [sp, #80..111] = JSONV_ERR (32B)
    mov x19, x2                     // out_arr
    mov x20, x3                     // out_cnt
    str xzr, [x19]
    str xzr, [x20]
    add x2, sp, #48
    add x3, sp, #80
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #48]
    cmp x9, #CL_JV_ARRAY
    b.ne 9f
    ldp x21, x22, [sp, #56]         // elems, count
    cbz x22, 8f
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    mov x10, #CL_JV_SIZE
    madd x10, x9, x10, x21
    ldr x11, [x10]
    cmp x11, #CL_JV_STR
    b.ne 9f
    add x9, x9, #1
    b 1b
2:  lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [x19]
    str x22, [x20]
    mov x9, #0
3:  cmp x9, x22
    b.hs 8f
    mov x10, #CL_JV_SIZE
    madd x10, x9, x10, x21
    ldp x11, x12, [x10, #8]
    add x13, x0, x9, lsl #4
    stp x11, x12, [x13]
    add x9, x9, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_load_waits(x0 = CL_CTX *ctx) -> 0 ok (sets CCX_USE_CACHE/CCX_WAITS/CCX_NWAITS), or NOT_MINE.
.p2align 2
cl_load_waits:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = scratch arr/cnt
    mov x19, x0
    str xzr, [x19, #CCX_USE_CACHE]
    str xzr, [x19, #CCX_WAITS]
    str xzr, [x19, #CCX_NWAITS]
    ldr x9, [x19, #CCX_FLAGS]
    tbnz x9, #CLB_IS_NO_DB, 8f
    ldr x0, [x19, #CCX_SETUP]
    add x1, x19, #CCX_WAITS
    add x2, x19, #CCX_NWAITS
    bl SYM(store_waits)
    cmp x0, #1
    b.eq 8f                         // br uses live graph
    tbnz x0, #63, 9f                // NOT_MINE
    // Validate every WAIT.reasons is a valid JSON string array (else fallback to live graph)
    ldr x20, [x19, #CCX_WAITS]
    ldr x21, [x19, #CCX_NWAITS]
    mov x22, #0
1:  cmp x22, x21
    b.hs 7f
    add x9, x20, x22, lsl #5        // WAIT is 32 bytes (STR id, STR reasons)
    ldp x0, x1, [x9, #16]
    add x2, sp, #48
    add x3, sp, #56
    bl cl_parse_wait_refs
    cbnz x0, 8f                     // malformed JSON -> fallback to live graph
    add x22, x22, #1
    b 1b
7:  mov x9, #1
    str x9, [x19, #CCX_USE_CACHE]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cl_cached_close_blockers(x0 = CL_CTX *, x1 = id.p, x2 = id.n, x3 = STR **out_arr, x4 = uint64_t *out_cnt)
// Extracts close blockers from blocked_issues_cache for `id` (strips ":parent-blocked" entries, cuts before first ':').
.p2align 2
cl_cached_close_blockers:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = refs arr/cnt
    // [sp, #96..103] = out_arr ptr
    // [sp, #104..111] = out_cnt ptr (wait: frame is 112 -> [sp,#104] is in bounds)
    mov x19, x0                     // ctx
    mov x20, x1                     // id.p
    mov x21, x2                     // id.n
    str x3, [sp, #96]
    str x4, [sp, #104]
    str xzr, [x3]
    str xzr, [x4]

    ldr x22, [x19, #CCX_WAITS]
    ldr x23, [x19, #CCX_NWAITS]
    mov x24, #0                     // wi
    mov x25, #0                     // out buf
    mov x26, #0                     // out cnt
1:  cmp x24, x23
    b.hs 8f
    add x9, x22, x24, lsl #5
    ldp x0, x1, [x9, #0]            // wait.id
    mov x2, x20
    mov x3, x21
    bl cl_str_eq
    cbz x0, 6f
    add x9, x22, x24, lsl #5
    ldp x0, x1, [x9, #16]           // wait.reasons
    add x2, sp, #80
    add x3, sp, #88
    bl cl_parse_wait_refs
    cbnz x0, 6f
    ldr x9, [sp, #88]               // nrefs
    cbz x9, 6f
    // Allocate/grow out buf to hold x26 + nrefs
    add x0, x26, x9
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x10, x0
    cbz x26, 2f
    mov x1, x25
    lsl x2, x26, #4
    bl cl_memcpy
2:  mov x25, x10
    ldr x11, [sp, #80]              // refs ptr
    ldr x12, [sp, #88]              // nrefs
    mov x13, #0
3:  cmp x13, x12
    b.hs 6f
    add x14, x11, x13, lsl #4
    ldp x0, x1, [x14]               // ref.p, ref.n
    // Skip if ends with ":parent-blocked" (15 bytes)
    cmp x1, #15
    b.lo 4f
    sub x15, x1, #15
    add x0, x0, x15
    mov x1, #15
    ADDR x2, cl_s_col_par_blk
    mov x3, #15
    bl cl_str_eq
    cbnz x0, 5f
4:  add x14, x11, x13, lsl #4
    ldp x0, x1, [x14]
    // Cut at first ':'
    mov x2, #0
41: cmp x2, x1
    b.hs 42f
    ldrb w3, [x0, x2]
    cmp w3, #':'
    b.eq 42f
    add x2, x2, #1
    b 41b
42: // Append (x0, x2)
    add x15, x25, x26, lsl #4
    stp x0, x2, [x15]
    add x26, x26, #1
5:  add x13, x13, #1
    b 3b
6:  add x24, x24, #1
    b 1b

8:  cbz x26, 9f
    mov x0, x25
    mov x1, x26
    bl cl_sort_dedup_strs
    mov x26, x0
    ldr x9, [sp, #96]
    str x25, [x9]
    ldr x9, [sp, #104]
    str x26, [x9]
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_live_close_blockers(x0 = const SET *set, x1 = const ISSUE *it, x2 = STR **out_arr, x3 = uint64_t *out_cnt)
.p2align 2
cl_live_close_blockers:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // set
    mov x20, x1                     // it
    mov x21, x2                     // out_arr
    mov x22, x3                     // out_cnt
    str xzr, [x21]
    str xzr, [x22]

    ldr w23, [x20, #I_NDEPS]
    cbz w23, 9f
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    mov x25, #0                     // cnt
    ldr x26, [x20, #I_DEPS]
    mov x27, #0                     // i
1:  cmp x27, x23
    b.hs 8f
    add x9, x26, x27, lsl #7        // &deps[i]
    ldp x0, x1, [x9, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1                      // blocking dep (not parent-child)
    b.ne 5f
    add x9, x26, x27, lsl #7
    ldp x1, x2, [x9, #D_TARGET]
    mov x0, x19
    bl SYM(set_find)
    tbnz x0, #63, 5f                // target not in set
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9            // target ISSUE *
    str x9, [sp, #88]
    mov x0, x9
    bl cl_holds
    cbz x0, 5f
    ldr x9, [sp, #88]
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, cl_s_par_blocked
    mov x3, #14
    bl cl_str_eq
    cbnz x0, 5f                     // status == "parent-blocked" doesn't count
    ldr x9, [sp, #88]
    ldp x10, x11, [x9, #I_ID]
    add x12, x24, x25, lsl #4
    stp x10, x11, [x12]
    add x25, x25, #1
5:  add x27, x27, #1
    b 1b

8:  cbz x25, 9f
    mov x0, x24
    mov x1, x25
    bl cl_sort_dedup_strs
    str x24, [x21]
    str x0, [x22]
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cl_compute_blocked(x0 = const SET *set, x1 = int64_t closed_idx [-1 if none], x2 = uint8_t *out_blocked)
// What br's cache of blocked issues has: direct blockers + parent-child propagation + epic open-child. A link to external:.. never gets into it.
// If closed_idx >= 0, treats set->issues[closed_idx] as status="closed" (does not hold others).
.p2align 2
cl_compute_blocked:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = changed flag
    mov x19, x0                     // set
    mov x20, x1                     // closed_idx (or -1)
    mov x21, x2                     // out_blocked
    ldp x22, x23, [x19, #S_ISSUES]  // issues, N
    cbz x23, .cb_ret

    // Allocate holds[N] and marks[N]
    add x0, x23, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // holds[N]
    add x25, x0, x23                // marks[N]

    // Step 0: holds[u] = (u != closed_idx) && cl_holds(&issues[u])
    mov x26, #0
1:  cmp x26, x23
    b.hs 2f
    cmp x26, x20
    b.eq 11f
    mov x9, #ISSUE_SIZE
    madd x0, x26, x9, x22
    bl cl_holds
    strb w0, [x24, x26]
11: add x26, x26, #1
    b 1b

2:  // Step 1: marks[u] = 1 if u has any blocking dep to holding target
    mov x26, #0
20: cmp x26, x23
    b.hs 30f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x22          // &issues[u]
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 25f
    ldr x27, [x27, #I_DEPS]
21: cbz w28, 25f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1
    b.ne 24f
    ldp x0, x1, [x27, #D_TARGET]
    bl cl_is_external_exact
    cbnz x0, 24f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 24f
    ldrb w9, [x24, x0]
    cbz w9, 24f
    mov w9, #1
    strb w9, [x25, x26]
    b 25f
24: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 21b
25: add x26, x26, #1
    b 20b

30: // Step 2: fixed-point parent-child propagation (child is marked if parent is marked)
    str xzr, [sp, #96]              // changed = 0
    mov x26, #0
31: cmp x26, x23
    b.hs 36f
    ldrb w10, [x25, x26]
    cbnz w10, 35f                   // already marked
    mov x10, #ISSUE_SIZE
    madd x27, x26, x10, x22
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 35f
    ldr x27, [x27, #I_DEPS]
32: cbz w28, 35f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2                      // parent-child
    b.ne 34f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 34f
    ldrb w9, [x25, x0]
    cbz w9, 34f
    mov w9, #1
    strb w9, [x25, x26]
    str x9, [sp, #96]
    b 35f
34: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 32b
35: add x26, x26, #1
    b 31b
36: ldr x9, [sp, #96]
    cbnz x9, 30b

    // Copy marks -> out_blocked
    mov x0, x21
    mov x1, x25
    mov x2, x23
    bl cl_memcpy

    // Step 3: epic open-child blocking (after parent-child propagation, S4.2.2)
    mov x26, #0
40: cmp x26, x23
    b.hs .cb_ret
    ldrb w9, [x24, x26]             // holds[c]?
    cbz w9, 45f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x22
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 45f
    ldr x27, [x27, #I_DEPS]
41: cbz w28, 45f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2                      // parent-child
    b.ne 44f
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 44f
    mov x9, #ISSUE_SIZE
    madd x10, x0, x9, x22           // parent ISSUE *
    str x0, [sp, #96]               // save parent idx
    mov x0, x10
    bl cl_is_epic
    cbz x0, 44f
    ldr x9, [sp, #96]
    mov w10, #1
    strb w10, [x21, x9]
44: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 41b
45: add x26, x26, #1
    b 40b

.cb_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_compute_freed(x0 = CL_CTX *ctx, x1 = const SET *set, x2 = uint64_t closed_idx)
// Exact S16.8 / dbread.rt::close_suggest_next_out: populates CCX_FREED_ISS and CCX_NFREED sorted by newest_key.
.p2align 2
cl_compute_freed:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = uint8_t *blk_before
    // [sp, #104] = uint8_t *blk_after
    // [sp, #112] = uint8_t *affected (only when CCX_USE_CACHE == 1)
    // [sp, #120] = changed flag / scratch
    // [sp, #128] = closed_idx
    mov x19, x0                     // ctx
    mov x20, x1                     // set
    str x2, [sp, #128]              // closed_idx
    str xzr, [x19, #CCX_FREED_ISS]
    str xzr, [x19, #CCX_NFREED]
    ldp x21, x22, [x20, #S_ISSUES]  // issues, N
    cbz x22, .cf_ret

    // Allocate blk_before[N], blk_after[N], affected[N]
    add x0, x22, x22
    add x0, x0, x22
    bl SYM(arena_alloc)
    str x0, [sp, #96]               // blk_before
    add x9, x0, x22
    str x9, [sp, #104]              // blk_after
    add x9, x9, x22
    str x9, [sp, #112]              // affected

    // 1. Compute blk_before
    ldr x9, [x19, #CCX_USE_CACHE]
    cbz x9, .cf_before_graph
    // Cached mode: mark every non-terminal issue present in CCX_WAITS
    ldr x23, [x19, #CCX_WAITS]
    ldr x24, [x19, #CCX_NWAITS]
    mov x25, #0
1:  cmp x25, x24
    b.hs .cf_affected
    add x9, x23, x25, lsl #5
    mov x0, x20
    ldp x1, x2, [x9, #0]
    bl SYM(set_find)
    tbnz x0, #63, 2f
    mov x26, x0
    mov x9, #ISSUE_SIZE
    madd x10, x26, x9, x21
    ldp x0, x1, [x10, #I_STATUS]
    bl cl_is_terminal
    cbnz x0, 2f
    ldr x9, [sp, #96]
    mov w10, #1
    strb w10, [x9, x26]
2:  add x25, x25, #1
    b 1b

.cf_affected:
    // Affected set (dbread.rt lines 621-656): seed = {closed_idx} U {u: u has non-parent dep on closed_idx},
    // then undirected closure across parent-child edges!
    ldr x23, [sp, #112]             // affected
    ldr x24, [sp, #128]             // closed_idx
    mov w9, #1
    strb w9, [x23, x24]
    mov x9, #ISSUE_SIZE
    madd x25, x24, x9, x21          // &issues[closed_idx]
    mov x26, #0
10: cmp x26, x22
    b.hs 15f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x21
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 14f
    ldr x27, [x27, #I_DEPS]
11: cbz w28, 14f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #1
    b.ne 13f
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x25, #I_ID]
    bl cl_str_eq
    cbz x0, 13f
    mov w9, #1
    strb w9, [x23, x26]
    b 14f
13: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 11b
14: add x26, x26, #1
    b 10b

15: // Undirected parent-child expansion
    str xzr, [sp, #120]             // expanded = 0
    mov x26, #0
16: cmp x26, x22
    b.hs 19f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x21
    ldr w28, [x27, #I_NDEPS]
    cbz w28, 18f
    ldr x27, [x27, #I_DEPS]
17: cbz w28, 18f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2                      // parent-child
    b.ne 175f
    mov x0, x20
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 175f
    ldrb w9, [x23, x26]             // has_child
    ldrb w10, [x23, x0]             // has_parent
    cmp w9, w10
    b.eq 175f
    mov w11, #1
    strb w11, [x23, x26]
    strb w11, [x23, x0]
    str x11, [sp, #120]
175:
    add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 17b
18: add x26, x26, #1
    b 16b
19: ldr x9, [sp, #120]
    cbnz x9, 15b
    b .cf_after

.cf_before_graph:
    mov x0, x20
    mov x1, #-1
    ldr x2, [sp, #96]
    bl cl_compute_blocked

.cf_after:
    // 2. Compute blk_after with closed_idx treated as closed
    mov x0, x20
    ldr x1, [sp, #128]
    ldr x2, [sp, #104]
    bl cl_compute_blocked

    // 3. Collect KEY[] for every freed issue:
    //    idx != closed_idx && is_active(status) && blk_before[idx] && (!use_cache || affected[idx]) && !blk_after[idx]
    lsl x0, x22, #4                 // N * 16 bytes
    bl SYM(arena_alloc)
    mov x23, x0                     // KEY *keys
    mov x24, #0                     // nfreed
    ldr x25, [x19, #CCX_USE_CACHE]
    mov x26, #0                     // idx
20: cmp x26, x22
    b.hs 30f
    ldr x9, [sp, #128]
    cmp x26, x9
    b.eq 25f
    ldr x9, [sp, #96]
    ldrb w10, [x9, x26]
    cbz w10, 25f                    // not blocked before
    ldr x9, [sp, #104]
    ldrb w10, [x9, x26]
    cbnz w10, 25f                   // still blocked after
    cbz x25, 21f
    ldr x9, [sp, #112]
    ldrb w10, [x9, x26]
    cbz w10, 25f                    // not in affected set
21: mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x21          // &issues[idx]
    ldp x0, x1, [x27, #I_STATUS]
    bl cl_is_active
    cbz x0, 25f

    // Pack newest_key into KEY: K_HIGH = (priority << 56) | inv_sec, K_LOW = ~created_ns, K_INDEX = idx
    ldr w9, [x27, #I_PRIORITY]
    and x9, x9, #0xff
    lsl x9, x9, #56
    ISSUE_ORDER x10, x27, I_CREATED_SEC, I_CREATED_ORDER, x11
    mov x11, #1
    lsl x11, x11, #54               // bias so signed secs >= -2^54 are non-negative
    add x10, x10, x11
    mov x12, #1
    lsl x12, x12, #56
    sub x12, x12, #1                // 0x00FFFFFFFFFFFFFF
    sub x10, x12, x10               // inverted (newer sec -> smaller key)
    and x10, x10, x12
    orr x9, x9, x10
    ldr w10, [x27, #I_CREATED_NS]
    mvn w10, w10                    // newer ns -> smaller key
    add x11, x23, x24, lsl #4
    str x9, [x11, #K_HIGH]
    str w10, [x11, #K_LOW]
    str w26, [x11, #K_INDEX]
    add x24, x24, #1
25: add x26, x26, #1
    b 20b

30: cbz x24, .cf_ret
    mov x0, x23
    mov x1, x24
    mov x2, x21
    bl SYM(keys_sorted)
    mov x23, x0                     // sorted KEY *
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    str x0, [x19, #CCX_FREED_ISS]
    str x24, [x19, #CCX_NFREED]
    mov x9, #0
31: cmp x9, x24
    b.hs .cf_ret
    add x10, x23, x9, lsl #4
    ldr w11, [x10, #K_INDEX]
    mov x12, #ISSUE_SIZE
    madd x11, x11, x12, x21
    str x11, [x0, x9, lsl #3]
    add x9, x9, #1
    b 31b

.cf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cl_summarize_skips(x0 = const CL_SKIP *skips, x1 = count, x2 = STR *out)
// Exact summarize_skips: first min(count,5) as "clean(id): clean(why)" joined by "; ", plus "; +<count-5> more".
.p2align 2
cl_summarize_skips:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // skips
    mov x20, x1                     // count
    mov x21, x2                     // out
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]    // orig out len

    mov x24, #5
    cmp x20, x24
    csel x24, x20, x24, lo          // limit = min(count, 5)
    mov x25, #0
1:  cmp x25, x24
    b.hs 2f
    cbz x25, 11f
    CPUT cl_sk_semi
11: add x9, x19, x25, lsl #5
    ldp x0, x1, [x9, #CS_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    add x9, x19, x25, lsl #5
    ldp x0, x1, [x9, #CS_WHY]
    mov x2, #0
    bl SYM(out_clean)
    add x25, x25, #1
    b 1b

2:  cmp x20, #5
    b.ls 3f
    CPUT cl_sk_more_s
    sub x0, x20, #5
    bl SYM(out_u64)
    CPUT cl_sk_more_end

3:  ldr x9, [x22, #CTX_OUT_LEN]
    sub x24, x9, x23                // len
    str x23, [x22, #CTX_OUT_LEN]
    add x0, x24, #1
    bl SYM(arena_alloc)
    stp x0, x24, [x21]
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl cl_memcpy
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Shared close/reopen output row renderers
// ============================================================================

// cl_emit_closed_json_rows(x0 = CL_CTX *ctx): emits comma-separated closed JSON objects (no [ ]).
.p2align 2
cl_emit_closed_json_rows:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ctx
    ldr x20, [x19, #CCX_DONE_ISS]
    ldr x21, [x19, #CCX_NDONE]
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    CPUT cl_j_comma
2:  ldr x23, [x20, x22, lsl #3]     // ISSUE *
    CPUT cl_j_id
    ldp x0, x1, [x23, #I_ID]
    bl SYM(out_quoted)
    CPUT cl_j_title
    ldp x0, x1, [x23, #I_TITLE]
    bl SYM(out_quoted)
    CPUT cl_j_st_closed
    ldp x0, x1, [x19, #CCX_NOW_PLUS]
    bl SYM(out_quoted)
    CPUT cl_j_cr
    ldp x0, x1, [x19, #CCX_REASON]
    bl SYM(out_quoted)
    CPUT cl_j_rbrace
    add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_emit_closed_human_rows(x0 = CL_CTX *ctx): emits "✓ Closed ID: TITLE (REASON)\n" lines.
.p2align 2
cl_emit_closed_human_rows:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldr x20, [x19, #CCX_DONE_ISS]
    ldr x21, [x19, #CCX_NDONE]
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    ldr x23, [x20, x22, lsl #3]
    ldr x9, [x19, #CCX_FLAGS]
    tbz x9, #CLB_IS_RICH, 11f
    bl SYM(out_success)
    CPUT cl_t_closed_body
    b 12f
11: CPUT cl_t_closed
12: ldp x0, x1, [x23, #I_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    ldp x0, x1, [x23, #I_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_lparen
    ldp x0, x1, [x19, #CCX_REASON]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_rparen_nl
    add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_emit_skip_json_rows(x0 = const CL_SKIP *skips, x1 = count): emits comma-separated {"id":...,"reason":...}.
.p2align 2
cl_emit_skip_json_rows:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    cbz x21, 2f
    CPUT cl_j_comma
2:  add x22, x19, x21, lsl #5
    CPUT cl_j_id
    ldp x0, x1, [x22, #CS_ID]
    bl SYM(out_quoted)
    CPUT cl_j_reason
    ldp x0, x1, [x22, #CS_WHY]
    bl SYM(out_quoted)
    CPUT cl_j_rbrace
    add x21, x21, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_emit_skip_warnings(x0 = const CL_SKIP *skips, x1 = count): emits "Warning: Skipped ID: WHY\n" into CTX_NOTE.
.p2align 2
cl_emit_skip_warnings:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    add x22, x19, x21, lsl #5
    CPUT cl_warn_skip
    ldp x0, x1, [x22, #CS_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    ldp x0, x1, [x22, #CS_WHY]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_nl
    add x21, x21, #1
    b 1b
2:  mov x0, x23
    bl SYM(out_as_note)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_emit_skip_warnings_rich(x0 = const CL_SKIP *skips, x1 = count): ctx.warning("Skipped ID: WHY") on stdout
.p2align 2
cl_emit_skip_warnings_rich:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR scratch
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 9f
    add x22, x19, x21, lsl #5
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0
    mov x1, #ST_WARNING
    ADDR x2, cl_r_warn_icon
    mov x3, #cl_r_warn_icon_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, cl_r_space
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_WARNING
    bl SYM(txt_open)
    mov x0, x23
    ADDR x1, cl_r_skip_pfx
    mov x2, #cl_r_skip_pfx_len
    bl SYM(txt_put)
    ldp x9, x10, [x22, #CS_ID]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_clean)
    mov x0, x23
    ldp x1, x2, [sp, #64]
    bl SYM(txt_put)
    mov x0, x23
    ADDR x1, cl_sk_colsp
    mov x2, #cl_sk_colsp_len
    bl SYM(txt_put)
    ldp x9, x10, [x22, #CS_WHY]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_clean)
    mov x0, x23
    ldp x1, x2, [sp, #64]
    bl SYM(txt_put)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, cl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x23
    bl SYM(txt_print)
    add x21, x21, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Policy & routing helpers (policy.S)
// ============================================================================

// cl_str_eq_ci(x0 = a.p, x1 = a.n, x2 = b.p, x3 = b.n) -> x0 (1 if ASCII case-insensitive equal, else 0). Leaf.
.p2align 2
cl_str_eq_ci:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
1:  ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    sub w6, w4, #'A'
    cmp w6, #25
    b.hi 2f
    add w4, w4, #32
2:  sub w6, w5, #'A'
    cmp w6, #25
    b.hi 3f
    add w5, w5, #32
3:  cmp w4, w5
    b.ne 9f
    subs x1, x1, #1
    b.ne 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// cl_pre_check(x0 = CL_CTX *ctx): what is wrong with the line itself, before any issue is looked at: CCX_PRE_ERR_F and _M. Without ids the one
// touched last comes into CCX_RAW_IDS
.p2align 2
cl_pre_check:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #CCX_PRE_ERR_F]
    cbnz x9, 9f
    ldr x10, [x19, #CCX_FLAGS]
    tbnz x10, #CLB_IS_REOPEN, 4f
    // 0a. --bypass-policy without non-blank --bypass-reason
    tbz x10, #CLB_BYPASS, 1f
    tbnz x10, #CLB_BYPASS_RSN, 2f
    ADDR x9, cl_f_bypass_rsn
    str x9, [x19, #CCX_PRE_ERR_F]
    ADDR x9, cl_e_byp_need_r
    mov x10, #cl_e_byp_need_r_len
    b 8f
1:  // 0b. non-blank --bypass-reason without --bypass-policy
    tbz x10, #CLB_BYPASS_RSN, 2f
    ADDR x9, cl_f_bypass_pol
    str x9, [x19, #CCX_PRE_ERR_F]
    ADDR x9, cl_e_byp_need_p
    mov x10, #cl_e_byp_need_p_len
    b 8f
2:  // 0c. --suggest-next with > 1 ID
    tbz x10, #CLB_NEXT, 4f
    ldr x9, [x19, #CCX_LINE]
    ldr w9, [x9, #L_NWORDS]
    cmp w9, #1
    b.ls 4f
    ADDR x9, cl_f_suggest
    str x9, [x19, #CCX_PRE_ERR_F]
    ADDR x9, cl_e_next_one
    mov x10, #cl_e_next_one_len
    b 8f
4:  // 0d. Positional IDs or id-less (last-touched)
    ldr x9, [x19, #CCX_LINE]
    ldr w9, [x9, #L_NWORDS]
    cbnz w9, 9f
    mov x0, x19
    bl cl_check_idless
    b 9f
8:  stp x9, x10, [x19, #CCX_PRE_ERR_M]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_own(x0 = SETUP *, x1 = CL_CTX *) -> 0, a status with br's error said, or NOT_MINE (setup_words)
.p2align 2
cl_own:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x1, [x19, #CCX_LINE]
    add x2, x19, #CCX_ACTOR
    bl SYM(write_actor)
    cbnz x0, 8f
    mov x0, x19
    bl cl_pre_check
    ldr x0, [x19, #CCX_PRE_ERR_F]
    cbz x0, 9f
    ldp x1, x2, [x19, #CCX_PRE_ERR_M]
    bl SYM(error_validation)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_open_setup(x0 = CL_CTX *ctx) -> 0 or NOT_MINE.
// Calls setup_open first to preserve all standard faults; if policy_setup_compat refused a valid policy.yaml,
// falls back to setup_open_base and checks routes.jsonl has no external targets (or id-less with routes).
.p2align 2
cl_open_setup:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]      = ROUTES *rt
    // [sp, #72..87]  = STR word
    // [sp, #88..103] = STR target_dir
    // [sp, #104]     = u64 is_local
    mov x19, x0
    ADDR x0, cl_own
    mov x1, x19
    bl SYM(setup_words)
    ldr x0, [x19, #CCX_SETUP]
    bl SYM(setup_open)
    cbz x0, 80f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 95f
    ldr x0, [x19, #CCX_SETUP]
    bl SYM(setup_open_base)
    cbnz x0, 95f
    str xzr, [sp, #64]
    ldr x0, [x19, #CCX_SETUP]
    add x1, sp, #64
    bl SYM(routes_load)
    cbnz x0, 95f
    ldr x20, [sp, #64]
    cbz x20, 80f
    ldr x9, [x19, #CCX_LINE]
    ldr w21, [x9, #L_NWORDS]
    cbnz w21, 0f
    ldr x0, [x19, #CCX_SETUP]
    bl SYM(routes_touched)
    cbz x0, 80f
    b 2f
0:
    ldr x22, [x9, #L_WORDS]
    mov x23, #0
1:  cmp x23, x21
    b.hs 80f
    ldr x24, [x22, x23, lsl #3]
    mov x0, x24
    bl cl_c_len
    stp x24, x0, [sp, #72]
    mov x0, x20
    add x1, sp, #72
    add x2, sp, #88
    add x3, sp, #104
    bl SYM(routes_resolve_one)
    cbnz x0, 95f
    ldr x9, [sp, #104]
    cbz x9, 2f
    add x23, x23, #1
    b 1b
2:  mov x9, #1
    str x9, [x19, #CCX_ELSEWHERE]
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// cl_master_tbl_cb(x0 = const DB_ROW *row, x1 = { STR name; uint32_t root; } *st) -> 1 when table found.
.p2align 2
cl_master_tbl_cb:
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
    ADDR x2, cl_s_table
    mov x3, #5
    bl cl_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x19, #0]
    bl cl_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x19, #16]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// cl_ghist_iss_cb(x0 = const DB_ROW *row, x1 = { STR iss_id; uint64_t hit } *st) -> 1 if row.issue_id == iss_id.
.p2align 2
cl_ghist_iss_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79] = DB_VAL[2] (48B), [sp, #80] = ncols
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x19, #0]
    bl cl_str_eq
    cbz x0, 8f
    mov x9, #1
    str x9, [x19, #16]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// cl_table_root(x0 = WRITE_CTX *wc, x1 = tbl_p, x2 = tbl_n) -> rootpage (>=0), or NOT_MINE on err.
.p2align 2
cl_table_root:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR name, [sp, #48..51] = u32 root
    mov x19, x0
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 80f
    ldr x0, [x19, #WC_CH_DB]
    cbz x0, 80f
    stp x1, x2, [sp, #32]
    str wzr, [sp, #48]
    mov w1, #1
    ADDR x2, cl_master_tbl_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr w0, [sp, #48]
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_ghist_has_issue(x0 = WRITE_CTX *wc, w1 = ghist_root, x2 = const STR *iss_id) -> 0/1, or NOT_MINE.
.p2align 2
cl_ghist_has_issue:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    // [sp, #16..31] = STR iss_id, [sp, #32..39] = hit
    cbz w1, 80f
    ldp x9, x10, [x2]
    stp x9, x10, [sp, #16]
    str xzr, [sp, #32]
    ldr x0, [x0, #WC_CH_DB]
    cbz x0, 80f
    ADDR x2, cl_ghist_iss_cb
    add x3, sp, #16
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr x0, [sp, #32]
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x29, x30, [sp], #64
    ret

// cl_table_nonempty(x0 = WRITE_CTX *wc, x1 = tbl_p, x2 = tbl_n) -> 0 (absent/empty), 1 (non-empty), NOT_MINE (err).
.p2align 2
cl_table_nonempty:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR name
    // [sp, #48..51] = u32 root
    // [sp, #56..63] = u64 last_rowid
    mov x19, x0
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 80f
    ldr x0, [x19, #WC_CH_DB]
    cbz x0, 80f
    stp x1, x2, [sp, #32]
    str wzr, [sp, #48]
    mov w1, #1
    ADDR x2, cl_master_tbl_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldr w1, [sp, #48]
    cbz w1, 80f
    ldr x0, [x19, #WC_CH_PAGER]
    add x2, sp, #56
    bl SYM(table_last)
    cbnz x0, 95f
    ldr x9, [sp, #56]
    cmp x9, #0
    cset x0, ne
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cl_fill_move_ctx(x0 = const ISSUE *iss, x1 = to_p, x2 = to_n, x3 = POLICY_MOVE_CTX *out, x4 = const STR *cmt_or_0)
// Populates POLICY_MOVE_CTX from `iss`. Returns 0 or NOT_MINE.
.p2align 2
cl_fill_move_ctx:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // iss
    mov x20, x1                     // to_p
    mov x21, x2                     // to_n
    mov x22, x3                     // out
    mov x23, x4                     // cmt_or_0

    // Zero POLICY_MOVE_CTX (192B)
    mov x9, #0
0:  add x10, x22, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #PMC_SIZE
    b.lo 0b

    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [x22, #PMC_ID]
    ldp x9, x10, [x19, #I_STATUS]
    stp x9, x10, [x22, #PMC_FROM]
    stp x20, x21, [x22, #PMC_TO]

    mov x0, x19
    mov x1, #I_TYPE
    add x2, x22, #PMC_TYPE
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    add x2, x22, #PMC_ACCEPT
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x19
    mov x1, #I_PREREQUISITES
    add x2, x22, #PMC_PREREQ
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x19
    mov x1, #I_DESCRIPTION
    add x2, x22, #PMC_DESC
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x19
    mov x1, #I_DESIGN
    add x2, x22, #PMC_DESIGN
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x19
    mov x1, #I_NOTES
    add x2, x22, #PMC_NOTES
    bl SYM(issue_text)
    cbnz x0, 95f

    ldr x9, [x19, #I_LABELS]
    ldr w10, [x19, #I_NLABELS]
    stp x9, x10, [x22, #PMC_LABELS]
    ldr w9, [x19, #I_PRIORITY]
    str x9, [x22, #PMC_PRIORITY]

    cbz x23, 80f
    ldp x9, x10, [x23]
    stp x9, x10, [x22, #PMC_COMMENT]
    mov x9, #1
    str x9, [x22, #PMC_HAS_CMT]

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Events scan state for cl_find_in_progress_actor (64B):
//   0..15:  STR target_id
//   16..23: int64_t best_sec
//   24..31: uint64_t best_ns
//   32..39: int64_t best_id
//   40..47: uint64_t has_best (0/1)
//   48..63: STR best_actor (trimmed)
.p2align 2
cl_ev_ip_cb:
    sub sp, sp, #384
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..295]  = DB_VAL vals[11] (264B)
    // [sp, #296..311] = STR trimmed
    // [sp, #312..327] = DATE d
    // [sp, #328..351] = char ts_z[24] (for 19-byte SQLite "YYYY-MM-DD HH:MM:SS" + 'Z')
    mov x19, x0                     // DB_ROW *row
    mov x20, x1                     // state *

    add x1, sp, #32
    mov x9, #0
0:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #264
    b.lo 0b
    mov x0, x19
    mov x2, #11
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 95f

    // col 1: issue_id (TEXT), ASCII-ci match target_id
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 80f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x20, #0]
    bl cl_str_eq_ci
    cbz x0, 80f

    // col 2: event_type == "status_changed"
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 80f
    ldp x0, x1, [sp, #(32 + 2 * DV_SIZE + DV_PTR)]
    ADDR x2, cl_s_status_chg
    mov x3, #14
    bl cl_str_eq
    cbz x0, 80f

    // col 5: new_value (TEXT), trimmed ASCII-ci == "in_progress"
    ldr x9, [sp, #(32 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 80f
    ldp x0, x1, [sp, #(32 + 5 * DV_SIZE + DV_PTR)]
    add x2, sp, #296
    bl cl_trim_utf8
    ldp x0, x1, [sp, #296]
    ADDR x2, cl_s_in_progress
    mov x3, #11
    bl cl_str_eq_ci
    cbz x0, 80f

    // col 7: created_at (TEXT) -> date_read (also accept SQLite 19-byte "YYYY-MM-DD HH:MM:SS" by appending 'Z')
    ldr x9, [sp, #(32 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 95f
    ldp x0, x1, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    add x2, sp, #312
    bl SYM(date_read)
    cbz x0, 45f
    ldp x1, x2, [sp, #(32 + 7 * DV_SIZE + DV_PTR)]
    cmp x2, #19
    b.ne 95f
    ldrb w9, [x1, #10]
    cmp w9, #' '
    b.ne 95f
    add x0, sp, #328
    bl cl_memcpy
    mov w9, #'Z'
    strb w9, [sp, #347]
    add x0, sp, #328
    mov x1, #20
    add x2, sp, #312
    bl SYM(date_read)
    cbnz x0, 95f

45: // Compare (d.sec, d.ns, rowid) > best
    ldr x9, [sp, #312]              // d.sec
    ldr w10, [sp, #320]             // d.ns
    ldr x11, [x19, #DR_ROWID]       // ev.id
    ldr x12, [x20, #40]             // has_best
    cbz x12, 50f
    ldr x13, [x20, #16]             // best_sec
    cmp x9, x13
    b.gt 50f
    b.lt 80f
    ldr x14, [x20, #24]             // best_ns
    cmp x10, x14
    b.hi 50f
    b.lo 80f
    ldr x15, [x20, #32]             // best_id
    cmp x11, x15
    b.le 80f

50: str x9, [x20, #16]
    str x10, [x20, #24]
    str x11, [x20, #32]
    mov x12, #1
    str x12, [x20, #40]
    // col 3: actor (TEXT) -> trim & copy into arena (since DB_ROW may point to page)
    stp xzr, xzr, [x20, #48]
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 80f
    ldp x0, x1, [sp, #(32 + 3 * DV_SIZE + DV_PTR)]
    add x2, sp, #296
    bl cl_trim_utf8
    ldp x9, x10, [sp, #296]
    cbz x10, 80f
    mov x0, x10
    bl SYM(arena_alloc)
    ldp x1, x2, [sp, #296]
    stp x0, x2, [x20, #48]
    bl cl_memcpy

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #384
    ret

// cl_find_in_progress_actor(x0 = const DB *db, x1 = const STR *issue_id, x2 = STR *actor_out) -> 0 or NOT_MINE.
.p2align 2
cl_find_in_progress_actor:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..95] = 64B state
    mov x19, x2
    stp xzr, xzr, [x19]
    cbz x0, 80f
    ldr w9, [x0, #DB_ROOT_EVENTS]
    cbz w9, 80f
    ldp x10, x11, [x1]
    stp x10, x11, [sp, #32]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    mov w1, w9
    ADDR x2, cl_ev_ip_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 95f
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x19]
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_collect_deferred_deps(x0 = const SET *set, x1 = const STR *target_id, x2 = STR **ptr_out, x3 = uint64_t *cnt_out)
// Collects IDs of non-wisp "deferred" issues having a "blocks" dependency on target_id.
.p2align 2
cl_collect_deferred_deps:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // set
    mov x20, x1                     // target_id
    mov x21, x2                     // ptr_out
    mov x22, x3                     // cnt_out
    str xzr, [x21]
    str xzr, [x22]

    ldp x23, x24, [x19, #S_ISSUES]  // all, N
    cbz x24, 99f
    mov x25, #0                     // arr (allocated lazily)
    mov x26, #0                     // cnt
    mov x27, #0                     // i
1:  cmp x27, x24
    b.hs 90f
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x23          // other
    ldp x0, x1, [x28, #I_STATUS]
    ADDR x2, cl_s_deferred
    mov x3, #8
    bl cl_str_eq_ci
    cbz x0, 8f
    ldr w9, [x28, #I_NDEPS]
    cbz w9, 8f
    ldr x10, [x28, #I_DEPS]
    mov x11, #0
2:  cmp x11, x9
    b.hs 8f
    stp x9, x10, [sp, #-32]!
    str x11, [sp, #16]
    add x12, x10, x11, lsl #7       // DEP_SIZE = 128
    ldp x0, x1, [x12, #D_TYPE]
    ADDR x2, cl_s_blocks
    mov x3, #6
    bl cl_str_eq_ci
    cbz x0, 3f
    ldr x10, [sp, #8]
    ldr x11, [sp, #16]
    add x12, x10, x11, lsl #7
    ldp x0, x1, [x12, #D_TARGET]
    ldp x2, x3, [x20]
    bl cl_str_eq_ci
3:  ldr x11, [sp, #16]
    ldp x9, x10, [sp], #32
    cbnz x0, 4f
    add x11, x11, #1
    b 2b
4:  cbnz x25, 5f
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    mov x25, x0
5:  ldp x9, x10, [x28, #I_ID]
    add x11, x25, x26, lsl #4
    stp x9, x10, [x11]
    add x26, x26, #1
8:  add x27, x27, #1
    b 1b
90: str x25, [x21]
    str x26, [x22]
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cl_check_capacity(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx, x2 = const ISSUE **issues, x3 = how many, x4 = const STR *to_st, x5 = the attribution's flags)
// -> 0 (the soft limits that were reached are in ctx), the status of an error that is said, or NOT_MINE
.p2align 2
cl_check_capacity:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..127] = CAPQ
    mov x19, x1
    str x0, [sp, #(32 + CQ_WC)]
    ldr x9, [x19, #CCX_POLICY]
    str x9, [sp, #(32 + CQ_POLICY)]
    ldr x9, [x19, #CCX_LINE]
    stp x9, x5, [sp, #(32 + CQ_LINE)]
    add x9, x19, #CCX_ACTOR
    ldr x10, [x19, #CCX_NOW]
    stp x9, x10, [sp, #(32 + CQ_ACTOR)]
    stp x2, x3, [sp, #(32 + CQ_ISSUES)]
    str x4, [sp, #(32 + CQ_TO)]
    add x0, sp, #32
    bl SYM(capacity_check)
    ldp x9, x10, [sp, #(32 + CQ_WARNS)]
    stp x9, x10, [x19, #CCX_WARNS]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// cl_end_object(x0 = const CL_CTX *ctx): the end of an object whose last member is a list, perhaps with the soft limits behind it
.p2align 2
cl_end_object:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    CPUT cl_j_rbr
    ldp x0, x1, [x19, #CCX_WARNS]
    bl SYM(capacity_json)
    CPUT cl_j_brace_nl
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_check_close_phase_a(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx, x2 = CL_CAND *cands, x3 = uint64_t ncands)
// Runs close_policy checks on all closable candidates (collecting bypassed gates in ctx->CCX_CAND_GATES).
// Returns 0 ok, >0 emitted POLICY_VIOLATION, or NOT_MINE.
.p2align 2
cl_check_close_phase_a:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = POLICY_MOVE_CTX (192B)
    // [sp, #288..359] = POLICY_CLOSE_CTX (72B)
    // [sp, #360..375] = { STR *byp_ptr; u64 byp_cnt }
    // [sp, #376..383] = is_recorded (0/1)
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    mov x21, x2                     // cands
    mov x22, x3                     // ncands

    ldr x23, [x20, #CCX_POLICY]
    cbz x23, 80f

    // Allocate CCX_CAND_GATES[ncands] (16B each: ptr, cnt)
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [x20, #CCX_CAND_GATES]
    mov x24, x0                     // cand_gates

    mov x0, x23
    bl SYM(policy_is_close_recorded)
    str x0, [sp, #376]
    cbz x0, 80f                     // no close_policy/required_fields/gates active

    mov x25, #0                     // ci
10: cmp x25, x22
    b.hs 80f
    add x26, x21, x25, lsl #6       // &cands[ci]
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 19f

    ldr x9, [x26, #CC_SET_IDX]
    ldr x10, [x19, #WC_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x27, x9, x11, x10          // ISSUE *iss

    mov x0, x27
    ADDR x1, cl_s_closed
    mov x2, #6
    add x3, sp, #96
    mov x4, #0
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_TCMT, 11f
    add x4, x20, #CCX_TCMT_RAW
11: bl cl_fill_move_ctx
    cbnz x0, 95f

    // Fill POLICY_CLOSE_CTX at [sp, #288..359]
    add x9, sp, #96
    str x9, [sp, #(288 + PLC_MOVE)]
    stp xzr, xzr, [sp, #(288 + PLC_REASON)]
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_REASON, 12f
    ldp x9, x10, [x20, #CCX_REASON]
    stp x9, x10, [sp, #(288 + PLC_REASON)]
12: ldp x9, x10, [x20, #CCX_ACTOR]
    stp x9, x10, [sp, #(288 + PLC_ACTOR)]
    stp xzr, xzr, [sp, #(288 + PLC_IP_ACTOR)]
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 13f
    ldr x0, [x19, #WC_CH_DB]
    add x1, x27, #I_ID
    add x2, sp, #(288 + PLC_IP_ACTOR)
    bl cl_find_in_progress_actor
    cbnz x0, 95f
13: ldr x0, [x19, #WC_SET]
    add x1, x27, #I_ID
    add x2, sp, #(288 + PLC_DEF_DEPS)
    add x3, sp, #(288 + PLC_NDEF_DEPS)
    bl cl_collect_deferred_deps

    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_BYPASS, 15f
    stp xzr, xzr, [sp, #360]
    mov x0, x23
    add x1, sp, #288
    add x2, sp, #360
    add x3, sp, #368
    bl SYM(policy_check_close)
    cbnz x0, 99f
    ldp x9, x10, [sp, #360]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    b 19f
15: mov x0, x23
    add x1, sp, #288
    mov x2, #0
    mov x3, #0
    bl SYM(policy_check_close)
    cbnz x0, 99f
19: add x25, x25, #1
    b 10b

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// int64_t close_weighed(const CLOSEQ *question): `close_policy` alone, for one issue (closeq.h)
FN(close_weighed)
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..223]  = POLICY_MOVE_CTX (192B)
    // [sp, #224..295] = POLICY_CLOSE_CTX (72B)
    mov x19, x0
    ldr x0, [x19, #KQ_ISSUE]
    ADDR x1, cl_s_closed
    mov x2, #6
    add x3, sp, #32
    mov x4, #0
    bl cl_fill_move_ctx
    cbnz x0, 8f
    add x20, sp, #224
    add x9, sp, #32
    str x9, [x20, #PLC_MOVE]
    ldp x9, x10, [x19, #KQ_REASON]
    stp x9, x10, [x20, #PLC_REASON]
    ldp x9, x10, [x19, #KQ_ACTOR]
    stp x9, x10, [x20, #PLC_ACTOR]
    ldr x0, [x19, #KQ_DB]
    ldr x1, [x19, #KQ_ISSUE]
    add x1, x1, #I_ID
    add x2, x20, #PLC_IP_ACTOR
    bl cl_find_in_progress_actor
    cbnz x0, 8f
    ldr x0, [x19, #KQ_SET]
    ldr x1, [x19, #KQ_ISSUE]
    add x1, x1, #I_ID
    add x2, x20, #PLC_DEF_DEPS
    add x3, x20, #PLC_NDEF_DEPS
    bl cl_collect_deferred_deps
    ldr x0, [x19, #KQ_POLICY]
    mov x1, x20
    ldr x2, [x19, #KQ_WORDS]
    cbz x2, 1f
    bl SYM(policy_close_words)
    b 9f
1:  mov x3, #0
    bl SYM(policy_check_close)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret
END(close_weighed)

// cl_join_passed({STR*, u64} *first, const {STR*, u64} *second): the gates of both, and behind them the messages of both, become `first`
.p2align 2
cl_join_passed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]
    add x0, x9, x10
    lsl x0, x0, #5
    bl SYM(arena_alloc)
    mov x13, x0
    ldp x9, x10, [x19]
    ldp x11, x12, [x20]
    str x0, [x19]
    add x0, x10, x12
    str x0, [x19, #8]
    mov x3, #2                      // the gates, then the messages
1:  mov x2, x10
2:  cbz x2, 3f
    ldp x0, x1, [x9]
    stp x0, x1, [x13]
    add x9, x9, #16
    add x13, x13, #16
    sub x2, x2, #1
    b 2b
3:  mov x2, x12
4:  cbz x2, 5f
    ldp x0, x1, [x11]
    stp x0, x1, [x13]
    add x11, x11, #16
    add x13, x13, #16
    sub x2, x2, #1
    b 4b
5:  sub x3, x3, #1
    cbnz x3, 1b
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_say_bypass(CL_CTX *ctx, const CL_CAND *cands, uint64_t ncands) -> 0, or NOT_MINE
// br warns of each issue that it closes against the policy, before it changes anything. On a terminal that stands in the answer (CCX_BYP_TEXT)
//   x19 ctx  x20 cands  x21 how many  x22 number  x23 CC  x24 g_ctx  x25 the messages  x26 how many  x27 TXT  x28 CTX_OUT_LEN before it
.p2align 2
cl_say_bypass:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = STR, the whole warning  [sp, #112] = number of a message  [sp, #120] = CTX_OUT_LEN before one warning
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #CCX_CAND_GATES]
    cbz x9, 8f
    ldr x9, [x19, #CCX_BYP_SAID]
    cbnz x9, 8f
    mov x9, #1
    str x9, [x19, #CCX_BYP_SAID]
    ldr x9, [x19, #CCX_FLAGS]
    tst x9, #(CLF_IS_JSON | CLF_IS_TOON | CLF_IS_QUIET)
    b.ne 8f
    ADDR x24, SYM(g_ctx)
    ldr x28, [x24, #CTX_OUT_LEN]
    mov x22, #0
1:  cmp x22, x21
    b.hs 6f
    add x23, x20, x22, lsl #6
    ldr x9, [x19, #CCX_CAND_GATES]
    add x9, x9, x22, lsl #4
    ldp x25, x26, [x9]
    add x22, x22, #1
    ldr x9, [x23, #CC_CLOSABLE]
    cbz x9, 1b
    cbz x26, 1b
    bl SYM(error_is_json)
    cbnz x0, 9f
    add x25, x25, x26, lsl #4
    ldr x9, [x24, #CTX_OUT_LEN]
    str x9, [sp, #120]
    CPUT cl_b_closing
    ldp x0, x1, [x23, #CC_ID]
    bl SYM(out_bytes)
    CPUT cl_b_despite
    cmp x26, #1
    b.ne 2f
    ldp x0, x1, [x25]
    bl SYM(out_bytes)
    b 4f
2:  mov x0, x26
    bl SYM(out_u64)
    CPUT cl_b_fired
    str xzr, [sp, #112]
3:  ldr x9, [sp, #112]
    cmp x9, x26
    b.hs 4f
    CPUT cl_b_item
    ldr x9, [sp, #112]
    add x10, x25, x9, lsl #4
    add x9, x9, #1
    str x9, [sp, #112]
    ldp x0, x1, [x10]
    bl SYM(out_bytes)
    b 3b
4:  ldr x0, [sp, #120]
    add x1, sp, #96
    bl SYM(out_taken)
    ldr x9, [x19, #CCX_FLAGS]
    tbnz x9, #CLB_IS_RICH, 5f
    CPUT cl_b_warning
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_nl
    b 1b
5:  add x0, sp, #96
    bl SYM(warning_rich)
    b 1b
6:  ldr x9, [x24, #CTX_OUT_LEN]
    cmp x9, x28
    b.eq 8f
    mov x0, x28
    ldr x9, [x19, #CCX_FLAGS]
    tbnz x9, #CLB_IS_RICH, 7f
    bl SYM(out_as_note)
    b 8f
7:  add x1, x19, #CCX_BYP_TEXT
    bl SYM(out_taken)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// cl_check_close_phase_b(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx, x2 = CL_CAND *cands, x3 = uint64_t ncands)
// Runs workflow transition/required_fields/gates checks on closable cands; merges bypassed gates into CCX_CAND_GATES.
// Returns 0 ok, >0 emitted error, or NOT_MINE.
.p2align 2
cl_check_close_phase_b:
    sub sp, sp, #336
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = POLICY_MOVE_CTX (192B)
    // [sp, #288..303] = { STR *byp_mv; u64 nbyp_mv }
    // [sp, #304..311] = pm_flags
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    mov x21, x2                     // cands
    mov x22, x3                     // ncands

    ldr x23, [x20, #CCX_POLICY]
    cbz x23, 80f

    // Resolve gate_result_history root once if workflow.gates non-empty (checked per closable issue!)
    mov x24, #0
    ldr x9, [x20, #CCX_FLAGS]
    tbnz x9, #CLB_BYPASS, 1f
    orr x24, x24, #PMF_CHECK_GRAPH
1:  str wzr, [sp, #304]             // ghist_root = 0
    mov x0, x23
    bl SYM(policy_has_gates)
    cbz x0, 2f
    mov x0, x19
    ADDR x1, cl_s_ghist
    mov x2, #19
    bl cl_table_root
    tbnz x0, #63, 95f
    str w0, [sp, #304]
2:  ldr x0, [x19, #WC_CH_DB]
    bl SYM(policy_results_in)

    mov x25, #0                     // ci
10: cmp x25, x22
    b.hs 40f
    add x26, x21, x25, lsl #6       // &cands[ci]
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 39f

    ldr x9, [x26, #CC_SET_IDX]
    ldr x10, [x19, #WC_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x27, x9, x11, x10          // iss

    mov x0, x27
    ADDR x1, cl_s_closed
    mov x2, #6
    add x3, sp, #96
    mov x4, #0
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_TCMT, 11f
    add x4, x20, #CCX_TCMT_RAW
11: bl cl_fill_move_ctx
    cbnz x0, 95f

    mov x0, x19
    ldr w1, [sp, #304]
    add x2, x27, #I_ID
    bl cl_ghist_has_issue
    tbnz x0, #63, 95f
    mov x9, x24
    cbz x0, 12f
    orr x9, x9, #PMF_HAS_DB_GATE_HISTORY
12: str w9, [sp, #308]

    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_BYPASS, 30f

    // Bypass mode: collect required_fields + gates without PMF_CHECK_GRAPH, append to CCX_CAND_GATES[ci]
    stp xzr, xzr, [sp, #288]
    mov x0, x23
    add x1, sp, #96
    ldr w2, [sp, #308]
    add x3, sp, #288
    add x4, sp, #296
    bl SYM(policy_check_move)
    cbnz x0, 99f

    ldr x28, [x20, #CCX_CAND_GATES]
    add x28, x28, x25, lsl #4       // &cand_gates[ci]
    ldp x9, x10, [x28]              // old_ptr, old_cnt
    ldp x11, x12, [sp, #288]        // mv_ptr, mv_cnt
    cbz x12, 39f
    cbnz x10, 22f
    stp x11, x12, [x28]
    b 39f
22: mov x0, x28
    add x1, sp, #288
    bl cl_join_passed
    b 39f

30: mov x0, x23
    add x1, sp, #96
    ldr w2, [sp, #308]
    mov x3, #0
    mov x4, #0
    bl SYM(policy_check_move)
    cbnz x0, 99f

39: add x25, x25, #1
    b 10b

40:
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #336
    ret

// cl_check_reopen_policy(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx, x2 = const uint64_t *shut_idx, x3 = uint64_t nshut)
// Enforces workflow policy + capacity for `br reopen` on shut_idx[0..nshut-1].
// Returns 0 ok, >0 emitted error, or NOT_MINE.
.p2align 2
cl_check_reopen_policy:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = POLICY_MOVE_CTX (192B)
    // [sp, #288..303] = STR "open"
    // [sp, #304..311] = pm_flags
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x23, [x20, #CCX_POLICY]
    cbz x23, 80f

    mov x24, #PMF_CHECK_GRAPH
    str wzr, [sp, #304]             // ghist_root = 0
    mov x0, x23
    bl SYM(policy_has_gates)
    cbz x0, 2f
    mov x0, x19
    ADDR x1, cl_s_ghist
    mov x2, #19
    bl cl_table_root
    tbnz x0, #63, 95f
    str w0, [sp, #304]
2:  ldr x0, [x19, #WC_CH_DB]
    bl SYM(policy_results_in)
    mov x25, #0
10: cmp x25, x22
    b.hs 60f
    ldr x9, [x21, x25, lsl #3]
    ldr x10, [x19, #WC_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x26, x9, x11, x10

    mov x0, x26
    ADDR x1, cl_s_open
    mov x2, #4
    add x3, sp, #96
    mov x4, #0
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_REASON, 11f
    add x4, x20, #CCX_TCMT_RAW
11: bl cl_fill_move_ctx
    cbnz x0, 95f

    mov x0, x19
    ldr w1, [sp, #304]
    add x2, x26, #I_ID
    bl cl_ghist_has_issue
    tbnz x0, #63, 95f
    mov x2, x24
    cbz x0, 12f
    orr x2, x2, #PMF_HAS_DB_GATE_HISTORY
12: mov x0, x23
    add x1, sp, #96
    mov x3, #0
    mov x4, #0
    bl SYM(policy_check_move)
    cbnz x0, 99f

    add x25, x25, #1
    b 10b

60: // then all of them together
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x2, x0
    ldr x10, [x19, #WC_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    mov x9, #0
61: cmp x9, x22
    b.hs 62f
    ldr x12, [x21, x9, lsl #3]
    madd x12, x12, x11, x10
    str x12, [x2, x9, lsl #3]
    add x9, x9, #1
    b 61b
62: ADDR x9, cl_s_open
    mov x10, #4
    stp x9, x10, [sp, #288]
    mov x0, x19
    mov x1, x20
    mov x3, x22
    add x4, sp, #288
    mov x5, #3
    bl cl_check_capacity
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
    add sp, sp, #320
    ret

// ============================================================================
// `br close` write_run callback & command entry
// ============================================================================

// cl_close_cb(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status (>0).
.p2align 2
cl_close_cb:
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #384..447] = STR attr4[4] (64B)
    // Stack slots (all < 384):
    //   [sp, #96..143]  = ID_RES (48B)
    //   [sp, #144]      = uint64_t *res_idx (array of resolved SET indices)
    //   [sp, #152]      = STR *res_ids (array of resolved canonical IDs)
    //   [sp, #160]      = CL_SKIP *skips
    //   [sp, #168]      = uint64_t nskips
    //   [sp, #176]      = CL_CAND *cands
    //   [sp, #184]      = uint64_t ncands
    //   [sp, #192]      = uint64_t total_children / scratch
    //   [sp, #200]      = uint64_t open_children / scratch
    //   [sp, #208..223] = STR scratch1 (or dot_unreq ptr/cnt)
    //   [sp, #224..239] = STR scratch2 (or dot_req ptr/cnt)
    //   [sp, #240..255] = STR scratch3 (or blks ptr/cnt)
    //   [sp, #256..351] = COMMENT new_cmt (96B)
    //   [sp, #352..359] = uint64_t new_cmt_id
    //   [sp, #360..367] = WISH *wish
    //   [sp, #368..375] = uint64_t nplanned / scratch
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    // policy.yaml first (warns of unknown keys once; an invalid one ends it): `br` has read it with the database, before it looks at the command
    ldr x0, [x20, #CCX_SETUP]
    add x1, x20, #CCX_POLICY
    bl SYM(policy_load)
    cbnz x0, .ccb_ret
    ldr x0, [x20, #CCX_PRE_ERR_F]
    cbz x0, 1f
    ldp x1, x2, [x20, #CCX_PRE_ERR_M]
    bl SYM(error_validation)
    b .ccb_ret
1:

    // Sync clock and actor from wc->change into ctx
    ldr x9, [x19, #WC_CH_NOW]
    ldr w10, [x19, #(WC_CH_NOW + 8)]
    str x9, [x20, #CCX_NOW]
    str w10, [x20, #(CCX_NOW + 8)]
    str wzr, [x20, #(CCX_NOW + 12)]
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x20, #CCX_ACTOR]
    add x0, x20, #CCX_NOW
    add x1, x20, #CCX_NOW_STR
    bl SYM(write_date_str)
    add x0, x20, #CCX_NOW_STR
    add x1, x20, #CCX_NOW_PLUS
    bl cl_date_plus_str
    // Whole-second timestamp for transition comments
    ldr x9, [x20, #CCX_NOW]
    str x9, [sp, #208]
    str xzr, [sp, #216]
    add x0, sp, #208
    add x1, x20, #CCX_WHOLE_NOW
    bl SYM(write_date_str)

    ldr x21, [x19, #WC_SET]         // SET *set
    ldr x22, [x20, #CCX_NRAW_IDS]   // nids

    // ---- Step 1: resolve all raw IDs via id_resolve ----
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #144]              // res_idx
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [sp, #152]              // res_ids
    mov x23, #0                     // i
10: cmp x23, x22
    b.hs 15f
    ldr x9, [x20, #CCX_RAW_IDS]
    add x9, x9, x23, lsl #4
    ldp x2, x3, [x9]                // raw_id.p, raw_id.n
    mov x0, x21                     // set
    ldr x1, [x20, #CCX_SETUP]
    add x1, x1, #SU_PREFIX
    add x4, sp, #96                 // ID_RES *
    bl SYM(id_resolve)
    cbz x0, 11f
    // Emit id_emit_error(rc, &ID_RES) on first unresolved ID
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .ccb_ret
11: ldr x9, [sp, #(96 + IDR_INDEX)]
    ldr x10, [sp, #144]
    str x9, [x10, x23, lsl #3]
    // Canonical ID from set->issues[idx]
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x10, x9, x11, x10
    ldp x11, x12, [x10, #I_ID]
    ldr x13, [sp, #152]
    add x13, x13, x23, lsl #4
    stp x11, x12, [x13]
    add x23, x23, #1
    b 10b

15: // Policy allow_bypass right after ID resolution
    ldr x9, [x20, #CCX_POLICY]
    cbz x9, 155f
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_BYPASS, 155f
    mov x0, x9
    bl SYM(policy_allow_bypass)
    cbnz x0, 155f
    ADDR x0, cl_f_bypass_pol
    ADDR x1, cl_e_byp_dis
    mov x2, #cl_e_byp_dis_len
    bl SYM(error_validation)
    b .ccb_ret
155:
    // ---- Step 2: load blocked_issues_cache if DB mode uses it ----
    mov x0, x20
    bl cl_load_waits
    cbnz x0, .ccb_ret

    // Allocate skips[nids] and cands[nids]
    lsl x0, x22, #5                 // * 32
    bl SYM(arena_alloc)
    str x0, [sp, #160]
    str xzr, [sp, #168]
    lsl x0, x22, #6                 // * 64
    bl SYM(arena_alloc)
    str x0, [sp, #176]
    str xzr, [sp, #184]

    // ---- Step 3: Phase 1 per-ID eligibility (terminal, formal children, dotted children, blockers) ----
    mov x23, #0                     // i = 0..nids-1
20: cmp x23, x22
    b.hs 40f
    ldr x9, [sp, #144]
    ldr x24, [x9, x23, lsl #3]      // idx in set
    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x25, x24, x10, x9          // ISSUE *it

    // 3a. Terminal status? -> skip "already <status>"
    ldp x0, x1, [x25, #I_STATUS]
    bl cl_is_terminal
    cbz x0, 22f
    ADDR x9, cl_sk_already
    mov x10, #cl_sk_already_len
    stp x9, x10, [sp, #208]
    ldp x9, x10, [x25, #I_STATUS]
    stp x9, x10, [sp, #224]
    add x0, sp, #208
    mov x1, #2
    add x2, sp, #240
    bl cl_cat
    ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CS_ID]
    ldp x12, x13, [sp, #240]
    stp x12, x13, [x11, #CS_WHY]
    add x10, x10, #1
    str x10, [sp, #168]
    b 39f

22: // If --force, skip all dependency & child checks
    ldr x9, [x20, #CCX_FLAGS]
    tbnz x9, #CLB_FORCE, 37f

    // 3b. Formal parent-child open children (S16.3)
    str xzr, [sp, #192]             // total = 0
    str xzr, [sp, #200]             // open = 0
    ldp x26, x27, [x21, #S_ISSUES]  // all_issues, N
    mov x28, #0                     // j
23: cmp x28, x27
    b.hs 25f
    mov x9, #ISSUE_SIZE
    madd x10, x28, x9, x26          // other
    ldr w11, [x10, #I_BITS]
    tst w11, #IB_TEMPLATE
    b.ne 245f
    ldr w11, [x10, #I_NDEPS]
    cbz w11, 245f
    // Save other ptr in [sp, #208], dep_ptr in [sp, #216], dep_rem in [sp, #224]
    str x10, [sp, #208]
    ldr x12, [x10, #I_DEPS]
    str x12, [sp, #216]
    str x11, [sp, #224]
24: ldr x11, [sp, #224]
    cbz x11, 245f
    ldr x12, [sp, #216]
    ldp x0, x1, [x12, #D_TYPE]
    bl SYM(link_kind)
    cmp x0, #2                      // parent-child
    b.ne 242f
    ldr x12, [sp, #216]
    ldp x0, x1, [x12, #D_TARGET]
    ldp x2, x3, [x25, #I_ID]
    bl cl_str_eq
    cbz x0, 242f
    // other is a formal child of it!
    ldr x9, [sp, #192]
    add x9, x9, #1
    str x9, [sp, #192]
    ldr x10, [sp, #208]
    ldp x0, x1, [x10, #I_STATUS]
    bl cl_is_terminal
    cbnz x0, 245f                   // count child once
    ldr x9, [sp, #200]
    add x9, x9, #1
    str x9, [sp, #200]
    b 245f
242:
    ldr x12, [sp, #216]
    add x12, x12, #DEP_SIZE
    str x12, [sp, #216]
    ldr x11, [sp, #224]
    sub x11, x11, #1
    str x11, [sp, #224]
    b 24b
245:
    add x28, x28, #1
    b 23b

25: ldr x9, [sp, #200]              // open > 0?
    cbz x9, 26f
    // Build "<label> has <open>/<total> open children (use --force to close anyway)"
    mov x0, #(6 * 16)
    bl SYM(arena_alloc)
    mov x26, x0                     // parts[6]
    mov x0, x25
    bl cl_is_epic
    cbz x0, 251f
    ADDR x9, cl_sk_epic
    mov x10, #cl_sk_epic_len
    b 252f
251:
    ADDR x9, cl_sk_parent
    mov x10, #cl_sk_parent_len
252:
    stp x9, x10, [x26, #0]
    ADDR x9, cl_sk_has
    mov x10, #cl_sk_has_len
    stp x9, x10, [x26, #16]
    ldr x0, [sp, #200]
    add x1, x26, #32
    bl cl_u64_str
    ADDR x9, cl_sk_slash
    mov x10, #1
    stp x9, x10, [x26, #48]
    ldr x0, [sp, #192]
    add x1, x26, #64
    bl cl_u64_str
    ADDR x9, cl_sk_open_ch
    mov x10, #cl_sk_open_ch_len
    stp x9, x10, [x26, #80]
    mov x0, x26
    mov x1, #6
    add x2, sp, #240
    bl cl_cat
    ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CS_ID]
    ldp x12, x13, [sp, #240]
    stp x12, x13, [x11, #CS_WHY]
    add x10, x10, #1
    str x10, [sp, #168]
    b 39f

26: // 3c. Dot-notation open children (S16.4): split into dot_unreq and dot_req
    stp xzr, xzr, [sp, #208]        // dot_unreq (ptr, cnt)
    stp xzr, xzr, [sp, #224]        // dot_req (ptr, cnt)
    ldp x26, x27, [x21, #S_ISSUES]
    cbz x27, 29f
    // Allocate worst-case arrays only lazily if first dotted child found (usually 0!)
    mov x28, #0                     // j
27: cmp x28, x27
    b.hs 29f
    mov x9, #ISSUE_SIZE
    madd x10, x28, x9, x26          // other
    ldr w11, [x10, #I_BITS]
    tst w11, #IB_TEMPLATE
    b.ne 28f
    ldp x0, x1, [x25, #I_ID]        // parent id
    ldp x2, x3, [x10, #I_ID]        // other id
    bl cl_is_dotted_child
    cbz x0, 28f
    mov x9, #ISSUE_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x10, #I_STATUS]
    bl cl_is_active
    cbz x0, 28f
    // Active non-template dotted child! Check if in res_ids
    mov x9, #ISSUE_SIZE
    madd x10, x28, x9, x26
    ldp x0, x1, [x10, #I_ID]
    ldr x2, [sp, #152]
    mov x3, x22
    bl cl_str_among
    cbz x0, 275f
    // Add to dot_req
    ldr x9, [sp, #224]
    cbnz x9, 272f
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    str x0, [sp, #224]
    mov x9, x0
272:
    ldr x10, [sp, #232]
    mov x11, #ISSUE_SIZE
    madd x12, x28, x11, x26
    ldp x13, x14, [x12, #I_ID]
    add x15, x9, x10, lsl #4
    stp x13, x14, [x15]
    add x10, x10, #1
    str x10, [sp, #232]
    b 28f
275:
    // Add to dot_unreq
    ldr x9, [sp, #208]
    cbnz x9, 276f
    lsl x0, x27, #4
    bl SYM(arena_alloc)
    str x0, [sp, #208]
    mov x9, x0
276:
    ldr x10, [sp, #216]
    mov x11, #ISSUE_SIZE
    madd x12, x28, x11, x26
    ldp x13, x14, [x12, #I_ID]
    add x15, x9, x10, lsl #4
    stp x13, x14, [x15]
    add x10, x10, #1
    str x10, [sp, #216]
28: add x28, x28, #1
    b 27b

29: ldr x26, [sp, #216]             // dot_unreq cnt
    cbz x26, 32f
    ldr x0, [sp, #208]
    mov x1, x26
    bl cl_sort_dedup_strs
    mov x26, x0
    str x26, [sp, #216]
    // Build "<label> has <N> open dot-notation child issue(s): <prev>[<more>] (use --force to close anyway)"
    mov x27, #5
    cmp x26, x27
    csel x27, x26, x27, lo          // prev_n = min(N, 5)
    ldr x0, [sp, #208]
    mov x1, x27
    ADDR x2, cl_sk_commasp
    mov x3, #2
    add x4, sp, #240                // prev STR
    bl cl_join_strs

    mov x0, #(9 * 16)
    bl SYM(arena_alloc)
    mov x28, x0                     // parts[9]
    mov x0, x25
    bl cl_is_epic
    cbz x0, 291f
    ADDR x9, cl_sk_epic
    mov x10, #cl_sk_epic_len
    b 292f
291:
    ADDR x9, cl_sk_parent
    mov x10, #cl_sk_parent_len
292:
    stp x9, x10, [x28, #0]
    ADDR x9, cl_sk_has
    mov x10, #cl_sk_has_len
    stp x9, x10, [x28, #16]
    mov x0, x26
    add x1, x28, #32
    bl cl_u64_str
    ADDR x9, cl_sk_dot1
    mov x10, #cl_sk_dot1_len
    stp x9, x10, [x28, #48]
    ldp x9, x10, [sp, #240]         // prev
    stp x9, x10, [x28, #64]
    mov x27, #5                     // nparts so far
    cmp x26, #5
    b.ls 295f
    ADDR x9, cl_sk_more_c
    mov x10, #cl_sk_more_c_len
    stp x9, x10, [x28, #80]
    sub x0, x26, #5
    add x1, x28, #96
    bl cl_u64_str
    ADDR x9, cl_sk_more_end
    mov x10, #cl_sk_more_end_len
    stp x9, x10, [x28, #112]
    mov x27, #8
295:
    ADDR x9, cl_sk_dot2
    mov x10, #cl_sk_dot2_len
    add x11, x28, x27, lsl #4
    stp x9, x10, [x11]
    add x27, x27, #1
    mov x0, x28
    mov x1, x27
    add x2, sp, #240
    bl cl_cat
    ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CS_ID]
    ldp x12, x13, [sp, #240]
    stp x12, x13, [x11, #CS_WHY]
    add x10, x10, #1
    str x10, [sp, #168]
    b 39f

32: // 3d. Close blockers (cached or live) + dot_req -> split into internal & external
    stp xzr, xzr, [sp, #240]        // blks (ptr, cnt)
    ldr x9, [x20, #CCX_USE_CACHE]
    cbz x9, 325f
    mov x0, x20
    ldp x1, x2, [x25, #I_ID]
    add x3, sp, #240
    add x4, sp, #248
    bl cl_cached_close_blockers
    b 33f
325:
    mov x0, x21
    mov x1, x25
    add x2, sp, #240
    add x3, sp, #248
    bl cl_live_close_blockers

33: // Merge blks + dot_req into one sorted deduped list
    ldr x26, [sp, #248]             // nblks
    ldr x27, [sp, #232]             // ndot_req
    add x28, x26, x27               // total
    cbz x28, 37f
    lsl x0, x28, #4
    bl SYM(arena_alloc)
    mov x9, x0                      // merged
    str x9, [sp, #192]
    cbz x26, 331f
    ldr x1, [sp, #240]
    lsl x2, x26, #4
    bl cl_memcpy
331:
    cbz x27, 332f
    ldr x0, [sp, #192]
    add x0, x0, x26, lsl #4
    ldr x1, [sp, #224]
    lsl x2, x27, #4
    bl cl_memcpy
332:
    ldr x0, [sp, #192]
    mov x1, x28
    bl cl_sort_dedup_strs
    mov x28, x0                     // unique sorted blocker count

    // Allocate internal[x28] and external[x28]
    lsl x0, x28, #5                 // two arrays of x28*16
    bl SYM(arena_alloc)
    mov x26, x0                     // int_arr
    add x27, x0, x28, lsl #4        // ext_arr
    str xzr, [sp, #200]             // int_cnt
    str xzr, [sp, #208]             // ext_cnt
    mov x9, #0
    str x9, [sp, #216]              // bi = 0
34: ldr x9, [sp, #216]
    cmp x9, x28
    b.hs 35f
    ldr x10, [sp, #192]
    add x10, x10, x9, lsl #4
    ldp x0, x1, [x10]
    ldr x2, [sp, #152]              // res_ids
    mov x3, x22                     // nids
    bl cl_str_among
    ldr x9, [sp, #216]
    ldr x10, [sp, #192]
    add x10, x10, x9, lsl #4
    ldp x11, x12, [x10]
    cbz x0, 345f
    ldr x13, [sp, #200]
    add x14, x26, x13, lsl #4
    stp x11, x12, [x14]
    add x13, x13, #1
    str x13, [sp, #200]
    b 346f
345:
    ldr x13, [sp, #208]
    add x14, x27, x13, lsl #4
    stp x11, x12, [x14]
    add x13, x13, #1
    str x13, [sp, #208]
346:
    add x9, x9, #1
    str x9, [sp, #216]
    b 34b

35: // Append candidate with (int_arr, int_cnt, ext_arr, ext_cnt)
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
    add x11, x9, x10, lsl #6        // &cands[ncands]
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CC_ID]
    str x24, [x11, #CC_SET_IDX]
    ldr x12, [sp, #200]
    stp x26, x12, [x11, #CC_INT_PTR]
    ldr x12, [sp, #208]
    stp x27, x12, [x11, #CC_EXT_PTR]
    add x10, x10, #1
    str x10, [sp, #184]
    b 39f

37: // Candidate with no blockers (--force or 0 blockers)
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
    add x11, x9, x10, lsl #6
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CC_ID]
    str x24, [x11, #CC_SET_IDX]
    stp xzr, xzr, [x11, #CC_INT_PTR]
    stp xzr, xzr, [x11, #CC_EXT_PTR]
    add x10, x10, #1
    str x10, [sp, #184]

39: add x23, x23, #1
    b 20b

    // ---- Step 4: Phase 2 batch-closable fixed point ----
40: ldr x23, [sp, #176]             // cands
    ldr x24, [sp, #184]             // ncands
    str xzr, [sp, #368]             // nplanned = 0
    cbz x24, 50f
    // Init: closable = (ext_cnt == 0)
    mov x9, #0
41: cmp x9, x24
    b.hs 42f
    add x10, x23, x9, lsl #6
    ldr x11, [x10, #CC_EXT_CNT]
    cmp x11, #0
    cset x11, eq
    str x11, [x10, #CC_CLOSABLE]
    add x9, x9, #1
    b 41b

42: // Fixed point: remove any closable cand whose internal blocker is not closable
    str xzr, [sp, #192]             // removed = 0
    mov x25, #0                     // ci
43: cmp x25, x24
    b.hs 46f
    add x26, x23, x25, lsl #6       // &cands[ci]
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 45f
    ldp x27, x28, [x26, #CC_INT_PTR]
    mov x9, #0                      // bi
    str x9, [sp, #200]
44: ldr x9, [sp, #200]
    cmp x9, x28
    b.hs 45f
    add x10, x27, x9, lsl #4        // &internal[bi]
    // Check if internal[bi] is closable in cands[]
    mov x11, #0                     // cj
    str x11, [sp, #208]
441:
    ldr x11, [sp, #208]
    cmp x11, x24
    b.hs 445f                       // not closable -> drop ci!
    add x12, x23, x11, lsl #6
    ldr x13, [x12, #CC_CLOSABLE]
    cbz x13, 442f
    ldp x0, x1, [x12, #CC_ID]
    ldr x9, [sp, #200]
    add x10, x27, x9, lsl #4
    ldp x2, x3, [x10]
    bl cl_str_eq
    cbnz x0, 444f                   // found closable!
442:
    ldr x11, [sp, #208]
    add x11, x11, #1
    str x11, [sp, #208]
    b 441b
444:
    ldr x9, [sp, #200]
    add x9, x9, #1
    str x9, [sp, #200]
    b 44b
445:
    str xzr, [x26, #CC_CLOSABLE]
    mov x9, #1
    str x9, [sp, #192]
45: add x25, x25, #1
    b 43b
46: ldr x9, [sp, #192]
    cbnz x9, 42b

    // Append non-closable cands to skips[] and count planned
    str xzr, [sp, #368]             // nplanned = 0
    mov x25, #0
47: cmp x25, x24
    b.hs 50f
    add x26, x23, x25, lsl #6
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 472f
    ldr x9, [sp, #368]
    add x9, x9, #1
    str x9, [sp, #368]
    b 49f
472:
    // Build rem = sorted dedup(ext U {b in int : b not closable})
    ldr x9, [x26, #CC_EXT_CNT]
    ldr x10, [x26, #CC_INT_CNT]
    add x0, x9, x10
    cbz x0, 480f
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x27, x0                     // rem arr
    ldr x28, [x26, #CC_EXT_CNT]     // rem cnt
    cbz x28, 474f
    ldr x1, [x26, #CC_EXT_PTR]
    lsl x2, x28, #4
    bl cl_memcpy
474:
    mov x9, #0
    str x9, [sp, #200]              // bi
475:
    ldr x9, [sp, #200]
    ldr x10, [x26, #CC_INT_CNT]
    cmp x9, x10
    b.hs 479f
    // Is internal[bi] closable?
    mov x11, #0
    str x11, [sp, #208]
476:
    ldr x11, [sp, #208]
    cmp x11, x24
    b.hs 478f                       // not closable -> add to rem
    add x12, x23, x11, lsl #6
    ldr x13, [x12, #CC_CLOSABLE]
    cbz x13, 477f
    ldp x0, x1, [x12, #CC_ID]
    ldr x9, [sp, #200]
    ldr x10, [x26, #CC_INT_PTR]
    add x10, x10, x9, lsl #4
    ldp x2, x3, [x10]
    bl cl_str_eq
    cbnz x0, 4785f                  // closable -> skip
477:
    ldr x11, [sp, #208]
    add x11, x11, #1
    str x11, [sp, #208]
    b 476b
478:
    ldr x9, [sp, #200]
    ldr x10, [x26, #CC_INT_PTR]
    add x10, x10, x9, lsl #4
    ldp x11, x12, [x10]
    add x13, x27, x28, lsl #4
    stp x11, x12, [x13]
    add x28, x28, #1
4785:
    ldr x9, [sp, #200]
    add x9, x9, #1
    str x9, [sp, #200]
    b 475b
479:
    cbz x28, 480f
    mov x0, x27
    mov x1, x28
    bl cl_sort_dedup_strs
    mov x1, x0
    mov x0, x27
    ADDR x2, cl_sk_commasp
    mov x3, #2
    add x4, sp, #224                // joined STR
    bl cl_join_strs
    ADDR x9, cl_sk_blk_p1
    mov x10, #cl_sk_blk_p1_len
    stp x9, x10, [sp, #208]
    // [sp, #224] already has joined STR!
    ADDR x9, cl_sk_blk_p2
    mov x10, #cl_sk_blk_p2_len
    stp x9, x10, [sp, #240]
    add x0, sp, #208
    mov x1, #3
    add x2, sp, #192                // reason STR at [sp, #192..207]
    bl cl_cat
    b 482f
480:
    ADDR x9, cl_sk_blk_none
    mov x10, #cl_sk_blk_none_len
    stp x9, x10, [sp, #192]
482:
    ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x26, #CC_ID]
    stp x12, x13, [x11, #CS_ID]
    ldp x12, x13, [sp, #192]
    stp x12, x13, [x11, #CS_WHY]
    add x10, x10, #1
    str x10, [sp, #168]
49: add x25, x25, #1
    b 47b

    // Save skips into ctx for output
50: ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    str x9, [x20, #CCX_SKIPS]
    str x10, [x20, #CCX_NSKIPS]

    // ---- Step 5: Phase 4 (all skipped -> NOTHING_TO_DO) OR Phase 3 (atomic checks on planned) ----
    ldr x25, [sp, #368]             // nplanned
    cbnz x25, 55f
    // All issues skipped!
    cbz x10, .ccb_not_mine
    mov x0, x9
    mov x1, x10
    add x2, sp, #208                // summary STR
    bl cl_summarize_skips
    // Build reason = "all <nskips> issue(s) skipped — <summary>"
    mov x0, #(4 * 16)
    bl SYM(arena_alloc)
    mov x26, x0
    ADDR x9, cl_sk_all1
    mov x10, #cl_sk_all1_len
    stp x9, x10, [x26, #0]
    ldr x0, [x20, #CCX_NSKIPS]
    add x1, x26, #16
    bl cl_u64_str
    ADDR x9, cl_sk_all2
    mov x10, #cl_sk_all2_len
    stp x9, x10, [x26, #32]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x26, #48]
    mov x0, x26
    mov x1, #4
    add x2, sp, #224                // reason STR
    bl cl_cat

    // Prepare payload before error_nothing_to_do (which clears CTX_OUT_LEN!)
    stp xzr, xzr, [sp, #240]        // saved_out = {0, 0}
    ldr x26, [x20, #CCX_FLAGS]
    tst x26, #(CLF_IS_JSON | CLF_IS_TOON)
    b.eq 52f
    // Structured JSON (or TOON) payload: {"closed":[],"skipped":[...][,"unblocked":[]]}\n
    ADDR x27, SYM(g_ctx)
    str xzr, [x27, #CTX_OUT_LEN]
    CPUT cl_j_closed_obj
    CPUT cl_j_skip_mid
    ldr x0, [x20, #CCX_SKIPS]
    ldr x1, [x20, #CCX_NSKIPS]
    bl cl_emit_skip_json_rows
    tbz x26, #CLB_NEXT, 511f
    CPUT cl_j_unblk_empty
    b 512f
511:
    CPUT cl_j_obj_end
512:
    tbz x26, #CLB_IS_TOON, 513f
    mov x0, #0
    mov x1, #0
    bl SYM(toon_answer)
    cbnz x0, .ccb_not_mine
513:
    ldr x28, [x27, #CTX_OUT_LEN]
    mov x0, x28
    bl SYM(arena_alloc)
    stp x0, x28, [sp, #240]
    ldr x1, [x27, #CTX_OUT_PTR]
    mov x2, x28
    bl cl_memcpy
    b 53f

52: // Human mode: emit skip warnings (stdout in rich mode, CTX_NOTE in plain mode) unless -q
    tbnz x26, #CLB_IS_QUIET, 53f
    tbnz x26, #CLB_IS_RICH, 521f
    ldr x0, [x20, #CCX_SKIPS]
    ldr x1, [x20, #CCX_NSKIPS]
    bl cl_emit_skip_warnings
    b 53f
521:
    ADDR x27, SYM(g_ctx)
    str xzr, [x27, #CTX_OUT_LEN]
    ldr x0, [x20, #CCX_SKIPS]
    ldr x1, [x20, #CCX_NSKIPS]
    bl cl_emit_skip_warnings_rich
    ldr x28, [x27, #CTX_OUT_LEN]
    mov x0, x28
    bl SYM(arena_alloc)
    stp x0, x28, [sp, #240]
    ldr x1, [x27, #CTX_OUT_PTR]
    mov x2, x28
    bl cl_memcpy

53: ldp x0, x1, [sp, #224]          // reason
    bl SYM(error_nothing_to_do)
    mov x26, x0                     // exit status (3) or NOT_MINE
    cmn x26, #1
    b.eq .ccb_not_mine
    ldp x0, x1, [sp, #240]          // prepend saved_out before JSON error envelope
    bl cl_prepend_out
    mov x0, x26
    b .ccb_ret

    // ---- Step 6: Phase 3 atomic pre-write checks on planned[] ----
55: // 6a0. close_policy checks on closable cands (before duplicate check, matching close.rs)
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x24
    bl cl_check_close_phase_a
    cbnz x0, .ccb_ret
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_BYPASS, 550f
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x24
    bl cl_check_close_phase_b
    cbnz x0, .ccb_ret
    mov x0, x20
    mov x1, x23
    mov x2, x24
    bl cl_say_bypass
    cbnz x0, .ccb_ret
550:
    // 6a. Duplicate ID check among closable cands
    mov x25, #0                     // ci
551:
    cmp x25, x24
    b.hs 56f
    add x26, x23, x25, lsl #6
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 554f
    add x27, x25, #1                // cj
552:
    cmp x27, x24
    b.hs 554f
    add x28, x23, x27, lsl #6
    ldr x9, [x28, #CC_CLOSABLE]
    cbz x9, 553f
    ldp x0, x1, [x26, #CC_ID]
    ldp x2, x3, [x28, #CC_ID]
    bl cl_str_eq
    cbz x0, 553f
    // Duplicate ID in planned batch!
    ADDR x9, cl_e_dup_batch
    mov x10, #cl_e_dup_batch_len
    stp x9, x10, [sp, #208]
    ldp x9, x10, [x26, #CC_ID]
    stp x9, x10, [sp, #224]
    add x0, sp, #208
    mov x1, #2
    add x2, sp, #240
    bl cl_cat
    ADDR x0, cl_f_issue_ids
    ldp x1, x2, [sp, #240]
    bl SYM(error_validation)
    b .ccb_ret
553:
    add x27, x27, #1
    b 552b
554:
    add x25, x25, #1
    b 551b

56: // 6a2. Workflow transitions / required_fields / gates checks on closable cands
    ldr x9, [x20, #CCX_FLAGS]
    tbnz x9, #CLB_BYPASS, 560f
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x24
    bl cl_check_close_phase_b
    cbnz x0, .ccb_ret
560:
    // 6a3. workflow.capacity for all that will be closed
    ldr x0, [x20, #CCX_POLICY]
    cbz x0, 5605f
    bl SYM(policy_is_capturing)
    mov x5, #2
    cbz x0, 5601f
    mov x5, #3
5601:
    str x5, [sp, #240]
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x2, x0
    mov x3, #0
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    mov x9, #0
5602:
    cmp x9, x24
    b.hs 5604f
    add x12, x23, x9, lsl #6
    add x9, x9, #1
    ldr x13, [x12, #CC_CLOSABLE]
    cbz x13, 5602b
    ldr x13, [x12, #CC_SET_IDX]
    madd x13, x13, x11, x10
    str x13, [x2, x3, lsl #3]
    add x3, x3, #1
    b 5602b
5604:
    ADDR x9, cl_s_closed
    mov x10, #6
    stp x9, x10, [sp, #208]
    mov x0, x19
    mov x1, x20
    add x4, sp, #208
    ldr x5, [sp, #240]
    bl cl_check_capacity
    cbnz x0, .ccb_ret
5605:

    // 6b. Per-planned comment validation, comment room (--no-db), and clock >= created_at
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 561f
    mov x0, x21
    bl cl_max_comment_id
    str x0, [x20, #CCX_NEXT_CMT_ID]
561:
    mov x28, #0                     // comments_added
    mov x25, #0
562:
    cmp x25, x24
    b.hs 58f
    add x26, x23, x25, lsl #6
    ldr x9, [x26, #CC_CLOSABLE]
    cbz x9, 575f
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_TCMT, 57f
    add x0, x20, #CCX_ACTOR
    add x1, x20, #CCX_TCMT_TRIM
    bl cl_check_comment_err
    cbnz x0, .ccb_ret
    add x28, x28, #1
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 57f
    ldr x10, [x20, #CCX_NEXT_CMT_ID]
    mov x11, #0x7fffffffffffffff
    sub x11, x11, x10               // room left
    cmp x28, x11
    b.ls 57f
    ADDR x0, cl_e_db_full
    mov x1, #cl_e_db_full_len
    bl SYM(error_database)
    b .ccb_ret
57: // Clock >= it->created?
    ldr x9, [x26, #CC_SET_IDX]
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x1, x9, x11, x10
    add x0, x20, #CCX_NOW
    bl cl_is_earlier
    cbz x0, 575f
    bl cl_emit_created_err_close
    b .ccb_ret
575:
    add x25, x25, #1
    b 562b

58: // 6c. --no-db wisp refusal handled by write.S::w_nodb_wisp_fail after callback

59: // ---- Step 7: Compute --suggest-next BEFORE mutating SET (only when single ID & 0 skips) ----
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_NEXT, 60f
    ldr x9, [x20, #CCX_NSKIPS]
    cbnz x9, 60f
    mov x0, x20
    mov x1, x21
    ldr x2, [x23, #CC_SET_IDX]      // single closable candidate at cands[0]
    bl cl_compute_freed

    // ---- Step 8: Apply mutations to every planned issue ----
60: ldr x25, [sp, #368]             // nplanned
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    str x0, [x20, #CCX_DONE_ISS]
    str x25, [x20, #CCX_NDONE]
    str x0, [x19, #WC_CHANGED]
    str x25, [x19, #WC_NCHANGED]

    // Prepare WISH for tables.S (WH_COMMENT set if --transition-comment; skips label/dep diffing!)
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #360]
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_TCMT, 605f
    ldp x9, x10, [x20, #CCX_TCMT_TRIM]
    stp x9, x10, [x0, #WH_COMMENT]
605:
    str x0, [x19, #WC_CH_WISH]

    // Arm close attribution in DB mode: tier==capture -> CLI/env + BR_SESSION (3); tier==off -> BR_SESSION only (2)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 608f
    mov x25, #2
    ldr x0, [x20, #CCX_POLICY]
    cbz x0, 607f
    bl SYM(policy_is_capturing)
    cbz x0, 607f
    mov x25, #3
607:
    ldr x0, [x20, #CCX_LINE]
    mov x1, x25
    add x2, sp, #384
    bl SYM(change_resolve_attr)
    add x0, sp, #384
    bl SYM(change_set_attribution)
608:
    mov x25, #0                     // ci = 0..ncands-1
    mov x26, #0                     // pi = 0..nplanned-1
61: cmp x25, x24
    b.hs 70f
    add x27, x23, x25, lsl #6       // &cands[ci]
    ldr x9, [x27, #CC_CLOSABLE]
    cbz x9, 69f

    // Allocate `before` and `after` ISSUE structs (640B each)
    mov x0, #(ISSUE_SIZE * 2)
    bl SYM(arena_alloc)
    mov x28, x0                     // before (at x28), after (at x28 + ISSUE_SIZE)

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 62f
    // DB mode: reload full issue (with comments!) via issue_one
    ldr x0, [x20, #CCX_SETUP]
    ldp x1, x2, [x27, #CC_ID]
    mov x3, x28
    bl SYM(issue_one)
    cbnz x0, .ccb_not_mine
    b 63f
62: // --no-db mode: copy from set->issues[idx]
    ldr x9, [x27, #CC_SET_IDX]
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x1, x9, x11, x10
    mov x0, x28
    bl cl_copy_issue

63: // Copy before -> after
    add x0, x28, #ISSUE_SIZE
    mov x1, x28
    bl cl_copy_issue
    add x9, x28, #ISSUE_SIZE        // after

    // Mutate `after`: status="closed", IB_TERMINAL, updated_at=now, closed_at=now, close_reason=reason
    ADDR x10, cl_s_closed
    mov x11, #6
    stp x10, x11, [x9, #I_STATUS]
    ldr w10, [x9, #I_BITS]
    orr w10, w10, #IB_TERMINAL
    str w10, [x9, #I_BITS]
    ldp x10, x11, [x20, #CCX_NOW_STR]
    stp x10, x11, [x9, #I_UPDATED_AT]
    stp x10, x11, [x9, #I_CLOSED_AT]
    ldr x10, [x20, #CCX_NOW]
    ldr w11, [x20, #(CCX_NOW + 8)]
    str x10, [x9, #I_UPDATED_SEC]
    str w11, [x9, #I_UPDATED_NS]
    ldp x10, x11, [x20, #CCX_REASON]
    stp x10, x11, [x9, #I_CLOSE_REASON]

    // --session: set I_CLOSED_BY_SESSION only if --session was passed (empty clears it!)
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_HAS_SESSION, 635f
    ldp x11, x12, [x20, #CCX_SESSION]
    stp x11, x12, [x9, #I_CLOSED_BY_SESSION]
635:
    // Clear I_RAW bits for status(7), updated_at(13), closed_at(14), close_reason(15), closed_by_session(16)
    ldr x10, [x9, #I_RAW]
    movz x11, #0xE080               // bits 7, 13, 14, 15
    movk x11, #0x0001, lsl #16      // bit 16
    bic x10, x10, x11
    str x10, [x9, #I_RAW]

    // S16.6 / S14.11: if deleted_at is non-empty, clear deleted_at, deleted_by, delete_reason (NULL in SQLite)
    ldr x10, [x9, #(I_DELETED_AT + 8)]
    cbz x10, 64f
    stp xzr, xzr, [x9, #I_DELETED_AT]
    stp xzr, xzr, [x9, #I_DELETED_BY]
    stp xzr, xzr, [x9, #I_DELETE_REASON]

64: // Store after pointer into CCX_DONE_ISS[pi] (same buffer as WC_CHANGED)
    ldr x10, [x20, #CCX_DONE_ISS]
    str x9, [x10, x26, lsl #3]
    // Update WC_TOUCHED = last closed issue's id
    ldp x10, x11, [x9, #I_ID]
    stp x10, x11, [x19, #WC_TOUCHED]

    // If DB mode: call change_issue(ch, before, after) (with optional workflow_policy_bypassed event)
    ldr x10, [x19, #WC_IS_NO_DB]
    cbnz x10, 66f
    mov x0, #0
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_BYPASS, 641f
    add x0, x20, #CCX_BYPASS_TRIM
641:
    bl SYM(change_set_bypass)
    bl SYM(change_closes)
    add x0, x19, #WC_CHANGE
    mov x1, x28                     // before
    add x2, x28, #ISSUE_SIZE        // after
    bl SYM(change_issue)
    cbnz x0, .ccb_ret

    // If --transition-comment: call change_comment and append to after->I_COMMENTS
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_HAS_TCMT, 655f
    add x11, sp, #256               // COMMENT
    str xzr, [x11, #C_NUMBER]
    add x9, x28, #ISSUE_SIZE
    ldp x12, x13, [x9, #I_ID]
    stp x12, x13, [x11, #C_ISSUE_ID]
    ldp x12, x13, [x20, #CCX_ACTOR]
    stp x12, x13, [x11, #C_AUTHOR]
    ldp x12, x13, [x20, #CCX_TCMT_TRIM]
    stp x12, x13, [x11, #C_TEXT]
    ldp x12, x13, [x20, #CCX_WHOLE_NOW]
    stp x12, x13, [x11, #C_CREATED_AT]
    ldr x12, [x20, #CCX_NOW]
    str x12, [x11, #C_ORDER]
    str xzr, [x11, #(C_ORDER + 8)]
    add x0, x19, #WC_CHANGE
    add x1, x28, #ISSUE_SIZE
    add x2, sp, #256
    add x3, sp, #352
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .ccb_full
    cbnz x0, .ccb_ret
    ldr x12, [sp, #352]
    str x12, [sp, #(256 + C_NUMBER)]
    add x0, x28, #ISSUE_SIZE
    add x1, sp, #256
    bl cl_append_comment

655: // If policy records close_metadata: upsert row with bypassed_policy / bypass_reason / policy_gates_fired
    ldr x0, [x20, #CCX_POLICY]
    cbz x0, 68f
    bl SYM(policy_is_close_recorded)
    cbz x0, 68f
    add x0, x19, #WC_CHANGE
    add x1, x28, #(ISSUE_SIZE + I_ID)
    mov x2, #0
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_BYPASS, 656f
    add x2, x20, #CCX_BYPASS_RAW
656:
    mov x3, #0
    mov x4, #0
    ldr x10, [x20, #CCX_CAND_GATES]
    cbz x10, 657f
    add x10, x10, x25, lsl #4
    ldp x3, x4, [x10]
657:
    bl SYM(change_close_metadata)
    cbnz x0, .ccb_ret
    b 68f

66: // --no-db mode: if policy bypass fired gates on this candidate, build DB_VAL[8] in I_BYPASS for export_line
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_BYPASS, 665f
    ldr x10, [x20, #CCX_CAND_GATES]
    cbz x10, 665f
    add x10, x10, x25, lsl #4
    ldp x11, x12, [x10]             // gates_ptr, gates_cnt
    cbz x12, 665f
    // Build JSON array string '["g1",...]' into arena using g_ctx out buffer
    stp x11, x12, [sp, #208]
    ADDR x13, SYM(g_ctx)
    ldr x14, [x13, #CTX_OUT_LEN]
    str x14, [sp, #224]             // saved_out_len
    ADDR x0, cl_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x9, #0
    str x9, [sp, #232]              // gi
661:
    ldr x9, [sp, #232]
    ldr x12, [sp, #216]
    cmp x9, x12
    b.hs 663f
    cbz x9, 662f
    ADDR x0, cl_j_comma
    mov x1, #1
    bl SYM(out_bytes)
662:
    ldr x11, [sp, #208]
    ldr x9, [sp, #232]
    add x10, x11, x9, lsl #4
    ldp x0, x1, [x10]
    bl SYM(out_quoted)
    ldr x9, [sp, #232]
    add x9, x9, #1
    str x9, [sp, #232]
    b 661b
663:
    ADDR x0, cl_j_rbr
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x13, SYM(g_ctx)
    ldr x14, [sp, #224]
    ldr x15, [x13, #CTX_OUT_LEN]
    sub x15, x15, x14               // json_len
    str x14, [x13, #CTX_OUT_LEN]
    str x15, [sp, #232]
    mov x0, x15
    bl SYM(arena_alloc)
    str x0, [sp, #240]              // json_ptr
    ADDR x13, SYM(g_ctx)
    ldr x1, [x13, #CTX_OUT_PTR]
    ldr x14, [sp, #224]
    add x1, x1, x14
    ldr x2, [sp, #232]
    bl cl_memcpy
    // Allocate DB_VAL[8] (192B) and fill cols 4, 5, 6
    mov x0, #(8 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x9, #0
664:
    str xzr, [x0, x9]
    add x9, x9, #8
    cmp x9, #(8 * DV_SIZE)
    b.lo 664b
    mov x9, #DB_VAL_INT
    mov x10, #1
    str x9, [x0, #(4 * DV_SIZE + DV_TYPE)]
    str x10, [x0, #(4 * DV_SIZE + DV_INT)]
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #(5 * DV_SIZE + DV_TYPE)]
    ldp x10, x11, [x20, #CCX_BYPASS_RAW]
    stp x10, x11, [x0, #(5 * DV_SIZE + DV_PTR)]
    str x9, [x0, #(6 * DV_SIZE + DV_TYPE)]
    ldr x10, [sp, #240]
    ldr x11, [sp, #232]
    stp x10, x11, [x0, #(6 * DV_SIZE + DV_PTR)]
    add x9, x28, #ISSUE_SIZE
    str x0, [x9, #I_BYPASS]

665: // --no-db mode: if --transition-comment, assign next comment id and append
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_HAS_TCMT, 68f
    ldr x12, [x20, #CCX_NEXT_CMT_ID]
    add x12, x12, #1
    str x12, [x20, #CCX_NEXT_CMT_ID]
    add x11, sp, #256
    str x12, [x11, #C_NUMBER]
    add x9, x28, #ISSUE_SIZE
    ldp x12, x13, [x9, #I_ID]
    stp x12, x13, [x11, #C_ISSUE_ID]
    ldp x12, x13, [x20, #CCX_ACTOR]
    stp x12, x13, [x11, #C_AUTHOR]
    ldp x12, x13, [x20, #CCX_TCMT_TRIM]
    stp x12, x13, [x11, #C_TEXT]
    ldp x12, x13, [x20, #CCX_WHOLE_NOW]
    stp x12, x13, [x11, #C_CREATED_AT]
    ldr x12, [x20, #CCX_NOW]
    str x12, [x11, #C_ORDER]
    str xzr, [x11, #(C_ORDER + 8)]
    add x0, x28, #ISSUE_SIZE
    add x1, sp, #256
    bl cl_append_comment

68: add x26, x26, #1
69: add x25, x25, #1
    b 61b

70: // If partial close (skips > 0): exit status 3; in DB mode suppress auto-flush (S89.4)!
    ldr x9, [x20, #CCX_NSKIPS]
    cbz x9, 75f
    mov x10, #3
    str x10, [x20, #CCX_EXIT_STATUS]
    ldr x10, [x19, #WC_IS_NO_DB]
    cbnz x10, 75f
    bl SYM(elsewhere_dir)           // another tracker has its export before br comes to the error
    cbnz x0, 75f
    mov x10, #1
    str x10, [x19, #WC_NO_FLUSH]

75: mov x0, #0
    b .ccb_ret

.ccb_full:
    mov x0, #0
    bl SYM(change_set_bypass)
    str xzr, [x19, #WC_CH_WISH]
    ADDR x0, cl_e_db_full
    mov x1, #cl_e_db_full_len
    bl SYM(error_database)
    b .ccb_ret
.ccb_not_mine:
    mov x0, #NOT_MINE
.ccb_ret:
    mov x19, x0
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, x19
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret

// int64_t cmd_close(void): `br close [IDS...] [OPTIONS...]`
FN(cmd_close)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR summary
    // [sp, #80..95] = STR saved_out

    ADDR x0, cl_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cc_not_mine

1:  mov x0, #CCX_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // CL_CTX *ctx
    mov x0, #L_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // LINE *line
    str x20, [x19, #CCX_LINE]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // SETUP *su
    str x21, [x19, #CCX_SETUP]

    mov x0, #CMD_CLOSE
    mov x1, x20
    bl SYM(line_command)
    cbnz x0, .cc_not_mine

    // Reject unported globals: -v, --jsonl
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cc_not_mine

    // Extract CTX_FLAGS
    mov x22, #0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tbz x10, #0, 2f
    orr x22, x22, #CLF_IS_JSON
2:  tbz x10, #1, 3f
    orr x22, x22, #CLF_IS_NO_DB
3:  tbz x10, #2, 4f
    orr x22, x22, #CLF_IS_QUIET
4:  tbz x10, #4, 5f
    orr x22, x22, #CLF_IS_TOON

5:  // Extract close options
    ADDR x9, cl_s_done
    mov x10, #4
    stp x9, x10, [x19, #CCX_REASON]
    mov x0, x20
    mov w1, #OPT_REASON
    bl SYM(line_value)
    cbz x0, 6f
    mov x23, x0
    bl cl_c_len
    stp x23, x0, [x19, #CCX_REASON]
    orr x22, x22, #CLF_HAS_REASON

6:  mov x0, x20
    mov w1, #OPT_SESSION
    bl SYM(line_value)
    cbz x0, 7f
    mov x23, x0
    bl cl_c_len
    stp x23, x0, [x19, #CCX_SESSION]
    orr x22, x22, #CLF_HAS_SESSION

7:  mov x0, x20
    mov w1, #OPT_TRANSITION_COMMENT
    bl SYM(line_value)
    cbz x0, 8f
    mov x23, x0
    bl cl_c_len
    stp x23, x0, [x19, #CCX_TCMT_RAW]
    mov x1, x0
    mov x0, x23
    add x2, x19, #CCX_TCMT_TRIM
    bl cl_trim_utf8
    orr x22, x22, #CLF_HAS_TCMT

8:  mov x0, x20
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cbz x0, 9f
    orr x22, x22, #CLF_FORCE
9:  mov x0, x20
    mov w1, #OPT_SUGGEST_NEXT
    bl SYM(line_flag)
    cbz x0, 10f
    orr x22, x22, #CLF_NEXT
10: mov x0, x20
    mov w1, #OPT_BYPASS_POLICY
    bl SYM(line_flag)
    cbz x0, 11f
    orr x22, x22, #CLF_BYPASS
11: mov x0, x20
    mov w1, #OPT_BYPASS_REASON
    bl SYM(line_value)
    cbz x0, 12f
    mov x23, x0
    bl cl_c_len
    stp x23, x0, [x19, #CCX_BYPASS_RAW]
    mov x1, x0
    mov x0, x23
    add x2, x19, #CCX_BYPASS_TRIM
    bl cl_trim_utf8
    ldr x9, [x19, #(CCX_BYPASS_TRIM + 8)]
    cbz x9, 12f
    orr x22, x22, #CLF_BYPASS_RSN

12: str x22, [x19, #CCX_FLAGS]

    // Determine rich TTY mode before touching disk
    tst x22, #(CLF_IS_JSON | CLF_IS_TOON | CLF_IS_QUIET)
    b.ne 13f
    bl SYM(rich_mode)
    tbnz x0, #63, .cc_not_mine
    cbz x0, 13f
    orr x22, x22, #CLF_IS_RICH
    str x22, [x19, #CCX_FLAGS]

13: // Open setup (allows policy.yaml via cl_open_setup while preserving all CTX_FAULT diagnostics)
    mov x0, x19
    bl cl_open_setup
    cbnz x0, .cc_not_mine
    bl SYM(setup_no_db)
    cbz x0, 14f
    orr x22, x22, #CLF_IS_NO_DB
    str x22, [x19, #CCX_FLAGS]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]
14: bl SYM(setup_prefix_unusable)
    cbnz x0, .cc_not_mine

15: // Resolve actor for id-less check
    mov x0, x21
    mov x1, x20
    add x2, x19, #CCX_ACTOR
    bl SYM(write_actor)
    cbnz x0, .cc_not_mine

    // ---- Step 0 validation (precedence matches lib.rt::closing!) ----
    mov x0, x19
    bl cl_pre_check
    ldr x9, [x19, #CCX_PRE_ERR_F]
    cbnz x9, 25f
    ldr w23, [x20, #L_NWORDS]
    cbz w23, 25f
19: lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x19, #CCX_RAW_IDS]
    mov x24, x0
    mov x22, #0                     // reuse x22 as loop idx (reload flags after)
191:
    cmp x22, x23
    b.hs 25f
    ldr x9, [x20, #L_WORDS]
    ldr x0, [x9, x22, lsl #3]
    add x10, x24, x22, lsl #4
    str x0, [x10]
    bl cl_c_len
    add x9, x24, x22, lsl #4
    str x0, [x9, #8]
    add x22, x22, #1
    b 191b

25: // Step-0 error in --no-db mode runs under HOLD_TWO (before HOLD_JSONL).
    ldr x9, [x19, #CCX_PRE_ERR_F]
    cbz x9, 254f
    bl SYM(setup_words_early)
    cbz x0, 255f
    mov x0, x19
    bl cl_emit_nodb_pre_err
    b .cc_ret
254:
    ldr x9, [x19, #CCX_ELSEWHERE]
    cbnz x9, .cc_not_mine
255:
    // ---- Execute write transaction via write_run ----
    mov x0, x21
    mov x1, #0
    ADDR x2, cl_close_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cc_said               // NOT_MINE or emitted br error status

    // ---- Step 5: Emit answer (exit 0 or partial exit 3) ----
    ldr x22, [x19, #CCX_FLAGS]
    ldr x9, [x19, #CCX_EXIT_STATUS]
    cbnz x9, .cc_emit_partial

    // Normal close (exit 0)
    tst x22, #(CLF_IS_JSON | CLF_IS_TOON)
    b.eq .cc_emit_human
    tbnz x22, #CLB_NEXT, 31f
    ldr x9, [x19, #CCX_NWARNS]
    cbz x9, 305f
    CPUT cl_j_closed_obj            // an object only if there is more to say
    mov x0, x19
    bl cl_emit_closed_json_rows
    mov x0, x19
    bl cl_end_object
    mov x0, #0
    b .cc_said
305:
    CPUT cl_j_lbr
    mov x0, x19
    bl cl_emit_closed_json_rows
    CPUT cl_j_rbr_nl
    mov x0, #0
    b .cc_said
31: CPUT cl_j_closed_obj
    mov x0, x19
    bl cl_emit_closed_json_rows
    CPUT cl_j_unblk_mid
    ldr x23, [x19, #CCX_FREED_ISS]
    ldr x24, [x19, #CCX_NFREED]
    mov x21, #0
32: cmp x21, x24
    b.hs 33f
    cbz x21, 321f
    CPUT cl_j_comma
321:
    ldr x20, [x23, x21, lsl #3]     // ISSUE *
    CPUT cl_j_id
    ldp x0, x1, [x20, #I_ID]
    bl SYM(out_quoted)
    CPUT cl_j_title
    ldp x0, x1, [x20, #I_TITLE]
    bl SYM(out_quoted)
    CPUT cl_j_prio
    ldr w0, [x20, #I_PRIORITY]
    bl SYM(out_u64)
    CPUT cl_j_rbrace
    add x21, x21, #1
    b 32b
33: mov x0, x19
    bl cl_end_object
    mov x0, #0
    b .cc_said

.cc_emit_human:
    tbnz x22, #CLB_IS_QUIET, 39f
    mov x0, x19
    bl cl_emit_closed_human_rows
    ldp x0, x1, [x19, #CCX_WARNS]
    ubfx x2, x22, #CLB_IS_RICH, #1
    bl SYM(capacity_say)
    tbz x22, #CLB_NEXT, 39f
    ldr x24, [x19, #CCX_NFREED]
    cbz x24, 39f
    tbz x22, #CLB_IS_RICH, 341f
    CPUT cl_t_nl
    bl SYM(out_info)
    CPUT cl_t_unblk1_rich
    b 342f
341:
    CPUT cl_t_unblk1
342:
    mov x0, x24
    bl SYM(out_u64)
    CPUT cl_t_unblk2
    ldr x23, [x19, #CCX_FREED_ISS]
    mov x21, #0
35: cmp x21, x24
    b.hs 39f
    ldr x20, [x23, x21, lsl #3]
    CPUT cl_t_indent2
    ldp x0, x1, [x20, #I_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    ldp x0, x1, [x20, #I_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_nl
    add x21, x21, #1
    b 35b
39: mov x0, #0
    b .cc_said

.cc_emit_partial:
    // Partial close (exit 3): build payload -> save -> emit warnings (if human & !quiet) -> error_close_incomplete -> prepend payload!
    ldr x0, [x19, #CCX_SKIPS]
    ldr x1, [x19, #CCX_NSKIPS]
    add x2, sp, #64                 // summary STR
    bl cl_summarize_skips

    stp xzr, xzr, [sp, #80]         // saved_out = {0, 0}
    tst x22, #(CLF_IS_JSON | CLF_IS_TOON)
    b.eq 42f
    // Structured payload: {"closed":[...],"skipped":[...]}\n (TOON-converted if F_TOON)
    ADDR x23, SYM(g_ctx)
    str xzr, [x23, #CTX_OUT_LEN]
    CPUT cl_j_closed_obj
    mov x0, x19
    bl cl_emit_closed_json_rows
    CPUT cl_j_skip_mid
    ldr x0, [x19, #CCX_SKIPS]
    ldr x1, [x19, #CCX_NSKIPS]
    bl cl_emit_skip_json_rows
    mov x0, x19
    bl cl_end_object
    tbz x22, #CLB_IS_TOON, 41f
    mov x0, #0
    mov x1, #0
    bl SYM(toon_answer)
    cbnz x0, .cc_not_mine
41: ldr x24, [x23, #CTX_OUT_LEN]
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [sp, #80]
    ldr x1, [x23, #CTX_OUT_PTR]
    mov x2, x24
    bl cl_memcpy
    b 45f

42: // Human mode (or error_is_json without structured stdout):
    bl SYM(error_is_json)
    cbnz x0, 45f                    // err_json without --json: only JSON error envelope (lib.rt line 5755)
    tbnz x22, #CLB_IS_QUIET, 45f    // -q: neither stdout closed lines nor stderr Warning lines, only Error/Hint!
    ADDR x23, SYM(g_ctx)
    str xzr, [x23, #CTX_OUT_LEN]
    mov x0, x19
    bl cl_emit_closed_human_rows
    tbz x22, #CLB_IS_RICH, 43f
    ldr x0, [x19, #CCX_SKIPS]
    ldr x1, [x19, #CCX_NSKIPS]
    bl cl_emit_skip_warnings_rich
    ldp x0, x1, [x19, #CCX_WARNS]
    mov x2, #1
    bl SYM(capacity_say)
43: ldr x24, [x23, #CTX_OUT_LEN]
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [sp, #80]
    ldr x1, [x23, #CTX_OUT_PTR]
    mov x2, x24
    bl cl_memcpy
    str xzr, [x23, #CTX_OUT_LEN]
    tbnz x22, #CLB_IS_RICH, 45f
    ldr x0, [x19, #CCX_SKIPS]
    ldr x1, [x19, #CCX_NSKIPS]
    bl cl_emit_skip_warnings
    ldp x0, x1, [x19, #CCX_WARNS]
    mov x2, #0
    bl SYM(capacity_say)

45: ldr x0, [x19, #CCX_NDONE]
    ldr x1, [x19, #CCX_NSKIPS]
    ldp x2, x3, [sp, #64]           // summary
    bl SYM(error_close_incomplete)
    mov x24, x0
    cmn x24, #1
    b.eq .cc_not_mine
    ldp x0, x1, [sp, #80]
    bl cl_prepend_out
    mov x0, x24
    b .cc_said

.cc_said:                           // the warnings about a bypass on a terminal come first
    ldp x9, x10, [x19, #CCX_BYP_TEXT]
    cbz x10, .cc_ret
    cmn x0, #1
    b.eq .cc_ret
    mov x24, x0
    mov x0, x9
    mov x1, x10
    bl cl_prepend_out
    mov x0, x24
    b .cc_ret
.cc_not_mine:
    mov x0, #NOT_MINE
.cc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(cmd_close)

// ============================================================================
// `br reopen` write_run callback & command entry
// ============================================================================

// cl_reopen_cb(x0 = WRITE_CTX *wc, x1 = CL_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status (>0).
.p2align 2
cl_reopen_cb:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #336..399] = STR attr4[4] (64B)
    // Stack slots:
    //   [sp, #96..143]  = ID_RES (48B)
    //   [sp, #144]      = uint64_t *shut_idx (SET indices of closed issues)
    //   [sp, #152]      = uint64_t nshut
    //   [sp, #160]      = CL_SKIP *skips
    //   [sp, #168]      = uint64_t nskips
    //   [sp, #176..223] = STR scratch[3] (48B)
    //   [sp, #224..319] = COMMENT new_cmt (96B)
    //   [sp, #320..327] = uint64_t new_cmt_id
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    // policy.yaml first (warns of unknown keys once; an invalid one ends it): `br` has read it with the database, before it looks at the command
    ldr x0, [x20, #CCX_SETUP]
    add x1, x20, #CCX_POLICY
    bl SYM(policy_load)
    cbnz x0, .crb_ret
    ldr x0, [x20, #CCX_PRE_ERR_F]
    cbz x0, 1f
    ldp x1, x2, [x20, #CCX_PRE_ERR_M]
    bl SYM(error_validation)
    b .crb_ret
1:

    // Sync clock and actor
    ldr x9, [x19, #WC_CH_NOW]
    ldr w10, [x19, #(WC_CH_NOW + 8)]
    str x9, [x20, #CCX_NOW]
    str w10, [x20, #(CCX_NOW + 8)]
    str wzr, [x20, #(CCX_NOW + 12)]
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x20, #CCX_ACTOR]
    add x0, x20, #CCX_NOW
    add x1, x20, #CCX_NOW_STR
    bl SYM(write_date_str)
    ldr x9, [x20, #CCX_NOW]
    str x9, [sp, #176]
    str xzr, [sp, #184]
    add x0, sp, #176
    add x1, x20, #CCX_WHOLE_NOW
    bl SYM(write_date_str)

    ldr x21, [x19, #WC_SET]         // SET *set
    ldr x22, [x20, #CCX_NRAW_IDS]   // nids

    // Allocate shut_idx[nids] and skips[nids]
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #144]
    str xzr, [sp, #152]
    lsl x0, x22, #5
    bl SYM(arena_alloc)
    str x0, [sp, #160]
    str xzr, [sp, #168]

    // Step 1: resolve every ID and partition into shut (status == "closed") vs skipped (all others)
    mov x23, #0
10: cmp x23, x22
    b.hs 20f
    ldr x9, [x20, #CCX_RAW_IDS]
    add x9, x9, x23, lsl #4
    ldp x2, x3, [x9]
    mov x0, x21
    ldr x1, [x20, #CCX_SETUP]
    add x1, x1, #SU_PREFIX
    add x4, sp, #96
    bl SYM(id_resolve)
    cbz x0, 11f
    add x1, sp, #96
    bl SYM(id_emit_error)
    b .crb_ret

11: ldr x24, [sp, #(96 + IDR_INDEX)]
    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x25, x24, x10, x9          // ISSUE *it
    ldp x0, x1, [x25, #I_STATUS]
    bl cl_is_closed
    cbz x0, 12f
    // Closed -> add to shut_idx[]
    ldr x9, [sp, #144]
    ldr x10, [sp, #152]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #152]
    b 15f

12: // Non-closed -> add to skips[] ("cannot reopen tombstone issue" or "already <status>")
    ldp x0, x1, [x25, #I_STATUS]
    bl cl_is_tombstone
    cbz x0, 13f
    ADDR x9, cl_sk_tomb
    mov x10, #cl_sk_tomb_len
    stp x9, x10, [sp, #208]
    b 14f
13: ADDR x9, cl_sk_already
    mov x10, #cl_sk_already_len
    stp x9, x10, [sp, #176]
    ldp x9, x10, [x25, #I_STATUS]
    stp x9, x10, [sp, #192]
    add x0, sp, #176
    mov x1, #2
    add x2, sp, #208
    bl cl_cat
14: ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x25, #I_ID]
    stp x12, x13, [x11, #CS_ID]
    ldp x12, x13, [sp, #208]
    stp x12, x13, [x11, #CS_WHY]
    add x10, x10, #1
    str x10, [sp, #168]

15: add x23, x23, #1
    b 10b

20: // Save skips into ctx
    ldr x9, [sp, #160]
    ldr x10, [sp, #168]
    str x9, [x20, #CCX_SKIPS]
    str x10, [x20, #CCX_NSKIPS]

    // If nothing is shut (all skipped): no-op, exit 0, last-touched unchanged! (S19.2)
    ldr x23, [sp, #144]             // shut_idx
    ldr x24, [sp, #152]             // nshut
    cbz x24, 70f

    // Step 2: Check duplicate IDs in shut_idx[]
    mov x25, #0
21: cmp x25, x24
    b.hs 25f
    ldr x26, [x23, x25, lsl #3]
    add x27, x25, #1
22: cmp x27, x24
    b.hs 24f
    ldr x9, [x23, x27, lsl #3]
    cmp x26, x9
    b.ne 23f
    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x28, x26, x10, x9
    ADDR x9, cl_e_dup_batch
    mov x10, #cl_e_dup_batch_len
    stp x9, x10, [sp, #176]
    ldp x9, x10, [x28, #I_ID]
    stp x9, x10, [sp, #192]
    add x0, sp, #176
    mov x1, #2
    add x2, sp, #208
    bl cl_cat
    ADDR x0, cl_f_issue_ids
    ldp x1, x2, [sp, #208]
    bl SYM(error_validation)
    b .crb_ret
23: add x27, x27, #1
    b 22b
24: add x25, x25, #1
    b 21b

25: // Step 2b: Policy checks (workflow.strict, transitions, required_fields, gates, capacity) on shut_idx[]
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, x24
    bl cl_check_reopen_policy
    cbnz x0, .crb_ret

    // Step 3: Per-shut comment validation (--reason), comment room (--no-db), clock >= created_at
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 251f
    mov x0, x21
    bl cl_max_comment_id
    str x0, [x20, #CCX_NEXT_CMT_ID]
251:
    mov x28, #0                     // comments_added
    mov x25, #0
26: cmp x25, x24
    b.hs 30f
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_REASON, 27f
    add x0, x20, #CCX_ACTOR
    add x1, x20, #CCX_TCMT_TRIM     // trimmed "Reopened: <reason>"
    bl cl_check_comment_err
    cbnz x0, .crb_ret
    add x28, x28, #1
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 27f
    ldr x10, [x20, #CCX_NEXT_CMT_ID]
    mov x11, #0x7fffffffffffffff
    sub x11, x11, x10
    cmp x28, x11
    b.ls 27f
    ADDR x0, cl_e_db_full
    mov x1, #cl_e_db_full_len
    bl SYM(error_database)
    b .crb_ret
27: ldr x9, [x23, x25, lsl #3]
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x1, x9, x11, x10
    add x0, x20, #CCX_NOW
    bl cl_is_earlier
    cbz x0, 28f
    ADDR x0, cl_f_updated_at
    ADDR x1, cl_e_v_upd_bef
    mov x2, #cl_e_v_upd_bef_len
    bl SYM(error_validation)
    b .crb_ret
28: add x25, x25, #1
    b 26b

30: // --no-db wisp refusal handled by write.S::w_nodb_wisp_fail after callback

31: // Step 4: Mutate all shut issues
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    str x0, [x20, #CCX_DONE_ISS]
    str x24, [x20, #CCX_NDONE]
    str x0, [x19, #WC_CHANGED]
    str x24, [x19, #WC_NCHANGED]

    // Prepare WISH for tables.S (WH_COMMENT = trimmed "Reopened: <r>" if --reason given)
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    mov x9, #(WHB_DEFER | WHB_CLOSED | WHB_DELETED)
    str x9, [x0, #WH_STATUS]
    ldr x9, [x20, #CCX_FLAGS]
    tbz x9, #CLB_HAS_REASON, 315f
    ldp x9, x10, [x20, #CCX_TCMT_TRIM]
    stp x9, x10, [x0, #WH_COMMENT]
315:
    str x0, [x19, #WC_CH_WISH]

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 318f
    ldr x0, [x20, #CCX_LINE]
    mov x1, #3
    add x2, sp, #336
    bl SYM(change_resolve_attr)
    add x0, sp, #336
    bl SYM(change_set_attribution)
318:
    mov x25, #0                     // si = 0..nshut-1
32: cmp x25, x24
    b.hs 70f
    ldr x26, [x23, x25, lsl #3]     // set idx
    mov x0, #(ISSUE_SIZE * 2)
    bl SYM(arena_alloc)
    mov x28, x0                     // before, after at x28 + ISSUE_SIZE

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 33f
    ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x10, x26, x11, x10
    ldr x0, [x20, #CCX_SETUP]
    ldp x1, x2, [x10, #I_ID]
    mov x3, x28
    bl SYM(issue_one)
    cbnz x0, .crb_not_mine
    b 34f
33: ldr x10, [x21, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x1, x26, x11, x10
    mov x0, x28
    bl cl_copy_issue

34: add x0, x28, #ISSUE_SIZE
    mov x1, x28
    bl cl_copy_issue
    add x9, x28, #ISSUE_SIZE        // after

    // S19.3: status="open", clear IB_TERMINAL, updated_at=now, clear closed_at/close_reason/closed_by_session/defer_until/deleted_*
    ADDR x10, cl_s_open
    mov x11, #4
    stp x10, x11, [x9, #I_STATUS]
    ldr w10, [x9, #I_BITS]
    bic w10, w10, #IB_TERMINAL
    str w10, [x9, #I_BITS]
    str xzr, [x9, #I_BYPASS]
    ldp x10, x11, [x20, #CCX_NOW_STR]
    stp x10, x11, [x9, #I_UPDATED_AT]
    ldr x10, [x20, #CCX_NOW]
    ldr w11, [x20, #(CCX_NOW + 8)]
    str x10, [x9, #I_UPDATED_SEC]
    str w11, [x9, #I_UPDATED_NS]
    stp xzr, xzr, [x9, #I_CLOSED_AT]
    stp xzr, xzr, [x9, #I_CLOSE_REASON]
    stp xzr, xzr, [x9, #I_CLOSED_BY_SESSION]
    stp xzr, xzr, [x9, #I_DEFER_UNTIL]
    mov x10, #(1 << 63)
    str x10, [x9, #I_DEFER_SEC]
    stp xzr, xzr, [x9, #I_DELETED_AT]
    ADDR x10, cl_s_open             // non-null empty STR -> '' in SQLite (reopen clears deleted_by/delete_reason to '')
    mov x11, #0
    stp x10, x11, [x9, #I_DELETED_BY]
    stp x10, x11, [x9, #I_DELETE_REASON]
    // Clear I_RAW bits for status(7) and updated_at(13)
    ldr x10, [x9, #I_RAW]
    movz x11, #0x2080               // bits 7 and 13
    bic x10, x10, x11
    str x10, [x9, #I_RAW]

    ldr x10, [x20, #CCX_DONE_ISS]
    str x9, [x10, x25, lsl #3]
    ldp x10, x11, [x9, #I_ID]
    stp x10, x11, [x19, #WC_TOUCHED]

    ldr x10, [x19, #WC_IS_NO_DB]
    cbnz x10, 36f
    // DB mode: change_issue (also deletes close_metadata row!) + optional change_comment
    add x0, x19, #WC_CHANGE
    mov x1, x28
    add x2, x28, #ISSUE_SIZE
    bl SYM(change_issue)
    cbnz x0, .crb_ret

    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_HAS_REASON, 38f
    add x11, sp, #224
    str xzr, [x11, #C_NUMBER]
    add x9, x28, #ISSUE_SIZE
    ldp x12, x13, [x9, #I_ID]
    stp x12, x13, [x11, #C_ISSUE_ID]
    ldp x12, x13, [x20, #CCX_ACTOR]
    stp x12, x13, [x11, #C_AUTHOR]
    ldp x12, x13, [x20, #CCX_TCMT_TRIM]
    stp x12, x13, [x11, #C_TEXT]
    ldp x12, x13, [x20, #CCX_WHOLE_NOW]
    stp x12, x13, [x11, #C_CREATED_AT]
    ldr x12, [x20, #CCX_NOW]
    str x12, [x11, #C_ORDER]
    str xzr, [x11, #(C_ORDER + 8)]
    add x0, x19, #WC_CHANGE
    add x1, x28, #ISSUE_SIZE
    add x2, sp, #224
    add x3, sp, #320
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .crb_full
    cbnz x0, .crb_ret
    ldr x12, [sp, #320]
    str x12, [sp, #(224 + C_NUMBER)]
    add x0, x28, #ISSUE_SIZE
    add x1, sp, #224
    bl cl_append_comment
    b 38f

36: // --no-db mode: optional reopen comment
    ldr x10, [x20, #CCX_FLAGS]
    tbz x10, #CLB_HAS_REASON, 38f
    ldr x12, [x20, #CCX_NEXT_CMT_ID]
    add x12, x12, #1
    str x12, [x20, #CCX_NEXT_CMT_ID]
    add x11, sp, #224
    str x12, [x11, #C_NUMBER]
    add x9, x28, #ISSUE_SIZE
    ldp x12, x13, [x9, #I_ID]
    stp x12, x13, [x11, #C_ISSUE_ID]
    ldp x12, x13, [x20, #CCX_ACTOR]
    stp x12, x13, [x11, #C_AUTHOR]
    ldp x12, x13, [x20, #CCX_TCMT_TRIM]
    stp x12, x13, [x11, #C_TEXT]
    ldp x12, x13, [x20, #CCX_WHOLE_NOW]
    stp x12, x13, [x11, #C_CREATED_AT]
    ldr x12, [x20, #CCX_NOW]
    str x12, [x11, #C_ORDER]
    str xzr, [x11, #(C_ORDER + 8)]
    add x0, x28, #ISSUE_SIZE
    add x1, sp, #224
    bl cl_append_comment

38: add x25, x25, #1
    b 32b

70: mov x0, #0
    b .crb_ret

.crb_full:
    str xzr, [x19, #WC_CH_WISH]
    ADDR x0, cl_e_db_full
    mov x1, #cl_e_db_full_len
    bl SYM(error_database)
    b .crb_ret
.crb_not_mine:
    mov x0, #NOT_MINE
.crb_ret:
    mov x19, x0
    mov x0, #0
    bl SYM(change_set_attribution)
    mov x0, x19
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// int64_t cmd_reopen(void): `br reopen [IDS...] [OPTIONS...]`
FN(cmd_reopen)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95] = STR parts[2] for "Reopened: " + reason

    ADDR x0, cl_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cr_not_mine

1:  mov x0, #CCX_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #L_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    str x20, [x19, #CCX_LINE]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x21, [x19, #CCX_SETUP]

    mov x0, #CMD_REOPEN
    mov x1, x20
    bl SYM(line_command)
    cbnz x0, .cr_not_mine

    // Reject unported globals
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cr_not_mine

    mov x22, #CLF_IS_REOPEN
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    tbz x10, #0, 2f
    orr x22, x22, #CLF_IS_JSON
2:  tbz x10, #1, 3f
    orr x22, x22, #CLF_IS_NO_DB
3:  tbz x10, #2, 4f
    orr x22, x22, #CLF_IS_QUIET
4:  tbz x10, #4, 5f
    orr x22, x22, #CLF_IS_TOON

5:  // Optional --reason: build trimmed "Reopened: <reason>" in CCX_TCMT_TRIM
    mov x0, x20
    mov w1, #OPT_REASON
    bl SYM(line_value)
    cbz x0, 6f
    mov x23, x0
    bl cl_c_len
    stp x23, x0, [x19, #CCX_REASON]
    orr x22, x22, #CLF_HAS_REASON
    ADDR x9, cl_s_reopened_pfx
    mov x10, #10
    stp x9, x10, [sp, #64]
    stp x23, x0, [sp, #80]
    add x0, sp, #64
    mov x1, #2
    add x2, x19, #CCX_TCMT_RAW
    bl cl_cat
    ldp x0, x1, [x19, #CCX_TCMT_RAW]
    add x2, x19, #CCX_TCMT_TRIM
    bl cl_trim_utf8

6:  str x22, [x19, #CCX_FLAGS]

    // Determine rich TTY mode and terminal width before touching disk (-q uses plain text)
    tst x22, #(CLF_IS_JSON | CLF_IS_TOON | CLF_IS_QUIET)
    b.ne 7f
    bl SYM(rich_mode)
    tbnz x0, #63, .cr_not_mine
    cbz x0, 7f
    bl SYM(rich_width)
    tbnz x0, #63, .cr_not_mine
    orr x22, x22, #CLF_IS_RICH
    str x22, [x19, #CCX_FLAGS]

7:  mov x0, x19
    bl cl_open_setup
    cbnz x0, .cr_not_mine
    bl SYM(setup_no_db)
    cbz x0, 8f
    orr x22, x22, #CLF_IS_NO_DB
    str x22, [x19, #CCX_FLAGS]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    orr x10, x10, #F_NO_DB
    str x10, [x9, #CTX_FLAGS]
8:  bl SYM(setup_prefix_unusable)
    cbnz x0, .cr_not_mine

9:  mov x0, x21
    mov x1, x20
    add x2, x19, #CCX_ACTOR
    bl SYM(write_actor)
    cbnz x0, .cr_not_mine

    // Positional IDs or id-less (last-touched)
    ldr w23, [x20, #L_NWORDS]
    cbnz w23, 10f
    mov x0, x19
    bl cl_check_idless
    b 15f
10: lsl x0, x23, #4
    bl SYM(arena_alloc)
    stp x0, x23, [x19, #CCX_RAW_IDS]
    mov x24, x0
    mov x22, #0
11: cmp x22, x23
    b.hs 15f
    ldr x9, [x20, #L_WORDS]
    ldr x0, [x9, x22, lsl #3]
    add x10, x24, x22, lsl #4
    str x0, [x10]
    bl cl_c_len
    add x9, x24, x22, lsl #4
    str x0, [x9, #8]
    add x22, x22, #1
    b 11b

15: // Step-0 error in --no-db mode runs under HOLD_TWO (before HOLD_JSONL).
    ldr x9, [x19, #CCX_PRE_ERR_F]
    cbz x9, 154f
    bl SYM(setup_words_early)
    cbz x0, 155f
    mov x0, x19
    bl cl_emit_nodb_pre_err
    b .cr_ret
154:
    ldr x9, [x19, #CCX_ELSEWHERE]
    cbnz x9, .cr_not_mine
155:
    mov x0, x21
    mov x1, #0
    ADDR x2, cl_reopen_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cr_ret

    // ---- Step 5: Emit reopen output (S19.4; -q still prints plain text!) ----
    ldr x22, [x19, #CCX_FLAGS]
    tst x22, #(CLF_IS_JSON | CLF_IS_TOON)
    b.eq .cr_emit_human

    // JSON: {"reopened":[{"id":...,"title":...,"status":"open"},...][,"skipped":[{"id":...,"reason":...},...]]}\n
    CPUT cl_j_reopen_obj
    ldr x23, [x19, #CCX_DONE_ISS]
    ldr x24, [x19, #CCX_NDONE]
    mov x21, #0
20: cmp x21, x24
    b.hs 22f
    cbz x21, 21f
    CPUT cl_j_comma
21: ldr x20, [x23, x21, lsl #3]
    CPUT cl_j_id
    ldp x0, x1, [x20, #I_ID]
    bl SYM(out_quoted)
    CPUT cl_j_title
    ldp x0, x1, [x20, #I_TITLE]
    bl SYM(out_quoted)
    CPUT cl_j_st_open
    add x21, x21, #1
    b 20b
22: ldr x24, [x19, #CCX_NSKIPS]
    cbz x24, 23f
    CPUT cl_j_skip_mid
    ldr x0, [x19, #CCX_SKIPS]
    mov x1, x24
    bl cl_emit_skip_json_rows
23: mov x0, x19
    bl cl_end_object
    mov x0, #0
    b .cr_ret

.cr_emit_human:
    tbz x22, #CLB_IS_RICH, 29f
    mov x0, x19
    bl cl_emit_reopen_rich
    b 39f
29: // "✓ Reopened ID: TITLE[ (REASON)]\n" then "⊘ Skipped ID: REASON\n"
    ldr x23, [x19, #CCX_DONE_ISS]
    ldr x24, [x19, #CCX_NDONE]
    mov x21, #0
30: cmp x21, x24
    b.hs 33f
    ldr x20, [x23, x21, lsl #3]
    CPUT cl_t_reopened
    ldp x0, x1, [x20, #I_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    ldp x0, x1, [x20, #I_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    tbz x22, #CLB_HAS_REASON, 31f
    CPUT cl_t_lparen
    ldp x0, x1, [x19, #CCX_REASON]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_rparen_nl
    b 32f
31: CPUT cl_t_nl
32: add x21, x21, #1
    b 30b

33: ldr x23, [x19, #CCX_SKIPS]
    ldr x24, [x19, #CCX_NSKIPS]
    mov x21, #0
34: cmp x21, x24
    b.hs 39f
    add x20, x23, x21, lsl #5
    CPUT cl_t_skipped
    ldp x0, x1, [x20, #CS_ID]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_sk_colsp
    ldp x0, x1, [x20, #CS_WHY]
    mov x2, #0
    bl SYM(out_clean)
    CPUT cl_t_nl
    add x21, x21, #1
    b 34b
39: tbnz x22, #CLB_IS_QUIET, 395f
    ldp x0, x1, [x19, #CCX_WARNS]
    ubfx x2, x22, #CLB_IS_RICH, #1
    bl SYM(capacity_say)
395:
    mov x0, #0
    b .cr_ret

.cr_not_mine:
    mov x0, #NOT_MINE
.cr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(cmd_reopen)

// cl_emit_reopen_rich(x0 = CL_CTX *ctx): render_reopen_rich (reopen.rs:433)
.p2align 2
cl_emit_reopen_rich:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95] = STR scratch
    mov x19, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0

    ldr x21, [x19, #CCX_NDONE]
    ldr x22, [x19, #CCX_NSKIPS]
    orr x9, x21, x22
    cbnz x9, 1f
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_r_none
    mov x3, #cl_r_none_len
    bl SYM(txt_add)
    b 5f

1:  ldr x23, [x19, #CCX_DONE_ISS]
    mov x24, #0
2:  cmp x24, x21
    b.hs 3f
    ldr x25, [x23, x24, lsl #3]
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, cl_r_chk
    mov x3, #cl_r_chk_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, cl_r_reopened
    mov x3, #cl_r_reopened_len
    bl SYM(txt_add)
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    mov x1, #ST_BOLD
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_sk_colsp
    mov x3, #cl_sk_colsp_len
    bl SYM(txt_add)
    ldp x9, x10, [x25, #I_TITLE]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    ldp x1, x2, [sp, #80]
    bl SYM(txt_put)
    ldr x9, [x19, #CCX_FLAGS]
    tbz x9, #CLB_HAS_REASON, 21f
    mov x0, x20
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x20
    ADDR x1, cl_t_lparen
    mov x2, #cl_t_lparen_len
    bl SYM(txt_put)
    ldp x9, x10, [x19, #CCX_REASON]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    ldp x1, x2, [sp, #80]
    bl SYM(txt_put)
    mov x0, x20
    ADDR x1, cl_r_rparen
    mov x2, #cl_r_rparen_len
    bl SYM(txt_put)
21: mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, cl_r_status_lbl
    mov x3, #cl_r_status_lbl_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_ERROR
    ADDR x2, cl_s_closed
    mov x3, #6
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_r_arrow
    mov x3, #cl_r_arrow_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, cl_s_open
    mov x3, #4
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    add x24, x24, #1
    b 2b

3:  ldr x23, [x19, #CCX_SKIPS]
    mov x24, #0
4:  cmp x24, x22
    b.hs 5f
    add x25, x23, x24, lsl #5
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, cl_r_skip_icon
    mov x3, #cl_r_skip_icon_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_WARNING
    ADDR x2, cl_r_skip_pfx
    mov x3, #cl_r_skip_pfx_len
    bl SYM(txt_add)
    ldp x9, x10, [x25, #CS_ID]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    mov x1, #ST_BOLD
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_sk_colsp
    mov x3, #cl_sk_colsp_len
    bl SYM(txt_add)
    ldp x9, x10, [x25, #CS_WHY]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    mov x0, x20
    mov x1, #ST_DIM
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, cl_t_nl
    mov x3, #1
    bl SYM(txt_add)
    add x24, x24, #1
    b 4b

5:  ADDR x1, cl_r_title_many
    mov x2, #cl_r_title_many_len
    cmp x21, #1
    b.ne 6f
    cbnz x22, 6f
    ADDR x1, cl_r_title_one
    mov x2, #cl_r_title_one_len
6:  mov x0, #ST_BOLD
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)

    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

NOTE_STACK
