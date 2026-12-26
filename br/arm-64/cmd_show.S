// cmd_show.S (arm64): `br show ID...` as JSON, plain text, and quiet.
// Implements specs/Show.antt, specs/SaidShow.antt, specs/Relations.antt, and brerror.rt JSON errors.
// Anything it isn't 100% certain of (TOON, TTY rich/colored, inherited context, unknown options, bad files) returns NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

#define OPT_FORMAT  1
#define OPT_WRAP    2
#define OPT_NO_WRAP 3
#define OPT_STATS   4

#define MODE_TEXT   0
#define MODE_JSON   1
#define MODE_QUIET  2

// TIE_ITEM (80 bytes): one resolved dependency or dependent for text output
#define TI_ID       0   // STR (16)
#define TI_TITLE    16  // STR (16)
#define TI_TYPE     32  // STR (16)
#define TI_SEC      48  // i64
#define TI_NS       56  // u32
#define TI_PRIO     60  // u32
#define TI_EXT      64  // u32 (0 = local issue, 1 = external:)
#define TI_ORIG     68  // u32
#define TI_SIZE     80

// CMT_ITEM (48 bytes): one parsed comment for sorting and rendering
#define CI_PTR      0   // const COMMENT*
#define CI_DAY      8   // i64 floor(sec / 86400)
#define CI_SEC      16  // i64
#define CI_NS       24  // u32
#define CI_OWN      28  // u32 (0 = space-formatted DB comment, 1 = standard)
#define CI_NUM      32  // i64
#define CI_SIZE     48

// ROLL_ITEM (32 bytes): descendant status count
#define RI_STATUS   0   // STR (16)
#define RI_COUNT    16  // u64
#define RI_SIZE     32

RODATA
opt_format:  .asciz "--format"
opt_wrap:    .asciz "--wrap"
opt_no_wrap: .asciz "--no-wrap"
opt_stats:   .asciz "--stats"

str_json:    .asciz "json"
str_text:    .asciz "text"
str_dumb:    .asciz "dumb"

env_inh:     .asciz "BR_INHERITED_CONTEXT="
env_outfmt:  .asciz "BR_OUTPUT_FORMAT="
env_toondef: .asciz "TOON_DEFAULT_FORMAT="
env_nocolor: .asciz "NO_COLOR="
env_term:    .asciz "TERM="
env_dispcol: .asciz "BD_DISPLAY_COLOR="
env_user:    .asciz "USER="
env_cols:    .asciz "COLUMNS="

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
TEXT_LIT lit_hdr_prio,    "   [\xe2\x97\x8f P"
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
TEXT_LIT lit_hourglass,   "\xe2\x8f\xb3 "

TEXT_LIT ico_open,        "\xe2\x97\x8b"
TEXT_LIT ico_in_prog,     "\xe2\x97\x90"
TEXT_LIT ico_blocked,     "\xe2\x97\x8f"
TEXT_LIT ico_deferred,    "\xe2\x9d\x84"
TEXT_LIT ico_closed,      "\xe2\x9c\x93"
TEXT_LIT ico_tombstone,   "\xe2\x9c\x97"
TEXT_LIT ico_pinned,      "\xf0\x9f\x93\x8c"
TEXT_LIT ico_other,       "?"

TEXT_LIT esc_t,           "\\t"
TEXT_LIT esc_n,           "\\n"
TEXT_LIT esc_r,           "\\r"

TEXT_LIT err_nf_1, "{\n  \"error\": {\n    \"code\": \"ISSUE_NOT_FOUND\",\n    \"message\": "
TEXT_LIT err_nf_pfx, "Issue not found: "
TEXT_LIT err_nf_2, ",\n    \"hint\": \"Run 'br list' to see available issues.\",\n    \"retryable\": false,\n    \"context\": {\n      \"searched_id\": "
TEXT_LIT err_nf_3, "\n    }\n  }\n}\n"

