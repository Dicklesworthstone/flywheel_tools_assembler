// cmd_gate.S (arm64): `br gate report` (SPEC.md S25, S42.3, S95; lane 6, fta-fyk.5.6).
// Records scoped gate verdicts into `gate_result_history` and mirrors them into `gate_results`
// via write_run (write.S), policy.S, ids.S, uni.S, dates.S, btree.S, db.S, and errors.S.
// `br gate list` lives in another session's code; cmd_gate returns NOT_MINE for CMD_GATE_LIST until wired.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "line.h"

// CHANGE struct offsets (matching api.h & write.S)
#define CH_PAGER        0
#define CH_DB           8
#define CH_SETUP        16
#define CH_ACTOR        24
#define CH_NOW          40
#define CH_SIZE         64

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0
#define WC_CHANGE       8
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88
#define WC_NCHANGED     96
#define WC_TOUCHED      104
#define WC_NO_FLUSH     120

// ID_RES offsets (matching ids.S)
#define IDR_ID          0
#define IDR_INDEX       16
#define IDR_MATCHES     24
#define IDR_NMATCHES    32
#define IDR_FLAGS       40
#define IDR_SIZE        48

// Policy struct offsets (matching api.h & policy.S)
#define PGS_NAME        0
#define PGS_IS_MIN_REV  16
#define PGS_MIN_REV     24
#define PGS_SIZE        32

#define PGT_FROM        0
#define PGT_TO          16
#define PGT_SPECS       32
#define PGT_NSPECS      40
#define PGT_SIZE        48

#define PMC_ID          0
#define PMC_FROM        16
#define PMC_TO          32
#define PMC_LABELS      144
#define PMC_NLABELS     152
#define PMC_PRIO        160
#define PMC_SIZE        192

// Gate table/index rootpages collected from sqlite_master (24 bytes)
#define RT_GR           0       // gate_results
#define RT_IDX_GR_PK    4       // sqlite_autoindex_gate_results_1
#define RT_IDX_GR_ISS   8       // idx_gate_results_issue
#define RT_GHIST        12      // gate_result_history
#define RT_IDX_GH_ISS   16      // idx_gate_result_history_issue
#define RT_IDX_GH_SCOPE 20      // idx_gate_result_history_scope
#define RT_SIZE         32

// GR_CTX: command state allocated in arena (zeroed)
#define GR_RAW_ID       0       // STR (16)
#define GR_RAW_GATE     16      // STR (16)
#define GR_RAW_PROV     32      // STR (16)
#define GR_RAW_TO       48      // STR (16)
#define GR_RAW_NOTE     64      // STR (16)
#define GR_GATE         80      // STR (16) trimmed
#define GR_PROV         96      // STR (16) trimmed
#define GR_NOTE         112     // STR (16) trimmed (or {0,0})
#define GR_ISSUE_ID     128     // STR (16) canonical
#define GR_FROM_LOW     144     // STR (16) lowercased
#define GR_TO_LOW       160     // STR (16) lowercased
#define GR_NEXT_ID      176     // u64
#define GR_REV          184     // u64
#define GR_PASSED       192     // u32 (0 or 1)
#define GR_HAS_TO       196     // u32 (0 or 1)
#define GR_HAS_NOTE     200     // u32 (0 or 1)
#define GR_IS_JSON      204     // u32
#define GR_IS_QUIET     208     // u32
#define GR_TTY_COLOR    212     // u32
#define GR_LINE         224     // LINE (32)
#define GR_SETUP        256     // SETUP (128)
#define GR_SIZE         384

// Candidate target pair for BTreeMap-ordered ambiguity reporting (32 bytes)
#define TG_LOW          0       // STR
#define TG_ORIG         16      // STR
#define TG_SIZE         32

RODATA
gr_env_rust_log: .asciz "RUST_LOG="
gr_env_no_color: .asciz "NO_COLOR="
gr_env_term:     .asciz "TERM="

gr_f_gate:       .asciz "gate"
gr_f_provider:   .asciz "provider"
gr_f_to:         .asciz "to"

gr_s_pass:       .ascii "pass"
gr_s_fail:       .ascii "fail"
gr_s_dumb:       .ascii "dumb"
gr_s_unknown:    .ascii "unknown"
gr_s_open:       .ascii "open"
gr_s_st_chg:     .ascii "status_changed"
gr_s_ghist:      .ascii "gate_result_history"
gr_s_gr:         .ascii "gate_results"
gr_s_idx_gr_pk:  .ascii "sqlite_autoindex_gate_results_1"
gr_s_idx_gr_iss: .ascii "idx_gate_results_issue"
gr_s_idx_gh_iss: .ascii "idx_gate_result_history_issue"
gr_s_idx_gh_sc:  .ascii "idx_gate_result_history_scope"

TEXT_LIT gr_err_gate_empty, "--gate must not be empty"
TEXT_LIT gr_err_prov_empty, "--provider must not be empty"
TEXT_LIT gr_err_to_empty,   "--to must not be empty"

TEXT_LIT gr_e_notreq_1, "workflow does not require gate '"
TEXT_LIT gr_e_notreq_2, "' for transition '"
TEXT_LIT gr_e_arrow,    " -> "
TEXT_LIT gr_e_quote,    "'"

TEXT_LIT gr_e_none_1,   "no configured transition from '"
TEXT_LIT gr_e_none_2,   "' requires gate '"
TEXT_LIT gr_e_none_3,   "'; add a workflow.gates rule or pass a gate name required by the current workflow"

TEXT_LIT gr_e_amb_1,    "gate '"
TEXT_LIT gr_e_amb_2,    "' is required by multiple transitions from '"
TEXT_LIT gr_e_amb_3,    "' ("
TEXT_LIT gr_e_amb_4,    "); pass --to <status> to select the intended target"
TEXT_LIT gr_e_comma,    ", "

TEXT_LIT gr_j_id,       "{\"id\":"
TEXT_LIT gr_j_iid,      ",\"issue_id\":"
TEXT_LIT gr_j_from,     ",\"from_status\":"
TEXT_LIT gr_j_to,       ",\"to_status\":"
TEXT_LIT gr_j_rev,      ",\"status_revision\":"
TEXT_LIT gr_j_gate,     ",\"gate\":"
TEXT_LIT gr_j_prov,     ",\"provider\":"
TEXT_LIT gr_j_passed,   ",\"passed\":"
TEXT_LIT gr_j_true,     "true"
TEXT_LIT gr_j_false,    "false"
TEXT_LIT gr_j_note,     ",\"note\":"
TEXT_LIT gr_j_end,      "}\n"

