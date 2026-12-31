// cmd_scheduler.S (arm64): `br scheduler` (alias `schedule`).
// Rules: S30.5-S30.6, S95 (`workflow.status_groups.ready`), S36 (TOON/--stats via toon_finish).
// Reference: beads_rattle/src/scheduler.rt, shell/src/scheduler.rt, beads_rust v0.7.6 src/cli/commands/scheduler.rs.
#include "asm.h"
#include "layout.h"
#include "parts.h"
#include "line.h"
#include "asked.h"

// SSTATE (allocated zeroed in arena)
#define SC_IS_JSON        0     // u32: F_JSON (covers --json, --robot, --format json/toon, env json/toon)
#define SC_IS_QUIET       4     // u32: F_QUIET
#define SC_NEG_HOURS      8     // u32: 1 if --stale-claim-hours < 0
#define SC_PAD0           12    // u32
#define SC_LIMIT          16    // u64: --limit (0 = unlimited)
#define SC_CAND_LIMIT     24    // u64: --candidate-limit (default 512, 0 = unlimited)
#define SC_STALE_HOURS    32    // u64: --stale-claim-hours (default 2)
#define SC_STALE_MIN      40    // u64: saturated hours * 60
#define SC_ABAND_MIN      48    // u64: saturated stale_min * 4
#define SC_NOW_SEC        56    // i64: DATE sec
#define SC_NOW_NS         64    // u32: DATE ns
#define SC_NOW_ZERO       68    // u32: 0 (so SC_NOW_SEC is a 16-byte DATE)
#define SC_READY_NOW      72    // i64: date_database_second(&now)
#define SC_POL            80    // POLICY*
#define SC_RDY_ST         88    // const STR*: ready status group
#define SC_RDY_CNT        96    // u64: count of ready statuses
#define SC_BMARKS         104   // uint8_t*: blocked_marks[S_COUNT]
#define SC_IN_CNT         112   // uint64_t*: dependent_count[S_COUNT]
#define SC_RDY_IDX        120   // uint32_t*: ready issue indices
#define SC_NRDY           128   // u64: candidate_count (after cand_limit cap)
#define SC_TALLIES        136   // TALLY*: sorted domain tallies
#define SC_NTALLIES       144   // u64: unique domain count
#define SC_CANDS          152   // SCAND*: scored candidates[SC_NRDY]
#define SC_PICKED         160   // uint32_t*: sorted candidate indices[SC_NRDY]
#define SC_LINE           168   // LINE (32)
#define SC_SETUP          200   // SETUP (128)
#define SC_SET            328   // SET (64)
#define SC_SIZE           400

// Scored candidate struct (128 bytes)
#define CD_AT             0     // u64: issue index in SET
#define CD_FALLBACK       8     // u64: 1-based fallback rank
#define CD_DEP_CNT        16    // u64: outgoing dependency_count
#define CD_DPT_CNT        24    // u64: incoming dependent_count
#define CD_DOMAIN         32    // STR (16)
#define CD_DOM_CNT        48    // u64: candidate_count_in_domain
#define CD_ASSIGNEE       56    // STR (16): trimmed assignee
#define CD_AGE            72    // u64: updated_age_minutes
#define CD_PRIO_C         80    // u64
#define CD_DEP_C          88    // u64
#define CD_STALE_C        96    // u64
#define CD_DOM_C          104   // u64
#define CD_SCORE_B        112   // u64: true score + 2
#define CD_FAIR_CODE      120   // u32: 2=unassigned, 1=stale, 0=fresh
#define CD_IS_STALE       124   // u32: 0 or 1
#define CD_SIZE           128

// 9999-12-31T23:59:59Z = 253402300799 = 0x003afff4417f
#define SC_MAX_SEC_LO     0x417f
#define SC_MAX_SEC_MID    0xfff4
#define SC_MAX_SEC_HI     0x003a

.macro SC_PUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

RODATA
sc_empty_z:          .byte 0
sc_s_wisp:           .ascii "-wisp-"
sc_s_external:       .ascii "external:"
sc_s_type_pre:       .ascii "type:"
sc_f_stale_hours:    .asciz "stale_claim_hours"

TEXT_LIT sc_m_neg_hours,   "must be greater than or equal to 0"

// JSON envelope literals
TEXT_LIT sc_j_head,        "{\"schema\":\"br.scheduler.v1\",\"generated_at\":\""
TEXT_LIT sc_j_cand_cnt,    "\",\"candidate_count\":"
TEXT_LIT sc_j_ret_cnt,     ",\"returned_count\":"
TEXT_LIT sc_j_cand_lim,    ",\"candidate_limit\":"
TEXT_LIT sc_j_null,        "null"
TEXT_LIT sc_j_true,        "true"
TEXT_LIT sc_j_false,       "false"
TEXT_LIT sc_j_fb_recs,     ",\"fallback_policy\":{\"sort\":\"priority ASC, created_at ASC, id ASC\",\"candidate_cap\":\"score at most --candidate-limit ready candidates; 0 means unlimited\",\"exhaustion_behavior\":\"if scoring evidence is tied or incomplete, preserve fallback rank\"},\"recommendations\":["
TEXT_LIT sc_j_tail,        "]}\n"

// JSON recommendation literals
TEXT_LIT sc_j_comma,       ","
TEXT_LIT sc_j_quote,       "\""
TEXT_LIT sc_j_lbrace,      "{"
TEXT_LIT sc_j_rbrace,      "}"
TEXT_LIT sc_j_rbrack,      "]"
TEXT_LIT sc_j_rec_rank,    "{\"rank\":"
TEXT_LIT sc_j_rec_fb,      ",\"fallback_rank\":"
TEXT_LIT sc_j_rec_score,   ",\"score\":"
TEXT_LIT sc_j_rec_issue,   ",\"issue\":"
TEXT_LIT sc_j_rec_ev,      ",\"evidence\":{\"priority\":{\"value\":"
TEXT_LIT sc_j_contrib,     ",\"contribution\":"
TEXT_LIT sc_j_dep_imp,     "},\"dependency_impact\":{\"dependency_count\":"
TEXT_LIT sc_j_dpt_cnt,     ",\"dependent_count\":"
TEXT_LIT sc_j_stale_h,     "},\"stale_claim\":{\"assignee\":"
TEXT_LIT sc_j_owner_age,   ",\"owner_kind\":\"swarm_agent\",\"updated_age_minutes\":"
TEXT_LIT sc_j_stale_thr,   ",\"stale_threshold_minutes\":"
TEXT_LIT sc_j_aband_thr,   ",\"abandoned_threshold_minutes\":"
TEXT_LIT sc_j_class_pre,   ",\"classification\":\""
TEXT_LIT sc_j_unassigned,  "unassigned"
TEXT_LIT sc_j_no_snap,     "no_mail_snapshot"
TEXT_LIT sc_j_fresh,       "fresh"
TEXT_LIT sc_j_act_pre,     "\",\"recommended_action\":\""
TEXT_LIT sc_j_inspect,     "inspect_mail"
TEXT_LIT sc_j_observe,     "observe"
TEXT_LIT sc_j_res_stale,   "\",\"reservation_status\":\"no_snapshot\",\"is_stale\":"
TEXT_LIT sc_j_stale_hint,  ",\"coordination_status_hint\":\"run br coordination status with Agent Mail snapshots before treating this claim as abandoned\""
TEXT_LIT sc_j_fair_pre,    "},\"fairness\":{\"unassigned\":"
TEXT_LIT sc_j_fair_3,      ",\"contribution\":3,\"reason\":\"unassigned work is easiest to allocate fairly\""
TEXT_LIT sc_j_fair_1,      ",\"contribution\":1,\"reason\":\"assigned work appears stale enough to revisit\""
TEXT_LIT sc_j_fair_m2,     ",\"contribution\":-2,\"reason\":\"freshly assigned work should not attract new agents\""
TEXT_LIT sc_j_dom_pre,     "},\"domain_contention\":{\"domain\":"
TEXT_LIT sc_j_dom_lbls,    ",\"labels\":["
TEXT_LIT sc_j_dom_cnt,     "],\"candidate_count_in_domain\":"
TEXT_LIT sc_j_rat_pre,     "}},\"rationale\":["
TEXT_LIT sc_j_rec_end,     "]}"