TEXT_LIT err_amb_1, "{\n  \"error\": {\n    \"code\": \"AMBIGUOUS_ID\",\n    \"message\": "
TEXT_LIT err_amb_p1, "Ambiguous ID '"
TEXT_LIT err_amb_p2, "': matches ["
TEXT_LIT err_amb_2, ",\n    \"hint\": \"Provide more characters of the ID\",\n    \"retryable\": true,\n    \"context\": {\n      \"partial_id\": "
TEXT_LIT err_amb_3, ",\n      \"matches\": [\n"
TEXT_LIT err_amb_ind, "        "
TEXT_LIT err_amb_sep, ",\n"
TEXT_LIT err_amb_4, "\n      ]\n    }\n  }\n}\n"

hex_digits: .ascii "0123456789abcdef"

RELRO
.p2align 3
show_opts:
    .quad opt_format
    .long 1, OPT_FORMAT
    .quad opt_wrap
    .long 0, OPT_WRAP
    .quad opt_no_wrap
    .long 0, OPT_NO_WRAP
    .quad opt_stats
    .long 0, OPT_STATS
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
#ifdef __APPLE__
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

// sh_get_str(const ISSUE *iss, uint64_t field_off, STR *out): unescapes if I_RAW bit set. Returns 0 or NOT_MINE.
.p2align 2
sh_get_str:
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

// sh_trim_ascii_lower(const char *raw, STR *trimmed_out, STR *lower_out):
// Checks every byte < 128; trims ASCII whitespace (9..13, 32); allocates lowercased copy in arena.
// Returns 0 on success, NOT_MINE if any byte >= 128.
.p2align 2
sh_trim_ascii_lower:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // raw
    mov x20, x1                     // trimmed_out
    mov x21, x2                     // lower_out
    bl sh_c_len
    mov x22, x0                     // raw_len
    // Verify all ASCII
    mov x3, #0
1:  cmp x3, x22
    b.hs 2f
    ldrb w4, [x19, x3]
    tbnz w4, #7, 9f
    add x3, x3, #1
    b 1b
    // Trim leading
2:  mov x23, x19                    // p
    mov x24, x22                    // n
3:  cbz x24, 6f
    ldrb w4, [x23]
    cmp w4, #32
    b.eq 4f
    sub w5, w4, #9
    cmp w5, #4
    b.hi 5f
4:  add x23, x23, #1
    sub x24, x24, #1
    b 3b
    // Trim trailing
5:  cbz x24, 6f
    sub x5, x24, #1
    ldrb w4, [x23, x5]
    cmp w4, #32
    b.eq 55f
    sub w6, w4, #9
    cmp w6, #4
    b.hi 6f
55: sub x24, x24, #1
    b 5b
6:  stp x23, x24, [x20]
    cbz x24, 7f
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x21]
    mov x3, #0
65: cmp x3, x24
    b.hs 8f
    ldrb w4, [x23, x3]
    sub w5, w4, #'A'
    cmp w5, #25
    b.hi 66f
    add w4, w4, #32
66: strb w4, [x0, x3]
    add x3, x3, #1
    b 65b
7:  stp xzr, xzr, [x21]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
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

// sh_out_clean(const uint8_t *p, uint64_t n, uint64_t multiline):
// Emits sanitized text directly to out buffer, batching verbatim runs.
.p2align 2
sh_out_clean:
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

