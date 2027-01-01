// cmd_show.S (arm64): `br show ID...` as JSON, plain text, and quiet.
// Implements specs/Show.antt, specs/SaidShow.antt, specs/Relations.antt, and brerror.rt JSON errors.
// Anything it isn't 100% certain of (TOON, TTY rich/colored, inherited context, unknown options, bad files) returns NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "cards.h"
#include "hold.h"
#include "page.h"
#include "parts.h"

#define SH_OPT_FORMAT  1
#define SH_OPT_WRAP    2
#define SH_OPT_NO_WRAP 3
#define SH_OPT_STATS   4

#define MODE_TEXT   0
#define MODE_JSON   1
#define MODE_QUIET  2

// CMT_ITEM (48 bytes): one parsed comment for sorting and rendering
#define CI_PTR      0   // const COMMENT*
#define CI_DAY      8   // i64 floor(sec / 86400)
#define CI_SEC      16  // i64
#define CI_NS       24  // u32
#define CI_OWN      28  // u32 (0 = space-formatted DB comment, 1 = standard)
#define CI_NUM      32  // i64
#define CI_SIZE     48

RODATA
opt_format:  .asciz "--format"
opt_wrap:    .asciz "--wrap"
opt_no_wrap: .asciz "--no-wrap"
opt_stats:   .asciz "--stats"


env_inh:     .asciz "BR_INHERITED_CONTEXT="
env_dispcol: .asciz "BD_DISPLAY_COLOR="
env_user:    .asciz "USER="
env_cols:    .asciz "COLUMNS="
env_rustlog: .asciz "RUST_LOG="
sh_tmpdir:   .asciz "TMPDIR="
sh_tmp:      .asciz "/tmp"
sh_leftovers:
    .ascii SEP_S "beads.db-wal\0"
    .ascii SEP_S "beads.db-journal\0"
    .ascii SEP_S "beads.db-shm\0"
    .ascii SEP_S "beads.db-wal-cert\0"
    .ascii SEP_S "beads.db-wal-cert-head\0"
    .ascii SEP_S "beads.db-fsqlite-ns-gate\0"
    .ascii SEP_S "beads.db-fsqlite-ns-use\0"
    .ascii SEP_S ".br_recovery\0"
    .ascii SEP_S ".fsqlite-migration-state\0"
    .byte 0
fld_ids:     .asciz "ids"
fld_id:      .asciz "id"
str_empty_s: .asciz ""

str_open:       .asciz "open"
str_in_prog:    .asciz "in_progress"
str_blocked:    .asciz "blocked"
str_deferred:   .asciz "deferred"
str_draft:      .asciz "draft"
str_closed:     .asciz "closed"
str_tombstone:  .asciz "tombstone"
str_pinned:     .asciz "pinned"
str_parent_ch:  .asciz "parent-child"
str_external:   .asciz "external:"

TEXT_LIT lit_lbrack,      "["
TEXT_LIT lit_comma,       ","
TEXT_LIT lit_rbrack_nl,   "]\n"
TEXT_LIT lit_nl,          "\n"
TEXT_LIT lit_sp,          " "
TEXT_LIT lit_colon_nl,    ":\n"
TEXT_LIT lit_rparen,      ")"
TEXT_LIT lit_rparen_nl,   ")\n"
TEXT_LIT lit_comma_sp,    ", "
TEXT_LIT lit_dot_sep,     " \xc2\xb7 "
TEXT_LIT lit_hdr_brack,   "   [\xe2\x97\x8f "
TEXT_LIT lit_hdr_prio,    "   [\xe2\x97\x8f P"
TEXT_LIT lit_p_char,      "P"
TEXT_LIT lit_rbrack_n,    "]\n"
TEXT_LIT lit_owner,       "Owner: "
TEXT_LIT lit_unknown,     "unknown"
TEXT_LIT lit_type_sep,    " \xc2\xb7 Type: "
TEXT_LIT lit_task,        "task"
TEXT_LIT lit_created,     "Created: "
TEXT_LIT lit_updated_sep, " \xc2\xb7 Updated: "
TEXT_LIT lit_assignee,    "Assignee: "
TEXT_LIT lit_labels,      "Labels: "
TEXT_LIT lit_ref,         "Ref: "
TEXT_LIT lit_due,         "Due: "
TEXT_LIT lit_defer,       "Deferred until: "
TEXT_LIT lit_gate_in,     " (gate opens in "
TEXT_LIT lit_over,        "over "
TEXT_LIT lit_under_day,   "under a day"
TEXT_LIT lit_one_day,     "1 day"
TEXT_LIT lit_days,        " days"
TEXT_LIT lit_estimate,    "Estimate: "
TEXT_LIT lit_h,           "h"
TEXT_LIT lit_m,           "m"
TEXT_LIT lit_closed_lbl,  "Closed: "
TEXT_LIT lit_sp_lparen,   " ("
TEXT_LIT lit_closed_word, "closed"
TEXT_LIT lit_rollup,      "Rollup: "
TEXT_LIT lit_sec_design,  "\nDesign:\n"
TEXT_LIT lit_sec_prereq,  "\nPrerequisites:\n"
TEXT_LIT lit_sec_ac,      "\nAcceptance Criteria:\n"
TEXT_LIT lit_sec_notes,   "\nNotes:\n"
TEXT_LIT lit_sec_deps,    "\nDependencies:\n"
TEXT_LIT lit_sec_depts,   "\nDependents:\n"
TEXT_LIT lit_sec_cmts,    "\nComments:\n"
TEXT_LIT lit_arr_out,     "  -> "
TEXT_LIT lit_arr_in,      "  <- "
TEXT_LIT lit_paren_dash,  ") - "
TEXT_LIT lit_cmt_open,    "  ["
TEXT_LIT lit_cmt_mid,     "] "
TEXT_LIT lit_cmt_sep,     ": "
TEXT_LIT lit_utc,         " UTC"

TEXT_LIT ico_open,        "\xe2\x97\x8b"
TEXT_LIT ico_in_prog,     "\xe2\x97\x90"
TEXT_LIT ico_blocked,     "\xe2\x97\x8f"
TEXT_LIT ico_deferred,    "\xe2\x9d\x84"
TEXT_LIT ico_closed,      "\xe2\x9c\x93"
TEXT_LIT ico_tombstone,   "\xe2\x9c\x97"
TEXT_LIT ico_pinned,      "\xf0\x9f\x93\x8c"
TEXT_LIT ico_other,       "?"

TEXT_LIT ct_ico_open,     "\x1b[38;5;10m\xe2\x97\x8b\x1b[39m"
TEXT_LIT ct_ico_inprog,   "\x1b[38;5;11m\xe2\x97\x90\x1b[39m"
TEXT_LIT ct_ico_blocked,  "\x1b[38;5;9m\xe2\x97\x8f\x1b[39m"
TEXT_LIT ct_ico_deferred, "\x1b[38;5;12m\xe2\x9d\x84\x1b[39m"
TEXT_LIT ct_ico_closed,   "\x1b[38;5;7m\xe2\x9c\x93\x1b[39m"
TEXT_LIT ct_ico_tomb,     "\x1b[38;5;7m\xe2\x9c\x97\x1b[39m"
TEXT_LIT ct_ico_pinned,   "\x1b[38;5;13m\x1b[1m\xf0\x9f\x93\x8c\x1b[0m"
TEXT_LIT ct_p0,           "\x1b[38;5;9m\x1b[1mP0\x1b[0m"
TEXT_LIT ct_p1,           "\x1b[38;5;9mP1\x1b[39m"
TEXT_LIT ct_p2,           "\x1b[38;5;11mP2\x1b[39m"
TEXT_LIT ct_p3,           "\x1b[38;5;7mP3\x1b[39m"
TEXT_LIT ct_p4,           "\x1b[38;5;7mP4\x1b[39m"

str_epic:                 .asciz "epic"
str_root:                 .asciz "root"
str_parent_word:          .asciz "parent"
str_zero_c:               .asciz "0"
str_false_c:              .asciz "false"
str_no_c:                 .asciz "no"
TEXT_LIT inh_j_open,      ",\"inherited_context\":["
TEXT_LIT inh_j_src_id,    "{\"source_id\":"
TEXT_LIT inh_j_role,      ",\"source_role\":"
TEXT_LIT inh_j_title,     ",\"source_title\":"
TEXT_LIT inh_j_field,     ",\"field_used\":\"agent_context\",\"content\":"
TEXT_LIT inh_t_head1,     "--- Inherited context (from "
TEXT_LIT inh_t_epic,      "epic "
TEXT_LIT inh_t_root,      "root ancestor "
TEXT_LIT inh_t_parent,    "parent "
TEXT_LIT inh_t_colon,     ": "
TEXT_LIT inh_t_head2,     ") ---\n"
TEXT_LIT inh_t_end1,      "--- End inherited context ("
TEXT_LIT inh_t_end2,      ") ---\n"
TEXT_LIT inh_cyc1,        "br: inheritance: detected cycle in parent chain at "
TEXT_LIT inh_cyc2,        "; stopping ancestor traversal\n"
TEXT_LIT inh_two_sp,      "  "
TEXT_LIT inh_colon_sp,    ": "

TEXT_LIT esc_t,           "\\t"
TEXT_LIT esc_n,           "\\n"
TEXT_LIT esc_r,           "\\r"
TEXT_LIT msg_no_ids,      "no issue IDs provided and no last-touched issue"
TEXT_LIT msg_missing_id,  "missing issue id"
TEXT_LIT msg_div1,        "Database/JSONL divergence: issue "
TEXT_LIT msg_div2,        " exists in JSONL but is not addressable in SQLite; refusing a false missing-issue result. Run `br doctor --repair` against a preserved workspace copy before trusting database-backed reads"
TEXT_LIT msg_div3,        "Database/JSONL divergence: \""
TEXT_LIT msg_div4,        "\" matches "
TEXT_LIT msg_div5,        " issue IDs in JSONL but none are addressable in SQLite; refusing a false missing-issue result. Run `br doctor --repair` against a preserved workspace copy before trusting database-backed reads"

hex_digits: .ascii "0123456789abcdef"

RELRO
.p2align 3
show_opts:
    .quad opt_format
    .long 1, SH_OPT_FORMAT
    .quad opt_wrap
    .long 0, SH_OPT_WRAP
    .quad opt_no_wrap
    .long 0, SH_OPT_NO_WRAP
    .quad opt_stats
    .long 0, SH_OPT_STATS
    .quad 0
    .long 0, 0

cmt_opts:
    .quad opt_wrap
    .long 0, SH_OPT_WRAP
    .quad 0
    .long 0, 0

TEXT

// ---- Small local string / env / OS helpers (no external dependency beyond api.h & rt.S)

.p2align 2
sh_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
sh_c_eq:
1:  ldrb w2, [x0], #1
    ldrb w3, [x1], #1
    cmp w2, w3
    b.ne 2f
    cbnz w2, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret

// sh_str_eq_c(const uint8_t *p, uint64_t n, const char *cstr): 1 if equal, else 0
.p2align 2
sh_str_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// sh_env_find(const char *prefix_eq): value C string after '=', or 0
.p2align 2
sh_env_find:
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