TEXT_LIT gr_t_ok_plain, "\xe2\x9c\x93 Recorded gate '"
TEXT_LIT gr_t_ok_color, "\x1b[1;32m\xe2\x9c\x93\x1b[0m Recorded gate '"
TEXT_LIT gr_t_eq_pass,  "' = pass (provider "
TEXT_LIT gr_t_eq_fail,  "' = fail (provider "
TEXT_LIT gr_t_for,      ") for "
TEXT_LIT gr_t_lbr,      " ["
TEXT_LIT gr_t_rev,      ", revision "
TEXT_LIT gr_t_rbr,      "]\n"

TEXT

// ============================================================================
// Local helpers
// ============================================================================

// gr_c_len(x0 = const char *) -> x0 = length. Clobbers x1, w2.
.p2align 2
gr_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// gr_eq_ascii_ci(x0 = p, x1 = n, x2 = lower_lit, x3 = lit_n) -> 1 if ASCII ci equal, else 0. Leaf.
.p2align 2
gr_eq_ascii_ci:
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
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// gr_copy_bytes(x0 = dst, x1 = src, x2 = n) -> x0 = dst + n. Leaf.
.p2align 2
gr_copy_bytes:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  add x0, x0, x2
    ret

// gr_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading/trailing Unicode White_Space via white/skip_white.
.p2align 2
gr_trim_utf8:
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

// gr_str_eq_lit(x0 = const STR *s, x1 = lit_p, x2 = lit_n) -> 1 if exact byte equal, else 0.
.p2align 2
gr_str_eq_lit:
    ldp x3, x4, [x0]
    cmp x4, x2
    b.ne 9f
    mov x0, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// gr_str_eq(x0 = const STR *a, x1 = const STR *b) -> 1 if exact byte equal, else 0.
.p2align 2
gr_str_eq:
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x3, x5
    b.ne 9f
    mov x0, x2
    mov x1, x4
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// gr_specs_has_gate(x0 = const POLICY_GATE_SPEC *specs, x1 = nspecs, x2 = const STR *gate_low) -> 1 if any spec matches, else 0.
.p2align 2
gr_specs_has_gate:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR spec_low
    mov x19, x0                     // specs
    mov x20, x1                     // nspecs
    mov x21, x2                     // gate_low STR*
    mov x22, #0
1:  cmp x22, x20
    b.hs 8f
    lsl x9, x22, #5                 // * PGS_SIZE (32)
    add x0, x19, x9                 // &specs[i].PGS_NAME (offset 0)
    add x1, sp, #48
    bl SYM(text_lower)
    add x0, sp, #48
    mov x1, x21
    bl gr_str_eq
    cbnz x0, 7f
    add x22, x22, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// gr_dv_set_null(x0 = DB_VAL *)
