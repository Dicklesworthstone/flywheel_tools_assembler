// cmd_query.S (arm64): `br query save` and `br query delete` (SPEC.md S34.10, S53.6-S53.7; lane 5).
// Stores named reusable list filters in the SQLite `config` table (+ `idx_config_key`) under key "saved_query:<name>".
// Never modifies issues, dirty_issues, blocked_issues_cache, issues.jsonl, last-touched, or .sync.lock.
// `query run` and `query list` return NOT_MINE (handled elsewhere).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

// Output modes resolved for query save / query delete (ignoring ListArgs --format)
#define CQ_OUT_TEXT   0
#define CQ_OUT_JSON   1
#define CQ_OUT_TOON   2
#define CQ_OUT_QUIET  3

// SavedQuery DB walk collector (32 bytes)
#define CQW_KEY       0       // STR full_key ("saved_query:" + trimmed_name)
#define CQW_IDS       16      // int64_t *rowids
#define CQW_COUNT     24      // u64 count
#define CQW_CAP       32      // u64 cap
#define CQW_SIZE      40

// Main work frame allocated in arena (CQ_SIZE)
#define CQ_IS_SAVE    0       // u64: 1=save, 0=delete
#define CQ_OUT_MODE   8       // u64: CQ_OUT_*
#define CQ_IS_NO_DB   16      // u64: 1 if --no-db / config no_db
#define CQ_RAW_NAME   24      // STR raw positional <NAME>
#define CQ_NAME       40      // STR trimmed <NAME>
#define CQ_KEY        56      // STR "saved_query:" + trimmed <NAME>
#define CQ_DESC       72      // STR description (p == 0 if absent; p != 0 && n == 0 if --description "")
#define CQ_HAS_DESC   88      // u64: 1 if --description/-d was provided
#define CQ_JSON_VAL   96      // STR serialized SavedQuery JSON
#define CQ_LINE       112     // LINE (L_SIZE = 48)
#define CQ_SETUP      160     // SETUP (SU_SIZE = 192)
#define CQ_HOLD       352     // HOLD (H_SIZE = 128)
#define CQ_DB         480     // DB (DB_SIZE = 320)
#define CQ_PAGER      800     // PAGER (PG_SIZE = 320)
#define CQ_WALK       1120    // CQW (40 -> pad to 48)
#define CQ_RICH       1168    // i64: rich_mode() result pre-checked before pager_commit
#define CQ_SIZE       1184

RODATA
cq_env_rust_log:  .asciz "RUST_LOG="
cq_env_br_fmt:    .asciz "BR_OUTPUT_FORMAT="
cq_env_toon_def:  .asciz "TOON_DEFAULT_FORMAT="

cq_f_no_db:       .asciz "no_db"
cq_f_name:        .asciz "name"
cq_f_query:       .asciz "query"
cq_f_sort:        .asciz "sort"

TEXT_LIT cq_pfx_sq,       "saved_query:"
TEXT_LIT cq_e_no_db,      "--no-db is not supported for query commands because saved queries are stored only in the database"
TEXT_LIT cq_e_empty,      "Query name cannot be empty"
TEXT_LIT cq_e_badchar,    "Query name cannot contain ':' or '/'"
TEXT_LIT cq_e_q1,         "Query '"
TEXT_LIT cq_e_exists2,    "' already exists. Delete it first to replace."
TEXT_LIT cq_e_notfound2,  "' not found"
TEXT_LIT cq_e_sort1,      "invalid sort field '"
TEXT_LIT cq_e_sq,         "'"

// Action JSON output templates
TEXT_LIT cq_j_act1,       "{\"status\":\"ok\",\"name\":"
TEXT_LIT cq_j_saved,      ",\"action\":\"saved\"}\n"
TEXT_LIT cq_j_deleted,    ",\"action\":\"deleted\"}\n"

// Plain text output templates
TEXT_LIT cq_t_saved1,     "Saved query '"
TEXT_LIT cq_t_deleted1,   "Deleted query '"
TEXT_LIT cq_t_end,        "'\n"

// Rich TTY panel templates
TEXT_LIT cq_r_check,      "\xe2\x9c\x93 "
TEXT_LIT cq_r_saved,      "Saved query "
TEXT_LIT cq_r_deleted,    "Deleted query "
TEXT_LIT cq_r_title_save, "Query Saved"
TEXT_LIT cq_r_title_del,  "Query Deleted"
TEXT_LIT cq_r_indent,     "  "
TEXT_LIT cq_r_nl,         "\n"

// SavedQuery / SavedFilters JSON key literals
TEXT_LIT cq_k_name,       "{\"name\":"
TEXT_LIT cq_k_desc,       ",\"description\":"
TEXT_LIT cq_k_created,    ",\"created_at\":\""
TEXT_LIT cq_k_filters,    "\",\"filters\":{"
TEXT_LIT cq_k_end,        "}}"
TEXT_LIT cq_k_status,     "\"status\":"
TEXT_LIT cq_k_type,       "\"type_\":"
TEXT_LIT cq_k_assignee,   "\"assignee\":"
TEXT_LIT cq_k_unassigned, "\"unassigned\":true"
TEXT_LIT cq_k_id,         "\"id\":"
TEXT_LIT cq_k_label,      "\"label\":"
TEXT_LIT cq_k_label_any,  "\"label_any\":"
TEXT_LIT cq_k_excl_label, "\"exclude_label\":"
TEXT_LIT cq_k_priority,   "\"priority\":"
TEXT_LIT cq_k_pmin,       "\"priority_min\":"
TEXT_LIT cq_k_pmax,       "\"priority_max\":"
TEXT_LIT cq_k_title_c,    "\"title_contains\":"
TEXT_LIT cq_k_desc_c,     "\"desc_contains\":"
TEXT_LIT cq_k_notes_c,    "\"notes_contains\":"
TEXT_LIT cq_k_all,        "\"all\":true"
TEXT_LIT cq_k_limit,      "\"limit\":"
TEXT_LIT cq_k_offset,     "\"offset\":"
TEXT_LIT cq_k_sort,       "\"sort\":"
TEXT_LIT cq_k_reverse,    "\"reverse\":true"
TEXT_LIT cq_k_deferred,   "\"deferred\":true"
TEXT_LIT cq_k_overdue,    "\"overdue\":true"
TEXT_LIT cq_ch_comma,     ","
TEXT_LIT cq_ch_lbr,       "["
TEXT_LIT cq_ch_rbr,       "]"

