// cmd_coordination.S (arm64): `br coordination status` (alias `coord status`).
// Rules: S30.1-S30.4, S95 (`workflow.status_groups.ready`, `workflow.capacity`), S36 (TOON/--stats via toon_finish).
// Reference: beads_rattle/src/coordination.rt, shell/src/coordination.rt, beads_rust v0.7.6 src/cli/commands/coordination.rs.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "db.h"
#include "asked.h"

// JSONV constants (matching api.h & jsonv.S)
#define JV_NULL           0
#define JV_BOOL           1
#define JV_U64            2
#define JV_I64            3
#define JV_F64            4
#define JV_STR            5
#define JV_ARRAY          6
#define JV_OBJECT         7
#define JV_KIND           0
#define JV_A              8
#define JV_B              16
#define JV_SIZE           24
#define JERR_MSG_P        0
#define JERR_MSG_N        8
#define JERR_LINE         16
#define JERR_COL          24
#define JERR_SIZE         32

// POLICY_CAP_RULE (56B) & POLICY_CAP_INFO (88B) offsets (matching api.h & policy.S)
#define PCR_NAME          0
#define PCR_IS_GROUP      16
#define PCR_STATUSES      24
#define PCR_NSTATUSES     32
#define PCR_SOFT          40
#define PCR_HARD          48
#define PCR_SIZE          56

#define PCI_RULES         0
#define PCI_NRULES        8
#define PCI_PROVS         16
#define PCI_NPROVS        24
#define PCI_MODE          32
#define PCI_ACTIVE        48
#define PCI_HAS_ACTING    56
#define PCI_HAS_OTHER     64
#define PCI_REQ_EXP       72
#define PCI_MAX_TTL       80
#define PCI_SIZE          88

// Parsed reservation row (144 bytes)
#define RR_HOLDER         0     // STR (16)
#define RR_PATH           16    // STR (16)
#define RR_REASON         32    // STR (16; p==0 if None)
#define RR_THREAD         48    // STR (16; p==0 if None)
#define RR_EXPIRES        64    // DATE (16)
#define RR_RELEASED       80    // DATE (16)
#define RR_HOLDER_KEY     96    // STR (16: ascii-lower trimmed holder)
#define RR_PATH_TRIM      112   // STR (16: trimmed path)
#define RR_EXCLUSIVE      128   // u32
#define RR_HAS_REL        132   // u32
#define RR_SIZE           144

// Parsed agent row (96 bytes)
#define AR_NAME           0     // STR (16)
#define AR_TASK           16    // STR (16)
#define AR_CONTACT        32    // STR (16)
#define AR_ACTIVE         48    // DATE (16)
#define AR_KEY            64    // STR (16: ascii-lower trimmed name)
#define AR_SIZE           96

// Active capacity exemption row from DB (48 bytes)
#define CX_IID            0     // STR (16)
#define CX_NAME_LO        16    // STR (16: ascii-lower trimmed capacity_name)
#define CX_IS_GROUP       32    // u64: 0=status, 1=group
#define CX_SIZE           48

// Claim row (176 bytes)
#define CL_AT             0     // u64: issue index in SET
#define CL_DEP_CNT        8     // u64
#define CL_DPT_CNT        16    // u64
#define CL_CMTS           24    // COMMENT* (newest-first copied array)
#define CL_NSHOWN         32    // u64: count to display (<= comment_limit)
#define CL_AGENT          40    // AGENT_ROW* or 0
#define CL_ASSIGNEE       48    // STR (16: trimmed)
#define CL_UPDATED        64    // DATE (16: effective updated)
#define CL_AGE            80    // u64
#define CL_STALE_MIN      88    // u64
#define CL_ABAND_MIN      96    // u64
#define CL_EV_RES         104   // RES_ROW* or 0
#define CL_OWNER          112   // u32: 0=swarm_agent, 1=human, 2=unknown
#define CL_EV_KIND        116   // u32: 0=no_snap, 1=no_res, 2=active, 3=expired
#define CL_EV_BITS        120   // u32: bit0=holder, bit1=issue, bit2=comment
#define CL_CLASS          124   // u32: 0..5
#define CL_ACTION         128   // u32: 0..4
#define CL_RECLAIM        132   // u32: 0/1
#define CL_CONFIRM        136   // u32: 0/1
#define CL_SIZE           144

// CSTATE (allocated zeroed in arena)
#define CS_IS_JSON        0     // u32
#define CS_IS_QUIET       4     // u32
#define CS_OWNER_KIND     8     // u32: 0=swarm_agent, 1=human, 2=unknown
#define CS_HAS_RES_SNAP   12    // u32: 1 if --reservations passed
#define CS_CMT_LIMIT      16    // u64: --comments (default 2)
#define CS_RES_PATH       24    // const char* or 0
#define CS_AGENTS_PATH    32    // const char* or 0
#define CS_NOW_SEC        40    // i64 (16B DATE at CS_NOW_SEC)
#define CS_NOW_NS         48    // u32
#define CS_NOW_ZERO       52    // u32
#define CS_READY_NOW      56    // i64
#define CS_POL            64    // POLICY*
#define CS_RDY_ST         72    // const STR*
#define CS_RDY_CNT        80    // u64
#define CS_EXS            88    // CAP_EX*
#define CS_NEXS           96    // u64
#define CS_RES            104   // RES_ROW*
#define CS_NRES           112   // u64
#define CS_AGENTS         120   // AGENT_ROW*
#define CS_NAGENTS        128   // u64
#define CS_BMARKS         136   // uint8_t*
#define CS_IN_CNT         144   // uint64_t*
#define CS_WS_OPEN        152   // u64
#define CS_WS_READY       160   // u64
#define CS_WS_BLOCKED     168   // u64
#define CS_WS_IN_PROG     176   // u64
#define CS_WS_DEFERRED    184   // u64
#define CS_WS_CLOSED      192   // u64
#define CS_CLAIMS         200   // CLAIM_ROW*
#define CS_NCLAIMS        208   // u64
#define CS_T_TOTAL        216   // u64
#define CS_T_UNASSIGNED   224   // u64
#define CS_T_FRESH        232   // u64
#define CS_T_BLOCKED_ACT  240   // u64
#define CS_T_STALE        248   // u64
#define CS_T_ABANDONED    256   // u64
#define CS_T_NO_SNAP      264   // u64
#define CS_CAP_INFO       272   // POLICY_CAP_INFO (88 bytes -> 360)
#define CS_LINE           360   // LINE (32 bytes -> 392)
#define CS_SETUP          392   // SETUP (128 bytes -> 520)
#define CS_SET            520   // SET (64 bytes -> 584)
#define CS_SIZE           592

// 9999-12-31T23:59:59Z = 253402300799
#define CO_MAX_SEC_LO     0x417f
#define CO_MAX_SEC_MID    0xfff4
#define CO_MAX_SEC_HI     0x003a

.macro CO_PUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

RODATA
co_empty_z:            .byte 0
co_s_wisp:             .ascii "-wisp-"
co_s_external:         .ascii "external:"
co_s_human:            .asciz "human"
co_s_unknown:          .asciz "unknown"
co_s_all:              .ascii "all"
co_s_open:             .ascii "open"
co_s_in_progress:      .ascii "in_progress"
co_s_deferred:         .ascii "deferred"
co_s_closed:           .ascii "closed"
co_s_tombstone:        .ascii "tombstone"
co_s_pinned:           .ascii "pinned"
co_s_status:           .ascii "status"
co_s_group:            .ascii "group"
co_t_cap_ex:           .ascii "capacity_exemptions"
co_t_cap_occ:          .ascii "capacity_occupancy"
co_f_snap:             .asciz "coordination_snapshot"

// Snapshot JSON key names
co_k_reservations:     .ascii "reservations"
co_k_agents:           .ascii "agents"
co_k_holder:           .asciz "holder"
co_k_path_pattern:     .asciz "path_pattern"
co_k_exclusive:        .asciz "exclusive"
co_k_expires_ts:       .asciz "expires_ts"
co_k_reason:           .asciz "reason"
co_k_released_ts:      .asciz "released_ts"
co_k_thread_id:        .asciz "thread_id"
co_k_name:             .asciz "name"
co_k_task_desc:        .asciz "task_description"
co_k_last_active:      .asciz "last_active_ts"
co_k_contact_pol:      .asciz "contact_policy"
co_k_object:           .asciz "object"

TEXT_LIT co_kind_res,       "reservation"
TEXT_LIT co_kind_agent,     "agent"
TEXT_LIT co_arr_res,        "reservations"
TEXT_LIT co_arr_agent,      "agents"

// Snapshot validation error fragments
TEXT_LIT co_e_read1,        "failed to read "
TEXT_LIT co_e_snap_sp,      " snapshot "
TEXT_LIT co_e_col_sp,       ": "
TEXT_LIT co_e_scalar_tail,  " must be a JSON object, JSON array, or JSONL stream"
TEXT_LIT co_e_inv_pre,      "invalid "
TEXT_LIT co_e_inv_arr,      " snapshot array "
TEXT_LIT co_e_inv_obj,      " snapshot object "
TEXT_LIT co_e_inv_fld1,     " snapshot field `"
TEXT_LIT co_e_inv_fld2,     "` in "
TEXT_LIT co_e_miss1,        ": missing field `"
TEXT_LIT co_e_btick,        "`"
TEXT_LIT co_e_parse1,       "failed to parse "
TEXT_LIT co_e_as_json,      " as JSON ("
TEXT_LIT co_e_or_jsonl,     ") or JSONL (line "
TEXT_LIT co_e_in_sp,        " in "
TEXT_LIT co_e_not_valid,    " is not a valid "
TEXT_LIT co_e_row_col,      " row: "
TEXT_LIT co_e_miss_no_col,  "missing field `"
TEXT_LIT co_e_rpar,         ")"

// Shared words
TEXT_LIT co_w_swarm,        "swarm_agent"
TEXT_LIT co_w_human,        "human"
TEXT_LIT co_w_unknown,      "unknown"
TEXT_LIT co_w_unassigned,   "unassigned"
TEXT_LIT co_w_fresh,        "fresh"
TEXT_LIT co_w_blk_act,      "blocked_by_active_reservation"
TEXT_LIT co_w_stale,        "stale_candidate"
TEXT_LIT co_w_abandoned,    "abandoned_likely"
TEXT_LIT co_w_no_snap,      "no_mail_snapshot"
TEXT_LIT co_w_observe,      "observe"
TEXT_LIT co_w_ask_owner,    "ask_owner"
TEXT_LIT co_w_inspect,      "inspect_mail"
TEXT_LIT co_w_reclaim,      "reclaim_candidate"
TEXT_LIT co_w_leave_act,    "leave_active"
TEXT_LIT co_w_true,         "true"
TEXT_LIT co_w_false,        "false"
TEXT_LIT co_w_utc,          " UTC"
TEXT_LIT co_w_none,         "none"
TEXT_LIT co_w_paren_un,     "(unassigned)"
TEXT_LIT co_w_paren_none,   "(none)"
TEXT_LIT co_w_h_match,      "holder_matches_assignee"
TEXT_LIT co_w_i_match,      "issue_id"
TEXT_LIT co_w_c_match,      "comment_path"

// Evidence summary & reclaim command fragments
TEXT_LIT co_ev_1,           "updated_at="
TEXT_LIT co_ev_2,           ", assignee="
TEXT_LIT co_ev_3,           ", owner_kind="
TEXT_LIT co_ev_4,           ", age_minutes="
TEXT_LIT co_ev_5,           ", stale_threshold_minutes="
TEXT_LIT co_ev_6,           ", abandoned_threshold_minutes="
TEXT_LIT co_ev_7,           ", reservation_status="
TEXT_LIT co_ev_rs_nosnap,   "no_snapshot"
TEXT_LIT co_ev_rs_nores,    "no_reservation"
TEXT_LIT co_ev_rs_act1,     "active(holder="
TEXT_LIT co_ev_rs_act2,     ",expires_at="
TEXT_LIT co_ev_rs_exp1,     "expired(holder="
TEXT_LIT co_ev_rs_exp2,     ",released_at="
TEXT_LIT co_sh_empty,       "''"
TEXT_LIT co_sh_q,           "'"
TEXT_LIT co_sh_esc_q,       "'\"'\"'"
TEXT_LIT co_rc_msg1,        "reclaim: previous in_progress claim appears abandoned; evidence: "
TEXT_LIT co_rc_msg2,        "; no active reservation found in supplied snapshot; pane_status=not_checked_by_br"
TEXT_LIT co_rc_cmd1a,       "br comments add "
TEXT_LIT co_rc_cmd1b,       " --author \"$AGENT_NAME\" --message "
TEXT_LIT co_rc_cmd1c,       " --json"
TEXT_LIT co_rc_cmd2a,       "br update "
TEXT_LIT co_rc_cmd2b,       " --claim --json"

// JSON literals
TEXT_LIT co_j_comma,        ","
TEXT_LIT co_j_quote,        "\""
TEXT_LIT co_j_rbrace,       "}"
TEXT_LIT co_j_rbrack,       "]"
TEXT_LIT co_j_head,         "{\"schema_version\":\"br.coordination.v1\",\"generated_at\":\""
TEXT_LIT co_j_sum_tot,      "\",\"summary\":{\"total_claims\":"
TEXT_LIT co_j_ws_open,      ",\"workspace\":{\"open\":"
TEXT_LIT co_j_ws_rdy,       ",\"ready\":"
TEXT_LIT co_j_ws_blk,       ",\"blocked\":"
TEXT_LIT co_j_ws_ip,        ",\"in_progress\":"
TEXT_LIT co_j_ws_def,       ",\"deferred\":"
TEXT_LIT co_j_ws_cls,       ",\"closed\":"
TEXT_LIT co_j_sum_un,       "},\"unassigned\":"
TEXT_LIT co_j_sum_fr,       ",\"fresh\":"
TEXT_LIT co_j_sum_ba,       ",\"blocked_by_active_reservation\":"
TEXT_LIT co_j_sum_st,       ",\"stale_candidate\":"
TEXT_LIT co_j_sum_ab,       ",\"abandoned_likely\":"
TEXT_LIT co_j_sum_ns,       ",\"no_mail_snapshot\":"
TEXT_LIT co_j_sum_amb,      ",\"ambiguous\":0},\"claims\":["
TEXT_LIT co_j_end,          "}\n"

