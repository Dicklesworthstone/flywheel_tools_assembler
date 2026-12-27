// cmd_dep.S (arm64): `br dep cycles`, `br dep list`, `br dep tree`, and `br graph` (fta-cji).
// Rules: SPEC.md S4.5, S4.10, S5.9, S21.6, S26.1-S26.12, S47.
// Reference: beads_rattle core cycles.rt, relations.rt, links.rt, tree.rt, saidshow.rt; shell links.rt, tree.rt, saidshow.rt.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"

// ID_RES offsets (matching ids.S)
#define IDR_ID         0
#define IDR_INDEX      16
#define IDR_MATCHES    24
#define IDR_NMATCHES   32
#define IDR_FLAGS      40
#define IDR_SIZE       48

// Shared command workspace (allocated zeroed in arena)
#define DW_SETUP       0      // SETUP (128)
#define DW_LINE        128    // LINE (32)
#define DW_SET         160    // SET (64)
#define DW_RES         224    // ID_RES (48)
#define DW_SIZE        288

// Directed edge (8 bytes): from -> to
#define ARC_FROM       0      // u32
#define ARC_TO         4      // u32
#define ARC_SIZE       8

// Cycle ring result (16 bytes)
#define RG_PATH        0      // u32 *
#define RG_LEN         8      // u32
#define RG_OVER        12     // u32 (1 if all nodes in SCC are terminal)
#define RG_SIZE        16

// `dep list` row (48 bytes)
#define DR_KIND        0      // STR (16)
#define DR_EXT         16     // STR (16)
#define DR_PEER        32     // u64 (issue index if !is_ext)
#define DR_DOWN        40     // u32 (1 = down/outgoing, 0 = up/incoming)
#define DR_IS_EXT      44     // u32 (1 = external: target)
#define DR_SIZE        48

// `dep list` sort context (32 bytes)
#define DLC_ISSUES     0      // const ISSUE *
#define DLC_ROWS       8      // const DEP_ROW *
#define DLC_ROOT_ID    16     // STR (16)
#define DLC_SIZE       32

// `dep tree` node item (64 bytes, pre-extracted for local + synthetic external nodes)
#define TI_ID          0      // STR (16)
#define TI_TITLE       16     // STR (16, already unescaped / ext_title)
#define TI_STATUS      32     // STR (16)
#define TI_PRIO        48     // u32
#define TI_RANK        52     // u32 (tree_status_rank)
#define TI_IS_EXT      56     // u32
#define TI_PAD         60     // u32
#define TI_SIZE        64

// `dep tree` emitted node (40 bytes)
#define TN_AT          0      // u32
#define TN_PARENT      4      // u32
#define TN_DEPTH       8      // u64
#define TN_PKEY        16     // u64
#define TN_KEY         24     // u64
#define TN_HAS_PAR     32     // u8
#define TN_TRUNC       33     // u8
#define TN_REPEAT      34     // u8
#define TN_SIZE        40

// `dep tree` DFS frame (32 bytes)
#define TF_AT          0      // u32
#define TF_PARENT      4      // u32
#define TF_DEPTH       8      // u64
#define TF_PKEY        16     // u64
#define TF_HAS_PAR     24     // u32
#define TF_PTOP        28     // i32 (index in path_pool, -1 if empty)
#define TF_SIZE        32

// `graph --all` component (64 bytes)
#define GC_NODES       0      // u32 *
#define GC_NNODES      8      // u64
#define GC_EDGES       16     // ARC *
#define GC_NEDGES      24     // u64
#define GC_ROOTS       32     // u32 *
#define GC_NROOTS      40     // u64
#define GC_DEPTHS      48     // u64 * (indexed by global issue index 0..N-1)
#define GC_SIZE        64

// Directions
#define DIR_DOWN       0
#define DIR_UP         1
#define DIR_BOTH       2

// Graph modes
#define GMODE_TEXT     0
#define GMODE_JSON     1
#define GMODE_COMPACT  2
#define GMODE_DOT      3

RODATA
dp_env_rust_log: .asciz "RUST_LOG="
dp_env_nocolor:  .asciz "NO_COLOR="
dp_env_term:     .asciz "TERM="
dp_lit_dumb:     .asciz "dumb"
dp_env_br_fmt:   .asciz "BR_OUTPUT_FORMAT="
dp_env_toon_fmt: .asciz "TOON_DEFAULT_FORMAT="
dp_tmpdir:       .asciz "TMPDIR="
dp_tmp:          .asciz "/tmp"
dp_leftovers:
    .asciz "/beads.db-wal"
    .asciz "/beads.db-journal"
    .asciz "/beads.db-shm"
    .asciz "/beads.db-wal-cert"
    .asciz "/beads.db-wal-cert-head"
    .asciz "/beads.db-fsqlite-ns-gate"
    .asciz "/beads.db-fsqlite-ns-use"
    .asciz "/.br_recovery"
    .asciz "/.fsqlite-migration-state"
    .byte 0

dp_lit_up:        .asciz "up"
dp_lit_both:      .asciz "both"
dp_lit_mermaid:   .asciz "mermaid"
dp_lit_json_w:    .asciz "json"
dp_lit_toon_w:    .asciz "toon"
dp_fld_type:      .asciz "type"
dp_fld_issue:     .asciz "issue"
dp_lit_ephemeral: .ascii "\"ephemeral\""
dp_lit_wisp_key:  .ascii "\"wisp\""
dp_lit_blocked:   .ascii "blocked"
dp_lit_open:      .ascii "open"
dp_lit_inprog:    .ascii "in_progress"
dp_lit_deferred:  .ascii "deferred"
dp_lit_closed:    .ascii "closed"
dp_lit_tombstone: .ascii "tombstone"
dp_lit_deleted:   .ascii "deleted"

// Allowed dependency types (11 canonical lowercase names, exact order of DEP_TYPE_NAMES)
dp_dt_0:  .asciz "blocks"
dp_dt_1:  .asciz "parent-child"
dp_dt_2:  .asciz "conditional-blocks"
dp_dt_3:  .asciz "waits-for"
dp_dt_4:  .asciz "related"
dp_dt_5:  .asciz "discovered-from"
dp_dt_6:  .asciz "replies-to"
dp_dt_7:  .asciz "relates-to"
dp_dt_8:  .asciz "duplicates"
dp_dt_9:  .asciz "supersedes"
dp_dt_10: .asciz "caused-by"

TEXT_LIT dp_dt_list, "blocks, parent-child, conditional-blocks, waits-for, related, discovered-from, replies-to, relates-to, duplicates, supersedes, caused-by"
TEXT_LIT dp_dt_err1, "Unknown dependency type: '"
TEXT_LIT dp_dt_err2, "'. Allowed types: "
TEXT_LIT dp_dt_h1,   "Did you mean --type "
TEXT_LIT dp_dt_h2,   "?"
TEXT_LIT dp_dt_h3,   "Use --type with one of: "
TEXT_LIT dp_dt_h4,   "."
TEXT_LIT dp_graph_no_id, "Issue ID required unless --all is specified"

// Shared JSON / text literals
TEXT_LIT dp_lbrack,      "["
TEXT_LIT dp_rbrack,      "]"
TEXT_LIT dp_rbrack_nl,   "]\n"
TEXT_LIT dp_lbrace,      "{"
TEXT_LIT dp_rbrace,      "}"
TEXT_LIT dp_rbrace_nl,   "}\n"
TEXT_LIT dp_comma,       ","
TEXT_LIT dp_comma_sp,    ", "
TEXT_LIT dp_nl,          "\n"
TEXT_LIT dp_sp,          " "
TEXT_LIT dp_two_sp,      "  "
TEXT_LIT dp_four_sp,     "    "
TEXT_LIT dp_eight_sp,    "        "
TEXT_LIT dp_colon_sp,    ": "
TEXT_LIT dp_true,        "true"
TEXT_LIT dp_false,       "false"
TEXT_LIT dp_null,        "null"
TEXT_LIT dp_arrow_r,     " -> "
TEXT_LIT dp_arrow_l,     " <- "
TEXT_LIT dp_hourglass,   "\xe2\x8f\xb3 "
TEXT_LIT dp_p_open,      " [P"
TEXT_LIT dp_p_mid,       "] ["
TEXT_LIT dp_rbrack_ln,   "]\n"

// `dep cycles` literals
TEXT_LIT dc_j_start,     "{\"cycles\":["
TEXT_LIT dc_j_count,     "],\"count\":"
TEXT_LIT dc_j_active,    ",\"active_count\":"
TEXT_LIT dc_j_arch,      ",\"archived_closed_count\":"
TEXT_LIT dc_j_total,     ",\"total_count\":"
TEXT_LIT dc_j_blocking,  ",\"blocking_only\":"
TEXT_LIT dc_j_incl,      ",\"include_closed\":"
TEXT_LIT dc_j_sc_act,    ",\"scope\":\"active\""
TEXT_LIT dc_j_sc_all,    ",\"scope\":\"active_and_archived\""
TEXT_LIT dc_j_act_cyc,   ",\"active_cycles\":["
TEXT_LIT dc_j_arch_cyc,  ",\"archived_closed_cycles\":["
TEXT_LIT dc_t_warn1,     "Warning: Found "
TEXT_LIT dc_t_warn2,     " cycle(s):\n"
TEXT_LIT dc_t_bdep,      "blocking dependency"
TEXT_LIT dc_t_dep,       "dependency"
TEXT_LIT dc_t_dot_sp,    ". "
TEXT_LIT dc_t_check,     "\xe2\x9c\x93 "
TEXT_LIT dc_t_no,        "No "
TEXT_LIT dc_t_no_act,    "No active "
TEXT_LIT dc_t_det_nl,    " cycles detected.\n"
TEXT_LIT dc_t_det_sp,    " cycles detected. "
TEXT_LIT dc_t_arch_hid,  " archived closed-only cycle(s) hidden; rerun with --include-closed to inspect them.\n"

// `dep list` literals
TEXT_LIT dl_j_iid,       "{\"issue_id\":"
TEXT_LIT dl_j_did,       ",\"depends_on_id\":"
TEXT_LIT dl_j_type,      ",\"type\":"
TEXT_LIT dl_j_title,     ",\"title\":"
TEXT_LIT dl_j_status,    ",\"status\":"
TEXT_LIT dl_j_prio,      ",\"priority\":"
TEXT_LIT dl_t_no_down,   "No dependencies for "
TEXT_LIT dl_t_no_up,     "No dependents for "
TEXT_LIT dl_t_no_both,   "No dependencies or dependents for "
TEXT_LIT dl_t_hdr_down,  "Dependencies of "
TEXT_LIT dl_t_hdr_up,    "Dependents of "
TEXT_LIT dl_t_hdr_both,  "Dependencies and dependents of "
TEXT_LIT dl_t_lparen,    " ("
TEXT_LIT dl_t_rparen_cn, "):\n"
TEXT_LIT dl_t_arr_down,  "  -> "
TEXT_LIT dl_t_arr_up,    "  <- "
TEXT_LIT dl_t_rparen_cl, "): "

// `dep tree` literals
TEXT_LIT dt_j_id,        "{\"id\":"
TEXT_LIT dt_j_title,     ",\"title\":"
TEXT_LIT dt_j_depth,     ",\"depth\":"
TEXT_LIT dt_j_pid,       ",\"parent_id\":"
TEXT_LIT dt_j_prio,      ",\"priority\":"
TEXT_LIT dt_j_status,    ",\"status\":"
TEXT_LIT dt_j_trunc,     ",\"truncated\":"
TEXT_LIT dt_j_repeat,    ",\"repeat\":"
TEXT_LIT dt_m_head,      "graph TD\n"
TEXT_LIT dt_m_node_p,    "    n"
TEXT_LIT dt_m_node_o,    "[\""
TEXT_LIT dt_m_node_c,    "]\"]\n"
TEXT_LIT dt_m_edge_m,    " --> n"
TEXT_LIT dt_t_branch,    "\xe2\x94\x9c\xe2\x94\x80\xe2\x94\x80 "
TEXT_LIT dt_t_trunc,     "\xe2\x94\x9c\xe2\x94\x80\xe2\x94\x80 (truncated) "
TEXT_LIT dt_t_repeat,    "\xe2\x94\x9c\xe2\x94\x80\xe2\x94\x80 (shown above) "

// `graph` literals
TEXT_LIT gr_j_root,      "{\"root\":"
TEXT_LIT gr_j_nodes,     ",\"nodes\":["
TEXT_LIT gr_j_edges,     ",\"edges\":["
TEXT_LIT gr_j_count,     ",\"count\":"
TEXT_LIT gr_j_comps,     "{\"components\":["
TEXT_LIT gr_j_tnodes,    "],\"total_nodes\":"
TEXT_LIT gr_j_tcomps,    ",\"total_components\":"
TEXT_LIT gr_j_cnodes,    "{\"nodes\":["
TEXT_LIT gr_j_croots,    "],\"roots\":["
TEXT_LIT gr_j_id,        "{\"id\":"
TEXT_LIT gr_j_title,     ",\"title\":"
TEXT_LIT gr_j_status,    ",\"status\":"
TEXT_LIT gr_j_prio,      ",\"priority\":"
TEXT_LIT gr_j_depth,     ",\"depth\":"
TEXT_LIT gr_d_head,      "digraph dependencies {\n    node [shape=box, style=\"rounded,filled\", fontname=\"sans-serif\"];\n"
TEXT_LIT gr_d_lbl,       "\" [label=\""
TEXT_LIT gr_d_nl_esc,    "\\n"
TEXT_LIT gr_d_fill,      "]\", fillcolor=\""
TEXT_LIT gr_d_penw,      ", penwidth=2"
TEXT_LIT gr_d_nend,      "];\n"
TEXT_LIT gr_d_e1,        "    \""
TEXT_LIT gr_d_e2,        "\" -> \""
TEXT_LIT gr_d_e3,        "\";\n"
TEXT_LIT gr_d_sub1,      "    subgraph cluster_"
TEXT_LIT gr_d_sub2,      " {\n        label=\"Component "
TEXT_LIT gr_d_sub3,      "\";\n"
TEXT_LIT gr_d_sub4,      "    }\n"
TEXT_LIT gr_col_open,    "lightblue"
TEXT_LIT gr_col_inprog,  "khaki"
TEXT_LIT gr_col_blocked, "lightcoral"
TEXT_LIT gr_col_def,     "lightcyan"
TEXT_LIT gr_col_closed,  "lightgrey"
TEXT_LIT gr_col_tomb,    "grey"
TEXT_LIT gr_col_white,   "white"
TEXT_LIT gr_t_semi_sp,   "; "
TEXT_LIT gr_t_depon,     " depends on: "
TEXT_LIT gr_t_larrow,    "\xe2\x86\x90 "
TEXT_LIT gr_t_root_tag,  " (root)"
TEXT_LIT gr_t_root_nl,   "] (root)\n"
TEXT_LIT gr_t_by_dep1,   " by depth ("
TEXT_LIT gr_t_by_dep2,   " total):\n\n"
TEXT_LIT gr_t_no_active, "No active issues found\n"
TEXT_LIT gr_t_dgraph,    "Dependency graph: "
TEXT_LIT gr_t_iss_in,    " issues in "
TEXT_LIT gr_t_comp_s,    " component(s)\n\n"
TEXT_LIT gr_t_comp_p,    "Component "
TEXT_LIT gr_t_comp_mid,  " issues, roots: "
TEXT_LIT gr_t_none,      "none"
TEXT_LIT gr_t_comp_end,  ", by depth):\n"

RELRO
.p2align 3
dp_dt_table:
    .quad dp_dt_0, 6
    .quad dp_dt_1, 12
    .quad dp_dt_2, 18
    .quad dp_dt_3, 9
    .quad dp_dt_4, 7
    .quad dp_dt_5, 15
    .quad dp_dt_6, 10
    .quad dp_dt_7, 10
    .quad dp_dt_8, 10
    .quad dp_dt_9, 10
    .quad dp_dt_10, 9

TEXT

.macro DPUT label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// ============================================================================
// Shared helpers
// ============================================================================

// dp_c_len(x0 = C string) -> x0 = byte length. Leaf.
.p2align 2
dp_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// dp_has_rust_log() -> x0 = 1 if RUST_LOG is set and non-empty, else 0.
.p2align 2
dp_has_rust_log:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, dp_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #0
    cset x0, ne
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret

// dp_is_rich() -> x0 = 1 if stdout would use Rich panels (panels.rt::tty_info), else 0.
// is_rich = !F_NO_COLOR && isatty(1) && (NO_COLOR unset or empty) && (TERM != "dumb" ASCII CI).
.p2align 2
dp_is_rich:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #3, 8f                 // F_NO_COLOR (bit 3 = 8)
    mov x0, #1
    bl SYM(sys_isatty)
    cbz x0, 8f
    ADDR x0, dp_env_nocolor
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f                     // NO_COLOR non-empty -> not rich
1:  ADDR x0, dp_env_term
    bl SYM(env_find)
    cbz x0, 7f
    ADDR x1, dp_lit_dumb
    bl dp_cstr_eq_lower
    cbnz x0, 8f                     // TERM == "dumb" (CI) -> not rich
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// dp_clear_toon(): clears F_TOON in g_ctx[CTX_FLAGS]. Leaf.
.p2align 2
dp_clear_toon:
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    ret

// dp_put_bool(x0 = 0 or non-zero): emits "true" or "false".
.p2align 2
dp_put_bool:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, 1f
    DPUT dp_true
    b 2f
1:  DPUT dp_false
2:  ldp x29, x30, [sp], #16
    ret

// dp_put_indent(x0 = depth): emits 2*depth spaces.
.p2align 2
dp_put_indent:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  cbz x19, 2f
    DPUT dp_two_sp
    sub x19, x19, #1
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dp_str_cmp(x0 = a.p, x1 = a.n, x2 = b.p, x3 = b.n) -> x0 (<0, 0, >0). Leaf.
.p2align 2
dp_str_cmp:
    cmp x1, x3
    csel x4, x1, x3, lo
    mov x5, #0
1:  cmp x5, x4
    b.hs 2f
    ldrb w6, [x0, x5]
    ldrb w7, [x2, x5]
    cmp w6, w7
    b.ne 3f
    add x5, x5, #1
    b 1b
3:  sub x0, x6, x7
    ret
2:  cmp x1, x3
    b.lo 4f
    b.hi 5f
    mov x0, #0
    ret
4:  mov x0, #-1
    ret
5:  mov x0, #1
    ret

// dp_str_eq(x0 = a.p, x1 = a.n, x2 = b.p, x3 = b.n) -> x0 = 1 if equal, else 0.
.p2align 2
dp_str_eq:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cmp x1, x3
    b.ne 9f
    mov x3, x1
    mov x1, x2
    mov x2, x3
    bl SYM(k_equal)
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #16
    ret

// dp_cstr_eq_lower(x0 = C string, x1 = lower_cstr) -> x0 = 1 if ASCII case-insensitive equal, else 0. Leaf.
.p2align 2
dp_cstr_eq_lower:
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

// dp_str_eq_lower(x0 = a.p, x1 = a.n, x2 = lower.p, x3 = lower.n) -> x0 = 1 or 0. Leaf.
.p2align 2
dp_str_eq_lower:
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

// dp_title_of(x0 = const ISSUE *, x1 = STR *out) -> 0 or NOT_MINE.
.p2align 2
dp_title_of:
    mov x2, x1
    mov x1, #I_TITLE
    b SYM(issue_text)

// dp_ext_title(x0 = ext.p, x1 = ext.n, x2 = STR *out): builds "\xe2\x8f\xb3 " + (ext[9..] if ':' in ext[9..] else ext).
.p2align 2
dp_ext_title:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // ext.p
    mov x20, x1                     // ext.n
    mov x21, x2                     // out
    mov x22, x19                    // body.p (default full ext)
    mov x9, x20                     // body.n
    cmp x20, #9
    b.ls 2f
    add x10, x19, #9
    sub x11, x20, #9
    mov x12, #0
1:  cmp x12, x11
    b.hs 2f
    ldrb w13, [x10, x12]
    cmp w13, #':'
    b.eq 15f
    add x12, x12, #1
    b 1b
15: mov x22, x10
    mov x9, x11