// Format env words (ASCII case-insensitive)
TEXT_LIT cq_w_json,       "json"
TEXT_LIT cq_w_toon,       "toon"
TEXT_LIT cq_w_text,       "text"
TEXT_LIT cq_w_plain,      "plain"
TEXT_LIT cq_w_csv,        "csv"

// Valid --sort keys (case-sensitive)
TEXT_LIT cq_sk_priority,  "priority"
TEXT_LIT cq_sk_created_a, "created_at"
TEXT_LIT cq_sk_updated_a, "updated_at"
TEXT_LIT cq_sk_title,     "title"
TEXT_LIT cq_sk_created,   "created"
TEXT_LIT cq_sk_updated,   "updated"

// SavedFilters field table: { u64 kind (0=vec, 1=opt_str, 2=opt_u64, 3=bool), u64 slot, const char *lit, u64 lit_len }
#define CQF_VEC   0
#define CQF_STR   1
#define CQF_U64   2
#define CQF_BOOL  3
RELRO
.p2align 3
cq_filter_tbl:
    .quad CQF_VEC,  OPT_STATUS,         cq_k_status,     cq_k_status_len
    .quad CQF_VEC,  OPT_TYPE,           cq_k_type,       cq_k_type_len
    .quad CQF_STR,  OPT_ASSIGNEE,       cq_k_assignee,   cq_k_assignee_len
    .quad CQF_BOOL, OPT_UNASSIGNED,     cq_k_unassigned, cq_k_unassigned_len
    .quad CQF_VEC,  OPT_ID,             cq_k_id,         cq_k_id_len
    .quad CQF_VEC,  OPT_LABEL,          cq_k_label,      cq_k_label_len
    .quad CQF_VEC,  OPT_LABEL_ANY,      cq_k_label_any,  cq_k_label_any_len
    .quad CQF_VEC,  OPT_EXCLUDE_LABEL,  cq_k_excl_label, cq_k_excl_label_len
    .quad CQF_VEC,  OPT_PRIORITY,       cq_k_priority,   cq_k_priority_len
    .quad CQF_U64,  OPT_PRIORITY_MIN,   cq_k_pmin,       cq_k_pmin_len
    .quad CQF_U64,  OPT_PRIORITY_MAX,   cq_k_pmax,       cq_k_pmax_len
    .quad CQF_STR,  OPT_TITLE_CONTAINS, cq_k_title_c,    cq_k_title_c_len
    .quad CQF_STR,  OPT_DESC_CONTAINS,  cq_k_desc_c,     cq_k_desc_c_len
    .quad CQF_STR,  OPT_NOTES_CONTAINS, cq_k_notes_c,    cq_k_notes_c_len
    .quad CQF_BOOL, OPT_ALL,            cq_k_all,        cq_k_all_len
    .quad CQF_U64,  OPT_LIMIT,          cq_k_limit,      cq_k_limit_len
    .quad CQF_U64,  OPT_OFFSET,         cq_k_offset,     cq_k_offset_len
    .quad CQF_STR,  OPT_SORT,           cq_k_sort,       cq_k_sort_len
    .quad CQF_BOOL, OPT_REVERSE,        cq_k_reverse,    cq_k_reverse_len
    .quad CQF_BOOL, OPT_DEFERRED,       cq_k_deferred,   cq_k_deferred_len
    .quad CQF_BOOL, OPT_OVERDUE,        cq_k_overdue,    cq_k_overdue_len
    .quad 0, 0, 0, 0

TEXT

// cq_c_len(x0 = const char *s) -> x0 = length. Clobbers x1, w2.
.p2align 2
cq_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// cq_eq_ci(x0 = p, x1 = n, x2 = lower_lit, x3 = lit_len) -> 1 if ASCII case-insensitive equal, else 0.
.p2align 2
cq_eq_ci:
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

