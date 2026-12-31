// read_query.S (arm64): `br query list` and `br query run` (SPEC.md S34.8-S34.9, l2-reads.txt + l2.txt, lane 2).
// Exports:
//   int64_t cmd_query_list(void)
//   int64_t cmd_query_run(void)
// Uses db.S, jsonv.S, dates.S, panel.S, errors.S, setup.S, policy.S, and delegates `query run`
// filter/sort/format execution directly into cmd_list (cmd_list.S) via merged synthetic argv + line_read().
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

// JSONV kind constants (api.h / jsonv.S)
#define JV_NULL   0
#define JV_BOOL   1
#define JV_U64    2
#define JV_I64    3
#define JV_F64    4
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7
#define JV_SIZE   24
#define JKV_KEY   0
#define JKV_VAL   16
#define JKV_SIZE  40

// SavedFilters struct (256 bytes, arena-allocated zeroed)
// Each list is (STR *ptr, u64 count) = 16 bytes
#define SF_STATUS       0       // STR*, u64
#define SF_TYPE         16      // STR*, u64
#define SF_ID           32      // STR*, u64
#define SF_LABEL        48      // STR*, u64
#define SF_LABEL_ANY    64      // STR*, u64
#define SF_EXCL_LABEL   80      // STR*, u64
#define SF_PRIORITY     96      // STR*, u64
#define SF_ASSIGNEE     112     // STR (p=0 if None)
#define SF_TITLE_C      128     // STR
#define SF_DESC_C       144     // STR
#define SF_NOTES_C      160     // STR
#define SF_SORT         176     // STR
#define SF_LIMIT        192     // u64
#define SF_OFFSET       200     // u64
#define SF_PMIN         208     // u32 (0..255)
#define SF_PMAX         212     // u32 (0..255)
#define SF_HAS_PMIN     216     // u32 (0/1)
#define SF_HAS_PMAX     220     // u32 (0/1)
#define SF_HAS_LIMIT    224     // u32 (0/1)
#define SF_HAS_OFFSET   228     // u32 (0/1)
#define SF_UNASSIGNED   232     // u32 (0/1)
#define SF_ALL          236     // u32 (0/1)
#define SF_REVERSE      240     // u32 (0/1)
#define SF_DEFERRED     244     // u32 (0/1)
#define SF_OVERDUE      248     // u32 (0/1)
#define SF_HAS_ASSIGNEE 252     // u32 (0/1)
#define SF_HAS_TITLE_C  256     // u32 (0/1)
#define SF_HAS_DESC_C   260     // u32 (0/1)
#define SF_HAS_NOTES_C  264     // u32 (0/1)
#define SF_HAS_SORT     268     // u32 (0/1)
#define SF_SIZE         272

// SavedQuery struct (64 bytes + SF pointer)
#define SQ_NAME         0       // STR
#define SQ_DESC         16      // STR
#define SQ_CREATED      32      // STR formatted with +00:00
#define SQ_FILTERS      48      // SF *
#define SQ_HAS_DESC     56      // u32 (0/1)
#define SQ_SIZE         64

// RQ_CTX: command state in arena (zeroed; small fields first so all ldp/stp <= 504)
#define RQ_LIST_P       0       // SQ *
#define RQ_LIST_N       8       // u64
#define RQ_LIST_CAP     16      // u64
#define RQ_TARGET_KEY   24      // STR ("saved_query:" + trimmed_name)
#define RQ_FOUND_VAL    40      // STR (found JSON value for query run)
#define RQ_FOUND        56      // u32 (0/1)
#define RQ_IS_JSON      60      // u32
#define RQ_IS_QUIET     64      // u32
#define RQ_IS_NO_DB     68      // u32
#define RQ_TRIM_NAME    72      // STR trimmed name for query run
#define RQ_SAVED_Q      88      // SQ (64B: 88..151)
#define RQ_SYN_ARGV     152     // const char **
#define RQ_SYN_ARGC     160     // u64
#define RQ_SYN_CAP      168     // u64
#define RQ_LINE         176     // LINE (32)
#define RQ_SETUP        208     // SETUP (128)
#define RQ_SET          336     // SET (64)
#define RQ_DB           400     // DB (256)
#define RQ_SIZE         656

RODATA
rq_env_br_fmt:      .asciz "BR_OUTPUT_FORMAT="
rq_env_toon_fmt:    .asciz "TOON_DEFAULT_FORMAT="

rq_s_pfx_sq:        .ascii "saved_query:"
rq_s_json:          .ascii "json"
rq_s_toon:          .ascii "toon"
rq_s_text:          .ascii "text"
rq_s_plain:         .ascii "plain"
rq_s_csv:           .ascii "csv"
rq_s_list_cmd:      .asciz "list"

// Error fields & messages
rq_f_no_db:         .asciz "no_db"
rq_f_query:         .asciz "query"
rq_f_saved_q:       .asciz "saved_query"

TEXT_LIT rq_e_no_db,     "--no-db is not supported for query commands because saved queries are stored only in the database"
TEXT_LIT rq_e_q1,        "Query '"
TEXT_LIT rq_e_notfound2, "' not found"
TEXT_LIT rq_e_fmt_pfx,   "Invalid saved query format: "
TEXT_LIT rq_e_exp_obj,   "Invalid saved query format: expected object"

// SavedQuery & SavedFilters JSON field names
rq_k_name:          .ascii "name"
rq_k_desc:          .ascii "description"
rq_k_created:       .ascii "created_at"
rq_k_filters:       .ascii "filters"
rq_k_status:        .ascii "status"
rq_k_type:          .ascii "type_"
rq_k_assignee:      .ascii "assignee"
rq_k_unassigned:    .ascii "unassigned"
rq_k_id:            .ascii "id"
rq_k_label:         .ascii "label"
rq_k_label_any:     .ascii "label_any"
rq_k_excl_label:    .ascii "exclude_label"
rq_k_priority:      .ascii "priority"
rq_k_pmin:          .ascii "priority_min"
rq_k_pmax:          .ascii "priority_max"
rq_k_title_c:       .ascii "title_contains"
rq_k_desc_c:        .ascii "desc_contains"
rq_k_notes_c:       .ascii "notes_contains"
rq_k_all:           .ascii "all"
rq_k_limit:         .ascii "limit"
rq_k_offset:        .ascii "offset"
rq_k_sort:          .ascii "sort"
rq_k_reverse:       .ascii "reverse"
rq_k_deferred:      .ascii "deferred"
rq_k_overdue:       .ascii "overdue"

// `query list` JSON / text / rich literals
TEXT_LIT rq_jl_open,     "{\"queries\":["
TEXT_LIT rq_jl_cnt,      "],\"count\":"
TEXT_LIT rq_jl_end,      "}\n"
TEXT_LIT rq_j_comma,     ","
TEXT_LIT rq_j_lcb,       "{"
TEXT_LIT rq_j_rcb,       "}"
TEXT_LIT rq_j_lbr,       "["
TEXT_LIT rq_j_rbr,       "]"
TEXT_LIT rq_j_name,      "{\"name\":"
TEXT_LIT rq_j_desc,      ",\"description\":"
TEXT_LIT rq_j_created,   ",\"created_at\":"
TEXT_LIT rq_j_filters,   ",\"filters\":{"
TEXT_LIT rq_j_f_status,  "\"status\":["
TEXT_LIT rq_j_f_type,    "\"type_\":["
TEXT_LIT rq_j_f_asgn,    "\"assignee\":"
TEXT_LIT rq_j_f_unasgn,  "\"unassigned\":true"
TEXT_LIT rq_j_f_id,      "\"id\":["
TEXT_LIT rq_j_f_lbl,     "\"label\":["
TEXT_LIT rq_j_f_lany,    "\"label_any\":["
TEXT_LIT rq_j_f_excl,    "\"exclude_label\":["
TEXT_LIT rq_j_f_prio,    "\"priority\":["
TEXT_LIT rq_j_f_pmin,    "\"priority_min\":"
TEXT_LIT rq_j_f_pmax,    "\"priority_max\":"
TEXT_LIT rq_j_f_titlec,  "\"title_contains\":"
TEXT_LIT rq_j_f_descc,   "\"desc_contains\":"
TEXT_LIT rq_j_f_notesc,  "\"notes_contains\":"
TEXT_LIT rq_j_f_all,     "\"all\":true"
TEXT_LIT rq_j_f_limit,   "\"limit\":"
TEXT_LIT rq_j_f_offset,  "\"offset\":"
TEXT_LIT rq_j_f_sort,    "\"sort\":"
TEXT_LIT rq_j_f_rev,     "\"reverse\":true"
TEXT_LIT rq_j_f_def,     "\"deferred\":true"
TEXT_LIT rq_j_f_over,    "\"overdue\":true"
TEXT_LIT rq_s_p0000,     "+00:00"

TEXT_LIT rq_t_none,      "No saved queries\n"
TEXT_LIT rq_t_hdr,       "Saved queries:\n"
TEXT_LIT rq_t_sp2,       "  "
TEXT_LIT rq_t_dash,      " - "
TEXT_LIT rq_t_nl,        "\n"
TEXT_LIT rq_t_tot_tail,  " query(ies) total\n"
TEXT_LIT rq_r_title,     "Saved Queries"
TEXT_LIT rq_r_nodesc,    "(no description)"
TEXT_LIT rq_r_tot_tail,  " query(ies) total"