// ReadyIssue JSON field literals (matching answer.rt::push_ready_row)
TEXT_LIT sc_ri_acc,        "\"acceptance_criteria\":"
TEXT_LIT sc_ri_pre,        "\"prerequisites\":"
TEXT_LIT sc_ri_asn,        "\"assignee\":"
TEXT_LIT sc_ri_cat_q,      "\"created_at\":\""
TEXT_LIT sc_ri_cby,        ",\"created_by\":"
TEXT_LIT sc_ri_desc,       ",\"description\":"
TEXT_LIT sc_ri_est,        ",\"estimated_minutes\":"
TEXT_LIT sc_ri_id,         ",\"id\":"
TEXT_LIT sc_ri_type,       ",\"issue_type\":"
TEXT_LIT sc_ri_lbls,       ",\"labels\":["
TEXT_LIT sc_ri_notes,      ",\"notes\":"
TEXT_LIT sc_ri_owner,      ",\"owner\":"
TEXT_LIT sc_ri_prio,       ",\"priority\":"
TEXT_LIT sc_ri_status,     ",\"status\":"
TEXT_LIT sc_ri_title,      ",\"title\":"
TEXT_LIT sc_ri_uat_q,      ",\"updated_at\":\""

// Rationale text fragments
TEXT_LIT sc_r1_mid1,       " keeps fallback order "
TEXT_LIT sc_r1_mid2,       " but scores "
TEXT_LIT sc_r1_tail,       " after evidence weighting"
TEXT_LIT sc_r2_pre,        "priority P"
TEXT_LIT sc_r2_mid1,       " contributes "
TEXT_LIT sc_r2_mid2,       "; "
TEXT_LIT sc_r2_tail,       " dependent issue(s) contribute "
TEXT_LIT sc_r3_pre,        "domain "
TEXT_LIT sc_r3_mid,        " has "
TEXT_LIT sc_r3_tail,       " ready candidate(s), title: "
TEXT_LIT sc_r4_unassigned, "\"coordination policy classifies this as unassigned; no reclaim evidence is needed\""
TEXT_LIT sc_r4_stale,      "\"coordination policy has no Agent Mail snapshot, so this is inspection evidence, not abandonment proof\""
TEXT_LIT sc_r4_fresh,      "\"coordination policy classifies this assignment as fresh\""

// Plain text output fragments
TEXT_LIT sc_t_hdr1,        "Scheduler recommendations ("
TEXT_LIT sc_t_hdr2,        " of "
TEXT_LIT sc_t_hdr3,        " ready candidates):\n"
TEXT_LIT sc_t_dot_score,   ". score "
TEXT_LIT sc_t_bp,          " [P"
TEXT_LIT sc_t_rb_sp,       "] "
TEXT_LIT sc_t_colon_sp,    ": "
TEXT_LIT sc_t_nl,          "\n"
TEXT_LIT sc_t_l2_prio,     "   priority +"
TEXT_LIT sc_t_l2_dep,      ", dependents +"
TEXT_LIT sc_t_l2_stale,    ", stale +"
TEXT_LIT sc_t_l2_fair_p3,  ", fairness +3, domain +"
TEXT_LIT sc_t_l2_fair_p1,  ", fairness +1, domain +"
TEXT_LIT sc_t_l2_fair_m2,  ", fairness -2, domain +"
TEXT_LIT sc_t_minus,       "-"

TEXT

// ============================================================================
// Small helpers
// ============================================================================

// sc_parse_u64(x0 = C string, x1 = uint64_t *out) -> 0 ok, NOT_MINE on error.
// Accepts optional leading '+', digits only, exact 0..UINT64_MAX. Leaf.
.p2align 2
sc_parse_u64:
    ldrb w2, [x0]
    cmp w2, #'+'
    b.ne 1f
    add x0, x0, #1
1:  mov x2, #0                      // acc
    mov x3, #0                      // digits seen
    movz x4, #0x9999                // UINT64_MAX / 10 = 0x1999999999999999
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

// sc_is_external_exact(x0 = p, x1 = n) -> 1 if starts with exact lowercase "external:", else 0. Leaf.
.p2align 2
sc_is_external_exact:
    cmp x1, #9
    b.lo 9f
    ADDR x2, sc_s_external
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

// sc_out_quoted_safe(x0 = p, x1 = n): calls out_quoted safely even when p==0 && n==0.
.p2align 2
sc_out_quoted_safe:
    cbnz x1, 1f
    ADDR x0, sc_empty_z
1:  b SYM(out_quoted)

// sc_out_score(x0 = score_b): prints signed score = (score_b - 2).
.p2align 2
sc_out_score:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cmp x19, #2
    b.hs 1f
    SC_PUT sc_t_minus
    mov x9, #2
    sub x0, x9, x19
    bl SYM(out_u64)
    b 2f