// Claim JSON literals
TEXT_LIT co_j_cl_head,      "{\"issue\":{\"id\":"
TEXT_LIT co_j_title,        ",\"title\":"
TEXT_LIT co_j_status,       ",\"status\":"
TEXT_LIT co_j_priority,     ",\"priority\":"
TEXT_LIT co_j_type,         ",\"issue_type\":"
TEXT_LIT co_j_labels,       ",\"labels\":["
TEXT_LIT co_j_dep_cnt,      "],\"dependency_count\":"
TEXT_LIT co_j_dpt_cnt,      ",\"dependent_count\":"
TEXT_LIT co_j_cmts,         ",\"latest_comments\":["
TEXT_LIT co_j_cmt_auth,     "{\"author\":"
TEXT_LIT co_j_cmt_txt,      ",\"text\":"
TEXT_LIT co_j_cmt_cat,      ",\"created_at\":"
TEXT_LIT co_j_ag_head,      ",\"agent\":{\"name\":"
TEXT_LIT co_j_ag_task,      ",\"task_description\":"
TEXT_LIT co_j_ag_act,       ",\"last_active_ts\":\""
TEXT_LIT co_j_ag_con,       "\",\"contact_policy\":"
TEXT_LIT co_j_as_head,      ",\"assessment\":{"
TEXT_LIT co_j_as_asn,       "\"assignee\":"
TEXT_LIT co_j_as_ok,        "\"owner_kind\":\""
TEXT_LIT co_j_as_uat,       "\",\"updated_at\":\""
TEXT_LIT co_j_as_age,       "\",\"updated_age_minutes\":"
TEXT_LIT co_j_as_sthr,      ",\"stale_threshold_minutes\":"
TEXT_LIT co_j_as_athr,      ",\"abandoned_threshold_minutes\":"
TEXT_LIT co_j_as_res,       ",\"reservation\":"
TEXT_LIT co_j_r_nosnap,     "{\"state\":\"no_snapshot\"}"
TEXT_LIT co_j_r_nores,      "{\"state\":\"no_reservation\"}"
TEXT_LIT co_j_r_act1,       "{\"state\":\"active\",\"detail\":{\"holder\":"
TEXT_LIT co_j_r_act2,       ",\"expires_at\":\""
TEXT_LIT co_j_r_exp1,       "{\"state\":\"expired\",\"detail\":{\"holder\":"
TEXT_LIT co_j_r_exp2,       ",\"released_at\":\""
TEXT_LIT co_j_prov1,        ",\"provenance\":{\"path_pattern\":"
TEXT_LIT co_j_prov_ex,      ",\"exclusive\":"
TEXT_LIT co_j_prov_rea,     ",\"reason\":"
TEXT_LIT co_j_prov_exp,     ",\"expires_ts\":\""
TEXT_LIT co_j_prov_rel,     ",\"released_ts\":\""
TEXT_LIT co_j_prov_thr,     ",\"thread_id\":"
TEXT_LIT co_j_prov_mo,      ",\"matched_on\":["
TEXT_LIT co_j_prov_end,     "]}}}"
TEXT_LIT co_j_as_cls,       ",\"classification\":\""
TEXT_LIT co_j_as_act,       "\",\"recommended_action\":\""
TEXT_LIT co_j_as_src_no,    "\",\"evidence_sources\":[\"issue_metadata\",\"policy_threshold\",\"no_agent_mail_snapshot\"]}"
TEXT_LIT co_j_as_src_yes,   "\",\"evidence_sources\":[\"issue_metadata\",\"policy_threshold\",\"agent_mail_snapshot\"]}"
TEXT_LIT co_j_cl_rec,       ",\"reclaim_allowed_by_policy\":"
TEXT_LIT co_j_cl_conf,      ",\"required_human_confirmation\":"
TEXT_LIT co_j_cl_ev,        ",\"evidence_summary\":"
TEXT_LIT co_j_cl_sc_empty,  ",\"suggested_commands\":[]}"
TEXT_LIT co_j_cl_sc1,       ",\"suggested_commands\":[{\"purpose\":\"add_reclaim_audit_comment\",\"command\":"
TEXT_LIT co_j_cl_sc2,       "},{\"purpose\":\"claim_issue\",\"command\":"
TEXT_LIT co_j_cl_sc_end,    "}]}"

// Capacity JSON literals
TEXT_LIT co_j_cap_open,     ",\"capacity\":["
TEXT_LIT co_j_cap_name,     "{\"name\":"
TEXT_LIT co_j_cap_kst,      ",\"kind\":\"status\",\"scope\":\"repository\",\"counted\":"
TEXT_LIT co_j_cap_kgr,      ",\"kind\":\"group\",\"scope\":\"repository\",\"counted\":"
TEXT_LIT co_j_cap_ex,       ",\"exempt\":"
TEXT_LIT co_j_cap_soft,     ",\"soft_limit\":"
TEXT_LIT co_j_cap_hard,     ",\"hard_limit\":"
TEXT_LIT co_j_cap_rem,      ",\"remaining\":"
TEXT_LIT co_j_cap_state,    ",\"state\":\""
TEXT_LIT co_j_cap_over,     "over-hard"
TEXT_LIT co_j_cap_at,       "at-hard"
TEXT_LIT co_j_cap_sl,       "soft-limit"
TEXT_LIT co_j_cap_ok,       "healthy"
TEXT_LIT co_j_cap_mode,     "\",\"counting_mode\":\"all\",\"policy_path\":"
TEXT_LIT co_j_cap_pp_st,    "workflow.capacity.statuses."
TEXT_LIT co_j_cap_pp_gr,    "workflow.capacity.groups."

// Plain text output literals
TEXT_LIT co_t_hdr1,         "Coordination status ("
TEXT_LIT co_t_hdr_1,        " claim):\n"
TEXT_LIT co_t_hdr_n,        " claims):\n"
TEXT_LIT co_t_ws1,          "Workspace: open "
TEXT_LIT co_t_ws2,          " | ready "
TEXT_LIT co_t_ws3,          " | blocked "
TEXT_LIT co_t_ws4,          " | deferred "
TEXT_LIT co_t_ws5,          " | closed "
TEXT_LIT co_t_noclaims,     "No claims.\n"
TEXT_LIT co_t_l1a,          "- "
TEXT_LIT co_t_l1b,          " [P"
TEXT_LIT co_t_sp,           " "
TEXT_LIT co_t_l1c,          "] "
TEXT_LIT co_t_nl,           "\n"
TEXT_LIT co_t_l2a,          "  assignee: "
TEXT_LIT co_t_l2b,          " | age: "
TEXT_LIT co_t_l2c,          "m | classification: "
TEXT_LIT co_t_l2d,          " | next_action: "
TEXT_LIT co_t_l3a,          "  deps: "
TEXT_LIT co_t_l3b,          " | dependents: "
TEXT_LIT co_t_l3c,          " | labels: "
TEXT_LIT co_t_ag1,          "  agent: "
TEXT_LIT co_t_ag2,          " | last_active: "
TEXT_LIT co_t_ag3,          " | contact: "
TEXT_LIT co_t_res_act,      "  reservation: active holder="
TEXT_LIT co_t_res_exp,      "  reservation: expired holder="
TEXT_LIT co_t_res_p,        " path="
TEXT_LIT co_t_res_mo,       " matched_on="
TEXT_LIT co_t_l4a,          "  advisory: reclaim_allowed_by_policy="
TEXT_LIT co_t_l4b,          " | required_human_confirmation="
TEXT_LIT co_t_l4c,          " | evidence: "
TEXT_LIT co_t_sc,           "  suggested_command: "
TEXT_LIT co_t_cmt,          "  latest_comment: "
TEXT_LIT co_t_col_sp,       ": "

TEXT

// ============================================================================
// Basic string, date, and numeric helpers
// ============================================================================

.p2align 2
co_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
co_parse_u64:
    ldrb w2, [x0]
    cmp w2, #'+'
    b.ne 1f
    add x0, x0, #1
1:  mov x2, #0
    mov x3, #0
    movz x4, #0x9999
    movk x4, #0x9999, lsl #16
    movk x4, #0x9999, lsl #32
    movk x4, #0x1999, lsl #48
    mov x5, #10
2:  ldrb w6, [x0], #1
    cbz w6, 4f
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
    b 2b
4:  cbz x3, 9f
    str x2, [x1]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

.p2align 2
co_out_quoted_safe:
    cbnz x1, 1f
    ADDR x0, co_empty_z
1:  b SYM(out_quoted)

// co_is_external_exact(x0 = p, x1 = n) -> 1 if starts with exact "external:". Leaf.
.p2align 2
co_is_external_exact:
    cmp x1, #9
    b.lo 9f
    ADDR x2, co_s_external
    mov x3, #0
