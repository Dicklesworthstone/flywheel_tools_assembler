// cmd_label.S (arm64): `br label add`, `br label remove`, `br label rename` (SPEC.md S20, S29, S57.1, S92; fta-fyk.5.4).
// `label list` and `label list-all` return NOT_MINE here (handled by another lane).
// Uses write_run (write.S), change_issue / change_labels / change_done (tables.S), btree.S, db.S,
// id_resolve / id_emit_error (ids.S), errors.S, line.S, setup.S, store.S.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"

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
#define WH_IN           0       // const STR *, u64
#define WH_OUT          16      // const STR *, u64
#define WH_SET          32      // const STR *, u64
#define WH_SETS         48      // u64
#define WH_TITLE        56      // u64
#define WH_WRITTEN      64      // u64
#define WH_COMMENT      72      // STR
#define WH_SIZE         96

// ID_RES offsets (matching ids.S)
#define IDR_ID          0       // STR
#define IDR_INDEX       16      // i64
#define IDR_MATCHES     24      // STR *
#define IDR_NMATCHES    32      // u64
#define IDR_FLAGS       40      // u64
#define IDR_SIZE        48

// Resolved target input (24 bytes, padded to 32)
#define RES_ID          0       // STR
#define RES_SET_IDX     16      // u64
#define RES_UNIQ_IDX    24      // u64
#define RES_SIZE        32

// Unique target issue for label add/remove (64 bytes)
#define UQ_ID           0       // STR
#define UQ_SET_IDX      16      // u64
#define UQ_LABELS       24      // STR * (sorted unique working copy, cap 64)
#define UQ_NLABELS      32      // u64
#define UQ_MUTATED      40      // u64 (0 or 1)
#define UQ_BEFORE       48      // ISSUE *
#define UQ_AFTER        56      // ISSUE *
#define UQ_SIZE         64

// Step row for label add/remove output (48 bytes)
#define ST_ID           0       // STR
#define ST_LABEL        16      // STR
#define ST_CHANGED      32      // u64 (0 or 1)
#define ST_UNIQ_IDX     40      // u64
#define ST_SIZE         48

// LC_CTX: context for `label add` / `label remove` (all fields < 504 bytes)
#define LC_IS_ADD       0       // u64 (1 = add, 0 = remove)
#define LC_IS_JSON      8       // u64
#define LC_IS_QUIET     16      // u64
#define LC_IS_RICH      24      // u64
#define LC_COLOR_ON     32      // u64
#define LC_FLAGS_PTR    40      // const char ** (from line_values OPT_LABEL)
#define LC_NFLAGS       48      // u64
#define LC_STEPS        56      // ST_* array
#define LC_NSTEPS       64      // u64
#define LC_LINE         72      // LINE (32 bytes)
#define LC_SETUP        104     // SETUP (128 bytes)
#define LC_SIZE         240

// LR_ITEM: one affected issue in `label rename` (48 bytes)
#define LRI_ROWID       0       // i64 (labels table rowid in DB mode, 0 in no-db)
#define LRI_SET_IDX     8       // u64
#define LRI_HAS_NEW     16      // u64 (1 if issue already had new_name)
#define LRI_BEFORE      24      // ISSUE *
#define LRI_AFTER       32      // ISSUE *
#define LRI_SIZE        48

// LR_CTX: context for `label rename` (all fields < 504 bytes)
#define LR_IS_JSON      0       // u64
#define LR_IS_QUIET     8       // u64
#define LR_IS_RICH      16      // u64
#define LR_COLOR_ON     24      // u64
#define LR_OLD          32      // STR
#define LR_NEW          48      // STR
#define LR_AFFECTED     64      // u64
#define LR_IS_SAME      72      // u64
#define LR_R_EV_ISSUE   80      // u32 (idx_events_issue rootpage)
#define LR_R_EV_TYPE    84      // u32 (idx_events_type rootpage)
#define LR_R_EV_CREATED 88      // u32 (idx_events_created_at rootpage)
#define LR_R_EV_ACTOR   92      // u32 (idx_events_actor rootpage)
#define LR_SEQ_ROWID    96      // i64 (sqlite_sequence rowid for 'events', or 0)
#define LR_SEQ_VAL      104     // i64 (sqlite_sequence seq for 'events', or 0)
#define LR_LINE         112     // LINE (32 bytes)
#define LR_SETUP        144     // SETUP (128 bytes)
#define LR_SIZE         288

// Walk context for scanning `labels` table during `label rename`
#define LW_SET          0       // const SET *
#define LW_OLD          8       // STR (16)
#define LW_NEW          24      // STR (16)
#define LW_HAS_NEW      40      // uint8_t * (indexed by set_idx)
#define LW_ITEMS        48      // LR_ITEM * (0 on pass 1)
#define LW_COUNT        56      // u64
#define LW_SIZE         64

RODATA
lbl_env_rust_log:   .asciz "RUST_LOG="
lbl_env_no_color:   .asciz "NO_COLOR="
lbl_env_term:       .asciz "TERM="
lbl_lit_dumb:       .asciz "dumb"
lbl_lit_unknown:    .asciz "unknown"
lbl_lit_tombstone:  .ascii "tombstone"
lbl_lit_events:     .ascii "events"
lbl_lit_index:      .ascii "index"
lbl_lit_ev_rem:     .ascii "label_removed"
lbl_lit_utc_plus:   .ascii "+00:00"
lbl_idx_ev_issue:   .ascii "idx_events_issue"
lbl_idx_ev_type:    .ascii "idx_events_type"
lbl_idx_ev_created: .ascii "idx_events_created_at"
lbl_idx_ev_actor:   .ascii "idx_events_actor"

// Error field names (C strings)
lbl_f_arguments:    .asciz "arguments"
lbl_f_issues:       .asciz "issues"
lbl_f_issue_id:     .asciz "issue_id"
lbl_f_label:        .asciz "label"
lbl_f_labels:       .asciz "labels"

// Error messages (exact br 0.7.6 texts)
TEXT_LIT lbl_e_usage,       "usage: label add <issue...> <label...> or label add <issue...> -l <label>[,<label>]"
TEXT_LIT lbl_e_need_issue,  "at least one issue ID required"
TEXT_LIT lbl_e_need_label,  "at least one label required"
TEXT_LIT lbl_e_empty,       "cannot be empty"
TEXT_LIT lbl_e_len50,       "exceeds 50 characters"
TEXT_LIT lbl_e_chars,       "invalid characters (only alphanumeric, hyphen, underscore, colon allowed)"
TEXT_LIT lbl_e_max64,       "exceeds 64 labels"
TEXT_LIT lbl_e_tomb_add,    "cannot add label to tombstone issue: "
TEXT_LIT lbl_e_tomb_rem,    "cannot remove label from tombstone issue: "
TEXT_LIT lbl_e_notid1,      "'"
TEXT_LIT lbl_e_notid2,      "' is not an issue ID and does not match any issue"
TEXT_LIT lbl_e_hint1,       "Labels go after all issue IDs: br label "
TEXT_LIT lbl_e_hint_add,    "add"
TEXT_LIT lbl_e_hint_rem,    "remove"
TEXT_LIT lbl_e_hint2,       " <issue...> "
TEXT_LIT lbl_e_hint3,       "; or pass -l "
TEXT_LIT lbl_e_hint4,       " to name the label explicitly."

// Event comment fragments
TEXT_LIT lbl_ev_ren1,       "Renamed label "
TEXT_LIT lbl_ev_ren2,       " to "

// JSON output literals
TEXT_LIT lbl_j_lbr,         "["
TEXT_LIT lbl_j_rbr_nl,      "]\n"
TEXT_LIT lbl_j_comma,       ","
TEXT_LIT lbl_j_st,          "{\"status\":"
TEXT_LIT lbl_j_added,       "\"added\""
TEXT_LIT lbl_j_exists,      "\"exists\""
TEXT_LIT lbl_j_removed,     "\"removed\""
TEXT_LIT lbl_j_not_found,   "\"not_found\""
TEXT_LIT lbl_j_iid,         ",\"issue_id\":"
TEXT_LIT lbl_j_lbl,         ",\"label\":"
TEXT_LIT lbl_j_rcu,         "}"
TEXT_LIT lbl_j_ren_old,     "{\"old_name\":"
TEXT_LIT lbl_j_ren_new,     ",\"new_name\":"
TEXT_LIT lbl_j_ren_aff,     ",\"affected_issues\":"
TEXT_LIT lbl_j_rcu_nl,      "}\n"

// Plain text output literals
TEXT_LIT lbl_t_add_ok1,     "\xe2\x9c\x93 Added label "
TEXT_LIT lbl_t_add_ok2,     " to "
TEXT_LIT lbl_t_add_ex1,     "\xe2\x9c\x93 Label "
TEXT_LIT lbl_t_add_ex2,     " already exists on "
TEXT_LIT lbl_t_rem_ok1,     "\xe2\x9c\x93 Removed label "
TEXT_LIT lbl_t_rem_ok2,     " from "
TEXT_LIT lbl_t_rem_nf1,     "\xe2\x9c\x93 Label "
TEXT_LIT lbl_t_rem_nf2,     " not found on "
TEXT_LIT lbl_t_rem_nf3,     " (no-op)"
TEXT_LIT lbl_t_nl,          "\n"
TEXT_LIT lbl_t_ren_pre,     "Label '"
TEXT_LIT lbl_t_ren_same,    "' already has that name; no changes made.\n"
TEXT_LIT lbl_t_ren_zero,    "' not found on any issues.\n"
TEXT_LIT lbl_t_ren_ok1,     "\xe2\x9c\x93 Renamed label '"
TEXT_LIT lbl_t_ren_ok2,     "' to '"
TEXT_LIT lbl_t_ren_ok3,     "' on "
TEXT_LIT lbl_t_ren_iss,     " issue"
TEXT_LIT lbl_t_s,           "s"