// cq_env_fmt_word(x0 = const char *env_name) -> 0 absent/unknown, 1 text/plain/csv, 2 json, 4 toon.
.p2align 2
cq_env_fmt_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR val
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl cq_c_len
    stp x19, x0, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x19, x20, [sp, #32]
    cbz x20, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, cq_w_json
    mov x3, #cq_w_json_len
    bl cq_eq_ci
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, cq_w_toon
    mov x3, #cq_w_toon_len
    bl cq_eq_ci
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, cq_w_text
    mov x3, #cq_w_text_len
    bl cq_eq_ci
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, cq_w_plain
    mov x3, #cq_w_plain_len
    bl cq_eq_ci
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, cq_w_csv
    mov x3, #cq_w_csv_len
    bl cq_eq_ci
    cbnz x0, 1f
9:  mov x0, #0
    b 10f
1:  mov x0, #1
    b 10f
2:  mov x0, #2
    b 10f
4:  mov x0, #4
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cq_parse_u64(x0 = const char *cstr) -> x0 = parsed u64 (skips optional leading '+').
.p2align 2
cq_parse_u64:
    mov x1, #0
    ldrb w2, [x0]
    cmp w2, #'+'
    b.ne 1f
    add x0, x0, #1
1:  ldrb w2, [x0], #1
    cbz w2, 2f
    sub w2, w2, #'0'
    cmp w2, #9
    b.hi 2f
    mov x3, #10
    mul x1, x1, x3
    add x1, x1, x2
    b 1b
2:  mov x0, x1
    ret

// cq_parse_priority(x0 = const uint8_t *p, x1 = uint64_t n, x2 = int64_t *val_out, x3 = STR *err_out) -> 0 ok, 1 err.
// Exact Priority::from_str (br v0.7.6 src/model/mod.rs:177-190):
//   s = raw.trim().to_uppercase(); val = s.strip_prefix('P').unwrap_or(&s);
//   val.parse::<i32>(): Ok(0..=4) -> ok; Ok(p) -> err(p.to_string()); Err -> err(val).
.p2align 2
cq_parse_priority:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]  = STR trimmed
    // [sp, #80..95]  = STR upper / val
    mov x19, x2                     // val_out
    mov x20, x3                     // err_out
    stp x0, x1, [sp, #64]
    add x0, sp, #64
    bl SYM(text_trim)
    add x0, sp, #64
    add x1, sp, #80
    bl SYM(text_upper)
    ldp x21, x22, [sp, #80]         // val.p, val.n
    cbz x22, .cpp_bad_str
    ldrb w9, [x21]
    cmp w9, #'P'
    b.ne 1f
    add x21, x21, #1
    sub x22, x22, #1
    stp x21, x22, [sp, #80]
    cbz x22, .cpp_bad_str
1:  // Parse val[0..x22] as Rust i32::from_str
    mov x9, #0                      // idx
    mov x23, #0                     // neg = 0
    ldrb w10, [x21]
    cmp w10, #'-'
    b.ne 12f
    mov x23, #1
    add x9, x9, #1
    b 15f
12: cmp w10, #'+'
    b.ne 15f
    add x9, x9, #1
15: cmp x9, x22
    b.hs .cpp_bad_str               // no digits
    mov x24, #0                     // acc (u64)
    movz x12, #0x0000
    movk x12, #0x8000, lsl #16      // 2147483648 (0x80000000)
    movz x13, #0xffff
    movk x13, #0x7fff, lsl #16      // 2147483647 (0x7fffffff)
    cmp x23, #0
    csel x14, x12, x13, ne          // max magnitude
2:  cmp x9, x22
    b.hs 3f
    ldrb w10, [x21, x9]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi .cpp_bad_str
    mov x11, #10
    mul x24, x24, x11
    add x24, x24, x10
    cmp x24, x14
    b.hi .cpp_bad_str               // overflows i32 -> Err(_) -> return val
    add x9, x9, #1
    b 2b
3:  // Signed value in x24
    cbz x23, 35f
    neg x24, x24
35: tbnz x24, #63, .cpp_bad_num     // < 0
    cmp x24, #4
    b.hi .cpp_bad_num               // > 4
    str x24, [x19]
    mov x0, #0
    b .cpp_ret

.cpp_bad_num:
    // Format p.to_string() via out_i64 + out_taken
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    mov x0, x24
    bl SYM(out_i64)
    mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    mov x0, #1
    b .cpp_ret

.cpp_bad_str:
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x20]
    mov x0, #1
.cpp_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cq_check_priorities(x0 = const LINE *line, x1 = STR *err_out) -> 0 ok, 1 invalid (*err_out set).
// Exact parse_priority_filter (br v0.7.6 src/validation/mod.rs:38-66).
.p2align 2
cq_check_priorities:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = const char **vals
    // [sp, #104..119] = STR tok
    // [sp, #120..135] = STR low
    // [sp, #136..151] = STR high
    // [sp, #152]      = int64_t p_lo / tmp
    mov x19, x1                     // err_out
    mov w1, #OPT_PRIORITY
    add x2, sp, #96
    bl SYM(line_values)
    mov x20, x0                     // nvals
    ldr x21, [sp, #96]              // vals
    mov x22, #0                     // i = 0..nvals-1
1:  cmp x22, x20
    b.hs 80f
    ldr x23, [x21, x22, lsl #3]     // cstr
    mov x0, x23
    bl cq_c_len
    add x24, x23, x0                // end
2:  // Find next ',' or end
    mov x25, x23
3:  cmp x25, x24
    b.hs 4f
    ldrb w9, [x25]
    cmp w9, #','
    b.eq 4f
    add x25, x25, #1
    b 3b
4:  sub x9, x25, x23
    stp x23, x9, [sp, #104]
    add x0, sp, #104
    bl SYM(text_trim)
    ldp x26, x27, [sp, #104]        // tok.p, tok.n
    cbz x27, 7f
    // Look for first '-' in tok[0..x27]
    mov x28, #0
5:  cmp x28, x27
    b.hs 6f                         // no '-'
    ldrb w9, [x26, x28]
    cmp w9, #'-'
    b.eq 55f
    add x28, x28, #1
    b 5b
55: // Split at dash: low = tok[0..x28], high = tok[x28+1..x27]; check both trimmed non-empty
    stp x26, x28, [sp, #120]
    add x0, sp, #120
    bl SYM(text_trim)
    ldr x9, [sp, #128]
    cbz x9, 6f
    add x9, x26, x28
    add x9, x9, #1
    sub x10, x27, x28
    sub x10, x10, #1
    stp x9, x10, [sp, #136]
    add x0, sp, #136
    bl SYM(text_trim)
    ldr x9, [sp, #144]
    cbz x9, 6f
    // Both low and high non-empty: parse low, parse high, check low <= high
    mov x0, x26
    mov x1, x28
    add x2, sp, #152
    mov x3, x19
    bl cq_parse_priority
    cbnz x0, 90f
    ldr x28, [sp, #152]             // save p_lo in x28 (dash idx no longer needed? Wait: use [sp, #136..144]!)
    ldp x0, x1, [sp, #136]          // trimmed high (same as raw high since cq_parse_priority trims)
    add x2, sp, #152
    mov x3, x19
    bl cq_parse_priority
    cbnz x0, 90f
    ldr x9, [sp, #152]              // p_hi
    cmp x28, x9
    b.ls 7f
    // Reversed range: err_out = tok
    stp x26, x27, [x19]
    b 90f
6:  // Single priority token
    mov x0, x26
    mov x1, x27
    add x2, sp, #152
    mov x3, x19
    bl cq_parse_priority
    cbnz x0, 90f
7:  cmp x25, x24
    b.hs 75f
    add x23, x25, #1                // past ','
    b 2b
75: add x22, x22, #1
    b 1b
80: mov x0, #0
    b 99f
90: mov x0, #1
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// cq_is_valid_sort(x0 = const char *sort_cstr) -> 1 valid, 0 invalid.
.p2align 2
cq_is_valid_sort:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl cq_c_len
    mov x20, x0
    cmp x20, #8                     // "priority"
    b.ne 1f
    mov x0, x19
    ADDR x1, cq_sk_priority
    mov x2, #8
    bl SYM(k_equal)
    cbnz x0, 8f
1:  cmp x20, #10                    // "created_at" / "updated_at"
    b.ne 2f
    mov x0, x19
    ADDR x1, cq_sk_created_a
    mov x2, #10
    bl SYM(k_equal)
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, cq_sk_updated_a
    mov x2, #10
    bl SYM(k_equal)
    cbnz x0, 8f
2:  cmp x20, #5                     // "title"
    b.ne 3f
    mov x0, x19
    ADDR x1, cq_sk_title
    mov x2, #5
    bl SYM(k_equal)
    cbnz x0, 8f
3:  cmp x20, #7                     // "created" / "updated"
    b.ne 9f
    mov x0, x19
    ADDR x1, cq_sk_created
    mov x2, #7
    bl SYM(k_equal)
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, cq_sk_updated
    mov x2, #7
    bl SYM(k_equal)
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cq_walk_cb(x0 = const DB_ROW *row, x1 = CQW *w) -> 0 continue, NOT_MINE err.
// Collects every rowid in `config` whose col 0 (TEXT) == w->CQW_KEY.
.p2align 2
cq_walk_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]  = DB_VAL vals[2] (48B)
    // [sp, #96..103] = ncols
    mov x19, x0                     // row
    mov x20, x1                     // w
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #96]
    cmp x9, #1
    b.lo 8f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x9, [sp, #(48 + DV_PTR)]
    ldp x1, x2, [x20, #CQW_KEY]
    cmp x9, x2
    b.ne 8f
    bl SYM(k_equal)
    cbz x0, 8f
    // Match! Append rowid to w->CQW_IDS
    ldr x21, [x20, #CQW_COUNT]
    ldr x22, [x20, #CQW_CAP]
    cmp x21, x22
    b.lo 2f
    lsl x22, x22, #1
    mov x9, #8
    cmp x22, x9
    csel x22, x9, x22, lo
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    ldr x9, [x20, #CQW_IDS]
    mov x10, #0
1:  cmp x10, x21
    b.hs 15f
    ldr x11, [x9, x10, lsl #3]
    str x11, [x0, x10, lsl #3]
    add x10, x10, #1
    b 1b
15: str x0, [x20, #CQW_IDS]
    str x22, [x20, #CQW_CAP]
2:  ldr x9, [x20, #CQW_IDS]
    ldr x10, [x19, #DR_ROWID]
    str x10, [x9, x21, lsl #3]
    add x21, x21, #1
    str x21, [x20, #CQW_COUNT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cq_put_comma(x0 = uint64_t *has_field): emits "," if *has_field != 0, else sets *has_field = 1.
.p2align 2
cq_put_comma:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19]
    cbz x9, 1f
    ADDR x0, cq_ch_comma
    mov x1, #1
    bl SYM(out_bytes)
    b 2f
1:  mov x9, #1
    str x9, [x19]
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cq_json_vec(x0 = const LINE *line, w1 = uint32_t slot, x2 = key_p, x3 = key_n, x4 = uint64_t *has_field)
// Emits [","] + key + "[" + quoted elements + "]" if line_values(line, slot) > 0.
.p2align 2
cq_json_vec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = const char **vals
    mov x19, x2                     // key_p
    mov x20, x3                     // key_n
    mov x21, x4                     // has_field
    add x2, sp, #64
    bl SYM(line_values)
    cbz x0, 9f
    mov x22, x0                     // count
    ldr x23, [sp, #64]              // vals
    mov x0, x21
    bl cq_put_comma
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ADDR x0, cq_ch_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x24, #0
1:  cmp x24, x22
    b.hs 2f
    cbz x24, 15f
    ADDR x0, cq_ch_comma
    mov x1, #1
    bl SYM(out_bytes)
15: ldr x0, [x23, x24, lsl #3]
    mov x19, x0
    bl cq_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(out_quoted)
    add x24, x24, #1
    b 1b
2:  ADDR x0, cq_ch_rbr
    mov x1, #1
    bl SYM(out_bytes)
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cq_json_opt_str(x0 = const LINE *line, w1 = slot, x2 = key_p, x3 = key_n, x4 = uint64_t *has_field)
.p2align 2
cq_json_opt_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    mov x20, x3
    mov x21, x4
    bl SYM(line_value)
    cbz x0, 9f
    mov x22, x0
    mov x0, x21
    bl cq_put_comma
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    mov x0, x22
    bl cq_c_len
    mov x1, x0
    mov x0, x22
    bl SYM(out_quoted)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cq_json_opt_u64(x0 = const LINE *line, w1 = slot, x2 = key_p, x3 = key_n, x4 = uint64_t *has_field)
.p2align 2
cq_json_opt_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    mov x20, x3
    mov x21, x4
    bl SYM(line_value)
    cbz x0, 9f
    bl cq_parse_u64
    mov x22, x0
    mov x0, x21
    bl cq_put_comma
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// cq_json_bool(x0 = const LINE *line, w1 = slot, x2 = lit_p, x3 = lit_n, x4 = uint64_t *has_field)
.p2align 2
cq_json_bool:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    mov x20, x3
    mov x21, x4
    bl SYM(line_flag)
    cbz x0, 9f
    mov x0, x21
    bl cq_put_comma
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cq_build_saved_json(x0 = CQ *cq): builds compact SavedQuery JSON into cq->CQ_JSON_VAL.
.p2align 2
cq_build_saved_json:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = DATE now
    // [sp, #80]     = has_field (u64)
    mov x19, x0                     // cq
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]     // saved out_len
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [sp, #64]
    str w11, [sp, #72]
    str wzr, [sp, #76]
    add x21, x19, #CQ_LINE
    add x22, sp, #80
    str xzr, [x22]

    ADDR x0, cq_k_name
    mov x1, #cq_k_name_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CQ_NAME]
    bl SYM(out_quoted)

    ldr x9, [x19, #CQ_HAS_DESC]
    cbz x9, 1f
    ADDR x0, cq_k_desc
    mov x1, #cq_k_desc_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CQ_DESC]
    bl SYM(out_quoted)

1:  ADDR x0, cq_k_created
    mov x1, #cq_k_created_len
    bl SYM(out_bytes)
    add x0, sp, #64
    bl SYM(out_date)
    ADDR x0, cq_k_filters
    mov x1, #cq_k_filters_len
    bl SYM(out_bytes)

    // SavedFilters fields in exact serde_json struct order (query.rs:34-76)
    ADDR x23, cq_filter_tbl
2:  ldp x24, x1, [x23]              // kind, slot
    ldp x2, x3, [x23, #16]          // lit, lit_len
    cbz x2, 6f
    mov x0, x21                     // &cq->CQ_LINE
    mov x4, x22                     // &has_field
    cmp x24, #CQF_VEC
    b.ne 3f
    bl cq_json_vec
    b 5f
3:  cmp x24, #CQF_STR
    b.ne 4f
    bl cq_json_opt_str
    b 5f
4:  cmp x24, #CQF_U64
    b.ne 45f
    bl cq_json_opt_u64
    b 5f
45: bl cq_json_bool
5:  add x23, x23, #32
    b 2b

6:  ADDR x0, cq_k_end
    mov x1, #cq_k_end_len
    bl SYM(out_bytes)

    mov x0, x20
    add x1, x19, #CQ_JSON_VAL
    bl SYM(out_taken)
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cq_emit_output(x0 = CQ *cq) -> 0 ok or NOT_MINE.
.p2align 2
cq_emit_output:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR clean_name
    // [sp, #64..79] = STR clean_desc
    mov x19, x0                     // cq
    ldr x20, [x19, #CQ_OUT_MODE]
    cmp x20, #CQ_OUT_QUIET
    b.eq 80f

    cmp x20, #CQ_OUT_JSON
    b.eq 10f
    cmp x20, #CQ_OUT_TOON
    b.eq 10f

    // Plain text or rich TTY panel (CQ_RICH was validated pre-commit)
    ldp x9, x10, [x19, #CQ_NAME]
    stp x9, x10, [sp, #48]
    add x0, sp, #48
    bl SYM(text_clean)

    ldr x0, [x19, #CQ_RICH]
    cbz x0, 20f

    // Rich TTY panel (panel.S)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x21, x0                     // body TXT *
    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, cq_r_check
    mov x3, #cq_r_check_len
    bl SYM(txt_add)
    ldr x9, [x19, #CQ_IS_SAVE]
    cbz x9, 5f
    mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, cq_r_saved
    mov x3, #cq_r_saved_len
    bl SYM(txt_add)
    b 6f
5:  mov x0, x21
    mov x1, #ST_SUCCESS
    ADDR x2, cq_r_deleted
    mov x3, #cq_r_deleted_len
    bl SYM(txt_add)
6:  mov x0, x21
    mov x1, #ST_BOLD
    ldp x2, x3, [sp, #48]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, cq_r_nl
    mov x3, #1
    bl SYM(txt_add)

    ldr x9, [x19, #CQ_IS_SAVE]
    cbz x9, 7f
    ldr x9, [x19, #CQ_HAS_DESC]
    cbz x9, 7f
    ldp x9, x10, [x19, #CQ_DESC]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl SYM(text_clean)
    mov x0, x21
    mov x1, #ST_DIM
    ADDR x2, cq_r_indent
    mov x3, #cq_r_indent_len
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #ST_DIM
    ldp x2, x3, [sp, #64]
    bl SYM(txt_add)
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, cq_r_nl
    mov x3, #1
    bl SYM(txt_add)

7:  ldr x9, [x19, #CQ_IS_SAVE]
    cbz x9, 75f
    mov x0, #ST_BOLD
    ADDR x1, cq_r_title_save
    mov x2, #cq_r_title_save_len
    bl SYM(txt_styled)
    b 76f
75: mov x0, #ST_BOLD
    ADDR x1, cq_r_title_del
    mov x2, #cq_r_title_del_len
    bl SYM(txt_styled)
76: mov x1, x0                      // title TXT *
    mov x0, x21                     // body TXT *
    mov x2, #ST_NONE                // border
    bl SYM(panel_out)
    cbnz x0, 95f
    b 80f

10: // JSON (or TOON via main.S::toon_finish)
    ADDR x0, cq_j_act1
    mov x1, #cq_j_act1_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CQ_NAME]
    bl SYM(out_quoted)
    ldr x9, [x19, #CQ_IS_SAVE]
    cbz x9, 15f
    ADDR x0, cq_j_saved
    mov x1, #cq_j_saved_len
    bl SYM(out_bytes)
    b 80f
15: ADDR x0, cq_j_deleted
    mov x1, #cq_j_deleted_len
    bl SYM(out_bytes)
    b 80f

20: // Plain text line
    ldr x9, [x19, #CQ_IS_SAVE]
    cbz x9, 25f
    ADDR x0, cq_t_saved1
    mov x1, #cq_t_saved1_len
    bl SYM(out_bytes)
    b 26f
25: ADDR x0, cq_t_deleted1
    mov x1, #cq_t_deleted1_len
    bl SYM(out_bytes)
26: ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ADDR x0, cq_t_end
    mov x1, #cq_t_end_len
    bl SYM(out_bytes)

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t cmd_query(void): dispatches `br query save` and `br query delete` (others -> NOT_MINE).
FN(cmd_query)
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR temp1 (mapped file / clean name / err)
    // [sp, #112..127] = STR temp2 (abs jsonl path / reason / rec)
    // [sp, #128..175] = DB_VAL[2] (48B)
    // [sp, #176..191] = STR rec2 / idx_key
    // [sp, #192]      = int64_t last_rowid
    // [sp, #200]      = uint64_t held (0 or 1)
    str xzr, [sp, #200]

    bl SYM(line_cmd_id)
    mov x20, x0                     // cmd_id
    cmp x20, #CMD_QUERY_LIST
    b.ne 101f
    bl SYM(cmd_query_list)
    b .cq_ret
101: cmp x20, #CMD_QUERY_RUN
    b.ne 102f
    bl SYM(cmd_query_run)
    b .cq_ret
102: cmp x20, #CMD_QUERY_SAVE
    b.eq 1f
    cmp x20, #CMD_QUERY_DELETE
    b.ne .cq_not_mine
    mov x21, #0                     // is_save = 0
    b 2f
1:  mov x21, #1                     // is_save = 1

2:  // Pre-lock checks: refuse RUST_LOG (non-empty), -v, --db, --jsonl
    ADDR x0, cq_env_rust_log
    bl SYM(env_find)
    cbz x0, 21f
    ldrb w9, [x0]
    cbnz w9, .cq_not_mine
21: mov w0, #OPT_VERBOSE
    bl SYM(line_global)
    cbnz x0, .cq_not_mine
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .cq_not_mine
    mov w0, #OPT_PORT_JSONL
    bl SYM(line_global)
    cbnz x0, .cq_not_mine

    // Validate clock: 0 <= sec <= 253402300799, ns < 1e9
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    tbnz x10, #63, .cq_not_mine
    movz x12, #0x417f
    movk x12, #0xfff4, lsl #16
    movk x12, #0x003a, lsl #32
    cmp x10, x12
    b.hi .cq_not_mine
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16
    cmp x11, x12
    b.hs .cq_not_mine

    mov x0, #CQ_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // CQ *cq
    str x21, [x19, #CQ_IS_SAVE]

    // Parse command line
    mov x0, x20
    add x1, x19, #CQ_LINE
    bl SYM(line_command)
    cbnz x0, .cq_not_mine

    // Reconcile output mode: ignore ListArgs --format on `query save`, honor --json > -q > BR_OUTPUT_FORMAT > TOON_DEFAULT_FORMAT
    add x0, x19, #CQ_LINE
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cbnz x0, .cq_mode_json
    add x0, x19, #CQ_LINE
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cbnz x0, .cq_mode_quiet
    ADDR x0, cq_env_br_fmt
    bl cq_env_fmt_word
    cbnz x0, .cq_mode_env
    ADDR x0, cq_env_toon_def
    bl cq_env_fmt_word
.cq_mode_env:
    cmp x0, #2
    b.eq .cq_mode_json
    cmp x0, #4
    b.eq .cq_mode_toon
    mov x22, #CQ_OUT_TEXT
    mov x23, #0                     // F_JSON/F_TOON/F_CSV cleared
    b .cq_mode_set
.cq_mode_quiet:
    mov x22, #CQ_OUT_QUIET
    mov x23, #0
    b .cq_mode_set
.cq_mode_json:
    mov x22, #CQ_OUT_JSON
    mov x23, #F_JSON
    b .cq_mode_set
.cq_mode_toon:
    mov x22, #CQ_OUT_TOON
    mov x23, #(F_JSON | F_TOON)
.cq_mode_set:
    str x22, [x19, #CQ_OUT_MODE]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    mov x11, #(F_JSON | F_TOON | F_CSV)
    bic x10, x10, x11
    orr x10, x10, x23
    str x10, [x9, #CTX_FLAGS]

    // Require exactly 1 positional word (<NAME>)
    ldr w9, [x19, #(CQ_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .cq_not_mine
    ldr x9, [x19, #(CQ_LINE + L_WORDS)]
    ldr x22, [x9]                   // raw_name cstr
    mov x0, x22
    bl cq_c_len
    stp x22, x0, [x19, #CQ_RAW_NAME]
    stp x22, x0, [x19, #CQ_NAME]
    add x0, x19, #CQ_NAME
    bl SYM(text_trim)

    // Optional --description / -d (save only)
    cbz x21, 5f
    add x0, x19, #CQ_LINE
    mov w1, #OPT_DESCRIPTION
    bl SYM(line_value)
    cbz x0, 5f
    mov x22, x0
    bl cq_c_len
    stp x22, x0, [x19, #CQ_DESC]
    mov x9, #1
    str x9, [x19, #CQ_HAS_DESC]

5:  // Open workspace (discovers .beads, emits NOT_INITIALIZED if missing, runs write_makes_db if DB absent)
    add x0, x19, #CQ_SETUP
    bl SYM(setup_open)
    cbz x0, 6f
    cmn x0, #1
    b.eq .cq_not_mine
    b .cq_err_ret                   // e.g. NOT_INITIALIZED (status 2)

6:  ldr x9, [x19, #(CQ_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .cq_not_mine

    // Check --no-db (CLI or config)
    bl SYM(setup_no_db)
    mov x22, x0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    ubfx x10, x10, #1, #1           // F_NO_DB
    orr x22, x22, x10
    str x22, [x19, #CQ_IS_NO_DB]

    // Acquire write locks: HOLD_TWO for --no-db, HOLD_TWO | HOLD_OPENERS_SH for DB
    add x0, x19, #CQ_SETUP
    mov x9, #HOLD_TWO
    mov x10, #(HOLD_TWO | HOLD_OPENERS_SH)
    cmp x22, #0
    csel x1, x9, x10, ne
    add x2, x19, #CQ_HOLD
    bl SYM(hold_take)
    cbz x0, 7f
    cmn x0, #1
    b.eq .cq_not_mine
    b .cq_err_ret
7:  mov x9, #1
    str x9, [sp, #200]              // held = 1
    str xzr, [x19, #(CQ_SETUP + SU_CACHE)]
    str xzr, [x19, #(CQ_SETUP + SU_OPENED)]
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]

    // ---- --no-db path: check issues.jsonl for parse/dup errors FIRST, then emit validation("no_db", ...) ----
    cbz x22, .cq_db_path
    ldr w9, [x19, #(CQ_SETUP + SU_HAS_JSONL)]
    cbz w9, 8f
    ldr x0, [x19, #(CQ_SETUP + SU_JSONL)]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, .cq_drop_not_mine
    add x0, x19, #CQ_SETUP
    add x1, sp, #112
    bl SYM(jsonl_full_path)
    cbnz x0, .cq_drop_not_mine
    add x0, sp, #96
    add x1, sp, #112
    mov x2, #0                      // use_preflight = 0
    bl SYM(error_jsonl)
    cmn x0, #1
    b.ne .cq_drop_err_ret           // JSONL parse/dup error diagnosed -> emit it!
8:  add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
    ADDR x0, cq_f_no_db
    ADDR x1, cq_e_no_db
    mov x2, #cq_e_no_db_len
    bl SYM(error_validation)
    b .cq_err_ret

    // ---- DB path: open DB, check store_ready (or bad JSONL / auto-import), verify write_ready ----
.cq_db_path:
    ldr x0, [x19, #(CQ_SETUP + SU_DB)]
    add x1, x19, #CQ_DB
    bl SYM(db_open)
    cbnz x0, .cq_drop_not_mine
    add x0, x19, #CQ_DB
    add x1, x19, #CQ_SETUP
    bl SYM(store_ready)
    cbz x0, .cq_db_ready

    // store_ready failed (possibly stale DB or corrupt issues.jsonl): check JSONL error first without taking HOLD_JSONL!
    ldr w9, [x19, #(CQ_SETUP + SU_HAS_JSONL)]
    cbz w9, .cq_drop_not_mine
    bl SYM(setup_no_auto_import)
    cbnz x0, .cq_drop_not_mine
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, .cq_drop_not_mine
    ldr x0, [x19, #(CQ_SETUP + SU_JSONL)]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, .cq_drop_not_mine
    add x0, x19, #CQ_SETUP
    add x1, sp, #112
    bl SYM(jsonl_full_path)
    cbnz x0, .cq_drop_not_mine
    add x0, sp, #96
    add x1, sp, #112
    mov x2, #0                      // use_preflight = 0
    bl SYM(error_jsonl)
    cmn x0, #1
    b.ne .cq_drop_err_ret           // e.g. qtext_qsave_err_bad_jsonl_db!

    // Valid newer JSONL -> auto-import under existing hold, then re-open DB
    add x0, x19, #CQ_SETUP
    add x1, x19, #CQ_HOLD
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    cbnz x0, .cq_drop_not_mine
    ldr x0, [x19, #(CQ_SETUP + SU_DB)]
    add x1, x19, #CQ_DB
    bl SYM(db_open)
    cbnz x0, .cq_drop_not_mine
    add x0, x19, #CQ_DB
    add x1, x19, #CQ_SETUP
    bl SYM(store_ready)
    cbnz x0, .cq_drop_not_mine

.cq_db_ready:
    ldr x9, [x19, #(CQ_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .cq_drop_not_mine
    add x0, x19, #CQ_SETUP
    add x1, x19, #CQ_DB
    bl SYM(write_ready)
    cbnz x0, .cq_drop_not_mine

    ldr w24, [x19, #(CQ_DB + DB_ROOT_CONFIG)]
    cbz w24, .cq_drop_not_mine
    ldr w25, [x19, #(CQ_DB + DB_ROOT_IDX_CONFIG_KEY)]
    cbz w25, .cq_drop_not_mine

    // Build full_key = "saved_query:" (12 bytes) + trimmed_name
    ldp x26, x27, [x19, #CQ_NAME]
    add x0, x27, #13
    bl SYM(arena_alloc)
    mov x28, x0                     // key ptr
    ADDR x9, cq_pfx_sq
    mov x10, #0
10: cmp x10, #12
    b.hs 11f
    ldrb w11, [x9, x10]
    strb w11, [x28, x10]
    add x10, x10, #1
    b 10b
11: mov x10, #0
12: cmp x10, x27
    b.hs 13f
    ldrb w11, [x26, x10]
    add x12, x10, #12
    strb w11, [x28, x12]
    add x10, x10, #1
    b 12b
13: add x9, x27, #12
    strb wzr, [x28, x9]
    stp x28, x9, [x19, #CQ_KEY]

    // Walk `config` table for matching rows
    add x22, x19, #CQ_WALK
    stp x28, x9, [x22, #CQW_KEY]
    str xzr, [x22, #CQW_IDS]
    str xzr, [x22, #CQW_COUNT]
    str xzr, [x22, #CQW_CAP]
    add x0, x19, #CQ_DB
    mov w1, w24
    ADDR x2, cq_walk_cb
    mov x3, x22
    bl SYM(tree_walk)
    tbnz x0, #63, .cq_drop_not_mine

    cbz x21, .cq_do_delete

    // ========================================================================
    // `br query save <NAME> [OPTIONS]`
    // ========================================================================
    // 1. Validate trimmed name: non-empty, no ':' or '/'
    cbnz x27, 20f
    ADDR x0, cq_f_name
    ADDR x1, cq_e_empty
    mov x2, #cq_e_empty_len
    b .cq_drop_val_err

20: mov x9, #0
21: cmp x9, x27
    b.hs 22f
    ldrb w10, [x26, x9]
    cmp w10, #':'
    b.eq 215f
    cmp w10, #'/'
    b.eq 215f
    add x9, x9, #1
    b 21b
215:
    ADDR x0, cq_f_name
    ADDR x1, cq_e_badchar
    mov x2, #cq_e_badchar_len
    b .cq_drop_val_err

22: // 2. Check duplicate key in config
    ldr x9, [x22, #CQW_COUNT]
    cbz x9, 23f
    // "Query '<clean_name>' already exists. Delete it first to replace."
    stp x26, x27, [sp, #96]
    add x0, sp, #96
    bl SYM(text_clean)
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ADDR x0, cq_e_q1
    mov x1, #cq_e_q1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, cq_e_exists2
    mov x1, #cq_e_exists2_len
    bl SYM(out_bytes)
    mov x0, x23
    add x1, sp, #112
    bl SYM(out_taken)
    ADDR x0, cq_f_name
    ldp x1, x2, [sp, #112]
    b .cq_drop_val_err

23: // 3. validate_list_args: priority filter, sort key, priority_min, priority_max
    add x0, x19, #CQ_LINE
    add x1, sp, #96
    bl cq_check_priorities
    cbz x0, 24f
    ldp x0, x1, [sp, #96]
    b .cq_drop_prio_err

24: add x0, x19, #CQ_LINE
    mov w1, #OPT_SORT
    bl SYM(line_value)
    cbz x0, 25f
    mov x23, x0                     // sort_cstr
    bl cq_is_valid_sort
    cbnz x0, 25f
    // "invalid sort field '<sort>'"
    ADDR x9, SYM(g_ctx)
    ldr x28, [x9, #CTX_OUT_LEN]
    ADDR x0, cq_e_sort1
    mov x1, #cq_e_sort1_len
    bl SYM(out_bytes)
    mov x0, x23
    bl cq_c_len
    mov x1, x0
    mov x0, x23
    bl SYM(out_bytes)
    ADDR x0, cq_e_sq
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x28
    add x1, sp, #112
    bl SYM(out_taken)
    ADDR x0, cq_f_sort
    ldp x1, x2, [sp, #112]
    b .cq_drop_val_err

25: add x0, x19, #CQ_LINE
    mov w1, #OPT_PRIORITY_MIN
    bl SYM(line_value)
    cbz x0, 26f
    bl cq_parse_u64
    cmp x0, #4
    b.ls 26f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    bl SYM(out_u64)
    mov x0, x23
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    b .cq_drop_prio_err

26: add x0, x19, #CQ_LINE
    mov w1, #OPT_PRIORITY_MAX
    bl SYM(line_value)
    cbz x0, 27f
    bl cq_parse_u64
    cmp x0, #4
    b.ls 27f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    bl SYM(out_u64)
    mov x0, x23
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    b .cq_drop_prio_err

27: // 4. Serialize SavedQuery JSON, upgrade to HOLD_OPENERS_EX, insert into config + idx_config_key, commit
    mov x0, x19
    bl cq_build_saved_json

    add x0, x19, #CQ_SETUP
    mov x1, #(HOLD_ADD | HOLD_OPENERS_EX)
    add x2, x19, #CQ_HOLD
    bl SYM(hold_take)
    cbz x0, 28f
    cmn x0, #1
    b.eq .cq_drop_not_mine
    b .cq_drop_err_ret

28: add x0, x19, #CQ_DB
    add x1, x19, #CQ_PAGER
    bl SYM(pager_open)
    cbnz x0, .cq_drop_not_mine

    add x0, x19, #CQ_PAGER
    mov w1, w24                     // root_config
    add x2, sp, #192
    bl SYM(table_last)
    cbnz x0, .cq_drop_not_mine
    ldr x23, [sp, #192]
    add x23, x23, #1                // new_rowid

    // Build table record [TEXT(key), TEXT(json_val)]
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(128 + DV_TYPE)]
    ldp x10, x11, [x19, #CQ_KEY]
    stp x10, x11, [sp, #(128 + DV_PTR)]
    str x9, [sp, #(128 + DV_SIZE + DV_TYPE)]
    ldp x10, x11, [x19, #CQ_JSON_VAL]
    stp x10, x11, [sp, #(128 + DV_SIZE + DV_PTR)]
    add x0, sp, #128
    mov x1, #2
    add x2, sp, #112
    bl SYM(record_make)

    add x0, x19, #CQ_PAGER
    mov w1, w24                     // root_config
    mov x2, x23                     // new_rowid
    add x3, sp, #112
    bl SYM(table_put)
    cbnz x0, .cq_drop_not_mine

    // Build index key [TEXT(key), INT(new_rowid)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(128 + DV_SIZE + DV_TYPE)]
    str x23, [sp, #(128 + DV_SIZE + DV_INT)]
    str xzr, [sp, #(128 + DV_SIZE + DV_LEN)]
    add x0, sp, #128
    mov x1, #2
    add x2, sp, #176
    bl SYM(record_make)

    add x0, x19, #CQ_PAGER
    mov w1, w25                     // root_idx_config_key
    add x2, sp, #176
    bl SYM(index_put)
    cbnz x0, .cq_drop_not_mine
    b .cq_commit

    // ========================================================================
    // `br query delete <NAME>`
    // ========================================================================
.cq_do_delete:
    ldr x23, [x22, #CQW_COUNT]
    cbz x27, 30f                    // empty trimmed name -> not found
    cbnz x23, 31f
30: // "Query '<clean_name>' not found"
    stp x26, x27, [sp, #96]
    add x0, sp, #96
    bl SYM(text_clean)
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ADDR x0, cq_e_q1
    mov x1, #cq_e_q1_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #96]
    bl SYM(out_bytes)
    ADDR x0, cq_e_notfound2
    mov x1, #cq_e_notfound2_len
    bl SYM(out_bytes)
    mov x0, x23
    add x1, sp, #112
    bl SYM(out_taken)
    ADDR x0, cq_f_query
    ldp x1, x2, [sp, #112]
    b .cq_drop_val_err

31: add x0, x19, #CQ_SETUP
    mov x1, #(HOLD_ADD | HOLD_OPENERS_EX)
    add x2, x19, #CQ_HOLD
    bl SYM(hold_take)
    cbz x0, 32f
    cmn x0, #1
    b.eq .cq_drop_not_mine
    b .cq_drop_err_ret

32: add x0, x19, #CQ_DB
    add x1, x19, #CQ_PAGER
    bl SYM(pager_open)
    cbnz x0, .cq_drop_not_mine

    mov x28, #0                     // i = 0..CQW_COUNT-1
33: cmp x28, x23
    b.hs .cq_commit
    ldr x9, [x22, #CQW_IDS]
    ldr x26, [x9, x28, lsl #3]      // rowid
    add x0, x19, #CQ_PAGER
    mov w1, w24                     // root_config
    mov x2, x26
    bl SYM(table_drop)
    tbnz x0, #63, .cq_drop_not_mine

    // Build index key [TEXT(key), INT(rowid)] and drop from idx_config_key
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(128 + DV_TYPE)]
    ldp x10, x11, [x19, #CQ_KEY]
    stp x10, x11, [sp, #(128 + DV_PTR)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(128 + DV_SIZE + DV_TYPE)]
    str x26, [sp, #(128 + DV_SIZE + DV_INT)]
    str xzr, [sp, #(128 + DV_SIZE + DV_LEN)]
    add x0, sp, #128
    mov x1, #2
    add x2, sp, #176
    bl SYM(record_make)

    add x0, x19, #CQ_PAGER
    mov w1, w25                     // root_idx_config_key
    add x2, sp, #176
    bl SYM(index_drop)
    tbnz x0, #63, .cq_drop_not_mine
    add x28, x28, #1
    b 33b

    // ========================================================================
    // Commit DB, drop locks, emit output
    // ========================================================================
.cq_commit:
    // Pre-check rich_mode() and rich_width() BEFORE touching disk (api.h: "Ask before anything is written")
    ldr x9, [x19, #CQ_OUT_MODE]
    cmp x9, #CQ_OUT_TEXT
    b.ne 40f
    bl SYM(rich_mode)
    tbnz x0, #63, .cq_drop_not_mine
    str x0, [x19, #CQ_RICH]
    cbz x0, 40f
    bl SYM(rich_width)
    tbnz x0, #63, .cq_drop_not_mine

40: add x0, x19, #CQ_PAGER
    add x1, x19, #CQ_SETUP
    add x2, x19, #CQ_HOLD
    bl SYM(pager_commit)
    tbnz x0, #63, .cq_commit_err

    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]

    mov x0, x19
    bl cq_emit_output
    b .cq_ret

.cq_commit_err:
    mov x23, x0
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_SNAP]
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
    mov x0, x23
    add x1, sp, #96
    bl SYM(error_os)
    cbnz x0, .cq_not_mine
    ldp x0, x1, [sp, #96]
    bl SYM(error_io)
    b .cq_err_ret

.cq_drop_val_err:
    // x0=field, x1=reason.p, x2=reason.n
    mov x23, x0
    mov x24, x1
    mov x25, x2
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
    mov x0, x23
    mov x1, x24
    mov x2, x25
    bl SYM(error_validation)
    b .cq_err_ret

.cq_drop_prio_err:
    // x0=prio.p, x1=prio.n
    mov x23, x0
    mov x24, x1
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
    mov x0, x23
    mov x1, x24
    bl SYM(error_invalid_priority)
    b .cq_err_ret

.cq_drop_err_ret:
    mov x23, x0
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
    mov x0, x23
.cq_err_ret:
    // Clear F_TOON on non-zero error exit so main.S::toon_finish leaves error output untouched
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    b .cq_ret

.cq_drop_not_mine:
    ldr x9, [sp, #200]
    cbz x9, .cq_not_mine
    add x0, x19, #CQ_HOLD
    bl SYM(hold_drop)
    str xzr, [sp, #200]
.cq_not_mine:
    mov x0, #NOT_MINE
.cq_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret
END(cmd_query)

NOTE_STACK