1:  ldrb w4, [x0, x3]
    ldrb w5, [x2, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    cmp x3, #9
    b.lo 1b
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// co_eq_lit(x0 = p, x1 = n, x2 = lit_p, x3 = lit_n) -> 1 if byte-equal.
.p2align 2
co_eq_lit:
    cmp x1, x3
    b.ne 9f
    cbz x1, 8f
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// co_eq_ascii_ci(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if ASCII case-insensitive equal. Leaf.
.p2align 2
co_eq_ascii_ci:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w6, w5, #'A'
    cmp w6, #25
    b.hi 2f
    add w5, w5, #32
2:  ldrb w6, [x2, x4]
    sub w7, w6, #'A'
    cmp w7, #25
    b.hi 3f
    add w6, w6, #32
3:  cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// co_contains(x0 = hay_p, x1 = hay_n, x2 = needle_p, x3 = needle_n) -> 1 if exact byte substring found. Leaf.
.p2align 2
co_contains:
    cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    sub x4, x1, x3                  // max start offset
    mov x5, #0
1:  cmp x5, x4
    b.hi 9f
    mov x6, #0
2:  cmp x6, x3
    b.hs 8f
    add x7, x5, x6
    ldrb w9, [x0, x7]
    ldrb w10, [x2, x6]
    cmp w9, w10
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// co_ascii_lower_trim(x0 = p, x1 = n, x2 = STR *out): trims Unicode whitespace then copies ASCII-lowercased to arena.
.p2align 2
co_ascii_lower_trim:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = tmp STR
    mov x19, x2                     // out
    stp x0, x1, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldr x20, [sp, #40]              // trimmed len
    add x0, x20, #1
    bl SYM(arena_alloc)
    ldr x9, [sp, #32]               // trimmed ptr
    mov x10, #0
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x9, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 11f
    add w11, w11, #32
11: strb w11, [x0, x10]
    add x10, x10, #1
    b 1b
2:  stp x0, x20, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// co_dup_str(x0 = p, x1 = n, x2 = STR *out): copies bytes into arena.
.p2align 2
co_dup_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  stp x0, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// co_date_earlier(x0 = const DATE *a, x1 = const DATE *b) -> 1 if a < b strictly, else 0. Leaf.
.p2align 2
co_date_earlier:
    ldr x2, [x0]
    ldr x3, [x1]
    cmp x2, x3
    b.lt 8f
    b.gt 9f
    ldr w4, [x0, #8]
    ldr w5, [x1, #8]
    cmp w4, w5
    b.lo 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// co_effective_updated(x0 = const ISSUE *it, x1 = DATE *out) -> 0 or NOT_MINE. Leaf.
.p2align 2
co_effective_updated:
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
    movk w13, #0x3b9a, lsl #16
    cmp w10, w13
    b.hs 9f
    str x9, [x1]
    str w10, [x1, #8]
    str wzr, [x1, #12]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// co_age_minutes(x0 = const DATE *now, x1 = const DATE *updated) -> u64 minutes. Leaf.
.p2align 2
co_age_minutes:
    ldr x2, [x0]
    ldr w3, [x0, #8]
    ldr x4, [x1]
    ldr w5, [x1, #8]
    cmp x2, x4
    b.lt 8f
    b.gt 1f
    cmp w3, w5
    b.lo 8f
1:  sub x6, x2, x4
    cmp w3, w5
    b.hs 2f
    cbz x6, 8f
    sub x6, x6, #1
2:  mov x7, #60
    udiv x0, x6, x7
    ret
8:  mov x0, #0
    ret

// co_out_utc_display(x0 = const DATE *d): writes "YYYY-MM-DD HH:MM:SS[.frac] UTC" to out buffer.
.p2align 2
co_out_utc_display:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    bl SYM(out_date)                // emits "YYYY-MM-DDTHH:MM:SS[.frac]Z"
    ldp x9, x10, [x19, #CTX_OUT_PTR]
    sub x21, x10, x20               // len written
    cmp x21, #12
    b.lo 1f
    add x11, x9, x20
    mov w12, #' '
    strb w12, [x11, #10]            // 'T' -> ' '
    sub x10, x10, #1                // drop trailing 'Z'
    str x10, [x19, #CTX_OUT_LEN]
1:  CO_PUT co_w_utc
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// co_out_shell_quote(x0 = p, x1 = n): writes single-quoted shell text to out buffer.
.p2align 2
co_out_shell_quote:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbnz x1, 1f
    CO_PUT co_sh_empty
    b 9f
1:  mov x19, x0                     // p
    mov x20, x1                     // n
    CO_PUT co_sh_q
    mov x21, #0                     // i
    mov x22, #0                     // run start
2:  cmp x21, x20
    b.hs 4f
    ldrb w9, [x19, x21]
    cmp w9, #'\''
    b.ne 3f
    cmp x21, x22
    b.ls 21f
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
21: CO_PUT co_sh_esc_q
    add x21, x21, #1
    mov x22, x21
    b 2b
3:  add x21, x21, #1
    b 2b
4:  cmp x21, x22
    b.ls 5f
    add x0, x19, x22
    sub x1, x21, x22
    bl SYM(out_bytes)
5:  CO_PUT co_sh_q
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Snapshot validation error emitters (exact br VALIDATION_FAILED("coordination_snapshot", ...))
// ============================================================================

// co_err_snap_read(x0 = is_res, x1 = path C str, x2 = neg_errno) -> status 4 or NOT_MINE.
.p2align 2
co_err_snap_read:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = os_err STR
    // [sp, #64..79] = built msg STR
    mov x19, x0
    mov x20, x1
    mov x0, x2
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 9f
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    CO_PUT co_e_read1
    cbz x19, 1f
    CO_PUT co_kind_res
    b 2f
1:  CO_PUT co_kind_agent
2:  CO_PUT co_e_snap_sp
    mov x0, x20
    bl co_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    CO_PUT co_e_col_sp
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ADDR x0, co_f_snap
    ldp x1, x2, [sp, #64]
    bl SYM(error_validation)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// co_err_snap_scalar(x0 = is_res, x1 = path C str) -> status 4.
.p2align 2
co_err_snap_scalar:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = built msg STR
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    cbz x19, 1f
    CO_PUT co_kind_res
    b 2f
1:  CO_PUT co_kind_agent
2:  CO_PUT co_e_snap_sp
    mov x0, x20
    bl co_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    CO_PUT co_e_scalar_tail
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ADDR x0, co_f_snap
    ldp x1, x2, [sp, #48]
    bl SYM(error_validation)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// co_err_snap_missing(x0 = is_res, x1 = path C str, x2 = shape [0=array, 1=field, 2=object], x3 = missing C str) -> status 4.
.p2align 2
co_err_snap_missing:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = built msg STR
    mov x19, x0                     // is_res
    mov x20, x1                     // path
    mov x21, x2                     // shape
    mov x22, x3                     // missing C str
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    CO_PUT co_e_inv_pre
    cbz x19, 1f
    CO_PUT co_kind_res
    b 2f
1:  CO_PUT co_kind_agent
2:  cmp x21, #0
    b.eq 10f
    cmp x21, #1
    b.eq 11f
    CO_PUT co_e_inv_obj
    b 12f
10: CO_PUT co_e_inv_arr
    b 12f
11: CO_PUT co_e_inv_fld1
    cbz x19, 111f
    CO_PUT co_arr_res
    b 112f
111:
    CO_PUT co_arr_agent
112:
    CO_PUT co_e_inv_fld2
12: mov x0, x20
    bl co_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    CO_PUT co_e_miss1
    mov x0, x22
    bl co_c_len
    mov x1, x0
    mov x0, x22
    bl SYM(out_bytes)
    CO_PUT co_e_btick
    mov x0, x24
    add x1, sp, #64
    bl SYM(out_taken)
    ADDR x0, co_f_snap
    ldp x1, x2, [sp, #64]
    bl SYM(error_validation)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// co_err_snap_jsonl(x0 = is_res, x1 = path C str, x2 = const STR *jerr_msg, x3 = line_idx, x4 = const STR *lerr_or_0, x5 = missing_cstr_or_0) -> status 4.
.p2align 2
co_err_snap_jsonl:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = built msg STR
    mov x19, x0                     // is_res
    mov x20, x1                     // path
    mov x21, x2                     // jerr_msg STR*
    mov x22, x3                     // line_idx
    mov x23, x4                     // lerr STR* or 0
    mov x24, x5                     // missing C str or 0
    ADDR x25, SYM(g_ctx)
    ldr x26, [x25, #CTX_OUT_LEN]
    CO_PUT co_e_parse1
    cbz x19, 1f
    CO_PUT co_kind_res
    b 2f
1:  CO_PUT co_kind_agent
2:  CO_PUT co_e_snap_sp
    mov x0, x20
    bl co_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    CO_PUT co_e_as_json
    ldp x0, x1, [x21]
    bl SYM(out_bytes)
    CO_PUT co_e_or_jsonl
    mov x0, x22
    bl SYM(out_u64)
    CO_PUT co_e_in_sp
    mov x0, x20
    bl co_c_len
    mov x1, x0
    mov x0, x20
    bl SYM(out_bytes)
    CO_PUT co_e_not_valid
    cbz x19, 3f
    CO_PUT co_kind_res
    b 4f
3:  CO_PUT co_kind_agent
4:  CO_PUT co_e_row_col
    cbz x23, 5f
    ldp x0, x1, [x23]
    bl SYM(out_bytes)
    b 6f
5:  CO_PUT co_e_miss_no_col
    mov x0, x24
    bl co_c_len
    mov x1, x0
    mov x0, x24
    bl SYM(out_bytes)
    CO_PUT co_e_btick
6:  CO_PUT co_e_rpar
    mov x0, x26
    add x1, sp, #80
    bl SYM(out_taken)
    ADDR x0, co_f_snap
    ldp x1, x2, [sp, #80]
    bl SYM(error_validation)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Snapshot JSON/JSONL row decoders & file loader
// ============================================================================

// co_parse_res_obj(x0 = const JSONV *obj, x1 = RES_ROW *out, x2 = const char **miss_out) -> 0 ok, 1 missing field (*miss_out set), NOT_MINE other error.
.p2align 2
co_parse_res_obj:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // obj
    mov x20, x1                     // out
    mov x21, x2                     // miss_out

    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.eq 1f
    ADDR x9, co_k_object
    str x9, [x21]
    mov x0, #1
    b .Lpro_ret

1:  // Required 1: holder (string)
    mov x0, x19
    ADDR x1, co_k_holder
    mov x2, #6
    bl SYM(jsonv_get)
    cbnz x0, 11f
    ADDR x9, co_k_holder
    str x9, [x21]
    mov x0, #1
    b .Lpro_ret
11: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #RR_HOLDER]

    // Required 2: path_pattern (string)
    mov x0, x19
    ADDR x1, co_k_path_pattern
    mov x2, #12
    bl SYM(jsonv_get)
    cbnz x0, 21f
    ADDR x9, co_k_path_pattern
    str x9, [x21]
    mov x0, #1
    b .Lpro_ret
21: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #RR_PATH]

    // Required 3: exclusive (bool)
    mov x0, x19
    ADDR x1, co_k_exclusive
    mov x2, #9
    bl SYM(jsonv_get)
    cbnz x0, 31f
    ADDR x9, co_k_exclusive
    str x9, [x21]
    mov x0, #1
    b .Lpro_ret
31: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_BOOL
    b.ne .Lpro_nm
    ldr x9, [x0, #JV_A]
    str w9, [x20, #RR_EXCLUSIVE]

    // Required 4: expires_ts (RFC3339 date string)
    mov x0, x19
    ADDR x1, co_k_expires_ts
    mov x2, #10
    bl SYM(jsonv_get)
    cbnz x0, 41f
    ADDR x9, co_k_expires_ts
    str x9, [x21]
    mov x0, #1
    b .Lpro_ret
41: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x0, x1, [x0, #JV_A]
    add x2, x20, #RR_EXPIRES
    bl SYM(date_read)
    cbnz x0, .Lpro_nm

    // Optional: reason (null or string)
    mov x0, x19
    ADDR x1, co_k_reason
    mov x2, #6
    bl SYM(jsonv_get)
    cbz x0, 5f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 5f
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x9, x10, [x0, #JV_A]
    // Ensure p != 0 for empty string "" (Some(""))
    cbnz x9, 51f
    ADDR x9, co_empty_z
51: stp x9, x10, [x20, #RR_REASON]

5:  // Optional: released_ts (null or date string)
    mov x0, x19
    ADDR x1, co_k_released_ts
    mov x2, #11
    bl SYM(jsonv_get)
    cbz x0, 6f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 6f
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x0, x1, [x0, #JV_A]
    add x2, x20, #RR_RELEASED
    bl SYM(date_read)
    cbnz x0, .Lpro_nm
    mov w9, #1
    str w9, [x20, #RR_HAS_REL]

6:  // Optional: thread_id (null or string)
    mov x0, x19
    ADDR x1, co_k_thread_id
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 7f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 7f
    cmp x9, #JV_STR
    b.ne .Lpro_nm
    ldp x9, x10, [x0, #JV_A]
    cbnz x9, 61f
    ADDR x9, co_empty_z
61: stp x9, x10, [x20, #RR_THREAD]

7:  // Precompute holder_key (ascii_lower(trimmed(holder))) and path_trim (trimmed(path))
    ldp x0, x1, [x20, #RR_HOLDER]
    add x2, x20, #RR_HOLDER_KEY
    bl co_ascii_lower_trim
    ldp x9, x10, [x20, #RR_PATH]
    stp x9, x10, [x20, #RR_PATH_TRIM]
    add x0, x20, #RR_PATH_TRIM
    bl SYM(text_trim)

    mov x0, #0
    b .Lpro_ret
.Lpro_nm:
    mov x0, #NOT_MINE
.Lpro_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// co_parse_agent_obj(x0 = const JSONV *obj, x1 = AGENT_ROW *out, x2 = const char **miss_out) -> 0 ok, 1 missing field, NOT_MINE other error.
.p2align 2
co_parse_agent_obj:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2

    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.eq 1f
    ADDR x9, co_k_object
    str x9, [x21]
    mov x0, #1
    b .Lpao_ret

1:  // Required 1: name
    mov x0, x19
    ADDR x1, co_k_name
    mov x2, #4
    bl SYM(jsonv_get)
    cbnz x0, 11f
    ADDR x9, co_k_name
    str x9, [x21]
    mov x0, #1
    b .Lpao_ret
11: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpao_nm
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #AR_NAME]

    // Required 2: task_description
    mov x0, x19
    ADDR x1, co_k_task_desc
    mov x2, #16
    bl SYM(jsonv_get)
    cbnz x0, 21f
    ADDR x9, co_k_task_desc
    str x9, [x21]
    mov x0, #1
    b .Lpao_ret
21: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpao_nm
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #AR_TASK]

    // Required 3: last_active_ts
    mov x0, x19
    ADDR x1, co_k_last_active
    mov x2, #14
    bl SYM(jsonv_get)
    cbnz x0, 31f
    ADDR x9, co_k_last_active
    str x9, [x21]
    mov x0, #1
    b .Lpao_ret
31: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpao_nm
    ldp x0, x1, [x0, #JV_A]
    add x2, x20, #AR_ACTIVE
    bl SYM(date_read)
    cbnz x0, .Lpao_nm

    // Required 4: contact_policy
    mov x0, x19
    ADDR x1, co_k_contact_pol
    mov x2, #14
    bl SYM(jsonv_get)
    cbnz x0, 41f
    ADDR x9, co_k_contact_pol
    str x9, [x21]
    mov x0, #1
    b .Lpao_ret
41: ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne .Lpao_nm
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x20, #AR_CONTACT]

    // Precompute key = ascii_lower(trimmed(name))
    ldp x0, x1, [x20, #AR_NAME]
    add x2, x20, #AR_KEY
    bl co_ascii_lower_trim
    mov x0, #0
    b .Lpao_ret
.Lpao_nm:
    mov x0, #NOT_MINE
.Lpao_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// co_load_snapshot(x0 = CSTATE *, x1 = is_res, x2 = path C str) -> 0 ok, 4 emitted error, or NOT_MINE.
.p2align 2
co_load_snapshot:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = raw STR (file_map)
    // [sp, #112..135] = root JSONV (24B)
    // [sp, #144..175] = jerr JSONV_ERR (32B)
    // [sp, #176..199] = lval JSONV (24B)
    // [sp, #208..239] = lerr JSONV_ERR (32B)
    // [sp, #240..247] = miss_cstr
    // [sp, #248..255] = shape (0=arr, 1=field)

    mov x19, x0                     // CSTATE*
    mov x20, x1                     // is_res (1=reservation, 0=agent)
    mov x21, x2                     // path C str

    // 1. Read file via file_map
    mov x0, x21
    add x1, sp, #96
    bl SYM(file_map)
    tbz x0, #63, 1f
    mov x2, x0
    mov x0, x20
    mov x1, x21
    bl co_err_snap_read
    b .Lls_ret

1:  // Validate UTF-8 and trim
    ldp x0, x1, [sp, #96]
    cbz x1, .Lls_empty
    bl SYM(k_utf8)
    cbz x0, .Lls_nm
    add x0, sp, #96
    bl SYM(text_trim)
    ldr x9, [sp, #104]
    cbz x9, .Lls_empty

    // 2. Try parsing whole trimmed text as JSON
    ldp x0, x1, [sp, #96]
    add x2, sp, #112
    add x3, sp, #144
    bl SYM(jsonv_parse)
    cbnz x0, .Lls_jsonl

    // Valid JSON! Dispatch by kind
    ldr x9, [sp, #(112 + JV_KIND)]
    cmp x9, #JV_ARRAY
    b.eq .Lls_arr
    cmp x9, #JV_OBJECT
    b.eq .Lls_obj
    // Scalar -> error
    mov x0, x20
    mov x1, x21
    bl co_err_snap_scalar
    b .Lls_ret

.Lls_arr:
    str xzr, [sp, #248]             // shape = 0 (array)
    ldp x22, x23, [sp, #(112 + JV_A)] // elems*, count
    b .Lls_parse_list

.Lls_obj:
    // Check wrapper field "reservations" / "agents"
    add x0, sp, #112
    cbz x20, 21f
    ADDR x1, co_k_reservations
    mov x2, #12
    b 22f
21: ADDR x1, co_k_agents
    mov x2, #6
22: bl SYM(jsonv_get)
    cbz x0, .Lls_single
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne .Lls_nm
    mov x9, #1
    str x9, [sp, #248]              // shape = 1 (field)
    ldp x22, x23, [x0, #JV_A]
    b .Lls_parse_list

.Lls_single:
    // Single JSON object row
    mov x9, #AR_SIZE
    mov x10, #RR_SIZE
    cmp x20, #0
    csel x0, x10, x9, ne
    bl SYM(arena_alloc)
    mov x24, x0
    add x0, sp, #112
    mov x1, x24
    add x2, sp, #240
    cbz x20, 23f
    bl co_parse_res_obj
    b 24f
23: bl co_parse_agent_obj
24: cbnz x0, 25f
    mov x23, #1
    b .Lls_store
25: cmp x0, #1
    b.ne .Lls_nm
    mov x0, x20
    mov x1, x21
    mov x2, #2                      // shape = object
    ldr x3, [sp, #240]
    bl co_err_snap_missing
    b .Lls_ret

.Lls_parse_list:
    // x22 = JSONV elems*, x23 = count, [sp, #248] = shape (0=arr, 1=field)
    cbz x23, .Lls_empty
    mov x9, #AR_SIZE
    mov x10, #RR_SIZE
    cmp x20, #0
    csel x25, x10, x9, ne           // row_size
    mul x0, x23, x25
    bl SYM(arena_alloc)
    mov x24, x0                     // dst rows*
    mov x26, #0                     // i
30: cmp x26, x23
    b.hs .Lls_store
    mov x9, #JV_SIZE
    madd x0, x26, x9, x22           // &elems[i]
    madd x1, x26, x25, x24          // &dst[i]
    add x2, sp, #240
    cbz x20, 31f
    bl co_parse_res_obj
    b 32f
31: bl co_parse_agent_obj
32: cbnz x0, 33f
    add x26, x26, #1
    b 30b
33: cmp x0, #1
    b.ne .Lls_nm
    mov x0, x20
    mov x1, x21
    ldr x2, [sp, #248]
    ldr x3, [sp, #240]
    bl co_err_snap_missing
    b .Lls_ret

.Lls_jsonl:
    // Fallback: line-by-line JSONL over trimmed raw [sp, #96..111]
    // Pass 1: count lines to size output array (upper bound = newlines + 1)
    ldp x22, x23, [sp, #96]         // ptr, len
    mov x24, #1                     // max_lines
    mov x9, #0
40: cmp x9, x23
    b.hs 41f
    ldrb w10, [x22, x9]
    cmp w10, #10
    cinc x24, x24, eq
    add x9, x9, #1
    b 40b
41: mov x9, #AR_SIZE
    mov x10, #RR_SIZE
    cmp x20, #0
    csel x25, x10, x9, ne           // row_size
    mul x0, x24, x25
    bl SYM(arena_alloc)
    mov x24, x0                     // dst rows*
    mov x26, #0                     // out_count
    mov x27, #0                     // byte offset
    mov x28, #0                     // 1-based line idx

42: cmp x27, x23
    b.hs 49f
    add x28, x28, #1
    // Find end of line (next '\n' or end)
    mov x9, x27
43: cmp x9, x23
    b.hs 44f
    ldrb w10, [x22, x9]
    cmp w10, #10
    b.eq 44f
    add x9, x9, #1
    b 43b
44: // Line slice is [x22+x27 .. x22+x9), next offset is min(x9+1, x23)
    add x10, x22, x27
    sub x11, x9, x27
    add x27, x9, #1
    // Trim line into [sp, #112..127] (reuse root slot safely)
    stp x10, x11, [sp, #112]
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x11, [sp, #120]
    cbz x11, 42b                    // skip blank line

    ldp x0, x1, [sp, #112]
    add x2, sp, #176
    add x3, sp, #208
    bl SYM(jsonv_parse)
    cbz x0, 45f
    // JSONL syntax error
    mov x0, x20
    mov x1, x21
    add x2, sp, #(144 + JERR_MSG_P)
    mov x3, x28
    add x4, sp, #(208 + JERR_MSG_P)
    mov x5, #0
    bl co_err_snap_jsonl
    b .Lls_ret

45: add x0, sp, #176
    madd x1, x26, x25, x24
    add x2, sp, #240
    cbz x20, 46f
    bl co_parse_res_obj
    b 47f
46: bl co_parse_agent_obj
47: cbnz x0, 48f
    add x26, x26, #1
    b 42b
48: cmp x0, #1
    b.ne .Lls_nm
    mov x0, x20
    mov x1, x21
    add x2, sp, #(144 + JERR_MSG_P)
    mov x3, x28
    mov x4, #0
    ldr x5, [sp, #240]
    bl co_err_snap_jsonl
    b .Lls_ret

49: mov x23, x26
.Lls_store:
    cbz x20, 50f
    str x24, [x19, #CS_RES]
    str x23, [x19, #CS_NRES]
    b 51f
50: str x24, [x19, #CS_AGENTS]
    str x23, [x19, #CS_NAGENTS]
51: mov x0, #0
    b .Lls_ret

.Lls_empty:
    mov x24, #0
    mov x23, #0
    b .Lls_store
.Lls_nm:
    mov x0, #NOT_MINE
.Lls_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// ============================================================================
// DB capacity_exemptions & capacity_occupancy reader
// ============================================================================

// co_master_cb(x0 = const DB_ROW *, x1 = uint32_t roots[2]) -> 0 or NOT_MINE.
// roots[0] = capacity_exemptions root, roots[1] = capacity_occupancy root.
.p2align 2
co_master_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #4
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    cmp x20, #2
    b.lo 8f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, co_t_cap_ex
    mov x3, #19
    bl co_eq_lit
    cbz x0, 1f
    str w20, [x19]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, co_t_cap_occ
    mov x3, #18
    bl co_eq_lit
    cbz x0, 8f
    str w20, [x19, #4]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// co_occ_any_cb(x0 = const DB_ROW *, x1 = uint64_t *found): sets *found = 1 and stops walk.
.p2align 2
co_occ_any_cb:
    mov x9, #1
    str x9, [x1]
    mov x0, #1
    ret

// EX_WALK_CTX (32B): [0] CSTATE*, [8] CAP_EX* dst (0 on count pass), [16] count
// co_ce_cb(x0 = const DB_ROW *, x1 = EX_WALK_CTX *) -> 0 or NOT_MINE.
.p2align 2
co_ce_cb:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..311]  = DB_VAL vals[11] (264B)
    // [sp, #312..319] = ncols
    // [sp, #320..335] = tmp DATE
    mov x19, x1                     // ctx
    ldr x20, [x19]                  // CSTATE*

    add x1, sp, #48
    mov x2, #11
    add x3, sp, #312
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #312]
    cmp x9, #9
    b.lo 8f

    // col 8 (ended_at) must be NULL
    ldr x9, [sp, #(48 + 8 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_NULL
    b.ne 8f

    // col 0 (issue_id), col 1 (kind), col 2 (name), col 3 (provider) must be TEXT
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f

    // col 7 (expires_at): NULL or valid date with now < expires
    ldr x9, [sp, #(48 + 7 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_NULL
    b.eq 1f
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(48 + 7 * DV_SIZE + DV_PTR)]
    add x2, sp, #320
    bl SYM(date_read)
    cbnz x0, 8f
    add x0, x20, #CS_NOW_SEC
    add x1, sp, #320
    bl co_date_earlier
    cbz x0, 8f

1:  // Check col 3 (provider) in cap_info.providers (ASCII case-insensitive)
    ldr x21, [x20, #(CS_CAP_INFO + PCI_PROVS)]
    ldr x22, [x20, #(CS_CAP_INFO + PCI_NPROVS)]
    mov x9, #0
2:  cmp x9, x22
    b.hs 8f
    add x10, x21, x9, lsl #4
    ldp x0, x1, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x10]
    bl co_eq_ascii_ci
    cbnz x0, 3f
    add x9, x9, #1
    b 2b

3:  // Check col 1 (kind): "status" -> 0, "group" -> 1
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, co_s_status
    mov x3, #6
    bl co_eq_lit
    cbnz x0, 31f
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, co_s_group
    mov x3, #5
    bl co_eq_lit
    cbz x0, 8f
    mov x21, #1
    b 32f
31: mov x21, #0

32: // Active authorized exemption!
    ldr x22, [x19, #8]              // dst CAP_EX*
    ldr x9, [x19, #16]              // count
    add x10, x9, #1
    str x10, [x19, #16]
    cbz x22, 8f
    mov x11, #CX_SIZE
    madd x22, x9, x11, x22          // &dst[count]
    str x21, [x22, #CX_IS_GROUP]
    ldp x0, x1, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    add x2, x22, #CX_IID
    bl co_dup_str
    ldp x0, x1, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    add x2, x22, #CX_NAME_LO
    bl co_ascii_lower_trim

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// co_prepare_capacity(x0 = CSTATE *) -> 0 ok or NOT_MINE.
.p2align 2
co_prepare_capacity:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..71]  = roots[2]
    // [sp, #72..79]  = occ_found
    // [sp, #80..103] = EX_WALK_CTX (24B)
    mov x19, x0

    ldr x0, [x19, #CS_POL]
    add x1, x19, #CS_CAP_INFO
    bl SYM(policy_capacity_info)

    ldr x9, [x19, #(CS_CAP_INFO + PCI_ACTIVE)]
    cbz x9, .Lpc_ok

    // Must have counting_mode == "all" and no other scopes
    ldp x0, x1, [x19, #(CS_CAP_INFO + PCI_MODE)]
    ADDR x2, co_s_all
    mov x3, #3
    bl co_eq_lit
    cbz x0, .Lpc_nm
    ldr x9, [x19, #(CS_CAP_INFO + PCI_HAS_OTHER)]
    cbnz x9, .Lpc_nm

    // Sort rules in-place: is_group ASC, then k_compare(&a.name, &b.name) ASC (BTreeMap order)
    ldp x20, x21, [x19, #(CS_CAP_INFO + PCI_RULES)]
    cmp x21, #2
    b.lo 5f
    mov x22, #1                     // i = 1..nrules-1
1:  cmp x22, x21
    b.hs 5f
    mov x23, x22                    // j = i
2:  cbz x23, 4f
    sub x24, x23, #1
    mov x9, #PCR_SIZE
    madd x0, x24, x9, x20           // prev
    madd x1, x23, x9, x20           // cur
    ldr x10, [x0, #PCR_IS_GROUP]
    ldr x11, [x1, #PCR_IS_GROUP]
    cmp x10, x11
    b.lo 4f
    b.hi 3f
    bl SYM(k_compare)               // PCR_NAME is at offset 0
    cmp x0, #0
    b.le 4f
3:  // Swap prev and cur (56 bytes = 7 qwords)
    mov x9, #PCR_SIZE
    madd x10, x24, x9, x20
    madd x11, x23, x9, x20
    mov x12, #0
31: ldr x13, [x10, x12]
    ldr x14, [x11, x12]
    str x14, [x10, x12]
    str x13, [x11, x12]
    add x12, x12, #8
    cmp x12, #PCR_SIZE
    b.lo 31b
    mov x23, x24
    b 2b
4:  add x22, x22, #1
    b 1b

5:  // If DB is open (!F_NO_DB && SU_HAS_DB), check capacity_occupancy and load capacity_exemptions
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, .Lpc_ok            // F_NO_DB -> no DB exemptions
    ldr w9, [x19, #(CS_SETUP + SU_HAS_DB)]
    cbz w9, .Lpc_ok
    ldr x20, [x19, #(CS_SETUP + SU_OPENED)]
    cbz x20, .Lpc_nm

    str xzr, [sp, #64]
    mov x0, x20
    mov x1, #1
    ADDR x2, co_master_cb
    add x3, sp, #64
    bl SYM(tree_walk)
    tbnz x0, #63, .Lpc_nm

    // If has_acting_scopes && capacity_occupancy exists and non-empty -> NOT_MINE
    ldr x9, [x19, #(CS_CAP_INFO + PCI_HAS_ACTING)]
    cbz x9, 6f
    ldr w1, [sp, #68]               // rt_co
    cbz w1, 6f
    str xzr, [sp, #72]
    mov x0, x20
    ADDR x2, co_occ_any_cb
    add x3, sp, #72
    bl SYM(tree_walk)
    tbnz x0, #63, .Lpc_nm
    ldr x9, [sp, #72]
    cbnz x9, .Lpc_nm

6:  // Load active capacity_exemptions (2-pass walk)
    ldr w21, [sp, #64]              // rt_ce
    cbz w21, .Lpc_ok
    str x19, [sp, #80]
    str xzr, [sp, #88]
    str xzr, [sp, #96]
    mov x0, x20
    mov w1, w21
    ADDR x2, co_ce_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    tbnz x0, #63, .Lpc_nm
    ldr x22, [sp, #96]              // count
    cbz x22, .Lpc_ok
    mov x9, #CX_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    str x0, [x19, #CS_EXS]
    str x22, [x19, #CS_NEXS]
    str x19, [sp, #80]
    str x0, [sp, #88]
    str xzr, [sp, #96]
    mov x0, x20
    mov w1, w21
    ADDR x2, co_ce_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    tbnz x0, #63, .Lpc_nm

.Lpc_ok:
    mov x0, #0
    b .Lpc_ret
.Lpc_nm:
    mov x0, #NOT_MINE
.Lpc_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// Core computation: workspace counts, claims, comments, agent/res matching, totals
// ============================================================================

// co_cmp_claim_idx(x0 = CSTATE *, w1 = idx_a, w2 = idx_b) -> <0, 0, >0.
// effective_updated DESC (sec DESC, ns DESC), then id ASC, then idx ASC.
.p2align 2
co_cmp_claim_idx:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = date_a, [sp, #64..79] = date_b
    mov w19, w1
    mov w20, w2
    ldr x9, [x0, #(CS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    uxtw x11, w1
    uxtw x12, w2
    madd x21, x11, x10, x9          // a (callee-saved!)
    madd x22, x12, x10, x9          // b (callee-saved!)

    mov x0, x21
    add x1, sp, #48
    bl co_effective_updated
    mov x0, x22
    add x1, sp, #64
    bl co_effective_updated

    ldr x13, [sp, #48]              // a.sec
    ldr x14, [sp, #64]              // b.sec
    cmp x13, x14
    b.gt 1f
    b.lt 2f
    ldr w13, [sp, #56]              // a.ns
    ldr w14, [sp, #72]              // b.ns
    cmp w13, w14
    b.hi 1f
    b.lo 2f

    mov x0, x21                     // I_ID at offset 0
    mov x1, x22
    bl SYM(k_compare)
    cbnz x0, 9f
    cmp w19, w20
    b.lo 1f
    b.hi 2f
    mov x0, #0
    b 9f
1:  mov x0, #-1
    b 9f
2:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// co_sort_u32(x0 = CSTATE *, x1 = uint32_t *arr, x2 = count): stable iterative mergesort using co_cmp_claim_idx.
.p2align 2
co_sort_u32:
    cmp x2, #1
    b.ls 9f
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #1
1:  cmp x24, x21
    b.hs 8f
    mov x25, #0
2:  cmp x25, x21
    b.hs 7f
    add x26, x25, x24
    cmp x26, x21
    csel x26, x21, x26, hi
    add x27, x26, x24
    cmp x27, x21
    csel x27, x21, x27, hi
    mov x28, x25
    str x26, [sp, #96]
3:  ldr x9, [sp, #96]
    cmp x25, x9
    b.hs 5f
    cmp x26, x27
    b.hs 4f
    mov x0, x19
    ldr w1, [x20, x25, lsl #2]
    ldr w2, [x20, x26, lsl #2]
    bl co_cmp_claim_idx
    cmp x0, #0
    b.gt 31f
    ldr w9, [x20, x25, lsl #2]
    str w9, [x23, x28, lsl #2]
    add x25, x25, #1
    add x28, x28, #1
    b 3b
31: ldr w9, [x20, x26, lsl #2]
    str w9, [x23, x28, lsl #2]
    add x26, x26, #1
    add x28, x28, #1
    b 3b
4:  ldr x9, [sp, #96]
41: cmp x25, x9
    b.hs 6f
    ldr w10, [x20, x25, lsl #2]
    str w10, [x23, x28, lsl #2]
    add x25, x25, #1
    add x28, x28, #1
    b 41b
5:  cmp x26, x27
    b.hs 6f
    ldr w10, [x20, x26, lsl #2]
    str w10, [x23, x28, lsl #2]
    add x26, x26, #1
    add x28, x28, #1
    b 5b
6:  mov x25, x27
    b 2b
7:  mov x9, #0
71: cmp x9, x21
    b.hs 72f
    ldr w10, [x23, x9, lsl #2]
    str w10, [x20, x9, lsl #2]
    add x9, x9, #1
    b 71b
72: lsl x24, x24, #1
    b 1b
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
9:  ret

// co_compute(x0 = CSTATE *) -> 0 or NOT_MINE.
.p2align 2
co_compute:
    sub sp, sp, #(192 + ISSUE_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = tmp STR
    // [sp, #112..127] = tmp STR 2 (ascii-lower trimmed assignee)
    // [sp, #128..135] = claim_idx* (uint32_t*)
    // [sp, #136..143] = nclaims / scratch
    // [sp, #144..151] = scanned_cmts*
    // [sp, #152..159] = nscanned
    // [sp, #160..167] = first expired RES_ROW*
    // [sp, #168..175] = first expired bits
    // [sp, #176..183] = scan_limit
    // [sp, #184..191] = have_cached_blocked (1 if CS_WS_BLOCKED came directly from blocked_issues_cache)
    // [sp, #192..]    = full ISSUE scratch (ISSUE_SIZE = 640)

    mov x19, x0                     // CSTATE*
    ldr x20, [x19, #(CS_SET + S_COUNT)]
    cbz x20, .Lcc_ok

    // 1. blocked_marks(&setup, &set, &bmarks)
    add x0, x19, #CS_SETUP
    add x1, x19, #CS_SET
    add x2, x19, #CS_BMARKS
    bl SYM(blocked_marks)
    cbnz x0, .Lcc_nm

    // 1b. workspace.blocked matches br storage.get_blocked_ids()?.len():
    //     when blocked_issues_cache is fresh (store_waits == 0), count distinct issue_ids in the cache
    //     (which includes closed issues that have blocking deps, whereas blocked_marks skips closed issues).
    //     When stale or --no-db (store_waits == 1), blocked_marks bit 0 gives compute_blocked_issues_map_impl.
    str xzr, [sp, #184]
    add x0, x19, #CS_SETUP
    add x1, sp, #96                 // WAIT **waits
    add x2, sp, #104                // uint64_t *nwaits
    bl SYM(store_waits)
    tbnz x0, #63, .Lcc_nm
    cbnz x0, 15f                    // 1 => stale / --no-db: use blocked_marks bit 0 below
    mov x9, #1
    str x9, [sp, #184]
    ldp x21, x22, [sp, #96]         // waits, nwaits
    cbz x22, 15f
    lsl x0, x22, #4                 // nwaits * sizeof(STR)
    bl SYM(arena_alloc)
    mov x23, x0                     // STR ids[nwaits]
    mov x10, x21                    // src WAIT*
    mov x13, x23                    // dst STR*
    mov x9, x22                     // remaining
14: cbz x9, 145f
    ldp x11, x12, [x10], #32        // WAIT.id (STR), advance by sizeof(WAIT)==32
    stp x11, x12, [x13], #16
    sub x9, x9, #1
    b 14b
145: mov x0, x23
    mov x1, x22
    add x2, sp, #112                // TALLY **out
    bl SYM(strs_tally)
    str x0, [x19, #CS_WS_BLOCKED]

15: // 2. Allocate claim_idx[S_COUNT] and scan issues for workspace counts + claims
    lsl x0, x20, #2
    bl SYM(arena_alloc)
    str x0, [sp, #128]
    mov x21, x0                     // claim_idx*
    mov x22, #0                     // nclaims
    ldr x23, [x19, #(CS_SET + S_ISSUES)]
    mov x24, #0                     // i = 0

.Lcc_ws_loop:
    cmp x24, x20
    b.hs .Lcc_ws_done

    // Skip wisps (jsonl_read drops them; DB may still have IB_WISP)
    ldr w25, [x23, #I_BITS]
    tbnz w25, #2, .Lcc_ws_next      // IB_WISP

    // workspace.blocked (fallback when cache stale/--no-db): non-wisp issue with (bmarks[i] & 1) != 0
    ldr x9, [x19, #CS_BMARKS]
    ldrb w26, [x9, x24]
    ldr x9, [sp, #184]
    cbnz x9, 1f
    tst w26, #1
    b.eq 1f
    ldr x9, [x19, #CS_WS_BLOCKED]
    add x9, x9, #1
    str x9, [x19, #CS_WS_BLOCKED]

1:  // Skip templates for status counts, ready, and claims
    tbnz w25, #1, .Lcc_ws_next      // IB_TEMPLATE

    // Decode status into [sp, #96]
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .Lcc_nm

    // Workspace status counts: open, in_progress, deferred, closed
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_open
    mov x3, #4
    bl co_eq_lit
    cbz x0, 2f
    ldr x9, [x19, #CS_WS_OPEN]
    add x9, x9, #1
    str x9, [x19, #CS_WS_OPEN]
    b 5f
2:  ldp x0, x1, [sp, #96]
    ADDR x2, co_s_in_progress
    mov x3, #11
    bl co_eq_lit
    cbz x0, 3f
    ldr x9, [x19, #CS_WS_IN_PROG]
    add x9, x9, #1
    str x9, [x19, #CS_WS_IN_PROG]
    b 5f
3:  ldp x0, x1, [sp, #96]
    ADDR x2, co_s_deferred
    mov x3, #8
    bl co_eq_lit
    cbz x0, 4f
    ldr x9, [x19, #CS_WS_DEFERRED]
    add x9, x9, #1
    str x9, [x19, #CS_WS_DEFERRED]
    b 5f
4:  ldp x0, x1, [sp, #96]
    ADDR x2, co_s_closed
    mov x3, #6
    bl co_eq_lit
    cbz x0, 5f
    ldr x9, [x19, #CS_WS_CLOSED]
    add x9, x9, #1
    str x9, [x19, #CS_WS_CLOSED]

5:  // workspace.ready: !pinned && !wisp-id && !(bmarks & 3) && status in rdy_st && defer <= ready_now
    tbnz w25, #0, 6f                // IB_PINNED
    tst w26, #3
    b.ne 6f
    ldp x0, x1, [x23, #I_ID]
    cmp x1, #6
    b.lo 51f
    ADDR x2, co_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 6f
51: ldr x0, [x19, #CS_RDY_ST]
    ldr x1, [x19, #CS_RDY_CNT]
    ldp x2, x3, [sp, #96]
    bl SYM(strs_has)
    cbz x0, 6f
    ldr x9, [x23, #I_DEFER_SEC]
    ldr x10, [x19, #CS_READY_NOW]
    cmp x9, x10
    b.gt 6f
    ldr x9, [x19, #CS_WS_READY]
    add x9, x9, #1
    str x9, [x19, #CS_WS_READY]

6:  // is_claim: status == "in_progress" || (trimmed(assignee).len != 0 && status not in {closed, tombstone, deferred, pinned})
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_in_progress
    mov x3, #11
    bl co_eq_lit
    cbnz x0, 65f

    // Exclude closed, tombstone, deferred, pinned
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_closed
    mov x3, #6
    bl co_eq_lit
    cbnz x0, .Lcc_ws_next
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_tombstone
    mov x3, #9
    bl co_eq_lit
    cbnz x0, .Lcc_ws_next
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_deferred
    mov x3, #8
    bl co_eq_lit
    cbnz x0, .Lcc_ws_next
    ldp x0, x1, [sp, #96]
    ADDR x2, co_s_pinned
    mov x3, #6
    bl co_eq_lit
    cbnz x0, .Lcc_ws_next

    mov x0, x23
    mov x1, #I_ASSIGNEE
    add x2, sp, #112
    bl SYM(issue_text)
    cbnz x0, .Lcc_nm
    add x0, sp, #112
    bl SYM(text_trim)
    ldr x9, [sp, #120]
    cbz x9, .Lcc_ws_next

65: str w24, [x21, x22, lsl #2]
    add x22, x22, #1

.Lcc_ws_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lcc_ws_loop

.Lcc_ws_done:
    cbz x22, .Lcc_ok
    str x22, [x19, #CS_NCLAIMS]
    str x22, [x19, #CS_T_TOTAL]

    // 3. Sort claim indices by (updated_at DESC, id ASC)
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl co_sort_u32

    // 4. Compute incoming dependent counts across all non-wisp issues
    lsl x0, x20, #3
    bl SYM(arena_alloc)
    str x0, [x19, #CS_IN_CNT]
    mov x25, x0
    ldr x23, [x19, #(CS_SET + S_ISSUES)]
    mov x24, #0
.Lcc_in_outer:
    cmp x24, x20
    b.hs .Lcc_claims_init
    ldr w9, [x23, #I_BITS]
    tbnz w9, #2, .Lcc_in_next
    ldr w26, [x23, #I_NDEPS]
    cbz w26, .Lcc_in_next
    ldr x27, [x23, #I_DEPS]
.Lcc_in_dep:
    add x0, x19, #CS_SET
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 7f
    ldr x9, [x25, x0, lsl #3]
    add x9, x9, #1
    str x9, [x25, x0, lsl #3]
7:  add x27, x27, #DEP_SIZE
    subs w26, w26, #1
    b.ne .Lcc_in_dep
.Lcc_in_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lcc_in_outer

.Lcc_claims_init:
    // 5. Allocate CLAIM_ROW[nclaims] and scan_limit = (has_res_snap && cmt_limit == 0) ? 1 : cmt_limit
    mov x9, #CL_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    str x0, [x19, #CS_CLAIMS]
    mov x26, x0                     // claims*

    ldr x9, [x19, #CS_CMT_LIMIT]
    ldr w10, [x19, #CS_HAS_RES_SNAP]
    cbz w10, 8f
    cbnz x9, 8f
    mov x9, #1
8:  str x9, [sp, #176]              // scan_limit

    mov x24, #0                     // k = 0..nclaims-1
.Lcc_claim_loop:
    cmp x24, x22
    b.hs .Lcc_ok
    ldr w9, [x21, x24, lsl #2]      // issue idx
    mov x10, #CL_SIZE
    madd x28, x24, x10, x26         // x28 = CLAIM_ROW*
    str x9, [x28, #CL_AT]
    ldr x10, [x19, #(CS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // x23 = ISSUE*

    // dpt_count
    ldr x12, [x25, x9, lsl #3]
    str x12, [x28, #CL_DPT_CNT]

    // dep_count
    mov x27, #0
    ldr w9, [x23, #I_NDEPS]
    cbz w9, 12f
    str w9, [sp, #136]
    ldr x10, [x23, #I_DEPS]
    str x10, [sp, #144]
10: ldr x10, [sp, #144]
    add x0, x19, #CS_SET
    ldp x1, x2, [x10, #D_TARGET]
    bl SYM(set_find)
    tbz x0, #63, 11f
    ldr x10, [sp, #144]
    ldp x0, x1, [x10, #D_TARGET]
    bl co_is_external_exact
    cbz x0, 111f
11: add x27, x27, #1
111:
    ldr x10, [sp, #144]
    add x10, x10, #DEP_SIZE
    str x10, [sp, #144]
    ldr w9, [sp, #136]
    subs w9, w9, #1
    str w9, [sp, #136]
    b.ne 10b
12: str x27, [x28, #CL_DEP_CNT]

    // Load newest comments up to scan_limit via issue_one (works for both DB and JSONL!)
    str xzr, [sp, #144]             // scanned_cmts*
    str xzr, [sp, #152]             // nscanned
    ldr x9, [sp, #176]              // scan_limit
    cbz x9, 15f
    add x0, x19, #CS_SETUP
    ldp x1, x2, [x23, #I_ID]
    add x3, sp, #192
    bl SYM(issue_one)
    cbnz x0, .Lcc_nm
    ldr w9, [sp, #(192 + I_NCOMMENTS)]
    cbz w9, 15f
    uxtw x10, w9                    // total_cmts
    ldr x11, [sp, #176]             // scan_limit
    cmp x10, x11
    csel x27, x11, x10, hi          // nscanned = min(total_cmts, scan_limit)
    str x27, [sp, #152]
    mov x12, #COMMENT_SIZE
    mul x0, x27, x12
    bl SYM(arena_alloc)
    str x0, [sp, #144]
    str x0, [x28, #CL_CMTS]
    // Copy last nscanned comments in REVERSE order (newest first!)
    ldr x11, [sp, #(192 + I_COMMENTS)]
    ldr w12, [sp, #(192 + I_NCOMMENTS)]
    uxtw x12, w12                   // src idx = total_cmts
    mov x13, #0                     // dst idx = 0
13: cmp x13, x27
    b.hs 14f
    sub x12, x12, #1
    mov x14, #COMMENT_SIZE
    madd x15, x12, x14, x11         // src COMMENT*
    madd x16, x13, x14, x0          // dst COMMENT*
    ldp q0, q1, [x15]
    ldp q2, q3, [x15, #32]
    ldp q4, q5, [x15, #64]
    stp q0, q1, [x16]
    stp q2, q3, [x16, #32]
    stp q4, q5, [x16, #64]
    add x13, x13, #1
    b 13b
14: // nshown = min(nscanned, CS_CMT_LIMIT)
    ldr x10, [x19, #CS_CMT_LIMIT]
    cmp x27, x10
    csel x10, x10, x27, hi
    str x10, [x28, #CL_NSHOWN]

15: // Trimmed assignee & ascii_lower key in [sp, #112]
    mov x0, x23
    mov x1, #I_ASSIGNEE
    add x2, x28, #CL_ASSIGNEE
    bl SYM(issue_text)
    cbnz x0, .Lcc_nm
    add x0, x28, #CL_ASSIGNEE
    bl SYM(text_trim)
    ldp x0, x1, [x28, #CL_ASSIGNEE]
    add x2, sp, #112
    bl co_ascii_lower_trim

    // Match agent (LAST match with equal ascii_lower(trimmed(name)))
    ldr x9, [sp, #120]              // assignee key len
    cbz x9, 17f
    ldr x10, [x19, #CS_AGENTS]
    ldr x11, [x19, #CS_NAGENTS]
    mov x27, #0                     // i
16: cmp x27, x11
    b.hs 17f
    mov x12, #AR_SIZE
    madd x13, x27, x12, x10
    ldp x0, x1, [x13, #AR_KEY]
    ldp x2, x3, [sp, #112]
    bl co_eq_lit
    cbz x0, 161f
    ldr x10, [x19, #CS_AGENTS]
    mov x12, #AR_SIZE
    madd x13, x27, x12, x10
    str x13, [x28, #CL_AGENT]
161:
    ldr x10, [x19, #CS_AGENTS]
    ldr x11, [x19, #CS_NAGENTS]
    add x27, x27, #1
    b 16b

17: // Match reservation
    ldr w9, [x19, #CS_HAS_RES_SNAP]
    cbz w9, 25f                     // ev_kind = 0 (no_snapshot)

    str xzr, [sp, #160]             // first expired RES_ROW*
    str xzr, [sp, #168]             // first expired bits
    mov x27, #0                     // r = 0..nres-1
18: ldr x9, [x19, #CS_NRES]
    cmp x27, x9
    b.hs 23f
    ldr x10, [x19, #CS_RES]
    mov x11, #RR_SIZE
    madd x12, x27, x11, x10
    str x12, [sp, #136]             // cur RES_ROW*
    mov w13, #0                     // bits
    str w13, [sp, #172]

    // by_holder: assignee.len != 0 && eq(la, res.holder_key)
    ldr x9, [sp, #120]
    cbz x9, 19f
    ldp x0, x1, [x12, #RR_HOLDER_KEY]
    ldp x2, x3, [sp, #112]
    bl co_eq_lit
    cbz x0, 19f
    ldr w13, [sp, #172]
    orr w13, w13, #1
    str w13, [sp, #172]

19: // by_issue: reason contains id || thread == id
    ldr x12, [sp, #136]
    ldp x0, x1, [x12, #RR_REASON]
    cbz x0, 191f
    ldp x2, x3, [x23, #I_ID]
    bl co_contains
    cbnz x0, 192f
191:
    ldr x12, [sp, #136]
    ldp x0, x1, [x12, #RR_THREAD]
    cbz x0, 20f
    ldp x2, x3, [x23, #I_ID]
    bl co_eq_lit
    cbz x0, 20f
192:
    ldr w13, [sp, #172]
    orr w13, w13, #2
    str w13, [sp, #172]

20: // by_comment: tp.len != 0 && any scanned comment text contains tp
    ldr x12, [sp, #136]
    ldp x2, x3, [x12, #RR_PATH_TRIM]
    cbz x3, 21f
    ldr x9, [sp, #152]              // nscanned
    cbz x9, 21f
    ldr x10, [sp, #144]             // scanned_cmts*
    mov x11, #0
201:
    cmp x11, x9
    b.hs 21f
    mov x14, #COMMENT_SIZE
    madd x15, x11, x14, x10
    ldp x0, x1, [x15, #C_TEXT]
    // Preserve x9, x10, x11, x2, x3? co_contains is leaf, clobbers x4..x7, x9, x10!
    // Reload x9, x10, x2, x3 from memory around call!
    str x11, [sp, #184]
    bl co_contains
    cbnz x0, 202f
    ldr x11, [sp, #184]
    add x11, x11, #1
    ldr x9, [sp, #152]
    ldr x10, [sp, #144]
    ldr x12, [sp, #136]
    ldp x2, x3, [x12, #RR_PATH_TRIM]
    b 201b
202:
    ldr w13, [sp, #172]
    orr w13, w13, #4
    str w13, [sp, #172]

21: ldr w13, [sp, #172]
    cbz w13, 22f
    // Matched! Active if !has_rel && now < expires
    ldr x12, [sp, #136]
    ldr w9, [x12, #RR_HAS_REL]
    cbnz w9, 211f
    add x0, x19, #CS_NOW_SEC
    add x1, x12, #RR_EXPIRES
    bl co_date_earlier
    cbz x0, 211f
    // Active reservation wins immediately!
    ldr x12, [sp, #136]
    ldr w13, [sp, #172]
    mov w9, #2
    str w9, [x28, #CL_EV_KIND]
    str x12, [x28, #CL_EV_RES]
    str w13, [x28, #CL_EV_BITS]
    b 25f
211:
    // Record first expired match
    ldr x9, [sp, #160]
    cbnz x9, 22f
    ldr x12, [sp, #136]
    ldr w13, [sp, #172]
    str x12, [sp, #160]
    str w13, [sp, #168]
22: add x27, x27, #1
    b 18b

23: // End of reservation loop: use first expired if any, else no_reservation (1)
    ldr x12, [sp, #160]
    cbz x12, 24f
    mov w9, #3
    str w9, [x28, #CL_EV_KIND]
    str x12, [x28, #CL_EV_RES]
    ldr w13, [sp, #168]
    str w13, [x28, #CL_EV_BITS]
    b 25f
24: mov w9, #1
    str w9, [x28, #CL_EV_KIND]

25: // Assessment!
    // effective_owner = (agent != 0) ? 0 : CS_OWNER_KIND
    ldr x9, [x28, #CL_AGENT]
    ldr w10, [x19, #CS_OWNER_KIND]
    cmp x9, #0
    csel w10, wzr, w10, ne
    str w10, [x28, #CL_OWNER]

    // stale_min = owner==0 ? 120 : 1440; aband_min = owner==0 ? 480 : 4320
    mov x11, #120
    mov x12, #1440
    cmp w10, #0
    csel x11, x11, x12, eq
    str x11, [x28, #CL_STALE_MIN]
    mov x12, #480
    mov x13, #4320
    cmp w10, #0
    csel x12, x12, x13, eq
    str x12, [x28, #CL_ABAND_MIN]

    // effective updated & age_minutes
    mov x0, x23
    add x1, x28, #CL_UPDATED
    bl co_effective_updated
    cbnz x0, .Lcc_nm
    add x0, x19, #CS_NOW_SEC
    add x1, x28, #CL_UPDATED
    bl co_age_minutes
    str x0, [x28, #CL_AGE]

    // classify_class
    ldr x9, [x28, #(CL_ASSIGNEE + 8)]
    ldr x11, [x28, #CL_STALE_MIN]
    ldr x12, [x28, #CL_ABAND_MIN]
    ldr w13, [x28, #CL_EV_KIND]
    cbz x9, 30f                     // 0 = unassigned
    cmp x0, x11
    b.lo 31f                        // 1 = fresh
    cmp w13, #2
    b.eq 32f                        // 2 = blocked_by_active_reservation
    cbz w13, 35f                    // 5 = no_mail_snapshot
    cmp x0, x12
    b.hs 34f                        // 4 = abandoned_likely
    mov w14, #3                     // 3 = stale_candidate
    b 36f
30: mov w14, #0
    b 36f
31: mov w14, #1
    b 36f
32: mov w14, #2
    b 36f
34: mov w14, #4
    b 36f
35: mov w14, #5
36: str w14, [x28, #CL_CLASS]

    // classify_action
    ldr w10, [x28, #CL_OWNER]
    cmp w14, #1
    b.ls 40f                        // 0 = observe
    cmp w14, #2
    b.eq 41f                        // 4 = leave_active
    cmp w14, #5
    b.eq 42f                        // 2 = inspect_mail
    cbz w10, 43f                    // 3 = reclaim_candidate
    mov w15, #1                     // 1 = ask_owner
    b 44f
40: mov w15, #0
    b 44f
41: mov w15, #4
    b 44f
42: mov w15, #2
    b 44f
43: mov w15, #3
44: str w15, [x28, #CL_ACTION]

    // reclaim = (owner==0 && (cls==3 || cls==4) && act==3 && (ev_kind==1 || ev_kind==3))
    mov w16, #0
    cbnz w10, 45f
    cmp w15, #3
    b.ne 45f
    cmp w14, #3
    b.eq 441f
    cmp w14, #4
    b.ne 45f
441:
    cmp w13, #1
    b.eq 442f
    cmp w13, #3
    b.ne 45f
442:
    mov w16, #1
45: str w16, [x28, #CL_RECLAIM]
    cmp w15, #1
    cset w16, eq
    str w16, [x28, #CL_CONFIRM]

    // Update totals by class (0..5 are contiguous at CS_T_UNASSIGNED + cls*8)
    uxtw x9, w14
    add x10, x19, #CS_T_UNASSIGNED
    ldr x11, [x10, x9, lsl #3]
    add x11, x11, #1
    str x11, [x10, x9, lsl #3]

    add x24, x24, #1
    b .Lcc_claim_loop

.Lcc_ok:
    mov x0, #0
    b .Lcc_ret
.Lcc_nm:
    mov x0, #NOT_MINE
.Lcc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + ISSUE_SIZE)
    ret

// ============================================================================
// Shared formatting builders (owner/class/action words, evidence_summary, reclaim cmds)
// ============================================================================

.p2align 2
co_put_owner:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz w0, 1f
    cmp w0, #1
    b.eq 2f
    CO_PUT co_w_unknown
    b 9f
1:  CO_PUT co_w_swarm
    b 9f
2:  CO_PUT co_w_human
9:  ldp x29, x30, [sp], #16
    ret

.p2align 2
co_put_class:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz w0, 0f
    cmp w0, #1
    b.eq 1f
    cmp w0, #2
    b.eq 2f
    cmp w0, #3
    b.eq 3f
    cmp w0, #4
    b.eq 4f
    CO_PUT co_w_no_snap
    b 9f
0:  CO_PUT co_w_unassigned
    b 9f
1:  CO_PUT co_w_fresh
    b 9f
2:  CO_PUT co_w_blk_act
    b 9f
3:  CO_PUT co_w_stale
    b 9f
4:  CO_PUT co_w_abandoned
9:  ldp x29, x30, [sp], #16
    ret

.p2align 2
co_put_action:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz w0, 0f
    cmp w0, #1
    b.eq 1f
    cmp w0, #2
    b.eq 2f
    cmp w0, #3
    b.eq 3f
    CO_PUT co_w_leave_act
    b 9f
0:  CO_PUT co_w_observe
    b 9f
1:  CO_PUT co_w_ask_owner
    b 9f
2:  CO_PUT co_w_inspect
    b 9f
3:  CO_PUT co_w_reclaim
9:  ldp x29, x30, [sp], #16
    ret

// co_build_evidence_summary(x0 = const CLAIM_ROW *c, x1 = STR *out): builds evidence_summary into arena via out_taken.
.p2align 2
co_build_evidence_summary:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // CLAIM_ROW*
    mov x20, x1                     // out STR*
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]

    CO_PUT co_ev_1
    add x0, x19, #CL_UPDATED
    bl co_out_utc_display
    CO_PUT co_ev_2
    ldp x0, x1, [x19, #CL_ASSIGNEE]
    cbnz x1, 1f
    CO_PUT co_w_paren_un
    b 2f
1:  bl SYM(out_bytes)
2:  CO_PUT co_ev_3
    ldr w0, [x19, #CL_OWNER]
    bl co_put_owner
    CO_PUT co_ev_4
    ldr x0, [x19, #CL_AGE]
    bl SYM(out_u64)
    CO_PUT co_ev_5
    ldr x0, [x19, #CL_STALE_MIN]
    bl SYM(out_u64)
    CO_PUT co_ev_6
    ldr x0, [x19, #CL_ABAND_MIN]
    bl SYM(out_u64)
    CO_PUT co_ev_7

    ldr w9, [x19, #CL_EV_KIND]
    cbz w9, 10f
    cmp w9, #1
    b.eq 11f
    cmp w9, #2
    b.eq 12f
    // expired
    CO_PUT co_ev_rs_exp1
    ldr x9, [x19, #CL_EV_RES]
    ldp x0, x1, [x9, #RR_HOLDER]
    bl SYM(out_bytes)
    CO_PUT co_ev_rs_exp2
    ldr x9, [x19, #CL_EV_RES]
    ldr w10, [x9, #RR_HAS_REL]
    cbnz w10, 13f
    CO_PUT co_w_none
    b 14f
13: add x0, x9, #RR_RELEASED
    bl co_out_utc_display
    b 14f
10: CO_PUT co_ev_rs_nosnap
    b 15f
11: CO_PUT co_ev_rs_nores
    b 15f
12: CO_PUT co_ev_rs_act1
    ldr x9, [x19, #CL_EV_RES]
    ldp x0, x1, [x9, #RR_HOLDER]
    bl SYM(out_bytes)
    CO_PUT co_ev_rs_act2
    ldr x9, [x19, #CL_EV_RES]
    add x0, x9, #RR_EXPIRES
    bl co_out_utc_display
14: CO_PUT co_e_rpar
15: mov x0, x22
    mov x1, x20
    bl SYM(out_taken)

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// co_build_reclaim_cmd1(x0 = const STR *id, x1 = const STR *summary, x2 = STR *out)
.p2align 2
co_build_reclaim_cmd1:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = msg STR
    mov x19, x0                     // id
    mov x20, x1                     // summary
    mov x21, x2                     // out
    ADDR x9, SYM(g_ctx)
    ldr x22, [x9, #CTX_OUT_LEN]

    // First build reclaim_msg into [sp, #48]
    CO_PUT co_rc_msg1
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
    CO_PUT co_rc_msg2
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)

    // Now build full command
    CO_PUT co_rc_cmd1a
    ldp x0, x1, [x19]
    bl co_out_shell_quote
    CO_PUT co_rc_cmd1b
    ldp x0, x1, [sp, #48]
    bl co_out_shell_quote
    CO_PUT co_rc_cmd1c
    mov x0, x22
    mov x1, x21
    bl SYM(out_taken)

    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// co_build_reclaim_cmd2(x0 = const STR *id, x1 = STR *out)
.p2align 2
co_build_reclaim_cmd2:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    CO_PUT co_rc_cmd2a
    ldp x0, x1, [x19]
    bl co_out_shell_quote
    CO_PUT co_rc_cmd2b
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// JSON emission (envelope, claims, provenance, capacity)
// ============================================================================

// co_emit_matched_on(x0 = ev_bits, x1 = is_json)
.p2align 2
co_emit_matched_on:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov w19, w0
    mov w20, w1
    mov w21, #0                     // printed any
    tbz w19, #0, 1f
    mov w21, #1
    cbz w20, 91f
    ADDR x0, co_w_h_match
    mov x1, #co_w_h_match_len
    bl SYM(out_quoted)
    b 1f
91: CO_PUT co_w_h_match
1:  tbz w19, #1, 2f
    cbz w21, 10f
    CO_PUT co_j_comma
10: mov w21, #1
    cbz w20, 11f
    ADDR x0, co_w_i_match
    mov x1, #co_w_i_match_len
    bl SYM(out_quoted)
    b 2f
11: CO_PUT co_w_i_match
2:  tbz w19, #2, 3f
    cbz w21, 20f
    CO_PUT co_j_comma
20: cbz w20, 21f
    ADDR x0, co_w_c_match
    mov x1, #co_w_c_match_len
    bl SYM(out_quoted)
    b 3f
21: CO_PUT co_w_c_match
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// co_emit_cap_json(x0 = CSTATE *) -> 0 or NOT_MINE.
.p2align 2
co_emit_cap_json:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = rule_name_lo STR
    // [sp, #112..127] = issue_status_lo STR
    // [sp, #128..143] = tmp STR (policy_path)
    mov x19, x0
    ldr x20, [x19, #(CS_CAP_INFO + PCI_NRULES)]
    cbz x20, .Lecj_ok

    CO_PUT co_j_cap_open
    mov x21, #0                     // r = 0..nrules-1
.Lecj_rule:
    cmp x21, x20
    b.hs .Lecj_end
    cbz x21, 1f
    CO_PUT co_j_comma
1:  ldr x9, [x19, #(CS_CAP_INFO + PCI_RULES)]
    mov x10, #PCR_SIZE
    madd x22, x21, x10, x9          // x22 = POLICY_CAP_RULE*

    // Precompute ascii_lower(trimmed(rule.name)) into [sp, #96]
    ldp x0, x1, [x22, #PCR_NAME]
    add x2, sp, #96
    bl co_ascii_lower_trim

    // Count non-exempt (x23) and exempt (x24) issues matching this rule's statuses
    mov x23, #0                     // counted
    mov x24, #0                     // exempt
    ldr x25, [x19, #(CS_SET + S_ISSUES)]
    ldr x26, [x19, #(CS_SET + S_COUNT)]
    mov x27, #0                     // i
2:  cmp x27, x26
    b.hs 8f
    ldr w9, [x25, #I_BITS]
    tbnz w9, #2, 7f                 // IB_WISP

    // Issue status -> trimmed ascii lower in [sp, #112]
    mov x0, x25
    mov x1, #I_STATUS
    add x2, sp, #128
    bl SYM(issue_text)
    cbnz x0, .Lecj_nm
    ldp x0, x1, [sp, #128]
    add x2, sp, #112
    bl co_ascii_lower_trim

    // Check if [sp, #112] is in rule.statuses[0..nstatuses-1] (already lowercased)
    ldp x0, x1, [x22, #PCR_STATUSES]
    ldp x2, x3, [sp, #112]
    bl SYM(strs_has)
    cbz x0, 7f

    // Matched rule! Check if this issue is exempt
    ldr x9, [x19, #CS_NEXS]
    cbz x9, 5f
    ldr x10, [x19, #CS_EXS]
    mov x28, #0                     // e = 0..nexs-1
3:  cmp x28, x9
    b.hs 5f
    mov x11, #CX_SIZE
    madd x12, x28, x11, x10
    ldr x13, [x12, #CX_IS_GROUP]
    ldr x14, [x22, #PCR_IS_GROUP]
    cmp x13, x14
    b.ne 4f
    ldp x0, x1, [x12, #CX_NAME_LO]
    ldp x2, x3, [sp, #96]
    bl co_eq_lit
    cbz x0, 4f
    ldr x10, [x19, #CS_EXS]
    mov x11, #CX_SIZE
    madd x12, x28, x11, x10
    ldp x0, x1, [x12, #CX_IID]
    ldp x2, x3, [x25, #I_ID]
    bl co_eq_lit
    cbnz x0, 6f
4:  ldr x9, [x19, #CS_NEXS]
    ldr x10, [x19, #CS_EXS]
    add x28, x28, #1
    b 3b

5:  add x23, x23, #1                // non-exempt
    b 7f
6:  add x24, x24, #1                // exempt
7:  add x27, x27, #1
    add x25, x25, #ISSUE_SIZE
    b 2b

8:  // Emit capacity object
    CO_PUT co_j_cap_name
    ldp x0, x1, [x22, #PCR_NAME]
    bl co_out_quoted_safe
    ldr x9, [x22, #PCR_IS_GROUP]
    cbnz x9, 81f
    CO_PUT co_j_cap_kst
    b 82f
81: CO_PUT co_j_cap_kgr
82: mov x0, x23
    bl SYM(out_u64)

    cbz x24, 83f
    CO_PUT co_j_cap_ex
    mov x0, x24
    bl SYM(out_u64)

83: ldr x25, [x22, #PCR_SOFT]       // -1 if None
    tbnz x25, #63, 84f
    CO_PUT co_j_cap_soft
    mov x0, x25
    bl SYM(out_u64)

84: ldr x26, [x22, #PCR_HARD]       // -1 if None
    tbnz x26, #63, 85f
    CO_PUT co_j_cap_hard
    mov x0, x26
    bl SYM(out_u64)
    CO_PUT co_j_cap_rem
    subs x0, x26, x23
    csel x0, x0, xzr, hs
    bl SYM(out_u64)

85: CO_PUT co_j_cap_state
    tbnz x26, #63, 87f              // hard == None
    cmp x23, x26
    b.hi 861f                       // over-hard
    b.eq 862f                       // at-hard
87: tbnz x25, #63, 864f             // soft == None
    cmp x23, x25
    b.hs 863f                       // soft-limit
864:
    CO_PUT co_j_cap_ok
    b 88f
861:
    CO_PUT co_j_cap_over
    b 88f
862:
    CO_PUT co_j_cap_at
    b 88f
863:
    CO_PUT co_j_cap_sl

88: CO_PUT co_j_cap_mode
    // Build policy_path into [sp, #128] via out_taken then out_quoted
    ADDR x27, SYM(g_ctx)
    ldr x28, [x27, #CTX_OUT_LEN]
    ldr x9, [x22, #PCR_IS_GROUP]
    cbnz x9, 89f
    CO_PUT co_j_cap_pp_st
    b 90f
89: CO_PUT co_j_cap_pp_gr
90: ldp x0, x1, [x22, #PCR_NAME]
    bl SYM(out_bytes)
    mov x0, x28
    add x1, sp, #128
    bl SYM(out_taken)
    ldp x0, x1, [sp, #128]
    bl co_out_quoted_safe
    CO_PUT co_j_rbrace

    add x21, x21, #1
    b .Lecj_rule

.Lecj_end:
    CO_PUT co_j_rbrack
.Lecj_ok:
    mov x0, #0
    b .Lecj_ret
.Lecj_nm:
    mov x0, #NOT_MINE
.Lecj_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// co_emit_json(x0 = CSTATE *) -> 0 or NOT_MINE.
.p2align 2
co_emit_json:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = tmp STR
    // [sp, #96..111]  = summary STR
    // [sp, #112..127] = cmd STR
    // [sp, #128..143] = id STR

    mov x19, x0

    CO_PUT co_j_head
    add x0, x19, #CS_NOW_SEC
    bl SYM(out_date)
    CO_PUT co_j_sum_tot
    ldr x0, [x19, #CS_T_TOTAL]
    bl SYM(out_u64)
    CO_PUT co_j_ws_open
    ldr x0, [x19, #CS_WS_OPEN]
    bl SYM(out_u64)
    CO_PUT co_j_ws_rdy
    ldr x0, [x19, #CS_WS_READY]
    bl SYM(out_u64)
    CO_PUT co_j_ws_blk
    ldr x0, [x19, #CS_WS_BLOCKED]
    bl SYM(out_u64)
    CO_PUT co_j_ws_ip
    ldr x0, [x19, #CS_WS_IN_PROG]
    bl SYM(out_u64)
    CO_PUT co_j_ws_def
    ldr x0, [x19, #CS_WS_DEFERRED]
    bl SYM(out_u64)
    CO_PUT co_j_ws_cls
    ldr x0, [x19, #CS_WS_CLOSED]
    bl SYM(out_u64)
    CO_PUT co_j_sum_un
    ldr x0, [x19, #CS_T_UNASSIGNED]
    bl SYM(out_u64)
    CO_PUT co_j_sum_fr
    ldr x0, [x19, #CS_T_FRESH]
    bl SYM(out_u64)
    CO_PUT co_j_sum_ba
    ldr x0, [x19, #CS_T_BLOCKED_ACT]
    bl SYM(out_u64)
    CO_PUT co_j_sum_st
    ldr x0, [x19, #CS_T_STALE]
    bl SYM(out_u64)
    CO_PUT co_j_sum_ab
    ldr x0, [x19, #CS_T_ABANDONED]
    bl SYM(out_u64)
    CO_PUT co_j_sum_ns
    ldr x0, [x19, #CS_T_NO_SNAP]
    bl SYM(out_u64)
    CO_PUT co_j_sum_amb

    ldr x20, [x19, #CS_NCLAIMS]
    mov x21, #0
.Lcej_loop:
    cmp x21, x20
    b.hs .Lcej_after_claims
    cbz x21, 1f
    CO_PUT co_j_comma
1:  ldr x9, [x19, #CS_CLAIMS]
    mov x10, #CL_SIZE
    madd x22, x21, x10, x9          // x22 = CLAIM_ROW*
    ldr x9, [x22, #CL_AT]
    ldr x10, [x19, #(CS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // x23 = ISSUE*

    // Build evidence_summary upfront into [sp, #96]
    mov x0, x22
    add x1, sp, #96
    bl co_build_evidence_summary

    // issue object
    CO_PUT co_j_cl_head
    mov x0, x23
    mov x1, #I_ID
    add x2, sp, #128
    bl SYM(issue_text)
    cbnz x0, .Lcej_nm
    ldp x0, x1, [sp, #128]
    bl co_out_quoted_safe

    CO_PUT co_j_title
    mov x0, x23
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lcej_nm
    ldp x0, x1, [sp, #80]
    bl co_out_quoted_safe

    CO_PUT co_j_status
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lcej_nm
    ldp x0, x1, [sp, #80]
    bl co_out_quoted_safe

    CO_PUT co_j_priority
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)

    CO_PUT co_j_type
    mov x0, x23
    mov x1, #I_TYPE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lcej_nm
    ldp x0, x1, [sp, #80]
    bl co_out_quoted_safe

    CO_PUT co_j_labels
    ldr w24, [x23, #I_NLABELS]
    ldr x25, [x23, #I_LABELS]
    mov w26, #0
2:  cmp w26, w24
    b.hs 3f
    cbz w26, 21f
    CO_PUT co_j_comma
21: uxtw x9, w26
    add x10, x25, x9, lsl #4
    ldp x0, x1, [x10]
    bl co_out_quoted_safe
    add w26, w26, #1
    b 2b
3:  CO_PUT co_j_dep_cnt
    ldr x0, [x22, #CL_DEP_CNT]
    bl SYM(out_u64)
    CO_PUT co_j_dpt_cnt
    ldr x0, [x22, #CL_DPT_CNT]
    bl SYM(out_u64)

    // latest_comments
    CO_PUT co_j_cmts
    ldr x24, [x22, #CL_NSHOWN]
    ldr x25, [x22, #CL_CMTS]
    mov x26, #0
4:  cmp x26, x24
    b.hs 5f
    cbz x26, 41f
    CO_PUT co_j_comma
41: mov x9, #COMMENT_SIZE
    madd x9, x26, x9, x25
    str x9, [sp, #144]
    CO_PUT co_j_cmt_auth
    ldr x9, [sp, #144]
    ldp x0, x1, [x9, #C_AUTHOR]
    bl co_out_quoted_safe
    CO_PUT co_j_cmt_txt
    ldr x9, [sp, #144]
    ldp x0, x1, [x9, #C_TEXT]
    bl co_out_quoted_safe
    CO_PUT co_j_cmt_cat
    ldr x9, [sp, #144]
    ldp x0, x1, [x9, #C_CREATED_AT]
    bl co_out_quoted_safe
    CO_PUT co_j_rbrace
    add x26, x26, #1
    b 4b
5:  CO_PUT co_j_rbrack
    CO_PUT co_j_rbrace              // close issue

    // optional agent
    ldr x24, [x22, #CL_AGENT]
    cbz x24, 6f
    CO_PUT co_j_ag_head
    ldp x0, x1, [x24, #AR_NAME]
    bl co_out_quoted_safe
    CO_PUT co_j_ag_task
    ldp x0, x1, [x24, #AR_TASK]
    bl co_out_quoted_safe
    CO_PUT co_j_ag_act
    add x0, x24, #AR_ACTIVE
    bl SYM(out_date)
    CO_PUT co_j_ag_con
    ldp x0, x1, [x24, #AR_CONTACT]
    bl co_out_quoted_safe
    CO_PUT co_j_rbrace

6:  // assessment
    CO_PUT co_j_as_head
    ldp x0, x1, [x22, #CL_ASSIGNEE]
    cbz x1, 61f
    CO_PUT co_j_as_asn
    ldp x0, x1, [x22, #CL_ASSIGNEE]
    bl co_out_quoted_safe
    CO_PUT co_j_comma
61: CO_PUT co_j_as_ok
    ldr w0, [x22, #CL_OWNER]
    bl co_put_owner
    CO_PUT co_j_as_uat
    add x0, x22, #CL_UPDATED
    bl SYM(out_date)
    CO_PUT co_j_as_age
    ldr x0, [x22, #CL_AGE]
    bl SYM(out_u64)
    CO_PUT co_j_as_sthr
    ldr x0, [x22, #CL_STALE_MIN]
    bl SYM(out_u64)
    CO_PUT co_j_as_athr
    ldr x0, [x22, #CL_ABAND_MIN]
    bl SYM(out_u64)

    // reservation
    CO_PUT co_j_as_res
    ldr w24, [x22, #CL_EV_KIND]
    cbz w24, 70f
    cmp w24, #1
    b.eq 71f
    ldr x25, [x22, #CL_EV_RES]
    cmp w24, #2
    b.eq 72f
    // expired
    CO_PUT co_j_r_exp1
    ldp x0, x1, [x25, #RR_HOLDER]
    bl co_out_quoted_safe
    ldr w9, [x25, #RR_HAS_REL]
    cbz w9, 73f
    CO_PUT co_j_r_exp2
    add x0, x25, #RR_RELEASED
    bl SYM(out_date)
    CO_PUT co_j_quote
    b 73f
70: CO_PUT co_j_r_nosnap
    b 78f
71: CO_PUT co_j_r_nores
    b 78f
72: CO_PUT co_j_r_act1
    ldp x0, x1, [x25, #RR_HOLDER]
    bl co_out_quoted_safe
    CO_PUT co_j_r_act2
    add x0, x25, #RR_EXPIRES
    bl SYM(out_date)
    CO_PUT co_j_quote
73: // provenance for active or expired (x25 = RES_ROW*)
    CO_PUT co_j_prov1
    ldp x0, x1, [x25, #RR_PATH]
    bl co_out_quoted_safe
    CO_PUT co_j_prov_ex
    ldr w9, [x25, #RR_EXCLUSIVE]
    cbnz w9, 731f
    CO_PUT co_w_false
    b 732f
731:
    CO_PUT co_w_true
732:
    ldp x0, x1, [x25, #RR_REASON]
    cbz x0, 74f
    CO_PUT co_j_prov_rea
    ldp x0, x1, [x25, #RR_REASON]
    bl co_out_quoted_safe
74: CO_PUT co_j_prov_exp
    add x0, x25, #RR_EXPIRES
    bl SYM(out_date)
    CO_PUT co_j_quote
    ldr w9, [x25, #RR_HAS_REL]
    cbz w9, 75f
    CO_PUT co_j_prov_rel
    add x0, x25, #RR_RELEASED
    bl SYM(out_date)
    CO_PUT co_j_quote
75: ldp x0, x1, [x25, #RR_THREAD]
    cbz x0, 76f
    CO_PUT co_j_prov_thr
    ldp x0, x1, [x25, #RR_THREAD]
    bl co_out_quoted_safe
76: CO_PUT co_j_prov_mo
    ldr w0, [x22, #CL_EV_BITS]
    mov w1, #1
    bl co_emit_matched_on
    CO_PUT co_j_prov_end

78: CO_PUT co_j_as_cls
    ldr w0, [x22, #CL_CLASS]
    bl co_put_class
    CO_PUT co_j_as_act
    ldr w0, [x22, #CL_ACTION]
    bl co_put_action
    ldr w9, [x22, #CL_EV_KIND]
    cbnz w9, 79f
    CO_PUT co_j_as_src_no
    b 80f
79: CO_PUT co_j_as_src_yes

80: // reclaim, confirm, evidence_summary, suggested_commands
    CO_PUT co_j_cl_rec
    ldr w9, [x22, #CL_RECLAIM]
    cbnz w9, 81f
    CO_PUT co_w_false
    b 82f
81: CO_PUT co_w_true
82: CO_PUT co_j_cl_conf
    ldr w9, [x22, #CL_CONFIRM]
    cbnz w9, 83f
    CO_PUT co_w_false
    b 84f
83: CO_PUT co_w_true
84: CO_PUT co_j_cl_ev
    ldp x0, x1, [sp, #96]
    bl co_out_quoted_safe

    ldr w9, [x22, #CL_RECLAIM]
    cbnz w9, 85f
    CO_PUT co_j_cl_sc_empty
    b 86f
85: CO_PUT co_j_cl_sc1
    add x0, sp, #128
    add x1, sp, #96
    add x2, sp, #112
    bl co_build_reclaim_cmd1
    ldp x0, x1, [sp, #112]
    bl co_out_quoted_safe
    CO_PUT co_j_cl_sc2
    add x0, sp, #128
    add x1, sp, #112
    bl co_build_reclaim_cmd2
    ldp x0, x1, [sp, #112]
    bl co_out_quoted_safe
    CO_PUT co_j_cl_sc_end

86: add x21, x21, #1
    b .Lcej_loop

.Lcej_after_claims:
    CO_PUT co_j_rbrack
    mov x0, x19
    bl co_emit_cap_json
    cbnz x0, .Lcej_nm
    CO_PUT co_j_end
    mov x0, #0
    b .Lcej_ret
.Lcej_nm:
    mov x0, #NOT_MINE
.Lcej_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ============================================================================
// Plain text emission
// ============================================================================

// co_emit_text(x0 = CSTATE *) -> 0 or NOT_MINE.
.p2align 2
co_emit_text:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = tmp STR
    // [sp, #96..111]  = summary STR
    // [sp, #112..127] = cut / cmd STR
    // [sp, #128..143] = id STR

    mov x19, x0

    CO_PUT co_t_hdr1
    ldr x20, [x19, #CS_T_TOTAL]
    mov x0, x20
    bl SYM(out_u64)
    cmp x20, #1
    b.eq 1f
    CO_PUT co_t_hdr_n
    b 2f
1:  CO_PUT co_t_hdr_1

2:  CO_PUT co_t_ws1
    ldr x0, [x19, #CS_WS_OPEN]
    bl SYM(out_u64)
    CO_PUT co_t_ws2
    ldr x0, [x19, #CS_WS_READY]
    bl SYM(out_u64)
    CO_PUT co_t_ws3
    ldr x0, [x19, #CS_WS_BLOCKED]
    bl SYM(out_u64)
    CO_PUT co_t_ws4
    ldr x0, [x19, #CS_WS_DEFERRED]
    bl SYM(out_u64)
    CO_PUT co_t_ws5
    ldr x0, [x19, #CS_WS_CLOSED]
    bl SYM(out_u64)
    CO_PUT co_t_nl

    ldr x20, [x19, #CS_NCLAIMS]
    cbnz x20, 3f
    CO_PUT co_t_noclaims
    b .Lcet_ok

3:  mov x21, #0
.Lcet_loop:
    cmp x21, x20
    b.hs .Lcet_ok
    ldr x9, [x19, #CS_CLAIMS]
    mov x10, #CL_SIZE
    madd x22, x21, x10, x9          // x22 = CLAIM_ROW*
    ldr x9, [x22, #CL_AT]
    ldr x10, [x19, #(CS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // x23 = ISSUE*

    // Line 1: "- <clean(id)> [P<prio> <type>] <text_cut(clean(title), 72)>\n"
    CO_PUT co_t_l1a
    mov x0, x23
    mov x1, #I_ID
    add x2, sp, #128
    bl SYM(issue_text)
    cbnz x0, .Lcet_nm
    ldp x0, x1, [sp, #128]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_l1b
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)
    CO_PUT co_t_sp
    mov x0, x23
    mov x1, #I_TYPE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lcet_nm
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    CO_PUT co_t_l1c
    mov x0, x23
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, .Lcet_nm
    add x0, sp, #80
    bl SYM(text_clean)
    add x0, sp, #80
    mov x1, #72
    add x2, sp, #112
    bl SYM(text_cut)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    CO_PUT co_t_nl

    // Line 2: "  assignee: ... | age: ...m | classification: ... | next_action: ...\n"
    CO_PUT co_t_l2a
    ldp x0, x1, [x22, #CL_ASSIGNEE]
    cbnz x1, 10f
    CO_PUT co_w_paren_un
    b 11f
10: mov x2, #0
    bl SYM(out_clean)
11: CO_PUT co_t_l2b
    ldr x0, [x22, #CL_AGE]
    bl SYM(out_u64)
    CO_PUT co_t_l2c
    ldr w0, [x22, #CL_CLASS]
    bl co_put_class
    CO_PUT co_t_l2d
    ldr w0, [x22, #CL_ACTION]
    bl co_put_action
    CO_PUT co_t_nl

    // Line 3: "  deps: ... | dependents: ... | labels: ...\n"
    CO_PUT co_t_l3a
    ldr x0, [x22, #CL_DEP_CNT]
    bl SYM(out_u64)
    CO_PUT co_t_l3b
    ldr x0, [x22, #CL_DPT_CNT]
    bl SYM(out_u64)
    CO_PUT co_t_l3c
    ldr w24, [x23, #I_NLABELS]
    cbnz w24, 12f
    CO_PUT co_w_paren_none
    b 14f
12: ldr x25, [x23, #I_LABELS]
    mov w26, #0
13: cmp w26, w24
    b.hs 14f
    cbz w26, 131f
    CO_PUT co_j_comma
131:
    uxtw x9, w26
    add x10, x25, x9, lsl #4
    ldp x0, x1, [x10]
    mov x2, #0
    bl SYM(out_clean)
    add w26, w26, #1
    b 13b
14: CO_PUT co_t_nl

    // Optional agent line
    ldr x24, [x22, #CL_AGENT]
    cbz x24, 15f
    CO_PUT co_t_ag1
    ldp x0, x1, [x24, #AR_NAME]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_ag2
    add x0, x24, #AR_ACTIVE
    bl co_out_utc_display
    CO_PUT co_t_ag3
    ldp x0, x1, [x24, #AR_CONTACT]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_nl

15: // Optional reservation line (ev_kind == 2 or 3)
    ldr w24, [x22, #CL_EV_KIND]
    cmp w24, #2
    b.lo 17f
    ldr x25, [x22, #CL_EV_RES]
    cmp w24, #2
    b.eq 151f
    CO_PUT co_t_res_exp
    b 152f
151:
    CO_PUT co_t_res_act
152:
    ldp x0, x1, [x25, #RR_HOLDER]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_res_p
    ldp x0, x1, [x25, #RR_PATH]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_res_mo
    ldr w0, [x22, #CL_EV_BITS]
    mov w1, #0
    bl co_emit_matched_on
    CO_PUT co_t_nl

17: // Advisory line + optional suggested_commands
    mov x0, x22
    add x1, sp, #96
    bl co_build_evidence_summary

    CO_PUT co_t_l4a
    ldr w9, [x22, #CL_RECLAIM]
    cbnz w9, 171f
    CO_PUT co_w_false
    b 172f
171:
    CO_PUT co_w_true
172:
    CO_PUT co_t_l4b
    ldr w9, [x22, #CL_CONFIRM]
    cbnz w9, 173f
    CO_PUT co_w_false
    b 174f
173:
    CO_PUT co_w_true
174:
    CO_PUT co_t_l4c
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_nl

    ldr w9, [x22, #CL_RECLAIM]
    cbz w9, 18f
    CO_PUT co_t_sc
    add x0, sp, #128
    add x1, sp, #96
    add x2, sp, #112
    bl co_build_reclaim_cmd1
    ldp x0, x1, [sp, #112]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_nl
    CO_PUT co_t_sc
    add x0, sp, #128
    add x1, sp, #112
    bl co_build_reclaim_cmd2
    ldp x0, x1, [sp, #112]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_nl

18: // Optional latest_comment (first of CL_CMTS if nshown > 0)
    ldr x9, [x22, #CL_NSHOWN]
    cbz x9, 19f
    ldr x24, [x22, #CL_CMTS]
    CO_PUT co_t_cmt
    ldp x0, x1, [x24, #C_AUTHOR]
    mov x2, #0
    bl SYM(out_clean)
    CO_PUT co_t_col_sp
    ldp x9, x10, [x24, #C_TEXT]
    stp x9, x10, [sp, #80]
    add x0, sp, #80
    bl SYM(text_clean)
    add x0, sp, #80
    mov x1, #96
    add x2, sp, #112
    bl SYM(text_cut)
    ldp x0, x1, [sp, #112]
    bl SYM(out_bytes)
    CO_PUT co_t_nl

19: add x21, x21, #1
    b .Lcet_loop

.Lcet_ok:
    mov x0, #0
    b .Lcet_ret
.Lcet_nm:
    mov x0, #NOT_MINE
.Lcet_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ============================================================================
// Entry point: int64_t cmd_coordination(void)
// ============================================================================

// int64_t cmd_coordination(void): handles `br coordination status` and `br coord status`.
// Returns br exit status (0..255) or NOT_MINE.
FN(cmd_coordination)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] = tmp u64

    ADDR x20, SYM(g_ctx)
    ldr x22, [x20, #CTX_OUT_LEN]

    mov x0, #CS_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    // Default: comment_limit = 2, owner_kind = 0 (swarm_agent)
    mov x9, #2
    str x9, [x19, #CS_CMT_LIMIT]

    // 1. Parse CLI (only `status` subcommand exists)
    mov x0, #CMD_COORDINATION_STATUS
    add x1, x19, #CS_LINE
    bl SYM(line_command)
    cbnz x0, .Lco_nm

    ldr w9, [x19, #(CS_LINE + L_NWORDS)]
    cbnz w9, .Lco_nm
    add x0, x19, #CS_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lco_nm

    // --owner-kind
    add x0, x19, #CS_LINE
    mov w1, #OPT_OWNER_KIND
    bl SYM(line_value)
    cbz x0, 1f
    mov x21, x0
    ADDR x1, co_s_human
    bl SYM(c_equal)
    cbz x0, 11f
    mov w9, #1
    str w9, [x19, #CS_OWNER_KIND]
    b 1f
11: mov x0, x21
    ADDR x1, co_s_unknown
    bl SYM(c_equal)
    cbz x0, 1f
    mov w9, #2
    str w9, [x19, #CS_OWNER_KIND]

1:  // --comments
    add x0, x19, #CS_LINE
    mov w1, #OPT_COMMENTS
    bl SYM(line_value)
    cbz x0, 2f
    add x1, x19, #CS_CMT_LIMIT
    bl co_parse_u64
    cbnz x0, .Lco_nm

2:  // --reservations
    add x0, x19, #CS_LINE
    mov w1, #OPT_RESERVATIONS
    bl SYM(line_value)
    cbz x0, 3f
    str x0, [x19, #CS_RES_PATH]
    mov w9, #1
    str w9, [x19, #CS_HAS_RES_SNAP]

3:  // --agents
    add x0, x19, #CS_LINE
    mov w1, #OPT_AGENTS
    bl SYM(line_value)
    str x0, [x19, #CS_AGENTS_PATH]

    // 2. Discover tracker (setup_open emits NOT_INITIALIZED/CONFIG_ERROR via CTX_FAULT;
    //    fallback to setup_open_base on valid non-empty policy.yaml)
    add x0, x19, #CS_SETUP
    bl SYM(setup_open)
    cbz x0, 4f
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, .Lco_nm
    add x0, x19, #CS_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lco_nm

4:  ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #CS_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #CS_IS_QUIET]

    // 3. Load issues (before policy / snapshot parsing, matching br)
    add x0, x19, #CS_SETUP
    add x1, x19, #CS_SET
    bl SYM(issue_all)
    cbz x0, 5f
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, .Lco_nm
    add x0, x19, #CS_SETUP
    bl SYM(read_failed)
    b .Lco_ret

5:  // 4. Clock validation & SQLite rounded second (needed before DB exemption expiry check)
    ldr x9, [x20, #CTX_NOW_SEC]
    tbnz x9, #63, .Lco_nm
    movz x10, #CO_MAX_SEC_LO
    movk x10, #CO_MAX_SEC_MID, lsl #16
    movk x10, #CO_MAX_SEC_HI, lsl #32
    cmp x9, x10
    b.gt .Lco_nm
    ldr x11, [x20, #CTX_NOW_NSEC]
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16
    cmp x11, x12
    b.hs .Lco_nm
    str x9, [x19, #CS_NOW_SEC]
    str w11, [x19, #CS_NOW_NS]
    str wzr, [x19, #CS_NOW_ZERO]

    add x0, x19, #CS_NOW_SEC
    add x1, x19, #CS_READY_NOW
    bl SYM(date_database_second)
    cbnz x0, .Lco_nm

    // 5. Load policy.yaml, ready status group, and capacity policy + DB exemptions
    add x0, x19, #CS_SETUP
    add x1, x19, #CS_POL
    bl SYM(policy_load)
    cbnz x0, .Lco_ret

    ldr x0, [x19, #CS_POL]
    add x1, x19, #CS_RDY_ST
    add x2, x19, #CS_RDY_CNT
    add x3, sp, #48
    bl SYM(policy_ready_statuses)
    cbnz x0, .Lco_ret

    mov x0, x19
    bl co_prepare_capacity
    cbnz x0, .Lco_nm

    // 6. Read & parse optional Agent Mail snapshots (BEFORE quiet exit!)
    ldr x2, [x19, #CS_RES_PATH]
    cbz x2, 6f
    mov x0, x19
    mov x1, #1
    bl co_load_snapshot
    cbnz x0, .Lco_ret

6:  ldr x2, [x19, #CS_AGENTS_PATH]
    cbz x2, 7f
    mov x0, x19
    mov x1, #0
    bl co_load_snapshot
    cbnz x0, .Lco_ret

7:  // 7. Quiet plain-text short-circuit (after storage, policy, and snapshot validation!)
    ldr w9, [x19, #CS_IS_JSON]
    cbnz w9, 8f
    ldr w10, [x19, #CS_IS_QUIET]
    cbz w10, 8f
    mov x0, #0
    b .Lco_ret

8:  // 8. Compute workspace counts, claims, assessments, and totals
    mov x0, x19
    bl co_compute
    cbnz x0, .Lco_nm

    // 9. Emit JSON (TOON handled by main.S::toon_finish) or plain text
    ldr w9, [x19, #CS_IS_JSON]
    cbz w9, 9f
    mov x0, x19
    bl co_emit_json
    cbnz x0, .Lco_nm
    mov x0, #0
    b .Lco_ret

9:  mov x0, x19
    bl co_emit_text
    cbnz x0, .Lco_nm
    mov x0, #0
    b .Lco_ret

.Lco_nm:
    str x22, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lco_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_coordination)

NOTE_STACK