2:  str x9, [sp, #48]               // body.n
    add x0, x9, #4
    bl SYM(arena_alloc)
    mov w10, #0xe2
    strb w10, [x0]
    mov w10, #0x8f
    strb w10, [x0, #1]
    mov w10, #0xb3
    strb w10, [x0, #2]
    mov w10, #' '
    strb w10, [x0, #3]
    ldr x9, [sp, #48]
    mov x10, #0
3:  cmp x10, x9
    b.hs 4f
    ldrb w11, [x22, x10]
    add x12, x10, #4
    strb w11, [x0, x12]
    add x10, x10, #1
    b 3b
4:  add x9, x9, #4
    stp x0, x9, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dp_mergesort(x0 = u32 *arr, x1 = u64 n, x2 = int64_t (*cmp)(u32 a, u32 b, void *ctx), x3 = void *ctx):
// Stable O(N log N) bottom-up merge sort on u32 array.
.p2align 2
dp_mergesort:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = orig_arr
    // [sp, #104] = width
    cmp x1, #2
    b.lo 99f
    mov x19, x0                     // src
    mov x20, x1                     // n
    mov x21, x2                     // cmp
    mov x22, x3                     // ctx
    str x19, [sp, #96]
    lsl x0, x20, #2
    bl SYM(arena_alloc)
    mov x23, x0                     // dst
    mov x24, #1                     // width
1:  cmp x24, x20
    b.hs 80f
    str x24, [sp, #104]
    mov x25, #0                     // lo
2:  cmp x25, x20
    b.hs 70f
    ldr x24, [sp, #104]
    add x26, x25, x24               // mid = min(lo + width, n)
    cmp x26, x20
    csel x26, x20, x26, hi
    add x27, x26, x24               // hi = min(mid + width, n)
    cmp x27, x20
    csel x27, x20, x27, hi
    mov x28, x25                    // i = lo
    mov x24, x26                    // j = mid
    // k runs from lo..hi using [sp, #104] preserved, keep k in x25 (updated at end of merge)
3:  cmp x28, x26
    b.hs 5f
    cmp x24, x27
    b.hs 4f
    ldr w0, [x19, x28, lsl #2]
    ldr w1, [x19, x24, lsl #2]
    mov x2, x22
    blr x21
    cmp x0, #0
    b.gt 35f
    ldr w9, [x19, x28, lsl #2]
    str w9, [x23, x25, lsl #2]
    add x28, x28, #1
    add x25, x25, #1
    b 3b
35: ldr w9, [x19, x24, lsl #2]
    str w9, [x23, x25, lsl #2]
    add x24, x24, #1
    add x25, x25, #1
    b 3b
4:  cmp x28, x26
    b.hs 6f
    ldr w9, [x19, x28, lsl #2]
    str w9, [x23, x25, lsl #2]
    add x28, x28, #1
    add x25, x25, #1
    b 4b
5:  cmp x24, x27
    b.hs 6f
    ldr w9, [x19, x24, lsl #2]
    str w9, [x23, x25, lsl #2]
    add x24, x24, #1
    add x25, x25, #1
    b 5b
6:  b 2b
70: // Swap src and dst, double width
    mov x9, x19
    mov x19, x23
    mov x23, x9
    ldr x24, [sp, #104]
    lsl x24, x24, #1
    b 1b
80: // If result is in temp buffer, copy back to orig_arr
    ldr x9, [sp, #96]
    cmp x19, x9
    b.eq 99f
    mov x10, #0
81: cmp x10, x20
    b.hs 99f
    ldr w11, [x19, x10, lsl #2]
    str w11, [x9, x10, lsl #2]
    add x10, x10, #1
    b 81b
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dp_has_leftovers(x0 = SETUP *) -> 1 if DB sidecars exist without DB, else 0.
.p2align 2
dp_has_leftovers:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x20, x21, [x0, #SU_DIR]
    add x0, x21, #64
    bl SYM(arena_alloc)
    mov x19, x0
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x19, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x22, dp_leftovers
3:  ldrb w10, [x22]
    cbz w10, 7f
    add x11, x19, x21
4:  ldrb w10, [x22], #1
    strb w10, [x11], #1
    cbnz w10, 4b
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 3b
    tbnz x0, #63, 6f
    bl SYM(sys_close)
6:  mov x0, #1
    b 8f
7:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dp_has_temp() -> 1 if writable temp dir exists, else 0.
.p2align 2
dp_has_temp:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, dp_tmpdir
    bl SYM(env_find)
#ifndef OS_MAC
    cbnz x0, 1f
    ADDR x0, dp_tmp
#endif
1:  cbz x0, 8f
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #32
    bl SYM(sys_fstat)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cbnz x20, 8f
    ldrh w9, [sp, #(32 + STAT_MODE_OFF)]
    and w10, w9, #0300
    cmp w10, #0300
    b.eq 2f
    and w10, w9, #3
    cmp w10, #3
    b.ne 8f
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// dp_try_jsonl_err(x0 = SETUP *) -> br exit status or NOT_MINE.
.p2align 2
dp_try_jsonl_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #SU_CACHE]
    cbnz x9, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 1f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 9f
    mov x0, x19
    bl dp_has_leftovers
    cbnz x0, 9f
    mov x20, #1
    b 2f
1:  bl dp_has_temp
    cbz x0, 9f
    mov x20, #0
2:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    bl dp_clear_toon
    add x0, sp, #32
    add x1, x19, #SU_JSONL
    mov x2, x20
    bl SYM(error_jsonl)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dp_resolve_id(x0 = DW *dw, x1 = const char *raw, x2 = uint64_t *idx_out) -> 0 ok, NOT_MINE, or positive exit status (error emitted).
.p2align 2
dp_resolve_id:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR file (for wisp check)
    mov x19, x0                     // dw
    mov x20, x1                     // raw
    mov x21, x2                     // idx_out
    mov x0, x20
    bl dp_c_len
    mov x3, x0                      // raw_n
    add x0, x19, #DW_SET
    add x1, x19, #(DW_SETUP + SU_PREFIX)
    mov x2, x20
    add x4, x19, #DW_RES
    bl SYM(id_resolve)
    mov x22, x0
    cbz x22, 10f
    cmn x22, #1
    b.eq 95f
    // Under --no-db, if issues.jsonl mentions "ephemeral" or "wisp", return NOT_MINE on error so wisps never mismatch
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 5f                  // F_NO_DB
    ldr x0, [x19, #(DW_SETUP + SU_JSONL)]
    cbz x0, 5f
    add x1, sp, #64
    bl SYM(file_map)
    cbnz x0, 5f
    ldp x0, x1, [sp, #64]
    ADDR x2, dp_lit_ephemeral
    mov x3, #11
    bl SYM(k_has)
    cbnz x0, 95f
    ldp x0, x1, [sp, #64]
    ADDR x2, dp_lit_wisp_key
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 95f
5:  bl dp_clear_toon
    mov x0, x22
    add x1, x19, #DW_RES
    bl SYM(id_emit_error)
    b 99f
10: ldr x9, [x19, #(DW_RES + IDR_INDEX)]
    str x9, [x21]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dp_match_dep_type(x0 = p, x1 = n) -> x0 = canonical index 0..10, or -1 if unknown.
.p2align 2
dp_match_dep_type:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x0, x1, [sp, #48]
    add x0, sp, #48
    add x1, sp, #48
    bl SYM(text_lower)
    ldp x19, x20, [sp, #48]
    ADDR x21, dp_dt_table
    mov x22, #0
1:  cmp x22, #11
    b.hs 9f
    add x9, x21, x22, lsl #4
    ldp x2, x3, [x9]
    mov x0, x19
    mov x1, x20
    bl dp_str_eq_lower
    cbnz x0, 8f
    add x22, x22, #1
    b 1b
8:  mov x0, x22
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dp_levenshtein_u32(x0 = const u32 *a, x1 = m, x2 = const u32 *b, x3 = n) -> x0 = edit distance (capped at 99).
// Uses arena rows of length n+1 (n <= 18 here).
.p2align 2
dp_levenshtein_u32:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..119]  = prev[0..23] (24 * 4 = 96? Wait: max n=18, 20*4=80 bytes -> #48..127)
    // [sp, #128..191] = cur[0..19] (but 192 - 128 = 64 -> 16 u32s! Use 256 frame for 24 u32s each? No, simple stack #48..143 and #144..239 in -256!)
    // Actually check bounds: n is always <= 18 (max dep type len = 18), and if |m - n| > 2 distance > 2 immediately!
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    subs x9, x20, x22
    b.ge 1f
    neg x9, x9
1:  cmp x9, #2
    b.hi 90f                        // |m - n| > 2 -> distance > 2
    // Allocate two small rows in arena: 2 * (n + 1) * 4 bytes (<= 160 bytes)
    add x0, x22, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x9, x0                      // prev
    add x10, x22, #1
    add x10, x9, x10, lsl #2        // cur
    mov x11, #0
2:  cmp x11, x22
    b.hi 3f
    str w11, [x9, x11, lsl #2]
    add x11, x11, #1
    b 2b
3:  mov x11, #0                     // i = 0..m-1
4:  cmp x11, x20
    b.hs 80f
    add w12, w11, #1
    str w12, [x10]                  // cur[0] = i + 1
    ldr w13, [x19, x11, lsl #2]     // a[i]
    mov x14, #0                     // j = 0..n-1
5:  cmp x14, x22
    b.hs 6f
    ldr w15, [x21, x14, lsl #2]     // b[j]
    cmp w13, w15
    cset w15, ne                    // cost = (a[i] != b[j])
    ldr w16, [x9, x14, lsl #2]      // prev[j]
    add w16, w16, w15               // sub
    add x17, x14, #1
    ldr w15, [x9, x17, lsl #2]      // prev[j+1]
    add w15, w15, #1                // del
    cmp w15, w16
    csel w16, w15, w16, lo
    ldr w15, [x10, x14, lsl #2]     // cur[j]
    add w15, w15, #1                // ins
    cmp w15, w16
    csel w16, w15, w16, lo
    str w16, [x10, x17, lsl #2]
    add x14, x14, #1
    b 5b
6:  mov x15, x9                     // swap prev and cur
    mov x9, x10
    mov x10, x15
    add x11, x11, #1
    b 4b
80: ldr w0, [x9, x22, lsl #2]
    b 99f
90: mov x0, #99
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// dp_decode_utf8_norm(x0 = p, x1 = n, x2 = u32 *out) -> x0 = char count (normalizing ' '/'_' -> '-' and ASCII A..Z -> a..z). Leaf.
.p2align 2
dp_decode_utf8_norm:
    mov x3, #0                      // byte idx
    mov x4, #0                      // char count
1:  cmp x3, x1
    b.hs 9f
    ldrb w5, [x0, x3]
    tbz w5, #7, 2f                  // 1-byte ASCII
    cmp w5, #0xe0
    b.lo 3f                         // 2-byte
    cmp w5, #0xf0
    b.lo 4f                         // 3-byte
    // 4-byte
    add x6, x3, #3
    cmp x6, x1
    b.hs 9f
    and w5, w5, #0x07
    ldrb w6, [x0, x3]               // already in w5
    add x7, x3, #1
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x7, x3, #2
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x7, x3, #3
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x3, x3, #4
    b 5f
4:  add x6, x3, #2
    cmp x6, x1
    b.hs 9f
    and w5, w5, #0x0f
    add x7, x3, #1
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x7, x3, #2
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x3, x3, #3
    b 5f
3:  add x6, x3, #1
    cmp x6, x1
    b.hs 9f
    and w5, w5, #0x1f
    add x7, x3, #1
    ldrb w6, [x0, x7]
    and w6, w6, #0x3f
    orr w5, w6, w5, lsl #6
    add x3, x3, #2
    b 5f
2:  add x3, x3, #1
    cmp w5, #' '
    b.eq 21f
    cmp w5, #'_'
    b.ne 22f
21: mov w5, #'-'
    b 5f
22: sub w6, w5, #'A'
    cmp w6, #25
    b.hi 5f
    add w5, w5, #32
5:  str w5, [x2, x4, lsl #2]
    add x4, x4, #1
    b 1b
9:  mov x0, x4
    ret

// dp_emit_dep_type_err(x0 = raw.p, x1 = raw.n) -> br exit status (VALIDATION_FAILED, 4).
.p2align 2
dp_emit_dep_type_err:
    mov x2, #0
    b dp_emit_dep_type_err_wrapped

// dp_emit_dep_type_err_wrapped(x0 = raw.p, x1 = raw.n, x2 = const STR *wrap_ctx_or_null) -> status 4.
.p2align 2
dp_emit_dep_type_err_wrapped:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR hint
    // [sp, #96..111]  = scratch
    // [sp, #112..119] = wrap_ctx ptr (const STR * or 0)
    // [sp, #128..191] = STR jvals[4] (64B)
    // [sp, #192..223] = const char *keys[4] (32B)
    // [sp, #224..239] = STR ctx_json
    // [sp, #240..287] = STR msg_parts[3] (48B)
    mov x19, x0                     // raw.p
    mov x20, x1                     // raw.n
    str x2, [sp, #112]              // wrap_ctx
    bl dp_clear_toon

    // Build reason: "Unknown dependency type: '" + raw + "'. Allowed types: " + dp_dt_list (26 + 18 + 131 + 1 = 176)
    add x0, x20, #256
    bl SYM(arena_alloc)
    mov x21, x0                     // reason.p
    mov x22, #0                     // reason.n
    ADDR x9, dp_dt_err1
    mov x10, #dp_dt_err1_len
1:  cbz x10, 2f
    ldrb w11, [x9], #1
    strb w11, [x21, x22]
    add x22, x22, #1
    sub x10, x10, #1
    b 1b
2:  mov x9, #0
21: cmp x9, x20
    b.hs 3f
    ldrb w11, [x19, x9]
    strb w11, [x21, x22]
    add x22, x22, #1
    add x9, x9, #1
    b 21b
3:  ADDR x9, dp_dt_err2
    mov x10, #dp_dt_err2_len
31: cbz x10, 4f
    ldrb w11, [x9], #1
    strb w11, [x21, x22]
    add x22, x22, #1
    sub x10, x10, #1
    b 31b
4:  ADDR x9, dp_dt_list
    mov x10, #dp_dt_list_len
41: cbz x10, 5f
    ldrb w11, [x9], #1
    strb w11, [x21, x22]
    add x22, x22, #1
    sub x10, x10, #1
    b 41b

5:  // Find nearest_dep_type(raw): trim ASCII/Unicode whitespace first? Wait: Rust `s.trim()` trims Unicode white!
    add x23, x19, x20               // end
    mov x0, x19
    mov x1, x23
    bl SYM(skip_white)
    mov x24, x0                     // trimmed start
51: cmp x24, x23
    b.hs 54f
    mov x25, #3
52: sub x9, x23, x24
    cmp x9, x25
    b.lo 53f
    sub x0, x23, x25
    mov x1, x23
    bl SYM(white)
    cmp x0, x25
    b.ne 53f
    sub x23, x23, x25
    b 51b
53: sub x25, x25, #1
    cbnz x25, 52b
54: sub x25, x23, x24               // trimmed_len
    mov x26, #-1                    // best_idx (-1 = none)
    cbz x25, 70f
    stp x24, x25, [sp, #96]
    add x0, sp, #96
    add x1, sp, #96
    bl SYM(text_lower)
    ldp x24, x25, [sp, #96]

    // Decode trimmed into u32 normalized chars
    add x0, x25, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x23, x0                     // norm_u32
    mov x0, x24
    mov x1, x25
    mov x2, x23
    bl dp_decode_utf8_norm
    mov x24, x0                     // norm_chars
    cbz x24, 70f

    // Allocate cand_u32 (24 * 4 = 96 bytes)
    mov x0, #96
    bl SYM(arena_alloc)
    mov x25, x0                     // cand_u32

    // Pass A: exact match
    ADDR x9, dp_dt_table
    str x9, [sp, #96]
    mov x10, #0
60: cmp x10, #11
    b.hs 62f
    ldr x9, [sp, #96]
    add x11, x9, x10, lsl #4
    ldp x12, x13, [x11]
    cmp x24, x13
    b.ne 61f
    mov x14, #0
605:
    cmp x14, x24
    b.hs 609f
    ldr w15, [x23, x14, lsl #2]
    ldrb w16, [x12, x14]
    cmp w15, w16
    b.ne 61f
    add x14, x14, #1
    b 605b
609:
    mov x26, x10
    b 70f
61: add x10, x10, #1
    b 60b

62: // Pass B: unique prefix match
    mov x10, #0
    mov x11, #0                     // pref_count
    mov x12, #-1                    // pref_hit
621:
    cmp x10, #11
    b.hs 629f
    ldr x9, [sp, #96]
    add x13, x9, x10, lsl #4
    ldp x14, x15, [x13]
    cmp x24, x15
    b.hi 628f
    mov x16, #0
622:
    cmp x16, x24
    b.hs 625f
    ldr w17, [x23, x16, lsl #2]
    ldrb w0, [x14, x16]
    cmp w17, w0
    b.ne 628f
    add x16, x16, #1
    b 622b
625:
    mov x12, x10
    add x11, x11, #1
628:
    add x10, x10, #1
    b 621b
629:
    cmp x11, #1
    b.ne 63f
    mov x26, x12
    b 70f

63: // Pass C: Levenshtein <= 2
    mov x9, #3                      // best_d
    str x9, [sp, #104]
    mov x19, #0                     // i = 0..10 (reuse x19, raw no longer needed)
631:
    cmp x19, #11
    b.hs 70f
    ldr x9, [sp, #96]
    add x10, x9, x19, lsl #4
    ldp x11, x12, [x10]
    mov x13, #0
632:
    cmp x13, x12
    b.hs 633f
    ldrb w14, [x11, x13]
    str w14, [x25, x13, lsl #2]
    add x13, x13, #1
    b 632b
633:
    mov x0, x23
    mov x1, x24
    mov x2, x25
    mov x3, x12
    bl dp_levenshtein_u32
    ldr x9, [sp, #104]
    cmp x0, #2
    b.hi 635f
    cmp x0, x9
    b.hs 635f
    str x0, [sp, #104]
    mov x26, x19
635:
    add x19, x19, #1
    b 631b

70: // Build hint string into [sp, #80..95]
    tbnz x26, #63, 75f
    ADDR x9, dp_dt_table
    add x10, x9, x26, lsl #4
    ldp x23, x24, [x10]             // best name, len
    add x0, x24, #64
    bl SYM(arena_alloc)
    mov x25, x0
    mov x26, #0
    ADDR x9, dp_dt_h1
    mov x10, #dp_dt_h1_len
71: cbz x10, 72f
    ldrb w11, [x9], #1
    strb w11, [x25, x26]
    add x26, x26, #1
    sub x10, x10, #1
    b 71b
72: mov x9, #0
721:
    cmp x9, x24
    b.hs 73f
    ldrb w11, [x23, x9]
    strb w11, [x25, x26]
    add x26, x26, #1
    add x9, x9, #1
    b 721b
73: mov w11, #'?'
    strb w11, [x25, x26]
    add x26, x26, #1
    stp x25, x26, [sp, #80]
    b 80f

75: mov x0, #256
    bl SYM(arena_alloc)
    mov x25, x0
    mov x26, #0
    ADDR x9, dp_dt_h3
    mov x10, #dp_dt_h3_len
76: cbz x10, 77f
    ldrb w11, [x9], #1
    strb w11, [x25, x26]
    add x26, x26, #1
    sub x10, x10, #1
    b 76b
77: ADDR x9, dp_dt_list
    mov x10, #dp_dt_list_len
78: cbz x10, 79f
    ldrb w11, [x9], #1
    strb w11, [x25, x26]
    add x26, x26, #1
    sub x10, x10, #1
    b 78b
79: mov w11, #'.'
    strb w11, [x25, x26]
    add x26, x26, #1
    stp x25, x26, [sp, #80]

80: ldr x23, [sp, #112]             // wrap_ctx
    cbnz x23, 85f
    ADDR x0, dp_fld_type
    mov x1, x21
    mov x2, x22
    add x3, sp, #80
    bl SYM(error_validation_hint)
    b 89f
85: ADDR x0, dp_fld_type
    mov x1, #4
    add x2, sp, #128
    bl SYM(err_jtext)
    mov x0, x21
    mov x1, x22
    add x2, sp, #144
    bl SYM(err_jtext)
    ldp x0, x1, [sp, #80]
    add x2, sp, #160
    bl SYM(err_jtext)
    ldp x0, x1, [x23]
    add x2, sp, #176
    bl SYM(err_jtext)
    ADDR x9, dw_k_field
    ADDR x10, dw_k_reason
    stp x9, x10, [sp, #192]
    ADDR x9, dw_k_hint
    ADDR x10, dw_k_wrap
    stp x9, x10, [sp, #208]
    add x0, sp, #192
    add x1, sp, #128
    mov x2, #4
    add x3, sp, #224
    bl SYM(err_ctx_object)
    ldp x9, x10, [x23]
    stp x9, x10, [sp, #240]
    ADDR x9, dw_e_imp_valp
    mov x10, #dw_e_imp_valp_len
    stp x9, x10, [sp, #256]
    stp x21, x22, [sp, #272]
    ADDR x0, dw_ec_val
    add x1, sp, #240
    mov x2, #3
    add x3, sp, #80
    add x4, sp, #224
    bl SYM(error_put)
89: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// dp_check_env_word(x0 = "NAME=") -> 0 none/other, 1 json, 2 toon.
.p2align 2
dp_check_env_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    bl dp_c_len
    mov x20, x0
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, 9f
    add x20, x19, x20               // end
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  cmp x19, x20
    b.hs 9f
    mov x21, #3
2:  sub x9, x20, x19
    cmp x9, x21
    b.lo 3f
    sub x0, x20, x21
    mov x1, x20
    bl SYM(white)
    cmp x0, x21
    b.ne 3f
    sub x20, x20, x21
    b 1b
3:  sub x21, x21, #1
    cbnz x21, 2b
    sub x20, x20, x19               // len
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_json_w
    mov x3, #4
    bl dp_str_eq_lower
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_toon_w
    mov x3, #4
    bl dp_str_eq_lower
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
7:  mov x0, #1
    b 10f
8:  mov x0, #2
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dp_check_env_format() -> 0 none, 1 json, 2 toon.
.p2align 2
dp_check_env_format:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, dp_env_br_fmt
    bl dp_check_env_word
    cbnz x0, 1f
    ADDR x0, dp_env_toon_fmt
    bl dp_check_env_word
1:  ldp x29, x30, [sp], #16
    ret

// dp_out_mermaid_clean(x0 = p, x1 = n): out_clean(p, n, 0) then replaces '"' with '\'' in place.
.p2align 2
dp_out_mermaid_clean:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    ldp x9, x10, [x19, #CTX_OUT_PTR]
    mov x11, x20
1:  cmp x11, x10
    b.hs 2f
    ldrb w12, [x9, x11]
    cmp w12, #'"'
    b.ne 15f
    mov w12, #'\''
    strb w12, [x9, x11]
15: add x11, x11, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dp_out_dot_clean(x0 = p, x1 = n): out_clean(p, n, 0) then escapes '\\' and '"' with '\\'.
.p2align 2
dp_out_dot_clean:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    ldp x9, x10, [x19, #CTX_OUT_PTR]
    sub x21, x10, x20               // cleaned len
    // Fast scan: any '\' or '"' in cleaned slice?
    mov x11, #0
1:  cmp x11, x21
    b.hs 9f                         // none -> already in out buffer!
    add x12, x20, x11
    ldrb w13, [x9, x12]
    cmp w13, #'\\'
    b.eq 2f
    cmp w13, #'"'
    b.eq 2f
    add x11, x11, #1
    b 1b
2:  // Copy cleaned slice to arena (with escape expansion up to 2*len)
    lsl x0, x21, #1
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // escaped buf
    ldr x9, [x19, #CTX_OUT_PTR]
    add x9, x9, x20                 // cleaned start
    mov x10, #0                     // src i
    mov x11, #0                     // dst j
3:  cmp x10, x21
    b.hs 4f
    ldrb w12, [x9, x10]
    cmp w12, #'\\'
    b.eq 35f
    cmp w12, #'"'
    b.ne 36f
35: mov w13, #'\\'
    strb w13, [x22, x11]
    add x11, x11, #1
36: strb w12, [x22, x11]
    add x11, x11, #1
    add x10, x10, #1
    b 3b
4:  str x20, [x19, #CTX_OUT_LEN]    // rewind out buffer
    mov x0, x22
    mov x1, x11
    bl SYM(out_bytes)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dp_cmp_issue_id(w0 = idx_a, w1 = idx_b, x2 = const ISSUE *issues) -> x0 (<0, 0, >0).
.p2align 2
dp_cmp_issue_id:
    mov x9, #ISSUE_SIZE
    uxtw x10, w0
    uxtw x11, w1
    madd x10, x10, x9, x2
    madd x11, x11, x9, x2
    ldp x0, x1, [x10, #I_ID]
    ldp x2, x3, [x11, #I_ID]
    b dp_str_cmp

// dp_cmp_newest(w0 = idx_a, w1 = idx_b, x2 = const ISSUE *issues): priority asc, created_sec desc, created_ns desc, id asc.
.p2align 2
dp_cmp_newest:
    mov x9, #ISSUE_SIZE
    uxtw x10, w0
    uxtw x11, w1
    madd x10, x10, x9, x2
    madd x11, x11, x9, x2
    ldr w4, [x10, #I_PRIORITY]
    ldr w5, [x11, #I_PRIORITY]
    cmp w4, w5
    b.ne 1f
    ldr x4, [x10, #I_CREATED_SEC]
    ldr x5, [x11, #I_CREATED_SEC]
    cmp x4, x5
    b.ne 2f
    ldr w4, [x10, #I_CREATED_NS]
    ldr w5, [x11, #I_CREATED_NS]
    cmp w4, w5
    b.ne 3f
    ldp x0, x1, [x10, #I_ID]
    ldp x2, x3, [x11, #I_ID]
    b dp_str_cmp
1:  sub x0, x4, x5
    ret
2:  // Descending sec: if a.sec > b.sec return -1, else +1
    cmp x4, x5
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, gt
    ret
3:  // Descending ns: if a.ns > b.ns return -1, else +1
    cmp w4, w5
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, hi
    ret

// ============================================================================
// Subcommand 1: `br dep cycles` (CMD_DEP_CYCLES)
// ============================================================================

// dc_build_csr(x0 = const ARC *arcs, x1 = narcs, x2 = N, x3 = u32 **off_out, x4 = u32 **dst_out)
// Builds CSR for forward arcs (from -> to). To build reverse CSR, pass swapped arcs.
.p2align 2
dc_build_csr:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // arcs
    mov x20, x1                     // narcs
    mov x21, x2                     // N
    mov x22, x3                     // off_out
    mov x23, x4                     // dst_out

    add x0, x21, #2
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // off[N+1]
    add x0, x20, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // dst[narcs]

    // Count out-degree into off[from + 1]
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    add x10, x19, x9, lsl #3
    ldr w10, [x10]                  // from
    add x10, x10, #1
    ldr w11, [x24, x10, lsl #2]
    add w11, w11, #1
    str w11, [x24, x10, lsl #2]
    add x9, x9, #1
    b 1b
2:  // Prefix sum off[0..N]
    mov x9, #0
    mov w10, #0
3:  cmp x9, x21
    b.hi 4f
    ldr w11, [x24, x9, lsl #2]
    add w10, w10, w11
    str w10, [x24, x9, lsl #2]
    add x9, x9, #1
    b 3b
4:  // Temp cursor copy of off[0..N-1]
    add x0, x21, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x12, x0
    mov x9, #0
5:  cmp x9, x21
    b.hs 6f
    ldr w10, [x24, x9, lsl #2]
    str w10, [x12, x9, lsl #2]
    add x9, x9, #1
    b 5b
6:  mov x9, #0
7:  cmp x9, x20
    b.hs 8f
    add x13, x19, x9, lsl #3
    ldp w10, w11, [x13]             // from, to
    ldr w14, [x12, x10, lsl #2]
    str w11, [x25, x14, lsl #2]
    add w14, w14, #1
    str w14, [x12, x10, lsl #2]
    add x9, x9, #1
    b 7b
8:  str x24, [x22]
    str x25, [x23]
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dc_kahn_mark_alone(x0 = N, x1 = fwd_off, x2 = fwd_dst, x3 = u8 *alone):
// Marks nodes reachable by peeling in-degree 0 as alone[u] = 1.
.p2align 2
dc_kahn_mark_alone:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // N
    mov x20, x1                     // off
    mov x21, x2                     // dst
    mov x22, x3                     // alone
    cbz x19, 99f
    add x0, x19, #1
    lsl x0, x0, #3                  // indeg[N] + queue[N]
    bl SYM(arena_alloc)
    mov x23, x0                     // indeg
    add x10, x23, x19, lsl #2       // queue
    // Compute indeg from dst[0..off[N]-1]
    ldr w9, [x20, x19, lsl #2]      // M
    mov x11, #0
1:  cmp x11, x9
    b.hs 2f
    ldr w12, [x21, x11, lsl #2]
    ldr w13, [x23, x12, lsl #2]
    add w13, w13, #1
    str w13, [x23, x12, lsl #2]
    add x11, x11, #1
    b 1b
2:  mov x11, #0                     // q_head
    mov x12, #0                     // q_tail
    mov x13, #0
3:  cmp x13, x19
    b.hs 4f
    ldr w14, [x23, x13, lsl #2]
    cbnz w14, 35f
    str w13, [x10, x12, lsl #2]
    add x12, x12, #1
35: add x13, x13, #1
    b 3b
4:  cmp x11, x12
    b.hs 99f
    ldr w13, [x10, x11, lsl #2]
    add x11, x11, #1
    mov w14, #1
    strb w14, [x22, x13]
    add x14, x20, x13, lsl #2
    ldp w15, w16, [x14]
5:  cmp w15, w16
    b.hs 4b
    ldr w17, [x21, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x23, x17, lsl #2]
    sub w0, w0, #1
    str w0, [x23, x17, lsl #2]
    cbnz w0, 5b
    str w17, [x10, x12, lsl #2]
    add x12, x12, #1
    b 5b
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dc_put_rings_json(x0 = const ISSUE *issues, x1 = const RING *rings, x2 = nrings, x3 = filter: -1 all, 0 active, 1 over)
.p2align 2
dc_put_rings_json:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // issues
    mov x20, x1                     // rings
    mov x21, x2                     // nrings
    mov x22, x3                     // filter (-1 all, 0 active, 1 over)
    mov x23, #0                     // ring i
    mov x24, #1                     // is_first_ring
1:  cmp x23, x21
    b.hs 9f
    add x25, x20, x23, lsl #4       // &rings[i]
    tbnz x22, #63, 2f
    ldr w9, [x25, #RG_OVER]
    cmp x9, x22
    b.ne 8f
2:  cbnz x24, 3f
    DPUT dp_comma
3:  mov x24, #0
    DPUT dp_lbrack
    ldr x26, [x25, #RG_PATH]
    ldr w27, [x25, #RG_LEN]
    mov x28, #0
4:  cmp x28, x27
    b.hs 6f
    cbz x28, 5f
    DPUT dp_comma
5:  ldr w9, [x26, x28, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_quoted)
    add x28, x28, #1
    b 4b
6:  DPUT dp_rbrack
8:  add x23, x23, #1
    b 1b
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dc_find_way(x0 = u32 start, x1 = const SET *, x2 = const u32 *fwd_off, x3 = const u32 *fwd_dst, x4 = const u32 *scc_marks_and_gen_struct)
// scc_ctx struct (32 bytes): { u32 *scc_marks; u32 scc_gen; u32 total_arcs; u32 *dfs_seen; u32 dfs_gen; u32 *path_len_out; }
// Returns u32 *path in arena (length written to *path_len_out).
// Exact match to cycles.rt::way: DFS from start restricted to scc_marks[v]==scc_gen, neighbors sorted by ascending ID deduplicated.
#define DWC_MARKS    0
#define DWC_GEN      8
#define DWC_MARCS    12
#define DWC_DSEEN    16
#define DWC_DGEN     24
#define DWC_LENOUT   32
#define DWC_SIZE     40

.p2align 2
dc_find_way:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = fwd_off
    // [sp, #104] = fwd_dst
    // [sp, #112] = stack_arr (u32 *trail_idx)
    // [sp, #120] = stack_top
    // [sp, #128] = trails_arr (pair { u32 node, i32 prev } = 8B each)
    // [sp, #136] = trails_len
    mov w19, w0                     // start (goal)
    mov x20, x1                     // set
    str x2, [sp, #96]               // fwd_off
    str x3, [sp, #104]              // fwd_dst
    mov x21, x4                     // dwc

    ldr w22, [x21, #DWC_MARCS]      // total_arcs (upper bound on pushes)
    add x22, x22, #16
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    str x0, [sp, #112]              // stack_arr
    str xzr, [sp, #120]             // stack_top = 0
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // trails_arr
    str xzr, [sp, #136]             // trails_len = 0

    // Seed stack from `start` with prev = -1 (do NOT mark start in dfs_seen!)
    mov w23, w19                    // cur = start
    mov w24, #-1                    // cur_trail_idx = -1
    b .dfw_expand

.dfw_pop:
    ldr x9, [sp, #120]
    cbz x9, .dfw_empty
    sub x9, x9, #1
    str x9, [sp, #120]
    ldr x10, [sp, #112]
    ldr w24, [x10, x9, lsl #2]      // cur_trail_idx
    ldr x11, [sp, #128]
    add x11, x11, x24, lsl #3
    ldr w23, [x11]                  // cur = trails[cur_trail_idx].node
    cmp w23, w19
    b.eq .dfw_found
    // Check dfs_seen[cur]
    ldr x12, [x21, #DWC_DSEEN]
    ldr w13, [x21, #DWC_DGEN]
    ldr w14, [x12, x23, lsl #2]
    cmp w14, w13
    b.eq .dfw_pop
    str w13, [x12, x23, lsl #2]

.dfw_expand:
    // Collect neighbors of cur in scc_marks
    ldr x9, [sp, #96]
    add x9, x9, x23, lsl #2
    ldp w25, w26, [x9]              // lo, hi
    sub w27, w26, w25               // max degree
    cbz w27, .dfw_pop
    lsl x0, x27, #2
    bl SYM(arena_alloc)
    mov x28, x0                     // nbrs
    ldr x9, [sp, #104]              // fwd_dst
    ldr x10, [x21, #DWC_MARKS]
    ldr w11, [x21, #DWC_GEN]
    mov x27, #0                     // nnbrs
1:  cmp w25, w26
    b.hs 2f
    ldr w12, [x9, x25, lsl #2]
    add w25, w25, #1
    ldr w13, [x10, x12, lsl #2]
    cmp w13, w11
    b.ne 1b
    str w12, [x28, x27, lsl #2]
    add x27, x27, #1
    b 1b
2:  cbz x27, .dfw_pop
    // Sort nbrs by ascending issue ID
    mov x0, x28
    mov x1, x27
    ADDR x2, dp_cmp_issue_id
    ldr x3, [x20, #S_ISSUES]
    bl dp_mergesort
    // Deduplicate sorted nbrs in place
    mov x9, #1
    mov x10, #1
3:  cmp x9, x27
    b.hs 4f
    ldr w11, [x28, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x28, x12, lsl #2]
    cmp w11, w13
    b.eq 35f
    str w11, [x28, x10, lsl #2]
    add x10, x10, #1
35: add x9, x9, #1
    b 3b
4:  mov x27, x10                    // unique nnbrs
    // Push in reverse order so smallest ID is on top of stack
    ldr x11, [sp, #128]             // trails_arr
    ldr x12, [sp, #136]             // trails_len
    ldr x13, [sp, #112]             // stack_arr
    ldr x14, [sp, #120]             // stack_top
5:  cbz x27, 6f
    sub x27, x27, #1
    ldr w15, [x28, x27, lsl #2]
    add x16, x11, x12, lsl #3
    stp w15, w24, [x16]             // trails[t] = { node = nb, prev = cur_trail_idx }
    str w12, [x13, x14, lsl #2]     // stack[top] = t
    add x12, x12, #1
    add x14, x14, #1
    b 5b
6:  str x12, [sp, #136]
    str x14, [sp, #120]
    b .dfw_pop

.dfw_found:
    // Count path length walking prev from cur_trail_idx (w24) back to -1, plus leading `start`
    ldr x9, [sp, #128]
    mov w10, w24
    mov x25, #1                     // +1 for leading start
7:  tbnz w10, #31, 8f
    add x25, x25, #1
    add x11, x9, x10, lsl #3
    ldr w10, [x11, #4]
    b 7b
8:  lsl x0, x25, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // path_out
    str w19, [x26]                  // path[0] = start
    ldr x9, [sp, #128]
    mov w10, w24
    sub x11, x25, #1                // write from end down to 1
9:  tbnz w10, #31, 10f
    add x12, x9, x10, lsl #3
    ldp w13, w10, [x12]             // node, prev
    str w13, [x26, x11, lsl #2]
    sub x11, x11, #1
    b 9b
10: ldr x9, [x21, #DWC_LENOUT]
    str w25, [x9]
    mov x0, x26
    b 99f

.dfw_empty:
    mov x0, #4
    bl SYM(arena_alloc)
    str w19, [x0]
    ldr x9, [x21, #DWC_LENOUT]
    mov w10, #1
    str w10, [x9]
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// dep_cmd_cycles(void) -> exit status (0, 5, error status, or NOT_MINE).
.p2align 2
dep_cmd_cycles:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_json
    // [sp, #104] = is_quiet
    // [sp, #112] = blocking
    // [sp, #120] = over_too
    // [sp, #128] = fwd_off
    // [sp, #136] = fwd_dst
    // [sp, #144] = rev_off
    // [sp, #152] = rev_dst
    // [sp, #160] = rings_arr
    // [sp, #168] = nrings
    // [sp, #176] = active_cnt
    // [sp, #184] = over_cnt
    // [sp, #192] = narcs
    // [sp, #200] = order_arr
    // [sp, #208] = seen_arr
    // [sp, #216] = alone_arr
    // [sp, #224] = bfs_q / ahead / scc_marks / dfs_seen struct ptr
    // [sp, #232] = dwc ptr
    // [sp, #240] = 1 for a rich terminal
    str xzr, [sp, #240]
    bl dp_has_rust_log
    cbnz x0, .dcc_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // dw

    mov x0, #CMD_DEP_CYCLES
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dcc_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cbnz w9, .dcc_not_mine

    add x0, x19, #DW_LINE
    mov w1, #OPT_BLOCKING_ONLY
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #112]              // blocking

    add x0, x19, #DW_LINE
    mov w1, #OPT_INCLUDE_CLOSED
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #120]              // over_too

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x10, x9, #F_JSON
    str x10, [sp, #96]              // is_json
    mov x11, #0
    cbnz x10, 1f
    tst x9, #F_QUIET
    cset x11, ne
    str x11, [sp, #104]             // is_quiet
    cbnz x11, 2f
    bl SYM(rich_mode)               // whatever display.color says
    tbnz x0, #63, .dcc_not_mine
    str x0, [sp, #240]
    b 2f
1:  str xzr, [sp, #104]
2:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dcc_not_mine
    add x0, x19, #DW_SETUP
    add x1, x19, #DW_SET
    bl SYM(issue_all)
    cbz x0, 3f
    add x0, x19, #DW_SETUP
    bl dp_try_jsonl_err
    b .dcc_ret
3:  ldr x9, [x19, #(DW_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .dcc_not_mine

    // Collect blocking & parent-child arcs
    ldp x20, x21, [x19, #(DW_SET + S_ISSUES)] // issues, N
    str xzr, [sp, #168]             // nrings = 0
    str xzr, [sp, #176]             // active_cnt = 0
    str xzr, [sp, #184]             // over_cnt = 0
    cbz x21, .dcc_emit

    // Count total deps upper bound
    mov x9, x20
    mov x10, x21
    mov x22, #0                     // max_arcs
4:  cbz x10, 5f
    ldr w11, [x9, #I_NDEPS]
    add x22, x22, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 4b
5:  cbz x22, .dcc_emit
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // fwd_arcs
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // rev_arcs
    mov x25, #0                     // narcs
    mov x26, #0                     // u = 0..N-1
6:  cmp x26, x21
    b.hs 9f
    mov x9, #ISSUE_SIZE
    madd x9, x26, x9, x20
    ldr x27, [x9, #I_DEPS]
    ldr w28, [x9, #I_NDEPS]
7:  cbz w28, 8f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 75f
    str x0, [sp, #192]              // save kind
    add x0, x19, #DW_SET
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 75f
    ldr x9, [sp, #192]
    cmp x9, #2                      // parent-child: target -> u
    csel x10, x0, x26, eq           // from
    csel x11, x26, x0, eq           // to
    add x12, x23, x25, lsl #3
    stp w10, w11, [x12]
    add x12, x24, x25, lsl #3
    stp w11, w10, [x12]
    add x25, x25, #1
75: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 7b
8:  add x26, x26, #1
    b 6b
9:  str x25, [sp, #192]             // narcs
    cbz x25, .dcc_emit

    // Build fwd and rev CSRs
    mov x0, x23
    mov x1, x25
    mov x2, x21
    add x3, sp, #128
    add x4, sp, #136
    bl dc_build_csr
    mov x0, x24
    mov x1, x25
    mov x2, x21
    add x3, sp, #144
    add x4, sp, #152
    bl dc_build_csr

    // Kahn peel from both ends to mark alone[N]
    mov x0, x21
    bl SYM(arena_alloc)
    str x0, [sp, #216]              // alone[N]
    mov x0, x21
    ldr x1, [sp, #128]
    ldr x2, [sp, #136]
    ldr x3, [sp, #216]
    bl dc_kahn_mark_alone
    mov x0, x21
    ldr x1, [sp, #144]
    ldr x2, [sp, #152]
    ldr x3, [sp, #216]
    bl dc_kahn_mark_alone

    // Fast check: any node not alone?
    ldr x9, [sp, #216]
    mov x10, #0
10: cmp x10, x21
    b.hs .dcc_emit                  // all alone -> 0 cycles!
    ldrb w11, [x9, x10]
    cbz w11, 11f
    add x10, x10, #1
    b 10b

11: // Sort node indices by ascending ID
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #200]              // order[N]
    mov x9, #0
12: cmp x9, x21
    b.hs 13f
    str w9, [x0, x9, lsl #2]
    add x9, x9, #1
    b 12b
13: mov x1, x21
    ADDR x2, dp_cmp_issue_id
    mov x3, x20
    bl dp_mergesort

    // Allocate seen[N], rings[N], bfs buffers (4 * N * 4B: bfs_q, ahead, scc_marks, dfs_seen)
    mov x0, x21
    bl SYM(arena_alloc)
    str x0, [sp, #208]              // seen[N]
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [sp, #160]              // rings[N]
    lsl x0, x21, #4                 // 4 * N * 4
    bl SYM(arena_alloc)
    str x0, [sp, #224]              // bfs_q = +0, ahead = +4N, scc_marks = +8N, dfs_seen = +12N
    mov x0, #DWC_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #232]              // dwc

    mov x22, #0                     // order idx
    mov w23, #0                     // gen counter (incremented per SCC search)
.dcc_scc_loop:
    cmp x22, x21
    b.hs .dcc_emit
    ldr x9, [sp, #200]
    ldr w24, [x9, x22, lsl #2]      // start = order[i]
    add x22, x22, #1
    ldr x9, [sp, #208]              // seen
    ldrb w10, [x9, x24]
    cbnz w10, .dcc_scc_loop
    ldr x9, [sp, #216]              // alone
    ldrb w10, [x9, x24]
    cbnz w10, .dcc_scc_loop

    add w23, w23, #1                // new gen
    ldr x25, [sp, #224]             // bfs_q
    add x26, x25, x21, lsl #2       // ahead
    add x27, x26, x21, lsl #2       // scc_marks
    // Forward BFS from start
    str w24, [x25]
    str w23, [x26, x24, lsl #2]
    mov x9, #0                      // head
    mov x10, #1                     // tail
    ldr x11, [sp, #128]             // fwd_off
    ldr x12, [sp, #136]             // fwd_dst
20: cmp x9, x10
    b.hs 22f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
21: cmp w15, w16
    b.hs 20b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w23
    b.eq 21b
    str w23, [x26, x17, lsl #2]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 21b

22: // Backward BFS from start restricted to ahead[v] == gen
    str w24, [x25]
    str w23, [x27, x24, lsl #2]
    ldr x28, [sp, #208]             // seen
    mov w0, #1
    strb w0, [x28, x24]
    mov x9, #0                      // head
    mov x10, #1                     // tail (also scc_cnt!)
    ldr x11, [sp, #144]             // rev_off
    ldr x12, [sp, #152]             // rev_dst
23: cmp x9, x10
    b.hs 25f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
24: cmp w15, w16
    b.hs 23b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w23
    b.ne 24b
    ldr w0, [x27, x17, lsl #2]
    cmp w0, w23
    b.eq 24b
    str w23, [x27, x17, lsl #2]
    mov w0, #1
    strb w0, [x28, x17]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 24b

25: cmp x10, #2
    b.lo .dcc_scc_loop              // single-node SCC (including self-loop) ignored by `dep cycles`
    // Check if all nodes in SCC (bfs_q[0..x10-1]) are terminal
    mov w28, #1                     // over = 1
    mov x9, #0
26: cmp x9, x10
    b.hs 27f
    ldr w11, [x25, x9, lsl #2]
    mov x12, #ISSUE_SIZE
    madd x12, x11, x12, x20
    ldr w13, [x12, #I_BITS]
    tst w13, #IB_TERMINAL
    b.ne 265f
    mov w28, #0
    b 27f
265:
    add x9, x9, #1
    b 26b
27: // Find exact deterministic DFS way around this SCC
    ldr x25, [sp, #160]             // rings
    ldr x26, [sp, #168]             // nrings
    add x25, x25, x26, lsl #4       // &rings[nrings]
    ldr x4, [sp, #232]              // dwc
    str x27, [x4, #DWC_MARKS]
    str w23, [x4, #DWC_GEN]
    ldr x9, [sp, #192]
    str w9, [x4, #DWC_MARCS]
    add x9, x27, x21, lsl #2        // dfs_seen
    str x9, [x4, #DWC_DSEEN]
    str w23, [x4, #DWC_DGEN]
    add x9, x25, #RG_LEN
    str x9, [x4, #DWC_LENOUT]
    mov w0, w24                     // start
    add x1, x19, #DW_SET
    ldr x2, [sp, #128]              // fwd_off
    ldr x3, [sp, #136]              // fwd_dst
    bl dc_find_way
    str x0, [x25, #RG_PATH]
    str w28, [x25, #RG_OVER]
    add x26, x26, #1
    str x26, [sp, #168]
    cbnz w28, 28f
    ldr x9, [sp, #176]
    add x9, x9, #1
    str x9, [sp, #176]              // active_cnt++
    b .dcc_scc_loop
28: ldr x9, [sp, #184]
    add x9, x9, #1
    str x9, [sp, #184]              // over_cnt++
    b .dcc_scc_loop

.dcc_emit:
    ldr x22, [sp, #176]             // active_cnt
    ldr x23, [sp, #184]             // over_cnt
    ldr x24, [sp, #168]             // total_cnt
    cmp x22, #0
    mov x25, #5
    mov x9, #0
    csel x25, x25, x9, ne           // exit_status = active_cnt > 0 ? 5 : 0

    ldr x9, [sp, #104]              // is_quiet
    cbnz x9, .dcc_done

    ldr x9, [sp, #96]               // is_json
    cbz x9, .dcc_plain

    // JSON output
    ldr x26, [sp, #120]             // over_too
    DPUT dc_j_start
    mov x0, x20                     // issues
    ldr x1, [sp, #160]              // rings
    mov x2, x24
    mov x3, #-1
    cbnz x26, 30f
    mov x3, #0                      // active only
30: bl dc_put_rings_json
    DPUT dc_j_count
    ldr x26, [sp, #120]
    cmp x26, #0
    csel x0, x24, x22, ne
    bl SYM(out_u64)
    DPUT dc_j_active
    mov x0, x22
    bl SYM(out_u64)
    DPUT dc_j_arch
    mov x0, x23
    bl SYM(out_u64)
    DPUT dc_j_total
    mov x0, x24
    bl SYM(out_u64)
    DPUT dc_j_blocking
    ldr x0, [sp, #112]
    bl dp_put_bool
    DPUT dc_j_incl
    ldr x0, [sp, #120]
    bl dp_put_bool
    ldr x26, [sp, #120]
    cbnz x26, 32f
    DPUT dc_j_sc_act
    b 35f
32: DPUT dc_j_sc_all
    cbz x22, 33f
    DPUT dc_j_act_cyc
    mov x0, x20
    ldr x1, [sp, #160]
    mov x2, x24
    mov x3, #0
    bl dc_put_rings_json
    DPUT dp_rbrack
33: cbz x23, 35f
    DPUT dc_j_arch_cyc
    mov x0, x20
    ldr x1, [sp, #160]
    mov x2, x24
    mov x3, #1
    bl dc_put_rings_json
    DPUT dp_rbrack
35: DPUT dp_rbrace_nl
    b .dcc_done

.dcc_plain:
    ldr x26, [sp, #120]             // over_too
    cmp x26, #0
    csel x27, x24, x22, ne          // shown_cnt
    cbz x27, .dcc_plain_none
    ldr x9, [sp, #240]
    cbnz x9, .dcc_rich

    // Numbered cycle lines on stdout
    mov x21, #0                     // ring i
    mov x28, #0                     // printed number
40: cmp x21, x24
    b.hs 45f
    ldr x9, [sp, #160]
    add x9, x9, x21, lsl #4
    cbnz x26, 41f
    ldr w10, [x9, #RG_OVER]
    cbnz w10, 44f
41: str x9, [sp, #200]              // save &rings[i]
    add x28, x28, #1
    DPUT dp_two_sp
    mov x0, x28
    bl SYM(out_u64)
    DPUT dc_t_dot_sp
    ldr x9, [sp, #200]
    ldr x19, [x9, #RG_PATH]         // path (reuse x19)
    ldr w22, [x9, #RG_LEN]          // len (reuse x22)
    mov x23, #0                     // j
42: cmp x23, x22
    b.hs 43f
    cbz x23, 425f
    DPUT dp_arrow_r
425:
    ldr w9, [x19, x23, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x20
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_bytes)
    add x23, x23, #1
    b 42b
43: DPUT dp_nl
44: add x21, x21, #1
    b 40b

45: // Warning to stderr, which br writes before the cycles
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    DPUT dc_t_warn1
    mov x0, x27
    bl SYM(out_u64)
    DPUT dp_sp
    ldr x9, [sp, #112]              // blocking
    cbz x9, 46f
    DPUT dc_t_bdep
    b 47f
46: DPUT dc_t_dep
47: DPUT dc_t_warn2
    mov x0, x21
    bl SYM(out_as_note_first)
    b .dcc_done

.dcc_rich:                          // the ids of each cycle, for a panel
    lsl x0, x27, #3
    bl SYM(arena_alloc)
    str x0, [sp, #200]
    lsl x0, x27, #2
    bl SYM(arena_alloc)
    str x0, [sp, #208]
    mov x21, #0                     // ring
    mov x28, #0                     // of those that are shown
60: cmp x21, x24
    b.hs 64f
    ldr x9, [sp, #160]
    add x22, x9, x21, lsl #4
    add x21, x21, #1
    cbnz x26, 61f
    ldr w10, [x22, #RG_OVER]
    cbnz w10, 60b
61: ldr w19, [x22, #RG_LEN]
    lsl x0, x19, #4
    bl SYM(arena_alloc)
    ldr x9, [sp, #200]
    str x0, [x9, x28, lsl #3]
    ldr x9, [sp, #208]
    str w19, [x9, x28, lsl #2]
    add x28, x28, #1
    ldr x9, [x22, #RG_PATH]
62: cbz x19, 60b
    ldr w10, [x9], #4
    mov x11, #ISSUE_SIZE
    madd x10, x10, x11, x20
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x0], #16
    sub x19, x19, #1
    b 62b
64: ldr x0, [sp, #200]
    ldr x1, [sp, #208]
    mov x2, x28
    ldr x3, [sp, #112]
    bl SYM(dep_cycles_view)
    cbnz x0, .dcc_not_mine
    b .dcc_done

.dcc_plain_none:
    ldr x9, [sp, #240]
    cbz x9, 65f
    bl SYM(out_success)
    b 66f
65: DPUT dc_t_check
66:
    cbnz x26, 50f
    cbz x23, 50f
    // Hidden archived closed-only cycles
    DPUT dc_t_no_act
    ldr x9, [sp, #112]
    cbz x9, 48f
    DPUT dc_t_bdep
    b 49f
48: DPUT dc_t_dep
49: DPUT dc_t_det_sp
    mov x0, x23
    bl SYM(out_u64)
    DPUT dc_t_arch_hid
    b .dcc_done

50: DPUT dc_t_no
    ldr x9, [sp, #112]
    cbz x9, 51f
    DPUT dc_t_bdep
    b 52f
51: DPUT dc_t_dep
52: DPUT dc_t_det_nl

.dcc_done:
    mov x0, x25
    b .dcc_ret
.dcc_not_mine:
    mov x0, #NOT_MINE
.dcc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// ============================================================================
// Subcommand 2: `br dep list` (CMD_DEP_LIST)
// ============================================================================

// dl_cmp_tie(w0 = idx_a, w1 = idx_b, x2 = DLC *) -> x0 (<0, 0, >0).
// Matches relations.rt::tie_key: prio asc, created desc (local before ext for prio 2), id asc.
.p2align 2
dl_cmp_tie:
    mov x9, #DR_SIZE
    ldr x10, [x2, #DLC_ROWS]
    uxtw x11, w0
    uxtw x12, w1
    madd x11, x11, x9, x10          // row_a
    madd x12, x12, x9, x10          // row_b
    ldr x13, [x2, #DLC_ISSUES]
    ldr w14, [x11, #DR_IS_EXT]
    ldr w15, [x12, #DR_IS_EXT]
    mov x9, #ISSUE_SIZE
    // prio_a
    mov w4, #2
    cbnz w14, 1f
    ldr x16, [x11, #DR_PEER]
    madd x16, x16, x9, x13          // iss_a
    ldr w4, [x16, #I_PRIORITY]
1:  // prio_b
    mov w5, #2
    cbnz w15, 2f
    ldr x17, [x12, #DR_PEER]
    madd x17, x17, x9, x13          // iss_b
    ldr w5, [x17, #I_PRIORITY]
2:  cmp w4, w5
    b.ne 80f
    // Same priority: local before ext (ext has opposite(0) = 0xFF..FF)
    cmp w14, w15
    b.ne 81f
    cbnz w14, 3f                    // both ext -> compare ext IDs asc
    // Both local: created_sec desc, created_ns desc, id asc
    ldr x4, [x16, #I_CREATED_SEC]
    ldr x5, [x17, #I_CREATED_SEC]
    cmp x4, x5
    b.ne 82f
    ldr w4, [x16, #I_CREATED_NS]
    ldr w5, [x17, #I_CREATED_NS]
    cmp w4, w5
    b.ne 83f
    ldp x0, x1, [x16, #I_ID]
    ldp x2, x3, [x17, #I_ID]
    b dp_str_cmp
3:  ldp x0, x1, [x11, #DR_EXT]
    ldp x2, x3, [x12, #DR_EXT]
    b dp_str_cmp
80: sub x0, x4, x5
    ret
81: sub x0, x14, x15                // 0 - 1 = -1 (local first), 1 - 0 = +1
    ret
82: cmp x4, x5
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, gt
    ret
83: cmp w4, w5
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, hi
    ret

// dl_cmp_text(w0 = idx_a, w1 = idx_b, x2 = DLC *) -> x0 (<0, 0, >0).
// Matches links.rt::dep_text_key: prio asc, src_id asc, dst_id asc, kind asc.
.p2align 2
dl_cmp_text:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x9, #DR_SIZE
    ldr x10, [x2, #DLC_ROWS]
    uxtw x11, w0
    uxtw x12, w1
    madd x19, x11, x9, x10          // row_a
    madd x20, x12, x9, x10          // row_b
    mov x21, x2                     // dlc
    ldr x22, [x21, #DLC_ISSUES]
    mov x9, #ISSUE_SIZE

    ldr w14, [x19, #DR_IS_EXT]
    mov w4, #2
    mov x23, #0
    cbnz w14, 1f
    ldr x16, [x19, #DR_PEER]
    madd x23, x16, x9, x22          // iss_a
    ldr w4, [x23, #I_PRIORITY]
1:  ldr w15, [x20, #DR_IS_EXT]
    mov w5, #2
    mov x24, #0
    cbnz w15, 2f
    ldr x17, [x20, #DR_PEER]
    madd x24, x17, x9, x22          // iss_b
    ldr w5, [x24, #I_PRIORITY]
2:  cmp w4, w5
    b.eq 3f
    sub x0, x4, x5
    b 99f

3:  // Compare src_a vs src_b
    ldr w9, [x19, #DR_DOWN]
    cbnz w9, 31f
    ldp x0, x1, [x23, #I_ID]
    b 32f
31: ldp x0, x1, [x21, #DLC_ROOT_ID]
32: ldr w9, [x20, #DR_DOWN]
    cbnz w9, 33f
    ldp x2, x3, [x24, #I_ID]
    b 34f
33: ldp x2, x3, [x21, #DLC_ROOT_ID]
34: bl dp_str_cmp
    cbnz x0, 99f

    // Compare dst_a vs dst_b
    ldr w9, [x19, #DR_DOWN]
    cbz w9, 41f
    ldr w10, [x19, #DR_IS_EXT]
    cbnz w10, 40f
    ldp x0, x1, [x23, #I_ID]
    b 42f
40: ldp x0, x1, [x19, #DR_EXT]
    b 42f
41: ldp x0, x1, [x21, #DLC_ROOT_ID]
42: ldr w9, [x20, #DR_DOWN]
    cbz w9, 44f
    ldr w10, [x20, #DR_IS_EXT]
    cbnz w10, 43f
    ldp x2, x3, [x24, #I_ID]
    b 45f
43: ldp x2, x3, [x20, #DR_EXT]
    b 45f
44: ldp x2, x3, [x21, #DLC_ROOT_ID]
45: bl dp_str_cmp
    cbnz x0, 99f

    // Compare kind_a vs kind_b
    ldp x0, x1, [x19, #DR_KIND]
    ldp x2, x3, [x20, #DR_KIND]
    bl dp_str_cmp

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dl_emit_json_row(x0 = DLC *, x1 = const DEP_ROW *, x2 = is_first) -> 0 or NOT_MINE.
.p2align 2
dl_emit_json_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR title
    mov x19, x0                     // dlc
    mov x20, x1                     // row
    cbnz x2, 1f
    DPUT dp_comma
1:  ldr w21, [x20, #DR_IS_EXT]
    mov x22, #0
    cbnz w21, 2f
    ldr x9, [x19, #DLC_ISSUES]
    ldr x10, [x20, #DR_PEER]
    mov x11, #ISSUE_SIZE
    madd x22, x10, x11, x9          // peer issue
    mov x0, x22
    add x1, sp, #64
    bl dp_title_of
    cbnz x0, 95f
    b 3f
2:  ldp x0, x1, [x20, #DR_EXT]
    add x2, sp, #64
    bl dp_ext_title
3:  DPUT dl_j_iid
    ldr w9, [x20, #DR_DOWN]
    cbnz w9, 31f
    ldp x0, x1, [x22, #I_ID]
    b 32f
31: ldp x0, x1, [x19, #DLC_ROOT_ID]
32: bl SYM(out_quoted)
    DPUT dl_j_did
    ldr w9, [x20, #DR_DOWN]
    cbz w9, 34f
    cbnz w21, 33f
    ldp x0, x1, [x22, #I_ID]
    b 35f
33: ldp x0, x1, [x20, #DR_EXT]
    b 35f
34: ldp x0, x1, [x19, #DLC_ROOT_ID]
35: bl SYM(out_quoted)
    DPUT dl_j_type
    ldp x0, x1, [x20, #DR_KIND]
    bl SYM(out_quoted)
    DPUT dl_j_title
    ldp x0, x1, [sp, #64]
    bl SYM(out_quoted)
    DPUT dl_j_status
    cbnz w21, 41f
    ldp x0, x1, [x22, #I_STATUS]
    b 42f
41: ADDR x0, dp_lit_blocked
    mov x1, #7
42: bl SYM(out_quoted)
    DPUT dl_j_prio
    mov x0, #2
    cbnz w21, 43f
    ldr w0, [x22, #I_PRIORITY]
43: bl SYM(out_u64)
    DPUT dp_rbrace
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// dep_cmd_list(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_list:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = dir (0 down, 1 up, 2 both)
    // [sp, #104] = type_cstr (0 if none)
    // [sp, #112] = is_json
    // [sp, #120] = is_quiet
    // [sp, #128] = root_idx
    // [sp, #136] = filter_kind.p (0 if none)
    // [sp, #144] = filter_kind.n
    // [sp, #152] = rows_arr (DEP_ROW *)
    // [sp, #160] = ndown
    // [sp, #168] = nup
    // [sp, #176..207] = DLC (32 bytes)
    // [sp, #208..223] = STR title tmp
    // [sp, #224] = 1 for a rich terminal, [sp, #232] = what else is counted
    str xzr, [sp, #224]
    bl dp_has_rust_log
    cbnz x0, .dcl_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // dw

    mov x0, #CMD_DEP_LIST
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dcl_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .dcl_not_mine

    // Parse --direction
    mov x9, #DIR_DOWN
    str x9, [sp, #96]
    add x0, x19, #DW_LINE
    mov w1, #OPT_DIRECTION
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    ADDR x1, dp_lit_up
    bl SYM(c_equal)
    cbz x0, 1f
    mov x9, #DIR_UP
    str x9, [sp, #96]
    b 2f
1:  mov x0, x20
    ADDR x1, dp_lit_both
    bl SYM(c_equal)
    cbz x0, 2f
    mov x9, #DIR_BOTH
    str x9, [sp, #96]
2:  add x0, x19, #DW_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    str x0, [sp, #104]

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x10, x9, #F_JSON
    str x10, [sp, #112]             // is_json
    mov x11, #0
    cbnz x10, 3f
    tst x9, #F_QUIET
    cset x11, ne
    str x11, [sp, #120]             // is_quiet
    cbnz x11, 4f
    mov x9, #1                      // asked behind setup_open
    str x9, [sp, #224]
    b 4f
3:  str xzr, [sp, #120]

4:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dcl_not_mine
    add x0, x19, #DW_SETUP
    add x1, x19, #DW_SET
    bl SYM(issue_all)
    cbz x0, 5f
    add x0, x19, #DW_SETUP
    bl dp_try_jsonl_err
    b .dcl_ret
5:  ldr x9, [x19, #(DW_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .dcl_not_mine
    add x0, x19, #DW_SET
    bl SYM(setup_asks_others)
    cbnz x0, .dcl_not_mine
    ldr x9, [sp, #224]
    cbz x9, 51f
    bl SYM(view_mode)
    tbnz x0, #63, .dcl_not_mine
    cmp x0, #3
    csel x0, xzr, x0, eq
    str x0, [sp, #224]
51:

    // Resolve issue ID FIRST (matching shell/src/links.rt:115)
    ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldr x1, [x9]                    // raw_id
    mov x0, x19
    add x2, sp, #128
    bl dp_resolve_id
    cbnz x0, .dcl_ret

    // Validate --type SECOND
    stp xzr, xzr, [sp, #136]
    ldr x20, [sp, #104]
    cbz x20, 6f
    mov x0, x20
    bl dp_c_len
    mov x21, x0
    mov x0, x20
    mov x1, x21
    bl dp_match_dep_type
    tbz x0, #63, 55f
    mov x0, x20
    mov x1, x21
    bl dp_emit_dep_type_err
    b .dcl_ret
55: ADDR x9, dp_dt_table
    add x10, x9, x0, lsl #4
    ldp x11, x12, [x10]
    stp x11, x12, [sp, #136]        // filter_kind STR

6:  // Quiet non-JSON prints nothing once ID & type validated
    ldr x9, [sp, #120]
    cbnz x9, .dcl_ok

    // Count upper bound for rows_arr (all deps across all issues + root's deps)
    ldp x20, x21, [x19, #(DW_SET + S_ISSUES)] // issues, N
    ldr x22, [sp, #128]             // root_idx
    mov x9, #ISSUE_SIZE
    madd x23, x22, x9, x20          // root_iss
    ldp x9, x10, [x23, #I_ID]
    str x20, [sp, #(176 + DLC_ISSUES)]
    stp x9, x10, [sp, #(176 + DLC_ROOT_ID)]

    mov x9, x20
    mov x10, x21
    mov x24, #1                     // cap
7:  cbz x10, 8f
    ldr w11, [x9, #I_NDEPS]
    add x24, x24, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 7b
8:  mov x9, #DR_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    str x0, [sp, #152]              // rows_arr
    str x0, [sp, #(176 + DLC_ROWS)]
    mov x24, x0                     // rows_arr
    mov x25, #0                     // count (ndown first, then nup appended after)

    // Collect down ties if dir == DOWN or BOTH
    ldr x9, [sp, #96]
    cmp x9, #DIR_UP
    b.eq 15f
    ldr x26, [x23, #I_DEPS]
    ldr w27, [x23, #I_NDEPS]
10: cbz w27, 15f
    ldr x2, [sp, #136]
    cbz x2, 11f
    ldp x0, x1, [x26, #D_TYPE]
    ldr x3, [sp, #144]
    bl dp_str_eq_lower
    cbz x0, 14f
11: add x0, x19, #DW_SET
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 12f
    // Local down tie
    mov x9, #DR_SIZE
    madd x10, x25, x9, x24
    ldp x11, x12, [x26, #D_TYPE]
    stp x11, x12, [x10, #DR_KIND]
    stp xzr, xzr, [x10, #DR_EXT]
    str x0, [x10, #DR_PEER]
    mov w11, #1
    str w11, [x10, #DR_DOWN]
    str wzr, [x10, #DR_IS_EXT]
    add x25, x25, #1
    b 14f
12: ldp x0, x1, [x26, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 14f
    // External down tie
    mov x9, #DR_SIZE
    madd x10, x25, x9, x24
    ldp x11, x12, [x26, #D_TYPE]
    stp x11, x12, [x10, #DR_KIND]
    ldp x11, x12, [x26, #D_TARGET]
    stp x11, x12, [x10, #DR_EXT]
    str xzr, [x10, #DR_PEER]
    mov w11, #1
    str w11, [x10, #DR_DOWN]
    str w11, [x10, #DR_IS_EXT]
    add x25, x25, #1
14: add x26, x26, #DEP_SIZE
    sub w27, w27, #1
    b 10b

15: str x25, [sp, #160]             // ndown
    // Collect up ties if dir == UP or BOTH
    ldr x9, [sp, #96]
    cmp x9, #DIR_DOWN
    b.eq 25f
    mov x28, #0                     // issue i = 0..N-1
16: cmp x28, x21
    b.hs 25f
    mov x9, #ISSUE_SIZE
    madd x9, x28, x9, x20
    ldr x26, [x9, #I_DEPS]
    ldr w27, [x9, #I_NDEPS]
17: cbz w27, 20f
    ldp x0, x1, [x26, #D_TARGET]
    ldp x2, x3, [x23, #I_ID]
    bl dp_str_eq
    cbz x0, 19f
    ldr x2, [sp, #136]
    cbz x2, 18f
    ldp x0, x1, [x26, #D_TYPE]
    ldr x3, [sp, #144]
    bl dp_str_eq_lower
    cbz x0, 19f
18: mov x9, #DR_SIZE
    madd x10, x25, x9, x24
    ldp x11, x12, [x26, #D_TYPE]
    stp x11, x12, [x10, #DR_KIND]
    stp xzr, xzr, [x10, #DR_EXT]
    str x28, [x10, #DR_PEER]
    str wzr, [x10, #DR_DOWN]
    str wzr, [x10, #DR_IS_EXT]
    add x25, x25, #1
19: add x26, x26, #DEP_SIZE
    sub w27, w27, #1
    b 17b
20: add x28, x28, #1
    b 16b

25: ldr x26, [sp, #160]             // ndown
    sub x27, x25, x26               // nup
    str x27, [sp, #168]             // nup

    ldr x9, [sp, #112]              // is_json
    cbz x9, .dcl_plain

    // JSON: sort down[0..ndown-1] by tie_key, then up[ndown..total-1] by tie_key
    add x0, x25, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x28, x0                     // idx_arr
    mov x9, #0
26: cmp x9, x25
    b.hs 27f
    str w9, [x28, x9, lsl #2]
    add x9, x9, #1
    b 26b
27: mov x0, x28
    mov x1, x26
    ADDR x2, dl_cmp_tie
    add x3, sp, #176
    bl dp_mergesort
    add x0, x28, x26, lsl #2
    mov x1, x27
    ADDR x2, dl_cmp_tie
    add x3, sp, #176
    bl dp_mergesort

    DPUT dp_lbrack
    mov x21, #0                     // i = 0..total-1
28: cmp x21, x25
    b.hs 29f
    ldr w9, [x28, x21, lsl #2]
    mov x10, #DR_SIZE
    madd x1, x9, x10, x24
    add x0, sp, #176
    cmp x21, #0
    cset x2, eq
    bl dl_emit_json_row
    cbnz x0, .dcl_not_mine
    add x21, x21, #1
    b 28b
29: DPUT dp_rbrack_nl
    b .dcl_ok

.dcl_plain:
    cbnz x25, 35f
    // Empty text
    ldr x9, [sp, #224]
    cbz x9, 30f
    bl SYM(out_info)
30: ldr x9, [sp, #96]
    cmp x9, #DIR_DOWN
    b.eq 31f
    cmp x9, #DIR_UP
    b.eq 32f
    DPUT dl_t_no_both
    b 33f
31: DPUT dl_t_no_down
    b 33f
32: DPUT dl_t_no_up
33: ldp x0, x1, [x23, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_nl
    b .dcl_ok

35: ldr x9, [sp, #224]
    cbnz x9, .dcl_rich
    // Non-empty plain text
    ldr x9, [sp, #96]
    cmp x9, #DIR_DOWN
    b.eq 36f
    cmp x9, #DIR_UP
    b.eq 37f
    DPUT dl_t_hdr_both
    b 38f
36: DPUT dl_t_hdr_down
    b 38f
37: DPUT dl_t_hdr_up
38: ldp x0, x1, [x23, #I_ID]
    bl SYM(out_bytes)
    DPUT dl_t_lparen
    mov x0, x25
    bl SYM(out_u64)
    DPUT dl_t_rparen_cn

    // Sort ALL rows together by dep_text_key
    lsl x0, x25, #2
    bl SYM(arena_alloc)
    mov x28, x0
    mov x9, #0
39: cmp x9, x25
    b.hs 40f
    str w9, [x28, x9, lsl #2]
    add x9, x9, #1
    b 39b
40: mov x0, x28
    mov x1, x25
    ADDR x2, dl_cmp_text
    add x3, sp, #176
    bl dp_mergesort

    mov x21, #0
41: cmp x21, x25
    b.hs .dcl_ok
    ldr w9, [x28, x21, lsl #2]
    mov x10, #DR_SIZE
    madd x22, x9, x10, x24          // row
    ldr w26, [x22, #DR_IS_EXT]
    mov x27, #0
    cbnz w26, 42f
    ldr x9, [x22, #DR_PEER]
    mov x10, #ISSUE_SIZE
    madd x27, x9, x10, x20          // peer issue
    mov x0, x27
    add x1, sp, #208
    bl dp_title_of
    cbnz x0, .dcl_not_mine
    b 43f
42: ldp x0, x1, [x22, #DR_EXT]
    add x2, sp, #208
    bl dp_ext_title
43: ldr w9, [x22, #DR_DOWN]
    cbz w9, 44f
    DPUT dl_t_arr_down
    b 45f
44: DPUT dl_t_arr_up
45: cbnz w26, 46f
    ldp x0, x1, [x27, #I_ID]
    b 47f
46: ldp x0, x1, [x22, #DR_EXT]
47: bl SYM(out_bytes)
    DPUT dl_t_lparen
    ldp x0, x1, [x22, #DR_KIND]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dl_t_rparen_cl
    ldp x0, x1, [sp, #208]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_p_open
    mov x0, #2
    cbnz w26, 48f
    ldr w0, [x27, #I_PRIORITY]
48: bl SYM(out_u64)
    DPUT dp_p_mid
    cbnz w26, 49f
    ldp x0, x1, [x27, #I_STATUS]
    b 50f
49: ADDR x0, dp_lit_blocked
    mov x1, #7
50: mov x2, #0
    bl SYM(out_clean)
    DPUT dp_rbrack_ln
    add x21, x21, #1
    b 41b

.dcl_rich:                          // four STRs for each link, those that it depends on and the others apart
    lsl x0, x25, #2
    bl SYM(arena_alloc)
    mov x28, x0
    mov x9, #0
60: str w9, [x28, x9, lsl #2]
    add x9, x9, #1
    cmp x9, x25
    b.lo 60b
    mov x0, x28
    mov x1, x25
    ADDR x2, dl_cmp_text
    add x3, sp, #176
    bl dp_mergesort
    lsl x0, x25, #7
    bl SYM(arena_alloc)
    str x0, [sp, #232]              // the others behind them, from the middle on
    mov x21, #0
    mov x26, #0                     // that it depends on
61: cmp x21, x25
    b.hs 66f
    ldr w9, [x28, x21, lsl #2]
    mov x10, #DR_SIZE
    madd x22, x9, x10, x24          // row
    ldr x27, [sp, #232]
    ldr w9, [x22, #DR_DOWN]
    cbz w9, 62f
    add x27, x27, x26, lsl #6
    add x26, x26, #1
    b 63f
62: add x9, x25, x21
    sub x9, x9, x26
    add x27, x27, x9, lsl #6
63: ldp x9, x10, [x22, #DR_KIND]
    stp x9, x10, [x27, #16]
    ldr w9, [x22, #DR_IS_EXT]
    cbnz w9, 64f
    ldr x9, [x22, #DR_PEER]
    mov x10, #ISSUE_SIZE
    madd x0, x9, x10, x20           // the other issue
    ldp x9, x10, [x0, #I_ID]
    stp x9, x10, [x27]
    ldp x9, x10, [x0, #I_STATUS]
    stp x9, x10, [x27, #32]
    add x1, x27, #48
    bl dp_title_of
    cbnz x0, .dcl_not_mine
    b 65f
64: ldp x0, x1, [x22, #DR_EXT]
    stp x0, x1, [x27]
    ADDR x9, dp_lit_blocked
    mov x10, #7
    stp x9, x10, [x27, #32]
    add x2, x27, #48
    bl dp_ext_title
65: add x21, x21, #1
    b 61b
66: add x0, x23, #I_ID
    ldr x1, [sp, #96]
    ldr x2, [sp, #232]
    mov x3, x26
    add x4, x2, x25, lsl #6
    sub x5, x25, x26
    bl SYM(dep_list_view)
    cbnz x0, .dcl_not_mine

.dcl_ok:
    mov x0, #0
    b .dcl_ret
.dcl_not_mine:
    mov x0, #NOT_MINE
.dcl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ============================================================================
// Subcommand 3: `br dep tree` (CMD_DEP_TREE)
// ============================================================================

// dt_status_rank(x0 = s.p, x1 = s.n) -> w0 = 0..6 (matching tree.rt::tree_status_rank).
.p2align 2
dt_status_rank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, dp_lit_open
    mov x3, #4
    bl dp_str_eq
    cbnz x0, 0f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_inprog
    mov x3, #11
    bl dp_str_eq
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_blocked
    mov x3, #7
    bl dp_str_eq
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_deferred
    mov x3, #8
    bl dp_str_eq
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_closed
    mov x3, #6
    bl dp_str_eq
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_deleted
    mov x3, #7
    bl dp_str_eq
    cbnz x0, 5f
    mov w0, #6
    b 9f
0:  mov w0, #0
    b 9f
1:  mov w0, #1
    b 9f
2:  mov w0, #2
    b 9f
3:  mov w0, #3
    b 9f
4:  mov w0, #4
    b 9f
5:  mov w0, #5
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dt_cmp_item(w0 = a, w1 = b, x2 = const TITEM *items) -> x0 (<0, 0, >0).
// Priority asc, status_rank asc, title byte-asc, id byte-asc.
.p2align 2
dt_cmp_item:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    uxtw x9, w0
    uxtw x10, w1
    add x19, x2, x9, lsl #6         // TI_SIZE = 64
    add x20, x2, x10, lsl #6
    ldr w4, [x19, #TI_PRIO]
    ldr w5, [x20, #TI_PRIO]
    cmp w4, w5
    b.eq 1f
    sub x0, x4, x5
    b 9f
1:  ldr w4, [x19, #TI_RANK]
    ldr w5, [x20, #TI_RANK]
    cmp w4, w5
    b.eq 2f
    sub x0, x4, x5
    b 9f
2:  ldp x0, x1, [x19, #TI_TITLE]
    ldp x2, x3, [x20, #TI_TITLE]
    bl dp_str_cmp
    cbnz x0, 9f
    ldp x0, x1, [x19, #TI_ID]
    ldp x2, x3, [x20, #TI_ID]
    bl dp_str_cmp
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Tree context struct for dt_neighbors (56 bytes)
#define DTC_SET        0      // const SET *
#define DTC_ITEMS      8      // const TITEM *
#define DTC_NLOCAL     16     // u64 N
#define DTC_MTOTAL     24     // u64 M (N + nexts)
#define DTC_DIR        32     // u64 (0 down, 1 up, 2 both)
#define DTC_UP_OFF     40     // const u32 *
#define DTC_UP_DST     48     // const u32 *
#define DTC_SIZE       56

// dt_find_ext(x0 = items, x1 = nlocal, x2 = mtotal, x3 = target.p, x4 = target.n) -> x0 = idx or -1. Leaf.
.p2align 2
dt_find_ext:
    mov x5, x1
1:  cmp x5, x2
    b.hs 9f
    add x6, x0, x5, lsl #6
    ldp x7, x8, [x6, #TI_ID]
    cmp x8, x4
    b.ne 3f
    mov x9, #0
2:  cmp x9, x4
    b.hs 8f
    ldrb w10, [x7, x9]
    ldrb w11, [x3, x9]
    cmp w10, w11
    b.ne 3f
    add x9, x9, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, x5
    ret
9:  mov x0, #-1
    ret

// Clean dt_get_neighbors(x0 = DTC *, x1 = u32 u, x2 = u32 **out_ptr) -> x0 = unique neighbor count.
.p2align 2
dt_get_neighbors:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // dtc
    uxtw x20, w1                    // u
    mov x21, x2                     // out_ptr
    str xzr, [x21]

    ldr x22, [x19, #DTC_ITEMS]
    add x9, x22, x20, lsl #6
    ldr w10, [x9, #TI_IS_EXT]
    cbnz w10, 90f

    ldr x23, [x19, #DTC_SET]
    ldr x9, [x23, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x24, x20, x10, x9          // &issues[u]
    mov x25, #0                     // cap
    ldr x26, [x19, #DTC_DIR]
    cmp x26, #DIR_UP
    b.eq 1f
    ldr w9, [x24, #I_NDEPS]
    add x25, x25, x9
1:  cmp x26, #DIR_DOWN
    b.eq 2f
    ldr x9, [x19, #DTC_UP_OFF]
    add x9, x9, x20, lsl #2
    ldp w10, w11, [x9]
    sub w11, w11, w10
    add x25, x25, x11
2:  cbz x25, 90f
    lsl x0, x25, #2
    bl SYM(arena_alloc)
    mov x27, x0                     // cands
    mov x28, #0                     // ncands

    // Down neighbors
    cmp x26, #DIR_UP
    b.eq 15f
    ldr x25, [x24, #I_DEPS]
    ldr w24, [x24, #I_NDEPS]
10: cbz w24, 15f
    mov x0, x23
    ldp x1, x2, [x25, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 11f
    str w0, [x27, x28, lsl #2]
    add x28, x28, #1
    b 14f
11: ldp x0, x1, [x25, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 14f
    mov x0, x22
    ldr x1, [x19, #DTC_NLOCAL]
    ldr x2, [x19, #DTC_MTOTAL]
    ldp x3, x4, [x25, #D_TARGET]
    bl dt_find_ext
    tbnz x0, #63, 14f
    str w0, [x27, x28, lsl #2]
    add x28, x28, #1
14: add x25, x25, #DEP_SIZE
    sub w24, w24, #1
    b 10b

15: // Up neighbors
    cmp x26, #DIR_DOWN
    b.eq 20f
    ldr x9, [x19, #DTC_UP_OFF]
    add x9, x9, x20, lsl #2
    ldp w10, w11, [x9]
    ldr x12, [x19, #DTC_UP_DST]
16: cmp w10, w11
    b.hs 20f
    ldr w13, [x12, x10, lsl #2]
    str w13, [x27, x28, lsl #2]
    add x28, x28, #1
    add w10, w10, #1
    b 16b

20: cbz x28, 90f
    // Sort by issue_tree_before and deduplicate in place
    mov x0, x27
    mov x1, x28
    ADDR x2, dt_cmp_item
    mov x3, x22
    bl dp_mergesort
    mov x9, #1
    mov x10, #1
21: cmp x9, x28
    b.hs 22f
    ldr w11, [x27, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x27, x12, lsl #2]
    cmp w11, w13
    b.eq 215f
    str w11, [x27, x10, lsl #2]
    add x10, x10, #1
215:
    add x9, x9, #1
    b 21b
22: str x27, [x21]
    mov x0, x10
    b 99f
90: mov x0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// dt_grow_buf(x0 = old_ptr, x1 = old_bytes, x2 = new_bytes) -> x0 = new_ptr (copied).
.p2align 2
dt_grow_buf:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x2
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dep_cmd_tree(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_tree:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = dir
    // [sp, #104] = max_depth
    // [sp, #112] = mode (0 text, 1 json/toon, 2 mermaid)
    // [sp, #120] = is_silent
    // [sp, #128] = root_idx
    // [sp, #136..191] = DTC (56 bytes)
    // [sp, #192] = expanded (u8 *)
    // [sp, #200] = nodes_arr (TNODE *)
    // [sp, #208] = nodes_len
    // [sp, #216] = nodes_cap
    // [sp, #224] = stack_arr (TFRAME *)
    // [sp, #232] = stack_len
    // [sp, #240] = stack_cap
    // [sp, #248] = path_pool ({u32 node, i32 prev} *)
    // [sp, #256] = path_len
    // [sp, #264] = path_cap
    // [sp, #272] = next_key
    // [sp, #296] = 1 for a rich terminal
    str xzr, [sp, #296]
    // [sp, #280] = cur_frame (TFRAME* / copy) -> use [sp, #280..295] temp nbrs ptr + count
    bl dp_has_rust_log
    cbnz x0, .dct_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // dw

    mov x0, #CMD_DEP_TREE
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dct_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .dct_not_mine

    // Parse --direction
    mov x9, #DIR_DOWN
    str x9, [sp, #96]
    add x0, x19, #DW_LINE
    mov w1, #OPT_DIRECTION
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    ADDR x1, dp_lit_up
    bl SYM(c_equal)
    cbz x0, 1f
    mov x9, #DIR_UP
    str x9, [sp, #96]
    b 2f
1:  mov x0, x20
    ADDR x1, dp_lit_both
    bl SYM(c_equal)
    cbz x0, 2f
    mov x9, #DIR_BOTH
    str x9, [sp, #96]

2:  // Parse --max-depth (default 10)
    mov x9, #10
    str x9, [sp, #104]
    add x0, x19, #DW_LINE
    mov w1, #OPT_MAX_DEPTH
    bl SYM(line_value)
    cbz x0, 3f
    add x1, sp, #104
    bl SYM(natural_read)
    cbnz x0, .dct_not_mine

3:  // Output mode: for `dep tree`, `--format` ONLY selects mermaid (never JSON or TOON)!
    mov x20, #0                     // is_mermaid
    add x0, x19, #DW_LINE
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 4f
    ADDR x1, dp_lit_mermaid
    bl dp_cstr_eq_lower
    mov x20, x0                     // is_mermaid
4:  // Determine explicit CLI --json/--robot
    add x0, x19, #DW_LINE
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x21, x0
    add x0, x19, #DW_LINE
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x21, x21, x0
    mov w0, #OPT_JSON
    bl SYM(line_global)
    orr x21, x21, x0
    cmp x21, #0
    cset x21, ne                    // has_json_cli
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    and x22, x10, #F_QUIET          // is_quiet_flag
    mov x23, #0                     // env_fmt
    cbnz x21, 5f
    cbnz x22, 5f
    bl dp_check_env_format
    mov x23, x0
5:  // is_json = has_json_cli || env_fmt == 1; is_toon = !is_json && env_fmt == 2
    mov x24, x21
    cmp x23, #1
    b.ne 51f
    mov x24, #1
51: mov x25, #0
    cbnz x24, 52f
    cmp x23, #2
    cset x25, eq
52: // Update F_TOON in g_ctx to match is_toon exactly!
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    cbz x25, 53f
    orr x10, x10, #F_TOON
53: str x10, [x9, #CTX_FLAGS]

    // silent = is_quiet_flag && !is_json && !is_toon
    mov x26, #0
    cbnz x24, 54f
    cbnz x25, 54f
    cmp x22, #0
    cset x26, ne
54: str x26, [sp, #120]             // is_silent
    // mode: 1 if (is_json || is_toon), else 0 if silent, else 2 if is_mermaid, else 0
    orr x9, x24, x25
    cbnz x9, 56f
    cbnz x26, 55f
    cbnz x20, 57f
    bl SYM(rich_mode)               // whatever display.color says
    tbnz x0, #63, .dct_not_mine
    str x0, [sp, #296]
55: mov x9, #0                      // Text
    str x9, [sp, #112]
    b 6f
56: mov x9, #1                      // JSON/TOON
    str x9, [sp, #112]
    b 6f
57: mov x9, #2                      // Mermaid
    str x9, [sp, #112]

6:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dct_not_mine
    add x0, x19, #DW_SETUP
    add x1, x19, #DW_SET
    bl SYM(issue_all)
    cbz x0, 7f
    add x0, x19, #DW_SETUP
    bl dp_try_jsonl_err
    b .dct_ret
7:  ldr x9, [x19, #(DW_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .dct_not_mine
    add x0, x19, #DW_SET
    bl SYM(setup_asks_others)
    cbnz x0, .dct_not_mine

    ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldr x1, [x9]
    mov x0, x19
    add x2, sp, #128
    bl dp_resolve_id
    cbnz x0, .dct_ret

    // Silent mode returns 0 once ID resolved!
    ldr x9, [sp, #120]
    cbnz x9, .dct_ok

    // Build TITEM[0..M-1] (local issues + distinct external: targets)
    ldp x20, x21, [x19, #(DW_SET + S_ISSUES)] // issues, N
    // Count upper bound on external deps + total local deps for reverse CSR
    mov x9, x20
    mov x10, x21
    mov x22, #0                     // total_deps
8:  cbz x10, 9f
    ldr w11, [x9, #I_NDEPS]
    add x22, x22, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 8b
9:  add x0, x21, x22
    add x0, x0, #1
    lsl x0, x0, #6                  // TI_SIZE = 64
    bl SYM(arena_alloc)
    mov x23, x0                     // items
    // Fill local items 0..N-1
    mov x24, #0
10: cmp x24, x21
    b.hs 12f
    mov x9, #ISSUE_SIZE
    madd x25, x24, x9, x20          // &issues[i]
    add x26, x23, x24, lsl #6       // &items[i]
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x26, #TI_ID]
    mov x0, x25
    add x1, x26, #TI_TITLE
    bl dp_title_of
    cbnz x0, .dct_not_mine
    ldp x9, x10, [x25, #I_STATUS]
    stp x9, x10, [x26, #TI_STATUS]
    ldr w9, [x25, #I_PRIORITY]
    str w9, [x26, #TI_PRIO]
    ldp x0, x1, [x25, #I_STATUS]
    bl dt_status_rank
    str w0, [x26, #TI_RANK]
    str wzr, [x26, #TI_IS_EXT]
    add x24, x24, #1
    b 10b

12: // Scan all deps for distinct external: targets (appended at items[N..M-1])
    mov x24, x21                    // M = N
    mov x25, #0                     // i = 0..N-1
13: cmp x25, x21
    b.hs 18f
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldr x26, [x9, #I_DEPS]
    ldr w27, [x9, #I_NDEPS]
14: cbz w27, 17f
    ldp x0, x1, [x26, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 16f
    mov x0, x23
    mov x1, x21
    mov x2, x24
    ldp x3, x4, [x26, #D_TARGET]
    bl dt_find_ext
    tbz x0, #63, 16f                // already present
    add x28, x23, x24, lsl #6
    ldp x9, x10, [x26, #D_TARGET]
    stp x9, x10, [x28, #TI_ID]
    mov x0, x9
    mov x1, x10
    add x2, x28, #TI_TITLE
    bl dp_ext_title
    ADDR x9, dp_lit_blocked
    mov x10, #7
    stp x9, x10, [x28, #TI_STATUS]
    mov w9, #2
    str w9, [x28, #TI_PRIO]
    str w9, [x28, #TI_RANK]
    mov w9, #1
    str w9, [x28, #TI_IS_EXT]
    add x24, x24, #1
16: add x26, x26, #DEP_SIZE
    sub w27, w27, #1
    b 14b
17: add x25, x25, #1
    b 13b

18: // Populate DTC at [sp, #136]
    add x9, x19, #DW_SET
    str x9, [sp, #(136 + DTC_SET)]
    str x23, [sp, #(136 + DTC_ITEMS)]
    str x21, [sp, #(136 + DTC_NLOCAL)]
    str x24, [sp, #(136 + DTC_MTOTAL)]
    ldr x9, [sp, #96]
    str x9, [sp, #(136 + DTC_DIR)]
    str xzr, [sp, #(136 + DTC_UP_OFF)]
    str xzr, [sp, #(136 + DTC_UP_DST)]

    // If dir != DIR_DOWN, build reverse CSR of local deps (target -> src)
    cmp x9, #DIR_DOWN
    b.eq 25f
    add x0, x22, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // up_arcs
    mov x26, #0                     // nup_arcs
    mov x27, #0                     // i = 0..N-1
19: cmp x27, x21
    b.hs 22f
    mov x9, #ISSUE_SIZE
    madd x9, x27, x9, x20
    ldr x28, [x9, #I_DEPS]
    ldr w9, [x9, #I_NDEPS]
    str x9, [sp, #280]
20: ldr x9, [sp, #280]
    cbz x9, 21f
    sub x9, x9, #1
    str x9, [sp, #280]
    add x0, x19, #DW_SET
    ldp x1, x2, [x28, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 205f
    add x10, x25, x26, lsl #3
    stp w0, w27, [x10]              // target -> src
    add x26, x26, #1
205:
    add x28, x28, #DEP_SIZE
    b 20b
21: add x27, x27, #1
    b 19b
22: mov x0, x25
    mov x1, x26
    mov x2, x21
    add x3, sp, #(136 + DTC_UP_OFF)
    add x4, sp, #(136 + DTC_UP_DST)
    bl dc_build_csr

25: // Initialize tree_walk buffers
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #192]              // expanded[M]
    mov x9, #64
    str x9, [sp, #216]              // nodes_cap
    str xzr, [sp, #208]             // nodes_len
    mov x0, #(64 * TN_SIZE)
    bl SYM(arena_alloc)
    str x0, [sp, #200]              // nodes_arr
    mov x9, #64
    str x9, [sp, #240]              // stack_cap
    mov x9, #1
    str x9, [sp, #232]              // stack_len = 1
    mov x0, #(64 * TF_SIZE)
    bl SYM(arena_alloc)
    str x0, [sp, #224]              // stack_arr
    // Push root frame
    ldr x9, [sp, #128]              // root_idx
    str w9, [x0, #TF_AT]
    str wzr, [x0, #TF_PARENT]
    str xzr, [x0, #TF_DEPTH]
    str xzr, [x0, #TF_PKEY]
    str wzr, [x0, #TF_HAS_PAR]
    mov w9, #-1
    str w9, [x0, #TF_PTOP]
    mov x9, #64
    str x9, [sp, #264]              // path_cap
    str xzr, [sp, #256]             // path_len
    mov x0, #(64 * 8)
    bl SYM(arena_alloc)
    str x0, [sp, #248]              // path_pool
    str xzr, [sp, #272]             // next_key = 0

.dct_walk_loop:
    ldr x9, [sp, #232]              // stack_len
    cbz x9, .dct_render
    sub x9, x9, #1
    str x9, [sp, #232]
    ldr x10, [sp, #224]             // stack_arr
    add x10, x10, x9, lsl #5        // TF_SIZE = 32
    ldr w20, [x10, #TF_AT]
    ldr w21, [x10, #TF_PARENT]
    ldr x22, [x10, #TF_DEPTH]
    ldr x24, [x10, #TF_PKEY]
    ldr w25, [x10, #TF_HAS_PAR]
    ldr w26, [x10, #TF_PTOP]        // i32

    // Cycle check: is w20 in ancestor path?
    ldr x9, [sp, #248]              // path_pool
    mov w10, w26
30: tbnz w10, #31, 31f
    add x11, x9, x10, lsl #3
    ldp w12, w10, [x11]             // node, prev
    cmp w12, w20
    b.eq .dct_walk_loop
    b 30b

31: // Get sorted unique neighbors of w20
    add x0, sp, #136
    mov w1, w20
    add x2, sp, #280                // nbrs_ptr
    bl dt_get_neighbors
    mov x27, x0                     // nnbrs

    ldr x9, [sp, #192]              // expanded
    ldrb w28, [x9, x20]             // already
    ldr x10, [sp, #104]             // max_depth
    mov x11, #0                     // expand_now
    cmp x22, x10
    b.hs 32f
    cbnz w28, 32f
    mov x11, #1
32: str x11, [sp, #288]             // save expand_now

    // Grow nodes_arr if full
    ldr x9, [sp, #208]
    ldr x10, [sp, #216]
    cmp x9, x10
    b.lo 33f
    lsl x11, x10, #1
    str x11, [sp, #216]
    ldr x0, [sp, #200]
    mov x12, #TN_SIZE
    mul x1, x10, x12
    mul x2, x11, x12
    bl dt_grow_buf
    str x0, [sp, #200]
33: ldr x9, [sp, #208]
    add x10, x9, #1
    str x10, [sp, #208]
    ldr x11, [sp, #200]
    mov x12, #TN_SIZE
    madd x11, x9, x12, x11          // &nodes[idx]
    ldr x13, [sp, #272]             // key = next_key
    add x14, x13, #1
    str x14, [sp, #272]
    str w20, [x11, #TN_AT]
    str w21, [x11, #TN_PARENT]
    str x22, [x11, #TN_DEPTH]
    str x24, [x11, #TN_PKEY]
    str x13, [x11, #TN_KEY]
    strb w25, [x11, #TN_HAS_PAR]
    ldr x14, [sp, #288]             // expand_now
    cmp x27, #0
    cset w15, ne                    // has_neighbors
    mov w16, #0
    cbnz x14, 34f
    mov w16, w15                    // truncated = !expand_now && has_neighbors
34: strb w16, [x11, #TN_TRUNC]
    and w15, w15, w28               // repeat = already && has_neighbors
    strb w15, [x11, #TN_REPEAT]

    cbz x14, .dct_walk_loop
    // Mark expanded[w20] = 1
    ldr x9, [sp, #192]
    mov w10, #1
    strb w10, [x9, x20]
    cbz x27, .dct_walk_loop

    // Save key in x24 (no longer need parent's pkey)
    mov x24, x13
    // Append (w20, w26) to path_pool -> new_ptop in w26
    ldr x9, [sp, #256]
    ldr x10, [sp, #264]
    cmp x9, x10
    b.lo 35f
    lsl x11, x10, #1
    str x11, [sp, #264]
    ldr x0, [sp, #248]
    lsl x1, x10, #3
    lsl x2, x11, #3
    bl dt_grow_buf
    str x0, [sp, #248]
35: ldr x9, [sp, #256]
    add x10, x9, #1
    str x10, [sp, #256]
    ldr x11, [sp, #248]
    add x12, x11, x9, lsl #3
    stp w20, w26, [x12]
    mov w26, w9                     // new_ptop

    // Ensure stack_cap >= stack_len + nnbrs
    ldr x9, [sp, #232]
    add x9, x9, x27
    ldr x10, [sp, #240]
    cmp x9, x10
    b.ls 37f
36: lsl x10, x10, #1
    cmp x9, x10
    b.hi 36b
    ldr x11, [sp, #240]
    str x10, [sp, #240]
    ldr x0, [sp, #224]
    lsl x1, x11, #5
    lsl x2, x10, #5
    bl dt_grow_buf
    str x0, [sp, #224]
37: // Push neighbors in reverse order
    ldr x9, [sp, #280]              // nbrs
    ldr x10, [sp, #224]             // stack_arr
    ldr x11, [sp, #232]             // stack_len
    add x22, x22, #1                // depth + 1
    mov w12, #1
38: cbz x27, 39f
    sub x27, x27, #1
    ldr w13, [x9, x27, lsl #2]
    add x14, x10, x11, lsl #5
    str w13, [x14, #TF_AT]
    str w20, [x14, #TF_PARENT]
    str x22, [x14, #TF_DEPTH]
    str x24, [x14, #TF_PKEY]
    str w12, [x14, #TF_HAS_PAR]
    str w26, [x14, #TF_PTOP]
    add x11, x11, #1
    b 38b
39: str x11, [sp, #232]
    b .dct_walk_loop

.dct_render:
    ldr x20, [sp, #200]             // nodes_arr
    ldr x21, [sp, #208]             // nodes_len
    ldr x22, [sp, #112]             // mode (0 text, 1 json/toon, 2 mermaid)
    cmp x22, #1
    b.eq .dct_render_json
    cmp x22, #2
    b.eq .dct_render_mermaid

    ldr x9, [sp, #296]
    cbnz x9, .dct_render_rich

    // Plain text rendering
    mov x24, #0
40: cmp x24, x21
    b.hs .dct_ok
    mov x9, #TN_SIZE
    madd x25, x24, x9, x20          // node
    ldr w9, [x25, #TN_AT]
    add x26, x23, x9, lsl #6        // item
    ldr x0, [x25, #TN_DEPTH]
    bl dp_put_indent
    ldr x9, [x25, #TN_DEPTH]
    cbz x9, 43f
    ldrb w9, [x25, #TN_TRUNC]
    cbnz w9, 41f
    ldrb w9, [x25, #TN_REPEAT]
    cbnz w9, 42f
    DPUT dt_t_branch
    b 43f
41: DPUT dt_t_trunc
    b 43f
42: DPUT dt_t_repeat
43: ldp x0, x1, [x26, #TI_ID]
    bl SYM(out_bytes)
    DPUT dp_colon_sp
    ldp x0, x1, [x26, #TI_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_p_open
    ldr w0, [x26, #TI_PRIO]
    bl SYM(out_u64)
    DPUT dp_p_mid
    ldp x0, x1, [x26, #TI_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_rbrack_ln
    add x24, x24, #1
    b 40b

.dct_render_rich:                   // 64 bytes for each node: id, status and title, how deep it lies, and what was left out below it
    lsl x0, x21, #6
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, x20
    mov x11, x21
45: ldr w12, [x10, #TN_AT]
    add x12, x23, x12, lsl #6       // item
    ldp x13, x14, [x12, #TI_ID]
    stp x13, x14, [x9]
    ldp x13, x14, [x12, #TI_STATUS]
    stp x13, x14, [x9, #16]
    ldp x13, x14, [x12, #TI_TITLE]
    stp x13, x14, [x9, #32]
    ldr x13, [x10, #TN_DEPTH]
    ldrb w14, [x10, #TN_TRUNC]
    ldrb w12, [x10, #TN_REPEAT]
    orr w14, w14, w12, lsl #1
    stp x13, x14, [x9, #48]
    add x9, x9, #64
    add x10, x10, #TN_SIZE
    subs x11, x11, #1
    b.ne 45b
    mov x1, x21
    bl SYM(dep_tree_view)
    b .dct_ret

.dct_render_json:
    DPUT dp_lbrack
    mov x24, #0
50: cmp x24, x21
    b.hs 55f
    cbz x24, 51f
    DPUT dp_comma
51: mov x9, #TN_SIZE
    madd x25, x24, x9, x20
    ldr w9, [x25, #TN_AT]
    add x26, x23, x9, lsl #6
    DPUT dt_j_id
    ldp x0, x1, [x26, #TI_ID]
    bl SYM(out_quoted)
    DPUT dt_j_title
    ldp x0, x1, [x26, #TI_TITLE]
    bl SYM(out_quoted)
    DPUT dt_j_depth
    ldr x0, [x25, #TN_DEPTH]
    bl SYM(out_u64)
    DPUT dt_j_pid
    ldrb w9, [x25, #TN_HAS_PAR]
    cbnz w9, 52f
    DPUT dp_null
    b 53f
52: ldr w9, [x25, #TN_PARENT]
    add x9, x23, x9, lsl #6
    ldp x0, x1, [x9, #TI_ID]
    bl SYM(out_quoted)
53: DPUT dt_j_prio
    ldr w0, [x26, #TI_PRIO]
    bl SYM(out_u64)
    DPUT dt_j_status
    ldp x0, x1, [x26, #TI_STATUS]
    bl SYM(out_quoted)
    DPUT dt_j_trunc
    ldrb w0, [x25, #TN_TRUNC]
    bl dp_put_bool
    DPUT dt_j_repeat
    ldrb w0, [x25, #TN_REPEAT]
    bl dp_put_bool
    DPUT dp_rbrace
    add x24, x24, #1
    b 50b
55: DPUT dp_rbrack_nl
    b .dct_ok

.dct_render_mermaid:
    DPUT dt_m_head
    // Nodes
    mov x24, #0
60: cmp x24, x21
    b.hs 62f
    mov x9, #TN_SIZE
    madd x25, x24, x9, x20
    ldr w9, [x25, #TN_AT]
    add x26, x23, x9, lsl #6
    DPUT dt_m_node_p
    ldr x0, [x25, #TN_KEY]
    bl SYM(out_u64)
    DPUT dt_m_node_o
    ldp x0, x1, [x26, #TI_ID]
    bl dp_out_mermaid_clean
    DPUT dp_colon_sp
    ldp x0, x1, [x26, #TI_TITLE]
    bl dp_out_mermaid_clean
    DPUT dp_p_open
    ldr w0, [x26, #TI_PRIO]
    bl SYM(out_u64)
    DPUT dt_m_node_c
    add x24, x24, #1
    b 60b
62: // Edges
    mov x24, #0
63: cmp x24, x21
    b.hs .dct_ok
    mov x9, #TN_SIZE
    madd x25, x24, x9, x20
    ldrb w9, [x25, #TN_HAS_PAR]
    cbz w9, 64f
    DPUT dt_m_node_p
    ldr x0, [x25, #TN_PKEY]
    bl SYM(out_u64)
    DPUT dt_m_edge_m
    ldr x0, [x25, #TN_KEY]
    bl SYM(out_u64)
    DPUT dp_nl
64: add x24, x24, #1
    b 63b

.dct_ok:
    mov x0, #0
    b .dct_ret
.dct_not_mine:
    mov x0, #NOT_MINE
.dct_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// ============================================================================
// Subcommand 4: `br graph` (CMD_GRAPH)
// ============================================================================

// Depth calc args struct (32 bytes)
#define GDC_ROOTS      0      // const u32 *
#define GDC_NROOTS     8      // u64
#define GDC_ARCS       16     // const ARC *
#define GDC_NARCS      24     // u64
#define GDC_SIZE       32

// Node sort ctx for graph --all component nodes (16 bytes)
#define GNC_ISSUES     0      // const ISSUE *
#define GNC_DEPTHS     8      // const u64 *
#define GNC_SIZE       16

// Compact key sort ctx (16 bytes)
#define GKC_ISSUES     0      // const ISSUE *
#define GKC_ROOT       8      // u64 (root issue idx)
#define GKC_SIZE       16

// gr_cmp_prio_id(w0 = a, w1 = b, x2 = const ISSUE *): priority asc, id asc.
.p2align 2
gr_cmp_prio_id:
    mov x9, #ISSUE_SIZE
    uxtw x10, w0
    uxtw x11, w1
    madd x10, x10, x9, x2
    madd x11, x11, x9, x2
    ldr w4, [x10, #I_PRIORITY]
    ldr w5, [x11, #I_PRIORITY]
    cmp w4, w5
    b.ne 1f
    ldp x0, x1, [x10, #I_ID]
    ldp x2, x3, [x11, #I_ID]
    b dp_str_cmp
1:  sub x0, x4, x5
    ret

// gr_cmp_comp_node(w0 = a, w1 = b, x2 = GNC *): depth asc, priority asc, id asc.
.p2align 2
gr_cmp_comp_node:
    ldr x9, [x2, #GNC_DEPTHS]
    uxtw x10, w0
    uxtw x11, w1
    ldr x4, [x9, x10, lsl #3]
    ldr x5, [x9, x11, lsl #3]
    cmp x4, x5
    b.ne 1f
    ldr x2, [x2, #GNC_ISSUES]
    b gr_cmp_prio_id
1:  cmp x4, x5
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lo
    ret

// gr_cmp_comp_size_desc(w0 = ci_a, w1 = ci_b, x2 = const GC *comps): nnodes desc.
.p2align 2
gr_cmp_comp_size_desc:
    uxtw x9, w0
    uxtw x10, w1
    add x9, x2, x9, lsl #6          // GC_SIZE = 64
    add x10, x2, x10, lsl #6
    ldr x4, [x9, #GC_NNODES]
    ldr x5, [x10, #GC_NNODES]
    cmp x4, x5
    b.eq 1f
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, hi
    ret
1:  mov x0, #0
    ret

// gr_cmp_dep_target(w0 = idx_a, w1 = idx_b, x2 = const DEP *deps): D_TARGET byte-asc.
.p2align 2
gr_cmp_dep_target:
    uxtw x9, w0
    uxtw x10, w1
    add x9, x2, x9, lsl #7          // DEP_SIZE = 128
    add x10, x2, x10, lsl #7
    ldp x0, x1, [x9, #D_TARGET]
    ldp x2, x3, [x10, #D_TARGET]
    b dp_str_cmp

// gr_cmp_compact_key(w0 = a, w1 = b, x2 = GKC *): root first, then id asc.
.p2align 2
gr_cmp_compact_key:
    ldr x9, [x2, #GKC_ROOT]
    uxtw x10, w0
    uxtw x11, w1
    cmp x10, x11
    b.eq 0f
    cmp x10, x9
    b.eq 1f
    cmp x11, x9
    b.eq 2f
    ldr x2, [x2, #GKC_ISSUES]
    b dp_cmp_issue_id
0:  mov x0, #0
    ret
1:  mov x0, #-1
    ret
2:  mov x0, #1
    ret

// gr_calc_depths(x0 = N, x1 = const u32 *sub_nodes, x2 = K, x3 = const GDC *gdc) -> x0 = u64 *depths[N] in arena.
// SCC condensation + longest-path relaxation (exact match to tree.rt::calc_depths).
.p2align 2
gr_calc_depths:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = g2l[N]
    // [sp, #104] = fwd_off
    // [sp, #112] = fwd_dst
    // [sp, #120] = rev_off
    // [sp, #128] = rev_dst
    // [sp, #136] = loc_fwd
    // [sp, #144] = nloc
    // [sp, #152] = rep[K]
    // [sp, #160] = bfs_buf (3*K*4B: q, ahead, scc)
    mov x19, x0                     // N
    mov x20, x1                     // sub_nodes
    mov x21, x2                     // K
    mov x22, x3                     // gdc

    add x0, x19, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // depths[N] (zeroed)
    cbz x21, .gcd_ret

    // Build g2l[N] initialized to -1
    add x0, x19, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    mov w9, #-1
    mov x10, #0
1:  cmp x10, x19
    b.hs 2f
    str w9, [x0, x10, lsl #2]
    add x10, x10, #1
    b 1b
2:  mov x10, #0
3:  cmp x10, x21
    b.hs 4f
    ldr w11, [x20, x10, lsl #2]
    str w10, [x0, x11, lsl #2]
    add x10, x10, #1
    b 3b

4:  // Map arcs into local indices
    ldr x24, [x22, #GDC_ARCS]
    ldr x25, [x22, #GDC_NARCS]
    cbz x25, .gcd_ret               // no arcs -> all depths 0!
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // loc_fwd
    str x26, [sp, #136]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // loc_rev
    ldr x9, [sp, #96]               // g2l
    mov x28, #0                     // nloc
    mov x10, #0
5:  cmp x10, x25
    b.hs 6f
    add x11, x24, x10, lsl #3
    ldp w12, w13, [x11]
    ldr w12, [x9, x12, lsl #2]
    tbnz w12, #31, 55f
    ldr w13, [x9, x13, lsl #2]
    tbnz w13, #31, 55f
    add x14, x26, x28, lsl #3
    stp w12, w13, [x14]
    add x14, x27, x28, lsl #3
    stp w13, w12, [x14]
    add x28, x28, #1
55: add x10, x10, #1
    b 5b
6:  str x28, [sp, #144]             // nloc
    cbz x28, .gcd_ret

    mov x0, x26
    mov x1, x28
    mov x2, x21
    add x3, sp, #104
    add x4, sp, #112
    bl dc_build_csr
    mov x0, x27
    mov x1, x28
    mov x2, x21
    add x3, sp, #120
    add x4, sp, #128
    bl dc_build_csr

    // SCC reps: rep[0..K-1] initialized to -1
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // rep
    str x24, [sp, #152]
    mov w9, #-1
    mov x10, #0
7:  cmp x10, x21
    b.hs 8f
    str w9, [x24, x10, lsl #2]
    add x10, x10, #1
    b 7b
8:  add x0, x21, x21, lsl #1        // 3 * K
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // bfs_q = +0, ahead = +4K, scc = +8K
    add x26, x25, x21, lsl #2       // ahead
    add x27, x26, x21, lsl #2       // scc
    mov w28, #0                     // gen
    mov x19, #0                     // j = 0..K-1 (N no longer needed)
9:  cmp x19, x21
    b.hs 20f
    ldr w9, [x24, x19, lsl #2]
    tbz w9, #31, 19f                // already assigned
    add w28, w28, #1
    // Forward BFS
    str w19, [x25]
    str w28, [x26, x19, lsl #2]
    mov x9, #0
    mov x10, #1
    ldr x11, [sp, #104]
    ldr x12, [sp, #112]
10: cmp x9, x10
    b.hs 12f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
11: cmp w15, w16
    b.hs 10b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w28
    b.eq 11b
    str w28, [x26, x17, lsl #2]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 11b
12: // Backward BFS restricted to ahead == gen
    str w19, [x25]
    str w28, [x27, x19, lsl #2]
    str w19, [x24, x19, lsl #2]
    mov x9, #0
    mov x10, #1
    ldr x11, [sp, #120]
    ldr x12, [sp, #128]
13: cmp x9, x10
    b.hs 19f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
14: cmp w15, w16
    b.hs 13b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w28
    b.ne 14b
    ldr w0, [x27, x17, lsl #2]
    cmp w0, w28
    b.eq 14b
    str w28, [x27, x17, lsl #2]
    str w19, [x24, x17, lsl #2]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 14b
19: add x19, x19, #1
    b 9b

20: // Contract loc_fwd -> dag_arcs (reuse loc_fwd buffer in place!)
    ldr x25, [sp, #136]             // dag_arcs
    ldr x26, [sp, #144]             // nloc
    mov x27, #0                     // ndag
    mov x9, #0
21: cmp x9, x26
    b.hs 22f
    add x10, x25, x9, lsl #3
    ldp w11, w12, [x10]
    ldr w11, [x24, x11, lsl #2]
    ldr w12, [x24, x12, lsl #2]
    cmp w11, w12
    b.eq 215f
    add x13, x25, x27, lsl #3
    stp w11, w12, [x13]
    add x27, x27, #1
215:
    add x9, x9, #1
    b 21b
22: cbz x27, .gcd_ret

    // Allocate reach[K] (u8) and rdep[K] (u64)
    mov x0, x21
    bl SYM(arena_alloc)
    mov x26, x0                     // reach
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x28, x0                     // rdep

    // Mark root reps reachable
    ldr x9, [x22, #GDC_ROOTS]
    ldr x10, [x22, #GDC_NROOTS]
    ldr x11, [sp, #96]              // g2l
    mov x12, #0
    mov w13, #1
23: cmp x12, x10
    b.hs 24f
    ldr w14, [x9, x12, lsl #2]
    ldr w14, [x11, x14, lsl #2]
    tbnz w14, #31, 235f
    ldr w14, [x24, x14, lsl #2]     // rep[local_r]
    strb w13, [x26, x14]
235:
    add x12, x12, #1
    b 23b

24: // Relax up to K rounds (stop early on convergence)
    mov x9, #0                      // round
25: cmp x9, x21
    b.hs 28f
    mov x10, #0                     // changed
    mov x11, #0                     // edge idx
26: cmp x11, x27
    b.hs 27f
    add x12, x25, x11, lsl #3
    ldp w13, w14, [x12]             // rf, rt
    ldrb w15, [x26, x13]
    cbz w15, 265f
    ldrb w16, [x26, x14]
    cbnz w16, 261f
    mov w16, #1
    strb w16, [x26, x14]
    mov x10, #1
261:
    ldr x15, [x28, x13, lsl #3]
    add x15, x15, #1
    ldr x16, [x28, x14, lsl #3]
    cmp x15, x16
    b.ls 265f
    str x15, [x28, x14, lsl #3]
    mov x10, #1
265:
    add x11, x11, #1
    b 26b
27: cbz x10, 28f
    add x9, x9, #1
    b 25b

28: // Expand rdep[rep[j]] -> depths[sub_nodes[j]]
    mov x9, #0
29: cmp x9, x21
    b.hs .gcd_ret
    ldr w10, [x20, x9, lsl #2]      // global u
    ldr w11, [x24, x9, lsl #2]      // rep[j]
    ldr x12, [x28, x11, lsl #3]
    str x12, [x23, x10, lsl #3]
    add x9, x9, #1
    b 29b

.gcd_ret:
    mov x0, x23
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// gr_emit_dot_color(x0 = status.p, x1 = status.n)
.p2align 2
gr_emit_dot_color:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, dp_lit_open
    mov x3, #4
    bl dp_str_eq
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_inprog
    mov x3, #11
    bl dp_str_eq
    cbnz x0, 2f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_blocked
    mov x3, #7
    bl dp_str_eq
    cbnz x0, 3f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_deferred
    mov x3, #8
    bl dp_str_eq
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_closed
    mov x3, #6
    bl dp_str_eq
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbnz x0, 6f
    DPUT gr_col_white
    b 9f
1:  DPUT gr_col_open
    b 9f
2:  DPUT gr_col_inprog
    b 9f
3:  DPUT gr_col_blocked
    b 9f
4:  DPUT gr_col_def
    b 9f
5:  DPUT gr_col_closed
    b 9f
6:  DPUT gr_col_tomb
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gr_in_list(x0 = u32 val, x1 = const u32 *arr, x2 = n) -> x0 = 1 or 0. Leaf.
.p2align 2
gr_in_list:
    mov x3, #0
1:  cmp x3, x2
    b.hs 9f
    ldr w4, [x1, x3, lsl #2]
    cmp w4, w0
    b.eq 8f
    add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// gr_emit_join_ids(x0 = const ISSUE *issues, x1 = const u32 *arr, x2 = n)
.p2align 2
gr_emit_join_ids:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    DPUT dp_comma_sp
2:  ldr w9, [x20, x22, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gr_emit_parents_suffix(x0 = const ISSUE *issues, x1 = u32 u, x2 = const ARC *edges, x3 = nedges)
// Collects distinct `one.to` where `one.from == u`, sorted by id asc; emits " depends on: a, b" if non-empty.
.p2align 2
gr_emit_parents_suffix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // issues
    mov w20, w1                     // u
    mov x21, x2                     // edges
    mov x22, x3                     // nedges
    cbz x22, 9f
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    mov x23, x0                     // parents
    mov x24, #0                     // nparents
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    add x10, x21, x9, lsl #3
    ldp w11, w12, [x10]
    cmp w11, w20
    b.ne 15f
    str w12, [x23, x24, lsl #2]
    add x24, x24, #1
15: add x9, x9, #1
    b 1b
2:  cbz x24, 9f
    mov x0, x23
    mov x1, x24
    ADDR x2, dp_cmp_issue_id
    mov x3, x19
    bl dp_mergesort
    // Deduplicate
    mov x9, #1
    mov x10, #1
3:  cmp x9, x24
    b.hs 4f
    ldr w11, [x23, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x23, x12, lsl #2]
    cmp w11, w13
    b.eq 35f
    str w11, [x23, x10, lsl #2]
    add x10, x10, #1
35: add x9, x9, #1
    b 3b
4:  mov x24, x10
    DPUT gr_t_depon
    mov x0, x19
    mov x1, x23
    mov x2, x24
    bl gr_emit_join_ids
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gr_emit_nodes_json(x0 = const ISSUE *issues, x1 = const u64 *depths, x2 = const u32 *nodes, x3 = nnodes) -> 0 or NOT_MINE.
.p2align 2
gr_emit_nodes_json:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95] = STR title
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    cbz x23, 2f
    DPUT dp_comma
2:  ldr w24, [x21, x23, lsl #2]     // u
    mov x9, #ISSUE_SIZE
    madd x25, x24, x9, x19          // &issues[u]
    mov x0, x25
    add x1, sp, #80
    bl dp_title_of
    cbnz x0, 9f
    DPUT gr_j_id
    ldp x0, x1, [x25, #I_ID]
    bl SYM(out_quoted)
    DPUT gr_j_title
    ldp x0, x1, [sp, #80]
    bl SYM(out_quoted)
    DPUT gr_j_status
    ldp x0, x1, [x25, #I_STATUS]
    bl SYM(out_quoted)
    DPUT gr_j_prio
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    DPUT gr_j_depth
    ldr x0, [x20, x24, lsl #3]
    bl SYM(out_u64)
    DPUT dp_rbrace
    add x23, x23, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// gr_emit_edges_json(x0 = const ISSUE *issues, x1 = const ARC *edges, x2 = nedges)
.p2align 2
gr_emit_edges_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    DPUT dp_comma
2:  DPUT dp_lbrack
    add x23, x20, x22, lsl #3
    ldr w9, [x23, #ARC_FROM]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_quoted)
    DPUT dp_comma
    ldr w9, [x23, #ARC_TO]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl SYM(out_quoted)
    DPUT dp_rbrack
    add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gr_emit_dot_node(x0 = const ISSUE *issues, x1 = u32 u, x2 = is_root, x3 = pad_8 (0 -> 4 spaces, 1 -> 8 spaces)) -> 0 or NOT_MINE.
.p2align 2
gr_emit_dot_node:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR title
    mov x9, #ISSUE_SIZE
    uxtw x10, w1
    madd x19, x10, x9, x0           // &issues[u]
    mov x20, x2                     // is_root
    mov x21, x3                     // pad_8
    mov x0, x19
    add x1, sp, #48
    bl dp_title_of
    cbnz x0, 9f
    cbnz x21, 1f
    DPUT dp_four_sp
    b 2f
1:  DPUT dp_eight_sp
2:  ADDR x0, gr_d_lbl
    mov x1, #1                      // "\""
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #I_ID]
    bl dp_out_dot_clean
    DPUT gr_d_lbl
    ldp x0, x1, [x19, #I_ID]
    bl dp_out_dot_clean
    DPUT gr_d_nl_esc
    ldp x0, x1, [sp, #48]
    bl dp_out_dot_clean
    DPUT dp_p_open
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    DPUT gr_d_fill
    ldp x0, x1, [x19, #I_STATUS]
    bl gr_emit_dot_color
    ADDR x0, gr_d_lbl
    mov x1, #1                      // "\""
    bl SYM(out_bytes)
    cbz x20, 3f
    DPUT gr_d_penw
3:  DPUT gr_d_nend
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// gr_emit_dot_edges(x0 = const ISSUE *issues, x1 = const ARC *edges, x2 = nedges)
.p2align 2
gr_emit_dot_edges:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    add x23, x20, x22, lsl #3
    DPUT gr_d_e1
    ldr w9, [x23, #ARC_FROM]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl dp_out_dot_clean
    DPUT gr_d_e2
    ldr w9, [x23, #ARC_TO]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x19
    ldp x0, x1, [x10, #I_ID]
    bl dp_out_dot_clean
    DPUT gr_d_e3
    add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dep_cmd_graph(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_graph:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = is_all
    // [sp, #104] = deps_dir
    // [sp, #112] = mode (GMODE_*)
    // [sp, #120] = is_quiet
    // [sp, #128] = root_idx
    // [sp, #136..167] = GDC (32 bytes)
    // [sp, #168..183] = GNC / GKC / STR title (16 bytes)
    // [sp, #184] = walk_nodes / active_arr
    // [sp, #192] = walk_nnodes / nactive
    // [sp, #200] = walk_edges / all_edges
    // [sp, #208] = walk_nedges / nall_edges
    // [sp, #216] = depths / comps_arr
    // [sp, #224] = ncomps / walk_edges_cap
    // [sp, #232] = all_arcs / act_marks
    // [sp, #240] = nall_arcs / undir_off
    // [sp, #248] = undir_dst / seen_arr
    // [sp, #256] = bfs_q / stack_arr
    // [sp, #264] = visited_arr
    // [sp, #272] = comp_order_arr
    // [sp, #280..311] = scratch
    bl dp_has_rust_log
    cbnz x0, .dcg_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // dw

    mov x0, #CMD_GRAPH
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dcg_not_mine

    add x0, x19, #DW_LINE
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    cmp x0, #0
    cset x20, ne
    str x20, [sp, #96]              // is_all

    add x0, x19, #DW_LINE
    mov w1, #OPT_DEPENDENCIES
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #104]              // deps_dir

    add x0, x19, #DW_LINE
    mov w1, #OPT_COMPACT
    bl SYM(line_flag)
    cmp x0, #0
    cset x21, ne                    // is_compact

    add x0, x19, #DW_LINE
    mov w1, #OPT_DOT
    bl SYM(line_flag)
    cmp x0, #0
    cset x22, ne                    // is_dot

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    and x23, x10, #F_JSON
    and x24, x10, #F_TOON
    mov x25, #0                     // is_quiet
    orr x9, x23, x24
    cbnz x9, 1f
    tst x10, #F_QUIET
    cset x25, ne
1:  str x25, [sp, #120]             // is_quiet
    cbnz x25, 2f                    // silent -> Text (no output)
    cbnz x22, 3f                    // DOT (beats JSON/TOON!)
    cbnz x9, 4f                     // JSON or TOON
    cbnz x21, 5f                    // Compact (non-empty prints plain even on TTY; empty checked below)
    // Plain text: refuse Rich TTY (panel.S)
    bl dp_is_rich
    cbnz x0, .dcg_not_mine
2:  mov x9, #GMODE_TEXT
    str x9, [sp, #112]
    b 6f
3:  bl dp_clear_toon                // DOT must NOT run toon_finish!
    mov x9, #GMODE_DOT
    str x9, [sp, #112]
    b 6f
4:  mov x9, #GMODE_JSON
    str x9, [sp, #112]
    b 6f
5:  mov x9, #GMODE_COMPACT
    str x9, [sp, #112]

6:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dcg_not_mine
    add x0, x19, #DW_SETUP
    add x1, x19, #DW_SET
    bl SYM(issue_all)
    cbz x0, 7f
    add x0, x19, #DW_SETUP
    bl dp_try_jsonl_err
    b .dcg_ret
7:  ldr x9, [x19, #(DW_SETUP + SU_BAD_PREFIX)]
    cbnz x9, .dcg_not_mine

    ldr x9, [sp, #96]               // is_all
    cbnz x9, .dcg_all

    // ---- Single-issue mode: `graph ISSUE` ----
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cbnz w9, 10f
    bl dp_clear_toon
    ADDR x0, dp_fld_issue
    ADDR x1, dp_graph_no_id
    mov x2, #dp_graph_no_id_len
    bl SYM(error_validation)
    b .dcg_ret
10: ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldr x1, [x9]
    mov x0, x19
    add x2, sp, #128
    bl dp_resolve_id
    cbnz x0, .dcg_ret

    ldr x9, [sp, #120]              // is_quiet
    cbnz x9, .dcg_ok

    ldp x20, x21, [x19, #(DW_SET + S_ISSUES)] // issues, N
    // Collect all_blocking_arcs
    mov x9, x20
    mov x10, x21
    mov x22, #1
11: cbz x10, 12f
    ldr w11, [x9, #I_NDEPS]
    add x22, x22, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 11b
12: lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // all_arcs
    mov x24, #0                     // nall_arcs
    mov x25, #0                     // u = 0..N-1
13: cmp x25, x21
    b.hs 16f
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldr x26, [x9, #I_DEPS]
    ldr w27, [x9, #I_NDEPS]
14: cbz w27, 15f
    ldp x0, x1, [x26, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 145f
    mov x28, x0
    add x0, x19, #DW_SET
    ldp x1, x2, [x26, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 145f
    cmp x28, #2
    csel x10, x0, x25, eq           // from
    csel x11, x25, x0, eq           // to
    add x12, x23, x24, lsl #3
    stp w10, w11, [x12]
    add x24, x24, #1
145:
    add x26, x26, #DEP_SIZE
    sub w27, w27, #1
    b 14b
15: add x25, x25, #1
    b 13b
16: str x23, [sp, #232]             // all_arcs
    str x24, [sp, #240]             // nall_arcs

    // single_walk(issues, deps_dir, all_arcs, root)
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #184]              // walk_nodes[N]
    str xzr, [sp, #192]             // walk_nnodes = 0
    add x0, x24, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #200]              // walk_edges
    str xzr, [sp, #208]             // walk_nedges = 0
    mov x0, x21
    bl SYM(arena_alloc)
    str x0, [sp, #248]              // seen[N]
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #256]              // stack[N]
    ldr x25, [sp, #128]             // root
    str w25, [x0]
    ldr x9, [sp, #248]
    mov w10, #1
    strb w10, [x9, x25]
    mov x26, #1                     // stack_len

    // Scratch nbrs buffer (cap N)
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #280]              // nbrs_buf

.dcg_sw_loop:
    cbz x26, .dcg_sw_done
    sub x26, x26, #1
    ldr x9, [sp, #256]
    ldr w25, [x9, x26, lsl #2]      // u
    // Append u to walk_nodes
    ldr x9, [sp, #184]
    ldr x10, [sp, #192]
    str w25, [x9, x10, lsl #2]
    add x10, x10, #1
    str x10, [sp, #192]

    // Collect neighbors of u from all_arcs
    ldr x27, [sp, #280]             // nbrs_buf
    mov x28, #0                     // nnbrs
    ldr x9, [sp, #232]              // all_arcs
    ldr x10, [sp, #240]             // nall_arcs
    ldr x11, [sp, #104]             // deps_dir
    mov x12, #0
20: cmp x12, x10
    b.hs 22f
    add x13, x9, x12, lsl #3
    ldp w14, w15, [x13]             // from, to
    cbz x11, 201f
    cmp w14, w25
    b.ne 205f
    str w15, [x27, x28, lsl #2]
    add x28, x28, #1
    b 205f
201:
    cmp w15, w25
    b.ne 205f
    str w14, [x27, x28, lsl #2]
    add x28, x28, #1
205:
    add x12, x12, #1
    b 20b
22: cbz x28, .dcg_sw_loop
    // Sort nbrs by (priority asc, id asc) and deduplicate
    mov x0, x27
    mov x1, x28
    ADDR x2, gr_cmp_prio_id
    mov x3, x20
    bl dp_mergesort
    mov x9, #1
    mov x10, #1
23: cmp x9, x28
    b.hs 24f
    ldr w11, [x27, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x27, x12, lsl #2]
    cmp w11, w13
    b.eq 235f
    str w11, [x27, x10, lsl #2]
    add x10, x10, #1
235:
    add x9, x9, #1
    b 23b
24: mov x28, x10                    // unique nnbrs

    // Iterate in REVERSE order (exact match to single_visit_neighbors(rev_nats(...)))
    ldr x9, [sp, #104]              // deps_dir
    ldr x10, [sp, #200]             // walk_edges
    ldr x11, [sp, #208]             // walk_nedges
    ldr x12, [sp, #248]             // seen
    ldr x13, [sp, #256]             // stack
25: cbz x28, 29f
    sub x28, x28, #1
    ldr w14, [x27, x28, lsl #2]     // v
    cbz x9, 251f
    mov w15, w25                    // arc.from = u
    mov w16, w14                    // arc.to = v
    b 252f
251:
    mov w15, w14                    // arc.from = v
    mov w16, w25                    // arc.to = u
252:
    // push_edge_unique((w15, w16), walk_edges)
    mov x17, #0
26: cmp x17, x11
    b.hs 27f
    add x0, x10, x17, lsl #3
    ldp w1, w2, [x0]
    cmp w1, w15
    b.ne 265f
    cmp w2, w16
    b.eq 28f                        // duplicate edge
265:
    add x17, x17, #1
    b 26b
27: add x0, x10, x11, lsl #3
    stp w15, w16, [x0]
    add x11, x11, #1
28: // if !seen[v]: seen[v]=1; push v
    ldrb w0, [x12, x14]
    cbnz w0, 25b
    mov w0, #1
    strb w0, [x12, x14]
    str w14, [x13, x26, lsl #2]
    add x26, x26, #1
    b 25b
29: str x11, [sp, #208]
    b .dcg_sw_loop

.dcg_sw_done:
    // depth_arcs = deps_dir ? walk_edges : turned(walk_edges)
    ldr x22, [sp, #200]             // walk_edges
    ldr x23, [sp, #208]             // walk_nedges
    ldr x9, [sp, #104]              // deps_dir
    cbnz x9, 31f
    cbz x23, 31f
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    mov x24, x0
    mov x9, #0
30: cmp x9, x23
    b.hs 305f
    add x10, x22, x9, lsl #3
    ldp w11, w12, [x10]
    add x10, x24, x9, lsl #3
    stp w12, w11, [x10]
    add x9, x9, #1
    b 30b
305:
    mov x22, x24
31: // Call gr_calc_depths(N, walk_nodes, walk_nnodes, &gdc)
    ldr w9, [sp, #128]
    str w9, [sp, #288]              // single root u32
    add x9, sp, #288
    str x9, [sp, #(136 + GDC_ROOTS)]
    mov x9, #1
    str x9, [sp, #(136 + GDC_NROOTS)]
    str x22, [sp, #(136 + GDC_ARCS)]
    str x23, [sp, #(136 + GDC_NARCS)]
    mov x0, x21                     // N
    ldr x1, [sp, #184]              // walk_nodes
    ldr x2, [sp, #192]              // walk_nnodes
    add x3, sp, #136
    bl gr_calc_depths
    str x0, [sp, #216]              // depths

    // Render single-issue graph
    ldr x24, [sp, #112]             // mode
    ldr x25, [sp, #128]             // root
    ldr x26, [sp, #184]             // walk_nodes
    ldr x27, [sp, #192]             // walk_nnodes
    cmp x24, #GMODE_JSON
    b.eq .dcg_s_json
    cmp x24, #GMODE_DOT
    b.eq .dcg_s_dot
    // Text or Compact: if walk_nnodes <= 1, emit "No dependencies/dependents for <root>\n" (unless compact + rich TTY -> NOT_MINE)
    cmp x27, #1
    b.hi 35f
    cmp x24, #GMODE_COMPACT
    b.ne 325f
    bl dp_is_rich
    cbnz x0, .dcg_not_mine
325:
    ldr x9, [sp, #104]              // deps_dir
    cbz x9, 33f
    DPUT dl_t_no_down
    b 34f
33: DPUT dl_t_no_up
34: mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_nl
    b .dcg_ok

35: cmp x24, #GMODE_COMPACT
    b.eq .dcg_s_compact

    // Single plain text
    ldr x9, [sp, #104]
    cbz x9, 36f
    DPUT dl_t_hdr_down
    b 37f
36: DPUT dl_t_hdr_up
37: mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_bytes)
    DPUT gr_t_by_dep1
    sub x0, x27, #1
    bl SYM(out_u64)
    DPUT gr_t_by_dep2
    // Root line: "  <id>: <title> [P<prio>] [<status>] (root)\n"
    mov x9, #ISSUE_SIZE
    madd x22, x25, x9, x20
    mov x0, x22
    add x1, sp, #168
    bl dp_title_of
    cbnz x0, .dcg_not_mine
    DPUT dp_two_sp
    ldp x0, x1, [x22, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_colon_sp
    ldp x0, x1, [sp, #168]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_p_open
    ldr w0, [x22, #I_PRIORITY]
    bl SYM(out_u64)
    DPUT dp_p_mid
    ldp x0, x1, [x22, #I_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    DPUT gr_t_root_nl
    // Rest nodes (index 1..walk_nnodes-1)
    mov x28, #1
38: cmp x28, x27
    b.hs .dcg_ok
    ldr w23, [x26, x28, lsl #2]     // u
    mov x9, #ISSUE_SIZE
    madd x22, x23, x9, x20
    mov x0, x22
    add x1, sp, #168
    bl dp_title_of
    cbnz x0, .dcg_not_mine
    DPUT dp_two_sp
    ldr x9, [sp, #216]              // depths
    ldr x0, [x9, x23, lsl #3]
    bl dp_put_indent
    DPUT gr_t_larrow
    ldp x0, x1, [x22, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_colon_sp
    ldp x0, x1, [sp, #168]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_p_open
    ldr w0, [x22, #I_PRIORITY]
    bl SYM(out_u64)
    DPUT dp_p_mid
    ldp x0, x1, [x22, #I_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_rbrack
    mov x0, x20
    mov w1, w23
    ldr x2, [sp, #200]
    ldr x3, [sp, #208]
    bl gr_emit_parents_suffix
    DPUT dp_nl
    add x28, x28, #1
    b 38b

.dcg_s_compact:
    ldr x22, [sp, #200]             // walk_edges
    ldr x23, [sp, #208]             // walk_nedges
    cbnz x23, 40f
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_nl
    b .dcg_ok
40: // Collect distinct `one.to` keys, sorted with root first then id asc
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // keys
    mov x9, #0
41: cmp x9, x23
    b.hs 42f
    add x10, x22, x9, lsl #3
    ldr w11, [x10, #ARC_TO]
    str w11, [x26, x9, lsl #2]
    add x9, x9, #1
    b 41b
42: str x20, [sp, #(168 + GKC_ISSUES)]
    str x25, [sp, #(168 + GKC_ROOT)]
    mov x0, x26
    mov x1, x23
    ADDR x2, gr_cmp_compact_key
    add x3, sp, #168
    bl dp_mergesort
    // Deduplicate
    mov x9, #1
    mov x10, #1
43: cmp x9, x23
    b.hs 44f
    ldr w11, [x26, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x26, x12, lsl #2]
    cmp w11, w13
    b.eq 435f
    str w11, [x26, x10, lsl #2]
    add x10, x10, #1
435:
    add x9, x9, #1
    b 43b
44: mov x27, x10                    // nkeys
    // If root not in keys, print "<root>; "
    mov w0, w25
    mov x1, x26
    mov x2, x27
    bl gr_in_list
    cbnz x0, 45f
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_bytes)
    DPUT gr_t_semi_sp
45: // Allocate temp deps array of cap x23
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    str x0, [sp, #280]
    mov x28, #0                     // key idx
46: cmp x28, x27
    b.hs 49f
    cbz x28, 465f
    DPUT gr_t_semi_sp
465:
    ldr w25, [x26, x28, lsl #2]     // dep_y
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_arrow_l
    // Collect distinct `one.from` where `one.to == dep_y`, sorted by id asc
    ldr x14, [sp, #280]
    mov x15, #0
    mov x9, #0
47: cmp x9, x23
    b.hs 475f
    add x10, x22, x9, lsl #3
    ldp w11, w12, [x10]
    cmp w12, w25
    b.ne 471f
    str w11, [x14, x15, lsl #2]
    add x15, x15, #1
471:
    add x9, x9, #1
    b 47b
475:
    str x15, [sp, #288]
    mov x0, x14
    mov x1, x15
    ADDR x2, dp_cmp_issue_id
    mov x3, x20
    bl dp_mergesort
    ldr x14, [sp, #280]
    ldr x15, [sp, #288]
    mov x9, #1
    mov x10, #1
48: cmp x9, x15
    b.hs 485f
    ldr w11, [x14, x9, lsl #2]
    sub x12, x10, #1
    ldr w13, [x14, x12, lsl #2]
    cmp w11, w13
    b.eq 481f
    str w11, [x14, x10, lsl #2]
    add x10, x10, #1
481:
    add x9, x9, #1
    b 48b
485:
    mov x0, x20
    mov x1, x14
    mov x2, x10
    bl gr_emit_join_ids
    add x28, x28, #1
    b 46b
49: DPUT dp_nl
    b .dcg_ok

.dcg_s_json:
    DPUT gr_j_root
    mov x9, #ISSUE_SIZE
    madd x9, x25, x9, x20
    ldp x0, x1, [x9, #I_ID]
    bl SYM(out_quoted)
    DPUT gr_j_nodes
    mov x0, x20
    ldr x1, [sp, #216]
    mov x2, x26
    mov x3, x27
    bl gr_emit_nodes_json
    cbnz x0, .dcg_not_mine
    DPUT dp_rbrack
    DPUT gr_j_edges
    mov x0, x20
    ldr x1, [sp, #200]
    ldr x2, [sp, #208]
    bl gr_emit_edges_json
    DPUT dp_rbrack
    DPUT gr_j_count
    mov x0, x27
    bl SYM(out_u64)
    DPUT dp_rbrace_nl
    b .dcg_ok

.dcg_s_dot:
    DPUT gr_d_head
    mov x28, #0
50: cmp x28, x27
    b.hs 52f
    ldr w1, [x26, x28, lsl #2]
    mov x0, x20
    cmp w1, w25
    cset x2, eq
    mov x3, #0
    bl gr_emit_dot_node
    cbnz x0, .dcg_not_mine
    add x28, x28, #1
    b 50b
52: mov x0, x20
    ldr x1, [sp, #200]
    ldr x2, [sp, #208]
    bl gr_emit_dot_edges
    DPUT dp_rbrace_nl
    b .dcg_ok

    // ---- All-issues mode: `graph --all` ----
.dcg_all:
    ldr x9, [sp, #120]              // is_quiet
    cbnz x9, .dcg_ok

    ldp x20, x21, [x19, #(DW_SET + S_ISSUES)] // issues, N
    // Collect active issues (!terminal && !template)
    add x0, x21, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x22, x0                     // active_arr
    str x22, [sp, #184]
    mov x23, #0                     // nactive
    mov x9, #0
60: cmp x9, x21
    b.hs 61f
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x20
    ldr w11, [x10, #I_BITS]
    mov w12, #(IB_TERMINAL | IB_TEMPLATE)
    tst w11, w12
    b.ne 605f
    str w9, [x22, x23, lsl #2]
    add x23, x23, #1
605:
    add x9, x9, #1
    b 60b
61: str x23, [sp, #192]             // nactive
    // Sort active by newest_key
    mov x0, x22
    mov x1, x23
    ADDR x2, dp_cmp_newest
    mov x3, x20
    bl dp_mergesort

    // Build act[N] bitmap
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // act
    str x24, [sp, #232]
    mov w9, #1
    mov x10, #0
62: cmp x10, x23
    b.hs 63f
    ldr w11, [x22, x10, lsl #2]
    strb w9, [x24, x11]
    add x10, x10, #1
    b 62b

63: // Count max edges among active issues
    mov x25, #1
    mov x9, #0
64: cmp x9, x23
    b.hs 65f
    ldr w10, [x22, x9, lsl #2]
    mov x11, #ISSUE_SIZE
    madd x11, x10, x11, x20
    ldr w12, [x11, #I_NDEPS]
    add x25, x25, x12
    add x9, x9, #1
    b 64b
65: lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x26, x0                     // all_edges
    str x26, [sp, #200]
    mov x27, #0                     // nall_edges
    // For each u in active: sort u's deps by D_TARGET byte-asc, emit blocking/parent-child arcs to active targets
    mov x28, #0                     // ai = 0..nactive-1
66: cmp x28, x23
    b.hs 70f
    ldr w9, [x22, x28, lsl #2]      // u
    str x9, [sp, #280]              // save u
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x20
    ldr x11, [x10, #I_DEPS]
    ldr w12, [x10, #I_NDEPS]
    cbz w12, 69f
    str x11, [sp, #288]             // deps ptr
    str x12, [sp, #296]             // ndeps
    lsl x0, x12, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // dep_order
    ldr x12, [sp, #296]
    mov x9, #0
67: cmp x9, x12
    b.hs 675f
    str w9, [x25, x9, lsl #2]
    add x9, x9, #1
    b 67b
675:
    mov x0, x25
    mov x1, x12
    ADDR x2, gr_cmp_dep_target
    ldr x3, [sp, #288]
    bl dp_mergesort
    mov x9, #0
    str x9, [sp, #304]              // di = 0
68: ldr x9, [sp, #304]
    ldr x10, [sp, #296]
    cmp x9, x10
    b.hs 69f
    add x11, x9, #1
    str x11, [sp, #304]
    ldr w12, [x25, x9, lsl #2]
    ldr x13, [sp, #288]
    add x13, x13, x12, lsl #7       // &deps[d]
    str x13, [sp, #312]             // save dep ptr (sp+312 is inside 320B frame: 312..319!)
    ldp x0, x1, [x13, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 68b
    mov x24, x0                     // kind (1 or 2)
    ldr x13, [sp, #312]
    add x0, x19, #DW_SET
    ldp x1, x2, [x13, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 68b
    ldr x9, [sp, #232]              // act
    ldrb w10, [x9, x0]
    cbz w10, 68b
    ldr x11, [sp, #280]             // u
    cmp x24, #2
    csel x12, x0, x11, eq           // from
    csel x13, x11, x0, eq           // to
    add x14, x26, x27, lsl #3
    stp w12, w13, [x14]
    add x27, x27, #1
    b 68b
69: add x28, x28, #1
    b 66b

70: str x27, [sp, #208]             // nall_edges
    // Build undirected CSR over all_edges ∪ turned(all_edges)
    lsl x0, x27, #4                 // 2 * nall_edges * 8
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x25, x0                     // undir_arcs
    mov x9, #0
    mov x10, #0
71: cmp x9, x27
    b.hs 72f
    add x11, x26, x9, lsl #3
    ldp w12, w13, [x11]
    add x14, x25, x10, lsl #3
    stp w12, w13, [x14]
    add x10, x10, #1
    add x14, x25, x10, lsl #3
    stp w13, w12, [x14]
    add x10, x10, #1
    add x9, x9, #1
    b 71b
72: mov x0, x25
    mov x1, x10
    mov x2, x21
    add x3, sp, #240                // undir_off
    add x4, sp, #248                // undir_dst
    bl dc_build_csr

    // Build connected components
    add x0, x23, #1
    lsl x0, x0, #6                  // GC_SIZE = 64
    bl SYM(arena_alloc)
    str x0, [sp, #216]              // comps_arr
    str xzr, [sp, #224]             // ncomps = 0
    add x0, x21, #1
    bl SYM(arena_alloc)
    str x0, [sp, #264]              // visited[N]
    add x0, x21, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #256]              // bfs_q[N]
    add x0, x21, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [sp, #280]              // comp_marks[N] (u32 gen stamp!)

    mov x28, #0                     // ai = 0..nactive-1
    mov w24, #0                     // comp_gen
.dcg_comp_loop:
    cmp x28, x23
    b.hs .dcg_comps_done
    ldr w9, [x22, x28, lsl #2]      // u
    add x28, x28, #1
    ldr x10, [sp, #264]             // visited
    ldrb w11, [x10, x9]
    cbnz w11, .dcg_comp_loop

    add w24, w24, #1
    ldr x11, [sp, #256]             // bfs_q
    ldr x12, [sp, #280]             // comp_marks
    str w9, [x11]
    str w24, [x12, x9, lsl #2]
    mov w13, #1
    strb w13, [x10, x9]
    mov x14, #0                     // head
    mov x15, #1                     // tail
    ldr x16, [sp, #240]             // undir_off
    ldr x17, [sp, #248]             // undir_dst
73: cmp x14, x15
    b.hs 75f
    ldr w0, [x11, x14, lsl #2]
    add x14, x14, #1
    add x1, x16, x0, lsl #2
    ldp w2, w3, [x1]
74: cmp w2, w3
    b.hs 73b
    ldr w4, [x17, x2, lsl #2]
    add w2, w2, #1
    ldr w5, [x12, x4, lsl #2]
    cmp w5, w24
    b.eq 74b
    str w24, [x12, x4, lsl #2]
    strb w13, [x10, x4]
    str w4, [x11, x15, lsl #2]
    add x15, x15, #1
    b 74b

75: // Build GC entry: cnodes (active filtered by comp_marks==gen), cedges, croots, cdepths, sorted cnodes
    // Save x15 (cnodes count) in [sp, #288]
    str x15, [sp, #288]
    lsl x0, x15, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // cnodes
    ldr x12, [sp, #280]             // comp_marks
    mov x9, #0                      // scan active
    mov x10, #0                     // cn
76: cmp x9, x23
    b.hs 77f
    ldr w11, [x22, x9, lsl #2]
    ldr w13, [x12, x11, lsl #2]
    cmp w13, w24
    b.ne 765f
    str w11, [x25, x10, lsl #2]
    add x10, x10, #1
765:
    add x9, x9, #1
    b 76b
77: str x10, [sp, #288]             // cn

    // Collect cedges (all_edges where both endpoints have comp_marks == gen) + turned_cedges
    add x0, x27, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #296]              // cedges
    add x0, x27, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [sp, #304]              // turned_cedges
    ldr x11, [sp, #296]
    ldr x12, [sp, #304]
    ldr x13, [sp, #280]             // comp_marks
    mov x9, #0
    mov x10, #0                     // ncedges
78: cmp x9, x27
    b.hs 79f
    add x14, x26, x9, lsl #3
    ldp w15, w16, [x14]
    ldr w0, [x13, x15, lsl #2]
    cmp w0, w24
    b.ne 785f
    ldr w0, [x13, x16, lsl #2]
    cmp w0, w24
    b.ne 785f
    add x14, x11, x10, lsl #3
    stp w15, w16, [x14]
    add x14, x12, x10, lsl #3
    stp w16, w15, [x14]
    add x10, x10, #1
785:
    add x9, x9, #1
    b 78b
79: str x10, [sp, #312]             // ncedges

    // Find croots: nodes in cnodes with no outgoing edge in cedges, sorted by id asc
    ldr x9, [sp, #288]              // cn
    lsl x0, x9, #2
    bl SYM(arena_alloc)
    mov x19, x0                     // croots (reuse x19 temporarily; DW not needed anymore!)
    ldr x9, [sp, #288]              // cn
    ldr x10, [sp, #296]             // cedges
    ldr x11, [sp, #312]             // ncedges
    mov x12, #0                     // i
    mov x13, #0                     // ncroots
80: cmp x12, x9
    b.hs 82f
    ldr w14, [x25, x12, lsl #2]
    mov x15, #0
81: cmp x15, x11
    b.hs 815f
    add x16, x10, x15, lsl #3
    ldr w16, [x16]                  // edge.from
    cmp w16, w14
    b.eq 819f                       // has outgoing
    add x15, x15, #1
    b 81b
815:
    str w14, [x19, x13, lsl #2]
    add x13, x13, #1
819:
    add x12, x12, #1
    b 80b
82: str x13, [sp, #(136 + GDC_NROOTS)]
    str x19, [sp, #(136 + GDC_ROOTS)]
    mov x0, x19
    mov x1, x13
    ADDR x2, dp_cmp_issue_id
    mov x3, x20
    bl dp_mergesort

    // cdepths = gr_calc_depths(N, cnodes, cn, {croots, ncroots, turned_cedges, ncedges})
    ldr x9, [sp, #304]
    ldr x10, [sp, #312]
    str x9, [sp, #(136 + GDC_ARCS)]
    str x10, [sp, #(136 + GDC_NARCS)]
    mov x0, x21                     // N
    mov x1, x25                     // cnodes
    ldr x2, [sp, #288]              // cn
    add x3, sp, #136
    bl gr_calc_depths
    // Sort cnodes by (depth asc, priority asc, id asc)
    str x20, [sp, #(168 + GNC_ISSUES)]
    str x0, [sp, #(168 + GNC_DEPTHS)]
    mov x0, x25
    ldr x1, [sp, #288]
    ADDR x2, gr_cmp_comp_node
    add x3, sp, #168
    bl dp_mergesort

    // Store GC entry
    ldr x9, [sp, #216]              // comps_arr
    ldr x10, [sp, #224]             // ncomps
    add x11, x9, x10, lsl #6        // &comps[ncomps]
    add x10, x10, #1
    str x10, [sp, #224]
    str x25, [x11, #GC_NODES]
    ldr x12, [sp, #288]
    str x12, [x11, #GC_NNODES]
    ldr x12, [sp, #296]
    str x12, [x11, #GC_EDGES]
    ldr x12, [sp, #312]
    str x12, [x11, #GC_NEDGES]
    str x19, [x11, #GC_ROOTS]
    ldr x12, [sp, #(136 + GDC_NROOTS)]
    str x12, [x11, #GC_NROOTS]
    ldr x12, [sp, #(168 + GNC_DEPTHS)]
    str x12, [x11, #GC_DEPTHS]
    b .dcg_comp_loop

.dcg_comps_done:
    // Stable sort component indices by descending nnodes
    ldr x24, [sp, #216]             // comps_arr
    ldr x25, [sp, #224]             // ncomps
    add x0, x25, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // comp_order
    str x26, [sp, #272]
    mov x9, #0
83: cmp x9, x25
    b.hs 84f
    str w9, [x26, x9, lsl #2]
    add x9, x9, #1
    b 83b
84: mov x0, x26
    mov x1, x25
    ADDR x2, gr_cmp_comp_size_desc
    mov x3, x24
    bl dp_mergesort

    // Render `graph --all`
    ldr x9, [sp, #112]              // mode
    cmp x9, #GMODE_JSON
    b.eq .dcg_a_json
    cmp x9, #GMODE_DOT
    b.eq .dcg_a_dot
    // Text or Compact
    cbnz x25, 85f
    cmp x9, #GMODE_COMPACT
    b.ne 845f
    bl dp_is_rich
    cbnz x0, .dcg_not_mine
845:
    DPUT gr_t_no_active
    b .dcg_ok
85: DPUT gr_t_dgraph
    mov x0, x23                     // total_nodes (nactive)
    bl SYM(out_u64)
    DPUT gr_t_iss_in
    mov x0, x25                     // ncomps
    bl SYM(out_u64)
    DPUT gr_t_comp_s
    mov x27, #0                     // ci = 0..ncomps-1
86: cmp x27, x25
    b.hs .dcg_ok
    ldr w9, [x26, x27, lsl #2]
    add x28, x24, x9, lsl #6        // &comps[order[ci]]
    DPUT gr_t_comp_p
    add x0, x27, #1
    bl SYM(out_u64)
    ldr x9, [sp, #112]
    cmp x9, #GMODE_COMPACT
    b.ne 87f
    DPUT dp_colon_sp
    mov x0, x20
    ldr x1, [x28, #GC_NODES]
    ldr x2, [x28, #GC_NNODES]
    bl gr_emit_join_ids
    DPUT dp_nl
    b 89f
87: // Plain text component
    DPUT dl_t_lparen
    ldr x0, [x28, #GC_NNODES]
    bl SYM(out_u64)
    DPUT gr_t_comp_mid
    ldr x9, [x28, #GC_NROOTS]
    cbnz x9, 871f
    DPUT gr_t_none
    b 872f
871:
    mov x0, x20
    ldr x1, [x28, #GC_ROOTS]
    mov x2, x9
    bl gr_emit_join_ids
872:
    DPUT gr_t_comp_end
    mov x21, #0                     // ni = 0..c.nnodes-1
88: ldr x9, [x28, #GC_NNODES]
    cmp x21, x9
    b.hs 889f
    ldr x9, [x28, #GC_NODES]
    ldr w22, [x9, x21, lsl #2]      // u
    mov x9, #ISSUE_SIZE
    madd x19, x22, x9, x20          // &issues[u]
    mov x0, x19
    add x1, sp, #168
    bl dp_title_of
    cbnz x0, .dcg_not_mine
    DPUT dp_two_sp
    ldr x9, [x28, #GC_DEPTHS]
    ldr x0, [x9, x22, lsl #3]
    bl dp_put_indent
    ldp x0, x1, [x19, #I_ID]
    bl SYM(out_bytes)
    DPUT dp_colon_sp
    ldp x0, x1, [sp, #168]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_p_open
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    DPUT dp_p_mid
    ldp x0, x1, [x19, #I_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dp_rbrack
    mov w0, w22
    ldr x1, [x28, #GC_ROOTS]
    ldr x2, [x28, #GC_NROOTS]
    bl gr_in_list
    cbz x0, 885f
    DPUT gr_t_root_tag
885:
    mov x0, x20
    mov w1, w22
    ldr x2, [x28, #GC_EDGES]
    ldr x3, [x28, #GC_NEDGES]
    bl gr_emit_parents_suffix
    DPUT dp_nl
    add x21, x21, #1
    b 88b
889:
    DPUT dp_nl
89: add x27, x27, #1
    b 86b

.dcg_a_json:
    DPUT gr_j_comps
    mov x27, #0
90: cmp x27, x25
    b.hs 92f
    cbz x27, 905f
    DPUT dp_comma
905:
    ldr w9, [x26, x27, lsl #2]
    add x28, x24, x9, lsl #6
    DPUT gr_j_cnodes
    mov x0, x20
    ldr x1, [x28, #GC_DEPTHS]
    ldr x2, [x28, #GC_NODES]
    ldr x3, [x28, #GC_NNODES]
    bl gr_emit_nodes_json
    cbnz x0, .dcg_not_mine
    DPUT dp_rbrack
    DPUT gr_j_edges
    mov x0, x20
    ldr x1, [x28, #GC_EDGES]
    ldr x2, [x28, #GC_NEDGES]
    bl gr_emit_edges_json
    DPUT gr_j_croots
    mov x21, #0
91: ldr x9, [x28, #GC_NROOTS]
    cmp x21, x9
    b.hs 915f
    cbz x21, 911f
    DPUT dp_comma
911:
    ldr x9, [x28, #GC_ROOTS]
    ldr w10, [x9, x21, lsl #2]
    mov x11, #ISSUE_SIZE
    madd x11, x10, x11, x20
    ldp x0, x1, [x11, #I_ID]
    bl SYM(out_quoted)
    add x21, x21, #1
    b 91b
915:
    DPUT dp_rbrack
    DPUT dp_rbrace
    add x27, x27, #1
    b 90b
92: DPUT gr_j_tnodes
    mov x0, x23
    bl SYM(out_u64)
    DPUT gr_j_tcomps
    mov x0, x25
    bl SYM(out_u64)
    DPUT dp_rbrace_nl
    b .dcg_ok

.dcg_a_dot:
    DPUT gr_d_head
    mov x27, #0
93: cmp x27, x25
    b.hs 95f
    ldr w9, [x26, x27, lsl #2]
    add x28, x24, x9, lsl #6
    DPUT gr_d_sub1
    mov x0, x27
    bl SYM(out_u64)
    DPUT gr_d_sub2
    add x0, x27, #1
    bl SYM(out_u64)
    DPUT gr_d_sub3
    mov x21, #0
94: ldr x9, [x28, #GC_NNODES]
    cmp x21, x9
    b.hs 945f
    ldr x9, [x28, #GC_NODES]
    ldr w22, [x9, x21, lsl #2]
    mov w0, w22
    ldr x1, [x28, #GC_ROOTS]
    ldr x2, [x28, #GC_NROOTS]
    bl gr_in_list
    mov x2, x0
    mov x0, x20
    mov w1, w22
    mov x3, #1                      // 8-space pad inside cluster
    bl gr_emit_dot_node
    cbnz x0, .dcg_not_mine
    add x21, x21, #1
    b 94b
945:
    DPUT gr_d_sub4
    add x27, x27, #1
    b 93b
95: // All edges across components
    mov x27, #0
96: cmp x27, x25
    b.hs 97f
    ldr w9, [x26, x27, lsl #2]
    add x28, x24, x9, lsl #6
    mov x0, x20
    ldr x1, [x28, #GC_EDGES]
    ldr x2, [x28, #GC_NEDGES]
    bl gr_emit_dot_edges
    add x27, x27, #1
    b 96b
97: DPUT dp_rbrace_nl

.dcg_ok:
    mov x0, #0
    b .dcg_ret
.dcg_not_mine:
    mov x0, #NOT_MINE
.dcg_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// ============================================================================
// Write subcommands: `br dep add`, `br dep remove`, `br dep import` (fta-fyk.5.3)
// Rules: SPEC.md S18, S26.13-S26.17, S47.
// ============================================================================

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0
#define WC_CHANGE       8
#define WC_CH_PAGER     8
#define WC_CH_DB        16
#define WC_CH_SETUP     24
#define WC_CH_ACTOR     32
#define WC_CH_NOW       48
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88
#define WC_NCHANGED     96
#define WC_TOUCHED      104
#define WC_SIZE         128

#define IDR_FLAG_EXT    1

// JSONV offsets (matching api.h / jsonv.S)
#define JV_NULL         0
#define JV_STR          5
#define JV_ARRAY        6
#define JV_OBJECT       7
#define JV_KIND         0
#define JV_A            8
#define JV_B            16
#define JV_SIZE         24
#define JVKV_KEY        0
#define JVKV_VAL        16
#define JVKV_SIZE       40
#define JVERR_MSG       0
#define JVERR_LINE      16
#define JVERR_COL       24
#define JVERR_SIZE      32

// Actions for dep add / dep remove
#define ACT_ADDED       1
#define ACT_EXISTS      2
#define ACT_REMOVED     3
#define ACT_NOT_FOUND   4

// DA_CTX (for dep add / dep remove callback, 176 bytes)
#define DA_RAW_ID       0      // const char *
#define DA_RAW_TGT      8      // const char *
#define DA_RAW_KIND     16     // const char * (0 if absent)
#define DA_RAW_META     24     // const char * (0 if absent)
#define DA_RES_ID       32     // STR (16)
#define DA_RES_TGT      48     // STR (16)
#define DA_RES_KIND     64     // STR (16)
#define DA_ACTION       80     // u64 (ACT_*)
#define DA_AFTER_PTR    88     // const ISSUE *[1]
#define DA_ID_RES       96     // ID_RES (48)
#define DA_SIZE         160

// Parsed import edge (48 bytes)
#define IE_SRC          0      // STR (16)
#define IE_DST          16     // STR (16)
#define IE_KIND         32     // STR (16)
#define IE_SIZE         48

// DI_CTX (for dep import callback, 64 bytes)
#define DI_PATH         0      // const char *
#define DI_PATH_N       8      // u64
#define DI_IMPORTED     16     // u64
#define DI_TOTAL        24     // u64
#define DI_SIZE         32

RODATA
dw_fld_iid:      .asciz "issue_id"
dw_fld_did:      .asciz "depends_on_id"
dw_fld_meta:     .asciz "metadata"
dw_fld_dtype:    .asciz "dep_type"
dw_fld_jsonl:    .asciz "jsonl"
dw_fld_path:     .asciz "path"

dw_lit_blocks:   .asciz "blocks"
dw_lit_unknown:  .ascii "unknown"
dw_lit_id_k:     .ascii "id"
dw_lit_iid_k:    .ascii "issue_id"
dw_lit_did_k:    .ascii "depends_on_id"
dw_lit_type_k:   .ascii "type"
dw_lit_dtype_k:  .ascii "dep_type"
dw_lit_deps_k:   .ascii "dependencies"

TEXT_LIT dw_j_st_ok,     "{\"status\":\"ok\",\"issue_id\":"
TEXT_LIT dw_j_st_ex,     "{\"status\":\"exists\",\"issue_id\":"
TEXT_LIT dw_j_st_nf,     "{\"status\":\"not_found\",\"issue_id\":"
TEXT_LIT dw_j_did,       ",\"depends_on_id\":"
TEXT_LIT dw_j_type,      ",\"type\":"
TEXT_LIT dw_j_act_add,   ",\"action\":\"added\"}\n"
TEXT_LIT dw_j_act_ex,    ",\"action\":\"already_exists\"}\n"
TEXT_LIT dw_j_act_rem,   ",\"action\":\"removed\"}\n"
TEXT_LIT dw_j_act_nf,    ",\"action\":\"not_found\"}\n"

TEXT_LIT dw_t_added,     "\xe2\x9c\x93 Added dependency: "
TEXT_LIT dw_t_removed,   "\xe2\x9c\x93 Removed dependency: "
TEXT_LIT dw_t_exists,    "Dependency already exists: "
TEXT_LIT dw_t_warn_nf,   "Warning: Dependency not found: "
TEXT_LIT dw_t_uni_arr,   " \xe2\x86\x92 "
TEXT_LIT dw_t_rparen_nl, ")\n"

TEXT_LIT dw_j_imp1,      "{\"status\":\"ok\",\"input_path\":"
TEXT_LIT dw_j_imp2,      ",\"imported\":"
TEXT_LIT dw_j_imp3,      ",\"skipped\":"
TEXT_LIT dw_j_imp4,      ",\"total_edges\":"
TEXT_LIT dw_j_imp5,      ",\"action\":\"imported\"}\n"
TEXT_LIT dw_t_imp1,      "\xe2\x9c\x93 Imported "
TEXT_LIT dw_t_imp2,      " dependencies from "
TEXT_LIT dw_t_imp3,      " ("
TEXT_LIT dw_t_imp4,      " skipped)\n"

// Error message fragments
TEXT_LIT dw_e_meta1,     "dependency metadata must be valid JSON for "
TEXT_LIT dw_e_meta2,     " (type="
TEXT_LIT dw_e_meta3,     "); found "
TEXT_LIT dw_e_par_loc,   "parent-child dependencies must link local issues: "
TEXT_LIT dw_e_tomb_add,  "cannot add dependency from tombstone issue: "
TEXT_LIT dw_e_tomb_dep,  "cannot depend on tombstone issue: "
TEXT_LIT dw_e_tomb_rem,  "cannot remove dependency from tombstone issue: "
TEXT_LIT dw_e_par_has1,  "issue "
TEXT_LIT dw_e_par_has2,  " already has parent "
TEXT_LIT dw_e_par_has3,  "; clear or replace the existing parent before adding "
TEXT_LIT dw_e_par_mul,   " has multiple imported parents: "
TEXT_LIT dw_e_and,       " and "
TEXT_LIT dw_e_cyc1,      "Adding dependency "
TEXT_LIT dw_e_cyc2,      " would create a cycle"
TEXT_LIT dw_e_mul_t1,    "multiple dependency types connect "
TEXT_LIT dw_e_mul_t2,    " to "
TEXT_LIT dw_e_mul_t3,    "; specify --type to remove one relationship"
TEXT_LIT dw_e_imp_no1,   "dependency import file '"
TEXT_LIT dw_e_imp_no2,   "' did not contain any dependency edges"
TEXT_LIT dw_e_imp_ln,    "invalid dependency JSONL at line "
TEXT_LIT dw_e_imp_dl,    "dependency JSONL line "
TEXT_LIT dw_e_imp_emp,   " contains an empty issue id"
TEXT_LIT dw_e_imp_noown, " has a dependencies array but no id or issue_id"
TEXT_LIT dw_e_imp_badt,  " has an invalid type"
TEXT_LIT dw_e_imp_valp,  ": Validation failed: type: "
dw_k_field:     .asciz "field"
dw_k_reason:    .asciz "reason"
dw_k_hint:      .asciz "hint"
dw_k_wrap:      .asciz "wrapper_context"
dw_ec_val:      .asciz "VALIDATION_FAILED"
TEXT_LIT dw_e_imp_shape, " must contain either issue_id + depends_on_id or an issue record with dependencies"

TEXT

// dw_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates parts into arena.
.p2align 2
dw_cat:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0                     // total_len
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
    mov x9, #0                      // out pos
    mov x10, #0                     // part i
3:  cmp x10, x20
    b.hs 5f
    add x11, x19, x10, lsl #4
    ldp x12, x13, [x11]
    mov x14, #0
4:  cmp x14, x13
    b.hs 45f
    ldrb w15, [x12, x14]
    strb w15, [x0, x9]
    add x9, x9, #1
    add x14, x14, #1
    b 4b
45: add x10, x10, #1
    b 3b
5:  strb wzr, [x0, x22]
    stp x0, x22, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_u64_str(x0 = u64 val, x1 = STR *out): decimal ASCII in arena.
.p2align 2
dw_u64_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] = reversed digits
    mov x19, x0
    mov x20, x1
    mov x9, #0
    mov x10, #10
    cbnz x19, 1f
    mov w11, #'0'
    strb w11, [sp, #32]
    mov x9, #1
    b 2f
1:  cbz x19, 2f
    udiv x11, x19, x10
    msub x12, x11, x10, x19
    add w12, w12, #'0'
    add x13, sp, #32
    strb w12, [x13, x9]
    add x9, x9, #1
    mov x19, x11
    b 1b
2:  mov x19, x9                     // len
    add x0, x19, #1
    bl SYM(arena_alloc)
    add x10, sp, #32
    mov x11, #0
3:  cmp x11, x19
    b.hs 4f
    sub x12, x19, #1
    sub x12, x12, x11
    ldrb w13, [x10, x12]
    strb w13, [x0, x11]
    add x11, x11, #1
    b 3b
4:  strb wzr, [x0, x19]
    stp x0, x19, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// dw_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading and trailing Unicode whitespace.
.p2align 2
dw_trim_utf8:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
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
    mov x22, #3
2:  sub x9, x20, x19
    cmp x9, x22
    b.lo 3f
    sub x0, x20, x22
    mov x1, x20
    bl SYM(white)
    cmp x0, x22
    b.ne 3f
    sub x20, x20, x22
    b 1b
3:  sub x22, x22, #1
    cbnz x22, 2b
5:  sub x9, x20, x19
    stp x19, x9, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// dw_copy_issue(x0 = const ISSUE *src, x1 = ISSUE *dst). Leaf.
.p2align 2
dw_copy_issue:
    mov x9, #0
1:  add x10, x0, x9
    ldp q0, q1, [x10]
    add x11, x1, x9
    stp q0, q1, [x11]
    add x9, x9, #32
    cmp x9, #ISSUE_SIZE
    b.lo 1b
    ret

// dw_copy_dep(x0 = const DEP *src, x1 = DEP *dst). Leaf.
.p2align 2
dw_copy_dep:
    ldp q0, q1, [x0]
    ldp q2, q3, [x0, #32]
    stp q0, q1, [x1]
    stp q2, q3, [x1, #32]
    ldp q0, q1, [x0, #64]
    ldp q2, q3, [x0, #96]
    stp q0, q1, [x1, #64]
    stp q2, q3, [x1, #96]
    ret

// dw_load_full_issue(x0 = WRITE_CTX *wc, x1 = u64 idx, x2 = ISSUE *out) -> 0 or NOT_MINE.
.p2align 2
dw_load_full_issue:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // wc
    mov x20, x1                     // idx
    mov x21, x2                     // out
    ldr x9, [x19, #WC_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x20, x10, x9           // &set.issues[idx]
    ldr x10, [x19, #WC_IS_NO_DB]
    cbz x10, 1f
    mov x0, x9
    mov x1, x21
    bl dw_copy_issue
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

// dw_set_updated_now(x0 = ISSUE *iss, x1 = const DATE *now): updates I_UPDATED_AT/SEC/NS and clears I_RAW bit 13.
.p2align 2
dw_set_updated_now:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // iss
    mov x20, x1                     // now
    mov x0, x20
    add x1, x19, #I_UPDATED_AT
    bl SYM(write_date_str)
    ldr x9, [x19, #I_RAW]
    mov x10, #(1 << 13)             // I_UPDATED_AT / 16 = 208 / 16 = 13
    bic x9, x9, x10
    str x9, [x19, #I_RAW]
    ldr x9, [x20]                   // sec
    ldr w10, [x20, #8]              // ns
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_is_reached(x0 = const SET *set, x1 = u32 from, x2 = u32 goal) -> x0 = 1 if goal reachable from `from`
// in blocking+parent-child graph within min(N, 500) hops, else 0 (exact match to dep.rt::is_reached).
.p2align 2
dw_is_reached:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = fwd_off
    // [sp, #104] = fwd_dst
    mov x19, x0                     // set
    uxtw x20, w1                    // from
    uxtw x21, w2                    // goal
    cmp x20, x21
    b.eq 80f                        // 0 hops!
    ldp x22, x23, [x19, #S_ISSUES]  // issues, N
    cbz x23, 90f

    // Build all blocking+parent-child arcs
    mov x9, x22
    mov x10, x23
    mov x24, #1
1:  cbz x10, 2f
    ldr w11, [x9, #I_NDEPS]
    add x24, x24, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // arcs
    mov x25, #0                     // narcs
    mov x26, #0                     // u = 0..N-1
3:  cmp x26, x23
    b.hs 6f
    mov x9, #ISSUE_SIZE
    madd x9, x26, x9, x22
    ldr x27, [x9, #I_DEPS]
    ldr w28, [x9, #I_NDEPS]
4:  cbz w28, 5f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 45f
    str x0, [sp, #96]
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 45f
    ldr x9, [sp, #96]
    cmp x9, #2
    csel x10, x0, x26, eq
    csel x11, x26, x0, eq
    add x12, x24, x25, lsl #3
    stp w10, w11, [x12]
    add x25, x25, #1
45: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 4b
5:  add x26, x26, #1
    b 3b
6:  cbz x25, 90f

    mov x0, x24
    mov x1, x25
    mov x2, x23
    add x3, sp, #96
    add x4, sp, #104
    bl dc_build_csr

    // Level-synchronous BFS up to min(N, 500) hops
    mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // visited[N]
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    mov x25, x0                     // cur_q
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // next_q
    mov w9, #1
    strb w9, [x24, x20]
    str w20, [x25]
    mov x27, #1                     // cur_len
    mov x28, #500
    cmp x23, x28
    csel x28, x23, x28, lo          // max_hops = min(N, 500)
    ldr x11, [sp, #96]              // fwd_off
    ldr x12, [sp, #104]             // fwd_dst
7:  cbz x28, 90f
    cbz x27, 90f
    mov x9, #0                      // next_len
    mov x10, #0                     // i = 0..cur_len-1
8:  cmp x10, x27
    b.hs 10f
    ldr w13, [x25, x10, lsl #2]
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
9:  cmp w15, w16
    b.hs 95f
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    cmp w17, w21
    b.eq 80f                        // reached goal!
    ldrb w0, [x24, x17]
    cbnz w0, 9b
    mov w0, #1
    strb w0, [x24, x17]
    str w17, [x26, x9, lsl #2]
    add x9, x9, #1
    b 9b
95: add x10, x10, #1
    b 8b
10: mov x13, x25
    mov x25, x26
    mov x26, x13
    mov x27, x9
    sub x28, x28, #1
    b 7b

80: mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// dw_find_cycle_witness(x0 = const SET *set, x1 = const ARC *extra, x2 = nextra, x3 = STR *witness_out) -> 1 if cycle else 0.
// Builds blocking+parent-child graph (existing + extra), finds lexicographically smallest cycle witness (matching links.rt).
.p2align 2
dw_find_cycle_witness:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = witness_out
    // [sp, #104] = fwd_off
    // [sp, #112] = fwd_dst
    // [sp, #120] = rev_off
    // [sp, #128] = rev_dst
    // [sp, #136] = order[N]
    // [sp, #144] = seen[N]
    // [sp, #152] = bfs_buf (4*N*4B)
    // [sp, #160] = dwc ptr
    // [sp, #168] = narcs
    // [sp, #176] = extra
    // [sp, #184] = nextra
    // [sp, #192] = best_path (u32 *)
    // [sp, #200] = best_len
    // [sp, #208] = cur_len (u32)
    mov x19, x0                     // set
    str x1, [sp, #176]
    str x2, [sp, #184]
    str x3, [sp, #96]
    stp xzr, xzr, [x3]
    str xzr, [sp, #192]
    str xzr, [sp, #200]

    ldp x20, x21, [x19, #S_ISSUES]  // issues, N
    cbz x21, .dfcw_none

    // Upper bound on arcs = sum(I_NDEPS) + nextra
    mov x9, x20
    mov x10, x21
    ldr x22, [sp, #184]
    add x22, x22, #1
1:  cbz x10, 2f
    ldr w11, [x9, #I_NDEPS]
    add x22, x22, x11
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // fwd_arcs
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // rev_arcs
    mov x25, #0                     // narcs

    mov x26, #0
3:  cmp x26, x21
    b.hs 6f
    mov x9, #ISSUE_SIZE
    madd x9, x26, x9, x20
    ldr x27, [x9, #I_DEPS]
    ldr w28, [x9, #I_NDEPS]
4:  cbz w28, 5f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 45f
    str x0, [sp, #168]
    mov x0, x19
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 45f
    ldr x9, [sp, #168]
    cmp x9, #2
    csel x10, x0, x26, eq
    csel x11, x26, x0, eq
    add x12, x23, x25, lsl #3
    stp w10, w11, [x12]
    add x12, x24, x25, lsl #3
    stp w11, w10, [x12]
    add x25, x25, #1
45: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 4b
5:  add x26, x26, #1
    b 3b
6:  // Append extra_arcs
    ldr x9, [sp, #176]
    ldr x10, [sp, #184]
    mov x11, #0
7:  cmp x11, x10
    b.hs 8f
    add x12, x9, x11, lsl #3
    ldp w13, w14, [x12]
    add x12, x23, x25, lsl #3
    stp w13, w14, [x12]
    add x12, x24, x25, lsl #3
    stp w14, w13, [x12]
    add x25, x25, #1
    add x11, x11, #1
    b 7b
8:  str x25, [sp, #168]
    cbz x25, .dfcw_none

    mov x0, x23
    mov x1, x25
    mov x2, x21
    add x3, sp, #104
    add x4, sp, #112
    bl dc_build_csr
    mov x0, x24
    mov x1, x25
    mov x2, x21
    add x3, sp, #120
    add x4, sp, #128
    bl dc_build_csr

    // Sort node indices by ascending ID -> first cycle found in ascending start-ID order IS lexicographically smallest!
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    str x0, [sp, #136]
    mov x9, #0
9:  cmp x9, x21
    b.hs 10f
    str w9, [x0, x9, lsl #2]
    add x9, x9, #1
    b 9b
10: mov x1, x21
    ADDR x2, dp_cmp_issue_id
    mov x3, x20
    bl dp_mergesort

    mov x0, x21
    bl SYM(arena_alloc)
    str x0, [sp, #144]              // seen
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    str x0, [sp, #152]              // bfs_q, ahead, scc, dfs_seen
    mov x0, #DWC_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #160]

    mov x22, #0                     // order idx
    mov w23, #0                     // gen
11: cmp x22, x21
    b.hs .dfcw_none
    ldr x9, [sp, #136]
    ldr w24, [x9, x22, lsl #2]      // start
    add x22, x22, #1
    ldr x9, [sp, #144]
    ldrb w10, [x9, x24]
    cbnz w10, 11b

    add w23, w23, #1
    ldr x25, [sp, #152]             // bfs_q
    add x26, x25, x21, lsl #2       // ahead
    add x27, x26, x21, lsl #2       // scc
    str w24, [x25]
    str w23, [x26, x24, lsl #2]
    mov x9, #0
    mov x10, #1
    ldr x11, [sp, #104]
    ldr x12, [sp, #112]
12: cmp x9, x10
    b.hs 14f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
13: cmp w15, w16
    b.hs 12b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w23
    b.eq 13b
    str w23, [x26, x17, lsl #2]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 13b
14: str w24, [x25]
    str w23, [x27, x24, lsl #2]
    ldr x28, [sp, #144]
    mov w0, #1
    strb w0, [x28, x24]
    mov x9, #0
    mov x10, #1
    ldr x11, [sp, #120]
    ldr x12, [sp, #128]
15: cmp x9, x10
    b.hs 17f
    ldr w13, [x25, x9, lsl #2]
    add x9, x9, #1
    add x14, x11, x13, lsl #2
    ldp w15, w16, [x14]
16: cmp w15, w16
    b.hs 15b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    ldr w0, [x26, x17, lsl #2]
    cmp w0, w23
    b.ne 16b
    ldr w0, [x27, x17, lsl #2]
    cmp w0, w23
    b.eq 16b
    str w23, [x27, x17, lsl #2]
    mov w0, #1
    strb w0, [x28, x17]
    str w17, [x25, x10, lsl #2]
    add x10, x10, #1
    b 16b
17: cmp x10, #2
    b.hs 19f
    // Check self-loop on start
    ldr x11, [sp, #104]
    ldr x12, [sp, #112]
    add x14, x11, x24, lsl #2
    ldp w15, w16, [x14]
18: cmp w15, w16
    b.hs 11b
    ldr w17, [x12, x15, lsl #2]
    add w15, w15, #1
    cmp w17, w24
    b.ne 18b
    // Self-loop witness [start, start]
    mov x0, #8
    bl SYM(arena_alloc)
    stp w24, w24, [x0]
    str x0, [sp, #192]
    mov x9, #2
    str x9, [sp, #200]
    b 20f

19: // Multi-node SCC -> find way starting at min-ID `start` (w24)
    ldr x4, [sp, #160]
    str x27, [x4, #DWC_MARKS]
    str w23, [x4, #DWC_GEN]
    ldr x9, [sp, #168]
    str w9, [x4, #DWC_MARCS]
    add x9, x27, x21, lsl #2
    str x9, [x4, #DWC_DSEEN]
    str w23, [x4, #DWC_DGEN]
    add x9, sp, #208
    str x9, [x4, #DWC_LENOUT]
    mov w0, w24
    mov x1, x19
    ldr x2, [sp, #104]
    ldr x3, [sp, #112]
    bl dc_find_way
    str x0, [sp, #192]
    ldr w9, [sp, #208]
    str x9, [sp, #200]

20: // Format witness "id0 -> id1 -> ... -> id0" into witness_out
    ldr x22, [sp, #192]             // path
    ldr x23, [sp, #200]             // len
    // Build STR parts[2*len - 1]
    lsl x0, x23, #5
    bl SYM(arena_alloc)
    mov x24, x0                     // parts
    mov x25, #0                     // nparts
    mov x26, #0                     // i
21: cmp x26, x23
    b.hs 22f
    cbz x26, 215f
    add x9, x24, x25, lsl #4
    ADDR x10, dp_arrow_r
    mov x11, #dp_arrow_r_len
    stp x10, x11, [x9]
    add x25, x25, #1
215:
    ldr w9, [x22, x26, lsl #2]
    mov x10, #ISSUE_SIZE
    madd x10, x9, x10, x20
    ldp x11, x12, [x10, #I_ID]
    add x9, x24, x25, lsl #4
    stp x11, x12, [x9]
    add x25, x25, #1
    add x26, x26, #1
    b 21b
22: mov x0, x24
    mov x1, x25
    ldr x2, [sp, #96]
    bl dw_cat
    mov x0, #1
    b .dfcw_ret

.dfcw_none:
    mov x0, #0
.dfcw_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ---- `br dep add` callback & command ----

// dw_dep_add_cb(x0 = WRITE_CTX *wc, x1 = DA_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
dw_dep_add_cb:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = JSONV (24B)
    // [sp, #128..159] = JSONV_ERR (32B)
    // [sp, #160..287] = STR parts[8] (128B)
    // [sp, #288..303] = STR msg_out (16B)
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    ldr x21, [x19, #WC_SET]         // set
    ldr x22, [x19, #WC_CH_SETUP]    // setup

    // 1. Resolve issue ID
    ldr x23, [x20, #DA_RAW_ID]
    mov x0, x23
    bl dp_c_len
    mov x3, x0
    mov x0, x21
    add x1, x22, #SU_PREFIX
    mov x2, x23
    add x4, x20, #DA_ID_RES
    bl SYM(id_resolve)
    cbz x0, 1f
    cmn x0, #1
    b.eq .da_not_mine
    add x1, x20, #DA_ID_RES
    bl SYM(id_emit_error)
    b .da_ret
1:  ldr x23, [x20, #(DA_ID_RES + IDR_INDEX)] // id_idx
    ldp x9, x10, [x20, #(DA_ID_RES + IDR_ID)]
    stp x9, x10, [x20, #DA_RES_ID]

    // 2. Resolve target ID (allows exact "external:...")
    ldr x24, [x20, #DA_RAW_TGT]
    mov x0, x24
    bl dp_c_len
    mov x3, x0
    mov x0, x21
    add x1, x22, #SU_PREFIX
    mov x2, x24
    add x4, x20, #DA_ID_RES
    bl SYM(id_resolve_target)
    cbz x0, 2f
    cmn x0, #1
    b.eq .da_not_mine
    add x1, x20, #DA_ID_RES
    bl SYM(id_emit_error)
    b .da_ret
2:  ldr x24, [x20, #(DA_ID_RES + IDR_INDEX)] // target_idx (-1 if external)
    ldr x25, [x20, #(DA_ID_RES + IDR_FLAGS)]
    and x25, x25, #IDR_FLAG_EXT     // is_ext_target
    ldp x9, x10, [x20, #(DA_ID_RES + IDR_ID)]
    stp x9, x10, [x20, #DA_RES_TGT]

    // 3. Validate dependency type (default "blocks")
    ldr x26, [x20, #DA_RAW_KIND]
    cbnz x26, 25f
    ADDR x26, dw_lit_blocks
25: mov x0, x26
    bl dp_c_len
    mov x27, x0
    mov x0, x26
    mov x1, x27
    bl dp_match_dep_type
    tbz x0, #63, 3f
    mov x0, x26
    mov x1, x27
    bl dp_emit_dep_type_err
    b .da_ret
3:  mov x26, x0                     // kind_idx (0..10; 1 = parent-child)
    ADDR x9, dp_dt_table
    add x10, x9, x26, lsl #4
    ldp x11, x12, [x10]
    stp x11, x12, [x20, #DA_RES_KIND]

    // 4. Self-dependency check
    cbnz x25, 4f
    cmp x23, x24
    b.ne 4f
    ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(error_self_dependency)
    b .da_ret

4:  // 5. Metadata JSON validation (if provided and non-blank)
    ldr x27, [x20, #DA_RAW_META]
    cbz x27, 5f
    mov x0, x27
    bl dp_c_len
    mov x28, x0
    mov x0, x27
    mov x1, x28
    bl SYM(write_is_blank)
    cbnz x0, 5f
    mov x0, x27
    mov x1, x28
    add x2, sp, #96
    add x3, sp, #128
    bl SYM(jsonv_parse)
    cbz x0, 5f
    // Build exact error: "dependency metadata must be valid JSON for <id> -> <tgt> (type=<kind>); found <dbg>: <jerr.msg>"
    mov x0, x27
    mov x1, x28
    add x2, sp, #288                // dbg
    bl SYM(err_debug_quote)
    ADDR x9, dw_e_meta1
    mov x10, #dw_e_meta1_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #176]
    ADDR x9, dp_arrow_r
    mov x10, #dp_arrow_r_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #208]
    ADDR x9, dw_e_meta2
    mov x10, #dw_e_meta2_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x20, #DA_RES_KIND]
    stp x9, x10, [sp, #240]
    ADDR x9, dw_e_meta3
    mov x10, #dw_e_meta3_len
    stp x9, x10, [sp, #256]
    // Concat first 7 parts -> tmp, then concat tmp + dbg + ": " + jerr.msg
    add x0, sp, #160
    mov x1, #7
    add x2, sp, #96                 // tmp STR at sp+96
    bl dw_cat
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #160]
    ldp x9, x10, [sp, #288]         // dbg
    stp x9, x10, [sp, #176]
    ADDR x9, dp_colon_sp
    mov x10, #dp_colon_sp_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [sp, #(128 + JVERR_MSG)]
    stp x9, x10, [sp, #208]
    add x0, sp, #160
    mov x1, #4
    add x2, sp, #288
    bl dw_cat
    ADDR x0, dw_fld_meta
    ldp x1, x2, [sp, #288]
    bl SYM(error_validation)
    b .da_ret

5:  // 6. parent-child must link local issues
    cmp x26, #1
    b.ne 6f
    cbz x25, 6f
    ADDR x9, dw_e_par_loc
    mov x10, #dw_e_par_loc_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #176]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #288
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #288]
    bl SYM(error_validation)
    b .da_ret

6:  // 7. Source tombstone check
    ldr x27, [x21, #S_ISSUES]
    mov x9, #ISSUE_SIZE
    madd x28, x23, x9, x27          // &issues[id_idx]
    ldp x0, x1, [x28, #I_STATUS]
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbz x0, 7f
    ADDR x9, dw_e_tomb_add
    mov x10, #dw_e_tomb_add_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #176]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #288
    bl dw_cat
    ADDR x0, dw_fld_iid
    ldp x1, x2, [sp, #288]
    bl SYM(error_validation)
    b .da_ret

7:  // 8. Target tombstone check (local targets only)
    cbnz x25, 8f
    mov x9, #ISSUE_SIZE
    madd x9, x24, x9, x27
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbz x0, 8f
    ADDR x9, dw_e_tomb_dep
    mov x10, #dw_e_tomb_dep_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #176]
    add x0, sp, #160
    mov x1, #2
    add x2, sp, #288
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #288]
    bl SYM(error_validation)
    b .da_ret

8:  // 9. Existing parent-child conflict (DISC-031: first existing local parent-child link)
    cmp x26, #1
    b.ne 9f
    ldr x27, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    str x9, [sp, #96]
81: ldr x9, [sp, #96]
    cbz x9, 9f
    sub x9, x9, #1
    str x9, [sp, #96]
    ldp x0, x1, [x27, #D_TYPE]
    ADDR x2, dp_dt_1
    mov x3, #12
    bl dp_str_eq_lower
    cbz x0, 82f
    mov x0, x21
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 82f               // dangling parent doesn't count
    // First valid parent found! If != target_str -> error; else stop checking
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbnz x0, 9f
    ADDR x9, dw_e_par_has1
    mov x10, #dw_e_par_has1_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #176]
    ADDR x9, dw_e_par_has2
    mov x10, #dw_e_par_has2_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x27, #D_TARGET]
    stp x9, x10, [sp, #208]
    ADDR x9, dw_e_par_has3
    mov x10, #dw_e_par_has3_len
    stp x9, x10, [sp, #224]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #240]
    add x0, sp, #160
    mov x1, #6
    add x2, sp, #288
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #288]
    bl SYM(error_validation)
    b .da_ret
82: add x27, x27, #DEP_SIZE
    b 81b

9:  // 10. Check already exists: (target_str, kind_str) in issues[id_idx].I_DEPS
    ldr x27, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    str x9, [sp, #96]
91: ldr x9, [sp, #96]
    cbz x9, 10f
    sub x9, x9, #1
    str x9, [sp, #96]
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbz x0, 92f
    ldp x0, x1, [x27, #D_TYPE]
    ldp x2, x3, [x20, #DA_RES_KIND]
    bl dp_str_eq
    cbz x0, 92f
    // Already exists -> NO-OP, still sets touched_id!
    mov x9, #ACT_EXISTS
    str x9, [x20, #DA_ACTION]
    str xzr, [x19, #WC_NCHANGED]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x0, #0
    b .da_ret
92: add x27, x27, #DEP_SIZE
    b 91b

10: // 11. Cycle check (local blocking or parent-child only)
    cbnz x25, 11f
    ldp x0, x1, [x20, #DA_RES_KIND]
    bl SYM(link_kind)
    cbz x0, 11f
    cmp x0, #2                      // parent-child: check id -> target; blocking: check target -> id
    csel x1, x23, x24, eq
    csel x2, x24, x23, eq
    mov x0, x21
    bl dw_is_reached
    cbz x0, 11f
    ADDR x9, dw_e_cyc1
    mov x10, #dw_e_cyc1_len
    stp x9, x10, [sp, #160]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #176]
    ADDR x9, dp_arrow_r
    mov x10, #dp_arrow_r_len
    stp x9, x10, [sp, #192]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #208]
    ADDR x9, dw_e_cyc2
    mov x10, #dw_e_cyc2_len
    stp x9, x10, [sp, #224]
    add x0, sp, #160
    mov x1, #5
    add x2, sp, #288
    bl dw_cat
    ldp x0, x1, [sp, #288]
    bl SYM(error_dependency_cycle)
    b .da_ret

11: // 12. Apply mutation: hydrate full before, copy -> after, append new DEP, update I_UPDATED_AT
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // after
    mov x0, x19
    mov x1, x23
    mov x2, x26
    bl dw_load_full_issue
    cbnz x0, .da_not_mine
    mov x0, x26
    mov x1, x27
    bl dw_copy_issue

    // Allocate new deps[ndeps + 1]
    ldr w28, [x26, #I_NDEPS]
    add x0, x28, #1
    lsl x0, x0, #7                  // DEP_SIZE = 128
    bl SYM(arena_alloc)
    mov x24, x0                     // new_deps
    ldr x25, [x26, #I_DEPS]
    mov x9, #0
12: cmp x9, x28
    b.hs 13f
    add x0, x25, x9, lsl #7
    add x1, x24, x9, lsl #7
    bl dw_copy_dep
    add x9, x9, #1
    b 12b
13: add x25, x24, x28, lsl #7       // &new_deps[ndeps]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [x25, #D_ISSUE_ID]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [x25, #D_TARGET]
    ldp x9, x10, [x20, #DA_RES_KIND]
    stp x9, x10, [x25, #D_TYPE]
    add x0, x19, #WC_CH_NOW
    add x1, x25, #D_CREATED_AT
    bl SYM(write_date_str)
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x25, #D_CREATED_BY]
    // Metadata (raw string if provided, else {0,0})
    stp xzr, xzr, [x25, #D_METADATA]
    ldr x9, [x20, #DA_RAW_META]
    cbz x9, 14f
    mov x0, x9
    bl dp_c_len
    ldr x9, [x20, #DA_RAW_META]
    stp x9, x0, [x25, #D_METADATA]
14: stp xzr, xzr, [x25, #D_THREAD]
    ldr x9, [x19, #WC_CH_NOW]
    ldr w10, [x19, #(WC_CH_NOW + 8)]
    str x9, [x25, #D_CREATED_SEC]
    str w10, [x25, #D_CREATED_NS]

    str x24, [x27, #I_DEPS]
    add w28, w28, #1
    str w28, [x27, #I_NDEPS]
    mov x0, x27
    add x1, x19, #WC_CH_NOW
    bl dw_set_updated_now

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 15f
    add x0, x19, #WC_CHANGE
    mov x1, x26
    mov x2, x27
    bl SYM(change_issue)
    cbnz x0, .da_not_mine

15: str x27, [x20, #DA_AFTER_PTR]
    add x9, x20, #DA_AFTER_PTR
    str x9, [x19, #WC_CHANGED]
    mov x9, #1
    str x9, [x19, #WC_NCHANGED]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x9, #ACT_ADDED
    str x9, [x20, #DA_ACTION]
    mov x0, #0
    b .da_ret

.da_not_mine:
    mov x0, #NOT_MINE
.da_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// dep_cmd_add(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_add:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    bl dp_has_rust_log
    cbnz x0, .dca_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_DEP_ADD
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dca_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cmp w9, #2
    b.ne .dca_not_mine

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x21, x9, #F_JSON
    mov x22, #0
    cbnz x21, 1f
    tst x9, #F_QUIET
    cset x22, ne
    cbnz x22, 1f
    bl dp_is_rich
    cbnz x0, .dca_not_mine
1:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dca_not_mine

    mov x0, #DA_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // DA_CTX
    ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldp x10, x11, [x9]
    str x10, [x20, #DA_RAW_ID]
    str x11, [x20, #DA_RAW_TGT]
    add x0, x19, #DW_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    str x0, [x20, #DA_RAW_KIND]
    add x0, x19, #DW_LINE
    mov w1, #OPT_METADATA
    bl SYM(line_value)
    str x0, [x20, #DA_RAW_META]

    add x0, x19, #DW_SETUP
    mov x1, #0
    ADDR x2, dw_dep_add_cb
    mov x3, x20
    bl SYM(write_run)
    cbnz x0, .dca_ret

    // Step 5: render output
    cbnz x22, .dca_ok               // quiet non-JSON prints nothing
    ldr x23, [x20, #DA_ACTION]
    cbz x21, 20f
    // JSON (or TOON via main.S::toon_finish)
    cmp x23, #ACT_EXISTS
    b.eq 10f
    DPUT dw_j_st_ok
    b 11f
10: DPUT dw_j_st_ex
11: ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_quoted)
    DPUT dw_j_did
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_quoted)
    DPUT dw_j_type
    ldp x0, x1, [x20, #DA_RES_KIND]
    bl SYM(out_quoted)
    cmp x23, #ACT_EXISTS
    b.eq 12f
    DPUT dw_j_act_add
    b .dca_ok
12: DPUT dw_j_act_ex
    b .dca_ok

20: // Plain text
    cmp x23, #ACT_EXISTS
    b.eq 22f
    DPUT dw_t_added
    ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_bytes)
    DPUT dp_arrow_r
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_bytes)
    DPUT dl_t_lparen
    ldp x0, x1, [x20, #DA_RES_KIND]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dw_t_rparen_nl
    b .dca_ok
22: DPUT dw_t_exists
    ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_bytes)
    DPUT dw_t_uni_arr
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_bytes)
    DPUT dp_nl
.dca_ok:
    mov x0, #0
    b .dca_ret
.dca_not_mine:
    mov x0, #NOT_MINE
.dca_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- `br dep remove` callback & command ----

// dw_dep_remove_cb(x0 = WRITE_CTX *wc, x1 = DA_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
dw_dep_remove_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..207]  = STR parts[7] (112B)
    // [sp, #208..223] = STR msg_out
    // [sp, #224..239] = scratch
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    ldr x21, [x19, #WC_SET]
    ldr x22, [x19, #WC_CH_SETUP]

    // 1. Resolve issue ID
    ldr x23, [x20, #DA_RAW_ID]
    mov x0, x23
    bl dp_c_len
    mov x3, x0
    mov x0, x21
    add x1, x22, #SU_PREFIX
    mov x2, x23
    add x4, x20, #DA_ID_RES
    bl SYM(id_resolve)
    cbz x0, 1f
    cmn x0, #1
    b.eq .dr_not_mine
    add x1, x20, #DA_ID_RES
    bl SYM(id_emit_error)
    b .dr_ret
1:  ldr x23, [x20, #(DA_ID_RES + IDR_INDEX)]
    ldp x9, x10, [x20, #(DA_ID_RES + IDR_ID)]
    stp x9, x10, [x20, #DA_RES_ID]

    // 2. Resolve target ID (external allowed, tombstone allowed)
    ldr x24, [x20, #DA_RAW_TGT]
    mov x0, x24
    bl dp_c_len
    mov x3, x0
    mov x0, x21
    add x1, x22, #SU_PREFIX
    mov x2, x24
    add x4, x20, #DA_ID_RES
    bl SYM(id_resolve_target)
    cbz x0, 2f
    cmn x0, #1
    b.eq .dr_not_mine
    add x1, x20, #DA_ID_RES
    bl SYM(id_emit_error)
    b .dr_ret
2:  ldp x9, x10, [x20, #(DA_ID_RES + IDR_ID)]
    stp x9, x10, [x20, #DA_RES_TGT]

    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x28, x23, x10, x9          // &issues[id_idx]

    // 3. Validate --type FIRST if provided (shell/src/lib.rt:3428): exact match in deps wins, else must be known type
    ldr x25, [x20, #DA_RAW_KIND]
    cbz x25, 4f
    mov x0, x25
    bl dp_c_len
    mov x26, x0                     // raw_kind_len
    // Check if exact (target_str, raw_kind) exists on issues[id_idx]
    ldr x27, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    str x9, [sp, #224]
31: ldr x9, [sp, #224]
    cbz x9, 33f
    sub x9, x9, #1
    str x9, [sp, #224]
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbz x0, 32f
    ldp x0, x1, [x27, #D_TYPE]
    mov x2, x25
    mov x3, x26
    bl dp_str_eq
    cbz x0, 32f
    stp x25, x26, [x20, #DA_RES_KIND]
    b 4f
32: add x27, x27, #DEP_SIZE
    b 31b
33: mov x0, x25
    mov x1, x26
    bl dp_match_dep_type
    tbz x0, #63, 34f
    mov x0, x25
    mov x1, x26
    bl dp_emit_dep_type_err
    b .dr_ret
34: ADDR x9, dp_dt_table
    add x10, x9, x0, lsl #4
    ldp x11, x12, [x10]
    stp x11, x12, [x20, #DA_RES_KIND]

4:  // 4. Source tombstone check
    ldp x0, x1, [x28, #I_STATUS]
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbz x0, 5f
    ADDR x9, dw_e_tomb_rem
    mov x10, #dw_e_tomb_rem_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #112]
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #208
    bl dw_cat
    ADDR x0, dw_fld_iid
    ldp x1, x2, [sp, #208]
    bl SYM(error_validation)
    b .dr_ret

5:  // 5. If --type omitted, find distinct kinds to target_str (0 -> unknown/not_found; >1 -> error; 1 -> that kind)
    cbnz x25, 7f
    stp xzr, xzr, [x20, #DA_RES_KIND]
    mov x24, #0                     // distinct_count
    ldr x27, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    str x9, [sp, #224]
51: ldr x9, [sp, #224]
    cbz x9, 55f
    sub x9, x9, #1
    str x9, [sp, #224]
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbz x0, 54f
    cbnz x24, 52f
    ldp x9, x10, [x27, #D_TYPE]
    stp x9, x10, [x20, #DA_RES_KIND]
    mov x24, #1
    b 54f
52: ldp x0, x1, [x27, #D_TYPE]
    ldp x2, x3, [x20, #DA_RES_KIND]
    bl dp_str_eq
    cbnz x0, 54f
    // >1 distinct dependency types -> error_validation("dep_type", ...)
    ADDR x9, dw_e_mul_t1
    mov x10, #dw_e_mul_t1_len
    stp x9, x10, [sp, #96]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [sp, #112]
    ADDR x9, dw_e_mul_t2
    mov x10, #dw_e_mul_t2_len
    stp x9, x10, [sp, #128]
    ldp x9, x10, [x20, #DA_RES_TGT]
    stp x9, x10, [sp, #144]
    ADDR x9, dw_e_mul_t3
    mov x10, #dw_e_mul_t3_len
    stp x9, x10, [sp, #160]
    add x0, sp, #96
    mov x1, #5
    add x2, sp, #208
    bl dw_cat
    ADDR x0, dw_fld_dtype
    ldp x1, x2, [sp, #208]
    bl SYM(error_validation)
    b .dr_ret
54: add x27, x27, #DEP_SIZE
    b 51b
55: cbnz x24, 7f
    ADDR x9, dw_lit_unknown
    mov x10, #7
    stp x9, x10, [x20, #DA_RES_KIND]
    b .dr_not_found

7:  // 6. Check if (target_str, eff_kind) exists on issues[id_idx]
    mov x24, #0                     // found_flag
    ldr x27, [x28, #I_DEPS]
    ldr w9, [x28, #I_NDEPS]
    str x9, [sp, #224]
71: ldr x9, [sp, #224]
    cbz x9, 75f
    sub x9, x9, #1
    str x9, [sp, #224]
    ldp x0, x1, [x27, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbz x0, 72f
    ldp x0, x1, [x27, #D_TYPE]
    ldp x2, x3, [x20, #DA_RES_KIND]
    bl dp_str_eq
    cbz x0, 72f
    mov x24, #1
    b 75f
72: add x27, x27, #DEP_SIZE
    b 71b
75: cbnz x24, 8f

.dr_not_found:
    mov x9, #ACT_NOT_FOUND
    str x9, [x20, #DA_ACTION]
    str xzr, [x19, #WC_NCHANGED]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x0, #0
    b .dr_ret

8:  // 7. Apply removal: load full before, copy -> after, filter out (target_str, eff_kind)
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // after
    mov x0, x19
    mov x1, x23
    mov x2, x26
    bl dw_load_full_issue
    cbnz x0, .dr_not_mine
    mov x0, x26
    mov x1, x27
    bl dw_copy_issue

    ldr w28, [x26, #I_NDEPS]
    lsl x0, x28, #7
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x24, x0                     // new_deps
    mov x25, #0                     // kept
    mov x23, #0                     // i (reuse x23)
81: cmp x23, x28
    b.hs 84f
    ldr x9, [x26, #I_DEPS]
    add x9, x9, x23, lsl #7
    str x9, [sp, #224]
    ldp x0, x1, [x9, #D_TARGET]
    ldp x2, x3, [x20, #DA_RES_TGT]
    bl dp_str_eq
    cbz x0, 82f
    ldr x9, [sp, #224]
    ldp x0, x1, [x9, #D_TYPE]
    ldp x2, x3, [x20, #DA_RES_KIND]
    bl dp_str_eq
    cbnz x0, 83f                    // drop!
82: ldr x0, [sp, #224]
    add x1, x24, x25, lsl #7
    bl dw_copy_dep
    add x25, x25, #1
83: add x23, x23, #1
    b 81b
84: str x24, [x27, #I_DEPS]
    str w25, [x27, #I_NDEPS]
    mov x0, x27
    add x1, x19, #WC_CH_NOW
    bl dw_set_updated_now

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 85f
    add x0, x19, #WC_CHANGE
    mov x1, x26
    mov x2, x27
    bl SYM(change_issue)
    cbnz x0, .dr_not_mine

85: str x27, [x20, #DA_AFTER_PTR]
    add x9, x20, #DA_AFTER_PTR
    str x9, [x19, #WC_CHANGED]
    mov x9, #1
    str x9, [x19, #WC_NCHANGED]
    ldp x9, x10, [x20, #DA_RES_ID]
    stp x9, x10, [x19, #WC_TOUCHED]
    mov x9, #ACT_REMOVED
    str x9, [x20, #DA_ACTION]
    mov x0, #0
    b .dr_ret

.dr_not_mine:
    mov x0, #NOT_MINE
.dr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// dep_cmd_remove(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_remove:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    bl dp_has_rust_log
    cbnz x0, .dcr_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_DEP_REMOVE
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dcr_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cmp w9, #2
    b.ne .dcr_not_mine

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x21, x9, #F_JSON
    mov x22, #0
    cbnz x21, 1f
    tst x9, #F_QUIET
    cset x22, ne
    cbnz x22, 1f
    bl dp_is_rich
    cbnz x0, .dcr_not_mine
1:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dcr_not_mine

    mov x0, #DA_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldp x10, x11, [x9]
    str x10, [x20, #DA_RAW_ID]
    str x11, [x20, #DA_RAW_TGT]
    add x0, x19, #DW_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    str x0, [x20, #DA_RAW_KIND]

    add x0, x19, #DW_SETUP
    mov x1, #0
    ADDR x2, dw_dep_remove_cb
    mov x3, x20
    bl SYM(write_run)
    cbnz x0, .dcr_ret

    cbnz x22, .dcr_ok
    ldr x23, [x20, #DA_ACTION]
    cbz x21, 20f
    cmp x23, #ACT_NOT_FOUND
    b.eq 10f
    DPUT dw_j_st_ok
    b 11f
10: DPUT dw_j_st_nf
11: ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_quoted)
    DPUT dw_j_did
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_quoted)
    DPUT dw_j_type
    ldp x0, x1, [x20, #DA_RES_KIND]
    bl SYM(out_quoted)
    cmp x23, #ACT_NOT_FOUND
    b.eq 12f
    DPUT dw_j_act_rem
    b .dcr_ok
12: DPUT dw_j_act_nf
    b .dcr_ok

20: cmp x23, #ACT_NOT_FOUND
    b.eq 22f
    DPUT dw_t_removed
    ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_bytes)
    DPUT dp_arrow_r
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_bytes)
    DPUT dl_t_lparen
    ldp x0, x1, [x20, #DA_RES_KIND]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dw_t_rparen_nl
    b .dcr_ok
22: // Not found in plain text: stdout empty, warning on stderr via out_as_note(0)
    DPUT dw_t_warn_nf
    ldp x0, x1, [x20, #DA_RES_ID]
    bl SYM(out_bytes)
    DPUT dw_t_uni_arr
    ldp x0, x1, [x20, #DA_RES_TGT]
    bl SYM(out_bytes)
    DPUT dp_nl
    mov x0, #0
    bl SYM(out_as_note)
.dcr_ok:
    mov x0, #0
    b .dcr_ret
.dcr_not_mine:
    mov x0, #NOT_MINE
.dcr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- `br dep import` callback & command ----

// di_push_edge(x0 = IE **arr, x1 = u64 *len, x2 = u64 *cap, x3 = const IE *edge)
.p2align 2
di_push_edge:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // arr_ptr
    mov x20, x1                     // len_ptr
    mov x21, x2                     // cap_ptr
    mov x22, x3                     // edge
    ldr x9, [x20]
    ldr x10, [x21]
    cmp x9, x10
    b.lo 1f
    mov x11, #32
    lsl x12, x10, #1
    cmp x10, #0
    csel x11, x12, x11, ne
    str x11, [x21]
    mov x12, #IE_SIZE
    ldr x0, [x19]
    mul x1, x10, x12
    mul x2, x11, x12
    cbz x10, 05f
    bl dt_grow_buf
    b 06f
05: mov x0, x2
    bl SYM(arena_alloc)
06: str x0, [x19]
1:  ldr x9, [x20]
    add x10, x9, #1
    str x10, [x20]
    ldr x11, [x19]
    mov x12, #IE_SIZE
    madd x11, x9, x12, x11
    ldp q0, q1, [x22]
    ldr q2, [x22, #32]
    stp q0, q1, [x11]
    str q2, [x11, #32]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// di_build_edge(x0 = const STR *src, x1 = const STR *dst, x2 = const STR *kind_opt, x3 = line_no, x4 = IE *out)
// Returns 0 ok, NOT_MINE (invalid type -> with_context), or emitted br error status (empty id).
.p2align 2
di_build_edge:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79]   = STR trimmed_kind
    // [sp, #80..127]  = STR parts[3]
    // [sp, #128..143] = STR num
    // [sp, #144..159] = STR msg
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3                     // line_no
    mov x23, x4                     // out IE

    ldp x0, x1, [x19]
    add x2, x23, #IE_SRC
    bl dw_trim_utf8
    ldp x0, x1, [x20]
    add x2, x23, #IE_DST
    bl dw_trim_utf8

    ldr x9, [x23, #(IE_SRC + 8)]
    cbz x9, 50f
    ldr x9, [x23, #(IE_DST + 8)]
    cbz x9, 50f

    cbz x21, 1f
    ldr x9, [x21]
    cbz x9, 1f
    ldp x0, x1, [x21]
    add x2, sp, #64
    bl dw_trim_utf8
    ldp x0, x1, [sp, #64]
    bl dp_match_dep_type
    tbz x0, #63, 05f
    ldp x0, x1, [sp, #64]
    mov x2, x22
    bl di_emit_bad_type_err
    b 99f
05: ADDR x9, dp_dt_table
    add x10, x9, x0, lsl #4
    ldp x11, x12, [x10]
    stp x11, x12, [x23, #IE_KIND]
    b 80f
1:  ADDR x9, dw_lit_blocks
    mov x10, #6
    stp x9, x10, [x23, #IE_KIND]
80: mov x0, #0
    b 99f
50: // Empty issue id -> VALIDATION_FAILED ("jsonl", "dependency JSONL line N contains an empty issue id")
    mov x0, x22
    add x1, sp, #128
    bl dw_u64_str
    ADDR x9, dw_e_imp_dl
    mov x10, #dw_e_imp_dl_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #96]
    ADDR x9, dw_e_imp_emp
    mov x10, #dw_e_imp_emp_len
    stp x9, x10, [sp, #112]
    add x0, sp, #80
    mov x1, #3
    add x2, sp, #144
    bl dw_cat
    ADDR x0, dw_fld_jsonl
    ldp x1, x2, [sp, #144]
    bl SYM(error_validation)
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// di_emit_bad_type_err(x0 = kind.p, x1 = kind.n, x2 = line_no) -> exit status 4
// Emits VALIDATION_FAILED with wrapper_context "dependency JSONL line N has an invalid type" (S26 / links.rt).
.p2align 2
di_emit_bad_type_err:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]  = STR num
    // [sp, #48..63]  = STR wrap
    // [sp, #64..111] = STR parts[3] (48B)
    mov x19, x0                     // kind.p
    mov x20, x1                     // kind.n
    mov x0, x2                      // line_no
    add x1, sp, #32
    bl dw_u64_str
    ADDR x9, dw_e_imp_dl
    mov x10, #dw_e_imp_dl_len
    stp x9, x10, [sp, #64]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [sp, #80]
    ADDR x9, dw_e_imp_badt
    mov x10, #dw_e_imp_badt_len
    stp x9, x10, [sp, #96]
    add x0, sp, #64
    mov x1, #3
    add x2, sp, #48                 // wrap
    bl dw_cat
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl dp_emit_dep_type_err_wrapped
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// di_opt_str_field(x0 = const JSONV *obj, x1 = key.p, x2 = key.n, x3 = STR *out) -> 0 ok (out.p=0 if absent/null), NOT_MINE if wrong JSON type.
.p2align 2
di_opt_str_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    stp xzr, xzr, [x19]
    bl SYM(jsonv_get)
    cbz x0, 8f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    b.eq 8f
    cmp x9, #JV_STR
    b.ne 9f
    ldp x9, x10, [x0, #JV_A]
    // Ensure non-null ptr even for empty string "" so callers distinguish present "" from absent/null!
    cbnz x9, 1f
    ADDR x9, dw_lit_blocks          // any valid non-null ptr with len=0
1:  stp x9, x10, [x19]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// dw_dep_import_cb(x0 = WRITE_CTX *wc, x1 = DI_CTX *ctx) -> 0 ok, NOT_MINE, or emitted br error status.
.p2align 2
dw_dep_import_cb:
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR edges_file
    // [sp, #112..135] = JSONV root (24B)
    // [sp, #144..175] = JSONV_ERR (32B)
    // [sp, #176]      = edges_arr (IE *)
    // [sp, #184]      = edges_len
    // [sp, #192]      = edges_cap
    // [sp, #200]      = uniq_arr (IE *)
    // [sp, #208]      = uniq_len
    // [sp, #216]      = uniq_cap
    // [sp, #224..239] = STR id_opt
    // [sp, #240..255] = STR iid_opt
    // [sp, #256..271] = STR did_opt
    // [sp, #272..287] = STR type_opt
    // [sp, #288..335] = IE tmp_edge (48B)
    // [sp, #336..431] = STR parts[6] (96B)
    // [sp, #432..447] = STR msg / num / witness
    // [sp, #448..463] = line_no / scratch
    mov x19, x0                     // wc
    mov x20, x1                     // ctx
    ldr x21, [x19, #WC_SET]

    // 1. Read edges file via file_map
    ldr x0, [x20, #DI_PATH]
    add x1, sp, #96
    bl SYM(file_map)
    cbz x0, 1f
    // Emit IO error (e.g. ENOENT)
    add x1, sp, #432
    bl SYM(error_os)
    cbnz x0, .di_not_mine
    ldp x0, x1, [sp, #432]
    bl SYM(error_io)
    b .di_ret

1:  // Validate UTF-8
    ldp x0, x1, [sp, #96]
    bl SYM(k_utf8)
    cbz x0, .di_not_mine

    str xzr, [sp, #176]
    str xzr, [sp, #184]
    str xzr, [sp, #192]
    str xzr, [sp, #200]
    str xzr, [sp, #208]
    str xzr, [sp, #216]

    // 2. Parse lines
    ldp x22, x23, [sp, #96]         // cur, len
    add x23, x22, x23               // file_end
    mov x24, #0                     // line_no
.di_line_loop:
    cmp x22, x23
    b.hs .di_parsed
    add x24, x24, #1
    mov x0, x22
    sub x1, x23, x22
    bl SYM(k_line)
    mov x25, x0                     // line_len
    add x26, x22, x25               // next_cur
    cmp x26, x23
    b.hs 2f
    add x26, x26, #1                // skip '\n'
2:  // Strip trailing '\r'
    cbz x25, 25f
    sub x9, x25, #1
    ldrb w10, [x22, x9]
    cmp w10, #'\r'
    b.ne 25f
    sub x25, x25, #1
25: mov x0, x22
    mov x1, x25
    bl SYM(write_is_blank)
    cbnz x0, .di_line_next

    // Parse JSON line
    mov x0, x22
    mov x1, x25
    add x2, sp, #112
    add x3, sp, #144
    bl SYM(jsonv_parse)
    cbz x0, 3f
    // JSON syntax error -> VALIDATION_FAILED("jsonl", "invalid dependency JSONL at line N: <jerr.msg>")
    mov x0, x24
    add x1, sp, #432
    bl dw_u64_str
    ADDR x9, dw_e_imp_ln
    mov x10, #dw_e_imp_ln_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [sp, #432]
    stp x9, x10, [sp, #352]
    ADDR x9, dp_colon_sp
    mov x10, #dp_colon_sp_len
    stp x9, x10, [sp, #368]
    ldp x9, x10, [sp, #(144 + JVERR_MSG)]
    stp x9, x10, [sp, #384]
    add x0, sp, #336
    mov x1, #4
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_jsonl
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

3:  // Must be JSON object
    ldr x9, [sp, #(112 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne .di_not_mine
    // Refuse if BOTH "type" and "dep_type" appear in the same object (duplicate alias error)
    add x0, sp, #112
    ADDR x1, dw_lit_type_k
    mov x2, #4
    bl SYM(jsonv_get)
    mov x27, x0
    add x0, sp, #112
    ADDR x1, dw_lit_dtype_k
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x27, 31f
    cbnz x0, .di_not_mine
31: // Extract id, issue_id, depends_on_id, type/dep_type
    add x0, sp, #112
    ADDR x1, dw_lit_id_k
    mov x2, #2
    add x3, sp, #224
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    add x0, sp, #112
    ADDR x1, dw_lit_iid_k
    mov x2, #8
    add x3, sp, #240
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    add x0, sp, #112
    ADDR x1, dw_lit_did_k
    mov x2, #13
    add x3, sp, #256
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    cbz x27, 32f
    add x0, sp, #112
    ADDR x1, dw_lit_type_k
    mov x2, #4
    add x3, sp, #272
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    b 33f
32: add x0, sp, #112
    ADDR x1, dw_lit_dtype_k
    mov x2, #8
    add x3, sp, #272
    bl di_opt_str_field
    cbnz x0, .di_not_mine

33: mov x28, #0                     // line_edges_added
    // Top-level flat edge if issue_id && depends_on_id both present
    ldr x9, [sp, #240]
    cbz x9, 34f
    ldr x9, [sp, #256]
    cbz x9, 34f
    add x0, sp, #240
    add x1, sp, #256
    add x2, sp, #272
    mov x3, x24
    add x4, sp, #288
    bl di_build_edge
    cbnz x0, .di_ret
    add x0, sp, #176
    add x1, sp, #184
    add x2, sp, #192
    add x3, sp, #288
    bl di_push_edge
    add x28, x28, #1

34: // Nested dependencies array if present
    add x0, sp, #112
    ADDR x1, dw_lit_deps_k
    mov x2, #12
    bl SYM(jsonv_get)
    cbz x0, 38f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_ARRAY
    b.ne .di_not_mine               // e.g. null dependencies array -> NOT_MINE
    ldp x27, x25, [x0, #JV_A]       // elem_arr, elem_cnt
    cbz x25, 38f
    // Determine parent_owner: id_opt else iid_opt, else error
    ldr x9, [sp, #224]
    cbnz x9, 35f
    ldr x9, [sp, #240]
    cbnz x9, 345f
    // No owner -> VALIDATION_FAILED("issue_id", "dependency JSONL line N has a dependencies array but no id or issue_id")
    mov x0, x24
    add x1, sp, #432
    bl dw_u64_str
    ADDR x9, dw_e_imp_dl
    mov x10, #dw_e_imp_dl_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [sp, #432]
    stp x9, x10, [sp, #352]
    ADDR x9, dw_e_imp_noown
    mov x10, #dw_e_imp_noown_len
    stp x9, x10, [sp, #368]
    add x0, sp, #336
    mov x1, #3
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_iid
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret
345:
    add x9, sp, #240
    str x9, [sp, #448]              // owner_str_ptr
    b 355f
35: add x9, sp, #224
    str x9, [sp, #448]
355:
    str x25, [sp, #456]             // remaining elems
36: ldr x9, [sp, #456]
    cbz x9, 38f
    sub x9, x9, #1
    str x9, [sp, #456]
    ldr x10, [x27, #JV_KIND]
    cmp x10, #JV_OBJECT
    b.ne .di_not_mine
    // Check both type & dep_type
    mov x0, x27
    ADDR x1, dw_lit_type_k
    mov x2, #4
    bl SYM(jsonv_get)
    mov x25, x0
    mov x0, x27
    ADDR x1, dw_lit_dtype_k
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x25, 361f
    cbnz x0, .di_not_mine
361:
    // Extract nested issue_id (opt), depends_on_id (required non-null str), type/dep_type (opt)
    mov x0, x27
    ADDR x1, dw_lit_iid_k
    mov x2, #8
    add x3, sp, #336                // n_iid
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    mov x0, x27
    ADDR x1, dw_lit_did_k
    mov x2, #13
    add x3, sp, #352                // n_did
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    ldr x9, [sp, #352]
    cbz x9, .di_not_mine            // missing/null depends_on_id -> NOT_MINE
    cbz x25, 362f
    mov x0, x27
    ADDR x1, dw_lit_type_k
    mov x2, #4
    add x3, sp, #368                // n_type
    bl di_opt_str_field
    cbnz x0, .di_not_mine
    b 363f
362:
    mov x0, x27
    ADDR x1, dw_lit_dtype_k
    mov x2, #8
    add x3, sp, #368
    bl di_opt_str_field
    cbnz x0, .di_not_mine
363:
    ldr x0, [sp, #336]
    add x9, sp, #336
    ldr x10, [sp, #448]             // parent_owner ptr
    cmp x0, #0
    csel x0, x9, x10, ne
    add x1, sp, #352
    add x2, sp, #368
    mov x3, x24
    add x4, sp, #288
    bl di_build_edge
    cbnz x0, .di_ret
    add x0, sp, #176
    add x1, sp, #184
    add x2, sp, #192
    add x3, sp, #288
    bl di_push_edge
    add x28, x28, #1
    add x27, x27, #JV_SIZE
    b 36b

38: // If 0 edges on this line AND id is absent -> error!
    cbnz x28, .di_line_next
    ldr x9, [sp, #224]
    cbnz x9, .di_line_next
    mov x0, x24
    add x1, sp, #432
    bl dw_u64_str
    ADDR x9, dw_e_imp_dl
    mov x10, #dw_e_imp_dl_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [sp, #432]
    stp x9, x10, [sp, #352]
    ADDR x9, dw_e_imp_shape
    mov x10, #dw_e_imp_shape_len
    stp x9, x10, [sp, #368]
    add x0, sp, #336
    mov x1, #3
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_jsonl
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

.di_line_next:
    mov x22, x26
    b .di_line_loop

.di_parsed:
    // 3. Require >= 1 edge
    ldr x22, [sp, #176]             // edges_arr
    ldr x23, [sp, #184]             // total_edges
    str x23, [x20, #DI_TOTAL]
    cbnz x23, 40f
    ADDR x9, dw_e_imp_no1
    mov x10, #dw_e_imp_no1_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x20, #DI_PATH]
    stp x9, x10, [sp, #352]
    ADDR x9, dw_e_imp_no2
    mov x10, #dw_e_imp_no2_len
    stp x9, x10, [sp, #368]
    add x0, sp, #336
    mov x1, #3
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_path
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

40: // 4. Validate every edge, deduplicate into uniq_arr, check parent conflicts
    // Also collect proposed_parents[total_edges] as pairs { STR src, STR dst } (32B each)
    lsl x0, x23, #5
    bl SYM(arena_alloc)
    str x0, [sp, #448]              // prop_parents
    str xzr, [sp, #456]             // nprop_parents

    mov x24, #0                     // i = 0..total_edges-1
41: cmp x24, x23
    b.hs 50f
    mov x9, #IE_SIZE
    madd x25, x24, x9, x22          // &edges[i]
    // Self-dep
    ldp x0, x1, [x25, #IE_SRC]
    ldp x2, x3, [x25, #IE_DST]
    bl dp_str_eq
    cbz x0, 411f
    ldp x0, x1, [x25, #IE_SRC]
    bl SYM(error_self_dependency)
    b .di_ret
411:
    // parent-child must link local issues
    ldp x0, x1, [x25, #IE_KIND]
    ADDR x2, dp_dt_1
    mov x3, #12
    bl dp_str_eq
    mov x26, x0                     // is_parent_child
    cbz x26, 413f
    ldp x0, x1, [x25, #IE_SRC]
    bl SYM(id_is_external)
    cbz x0, 412f
    ADDR x9, dw_e_par_loc
    mov x10, #dw_e_par_loc_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_SRC]
    stp x9, x10, [sp, #352]
    add x0, sp, #336
    mov x1, #2
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_iid
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret
412:
    ldp x0, x1, [x25, #IE_DST]
    bl SYM(id_is_external)
    cbz x0, 413f
    ADDR x9, dw_e_par_loc
    mov x10, #dw_e_par_loc_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_DST]
    stp x9, x10, [sp, #352]
    add x0, sp, #336
    mov x1, #2
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

413:
    // Source exact lookup in set
    mov x0, x21
    ldp x1, x2, [x25, #IE_SRC]
    bl SYM(set_find)
    tbz x0, #63, 414f
    ldp x0, x1, [x25, #IE_SRC]
    mov x2, #0
    mov x3, #0
    bl SYM(error_not_found)
    b .di_ret
414:
    mov x27, x0                     // src_idx
    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x28, x27, x10, x9          // &issues[src_idx]
    ldp x0, x1, [x28, #I_STATUS]
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbz x0, 415f
    ADDR x9, dw_e_tomb_add
    mov x10, #dw_e_tomb_add_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_SRC]
    stp x9, x10, [sp, #352]
    add x0, sp, #336
    mov x1, #2
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_iid
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

415:
    // Target lookup (unless exact external:)
    ldp x0, x1, [x25, #IE_DST]
    bl SYM(id_is_external)
    cbnz x0, 42f
    mov x0, x21
    ldp x1, x2, [x25, #IE_DST]
    bl SYM(set_find)
    tbz x0, #63, 416f
    ldp x0, x1, [x25, #IE_DST]
    mov x2, #0
    mov x3, #0
    bl SYM(error_not_found)
    b .di_ret
416:
    ldr x9, [x21, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldp x0, x1, [x9, #I_STATUS]
    ADDR x2, dp_lit_tombstone
    mov x3, #9
    bl dp_str_eq
    cbz x0, 42f
    ADDR x9, dw_e_tomb_dep
    mov x10, #dw_e_tomb_dep_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_DST]
    stp x9, x10, [sp, #352]
    add x0, sp, #336
    mov x1, #2
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

42: // Skip if already on issues[src_idx]
    ldr x9, [x28, #I_DEPS]
    ldr w10, [x28, #I_NDEPS]
    str x9, [sp, #112]
    str x10, [sp, #120]
421:
    ldr x10, [sp, #120]
    cbz x10, 43f
    sub x10, x10, #1
    str x10, [sp, #120]
    ldr x9, [sp, #112]
    add x11, x9, #DEP_SIZE
    str x11, [sp, #112]
    ldp x0, x1, [x9, #D_TARGET]
    ldp x2, x3, [x25, #IE_DST]
    bl dp_str_eq
    cbz x0, 421b
    ldr x9, [sp, #112]
    sub x9, x9, #DEP_SIZE
    ldp x0, x1, [x9, #D_TYPE]
    ldp x2, x3, [x25, #IE_KIND]
    bl dp_str_eq
    cbnz x0, 49f                    // already exists -> skip!
    b 421b

43: // Parent conflict checks if is_parent_child
    cbz x26, 46f
    // Check proposed_parents
    ldr x9, [sp, #448]
    ldr x10, [sp, #456]
    str x9, [sp, #112]
    str x10, [sp, #120]
431:
    ldr x10, [sp, #120]
    cbz x10, 435f
    sub x10, x10, #1
    str x10, [sp, #120]
    ldr x9, [sp, #112]
    add x11, x9, #32
    str x11, [sp, #112]
    ldp x0, x1, [x9]                // prop src
    ldp x2, x3, [x25, #IE_SRC]
    bl dp_str_eq
    cbz x0, 431b
    ldr x9, [sp, #112]
    sub x9, x9, #32
    ldp x0, x1, [x9, #16]           // prop prev dst
    ldp x2, x3, [x25, #IE_DST]
    bl dp_str_eq
    cbnz x0, 44f                    // same parent repeated in file -> ok
    // Different imported parents -> error!
    ldr x11, [sp, #112]
    sub x11, x11, #32
    ADDR x9, dw_e_par_has1
    mov x10, #dw_e_par_has1_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_SRC]
    stp x9, x10, [sp, #352]
    ADDR x9, dw_e_par_mul
    mov x10, #dw_e_par_mul_len
    stp x9, x10, [sp, #368]
    ldp x9, x10, [x11, #16]
    stp x9, x10, [sp, #384]
    ADDR x9, dw_e_and
    mov x10, #dw_e_and_len
    stp x9, x10, [sp, #400]
    ldp x9, x10, [x25, #IE_DST]
    stp x9, x10, [sp, #416]
    add x0, sp, #336
    mov x1, #6
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret
435:
    // Record proposed parent
    ldr x9, [sp, #448]
    ldr x10, [sp, #456]
    add x11, x9, x10, lsl #5
    ldp x12, x13, [x25, #IE_SRC]
    stp x12, x13, [x11]
    ldp x12, x13, [x25, #IE_DST]
    stp x12, x13, [x11, #16]
    add x10, x10, #1
    str x10, [sp, #456]

44: // Check existing parent on issues[src_idx]
    ldr x9, [x28, #I_DEPS]
    ldr w10, [x28, #I_NDEPS]
    str x9, [sp, #112]
    str x10, [sp, #120]
441:
    ldr x10, [sp, #120]
    cbz x10, 46f
    sub x10, x10, #1
    str x10, [sp, #120]
    ldr x9, [sp, #112]
    add x11, x9, #DEP_SIZE
    str x11, [sp, #112]
    ldp x0, x1, [x9, #D_TYPE]
    ADDR x2, dp_dt_1
    mov x3, #12
    bl dp_str_eq_lower
    cbz x0, 441b
    ldr x9, [sp, #112]
    sub x9, x9, #DEP_SIZE
    mov x0, x21
    ldp x1, x2, [x9, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 441b
    ldr x9, [sp, #112]
    sub x9, x9, #DEP_SIZE
    ldp x0, x1, [x9, #D_TARGET]
    ldp x2, x3, [x25, #IE_DST]
    bl dp_str_eq
    cbnz x0, 46f
    ldr x11, [sp, #112]
    sub x11, x11, #DEP_SIZE
    ADDR x9, dw_e_par_has1
    mov x10, #dw_e_par_has1_len
    stp x9, x10, [sp, #336]
    ldp x9, x10, [x25, #IE_SRC]
    stp x9, x10, [sp, #352]
    ADDR x9, dw_e_par_has2
    mov x10, #dw_e_par_has2_len
    stp x9, x10, [sp, #368]
    ldp x9, x10, [x11, #D_TARGET]
    stp x9, x10, [sp, #384]
    ADDR x9, dw_e_par_has3
    mov x10, #dw_e_par_has3_len
    stp x9, x10, [sp, #400]
    ldp x9, x10, [x25, #IE_DST]
    stp x9, x10, [sp, #416]
    add x0, sp, #336
    mov x1, #6
    add x2, sp, #432
    bl dw_cat
    ADDR x0, dw_fld_did
    ldp x1, x2, [sp, #432]
    bl SYM(error_validation)
    b .di_ret

46: // Dedup against uniq_arr
    ldr x9, [sp, #200]
    ldr x10, [sp, #208]
    str x9, [sp, #112]
    str x10, [sp, #120]
461:
    ldr x10, [sp, #120]
    cbz x10, 47f
    sub x10, x10, #1
    str x10, [sp, #120]
    ldr x9, [sp, #112]
    add x11, x9, #IE_SIZE
    str x11, [sp, #112]
    ldp x0, x1, [x9, #IE_SRC]
    ldp x2, x3, [x25, #IE_SRC]
    bl dp_str_eq
    cbz x0, 461b
    ldr x9, [sp, #112]
    sub x9, x9, #IE_SIZE
    ldp x0, x1, [x9, #IE_DST]
    ldp x2, x3, [x25, #IE_DST]
    bl dp_str_eq
    cbz x0, 461b
    ldr x9, [sp, #112]
    sub x9, x9, #IE_SIZE
    ldp x0, x1, [x9, #IE_KIND]
    ldp x2, x3, [x25, #IE_KIND]
    bl dp_str_eq
    cbnz x0, 49f                    // dup in file -> skip!
    b 461b
47: add x0, sp, #200
    add x1, sp, #208
    add x2, sp, #216
    mov x3, x25
    bl di_push_edge
49: add x24, x24, #1
    b 41b

50: // 5. Cycle check on combined graph (existing + unique_new) — ALWAYS runs even if uniq_len == 0!
    ldr x22, [sp, #200]             // uniq_arr
    ldr x23, [sp, #208]             // uniq_len
    str x23, [x20, #DI_IMPORTED]
    add x0, x23, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // extra_arcs
    mov x25, #0                     // nextra
    mov x26, #0                     // i
51: cmp x26, x23
    b.hs 52f
    mov x9, #IE_SIZE
    madd x27, x26, x9, x22
    ldp x0, x1, [x27, #IE_DST]
    bl SYM(id_is_external)
    cbnz x0, 515f
    ldp x0, x1, [x27, #IE_KIND]
    bl SYM(link_kind)
    cbz x0, 515f
    mov x28, x0
    mov x0, x21
    ldp x1, x2, [x27, #IE_SRC]
    bl SYM(set_find)
    str x0, [sp, #112]
    mov x0, x21
    ldp x1, x2, [x27, #IE_DST]
    bl SYM(set_find)
    ldr x9, [sp, #112]              // src_idx
    cmp x28, #2
    csel x10, x0, x9, eq            // from
    csel x11, x9, x0, eq            // to
    add x12, x24, x25, lsl #3
    stp w10, w11, [x12]
    add x25, x25, #1
515:
    add x26, x26, #1
    b 51b
52: mov x0, x21
    mov x1, x24
    mov x2, x25
    add x3, sp, #432
    bl dw_find_cycle_witness
    cbz x0, 55f
    ldp x0, x1, [sp, #432]
    bl SYM(error_dependency_cycle)
    b .di_ret

55: // 6. If uniq_len == 0 -> NO-OP (no last-touched!)
    cbnz x23, 60f
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .di_ret

60: // 7. Mutate issues in exact uniq_arr (edges.jsonl) order so DB `events` rows match br 0.7.6
    ldr x24, [x21, #S_COUNT]
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    str x0, [sp, #448]              // cur_arr: ISSUE *[N] (zeroed)
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    str x0, [sp, #456]              // touched_idx: u64[N]
    str xzr, [sp, #128]             // ntouched = 0
    stp xzr, xzr, [x19, #WC_TOUCHED]

    mov x25, #0                     // j = 0..uniq_len-1
61: cmp x25, x23
    b.hs 68f
    mov x9, #IE_SIZE
    madd x26, x25, x9, x22          // &uniq[j]
    mov x0, x21
    ldp x1, x2, [x26, #IE_SRC]
    bl SYM(set_find)
    tbnz x0, #63, .di_not_mine
    mov x27, x0                     // src_idx

    ldr x9, [sp, #448]              // cur_arr
    ldr x28, [x9, x27, lsl #3]      // before = cur_arr[src_idx]
    cbnz x28, 62f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    mov x0, x19
    mov x1, x27
    mov x2, x28
    bl dw_load_full_issue
    cbnz x0, .di_not_mine
    ldr x9, [sp, #456]              // touched_idx
    ldr x10, [sp, #128]             // ntouched
    str x27, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #128]

62: str x28, [sp, #112]             // save before
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #120]              // save after
    mov x1, x0
    mov x0, x28
    bl dw_copy_issue

    ldr x9, [sp, #112]              // before
    ldr w24, [x9, #I_NDEPS]         // old_ndeps
    add x0, x24, #1
    lsl x0, x0, #7
    bl SYM(arena_alloc)
    mov x28, x0                     // new_deps
    str x24, [sp, #136]             // save old_ndeps
    mov x24, #0                     // k = 0..old_ndeps-1
64: ldr x9, [sp, #136]
    cmp x24, x9
    b.hs 65f
    ldr x10, [sp, #112]
    ldr x10, [x10, #I_DEPS]
    add x0, x10, x24, lsl #7
    add x1, x28, x24, lsl #7
    bl dw_copy_dep
    add x24, x24, #1
    b 64b

65: // Append new DEP for &uniq[j] at new_deps[old_ndeps]
    ldr x24, [sp, #136]             // old_ndeps
    add x11, x28, x24, lsl #7       // dst DEP *
    str x11, [sp, #144]             // save dst DEP *
    ldp x9, x10, [x26, #IE_SRC]
    stp x9, x10, [x11, #D_ISSUE_ID]
    ldp x9, x10, [x26, #IE_DST]
    stp x9, x10, [x11, #D_TARGET]
    ldp x9, x10, [x26, #IE_KIND]
    stp x9, x10, [x11, #D_TYPE]
    add x0, x19, #WC_CH_NOW
    add x1, x11, #D_CREATED_AT
    bl SYM(write_date_str)
    ldr x11, [sp, #144]
    ldp x9, x10, [x19, #WC_CH_ACTOR]
    stp x9, x10, [x11, #D_CREATED_BY]
    stp xzr, xzr, [x11, #D_METADATA]
    stp xzr, xzr, [x11, #D_THREAD]
    ldr x9, [x19, #WC_CH_NOW]
    ldr w10, [x19, #(WC_CH_NOW + 8)]
    str x9, [x11, #D_CREATED_SEC]
    str w10, [x11, #D_CREATED_NS]

    ldr x12, [sp, #120]             // after
    str x28, [x12, #I_DEPS]
    add x24, x24, #1
    str w24, [x12, #I_NDEPS]
    mov x0, x12
    add x1, x19, #WC_CH_NOW
    bl dw_set_updated_now

    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 66f
    add x0, x19, #WC_CHANGE
    ldr x1, [sp, #112]              // before
    ldr x2, [sp, #120]              // after
    bl SYM(change_issue)
    cbnz x0, .di_not_mine

66: ldr x9, [sp, #448]              // cur_arr
    ldr x10, [sp, #120]             // after
    str x10, [x9, x27, lsl #3]      // cur_arr[src_idx] = after
    add x25, x25, #1
    b 61b

68: // Build WC_CHANGED[0..ntouched-1] from cur_arr[touched_idx[k]]
    ldr x24, [sp, #128]             // ntouched
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    str x0, [x19, #WC_CHANGED]
    str x24, [x19, #WC_NCHANGED]
    ldr x9, [sp, #448]              // cur_arr
    ldr x10, [sp, #456]             // touched_idx
    mov x11, #0
69: cmp x11, x24
    b.hs 70f
    ldr x12, [x10, x11, lsl #3]     // src_idx
    ldr x13, [x9, x12, lsl #3]      // final ISSUE *
    str x13, [x0, x11, lsl #3]
    add x11, x11, #1
    b 69b

70: mov x0, #0
    b .di_ret
.di_not_mine:
    mov x0, #NOT_MINE
.di_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret

// dep_cmd_import(void) -> exit status or NOT_MINE.
.p2align 2
dep_cmd_import:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    bl dp_has_rust_log
    cbnz x0, .dci_not_mine

    mov x0, #DW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_DEP_IMPORT
    add x1, x19, #DW_LINE
    bl SYM(line_command)
    cbnz x0, .dci_not_mine
    ldr w9, [x19, #(DW_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne .dci_not_mine

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x21, x9, #F_JSON
    mov x22, #0
    cbnz x21, 1f
    tst x9, #F_QUIET
    cset x22, ne
    cbnz x22, 1f
    bl dp_is_rich
    cbnz x0, .dci_not_mine
1:  add x0, x19, #DW_SETUP
    bl SYM(setup_open)
    cbnz x0, .dci_not_mine

    mov x0, #DI_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x9, [x19, #(DW_LINE + L_WORDS)]
    ldr x0, [x9]
    str x0, [x20, #DI_PATH]
    bl dp_c_len
    str x0, [x20, #DI_PATH_N]

    add x0, x19, #DW_SETUP
    mov x1, #0
    ADDR x2, dw_dep_import_cb
    mov x3, x20
    bl SYM(write_run)
    cbnz x0, .dci_ret

    cbnz x22, .dci_ok
    ldr x23, [x20, #DI_IMPORTED]
    ldr x24, [x20, #DI_TOTAL]
    sub x9, x24, x23                // skipped
    cbz x21, 20f
    // JSON
    DPUT dw_j_imp1
    ldp x0, x1, [x20, #DI_PATH]
    bl SYM(out_quoted)
    DPUT dw_j_imp2
    mov x0, x23
    bl SYM(out_u64)
    DPUT dw_j_imp3
    sub x0, x24, x23
    bl SYM(out_u64)
    DPUT dw_j_imp4
    mov x0, x24
    bl SYM(out_u64)
    DPUT dw_j_imp5
    b .dci_ok
20: // Plain text
    DPUT dw_t_imp1
    mov x0, x23
    bl SYM(out_u64)
    DPUT dw_t_imp2
    ldp x0, x1, [x20, #DI_PATH]
    mov x2, #0
    bl SYM(out_clean)
    DPUT dw_t_imp3
    sub x0, x24, x23
    bl SYM(out_u64)
    DPUT dw_t_imp4
.dci_ok:
    mov x0, #0
    b .dci_ret
.dci_not_mine:
    mov x0, #NOT_MINE
.dci_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// Public entry points
// ============================================================================

// int64_t cmd_dep(void): dispatches `br dep {cycles,list,tree,add,remove,import}`.
FN(cmd_dep)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_DEP_CYCLES
    b.eq 1f
    cmp x0, #CMD_DEP_LIST
    b.eq 2f
    cmp x0, #CMD_DEP_TREE
    b.eq 3f
    cmp x0, #CMD_DEP_ADD
    b.eq 4f
    cmp x0, #CMD_DEP_REMOVE
    b.eq 5f
    cmp x0, #CMD_DEP_IMPORT
    b.eq 6f
    mov x0, #NOT_MINE
    b 9f
1:  bl dep_cmd_cycles
    b 9f
2:  bl dep_cmd_list
    b 9f
3:  bl dep_cmd_tree
    b 9f
4:  bl dep_cmd_add
    b 9f
5:  bl dep_cmd_remove
    b 9f
6:  bl dep_cmd_import
9:  ldp x29, x30, [sp], #16
    ret
END(cmd_dep)

// int64_t cmd_graph(void): `br graph [ISSUE | --all] [--dependencies] [--compact] [--dot]`.
FN(cmd_graph)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_GRAPH
    b.ne 8f
    bl dep_cmd_graph
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #16
    ret
END(cmd_graph)

NOTE_STACK