// Rich TTY output literals (matching beads_rattle panels.rt::label_action_rich & label_rename_rich)
TEXT_LIT lbl_r_esc,         "\x1b["
TEXT_LIT lbl_r_m,           "m"
TEXT_LIT lbl_r_rst,         "\x1b[0m"
TEXT_LIT lbl_r_sgr_suc,     "\x1b[1;32m"
TEXT_LIT lbl_r_sgr_dim,     "\x1b[2m"
TEXT_LIT lbl_r_sgr_wrn,     "\x1b[1;33m"
TEXT_LIT lbl_r_sgr_sec,     "\x1b[1;36m"
TEXT_LIT lbl_r_sgr_1s,      "\x1b[1;"
TEXT_LIT lbl_r_sgr_2s,      "\x1b[2;"
TEXT_LIT lbl_r_add_ok,      "\xe2\x9c\x93 Added label "
TEXT_LIT lbl_r_add_ex,      "\xe2\x80\xa2 Exists label "
TEXT_LIT lbl_r_rem_ok,      "\xe2\x9c\x93 Removed label "
TEXT_LIT lbl_r_rem_nf,      "\xe2\x80\xa2 Not found label "
TEXT_LIT lbl_r_on,          " on "
TEXT_LIT lbl_r_from,        " from "
TEXT_LIT lbl_r_info,        "\xe2\x84\xb9 "
TEXT_LIT lbl_r_warn,        "\xe2\x9a\xa0 "
TEXT_LIT lbl_r_chk,         "\xe2\x9c\x93 "
TEXT_LIT lbl_r_label_sp,    "Label "
TEXT_LIT lbl_r_same_tail,   " already has that name; no changes made."
TEXT_LIT lbl_r_zero_tail,   " not found on any issues."
TEXT_LIT lbl_r_renamed,     "Renamed "
TEXT_LIT lbl_r_arrow,       " \xe2\x86\x92 "

.p2align 2
lbl_fg_table:
    .byte 36, 32, 33, 35, 34, 96, 92, 93, 95, 94

.macro LPUT lit
    ADDR x0, \lit
    mov x1, #\lit\()_len
    bl SYM(out_bytes)
.endm

TEXT

// ============================================================================
// SECTION 1: Pure helpers (strings, trimming, ID/label validation, TTY mode)
// ============================================================================

// lbl_c_len(x0 = const char *s) -> x0 = length. Leaf.
.p2align 2
lbl_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// lbl_str_eq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> x0 = 1 if equal, else 0.
.p2align 2
lbl_str_eq:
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

// lbl_cstr_eq_lower(x0 = cstr, x1 = lower_cstr) -> x0 = 1 if ASCII case-insensitive equal, else 0. Leaf.
.p2align 2
lbl_cstr_eq_lower:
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

// lbl_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading/trailing Unicode White_Space.
.p2align 2
lbl_trim_utf8:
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

// lbl_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates into arena (NUL-terminated).
.p2align 2
lbl_cat:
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
    mov x9, x0                      // dst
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

// lbl_is_tombstone(x0 = const ISSUE *iss) -> x0 = 1 if status == "tombstone", else 0.
.p2align 2
lbl_is_tombstone:
    ldp x1, x2, [x0, #I_STATUS]
    cmp x2, #9
    b.ne 9f
    mov x0, x1
    ADDR x1, lbl_lit_tombstone
    mov x2, #9
    b SYM(k_equal)
9:  mov x0, #0
    ret

// lbl_copy_issue(x0 = const ISSUE *src, x1 = ISSUE *dst): copies ISSUE_SIZE (640B). Leaf.
.p2align 2
lbl_copy_issue:
    mov x2, #0
1:  add x3, x0, x2
    ldp q0, q1, [x3]
    add x4, x1, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// lbl_load_full_issue(x0 = WRITE_CTX *wc, x1 = u64 set_idx, x2 = ISSUE *out) -> 0 or NOT_MINE.
.p2align 2
lbl_load_full_issue:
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
    bl lbl_copy_issue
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

// lbl_set_updated_now(x0 = ISSUE *iss, x1 = const DATE *now): updates I_UPDATED_AT/SEC/NS and clears I_RAW bit 13.
.p2align 2
lbl_set_updated_now:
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

// lbl_is_valid_br_id(x0 = p, x1 = n) -> x0 = 1 if exact `br` parse_id accepts it, else 0. Leaf.
// Prefix (before last '-'): len 1..=64, bytes in [a-z0-9_.:#-].
// Remainder (after last '-'): split by '.'; part 0 len 1..=40 of [a-z0-9]; parts 1.. non-empty decimal <= u32::MAX.
.p2align 2
lbl_is_valid_br_id:
    cbz x1, .id_no
    // Find last '-'
    mov x2, x1
1:  cbz x2, .id_no
    sub x2, x2, #1
    ldrb w3, [x0, x2]
    cmp w3, #'-'
    b.ne 1b
    // x2 = dash index = prefix length
    cbz x2, .id_no
    cmp x2, #64
    b.hi .id_no
    // Validate prefix bytes [0..dash)
    mov x4, #0
2:  cmp x4, x2
    b.hs 3f
    ldrb w3, [x0, x4]
    sub w5, w3, #'a'
    cmp w5, #25
    b.ls 25f
    sub w5, w3, #'0'
    cmp w5, #9
    b.ls 25f
    cmp w3, #'_'
    b.eq 25f
    cmp w3, #'-'
    b.eq 25f
    cmp w3, #'.'
    b.eq 25f
    cmp w3, #':'
    b.eq 25f
    cmp w3, #'#'
    b.ne .id_no
25: add x4, x4, #1
    b 2b
3:  // Validate remainder [dash+1..n)
    add x4, x2, #1
    cmp x4, x1
    b.hs .id_no
    // Part 0: until '.' or end; len 1..=40 of [a-z0-9]
    mov x5, #0                      // part0 len
4:  cmp x4, x1
    b.hs 5f
    ldrb w3, [x0, x4]
    cmp w3, #'.'
    b.eq 55f
    sub w6, w3, #'a'
    cmp w6, #25
    b.ls 45f
    sub w6, w3, #'0'
    cmp w6, #9
    b.hi .id_no
45: add x5, x5, #1
    cmp x5, #40
    b.hi .id_no
    add x4, x4, #1
    b 4b
5:  // Reached end without '.'
    cbz x5, .id_no
    mov x0, #1
    ret
55: // Saw '.' at x4; part 0 must be non-empty
    cbz x5, .id_no
    add x4, x4, #1                  // advance past '.'
    // Child numeric segments: each non-empty, decimal digits, value <= 0xffffffff
    mov x7, #0xffffffff
    mov x8, #10
6:  cmp x4, x1
    b.hs .id_no                     // trailing '.' -> empty segment
    mov x5, #0                      // digits in segment
    mov x6, #0                      // acc
7:  cmp x4, x1
    b.hs 8f
    ldrb w3, [x0, x4]
    cmp w3, #'.'
    b.eq 75f
    sub w9, w3, #'0'
    cmp w9, #9
    b.hi .id_no
    mul x6, x6, x8
    add x6, x6, w9, uxtw
    cmp x6, x7
    b.hi .id_no
    add x5, x5, #1
    add x4, x4, #1
    b 7b
75: cbz x5, .id_no
    add x4, x4, #1
    b 6b
8:  cbz x5, .id_no
    mov x0, #1
    ret
.id_no:
    mov x0, #0
    ret

// lbl_check_label(x0 = p, x1 = n) -> 0 if valid label, else emits VALIDATION_FAILED("label", ...) and returns exit status (4).
.p2align 2
lbl_check_label:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbnz x1, 1f
    ADDR x0, lbl_f_label
    ADDR x1, lbl_e_empty
    mov x2, #lbl_e_empty_len
    bl SYM(error_validation)
    b 9f
1:  cmp x1, #50
    b.ls 2f
    ADDR x0, lbl_f_label
    ADDR x1, lbl_e_len50
    mov x2, #lbl_e_len50_len
    bl SYM(error_validation)
    b 9f
2:  mov x2, #0
3:  cmp x2, x1
    b.hs 8f
    ldrb w3, [x0, x2]
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 4f
    sub w4, w3, #'A'
    cmp w4, #25
    b.ls 4f
    sub w4, w3, #'a'
    cmp w4, #25
    b.ls 4f
    cmp w3, #'-'
    b.eq 4f
    cmp w3, #'_'
    b.eq 4f
    cmp w3, #':'
    b.eq 4f
    ADDR x0, lbl_f_label
    ADDR x1, lbl_e_chars
    mov x2, #lbl_e_chars_len
    bl SYM(error_validation)
    b 9f
4:  add x2, x2, #1
    b 3b
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// lbl_tty_mode(x0 = u64 *is_rich_out, x1 = u64 *color_on_out) -> 0 ok, NOT_MINE if mixed-case TERM=DUMB on TTY.
// Call after setup_open (uses setup_display_color).
.p2align 2
lbl_tty_mode:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    str xzr, [x19]
    str xzr, [x20]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, .tm_plain          // F_NO_COLOR
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, .tm_plain
    ADDR x0, lbl_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .tm_plain
1:  mov x21, #1                     // color_on default 1
    ADDR x0, lbl_env_term
    bl SYM(env_find)
    cbz x0, 3f
    mov x9, x0                      // save term ptr
    ADDR x1, lbl_lit_dumb
    bl lbl_cstr_eq_lower
    cbz x0, 2f
    // TERM case-insensitively "dumb": if exact "dumb" -> plain; if mixed-case "DUMB" -> NOT_MINE (crossterm color)
    ADDR x0, lbl_env_term
    bl SYM(env_find)
    ADDR x1, lbl_lit_dumb
    bl SYM(c_equal)
    cbnz x0, .tm_plain
    bl SYM(setup_display_color)
    cbz x0, .tm_plain
    mov x0, #NOT_MINE
    b .tm_ret
2:  ADDR x0, lbl_env_term
    bl SYM(env_find)
    ADDR x1, lbl_lit_unknown
    bl lbl_cstr_eq_lower
    cbz x0, 3f
    mov x21, #0                     // TERM=unknown -> rich without ANSI colors
3:  bl SYM(setup_display_color)
    cbz x0, .tm_plain               // display.color: false -> plain
    mov x9, #1
    str x9, [x19]
    str x21, [x20]
.tm_plain:
    mov x0, #0
.tm_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lbl_color_fg(x0 = p, x1 = n) -> x0 = ANSI fg code (32..36 or 92..96). Leaf.
.p2align 2
lbl_color_fg:
    mov w2, #0
    mov x3, #0
1:  cmp x3, x1
    b.hs 2f
    ldrb w4, [x0, x3]
    add w2, w2, w4
    add x3, x3, #1
    b 1b
2:  and w2, w2, #0xff
    mov w3, #10
    udiv w4, w2, w3
    msub w2, w4, w3, w2
    ADDR x5, lbl_fg_table
    ldrb w0, [x5, w2, uxtw]
    ret

// lbl_out_label_styled(x0 = p, x1 = n, x2 = attr [0=plain, 1=bold, 2=dim], x3 = color_on):
// Emits clean label text with its hash-picked ANSI fg color if color_on != 0.
.p2align 2
lbl_out_label_styled:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cbz x22, 5f
    bl lbl_color_fg
    mov x22, x0                     // fg code
    cmp x21, #1
    b.eq 1f
    cmp x21, #2
    b.eq 2f
    LPUT lbl_r_esc
    b 3f
1:  LPUT lbl_r_sgr_1s
    b 3f
2:  LPUT lbl_r_sgr_2s
3:  mov x0, x22
    bl SYM(out_u64)
    LPUT lbl_r_m
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl SYM(out_clean)
    LPUT lbl_r_rst
    b 9f
5:  mov x0, x19
    mov x1, x20
    mov x2, #0
    bl SYM(out_clean)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lbl_insert_sorted(x0 = STR *arr, x1 = u64 *count, x2 = const STR *lbl) -> x0 = 1 if inserted, 0 if already present.
.p2align 2
lbl_insert_sorted:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // &count
    mov x21, x2                     // lbl
    ldr x22, [x20]                  // count
    mov x23, #0                     // pos
1:  cmp x23, x22
    b.hs 3f
    add x0, x19, x23, lsl #4
    mov x1, x21
    bl SYM(k_compare)
    cbz x0, 8f                      // already present
    tbz x0, #63, 3f                 // arr[pos] > lbl -> insert here
    add x23, x23, #1
    b 1b
3:  // Shift arr[pos..count) up by 1
    mov x9, x22
4:  cmp x9, x23
    b.ls 5f
    sub x10, x9, #1
    add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    add x11, x19, x9, lsl #4
    stp x12, x13, [x11]
    mov x9, x10
    b 4b
5:  add x11, x19, x23, lsl #4
    ldp x12, x13, [x21]
    stp x12, x13, [x11]
    add x22, x22, #1
    str x22, [x20]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lbl_remove_sorted(x0 = STR *arr, x1 = u64 *count, x2 = const STR *lbl) -> x0 = 1 if removed, 0 if not present.
.p2align 2
lbl_remove_sorted:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x20]
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    add x0, x19, x23, lsl #4
    mov x1, x21
    bl SYM(k_compare)
    cbz x0, 3f
    add x23, x23, #1
    b 1b