// sh_out_wrapped(const uint8_t *p, uint64_t n, uint64_t width): 0 or NOT_MINE.
// Applies multiline clean, then soft-wraps lines > width (pure ASCII without '\t'; else NOT_MINE).
.p2align 2
sh_out_wrapped:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] = STR cleaned
    mov x19, x2                     // width
    add x2, sp, #96
    bl sh_clean_to_buf
    ldp x20, x21, [sp, #96]         // cleaned.p, cleaned.n
    cbz x21, 90f
    cbz x19, 85f                    // width == 0 (--no-wrap)
    // Split cleaned on '\n'
    mov x22, #0                     // pos
    mov x23, #1                     // is_first
1:  // Find next '\n' from pos
    mov x24, x22                    // line_end
2:  cmp x24, x21
    b.hs 3f
    ldrb w9, [x20, x24]
    cmp w9, #10
    b.eq 3f
    add x24, x24, #1
    b 2b
3:  cbnz x23, 4f
    ADDR x0, lit_nl
    mov x1, #1
    bl SYM(out_bytes)
4:  mov x23, #0
    sub x25, x24, x22               // line_len
    add x26, x20, x22               // line_p
    cmp x25, x19
    b.hi 10f
    // Short line (len <= width): emit verbatim
    cbz x25, 70f
    mov x0, x26
    mov x1, x25
    bl SYM(out_bytes)
    b 70f
10: // Long line (len > width): verify pure ASCII and no '\t'
    mov x0, x26
    mov x1, x25
    bl SYM(k_ascii)
    cmp x0, x25
    b.ne 95f
    mov x9, #0
11: cmp x9, x25
    b.hs 12f
    ldrb w10, [x26, x9]
    cmp w10, #9
    b.eq 95f
    add x9, x9, #1
    b 11b
12: // Leading indent = leading spaces (clean_to_buf already escaped \r,\v,\f and no \t or non-ASCII)
    mov x27, #0                     // ind_len
13: cmp x27, x25
    b.hs 14f
    ldrb w10, [x26, x27]
    cmp w10, #32
    b.ne 14f
    add x27, x27, #1
    b 13b
14: // Emit indent
    cbz x27, 15f
    mov x0, x26
    mov x1, x27
    bl SYM(out_bytes)
15: // avail = saturating_sub(width, ind_len) -> store at [sp, #96]
    subs x9, x19, x27
    csel x9, x9, xzr, hs
    str x9, [sp, #96]               // avail
    // word loop over rest = line_p[ind_len..line_len]
    mov x28, x27                    // wpos
    str xzr, [sp, #104]             // cur_w (low 63) | started (bit 63? no: keep started in bit 0 of saved, or check wpos == ind_len? NO, empty word at start!)
    // Use [sp, #104] = cur_w, and let's keep a flag: wait, reuse x22? No, x22 is line pos.
    // Push one 16-byte slot for (started, cur_w) -> simpler: use sub sp, sp, #16!
    sub sp, sp, #16
    str xzr, [sp]                   // started = 0
    str xzr, [sp, #8]               // cur_w = 0
20: // Scan word [wpos..wend) up to ' ' or line_len
    mov x9, x28                     // wend
21: cmp x9, x25
    b.hs 22f
    ldrb w10, [x26, x9]
    cmp w10, #32
    b.eq 22f
    add x9, x9, #1
    b 21b
22: sub x10, x9, x28                // word_w
    // Save wend across calls in [sp + 16 + 104]? Let's keep wend in a scratch? Better: save (wpos_next, word_w)
    // Wait: x28 is wpos; after emitting we advance x28 = wend + 1. Let's save wend at [sp, #120] (which is [orig_sp, #104])!
    str x9, [sp, #120]              // saved wend
    str x10, [sp, #16]              // WAIT: sp+16 is x19! DO NOT overwrite! Let's allocate cleanly:
    // Use [sp, #120] for wend, and recompute word_w = wend - x28! Zero extra stack needed!
    ldr x11, [sp]                   // started
    cbnz x11, 25f
    // First word
    mov x11, #1
    str x11, [sp]
    str x10, [sp, #8]               // cur_w = word_w
    cbz x10, 35f
    add x0, x26, x28
    mov x1, x10
    bl SYM(out_bytes)
    b 35f
25: // Subsequent word: wrap if cur_w > 0 && cur_w + 1 + word_w > avail
    ldr x12, [sp, #8]               // cur_w
    cbz x12, 30f
    ldr x13, [sp, #112]             // avail (orig_sp + 96)
    adds x14, x12, #1
    b.cs 27f
    adds x14, x14, x10
    b.cs 27f
    cmp x14, x13
    b.ls 30f
27: // Wrap: emit '\n' + indent + word, cur_w = word_w
    str x10, [sp, #8]
    ADDR x0, lit_nl
    mov x1, #1
    bl SYM(out_bytes)
    cbz x27, 28f
    mov x0, x26
    mov x1, x27
    bl SYM(out_bytes)
28: ldr x9, [sp, #120]
    sub x1, x9, x28
    cbz x1, 35f
    add x0, x26, x28
    bl SYM(out_bytes)
    b 35f
30: // Same line: emit ' ' + word, cur_w += 1 + word_w
    add x12, x12, #1
    add x12, x12, x10
    str x12, [sp, #8]
    ADDR x0, lit_sp
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [sp, #120]
    sub x1, x9, x28
    cbz x1, 35f
    add x0, x26, x28
    bl SYM(out_bytes)
35: ldr x9, [sp, #120]              // wend
    cmp x9, x25
    b.hs 38f
    add x28, x9, #1                 // past ' '
    b 20b
38: add sp, sp, #16
70: // Next line if line_end < cleaned.n
    cmp x24, x21
    b.hs 90f
    add x22, x24, #1
    b 1b
85: mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// sh_out_day(const DATE *d): writes "YYYY-MM-DD" (first 10 bytes of out_date)
.p2align 2
sh_out_day:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x19, #CTX_OUT_LEN]
    add x10, x20, #10
    cmp x9, x10
    b.lo 1f
    str x10, [x19, #CTX_OUT_LEN]
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_out_minute(const DATE *d): writes "YYYY-MM-DD HH:MM UTC" (20 bytes)
.p2align 2
sh_out_minute:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x19, #CTX_OUT_LEN]
    add x10, x20, #16
    cmp x9, x10
    b.lo 1f
    ldr x11, [x19, #CTX_OUT_PTR]
    add x11, x11, x20
    mov w12, #' '
    strb w12, [x11, #10]
    str x10, [x19, #CTX_OUT_LEN]
    ADDR x0, lit_utc
    mov x1, #lit_utc_len
    bl SYM(out_bytes)
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sh_out_status_icon(const uint8_t *p, uint64_t n)
.p2align 2
sh_out_status_icon:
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

// sh_status_stage(const uint8_t *p, uint64_t n): draft=1, deferred=2, open=3, blocked=4, in_progress=5, else 0
.p2align 2
sh_status_stage:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, str_draft
    bl sh_str_eq_c
    cbnz x0, 11f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_deferred
    bl sh_str_eq_c
    cbnz x0, 12f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_open
    bl sh_str_eq_c
    cbnz x0, 13f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_blocked
    bl sh_str_eq_c
    cbnz x0, 14f
    mov x0, x19
    mov x1, x20
    ADDR x2, str_in_prog
    bl sh_str_eq_c
    cbnz x0, 15f
    mov x0, #0
    b 20f
11: mov x0, #1
    b 20f
12: mov x0, #2
    b 20f
13: mov x0, #3
    b 20f
14: mov x0, #4
    b 20f
15: mov x0, #5
20: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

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

// ---- JSON error emitters (stdout, exact brerror.rt format)

// sh_emit_err_not_found(const STR *id): writes ISSUE_NOT_FOUND JSON, returns 3
.p2align 2
sh_emit_err_not_found:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]              // id.p, id.n
    ADDR x0, err_nf_1
    mov x1, #err_nf_1_len
    bl SYM(out_bytes)
    // Build "Issue not found: " + id in arena, then out_quoted
    mov x16, #err_nf_pfx_len
    add x21, x20, x16
    mov x0, x21
    bl SYM(arena_alloc)
    mov x22, x0
    ADDR x1, err_nf_pfx
    mov x2, #0
1:
    mov x16, #err_nf_pfx_len
    cmp x2, x16
    b.hs 2f
    ldrb w3, [x1, x2]
    strb w3, [x22, x2]
    add x2, x2, #1
    b 1b
2:  mov x2, #0
3:  cmp x2, x20
    b.hs 4f
    ldrb w3, [x19, x2]
    mov x16, #err_nf_pfx_len
    add x4, x2, x16
    strb w3, [x22, x4]
    add x2, x2, #1
    b 3b
4:  mov x0, x22
    mov x1, x21
    bl SYM(out_quoted)
    ADDR x0, err_nf_2
    mov x1, #err_nf_2_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, err_nf_3
    mov x1, #err_nf_3_len
    bl SYM(out_bytes)
    mov x0, #3
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sh_emit_err_ambiguous(const STR *partial, const STR **matches, uint64_t count):
// Verifies every match is printable ASCII without '"' or '\', else returns NOT_MINE. Emits AMBIGUOUS_ID JSON, returns 3.
.p2align 2
sh_emit_err_ambiguous:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldp x19, x20, [x0]              // partial.p, partial.n
    mov x21, x1                     // matches (STR**)
    mov x22, x2                     // count
    // Validate matches and compute message buffer length
    mov x16, #(err_amb_p1_len + err_amb_p2_len + 1)
    add x23, x20, x16
    mov x24, #0                     // idx
1:  cmp x24, x22
    b.hs 10f
    ldr x9, [x21, x24, lsl #3]
    ldp x10, x11, [x9]              // m.p, m.n
    mov x12, #0
2:  cmp x12, x11
    b.hs 3f
    ldrb w13, [x10, x12]
    cmp w13, #0x20
    b.lo 95f
    cmp w13, #0x7e
    b.hi 95f
    cmp w13, #'"'
    b.eq 95f
    cmp w13, #'\\'
    b.eq 95f
    add x12, x12, #1
    b 2b
3:  add x23, x23, x11
    add x23, x23, #4                // quotes + ", "
    add x24, x24, #1
    b 1b
10: // Build message string in arena
    mov x0, x23
    bl SYM(arena_alloc)
    mov x25, x0                     // msg_buf
    mov x26, #0                     // msg_len
    ADDR x9, err_amb_p1
    mov x10, #0
11:
    mov x16, #err_amb_p1_len
    cmp x10, x16
    b.hs 12f
    ldrb w11, [x9, x10]
    strb w11, [x25, x26]
    add x26, x26, #1
    add x10, x10, #1
    b 11b
12: mov x10, #0
13: cmp x10, x20
    b.hs 14f
    ldrb w11, [x19, x10]
    strb w11, [x25, x26]
    add x26, x26, #1
    add x10, x10, #1
    b 13b
14: ADDR x9, err_amb_p2
    mov x10, #0
15:
    mov x16, #err_amb_p2_len
    cmp x10, x16
    b.hs 16f
    ldrb w11, [x9, x10]
    strb w11, [x25, x26]
    add x26, x26, #1
    add x10, x10, #1
    b 15b
16: mov x24, #0
17: cmp x24, x22
    b.hs 22f
    cbz x24, 18f
    mov w11, #','
    strb w11, [x25, x26]
    add x26, x26, #1
    mov w11, #' '
    strb w11, [x25, x26]
    add x26, x26, #1
18: mov w11, #'"'
    strb w11, [x25, x26]
    add x26, x26, #1
    ldr x9, [x21, x24, lsl #3]
    ldp x10, x12, [x9]
    mov x13, #0
19: cmp x13, x12
    b.hs 20f
    ldrb w11, [x10, x13]
    strb w11, [x25, x26]
    add x26, x26, #1
    add x13, x13, #1
    b 19b
20: mov w11, #'"'
    strb w11, [x25, x26]
    add x26, x26, #1
    add x24, x24, #1
    b 17b
22: mov w11, #']'
    strb w11, [x25, x26]
    add x26, x26, #1
    // Emit JSON
    ADDR x0, err_amb_1
    mov x1, #err_amb_1_len
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, x26
    bl SYM(out_quoted)
    ADDR x0, err_amb_2
    mov x1, #err_amb_2_len
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, x20
    bl SYM(out_quoted)
    ADDR x0, err_amb_3
    mov x1, #err_amb_3_len
    bl SYM(out_bytes)
    mov x24, #0
30: cmp x24, x22
    b.hs 35f
    cbz x24, 31f
    ADDR x0, err_amb_sep
    mov x1, #err_amb_sep_len
    bl SYM(out_bytes)
31: ADDR x0, err_amb_ind
    mov x1, #err_amb_ind_len
    bl SYM(out_bytes)
    ldr x9, [x21, x24, lsl #3]
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x24, x24, #1
    b 30f
35: ADDR x0, err_amb_4
    mov x1, #err_amb_4_len
    bl SYM(out_bytes)
    mov x0, #3
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- ID resolution: exact -> prefix -> partial via issue_all

// sh_resolve_one(SETUP *su, const char *raw, ISSUE *out, SET *all_set, uint64_t *all_loaded,
//                STR *err_trimmed, STR ***ambig_out, uint64_t *ambig_cnt)
// Returns: 0 = found into *out, 1 = not found, 2 = ambiguous, NOT_MINE = fall back to br-full.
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
    cbz x24, 95f                    // empty ID -> NOT_MINE (br-full validates DB first then INVALID_ID)

    // 2. Exact lookup via issue_one (O(log N) index seek)
    mov x0, x19
    mov x1, x23
    mov x2, x24
    mov x3, x21
    bl SYM(issue_one)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 10f
    ldr w9, [x21, #I_BITS]
    tbnz w9, #2, 95f                // IB_WISP -> NOT_MINE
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
    ldp x26, x27, [x19, #SU_PREFIX] // pfx.p, pfx.n
    cbz x26, 20f
    cbz x27, 20f
    // Check prefix ASCII
    mov x9, #0
13: cmp x9, x27
    b.hs 14f
    ldrb w10, [x26, x9]
    tbnz w10, #7, 95f
    add x9, x9, #1
    b 13b
14: add x28, x27, #1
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
    ldr w9, [x21, #I_BITS]
    tbnz w9, #2, 95f                // IB_WISP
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
    ldr w9, [x28, #I_BITS]
    tbnz w9, #2, 29f                // skip IB_WISP
    ldp x10, x11, [x28, #I_ID]      // cand.p, cand.n
    mov x12, #0
    cmp x11, x24
    cset x13, eq                    // eq_len
23: cmp x12, x11
    b.hs 24f
    ldrb w14, [x10, x12]
    tbnz w14, #7, 95f               // non-ASCII ID in set -> NOT_MINE
    cbz x13, 235f
    sub w15, w14, #'A'
    cmp w15, #25
    b.hi 232f
    add w14, w14, #32
232:
    ldrb w15, [x23, x12]
    cmp w14, w15
    b.eq 235f
    mov x13, #0
235:
    add x12, x12, #1
    b 23b
24: cbnz x13, 75f                   // exact case-insensitive match at x28!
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
    ldr w9, [x28, #I_BITS]
    tbnz w9, #2, 59f                // skip IB_WISP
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
    cbnz x0, 95f
    ldr w9, [x21, #I_BITS]
    tbnz w9, #2, 95f
    mov x0, #0
    b 99f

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
    bl SYM(issue_one)
    cmn x0, #1
    b.eq 95f
    cbnz x0, 50f                    // missing -> skip
    ldr x9, [sp, #152]              // scratch_iss
    ldr w10, [x9, #I_BITS]
    tbnz w10, #2, 50f               // skip IB_WISP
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
    bl sh_get_str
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