1:  sub x0, x19, #2
    bl SYM(out_u64)
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sc_out_date_created(x0 = const ISSUE *it) -> 0 or NOT_MINE.
.p2align 2
sc_out_date_created:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr x9, [x0, #I_CREATED_SEC]
    ldr w10, [x0, #I_CREATED_NS]
    movz w11, #0xca00
    movk w11, #0x3b9a, lsl #16      // 1000000000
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

// sc_effective_updated(x0 = const ISSUE *it, x1 = DATE *out) -> 0 or NOT_MINE.
// S2.6.4: max(updated_at, created_at). Leaf.
.p2align 2
sc_effective_updated:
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
    movk w13, #0x3b9a, lsl #16      // 1000000000
    cmp w10, w13
    b.hs 9f
    str x9, [x1]
    str w10, [x1, #8]
    str wzr, [x1, #12]
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// sc_age_minutes(x0 = const DATE *now, x1 = const DATE *updated) -> x0 = u64 age minutes. Leaf.
.p2align 2
sc_age_minutes:
    ldr x2, [x0]                    // now.sec
    ldr w3, [x0, #8]                // now.ns
    ldr x4, [x1]                    // upd.sec
    ldr w5, [x1, #8]                // upd.ns
    cmp x2, x4
    b.lt 8f
    b.gt 1f
    cmp w3, w5
    b.lo 8f
1:  sub x6, x2, x4                  // diff >= 0 (unsigned)
    cmp w3, w5
    b.hs 2f
    cbz x6, 8f
    sub x6, x6, #1
2:  mov x7, #60
    udiv x0, x6, x7
    ret
8:  mov x0, #0
    ret

// sc_primary_domain(x0 = const ISSUE *it, x1 = STR *out) -> 0 or NOT_MINE.
// First sorted label if any, else "type:" + issue_type.
.p2align 2
sc_primary_domain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = tmp STR
    mov x19, x0
    mov x20, x1
    ldr w9, [x19, #I_NLABELS]
    cbz w9, 1f
    ldr x10, [x19, #I_LABELS]
    ldp x11, x12, [x10]
    stp x11, x12, [x20]
    mov x0, #0
    b 9f
1:  mov x0, x19
    mov x1, #I_TYPE
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldr x9, [sp, #40]               // type len
    add x0, x9, #6                  // "type:" + len + NUL
    bl SYM(arena_alloc)
    mov x10, x0
    ADDR x11, sc_s_type_pre
    mov x12, #0
2:  ldrb w13, [x11, x12]
    strb w13, [x10, x12]
    add x12, x12, #1
    cmp x12, #5
    b.lo 2b
    ldp x11, x12, [sp, #32]
    add x13, x10, #5
    mov x14, #0
3:  cmp x14, x12
    b.hs 4f
    ldrb w15, [x11, x14]
    strb w15, [x13, x14]
    add x14, x14, #1
    b 3b
4:  add x12, x12, #5
    stp x10, x12, [x20]
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sc_tally_find(x0 = const TALLY *tallies, x1 = ntallies, x2 = const STR *dom) -> x0 = count (or 1).
// Binary search over sorted TALLY array.
.p2align 2
sc_tally_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // tallies
    mov x20, #0                     // lo
    mov x21, x1                     // hi
    mov x22, x2                     // dom STR*
1:  cmp x20, x21
    b.hs 8f
    add x23, x20, x21
    lsr x23, x23, #1                // mid
    add x0, x19, x23, lsl #5        // &tallies[mid].name (TL_SIZE = 32, TL_NAME = 0)
    mov x1, x22
    bl SYM(k_compare)
    cbz x0, 7f
    cmp x0, #0
    b.lt 2f
    mov x21, x23
    b 1b
2:  add x20, x23, #1
    b 1b
7:  add x9, x19, x23, lsl #5
    ldr x0, [x9, #TL_COUNT]
    b 9f
8:  mov x0, #1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Sorting helpers (stable iterative mergesort on uint32_t indices)
// ============================================================================

// sc_cmp_ready(x0 = SSTATE *, w1 = idx_a, w2 = idx_b) -> <0, 0, >0.
// Order::Priority: priority ASC, created_at ASC, id ASC, index ASC.
.p2align 2
sc_cmp_ready:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, w1
    mov w20, w2
    ldr x9, [x0, #(SC_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    uxtw x11, w1
    uxtw x12, w2
    madd x11, x11, x10, x9          // a
    madd x12, x12, x10, x9          // b

    ldr w14, [x11, #I_PRIORITY]
    ldr w15, [x12, #I_PRIORITY]
    and w14, w14, #255
    and w15, w15, #255
    cmp w14, w15
    b.lo 1f
    b.hi 2f

    ISSUE_ORDER x14, x11, I_CREATED_SEC, I_CREATED_ORDER, x13
    ISSUE_ORDER x15, x12, I_CREATED_SEC, I_CREATED_ORDER, x13
    cmp x14, x15
    b.lt 1f
    b.gt 2f
    ldr w14, [x11, #I_CREATED_NS]
    ldr w15, [x12, #I_CREATED_NS]
    cmp w14, w15
    b.lo 1f
    b.hi 2f

    mov x0, x11                     // I_ID at offset 0
    mov x1, x12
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
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sc_cmp_cand(x0 = SSTATE *, w1 = cand_a, w2 = cand_b) -> <0, 0, >0.
// score_b DESC, fallback ASC. Leaf.
.p2align 2
sc_cmp_cand:
    ldr x9, [x0, #SC_CANDS]
    uxtw x10, w1
    uxtw x11, w2
    lsl x10, x10, #7                // * CD_SIZE (128)
    lsl x11, x11, #7
    add x10, x9, x10
    add x11, x9, x11
    ldr x12, [x10, #CD_SCORE_B]
    ldr x13, [x11, #CD_SCORE_B]
    cmp x12, x13
    b.hi 1f                         // higher score comes first
    b.lo 2f
    ldr x12, [x10, #CD_FALLBACK]
    ldr x13, [x11, #CD_FALLBACK]
    cmp x12, x13
    b.lo 1f                         // lower fallback comes first
    b.hi 2f
    mov x0, #0
    ret
1:  mov x0, #-1
    ret
2:  mov x0, #1
    ret

// sc_sort_u32(x0 = SSTATE *, x1 = uint32_t *arr, x2 = count, x3 = cmp_fn)
.p2align 2
sc_sort_u32:
    cmp x2, #1
    b.ls 9f
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = mid
    mov x19, x0                     // st
    mov x20, x1                     // arr
    mov x21, x2                     // count
    mov x22, x3                     // cmp_fn
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x23, x0                     // tmp
    mov x24, #1                     // width
1:  cmp x24, x21
    b.hs 8f
    mov x25, #0                     // left
2:  cmp x25, x21
    b.hs 7f
    add x26, x25, x24               // mid
    cmp x26, x21
    csel x26, x21, x26, hi
    add x27, x26, x24               // right
    cmp x27, x21
    csel x27, x21, x27, hi
    mov x28, x25                    // out_k
    str x26, [sp, #96]              // save mid; x25=i, x26=j
3:  ldr x9, [sp, #96]
    cmp x25, x9
    b.hs 5f
    cmp x26, x27
    b.hs 4f
    mov x0, x19
    ldr w1, [x20, x25, lsl #2]
    ldr w2, [x20, x26, lsl #2]
    blr x22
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

// ============================================================================
// Core computation: collect ready candidates, tally domains & deps, score & rank
// ============================================================================

// sc_compute(x0 = SSTATE *) -> 0 or NOT_MINE.
.p2align 2
sc_compute:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = tmp STR
    // [sp, #112..127] = tmp DATE (updated)
    // [sp, #128..135] = saved ready_idx / cand count

    mov x19, x0                     // SSTATE*
    ldr x20, [x19, #(SC_SET + S_COUNT)]
    cbz x20, .Lcmp_empty

    // 1. blocked_marks(&setup, &set, &bmarks)
    add x0, x19, #SC_SETUP
    add x1, x19, #SC_SET
    add x2, x19, #SC_BMARKS
    bl SYM(blocked_marks)
    cbnz x0, .Lcmp_nm

    // 2. Collect ready candidates
    lsl x0, x20, #2
    bl SYM(arena_alloc)
    str x0, [x19, #SC_RDY_IDX]
    mov x21, x0                     // rdy_idx
    mov x22, #0                     // nrdy
    ldr x23, [x19, #(SC_SET + S_ISSUES)]
    mov x24, #0                     // i

.Lcmp_scan:
    cmp x24, x20
    b.hs .Lcmp_scan_done

    // Skip pinned, template, wisp
    ldr w9, [x23, #I_BITS]
    tst w9, #(IB_PINNED | IB_TEMPLATE | IB_WISP)
    b.ne .Lcmp_scan_next
    ldp x0, x1, [x23, #I_ID]
    cmp x1, #6
    b.lo 1f
    ADDR x2, sc_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, .Lcmp_scan_next

1:  // Not blocked (local, epic-with-open-child, or external)
    ldr x9, [x19, #SC_BMARKS]
    ldrb w10, [x9, x24]
    tst w10, #3
    b.ne .Lcmp_scan_next

    // Status in policy ready_statuses
    mov x0, x23
    mov x1, #I_STATUS
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .Lcmp_nm
    ldr x0, [x19, #SC_RDY_ST]
    ldr x1, [x19, #SC_RDY_CNT]
    ldp x2, x3, [sp, #96]
    bl SYM(strs_has)
    cbz x0, .Lcmp_scan_next

    // Deferral: I_DEFER_SEC <= SC_READY_NOW (signed)
    ldr x9, [x23, #I_DEFER_SEC]
    ldr x10, [x19, #SC_READY_NOW]
    cmp x9, x10
    b.gt .Lcmp_scan_next

    str w24, [x21, x22, lsl #2]
    add x22, x22, #1

.Lcmp_scan_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lcmp_scan

.Lcmp_scan_done:
    cbz x22, .Lcmp_empty
    add x0, x19, #SC_SETUP          // one of them may wait for another project
    ADDR x1, SYM(cmd_scheduler)
    bl SYM(projects_ask)
    cbnz x0, .Lcmp_ret

    // 3. Sort ready candidates by Order::Priority and apply --candidate-limit
    mov x0, x19
    mov x1, x21
    mov x2, x22
    ADDR x3, sc_cmp_ready
    bl sc_sort_u32

    ldr x9, [x19, #SC_CAND_LIMIT]
    cbz x9, 10f
    cmp x22, x9
    csel x22, x9, x22, hi
10: str x22, [x19, #SC_NRDY]

    // 4. Compute incoming dependent counts across all non-wisp issues in SET
    lsl x0, x20, #3                 // uint64_t[S_COUNT]
    bl SYM(arena_alloc)
    str x0, [x19, #SC_IN_CNT]
    mov x25, x0                     // in_cnt
    ldr x23, [x19, #(SC_SET + S_ISSUES)]
    mov x24, #0                     // i
.Lcmp_in_outer:
    cmp x24, x20
    b.hs .Lcmp_domains
    ldr w26, [x23, #I_NDEPS]
    cbz w26, .Lcmp_in_next
    ldr x27, [x23, #I_DEPS]
.Lcmp_in_dep:
    add x0, x19, #SC_SET
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 11f
    ldr x9, [x25, x0, lsl #3]
    add x9, x9, #1
    str x9, [x25, x0, lsl #3]
11: add x27, x27, #DEP_SIZE
    subs w26, w26, #1
    b.ne .Lcmp_in_dep
.Lcmp_in_next:
    add x24, x24, #1
    add x23, x23, #ISSUE_SIZE
    b .Lcmp_in_outer

.Lcmp_domains:
    // links whose own issue is gone count, too: `br` counts rows
    ldr x9, [x19, #(SC_SET + S_LOST)]
    cbz x9, 48f
    ldp x23, x24, [x9, #LO_DEPS]
41:
    cbz x24, 48f
    add x0, x19, #SC_SET
    ldp x1, x2, [x23, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 42f
    ldr x9, [x25, x0, lsl #3]
    add x9, x9, #1
    str x9, [x25, x0, lsl #3]
42:
    add x23, x23, #DEP_SIZE
    sub x24, x24, #1
    b 41b
48:
    // 5. Allocate SCAND[nrdy] + domain STR[nrdy], fill primary domains & tally them
    lsl x0, x22, #7                 // nrdy * CD_SIZE (128)
    bl SYM(arena_alloc)
    str x0, [x19, #SC_CANDS]
    mov x26, x0                     // cands

    lsl x0, x22, #4                 // STR[nrdy] for strs_tally
    bl SYM(arena_alloc)
    mov x27, x0                     // doms_copy

    mov x24, #0                     // k = 0..nrdy-1
.Lcmp_dom_loop:
    cmp x24, x22
    b.hs .Lcmp_dom_tally
    ldr w9, [x21, x24, lsl #2]      // issue idx
    ldr x10, [x19, #(SC_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10           // ISSUE*
    lsl x12, x24, #7
    add x28, x26, x12               // SCAND*
    str x9, [x28, #CD_AT]
    add x13, x24, #1
    str x13, [x28, #CD_FALLBACK]
    add x1, x28, #CD_DOMAIN
    bl sc_primary_domain
    cbnz x0, .Lcmp_nm
    ldp x9, x10, [x28, #CD_DOMAIN]
    add x11, x27, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    b .Lcmp_dom_loop

.Lcmp_dom_tally:
    mov x0, x27
    mov x1, x22
    add x2, x19, #SC_TALLIES
    bl SYM(strs_tally)
    str x0, [x19, #SC_NTALLIES]

    // 6. Compute stale_min and aband_min (saturated to MAX_I64)
    // MAX_I64 = 0x7fffffffffffffff
    // MAX_I64 / 60 = 153722867280912930 = 0x0222222222222222
    movz x9, #0x2222
    movk x9, #0x2222, lsl #16
    movk x9, #0x2222, lsl #32
    movk x9, #0x0222, lsl #48
    mov x10, #0x7fffffffffffffff
    ldr x11, [x19, #SC_STALE_HOURS]
    mov x12, #60
    mul x13, x11, x12
    cmp x11, x9
    csel x13, x13, x10, ls
    str x13, [x19, #SC_STALE_MIN]

    // MAX_I64 / 4 = 2305843009213693951 = 0x1fffffffffffffff
    lsr x9, x10, #2
    lsl x14, x13, #2
    cmp x13, x9
    csel x14, x14, x10, ls
    str x14, [x19, #SC_ABAND_MIN]

    // 7. Score each candidate k = 0..nrdy-1
    mov x24, #0
.Lcmp_score:
    cmp x24, x22
    b.hs .Lcmp_rank
    lsl x9, x24, #7
    add x28, x26, x9                // SCAND*
    ldr x9, [x28, #CD_AT]           // issue idx
    ldr x10, [x19, #(SC_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // ISSUE*

    // dpt_count = in_cnt[at]
    ldr x12, [x25, x9, lsl #3]
    str x12, [x28, #CD_DPT_CNT]

    // dep_count = count_out(set, it.deps)
    mov x27, #0                     // dep_c_out
    ldr w9, [x23, #I_NDEPS]
    cbz w9, 22f
    str w9, [sp, #128]              // remaining deps
    ldr x10, [x23, #I_DEPS]
    str x10, [sp, #136]             // cur DEP*
20: ldr x10, [sp, #136]
    add x0, x19, #SC_SET
    ldp x1, x2, [x10, #D_TARGET]
    bl SYM(set_find)
    tbz x0, #63, 21f
    ldr x9, [x19, #(SC_SET + S_FROM_DB)]
    cbnz x9, 21f                    // `br` counts the rows of a database
    ldr x10, [sp, #136]
    ldp x0, x1, [x10, #D_TARGET]
    bl sc_is_external_exact
    cbz x0, 211f
21: add x27, x27, #1
211:
    ldr x10, [sp, #136]
    add x10, x10, #DEP_SIZE
    str x10, [sp, #136]
    ldr w9, [sp, #128]
    subs w9, w9, #1
    str w9, [sp, #128]
    b.ne 20b
22: str x27, [x28, #CD_DEP_CNT]

    // domain_count
    ldr x0, [x19, #SC_TALLIES]
    ldr x1, [x19, #SC_NTALLIES]
    add x2, x28, #CD_DOMAIN
    bl sc_tally_find
    str x0, [x28, #CD_DOM_CNT]

    // trimmed assignee
    mov x0, x23
    mov x1, #I_ASSIGNEE
    add x2, x28, #CD_ASSIGNEE
    bl SYM(issue_text)
    cbnz x0, .Lcmp_nm
    add x0, x28, #CD_ASSIGNEE
    bl SYM(text_trim)

    // age = age_minutes(&now, &effective_updated)
    mov x0, x23
    add x1, sp, #112
    bl sc_effective_updated
    cbnz x0, .Lcmp_nm
    add x0, x19, #SC_NOW_SEC
    add x1, sp, #112
    bl sc_age_minutes
    str x0, [x28, #CD_AGE]

    // is_stale = !unassigned && stale_min <= age
    ldr x9, [x28, #(CD_ASSIGNEE + 8)]
    cmp x9, #0
    cset w10, eq                    // w10 = unassigned (1 if len == 0)
    mov w11, #0                     // is_stale
    cbnz w10, 23f
    ldr x12, [x19, #SC_STALE_MIN]
    cmp x12, x0
    cset w11, ls
23: str w11, [x28, #CD_IS_STALE]

    // prio_c = (4 - min(prio, 4)) * 10
    ldr w12, [x23, #I_PRIORITY]
    mov w13, #4
    cmp w12, #4
    csel w12, w12, w13, lo
    sub w12, w13, w12
    mov x13, #10
    mul x12, x12, x13
    str x12, [x28, #CD_PRIO_C]

    // dep_c = min(dpt_cnt * 3, 30)
    ldr x13, [x28, #CD_DPT_CNT]
    cmp x13, #10
    b.hi 24f
    add x13, x13, x13, lsl #1
    b 25f
24: mov x13, #30
25: str x13, [x28, #CD_DEP_C]

    // stale_c = is_stale ? 4 : 0
    mov x14, #4
    cmp w11, #0
    csel x14, x14, xzr, ne
    str x14, [x28, #CD_STALE_C]

    // fair_code = unassigned ? 2 : (is_stale ? 1 : 0)
    // fair_offset = {2: 5, 1: 3, 0: 0}
    cbnz w10, 26f
    cbnz w11, 27f
    mov w15, #0
    mov x16, #0
    b 28f
26: mov w15, #2
    mov x16, #5
    b 28f
27: mov w15, #1
    mov x16, #3
28: str w15, [x28, #CD_FAIR_CODE]

    // dom_c = max(1, dom_cnt == 0 ? 6 : 6 / dom_cnt)
    ldr x1, [x28, #CD_DOM_CNT]
    mov x2, #6
    cbz x1, 29f
    udiv x2, x2, x1
    cmp x2, #1
    mov x3, #1
    csel x2, x2, x3, hi
29: str x2, [x28, #CD_DOM_C]

    // score_b = prio_c + dep_c + stale_c + fair_offset + dom_c
    add x3, x12, x13
    add x3, x3, x14
    add x3, x3, x16
    add x3, x3, x2
    str x3, [x28, #CD_SCORE_B]

    add x24, x24, #1
    b .Lcmp_score

.Lcmp_rank:
    // 8. Build picked = [0..nrdy-1] and sort by (score_b DESC, fallback ASC)
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    str x0, [x19, #SC_PICKED]
    mov x9, #0
30: cmp x9, x22
    b.hs 31f
    str w9, [x0, x9, lsl #2]
    add x9, x9, #1
    b 30b
31: mov x1, x0
    mov x0, x19
    mov x2, x22
    ADDR x3, sc_cmp_cand
    bl sc_sort_u32
    mov x0, #0
    b .Lcmp_ret

.Lcmp_empty:
    str xzr, [x19, #SC_NRDY]
    mov x0, #0
    b .Lcmp_ret
.Lcmp_nm:
    mov x0, #NOT_MINE
.Lcmp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// JSON emission
// ============================================================================

// sc_emit_ready_row(x0 = const ISSUE *it) -> 0 or NOT_MINE.
// Exact answer.rt::push_ready_row (16 fields in alphabetical order).
.p2align 2
sc_emit_ready_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = tmp STR
    // [sp, #64..79] = tmp DATE
    mov x19, x0

    SC_PUT sc_j_lbrace

    // before: acceptance_criteria
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 1f
    SC_PUT sc_ri_acc
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe
    SC_PUT sc_j_comma

1:  // before: prerequisites
    mov x0, x19
    mov x1, #I_PREREQUISITES
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 2f
    SC_PUT sc_ri_pre
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe
    SC_PUT sc_j_comma

2:  // before: assignee (raw untrimmed!)
    mov x0, x19
    mov x1, #I_ASSIGNEE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 3f
    SC_PUT sc_ri_asn
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe
    SC_PUT sc_j_comma

3:  // always: created_at
    SC_PUT sc_ri_cat_q
    mov x0, x19
    bl sc_out_date_created
    cbnz x0, 99f
    SC_PUT sc_j_quote

    // behind: created_by
    mov x0, x19
    mov x1, #I_CREATED_BY
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 4f
    SC_PUT sc_ri_cby
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

4:  // behind: description
    mov x0, x19
    mov x1, #I_DESCRIPTION
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 5f
    SC_PUT sc_ri_desc
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

5:  // behind: estimated_minutes
    ldr w9, [x19, #I_BITS]
    tbz w9, #3, 6f                  // IB_MINUTES = 8
    SC_PUT sc_ri_est
    ldr x0, [x19, #I_MINUTES]
    bl SYM(out_i64)

6:  // always: id
    SC_PUT sc_ri_id
    mov x0, x19
    mov x1, #I_ID
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

    // always: issue_type
    SC_PUT sc_ri_type
    mov x0, x19
    mov x1, #I_TYPE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

    // always: labels
    SC_PUT sc_ri_lbls
    ldr w20, [x19, #I_NLABELS]
    ldr x21, [x19, #I_LABELS]
    mov w22, #0
7:  cmp w22, w20
    b.hs 8f
    cbz w22, 71f
    SC_PUT sc_j_comma
71: uxtw x9, w22
    add x10, x21, x9, lsl #4
    ldp x0, x1, [x10]
    bl sc_out_quoted_safe
    add w22, w22, #1
    b 7b
8:  SC_PUT sc_j_rbrack

    // behind: notes
    mov x0, x19
    mov x1, #I_NOTES
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 9f
    SC_PUT sc_ri_notes
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

9:  // behind: owner
    mov x0, x19
    mov x1, #I_OWNER
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldr x9, [sp, #56]
    cbz x9, 10f
    SC_PUT sc_ri_owner
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

10: // always: priority
    SC_PUT sc_ri_prio
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)

    // always: status
    SC_PUT sc_ri_status
    mov x0, x19
    mov x1, #I_STATUS
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

    // always: title
    SC_PUT sc_ri_title
    mov x0, x19
    mov x1, #I_TITLE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldp x0, x1, [sp, #48]
    bl sc_out_quoted_safe

    // always: updated_at (S2.6.4 max(updated, created))
    SC_PUT sc_ri_uat_q
    mov x0, x19
    add x1, sp, #64
    bl sc_effective_updated
    cbnz x0, 99f
    add x0, sp, #64
    bl SYM(out_date)
    SC_PUT sc_j_quote
    SC_PUT sc_j_rbrace

    mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sc_emit_rationale(x0 = const ISSUE *it, x1 = const SCAND *c) -> 0 or NOT_MINE.
// Emits the 4 JSON-quoted strings inside "rationale":[...].
// Uses out_taken on g_ctx's out buffer as a temporary string builder, then out_quoted.
.p2align 2
sc_emit_rationale:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = tmp STR
    // [sp, #64..79] = built STR
    mov x19, x0                     // it
    mov x20, x1                     // c
    ADDR x21, SYM(g_ctx)

    // r1: "<id> keeps fallback order <fallback> but scores <score> after evidence weighting"
    ldr x22, [x21, #CTX_OUT_LEN]
    mov x0, x19
    mov x1, #I_ID
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    SC_PUT sc_r1_mid1
    ldr x0, [x20, #CD_FALLBACK]
    bl SYM(out_u64)
    SC_PUT sc_r1_mid2
    ldr x0, [x20, #CD_SCORE_B]
    bl sc_out_score
    SC_PUT sc_r1_tail
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl sc_out_quoted_safe

    SC_PUT sc_j_comma

    // r2: "priority P<prio> contributes <prio_c>; <dpt_cnt> dependent issue(s) contribute <dep_c>"
    ldr x22, [x21, #CTX_OUT_LEN]
    SC_PUT sc_r2_pre
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    SC_PUT sc_r2_mid1
    ldr x0, [x20, #CD_PRIO_C]
    bl SYM(out_u64)
    SC_PUT sc_r2_mid2
    ldr x0, [x20, #CD_DPT_CNT]
    bl SYM(out_u64)
    SC_PUT sc_r2_tail
    ldr x0, [x20, #CD_DEP_C]
    bl SYM(out_u64)
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl sc_out_quoted_safe

    SC_PUT sc_j_comma

    // r3: "domain <domain> has <domain_count> ready candidate(s), title: <clean(title)>"
    mov x0, x19
    mov x1, #I_TITLE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 99f
    add x0, sp, #48
    bl SYM(text_clean)

    ldr x22, [x21, #CTX_OUT_LEN]
    SC_PUT sc_r3_pre
    ldp x0, x1, [x20, #CD_DOMAIN]
    bl SYM(out_bytes)
    SC_PUT sc_r3_mid
    ldr x0, [x20, #CD_DOM_CNT]
    bl SYM(out_u64)
    SC_PUT sc_r3_tail
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    mov x0, x22
    add x1, sp, #64
    bl SYM(out_taken)
    ldp x0, x1, [sp, #64]
    bl sc_out_quoted_safe

    SC_PUT sc_j_comma

    // r4: static coordination rationale (already JSON-quoted)
    ldr x9, [x20, #(CD_ASSIGNEE + 8)]
    cbz x9, 1f
    ldr w10, [x20, #CD_IS_STALE]
    cbnz w10, 2f
    SC_PUT sc_r4_fresh
    b 3f
1:  SC_PUT sc_r4_unassigned
    b 3f
2:  SC_PUT sc_r4_stale
3:  mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sc_emit_json(x0 = SSTATE *, x1 = returned_count) -> 0 or NOT_MINE.
.p2align 2
sc_emit_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                     // SSTATE*
    mov x20, x1                     // returned_count

    SC_PUT sc_j_head
    add x0, x19, #SC_NOW_SEC
    bl SYM(out_date)
    SC_PUT sc_j_cand_cnt
    ldr x0, [x19, #SC_NRDY]
    bl SYM(out_u64)
    SC_PUT sc_j_ret_cnt
    mov x0, x20
    bl SYM(out_u64)
    SC_PUT sc_j_cand_lim
    ldr x0, [x19, #SC_CAND_LIMIT]
    cbnz x0, 1f
    SC_PUT sc_j_null
    b 2f
1:  bl SYM(out_u64)
2:  SC_PUT sc_j_fb_recs

    mov x21, #0                     // k = 0..returned_count-1
.Lej_loop:
    cmp x21, x20
    b.hs .Lej_end
    cbz x21, 3f
    SC_PUT sc_j_comma
3:  ldr x9, [x19, #SC_PICKED]
    ldr w10, [x9, x21, lsl #2]      // cand idx
    ldr x11, [x19, #SC_CANDS]
    uxtw x10, w10
    lsl x10, x10, #7
    add x22, x11, x10               // x22 = SCAND*
    ldr x9, [x22, #CD_AT]
    ldr x10, [x19, #(SC_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // x23 = ISSUE*

    SC_PUT sc_j_rec_rank
    add x0, x21, #1
    bl SYM(out_u64)
    SC_PUT sc_j_rec_fb
    ldr x0, [x22, #CD_FALLBACK]
    bl SYM(out_u64)
    SC_PUT sc_j_rec_score
    ldr x0, [x22, #CD_SCORE_B]
    bl sc_out_score
    SC_PUT sc_j_rec_issue
    mov x0, x23
    bl sc_emit_ready_row
    cbnz x0, .Lej_nm

    // evidence.priority & evidence.dependency_impact
    SC_PUT sc_j_rec_ev
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)
    SC_PUT sc_j_contrib
    ldr x0, [x22, #CD_PRIO_C]
    bl SYM(out_u64)
    SC_PUT sc_j_dep_imp
    ldr x0, [x22, #CD_DEP_CNT]
    bl SYM(out_u64)
    SC_PUT sc_j_dpt_cnt
    ldr x0, [x22, #CD_DPT_CNT]
    bl SYM(out_u64)
    SC_PUT sc_j_contrib
    ldr x0, [x22, #CD_DEP_C]
    bl SYM(out_u64)

    // evidence.stale_claim
    SC_PUT sc_j_stale_h
    ldp x0, x1, [x22, #CD_ASSIGNEE]
    cbnz x1, 10f
    SC_PUT sc_j_null
    b 11f
10: bl sc_out_quoted_safe
11: SC_PUT sc_j_owner_age
    ldr x0, [x22, #CD_AGE]
    bl SYM(out_u64)
    SC_PUT sc_j_stale_thr
    ldr x0, [x19, #SC_STALE_MIN]
    bl SYM(out_u64)
    SC_PUT sc_j_aband_thr
    ldr x0, [x19, #SC_ABAND_MIN]
    bl SYM(out_u64)
    SC_PUT sc_j_class_pre
    ldr x9, [x22, #(CD_ASSIGNEE + 8)]
    cbz x9, 12f
    ldr w10, [x22, #CD_IS_STALE]
    cbnz w10, 13f
    SC_PUT sc_j_fresh
    b 14f
12: SC_PUT sc_j_unassigned
    b 14f
13: SC_PUT sc_j_no_snap
14: SC_PUT sc_j_act_pre
    ldr w10, [x22, #CD_IS_STALE]
    cbnz w10, 15f
    SC_PUT sc_j_observe
    b 16f
15: SC_PUT sc_j_inspect
16: SC_PUT sc_j_res_stale
    ldr w10, [x22, #CD_IS_STALE]
    cbnz w10, 17f
    SC_PUT sc_j_false
    b 18f
17: SC_PUT sc_j_true
18: SC_PUT sc_j_contrib
    ldr x0, [x22, #CD_STALE_C]
    bl SYM(out_u64)
    ldr w10, [x22, #CD_IS_STALE]
    cbz w10, 19f
    SC_PUT sc_j_stale_hint

19: // evidence.fairness
    SC_PUT sc_j_fair_pre
    ldr x9, [x22, #(CD_ASSIGNEE + 8)]
    cbnz x9, 20f
    SC_PUT sc_j_true
    b 21f
20: SC_PUT sc_j_false
21: ldr w9, [x22, #CD_FAIR_CODE]
    cmp w9, #2
    b.eq 22f
    cmp w9, #1
    b.eq 23f
    SC_PUT sc_j_fair_m2
    b 24f
22: SC_PUT sc_j_fair_3
    b 24f
23: SC_PUT sc_j_fair_1

24: // evidence.domain_contention
    SC_PUT sc_j_dom_pre
    ldp x0, x1, [x22, #CD_DOMAIN]
    bl sc_out_quoted_safe
    SC_PUT sc_j_dom_lbls
    ldr w24, [x23, #I_NLABELS]
    ldr x25, [x23, #I_LABELS]
    mov w26, #0
25: cmp w26, w24
    b.hs 26f
    cbz w26, 251f
    SC_PUT sc_j_comma
251:
    uxtw x9, w26
    add x10, x25, x9, lsl #4
    ldp x0, x1, [x10]
    bl sc_out_quoted_safe
    add w26, w26, #1
    b 25b
26: SC_PUT sc_j_dom_cnt
    ldr x0, [x22, #CD_DOM_CNT]
    bl SYM(out_u64)
    SC_PUT sc_j_contrib
    ldr x0, [x22, #CD_DOM_C]
    bl SYM(out_u64)

    // rationale
    SC_PUT sc_j_rat_pre
    mov x0, x23
    mov x1, x22
    bl sc_emit_rationale
    cbnz x0, .Lej_nm
    SC_PUT sc_j_rec_end

    add x21, x21, #1
    b .Lej_loop

.Lej_end:
    SC_PUT sc_j_tail
    mov x0, #0
    b .Lej_ret
.Lej_nm:
    mov x0, #NOT_MINE
.Lej_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Text emission
// ============================================================================

// sc_emit_text(x0 = SSTATE *, x1 = returned_count) -> 0 or NOT_MINE.
.p2align 2
sc_emit_text:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = tmp STR

    mov x19, x0                     // SSTATE*
    mov x20, x1                     // returned_count

    SC_PUT sc_t_hdr1
    mov x0, x20
    bl SYM(out_u64)
    SC_PUT sc_t_hdr2
    ldr x0, [x19, #SC_NRDY]
    bl SYM(out_u64)
    SC_PUT sc_t_hdr3

    mov x21, #0
.Let_loop:
    cmp x21, x20
    b.hs .Let_ok
    ldr x9, [x19, #SC_PICKED]
    ldr w10, [x9, x21, lsl #2]
    ldr x11, [x19, #SC_CANDS]
    uxtw x10, w10
    lsl x10, x10, #7
    add x22, x11, x10               // SCAND*
    ldr x9, [x22, #CD_AT]
    ldr x10, [x19, #(SC_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x23, x9, x11, x10          // ISSUE*

    // Line 1: "<rank>. score <score> [P<prio>] <id>: <clean(title)>\n"
    add x0, x21, #1
    bl SYM(out_u64)
    SC_PUT sc_t_dot_score
    ldr x0, [x22, #CD_SCORE_B]
    bl sc_out_score
    SC_PUT sc_t_bp
    ldr w0, [x23, #I_PRIORITY]
    bl SYM(out_u64)
    SC_PUT sc_t_rb_sp
    mov x0, x23
    mov x1, #I_ID
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .Let_nm
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    SC_PUT sc_t_colon_sp
    mov x0, x23
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .Let_nm
    ldp x0, x1, [sp, #64]
    mov x2, #0
    bl SYM(out_clean)
    SC_PUT sc_t_nl

    // Line 2: "   priority +<p>, dependents +<d>, stale +<s>, fairness <+3|+1|-2>, domain +<dom>\n"
    SC_PUT sc_t_l2_prio
    ldr x0, [x22, #CD_PRIO_C]
    bl SYM(out_u64)
    SC_PUT sc_t_l2_dep
    ldr x0, [x22, #CD_DEP_C]
    bl SYM(out_u64)
    SC_PUT sc_t_l2_stale
    ldr x0, [x22, #CD_STALE_C]
    bl SYM(out_u64)
    ldr w9, [x22, #CD_FAIR_CODE]
    cmp w9, #2
    b.eq 1f
    cmp w9, #1
    b.eq 2f
    SC_PUT sc_t_l2_fair_m2
    b 3f
1:  SC_PUT sc_t_l2_fair_p3
    b 3f
2:  SC_PUT sc_t_l2_fair_p1
3:  ldr x0, [x22, #CD_DOM_C]
    bl SYM(out_u64)
    SC_PUT sc_t_nl

    add x21, x21, #1
    b .Let_loop

.Let_ok:
    mov x0, #0
    b .Let_ret
.Let_nm:
    mov x0, #NOT_MINE
.Let_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Entry point: int64_t cmd_scheduler(void)
// ============================================================================

// int64_t cmd_scheduler(void): handles `br scheduler` and `br schedule`.
// Returns br exit status (0..255) or NOT_MINE.
FN(cmd_scheduler)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..55] = tmp u64 (is_default / parse scratch)

    ADDR x20, SYM(g_ctx)
    ldr x22, [x20, #CTX_OUT_LEN]    // save orig out_len for clean rollback

    mov x0, #SC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // SSTATE*

    // Defaults: limit = 0, candidate_limit = 512, stale_claim_hours = 2
    mov x9, #512
    str x9, [x19, #SC_CAND_LIMIT]
    mov x9, #2
    str x9, [x19, #SC_STALE_HOURS]

    // 1. Parse CLI command line (sets CTX_FLAGS with all frames + format_flags)
    mov x0, #CMD_SCHEDULER
    add x1, x19, #SC_LINE
    bl SYM(line_command)
    cbnz x0, .Lcs_nm

    // Reject positional words and port-only --jsonl
    ldr w9, [x19, #(SC_LINE + L_NWORDS)]
    cbnz w9, .Lcs_nm
    add x0, x19, #SC_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcs_nm

    // --limit
    add x0, x19, #SC_LINE
    mov w1, #OPT_LIMIT
    bl SYM(line_value)
    cbz x0, 1f
    add x1, x19, #SC_LIMIT
    bl sc_parse_u64
    cbnz x0, .Lcs_nm

1:  // --candidate-limit
    add x0, x19, #SC_LINE
    mov w1, #OPT_CANDIDATE_LIMIT
    bl SYM(line_value)
    cbz x0, 2f
    add x1, x19, #SC_CAND_LIMIT
    bl sc_parse_u64
    cbnz x0, .Lcs_nm

2:  // --stale-claim-hours (signed i64; "-0" -> 0, negative -> neg_hours = 1)
    add x0, x19, #SC_LINE
    mov w1, #OPT_STALE_CLAIM_HOURS
    bl SYM(line_value)
    cbz x0, 3f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 21f
    add x0, x0, #1
    add x1, sp, #48
    bl sc_parse_u64
    cbnz x0, .Lcs_nm
    ldr x9, [sp, #48]
    cmp x9, #0
    cset w10, ne
    str w10, [x19, #SC_NEG_HOURS]
    str xzr, [x19, #SC_STALE_HOURS]
    b 3f
21: add x1, x19, #SC_STALE_HOURS
    bl sc_parse_u64
    cbnz x0, .Lcs_nm
    str wzr, [x19, #SC_NEG_HOURS]

3:  // 2. Discover tracker (setup_open emits NOT_INITIALIZED/CONFIG_ERROR via CTX_FAULT;
    //    if refused without CTX_FAULT because of non-empty policy.yaml, fall back to setup_open_base)
    add x0, x19, #SC_SETUP
    bl SYM(setup_open)
    cbz x0, 4f
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, .Lcs_nm
    add x0, x19, #SC_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lcs_nm

4:  // Capture output flags after setup (config/env may set F_NO_DB/F_JSON/F_QUIET)
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #SC_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #SC_IS_QUIET]

    // 3. Load issues (before policy_load / neg_hours, matching br storage open order)
    add x0, x19, #SC_SETUP
    add x1, x19, #SC_SET
    bl SYM(issue_all)
    cbz x0, 5f
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, .Lcs_nm
    add x0, x19, #SC_SETUP
    bl SYM(read_failed)
    b .Lcs_ret

5:  // 4. Load policy.yaml & validate workflow.status_groups.ready (S95)
    add x0, x19, #SC_SETUP
    add x1, x19, #SC_POL
    bl SYM(policy_load)
    cbnz x0, .Lcs_ret

    ldr x0, [x19, #SC_POL]
    add x1, x19, #SC_RDY_ST
    add x2, x19, #SC_RDY_CNT
    add x3, sp, #48
    bl SYM(policy_ready_statuses)
    cbnz x0, .Lcs_ret

    // 5. Clock validation & SQLite rounded second (S7.3/DISC-030)
    ldr x9, [x20, #CTX_NOW_SEC]
    tbnz x9, #63, .Lcs_nm
    movz x10, #SC_MAX_SEC_LO
    movk x10, #SC_MAX_SEC_MID, lsl #16
    movk x10, #SC_MAX_SEC_HI, lsl #32
    cmp x9, x10
    b.gt .Lcs_nm
    ldr x11, [x20, #CTX_NOW_NSEC]
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16      // 1000000000
    cmp x11, x12
    b.hs .Lcs_nm
    str x9, [x19, #SC_NOW_SEC]
    str w11, [x19, #SC_NOW_NS]
    str wzr, [x19, #SC_NOW_ZERO]

    add x0, x19, #SC_NOW_SEC
    add x1, x19, #SC_READY_NOW
    bl SYM(date_database_second)
    cbnz x0, .Lcs_nm

    // 6. Validate stale_claim_hours >= 0
    ldr w9, [x19, #SC_NEG_HOURS]
    cbz w9, 6f
    ADDR x0, sc_f_stale_hours
    ADDR x1, sc_m_neg_hours
    mov x2, #sc_m_neg_hours_len
    bl SYM(error_validation)
    b .Lcs_ret

6:  // 7. Compute ready candidates, domain contention, scores, and ranking
    mov x0, x19
    bl sc_compute
    tbnz x0, #63, .Lcs_nm
    cbz x0, 65f
    and x0, x0, #(PARTS_DONE - 1)   // it has run again, with what the other projects say
    b .Lcs_ret
65:

    // returned_count = (limit != 0 && limit < nrdy) ? limit : nrdy
    ldr x21, [x19, #SC_NRDY]
    ldr x9, [x19, #SC_LIMIT]
    cbz x9, 7f
    cmp x9, x21
    csel x21, x9, x21, lo

7:  // 8. Emit output (JSON/TOON via toon_finish, or plain text unless quiet)
    ldr w9, [x19, #SC_IS_JSON]
    cbz w9, 8f
    mov x0, x19
    mov x1, x21
    bl sc_emit_json
    cbnz x0, .Lcs_nm
    mov x0, #0
    b .Lcs_ret

8:  ldr w9, [x19, #SC_IS_QUIET]
    cbnz w9, 85f
    mov x0, x19
    mov x1, x21
    bl sc_emit_text
    cbnz x0, .Lcs_nm
85: mov x0, #0
    b .Lcs_ret

.Lcs_nm:
    str x22, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcs_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_scheduler)

NOTE_STACK