3:  add x9, x23, #1
4:  cmp x9, x22
    b.hs 5f
    add x10, x19, x9, lsl #4
    ldp x11, x12, [x10]
    sub x13, x9, #1
    add x10, x19, x13, lsl #4
    stp x11, x12, [x10]
    add x9, x9, #1
    b 4b
5:  sub x22, x22, #1
    str x22, [x20]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lbl_has_label(x0 = const STR *arr, x1 = u64 count, x2 = const STR *lbl) -> x0 = 1 if present, else 0.
.p2align 2
lbl_has_label:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x20, 8f
    mov x0, x19
    mov x1, x21
    bl SYM(k_compare)
    cbz x0, 7f
    add x19, x19, #16
    sub x20, x20, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// SECTION 2: `br label add` and `br label remove`
// ============================================================================

// lbl_change_cb(x0 = WRITE_CTX *wc, x1 = LC_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
lbl_change_cb:
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = raw_ids STR *
    // [sp, #104]      = nraw_ids
    // [sp, #112]      = labels STR *
    // [sp, #120]      = nlabels
    // [sp, #128]      = resolved RES_* array
    // [sp, #136]      = uniq UQ_* array
    // [sp, #144]      = nuniq
    // [sp, #152]      = total_mutations
    // [sp, #160..207] = ID_RES (48B)
    // [sp, #208..367] = STR parts[10] (160B)
    // [sp, #368..383] = STR msg1 (16B)
    // [sp, #384..399] = STR msg2 (16B)
    // [sp, #400..415] = STR tmp (16B)
    // [sp, #416]      = n_mut_uniq
    // [sp, #424]      = li loop var
    // [sp, #432]      = ii loop var
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    // ---- 1. Parse issues & labels (parse_label_issues_and_labels) ----
    ldr w21, [x20, #(LC_LINE + L_NWORDS)]
    ldr x22, [x20, #(LC_LINE + L_WORDS)]
    ldr x23, [x20, #LC_NFLAGS]
    cbz x23, .lcc_positional

    // With -l/--label flags: require >= 1 positional issue ID
    cbnz w21, 1f
    ADDR x0, lbl_f_issues
    ADDR x1, lbl_e_need_issue
    mov x2, #lbl_e_need_issue_len
    bl SYM(error_validation)
    b .lcc_ret
1:  // Convert words[0..nwords) into raw_ids STR[]
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    str x21, [sp, #104]
    mov x24, x0
    mov x25, #0
2:  cmp x25, x21
    b.hs 3f
    ldr x26, [x22, x25, lsl #3]
    mov x0, x26
    bl lbl_c_len
    add x9, x24, x25, lsl #4
    stp x26, x0, [x9]
    add x25, x25, #1
    b 2b

3:  // Split each flag value on ',', trim Unicode whitespace, count non-empty labels (pass 1)
    ldr x24, [x20, #LC_FLAGS_PTR]
    mov x25, #0                     // flag index
    mov x26, #0                     // label count
4:  cmp x25, x23
    b.hs 6f
    ldr x27, [x24, x25, lsl #3]     // cur ptr
5:  mov x28, x27                    // piece start
51: ldrb w9, [x27]
    cbz w9, 52f
    cmp w9, #','
    b.eq 52f
    add x27, x27, #1
    b 51b
52: mov x0, x28
    sub x1, x27, x28
    add x2, sp, #400
    bl lbl_trim_utf8
    ldr x9, [sp, #408]
    cbz x9, 53f
    add x26, x26, #1
53: ldrb w9, [x27]
    cbz w9, 54f
    add x27, x27, #1
    b 5b
54: add x25, x25, #1
    b 4b

6:  cbnz x26, 7f
    ADDR x0, lbl_f_label
    ADDR x1, lbl_e_need_label
    mov x2, #lbl_e_need_label_len
    bl SYM(error_validation)
    b .lcc_ret
7:  lsl x0, x26, #4
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    str x26, [sp, #120]
    mov x26, x0                     // dst STR *
    mov x25, #0
8:  cmp x25, x23
    b.hs .lcc_validate_labels
    ldr x27, [x24, x25, lsl #3]
9:  mov x28, x27
91: ldrb w9, [x27]
    cbz w9, 92f
    cmp w9, #','
    b.eq 92f
    add x27, x27, #1
    b 91b
92: mov x0, x28
    sub x1, x27, x28
    add x2, sp, #400
    bl lbl_trim_utf8
    ldp x9, x10, [sp, #400]
    cbz x10, 93f
    stp x9, x10, [x26], #16
93: ldrb w9, [x27]
    cbz w9, 94f
    add x27, x27, #1
    b 9b
94: add x25, x25, #1
    b 8b

.lcc_positional:
    cmp w21, #2
    b.hs 10f
    ADDR x0, lbl_f_arguments
    ADDR x1, lbl_e_usage
    mov x2, #lbl_e_usage_len
    bl SYM(error_validation)
    b .lcc_ret
10: // split = nwords - 1; while split > 1 && !is_valid_br_id(words[split-1]): split--
    sub x24, x21, #1                // split
11: cmp x24, #1
    b.ls 12f
    sub x9, x24, #1
    ldr x25, [x22, x9, lsl #3]
    mov x0, x25
    bl lbl_c_len
    mov x1, x0
    mov x0, x25
    bl lbl_is_valid_br_id
    cbnz x0, 12f
    sub x24, x24, #1
    b 11b
12: // raw_ids = words[0..split), labels = words[split..nwords)
    lsl x0, x24, #4
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    str x24, [sp, #104]
    mov x25, x0
    mov x26, #0
13: cmp x26, x24
    b.hs 14f
    ldr x27, [x22, x26, lsl #3]
    mov x0, x27
    bl lbl_c_len
    add x9, x25, x26, lsl #4
    stp x27, x0, [x9]
    add x26, x26, #1
    b 13b
14: sub x25, x21, x24               // nlabels
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    str x0, [sp, #112]
    str x25, [sp, #120]
    mov x26, x0
    mov x27, #0
15: cmp x27, x25
    b.hs .lcc_validate_labels
    add x9, x24, x27
    ldr x28, [x22, x9, lsl #3]
    mov x0, x28
    bl lbl_c_len
    add x9, x26, x27, lsl #4
    stp x28, x0, [x9]
    add x27, x27, #1
    b 15b

.lcc_validate_labels:
    // ---- 2. Validate every label ----
    ldr x21, [sp, #112]
    ldr x22, [sp, #120]
    mov x23, #0
20: cmp x23, x22
    b.hs 22f
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    bl lbl_check_label
    cbnz x0, .lcc_ret
    add x23, x23, #1
    b 20b

22: // ---- 3. Resolve all issue IDs & build unique targets table ----
    ldr x21, [sp, #96]              // raw_ids
    ldr x22, [sp, #104]             // nraw_ids
    mov x9, #RES_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // resolved[]
    mov x9, #UQ_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    str x0, [sp, #136]              // uniq[]
    str xzr, [sp, #144]             // nuniq = 0

    mov x23, #0                     // i
23: cmp x23, x22
    b.hs 30f
    add x9, x21, x23, lsl #4
    ldp x24, x25, [x9]              // input.p, input.n
    ldr x0, [x19, #WC_SET]
    ldr x1, [x19, #WC_CH_SETUP]
    add x1, x1, #SU_PREFIX
    mov x2, x24
    mov x3, x25
    add x4, sp, #160                // ID_RES *
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .lcc_not_mine
    cbz x0, 25f
    cmp x0, #1
    b.ne 24f
    // ISSUE_NOT_FOUND: if !is_valid_br_id(input), emit helpful validation_with_hint
    mov x0, x24
    mov x1, x25
    bl lbl_is_valid_br_id
    cbnz x0, 235f
    // msg = "'" + input + "' is not an issue ID and does not match any issue"
    ADDR x9, lbl_e_notid1
    mov x10, #lbl_e_notid1_len
    stp x9, x10, [sp, #208]
    stp x24, x25, [sp, #224]
    ADDR x9, lbl_e_notid2
    mov x10, #lbl_e_notid2_len
    stp x9, x10, [sp, #240]
    add x0, sp, #208
    mov x1, #3
    add x2, sp, #368
    bl lbl_cat
    // hint = "Labels go after all issue IDs: br label <add|remove> <issue...> <input>; or pass -l <input> to name the label explicitly."
    ADDR x9, lbl_e_hint1
    mov x10, #lbl_e_hint1_len
    stp x9, x10, [sp, #208]
    ldr x11, [x20, #LC_IS_ADD]
    cbz x11, 232f
    ADDR x9, lbl_e_hint_add
    mov x10, #lbl_e_hint_add_len
    b 233f
232:
    ADDR x9, lbl_e_hint_rem
    mov x10, #lbl_e_hint_rem_len
233:
    stp x9, x10, [sp, #224]
    ADDR x9, lbl_e_hint2
    mov x10, #lbl_e_hint2_len
    stp x9, x10, [sp, #240]
    stp x24, x25, [sp, #256]
    ADDR x9, lbl_e_hint3
    mov x10, #lbl_e_hint3_len
    stp x9, x10, [sp, #272]
    stp x24, x25, [sp, #288]
    ADDR x9, lbl_e_hint4
    mov x10, #lbl_e_hint4_len
    stp x9, x10, [sp, #304]
    add x0, sp, #208
    mov x1, #7
    add x2, sp, #384
    bl lbl_cat
    ADDR x0, lbl_f_issues
    ldp x1, x2, [sp, #368]
    add x3, sp, #384
    bl SYM(error_validation_hint)
    b .lcc_ret
235:
    mov x0, #1
24: add x1, sp, #160
    bl SYM(id_emit_error)
    b .lcc_ret

25: // Resolved! Record in resolved[i] and find/add in uniq[]
    ldr x26, [sp, #(160 + IDR_INDEX)]
    ldr x27, [sp, #136]             // uniq[]
    ldr x28, [sp, #144]             // nuniq
    mov x9, #0                      // u_idx
26: cmp x9, x28
    b.hs 27f
    mov x10, #UQ_SIZE
    madd x11, x9, x10, x27
    ldr x12, [x11, #UQ_SET_IDX]
    cmp x12, x26
    b.eq 29f
    add x9, x9, #1
    b 26b
27: // New unique target at index x28: allocate working labels[64] sorted copy
    mov x9, x28
    add x10, x28, #1
    str x10, [sp, #144]
    mov x10, #UQ_SIZE
    madd x27, x9, x10, x27          // &uniq[u_idx]
    ldp x11, x12, [sp, #(160 + IDR_ID)]
    stp x11, x12, [x27, #UQ_ID]
    str x26, [x27, #UQ_SET_IDX]
    str x9, [sp, #400]              // save u_idx across arena_alloc/insert
    // Copy existing labels into sorted unique array of capacity max(nlabels + 64, 64)
    ldr x13, [x19, #WC_SET]
    ldr x13, [x13, #S_ISSUES]
    mov x14, #ISSUE_SIZE
    madd x28, x26, x14, x13         // &set->issues[set_idx]
    ldr w14, [x28, #I_NLABELS]
    add x0, x14, #64
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [x27, #UQ_LABELS]
    str xzr, [x27, #UQ_NLABELS]
    ldr x24, [x28, #I_LABELS]
    ldr w25, [x28, #I_NLABELS]
28: cbz w25, 285f
    ldr x0, [x27, #UQ_LABELS]
    add x1, x27, #UQ_NLABELS
    mov x2, x24
    bl lbl_insert_sorted
    add x24, x24, #16
    sub w25, w25, #1
    b 28b
285:
    ldr x9, [sp, #400]              // restore u_idx
29: ldr x10, [sp, #128]             // resolved[]
    mov x11, #RES_SIZE
    madd x10, x23, x11, x10
    ldp x11, x12, [sp, #(160 + IDR_ID)]
    stp x11, x12, [x10, #RES_ID]
    str x26, [x10, #RES_SET_IDX]
    str x9, [x10, #RES_UNIQ_IDX]
    add x23, x23, #1
    b 23b

30: // ---- 4. Simulate (label, issue) nested loop BEFORE touching pager ----
    ldr x21, [sp, #120]             // nlabels
    ldr x22, [sp, #104]             // nids
    mul x23, x21, x22               // nsteps
    mov x9, #ST_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [x20, #LC_STEPS]
    str x23, [x20, #LC_NSTEPS]
    str xzr, [sp, #152]             // total_mutations = 0

    str xzr, [sp, #424]             // li = 0
31: ldr x23, [sp, #424]
    cmp x23, x21
    b.hs 40f
    str xzr, [sp, #432]             // ii = 0
32: ldr x24, [sp, #432]
    cmp x24, x22
    b.hs 39f
    // step ptr = steps + (li * nids + ii) * ST_SIZE
    madd x25, x23, x22, x24
    mov x9, #ST_SIZE
    ldr x10, [x20, #LC_STEPS]
    madd x25, x25, x9, x10          // ST *step
    // resolved[ii]
    ldr x10, [sp, #128]
    mov x9, #RES_SIZE
    madd x26, x24, x9, x10          // RES *res
    ldr x27, [x26, #RES_UNIQ_IDX]
    ldr x10, [sp, #136]
    mov x9, #UQ_SIZE
    madd x28, x27, x9, x10          // UQ *uq
    // Fill step->id, step->label, step->uniq_idx
    ldp x9, x10, [x26, #RES_ID]
    stp x9, x10, [x25, #ST_ID]
    ldr x11, [sp, #112]
    add x11, x11, x23, lsl #4       // &labels[li]
    ldp x9, x10, [x11]
    stp x9, x10, [x25, #ST_LABEL]
    str x27, [x25, #ST_UNIQ_IDX]

    // Tombstone check
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    ldr x10, [x28, #UQ_SET_IDX]
    mov x11, #ISSUE_SIZE
    madd x0, x10, x11, x9
    bl lbl_is_tombstone
    cbz x0, 34f
    // If DB mode and an earlier mutation occurred, br keeps partial DB writes -> NOT_MINE (untouched)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 33f
    ldr x9, [sp, #152]
    cbnz x9, .lcc_not_mine
33: ldr x9, [x20, #LC_IS_ADD]
    cbz x9, 331f
    ADDR x9, lbl_e_tomb_add
    mov x10, #lbl_e_tomb_add_len
    b 332f
331:
    ADDR x9, lbl_e_tomb_rem
    mov x10, #lbl_e_tomb_rem_len
332:
    stp x9, x10, [sp, #208]
    ldp x9, x10, [x28, #UQ_ID]
    stp x9, x10, [sp, #224]
    add x0, sp, #208
    mov x1, #2
    add x2, sp, #368
    bl lbl_cat
    ADDR x0, lbl_f_issue_id
    ldp x1, x2, [sp, #368]
    bl SYM(error_validation)
    b .lcc_ret

34: // Mutate working label list
    ldr x9, [x20, #LC_IS_ADD]
    cbz x9, 36f
    // ADD: check if already present; if not, require nlabels < 64
    ldr x0, [x28, #UQ_LABELS]
    ldr x1, [x28, #UQ_NLABELS]
    add x2, x25, #ST_LABEL
    bl lbl_has_label
    cbnz x0, 38f                    // already exists -> changed = 0
    ldr x9, [x28, #UQ_NLABELS]
    cmp x9, #64
    b.lo 35f
    // Exceeds 64 labels! If DB mode and earlier mutations occurred -> NOT_MINE (partial DB write)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 345f
    ldr x9, [sp, #152]
    cbnz x9, .lcc_not_mine
345:
    ADDR x0, lbl_f_labels
    ADDR x1, lbl_e_max64
    mov x2, #lbl_e_max64_len
    bl SYM(error_validation)
    b .lcc_ret
35: ldr x0, [x28, #UQ_LABELS]
    add x1, x28, #UQ_NLABELS
    add x2, x25, #ST_LABEL
    bl lbl_insert_sorted
    b 37f

36: // REMOVE
    ldr x0, [x28, #UQ_LABELS]
    add x1, x28, #UQ_NLABELS
    add x2, x25, #ST_LABEL
    bl lbl_remove_sorted
    cbz x0, 38f

37: mov x9, #1
    str x9, [x25, #ST_CHANGED]
    str x9, [x28, #UQ_MUTATED]
    ldr x9, [sp, #152]
    add x9, x9, #1
    str x9, [sp, #152]

38: ldr x24, [sp, #432]
    add x24, x24, #1
    str x24, [sp, #432]
    b 32b
39: ldr x23, [sp, #424]
    add x23, x23, #1
    str x23, [sp, #424]
    b 31b

40: // ---- 5. Set WC_TOUCHED = last resolved ID; if 0 mutations, done! ----
    ldr x22, [sp, #104]             // nids (>= 1)
    sub x9, x22, #1
    mov x10, #RES_SIZE
    ldr x11, [sp, #128]
    madd x11, x9, x10, x11
    ldp x9, x10, [x11, #RES_ID]
    stp x9, x10, [x19, #WC_TOUCHED]

    ldr x9, [sp, #152]              // total_mutations
    cbnz x9, 41f
    str xzr, [x19, #WC_CHANGED]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .lcc_ret

41: // ---- 6. Load full before/after ISSUEs for every mutated unique target (BEFORE any DB writes) ----
    ldr x21, [sp, #136]             // uniq[]
    ldr x22, [sp, #144]             // nuniq
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // changed_ptrs (const ISSUE **)
    mov x24, #0                     // n_mut_uniq
    mov x25, #0                     // u = 0..nuniq-1
42: cmp x25, x22
    b.hs 45f
    mov x9, #UQ_SIZE
    madd x26, x25, x9, x21          // UQ *uq
    ldr x9, [x26, #UQ_MUTATED]
    cbz x9, 44f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0                     // after
    mov x0, x19
    ldr x1, [x26, #UQ_SET_IDX]
    mov x2, x27
    bl lbl_load_full_issue
    cbnz x0, .lcc_not_mine
    mov x0, x27
    mov x1, x28
    bl lbl_copy_issue
    ldr x9, [x26, #UQ_LABELS]
    ldr x10, [x26, #UQ_NLABELS]
    str x9, [x28, #I_LABELS]
    str w10, [x28, #I_NLABELS]
    mov x0, x28
    add x1, x19, #WC_CH_NOW
    bl lbl_set_updated_now
    str x27, [x26, #UQ_BEFORE]
    str x28, [x26, #UQ_AFTER]
    str x28, [x23, x24, lsl #3]
    add x24, x24, #1
44: add x25, x25, #1
    b 42b

45: str x23, [x19, #WC_CHANGED]
    str x24, [x19, #WC_NCHANGED]
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, .lcc_ok

    // ---- 7. DB mode: update issues rows via change_issue(WISH), then labels+events in step order via change_labels ----
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // WISH *wish (zeroed)
    str x24, [x19, #WC_CH_WISH]

    mov x25, #0
46: cmp x25, x22
    b.hs 48f
    mov x9, #UQ_SIZE
    madd x26, x25, x9, x21
    ldr x9, [x26, #UQ_MUTATED]
    cbz x9, 47f
    add x0, x19, #WC_CHANGE
    ldr x1, [x26, #UQ_BEFORE]
    ldr x2, [x26, #UQ_AFTER]
    bl SYM(change_issue)
    cbnz x0, .lcc_not_mine
47: add x25, x25, #1
    b 46b

48: // Replay mutating steps in exact (label outer, issue inner) order via change_labels
    ldr x25, [x20, #LC_STEPS]
    ldr x26, [x20, #LC_NSTEPS]
    mov x27, #0
49: cmp x27, x26
    b.hs 52f
    mov x9, #ST_SIZE
    madd x28, x27, x9, x25          // ST *step
    ldr x9, [x28, #ST_CHANGED]
    cbz x9, 51f
    stp xzr, xzr, [x24, #WH_IN]
    stp xzr, xzr, [x24, #WH_OUT]
    add x9, x28, #ST_LABEL
    mov x10, #1
    ldr x11, [x20, #LC_IS_ADD]
    cbz x11, 50f
    stp x9, x10, [x24, #WH_IN]
    b 505f
50: stp x9, x10, [x24, #WH_OUT]
505:
    ldr x11, [x28, #ST_UNIQ_IDX]
    mov x12, #UQ_SIZE
    madd x11, x11, x12, x21
    add x0, x19, #WC_CHANGE
    ldr x1, [x11, #UQ_AFTER]
    bl SYM(change_labels)
    cbnz x0, .lcc_not_mine
51: add x27, x27, #1
    b 49b

52: str xzr, [x19, #WC_CH_WISH]
.lcc_ok:
    mov x0, #0
    b .lcc_ret
.lcc_not_mine:
    mov x0, #NOT_MINE
.lcc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret

// lbl_cmd_change(x0 = is_add [1 or 0]) -> exit status or NOT_MINE.
.p2align 2
lbl_cmd_change:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // is_add

    mov x0, #LC_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // LC_CTX *ctx
    str x19, [x20, #LC_IS_ADD]

    mov x9, #CMD_LABEL_ADD
    mov x10, #CMD_LABEL_REMOVE
    cmp x19, #0
    csel x0, x9, x10, ne
    add x1, x20, #LC_LINE
    bl SYM(line_command)
    cbnz x0, .lcmd_not_mine

    // Collect -l/--label values
    add x0, x20, #LC_LINE
    mov w1, #OPT_LABEL
    add x2, x20, #LC_FLAGS_PTR
    bl SYM(line_values)
    str x0, [x20, #LC_NFLAGS]

    // Output flags
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    ubfx x11, x10, #0, #1           // F_JSON
    str x11, [x20, #LC_IS_JSON]
    mov x12, #0
    cbnz x11, 1f
    ubfx x12, x10, #2, #1           // F_QUIET (only if not JSON)
1:  str x12, [x20, #LC_IS_QUIET]

    add x0, x20, #LC_SETUP
    bl SYM(setup_open)
    cbnz x0, .lcmd_not_mine

    // Determine TTY rich mode if neither JSON nor quiet
    ldr x9, [x20, #LC_IS_JSON]
    ldr x10, [x20, #LC_IS_QUIET]
    orr x9, x9, x10
    cbnz x9, 2f
    add x0, x20, #LC_IS_RICH
    add x1, x20, #LC_COLOR_ON
    bl lbl_tty_mode
    cbnz x0, .lcmd_not_mine

2:  add x0, x20, #LC_SETUP
    ldr w9, [x20, #(LC_LINE + L_NWORDS)]
    cmp w9, #0
    mov x9, #WRF_EARLY
    csel x1, x9, xzr, eq
    ADDR x2, lbl_change_cb
    mov x3, x20
    bl SYM(write_run)
    cbnz x0, .lcmd_ret

    // ---- Render output ----
    ldr x9, [x20, #LC_IS_QUIET]
    cbnz x9, .lcmd_ok
    ldr x21, [x20, #LC_STEPS]
    ldr x22, [x20, #LC_NSTEPS]

    ldr x9, [x20, #LC_IS_JSON]
    cbz x9, 20f

    // JSON array: [{"status":"...","issue_id":"...","label":"..."},...]\n
    LPUT lbl_j_lbr
    mov x23, #0
10: cmp x23, x22
    b.hs 15f
    cbz x23, 11f
    LPUT lbl_j_comma
11: mov x9, #ST_SIZE
    madd x24, x23, x9, x21
    LPUT lbl_j_st
    ldr x9, [x24, #ST_CHANGED]
    cbz x19, 12f
    cbz x9, 115f
    LPUT lbl_j_added
    b 13f
115:
    LPUT lbl_j_exists
    b 13f
12: cbz x9, 125f
    LPUT lbl_j_removed
    b 13f
125:
    LPUT lbl_j_not_found
13: LPUT lbl_j_iid
    ldp x0, x1, [x24, #ST_ID]
    bl SYM(out_quoted)
    LPUT lbl_j_lbl
    ldp x0, x1, [x24, #ST_LABEL]
    bl SYM(out_quoted)
    LPUT lbl_j_rcu
    add x23, x23, #1
    b 10b
15: LPUT lbl_j_rbr_nl
    b .lcmd_ok

20: // Rich TTY or plain text
    ldr x9, [x20, #LC_IS_RICH]
    cbz x9, 40f

    // Rich TTY (exact label_action_rich: no newlines)
    mov x23, #0
21: cmp x23, x22
    b.hs .lcmd_ok
    mov x9, #ST_SIZE
    madd x24, x23, x9, x21
    ldr x9, [x24, #ST_CHANGED]
    ldr x10, [x20, #LC_COLOR_ON]
    cbz x19, 24f
    cbz x9, 22f
    cbz x10, 215f
    LPUT lbl_r_sgr_suc
215:
    LPUT lbl_r_add_ok
    b 26f
22: cbz x10, 225f
    LPUT lbl_r_sgr_dim
225:
    LPUT lbl_r_add_ex
    b 26f
24: cbz x9, 25f
    cbz x10, 245f
    LPUT lbl_r_sgr_suc
245:
    LPUT lbl_r_rem_ok
    b 26f
25: cbz x10, 255f
    LPUT lbl_r_sgr_dim
255:
    LPUT lbl_r_rem_nf
26: ldr x10, [x20, #LC_COLOR_ON]
    cbz x10, 27f
    LPUT lbl_r_rst
27: ldp x0, x1, [x24, #ST_LABEL]
    mov x2, #0                      // plain attr
    ldr x3, [x20, #LC_COLOR_ON]
    bl lbl_out_label_styled
    cbz x19, 28f
    LPUT lbl_r_on
    b 29f
28: LPUT lbl_r_from
29: ldr x10, [x20, #LC_COLOR_ON]
    cbz x10, 30f
    LPUT lbl_r_sgr_sec
30: ldp x0, x1, [x24, #ST_ID]
    mov x2, #0
    bl SYM(out_clean)
    ldr x10, [x20, #LC_COLOR_ON]
    cbz x10, 31f
    LPUT lbl_r_rst
31: add x23, x23, #1
    b 21b

40: // Plain text
    mov x23, #0
41: cmp x23, x22
    b.hs .lcmd_ok
    mov x9, #ST_SIZE
    madd x24, x23, x9, x21
    ldr x9, [x24, #ST_CHANGED]
    cbz x19, 44f
    cbz x9, 42f
    LPUT lbl_t_add_ok1
    ldp x0, x1, [x24, #ST_LABEL]
    bl SYM(out_bytes)
    LPUT lbl_t_add_ok2
    ldp x0, x1, [x24, #ST_ID]
    bl SYM(out_bytes)
    LPUT lbl_t_nl
    b 47f
42: LPUT lbl_t_add_ex1
    ldp x0, x1, [x24, #ST_LABEL]
    bl SYM(out_bytes)
    LPUT lbl_t_add_ex2
    ldp x0, x1, [x24, #ST_ID]
    bl SYM(out_bytes)
    LPUT lbl_t_nl
    b 47f
44: cbz x9, 45f
    LPUT lbl_t_rem_ok1
    ldp x0, x1, [x24, #ST_LABEL]
    bl SYM(out_bytes)
    LPUT lbl_t_rem_ok2
    ldp x0, x1, [x24, #ST_ID]
    bl SYM(out_bytes)
    LPUT lbl_t_nl
    b 47f
45: LPUT lbl_t_rem_nf1
    ldp x0, x1, [x24, #ST_LABEL]
    bl SYM(out_bytes)
    LPUT lbl_t_rem_nf2
    ldp x0, x1, [x24, #ST_ID]
    bl SYM(out_bytes)
    LPUT lbl_t_rem_nf3
    LPUT lbl_t_nl
47: add x23, x23, #1
    b 41b

.lcmd_ok:
    mov x0, #0
    b .lcmd_ret
.lcmd_not_mine:
    mov x0, #NOT_MINE
.lcmd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 3: `br label rename OLD NEW` (DB + --no-db)
// ============================================================================

// lbl_set_val_null(x0 = DB_VAL *v). Leaf.
.p2align 2
lbl_set_val_null:
    mov x9, #DB_VAL_NULL
    str x9, [x0, #DV_TYPE]
    stp xzr, xzr, [x0, #DV_PTR]
    ret

// lbl_set_val_int(x0 = DB_VAL *v, x1 = i64 val). Leaf.
.p2align 2
lbl_set_val_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #DV_LEN]
    ret

// lbl_set_val_text(x0 = DB_VAL *v, x1 = p, x2 = n). Leaf.
.p2align 2
lbl_set_val_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// lbl_idx_op(x0 = PAGER *pg, w1 = root, x2 = DB_VAL *vals, x3 = count, x4 = is_put) -> 0 or NOT_MINE.
.p2align 2
lbl_idx_op:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..63] = STR key_rec
    mov x19, x0
    mov w20, w1
    mov x21, x4
    mov x0, x2
    mov x1, x3
    add x2, sp, #48
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    add x2, sp, #48
    cbz x21, 1f
    bl SYM(index_put)
    b 2f
1:  bl SYM(index_drop)
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lbl_label_indexes_op(x0 = PAGER *pg, x1 = const DB *db, x2 = const STR *issue_id, x3 = const STR *label, x4 = rowid, x5 = is_put) -> 0 or NOT_MINE.
.p2align 2
lbl_label_indexes_op:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..135] = DB_VAL k[3] (72B)
    mov x19, x0                     // pager
    mov x20, x1                     // db
    mov x21, x2                     // issue_id
    mov x22, x3                     // label
    mov x23, x4                     // rowid
    mov x24, x5                     // is_put

    // 1. sqlite_autoindex_labels_1: (issue_id, label, rowid)
    add x0, sp, #64
    ldp x1, x2, [x21]
    bl lbl_set_val_text
    add x0, sp, #(64 + DV_SIZE)
    ldp x1, x2, [x22]
    bl lbl_set_val_text
    add x0, sp, #(64 + 2 * DV_SIZE)
    mov x1, x23
    bl lbl_set_val_int
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_IDX_LABELS_AUTO]
    add x2, sp, #64
    mov x3, #3
    mov x4, x24
    bl lbl_idx_op
    cbnz x0, 9f

    // 2. idx_labels_label: (label, rowid)
    add x0, sp, #64
    ldp x1, x2, [x22]
    bl lbl_set_val_text
    add x0, sp, #(64 + DV_SIZE)
    mov x1, x23
    bl lbl_set_val_int
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_IDX_LABELS_LABEL]
    add x2, sp, #64
    mov x3, #2
    mov x4, x24
    bl lbl_idx_op
    cbnz x0, 9f

    // 3. idx_labels_issue: (issue_id, rowid)
    add x0, sp, #64
    ldp x1, x2, [x21]
    bl lbl_set_val_text
    add x0, sp, #(64 + DV_SIZE)
    mov x1, x23
    bl lbl_set_val_int
    mov x0, x19
    ldr w1, [x20, #DB_ROOT_IDX_LABELS_ISSUE]
    add x2, sp, #64
    mov x3, #2
    mov x4, x24
    bl lbl_idx_op
    cbnz x0, 9f

    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// lbl_fmt_rfc3339_plus(x0 = const DATE *d, x1 = STR *out): formats YYYY-MM-DDTHH:MM:SS[.frac]+00:00 in arena.
.p2align 2
lbl_fmt_rfc3339_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1                  // drop 'Z'
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, lbl_lit_utc_plus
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

// lbl_master_cb(x0 = const DB_ROW *row, x1 = LR_CTX *ctx) -> 0: locates the 4 idx_events_* rootpages.
.p2align 2
lbl_master_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..127] = DB_VAL[4] (96B)
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #4
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_lit_index
    mov x3, #5
    bl lbl_str_eq
    cbz x0, 8f

    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_idx_ev_issue
    mov x3, #16
    bl lbl_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #LR_R_EV_ISSUE]
    b 8f
1:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_idx_ev_type
    mov x3, #15
    bl lbl_str_eq
    cbz x0, 2f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #LR_R_EV_TYPE]
    b 8f
2:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_idx_ev_created
    mov x3, #21
    bl lbl_str_eq
    cbz x0, 3f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #LR_R_EV_CREATED]
    b 8f
3:  ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_idx_ev_actor
    mov x3, #16
    bl lbl_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w9, [x20, #LR_R_EV_ACTOR]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// lbl_seq_cb(x0 = const DB_ROW *row, x1 = LR_CTX *ctx) -> 0: finds sqlite_sequence row for 'events'.
.p2align 2
lbl_seq_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2] (48B)
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    ADDR x2, lbl_lit_events
    mov x3, #6
    bl lbl_str_eq
    cbz x0, 8f
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #LR_SEQ_ROWID]
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_INT)]
    str x9, [x20, #LR_SEQ_VAL]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// lbl_walk_labels_cb(x0 = const DB_ROW *row, x1 = LW_* ctx) -> 0:
// Pass 1 (LW_ITEMS == 0): marks LW_HAS_NEW[set_idx] for col1==new, counts non-tombstone rows with col1==old.
// Pass 2 (LW_ITEMS != 0): records each non-tombstone col1==old row in ascending rowid order.
.p2align 2
lbl_walk_labels_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] = DB_VAL[2] (48B)
    mov x19, x0                     // row
    mov x20, x1                     // lw
    add x1, sp, #48
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f

    // Look up issue_id in SET
    ldr x0, [x20, #LW_SET]
    ldp x1, x2, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    bl SYM(set_find)
    tbnz x0, #63, 8f                // not in SET
    mov x21, x0                     // set_idx

    // Skip tombstones
    ldr x9, [x20, #LW_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x21, x10, x9
    bl lbl_is_tombstone
    cbnz x0, 8f

    // Check col1 == old_name
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x20, #LW_OLD]
    bl lbl_str_eq
    cbz x0, 2f
    ldr x22, [x20, #LW_COUNT]
    ldr x9, [x20, #LW_ITEMS]
    cbz x9, 1f
    mov x10, #LRI_SIZE
    madd x9, x22, x10, x9
    ldr x11, [x19, #DR_ROWID]
    str x11, [x9, #LRI_ROWID]
    str x21, [x9, #LRI_SET_IDX]
    ldr x11, [x20, #LW_HAS_NEW]
    ldrb w12, [x11, x21]
    str x12, [x9, #LRI_HAS_NEW]
1:  add x22, x22, #1
    str x22, [x20, #LW_COUNT]
    b 8f

2:  // On pass 1 only, check col1 == new_name -> mark has_new[set_idx] = 1
    ldr x9, [x20, #LW_ITEMS]
    cbnz x9, 8f
    ldp x0, x1, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x20, #LW_NEW]
    bl lbl_str_eq
    cbz x0, 8f
    ldr x9, [x20, #LW_HAS_NEW]
    mov w10, #1
    strb w10, [x9, x21]
8:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// lbl_event_rename_put(x0 = WRITE_CTX *wc, x1 = LR_CTX *ctx, x2 = const STR *issue_id,
//                      x3 = const STR *comment, x4 = const STR *now_rfc, x5 = ev_rowid) -> 0 or NOT_MINE.
.p2align 2
lbl_event_rename_put:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..327]  = DB_VAL vals[11] (264B)
    // [sp, #336..351] = STR rec (16B)
    // [sp, #352..399] = DB_VAL k[2] (48B)
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    mov x21, x2                     // issue_id
    mov x22, x3                     // comment
    mov x23, x4                     // now_rfc
    mov x24, x5                     // ev_rowid

    // col 0: NULL (INTEGER PRIMARY KEY AUTOINCREMENT)
    add x0, sp, #64
    bl lbl_set_val_null
    // col 1: issue_id
    add x0, sp, #(64 + 1 * DV_SIZE)
    ldp x1, x2, [x21]
    bl lbl_set_val_text
    // col 2: "label_removed"
    add x0, sp, #(64 + 2 * DV_SIZE)
    ADDR x1, lbl_lit_ev_rem
    mov x2, #13
    bl lbl_set_val_text
    // col 3: actor
    add x0, sp, #(64 + 3 * DV_SIZE)
    ldp x1, x2, [x19, #WC_CH_ACTOR]
    bl lbl_set_val_text
    // col 4, 5: old_value = NULL, new_value = NULL
    add x0, sp, #(64 + 4 * DV_SIZE)
    bl lbl_set_val_null
    add x0, sp, #(64 + 5 * DV_SIZE)
    bl lbl_set_val_null
    // col 6: comment ("Renamed label <old> to <new>")
    add x0, sp, #(64 + 6 * DV_SIZE)
    ldp x1, x2, [x22]
    bl lbl_set_val_text
    // col 7: created_at (+00:00)
    add x0, sp, #(64 + 7 * DV_SIZE)
    ldp x1, x2, [x23]
    bl lbl_set_val_text
    // col 8..10: agent_name, harness, model = NULL
    add x0, sp, #(64 + 8 * DV_SIZE)
    bl lbl_set_val_null
    add x0, sp, #(64 + 9 * DV_SIZE)
    bl lbl_set_val_null
    add x0, sp, #(64 + 10 * DV_SIZE)
    bl lbl_set_val_null

    add x0, sp, #64
    mov x1, #11
    add x2, sp, #336
    bl SYM(record_make)

    ldr x0, [x19, #WC_CH_PAGER]
    ldr x9, [x19, #WC_CH_DB]
    ldr w1, [x9, #DB_ROOT_EVENTS]
    mov x2, x24
    add x3, sp, #336
    bl SYM(table_put)
    cbnz x0, 9f

    // 1. idx_events_issue: (issue_id, ev_rowid)
    add x0, sp, #352
    ldp x1, x2, [x21]
    bl lbl_set_val_text
    add x0, sp, #(352 + DV_SIZE)
    mov x1, x24
    bl lbl_set_val_int
    ldr x0, [x19, #WC_CH_PAGER]
    ldr w1, [x20, #LR_R_EV_ISSUE]
    add x2, sp, #352
    mov x3, #2
    mov x4, #1
    bl lbl_idx_op
    cbnz x0, 9f

    // 2. idx_events_type: ("label_removed", ev_rowid)
    add x0, sp, #352
    ADDR x1, lbl_lit_ev_rem
    mov x2, #13
    bl lbl_set_val_text
    ldr x0, [x19, #WC_CH_PAGER]
    ldr w1, [x20, #LR_R_EV_TYPE]
    add x2, sp, #352
    mov x3, #2
    mov x4, #1
    bl lbl_idx_op
    cbnz x0, 9f

    // 3. idx_events_created_at: (now_rfc, ev_rowid)
    add x0, sp, #352
    ldp x1, x2, [x23]
    bl lbl_set_val_text
    ldr x0, [x19, #WC_CH_PAGER]
    ldr w1, [x20, #LR_R_EV_CREATED]
    add x2, sp, #352
    mov x3, #2
    mov x4, #1
    bl lbl_idx_op
    cbnz x0, 9f

    // 4. idx_events_actor: (actor, ev_rowid) WHERE actor != ''
    ldp x1, x2, [x19, #WC_CH_ACTOR]
    cbz x2, 8f
    add x0, sp, #352
    bl lbl_set_val_text
    ldr x0, [x19, #WC_CH_PAGER]
    ldr w1, [x20, #LR_R_EV_ACTOR]
    add x2, sp, #352
    mov x3, #2
    mov x4, #1
    bl lbl_idx_op
    cbnz x0, 9f

8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// lbl_rebuild_renamed_labels(x0 = ISSUE *after, x1 = const STR *old_name, x2 = const STR *new_name):
// Builds sorted unique labels with old_name removed and new_name inserted.
.p2align 2
lbl_rebuild_renamed_labels:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = u64 new_cnt
    mov x19, x0                     // after
    mov x20, x1                     // old_name
    mov x21, x2                     // new_name
    ldr w22, [x19, #I_NLABELS]
    add x0, x22, #1
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // new_arr
    str xzr, [sp, #64]
    ldr x24, [x19, #I_LABELS]
1:  cbz w22, 3f
    mov x0, x24
    mov x1, x20
    bl SYM(k_compare)
    cbz x0, 2f                      // skip old_name
    mov x0, x23
    add x1, sp, #64
    mov x2, x24
    bl lbl_insert_sorted
2:  add x24, x24, #16
    sub w22, w22, #1
    b 1b
3:  mov x0, x23
    add x1, sp, #64
    mov x2, x21
    bl lbl_insert_sorted
    ldr x9, [sp, #64]
    str x23, [x19, #I_LABELS]
    str w9, [x19, #I_NLABELS]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lbl_rename_cb(x0 = WRITE_CTX *wc, x1 = LR_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
lbl_rename_cb:
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  = LW_* walk ctx (64B)
    // [sp, #160..223] = STR parts[4] (64B)
    // [sp, #224..239] = STR ev_comment (16B)
    // [sp, #240..255] = STR now_rfc (16B)
    // [sp, #256..263] = i64 ev_seq / tmp_last
    // [sp, #264..311] = DB_VAL[2] (48B)
    // [sp, #312..327] = STR rec (16B)
    // [sp, #328]      = const ISSUE **after_ptrs
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    // label rename never updates last-touched
    stp xzr, xzr, [x19, #WC_TOUCHED]

    // 1. Validate old_name and new_name
    ldp x0, x1, [x20, #LR_OLD]
    bl lbl_check_label
    cbnz x0, .lrc_ret
    ldp x0, x1, [x20, #LR_NEW]
    bl lbl_check_label
    cbnz x0, .lrc_ret

    // 2. Same name -> no-op
    ldp x0, x1, [x20, #LR_OLD]
    ldp x2, x3, [x20, #LR_NEW]
    bl lbl_str_eq
    cbz x0, 10f
    mov x9, #1
    str x9, [x20, #LR_IS_SAME]
    str xzr, [x20, #LR_AFFECTED]
    str xzr, [x19, #WC_CHANGED]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .lrc_ret

10: ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, .lrc_nodb

    // ---- DB mode rename ----
    // 3. Locate the 4 idx_events_* rootpages in sqlite_master
    ldr x0, [x19, #WC_CH_DB]
    mov w1, #1
    ADDR x2, lbl_master_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, .lrc_not_mine
    ldr w9, [x20, #LR_R_EV_ISSUE]
    cbz w9, .lrc_not_mine
    ldr w9, [x20, #LR_R_EV_TYPE]
    cbz w9, .lrc_not_mine
    ldr w9, [x20, #LR_R_EV_CREATED]
    cbz w9, .lrc_not_mine
    ldr w9, [x20, #LR_R_EV_ACTOR]
    cbz w9, .lrc_not_mine

    // 4. Pass 1 walk over `labels` table: count matching old_name rows & build has_new_map[set->count]
    ldr x21, [x19, #WC_SET]
    ldr x0, [x21, #S_COUNT]
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x21, [sp, #(96 + LW_SET)]
    ldp x9, x10, [x20, #LR_OLD]
    stp x9, x10, [sp, #(96 + LW_OLD)]
    ldp x9, x10, [x20, #LR_NEW]
    stp x9, x10, [sp, #(96 + LW_NEW)]
    str x0, [sp, #(96 + LW_HAS_NEW)]
    str xzr, [sp, #(96 + LW_ITEMS)]
    str xzr, [sp, #(96 + LW_COUNT)]

    ldr x0, [x19, #WC_CH_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ADDR x2, lbl_walk_labels_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, .lrc_not_mine

    ldr x22, [sp, #(96 + LW_COUNT)] // affected count
    str x22, [x20, #LR_AFFECTED]
    cbnz x22, 12f
    str xzr, [x19, #WC_CHANGED]
    str xzr, [x19, #WC_NCHANGED]
    mov x0, #0
    b .lrc_ret

12: // Pass 2 walk over `labels`: fill items[0..affected) in ascending rowid order
    mov x9, #LRI_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // LR_ITEM *items
    str x23, [sp, #(96 + LW_ITEMS)]
    str xzr, [sp, #(96 + LW_COUNT)]

    ldr x0, [x19, #WC_CH_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ADDR x2, lbl_walk_labels_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, .lrc_not_mine
    ldr x9, [sp, #(96 + LW_COUNT)]
    cmp x9, x22
    b.ne .lrc_not_mine

    // 5. Hydrate all before & after ISSUEs BEFORE modifying any DB page
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #328]              // after_ptrs
    mov x24, x0
    mov x25, #0
14: cmp x25, x22
    b.hs 16f
    mov x9, #LRI_SIZE
    madd x26, x25, x9, x23          // LR_ITEM *it
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0                     // after
    mov x0, x19
    ldr x1, [x26, #LRI_SET_IDX]
    mov x2, x27
    bl lbl_load_full_issue
    cbnz x0, .lrc_not_mine
    mov x0, x27
    mov x1, x28
    bl lbl_copy_issue
    mov x0, x28
    add x1, x20, #LR_OLD
    add x2, x20, #LR_NEW
    bl lbl_rebuild_renamed_labels
    mov x0, x28
    add x1, x19, #WC_CH_NOW
    bl lbl_set_updated_now
    str x27, [x26, #LRI_BEFORE]
    str x28, [x26, #LRI_AFTER]
    str x28, [x24, x25, lsl #3]
    add x25, x25, #1
    b 14b

16: // 6. Read initial events max rowid & sqlite_sequence BEFORE mutating events
    ldr x0, [x19, #WC_CH_PAGER]
    ldr x9, [x19, #WC_CH_DB]
    ldr w1, [x9, #DB_ROOT_EVENTS]
    add x2, sp, #256
    bl SYM(table_last)
    cbnz x0, .lrc_not_mine
    ldr x0, [x19, #WC_CH_DB]
    ldr w1, [x0, #DB_ROOT_SEQUENCE]
    ADDR x2, lbl_seq_cb
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, .lrc_not_mine
    ldr x9, [sp, #256]              // max events rowid
    ldr x10, [x20, #LR_SEQ_VAL]
    cmp x10, x9
    csel x9, x10, x9, gt
    tbnz x9, #63, .lrc_not_mine
    str x9, [sp, #256]              // current ev_seq

    // 7. Build event comment ("Renamed label <old> to <new>") and now_rfc (+00:00)
    ADDR x9, lbl_ev_ren1
    mov x10, #lbl_ev_ren1_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #LR_OLD]
    stp x9, x10, [sp, #176]
    ADDR x9, lbl_ev_ren2
    mov x10, #lbl_ev_ren2_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x20, #LR_NEW]
    stp x9, x10, [sp, #208]
    add x0, sp, #160
    mov x1, #4
    add x2, sp, #224
    bl lbl_cat

    add x0, x19, #WC_CH_NOW
    add x1, sp, #240
    bl lbl_fmt_rfc3339_plus

    // 8. Allocate empty WISH so change_issue updates issues + dirty_issues without touching labels/events
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #WC_CH_WISH]

    // 9. Apply per affected issue in ascending label rowid order
    mov x25, #0
18: cmp x25, x22
    b.hs 22f
    mov x9, #LRI_SIZE
    madd x26, x25, x9, x23          // LR_ITEM *it
    ldr x27, [x26, #LRI_AFTER]

    // 9a. Update issues row + 17 indexes + dirty_issues
    add x0, x19, #WC_CHANGE
    ldr x1, [x26, #LRI_BEFORE]
    mov x2, x27
    bl SYM(change_issue)
    cbnz x0, .lrc_not_mine

    // 9b. Drop old 3 label index entries for (issue_id, old_name, rowid)
    ldr x0, [x19, #WC_CH_PAGER]
    ldr x1, [x19, #WC_CH_DB]
    add x2, x27, #I_ID
    add x3, x20, #LR_OLD
    ldr x4, [x26, #LRI_ROWID]
    mov x5, #0
    bl lbl_label_indexes_op
    cbnz x0, .lrc_not_mine

    ldr x9, [x26, #LRI_HAS_NEW]
    cbz x9, 19f
    // Already had new_name: drop the old label row
    ldr x0, [x19, #WC_CH_PAGER]
    ldr x10, [x19, #WC_CH_DB]
    ldr w1, [x10, #DB_ROOT_LABELS]
    ldr x2, [x26, #LRI_ROWID]
    bl SYM(table_drop)
    cbnz x0, .lrc_not_mine
    b 20f

19: // Did not have new_name: update label row IN PLACE at same rowid + insert new 3 index entries
    add x0, sp, #264
    ldp x1, x2, [x27, #I_ID]
    bl lbl_set_val_text
    add x0, sp, #(264 + DV_SIZE)
    ldp x1, x2, [x20, #LR_NEW]
    bl lbl_set_val_text
    add x0, sp, #264
    mov x1, #2
    add x2, sp, #312
    bl SYM(record_make)
    ldr x0, [x19, #WC_CH_PAGER]
    ldr x10, [x19, #WC_CH_DB]
    ldr w1, [x10, #DB_ROOT_LABELS]
    ldr x2, [x26, #LRI_ROWID]
    add x3, sp, #312
    bl SYM(table_put)
    cbnz x0, .lrc_not_mine

    ldr x0, [x19, #WC_CH_PAGER]
    ldr x1, [x19, #WC_CH_DB]
    add x2, x27, #I_ID
    add x3, x20, #LR_NEW
    ldr x4, [x26, #LRI_ROWID]
    mov x5, #1
    bl lbl_label_indexes_op
    cbnz x0, .lrc_not_mine

20: // 9c. Insert `label_removed` event ("Renamed label <old> to <new>")
    ldr x28, [sp, #256]
    mov x9, #0x7fffffffffffffff
    cmp x28, x9
    b.hs .lrc_not_mine
    add x28, x28, #1
    str x28, [sp, #256]
    mov x0, x19
    mov x1, x20
    add x2, x27, #I_ID
    add x3, sp, #224
    add x4, sp, #240
    mov x5, x28
    bl lbl_event_rename_put
    cbnz x0, .lrc_not_mine

    add x25, x25, #1
    b 18b

22: // 10. Update sqlite_sequence for 'events' once
    add x0, sp, #264
    ADDR x1, lbl_lit_events
    mov x2, #6
    bl lbl_set_val_text
    add x0, sp, #(264 + DV_SIZE)
    ldr x1, [sp, #256]
    bl lbl_set_val_int
    add x0, sp, #264
    mov x1, #2
    add x2, sp, #312
    bl SYM(record_make)

    ldr x26, [x20, #LR_SEQ_ROWID]
    cbnz x26, 23f
    ldr x0, [x19, #WC_CH_PAGER]
    ldr x9, [x19, #WC_CH_DB]
    ldr w1, [x9, #DB_ROOT_SEQUENCE]
    add x2, sp, #256
    bl SYM(table_last)
    cbnz x0, .lrc_not_mine
    ldr x26, [sp, #256]
    add x26, x26, #1
23: ldr x0, [x19, #WC_CH_PAGER]
    ldr x9, [x19, #WC_CH_DB]
    ldr w1, [x9, #DB_ROOT_SEQUENCE]
    mov x2, x26
    add x3, sp, #312
    bl SYM(table_put)
    cbnz x0, .lrc_not_mine

    str xzr, [x19, #WC_CH_WISH]
    ldr x9, [sp, #328]
    str x9, [x19, #WC_CHANGED]
    str x22, [x19, #WC_NCHANGED]
    mov x0, #0
    b .lrc_ret

.lrc_nodb:
    // ---- --no-db mode rename: scan SET for non-tombstone issues containing old_name ----
    ldr x21, [x19, #WC_SET]
    ldp x22, x23, [x21, #S_ISSUES]  // issues, count
    lsl x0, x23, #3
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x24, x0                     // after_ptrs
    mov x25, #0                     // affected
    mov x26, #0                     // i = 0..count-1
30: cmp x26, x23
    b.hs 35f
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x22          // &issues[i]
    mov x0, x27
    bl lbl_is_tombstone
    cbnz x0, 34f
    ldr x0, [x27, #I_LABELS]
    ldr w1, [x27, #I_NLABELS]
    add x2, x20, #LR_OLD
    bl lbl_has_label
    cbz x0, 34f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    mov x0, x27
    mov x1, x28
    bl lbl_copy_issue
    mov x0, x28
    add x1, x20, #LR_OLD
    add x2, x20, #LR_NEW
    bl lbl_rebuild_renamed_labels
    mov x0, x28
    add x1, x19, #WC_CH_NOW
    bl lbl_set_updated_now
    str x28, [x24, x25, lsl #3]
    add x25, x25, #1
34: add x26, x26, #1
    b 30b
35: str x25, [x20, #LR_AFFECTED]
    str x24, [x19, #WC_CHANGED]
    str x25, [x19, #WC_NCHANGED]
    mov x0, #0
    b .lrc_ret

.lrc_not_mine:
    mov x0, #NOT_MINE
.lrc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret

// lbl_cmd_rename(void) -> exit status or NOT_MINE.
.p2align 2
lbl_cmd_rename:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]

    mov x0, #LR_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // LR_CTX *ctx

    mov x0, #CMD_LABEL_RENAME
    add x1, x19, #LR_LINE
    bl SYM(line_command)
    cbnz x0, .lren_not_mine

    ldr w9, [x19, #(LR_LINE + L_NWORDS)]
    cmp w9, #2
    b.ne .lren_not_mine
    ldr x20, [x19, #(LR_LINE + L_WORDS)]
    ldr x21, [x20]
    mov x0, x21
    bl lbl_c_len
    stp x21, x0, [x19, #LR_OLD]
    ldr x21, [x20, #8]
    mov x0, x21
    bl lbl_c_len
    stp x21, x0, [x19, #LR_NEW]

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    ubfx x11, x10, #0, #1
    str x11, [x19, #LR_IS_JSON]
    mov x12, #0
    cbnz x11, 1f
    ubfx x12, x10, #2, #1
1:  str x12, [x19, #LR_IS_QUIET]

    add x0, x19, #LR_SETUP
    bl SYM(setup_open)
    cbnz x0, .lren_not_mine

    ldr x9, [x19, #LR_IS_JSON]
    ldr x10, [x19, #LR_IS_QUIET]
    orr x9, x9, x10
    cbnz x9, 2f
    add x0, x19, #LR_IS_RICH
    add x1, x19, #LR_COLOR_ON
    bl lbl_tty_mode
    cbnz x0, .lren_not_mine

2:  add x0, x19, #LR_SETUP
    mov x1, #0
    ADDR x2, lbl_rename_cb
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .lren_ret

    // ---- Render output ----
    ldr x9, [x19, #LR_IS_QUIET]
    cbnz x9, .lren_ok

    ldr x9, [x19, #LR_IS_JSON]
    cbz x9, 20f

    // JSON: {"old_name":"...","new_name":"...","affected_issues":N}\n
    LPUT lbl_j_ren_old
    ldp x0, x1, [x19, #LR_OLD]
    bl SYM(out_quoted)
    LPUT lbl_j_ren_new
    ldp x0, x1, [x19, #LR_NEW]
    bl SYM(out_quoted)
    LPUT lbl_j_ren_aff
    ldr x0, [x19, #LR_AFFECTED]
    bl SYM(out_u64)
    LPUT lbl_j_rcu_nl
    b .lren_ok

20: ldr x9, [x19, #LR_IS_RICH]
    cbz x9, 40f

    // Rich TTY (exact label_rename_rich: no newline)
    ldr x20, [x19, #LR_COLOR_ON]
    ldr x9, [x19, #LR_IS_SAME]
    cbz x9, 24f
    cbz x20, 21f
    LPUT lbl_r_sgr_dim
21: LPUT lbl_r_info
    cbz x20, 22f
    LPUT lbl_r_rst
22: LPUT lbl_r_label_sp
    ldp x0, x1, [x19, #LR_OLD]
    mov x2, #0
    mov x3, x20
    bl lbl_out_label_styled
    cbz x20, 23f
    LPUT lbl_r_sgr_dim
23: LPUT lbl_r_same_tail
    cbz x20, .lren_ok
    LPUT lbl_r_rst
    b .lren_ok

24: ldr x21, [x19, #LR_AFFECTED]
    cbnz x21, 28f
    cbz x20, 25f
    LPUT lbl_r_sgr_wrn
25: LPUT lbl_r_warn
    cbz x20, 26f
    LPUT lbl_r_rst
26: LPUT lbl_r_label_sp
    ldp x0, x1, [x19, #LR_OLD]
    mov x2, #0
    mov x3, x20
    bl lbl_out_label_styled
    cbz x20, 27f
    LPUT lbl_r_sgr_dim
27: LPUT lbl_r_zero_tail
    cbz x20, .lren_ok
    LPUT lbl_r_rst
    b .lren_ok

28: cbz x20, 29f
    LPUT lbl_r_sgr_suc
29: LPUT lbl_r_chk
    cbz x20, 30f
    LPUT lbl_r_rst
30: LPUT lbl_r_renamed
    ldp x0, x1, [x19, #LR_OLD]
    mov x2, #2                      // dim + fg
    mov x3, x20
    bl lbl_out_label_styled
    LPUT lbl_r_arrow
    ldp x0, x1, [x19, #LR_NEW]
    mov x2, #1                      // bold + fg
    mov x3, x20
    bl lbl_out_label_styled
    cbz x20, 31f
    LPUT lbl_r_sgr_dim
31: LPUT lbl_r_on
    mov x0, x21
    bl SYM(out_u64)
    LPUT lbl_t_ren_iss
    cmp x21, #1
    b.eq 32f
    LPUT lbl_t_s
32: cbz x20, .lren_ok
    LPUT lbl_r_rst
    b .lren_ok

40: // Plain text
    ldr x9, [x19, #LR_IS_SAME]
    cbz x9, 42f
    LPUT lbl_t_ren_pre
    ldp x0, x1, [x19, #LR_OLD]
    bl SYM(out_bytes)
    LPUT lbl_t_ren_same
    b .lren_ok
42: ldr x21, [x19, #LR_AFFECTED]
    cbnz x21, 44f
    LPUT lbl_t_ren_pre
    ldp x0, x1, [x19, #LR_OLD]
    bl SYM(out_bytes)
    LPUT lbl_t_ren_zero
    b .lren_ok
44: LPUT lbl_t_ren_ok1
    ldp x0, x1, [x19, #LR_OLD]
    bl SYM(out_bytes)
    LPUT lbl_t_ren_ok2
    ldp x0, x1, [x19, #LR_NEW]
    bl SYM(out_bytes)
    LPUT lbl_t_ren_ok3
    mov x0, x21
    bl SYM(out_u64)
    LPUT lbl_t_ren_iss
    cmp x21, #1
    b.eq 45f
    LPUT lbl_t_s
45: LPUT lbl_t_nl

.lren_ok:
    mov x0, #0
    b .lren_ret
.lren_not_mine:
    mov x0, #NOT_MINE
.lren_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// SECTION 4: Top-level dispatcher `cmd_label`
// ============================================================================

// int64_t cmd_label(void): dispatches `br label add|remove|rename` (other subcommands return NOT_MINE).
FN(cmd_label)
    stp x29, x30, [sp, #-16]!
    mov x29, sp

    ADDR x0, lbl_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 9f

1:  bl SYM(line_cmd_id)
    cmp x0, #CMD_LABEL_ADD
    b.ne 2f
    mov x0, #1
    bl lbl_cmd_change
    b 10f
2:  cmp x0, #CMD_LABEL_REMOVE
    b.ne 3f
    mov x0, #0
    bl lbl_cmd_change
    b 10f
3:  cmp x0, #CMD_LABEL_RENAME
    b.ne 4f
    bl lbl_cmd_rename
    b 10f
4:  cmp x0, #CMD_LABEL_LIST
    b.ne 5f
    bl SYM(cmd_label_list)
    b 10f
5:  cmp x0, #CMD_LABEL_LIST_ALL
    b.ne 9f
    bl SYM(cmd_label_list_all)
    b 10f

9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #16
    ret
END(cmd_label)

NOTE_STACK