.p2align 2
gr_dv_set_null:
    mov x9, #DB_VAL_NULL
    str x9, [x0, #DV_TYPE]
    stp xzr, xzr, [x0, #DV_PTR]
    ret

// gr_dv_set_int(x0 = DB_VAL *, x1 = int64_t val)
.p2align 2
gr_dv_set_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #DV_LEN]
    ret

// gr_dv_set_text(x0 = DB_VAL *, x1 = p, x2 = n)
.p2align 2
gr_dv_set_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// ============================================================================
// SQLite table walk callbacks
// ============================================================================

// gr_master_cb(x0 = const DB_ROW *row, x1 = roots[RT_SIZE]) -> 0 or NOT_MINE.
// Extracts rootpages for gate_results, gate_result_history, and their 4 indexes from sqlite_master.
.p2align 2
gr_master_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..151]  = DB_VAL vals[5] (120B)
    // [sp, #160..167] = ncols
    mov x19, x1                     // roots*
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #4
    b.lo 8f
    // col 1 = name (TEXT), col 3 = rootpage (INT > 0)
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    cmp x20, #2
    b.lo 8f

    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_gr
    mov x2, #12
    bl gr_str_eq_lit
    cbz x0, 1f
    str w20, [x19, #RT_GR]
    b 8f
1:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_idx_gr_pk
    mov x2, #31
    bl gr_str_eq_lit
    cbz x0, 2f
    str w20, [x19, #RT_IDX_GR_PK]
    b 8f
2:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_idx_gr_iss
    mov x2, #22
    bl gr_str_eq_lit
    cbz x0, 3f
    str w20, [x19, #RT_IDX_GR_ISS]
    b 8f
3:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_ghist
    mov x2, #19
    bl gr_str_eq_lit
    cbz x0, 4f
    str w20, [x19, #RT_GHIST]
    b 8f
4:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_idx_gh_iss
    mov x2, #29
    bl gr_str_eq_lit
    cbz x0, 5f
    str w20, [x19, #RT_IDX_GH_ISS]
    b 8f
5:  add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_idx_gh_sc
    mov x2, #29
    bl gr_str_eq_lit
    cbz x0, 8f
    str w20, [x19, #RT_IDX_GH_SCOPE]

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// gr_rev_cb(x0 = const DB_ROW *row, x1 = rev_ctx { STR issue_id (0..15); uint64_t rev (16) }) -> 0 or NOT_MINE.
// Computes max events.id where issue_id == target and event_type == "status_changed".
.p2align 2
gr_rev_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..103]  = DB_VAL vals[3] (72B)
    // [sp, #112..119] = ncols
    mov x19, x0                     // row
    mov x20, x1                     // rev_ctx
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #112
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #112]
    cmp x9, #3
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    mov x1, x20
    bl gr_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    ADDR x1, gr_s_st_chg
    mov x2, #14
    bl gr_str_eq_lit
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    tbnz x9, #63, 8f
    ldr x10, [x20, #16]
    cmp x9, x10
    b.ls 8f
    str x9, [x20, #16]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// gr_seq_cb(x0 = const DB_ROW *row, x1 = seq_ctx { STR name (0..15); int64_t rowid (16); int64_t seq (24) }) -> 0 or NOT_MINE.
.p2align 2
gr_seq_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL vals[2] (48B), [sp, #80] = ncols
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    mov x1, x20
    bl gr_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #16]
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_INT)]
    str x9, [x20, #24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// gr_find_legacy_cb(x0 = const DB_ROW *row, x1 = find_ctx { STR issue_id(0); STR gate(16); STR prov(32); int64_t old_rowid(48) })
.p2align 2
gr_find_legacy_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..103] = DB_VAL vals[3] (72B), [sp, #112] = ncols
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #112
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #112]
    cmp x9, #3
    b.lo 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + 0 * DV_SIZE + DV_PTR)
    mov x1, x20
    bl gr_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 1 * DV_SIZE + DV_PTR)
    add x1, x20, #16
    bl gr_str_eq
    cbz x0, 8f
    add x0, sp, #(32 + 2 * DV_SIZE + DV_PTR)
    add x1, x20, #32
    bl gr_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #48]
    mov x0, #1                      // stop early
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// Validation error formatters
// ============================================================================

// gr_err_not_required(x0 = const STR *gate, x1 = const STR *from_s, x2 = const STR *to_s) -> exit status 4
.p2align 2
gr_err_not_required:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // gate
    mov x20, x1                     // from_s
    mov x21, x2                     // to_s
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]
    ldr x11, [x21, #8]
    add x22, x9, x10
    add x22, x22, x11
    add x22, x22, #(gr_e_notreq_1_len + gr_e_notreq_2_len + gr_e_arrow_len + gr_e_quote_len)
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, gr_e_notreq_1
    mov x2, #gr_e_notreq_1_len
    bl gr_copy_bytes
    ldp x1, x2, [x19]
    bl gr_copy_bytes
    ADDR x1, gr_e_notreq_2
    mov x2, #gr_e_notreq_2_len
    bl gr_copy_bytes
    ldp x1, x2, [x20]
    bl gr_copy_bytes
    ADDR x1, gr_e_arrow
    mov x2, #gr_e_arrow_len
    bl gr_copy_bytes
    ldp x1, x2, [x21]
    bl gr_copy_bytes
    ADDR x1, gr_e_quote
    mov x2, #gr_e_quote_len
    bl gr_copy_bytes
    sub x2, x0, x22
    ADDR x0, gr_f_to
    mov x1, x22
    bl SYM(error_validation)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gr_err_no_trans(x0 = const STR *from_s, x1 = const STR *gate) -> exit status 4
.p2align 2
gr_err_no_trans:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // from_s
    mov x20, x1                     // gate
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]
    add x0, x9, x10
    add x0, x0, #(gr_e_none_1_len + gr_e_none_2_len + gr_e_none_3_len + 1)
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x1, gr_e_none_1
    mov x2, #gr_e_none_1_len
    bl gr_copy_bytes
    ldp x1, x2, [x19]
    bl gr_copy_bytes
    ADDR x1, gr_e_none_2
    mov x2, #gr_e_none_2_len
    bl gr_copy_bytes
    ldp x1, x2, [x20]
    bl gr_copy_bytes
    ADDR x1, gr_e_none_3
    mov x2, #gr_e_none_3_len
    bl gr_copy_bytes
    sub x2, x0, x21
    ADDR x0, gr_f_to
    mov x1, x21
    bl SYM(error_validation)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_err_ambig_to(x0 = const STR *gate, x1 = const STR *from_s, x2 = TG *arr [sorted], x3 = count) -> exit status 4
.p2align 2
gr_err_ambig_to:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // gate
    mov x20, x1                     // from_s
    mov x21, x2                     // arr
    mov x22, x3                     // count
    // Compute total length
    ldr x9, [x19, #8]
    ldr x10, [x20, #8]
    add x23, x9, x10
    add x23, x23, #(gr_e_amb_1_len + gr_e_amb_2_len + gr_e_amb_3_len + gr_e_amb_4_len + 1)
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    lsl x10, x9, #5                 // * TG_SIZE (32)
    add x11, x21, x10
    ldr x12, [x11, #(TG_ORIG + 8)]
    add x23, x23, x12
    add x23, x23, #2                // ", "
    add x9, x9, #1
    b 1b
2:  mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    ADDR x1, gr_e_amb_1
    mov x2, #gr_e_amb_1_len
    bl gr_copy_bytes
    ldp x1, x2, [x19]
    bl gr_copy_bytes
    ADDR x1, gr_e_amb_2
    mov x2, #gr_e_amb_2_len
    bl gr_copy_bytes
    ldp x1, x2, [x20]
    bl gr_copy_bytes
    ADDR x1, gr_e_amb_3
    mov x2, #gr_e_amb_3_len
    bl gr_copy_bytes
    mov x23, #0
3:  cmp x23, x22
    b.hs 4f
    cbz x23, 35f
    ADDR x1, gr_e_comma
    mov x2, #gr_e_comma_len
    bl gr_copy_bytes
35: lsl x9, x23, #5
    add x10, x21, x9
    ldp x1, x2, [x10, #TG_ORIG]
    bl gr_copy_bytes
    add x23, x23, #1
    b 3b
4:  ADDR x1, gr_e_amb_4
    mov x2, #gr_e_amb_4_len
    bl gr_copy_bytes
    sub x2, x0, x24
    ADDR x0, gr_f_to
    mov x1, x24
    bl SYM(error_validation)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Write callback under locks: gr_apply(WRITE_CTX *wc, GR_CTX *ctx)
// ============================================================================
// Frame layout (896 bytes):
//   [sp, #0..95]     saved x29, x30, x19..x28
//   [sp, #96..103]   POLICY *pol
//   [sp, #104..111]  POLICY_GATE_SPEC *specs / POLICY_GATE_TRANS *trans
//   [sp, #112..127]  STR from_s
//   [sp, #128..143]  STR to_raw
//   [sp, #144..159]  STR gate_low
//   [sp, #160..175]  STR tmp_low
//   [sp, #176..191]  STR now_sql
//   [sp, #192..207]  DATE rounded_date
//   [sp, #208..215]  int64_t next_id / scratch
//   [sp, #216..223]  int64_t new_gr_rowid
//   [sp, #224..255]  roots[RT_SIZE = 32]
//   [sp, #256..303]  ID_RES idr (48B)
//   [sp, #304..351]  rev_ctx (24B) / seq_ctx (32B) / rec STR (16B)
//   [sp, #352..415]  find_ctx (56B)
//   [sp, #416..607]  POLICY_MOVE_CTX pmc (192B)
//   [sp, #608..879]  DB_VAL vals[11] (264B -> pad to 272B)
//   [sp, #880..895]  STR rec_out (16B)
#define GRA_FRAME 896
.p2align 2
gr_own:                             // (x0 = SETUP *, x1 = ctx): what it has against the line alone (setup_words)
    mov x0, #1
    b gr_apply
.p2align 2
gr_apply:
    sub sp, sp, #GRA_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    str xzr, [sp, #96]
    cmp x19, #1                     // gr_own
    b.eq 05f
    bl SYM(setup_words_early)
    cbnz x0, 05f
    add x0, x20, #GR_SETUP          // the look for something to import has read the policy already
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .gra_ret
05:
    // 1. Validate --gate and --provider non-empty after trim (S42.3)
    ldp x0, x1, [x20, #GR_RAW_GATE]
    add x2, x20, #GR_GATE
    bl gr_trim_utf8
    ldr x9, [x20, #(GR_GATE + 8)]
    cbnz x9, 1f
    ADDR x0, gr_f_gate
    ADDR x1, gr_err_gate_empty
    mov x2, #gr_err_gate_empty_len
    bl SYM(error_validation)
    b .gra_ret

1:  ldp x0, x1, [x20, #GR_RAW_PROV]
    add x2, x20, #GR_PROV
    bl gr_trim_utf8
    ldr x9, [x20, #(GR_PROV + 8)]
    cbnz x9, 2f
    ADDR x0, gr_f_provider
    ADDR x1, gr_err_prov_empty
    mov x2, #gr_err_prov_empty_len
    bl SYM(error_validation)
    b .gra_ret

2:  // 2. Load policy.yaml (validates and emits unknown-key warning once)
    mov x0, #0
    cmp x19, #1                     // gr_own, or 0: WRF_ARGS
    b.ls .gra_ret
    bl SYM(setup_words_early)
    cbz x0, 21f
    add x0, x20, #GR_SETUP
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .gra_ret
21:
    ldr x21, [sp, #96]              // pol (may be 0 if no policy.yaml)

    // 3. Resolve issue ID via id_resolve
    ldr x0, [x19, #WC_SET]
    add x1, x20, #(GR_SETUP + SU_PREFIX)
    ldp x2, x3, [x20, #GR_RAW_ID]
    add x4, sp, #256                // &idr
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .gra_not_mine
    cbz x0, 3f
    add x1, sp, #256
    bl SYM(id_emit_error)
    b .gra_ret

3:  // Locate matched ISSUE*
    ldr x9, [x19, #WC_SET]
    ldr x10, [x9, #S_ISSUES]
    ldr x11, [sp, #(256 + IDR_INDEX)]
    mov x12, #ISSUE_SIZE
    madd x22, x11, x12, x10         // ISSUE *iss

    mov x0, x22
    mov x1, #I_ID
    add x2, x20, #GR_ISSUE_ID
    bl SYM(issue_text)
    cbnz x0, .gra_not_mine

    mov x0, x22
    mov x1, #I_STATUS
    add x2, sp, #112                // from_s
    bl SYM(issue_text)
    cbnz x0, .gra_not_mine
    ldr x9, [sp, #120]
    cbnz x9, 4f
    ADDR x9, gr_s_open
    mov x10, #4
    stp x9, x10, [sp, #112]

4:  // Build POLICY_MOVE_CTX at [sp, #416..607]
    add x23, sp, #416
    mov x9, #0
41: add x10, x23, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #PMC_SIZE
    b.lo 41b
    ldp x9, x10, [sp, #112]         // from_s
    stp x9, x10, [x23, #PMC_FROM]
    ldr x9, [x22, #I_LABELS]
    ldr w10, [x22, #I_NLABELS]
    str x9, [x23, #PMC_LABELS]
    str x10, [x23, #PMC_NLABELS]
    ldr w9, [x22, #I_PRIORITY]
    str x9, [x23, #PMC_PRIO]

    // Lowercase gate once into [sp, #144..159]
    add x0, x20, #GR_GATE
    add x1, sp, #144
    bl SYM(text_lower)

    // 4. Resolve --to against policy workflow.gates
    ldr w9, [x20, #GR_HAS_TO]
    cbz w9, 10f

    // Case A: --to was explicitly supplied
    ldp x0, x1, [x20, #GR_RAW_TO]
    add x2, sp, #128                // to_raw (trimmed)
    bl gr_trim_utf8
    ldr x9, [sp, #136]
    cbnz x9, 5f
    ADDR x0, gr_f_to
    ADDR x1, gr_err_to_empty
    mov x2, #gr_err_to_empty_len
    bl SYM(error_validation)
    b .gra_ret
5:  ldp x9, x10, [sp, #128]
    stp x9, x10, [x23, #PMC_TO]
    str xzr, [sp, #104]
    mov x0, x21                     // pol
    mov x1, x23                     // &pmc
    add x2, sp, #104                // &specs
    bl SYM(policy_required_gates)
    mov x1, x0                      // nspecs
    ldr x0, [sp, #104]              // specs
    add x2, sp, #144                // &gate_low
    bl gr_specs_has_gate
    cbnz x0, 20f
    add x0, x20, #GR_GATE
    add x1, sp, #112
    add x2, sp, #128
    bl gr_err_not_required
    b .gra_ret

10: // Case B: --to omitted -> infer unique matching target from current status
    str xzr, [sp, #104]
    mov x0, x21                     // pol
    mov x1, x23                     // &pmc
    add x2, sp, #104                // &trans_arr
    bl SYM(policy_gate_rules_for_status)
    mov x24, x0                     // ntrans
    ldr x25, [sp, #104]             // trans_arr
    cbz x24, 15f
    lsl x0, x24, #5                 // up to ntrans * TG_SIZE (32B)
    bl SYM(arena_alloc)
    mov x26, x0                     // TG *targets
    mov x27, #0                     // ntargets
    mov x28, #0                     // i = 0..ntrans-1
11: cmp x28, x24
    b.hs 14f
    mov x9, #PGT_SIZE
    madd x10, x28, x9, x25          // &trans_arr[i]
    ldp x0, x1, [x10, #PGT_SPECS]
    add x2, sp, #144                // &gate_low
    bl gr_specs_has_gate
    cbz x0, 13f
    mov x9, #PGT_SIZE
    madd x10, x28, x9, x25
    add x0, x10, #PGT_TO
    add x1, sp, #160                // tmp_low
    bl SYM(text_lower)
    // Check if tmp_low already in targets[0..x27)
    mov x23, #0
12: cmp x23, x27
    b.hs 125f
    lsl x9, x23, #5
    add x0, x26, x9                 // &targets[j].TG_LOW
    add x1, sp, #160
    bl gr_str_eq
    cbnz x0, 13f                    // duplicate target
    add x23, x23, #1
    b 12b
125:
    mov x9, #PGT_SIZE
    madd x10, x28, x9, x25
    lsl x11, x27, #5
    add x11, x26, x11
    ldp x12, x13, [sp, #160]
    stp x12, x13, [x11, #TG_LOW]
    ldp x12, x13, [x10, #PGT_TO]
    stp x12, x13, [x11, #TG_ORIG]
    add x27, x27, #1
13: add x28, x28, #1
    b 11b

14: cbz x27, 15f
    cmp x27, #1
    b.ne 16f
    // Unique match!
    ldp x9, x10, [x26, #TG_ORIG]
    stp x9, x10, [sp, #128]
    b 20f

15: // 0 matching transitions
    add x0, sp, #112                // from_s
    add x1, x20, #GR_GATE
    bl gr_err_no_trans
    b .gra_ret

16: // >= 2 matching transitions: insertion-sort by TG_LOW (BTreeMap byte order)
    mov x24, #1                     // i = 1
161:
    cmp x24, x27
    b.hs 165f
    mov x25, x24                    // j = i
162:
    cbz x25, 164f
    sub x28, x25, #1
    lsl x9, x28, #5
    lsl x10, x25, #5
    add x0, x26, x9
    add x1, x26, x10
    bl SYM(k_compare)
    cmp x0, #0
    b.le 164f
    lsl x9, x28, #5
    lsl x10, x25, #5
    add x9, x26, x9
    add x10, x26, x10
    ldp q0, q1, [x9]
    ldp q2, q3, [x10]
    stp q2, q3, [x9]
    stp q0, q1, [x10]
    sub x25, x25, #1
    b 162b
164:
    add x24, x24, #1
    b 161b
165:
    add x0, x20, #GR_GATE
    add x1, sp, #112
    mov x2, x26
    mov x3, x27
    bl gr_err_ambig_to
    b .gra_ret

20: // 5. Lowercase from_s and to_raw; trim optional --note
    add x0, sp, #112
    add x1, x20, #GR_FROM_LOW
    bl SYM(text_lower)
    add x0, sp, #128
    add x1, x20, #GR_TO_LOW
    bl SYM(text_lower)
    stp xzr, xzr, [x20, #GR_NOTE]
    ldr w9, [x20, #GR_HAS_NOTE]
    cbz w9, 21f
    ldp x0, x1, [x20, #GR_RAW_NOTE]
    add x2, x20, #GR_NOTE
    bl gr_trim_utf8

21: // 6. In --no-db mode, br builds an ephemeral in-memory DB from issues.jsonl (rev=0, id=1)
    // and discards it on exit; no DB B-tree writes and no JSONL flush, only last-touched.
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 210f
    str xzr, [x20, #GR_REV]
    mov x9, #1
    str x9, [x20, #GR_NEXT_ID]
    str xzr, [x19, #WC_NCHANGED]
    add x0, x20, #GR_ISSUE_ID
    add x1, x19, #WC_TOUCHED
    bl SYM(text_lower)
    mov x0, #0
    b .gra_ret

210: // Locate the 6 gate B-tree rootpages from sqlite_master (page 1)
    ldr x21, [x19, #(WC_CHANGE + CH_DB)]     // DB *db
    ldr x22, [x19, #(WC_CHANGE + CH_PAGER)]  // PAGER *pager
    cbz x21, .gra_not_mine
    cbz x22, .gra_not_mine
    add x23, sp, #224               // roots[RT_SIZE]
    stp xzr, xzr, [x23]
    stp xzr, xzr, [x23, #16]
    mov x0, x21
    mov w1, #1
    ADDR x2, gr_master_cb
    mov x3, x23
    bl SYM(tree_walk)
    cbnz x0, .gra_not_mine
    // All 6 rootpages must be present
    ldr w9, [x23, #RT_GR]
    cbz w9, .gra_not_mine
    ldr w9, [x23, #RT_IDX_GR_PK]
    cbz w9, .gra_not_mine
    ldr w9, [x23, #RT_IDX_GR_ISS]
    cbz w9, .gra_not_mine
    ldr w9, [x23, #RT_GHIST]
    cbz w9, .gra_not_mine
    ldr w9, [x23, #RT_IDX_GH_ISS]
    cbz w9, .gra_not_mine
    ldr w9, [x23, #RT_IDX_GH_SCOPE]
    cbz w9, .gra_not_mine

    // 7. Compute status_revision = max events.id for (issue_id, "status_changed"), or 0
    ldp x9, x10, [x20, #GR_ISSUE_ID]
    stp x9, x10, [sp, #304]
    str xzr, [sp, #320]             // rev = 0
    ldr w1, [x21, #DB_ROOT_EVENTS]
    cbz w1, 22f
    mov x0, x21
    ADDR x2, gr_rev_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, .gra_not_mine
22: ldr x24, [sp, #320]             // status_rev
    str x24, [x20, #GR_REV]

    // 8. Format SQLite CURRENT_TIMESTAMP "YYYY-MM-DD HH:MM:SS" via date_database_second + write_date_str
    add x0, x19, #(WC_CHANGE + CH_NOW)
    add x1, sp, #192
    bl SYM(date_database_second)
    cbnz x0, .gra_not_mine
    str xzr, [sp, #200]             // ns = 0
    add x0, sp, #192
    add x1, sp, #176                // now_sql STR
    bl SYM(write_date_str)
    ldp x9, x10, [sp, #176]
    cmp x10, #20
    b.ne .gra_not_mine
    mov w11, #' '
    strb w11, [x9, #10]             // replace 'T' with ' '
    mov x10, #19                    // drop trailing 'Z'
    stp x9, x10, [sp, #176]

    // 9. Pre-read table_last & sqlite_sequence & existing legacy gate_results row BEFORE any pager write
    mov x0, x22
    ldr w1, [x23, #RT_GHIST]
    add x2, sp, #208
    bl SYM(table_last)
    cbnz x0, .gra_not_mine
    ldr x25, [sp, #208]             // last_hist

    ADDR x9, gr_s_ghist
    mov x10, #19
    stp x9, x10, [sp, #304]
    stp xzr, xzr, [sp, #320]        // seq_rowid = 0, seq_val = 0
    ldr w1, [x21, #DB_ROOT_SEQUENCE]
    cbz w1, .gra_not_mine
    mov x0, x21
    ADDR x2, gr_seq_cb
    add x3, sp, #304
    bl SYM(tree_walk)
    cbnz x0, .gra_not_mine
    ldr x9, [sp, #328]              // seq_val
    cmp x9, x25
    csel x25, x9, x25, gt
    tbnz x25, #63, .gra_not_mine
    mov x9, #0x7fffffffffffffff
    cmp x25, x9
    b.hs .gra_not_mine
    add x25, x25, #1                // next_id for gate_result_history
    str x25, [x20, #GR_NEXT_ID]

    // Determine new_gr_rowid BEFORE deleting any replaced row (matches SQLite INSERT OR REPLACE)
    mov x0, x22
    ldr w1, [x23, #RT_GR]
    add x2, sp, #216
    bl SYM(table_last)
    cbnz x0, .gra_not_mine
    ldr x26, [sp, #216]
    tbnz x26, #63, .gra_not_mine
    mov x9, #0x7fffffffffffffff
    cmp x26, x9
    b.hs .gra_not_mine
    add x26, x26, #1                // new_gr_rowid
    str x26, [sp, #216]

    // Search gate_results for existing (issue_id, gate, provider)
    add x27, sp, #352               // find_ctx
    ldp x9, x10, [x20, #GR_ISSUE_ID]
    stp x9, x10, [x27, #0]
    ldp x9, x10, [x20, #GR_GATE]
    stp x9, x10, [x27, #16]
    ldp x9, x10, [x20, #GR_PROV]
    stp x9, x10, [x27, #32]
    str xzr, [x27, #48]             // old_gr_rowid = 0
    mov x0, x21
    ldr w1, [x23, #RT_GR]
    ADDR x2, gr_find_legacy_cb
    mov x3, x27
    bl SYM(tree_walk)
    tbnz x0, #63, .gra_not_mine
    ldr x27, [sp, #(352 + 48)]      // old_gr_rowid (0 if absent)

    // ---- All pre-checks passed; apply DB mutations to pager ----
    add x28, sp, #608               // DB_VAL vals[11]

    // A. Update/insert sqlite_sequence for "gate_result_history"
    ldr x24, [sp, #320]             // seq_rowid
    cbnz x24, 30f
    mov x0, x22
    ldr w1, [x21, #DB_ROOT_SEQUENCE]
    add x2, sp, #208
    bl SYM(table_last)
    cbnz x0, .gra_not_mine
    ldr x24, [sp, #208]
    add x24, x24, #1
30: mov x0, x28
    ADDR x1, gr_s_ghist
    mov x2, #19
    bl gr_dv_set_text
    add x0, x28, #DV_SIZE
    mov x1, x25                     // next_id
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #2
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x21, #DB_ROOT_SEQUENCE]
    mov x2, x24
    add x3, sp, #880
    bl SYM(table_put)
    cbnz x0, .gra_not_mine

    // B. Insert into gate_result_history (11 cols: NULL, issue_id, from_low, to_low, rev, gate, prov, passed, note, actor, now_sql)
    mov x0, x28
    bl gr_dv_set_null
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #GR_FROM_LOW]
    bl gr_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [x20, #GR_TO_LOW]
    bl gr_dv_set_text
    add x0, x28, #(4 * DV_SIZE)
    ldr x1, [x20, #GR_REV]
    bl gr_dv_set_int
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x20, #GR_GATE]
    bl gr_dv_set_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [x20, #GR_PROV]
    bl gr_dv_set_text
    add x0, x28, #(7 * DV_SIZE)
    ldr w1, [x20, #GR_PASSED]
    bl gr_dv_set_int
    add x0, x28, #(8 * DV_SIZE)
    ldp x1, x2, [x20, #GR_NOTE]
    cbnz x2, 31f
    bl gr_dv_set_null
    b 32f
31: bl gr_dv_set_text
32: add x0, x28, #(9 * DV_SIZE)
    ldp x1, x2, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl gr_dv_set_text
    add x0, x28, #(10 * DV_SIZE)
    ldp x1, x2, [sp, #176]          // now_sql
    bl gr_dv_set_text

    mov x0, x28
    mov x1, #11
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_GHIST]
    mov x2, x25                     // next_id
    add x3, sp, #880
    bl SYM(table_put)
    cbnz x0, .gra_not_mine

    // C. Insert into idx_gate_result_history_issue: (issue_id, id, rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    mov x1, x25
    bl gr_dv_set_int
    add x0, x28, #(2 * DV_SIZE)
    mov x1, x25
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #3
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GH_ISS]
    add x2, sp, #880
    bl SYM(index_put)
    cbnz x0, .gra_not_mine

    // D. Insert into idx_gate_result_history_scope: (issue_id, from_status, to_status, status_revision, id, rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #GR_FROM_LOW]
    bl gr_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #GR_TO_LOW]
    bl gr_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldr x1, [x20, #GR_REV]
    bl gr_dv_set_int
    add x0, x28, #(4 * DV_SIZE)
    mov x1, x25
    bl gr_dv_set_int
    add x0, x28, #(5 * DV_SIZE)
    mov x1, x25
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #6
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GH_SCOPE]
    add x2, sp, #880
    bl SYM(index_put)
    cbnz x0, .gra_not_mine

    // E. Upsert into gate_results (drop old row + 2 index entries if present, insert new row at new_gr_rowid)
    cbz x27, 40f
    mov x0, x22
    ldr w1, [x23, #RT_GR]
    mov x2, x27
    bl SYM(table_drop)
    cbnz x0, .gra_not_mine

    // Drop old sqlite_autoindex_gate_results_1: (issue_id, gate, provider, old_gr_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #GR_GATE]
    bl gr_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #GR_PROV]
    bl gr_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    mov x1, x27
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #4
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GR_PK]
    add x2, sp, #880
    bl SYM(index_drop)
    cbnz x0, .gra_not_mine

    // Drop old idx_gate_results_issue: (issue_id, old_gr_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    mov x1, x27
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #2
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GR_ISS]
    add x2, sp, #880
    bl SYM(index_drop)
    cbnz x0, .gra_not_mine

40: // Insert new gate_results row (7 cols: issue_id, gate, provider, passed, note, recorded_by, recorded_at)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #GR_GATE]
    bl gr_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #GR_PROV]
    bl gr_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldr w1, [x20, #GR_PASSED]
    bl gr_dv_set_int
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x20, #GR_NOTE]
    cbnz x2, 41f
    bl gr_dv_set_null
    b 42f
41: bl gr_dv_set_text
42: add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl gr_dv_set_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [sp, #176]
    bl gr_dv_set_text

    mov x0, x28
    mov x1, #7
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_GR]
    mov x2, x26                     // new_gr_rowid
    add x3, sp, #880
    bl SYM(table_put)
    cbnz x0, .gra_not_mine

    // Insert new sqlite_autoindex_gate_results_1: (issue_id, gate, provider, new_gr_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x20, #GR_GATE]
    bl gr_dv_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #GR_PROV]
    bl gr_dv_set_text
    add x0, x28, #(3 * DV_SIZE)
    mov x1, x26
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #4
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GR_PK]
    add x2, sp, #880
    bl SYM(index_put)
    cbnz x0, .gra_not_mine

    // Insert new idx_gate_results_issue: (issue_id, new_gr_rowid)
    mov x0, x28
    ldp x1, x2, [x20, #GR_ISSUE_ID]
    bl gr_dv_set_text
    add x0, x28, #(1 * DV_SIZE)
    mov x1, x26
    bl gr_dv_set_int
    mov x0, x28
    mov x1, #2
    add x2, sp, #880
    bl SYM(record_make)
    mov x0, x22
    ldr w1, [x23, #RT_IDX_GR_ISS]
    add x2, sp, #880
    bl SYM(index_put)
    cbnz x0, .gra_not_mine

    // Tell write_run: DB-only commit (no JSONL flush), touch lower(issue_id)
    mov x9, #1
    str x9, [x19, #WC_NO_FLUSH]
    str x9, [x19, #WC_NCHANGED]
    add x0, x20, #GR_ISSUE_ID
    add x1, x19, #WC_TOUCHED
    bl SYM(text_lower)
    mov x0, #0
    b .gra_ret

.gra_not_mine:
    mov x0, #NOT_MINE
.gra_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #GRA_FRAME
    ret

// ============================================================================
// Public entry points: cmd_gate, cmd_gate_report
// ============================================================================

// int64_t cmd_gate(void): dispatches `br gate report` (and returns NOT_MINE for `gate list` until wired).
FN(cmd_gate)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_GATE_REPORT
    b.eq 1f
    cmp x0, #CMD_GATE_LIST
    b.eq 2f
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
1:  ldp x29, x30, [sp], #16
    b SYM(cmd_gate_report)
2:  ldp x29, x30, [sp], #16
    b SYM(cmd_gate_list)
END(cmd_gate)

// int64_t cmd_gate_report(void): `br gate report ID --gate G --provider P --status pass|fail [--to S] [--note N]`
FN(cmd_gate_report)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]

    // Refuse non-empty RUST_LOG
    ADDR x0, gr_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cgr_not_mine

1:  mov x0, #GR_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // GR_CTX *ctx

    mov x0, #CMD_GATE_REPORT
    add x1, x19, #GR_LINE
    bl SYM(line_command)
    cbnz x0, .cgr_not_mine

    // Reject unported globals
    add x20, x19, #GR_LINE
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cgr_not_mine

    // Must have exactly 1 positional ID
    ldr w9, [x20, #L_NWORDS]
    cmp w9, #1
    b.ne .cgr_not_mine
    ldr x9, [x20, #L_WORDS]
    ldr x21, [x9]
    mov x0, x21
    bl gr_c_len
    stp x21, x0, [x19, #GR_RAW_ID]

    // Extract required --gate, --provider, --status and optional --to, --note
    mov x0, x20
    mov w1, #OPT_GATE
    bl SYM(line_value)
    cbz x0, .cgr_not_mine
    mov x21, x0
    bl gr_c_len
    stp x21, x0, [x19, #GR_RAW_GATE]

    mov x0, x20
    mov w1, #OPT_PROVIDER
    bl SYM(line_value)
    cbz x0, .cgr_not_mine
    mov x21, x0
    bl gr_c_len
    stp x21, x0, [x19, #GR_RAW_PROV]

    mov x0, x20
    mov w1, #OPT_STATUS
    bl SYM(line_value)
    cbz x0, .cgr_not_mine
    mov x21, x0
    bl gr_c_len
    mov x22, x0
    mov x0, x21
    mov x1, x22
    ADDR x2, gr_s_pass
    mov x3, #4
    bl gr_eq_ascii_ci
    cbnz x0, 2f
    mov x0, x21
    mov x1, x22
    ADDR x2, gr_s_fail
    mov x3, #4
    bl gr_eq_ascii_ci
    cbz x0, .cgr_not_mine
    str wzr, [x19, #GR_PASSED]
    b 3f
2:  mov w9, #1
    str w9, [x19, #GR_PASSED]

3:  mov x0, x20
    mov w1, #OPT_TO
    bl SYM(line_value)
    cbz x0, 4f
    mov x21, x0
    bl gr_c_len
    stp x21, x0, [x19, #GR_RAW_TO]
    mov w9, #1
    str w9, [x19, #GR_HAS_TO]

4:  mov x0, x20
    mov w1, #OPT_NOTE
    bl SYM(line_value)
    cbz x0, 5f
    mov x21, x0
    bl gr_c_len
    stp x21, x0, [x19, #GR_RAW_NOTE]
    mov w9, #1
    str w9, [x19, #GR_HAS_NOTE]

5:  // Validate UTF-8 of all CLI strings before setup/locks
    ldp x0, x1, [x19, #GR_RAW_GATE]
    cbz x1, 51f
    bl SYM(k_utf8)
    cbz x0, .cgr_not_mine
51: ldp x0, x1, [x19, #GR_RAW_PROV]
    cbz x1, 52f
    bl SYM(k_utf8)
    cbz x0, .cgr_not_mine
52: ldp x0, x1, [x19, #GR_RAW_TO]
    cbz x1, 53f
    bl SYM(k_utf8)
    cbz x0, .cgr_not_mine
53: ldp x0, x1, [x19, #GR_RAW_NOTE]
    cbz x1, 54f
    bl SYM(k_utf8)
    cbz x0, .cgr_not_mine

54: // Open tracker without blanket policy.yaml refusal
    ADDR x0, gr_own
    mov x1, x19
    bl SYM(setup_words)
    add x0, x19, #GR_SETUP
    bl SYM(setup_open_change)
    cbnz x0, .cgr_ret
    bl SYM(setup_prefix_unusable)
    cbz x0, 55f
    add x0, x19, #GR_SETUP
    bl SYM(setup_config_said)
    b .cgr_not_mine
55:

    // Read flags after setup_open_base (config/env may set F_NO_DB)
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    and w10, w21, #F_JSON
    str w10, [x19, #GR_IS_JSON]
    and w11, w21, #F_QUIET
    str w11, [x19, #GR_IS_QUIET]

    // Detect rich TTY coloring (matches panels.rt::tty_info for plain text output)
    cbnz w10, 10f
    cbnz w11, 10f
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 10f
    tbnz x21, #3, 10f               // F_NO_COLOR
    ADDR x0, gr_env_no_color
    bl SYM(env_find)
    cbz x0, 6f
    ldrb w9, [x0]
    cbnz w9, 10f                    // NO_COLOR non-empty -> plain
6:  ADDR x0, gr_env_term
    bl SYM(env_find)
    cbz x0, 7f
    mov x22, x0
    bl gr_c_len
    mov x23, x0
    mov x0, x22
    mov x1, x23
    ADDR x2, gr_s_dumb
    mov x3, #4
    bl gr_eq_ascii_ci
    cbnz x0, 10f
    mov x0, x22
    mov x1, x23
    ADDR x2, gr_s_unknown
    mov x3, #7
    bl gr_eq_ascii_ci
    cbnz x0, 10f
7:  mov w9, #1
    str w9, [x19, #GR_TTY_COLOR]

10: // Execute transactional DB-only write under write_run.
    // Under --no-db pass WRF_EARLY (2) so write_run takes HOLD_TWO without HOLD_JSONL.
    add x0, x19, #GR_SETUP
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    mov x1, #(WRF_EARLY | WRF_ARGS)
    mov x9, #WRF_ARGS
    csel x1, x1, x9, ne
    ADDR x2, gr_apply
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cgr_ret               // NOT_MINE or emitted br error status

    // ---- Step 5: emit answer ----
    ldr w9, [x19, #GR_IS_JSON]
    cbz w9, 40f

    // JSON (also converted to TOON by main.S when F_TOON is set)
    ADDR x0, gr_j_id
    mov x1, #gr_j_id_len
    bl SYM(out_bytes)
    ldr x0, [x19, #GR_NEXT_ID]
    bl SYM(out_u64)
    ADDR x0, gr_j_iid
    mov x1, #gr_j_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_ISSUE_ID]
    bl SYM(out_quoted)
    ADDR x0, gr_j_from
    mov x1, #gr_j_from_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_FROM_LOW]
    bl SYM(out_quoted)
    ADDR x0, gr_j_to
    mov x1, #gr_j_to_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_TO_LOW]
    bl SYM(out_quoted)
    ADDR x0, gr_j_rev
    mov x1, #gr_j_rev_len
    bl SYM(out_bytes)
    ldr x0, [x19, #GR_REV]
    bl SYM(out_u64)
    ADDR x0, gr_j_gate
    mov x1, #gr_j_gate_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_GATE]
    bl SYM(out_quoted)
    ADDR x0, gr_j_prov
    mov x1, #gr_j_prov_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_PROV]
    bl SYM(out_quoted)
    ADDR x0, gr_j_passed
    mov x1, #gr_j_passed_len
    bl SYM(out_bytes)
    ldr w9, [x19, #GR_PASSED]
    cbz w9, 20f
    ADDR x0, gr_j_true
    mov x1, #gr_j_true_len
    b 21f
20: ADDR x0, gr_j_false
    mov x1, #gr_j_false_len
21: bl SYM(out_bytes)
    ldr x9, [x19, #(GR_NOTE + 8)]
    cbz x9, 22f
    ADDR x0, gr_j_note
    mov x1, #gr_j_note_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_NOTE]
    bl SYM(out_quoted)
22: ADDR x0, gr_j_end
    mov x1, #gr_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cgr_ret

40: // Plain text (unless -q)
    ldr w9, [x19, #GR_IS_QUIET]
    cbnz w9, 49f
    ldr w9, [x19, #GR_TTY_COLOR]
    cbnz w9, 41f
    ADDR x0, gr_t_ok_plain
    mov x1, #gr_t_ok_plain_len
    b 42f
41: ADDR x0, gr_t_ok_color
    mov x1, #gr_t_ok_color_len
42: bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_GATE]
    mov x2, #0
    bl SYM(out_clean)
    ldr w9, [x19, #GR_PASSED]
    cbz w9, 43f
    ADDR x0, gr_t_eq_pass
    mov x1, #gr_t_eq_pass_len
    b 44f
43: ADDR x0, gr_t_eq_fail
    mov x1, #gr_t_eq_fail_len
44: bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_PROV]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gr_t_for
    mov x1, #gr_t_for_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_ISSUE_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gr_t_lbr
    mov x1, #gr_t_lbr_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_FROM_LOW]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gr_e_arrow
    mov x1, #gr_e_arrow_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #GR_TO_LOW]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, gr_t_rev
    mov x1, #gr_t_rev_len
    bl SYM(out_bytes)
    ldr x0, [x19, #GR_REV]
    bl SYM(out_u64)
    ADDR x0, gr_t_rbr
    mov x1, #gr_t_rbr_len
    bl SYM(out_bytes)
49: mov x0, #0
    b .cgr_ret

.cgr_not_mine:
    mov x0, #NOT_MINE
.cgr_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_gate_report)

NOTE_STACK