// Synthetic `br list` CLI option flags/prefixes
rq_o_db:            .asciz "--db="
rq_o_actor:         .asciz "--actor="
rq_o_json:          .asciz "--json"
rq_o_no_daemon:     .asciz "--no-daemon"
rq_o_no_flush:      .asciz "--no-auto-flush"
rq_o_no_import:     .asciz "--no-auto-import"
rq_o_allow_stale:   .asciz "--allow-stale"
rq_o_lock_to:       .asciz "--lock-timeout="
rq_o_quiet:         .asciz "--quiet"
rq_o_no_color:      .asciz "--no-color"
rq_o_now:           .asciz "--now="
rq_o_status:        .asciz "--status="
rq_o_type:          .asciz "--type="
rq_o_assignee:      .asciz "--assignee="
rq_o_unassigned:    .asciz "--unassigned"
rq_o_id:            .asciz "--id="
rq_o_label:         .asciz "--label="
rq_o_label_any:     .asciz "--label-any="
rq_o_excl_label:    .asciz "--exclude-label="
rq_o_priority:      .asciz "--priority="
rq_o_pmin:          .asciz "--priority-min="
rq_o_pmax:          .asciz "--priority-max="
rq_o_title_c:       .asciz "--title-contains="
rq_o_desc_c:        .asciz "--desc-contains="
rq_o_notes_c:       .asciz "--notes-contains="
rq_o_all:           .asciz "--all"
rq_o_limit:         .asciz "--limit="
rq_o_offset:        .asciz "--offset="
rq_o_sort:          .asciz "--sort="
rq_o_reverse:       .asciz "--reverse"
rq_o_deferred:      .asciz "--deferred"
rq_o_overdue:       .asciz "--overdue"
rq_o_long:          .asciz "--long"
rq_o_pretty:        .asciz "--pretty"
rq_o_tree:          .asciz "--tree"
rq_o_wrap:          .asciz "--wrap"
rq_o_stats:         .asciz "--stats"
rq_o_fields:        .asciz "--fields="
rq_o_format:        .asciz "--format="

TEXT

// ============================================================================
// Small helpers
// ============================================================================

.p2align 2
rq_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
rq_memcpy:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    b 1b
2:  ret

.p2align 2
rq_clear_toon:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ret

.p2align 2
rq_str_eq:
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

.p2align 2
rq_ascii_ci_eq:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w7, w5, #'A'
    cmp w7, #25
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

// rq_trim_ascii(x0=p, x1=n, x2=STR *out): trims Unicode whitespace at both ends (Rust str::trim via text_trim).
.p2align 2
rq_trim_ascii:
    stp x0, x1, [x2]
    mov x0, x2
    b SYM(text_trim)

// rq_u64_to_str(x0=val, x1=STR *out): decimal ASCII NUL-terminated in arena
.p2align 2
rq_u64_to_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0
    add x10, x9, #31
    strb wzr, [x10]
    mov x11, #10
    cbnz x19, 1f
    sub x10, x10, #1
    mov w12, #'0'
    strb w12, [x10]
    b 2f
1:  cbz x19, 2f
    udiv x12, x19, x11
    msub x13, x12, x11, x19
    add w13, w13, #'0'
    sub x10, x10, #1
    strb w13, [x10]
    mov x19, x12
    b 1b
2:  add x14, x9, #31
    sub x14, x14, x10
    stp x10, x14, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_clean_to_str(x0=p, x1=n, x2=STR *out): runs out_clean(p, n, 0) into arena STR
.p2align 2
rq_clean_to_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    mov x0, x20
    mov x1, x19
    bl SYM(out_taken)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_env_fmt_of(x0=env_name_cstr) -> 0 none, 1 text/plain/csv, 2 json, 4 toon