// sh_is_tty_stdout(): 1 if fd 1 is a char device (possible TTY) or fstat fails, 0 if definitely not a TTY
.p2align 2
sh_is_tty_stdout:
    stp x29, x30, [sp, #-(16 + STAT_STRUCT)]!
    mov x29, sp
    mov x0, #1
    add x1, sp, #16
    bl SYM(sys_fstat)
    tbnz x0, #63, 1f
#ifdef OS_MAC
    ldrh w0, [sp, #(16 + STAT_MODE_OFF)]
#else
    ldr w0, [sp, #(16 + STAT_MODE_OFF)]
#endif
    and w0, w0, #0xf000
    cmp w0, #0x2000
    cset x0, eq
    b 2f
1:  mov x0, #1
2:  ldp x29, x30, [sp], #(16 + STAT_STRUCT)
    ret

// sh_parse_columns(): parses $COLUMNS per saidshow.rt::columns_width; returns >= 20 or 100
.p2align 2
sh_parse_columns:
    ENTER 16
    ADDR x0, env_cols
    bl sh_env_find
    cbz x0, 8f
    mov x1, x0
    bl sh_c_len
    mov x2, x0                      // len
    // trim leading ASCII whitespace (9..13, 32)
1:  cbz x2, 8f
    ldrb w3, [x1]
    cmp w3, #32
    b.eq 2f
    sub w4, w3, #9
    cmp w4, #4
    b.hi 3f
2:  add x1, x1, #1
    sub x2, x2, #1
    b 1b
    // trim trailing ASCII whitespace
3:  cbz x2, 8f
    sub x4, x2, #1
    ldrb w3, [x1, x4]
    cmp w3, #32
    b.eq 4f
    sub w5, w3, #9
    cmp w5, #4
    b.hi 5f
4:  sub x2, x2, #1
    b 3b
5:  // optional leading '+'
    ldrb w3, [x1]
    cmp w3, #'+'
    b.ne 6f
    add x1, x1, #1
    sub x2, x2, #1
6:  cbz x2, 8f
    mov x0, #0                      // acc
    mov x5, #10
    mov x6, #-1                     // UINT64_MAX
7:  cbz x2, 9f
    ldrb w3, [x1], #1
    sub x2, x2, #1
    sub w3, w3, #'0'
    cmp w3, #9
    b.hi 8f
    // check (UINT64_MAX - d) / 10 < acc
    sub x7, x6, x3
    udiv x7, x7, x5
    cmp x7, x0
    b.lo 8f
    madd x0, x0, x5, x3
    b 7b
9:  cmp x0, #20
    b.hs 10f
8:  mov x0, #100
10: LEAVE 16

// issue_text(const ISSUE *iss, uint64_t field_off, STR *out): unescapes if I_RAW bit set. Returns 0 or NOT_MINE.
FN(issue_text)
    ENTER 16
    add x16, x0, x1            // p, n
    ldp x3, x4, [x16]
    stp x3, x4, [x2]
    cbz x3, 1f
    cbz x4, 1f
    ldr x5, [x0, #I_RAW]
    lsr x6, x1, #4
    lsr x5, x5, x6
    tbz x5, #0, 1f
    mov x0, x3
    mov x1, x4
    // x2 already holds out
    bl SYM(json_unescape)
    LEAVE 16
1:  mov x0, #0
    LEAVE 16
END(issue_text)

// sh_trim_ascii_lower(const char *raw, STR *trimmed_out, STR *lower_out): without white space at its ends, and that in small letters. 0
.p2align 2
sh_trim_ascii_lower:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl sh_c_len
    stp x19, x0, [x20]
    mov x0, x20
    bl SYM(text_trim)
    mov x0, x20
    mov x1, x21
    bl SYM(text_lower)
    mov x0, #0
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_contains(needle_p, needle_n, hay_p, hay_n): 1 if needle in hay, else 0
.p2align 2
sh_contains:
    cbz x1, 8f
    cmp x1, x3
    b.hi 9f
    sub x4, x3, x1                  // max start index
    mov x5, #0
1:  cmp x5, x4
    b.hi 9f
    mov x6, #0
2:  cmp x6, x1
    b.hs 8f
    ldrb w7, [x0, x6]
    add x9, x5, x6
    ldrb w10, [x2, x9]
    cmp w7, w10
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// sh_mergesort(void **arr, uint64_t n, int64_t (*cmp)(const void*, const void*)):
// Stable bottom-up O(n log n) merge sort of pointer array.
.p2align 2
sh_mergesort:
    cmp x1, #1
    b.ls 99f
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // arr
    mov x20, x1                     // n
    mov x21, x2                     // cmp
    lsl x0, x20, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // tmp
    mov x23, #1                     // width
1:  cmp x23, x20
    b.hs 90f
    mov x24, #0                     // left
2:  cmp x24, x20
    b.hs 80f
    add x25, x24, x23               // mid = min(left + width, n)
    cmp x25, x20
    csel x25, x25, x20, lo
    add x26, x25, x23               // right = min(mid + width, n)
    cmp x26, x20
    csel x26, x26, x20, lo
    mov x27, x24                    // i = left
    mov x28, x25                    // j = mid
    mov x9, x24                     // k = left (saved across cmp via sp? no, save on stack or recompute!)
    // Use k = left + (i - left) + (j - mid) = i + j - mid! No register needed across call!
3:  cmp x27, x25
    b.hs 5f
    cmp x28, x26
    b.hs 4f
    ldr x0, [x19, x27, lsl #3]
    ldr x1, [x19, x28, lsl #3]
    blr x21
    add x9, x27, x28
    sub x9, x9, x25                 // k = i + j - mid
    cmp x0, #0
    b.gt 35f
    ldr x10, [x19, x27, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x27, x27, #1
    b 3b
35: ldr x10, [x19, x28, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x28, x28, #1
    b 3b
4:  // copy remaining left [i..mid)
    cmp x27, x25
    b.hs 6f
    add x9, x27, x28
    sub x9, x9, x25
    ldr x10, [x19, x27, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x27, x27, #1
    b 4b
5:  // copy remaining right [j..right)
    cmp x28, x26
    b.hs 6f
    add x9, x27, x28
    sub x9, x9, x25
    ldr x10, [x19, x28, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x28, x28, #1
    b 5b
6:  mov x24, x26
    b 2b
80: // copy tmp[0..n] back to arr[0..n]
    mov x9, #0
81: cmp x9, x20
    b.hs 82f
    ldr x10, [x22, x9, lsl #3]
    str x10, [x19, x9, lsl #3]
    add x9, x9, #1
    b 81b
82: lsl x23, x23, #1
    b 1b
90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
99: ret

// Comparators for sh_mergesort
.p2align 2
sh_cmp_str:
    b SYM(k_compare)

// sh_cmp_tie(const TIE_ITEM *a, const TIE_ITEM *b)
.p2align 2
sh_cmp_tie:
    // 1. priority ASC (u32)
    ldr w2, [x0, #TI_PRIO]
    ldr w3, [x1, #TI_PRIO]
    cmp w2, w3
    b.ne 1f
    // 2. is_ext ASC (0 local < 1 external)
    ldr w2, [x0, #TI_EXT]
    ldr w3, [x1, #TI_EXT]
    cmp w2, w3
    b.ne 1f
    cbnz w2, 3f                     // both external: skip date
    // 3. created_sec DESC (signed)
    ldr x4, [x0, #TI_SEC]
    ldr x5, [x1, #TI_SEC]
    cmp x4, x5
    b.ne 2f
    // 4. created_ns DESC (unsigned)
    ldr w2, [x0, #TI_NS]
    ldr w3, [x1, #TI_NS]
    cmp w2, w3
    b.ne 25f
3:  // 5. id ASC (k_compare on TI_ID at offset 0)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl SYM(k_compare)
    cbnz x0, 4f
    // 6. orig_idx ASC
    ldr w2, [x19, #TI_ORIG]
    ldr w3, [x20, #TI_ORIG]
    cmp w2, w3
    b.eq 4f
    mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lo
4:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
1:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lo
    ret
2:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, gt             // DESC: a > b => a comes first (-1)
    ret
25: mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, hi             // DESC: a > b => -1
    ret

// sh_cmp_cmt(const CMT_ITEM *a, const CMT_ITEM *b)
.p2align 2
sh_cmp_cmt:
    // 1. day ASC (signed)
    ldr x2, [x0, #CI_DAY]
    ldr x3, [x1, #CI_DAY]
    cmp x2, x3
    b.ne 1f
    // 2. is_own ASC (0 < 1)
    ldr w2, [x0, #CI_OWN]
    ldr w3, [x1, #CI_OWN]
    cmp w2, w3
    b.ne 2f
    // 3. sec ASC (signed)
    ldr x2, [x0, #CI_SEC]
    ldr x3, [x1, #CI_SEC]
    cmp x2, x3
    b.ne 1f
    // 4. ns ASC (unsigned)
    ldr w2, [x0, #CI_NS]
    ldr w3, [x1, #CI_NS]
    cmp w2, w3
    b.ne 2f
    // 5. number ASC (signed i64)
    ldr x2, [x0, #CI_NUM]
    ldr x3, [x1, #CI_NUM]
    cmp x2, x3
    b.ne 1f
    mov x0, #0
    ret
1:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lt
    ret
2:  mov x0, #-1
    mov x1, #1
    csel x0, x0, x1, lo
    ret

// ---- Clean / sanitize terminal text (Update.antt::clean & SaidShow.antt::clean_text)

// sh_write_u_esc(uint8_t byte, uint8_t *dst): writes "\u{x}" or "\u{xx}" to dst, returns length (5 or 6)
.p2align 2
sh_write_u_esc:
    mov w2, #'\\'
    strb w2, [x1]
    mov w2, #'u'
    strb w2, [x1, #1]
    mov w2, #'{'
    strb w2, [x1, #2]
    ADDR x3, hex_digits
    lsr w4, w0, #4
    and w5, w0, #15
    cbz w4, 1f
    ldrb w6, [x3, x4]
    strb w6, [x1, #3]
    ldrb w6, [x3, x5]
    strb w6, [x1, #4]
    mov w2, #'}'
    strb w2, [x1, #5]
    mov x0, #6
    ret
1:  ldrb w6, [x3, x5]
    strb w6, [x1, #3]
    mov w2, #'}'
    strb w2, [x1, #4]
    mov x0, #5
    ret

// out_clean(const uint8_t *p, uint64_t n, uint64_t multiline):
// Emits sanitized text directly to out buffer, batching verbatim runs.
FN(out_clean)
    cbz x1, 99f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // multiline
    mov x22, #0                     // i
    mov x23, #0                     // run_start
1:  cmp x22, x20
    b.hs 80f
    ldrb w24, [x19, x22]
    // Check C1 control: 0xc2 followed by 0x80..0x9f
    cmp w24, #0xc2
    b.ne 10f
    add x9, x22, #1
    cmp x9, x20
    b.hs 20f
    ldrb w10, [x19, x9]
    sub w11, w10, #0x80
    cmp w11, #0x1f
    b.hi 20f
    // Flush run [run_start..i)
    sub x1, x22, x23
    cbz x1, 5f
    add x0, x19, x23
    bl SYM(out_bytes)
5:  // Emit \u{xx} for byte w10 (reload from memory since out_bytes clobbered w10)
    add x9, x22, #1
    ldrb w0, [x19, x9]
    sub sp, sp, #16
    mov x1, sp
    bl sh_write_u_esc
    mov x1, x0
    mov x0, sp
    bl SYM(out_bytes)
    add sp, sp, #16
    add x22, x22, #2
    mov x23, x22
    b 1b
10: // Check C0 (< 32) or DEL (127)
    cmp w24, #32
    b.lo 12f
    cmp w24, #127
    b.ne 20f
    b 15f
12: // If multiline and (byte == 9 || byte == 10), keep verbatim
    cbz x21, 15f
    cmp w24, #9
    b.eq 20f
    cmp w24, #10
    b.eq 20f
15: // Control byte needs escape: flush run [run_start..i)
    sub x1, x22, x23
    cbz x1, 16f
    add x0, x19, x23
    bl SYM(out_bytes)
16: cmp w24, #9
    b.ne 17f
    ADDR x0, esc_t
    mov x1, #2
    bl SYM(out_bytes)
    b 19f
17: cmp w24, #10
    b.ne 18f
    ADDR x0, esc_n
    mov x1, #2
    bl SYM(out_bytes)
    b 19f
18: cmp w24, #13
    b.ne 185f
    ADDR x0, esc_r
    mov x1, #2
    bl SYM(out_bytes)
    b 19f
185:
    mov w0, w24
    sub sp, sp, #16
    mov x1, sp
    bl sh_write_u_esc
    mov x1, x0
    mov x0, sp
    bl SYM(out_bytes)
    add sp, sp, #16
19: add x22, x22, #1
    mov x23, x22
    b 1b
20: add x22, x22, #1
    b 1b
80: sub x1, x22, x23
    cbz x1, 90f
    add x0, x19, x23
    bl SYM(out_bytes)
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
99: ret
END(out_clean)

// sh_clean_to_buf(const uint8_t *p, uint64_t n, STR *out): multiline clean into arena buffer (at most 6*n bytes).
.p2align 2
sh_clean_to_buf:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    cbz x20, 85f
    lsl x0, x20, #2
    add x0, x0, x20, lsl #1         // 6 * n
    bl SYM(arena_alloc)
    mov x22, x0                     // buf
    mov x23, #0                     // i
    mov x24, #0                     // out_len
1:  cmp x23, x20
    b.hs 80f
    ldrb w9, [x19, x23]
    // C1: 0xc2 0x80..0x9f
    cmp w9, #0xc2
    b.ne 10f
    add x10, x23, #1
    cmp x10, x20
    b.hs 20f
    ldrb w11, [x19, x10]
    sub w12, w11, #0x80
    cmp w12, #0x1f
    b.hi 20f
    mov w0, w11
    add x1, x22, x24
    bl sh_write_u_esc
    add x24, x24, x0
    add x23, x23, #2
    b 1b
10: cmp w9, #32
    b.lo 12f
    cmp w9, #127
    b.ne 20f
    b 15f
12: cmp w9, #9
    b.eq 20f
    cmp w9, #10
    b.eq 20f
15: cmp w9, #13
    b.ne 16f
    mov w10, #'\\'
    strb w10, [x22, x24]
    add x24, x24, #1
    mov w10, #'r'
    strb w10, [x22, x24]
    add x24, x24, #1
    add x23, x23, #1
    b 1b
16: mov w0, w9
    add x1, x22, x24
    bl sh_write_u_esc
    add x24, x24, x0
    add x23, x23, #1
    b 1b
20: strb w9, [x22, x24]
    add x24, x24, #1
    add x23, x23, #1
    b 1b
80: stp x22, x24, [x21]
    b 90f
85: stp xzr, xzr, [x21]
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// out_status_icon(const uint8_t *p, uint64_t n)
FN(out_status_icon)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, str_open
    bl sh_str_eq_c
    cbz x0, 1f
    ADDR x0, ico_open
    mov x1, #ico_open_len
    b 9f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, str_in_prog
    bl sh_str_eq_c
    cbz x0, 2f
    ADDR x0, ico_in_prog
    mov x1, #ico_in_prog_len
    b 9f
2:  mov x0, x19
    mov x1, x20
    ADDR x2, str_blocked
    bl sh_str_eq_c
    cbz x0, 3f
    ADDR x0, ico_blocked
    mov x1, #ico_blocked_len
    b 9f
3:  mov x0, x19
    mov x1, x20
    ADDR x2, str_deferred
    bl sh_str_eq_c
    cbnz x0, 35f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_draft
    bl sh_str_eq_c
    cbz x0, 4f
35: ADDR x0, ico_deferred
    mov x1, #ico_deferred_len
    b 9f
4:  mov x0, x19
    mov x1, x20
    ADDR x2, str_closed
    bl sh_str_eq_c
    cbz x0, 5f
    ADDR x0, ico_closed
    mov x1, #ico_closed_len
    b 9f
5:  mov x0, x19
    mov x1, x20
    ADDR x2, str_tombstone
    bl sh_str_eq_c
    cbz x0, 6f
    ADDR x0, ico_tombstone
    mov x1, #ico_tombstone_len
    b 9f
6:  mov x0, x19
    mov x1, x20
    ADDR x2, str_pinned
    bl sh_str_eq_c
    cbz x0, 7f
    ADDR x0, ico_pinned
    mov x1, #ico_pinned_len
    b 9f
7:  ADDR x0, ico_other
    mov x1, #ico_other_len
9:  bl SYM(out_bytes)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(out_status_icon)

// sh_is_terminal(const uint8_t *p, uint64_t n): 1 if "closed" or "tombstone"
.p2align 2
sh_is_terminal:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, str_closed
    bl sh_str_eq_c
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_tombstone
    bl sh_str_eq_c
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Error & last-touched helpers using errors.S

// sh_has_rust_log(void): 1 if RUST_LOG is set and non-empty
.p2align 2
sh_has_rust_log:
    ENTER 16
    ADDR x0, env_rustlog
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #0
    cset x0, ne
    LEAVE 16
1:  mov x0, #0
    LEAVE 16

// sh_read_last_touched(SETUP *su, const char **id_out): 1 and the id in last-touched, ending with a NUL, or 0
FN(touched_id)
sh_read_last_touched:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x20, [sp, #16]
    // [sp, #32]: STR id. [sp, #48]: STR actor
    mov x20, x1
    add x1, sp, #32
    add x2, sp, #48
    bl SYM(touched_read)
    ldp x9, x10, [sp, #32]
    cmp x10, #0
    cset x0, ne
    cbz x0, 9f
    str x9, [x20]
9:  ldr x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- ID resolution: exact -> prefix -> partial via issue_all

// sh_resolve_one(SETUP *su, const char *raw, ISSUE *out, SET *all_set, uint64_t *all_loaded,
//                STR *err_trimmed, STR ***ambig_out, uint64_t *ambig_cnt)
// Returns: 0 = found into *out, 1 = not found, 2 = ambiguous, 3 = empty id (INVALID_ID), NOT_MINE = not ported yet.
.p2align 2
sh_resolve_one:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack locals:
    // [sp, #96..111]  = STR norm
    // [sp, #112]      = all_loaded ptr (x4)
    // [sp, #120]      = err_trimmed ptr (x5)
    // [sp, #128]      = ambig_out ptr (x6)
    // [sp, #136]      = ambig_cnt ptr (x7)
    mov x19, x0                     // su
    mov x20, x1                     // raw
    mov x21, x2                     // out (ISSUE*)
    mov x22, x3                     // all_set (SET*)
    stp x4, x5, [sp, #112]
    stp x6, x7, [sp, #128]

    // 1. Trim + ASCII check + lowercase
    mov x0, x20
    mov x1, x5                      // err_trimmed
    add x2, sp, #96                 // norm
    bl sh_trim_ascii_lower
    cmn x0, #1
    b.eq 95f
    ldp x23, x24, [sp, #96]         // norm.p, norm.n
    cbnz x24, 5f
    // Empty/blank ID: validate DB/JSONL first (via issue_all), then return 3 (INVALID_ID)
    ldr x9, [sp, #112]
    ldr x10, [x9]
    cbnz x10, 4f
    mov x0, x19
    mov x1, x22
    bl SYM(issue_all)
    cbnz x0, 95f
    ldr x9, [sp, #112]
    mov x10, #1
    str x10, [x9]
4:  mov x0, #3
    b 99f
5:

    // 2. Exact lookup via issue_one (O(log N) index seek)
    mov x0, x19
    mov x1, x23
    mov x2, x24
    mov x3, x21
    bl SYM(issue_one)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 10f
    mov x0, #0
    b 99f

10: // 3. If no '-' in norm and su->prefix non-empty & ASCII: try prefix + '-' + norm via issue_one
    mov x9, #0
    mov x25, #0                     // has_dash
11: cmp x9, x24
    b.hs 12f
    ldrb w10, [x23, x9]
    cmp w10, #'-'
    b.eq 115f
    add x9, x9, #1
    b 11b
115:
    mov x25, #1
12: cbnz x25, 20f
    ldr x9, [x19, #(SU_PREFIX + 8)]
    cbnz x9, 13f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_SNAP]
    cbnz x9, 13f
    ldr x9, [sp, #112]              // --no-db: the issues say it
    ldr x10, [x9]
    cbnz x10, 13f
    mov x0, x19
    mov x1, x22
    bl SYM(issue_all)
    cbnz x0, 95f
    ldr x9, [sp, #112]
    mov x10, #1
    str x10, [x9]
13: add x0, x19, #SU_PREFIX
    mov x1, x22
    sub sp, sp, #16
    mov x2, sp
    bl SYM(id_prefix_here)
    ldp x26, x27, [sp]              // pfx.p, pfx.n
    add sp, sp, #16
    cbnz x0, 95f
    add x28, x27, #1
    add x28, x28, x24               // pfx_len + 1 + norm_len
    mov x0, x28
    bl SYM(arena_alloc)
    mov x9, x0                      // buf
    mov x10, #0
15: cmp x10, x27
    b.hs 16f
    ldrb w11, [x26, x10]
    sub w12, w11, #'A'
    cmp w12, #25
    b.hi 155f
    add w11, w11, #32
155:
    strb w11, [x9, x10]
    add x10, x10, #1
    b 15b
16: mov w11, #'-'
    strb w11, [x9, x27]
    add x12, x27, #1
    mov x10, #0
17: cmp x10, x24
    b.hs 18f
    ldrb w11, [x23, x10]
    strb w11, [x9, x12]
    add x12, x12, #1
    add x10, x10, #1
    b 17b
18: mov x0, x19
    mov x1, x9
    mov x2, x28
    mov x3, x21
    bl SYM(issue_one)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 20f
    mov x0, #0
    b 99f

20: // 4. Fallback: load all issues via issue_all (once) for case-insensitive / partial matching
    ldr x9, [sp, #112]              // all_loaded ptr
    ldr x10, [x9]
    cbnz x10, 21f
    mov x0, x19
    mov x1, x22
    bl SYM(issue_all)
    cbnz x0, 95f
    ldr x9, [sp, #112]
    mov x10, #1
    str x10, [x9]
21: // Verify every non-wisp issue ID in all_set is ASCII (else NOT_MINE for uni_lower)
    // and check case-insensitive exact match first!
    ldp x25, x26, [x22, #S_ISSUES]  // issues_arr, count
    mov x27, #0                     // idx
22: cmp x27, x26
    b.hs 30f
    mov x9, #ISSUE_SIZE
    mul x9, x27, x9
    add x28, x25, x9                // &issues[idx]
    ldp x10, x11, [x28, #I_ID]      // cand.p, cand.n
    mov x12, #0
    cmp x11, x24
    cset x13, eq                    // eq_ci
    mov x0, x13                     // exact_same (byte-equal to norm already tried at Step 2)
23: cmp x12, x11
    b.hs 24f
    ldrb w14, [x10, x12]
    tbnz w14, #7, 95f               // non-ASCII ID in set -> NOT_MINE
    cbz x13, 235f
    ldrb w15, [x23, x12]
    cmp w14, w15
    b.eq 235f
    mov x0, #0                      // differs from exact norm
    sub w1, w14, #'A'
    cmp w1, #25
    b.hi 233f
    add w14, w14, #32
233:
    cmp w14, w15
    b.eq 235f
    mov x13, #0
235:
    add x12, x12, #1
    b 23b
24: cbz x13, 29f
    cbnz x0, 29f                    // exact norm already failed issue_one -> fall through to partial matching!
    b 75f                           // case-different exact match at x28!
29: add x27, x27, #1
    b 22b

30: // Partial ID matching per resolve_one_id:
    // Find last '-' in norm [x23, x24]
    mov x9, x24
    mov x27, #-1                    // last_dash
31: cbz x9, 32f
    sub x9, x9, #1
    ldrb w10, [x23, x9]
    cmp w10, #'-'
    b.ne 31b
    mov x27, x9
32: // If last_dash > 0: pfx_len = last_dash (with '-' at last_dash, so prefix+dash is norm[0..last_dash+1]),
    // pat = norm[last_dash+1..norm_len]; else pfx_len = 0, pat = norm[0..norm_len].
    cmp x27, #0
    b.le 33f
    add x9, x27, #1                 // pfx_with_dash_len
    add x10, x23, x9                // pat_p
    sub x11, x24, x9                // pat_n
    b 34f
33: mov x9, #0                      // pfx_with_dash_len = 0
    mov x10, x23                    // pat_p
    mov x11, x24                    // pat_n
34: cbz x11, 80f                    // empty hash_pat -> not found (1)
    // Find first '.' in pat [x10, x11]
    mov x12, #0
35: cmp x12, x11
    b.hs 36f
    ldrb w13, [x10, x12]
    cmp w13, #'.'
    b.eq 36f
    add x12, x12, #1
    b 35b
36: // search_base = (x10, x12)
    // has_child = (x12 < x11); search_child = (x10 + x12 + 1, x11 - x12 - 1)
    // Allocate match pointer array (count * 8 bytes) in arena, and save search params on stack!
    sub sp, sp, #64
    str x9, [sp, #0]                // pfx_with_dash_len
    str x10, [sp, #8]               // search_base.p
    str x12, [sp, #16]              // search_base.n
    cmp x12, x11
    b.hs 37f
    add x13, x10, x12
    add x13, x13, #1
    sub x14, x11, x12
    sub x14, x14, #1
    mov x15, #1
    b 38f
37: mov x13, #0
    mov x14, #0
    mov x15, #0
38: str x13, [sp, #24]              // search_child.p
    str x14, [sp, #32]              // search_child.n
    str x15, [sp, #40]              // has_child
    // Allocate matches array (STR* per match) if count > 0
    cbz x26, 62f
    lsl x0, x26, #3
    bl SYM(arena_alloc)
    str x0, [sp, #48]               // matches (STR**)
    str xzr, [sp, #56]              // match_cnt = 0

    // Loop over all issues in all_set
    mov x27, #0                     // idx
40: cmp x27, x26
    b.hs 60f
    mov x9, #ISSUE_SIZE
    mul x9, x27, x9
    add x28, x25, x9                // &issues[idx]
    ldp x10, x11, [x28, #I_ID]      // cand.p, cand.n
    // Lowercase cand into arena? Wait: most IDs are already lowercase; check if any uppercase!
    // Even simpler: lowercase onto arena only if needed, OR allocate small buf? Wait: let's check for uppercase first!
    mov x12, #0
41: cmp x12, x11
    b.hs 43f
    ldrb w13, [x10, x12]
    sub w14, w13, #'A'
    cmp w14, #25
    b.ls 42f
    add x12, x12, #1
    b 41b
42: mov x0, x11
    bl SYM(arena_alloc)
    ldp x10, x11, [x28, #I_ID]
    mov x12, #0
425:
    cmp x12, x11
    b.hs 428f
    ldrb w13, [x10, x12]
    sub w14, w13, #'A'
    cmp w14, #25
    b.hi 426f
    add w13, w13, #32
426:
    strb w13, [x0, x12]
    add x12, x12, #1
    b 425b
428:
    mov x10, x0                     // low_cand.p
43: // Find last '-' in low_cand [x10, x11]
    mov x12, x11
44: cbz x12, 59f
    sub x12, x12, #1
    ldrb w13, [x10, x12]
    cmp w13, #'-'
    b.ne 44b
    // Must have d > 0 && d + 1 < cand_len
    cbz x12, 59f
    add x13, x12, #1
    cmp x13, x11
    b.hs 59f
    // Check prefix if pfx_with_dash_len > 0
    ldr x14, [sp, #0]
    cbz x14, 47f
    cmp x11, x14
    b.lo 59f
    mov x15, #0
46: cmp x15, x14
    b.hs 47f
    ldrb w0, [x10, x15]
    ldrb w1, [x23, x15]
    cmp w0, w1
    b.ne 59f
    add x15, x15, #1
    b 46b
47: // rem = low_cand[d+1..cand_len]
    add x14, x10, x12
    add x14, x14, #1                // rem.p
    sub x15, x11, x12
    sub x15, x15, #1                // rem.n
    // Find first '.' in rem
    mov x9, #0
48: cmp x9, x15
    b.hs 49f
    ldrb w0, [x14, x9]
    cmp w0, #'.'
    b.eq 49f
    add x9, x9, #1
    b 48b
49: // cand_base = (x14, x9)
    // Check contains(search_base, cand_base)
    // Save x14, x15, x9 around sh_contains? sh_contains only uses x0..x10! Let's check:
    // sh_contains uses x0..x7, x9, x10 — clobbers x9! So check child_ok FIRST (uses only x0..x5) or save x9 in x13!
    mov x13, x9                     // dot offset in rem
    ldr x0, [sp, #40]               // has_child
    cbz x0, 52f
    // Must have dot < rem.n and rem[dot+1..] == search_child
    cmp x13, x15
    b.hs 59f
    add x0, x14, x13
    add x0, x0, #1                  // cand_child.p
    sub x1, x15, x13
    sub x1, x1, #1                  // cand_child.n
    ldr x2, [sp, #24]               // search_child.p
    ldr x3, [sp, #32]               // search_child.n
    cmp x1, x3
    b.ne 59f
    mov x4, #0
51: cmp x4, x1
    b.hs 52f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 59f
    add x4, x4, #1
    b 51b
52: // Now check contains(search_base, cand_base)
    ldr x0, [sp, #8]                // search_base.p
    ldr x1, [sp, #16]               // search_base.n
    mov x2, x14                     // cand_base.p
    mov x3, x13                     // cand_base.n
    bl sh_contains
    cbz x0, 59f
    // Matched! Append &issues[idx].id (which is x28 + I_ID = x28) to matches
    ldr x9, [sp, #48]
    ldr x10, [sp, #56]
    str x28, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #56]
59: add x27, x27, #1
    b 40b

60: ldr x10, [sp, #56]              // match_cnt
    ldr x9, [sp, #48]               // matches
    add sp, sp, #64
    cbz x10, 80f                    // 0 matches -> not found
    cmp x10, #1
    b.ne 65f
    // Exactly 1 match: load full issue via issue_one on matched ID!
    ldr x28, [x9]
    b 75f
62: add sp, sp, #64
    b 80f

65: // Ambiguous (count >= 2): sort matched STR* by k_compare, return 2
    mov x27, x9                     // matches
    mov x28, x10                    // match_cnt
    mov x0, x27
    mov x1, x28
    ADDR x2, sh_cmp_str
    bl sh_mergesort
    ldr x9, [sp, #128]              // ambig_out ptr
    ldr x10, [sp, #136]             // ambig_cnt ptr
    str x27, [x9]
    str x28, [x10]
    mov x0, #2
    b 99f

75: // Found matching ISSUE at x28: call issue_one on its exact ID to get full details (comments/deps/etc.)
    mov x0, x19
    ldp x1, x2, [x28, #I_ID]
    mov x3, x21
    bl SYM(issue_one)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 76f
    ldr w9, [x21, #I_BITS]
    tbnz w9, #2, 95f
    mov x0, #0
    b 99f
76: // Matched via table scan but unaddressable via table_seek -> report NotFound (triggers divergence check)
    ldr x9, [sp, #120]              // err_trimmed ptr
    ldp x10, x11, [x28, #I_ID]
    stp x10, x11, [x9]
    b 80f

80: mov x0, #1                      // not found
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- Plain text rendering of one ISSUE (specs/SaidShow.antt)

// sh_rollup_collect(SETUP *su, const ISSUE *root, const DEP *root_in_deps, uint64_t root_in_cnt,
//                   ROLL_ITEM **counts_out, uint64_t *ncounts_out) -> 0 or NOT_MINE.
.p2align 2
sh_rollup_collect:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = counts_out ptr (x4)
    // [sp, #104] = ncounts_out ptr (x5)
    // [sp, #112] = cur_deps ptr
    // [sp, #120] = cur_ndeps
    // [sp, #128] = vis_cap / q_head
    mov x19, x0                     // su
    mov x20, x1                     // root
    mov x21, x2                     // root_in_deps
    mov x22, x3                     // root_in_cnt
    stp x4, x5, [sp, #96]
    str xzr, [x4]
    str xzr, [x5]

    // Quick check: does root_in_deps contain any "parent-child" dep?
    mov x9, #0
1:  cmp x9, x22
    b.hs 90f                        // none -> 0 rollup, done!
    mov x10, #DEP_SIZE
    mul x10, x9, x10
    add x10, x21, x10
    ldp x0, x1, [x10, #D_TYPE]
    ADDR x2, str_parent_ch
    // Save x9 across sh_str_eq_c (sh_str_eq_c only touches x0..x4)
    mov x23, x9
    bl sh_str_eq_c
    cbnz x0, 2f
    add x9, x23, #1
    b 1b

2:  // At least one parent-child dependent! Run BFS.
    // Allocate: visited/queue STR array (growable, start cap=64), counts ROLL_ITEM array (cap=64), scratch ISSUE (640).
    mov x0, #(64 * 16)
    bl SYM(arena_alloc)
    mov x23, x0                     // vis/queue: STR[vis_cap]
    mov x24, #1                     // vis_len = 1 (root at [0])
    mov x25, #64                    // vis_cap
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x23]
    mov x0, #(64 * RI_SIZE)
    bl SYM(arena_alloc)
    mov x26, x0                     // counts: ROLL_ITEM[]
    mov x27, #0                     // ncounts = 0
    // Stack slots: [sp, #128] = q_head (0), [sp, #136] = scratch ISSUE*
    str xzr, [sp, #128]
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    str x0, [sp, #136]              // scratch_iss
    // Also keep counts_cap at... wait: >64 distinct statuses? Still growable: keep counts_cap in a small 16-byte stack slot!
    sub sp, sp, #16
    mov x9, #64
    str x9, [sp]                    // counts_cap

10: // BFS loop: while q_head < vis_len
    ldr x28, [sp, #144]             // q_head (orig_sp + 128)
    cmp x28, x24
    b.hs 70f
    add x9, x28, #1
    str x9, [sp, #144]
    cbnz x28, 12f
    // q_head == 0: reuse root_in_deps
    stp x21, x22, [sp, #128]        // orig_sp + 112: cur_deps, cur_ndeps
    b 15f
12: // Fetch dependents of vis[q_head]
    lsl x9, x28, #4
    add x16, x23, x9
    ldp x1, x2, [x16]
    mov x0, x19
    add x3, sp, #128                // &cur_deps
    add x4, sp, #136                // &cur_ndeps
    bl SYM(issue_dependents)
    cbnz x0, 95f
15: // Iterate cur_deps[0..cur_ndeps]
    mov x28, #0                     // d_idx
16: ldr x9, [sp, #136]              // cur_ndeps
    cmp x28, x9
    b.hs 10b
    ldr x10, [sp, #128]             // cur_deps
    mov x11, #DEP_SIZE
    mul x11, x28, x11
    add x10, x10, x11               // &dep
    ldp x0, x1, [x10, #D_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 50f
    // Reload dep pointer
    ldr x10, [sp, #128]
    mov x11, #DEP_SIZE
    mul x11, x28, x11
    add x10, x10, x11
    ldp x0, x1, [x10, #D_ISSUE_ID]  // child_id
    str x0, [sp, #8]                // temp child_id.p (only [sp, #0] is counts_cap)
    // Wait: need both p and n! Reload from dep when needed. Check if child_id in vis[0..vis_len]
    mov x12, #0
20: cmp x12, x24
    b.hs 25f
    lsl x13, x12, #4
    add x16, x23, x13
    ldp x14, x15, [x16]
    cmp x1, x15
    b.ne 22f
    // Compare bytes using k_equal? Save x12, x10, x0, x1 around k_equal? Do inline byte compare (short IDs, zero spill)!
    mov x2, #0
21: cmp x2, x1
    b.hs 50f                        // already visited -> skip!
    ldrb w3, [x0, x2]
    ldrb w4, [x14, x2]
    cmp w3, w4
    b.ne 22f
    add x2, x2, #1
    b 21b
22: add x12, x12, #1
    b 20b

25: // Not visited: look up child via issue_one
    ldr x3, [sp, #152]              // scratch_iss (orig_sp + 136)
    // x0=child_id.p, x1=child_id.n -> issue_one(su, id.p, id.n, scratch_iss)
    mov x2, x1
    mov x1, x0
    mov x0, x19
    bl SYM(issue_brief)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 50f                    // missing -> skip
    // Grow vis if vis_len == vis_cap
    cmp x24, x25
    b.lo 28f
    lsl x25, x25, #1
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x10, #0
27: cmp x10, x24
    b.hs 275f
    lsl x11, x10, #4
    add x16, x23, x11
    ldp x12, x13, [x16]
    add x16, x0, x11
    stp x12, x13, [x16]
    add x10, x10, #1
    b 27b
275:
    mov x23, x0
28: // Append child.id to vis
    ldr x9, [sp, #152]
    ldp x10, x11, [x9, #I_ID]
    lsl x12, x24, #4
    add x16, x23, x12
    stp x10, x11, [x16]
    add x24, x24, #1
    // Get unescaped child.status
    sub sp, sp, #16
    mov x0, x9
    mov x1, #I_STATUS
    mov x2, sp                      // STR child_status
    bl SYM(issue_text)
    cmn x0, #1
    b.eq 94f
    ldp x10, x11, [sp]              // st.p, st.n
    cbz x11, 48f                    // empty status not counted
    // Find st in counts[0..ncounts] (kept sorted lexicographically by k_compare!)
    mov x12, #0                     // pos
30: cmp x12, x27
    b.hs 35f
    lsl x13, x12, #5                // pos * RI_SIZE (32)
    add x1, x26, x13                // &counts[pos].status
    mov x0, sp                      // &st
    // Save x12 across k_compare
    str x12, [sp, #24]              // wait: [sp+16] is counts_cap, [sp+24] is free temp!
    bl SYM(k_compare)
    ldr x12, [sp, #24]
    cbz x0, 32f
    tbnz x0, #63, 35f               // st < counts[pos] -> insert at pos!
    add x12, x12, #1
    b 30b
32: // Increment counts[pos].count
    lsl x13, x12, #5
    add x13, x26, x13
    ldr x14, [x13, #RI_COUNT]
    add x14, x14, #1
    str x14, [x13, #RI_COUNT]
    b 48f
35: // Insert (st, 1) at pos x12; grow counts if ncounts == counts_cap
    ldr x13, [sp, #16]              // counts_cap
    cmp x27, x13
    b.lo 37f
    str x12, [sp, #24]
    lsl x13, x13, #1
    str x13, [sp, #16]
    lsl x0, x13, #5
    bl SYM(arena_alloc)
    mov x14, #0
36: cmp x14, x27
    b.hs 365f
    lsl x15, x14, #5
    add x16, x26, x15
    add x17, x0, x15
    ldp q0, q1, [x16]
    stp q0, q1, [x17]
    add x14, x14, #1
    b 36b
365:
    mov x26, x0
    ldr x12, [sp, #24]
37: mov x14, x27                    // the rows from pos on move up by one
38: cmp x14, x12
    b.ls 39f
    add x16, x26, x14, lsl #5
    ldp q0, q1, [x16, #-32]
    stp q0, q1, [x16]
    sub x14, x14, #1
    b 38b
39: add x16, x26, x12, lsl #5
    ldp x10, x11, [sp]
    stp x10, x11, [x16]
    mov x14, #1
    stp x14, xzr, [x16, #RI_COUNT]
    add x27, x27, #1
48: add sp, sp, #16
50: add x28, x28, #1
    b 16b

70: add sp, sp, #16
    ldr x4, [sp, #96]
    ldr x5, [sp, #104]
    str x26, [x4]
    str x27, [x5]
90: mov x0, #0
    b 99f
94: add sp, sp, #16
95: add sp, sp, #16
    mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ---- What an issue has to do with others (specs/Relations.antt)


// sh_ties(SETUP *su, const DEP *deps, uint64_t count, uint64_t is_out, TIES *out): 0 or NOT_MINE. A link to an issue that isn't there
// is shown as missing.
.p2align 2
sh_ties:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    stp xzr, xzr, [x23]
    stp xzr, xzr, [x23, #16]
    cbz x21, 8f
    mov x9, #TI_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x24, x0                     // the next item
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    str x0, [x23, #TS_ITEMS]
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
1:  mov x9, #D_TARGET
    cmp x22, #0
    csel x9, x9, xzr, ne            // D_ISSUE_ID is 0
    add x26, x20, x9
    ldp x1, x2, [x26]
    mov x0, x19
    mov x3, x25
    bl SYM(issue_brief)
    cbz x0, 3f
    cmn x0, #1
    b.eq 9f
    // SQL LEFT JOIN issues i ON ... scans issues table, so fallback to unindexed scan on NotFound
    ldp x1, x2, [x26]
    mov x0, x19
    mov x3, x25
    mov x4, #1
    bl SYM(row_one_unindexed)
    cbz x0, 3f
    cmn x0, #1
    b.eq 9f
    cbz x22, 28f                    // there is none
    ldp x0, x9, [x26]
    cmp x9, #9
    b.lo 28f
    ADDR x1, str_external
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 28f
    ldp x9, x10, [x26]
    stp x9, x10, [x24, #TI_ID]
    mov x0, x9
    mov x1, x10
    add x2, x24, #TI_TITLE
    add x3, x24, #TI_STATUS
    bl SYM(project_title)
    mov w9, #2
    mov w10, #1
    str w9, [x24, #TI_PRIO]
    str w10, [x24, #TI_EXT]
    b 29f
28: ldp x0, x1, [x26]               // an issue that isn't there
    stp x0, x1, [x24, #TI_ID]
    add x2, x24, #TI_TITLE
    bl nd_format_missing_title
    ADDR x9, str_tombstone
    mov x10, #9
    stp x9, x10, [x24, #TI_STATUS]
    mov w9, #2
    str w9, [x24, #TI_PRIO]
    mov w9, #1                      // without a date, as those outside
    str w9, [x24, #TI_EXT]
    cbz x22, 5f
29: ldp x0, x1, [x20, #D_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 5f
    ldp x9, x10, [x24, #TI_ID]
    stp x9, x10, [x23, #TS_PARENT]
    b 5f
3:  ldr q0, [x25, #I_ID]
    str q0, [x24, #TI_ID]
    ldr q0, [x25, #I_STATUS]
    str q0, [x24, #TI_STATUS]
    ISSUE_ORDER x9, x25, I_CREATED_SEC, I_CREATED_ORDER, x10
    str x9, [x24, #TI_SEC]
    ldr w9, [x25, #I_CREATED_NS]
    str w9, [x24, #TI_NS]
    ldr w9, [x25, #I_PRIORITY]
    str w9, [x24, #TI_PRIO]
    mov x0, x25
    mov x1, #I_TITLE
    add x2, x24, #TI_TITLE
    bl SYM(issue_text)
    cbnz x0, 9f
    cbz x22, 5f
    ldp x0, x1, [x20, #D_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 5f
    ldr q0, [x25, #I_ID]
    str q0, [x23, #TS_PARENT]
5:  ldr q0, [x20, #D_TYPE]
    str q0, [x24, #TI_TYPE]
    ldp x9, x10, [x23, #TS_ITEMS]
    str w10, [x24, #TI_ORIG]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x23, #TS_COUNT]
    add x24, x24, #TI_SIZE
6:  add x20, x20, #DEP_SIZE
    subs x21, x21, #1
    b.ne 1b
    ldp x0, x1, [x23, #TS_ITEMS]
    ADDR x2, sh_cmp_tie
    bl sh_mergesort
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sh_name(x0 = C string): out_bytes of it
.p2align 2
sh_name:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl sh_c_len
    mov x1, x0
    mov x0, x19
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// SHOWN name, register: the name, and the STR at the register as a JSON string
.macro SHOWN name, base, offset
    ADDR x0, \name
    bl sh_name
    ldp x0, x1, [\base, #\offset]
    bl SYM(out_quoted)
.endm

// sh_json_ties(const char *name, const TIES *ties): nothing if there are none
.p2align 2
sh_json_ties:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x1, #TS_ITEMS]
    cbz x20, 2f
    bl sh_name
    ADDR x0, jn_first_id
1:  bl sh_name
    ldr x21, [x19], #8
    ldp x0, x1, [x21, #TI_ID]
    bl SYM(out_quoted)
    SHOWN jn_title, x21, TI_TITLE
    SHOWN jn_status, x21, TI_STATUS
    ADDR x0, jn_priority
    bl sh_name
    ldr w0, [x21, #TI_PRIO]
    bl SYM(out_u64)
    SHOWN jn_kind, x21, TI_TYPE
    ADDR x0, jn_next_id
    subs x20, x20, #1
    b.ne 1b
    ADDR x0, jn_close_list
    bl sh_name
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_json_comments(const ISSUE *issue, const char *front): {"id":.. of each, with commas between. `front` stands before the first
.p2align 2
sh_json_comments:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr w20, [x19, #I_NCOMMENTS]
    cbz w20, 2f
    ldr x21, [x19, #I_COMMENTS]
    mov x0, x1
1:  bl sh_name
    ldr x0, [x21, #C_NUMBER]
    bl SYM(out_i64)
    SHOWN jn_issue, x19, I_ID
    SHOWN jn_author, x21, C_AUTHOR
    SHOWN jn_text, x21, C_TEXT
    SHOWN jn_created, x21, C_CREATED_AT
    add x21, x21, #COMMENT_SIZE
    ADDR x0, jn_next_id
    subs w20, w20, #1
    b.ne 1b
    ADDR x0, jn_close_list
    bl sh_name
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_foremost(const ROLL_ITEM *counts, uint64_t n, STR *out, const POLICY *): the status that is furthest on, without those that are over (S4.6)
.p2align 2
sh_foremost:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x23, x3
    mov x22, #-1                    // the stage of the one so far
    ADDR x9, str_closed
    mov x10, #6
    stp x9, x10, [x21]
1:  cbz x20, 3f
    ldp x0, x1, [x19, #RI_STATUS]
    bl sh_is_terminal
    cbnz x0, 2f
    mov x0, x23
    add x1, x19, #RI_STATUS
    bl SYM(policy_status_stage)
    cmp x0, x22                     // of one stage the greater word, and they come in order
    b.lt 2f
    mov x22, x0
    ldr q0, [x19, #RI_STATUS]
    str q0, [x21]
2:  add x19, x19, #RI_SIZE
    sub x20, x20, #1
    b 1b
3:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sh_json_rollup(const ROLL_ITEM *counts, uint64_t n, const POLICY *)
.p2align 2
sh_json_rollup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x1, 2f
    mov x19, x0
    mov x20, x1
    mov x3, x2
    add x2, sp, #32
    bl sh_foremost
    SHOWN jn_rollup, sp, 32
    ADDR x0, jn_descendants
1:  bl sh_name
    ldp x0, x1, [x19, #RI_STATUS]
    bl SYM(out_quoted)
    ADDR x0, jn_colon
    bl sh_name
    ldr x0, [x19, #RI_COUNT]
    bl SYM(out_u64)
    add x19, x19, #RI_SIZE
    ADDR x0, jn_comma
    subs x20, x20, #1
    b.ne 1b
    ADDR x0, jn_two_ends
    bl sh_name
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- The checklist in `acceptance_criteria` (specs/Tasks.antt)

// sh_trim(x0 = p, x1 = end) -> x0, x1 without the white characters at both ends
.p2align 2
sh_trim:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x1
    bl SYM(skip_white)
    mov x19, x0
1:  cmp x20, x19
    b.ls 3f
    sub x21, x20, #1                // where the last character begins
2:  cmp x21, x19
    b.ls 21f
    ldrb w9, [x21]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.ne 21f
    sub x21, x21, #1
    b 2b
21: mov x0, x21
    mov x1, x20
    bl SYM(white)
    add x0, x21, x0
    cmp x0, x20
    b.ne 3f
    mov x20, x21
    b 1b
3:  mov x0, x19
    mov x1, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

#define TK_TEXT 0            // STR
#define TK_DONE 16
#define TK_SIZE 32

// sh_tasks(const uint8_t *p, uint64_t n, TASK **out, uint64_t *count)
.p2align 2
sh_tasks:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str x3, [sp, #96]
    mov x19, x0
    add x20, x0, x1                 // the end
    str xzr, [x3]
    // Room for a task per bracket
    mov x9, #0
    mov x10, x19
1:  cmp x10, x20
    b.hs 2f
    ldrb w11, [x10], #1
    cmp w11, #'['
    cinc x9, x9, eq
    b 1b
2:  cbz x9, 90f
    lsl x0, x9, #5
    mov x21, x2
    bl SYM(arena_alloc)
    str x0, [x21]
    mov x21, x0                     // the next task
    mov w22, #0                     // the mark of the block that is open
    mov x23, #0                     // and how many of them began it: 0 is none
10: cmp x19, x20
    b.hs 90f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x24, x19                    // the line
    add x25, x19, x0                // its end
    add x19, x25, #1
11: cmp x25, x24                    // without the CRs at its end
    b.ls 12f
    ldrb w9, [x25, #-1]
    cmp w9, #13
    b.ne 12f
    sub x25, x25, #1
    b 11b
12: mov x0, x24
    mov x1, x25
    bl SYM(skip_white)
    mov x24, x0
    cmp x24, x25
    b.hs 10b
    ldrb w9, [x24]
    cbz x23, 20f
    // In a block: does this line close it?
    mov x10, x24
13: cmp x10, x25
    b.hs 14f
    ldrb w11, [x10]
    cmp w11, w22
    b.ne 14f
    add x10, x10, #1
    b 13b
14: sub x11, x10, x24
    cmp x11, x23
    b.lo 10b
15: cmp x10, x25
    b.hs 16f
    ldrb w11, [x10], #1
    cmp w11, #' '
    b.eq 15b
    cmp w11, #9
    b.eq 15b
    b 10b
16: mov x23, #0
    b 10b
20: cmp w9, #'`'                    // does it open one?
    b.eq 21f
    cmp w9, #'~'
    b.ne 30f
21: mov x10, x24
22: cmp x10, x25
    b.hs 23f
    ldrb w11, [x10]
    cmp w11, w9
    b.ne 23f
    add x10, x10, #1
    b 22b
23: sub x11, x10, x24
    cmp x11, #3
    b.lo 10b                        // a line that begins like that is no task either
    cmp w9, #'`'
    b.ne 25f
24: cmp x10, x25
    b.hs 25f
    ldrb w12, [x10], #1
    cmp w12, #'`'
    b.eq 10b
    b 24b
25: mov w22, w9
    mov x23, x11
    b 10b
30: cmp w9, #'-'
    b.eq 31f
    cmp w9, #'*'
    b.eq 31f
    cmp w9, #'+'
    b.ne 10b
31: add x0, x24, #1
    mov x1, x25
    bl SYM(skip_white)
    cmp x0, x25
    b.hs 10b
    ldrb w9, [x0], #1
    cmp w9, #'['
    b.ne 10b
    cmp x0, x25
    b.hs 10b
    mov x26, x0
    mov x27, #1                     // done
    ldrb w9, [x0]
    orr w9, w9, #0x20
    cmp w9, #'x'
    mov x0, #1
    b.eq 32f
    mov x27, #0
    mov x0, x26
    mov x1, x25
    bl SYM(white)
    cbz x0, 10b
32: add x26, x26, x0
    cmp x26, x25
    b.hs 10b
    ldrb w9, [x26], #1
    cmp w9, #']'
    b.ne 10b
    mov x0, x26
    mov x1, x25
    bl sh_trim
    sub x1, x1, x0
    stp x0, x1, [x21, #TK_TEXT]
    str x27, [x21, #TK_DONE]
    add x21, x21, #TK_SIZE
    ldr x9, [sp, #96]
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    b 10b
90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sh_json_tasks(const TASK *tasks, uint64_t n)
.p2align 2
sh_json_tasks:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x1, 2f
    mov x19, x0
    mov x20, x1
    mov x21, #1
    ADDR x0, jn_tasks
1:  bl sh_name
    mov x0, x21
    bl SYM(out_u64)
    SHOWN jn_text, x19, TK_TEXT
    ldr x9, [x19, #TK_DONE]
    ADDR x0, jn_checked
    ADDR x10, jn_unchecked
    cmp x9, #0
    csel x0, x0, x10, ne
    bl sh_name
    add x19, x19, #TK_SIZE
    add x21, x21, #1
    ADDR x0, jn_next_task
    cmp x21, x20
    b.ls 1b
    ADDR x0, jn_close_tasks
    bl sh_name
2:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---- The command

// What `show` keeps, zeroed in the arena
#define IDR_ID       0       // ID_RES, as ids.S has it
#define IDR_NMATCHES 32
#define IDR_SIZE     48
#define SW_SETUP 0           // SETUP (128)
#define SW_LINE 128          // LINE (32)
#define SW_ALL 160           // SET (64), only for a part of an id
#define SW_HAS_ALL 224       // u64 (8 bytes: 224..231)
#define SW_IS_JSON 232       // u32
#define SW_IS_QUIET 236      // u32
#define SW_ERR 240           // STR
#define SW_MATCHES 256       // STR **, and how many
#define SW_OUT 272           // TIES
#define SW_IN 304            // TIES
#define SW_DEPENDENTS 336    // DEP *, and how many
#define SW_COUNTS 352        // ROLL_ITEM *, and how many
#define SW_TASKS 368         // TASK *, and how many
#define SW_TEXT 384          // STR
#define SW_WIDTH 400         // u64: how wide text is, 0 for any
#define SW_USER 408          // STR
#define SW_COLORED 424       // u32: 0 plain text, 1 with crossterm's colors, 2 a panel
#define SW_INHERIT 428       // u32: 1 if BR_INHERITED_CONTEXT enabled
#define SW_SEEN_INH 432      // STR* (8), u64 count (8)
#define SW_POLICY 448         // POLICY *: how it ranks the statuses. 0 without one
#define SW_SIZE 464

// INH_BLK (64 bytes): one inherited context block
#define IBK_ID      0        // STR (16)
#define IBK_ROLE    16       // STR (16)
#define IBK_TITLE   32       // STR (16)
#define IBK_CONTENT 48       // STR (16)
#define IBK_SIZE    64

// sh_jsonl_ids(const uint8_t *file_p, uint64_t file_n, SET *out): the ids of all lines of issues.jsonl, those of wisps, too, and nothing else of them. *out is of zeros before
.p2align 2
sh_jsonl_ids:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // out
    mov x23, x19
    mov x24, #1                     // at most so many
01: cmp x23, x20
    b.hs 02f
    ldrb w9, [x23], #1
    cmp w9, #10
    b.ne 01b
    add x24, x24, #1
    b 01b
02: mov x9, #ISSUE_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    str x0, [x21, #S_ISSUES]
1:  cmp x19, x20
    b.hs 80f
    // Find line end
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x23, x19                    // line_p
    add x24, x19, x0                // line_end
    add x19, x24, #1
    // Skip whitespace to '{'
2:  cmp x23, x24
    b.hs 1b
    ldrb w9, [x23]
    cmp w9, #' '
    b.eq 21f
    cmp w9, #9
    b.eq 21f
    cmp w9, #13
    b.ne 3f
21: add x23, x23, #1
    b 2b
3:  cmp w9, #'{'
    b.ne 1b
    add x23, x23, #1
    mov x25, #0                     // nesting depth inside top-level object
4:  // Scan top-level members of JSON object for key "id"
    cmp x23, x24
    b.hs 1b
    ldrb w9, [x23]
    cmp w9, #'{'
    b.eq 41f
    cmp w9, #'['
    b.eq 41f
    cmp w9, #'}'
    b.eq 42f
    cmp w9, #']'
    b.eq 42f
    cmp w9, #'"'
    b.eq 5f
    add x23, x23, #1
    b 4b
41: add x25, x25, #1
    add x23, x23, #1
    b 4b
42: cbz x25, 1b                     // closed top-level object
    sub x25, x25, #1
    add x23, x23, #1
    b 4b
5:  // Found '"' at x23: find closing '"' handling backslash escapes
    add x26, x23, #1                // str_start
    add x23, x23, #1
51: cmp x23, x24
    b.hs 1b
    ldrb w9, [x23], #1
    cmp w9, #'\\'
    b.ne 52f
    cmp x23, x24
    b.hs 1b
    add x23, x23, #1
    b 51b
52: cmp w9, #'"'
    b.ne 51b
    sub x10, x23, x26
    sub x10, x10, #1                // str_len
    // Only check if depth == 0 and key == "id" followed by ':'
    cbnz x25, 4b
    cmp x10, #2
    b.ne 4b
    ldrb w9, [x26]
    cmp w9, #'i'
    b.ne 4b
    ldrb w9, [x26, #1]
    cmp w9, #'d'
    b.ne 4b
    // Skip whitespace after key
53: cmp x23, x24
    b.hs 1b
    ldrb w9, [x23]
    cmp w9, #' '
    b.eq 54f
    cmp w9, #9
    b.eq 54f
    cmp w9, #13
    b.ne 55f
54: add x23, x23, #1
    b 53b
55: cmp w9, #':'
    b.ne 4b
    add x23, x23, #1
    // Skip whitespace before value
56: cmp x23, x24
    b.hs 1b
    ldrb w9, [x23]
    cmp w9, #' '
    b.eq 57f
    cmp w9, #9
    b.eq 57f
    cmp w9, #13
    b.ne 58f
57: add x23, x23, #1
    b 56b
58: cmp w9, #'"'
    b.ne 4b
    // Extract value string [val_start .. val_end)
    add x26, x23, #1
    add x23, x23, #1
    mov x11, #0                     // has_backslash
59: cmp x23, x24
    b.hs 1b
    ldrb w9, [x23], #1
    cmp w9, #'\\'
    b.ne 60f
    mov x11, #1
    cmp x23, x24
    b.hs 1b
    add x23, x23, #1
    b 59b
60: cmp w9, #'"'
    b.ne 59b
    sub x10, x23, x26
    sub x10, x10, #1                // val_len
    cbz x11, 61f
    mov x0, x26
    mov x1, x10
    add x2, sp, #80
    bl SYM(json_unescape)
    cbnz x0, 1b
    ldp x26, x10, [sp, #80]
61: ldr x9, [x21, #S_COUNT]
    ldr x11, [x21, #S_ISSUES]
    mov x12, #ISSUE_SIZE
    madd x11, x9, x12, x11
    stp x26, x10, [x11, #I_ID]
    add x9, x9, #1
    str x9, [x21, #S_COUNT]
    b 1b
80: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// sh_append(x0 = to, x1 = text, x2 = n) -> x0 behind it
sh_append:
    cbz x2, 2f
1:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// sh_check_jsonl_divergence(SW *sw, const char *word): the database has no such issue. If issues.jsonl has one, or several that `word` is a part of, it emits SYNC_CONFLICT and returns 6, or
// NOT_MINE. Else 0
.p2align 2
sh_check_jsonl_divergence:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = STR of the file
    mov x19, x0                     // sw
    mov x20, x1                     // word
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 80f
    ldr w9, [x19, #(SW_SETUP + SU_HAS_JSONL)]
    cbz w9, 80f
    ldr x9, [x19, #(SW_SETUP + SU_BAD_PREFIX)]
    cbnz x9, 80f
    // Ensure SW_ALL is loaded
    ldr x9, [x19, #SW_HAS_ALL]
    cbnz x9, 1f
    add x0, x19, #SW_SETUP
    add x1, x19, #SW_ALL
    bl SYM(issue_all)
    cbnz x0, 80f
    mov x9, #1
    str x9, [x19, #SW_HAS_ALL]
1:  ldr x0, [x19, #(SW_SETUP + SU_JSONL)]
    add x1, sp, #80                 // STR disk_file
    bl SYM(file_map)
    cbnz x0, 80f
    ldr x9, [sp, #88]
    cbz x9, 80f
    ADDR x9, SYM(g_unsaved)          // was the file looked at before? Then there is nothing wrong with it
    ldr x9, [x9]
    cbnz x9, 17f
    bl SYM(setup_no_auto_import)
    cbnz x0, 17f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 18f
17: add x0, x19, #SW_SETUP
    add x1, sp, #80
    bl SYM(jsonl_ids_refused)
    cbnz x0, 99f
18: mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x25, x0
    ldp x0, x1, [sp, #80]
    mov x2, x25
    bl sh_jsonl_ids
    mov x0, #IDR_SIZE
    bl SYM(arena_alloc)
    mov x26, x0
    mov x0, x20
    bl sh_c_len
    mov x24, x0
    mov x0, x25
    add x1, x19, #(SW_SETUP + SU_PREFIX)
    mov x2, x20
    mov x3, x24
    mov x4, x26
    bl SYM(id_resolve)
    cbz x0, 2f
    cmp x0, #2
    b.eq 5f
    tbz x0, #63, 80f
    b 99f
2:  ldp x23, x24, [x26, #IDR_ID]
    // Is it addressable via SQLite table_seek (issue_brief == 0)?
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x3, x0
    add x0, x19, #SW_SETUP
    mov x1, x23
    mov x2, x24
    bl SYM(issue_brief)
    cbz x0, 80f                     // addressable in SQLite -> no divergence
    cmn x0, #1
    b.eq 80f                        // corruption -> leave to error path
    add x0, x24, #512
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x1, msg_div1
    mov x2, #msg_div1_len
    bl sh_append
    mov x1, x23
    mov x2, x24
    bl sh_append
    ADDR x1, msg_div2
    mov x2, #msg_div2_len
    bl sh_append
    b 7f
5:  mov x9, #0                      // `br` writes the word as Rust's {:?} does
51: cmp x9, x24
    b.hs 52f
    ldrb w10, [x20, x9]
    add x9, x9, #1
    cmp w10, #' '
    b.lo 98f
    cmp w10, #'~'
    b.hi 98f
    cmp w10, #'"'
    b.eq 98f
    cmp w10, #'\\'
    b.eq 98f
    b 51b
52: add x0, x24, #512
    bl SYM(arena_alloc)
    mov x25, x0
    ADDR x1, msg_div3
    mov x2, #msg_div3_len
    bl sh_append
    mov x1, x20
    mov x2, x24
    bl sh_append
    ADDR x1, msg_div4
    mov x2, #msg_div4_len
    bl sh_append
    ldr x9, [x26, #IDR_NMATCHES]
    mov x10, #10
    mov x11, #1                     // its first digit's worth
53: mul x12, x11, x10
    cmp x12, x9
    b.hi 54f
    mov x11, x12
    b 53b
54: udiv x12, x9, x11
    msub x9, x12, x11, x9
    add w12, w12, #'0'
    strb w12, [x0], #1
    udiv x11, x11, x10
    cbnz x11, 54b
    ADDR x1, msg_div5
    mov x2, #msg_div5_len
    bl sh_append
7:  sub x1, x0, x25
    mov x0, x25
    bl SYM(error_sync_conflict)
    b 99f
98: mov x0, #NOT_MINE
    b 99f
80: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sh_emit_resolve_err(int64_t rc, SW *sw): emits ISSUE_NOT_FOUND / AMBIGUOUS_ID / INVALID_ID via errors.S, or NOT_MINE.
.p2align 2
sh_emit_resolve_err:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // rc
    mov x20, x1                     // sw
    tbnz x19, #63, 9f
    add x0, x20, #SW_SETUP
    bl SYM(config_refused)
    cbnz x0, 10f
    cmp x19, #1
    b.eq 1f
    cmp x19, #2
    b.eq 2f
    cmp x19, #3
    b.ne 9f
    ADDR x0, str_empty_s
    mov x1, #0
    bl SYM(error_invalid_id)
    b 10f
1:  ldp x0, x1, [x20, #SW_ERR]
    mov x2, #0
    mov x3, #0
    bl SYM(error_not_found)
    b 10f
2:  ldp x21, x22, [x20, #SW_MATCHES] // STR **matches, count
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x2, x0                      // contiguous STR[count]
    mov x9, #0
3:  cmp x9, x22
    b.hs 4f
    ldr x10, [x21, x9, lsl #3]
    ldp x11, x12, [x10]
    add x13, x2, x9, lsl #4
    stp x11, x12, [x13]
    add x9, x9, #1
    b 3b
4:  ldp x0, x1, [x20, #SW_ERR]
    mov x3, x22
    bl SYM(error_ambiguous)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sh_gather(SW *, const ISSUE *): everything that stands behind the fields of the issue. 0 or NOT_MINE
.p2align 2
sh_gather:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x19, #SW_SETUP
    ldr x1, [x20, #I_DEPS]
    ldr w2, [x20, #I_NDEPS]
    mov x3, #1
    add x4, x19, #SW_OUT
    bl sh_ties
    cbnz x0, 9f
    add x0, x19, #SW_SETUP
    ldp x1, x2, [x20, #I_ID]
    add x3, x19, #SW_DEPENDENTS
    add x4, x19, #(SW_DEPENDENTS + 8)
    bl SYM(issue_dependents)
    cbnz x0, 9f
    add x0, x19, #SW_SETUP
    ldp x1, x2, [x19, #SW_DEPENDENTS]
    mov x3, #0
    add x4, x19, #SW_IN
    bl sh_ties
    cbnz x0, 9f
    add x0, x19, #SW_SETUP
    mov x1, x20
    ldp x2, x3, [x19, #SW_DEPENDENTS]
    add x4, x19, #SW_COUNTS
    add x5, x19, #(SW_COUNTS + 8)
    bl sh_rollup_collect
    cbnz x0, 9f
    ldr x9, [x19, #(SW_COUNTS + 8)]
    cbz x9, 7f                      // without a rollup policy.yaml isn't asked
    ldr x9, [x19, #SW_POLICY]
    cbnz x9, 7f
    add x0, x19, #SW_SETUP
    add x1, x19, #SW_POLICY
    bl SYM(policy_load_quiet)
    cbnz x0, 9f
7:
    stp xzr, xzr, [x19, #SW_TASKS]
    mov x0, x20
    mov x1, #I_ACCEPTANCE
    add x2, x19, #SW_TEXT
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [x19, #SW_TEXT]
    cbz x1, 8f
    add x2, x19, #SW_TASKS
    add x3, x19, #(SW_TASKS + 8)
    bl sh_tasks
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- As text (specs/SaidShow.antt, S21.1, S21.2)

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// sh_named(const ISSUE *, uint64_t offset, const char *name, uint64_t n): the name, the text without control characters, and a new line,
// if there is a text. 0 or NOT_MINE
.p2align 2
sh_named:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    mov x20, x3
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldr x9, [sp, #40]
    cbz x9, 9f                      // x0 is 0
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #32]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_section(SW *, const ISSUE *, uint64_t offset, const char *heading, uint64_t n): 0 or NOT_MINE
.p2align 2
sh_section:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x3
    mov x21, x4
    mov x0, x1
    mov x1, x2
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    ldr x9, [sp, #56]
    cbz x9, 9f
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #48]
    mov x2, x19
    bl sh_body
    cbnz x0, 9f
    SAY lit_nl
    mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sh_body(const uint8_t *p, uint64_t n, const SW *): cleaned, and wrapped. 0 or NOT_MINE
.p2align 2
sh_body:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x2, sp, #32
    bl sh_clean_to_buf
    ldp x0, x1, [sp, #32]
    ldr x2, [x19, #SW_WIDTH]
    bl SYM(out_wrapped)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_text_ties(const TIES *, const char *heading, uint64_t n, const char *arrow): nothing if there are none
.p2align 2
sh_text_ties:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x3
    ldp x19, x20, [x0, #TS_ITEMS]
    cbz x20, 2f
    mov x0, x1
    mov x1, x2
    bl SYM(out_bytes)
1:  ldr x21, [x19], #8
    mov x0, x22
    mov x1, #lit_arr_out_len
    bl SYM(out_bytes)
    ldp x0, x1, [x21, #TI_ID]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_sp_lparen
    ldp x0, x1, [x21, #TI_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_paren_dash
    ldp x0, x1, [x21, #TI_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl
    subs x20, x20, #1
    b.ne 1b
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_text_comments(const SW *, const ISSUE *): 0 or NOT_MINE
.p2align 2
sh_text_comments:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr w20, [x1, #I_NCOMMENTS]
    cbz w20, 8f
    ldr x21, [x1, #I_COMMENTS]
    SAY lit_sec_cmts
1:  SAY lit_cmt_open
    ldr x0, [x21, #C_CREATED_AT]    // 2026-01-02T03:04:05Z and more
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_sp
    ldr x0, [x21, #C_CREATED_AT]
    add x0, x0, #11
    mov x1, #5
    bl SYM(out_bytes)
    SAY lit_utc
    SAY lit_cmt_mid
    ldp x0, x1, [x21, #C_AUTHOR]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_cmt_sep
    ldp x0, x1, [x21, #C_TEXT]
    mov x2, x19
    bl sh_body
    cbnz x0, 9f
    SAY lit_nl
    add x21, x21, #COMMENT_SIZE
    subs w20, w20, #1
    b.ne 1b
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_text_later(const ISSUE *): Due, and Deferred until, with how long that is from now. 0 or NOT_MINE
.p2align 2
sh_text_later:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #(I_DUE_AT + 8)]
    cbz x9, 1f
    SAY lit_due
    ldr x0, [x19, #I_DUE_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_nl
1:  ldp x9, x10, [x19, #I_DEFER_UNTIL]
    cbz x10, 8f
    cmp x10, #20
    b.lo 9f
    // Parse optional fractional seconds after index 19 (up to 9 digits) into x22 (defer_ns)
    mov x22, #0                     // defer_ns
    ldrb w11, [x9, #19]
    cmp w11, #'.'
    b.ne 15f
    mov x12, #20
    mov x13, #0                     // digit count
    mov x14, #10
11: cmp x12, x10
    b.hs 9f
    ldrb w11, [x9, x12]
    sub w15, w11, #'0'
    cmp w15, #9
    b.hi 12f
    cmp x13, #9
    b.hs 9f                         // >9 fractional digits -> NOT_MINE
    madd x22, x22, x14, x15
    add x13, x13, #1
    add x12, x12, #1
    b 11b
12: cbz x13, 9f
    cmp w11, #'Z'
    b.eq 13f
    cmp w11, #'+'
    b.eq 13f
    cmp w11, #'-'
    b.ne 9f
13: cmp x13, #9
    b.hs 15f
    mul x22, x22, x14
    add x13, x13, #1
    b 13b
15: SAY lit_defer
    ldr x0, [x19, #I_DEFER_UNTIL]
    mov x1, #10
    bl SYM(out_bytes)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    tbnz x10, #63, 9f
    ldp x0, x1, [x19, #I_DEFER_UNTIL]
    sub sp, sp, #16
    mov x2, sp
    bl SYM(date_read_loose)
    ldp x20, x12, [sp], #16
    cbnz x0, 9f
    NUMBER w9, 1000000000
    cmp w12, w9
    b.hs 9f                         // a leap second
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    subs x20, x20, x10
    b.lt 7f                         // defer_sec < now_sec
    b.gt 16f
    cmp x22, x11                    // defer_sec == now_sec: check defer_ns > now_ns
    b.ls 7f
16: // Compute (diff_sec, diff_ns) = (defer_sec, defer_ns) - (now_sec, now_ns)
    cmp x22, x11
    b.hs 17f
    sub x20, x20, #1
    mov x12, #0xca00                // 1_000_000_000 = 0x3b9aca00
    movk x12, #0x3b9a, lsl #16
    add x22, x22, x12
17: sub x22, x22, x11               // diff_ns (0..999_999_999)
    mov x9, #0x5180
    movk x9, #0x1, lsl #16          // 86400
    udiv x21, x20, x9               // days
    msub x20, x21, x9, x20
    orr x20, x20, x22               // any remainder sec or ns?
    SAY lit_gate_in
    cbz x21, 4f
    cbz x20, 3f
    SAY lit_over
3:  cmp x21, #1
    b.eq 5f
    mov x0, x21
    bl SYM(out_u64)
    SAY lit_days
    b 6f
4:  SAY lit_under_day
    b 6f
5:  SAY lit_one_day
6:  SAY lit_rparen
7:  SAY lit_nl
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_out_upper(STR *text): a status in capitals: control characters become escapes first, and those get capitals, too. Changes *text
.p2align 2
sh_out_upper:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(text_clean)
    mov x0, x19
    mov x1, x19
    bl SYM(text_upper)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_text_head(SW *, const ISSUE *): the lines up to the texts. 0 or NOT_MINE
.p2align 2
sh_text_head:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x20, #I_STATUS]
    ldr w2, [x19, #SW_COLORED]
    bl sh_out_icon_col
    SAY lit_sp
    ldp x0, x1, [x20, #I_ID]
    bl SYM(out_bytes)
    SAY lit_dot_sep
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_hdr_brack
    ldr w0, [x20, #I_PRIORITY]
    ldr w1, [x19, #SW_COLORED]
    bl sh_out_prio_col
    SAY lit_dot_sep
    mov x0, x20
    mov x1, #I_STATUS
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    add x0, sp, #48
    bl sh_out_upper
    SAY lit_rbrack_n
    // Owner and type
    SAY lit_owner
    mov x0, x20
    mov x1, #I_OWNER
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbnz x1, 2f
    ldp x0, x1, [x19, #SW_USER]
2:  mov x2, #0
    bl SYM(out_clean)
    SAY lit_type_sep
    ldp x0, x1, [x20, #I_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl
    // Days
    SAY lit_created
    ldr x0, [x20, #I_CREATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_updated_sep
    ldr x0, [x20, #I_UPDATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_nl
    mov x0, x20
    mov x1, #I_ASSIGNEE
    ADDR x2, lit_assignee
    mov x3, #lit_assignee_len
    bl sh_named
    cbnz x0, 9f
    ldr w22, [x20, #I_NLABELS]
    cbz w22, 4f
    ldr x21, [x20, #I_LABELS]
    SAY lit_labels
3:  ldp x0, x1, [x21], #16
    mov x2, #0
    bl SYM(out_clean)
    subs w22, w22, #1
    b.eq 31f
    SAY lit_comma_sp
    b 3b
31: SAY lit_nl
4:  mov x0, x20
    mov x1, #I_EXTERNAL_REF
    ADDR x2, lit_ref
    mov x3, #lit_ref_len
    bl sh_named
    cbnz x0, 9f
    mov x0, x20
    bl sh_text_later
    cbnz x0, 9f
    // Estimate (only positive minutes > 0)
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 6f
    ldr x9, [x20, #I_MINUTES]
    tbnz x9, #63, 6f
    cbz x9, 6f
    mov x10, #60
    udiv x21, x9, x10
    msub x22, x21, x10, x9
    SAY lit_estimate
    cbz x21, 51f
    mov x0, x21
    bl SYM(out_u64)
    SAY lit_h
    cbz x22, 52f
    SAY lit_sp
51: mov x0, x22
    bl SYM(out_u64)
    SAY lit_m
52: SAY lit_nl
6:  ldr w9, [x20, #I_BITS]
    tbnz w9, #6, .Lsh_odd           // IB_ODD: such a row says itself whether it has the date
    tbz w9, #4, 7f                  // !IB_TERMINAL
    b .Lsh_is_closed
.Lsh_odd:
    ldr x9, [x20, #(I_CLOSED_AT + 8)]
    cbz x9, 7f
.Lsh_is_closed:
    SAY lit_closed_lbl
    ldp x0, x9, [x20, #I_CLOSED_AT]
    ldr x10, [x20, #I_UPDATED_AT]
    cmp x9, #0
    csel x0, x0, x10, ne
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_sp_lparen
    mov x0, x20
    mov x1, #I_CLOSE_REASON
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbnz x1, 61f
    ADDR x0, lit_closed_word
    mov x1, #lit_closed_word_len
61: mov x2, #0
    bl SYM(out_clean)
    SAY lit_rparen_nl
7:  ldp x21, x22, [x19, #SW_COUNTS]
    cbz x22, 8f
    mov x0, x21
    mov x1, x22
    add x2, sp, #48
    ldr x3, [x19, #SW_POLICY]
    bl sh_foremost
    SAY lit_rollup
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    SAY lit_sp_lparen
71: ldr x0, [x21, #RI_COUNT]
    bl SYM(out_u64)
    SAY lit_sp
    ldp x0, x1, [x21, #RI_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    add x21, x21, #RI_SIZE
    subs x22, x22, #1
    b.eq 72f
    SAY lit_comma_sp
    b 71b
72: SAY lit_rparen_nl
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

.macro SECTION offset, heading
    mov x0, x19
    mov x1, x20
    mov x2, #\offset
    ADDR x3, \heading
    mov x4, #\heading\()_len
    bl sh_section
    cbnz x0, 9f
.endm

// sh_text_one(SW *, const ISSUE *): 0 or NOT_MINE
.p2align 2
sh_text_one:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl sh_text_head
    cbnz x0, 9f
    SECTION I_DESCRIPTION, lit_nl
    SECTION I_DESIGN, lit_sec_design
    SECTION I_PREREQUISITES, lit_sec_prereq
    SECTION I_ACCEPTANCE, lit_sec_ac
    SECTION I_NOTES, lit_sec_notes
    add x0, x19, #SW_OUT
    ADDR x1, lit_sec_deps
    mov x2, #lit_sec_deps_len
    ADDR x3, lit_arr_out
    bl sh_text_ties
    add x0, x19, #SW_IN
    ADDR x1, lit_sec_depts
    mov x2, #lit_sec_depts_len
    ADDR x3, lit_arr_in
    bl sh_text_ties
    mov x0, x19
    mov x1, x20
    bl sh_text_comments
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_out_icon_col(x0 = status.p, x1 = status.n, w2 = colored): plain or crossterm-colored status icon
.p2align 2
sh_out_icon_col:
    cbz w2, SYM(out_status_icon)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, str_open
    bl sh_str_eq_c
    cbz x0, 1f
    SAY ct_ico_open
    b 9f
1:  mov x0, x19
    mov x1, x20
    ADDR x2, str_in_prog
    bl sh_str_eq_c
    cbz x0, 2f
    SAY ct_ico_inprog
    b 9f
2:  mov x0, x19
    mov x1, x20
    ADDR x2, str_blocked
    bl sh_str_eq_c
    cbz x0, 3f
    SAY ct_ico_blocked
    b 9f
3:  mov x0, x19
    mov x1, x20
    ADDR x2, str_deferred
    bl sh_str_eq_c
    cbnz x0, 35f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_draft
    bl sh_str_eq_c
    cbz x0, 4f
35: SAY ct_ico_deferred
    b 9f
4:  mov x0, x19
    mov x1, x20
    ADDR x2, str_closed
    bl sh_str_eq_c
    cbz x0, 5f
    SAY ct_ico_closed
    b 9f
5:  mov x0, x19
    mov x1, x20
    ADDR x2, str_tombstone
    bl sh_str_eq_c
    cbz x0, 6f
    SAY ct_ico_tomb
    b 9f
6:  mov x0, x19
    mov x1, x20
    ADDR x2, str_pinned
    bl sh_str_eq_c
    cbz x0, 7f
    SAY ct_ico_pinned
    b 9f
7:  SAY ico_other
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_out_prio_col(x0 = prio, w1 = colored): "P<n>" plain or crossterm-colored (panels.rt::priority_ct_bytes)
.p2align 2
sh_out_prio_col:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    cbz w1, 5f
    cmp x19, #0
    b.ne 1f
    SAY ct_p0
    b 9f
1:  cmp x19, #1
    b.ne 2f
    SAY ct_p1
    b 9f
2:  cmp x19, #2
    b.ne 3f
    SAY ct_p2
    b 9f
3:  cmp x19, #3
    b.ne 4f
    SAY ct_p3
    b 9f
4:  cmp x19, #4
    b.ne 5f
    SAY ct_p4
    b 9f
5:  SAY lit_p_char
    mov x0, x19
    bl SYM(out_u64)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_text_setup(SW *, uint64_t no_wrap): checks plain/colored-plain eligibility, width, and fallback owner. 0 or NOT_MINE
.p2align 2
sh_text_setup:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x21, x1                     // no_wrap
    bl SYM(view_mode)
    tbnz x0, #63, 9f
    cmp x0, #3
    b.lo 5f
    bl SYM(view_colored)
    b 6f
5:  cbz x0, 6f
    mov x0, #2
6:  str w0, [x19, #SW_COLORED]      // 0 plain text, 1 with crossterm's colors, 2 a panel
    cbnz x21, 1f
    bl sh_parse_columns
    str x0, [x19, #SW_WIDTH]
    b 2f
1:  str xzr, [x19, #SW_WIDTH]
2:  ADDR x0, env_user
    bl sh_env_find
    cbz x0, 3f
    mov x20, x0
    bl sh_c_len
    stp x20, x0, [x19, #SW_USER]
    b 4f
3:  ADDR x9, lit_unknown
    mov x10, #lit_unknown_len
    stp x9, x10, [x19, #SW_USER]
4:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_parse_opts(SW *): checks --wrap/--no-wrap/--stats (--format already settled by line_read into F_JSON/F_TOON),
// and sets SW_IS_JSON, SW_IS_QUIET, and text setup from CTX_FLAGS alone.
// Returns 0 on success, NOT_MINE on conflicts/colored-TTY.
.p2align 2
sh_parse_opts:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr w20, [x19, #(SW_LINE + L_NOPTIONS)]
    ldr x21, [x19, #(SW_LINE + L_OPTIONS)]
    mov w22, #0                     // seen bitmask: bit0=fmt, bit1=wrap, bit2=no_wrap, bit3=stats
1:  cbz w20, 10f
    ldp x9, x10, [x21], #16
    sub w20, w20, #1
    cmp x9, #SH_OPT_FORMAT
    b.eq 2f
    cmp x9, #SH_OPT_WRAP
    b.eq 5f
    cmp x9, #SH_OPT_NO_WRAP
    b.eq 6f
    cmp x9, #SH_OPT_STATS
    b.eq 7f
    b 9f
2:  tbnz w22, #0, 9f                // duplicate --format
    orr w22, w22, #1
    b 1b                            // value & mode already settled by line_read/format_flags
5:  tbnz w22, #1, 9f                // duplicate --wrap
    orr w22, w22, #2
    b 1b
6:  tbnz w22, #2, 9f                // duplicate --no-wrap
    orr w22, w22, #4
    b 1b
7:  tbnz w22, #3, 9f                // duplicate --stats
    orr w22, w22, #8
    b 1b

10: // --wrap and --no-wrap together is a clap conflict (exit 2)
    and w9, w22, #6
    cmp w9, #6
    b.eq 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 20f
    // Text or Quiet mode
    str wzr, [x19, #SW_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #SW_IS_QUIET]
    cbnz w10, 30f
    mov x0, x19
    ubfx x1, x22, #2, #1            // no_wrap bit
    bl sh_text_setup
    b 99f
20: mov w10, #1
    str w10, [x19, #SW_IS_JSON]
    str wzr, [x19, #SW_IS_QUIET]
30: mov x0, #0
    b 99f
9:  mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_json_one(SW *, const ISSUE *): 0 or NOT_MINE
.p2align 2
sh_json_one:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x20
    bl SYM(out_fields)
    cbnz x0, 9f
    ADDR x0, jn_dependencies
    add x1, x19, #SW_OUT
    bl sh_json_ties
    ADDR x0, jn_dependents
    add x1, x19, #SW_IN
    bl sh_json_ties
    mov x0, x20
    ADDR x1, jn_comments
    bl sh_json_comments
    ldr x9, [x19, #(SW_OUT + TS_PARENT + 8)]
    cbz x9, 1f
    SHOWN jn_parent, x19, (SW_OUT + TS_PARENT)
1:  ldp x0, x1, [x19, #SW_COUNTS]
    ldr x2, [x19, #SW_POLICY]
    bl sh_json_rollup
    ldp x0, x1, [x19, #SW_TASKS]
    bl sh_json_tasks
    ldr w9, [x19, #SW_INHERIT]
    cbz w9, 2f
    mov x0, x19
    mov x1, x20
    add x2, sp, #32                 // INH_BLK[2] (128 bytes)
    bl sh_collect_inh_db
    tbnz x0, #63, 9f
    mov x1, x0
    add x0, sp, #32
    bl sh_emit_inh_json
2:  ADDR x0, jn_end
    bl sh_name
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// sh_has_leftovers(x0 = SETUP *): 1 if DB leftovers exist alongside missing beads.db (matches store.S)
.p2align 2
sh_has_leftovers:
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
2:  ADDR x22, sh_leftovers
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

// sh_has_temp(): 1 if writable temp dir exists for --no-db (matches store.S)
.p2align 2
sh_has_temp:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, sh_tmpdir
    bl SYM(env_find)
#ifndef OS_MAC
    cbnz x0, 1f
    ADDR x0, sh_tmp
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

// sh_no_file_err(x0 = SETUP *su): the status behind br's words if --no-db leaves only a file that isn't there; NOT_MINE if it isn't that
.p2align 2
sh_no_file_err:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    ldr w9, [x0, #SU_HAS_JSONL]
    cbnz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 9f
    ldr x1, [x0, #SU_JSONL]
    cbz x1, 9f
    mov x0, x1
    add x1, sp, #32
    bl SYM(sys_stat)
    tbz x0, #63, 9f
    add x1, sp, #16
    bl SYM(error_os)
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl SYM(error_io)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// sh_try_jsonl_err(x0 = SETUP *su): if storage load failed on JSONL (no DB + no leftovers, or --no-db + TMPDIR),
// diagnose via error_jsonl. Returns exit status or NOT_MINE.
.p2align 2
sh_try_jsonl_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR mapped file
    // [sp, #48..63] = STR abs jsonl path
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
    bl sh_has_leftovers
    cbnz x0, 9f
    mov x20, #1                     // use_preflight = 1
    b 2f
1:  bl sh_has_temp
    cbz x0, 9f
    mov x20, #0                     // use_preflight = 0
2:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #48
    bl SYM(jsonl_full_path)
    cbz x0, 3f
    ldp x9, x10, [x19, #SU_JSONL]
    stp x9, x10, [sp, #48]
3:  add x0, sp, #32
    add x1, sp, #48
    mov x2, x20
    bl SYM(error_jsonl)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_panel(SW *, const ISSUE *): the issue as a panel. 0 or NOT_MINE
.p2align 2
sh_panel:
    stp x29, x30, [sp, #-(32 + CD_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x9, x19, #SW_OUT
    add x10, x19, #SW_IN
    stp x9, x10, [sp, #(32 + CD_OUT)]
    ldp x0, x1, [x19, #SW_COUNTS]
    stp x0, x1, [sp, #(32 + CD_COUNTS)]
    ldr x9, [x19, #SW_WIDTH]        // 0 for --no-wrap
    str x9, [sp, #(32 + CD_WRAPS)]
    cbz x1, 1f
    add x2, sp, #(32 + CD_ROLLUP)
    ldr x3, [x19, #SW_POLICY]
    bl sh_foremost
1:  mov x0, x20
    add x1, sp, #32
    bl SYM(show_view)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + CD_SIZE)
    ret

// sh_own(x0 = SETUP *, x1 = SW *) -> 0, or br's error where neither the line nor the tracker names an issue (setup_words)
.p2align 2
sh_own:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr w9, [x1, #(SW_LINE + L_NWORDS)]
    cbnz w9, 8f
    add x1, sp, #16
    bl sh_read_last_touched
    cbnz x0, 8f
    ADDR x0, fld_ids
    ADDR x1, msg_no_ids
    mov x2, #msg_no_ids_len
    bl SYM(error_validation)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// int64_t cmd_show(void)
FN(cmd_show)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    bl sh_has_rust_log
    cbnz x0, 9f
    mov x0, #SW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x0, show_opts
    mov x1, #0
    add x2, x19, #SW_LINE
    bl SYM(line_options)
    cbnz x0, 9f
    bl SYM(part_now)
    cbz x0, 11f
    ldp x9, x10, [x0, #PT_WORDS]    // the ids of this tracker only
    str x9, [x19, #(SW_LINE + L_WORDS)]
    str w10, [x19, #(SW_LINE + L_NWORDS)]
    b 12f
11: ldr w9, [x19, #(SW_LINE + L_NWORDS)]
    cbnz w9, 12f
    mov x0, x19                     // without words it is the id touched last, and that can lead elsewhere, too
    bl sh_touched_word
    cbz x0, 13f
    mov x1, x0
    mov x0, x19
    mov x2, #1
    b 125f
12: mov x0, x19
    ldr x1, [x19, #(SW_LINE + L_WORDS)]
    ldr w2, [x19, #(SW_LINE + L_NWORDS)]
125: ADDR x3, SYM(cmd_show)
    bl sh_open_routed
    cbz x0, 15f
    b 14f
13: ADDR x0, sh_own
    mov x1, x19
    bl SYM(setup_words)
    add x0, x19, #SW_SETUP
    bl SYM(setup_open)
    cbnz x0, 9f
    b 15f
14: tbnz x0, #63, 9f
    and x0, x0, #255                // the command has run already, for each tracker
    b 10f
15: mov x0, x19
    bl sh_check_inherit
    cbnz x0, 9f
    mov x0, x19
    bl sh_parse_opts
    cbnz x0, 9f
    bl SYM(part_now)
    cbz x0, 17f
    mov x9, #PTH_LIST
    ldr w10, [x19, #SW_IS_JSON]
    cbnz w10, 16f
    str wzr, [x19, #SW_INHERIT]     // br leaves them out where one id is of another tracker
    mov x9, #PTH_TEXTS
    ldr w10, [x19, #SW_IS_QUIET]
    cbz w10, 16f
    mov x9, #PTH_QUIET
16: str x9, [x0, #PT_HOW]
17:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 2f
    mov x0, x19
    bl sh_run_no_db
    b 10f
2:  bl SYM(setup_external_projects)
    cbz x0, 24f
    add x0, x19, #SW_SETUP          // only then the links of all issues count
    add x1, x19, #SW_ALL
    bl SYM(issue_all)
    cbnz x0, 9f
    mov x9, #1
    str x9, [x19, #SW_HAS_ALL]
    add x0, x19, #SW_ALL
    bl SYM(projects_links)
    cbnz x0, 9f
    add x0, x19, #SW_SETUP
    ADDR x1, SYM(cmd_show)
    bl SYM(projects_ask)
    cbz x0, 24f
    tbnz x0, #63, 9f
    and x0, x0, #(PARTS_DONE - 1)   // it has run again, with what they say
    b 10f
24:
    ldr w20, [x19, #(SW_LINE + L_NWORDS)]
    ldr x21, [x19, #(SW_LINE + L_WORDS)]
    cbnz w20, 25f
    // No IDs given: validate DB/JSONL first, then check .beads/last-touched
    add x0, x19, #SW_SETUP
    add x1, x19, #SW_ALL
    bl SYM(issue_all)
    cbz x0, 21f
    add x0, x19, #SW_SETUP
    bl sh_try_jsonl_err
    b 10f
21: mov x9, #1
    str x9, [x19, #SW_HAS_ALL]
    add x0, x19, #SW_SETUP
    add x1, sp, #64
    bl sh_read_last_touched
    tbnz x0, #63, 9f
    cbnz x0, 22f
    ADDR x0, fld_ids
    ADDR x1, msg_no_ids
    mov x2, #msg_no_ids_len
    bl SYM(error_validation)
    b 10f
22: mov w20, #1
    mov x0, #16
    bl SYM(arena_alloc)
    ldr x9, [sp, #64]
    str x9, [x0]
    mov x21, x0
25: str x21, [sp, #64]
    mov w9, w20
    str x9, [sp, #72]
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x23, lit_lbrack
    ldr w9, [x19, #SW_IS_JSON]
    cbnz w9, 1f
    mov x23, #0
1:  add x0, x19, #SW_SETUP
    ldr x1, [x21], #8
    mov x2, x22
    add x3, x19, #SW_ALL
    add x4, x19, #SW_HAS_ALL
    add x5, x19, #SW_ERR
    add x6, x19, #SW_MATCHES
    add x7, x19, #(SW_MATCHES + 8)
    bl sh_resolve_one
    cbz x0, 28f
    mov x22, x0
    tbz x22, #63, 27f
    add x0, x19, #SW_SETUP
    bl sh_try_jsonl_err
    b 10f
27: // Check Database/JSONL divergence only on ISSUE_NOT_FOUND (rc == 1), never on AMBIGUOUS_ID (2) or INVALID_ID (3)
    cmp x22, #1
    b.ne 275f
    mov x0, x19
    sub x1, x21, #8                 // the word that it is about
    ldr x1, [x1]
    bl sh_check_jsonl_divergence
    cbnz x0, 10f
275: mov x0, x22
    mov x1, x19
    bl sh_emit_resolve_err
    b 10f
28: add x0, x19, #SW_SETUP
    bl SYM(config_refused)
    cbnz x0, 10f
    ldr w9, [x19, #SW_IS_QUIET]
    cbnz w9, 5f
    mov x0, x19
    mov x1, x22
    bl sh_gather
    cbnz x0, 9f
    cbz x23, 3f
    bl SYM(part_now)
    cbnz x0, 3f
    mov x0, x23                     // [ or , or, between two texts, a new line
    mov x1, #1
    bl SYM(out_bytes)
3:  ldr w9, [x19, #SW_IS_JSON]
    cbz w9, 4f
    ADDR x23, lit_comma
    mov x0, x19
    mov x1, x22
    bl sh_json_one
    cbnz x0, 9f
    b 5f
4:  ADDR x23, lit_nl
    ldr w9, [x19, #SW_INHERIT]
    cbz w9, 45f
    mov x0, x19
    mov x1, x22
    bl sh_emit_inh_db_text
    cbnz x0, 9f
45: ldr w9, [x19, #SW_COLORED]
    cmp w9, #2
    b.ne 46f
    mov x0, x19
    mov x1, x22
    bl sh_panel
    cbnz x0, 9f
    b 5f
46: mov x0, x19
    mov x1, x22
    bl sh_text_one
    cbnz x0, 9f
5:  bl SYM(part_now)
    cbz x0, 55f
    ldr x9, [sp, #72]
    sub x0, x9, w20, uxtw
    bl SYM(part_piece)
55: subs w20, w20, #1
    b.ne 1b
    ldr w9, [x19, #SW_IS_JSON]
    cbz w9, 6f
    bl SYM(part_now)
    cbnz x0, 6f
    SAY lit_rbrack_nl
6:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_show)

// int64_t issue_asked(const char *word, SETUP **setup, ISSUE **issue): for a command that asks for one issue: the tracker, and the issue that the
// word means. 0, a status after br's message, or NOT_MINE
FN(issue_asked)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    mov x3, x2
    mov x2, x1
    mov x1, #1
    add x0, sp, #16
    bl SYM(issues_asked)
    ldp x29, x30, [sp], #32
    ret
END(issue_asked)

// int64_t issues_asked(const char *const *words, uint64_t n, SETUP **setup, ISSUE **issues): the same for n words, at least one: an ISSUE for each
//   x19 SW  x20 the issue  x21 the next word  x22 how many are left
FN(issues_asked)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x2, x3, [sp, #48]
    mov x21, x0
    mov x22, x1
    mov x0, #SW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x9, #ISSUE_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x20, x0
    ldp x9, x10, [sp, #48]
    str x20, [x10]
    add x11, x19, #SW_SETUP
    str x11, [x9]
    mov x0, x19
    ldr x1, [x21], #8
    mov x2, x20
    bl sh_asked
1:  cbnz x0, 9f
    sub x22, x22, #1
    cbz x22, 9f
    add x20, x20, #ISSUE_SIZE
    mov x0, x19
    ldr x1, [x21], #8
    mov x2, x20
    bl sh_asked_more
    b 1b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(issues_asked)

// sh_asked(SW, const char *word, ISSUE *): the same for one, into SW_SETUP and there
.p2align 2
sh_asked:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x0, [sp, #16]
    stp x1, x2, [sp, #32]
    add x0, x0, #SW_SETUP
    bl SYM(setup_open)
    mov x9, x0
    ldr x0, [sp, #16]
    ldp x1, x2, [sp, #32]
    ldp x29, x30, [sp], #48
    cbz x9, sh_asked_more
    mov x0, #NOT_MINE
    ret

// sh_asked_more(SW, const char *word, ISSUE *): the same, once the tracker is open
//   x19 SW
.p2align 2
sh_asked_more:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    stp x1, x2, [sp, #32]
    mov x19, x0
    add x0, x19, #SW_SETUP
    ldp x1, x2, [sp, #32]
    add x3, x19, #SW_ALL
    add x4, x19, #SW_HAS_ALL
    add x5, x19, #SW_ERR
    add x6, x19, #SW_MATCHES
    add x7, x19, #(SW_MATCHES + 8)
    bl sh_resolve_one
    cbz x0, 2f
    tbz x0, #63, 1f
    add x0, x19, #SW_SETUP
    bl sh_try_jsonl_err
    b 9f
1:  mov x1, x19
    bl sh_emit_resolve_err
    b 9f
2:  add x0, x19, #SW_SETUP
    bl SYM(config_refused)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t cmd_comments(void): `br comments ID` and `br comments list ID` (S5.10, S21.5).
// `br comments add` is in cmd_comments.S.
FN(cmd_comments)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 1f
    bl SYM(cmd_comments_add)
    b 10f
1:  mov x23, x0                     // CMD_COMMENTS or CMD_COMMENTS_LIST
    bl sh_has_rust_log
    cbnz x0, 9f
    mov x0, #SW_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, x23
    add x1, x19, #SW_LINE
    bl SYM(line_command)
    cbnz x0, 9f
    ldr w20, [x19, #(SW_LINE + L_NWORDS)]
    ldr x21, [x19, #(SW_LINE + L_WORDS)]
    cbnz w20, 11f
    // `br comments` with no ID -> after setup & DB check, VALIDATION_FAILED: id: missing issue id
    add x0, x19, #SW_SETUP
    bl SYM(setup_open)
    cbnz x0, 9f
    add x0, x19, #SW_SETUP
    add x1, x19, #SW_ALL
    bl SYM(issue_all)
    cbz x0, 05f
    add x0, x19, #SW_SETUP
    bl sh_try_jsonl_err
    b 10f
05: ADDR x0, fld_id
    ADDR x1, msg_missing_id
    mov x2, #msg_missing_id_len
    bl SYM(error_validation)
    b 10f
11: cmp w20, #1
    b.ne 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and w20, w9, #F_JSON
    mov w23, #0
    cbnz w20, 2f
    tst x9, #F_QUIET
    cset w23, ne
2:  mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x0, x19
    mov x1, x21
    mov x2, #1
    ADDR x3, SYM(cmd_comments)
    bl sh_open_routed
    tbnz x0, #63, 9f
    cbz x0, 3f
    and x0, x0, #255                // the command has run already
    b 10f
3:  mov x0, x19
    ldr x1, [x21]
    mov x2, x22
    bl sh_asked_more
    cbnz x0, 10f
    cbnz w23, 8f                    // quiet non-JSON prints nothing on success
    cbz w20, 5f
    // JSON
    ldr w9, [x22, #I_NCOMMENTS]
    cbz w9, 4f
    mov x0, x22
    ADDR x1, jn_first_comment
    bl sh_json_comments
    SAY lit_nl
    b 8f
4:  SAY lit_no_list
    b 8f
5:  bl SYM(rich_mode)               // display.color doesn't count here
    tbnz x0, #63, 9f
    cbz x0, 51f
    add x0, x19, #SW_LINE
    mov w1, #OPT_WRAP
    bl SYM(line_flag)
    mov x1, x0
    mov x0, x22
    bl SYM(comments_view)
    b 10f
51:
    ldr w20, [x22, #I_NCOMMENTS]
    ldr x21, [x22, #I_COMMENTS]
    cbnz w20, 6f
    SAY lit_no_comments
    ldp x0, x1, [x22, #I_ID]
    bl SYM(out_bytes)
    SAY lit_dot_nl
    b 8f
6:  SAY lit_comments_for
    ldp x0, x1, [x22, #I_ID]
    bl SYM(out_bytes)
    SAY lit_colon_nl
7:  SAY lit_lbrack
    ldp x0, x1, [x21, #C_AUTHOR]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_said_at
    ldr x0, [x21, #C_CREATED_AT]    // 2026-01-02T03:04:05Z and more
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_sp
    ldr x0, [x21, #C_CREATED_AT]
    add x0, x0, #11
    mov x1, #5
    bl SYM(out_bytes)
    SAY lit_utc
    SAY lit_nl
    ldp x0, x1, [x21, #C_TEXT]      // without the new lines at its end
71: cbz x1, 72f
    add x9, x0, x1
    ldurb w9, [x9, #-1]
    cmp w9, #'\n'
    b.ne 72f
    sub x1, x1, #1
    b 71b
72: mov x2, #1
    bl SYM(out_clean)
    SAY lit_two_nl
    add x21, x21, #COMMENT_SIZE
    subs w20, w20, #1
    b.ne 7b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_comments)

RODATA
lit_list:        .asciz "list"
lit_add:         .asciz "add"
jn_first_comment: .asciz "[{\"id\":"
TEXT_LIT lit_no_list,      "[]\n"
TEXT_LIT lit_no_comments,  "No comments for "
TEXT_LIT lit_comments_for, "Comments for "
TEXT_LIT lit_dot_nl,       ".\n"
TEXT_LIT lit_said_at,      "] at "
TEXT_LIT lit_two_nl,       "\n\n"
jn_dependencies: .asciz ",\"dependencies\":["
jn_dependents:   .asciz ",\"dependents\":["
jn_first_id:     .asciz "{\"id\":"
jn_next_id:      .asciz "},{\"id\":"
jn_title:        .asciz ",\"title\":"
jn_status:       .asciz ",\"status\":"
jn_priority:     .asciz ",\"priority\":"
jn_kind:         .asciz ",\"dependency_type\":"
jn_close_list:   .asciz "}]"
jn_comments:     .asciz ",\"comments\":[{\"id\":"
jn_issue:        .asciz ",\"issue_id\":"
jn_author:       .asciz ",\"author\":"
jn_text:         .asciz ",\"text\":"
jn_created:      .asciz ",\"created_at\":"
jn_parent:       .asciz ",\"parent\":"
jn_rollup:       .asciz ",\"rollup\":{\"status\":"
jn_descendants:  .asciz ",\"descendants\":{"
jn_colon:        .asciz ":"
jn_comma:        .asciz ","
jn_two_ends:     .asciz "}}"
jn_tasks:        .asciz ",\"acceptance_items\":[{\"index\":"
jn_next_task:    .asciz "},{\"index\":"
jn_checked:      .asciz ",\"checked\":true"
jn_unchecked:    .asciz ",\"checked\":false"
jn_close_tasks:  .asciz "}]"
jn_end:          .asciz "}"
TEXT

// ============================================================================
// `br show --no-db` (dbread.rt::show_no_db_json + format_show_one_parts_as_text)
// ============================================================================

// ND_DEP (64 bytes)
#define NDD_TARGET   0    // STR (16)
#define NDD_TYPE     16   // STR (16), ASCII-lowered
#define NDD_DATE_STR 32   // STR (16), UTC normalized
#define NDD_SEC      48   // i64
#define NDD_NS       56   // u32
#define NDD_SIZE     64

// ND_CMT (80 bytes)
#define NDC_ID       0    // i64
#define NDC_ISSUE_ID 8    // STR (16)
#define NDC_AUTHOR   24   // STR (16)
#define NDC_TEXT     40   // STR (16)
#define NDC_DATE_STR 56   // STR (16), UTC normalized
#define NDC_SIZE     80

// ND_ROW (672 bytes): STR fields at 0..511 (p!=0 means Some, p==0 means None/null)
#define NDR_ID           0
#define NDR_TITLE        16
#define NDR_DESC         32
#define NDR_DESIGN       48
#define NDR_AC           64
#define NDR_PREREQ       80
#define NDR_NOTES        96
#define NDR_STATUS       112
#define NDR_TYPE         128
#define NDR_ASSIGNEE     144
#define NDR_OWNER        160
#define NDR_CREATED_AT   176
#define NDR_CREATED_BY   192
#define NDR_UPDATED_AT   208
#define NDR_CLOSED_AT    224
#define NDR_CLOSE_REASON 240
#define NDR_CLOSED_SESS  256
#define NDR_BYPASS_RSN   272
#define NDR_DUE_AT       288
#define NDR_DEFER_UNTIL  304
#define NDR_EXT_REF      320
#define NDR_SRC_SYS      336
#define NDR_SRC_REPO     352
#define NDR_SRC_PATH     368
#define NDR_AGENT_CTX    384
#define NDR_DELETED_AT   400
#define NDR_DELETED_BY   416
#define NDR_DEL_REASON   432
#define NDR_ORIG_TYPE    448
#define NDR_COMP_AT      464
#define NDR_COMP_COMMIT  480
#define NDR_SENDER       496
// Auxiliary fields (>= 512: use ldr/str, never ldp/stp directly off row)
#define NDR_EST_P        512
#define NDR_EST_N        520
#define NDR_COMP_P       528
#define NDR_COMP_N       536
#define NDR_OSZ_P        544
#define NDR_OSZ_N        552
#define NDR_GATES_P      560
#define NDR_NGATES       568
#define NDR_LABELS_P     576
#define NDR_NLABELS      584
#define NDR_DEPS_P       592
#define NDR_NDEPS        600
#define NDR_CMTS_P       608
#define NDR_NCMTS        616
#define NDR_CREATED_SEC  624
#define NDR_CREATED_NS   632
#define NDR_PRIO         636
#define NDR_DEFER_SEC    640
#define NDR_DEFER_NS     648
#define NDR_FLAGS        652  // bit0=eph, 1=pinned, 2=template, 3=bypassed, 4=has_gates, 5=bypassed is there
#define NDR_SIZE         672

// Field table kinds for nd_parse_row
#define NDK_STR     0   // STR into row+off
#define NDK_DATE    1   // STR into row+off (optional DATE)
#define NDK_CDATE   2   // created_at -> NDR_CREATED_AT + NDR_CREATED_SEC/NS
#define NDK_DDATE   3   // defer_until -> NDR_DEFER_UNTIL + NDR_DEFER_SEC/NS
#define NDK_NUM     4   // STR integer token into row+off
#define NDK_PRIO    5   // u32 into NDR_PRIO
#define NDK_BOOL    6   // bit (off = 1<<bit) into NDR_FLAGS
#define NDK_LABELS  7
#define NDK_GATES   8
#define NDK_DEPS    9
#define NDK_CMTS    10

RODATA
nd_k_id:           .asciz "id"
nd_k_title:        .asciz "title"
nd_k_desc:         .asciz "description"
nd_k_design:       .asciz "design"
nd_k_ac:           .asciz "acceptance_criteria"
nd_k_prereq:       .asciz "prerequisites"
nd_k_notes:        .asciz "notes"
nd_k_status:       .asciz "status"
nd_k_type:         .asciz "issue_type"
nd_k_assignee:     .asciz "assignee"
nd_k_owner:        .asciz "owner"
nd_k_est:          .asciz "estimated_minutes"
nd_k_created_at:   .asciz "created_at"
nd_k_created_by:   .asciz "created_by"
nd_k_updated_at:   .asciz "updated_at"
nd_k_closed_at:    .asciz "closed_at"
nd_k_close_rsn:    .asciz "close_reason"
nd_k_closed_sess:  .asciz "closed_by_session"
nd_k_bypassed:     .asciz "bypassed_policy"
nd_k_bypass_rsn:   .asciz "bypass_reason"
nd_k_gates:        .asciz "policy_gates_fired"
nd_k_due_at:       .asciz "due_at"
nd_k_defer:        .asciz "defer_until"
nd_k_ext_ref:      .asciz "external_ref"
nd_k_src_sys:      .asciz "source_system"
nd_k_src_repo:     .asciz "source_repo"
nd_k_src_path:     .asciz "source_repo_path"
nd_k_agent_ctx:    .asciz "agent_context"
nd_k_del_at:       .asciz "deleted_at"
nd_k_del_by:       .asciz "deleted_by"
nd_k_del_rsn:      .asciz "delete_reason"
nd_k_orig_type:    .asciz "original_type"
nd_k_comp_lvl:     .asciz "compaction_level"
nd_k_comp_at:      .asciz "compacted_at"
nd_k_comp_com:     .asciz "compacted_at_commit"
nd_k_orig_sz:      .asciz "original_size"
nd_k_sender:       .asciz "sender"
nd_k_eph:          .asciz "ephemeral"
nd_k_pinned:       .asciz "pinned"
nd_k_tmpl:         .asciz "is_template"
nd_k_labels:       .asciz "labels"
nd_k_deps:         .asciz "dependencies"
nd_k_cmts:         .asciz "comments"
nd_k_dep_tgt:      .asciz "depends_on_id"
nd_k_dep_type:     .asciz "type"
nd_k_cmt_iid:      .asciz "issue_id"
nd_k_cmt_auth:     .asciz "author"
nd_k_cmt_txt:      .asciz "text"

nd_str_inprog:     .asciz "inprogress"
nd_str_br:         .ascii "br"
TEXT_LIT nd_lit_miss1,  "[missing issue: "
TEXT_LIT nd_lit_miss2,  "]"
TEXT_LIT nd_lit_zero,   "0"
TEXT_LIT nd_lit_true,   "true"
TEXT_LIT nd_lit_rbrack, "]"

// JSON field names for nd_json_one (exact push_no_db_fields_relaxed order)
TEXT_LIT ndj_id,        "{\"id\":"
TEXT_LIT ndj_title,     ",\"title\":"
TEXT_LIT ndj_desc,      ",\"description\":"
TEXT_LIT ndj_design,    ",\"design\":"
TEXT_LIT ndj_ac,        ",\"acceptance_criteria\":"
TEXT_LIT ndj_prereq,    ",\"prerequisites\":"
TEXT_LIT ndj_notes,     ",\"notes\":"
TEXT_LIT ndj_status,    ",\"status\":"
TEXT_LIT ndj_prio,      ",\"priority\":"
TEXT_LIT ndj_type,      ",\"issue_type\":"
TEXT_LIT ndj_assignee,  ",\"assignee\":"
TEXT_LIT ndj_owner,     ",\"owner\":"
TEXT_LIT ndj_est,       ",\"estimated_minutes\":"
TEXT_LIT ndj_created,   ",\"created_at\":"
TEXT_LIT ndj_cr_by,     ",\"created_by\":"
TEXT_LIT ndj_updated,   ",\"updated_at\":"
TEXT_LIT ndj_closed,    ",\"closed_at\":"
TEXT_LIT ndj_cl_rsn,    ",\"close_reason\":"
TEXT_LIT ndj_cl_sess,   ",\"closed_by_session\":"
TEXT_LIT ndj_bypass,    ",\"bypassed_policy\":true"
TEXT_LIT ndj_bypass_no, ",\"bypassed_policy\":false"
TEXT_LIT ndj_byp_rsn,   ",\"bypass_reason\":"
TEXT_LIT ndj_gates,     ",\"policy_gates_fired\":["
TEXT_LIT ndj_due,       ",\"due_at\":"
TEXT_LIT ndj_defer,     ",\"defer_until\":"
TEXT_LIT ndj_ext_ref,   ",\"external_ref\":"
TEXT_LIT ndj_src_sys,   ",\"source_system\":"
TEXT_LIT ndj_src_repo,  ",\"source_repo\":"
TEXT_LIT ndj_src_path,  ",\"source_repo_path\":"
TEXT_LIT ndj_agent_ctx, ",\"agent_context\":"
TEXT_LIT ndj_del_at,    ",\"deleted_at\":"
TEXT_LIT ndj_del_by,    ",\"deleted_by\":"
TEXT_LIT ndj_del_rsn,   ",\"delete_reason\":"
TEXT_LIT ndj_orig_type, ",\"original_type\":"
TEXT_LIT ndj_comp_lvl,  ",\"compaction_level\":"
TEXT_LIT ndj_comp_at,   ",\"compacted_at\":"
TEXT_LIT ndj_comp_com,  ",\"compacted_at_commit\":"
TEXT_LIT ndj_orig_sz,   ",\"original_size\":"
TEXT_LIT ndj_sender,    ",\"sender\":"
TEXT_LIT ndj_eph,       ",\"ephemeral\":true"
TEXT_LIT ndj_pinned,    ",\"pinned\":true"
TEXT_LIT ndj_tmpl,      ",\"is_template\":true"
TEXT_LIT ndj_labels,    ",\"labels\":["

RELRO
.p2align 3
nd_fields:
    .quad nd_k_id
    .word NDK_STR, NDR_ID
    .quad nd_k_title
    .word NDK_STR, NDR_TITLE
    .quad nd_k_desc
    .word NDK_STR, NDR_DESC
    .quad nd_k_design
    .word NDK_STR, NDR_DESIGN
    .quad nd_k_ac
    .word NDK_STR, NDR_AC
    .quad nd_k_prereq
    .word NDK_STR, NDR_PREREQ
    .quad nd_k_notes
    .word NDK_STR, NDR_NOTES
    .quad nd_k_status
    .word NDK_STR, NDR_STATUS
    .quad nd_k_type
    .word NDK_STR, NDR_TYPE
    .quad nd_k_assignee
    .word NDK_STR, NDR_ASSIGNEE
    .quad nd_k_owner
    .word NDK_STR, NDR_OWNER
    .quad nd_k_est
    .word NDK_NUM, NDR_EST_P
    .quad nd_k_created_at
    .word NDK_CDATE, NDR_CREATED_AT
    .quad nd_k_created_by
    .word NDK_STR, NDR_CREATED_BY
    .quad nd_k_updated_at
    .word NDK_DATE, NDR_UPDATED_AT
    .quad nd_k_closed_at
    .word NDK_DATE, NDR_CLOSED_AT
    .quad nd_k_close_rsn
    .word NDK_STR, NDR_CLOSE_REASON
    .quad nd_k_closed_sess
    .word NDK_STR, NDR_CLOSED_SESS
    .quad nd_k_bypassed
    .word NDK_BOOL, (8 | 32)
    .quad nd_k_bypass_rsn
    .word NDK_STR, NDR_BYPASS_RSN
    .quad nd_k_gates
    .word NDK_GATES, 0
    .quad nd_k_due_at
    .word NDK_DATE, NDR_DUE_AT
    .quad nd_k_defer
    .word NDK_DDATE, NDR_DEFER_UNTIL
    .quad nd_k_ext_ref
    .word NDK_STR, NDR_EXT_REF
    .quad nd_k_src_sys
    .word NDK_STR, NDR_SRC_SYS
    .quad nd_k_src_repo
    .word NDK_STR, NDR_SRC_REPO
    .quad nd_k_src_path
    .word NDK_STR, NDR_SRC_PATH
    .quad nd_k_agent_ctx
    .word NDK_STR, NDR_AGENT_CTX
    .quad nd_k_del_at
    .word NDK_DATE, NDR_DELETED_AT
    .quad nd_k_del_by
    .word NDK_STR, NDR_DELETED_BY
    .quad nd_k_del_rsn
    .word NDK_STR, NDR_DEL_REASON
    .quad nd_k_orig_type
    .word NDK_STR, NDR_ORIG_TYPE
    .quad nd_k_comp_lvl
    .word NDK_NUM, NDR_COMP_P
    .quad nd_k_comp_at
    .word NDK_DATE, NDR_COMP_AT
    .quad nd_k_comp_com
    .word NDK_STR, NDR_COMP_COMMIT
    .quad nd_k_orig_sz
    .word NDK_NUM, NDR_OSZ_P
    .quad nd_k_sender
    .word NDK_STR, NDR_SENDER
    .quad nd_k_eph
    .word NDK_BOOL, 1
    .quad nd_k_pinned
    .word NDK_BOOL, 2
    .quad nd_k_tmpl
    .word NDK_BOOL, 4
    .quad nd_k_labels
    .word NDK_LABELS, 0
    .quad nd_k_deps
    .word NDK_DEPS, 0
    .quad nd_k_cmts
    .word NDK_CMTS, 0
    .quad nd_k_prio
    .word NDK_PRIO, 0
    .quad 0
    .word 0, 0

RODATA
nd_k_prio: .asciz "priority"

TEXT

// nd_skip_ws(x0 = cur, x1 = end) -> x0 = new cur
.p2align 2
nd_skip_ws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 15f
    cmp w9, #'\t'
    b.eq 15f
    cmp w9, #'\r'
    b.eq 15f
    cmp w9, #'\n'
    b.ne 2f
15: add x0, x0, #1
    b 1b
2:  ret

// nd_is_null(x0 = cur, x1 = end) -> x0 = cur+4 if starts with "null", else 0
.p2align 2
nd_is_null:
    add x9, x0, #4
    cmp x9, x1
    b.hi 9f
    ldrb w10, [x0]
    cmp w10, #'n'
    b.ne 9f
    ldrb w10, [x0, #1]
    cmp w10, #'u'
    b.ne 9f
    ldrb w10, [x0, #2]
    cmp w10, #'l'
    b.ne 9f
    ldrb w10, [x0, #3]
    cmp w10, #'l'
    b.ne 9f
    mov x0, x9
    ret
9:  mov x0, #0
    ret

// nd_read_str(x0 = cur, x1 = end, x2 = STR *out) -> x0 = new cur past '"', or 0 on error.
// Guarantees out->p != 0 (points to str_empty_s for empty strings) so p != 0 means Some(...).
.p2align 2
nd_read_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 9f
    add x19, x19, #1
    mov x22, x19                    // raw start
    mov x23, #0                     // has_esc
1:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #0x20
    b.lo 9f                         // unescaped control char
    cmp w9, #'\\'
    b.ne 15f
    mov x23, #1
    add x19, x19, #1
    cmp x19, x20
    b.hs 9f
15: add x19, x19, #1
    b 1b
2:  sub x24, x19, x22               // raw len
    add x19, x19, #1                // past closing '"'
    cbz x23, 3f
    mov x0, x22
    mov x1, x24
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    ldr x9, [x21]
    cbnz x9, 4f
    ADDR x9, str_empty_s
    str x9, [x21]
    b 4f
3:  cbnz x24, 35f
    ADDR x22, str_empty_s
35: stp x22, x24, [x21]
4:  mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_skip_val(x0 = cur, x1 = end) -> x0 = new cur, or 0 on syntax error / depth > 64.
.p2align 2
nd_skip_val:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..111]: 64-byte stack of expected closers ('}' or ']')
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // depth
1:  mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'{'
    b.eq 10f
    cmp w9, #'['
    b.eq 15f
    cmp w9, #'"'
    b.eq 20f
    cmp w9, #'t'
    b.eq 25f
    cmp w9, #'f'
    b.eq 26f
    cmp w9, #'n'
    b.eq 27f
    // Number
    cmp w9, #'-'
    b.eq 30f
    sub w10, w9, #'0'
    cmp w10, #9
    b.hi 9f
30: add x19, x19, #1
31: cmp x19, x20
    b.hs 50f
    ldrb w9, [x19]
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 32f
    cmp w9, #'.'
    b.eq 32f
    cmp w9, #'e'
    b.eq 32f
    cmp w9, #'E'
    b.eq 32f
    cmp w9, #'+'
    b.eq 32f
    cmp w9, #'-'
    b.ne 50f
32: add x19, x19, #1
    b 31b
10: // '{'
    cmp x21, #64
    b.hs 9f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'}'
    b.ne 11f
    add x19, x19, #1
    b 50f
11: mov w10, #'}'
    add x11, sp, #48
    strb w10, [x11, x21]
    add x21, x21, #1
    b 40f                           // expect key ":" val
15: // '['
    cmp x21, #64
    b.hs 9f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 16f
    add x19, x19, #1
    b 50f
16: mov w10, #']'
    add x11, sp, #48
    strb w10, [x11, x21]
    add x21, x21, #1
    b 1b
20: // String
    add x19, x19, #1
21: cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #'"'
    b.eq 50f
    cmp w9, #0x20
    b.lo 9f
    cmp w9, #'\\'
    b.ne 21b
    cmp x19, x20
    b.hs 9f
    add x19, x19, #1
    b 21b
25: // true
    add x9, x19, #4
    cmp x9, x20
    b.hi 9f
    ldrb w10, [x19, #1]
    cmp w10, #'r'
    b.ne 9f
    ldrb w10, [x19, #2]
    cmp w10, #'u'
    b.ne 9f
    ldrb w10, [x19, #3]
    cmp w10, #'e'
    b.ne 9f
    mov x19, x9
    b 50f
26: // false
    add x9, x19, #5
    cmp x9, x20
    b.hi 9f
    ldrb w10, [x19, #1]
    cmp w10, #'a'
    b.ne 9f
    ldrb w10, [x19, #2]
    cmp w10, #'l'
    b.ne 9f
    ldrb w10, [x19, #3]
    cmp w10, #'s'
    b.ne 9f
    ldrb w10, [x19, #4]
    cmp w10, #'e'
    b.ne 9f
    mov x19, x9
    b 50f
27: // null
    mov x0, x19
    mov x1, x20
    bl nd_is_null
    cbz x0, 9f
    mov x19, x0
    b 50f
40: // Object key + ':'
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 9f
    add x19, x19, #1
41: cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #'"'
    b.eq 42f
    cmp w9, #0x20
    b.lo 9f
    cmp w9, #'\\'
    b.ne 41b
    cmp x19, x20
    b.hs 9f
    add x19, x19, #1
    b 41b
42: mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne 9f
    add x19, x19, #1
    b 1b
50: // Value finished: unwind open containers
    cbz x21, 80f
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    sub x10, x21, #1
    add x11, sp, #48
    ldrb w12, [x11, x10]            // expected closer ('}' or ']')
    cmp w9, w12
    b.ne 55f
    add x19, x19, #1
    mov x21, x10
    b 50b
55: cmp w9, #','
    b.ne 9f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp w12, #'}'
    b.eq 40b
    b 1b
80: mov x0, x19
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// nd_read_num(x0 = cur, x1 = end, x2 = STR *out) -> x0 = new cur, or 0
.p2align 2
nd_read_num:
    mov x9, x0
    cmp x0, x1
    b.hs 9f
    ldrb w10, [x0]
    cmp w10, #'-'
    b.ne 1f
    add x0, x0, #1
1:  cmp x0, x1
    b.hs 9f
    mov x11, x0
2:  cmp x0, x1
    b.hs 3f
    ldrb w10, [x0]
    sub w12, w10, #'0'
    cmp w12, #9
    b.hi 3f
    add x0, x0, #1
    b 2b
3:  cmp x0, x11
    b.eq 9f
    ldrb w10, [x11]
    cmp w10, #'0'
    b.ne 35f
    sub x12, x0, x11
    cmp x12, #1
    b.ne 9f                         // 01 is no number
35: cmp x0, x1
    b.hs 4f
    ldrb w10, [x0]
    cmp w10, #'.'
    b.eq 9f
    cmp w10, #'e'
    b.eq 9f
    cmp w10, #'E'
    b.eq 9f
4:  sub x12, x0, x9
    stp x9, x12, [x2]
    ret
9:  mov x0, #0
    ret

// nd_fits(x0 = STR * of a whole number, x1 = 31 or 63) -> 1 if an i32 or i64 holds it, else 0. -0 is an f64 for serde
.p2align 2
nd_fits:
    ldp x9, x10, [x0]
    mov x2, #0
    mov x3, #1
    lsl x3, x3, x1                  // too much
    ldrb w11, [x9]
    cmp w11, #'-'
    b.ne 1f
    add x9, x9, #1
    sub x10, x10, #1
    add x3, x3, #1
    ldrb w11, [x9]
    cmp w11, #'0'
    b.eq 8f
1:  cbz x10, 7f
    lsr x11, x2, #60
    cbnz x11, 8f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w11, w11, #'0'
    mov x12, #10
    madd x2, x2, x12, x11
    cmp x2, x3
    b.lo 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// nd_read_date(x0 = cur, x1 = end, x2 = STR *shown_out, x3 = DATE *date_out_or_0) -> x0 = new cur, or 0
.p2align 2
nd_read_date:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // shown_out
    mov x20, x3                     // date_out or 0
    add x2, sp, #64                 // raw STR
    bl nd_read_str
    cbz x0, 9f
    mov x21, x0                     // new cur
    ldp x0, x1, [sp, #64]
    add x2, sp, #80                 // DATE local
    bl SYM(date_read)
    cbz x0, 0f
    ldp x0, x1, [sp, #64]
    add x2, sp, #80
    bl SYM(date_read_loose)
    cbnz x0, 9f
0:
    cbz x20, 1f
    ldr x9, [sp, #80]
    ldr w10, [sp, #88]
    str x9, [x20]
    str w10, [x20, #8]
1:  // Format UTC via out_date into out buffer and capture to arena
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    add x0, sp, #80
    bl SYM(out_date)
    ldp x9, x10, [x22, #CTX_OUT_PTR]
    str x23, [x22, #CTX_OUT_LEN]
    sub x24, x10, x23               // len
    add x22, x9, x23                // src (note: arena_alloc won't touch out buf)
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x19]
    mov x9, #0
2:  cmp x9, x24
    b.hs 3f
    ldrb w10, [x22, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 2b
3:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// nd_read_str_arr(x0 = cur, x1 = end, x2 = STR **arr_out, x3 = u64 *cnt_out) -> x0 = new cur or 0
.p2align 2
nd_read_str_arr:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne 9f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 1f
    add x19, x19, #1
    ADDR x9, str_empty_s
    str x9, [x21]
    str xzr, [x22]
    mov x0, x19
    b 10f
1:  mov x24, #8                     // cap
    mov x25, #0                     // cnt
    mov x0, #(8 * 16)
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
2:  cmp x25, x24
    b.lo 3f
    lsl x26, x24, #1
    lsl x0, x26, #4
    bl SYM(arena_alloc)
    mov x9, #0
25: cmp x9, x25
    b.hs 26f
    add x10, x23, x9, lsl #4
    add x11, x0, x9, lsl #4
    ldp x12, x13, [x10]
    stp x12, x13, [x11]
    add x9, x9, #1
    b 25b
26: mov x23, x0
    mov x24, x26
3:  mov x0, x19
    mov x1, x20
    add x2, x23, x25, lsl #4
    bl nd_read_str
    cbz x0, 9f
    mov x19, x0
    add x25, x25, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 4f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 2b
4:  cmp w9, #']'
    b.ne 9f
    add x19, x19, #1
    str x23, [x21]
    str x25, [x22]
    mov x0, x19
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// nd_ascii_lower_str(x0 = p, x1 = n, x2 = STR *out) -> 0: in small letters
.p2align 2
nd_ascii_lower_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    stp x0, x1, [x2]
    mov x0, x2
    mov x1, x2
    bl SYM(text_lower)
    mov x0, #0
    ldp x29, x30, [sp], #16
    ret

// nd_read_deps(x0 = cur, x1 = end, x2 = ND_DEP **arr_out, x3 = u64 *cnt_out) -> x0 = new cur, 0=err, -1=NOT_MINE
.p2align 2
nd_read_deps:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // cur
    mov x20, x1                     // end
    stp x2, x3, [sp, #96]           // arr_out, cnt_out
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 1f
    add x19, x19, #1
    ldp x9, x10, [sp, #96]
    str xzr, [x9]
    str xzr, [x10]
    mov x0, x19
    b 99f
1:  mov x24, #8                     // cap
    mov x25, #0                     // cnt
    mov x0, #(8 * NDD_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0                     // arr
2:  cmp x25, x24
    b.lo 3f
    lsl x26, x24, #1
    lsl x0, x26, #6                 // NDD_SIZE == 64
    bl SYM(arena_alloc)
    mov x9, #0
    lsl x10, x25, #6
25: cmp x9, x10
    b.hs 26f
    ldr x11, [x23, x9]
    str x11, [x0, x9]
    add x9, x9, #8
    b 25b
26: mov x23, x0
    mov x24, x26
3:  add x27, x23, x25, lsl #6       // cur dep*
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq 39f
31: mov x0, x19
    mov x1, x20
    add x2, sp, #112                // key STR
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    // Match key: depends_on_id, type, created_at
    ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_dep_tgt
    bl sh_str_eq_c
    cbz x0, 32f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDD_TARGET
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    b 36f
32: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_dep_type
    bl sh_str_eq_c
    cbz x0, 33f
    mov x0, x19
    mov x1, x20
    add x2, sp, #112
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    ldp x0, x1, [sp, #112]
    add x2, x27, #NDD_TYPE
    bl nd_ascii_lower_str
    cbnz x0, 95f
    b 36f
33: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_created_at
    bl sh_str_eq_c
    cbz x0, 34f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDD_DATE_STR
    add x3, x27, #NDD_SEC
    bl nd_read_date
    cbz x0, 90f
    mov x19, x0
    b 36f
34: mov x0, x19
    mov x1, x20
    bl nd_skip_val
    cbz x0, 90f
    mov x19, x0
36: mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 38f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 31b
38: cmp w9, #'}'
    b.ne 90f
39: add x19, x19, #1
    add x25, x25, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 40f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 2b
40: cmp w9, #']'
    b.ne 90f
    add x19, x19, #1
    ldp x9, x10, [sp, #96]
    str x23, [x9]
    str x25, [x10]
    mov x0, x19
    b 99f
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// nd_read_cmts(x0 = cur, x1 = end, x2 = ND_CMT **arr_out, x3 = u64 *cnt_out) -> x0 = new cur or 0
.p2align 2
nd_read_cmts:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    stp x2, x3, [sp, #96]
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne 1f
    add x19, x19, #1
    ldp x9, x10, [sp, #96]
    str xzr, [x9]
    str xzr, [x10]
    mov x0, x19
    b 99f
1:  mov x24, #8
    mov x25, #0
    mov x0, #(8 * NDC_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
2:  cmp x25, x24
    b.lo 3f
    lsl x26, x24, #1
    mov x9, #NDC_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    mov x9, #0
    mov x10, #NDC_SIZE
    mul x10, x25, x10
25: cmp x9, x10
    b.hs 26f
    ldr x11, [x23, x9]
    str x11, [x0, x9]
    add x9, x9, #8
    b 25b
26: mov x23, x0
    mov x24, x26
3:  mov x9, #NDC_SIZE
    madd x27, x25, x9, x23          // cur cmt*
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq 39f
31: mov x0, x19
    mov x1, x20
    add x2, sp, #112
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    // id, issue_id, author, text, created_at
    ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_id
    bl sh_str_eq_c
    cbz x0, 32f
    mov x0, x19
    mov x1, x20
    add x2, sp, #112
    bl nd_read_num
    cbz x0, 90f
    mov x19, x0
    add x0, sp, #112
    mov x1, #63
    bl nd_fits
    cbz x0, 90f
    // Parse signed decimal from [sp, #112..127] into NDC_ID
    ldp x9, x10, [sp, #112]
    mov x11, #0                     // neg
    ldrb w12, [x9]
    cmp w12, #'-'
    b.ne 311f
    mov x11, #1
    add x9, x9, #1
    sub x10, x10, #1
311:
    mov x12, #0
    mov x13, #10
312:
    cbz x10, 313f
    ldrb w14, [x9], #1
    sub x10, x10, #1
    sub w14, w14, #'0'
    madd x12, x12, x13, x14
    b 312b
313:
    cbz x11, 314f
    neg x12, x12
314:
    str x12, [x27, #NDC_ID]
    b 36f
32: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_cmt_iid
    bl sh_str_eq_c
    cbz x0, 33f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDC_ISSUE_ID
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    b 36f
33: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_cmt_auth
    bl sh_str_eq_c
    cbz x0, 34f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDC_AUTHOR
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    b 36f
34: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_cmt_txt
    bl sh_str_eq_c
    cbz x0, 35f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDC_TEXT
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    b 36f
35: ldp x0, x1, [sp, #112]
    ADDR x2, nd_k_created_at
    bl sh_str_eq_c
    cbz x0, 355f
    mov x0, x19
    mov x1, x20
    add x2, x27, #NDC_DATE_STR
    mov x3, #0
    bl nd_read_date
    cbz x0, 90f
    mov x19, x0
    b 36f
355:
    mov x0, x19
    mov x1, x20
    bl nd_skip_val
    cbz x0, 90f
    mov x19, x0
36: mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 38f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 31b
38: cmp w9, #'}'
    b.ne 90f
39: add x19, x19, #1
    add x25, x25, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 40f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 2b
40: cmp w9, #']'
    b.ne 90f
    add x19, x19, #1
    ldp x9, x10, [sp, #96]
    str x23, [x9]
    str x25, [x10]
    mov x0, x19
    b 99f
90: mov x0, #0
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// nd_parse_row(x0 = line_p, x1 = line_n, x2 = ND_ROW *row) -> 0 ok, 1 parse err, NOT_MINE unhandled
.p2align 2
nd_parse_row:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // row (already zeroed by arena_alloc)
    mov w9, #2
    str w9, [x21, #NDR_PRIO]        // default priority = 2
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq 50f
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #80                 // key STR
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne 90f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    // Lookup key in nd_fields
    ADDR x22, nd_fields
2:  ldr x2, [x22]
    cbz x2, 30f                     // unknown key -> skip
    ldp x0, x1, [sp, #80]
    bl sh_str_eq_c
    cbnz x0, 3f
    add x22, x22, #16
    b 2b
3:  ldr w23, [x22, #8]              // kind
    ldr w24, [x22, #12]             // off/bit
    // Handle `null` value for any optional field (except required id/title/created_at/updated_at -> err)
    mov x0, x19
    mov x1, x20
    bl nd_is_null
    cbz x0, 4f
    mov x19, x0
    // Reject null on required fields
    cmp w23, #NDK_CDATE
    b.eq 90f
    cmp w23, #NDK_STR
    b.ne 40f
    cbz w24, 90f                    // NDR_ID
    cmp w24, #NDR_TITLE
    b.eq 90f
    b 40f
4:  cmp w23, #NDK_STR
    b.ne 10f
    mov x0, x19
    mov x1, x20
    add x2, x21, x24
    bl nd_read_str
    cbz x0, 90f
    mov x19, x0
    b 40f
10: cmp w23, #NDK_DATE
    b.ne 11f
    mov x0, x19
    mov x1, x20
    add x2, x21, x24
    mov x3, #0
    bl nd_read_date
    cbz x0, 90f
    mov x19, x0
    b 40f
11: cmp w23, #NDK_CDATE
    b.ne 12f
    mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_CREATED_AT
    add x3, x21, #NDR_CREATED_SEC
    bl nd_read_date
    cbz x0, 90f
    mov x19, x0
    b 40f
12: cmp w23, #NDK_DDATE
    b.ne 13f
    mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_DEFER_UNTIL
    add x3, x21, #NDR_DEFER_SEC
    bl nd_read_date
    cbz x0, 90f
    mov x19, x0
    b 40f
13: cmp w23, #NDK_NUM
    b.ne 14f
    mov x0, x19
    mov x1, x20
    add x2, x21, x24
    bl nd_read_num
    cbz x0, 90f
    mov x19, x0
    add x0, x21, x24
    mov x1, #31
    bl nd_fits
    cbz x0, 90f
    b 40f
14: cmp w23, #NDK_PRIO
    b.ne 15f
    mov x0, x19
    mov x1, x20
    add x2, sp, #96
    bl nd_read_num
    cbz x0, 90f
    mov x19, x0
    ldp x9, x10, [sp, #96]
    ldrb w11, [x9]
    cmp w11, #'-'
    b.eq 90f
    mov x12, #0
    mov x13, #10
141:
    cbz x10, 142f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w11, w11, #'0'
    madd x12, x12, x13, x11
    lsr x11, x12, #31
    cbnz x11, 90f
    b 141b
142:
    str w12, [x21, #NDR_PRIO]
    b 40f
15: cmp w23, #NDK_BOOL
    b.ne 16f
    // true or false
    add x9, x19, #4
    cmp x9, x20
    b.hi 152f
    ldrb w10, [x19]
    cmp w10, #'t'
    b.ne 152f
    ldrb w10, [x19, #1]
    cmp w10, #'r'
    b.ne 90f
    ldrb w10, [x19, #2]
    cmp w10, #'u'
    b.ne 90f
    ldrb w10, [x19, #3]
    cmp w10, #'e'
    b.ne 90f
    mov x19, x9
    ldr w11, [x21, #NDR_FLAGS]
    orr w11, w11, w24
    str w11, [x21, #NDR_FLAGS]
    b 40f
152:
    add x9, x19, #5
    cmp x9, x20
    b.hi 90f
    ldrb w10, [x19]
    cmp w10, #'f'
    b.ne 90f
    ldrb w10, [x19, #1]
    cmp w10, #'a'
    b.ne 90f
    ldrb w10, [x19, #2]
    cmp w10, #'l'
    b.ne 90f
    ldrb w10, [x19, #3]
    cmp w10, #'s'
    b.ne 90f
    ldrb w10, [x19, #4]
    cmp w10, #'e'
    b.ne 90f
    mov x19, x9
    ldr w11, [x21, #NDR_FLAGS]
    and w10, w24, #32
    orr w11, w11, w10
    str w11, [x21, #NDR_FLAGS]
    b 40f
16: cmp w23, #NDK_LABELS
    b.ne 17f
    mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_LABELS_P
    add x3, x21, #NDR_NLABELS
    bl nd_read_str_arr
    cbz x0, 90f
    mov x19, x0
    b 40f
17: cmp w23, #NDK_GATES
    b.ne 18f
    mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_GATES_P
    add x3, x21, #NDR_NGATES
    bl nd_read_str_arr
    cbz x0, 90f
    mov x19, x0
    ldr w9, [x21, #NDR_FLAGS]
    orr w9, w9, #16                 // has_gates
    str w9, [x21, #NDR_FLAGS]
    b 40f
18: cmp w23, #NDK_DEPS
    b.ne 19f
    mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_DEPS_P
    add x3, x21, #NDR_NDEPS
    bl nd_read_deps
    tbnz x0, #63, 95f
    cbz x0, 90f
    mov x19, x0
    b 40f
19: mov x0, x19
    mov x1, x20
    add x2, x21, #NDR_CMTS_P
    add x3, x21, #NDR_NCMTS
    bl nd_read_cmts
    cbz x0, 90f
    mov x19, x0
    b 40f
30: mov x0, x19
    mov x1, x20
    bl nd_skip_val
    cbz x0, 90f
    mov x19, x0
40: mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 90f
    ldrb w9, [x19]
    cmp w9, #','
    b.ne 45f
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    mov x19, x0
    b 1b
45: cmp w9, #'}'
    b.ne 90f
50: add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl nd_skip_ws
    cmp x0, x20
    b.ne 90f                        // trailing chars
    // Verify required fields: id, title, created_at, updated_at
    ldr x9, [x21, #NDR_ID]
    cbz x9, 90f
    ldr x9, [x21, #NDR_TITLE]
    cbz x9, 90f
    ldr x9, [x21, #NDR_CREATED_AT]
    cbz x9, 90f
    ldr x9, [x21, #NDR_UPDATED_AT]
    cbz x9, 90f
    // Normalize status: default "open", ASCII lower, "inprogress" -> "in_progress"
    ldp x0, x1, [x21, #NDR_STATUS]
    cbnz x0, 53f                    // an empty one stays empty
    ADDR x9, str_open
    mov x10, #4
    stp x9, x10, [x21, #NDR_STATUS]
    b 55f
53: add x2, x21, #NDR_STATUS
    bl nd_ascii_lower_str
    cbnz x0, 95f
    ldp x0, x1, [x21, #NDR_STATUS]
    ADDR x2, nd_str_inprog
    bl sh_str_eq_c
    cbz x0, 55f
    ADDR x9, str_in_prog
    mov x10, #11
    stp x9, x10, [x21, #NDR_STATUS]
55: // Normalize issue_type: default "task", ASCII lower
    ldp x0, x1, [x21, #NDR_TYPE]
    cbnz x0, 57f
    ADDR x9, lit_task
    mov x10, #4
    stp x9, x10, [x21, #NDR_TYPE]
    b 60f
57: add x2, x21, #NDR_TYPE
    bl nd_ascii_lower_str
    cbnz x0, 95f
60: mov x0, #0
    b 99f
90: mov x0, #1
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// nd_parse_file(x0 = file_p, x1 = file_n, x2 = ND_ROW **rows_out, x3 = u64 *nrows_out) -> 0 ok, 1 err, NOT_MINE
.p2align 2
nd_parse_file:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    stp x2, x3, [sp, #96]           // rows_out, nrows_out
    // Validate UTF-8
    bl SYM(k_utf8)
    cbz x0, 90f
    // Count newlines for upper bound on rows
    mov x21, #1                     // max_rows = 1 + newlines
    mov x9, x19
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x9], #1
    cmp w10, #10
    cinc x21, x21, eq
    b 1b
2:  mov x9, #NDR_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // rows array
    mov x23, #0                     // nrows
3:  cmp x19, x20
    b.hs 80f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x24, x19                    // line_p
    mov x25, x0                     // line_n
    add x19, x19, x0
    cmp x19, x20
    b.hs 35f
    add x19, x19, #1                // skip '\n'
35: // Skip blank lines (ASCII ws only; non-ASCII ws -> NOT_MINE)
    mov x0, x24
    add x1, x24, x25
    bl nd_skip_ws
    add x9, x24, x25
    cmp x0, x9
    b.hs 3b
    mov x9, #NDR_SIZE
    madd x26, x23, x9, x22          // &rows[nrows]
    mov x0, x24
    mov x1, x25
    mov x2, x26
    bl nd_parse_row
    tbnz x0, #63, 95f
    cbnz x0, 90f
    // Check duplicate exact id among 0..nrows-1
    mov x27, #0
4:  cmp x27, x23
    b.hs 5f
    mov x9, #NDR_SIZE
    madd x28, x27, x9, x22
    ldp x0, x9, [x28, #NDR_ID]
    ldp x1, x10, [x26, #NDR_ID]
    cmp x9, x10
    b.ne 45f
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, 90f                    // duplicate id -> err
45: add x27, x27, #1
    b 4b
5:  add x23, x23, #1
    b 3b
80: ldp x9, x10, [sp, #96]
    str x22, [x9]
    str x23, [x10]
    mov x0, #0
    b 99f
90: mov x0, #1
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// nd_find_exact(x0 = rows, x1 = nrows, x2 = id_p, x3 = id_n) -> index (0..nrows-1) or -1
.p2align 2
nd_find_exact:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    mov x9, #NDR_SIZE
    madd x10, x23, x9, x19
    ldp x0, x11, [x10, #NDR_ID]
    cmp x11, x22
    b.ne 2f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 8f
2:  add x23, x23, #1
    b 1b
8:  mov x0, x23
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_direct(x0 = rows, x1 = nrows, x2 = prefix STR *, x3 = raw C str) -> the index or -1: br first tries every word as a whole id, where one
// without '-' gets the prefix, also if there is an issue with just that id. Only when one of the words fails does it resolve them (direct_jsonl_target_ids)
.p2align 2
nd_direct:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x23, x2
    mov x0, x3
    add x1, sp, #64
    add x2, sp, #80
    bl sh_trim_ascii_lower
    ldp x21, x22, [sp, #80]
    cbz x22, 8f
    mov x9, #0
1:  ldrb w10, [x21, x9]
    cmp w10, #'-'
    b.eq 5f
    add x9, x9, #1
    cmp x9, x22
    b.lo 1b
    ldr x9, [x23, #8]
    add x0, x9, x22
    add x0, x0, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [x23]
    mov x11, x0
    cbz x10, 3f
2:  ldrb w12, [x9], #1
    strb w12, [x11], #1
    subs x10, x10, #1
    b.ne 2b
3:  mov w12, #'-'
    strb w12, [x11], #1
    mov x10, x22
4:  ldrb w12, [x21], #1
    strb w12, [x11], #1
    subs x10, x10, #1
    b.ne 4b
    ldr x9, [x23, #8]
    mov x21, x0
    add x22, x22, x9
    add x22, x22, #1
5:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl nd_find_exact
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// nd_resolve_one(x0 = rows, x1 = nrows, x2 = pfx STR*, x3 = raw C str, x4 = idx_out*,
//                x5 = err_trimmed STR*, x6 = ambig_out STR***, x7 = ambig_cnt*)
// Returns 0=found, 1=not_found, 2=ambiguous, 3=empty, NOT_MINE
.p2align 2
nd_resolve_one:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = norm STR
    // [sp, #112]      = pfx STR*
    // [sp, #120]      = idx_out*
    // [sp, #128]      = ambig_out*
    // [sp, #136]      = ambig_cnt*
    // [sp, #144..183] = partial match temps (pfx_with_dash_len, search_base STR, search_child STR, has_child)
    mov x19, x0                     // rows
    mov x20, x1                     // nrows
    stp x2, x4, [sp, #112]
    stp x6, x7, [sp, #128]
    mov x0, x3                      // raw
    mov x1, x5                      // err_trimmed
    add x2, sp, #96                 // norm
    bl sh_trim_ascii_lower
    cmn x0, #1
    b.eq 95f
    ldp x21, x22, [sp, #96]         // norm.p, norm.n
    cbnz x22, 1f
    mov x0, #3                      // empty -> INVALID_ID
    b 99f
1:  // 1. Exact match with lowered norm
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl nd_find_exact
    tbz x0, #63, 70f
10: // 3. If no '-' in norm and default_prefix non-empty: try prefix + '-' + norm
    mov x9, #0
11: cmp x9, x22
    b.hs 12f
    ldrb w10, [x21, x9]
    cmp w10, #'-'
    b.eq 20f
    add x9, x9, #1
    b 11b
12: ldr x9, [sp, #112]
    ldp x25, x26, [x9]              // pfx.p, pfx.n
    cbz x26, 20f
    add x27, x26, #1
    add x27, x27, x22
    mov x0, x27
    bl SYM(arena_alloc)
    mov x28, x0                     // with_pfx
    mov x9, #0
13: cmp x9, x26
    b.hs 14f
    ldrb w10, [x25, x9]
    strb w10, [x28, x9]
    add x9, x9, #1
    b 13b
14: mov w10, #'-'
    strb w10, [x28, x26]
    add x11, x26, #1
    mov x9, #0
15: cmp x9, x22
    b.hs 16f
    ldrb w10, [x21, x9]
    strb w10, [x28, x11]
    add x11, x11, #1
    add x9, x9, #1
    b 15b
16: mov x0, x19
    mov x1, x20
    mov x2, x28
    mov x3, x27
    bl nd_find_exact
    tbz x0, #63, 70f

20: // 4. Partial / child ID match (exact resolve_one_id logic)
    // Find last '-' in norm
    mov x9, x22
21: cbz x9, 22f
    sub x9, x9, #1
    ldrb w10, [x21, x9]
    cmp w10, #'-'
    b.ne 21b
    cbz x9, 22f
    add x10, x9, #1                 // pfx_with_dash_len
    str x10, [sp, #144]
    add x25, x21, x10               // hash_pat.p
    sub x26, x22, x10               // hash_pat.n
    b 23f
22: str xzr, [sp, #144]
    mov x25, x21
    mov x26, x22
23: cbz x26, 80f                    // empty hash_pat -> not found
    // Split hash_pat on first '.'
    mov x9, #0
24: cmp x9, x26
    b.hs 25f
    ldrb w10, [x25, x9]
    cmp w10, #'.'
    b.eq 26f
    add x9, x9, #1
    b 24b
25: stp x25, x26, [sp, #152]        // search_base
    stp xzr, xzr, [sp, #168]        // search_child
    str xzr, [sp, #184]             // has_child = 0
    b 27f
26: stp x25, x9, [sp, #152]
    add x10, x25, x9
    add x10, x10, #1
    sub x11, x26, x9
    sub x11, x11, #1
    stp x10, x11, [sp, #168]
    mov x12, #1
    str x12, [sp, #184]
27: // Allocate matches array (STR*[nrows] + idx[nrows])
    lsl x0, x20, #3
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x25, x0                     // matches STR**
    mov x26, #0                     // match_cnt
    mov x27, #-1                    // last matched row idx
    mov x23, #0
30: cmp x23, x20
    b.hs 50f
    mov x9, #NDR_SIZE
    madd x24, x23, x9, x19          // row*
    ldp x10, x11, [x24, #NDR_ID]    // the stored bytes: br lowers only what was typed
    mov x12, x11
31: cbz x12, 39f
    sub x12, x12, #1
    ldrb w13, [x10, x12]
    cmp w13, #'-'
    b.ne 31b
    cbz x12, 39f
    add x13, x12, #1
    cmp x13, x11
    b.hs 39f
    // Check prefix if pfx_with_dash_len > 0
    ldr x14, [sp, #144]
    cbz x14, 33f
    cmp x11, x14
    b.lo 39f
    mov x15, #0
32: cmp x15, x14
    b.hs 33f
    ldrb w0, [x10, x15]
    ldrb w1, [x21, x15]
    cmp w0, w1
    b.ne 39f
    add x15, x15, #1
    b 32b
33: // rem = cand[d+1..cand_len]
    add x14, x10, x13
    sub x15, x11, x13
    // Find first '.' in rem
    mov x9, #0
34: cmp x9, x15
    b.hs 35f
    ldrb w0, [x14, x9]
    cmp w0, #'.'
    b.eq 35f
    add x9, x9, #1
    b 34b
35: mov x28, x9                     // dot offset (preserved across nothing, local!)
    ldr x0, [sp, #184]              // has_child
    cbz x0, 37f
    cmp x28, x15
    b.hs 39f
    add x0, x14, x28
    add x0, x0, #1
    sub x1, x15, x28
    sub x1, x1, #1
    ldp x2, x3, [sp, #168]
    cmp x1, x3
    b.ne 39f
    mov x4, #0
36: cmp x4, x1
    b.hs 37f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 39f
    add x4, x4, #1
    b 36b
37: ldp x0, x1, [sp, #152]          // search_base
    mov x2, x14
    mov x3, x28
    bl sh_contains
    cbz x0, 39f
    // Matched!
    str x24, [x25, x26, lsl #3]     // &row->id (offset 0 == NDR_ID)
    add x26, x26, #1
    mov x27, x23
39: add x23, x23, #1
    b 30b

50: cbz x26, 80f
    cmp x26, #1
    b.ne 55f
    mov x0, x27
    b 70f
55: // Ambiguous: sort matches by k_compare
    mov x0, x25
    mov x1, x26
    ADDR x2, sh_cmp_str
    bl sh_mergesort
    ldp x9, x10, [sp, #128]
    str x25, [x9]
    str x26, [x10]
    mov x0, #2
    b 99f
70: ldr x9, [sp, #120]
    str x0, [x9]
    mov x0, #0
    b 99f
80: mov x0, #1
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// title_missing: nd_format_missing_title for others
FN(title_missing)
    b nd_format_missing_title
END(title_missing)

// nd_format_missing_title(x0 = id_p, x1 = id_n, x2 = STR *out): "[missing issue: <id>]"
.p2align 2
nd_format_missing_title:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x16, #nd_lit_miss1_len
    add x0, x20, x16
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x16, #nd_lit_miss1_len
    add x10, x20, x16
    add x10, x10, #1
    stp x0, x10, [x21]
    ADDR x11, nd_lit_miss1
    mov x12, #0
1:  cmp x12, x16
    b.hs 2f
    ldrb w13, [x11, x12]
    strb w13, [x0, x12]
    add x12, x12, #1
    b 1b
2:  add x11, x0, x16
    mov x12, #0
3:  cmp x12, x20
    b.hs 4f
    ldrb w13, [x19, x12]
    strb w13, [x11, x12]
    add x12, x12, #1
    b 3b
4:  mov w13, #']'
    strb w13, [x11, x20]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_build_ties(x0 = rows, x1 = nrows, x2 = target_idx, x3 = is_out, x4 = TIES *out)
// Populates TIES (with TI_EXT=0 for sort_dep_metas order) and TS_PARENT (last parent-child dep).
.p2align 2
nd_build_ties:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // rows
    mov x20, x1                     // nrows
    mov x21, x2                     // target_idx
    mov x22, x4                     // TIES *out
    stp xzr, xzr, [x22, #TS_ITEMS]
    stp xzr, xzr, [x22, #TS_PARENT]
    mov x9, #NDR_SIZE
    madd x23, x21, x9, x19          // target row*
    cbz x3, 40f

    // ---- Outgoing dependencies ----
    ldr x24, [x23, #NDR_DEPS_P]
    ldr x25, [x23, #NDR_NDEPS]
    cbz x25, 99f
    mov x9, #TI_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // TIE_ITEM[]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // TIE_ITEM*[]
    mov x28, #0                     // idx
1:  cmp x28, x25
    b.hs 80f
    add x21, x24, x28, lsl #6       // dep* (NDD_SIZE == 64)
    mov x9, #TI_SIZE
    madd x10, x28, x9, x26
    str x10, [x27, x28, lsl #3]
    str x10, [sp, #96]              // cur TIE_ITEM*
    // Check parent-child -> update TS_PARENT (keeps LAST one!)
    ldp x0, x1, [x21, #NDD_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 2f
    ldp x9, x10, [x21, #NDD_TARGET]
    stp x9, x10, [x22, #TS_PARENT]
2:  // Fill TI_TYPE, TI_EXT=0, TI_ORIG=idx
    ldr x10, [sp, #96]
    ldp x9, x11, [x21, #NDD_TYPE]
    stp x9, x11, [x10, #TI_TYPE]
    str wzr, [x10, #TI_EXT]
    str w28, [x10, #TI_ORIG]
    // Look up dep.target in rows
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [x21, #NDD_TARGET]
    bl nd_find_exact
    tbnz x0, #63, 3f
    mov x9, #NDR_SIZE
    madd x11, x0, x9, x19           // target row*
    ldr x10, [sp, #96]
    ldp x12, x13, [x11, #NDR_ID]
    stp x12, x13, [x10, #TI_ID]
    ldp x12, x13, [x11, #NDR_TITLE]
    stp x12, x13, [x10, #TI_TITLE]
    ldp x12, x13, [x11, #NDR_STATUS]
    stp x12, x13, [x10, #TI_STATUS]
    ldr w12, [x11, #NDR_PRIO]
    str w12, [x10, #TI_PRIO]
    ldr x12, [x11, #NDR_CREATED_SEC]
    str x12, [x10, #TI_SEC]
    ldr w12, [x11, #NDR_CREATED_NS]
    str w12, [x10, #TI_NS]
    b 9f
3:  // Not found in rows: external: or [missing issue: ...]
    ldr x10, [sp, #96]
    ldp x12, x13, [x21, #NDD_TARGET]
    stp x12, x13, [x10, #TI_ID]
    mov w14, #2
    str w14, [x10, #TI_PRIO]
    ldr x14, [x21, #NDD_SEC]
    str x14, [x10, #TI_SEC]
    ldr w14, [x21, #NDD_NS]
    str w14, [x10, #TI_NS]
    // Check starts_with("external:")
    cmp x13, #9
    b.lo 4f
    mov x0, x12
    ADDR x1, str_external
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 4f
    ldr x10, [sp, #96]
    ldp x0, x1, [x21, #NDD_TARGET]
    add x2, x10, #TI_TITLE
    add x3, x10, #TI_STATUS
    bl SYM(project_title)
    b 9f
4:  ldr x10, [sp, #96]
    ADDR x12, str_tombstone
    mov x13, #9
    stp x12, x13, [x10, #TI_STATUS]
    ldp x0, x1, [x21, #NDD_TARGET]
    add x2, x10, #TI_TITLE
    bl nd_format_missing_title
9:  add x28, x28, #1
    b 1b

40: // ---- Incoming dependents (scan all rows' deps for target == row.id) ----
    // First count matches
    mov x25, #0                     // count
    mov x24, #0                     // r_idx
41: cmp x24, x20
    b.hs 45f
    mov x9, #NDR_SIZE
    madd x26, x24, x9, x19          // cand row*
    ldr x27, [x26, #NDR_DEPS_P]
    ldr x28, [x26, #NDR_NDEPS]
    mov x21, #0
42: cmp x21, x28
    b.hs 44f
    add x9, x27, x21, lsl #6
    ldp x0, x10, [x9, #NDD_TARGET]
    ldp x1, x11, [x23, #NDR_ID]
    cmp x10, x11
    b.ne 43f
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, 43f
    add x25, x25, #1
43: add x21, x21, #1
    b 42b
44: add x24, x24, #1
    b 41b
45: cbz x25, 99f
    mov x9, #TI_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // TIE_ITEM[]
    lsl x0, x25, #3
    bl SYM(arena_alloc)
    mov x27, x0                     // TIE_ITEM*[]
    str xzr, [sp, #96]              // out_idx = 0
    mov x24, #0                     // r_idx
46: cmp x24, x20
    b.hs 80f
    mov x9, #NDR_SIZE
    madd x28, x24, x9, x19          // cand row*
    ldr x21, [x28, #NDR_NDEPS]
    str x21, [sp, #104]             // cand ndeps
    mov x21, #0                     // d_idx
47: ldr x9, [sp, #104]
    cmp x21, x9
    b.hs 49f
    ldr x10, [x28, #NDR_DEPS_P]
    add x10, x10, x21, lsl #6
    ldp x0, x11, [x10, #NDD_TARGET]
    ldp x1, x12, [x23, #NDR_ID]
    cmp x11, x12
    b.ne 48f
    mov x2, x11
    bl SYM(k_equal)
    cbz x0, 48f
    ldr x9, [sp, #96]
    mov x10, #TI_SIZE
    madd x11, x9, x10, x26          // cur TIE_ITEM*
    str x11, [x27, x9, lsl #3]
    str w9, [x11, #TI_ORIG]
    add x9, x9, #1
    str x9, [sp, #96]
    str wzr, [x11, #TI_EXT]
    ldp x12, x13, [x28, #NDR_ID]
    stp x12, x13, [x11, #TI_ID]
    ldp x12, x13, [x28, #NDR_TITLE]
    stp x12, x13, [x11, #TI_TITLE]
    ldp x12, x13, [x28, #NDR_STATUS]
    stp x12, x13, [x11, #TI_STATUS]
    ldr w12, [x28, #NDR_PRIO]
    str w12, [x11, #TI_PRIO]
    ldr x12, [x28, #NDR_CREATED_SEC]
    str x12, [x11, #TI_SEC]
    ldr w12, [x28, #NDR_CREATED_NS]
    str w12, [x11, #TI_NS]
    ldr x10, [x28, #NDR_DEPS_P]
    add x10, x10, x21, lsl #6
    ldp x12, x13, [x10, #NDD_TYPE]
    stp x12, x13, [x11, #TI_TYPE]
48: add x21, x21, #1
    b 47b
49: add x24, x24, #1
    b 46b

80: // Sort x27[0..x25] with sh_cmp_tie and store into TIES
    mov x0, x27
    mov x1, x25
    ADDR x2, sh_cmp_tie
    bl sh_mergesort
    stp x27, x25, [x22, #TS_ITEMS]
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// Helper macro for nd_json_one: emit optional STR field if p != 0
.macro NDJ_OPT label, off
    ldp x0, x1, [x20, #\off]
    cbz x0, 899\@f
    SAY \label
    ldp x0, x1, [x20, #\off]
    bl SYM(out_quoted)
899\@:
.endm

// nd_json_one(x0 = SW *, x1 = rows, x2 = nrows, x3 = target_idx) -> 0
.p2align 2
nd_json_one:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x1, x2, [sp, #64]           // save rows, nrows for nd_collect_inh
    str x3, [sp, #80]               // save target_idx
    mov x19, x0                     // sw
    mov x21, x1                     // rows
    mov x22, x2                     // nrows
    mov x23, x3                     // target_idx
    mov x9, #NDR_SIZE
    madd x20, x23, x9, x21          // row*

    // Gather ties & tasks
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #1
    add x4, x19, #SW_OUT
    bl nd_build_ties
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, x19, #SW_IN
    bl nd_build_ties
    stp xzr, xzr, [x19, #SW_TASKS]
    ldp x0, x1, [x20, #NDR_AC]
    cbz x1, 1f
    add x2, x19, #SW_TASKS
    add x3, x19, #(SW_TASKS + 8)
    bl sh_tasks
1:  // Emit fields in exact push_no_db_fields_relaxed order
    SAY ndj_id
    ldp x0, x1, [x20, #NDR_ID]
    bl SYM(out_quoted)
    SAY ndj_title
    ldp x0, x1, [x20, #NDR_TITLE]
    bl SYM(out_quoted)
    NDJ_OPT ndj_desc, NDR_DESC
    NDJ_OPT ndj_design, NDR_DESIGN
    NDJ_OPT ndj_ac, NDR_AC
    NDJ_OPT ndj_prereq, NDR_PREREQ
    NDJ_OPT ndj_notes, NDR_NOTES
    SAY ndj_status
    ldp x0, x1, [x20, #NDR_STATUS]
    bl SYM(out_quoted)
    SAY ndj_prio
    ldr w0, [x20, #NDR_PRIO]
    bl SYM(out_u64)
    SAY ndj_type
    ldp x0, x1, [x20, #NDR_TYPE]
    bl SYM(out_quoted)
    NDJ_OPT ndj_assignee, NDR_ASSIGNEE
    NDJ_OPT ndj_owner, NDR_OWNER
    ldr x9, [x20, #NDR_EST_P]
    cbz x9, 2f
    SAY ndj_est
    ldr x0, [x20, #NDR_EST_P]
    ldr x1, [x20, #NDR_EST_N]
    bl SYM(out_bytes)
2:  SAY ndj_created
    ldp x0, x1, [x20, #NDR_CREATED_AT]
    bl SYM(out_quoted)
    NDJ_OPT ndj_cr_by, NDR_CREATED_BY
    SAY ndj_updated
    ldp x0, x1, [x20, #NDR_UPDATED_AT]
    bl SYM(out_quoted)
    NDJ_OPT ndj_closed, NDR_CLOSED_AT
    NDJ_OPT ndj_cl_rsn, NDR_CLOSE_REASON
    NDJ_OPT ndj_cl_sess, NDR_CLOSED_SESS
    ldr w9, [x20, #NDR_FLAGS]
    tbz w9, #5, 25f
    tbz w9, #3, 24f
    SAY ndj_bypass
    b 25f
24: SAY ndj_bypass_no
25: NDJ_OPT ndj_byp_rsn, NDR_BYPASS_RSN
    ldr w9, [x20, #NDR_FLAGS]
    tbz w9, #4, 4f
    SAY ndj_gates
    ldr x21, [x20, #NDR_GATES_P]
    ldr x22, [x20, #NDR_NGATES]
    mov x23, #0
3:  cmp x23, x22
    b.hs 35f
    cbz x23, 31f
    SAY lit_comma
31: add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 3b
35: SAY nd_lit_rbrack
4:  NDJ_OPT ndj_due, NDR_DUE_AT
    NDJ_OPT ndj_defer, NDR_DEFER_UNTIL
    NDJ_OPT ndj_ext_ref, NDR_EXT_REF
    NDJ_OPT ndj_src_sys, NDR_SRC_SYS
    NDJ_OPT ndj_src_repo, NDR_SRC_REPO
    NDJ_OPT ndj_src_path, NDR_SRC_PATH
    NDJ_OPT ndj_agent_ctx, NDR_AGENT_CTX
    NDJ_OPT ndj_del_at, NDR_DELETED_AT
    NDJ_OPT ndj_del_by, NDR_DELETED_BY
    NDJ_OPT ndj_del_rsn, NDR_DEL_REASON
    NDJ_OPT ndj_orig_type, NDR_ORIG_TYPE
    SAY ndj_comp_lvl
    ldr x0, [x20, #NDR_COMP_P]
    cbz x0, 5f
    ldr x1, [x20, #NDR_COMP_N]
    bl SYM(out_bytes)
    b 55f
5:  SAY nd_lit_zero
55: NDJ_OPT ndj_comp_at, NDR_COMP_AT
    NDJ_OPT ndj_comp_com, NDR_COMP_COMMIT
    ldr x9, [x20, #NDR_OSZ_P]
    cbz x9, 6f
    SAY ndj_orig_sz
    ldr x0, [x20, #NDR_OSZ_P]
    ldr x1, [x20, #NDR_OSZ_N]
    bl SYM(out_bytes)
6:  NDJ_OPT ndj_sender, NDR_SENDER
    ldr w9, [x20, #NDR_FLAGS]
    tbz w9, #0, 61f
    SAY ndj_eph
61: ldr w9, [x20, #NDR_FLAGS]
    tbz w9, #1, 62f
    SAY ndj_pinned
62: ldr w9, [x20, #NDR_FLAGS]
    tbz w9, #2, 63f
    SAY ndj_tmpl
63: // Labels (raw order)
    ldr x22, [x20, #NDR_NLABELS]
    cbz x22, 7f
    ldr x21, [x20, #NDR_LABELS_P]
    SAY ndj_labels
    mov x23, #0
64: cmp x23, x22
    b.hs 65f
    cbz x23, 645f
    SAY lit_comma
645:
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    b 64b
65: SAY nd_lit_rbrack
7:  // Dependencies & Dependents
    ADDR x0, jn_dependencies
    add x1, x19, #SW_OUT
    bl sh_json_ties
    ADDR x0, jn_dependents
    add x1, x19, #SW_IN
    bl sh_json_ties
    // Comments (raw JSONL order, defaulting issue_id when empty)
    ldr x22, [x20, #NDR_NCMTS]
    cbz x22, 8f
    ldr x21, [x20, #NDR_CMTS_P]
    ADDR x0, jn_comments
    mov x23, #0
71: bl sh_name
    mov x9, #NDC_SIZE
    madd x24, x23, x9, x21          // cmt*
    ldr x0, [x24, #NDC_ID]
    bl SYM(out_i64)
    ADDR x0, jn_issue
    bl sh_name
    ldp x0, x1, [x24, #NDC_ISSUE_ID]
    cbnz x1, 72f
    ldp x0, x1, [x20, #NDR_ID]
72: bl SYM(out_quoted)
    ADDR x0, jn_author
    bl sh_name
    ldp x0, x1, [x24, #NDC_AUTHOR]
    cbnz x0, 73f
    ADDR x0, str_empty_s
    mov x1, #0
73: bl SYM(out_quoted)
    ADDR x0, jn_text
    bl sh_name
    ldp x0, x1, [x24, #NDC_TEXT]
    cbnz x0, 74f
    ADDR x0, str_empty_s
    mov x1, #0
74: bl SYM(out_quoted)
    ADDR x0, jn_created
    bl sh_name
    ldp x0, x1, [x24, #NDC_DATE_STR]
    bl SYM(out_quoted)
    add x23, x23, #1
    ADDR x0, jn_next_id
    cmp x23, x22
    b.lo 71b
    ADDR x0, jn_close_list
    bl sh_name
8:  // Parent (last parent-child) & acceptance_items (NO rollup in --no-db!)
    ldr x9, [x19, #(SW_OUT + TS_PARENT + 8)]
    cbz x9, 85f
    SHOWN jn_parent, x19, (SW_OUT + TS_PARENT)
85: ldp x0, x1, [x19, #SW_TASKS]
    bl sh_json_tasks
    ldr w9, [x19, #SW_INHERIT]
    cbz w9, 86f
    mov x0, x19
    ldp x1, x2, [sp, #64]           // saved rows, nrows
    ldr x3, [sp, #80]               // saved target_idx
    add x4, sp, #96                 // INH_BLK[2] (128 bytes)
    bl nd_collect_inh
    tbnz x0, #63, 89f
    mov x1, x0
    add x0, sp, #96
    bl sh_emit_inh_json
86: ADDR x0, jn_end
    bl sh_name
    mov x0, #0
    b 90f
89: mov x0, #NOT_MINE
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// nd_text_sec(x0 = SW *, x1 = p, x2 = n, x3 = heading_p, x4 = heading_n): 0 or NOT_MINE
.p2align 2
nd_text_sec:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x2, 8f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x3
    mov x1, x4
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    mov x2, x19
    bl sh_body
    cbnz x0, 9f
    SAY lit_nl
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// nd_text_one(x0 = SW *, x1 = rows, x2 = nrows, x3 = target_idx) -> 0 or NOT_MINE
.p2align 2
nd_text_one:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sw
    mov x21, x1                     // rows
    mov x22, x2                     // nrows
    mov x23, x3                     // target_idx
    mov x9, #NDR_SIZE
    madd x20, x23, x9, x21          // row*

    // Build ties first
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #1
    add x4, x19, #SW_OUT
    bl nd_build_ties
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, x19, #SW_IN
    bl nd_build_ties

    // Header: {icon} {id} · {title}   [● P{prio} · {STATUS}]\n
    ldp x0, x1, [x20, #NDR_STATUS]
    ldr w2, [x19, #SW_COLORED]
    bl sh_out_icon_col
    SAY lit_sp
    ldp x0, x1, [x20, #NDR_ID]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_dot_sep
    ldp x0, x1, [x20, #NDR_TITLE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_hdr_brack
    ldr w0, [x20, #NDR_PRIO]
    cmp w0, #4
    b.hi 95f
    ldr w1, [x19, #SW_COLORED]
    bl sh_out_prio_col
    SAY lit_dot_sep
    ldp x9, x10, [x20, #NDR_STATUS]
    stp x9, x10, [sp, #64]
    add x0, sp, #64
    bl sh_out_upper
    SAY lit_rbrack_n

    // Owner (honoring Some("")!) & Type
    SAY lit_owner
    ldp x0, x1, [x20, #NDR_OWNER]
    cbnz x0, 2f
    ldp x0, x1, [x19, #SW_USER]
2:  mov x2, #0
    bl SYM(out_clean)
    SAY lit_type_sep
    ldp x0, x1, [x20, #NDR_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl

    // Created & Updated
    SAY lit_created
    ldr x0, [x20, #NDR_CREATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_updated_sep
    ldr x0, [x20, #NDR_UPDATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_nl

    // Assignee (honoring Some("")!)
    ldp x0, x1, [x20, #NDR_ASSIGNEE]
    cbz x0, 3f
    SAY lit_assignee
    ldp x0, x1, [x20, #NDR_ASSIGNEE]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl

3:  // Labels (sanitized!)
    ldr x22, [x20, #NDR_NLABELS]
    cbz x22, 4f
    ldr x21, [x20, #NDR_LABELS_P]
    SAY lit_labels
    mov x23, #0
31: cmp x23, x22
    b.hs 32f
    cbz x23, 315f
    SAY lit_comma_sp
315:
    add x9, x21, x23, lsl #4
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    add x23, x23, #1
    b 31b
32: SAY lit_nl

4:  // Ref (only when non-empty)
    ldp x0, x1, [x20, #NDR_EXT_REF]
    cbz x1, 5f
    SAY lit_ref
    ldp x0, x1, [x20, #NDR_EXT_REF]
    mov x2, #0
    bl SYM(out_clean)
    SAY lit_nl

5:  // Due
    ldp x0, x1, [x20, #NDR_DUE_AT]
    cbz x0, 6f
    SAY lit_due
    ldr x0, [x20, #NDR_DUE_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_nl

6:  // Deferred until (with fractional countdown!)
    ldp x0, x1, [x20, #NDR_DEFER_UNTIL]
    cbz x0, 7f
    SAY lit_defer
    ldr x0, [x20, #NDR_DEFER_UNTIL]
    mov x1, #10
    bl SYM(out_bytes)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    tbnz x10, #63, 95f
    ldr x21, [x20, #NDR_DEFER_SEC]
    ldr w22, [x20, #NDR_DEFER_NS]
    mov w9, #0xca00                 // 1_000_000_000 (leap second -> NOT_MINE)
    movk w9, #0x3b9a, lsl #16
    cmp w22, w9
    b.hs 95f
    subs x21, x21, x10
    b.lt 67f
    b.gt 61f
    cmp x22, x11
    b.ls 67f
61: cmp x22, x11
    b.hs 62f
    sub x21, x21, #1
    add x22, x22, x9
62: sub x22, x22, x11
    mov x9, #0x5180
    movk x9, #0x1, lsl #16          // 86400
    udiv x23, x21, x9               // days
    msub x21, x23, x9, x21
    orr x21, x21, x22
    SAY lit_gate_in
    cbz x23, 64f
    cbz x21, 63f
    SAY lit_over
63: cmp x23, #1
    b.eq 65f
    mov x0, x23
    bl SYM(out_u64)
    SAY lit_days
    b 66f
64: SAY lit_under_day
    b 66f
65: SAY lit_one_day
66: SAY lit_rparen
67: SAY lit_nl

7:  // Estimate (positive integer > 0)
    ldr x9, [x20, #NDR_EST_P]
    cbz x9, 8f
    ldr x10, [x20, #NDR_EST_N]
    ldrb w11, [x9]
    cmp w11, #'-'
    b.eq 8f
    mov x21, #0
    mov x12, #10
71: cbz x10, 72f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w11, w11, #'0'
    madd x21, x21, x12, x11
    b 71b
72: cbz x21, 8f
    mov x10, #60
    udiv x22, x21, x10              // hrs
    msub x23, x22, x10, x21         // rem
    SAY lit_estimate
    cbz x22, 74f
    mov x0, x22
    bl SYM(out_u64)
    SAY lit_h
    cbz x23, 75f
    SAY lit_sp
74: mov x0, x23
    bl SYM(out_u64)
    SAY lit_m
75: SAY lit_nl

8:  // Closed (iff closed_at is present; close_reason honors Some("")!)
    ldp x0, x1, [x20, #NDR_CLOSED_AT]
    cbz x0, 9f
    SAY lit_closed_lbl
    ldr x0, [x20, #NDR_CLOSED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_sp_lparen
    ldp x0, x1, [x20, #NDR_CLOSE_REASON]
    cbnz x0, 81f
    ADDR x0, lit_closed_word
    mov x1, #lit_closed_word_len
81: mov x2, #0
    bl SYM(out_clean)
    SAY lit_rparen_nl

9:  // Description (honoring Some("")!)
    ldp x0, x1, [x20, #NDR_DESC]
    cbz x0, 10f
    SAY lit_nl
    ldp x0, x1, [x20, #NDR_DESC]
    mov x2, x19
    bl sh_body
    cbnz x0, 95f
    SAY lit_nl

10: // Design, Prerequisites, Acceptance Criteria, Notes (when non-empty)
    mov x0, x19
    ldp x1, x2, [x20, #NDR_DESIGN]
    ADDR x3, lit_sec_design
    mov x4, #lit_sec_design_len
    bl nd_text_sec
    cbnz x0, 95f
    mov x0, x19
    ldp x1, x2, [x20, #NDR_PREREQ]
    ADDR x3, lit_sec_prereq
    mov x4, #lit_sec_prereq_len
    bl nd_text_sec
    cbnz x0, 95f
    mov x0, x19
    ldp x1, x2, [x20, #NDR_AC]
    ADDR x3, lit_sec_ac
    mov x4, #lit_sec_ac_len
    bl nd_text_sec
    cbnz x0, 95f
    mov x0, x19
    ldp x1, x2, [x20, #NDR_NOTES]
    ADDR x3, lit_sec_notes
    mov x4, #lit_sec_notes_len
    bl nd_text_sec
    cbnz x0, 95f

    // Dependencies & Dependents
    add x0, x19, #SW_OUT
    ADDR x1, lit_sec_deps
    mov x2, #lit_sec_deps_len
    ADDR x3, lit_arr_out
    bl sh_text_ties
    add x0, x19, #SW_IN
    ADDR x1, lit_sec_depts
    mov x2, #lit_sec_depts_len
    ADDR x3, lit_arr_in
    bl sh_text_ties

    // Comments (raw order)
    ldr x22, [x20, #NDR_NCMTS]
    cbz x22, 80f
    ldr x21, [x20, #NDR_CMTS_P]
    SAY lit_sec_cmts
    mov x23, #0
11: cmp x23, x22
    b.hs 80f
    mov x9, #NDC_SIZE
    madd x24, x23, x9, x21
    SAY lit_cmt_open
    ldr x0, [x24, #NDC_DATE_STR]
    mov x1, #10
    bl SYM(out_bytes)
    SAY lit_sp
    ldr x0, [x24, #NDC_DATE_STR]
    add x0, x0, #11
    mov x1, #5
    bl SYM(out_bytes)
    SAY lit_utc
    SAY lit_cmt_mid
    ldp x0, x1, [x24, #NDC_AUTHOR]
    cbz x0, 12f
    mov x2, #0
    bl SYM(out_clean)
12: SAY lit_cmt_sep
    ldp x0, x1, [x24, #NDC_TEXT]
    cbz x0, 13f
    mov x2, x19
    bl sh_body
    cbnz x0, 95f
13: SAY lit_nl
    add x23, x23, #1
    b 11b

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// nd_panel_one(x0 = SW *, x1 = rows, x2 = nrows, x3 = target_idx) -> 0 or NOT_MINE
// Renders one `--no-db` issue as a rich TTY panel via sh_panel -> show_view.
.p2align 2
nd_panel_one:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sw
    mov x21, x1                     // rows
    mov x22, x2                     // nrows
    mov x23, x3                     // target_idx
    mov x9, #NDR_SIZE
    madd x20, x23, x9, x21          // row*

    // Build outgoing & incoming ties; --no-db has no rollup
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #1
    add x4, x19, #SW_OUT
    bl nd_build_ties
    mov x0, x21
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, x19, #SW_IN
    bl nd_build_ties
    stp xzr, xzr, [x19, #SW_COUNTS]

    // Build zeroed ISSUE in arena; fields 0..223 (ID..UPDATED_AT) share identical offsets in ND_ROW & ISSUE
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x24, x0                     // ISSUE*
    mov x9, #0
1:  cmp x9, #224
    b.hs 2f
    ldr x10, [x20, x9]
    str x10, [x24, x9]
    add x9, x9, #8
    b 1b
2:  ldr w9, [x20, #NDR_PRIO]
    str w9, [x24, #I_PRIORITY]
    ldr x9, [x20, #NDR_LABELS_P]
    str x9, [x24, #I_LABELS]
    ldr x9, [x20, #NDR_NLABELS]
    str w9, [x24, #I_NLABELS]

    // Copy comments (raw JSONL order) into COMMENT[]
    ldr x22, [x20, #NDR_NCMTS]
    cbz x22, 4f
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    str x0, [x24, #I_COMMENTS]
    str w22, [x24, #I_NCOMMENTS]
    ldr x21, [x20, #NDR_CMTS_P]     // src NDC*
    mov x23, x0                     // dst COMMENT*
3:  cbz x22, 4f
    ldp x9, x10, [x21, #NDC_AUTHOR]
    stp x9, x10, [x23, #C_AUTHOR]
    ldp x9, x10, [x21, #NDC_TEXT]
    stp x9, x10, [x23, #C_TEXT]
    ldp x9, x10, [x21, #NDC_DATE_STR]
    stp x9, x10, [x23, #C_CREATED_AT]
    add x21, x21, #NDC_SIZE
    add x23, x23, #COMMENT_SIZE
    sub x22, x22, #1
    b 3b

4:  mov x0, x19
    mov x1, x24
    bl sh_panel
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_run_no_db(x0 = SW *): complete `br show --no-db` handler. Returns exit status or NOT_MINE.
.p2align 2
sh_run_no_db:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = file STR
    // [sp, #112..127] = default_prefix STR
    // [sp, #128..143] = rows ptr / nrows
    mov x19, x0                     // sw
    ldr w9, [x19, #(SW_SETUP + SU_HAS_JSONL)]
    cbnz w9, 04f
    ldr w9, [x19, #(SW_LINE + L_NWORDS)]
    cbnz w9, 03f
    add x0, x19, #SW_SETUP
    add x1, sp, #112
    bl sh_read_last_touched
    tbnz x0, #63, 95f
    cbz x0, 56f
03: add x0, x19, #SW_SETUP
    bl sh_no_file_err
    b 99f
04: ldr x0, [x19, #(SW_SETUP + SU_JSONL)]
    add x1, sp, #96
    bl SYM(file_map)
    cbnz x0, 95f
    ldr w9, [x19, #(SW_LINE + L_NWORDS)]
    cbnz w9, 02f                    // `br` asks for the id before it reads the file
    add x0, x19, #SW_SETUP
    add x1, sp, #112
    bl sh_read_last_touched
    tbnz x0, #63, 95f
    cbz x0, 56f
02: add x0, x19, #SW_SETUP
    add x1, sp, #112
    bl SYM(jsonl_full_path)
    cbz x0, 0f
    ldp x9, x10, [x19, #(SW_SETUP + SU_JSONL)]
    stp x9, x10, [sp, #112]
0:  add x0, sp, #96
    add x1, sp, #112
    mov x2, #(2 | JE_CHECK)
    bl SYM(error_jsonl)             // what serde doesn't take isn't always what the quick reader doesn't take
    cbnz x0, 99f
    ldp x0, x1, [sp, #96]
    add x2, sp, #128
    add x3, sp, #136
    bl nd_parse_file
    cbnz x0, 95f

1:  bl SYM(setup_external_projects)
    cbz x0, 15f
    ldp x20, x21, [sp, #128]        // `br` asks another project's tracker if a link leads there
13: cbz x21, 15f
    ldr x22, [x20, #NDR_DEPS_P]
    ldr x23, [x20, #NDR_NDEPS]
14: cbz x23, 145f
    ldp x0, x1, [x22, #NDD_TARGET]
    bl SYM(id_is_external)
    cbnz x0, 146f
    add x22, x22, #NDD_SIZE
    sub x23, x23, #1
    b 14b
146: bl SYM(projects_known)
    add x0, x19, #SW_SETUP
    ADDR x1, SYM(cmd_show)
    bl SYM(projects_ask)
    cbz x0, 15f
    tbnz x0, #63, 95f
    and x0, x0, #(PARTS_DONE - 1)
    b 99f
145: add x20, x20, #NDR_SIZE
    sub x21, x21, #1
    b 13b
15: ldp x20, x21, [sp, #128]        // rows, nrows
    // Determine default_prefix: SU_PREFIX if set, else first row ID's prefix before last '-', else "br"
    ldp x0, x1, [x19, #(SW_SETUP + SU_PREFIX)]
    cbz x0, 2f
    cbz x1, 2f
    // Trim trailing '-' and lowercase
11: cbz x1, 2f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    cmp w10, #'-'
    b.ne 12f
    sub x1, x1, #1
    b 11b
12: add x2, sp, #112
    bl nd_ascii_lower_str
    cbnz x0, 95f
    b 5f
2:  // Infer from first row ID containing '-'
    mov x22, #0
21: cmp x22, x21
    b.hs 4f
    mov x9, #NDR_SIZE
    madd x23, x22, x9, x20
    ldp x0, x1, [x23, #NDR_ID]
    mov x9, x1
22: cbz x9, 24f
    sub x9, x9, #1
    ldrb w10, [x0, x9]
    cmp w10, #'-'
    b.ne 22b
    cbz x9, 24f
    // Trim trailing '-' from prefix [0..x9)
23: cbz x9, 24f
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    cmp w11, #'-'
    b.ne 235f
    sub x9, x9, #1
    b 23b
235:
    mov x1, x9
    add x2, sp, #112
    bl nd_ascii_lower_str
    cbnz x0, 95f
    b 5f
24: add x22, x22, #1
    b 21b
4:  ADDR x9, nd_str_br
    mov x10, #2
    stp x9, x10, [sp, #112]

5:  // Get requested words (or last-touched if 0 words)
    ldr w22, [x19, #(SW_LINE + L_NWORDS)]
    ldr x23, [x19, #(SW_LINE + L_WORDS)]
    cbnz w22, 10f
    add x0, x19, #SW_SETUP
    add x1, sp, #96                 // reuse [sp, #96] for const char *lt_id
    bl sh_read_last_touched
    tbnz x0, #63, 95f
    cbnz x0, 6f
56: ADDR x0, fld_ids
    ADDR x1, msg_no_ids
    mov x2, #msg_no_ids_len
    bl SYM(error_validation)
    b 99f
6:  mov w22, #1
    mov x0, #16
    bl SYM(arena_alloc)
    ldr x9, [sp, #96]
    str x9, [x0]
    mov x23, x0

10: // Resolve ALL requested IDs upfront into targets[0..w22-1]
    mov w24, w22                    // ntargets
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x25, x0                     // u64 targets[]
    mov x26, #0                     // i
105: cmp x26, x24
    b.hs 20f
    mov x0, x20
    mov x1, x21
    add x2, sp, #112
    ldr x3, [x23, x26, lsl #3]
    bl nd_direct
    str x0, [x25, x26, lsl #3]
    add x26, x26, #1
    tbz x0, #63, 105b
    mov x26, #0
11: cmp x26, x24
    b.hs 20f
    mov x0, x20                     // rows
    mov x1, x21                     // nrows
    add x2, sp, #112                // default_prefix STR*
    ldr x3, [x23, x26, lsl #3]      // raw word
    add x4, x25, x26, lsl #3        // &targets[i]
    add x5, x19, #SW_ERR
    add x6, x19, #SW_MATCHES
    add x7, x19, #(SW_MATCHES + 8)
    bl nd_resolve_one
    cbz x0, 12f
    tbnz x0, #63, 95f
    mov x1, x19
    bl sh_emit_resolve_err
    b 99f
12: add x26, x26, #1
    b 11b

20: // All IDs resolved! Emit output according to mode.
    ldr w9, [x19, #SW_IS_QUIET]
    cbnz w9, 80f
    ldr w9, [x19, #SW_IS_JSON]
    cbz w9, 30f
    // JSON array
    mov x26, #0
    bl SYM(part_now)
    cbnz x0, 21f
    SAY lit_lbrack
21: cmp x26, x24
    b.hs 22f
    cbz x26, 215f
    bl SYM(part_now)
    cbnz x0, 215f
    SAY lit_comma
215:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [x25, x26, lsl #3]
    bl nd_json_one
    cbnz x0, 95f
    bl SYM(part_now)
    cbz x0, 216f
    mov x0, x26
    bl SYM(part_piece)
216:
    add x26, x26, #1
    b 21b
22: bl SYM(part_now)
    cbnz x0, 80f
    SAY lit_rbrack_nl
    b 80f

30: // Plain text or rich TTY panel
    mov x26, #0
31: cmp x26, x24
    b.hs 80f
    cbz x26, 315f
    bl SYM(part_now)
    cbnz x0, 315f
    SAY lit_nl
315:
    ldr w9, [x19, #SW_INHERIT]
    cbz w9, 316f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [x25, x26, lsl #3]
    bl nd_emit_inh_text
    cbnz x0, 95f
316:
    ldr w9, [x19, #SW_COLORED]
    cmp w9, #2
    b.ne 317f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [x25, x26, lsl #3]
    bl nd_panel_one
    cbnz x0, 95f
    b 318f
317:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [x25, x26, lsl #3]
    bl nd_text_one
    cbnz x0, 95f
318:
    bl SYM(part_now)
    cbz x0, 319f
    mov x0, x26
    bl SYM(part_piece)
319:
    add x26, x26, #1
    b 31b

80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// Inherited Context (S41.8: BR_INHERITED_CONTEXT, JSON + Text + cycle note)
// ============================================================================

// sh_check_inherit(x0 = SW *): queries setup_inherited_enabled() (BR_INHERITED_CONTEXT or config.yaml) into SW_INHERIT.
.p2align 2
sh_check_inherit:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(setup_inherited_enabled)
    str w0, [x19, #SW_INHERIT]
    mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_note_inh_cycle(x0 = id_p, x1 = id_n): appends "br: inheritance: detected cycle in parent chain at <id>; stopping ancestor traversal\n" to CTX_NOTE
.p2align 2
sh_note_inh_cycle:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldp x22, x23, [x21, #CTX_NOTE]  // old_note.p, old_note.n
    mov x16, #inh_cyc1_len
    mov x17, #inh_cyc2_len
    add x24, x23, x16
    add x24, x24, x20
    add x24, x24, x17
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x21, #CTX_NOTE]
    mov x9, #0
1:  cmp x9, x23
    b.hs 2f
    ldrb w10, [x22, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x11, x0, x23
    mov x16, #inh_cyc1_len
    ADDR x12, inh_cyc1
    mov x9, #0
3:  cmp x9, x16
    b.hs 4f
    ldrb w10, [x12, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    b 3b
4:  add x11, x11, x16
    mov x9, #0
5:  cmp x9, x20
    b.hs 6f
    ldrb w10, [x19, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    b 5b
6:  add x11, x11, x20
    mov x17, #inh_cyc2_len
    ADDR x12, inh_cyc2
    mov x9, #0
7:  cmp x9, x17
    b.hs 8f
    ldrb w10, [x12, x9]
    strb w10, [x11, x9]
    add x9, x9, #1
    b 7b
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_inh_trim(x0 = p, x1 = n, x2 = STR *out): trims ASCII whitespace at both ends
.p2align 2
sh_inh_trim:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x1, x0, x1
    bl sh_trim
    sub x1, x1, x0
    stp x0, x1, [x19]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_inh_visited(x0 = STR *vis, x1 = vis_cnt, x2 = id_p, x3 = id_n) -> 1 if in vis, else 0
.p2align 2
sh_inh_visited:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x9, x19, x23, lsl #4
    ldp x0, x10, [x9]
    cmp x10, x22
    b.ne 2f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 9f
2:  add x23, x23, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sh_first_parent_dep(x0 = const DEP *deps, x1 = ndeps, x2 = STR *out) -> 1 if found (lex min parent-child), else 0
.p2align 2
sh_first_parent_dep:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    mov x22, #0                     // has_best
    mov x23, #0                     // i
1:  cmp x23, x20
    b.hs 8f
    mov x9, #DEP_SIZE
    madd x24, x23, x9, x19
    ldp x0, x1, [x24, #D_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 5f
    cbz x22, 3f
    add x0, x24, #D_TARGET
    mov x1, x21
    bl SYM(k_compare)
    cmp x0, #0
    b.ge 5f
3:  ldp x9, x10, [x24, #D_TARGET]
    stp x9, x10, [x21]
    mov x22, #1
5:  add x23, x23, #1
    b 1b
8:  mov x0, x22
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_first_parent_nd(x0 = const ND_DEP *deps, x1 = ndeps, x2 = STR *out) -> 1 if found, else 0
.p2align 2
sh_first_parent_nd:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    mov x22, #0
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x24, x19, x23, lsl #6       // NDD_SIZE == 64
    ldp x0, x1, [x24, #NDD_TYPE]
    ADDR x2, str_parent_ch
    bl sh_str_eq_c
    cbz x0, 5f
    cbz x22, 3f
    add x0, x24, #NDD_TARGET
    mov x1, x21
    bl SYM(k_compare)
    cmp x0, #0
    b.ge 5f
3:  ldp x9, x10, [x24, #NDD_TARGET]
    stp x9, x10, [x21]
    mov x22, #1
5:  add x23, x23, #1
    b 1b
8:  mov x0, x22
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_db_load_active(x0 = SETUP*, x1 = id_p, x2 = id_n, x3 = ISSUE *out) -> 1 if active, 0 if missing/tomb/deleted/wisp, NOT_MINE
.p2align 2
sh_db_load_active:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    bl SYM(issue_one)
    tbnz x0, #63, 95f
    cbnz x0, 80f
    ldr w9, [x19, #I_BITS]
    tbnz w9, #2, 80f                // wisp
    ldr x9, [x19, #(I_DELETED_AT + 8)]
    cbnz x9, 80f                    // deleted
    ldp x0, x1, [x19, #I_STATUS]
    ADDR x2, str_tombstone
    bl sh_str_eq_c
    cbnz x0, 80f
    mov x0, #1
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_push_inh_blk_db(x0 = ISSUE*, x1 = role_cstr, x2 = role_len, x3 = INH_BLK *dst) -> 1 if pushed (non-empty content), 0 else, NOT_MINE
.p2align 2
sh_push_inh_blk_db:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // iss
    mov x20, x1                     // role_p
    mov x21, x2                     // role_n
    mov x22, x3                     // dst
    mov x0, x19
    mov x1, #I_AGENT_CONTEXT
    add x2, sp, #48                 // raw agent_context
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #48]
    cbz x1, 80f
    add x2, sp, #64                 // trimmed content
    bl sh_inh_trim
    ldr x9, [sp, #72]
    cbz x9, 80f
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [x22, #IBK_ID]
    stp x20, x21, [x22, #IBK_ROLE]
    mov x0, x19
    mov x1, #I_TITLE
    add x2, x22, #IBK_TITLE
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x22, #IBK_CONTENT]
    mov x0, #1
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_collect_inh_db(x0 = SW *, x1 = const ISSUE *child, x2 = INH_BLK out[2]) -> count (0..2) or NOT_MINE
.p2align 2
sh_collect_inh_db:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // sw
    mov x20, x1                     // child
    str x2, [sp, #112]
    str xzr, [sp, #120]
    ldr x0, [x20, #I_DEPS]
    ldr w1, [x20, #I_NDEPS]
    add x2, sp, #96
    bl sh_first_parent_dep
    cbz x0, 80f
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // parent ISSUE*
    add x0, x19, #SW_SETUP
    ldp x1, x2, [sp, #96]
    mov x3, x21
    bl sh_db_load_active
    tbnz x0, #63, 95f
    cbz x0, 80f
    ldp x0, x1, [x21, #I_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 1f
    str x21, [sp, #120]
1:  mov x0, #(64 * 16)
    bl SYM(arena_alloc)
    str x0, [sp, #128]
    ldp x9, x10, [x20, #I_ID]
    stp x9, x10, [x0]
    ldp x9, x10, [x21, #I_ID]
    stp x9, x10, [x0, #16]
    mov x9, #2
    str x9, [sp, #136]
    mov x22, x21                    // cur ISSUE*
2:  ldr x0, [x22, #I_DEPS]
    ldr w1, [x22, #I_NDEPS]
    add x2, sp, #96
    bl sh_first_parent_dep
    cbz x0, 10f
    ldr x0, [sp, #128]
    ldr x1, [sp, #136]
    ldp x2, x3, [sp, #96]
    bl sh_inh_visited
    cbz x0, 3f
    ldp x0, x1, [sp, #96]
    bl sh_note_inh_cycle
    b 10f
3:  mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // next ISSUE*
    add x0, x19, #SW_SETUP
    ldp x1, x2, [sp, #96]
    mov x3, x23
    bl sh_db_load_active
    tbnz x0, #63, 95f
    cbz x0, 10f
    ldr x24, [sp, #136]
    cmp x24, #64
    b.hs 95f
    ldr x25, [sp, #128]
    ldp x9, x10, [x23, #I_ID]
    add x11, x25, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    str x24, [sp, #136]
    ldp x0, x1, [x23, #I_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 4f
    str x23, [sp, #120]
4:  mov x22, x23
    b 2b
10: ldr x23, [sp, #120]
    cbnz x23, 11f
    mov x23, x22
11: ldp x0, x9, [x23, #I_ID]
    ldp x1, x10, [x21, #I_ID]
    cmp x9, x10
    b.ne 20f
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 20f
    ldp x0, x1, [x21, #I_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 12f
    ADDR x1, str_epic
    mov x2, #4
    b 13f
12: ADDR x1, str_parent_word
    mov x2, #6
13: mov x0, x21
    ldr x3, [sp, #112]
    bl sh_push_inh_blk_db
    b 99f
20: mov x24, #0
    ldp x0, x1, [x23, #I_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 21f
    ADDR x1, str_epic
    mov x2, #4
    b 22f
21: ADDR x1, str_root
    mov x2, #4
22: mov x0, x23
    ldr x3, [sp, #112]
    bl sh_push_inh_blk_db
    tbnz x0, #63, 95f
    add x24, x24, x0
    mov x0, x21
    ADDR x1, str_parent_word
    mov x2, #6
    ldr x3, [sp, #112]
    add x3, x3, x24, lsl #6
    bl sh_push_inh_blk_db
    tbnz x0, #63, 95f
    add x0, x24, x0
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// nd_row_is_active(x0 = const ND_ROW *) -> 1 if not tombstone & deleted_at empty, else 0
.p2align 2
nd_row_is_active:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #(NDR_DELETED_AT + 8)]
    cbnz x9, 8f
    ldp x0, x1, [x19, #NDR_STATUS]
    ADDR x2, str_tombstone
    bl sh_str_eq_c
    cbnz x0, 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// nd_push_inh_blk(x0 = ND_ROW *, x1 = role_p, x2 = role_n, x3 = INH_BLK *dst) -> 1 if pushed, 0 else
.p2align 2
nd_push_inh_blk:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x0, x1, [x19, #NDR_AGENT_CTX]
    cbz x1, 8f
    add x2, sp, #48
    bl sh_inh_trim
    ldr x9, [sp, #56]
    cbz x9, 8f
    ldp x9, x10, [x19, #NDR_ID]
    stp x9, x10, [x22, #IBK_ID]
    stp x20, x21, [x22, #IBK_ROLE]
    ldp x9, x10, [x19, #NDR_TITLE]
    stp x9, x10, [x22, #IBK_TITLE]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x22, #IBK_CONTENT]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_collect_inh(x0 = SW *, x1 = rows, x2 = nrows, x3 = child_idx, x4 = INH_BLK out[2]) -> count (0..2) or NOT_MINE
.p2align 2
nd_collect_inh:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1                     // rows
    mov x20, x2                     // nrows
    str x4, [sp, #112]
    str xzr, [sp, #120]
    mov x9, #NDR_SIZE
    madd x25, x3, x9, x19           // child row*
    ldr x0, [x25, #NDR_DEPS_P]
    ldr x1, [x25, #NDR_NDEPS]
    add x2, sp, #96
    bl sh_first_parent_nd
    cbz x0, 80f
    mov x0, x19
    mov x1, x20
    ldp x2, x3, [sp, #96]
    bl nd_find_exact
    tbnz x0, #63, 80f
    mov x9, #NDR_SIZE
    madd x21, x0, x9, x19           // parent row*
    mov x0, x21
    bl nd_row_is_active
    cbz x0, 80f
    ldp x0, x1, [x21, #NDR_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 1f
    str x21, [sp, #120]
1:  mov x0, #(64 * 16)
    bl SYM(arena_alloc)
    str x0, [sp, #128]
    ldp x9, x10, [x25, #NDR_ID]
    stp x9, x10, [x0]
    ldp x9, x10, [x21, #NDR_ID]
    stp x9, x10, [x0, #16]
    mov x9, #2
    str x9, [sp, #136]
    mov x22, x21                    // cur row*
2:  ldr x0, [x22, #NDR_DEPS_P]
    ldr x1, [x22, #NDR_NDEPS]
    add x2, sp, #96
    bl sh_first_parent_nd
    cbz x0, 10f
    ldr x0, [sp, #128]
    ldr x1, [sp, #136]
    ldp x2, x3, [sp, #96]
    bl sh_inh_visited
    cbz x0, 3f
    ldp x0, x1, [sp, #96]
    bl sh_note_inh_cycle
    b 10f
3:  mov x0, x19
    mov x1, x20
    ldp x2, x3, [sp, #96]
    bl nd_find_exact
    tbnz x0, #63, 10f
    mov x9, #NDR_SIZE
    madd x23, x0, x9, x19           // next row*
    mov x0, x23
    bl nd_row_is_active
    cbz x0, 10f
    ldr x24, [sp, #136]
    cmp x24, #64
    b.hs 95f
    ldr x26, [sp, #128]
    ldp x9, x10, [x23, #NDR_ID]
    add x11, x26, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
    str x24, [sp, #136]
    ldp x0, x1, [x23, #NDR_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 4f
    str x23, [sp, #120]
4:  mov x22, x23
    b 2b
10: ldr x23, [sp, #120]
    cbnz x23, 11f
    mov x23, x22
11: ldp x0, x9, [x23, #NDR_ID]
    ldp x1, x10, [x21, #NDR_ID]
    cmp x9, x10
    b.ne 20f
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 20f
    ldp x0, x1, [x21, #NDR_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 12f
    ADDR x1, str_epic
    mov x2, #4
    b 13f
12: ADDR x1, str_parent_word
    mov x2, #6
13: mov x0, x21
    ldr x3, [sp, #112]
    bl nd_push_inh_blk
    b 99f
20: mov x24, #0
    ldp x0, x1, [x23, #NDR_TYPE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 21f
    ADDR x1, str_epic
    mov x2, #4
    b 22f
21: ADDR x1, str_root
    mov x2, #4
22: mov x0, x23
    ldr x3, [sp, #112]
    bl nd_push_inh_blk
    add x24, x24, x0
    mov x0, x21
    ADDR x1, str_parent_word
    mov x2, #6
    ldr x3, [sp, #112]
    add x3, x3, x24, lsl #6
    bl nd_push_inh_blk
    add x0, x24, x0
    b 99f
80: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// sh_emit_inh_json(x0 = INH_BLK *blks, x1 = cnt)
.p2align 2
sh_emit_inh_json:
    cbz x1, 99f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    SAY inh_j_open
    mov x21, #0
1:  cmp x21, x20
    b.hs 2f
    cbz x21, 15f
    SAY lit_comma
15: SAY inh_j_src_id
    add x9, x19, x21, lsl #6
    ldp x0, x1, [x9, #IBK_ID]
    bl SYM(out_quoted)
    SAY inh_j_role
    add x9, x19, x21, lsl #6
    ldp x0, x1, [x9, #IBK_ROLE]
    bl SYM(out_quoted)
    SAY inh_j_title
    add x9, x19, x21, lsl #6
    ldp x0, x1, [x9, #IBK_TITLE]
    bl SYM(out_quoted)
    SAY inh_j_field
    add x9, x19, x21, lsl #6
    ldp x0, x1, [x9, #IBK_CONTENT]
    bl SYM(out_quoted)
    ADDR x0, jn_end
    bl sh_name
    add x21, x21, #1
    b 1b
2:  SAY nd_lit_rbrack
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
99: ret

// sh_inh_out_indent(x0 = depth)
.p2align 2
sh_inh_out_indent:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
1:  cbz x19, 2f
    SAY inh_two_sp
    sub x19, x19, #1
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_inh_pretty_or_raw(x0 = content.p, x1 = content.n): pretty-prints if valid JSON, else raw; ensures trailing '\n'
.p2align 2
sh_inh_pretty_or_raw:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // raw.p
    mov x20, x1                     // raw.n
    add x21, x19, x20               // end
    mov x0, x19
    mov x1, x21
    bl nd_skip_val
    cbz x0, 50f
    mov x1, x21
    bl nd_skip_ws
    cmp x0, x21
    b.ne 50f
    mov x22, x19                    // cur
    mov x23, #0                     // depth
1:  mov x0, x22
    mov x1, x21
    bl nd_skip_ws
    mov x22, x0
    cmp x22, x21
    b.hs 40f
    ldrb w24, [x22]
    cmp w24, #'"'
    b.ne 10f
    mov x9, x22
    add x22, x22, #1
2:  cmp x22, x21
    b.hs 40f
    ldrb w10, [x22], #1
    cmp w10, #'\\'
    b.ne 3f
    add x22, x22, #1
    b 2b
3:  cmp w10, #'"'
    b.ne 2b
    mov x0, x9
    sub x1, x22, x9
    bl SYM(out_bytes)
    b 1b
10: cmp w24, #'{'
    b.eq 11f
    cmp w24, #'['
    b.ne 20f
11: mov w9, #'}'
    mov w10, #']'
    cmp w24, #'{'
    csel w9, w9, w10, eq
    strb w9, [sp, #64]
    add x0, x22, #1
    mov x1, x21
    bl nd_skip_ws
    cmp x0, x21
    b.hs 12f
    ldrb w10, [x0]
    ldrb w9, [sp, #64]
    cmp w10, w9
    b.ne 12f
    mov x22, x0
    add x22, x22, #1
    strb w24, [sp, #65]
    strb w9, [sp, #66]
    add x0, sp, #65
    mov x1, #2
    bl SYM(out_bytes)
    b 1b
12: add x23, x23, #1
    mov x0, x22
    mov x1, #1
    bl SYM(out_bytes)
    SAY lit_nl
    mov x0, x23
    bl sh_inh_out_indent
    add x22, x22, #1
    b 1b
20: cmp w24, #'}'
    b.eq 21f
    cmp w24, #']'
    b.ne 25f
21: cbz x23, 22f
    sub x23, x23, #1
22: SAY lit_nl
    mov x0, x23
    bl sh_inh_out_indent
    mov x0, x22
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
25: cmp w24, #','
    b.ne 30f
    mov x0, x22
    mov x1, #1
    bl SYM(out_bytes)
    SAY lit_nl
    mov x0, x23
    bl sh_inh_out_indent
    add x22, x22, #1
    b 1b
30: cmp w24, #':'
    b.ne 35f
    SAY inh_colon_sp
    add x22, x22, #1
    b 1b
35: mov x0, x22
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
40: SAY lit_nl
    b 99f
50: mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
    cbz x20, 51f
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #10
    b.eq 99f
51: SAY lit_nl
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// sh_emit_inh_text_blks(x0 = SW *, x1 = INH_BLK *blks, x2 = cnt): emits unseen blocks & records seen source_ids
.p2align 2
sh_emit_inh_text_blks:
    cbz x2, 99f
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sw
    mov x20, x1                     // blks
    mov x21, x2                     // cnt
    ldr x9, [x19, #SW_SEEN_INH]
    cbnz x9, 1f
    mov x0, #(128 * 16)
    bl SYM(arena_alloc)
    str x0, [x19, #SW_SEEN_INH]
1:  mov x22, #0
2:  cmp x22, x21
    b.hs 90f
    add x23, x20, x22, lsl #6       // blk*
    ldp x0, x1, [x19, #SW_SEEN_INH]
    ldp x2, x3, [x23, #IBK_ID]
    bl sh_inh_visited
    cbnz x0, 8f
    ldp x9, x10, [x19, #SW_SEEN_INH]
    cmp x10, #128
    b.hs 3f
    ldp x11, x12, [x23, #IBK_ID]
    add x13, x9, x10, lsl #4
    stp x11, x12, [x13]
    add x10, x10, #1
    str x10, [x19, #(SW_SEEN_INH + 8)]
3:  SAY inh_t_head1
    ldp x0, x1, [x23, #IBK_ROLE]
    ADDR x2, str_epic
    bl sh_str_eq_c
    cbz x0, 4f
    SAY inh_t_epic
    b 6f
4:  ldp x0, x1, [x23, #IBK_ROLE]
    ADDR x2, str_root
    bl sh_str_eq_c
    cbz x0, 5f
    SAY inh_t_root
    b 6f
5:  SAY inh_t_parent
6:  ldp x0, x1, [x23, #IBK_ID]
    bl SYM(out_bytes)
    SAY inh_t_colon
    ldp x0, x1, [x23, #IBK_TITLE]
    bl SYM(out_quoted)
    SAY inh_t_head2
    ldp x0, x1, [x23, #IBK_CONTENT]
    bl sh_inh_pretty_or_raw
    SAY inh_t_end1
    ldp x0, x1, [x23, #IBK_ID]
    bl SYM(out_bytes)
    SAY inh_t_end2
8:  add x22, x22, #1
    b 2b
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
99: ret

// sh_emit_inh_db_text(x0 = SW *, x1 = const ISSUE *): 0 or NOT_MINE
.p2align 2
sh_emit_inh_db_text:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x2, sp, #32
    bl sh_collect_inh_db
    tbnz x0, #63, 9f
    mov x2, x0
    mov x0, x19
    add x1, sp, #32
    bl sh_emit_inh_text_blks
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// nd_emit_inh_text(x0 = SW *, x1 = rows, x2 = nrows, x3 = target_idx): 0 or NOT_MINE
.p2align 2
nd_emit_inh_text:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x4, sp, #32
    bl nd_collect_inh
    tbnz x0, #63, 9f
    mov x2, x0
    mov x0, x19
    add x1, sp, #32
    bl sh_emit_inh_text_blks
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// sh_policy(SETUP *): policy.yaml as br reads it once the database is open, and its warning. show --no-db doesn't look. 0, or NOT_MINE with br's error kept
//   x19 SETUP
.p2align 2
sh_policy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = POLICY *
    mov x19, x0
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW
    b.ne 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 7f
1:  mov x0, x19
    add x1, sp, #32
    bl SYM(policy_load_quiet)
    cbz x0, 2f
    cmp x0, #1
    b.ne 8f
    mov x0, x19
    bl SYM(policy_setup_compat)     // keeps the error
    b 8f
2:  ldr x0, [sp, #32]
    bl SYM(policy_warn_unknown)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_leads(const char *const *words, n) -> 1 if one of them has a '-': only then br looks where it leads
.p2align 2
sh_leads:
    cbz x1, 8f
1:  ldr x9, [x0], #8
2:  ldrb w10, [x9], #1
    cbz w10, 3f
    cmp w10, #'-'
    b.ne 2b
    mov x0, #1
    ret
3:  subs x1, x1, #1
    b.ne 1b
8:  mov x0, #0
    ret

// sh_opens_first() -> 1 if br opens the line's own tracker before the command begins: it wants to look for an import. The settings have to be read
.p2align 2
sh_opens_first:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 8f
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret

// sh_open_routed(SW *sw, const char *const *words, uint64_t nwords, int64_t (*handler)(void)): the tracker that the words belong to, into SW_SETUP.
// 0 if it is open. NOT_MINE. Or PARTS_DONE | status where one of them leads to another tracker: then the handler has run for each of them, and all is
// done. In such a run (parts.S) this opens that part's tracker.
//   x19 sw  x20 words  x21 nwords  x22 handler  x23 1 once it has looked where they lead  x24 1 if one may lead elsewhere  x25 PART *
//   x26 CTX_FLAGS as the line has them  [sp, #80] = STR, what br's look at the own tracker has said  [sp, #96] = u64, 1 if it couldn't be inspected  [sp, #104] = u64, 1 once it has looked
.p2align 2
sh_open_routed:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
    mov x24, #0
    stp xzr, xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    ADDR x9, SYM(g_ctx)
    ldr x26, [x9, #CTX_FLAGS]
    bl SYM(part_now)
    mov x25, x0
    cbnz x25, 1f
    mov x0, x20
    mov x1, x21
    bl sh_leads
    mov x24, x0
    cbz x24, 3f
    ADDR x9, SYM(g_ctx)             // then br doesn't open its own tracker before it knows
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 2f
    mov w0, #OPT_NO_AUTO_IMPORT
    bl SYM(line_global)
    cbnz x0, 2f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 2f
    b 3f

1:  ldr x1, [x25, #PT_DIR]          // one part
    cbz x1, 3f
    add x0, x19, #SW_SETUP
    bl SYM(setup_open_abroad)
    mov x24, x0
    ldr x9, [x19, #(SW_SETUP + SU_DB)]
    cbz x9, 11f                     // br reads its settings, and only then takes its lock
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    str x0, [x25, #PT_SETUP]
    mov x9, #0
10: add x10, x19, x9
    ldp x11, x12, [x10, #SW_SETUP]
    add x10, x0, x9
    stp x11, x12, [x10]
    add x9, x9, #16
    cmp x9, #SU_SIZE
    b.lo 10b
11: cbnz x24, 8f
    b 4f

2:  mov x23, #1                     // only the settings, and where the words lead
    add x0, x19, #SW_SETUP
    bl SYM(setup_settings)
    cbnz x0, 21f
    ldr x9, [sp, #96]
    cbnz x9, 22f
    add x0, x19, #SW_SETUP
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #PARTS_ONLY_ASK
    bl SYM(parts_ask)
    cbz x0, 21f
    cmp x0, #1
    b.ne 9f                         // the error of a route: that is all
    ldr x9, [sp, #104]              // elsewhere. With a database br has a look at its own one first, if it hasn't yet
    cbnz x9, 22f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 22f
    bl SYM(run_over)
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_FLAGS]
    bl SYM(part_may_lead)
    add x0, x19, #SW_SETUP
    bl SYM(setup_open_fault)
    cbnz x0, 221f
    bl SYM(setup_fell_back)
    cbz x0, 23f
    b 8f                            // br goes on without a database elsewhere, too
221: mov x0, #0
    bl SYM(part_gated)
    cbnz x0, 23f
    ldr w9, [x19, #(SW_SETUP + SU_HAS_DB)]
    cbnz w9, 8f
23: add x0, sp, #80
    bl sh_looked
    cbnz x0, 8f
    add x0, x19, #SW_SETUP
    bl SYM(setup_settings)
    cbnz x0, 8f
22: add x0, x19, #SW_SETUP
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #0
    ldr x9, [sp, #96]
    cbz x9, 24f
    add x4, sp, #80
24: bl SYM(parts_ask)
    cbnz x0, 9f
21: bl SYM(run_over)
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_FLAGS]
3:  cbz x24, 31f
    cbnz x23, 31f
    bl SYM(part_may_lead)
31: add x0, x19, #SW_SETUP
    bl SYM(setup_open_fault)
    cbz x0, 4f
    cbz x24, 8f
    cbnz x23, 8f
    mov x0, #0
    bl SYM(part_gated)              // then br goes on, and opens it only when an id leads there
    cbnz x0, 32f
    bl sh_opens_first
    cbnz x0, 8f
32: add x0, sp, #80
    bl sh_looked
    cbnz x0, 8f
    b 2b
4:  add x0, x19, #SW_SETUP
    bl sh_policy
    cbnz x0, 8f
    cbz x25, 5f
    ldr x9, [x25, #PT_FLAGS]
    tst x9, #PTF_NOTHING
    b.ne 41f
    add x0, x19, #SW_SETUP
    bl SYM(part_opened)
    mov x0, #0
    b 9f
41: ldr w9, [x19, #(SW_SETUP + SU_HAS_DB)]
    cbz w9, 42f
    add x0, x19, #SW_SETUP          // nobody asks for its issues, but br has opened it
    bl SYM(rows_open)
    cbnz x0, 8f
42: add x0, x19, #SW_SETUP
    bl SYM(part_opened)
    mov x0, #PARTS_DONE
    b 9f
5:  mov x0, #0
    cbz x24, 9f
    cbnz x23, 9f
    bl SYM(setup_fell_back)
    cbz x0, 51f
    add x0, x19, #SW_SETUP          // that was before br looks where the ids lead. Elsewhere it would go on without a database, too
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, #PARTS_ONLY_ASK
    bl SYM(parts_ask)
    cbz x0, 9f
    tst x0, #PARTS_DONE
    b.eq 8f
    b 9f
51: bl sh_opens_first
    cbnz x0, 6f
    add x0, sp, #80                 // the settings say that br doesn't
    bl sh_looked
    cbnz x0, 8f
    b 2b
6:  mov x4, #1
    add x0, x19, #SW_SETUP
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl SYM(parts_ask)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sh_looked(out): the look at the line's own tracker is over, and all is as before it. out: STR, what it has said; u64, 1 if br has turned the import
// off; u64, 1. 0, or 1 if it has changed something
//   x19 what it said  x20 how long  x21 1 if br has turned the import off  x22 out
.p2align 2
sh_looked:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x22, x0
    ADDR x9, SYM(rt_changed)
    ldr x9, [x9]
    cbnz x9, 8f
    mov x0, x22
    bl SYM(part_gated)
    mov x21, x0
    ldp x19, x20, [x22]
    bl SYM(run_over)
    ADDR x9, SYM(g_ctx)
    str x26, [x9, #CTX_FLAGS]
    ADDR x9, SYM(g_notice)          // what it says of a database made anew stays by itself
    ldr x9, [x9, #8]
    add x19, x19, x9
    sub x20, x20, x9
    stp x19, x20, [x22]
    mov x9, #1
    stp x21, x9, [x22, #16]
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_touched_word(SW *sw) -> const char *const[1], the id of .beads/last-touched, if there is one with a '-', else 0. Only the settings are read for it, and
// then all is as before
//   x19 sw  x20 the words  x21 CTX_FLAGS
.p2align 2
sh_touched_word:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = const char *
    mov x19, x0
    mov x20, #0
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    add x0, x19, #SW_SETUP
    bl SYM(setup_settings)
    cbnz x0, 7f
    add x0, x19, #SW_SETUP
    add x1, sp, #48
    bl sh_read_last_touched
    cmp x0, #1
    b.ne 7f
    mov x0, #16
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x9, [sp, #48]
    str x9, [x20]
    mov x1, #1
    bl sh_leads
    cbnz x0, 7f
    mov x20, #0
7:  bl SYM(run_over)
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_FLAGS]
    mov x0, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t show_can_collect_inherited(SETUP *su, const STR *id):
// Pre-lock check before writes: returns 0 if issue_one and sh_collect_inh_db succeed (or issue absent),
// or NOT_MINE if either would refuse. Preserves CTX_NOTE so cycle warnings are not duplicated.
FN(show_can_collect_inherited)
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..191] = INH_BLK blks[2] (128B)
    mov x19, x0                     // su
    mov x20, x1                     // id STR*
    ADDR x9, SYM(g_ctx)
    ldp x23, x24, [x9, #CTX_NOTE]   // save CTX_NOTE
    mov x0, #SW_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x9, #0
1:  add x13, x19, x9
    ldp x10, x11, [x13]
    add x12, x21, #SW_SETUP
    add x12, x12, x9
    stp x10, x11, [x12]
    add x9, x9, #16
    cmp x9, #SU_SIZE
    b.lo 1b
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, x21, #SW_SETUP
    ldp x1, x2, [x20]
    mov x3, x22
    bl SYM(issue_one)
    tbnz x0, #63, 8f                // NOT_MINE
    cbnz x0, 7f                     // issue not found -> ok (no inherited blocks)
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl sh_collect_inh_db
    tbnz x0, #63, 8f                // NOT_MINE
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ADDR x9, SYM(g_ctx)
    stp x23, x24, [x9, #CTX_NOTE]   // restore CTX_NOTE
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret
END(show_can_collect_inherited)

// int64_t show_emit_inherited_text(SETUP *su, const STR *id):
// Collects inherited context blocks for `id` from `su` (DB or --no-db via issue_one)
// and if non-empty, outputs "\n" followed by render_text(&blocks). Returns 0 ok or NOT_MINE.
FN(show_emit_inherited_text)
    sub sp, sp, #(192 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..175] = INH_BLK blks[2] (128B)
    // [sp, #192..]   = STAT_STRUCT
    mov x19, x0                     // su
    mov x20, x1                     // id STR*
    mov x0, #SW_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // fresh SW* (SW_SEEN_INH == 0)
    // Copy SETUP (128B) into SW_SETUP
    mov x9, #0
1:  add x13, x19, x9
    ldp x10, x11, [x13]
    add x12, x21, #SW_SETUP
    add x12, x12, x9
    stp x10, x11, [x12]
    add x9, x9, #16
    cmp x9, #SU_SIZE
    b.lo 1b
    // If !F_NO_DB and SU_HAS_DB == 0, check if DB now exists on disk (created during write)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 2f
    ldr w9, [x21, #(SW_SETUP + SU_HAS_DB)]
    cbnz w9, 2f
    ldr x0, [x21, #(SW_SETUP + SU_DB)]
    cbz x0, 2f
    add x1, sp, #192
    bl SYM(sys_stat)
    tbnz x0, #63, 2f
    mov w9, #1
    str w9, [x21, #(SW_SETUP + SU_HAS_DB)]
2:  mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // child ISSUE*
    add x0, x21, #SW_SETUP
    ldp x1, x2, [x20]
    mov x3, x22
    bl SYM(issue_one)
    tbnz x0, #63, 8f                // NOT_MINE
    cbnz x0, 9f
    mov x0, x21
    mov x1, x22
    add x2, sp, #48
    bl sh_collect_inh_db
    tbnz x0, #63, 8f                // NOT_MINE
    cbz x0, 9f
    mov x22, x0                     // cnt (1..2)
    SAY lit_nl
    mov x0, x21
    add x1, sp, #48
    mov x2, x22
    bl sh_emit_inh_text_blks
9:  mov x0, #0
    b 10f
8:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(192 + STAT_STRUCT)
    ret
END(show_emit_inherited_text)

NOTE_STACK