.p2align 2
rq_env_fmt_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    bl SYM(env_find)
    cbz x0, 9f
    mov x9, x0
    bl rq_c_len
    mov x1, x0
    mov x0, x9
    add x2, sp, #16
    bl rq_trim_ascii
    ldp x0, x1, [sp, #16]
    ADDR x2, rq_s_json
    mov x3, #4
    bl rq_ascii_ci_eq
    cbz x0, 1f
    mov x0, #2
    b 10f
1:  ldp x0, x1, [sp, #16]
    ADDR x2, rq_s_toon
    mov x3, #4
    bl rq_ascii_ci_eq
    cbz x0, 2f
    mov x0, #4
    b 10f
2:  ldp x0, x1, [sp, #16]
    ADDR x2, rq_s_text
    mov x3, #4
    bl rq_ascii_ci_eq
    cbnz x0, 3f
    ldp x0, x1, [sp, #16]
    ADDR x2, rq_s_plain
    mov x3, #5
    bl rq_ascii_ci_eq
    cbnz x0, 3f
    ldp x0, x1, [sp, #16]
    ADDR x2, rq_s_csv
    mov x3, #3
    bl rq_ascii_ci_eq
    cbz x0, 9f
3:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #48
    ret

.p2align 2
rq_detect_env_fmt:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, rq_env_br_fmt
    bl rq_env_fmt_of
    cbnz x0, 9f
    ADDR x0, rq_env_toon_fmt
    bl rq_env_fmt_of
9:  ldp x29, x30, [sp], #16
    ret

// ============================================================================
// SavedQuery & SavedFilters JSON Parser (via jsonv.S)
// ============================================================================

// rq_jv_str_list(x0=const JSONV *obj, x1=key_p, x2=key_n, x3=STR **out_p, x4=u64 *out_n) -> 0 ok, -1 bad type
.p2align 2
rq_jv_str_list:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x3                     // out_p
    mov x20, x4                     // out_n
    str xzr, [x19]
    str xzr, [x20]
    bl SYM(jsonv_get)
    cbz x0, 8f                      // absent -> empty list ok
    ldr x9, [x0]
    cmp x9, #JV_ARRAY
    b.ne 9f
    ldp x21, x22, [x0, #8]          // JSONV *elems, count
    cbz x22, 8f
    lsl x0, x22, #4                 // count * 16 (STR)
    bl SYM(arena_alloc)
    mov x9, x0                      // STR *arr
    mov x10, #0
1:  cmp x10, x22
    b.hs 7f
    mov x11, #JV_SIZE
    madd x12, x10, x11, x21
    ldr x13, [x12]
    cmp x13, #JV_STR
    b.ne 9f
    ldp x14, x15, [x12, #8]
    add x16, x9, x10, lsl #4
    stp x14, x15, [x16]
    add x10, x10, #1
    b 1b
7:  str x9, [x19]
    str x22, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rq_jv_opt_str(x0=obj, x1=kp, x2=kn, x3=STR *out, x4=u32 *has_out) -> 0 ok, -1 bad type
.p2align 2
rq_jv_opt_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x3
    mov x20, x4
    stp xzr, xzr, [x19]
    str wzr, [x20]
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x19]
    mov w11, #1
    str w11, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_jv_bool(x0=obj, x1=kp, x2=kn, x3=u32 *out) -> 0 ok, -1 bad type
.p2align 2
rq_jv_bool:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    str wzr, [x19]
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0]
    cmp x9, #JV_BOOL
    b.ne 9f
    ldr x9, [x0, #8]
    str w9, [x19]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rq_jv_opt_u8(x0=obj, x1=kp, x2=kn, x3=u32 *val_out, x4=u32 *has_out) -> 0 ok, -1 bad
.p2align 2
rq_jv_opt_u8:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x3
    mov x20, x4
    str wzr, [x19]
    str wzr, [x20]
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #8]
    cmp x9, #255
    b.hi 9f
    str w9, [x19]
    mov w10, #1
    str w10, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_jv_opt_u64(x0=obj, x1=kp, x2=kn, x3=u64 *val_out, x4=u32 *has_out) -> 0 ok, -1 bad
.p2align 2
rq_jv_opt_u64:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x3
    mov x20, x4
    str xzr, [x19]
    str wzr, [x20]
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_U64
    b.ne 9f
    ldr x9, [x0, #8]
    str x9, [x19]
    mov w10, #1
    str w10, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_format_created_offset(x0=const DATE *d, x1=STR *out): formats DATE via out_date, replacing trailing 'Z' with "+00:00"
.p2align 2
rq_format_created_offset:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR raw_date
    mov x19, x1                     // out
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    bl SYM(out_date)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x21, x22, [sp, #48]         // x21 = raw_p, x22 = raw_n
    cbz x22, 8f
    sub x22, x22, #1                // x22 = raw_n - 1
    ldrb w12, [x21, x22]
    cmp w12, #'Z'
    b.ne 8f
    add x0, x22, #7
    bl SYM(arena_alloc)
    mov x20, x0
    mov x1, x21
    mov x2, x22
    bl rq_memcpy
    add x0, x20, x22
    ADDR x1, rq_s_p0000
    mov x2, #6
    bl rq_memcpy
    add x22, x22, #6
    strb wzr, [x20, x22]
    stp x20, x22, [x19]
    b 9f
8:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x19]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rq_parse_saved_query(x0=raw_p, x1=raw_n, x2=SQ *out, x3=JSONV_ERR *jerr_opt) -> 0 ok, 1 json err, 2 schema err
.p2align 2
rq_parse_saved_query:
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]:   JSONV root (24B)
    // [sp, #72..103]:  JSONV_ERR local (32B)
    // [sp, #104..119]: DATE (16B)
    mov x19, x2                     // SQ *out
    mov x20, x3                     // jerr_opt
    add x2, sp, #48
    add x3, sp, #72
    cmp x20, #0
    csel x3, x3, x20, eq
    bl SYM(jsonv_parse)
    cbnz x0, .Lpsq_jerr

    // Root must be JV_OBJECT
    ldr x9, [sp, #48]
    cmp x9, #JV_OBJECT
    b.ne .Lpsq_serr

    // Zero out SQ
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]

    // Required: name (STR)
    add x0, sp, #48
    ADDR x1, rq_k_name
    mov x2, #4
    bl SYM(jsonv_get)
    cbz x0, .Lpsq_serr
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lpsq_serr
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x19, #SQ_NAME]

    // Optional: description (STR or NULL)
    add x0, sp, #48
    ADDR x1, rq_k_desc
    mov x2, #11
    add x3, x19, #SQ_DESC
    add x4, x19, #SQ_HAS_DESC
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    // Required: created_at (valid RFC3339 date)
    add x0, sp, #48
    ADDR x1, rq_k_created
    mov x2, #10
    bl SYM(jsonv_get)
    cbz x0, .Lpsq_serr
    ldr x9, [x0]
    cmp x9, #JV_STR
    b.ne .Lpsq_serr
    ldp x0, x1, [x0, #8]
    add x2, sp, #104
    bl SYM(date_read)
    cbnz x0, .Lpsq_serr
    add x0, sp, #104
    add x1, x19, #SQ_CREATED
    bl rq_format_created_offset

    // Required: filters (JV_OBJECT)
    add x0, sp, #48
    ADDR x1, rq_k_filters
    mov x2, #7
    bl SYM(jsonv_get)
    cbz x0, .Lpsq_serr
    ldr x9, [x0]
    cmp x9, #JV_OBJECT
    b.ne .Lpsq_serr
    mov x21, x0                     // filters JSONV*

    mov x0, #SF_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // SF *f
    str x22, [x19, #SQ_FILTERS]

    // Parse all 21 SavedFilters fields
    mov x0, x21
    ADDR x1, rq_k_status
    mov x2, #6
    add x3, x22, #SF_STATUS
    add x4, x22, #(SF_STATUS + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_type
    mov x2, #5
    add x3, x22, #SF_TYPE
    add x4, x22, #(SF_TYPE + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_assignee
    mov x2, #8
    add x3, x22, #SF_ASSIGNEE
    add x4, x22, #SF_HAS_ASSIGNEE
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_unassigned
    mov x2, #10
    add x3, x22, #SF_UNASSIGNED
    bl rq_jv_bool
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_id
    mov x2, #2
    add x3, x22, #SF_ID
    add x4, x22, #(SF_ID + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_label
    mov x2, #5
    add x3, x22, #SF_LABEL
    add x4, x22, #(SF_LABEL + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_label_any
    mov x2, #9
    add x3, x22, #SF_LABEL_ANY
    add x4, x22, #(SF_LABEL_ANY + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_excl_label
    mov x2, #13
    add x3, x22, #SF_EXCL_LABEL
    add x4, x22, #(SF_EXCL_LABEL + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_priority
    mov x2, #8
    add x3, x22, #SF_PRIORITY
    add x4, x22, #(SF_PRIORITY + 8)
    bl rq_jv_str_list
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_pmin
    mov x2, #12
    add x3, x22, #SF_PMIN
    add x4, x22, #SF_HAS_PMIN
    bl rq_jv_opt_u8
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_pmax
    mov x2, #12
    add x3, x22, #SF_PMAX
    add x4, x22, #SF_HAS_PMAX
    bl rq_jv_opt_u8
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_title_c
    mov x2, #14
    add x3, x22, #SF_TITLE_C
    add x4, x22, #SF_HAS_TITLE_C
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_desc_c
    mov x2, #13
    add x3, x22, #SF_DESC_C
    add x4, x22, #SF_HAS_DESC_C
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_notes_c
    mov x2, #14
    add x3, x22, #SF_NOTES_C
    add x4, x22, #SF_HAS_NOTES_C
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_all
    mov x2, #3
    add x3, x22, #SF_ALL
    bl rq_jv_bool
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_limit
    mov x2, #5
    add x3, x22, #SF_LIMIT
    add x4, x22, #SF_HAS_LIMIT
    bl rq_jv_opt_u64
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_offset
    mov x2, #6
    add x3, x22, #SF_OFFSET
    add x4, x22, #SF_HAS_OFFSET
    bl rq_jv_opt_u64
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_sort
    mov x2, #4
    add x3, x22, #SF_SORT
    add x4, x22, #SF_HAS_SORT
    bl rq_jv_opt_str
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_reverse
    mov x2, #7
    add x3, x22, #SF_REVERSE
    bl rq_jv_bool
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_deferred
    mov x2, #8
    add x3, x22, #SF_DEFERRED
    bl rq_jv_bool
    cbnz x0, .Lpsq_serr

    mov x0, x21
    ADDR x1, rq_k_overdue
    mov x2, #7
    add x3, x22, #SF_OVERDUE
    bl rq_jv_bool
    cbnz x0, .Lpsq_serr

    mov x0, #0
    b .Lpsq_ret
.Lpsq_jerr:
    mov x0, #1
    b .Lpsq_ret
.Lpsq_serr:
    mov x0, #2
.Lpsq_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret

// ============================================================================
// DB `config` table callbacks & `query list` sorting + formatting
// ============================================================================

// rq_list_push(x0=RQ_CTX *rq) -> SQ *slot
.p2align 2
rq_list_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #RQ_LIST_N]
    ldr x21, [x19, #RQ_LIST_CAP]
    cmp x20, x21
    b.lo 1f
    mov x9, #16
    lsl x10, x21, #1
    cmp x21, #0
    csel x21, x9, x10, eq
    lsl x0, x21, #6                 // * SQ_SIZE (64)
    bl SYM(arena_alloc)
    mov x9, x0
    ldr x1, [x19, #RQ_LIST_P]
    cbz x20, 15f
    lsl x2, x20, #6
    mov x0, x9
    stp x9, xzr, [sp, #-16]!
    bl rq_memcpy
    ldp x9, xzr, [sp], #16
15: str x9, [x19, #RQ_LIST_P]
    str x21, [x19, #RQ_LIST_CAP]
1:  ldr x9, [x19, #RQ_LIST_P]
    add x0, x9, x20, lsl #6
    add x20, x20, #1
    str x20, [x19, #RQ_LIST_N]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_list_cb(x0=DB_ROW*, x1=RQ_CTX *rq) -> 0
.p2align 2
rq_list_cb:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]:   DB_VAL[2] (48B)
    // [sp, #80..87]:   ncols
    // [sp, #96..159]:  SQ tmp (64B)
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    cmp x10, #12
    b.lo 8f
    mov x0, x9
    ADDR x1, rq_s_pfx_sq
    mov x2, #12
    bl SYM(k_equal)
    cbz x0, 8f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    add x2, sp, #96
    mov x3, #0
    bl rq_parse_saved_query
    cbnz x0, 8f                     // silently skip malformed saved_query rows in `query list`
    // Override SQ_NAME with key[12..] (matching asking.rt:409)
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    add x9, x9, #12
    sub x10, x10, #12
    stp x9, x10, [sp, #(96 + SQ_NAME)]
    mov x0, x19
    bl rq_list_push
    add x1, sp, #96
    mov x2, #SQ_SIZE
    bl rq_memcpy
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// rq_find_cb(x0=DB_ROW*, x1=RQ_CTX *rq) -> 0 or 1 (found)
.p2align 2
rq_find_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..79]: DB_VAL[2], [sp, #80]: ncols
    mov x19, x1
    add x1, sp, #32
    mov x2, #2
    add x3, sp, #80
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #80]
    cmp x9, #2
    b.lo 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    add x1, x19, #RQ_TARGET_KEY
    bl rq_str_eq
    cbz x0, 8f
    ldp x9, x10, [sp, #(32 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #RQ_FOUND_VAL]
    mov w11, #1
    str w11, [x19, #RQ_FOUND]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rq_sort_list(x0=RQ_CTX *rq): bottom-up mergesort on RQ_LIST by SQ_NAME (k_compare).
.p2align 2
rq_sort_list:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    ldp x19, x20, [x0, #RQ_LIST_P]
    cmp x20, #1
    b.ls 9f
    lsl x0, x20, #6
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, #1
1:  cmp x22, x20
    b.hs 9f
    mov x23, #0
2:  cmp x23, x20
    b.hs 8f
    add x24, x23, x22
    cmp x24, x20
    csel x24, x24, x20, lo
    add x25, x24, x22
    cmp x25, x20
    csel x25, x25, x20, lo
    mov x26, x23
    mov x27, x24
    mov x28, x23
3:  cmp x26, x24
    b.hs 5f
    cmp x27, x25
    b.hs 4f
    add x0, x19, x26, lsl #6
    add x1, x19, x27, lsl #6
    bl SYM(k_compare)
    cmp x0, #0
    b.gt 35f
    add x0, x21, x28, lsl #6
    add x1, x19, x26, lsl #6
    mov x2, #SQ_SIZE
    bl rq_memcpy
    add x26, x26, #1
    add x28, x28, #1
    b 3b
35: add x0, x21, x28, lsl #6
    add x1, x19, x27, lsl #6
    mov x2, #SQ_SIZE
    bl rq_memcpy
    add x27, x27, #1
    add x28, x28, #1
    b 3b
4:  cmp x26, x24
    b.hs 6f
    add x0, x21, x28, lsl #6
    add x1, x19, x26, lsl #6
    mov x2, #SQ_SIZE
    bl rq_memcpy
    add x26, x26, #1
    add x28, x28, #1
    b 4b
5:  cmp x27, x25
    b.hs 6f
    add x0, x21, x28, lsl #6
    add x1, x19, x27, lsl #6
    mov x2, #SQ_SIZE
    bl rq_memcpy
    add x27, x27, #1
    add x28, x28, #1
    b 5b
6:  add x0, x19, x23, lsl #6
    add x1, x21, x23, lsl #6
    sub x2, x25, x23
    lsl x2, x2, #6
    bl rq_memcpy
    mov x23, x25
    b 2b
8:  lsl x22, x22, #1
    b 1b
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rq_emit_str_arr_field(x0=STR *arr, x1=n, x2=hdr_p, x3=hdr_n, x4=u64 *first_flag)
.p2align 2
rq_emit_str_arr_field:
    cbz x1, 99f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // hdr_p
    mov x22, x3                     // hdr_n
    ldr x9, [x4]
    cbnz x9, 1f
    stp x4, xzr, [sp, #-16]!
    ADDR x0, rq_j_comma
    mov x1, #1
    bl SYM(out_bytes)
    ldp x4, xzr, [sp], #16
1:  str xzr, [x4]
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    mov x23, #0
2:  cmp x23, x20
    b.hs 3f
    cbz x23, 25f
    ADDR x0, rq_j_comma
    mov x1, #1
    bl SYM(out_bytes)
25: add x9, x19, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 2b
3:  ADDR x0, rq_j_rbr
    mov x1, #1
    bl SYM(out_bytes)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
99: ret

// rq_emit_comma_if(x0=u64 *first_flag)
.p2align 2
rq_emit_comma_if:
    ldr x9, [x0]
    cbnz x9, 1f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ADDR x0, rq_j_comma
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #16]
    str xzr, [x0]
    ldp x29, x30, [sp], #32
    ret
1:  str xzr, [x0]
    ret

// rq_emit_filters_json(x0=SF *f): emits inside of `"filters":{ ... }` (without outer braces)
.p2align 2
rq_emit_filters_json:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: first_flag (init 1)
    mov x19, x0
    mov x9, #1
    str x9, [sp, #32]
    add x20, sp, #32

    ldp x0, x1, [x19, #SF_STATUS]
    ADDR x2, rq_j_f_status
    mov x3, #rq_j_f_status_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldp x0, x1, [x19, #SF_TYPE]
    ADDR x2, rq_j_f_type
    mov x3, #rq_j_f_type_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldr w9, [x19, #SF_HAS_ASSIGNEE]
    cbz w9, 1f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_asgn
    mov x1, #rq_j_f_asgn_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #SF_ASSIGNEE]
    bl SYM(out_quoted)
1:  ldr w9, [x19, #SF_UNASSIGNED]
    cbz w9, 2f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_unasgn
    mov x1, #rq_j_f_unasgn_len
    bl SYM(out_bytes)
2:  ldp x0, x1, [x19, #SF_ID]
    ADDR x2, rq_j_f_id
    mov x3, #rq_j_f_id_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldp x0, x1, [x19, #SF_LABEL]
    ADDR x2, rq_j_f_lbl
    mov x3, #rq_j_f_lbl_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldp x0, x1, [x19, #SF_LABEL_ANY]
    ADDR x2, rq_j_f_lany
    mov x3, #rq_j_f_lany_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldp x0, x1, [x19, #SF_EXCL_LABEL]
    ADDR x2, rq_j_f_excl
    mov x3, #rq_j_f_excl_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldp x0, x1, [x19, #SF_PRIORITY]
    ADDR x2, rq_j_f_prio
    mov x3, #rq_j_f_prio_len
    mov x4, x20
    bl rq_emit_str_arr_field

    ldr w9, [x19, #SF_HAS_PMIN]
    cbz w9, 3f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_pmin
    mov x1, #rq_j_f_pmin_len
    bl SYM(out_bytes)
    ldr w0, [x19, #SF_PMIN]
    bl SYM(out_u64)
3:  ldr w9, [x19, #SF_HAS_PMAX]
    cbz w9, 4f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_pmax
    mov x1, #rq_j_f_pmax_len
    bl SYM(out_bytes)
    ldr w0, [x19, #SF_PMAX]
    bl SYM(out_u64)
4:  ldr w9, [x19, #SF_HAS_TITLE_C]
    cbz w9, 5f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_titlec
    mov x1, #rq_j_f_titlec_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #SF_TITLE_C]
    bl SYM(out_quoted)
5:  ldr w9, [x19, #SF_HAS_DESC_C]
    cbz w9, 6f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_descc
    mov x1, #rq_j_f_descc_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #SF_DESC_C]
    bl SYM(out_quoted)
6:  ldr w9, [x19, #SF_HAS_NOTES_C]
    cbz w9, 7f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_notesc
    mov x1, #rq_j_f_notesc_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #SF_NOTES_C]
    bl SYM(out_quoted)
7:  ldr w9, [x19, #SF_ALL]
    cbz w9, 8f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_all
    mov x1, #rq_j_f_all_len
    bl SYM(out_bytes)
8:  ldr w9, [x19, #SF_HAS_LIMIT]
    cbz w9, 9f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_limit
    mov x1, #rq_j_f_limit_len
    bl SYM(out_bytes)
    ldr x0, [x19, #SF_LIMIT]
    bl SYM(out_u64)
9:  ldr w9, [x19, #SF_HAS_OFFSET]
    cbz w9, 10f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_offset
    mov x1, #rq_j_f_offset_len
    bl SYM(out_bytes)
    ldr x0, [x19, #SF_OFFSET]
    bl SYM(out_u64)
10: ldr w9, [x19, #SF_HAS_SORT]
    cbz w9, 11f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_sort
    mov x1, #rq_j_f_sort_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #SF_SORT]
    bl SYM(out_quoted)
11: ldr w9, [x19, #SF_REVERSE]
    cbz w9, 12f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_rev
    mov x1, #rq_j_f_rev_len
    bl SYM(out_bytes)
12: ldr w9, [x19, #SF_DEFERRED]
    cbz w9, 13f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_def
    mov x1, #rq_j_f_def_len
    bl SYM(out_bytes)
13: ldr w9, [x19, #SF_OVERDUE]
    cbz w9, 14f
    mov x0, x20
    bl rq_emit_comma_if
    ADDR x0, rq_j_f_over
    mov x1, #rq_j_f_over_len
    bl SYM(out_bytes)
14: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_open_storage(x0=RQ_CTX *rq) -> 0 ok, >0 emitted error status, NOT_MINE
// Opens tracker (setup_open with setup_open_base fallback), rejects --no-db (checking JSONL first per open_storage), calls issue_all + db_open.
.p2align 2
rq_open_storage:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: POLICY *, [sp, #48..63]: STR raw_jsonl, [sp, #64..79]: STR abs_jsonl
    mov x19, x0
    ADDR x20, SYM(g_ctx)

    add x0, x19, #RQ_SETUP
    bl SYM(setup_open)
    cbz x0, 10f
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, .Lros_nm
    add x0, x19, #RQ_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lros_nm
    add x0, x19, #RQ_SETUP
    add x1, sp, #32
    bl SYM(policy_load_quiet)
    cbz x0, 10f
    cmp x0, #1
    b.ne .Lros_nm
    add x0, x19, #RQ_SETUP
    add x1, sp, #32
    bl SYM(policy_load)
    b .Lros_err

10: // Reject --no-db (CLI, config/env, or heal_startup RO fallback):
    // br's open_storage reads issues.jsonl BEFORE ensure_query_storage_available rejects --no-db (lib.rt:7326)!
    ldr x9, [x20, #CTX_FLAGS]
    tbnz x9, #1, 14f                // F_NO_DB
    bl SYM(setup_no_db)
    cbz x0, 20f
14: ldr w9, [x19, #(RQ_SETUP + SU_HAS_JSONL)]
    cbz w9, 15f
    ldr x0, [x19, #(RQ_SETUP + SU_JSONL)]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 15f
    ldr x0, [x19, #(RQ_SETUP + SU_JSONL)]
    add x1, sp, #64
    bl SYM(policy_canonical_path)
    cbz x0, 145f
    ldp x9, x10, [x19, #(RQ_SETUP + SU_JSONL)]
    stp x9, x10, [sp, #64]
145: add x0, sp, #48
    add x1, sp, #64
    mov x2, #0
    bl SYM(error_jsonl)
    tbz x0, #63, .Lros_err
    add x0, sp, #48
    bl SYM(bars_read)
15: ADDR x0, rq_f_no_db
    ADDR x1, rq_e_no_db
    mov x2, #rq_e_no_db_len
    bl SYM(error_validation)
    b .Lros_err

20: // For `query list` beside an existing DB: handle 0-byte empty DB (init empty schema-19 + sync_merge_pending_unknown)
    // and pending sync-merge DB (read saved_queries directly with auto-import disabled + sync_merge_pending warning)!
    ldr w9, [x19, #(RQ_SETUP + SU_HAS_DB)]
    cbz w9, 209f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_QUERY_LIST
    b.ne 209f
    mov x0, x19
    bl rq_try_query_list_special
    cbz x0, 30f                     // handled cleanly with RQ_DB open!
    cmp x0, #1
    b.ne .Lros_nm                   // NOT_MINE (unhandled pending merge / error)
    add x0, x19, #RQ_SETUP          // it reads nothing of the issues: the open database will do, behind an import if one is due
    bl SYM(rows_open)
    cbnz x0, 208f
    ldr x9, [x19, #(RQ_SETUP + SU_OPENED)]
    cbz x9, 209f
    add x10, x19, #RQ_DB
    mov x11, #0
205: ldr q0, [x9, x11]
    str q0, [x10, x11]
    add x11, x11, #16
    cmp x11, #DB_SIZE
    b.lo 205b
    b 30f
208: ldr x9, [x20, #CTX_FAULT]
    cbnz x9, 21f

209: // Load issues (triggers auto-import & validates JSONL)
    add x0, x19, #RQ_SETUP
    add x1, x19, #RQ_SET
    bl SYM(issue_all)
    cbz x0, 25f
    // For `query list`: if DB is sound and ready without needing import (e.g. an issues row
    // has an out-of-range datetime that `query list` never reads), open RQ_DB directly!
    ldr x9, [x20, #CTX_FAULT]
    cbnz x9, 21f
    ldr w9, [x19, #(RQ_SETUP + SU_HAS_DB)]
    cbz w9, 21f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_QUERY_LIST
    b.ne 21f
    ldr x0, [x19, #(RQ_SETUP + SU_DB)]
    add x1, x19, #RQ_DB
    bl SYM(db_open)
    cbnz x0, 21f
    add x0, x19, #RQ_DB
    add x1, x19, #RQ_SETUP
    bl SYM(store_ready)
    cbz x0, 30f
21: add x0, x19, #RQ_SETUP
    bl SYM(read_failed)
    b .Lros_err

25: // Open DB if present
    ldr w9, [x19, #(RQ_SETUP + SU_HAS_DB)]
    cbz w9, 30f
    ldr x0, [x19, #(RQ_SETUP + SU_DB)]
    add x1, x19, #RQ_DB
    bl SYM(db_open)
    cbnz x0, .Lros_nm
30: mov x0, #0
    b .Lros_ret
.Lros_err:
    mov x19, x0
    bl rq_clear_toon
    mov x0, x19
    b .Lros_ret
.Lros_nm:
    mov x0, #NOT_MINE
.Lros_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rq_try_query_list_special(x0=RQ_CTX *rq) -> 0 handled (RQ_DB open, warning in g_notice), 1 normal path, NOT_MINE error
// Handles 0-byte empty DB (writes empty cookie-61 schema-19 DB under locks + sync_merge_pending_unknown) and
// pending sync-merge DB (opens RQ_DB read-only without auto-import + sync_merge_pending warning).
.p2align 2
rq_try_query_list_special:
    sub sp, sp, #(112 + STAT_STRUCT + H_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]:   STR saved_notice
    // [sp, #64]:       PAGER *
    // [sp, #72]:       DB *tmp_db
    // [sp, #112..]:    STAT_STRUCT (144), then HOLD (H_SIZE=128) at 112 + STAT_STRUCT
    mov x19, x0
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(RQ_SETUP + SU_DB)]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, .Lqsp_norm
    add x9, sp, #112
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
    ldrh w11, [x9, #STAT_LINKS_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
    ldr w11, [x9, #STAT_LINKS_OFF]
#endif
    and w10, w10, #0170000
    cmp w10, #0100000
    b.ne .Lqsp_norm
    cmp w11, #1
    b.ne .Lqsp_norm
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, .Lqsp_chk_pm

    // 0-byte empty DB! Build fresh cookie-61 schema-19 DB in memory BEFORE taking locks.
    // Capture exact sync_merge_pending_unknown warning while DB is still 0 bytes, clear g_notice until commit succeeds!
    ldr x0, [x19, #(RQ_SETUP + SU_DB)]
    bl SYM(heal_emit_pm_unknown_for_db)
    cbnz x0, .Lqsp_nm
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #48]
    stp xzr, xzr, [x9]

    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #64]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #72]
    ldr x0, [sp, #64]
    ldr x1, [sp, #72]
    bl SYM(newdb_fresh)
    cbnz x0, .Lqsp_nm

    // Acquire HOLD_TWO + HOLD_OPENERS_EX
    add x0, x19, #RQ_SETUP
    mov x1, #(HOLD_TWO | HOLD_OPENERS_EX)
    add x2, sp, #(112 + STAT_STRUCT)
    bl SYM(hold_take)
    cbnz x0, .Lqsp_nm

    // Re-check under locks: SU_DB must STILL be a 0-byte regular file (nlink == 1)!
    mov x0, #AT_FDCWD
    ldr x1, [x19, #(RQ_SETUP + SU_DB)]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, .Lqsp_drop_nm
    add x9, sp, #112
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbnz x10, .Lqsp_drop_norm       // another process initialized it -> retry normal path!

    ldr x0, [sp, #64]
    add x1, x19, #RQ_SETUP
    add x2, sp, #(112 + STAT_STRUCT)
    bl SYM(pager_commit)
    mov x20, x0
    add x0, sp, #(112 + STAT_STRUCT)
    bl SYM(hold_drop)
    cbnz x20, .Lqsp_nm

    // Commit succeeded: publish saved sync_merge_pending_unknown warning and open RQ_DB!
    ADDR x9, SYM(g_notice)
    ldp x10, x11, [sp, #48]
    stp x10, x11, [x9]
    bl SYM(changes_done)            // this new database is whole, and what the command reads is behind it
    add x0, x19, #RQ_SETUP
    bl SYM(read_watch)
    ldr x0, [x19, #(RQ_SETUP + SU_DB)]
    add x1, x19, #RQ_DB
    bl SYM(db_open)
    cbnz x0, .Lqsp_nm
    mov x0, #0
    b .Lqsp_ret

.Lqsp_chk_pm:
    // Non-empty DB: check if it opens via db_open and has a pending sync-merge receipt
    add x0, x19, #RQ_SETUP
    bl SYM(read_watch)
    ldr x0, [x19, #(RQ_SETUP + SU_DB)]
    add x1, x19, #RQ_DB
    bl SYM(db_open)
    cbnz x0, .Lqsp_norm
    add x0, x19, #RQ_DB
    bl SYM(heal_emit_pending_merge_ro)
    tbnz x0, #63, .Lqsp_nm
    cbz x0, .Lqsp_norm
    mov x0, #0                      // pending merge warning emitted, RQ_DB open, skip auto-import!
    b .Lqsp_ret

.Lqsp_drop_norm:
    add x0, sp, #(112 + STAT_STRUCT)
    bl SYM(hold_drop)
.Lqsp_norm:
    mov x0, #1
    b .Lqsp_ret
.Lqsp_drop_nm:
    add x0, sp, #(112 + STAT_STRUCT)
    bl SYM(hold_drop)
.Lqsp_nm:
    mov x0, #NOT_MINE
.Lqsp_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(112 + STAT_STRUCT + H_SIZE)
    ret

// ============================================================================
// Public Entry Point 1: cmd_query_list (`br query list`)
// ============================================================================
FN(cmd_query_list)
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR clean_name, [sp, #80..95]: STR clean_desc

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #RQ_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_QUERY_LIST
    add x1, x19, #RQ_LINE
    bl SYM(line_command)
    cbnz x0, .Lcql_nm

    ldr w9, [x19, #(RQ_LINE + L_NWORDS)]
    cbnz w9, .Lcql_nm
    add x0, x19, #RQ_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcql_nm

    mov x0, x19
    bl rq_open_storage
    cbnz x0, .Lcql_ret

    // Walk DB config table if DB exists
    ldr w9, [x19, #(RQ_SETUP + SU_HAS_DB)]
    cbz w9, 5f
    ldr w1, [x19, #(RQ_DB + DB_ROOT_CONFIG)]
    cbz w1, 5f
    add x0, x19, #RQ_DB
    ADDR x2, rq_list_cb
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, .Lcql_nm
    mov x0, x19
    bl rq_sort_list

5:  // Determine output mode matching shell/src/asking.rt:546
    add x0, x19, #RQ_LINE
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cbnz x0, .Lcql_json
    add x0, x19, #RQ_LINE
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    cbnz x0, .Lcql_json
    add x0, x19, #RQ_LINE
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cbz x0, 6f
    bl rq_clear_toon
    b .Lcql_ok
6:  bl rq_detect_env_fmt
    cmp x0, #2
    b.eq .Lcql_json
    cmp x0, #4
    b.eq .Lcql_toon
    bl rq_clear_toon
    bl SYM(rich_mode)
    tbnz x0, #63, .Lcql_nm
    cbnz x0, .Lcql_rich
    b .Lcql_plain

.Lcql_toon:
    ldr x9, [x20, #CTX_FLAGS]
    orr x9, x9, #F_JSON
    orr x9, x9, #F_TOON
    str x9, [x20, #CTX_FLAGS]
    b .Lcql_emit_json

.Lcql_json:
    bl rq_clear_toon
.Lcql_emit_json:
    ADDR x0, rq_jl_open
    mov x1, #rq_jl_open_len
    bl SYM(out_bytes)
    ldp x22, x23, [x19, #RQ_LIST_P]
    mov x24, #0
10: cmp x24, x23
    b.hs 19f
    cbz x24, 11f
    ADDR x0, rq_j_comma
    mov x1, #1
    bl SYM(out_bytes)
11: add x9, x22, x24, lsl #6
    stp x9, xzr, [sp, #-16]!
    ADDR x0, rq_j_name
    mov x1, #rq_j_name_len
    bl SYM(out_bytes)
    ldp x9, xzr, [sp]
    ldp x0, x1, [x9, #SQ_NAME]
    bl SYM(out_quoted)
    ldp x9, xzr, [sp]
    ldr w10, [x9, #SQ_HAS_DESC]
    cbz w10, 12f
    ADDR x0, rq_j_desc
    mov x1, #rq_j_desc_len
    bl SYM(out_bytes)
    ldp x9, xzr, [sp]
    ldp x0, x1, [x9, #SQ_DESC]
    bl SYM(out_quoted)
12: ADDR x0, rq_j_created
    mov x1, #rq_j_created_len
    bl SYM(out_bytes)
    ldp x9, xzr, [sp]
    ldp x0, x1, [x9, #SQ_CREATED]
    bl SYM(out_quoted)
    ADDR x0, rq_j_filters
    mov x1, #rq_j_filters_len
    bl SYM(out_bytes)
    ldp x9, xzr, [sp], #16
    ldr x0, [x9, #SQ_FILTERS]
    bl rq_emit_filters_json
    ADDR x0, rq_j_rcb
    mov x1, #1
    bl SYM(out_bytes)
    ADDR x0, rq_j_rcb
    mov x1, #1
    bl SYM(out_bytes)
    add x24, x24, #1
    b 10b
19: ADDR x0, rq_jl_cnt
    mov x1, #rq_jl_cnt_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, rq_jl_end
    mov x1, #rq_jl_end_len
    bl SYM(out_bytes)
    b .Lcql_ok

.Lcql_rich:
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0                     // body TXT
    ldr x23, [x19, #RQ_LIST_N]
    cbnz x23, 30f
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, rq_t_none
    mov x3, #rq_t_none_len
    bl SYM(txt_add)
    b 39f
30: // Compute max cleaned name byte length
    mov x24, #0                     // max_w
    mov x14, #0                     // i
31: cmp x14, x23
    b.hs 32f
    ldr x9, [x19, #RQ_LIST_P]
    add x9, x9, x14, lsl #6
    stp x14, xzr, [sp, #-16]!
    ldp x0, x1, [x9, #SQ_NAME]
    add x2, sp, #(64 + 16)
    bl rq_clean_to_str
    ldp x14, xzr, [sp], #16
    ldr x10, [sp, #(64 + 8)]
    cmp x10, x24
    csel x24, x10, x24, hi
    add x14, x14, #1
    b 31b
32: // Emit rows
    mov x14, #0
33: cmp x14, x23
    b.hs 38f
    ldr x9, [x19, #RQ_LIST_P]
    add x9, x9, x14, lsl #6
    stp x14, x9, [sp, #-16]!
    ldp x0, x1, [x9, #SQ_NAME]
    add x2, sp, #(64 + 16)
    bl rq_clean_to_str
    mov x0, x22
    mov x1, #ST_BOLD
    bl SYM(txt_open)
    mov x0, x22
    ldp x1, x2, [sp, #(64 + 16)]
    bl SYM(txt_put)
    ldr x10, [sp, #(64 + 16 + 8)]
    sub x1, x24, x10
    cbz x1, 34f
    mov x0, x22
    bl SYM(txt_spaces)
34: mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, rq_t_sp2
    mov x3, #2
    bl SYM(txt_add)
    ldp x14, x9, [sp]
    ldr w10, [x9, #SQ_HAS_DESC]
    cbz w10, 35f
    ldp x0, x1, [x9, #SQ_DESC]
    add x2, sp, #(80 + 16)
    bl rq_clean_to_str
    mov x0, x22
    mov x1, #ST_DIM
    ldp x2, x3, [sp, #(80 + 16)]
    bl SYM(txt_add)
    b 36f
35: mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, rq_r_nodesc
    mov x3, #rq_r_nodesc_len
    bl SYM(txt_add)
36: mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, rq_t_nl
    mov x3, #1
    bl SYM(txt_add)
    ldp x14, x9, [sp], #16
    add x14, x14, #1
    b 33b
38: // Footer: "\n" + ST_DIM("<N> query(ies) total") + "\n"
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, rq_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x22
    mov x1, x23
    bl SYM(txt_number)
    mov x0, x22
    ADDR x1, rq_r_tot_tail
    mov x2, #rq_r_tot_tail_len
    bl SYM(txt_put)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, rq_t_nl
    mov x3, #1
    bl SYM(txt_add)
39: mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x24, x0
    mov x1, #ST_BOLD
    ADDR x2, rq_r_title
    mov x3, #rq_r_title_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, x24
    mov x2, #ST_NONE
    bl SYM(panel_out)
    cbnz x0, .Lcql_nm
    b .Lcql_ok

.Lcql_plain:
    ldp x22, x23, [x19, #RQ_LIST_P]
    cbnz x23, 40f
    ADDR x0, rq_t_none
    mov x1, #rq_t_none_len
    bl SYM(out_bytes)
    b .Lcql_ok
40: ADDR x0, rq_t_hdr
    mov x1, #rq_t_hdr_len
    bl SYM(out_bytes)
    mov x24, #0
41: cmp x24, x23
    b.hs 45f
    add x9, x22, x24, lsl #6
    stp x9, xzr, [sp, #-16]!
    ADDR x0, rq_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    ldp x9, xzr, [sp]
    ldp x0, x1, [x9, #SQ_NAME]
    mov x2, #0
    bl SYM(out_clean)
    ldp x9, xzr, [sp]
    ldr w10, [x9, #SQ_HAS_DESC]
    cbz w10, 42f
    ldr x11, [x9, #(SQ_DESC + 8)]
    cbz x11, 42f
    ADDR x0, rq_t_dash
    mov x1, #rq_t_dash_len
    bl SYM(out_bytes)
    ldp x9, xzr, [sp]
    ldp x0, x1, [x9, #SQ_DESC]
    mov x2, #0
    bl SYM(out_clean)
42: ldp x9, xzr, [sp], #16
    ADDR x0, rq_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x24, x24, #1
    b 41b
45: ADDR x0, rq_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, rq_t_tot_tail
    mov x1, #rq_t_tot_tail_len
    bl SYM(out_bytes)

.Lcql_ok:
    mov x0, #0
    b .Lcql_ret
.Lcql_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcql_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret
END(cmd_query_list)

// ============================================================================
// Synthetic `br list` argv builder & `cmd_query_run` (`br query run <name> [list opts]`)
// ============================================================================

// rq_argv_push(x0=RQ_CTX *rq, x1=const char *arg)
.p2align 2
rq_argv_push:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #RQ_SYN_ARGC]
    ldr x9, [x19, #RQ_SYN_CAP]
    cmp x21, x9
    b.lo 1f
    mov x10, #64
    lsl x11, x9, #1
    cmp x9, #0
    csel x9, x10, x11, eq
    lsl x0, x9, #3
    stp x9, xzr, [sp, #-16]!
    bl SYM(arena_alloc)
    ldp x9, xzr, [sp], #16
    mov x10, x0
    ldr x1, [x19, #RQ_SYN_ARGV]
    cbz x21, 15f
    lsl x2, x21, #3
    stp x9, x10, [sp, #-16]!
    bl rq_memcpy
    ldp x9, x10, [sp], #16
15: str x10, [x19, #RQ_SYN_ARGV]
    str x9, [x19, #RQ_SYN_CAP]
1:  ldr x9, [x19, #RQ_SYN_ARGV]
    str x20, [x9, x21, lsl #3]
    add x21, x21, #1
    str x21, [x19, #RQ_SYN_ARGC]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_argv_push_kv(x0=RQ_CTX *rq, x1=const char *pfx_eq, x2=val_p, x3=val_n):
// Allocates NUL-terminated "<pfx_eq><val>" and pushes it to synthetic argv.
.p2align 2
rq_argv_push_kv:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // rq
    mov x20, x1                     // pfx_eq
    mov x21, x2                     // val_p
    mov x22, x3                     // val_n
    mov x0, x20
    bl rq_c_len
    mov x23, x0                     // pfx_n
    add x0, x23, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    mov x1, x20
    mov x2, x23
    bl rq_memcpy
    add x0, x24, x23
    mov x1, x21
    mov x2, x22
    bl rq_memcpy
    add x9, x23, x22
    strb wzr, [x24, x9]
    mov x0, x19
    mov x1, x24
    bl rq_argv_push
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rq_argv_push_kv_cstr(x0=RQ_CTX *rq, x1=const char *pfx_eq, x2=const char *val_cstr)
.p2align 2
rq_argv_push_kv_cstr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x21
    bl rq_c_len
    mov x3, x0
    mov x2, x21
    mov x1, x20
    mov x0, x19
    bl rq_argv_push_kv
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rq_push_merged_list(x0=RQ_CTX *rq, w1=opt_slot, x2=const char *pfx_eq, x3=STR *saved_p, x4=u64 saved_n)
// If CLI passed opt_slot (count > 0), emits CLI values; else emits saved STR array.
.p2align 2
rq_push_merged_list:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: const char **cli_vals
    mov x19, x0                     // rq
    mov x20, x2                     // pfx_eq
    mov x21, x3                     // saved_p
    mov x22, x4                     // saved_n
    add x0, x19, #RQ_LINE
    // w1 already holds opt_slot
    add x2, sp, #64
    bl SYM(line_values)
    cbz x0, 10f
    // Emit CLI values
    mov x23, x0
    ldr x24, [sp, #64]
    mov x21, #0
1:  cmp x21, x23
    b.hs 99f
    mov x0, x19
    mov x1, x20
    ldr x2, [x24, x21, lsl #3]
    bl rq_argv_push_kv_cstr
    add x21, x21, #1
    b 1b
10: // Emit saved values
    mov x23, #0
11: cmp x23, x22
    b.hs 99f
    add x9, x21, x23, lsl #4
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [x9]
    bl rq_argv_push_kv
    add x23, x23, #1
    b 11b
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rq_push_merged_opt_str(x0=RQ_CTX *rq, w1=opt_slot, x2=const char *pfx_eq, x3=STR *saved, w4=saved_has)
.p2align 2
rq_push_merged_opt_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x2
    mov x21, x3
    mov w22, w4
    add x0, x19, #RQ_LINE
    bl SYM(line_value)
    cbz x0, 1f
    mov x2, x0
    mov x1, x20
    mov x0, x19
    bl rq_argv_push_kv_cstr
    b 9f
1:  cbz w22, 9f
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [x21]
    bl rq_argv_push_kv
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rq_push_merged_opt_u64(x0=RQ_CTX *rq, w1=opt_slot, x2=const char *pfx_eq, x3=u64 saved_val, w4=saved_has)
.p2align 2
rq_push_merged_opt_u64:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]: STR dec
    mov x19, x0
    mov x20, x2
    mov x21, x3
    mov w22, w4
    add x0, x19, #RQ_LINE
    bl SYM(line_value)
    cbz x0, 1f
    mov x2, x0
    mov x1, x20
    mov x0, x19
    bl rq_argv_push_kv_cstr
    b 9f
1:  cbz w22, 9f
    mov x0, x21
    add x1, sp, #48
    bl rq_u64_to_str
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [sp, #48]
    bl rq_argv_push_kv
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Public Entry Point 2: cmd_query_run (`br query run <name> [list options]`)
// ============================================================================
FN(cmd_query_run)
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..111]:  JSONV_ERR (32B)
    // [sp, #112..127]: saved CTX_NOW_SEC / CTX_NOW_NSEC
    // [sp, #128..143]: STR tmp

    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #RQ_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_QUERY_RUN
    add x1, x19, #RQ_LINE
    bl SYM(line_command)
    cbnz x0, .Lcqr_nm

    ldr w9, [x19, #(RQ_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .Lcqr_nm
    add x0, x19, #RQ_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcqr_nm

    // Extract & trim positional query name
    ldr x9, [x19, #(RQ_LINE + L_WORDS)]
    ldr x22, [x9]
    mov x0, x22
    bl rq_c_len
    mov x23, x0
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbz x0, .Lcqr_nm
    mov x0, x22
    mov x1, x23
    add x2, x19, #RQ_TRIM_NAME
    bl rq_trim_ascii

    // Open tracker, check --no-db, validate JSONL & open DB
    mov x0, x19
    bl rq_open_storage
    cbnz x0, .Lcqr_ret

    // Build target key "saved_query:" + trimmed_name
    ldp x22, x23, [x19, #RQ_TRIM_NAME]
    add x0, x23, #13
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, rq_s_pfx_sq
    mov x2, #12
    bl rq_memcpy
    add x0, x24, #12
    mov x1, x22
    mov x2, x23
    bl rq_memcpy
    add x9, x23, #12
    strb wzr, [x24, x9]
    stp x24, x9, [x19, #RQ_TARGET_KEY]

    // Lookup saved_query:<name> in DB config table
    ldr w9, [x19, #(RQ_SETUP + SU_HAS_DB)]
    cbz w9, .Lcqr_not_found
    ldr w1, [x19, #(RQ_DB + DB_ROOT_CONFIG)]
    cbz w1, .Lcqr_not_found
    add x0, x19, #RQ_DB
    ADDR x2, rq_find_cb
    mov x3, x19
    bl SYM(tree_walk)
    tbnz x0, #63, .Lcqr_nm
    ldr w9, [x19, #RQ_FOUND]
    cbz w9, .Lcqr_not_found

    // Parse saved query JSON strictly
    ldp x0, x1, [x19, #RQ_FOUND_VAL]
    add x2, x19, #RQ_SAVED_Q
    add x3, sp, #80
    bl rq_parse_saved_query
    cbz x0, .Lcqr_parsed
    cmp x0, #1
    b.eq .Lcqr_bad_json
    ADDR x0, rq_f_saved_q
    ADDR x1, rq_e_exp_obj
    mov x2, #rq_e_exp_obj_len
    bl SYM(error_validation)
    b .Lcqr_err

.Lcqr_bad_json:
    // Emit VALIDATION_FAILED("saved_query", "Invalid saved query format: " + jerr.msg)
    ldp x22, x23, [sp, #80]         // jerr.msg STR
    mov x9, #rq_e_fmt_pfx_len
    add x0, x23, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, rq_e_fmt_pfx
    mov x2, #rq_e_fmt_pfx_len
    bl rq_memcpy
    mov x9, #rq_e_fmt_pfx_len
    add x0, x24, x9
    mov x1, x22
    mov x2, x23
    bl rq_memcpy
    mov x9, #rq_e_fmt_pfx_len
    add x2, x23, x9
    ADDR x0, rq_f_saved_q
    mov x1, x24
    bl SYM(error_validation)
    b .Lcqr_err

.Lcqr_not_found:
    ldp x22, x23, [x19, #RQ_TRIM_NAME]
    mov x9, #(rq_e_q1_len + rq_e_notfound2_len)
    add x0, x23, x9
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ADDR x1, rq_e_q1
    mov x2, #rq_e_q1_len
    bl rq_memcpy
    mov x9, #rq_e_q1_len
    add x0, x24, x9
    mov x1, x22
    mov x2, x23
    bl rq_memcpy
    mov x9, #rq_e_q1_len
    add x10, x9, x23
    add x0, x24, x10
    ADDR x1, rq_e_notfound2
    mov x2, #rq_e_notfound2_len
    bl rq_memcpy
    mov x9, #(rq_e_q1_len + rq_e_notfound2_len)
    add x2, x23, x9
    ADDR x0, rq_f_query
    mov x1, x24
    bl SYM(error_validation)
    b .Lcqr_err

.Lcqr_parsed:
    // Build synthetic argv for `br [globals...] list [merged filters...] [display opts...]`
    ldr x22, [x19, #(RQ_SAVED_Q + SQ_FILTERS)]   // SF *saved

    // argv[0] = orig_argv[0]
    ldr x9, [x20, #CTX_ARGV]
    ldr x1, [x9]
    mov x0, x19
    bl rq_argv_push

    // Global options forwarded from RQ_LINE
    add x0, x19, #RQ_LINE
    mov w1, #OPT_DB
    bl SYM(line_value)
    cbz x0, 1f
    mov x2, x0
    ADDR x1, rq_o_db
    mov x0, x19
    bl rq_argv_push_kv_cstr
1:  add x0, x19, #RQ_LINE
    mov w1, #OPT_ACTOR
    bl SYM(line_value)
    cbz x0, 2f
    mov x2, x0
    ADDR x1, rq_o_actor
    mov x0, x19
    bl rq_argv_push_kv_cstr
2:  add x0, x19, #RQ_LINE
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cbnz x0, 25f
    add x0, x19, #RQ_LINE
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    cbz x0, 3f
25: mov x0, x19
    ADDR x1, rq_o_json
    bl rq_argv_push
3:  add x0, x19, #RQ_LINE
    mov w1, #OPT_NO_DAEMON
    bl SYM(line_flag)
    cbz x0, 4f
    mov x0, x19
    ADDR x1, rq_o_no_daemon
    bl rq_argv_push
4:  add x0, x19, #RQ_LINE
    mov w1, #OPT_NO_AUTO_FLUSH
    bl SYM(line_flag)
    cbz x0, 5f
    mov x0, x19
    ADDR x1, rq_o_no_flush
    bl rq_argv_push
5:  add x0, x19, #RQ_LINE
    mov w1, #OPT_NO_AUTO_IMPORT
    bl SYM(line_flag)
    cbz x0, 6f
    mov x0, x19
    ADDR x1, rq_o_no_import
    bl rq_argv_push
6:  add x0, x19, #RQ_LINE
    mov w1, #OPT_ALLOW_STALE
    bl SYM(line_flag)
    cbz x0, 7f
    mov x0, x19
    ADDR x1, rq_o_allow_stale
    bl rq_argv_push
7:  add x0, x19, #RQ_LINE
    mov w1, #OPT_LOCK_TIMEOUT
    bl SYM(line_value)
    cbz x0, 8f
    mov x2, x0
    ADDR x1, rq_o_lock_to
    mov x0, x19
    bl rq_argv_push_kv_cstr
8:  add x0, x19, #RQ_LINE
    mov w1, #OPT_QUIET
    bl SYM(line_flag)
    cbz x0, 9f
    mov x0, x19
    ADDR x1, rq_o_quiet
    bl rq_argv_push
9:  add x0, x19, #RQ_LINE
    mov w1, #OPT_NO_COLOR
    bl SYM(line_flag)
    cbz x0, 10f
    mov x0, x19
    ADDR x1, rq_o_no_color
    bl rq_argv_push
10: add x0, x19, #RQ_LINE
    mov w1, #OPT_NOW
    bl SYM(line_value)
    cbz x0, 11f
    mov x2, x0
    ADDR x1, rq_o_now
    mov x0, x19
    bl rq_argv_push_kv_cstr

11: // Command word: "list"
    mov x0, x19
    ADDR x1, rq_s_list_cmd
    bl rq_argv_push

    // Merged list filters (CLI replaces saved list; else saved)
    mov x0, x19
    mov w1, #OPT_STATUS
    ADDR x2, rq_o_status
    ldp x3, x4, [x22, #SF_STATUS]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_TYPE
    ADDR x2, rq_o_type
    ldp x3, x4, [x22, #SF_TYPE]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_ID
    ADDR x2, rq_o_id
    ldp x3, x4, [x22, #SF_ID]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_LABEL
    ADDR x2, rq_o_label
    ldp x3, x4, [x22, #SF_LABEL]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_LABEL_ANY
    ADDR x2, rq_o_label_any
    ldp x3, x4, [x22, #SF_LABEL_ANY]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_EXCLUDE_LABEL
    ADDR x2, rq_o_excl_label
    ldp x3, x4, [x22, #SF_EXCL_LABEL]
    bl rq_push_merged_list

    mov x0, x19
    mov w1, #OPT_PRIORITY
    ADDR x2, rq_o_priority
    ldp x3, x4, [x22, #SF_PRIORITY]
    bl rq_push_merged_list

    // Merged assignee / unassigned (exact asking.rt::merge_assignee & merge_unassigned!)
    add x0, x19, #RQ_LINE
    mov w1, #OPT_ASSIGNEE
    bl SYM(line_value)
    mov x23, x0                     // cli_assignee (or 0)
    add x0, x19, #RQ_LINE
    mov w1, #OPT_UNASSIGNED
    bl SYM(line_flag)
    mov x24, x0                     // cli_unassigned (0/1)
    cbz x23, 20f
    // cli_assignee present: emit --assignee=cli_a, and --unassigned iff cli_unassigned
    mov x0, x19
    ADDR x1, rq_o_assignee
    mov x2, x23
    bl rq_argv_push_kv_cstr
    cbz x24, 25f
    mov x0, x19
    ADDR x1, rq_o_unassigned
    bl rq_argv_push
    b 25f
20: cbnz x24, 21f
    // Neither cli_assignee nor cli_unassigned -> use saved!
    ldr w9, [x22, #SF_HAS_ASSIGNEE]
    cbz w9, 205f
    mov x0, x19
    ADDR x1, rq_o_assignee
    ldp x2, x3, [x22, #SF_ASSIGNEE]
    bl rq_argv_push_kv
205: ldr w9, [x22, #SF_UNASSIGNED]
    cbz w9, 25f
21: mov x0, x19
    ADDR x1, rq_o_unassigned
    bl rq_argv_push

25: // Merged optional scalars
    mov x0, x19
    mov w1, #OPT_PRIORITY_MIN
    ADDR x2, rq_o_pmin
    ldr w3, [x22, #SF_PMIN]
    ldr w4, [x22, #SF_HAS_PMIN]
    bl rq_push_merged_opt_u64

    mov x0, x19
    mov w1, #OPT_PRIORITY_MAX
    ADDR x2, rq_o_pmax
    ldr w3, [x22, #SF_PMAX]
    ldr w4, [x22, #SF_HAS_PMAX]
    bl rq_push_merged_opt_u64

    mov x0, x19
    mov w1, #OPT_TITLE_CONTAINS
    ADDR x2, rq_o_title_c
    add x3, x22, #SF_TITLE_C
    ldr w4, [x22, #SF_HAS_TITLE_C]
    bl rq_push_merged_opt_str

    mov x0, x19
    mov w1, #OPT_DESC_CONTAINS
    ADDR x2, rq_o_desc_c
    add x3, x22, #SF_DESC_C
    ldr w4, [x22, #SF_HAS_DESC_C]
    bl rq_push_merged_opt_str

    mov x0, x19
    mov w1, #OPT_NOTES_CONTAINS
    ADDR x2, rq_o_notes_c
    add x3, x22, #SF_NOTES_C
    ldr w4, [x22, #SF_HAS_NOTES_C]
    bl rq_push_merged_opt_str

    // Limit: default 0 (unlimited!) for `query run` when neither CLI nor saved sets --limit!
    mov x0, x19
    mov w1, #OPT_LIMIT
    ADDR x2, rq_o_limit
    ldr w9, [x22, #SF_HAS_LIMIT]
    ldr x10, [x22, #SF_LIMIT]
    cmp w9, #0
    csel x3, x10, xzr, ne
    mov w4, #1                      // ALWAYS emit --limit=<N> (default 0)!
    bl rq_push_merged_opt_u64

    mov x0, x19
    mov w1, #OPT_OFFSET
    ADDR x2, rq_o_offset
    ldr x3, [x22, #SF_OFFSET]
    ldr w4, [x22, #SF_HAS_OFFSET]
    bl rq_push_merged_opt_u64

    mov x0, x19
    mov w1, #OPT_SORT
    ADDR x2, rq_o_sort
    add x3, x22, #SF_SORT
    ldr w4, [x22, #SF_HAS_SORT]
    bl rq_push_merged_opt_str

    // Boolean filters: cli || saved
    add x0, x19, #RQ_LINE
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    ldr w9, [x22, #SF_ALL]
    orr x0, x0, x9
    cbz x0, 30f
    mov x0, x19
    ADDR x1, rq_o_all
    bl rq_argv_push
30: add x0, x19, #RQ_LINE
    mov w1, #OPT_REVERSE
    bl SYM(line_flag)
    ldr w9, [x22, #SF_REVERSE]
    orr x0, x0, x9
    cbz x0, 31f
    mov x0, x19
    ADDR x1, rq_o_reverse
    bl rq_argv_push
31: add x0, x19, #RQ_LINE
    mov w1, #OPT_DEFERRED
    bl SYM(line_flag)
    ldr w9, [x22, #SF_DEFERRED]
    orr x0, x0, x9
    cbz x0, 32f
    mov x0, x19
    ADDR x1, rq_o_deferred
    bl rq_argv_push
32: add x0, x19, #RQ_LINE
    mov w1, #OPT_OVERDUE
    bl SYM(line_flag)
    ldr w9, [x22, #SF_OVERDUE]
    orr x0, x0, x9
    cbz x0, 33f
    mov x0, x19
    ADDR x1, rq_o_overdue
    bl rq_argv_push

33: // CLI-only display options
    add x0, x19, #RQ_LINE
    mov w1, #OPT_LONG
    bl SYM(line_flag)
    cbz x0, 34f
    mov x0, x19
    ADDR x1, rq_o_long
    bl rq_argv_push
34: add x0, x19, #RQ_LINE
    mov w1, #OPT_PRETTY
    bl SYM(line_flag)
    cbz x0, 35f
    mov x0, x19
    ADDR x1, rq_o_pretty
    bl rq_argv_push
35: add x0, x19, #RQ_LINE
    mov w1, #OPT_TREE
    bl SYM(line_flag)
    cbz x0, 36f
    mov x0, x19
    ADDR x1, rq_o_tree
    bl rq_argv_push
36: add x0, x19, #RQ_LINE
    mov w1, #OPT_WRAP
    bl SYM(line_flag)
    cbz x0, 37f
    mov x0, x19
    ADDR x1, rq_o_wrap
    bl rq_argv_push
37: add x0, x19, #RQ_LINE
    mov w1, #OPT_STATS
    bl SYM(line_flag)
    cbz x0, 38f
    mov x0, x19
    ADDR x1, rq_o_stats
    bl rq_argv_push
38: add x0, x19, #RQ_LINE
    mov w1, #OPT_FIELDS
    bl SYM(line_value)
    cbz x0, 39f
    mov x2, x0
    ADDR x1, rq_o_fields
    mov x0, x19
    bl rq_argv_push_kv_cstr
39: add x0, x19, #RQ_LINE
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 40f
    mov x2, x0
    ADDR x1, rq_o_format
    mov x0, x19
    bl rq_argv_push_kv_cstr

40: // Null-terminate synthetic argv (append NULL slot)
    mov x0, x19
    mov x1, #0
    bl rq_argv_push
    ldr x9, [x19, #RQ_SYN_ARGC]
    sub x9, x9, #1                  // exclude trailing NULL from argc

    // Save CTX_NOW_SEC / CTX_NOW_NSEC, swap CTX_ARGC / CTX_ARGV, call line_read() + cmd_list()!
    ldp x25, x26, [x20, #CTX_NOW_SEC]
    stp x25, x26, [sp, #112]
    ldr x10, [x19, #RQ_SYN_ARGV]
    stp x9, x10, [x20, #CTX_ARGC]
    bl SYM(line_read)
    cbnz x0, .Lcqr_nm
    ldp x25, x26, [sp, #112]
    stp x25, x26, [x20, #CTX_NOW_SEC]

    bl SYM(cmd_list)
    cbz x0, .Lcqr_ret
    cmn x0, #1
    b.eq .Lcqr_nm
.Lcqr_err:
    mov x22, x0
    bl rq_clear_toon
    mov x0, x22
    b .Lcqr_ret

.Lcqr_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcqr_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret
END(cmd_query_run)

NOTE_STACK
