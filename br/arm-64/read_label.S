// read_label.S (arm64): `br label list [ISSUE]` and `br label list-all` (SPEC.md S20, S29.1-S29.2, l2-reads.txt, lane 2).
// Exports:
//   int64_t cmd_label_list(void)
//   int64_t cmd_label_list_all(void)
// Handles JSON, TOON (via main.S toon_finish), quiet (-q), plain text, rich TTY (panel.S), and ID resolution errors (ids.S).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "line.h"
#include "panel.h"

// Tally entry (24 bytes): { STR label (16); uint64_t count (8) }
#define LT_LBL      0
#define LT_CNT      16
#define LT_SIZE     24

// ID_RES offsets (48 bytes, matching ids.S)
#define IDR_ID       0
#define IDR_INDEX    16
#define IDR_MATCHES  24
#define IDR_NMATCHES 32
#define IDR_FLAGS    40
#define IDR_SIZE     48

// Read context allocated zeroed in arena (320 bytes)
#define LR_SETUP    0       // SETUP (128)
#define LR_SET      128     // SET (64)
#define LR_LINE     192     // LINE (32)
#define LR_IS_JSON  224     // u32
#define LR_IS_QUIET 228     // u32
#define LR_ITEMS    232     // LT* (for list-all) or STR* (for list)
#define LR_NITEMS   240     // u64
#define LR_TOTAL    248     // u64 (sum of counts for list-all)
#define LR_ISS_ID   256     // STR (16: resolved issue id for `label list ISSUE`)
#define LR_PFX      272     // STR (16: effective prefix for ID resolution)
#define LR_SIZE     304

RODATA
lr_s_tomb:          .ascii "tombstone"
lr_s_pfx_key:       .ascii "issue_prefix"
lr_env_tmpdir:      .asciz "TMPDIR="
lr_fg_table:        .byte 36, 32, 33, 35, 34, 96, 92, 93, 95, 94

TEXT_LIT lr_j_lbr,          "["
TEXT_LIT lr_j_comma,        ","
TEXT_LIT lr_j_rbr_nl,       "]\n"
TEXT_LIT lr_j_lbl,          "{\"label\":"
TEXT_LIT lr_j_cnt,          ",\"count\":"
TEXT_LIT lr_j_rcb,          "}"

TEXT_LIT lr_t_no_proj,      "No labels in project.\n"
TEXT_LIT lr_t_no_proj_b,    "No labels in project."
TEXT_LIT lr_t_hdr1,         "Labels ("
TEXT_LIT lr_t_hdr2,         " total):\n"
TEXT_LIT lr_t_hdr_r1,       "Labels "
TEXT_LIT lr_t_hdr_r2,       " total)"
TEXT_LIT lr_t_no_for,       "No labels for "
TEXT_LIT lr_t_for,          "Labels for "
TEXT_LIT lr_t_dot_nl,       ".\n"
TEXT_LIT lr_t_col_nl,       ":\n"
TEXT_LIT lr_t_col,          ":"
TEXT_LIT lr_t_sp2,          "  "
TEXT_LIT lr_t_sp1,          " "
TEXT_LIT lr_t_nl,           "\n"
TEXT_LIT lr_t_nl2,          "\n\n"
TEXT_LIT lr_t_lparen,       "("
TEXT_LIT lr_t_sp_lparen,    " ("
TEXT_LIT lr_t_iss1,         " issue)\n"
TEXT_LIT lr_t_issN,         " issues)\n"
TEXT_LIT lr_t_r_iss1,       " issue"
TEXT_LIT lr_t_r_issN,       " issues"
TEXT_LIT lr_r_title,        "Project Labels"
TEXT_LIT lr_r_tot1,         "Total: "
TEXT_LIT lr_r_lbl1,         " label"
TEXT_LIT lr_r_lblN,         " labels"
TEXT_LIT lr_r_acr,          " across "
TEXT_LIT lr_r_asgn1,        " issue assignment"
TEXT_LIT lr_r_asgnN,        " issue assignments"

TEXT

// lr_c_len(x0=cstr) -> length
.p2align 2
lr_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// lr_label_style(x0=p, x1=n) -> ST_COLOR(fg, 0) matching panels.rt::label_color_fg
.p2align 2
lr_label_style:
    mov w9, #0
    mov x10, #0
1:  cmp x10, x1
    b.hs 2f
    ldrb w11, [x0, x10]
    add w9, w9, w11
    add x10, x10, #1
    b 1b
2:  and w9, w9, #255
    mov w10, #10
    udiv w11, w9, w10
    msub w12, w11, w10, w9          // sum_mod256 % 10
    ADDR x13, lr_fg_table
    ldrb w14, [x13, x12]
    lsl x0, x14, #8                 // ST_COLOR(fg, 0)
    ret

// lr_utf8_chars(x0=p, x1=n) -> count of UTF-8 scalar values (bytes where (b & 0xC0) != 0x80)
.p2align 2
lr_utf8_chars:
    mov x9, #0
    mov x10, #0
1:  cmp x10, x1
    b.hs 2f
    ldrb w11, [x0, x10]
    and w11, w11, #0xC0
    cmp w11, #0x80
    b.eq 15f
    add x9, x9, #1
15: add x10, x10, #1
    b 1b
2:  mov x0, x9
    ret

// lr_u64_digits(x0=val) -> decimal digit count (>= 1)
.p2align 2
lr_u64_digits:
    mov x9, #1
    mov x10, #10
1:  cmp x0, x10
    b.lo 2f
    udiv x0, x0, x10
    add x9, x9, #1
    b 1b
2:  mov x0, x9
    ret

// lr_clean_to_str(x0=p, x1=n, x2=STR *out): runs out_clean(p, n, 0) into arena STR
.p2align 2
lr_clean_to_str:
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

// lr_is_tombstone(x0=const ISSUE *) -> 1 if status == "tombstone", else 0
.p2align 2
lr_is_tombstone:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    mov x1, #I_STATUS
    add x2, sp, #16
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    cmp x1, #9
    b.ne 8f
    ADDR x1, lr_s_tomb
    mov x2, #9
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// lr_str_cmp(x0=STR *a, x1=STR *b) -> <0, 0, >0 (lexicographic byte order)
.p2align 2
lr_str_cmp:
    b SYM(k_compare)

// lr_seed_nodb_if_unset_tmpdir(x0=SETUP *su):
// On --no-db with TMPDIR unset (macOS), seeds SU_CACHE from issues.jsonl (or empty SET if absent).
.p2align 2
lr_seed_nodb_if_unset_tmpdir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: STR mapped
    mov x19, x0
    ldr x9, [x19, #SU_CACHE]
    cbnz x9, 9f
    ADDR x0, lr_env_tmpdir
    bl SYM(env_find)
    cbnz x0, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 1f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #SU_CACHE]
    b 9f
1:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    add x0, sp, #32
    mov x1, x20
    bl SYM(jsonl_read)
    cbnz x0, 9f
    str x20, [x19, #SU_CACHE]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lr_tally_project(x0=LR_CTX *st) -> 0 ok
// Collects all labels across non-tombstone issues, sorts by label bytes, deduplicates with counts into LR_ITEMS (LT*).
.p2align 2
lr_tally_project:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0                     // st
    ldp x20, x21, [x19, #(LR_SET + S_ISSUES)]

    // Pass 1: count total label occurrences on non-tombstone issues, and those whose issue is gone
    mov x22, #0                     // total
    ldr x9, [x19, #(LR_SET + S_LOST)]
    cbz x9, 7f
    ldr x22, [x9, #LO_NLABELS]
7:
    mov x23, #0                     // i
1:  cmp x23, x21
    b.hs 2f
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x20
    mov x0, x24
    bl lr_is_tombstone
    cbnz x0, 15f
    ldr w9, [x24, #I_NLABELS]
    add x22, x22, x9
15: add x23, x23, #1
    b 1b

2:  cbz x22, 90f
    str x22, [x19, #LR_TOTAL]
    // Allocate raw STR[total]
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x25, x0                     // STR *raw
    mov x26, #0                     // k = 0
    ldr x9, [x19, #(LR_SET + S_LOST)]
    cbz x9, 72f
    ldp x9, x10, [x9, #LO_LABELS]
71: cmp x26, x10
    b.hs 72f
    lsl x11, x26, #4
    ldr q0, [x9, x11]
    str q0, [x25, x11]
    add x26, x26, #1
    b 71b
72: mov x23, #0
3:  cmp x23, x21
    b.hs 4f
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x20
    mov x0, x24
    bl lr_is_tombstone
    cbnz x0, 35f
    ldr w9, [x24, #I_NLABELS]
    ldr x10, [x24, #I_LABELS]
    mov x11, #0
31: cmp x11, x9
    b.hs 35f
    add x12, x10, x11, lsl #4
    ldp x13, x14, [x12]
    add x15, x25, x26, lsl #4
    stp x13, x14, [x15]
    add x26, x26, #1
    add x11, x11, #1
    b 31b
35: add x23, x23, #1
    b 3b

4:  // Bottom-up stable mergesort on raw STR[total]
    cmp x22, #1
    b.ls 6f
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x26, x0                     // STR *tmp
    mov x23, #1                     // width
41: cmp x23, x22
    b.hs 6f
    mov x24, #0                     // left
42: cmp x24, x22
    b.hs 48f
    add x9, x24, x23                // mid = min(left+width, total)
    cmp x9, x22
    csel x9, x9, x22, lo
    add x10, x9, x23                // right = min(mid+width, total)
    cmp x10, x22
    csel x10, x10, x22, lo
    mov x11, x24                    // i = left
    mov x12, x9                     // j = mid
    mov x13, x24                    // out = left
43: cmp x11, x9
    b.hs 45f
    cmp x12, x10
    b.hs 44f
    stp x9, x10, [sp, #-16]!
    stp x11, x12, [sp, #-16]!
    stp x13, xzr, [sp, #-16]!
    add x0, x25, x11, lsl #4
    add x1, x25, x12, lsl #4
    bl lr_str_cmp
    ldp x13, xzr, [sp], #16
    ldp x11, x12, [sp], #16
    ldp x9, x10, [sp], #16
    cmp x0, #0
    b.gt 435f
    add x14, x25, x11, lsl #4
    ldp x15, x16, [x14]
    add x14, x26, x13, lsl #4
    stp x15, x16, [x14]
    add x11, x11, #1
    add x13, x13, #1
    b 43b
435: add x14, x25, x12, lsl #4
    ldp x15, x16, [x14]
    add x14, x26, x13, lsl #4
    stp x15, x16, [x14]
    add x12, x12, #1
    add x13, x13, #1
    b 43b
44: cmp x11, x9
    b.hs 46f
    add x14, x25, x11, lsl #4
    ldp x15, x16, [x14]
    add x14, x26, x13, lsl #4
    stp x15, x16, [x14]
    add x11, x11, #1
    add x13, x13, #1
    b 44b
45: cmp x12, x10
    b.hs 46f
    add x14, x25, x12, lsl #4
    ldp x15, x16, [x14]
    add x14, x26, x13, lsl #4
    stp x15, x16, [x14]
    add x12, x12, #1
    add x13, x13, #1
    b 45b
46: // Copy tmp[left..right) back to raw[left..right)
    mov x11, x24
47: cmp x11, x10
    b.hs 475f
    add x14, x26, x11, lsl #4
    ldp x15, x16, [x14]
    add x14, x25, x11, lsl #4
    stp x15, x16, [x14]
    add x11, x11, #1
    b 47b
475: mov x24, x10
    b 42b
48: lsl x23, x23, #1
    b 41b

6:  // Deduplicate sorted raw[0..total) into LT[unique]
    mov x9, #LT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // LT *out
    mov x27, #0                     // unique count
    mov x23, #0
61: cmp x23, x22
    b.hs 69f
    add x24, x25, x23, lsl #4
    cbz x27, 62f
    sub x9, x27, #1
    mov x10, #LT_SIZE
    madd x11, x9, x10, x26
    mov x0, x11                     // prev LT_LBL
    mov x1, x24                     // cur STR
    bl lr_str_cmp
    cbnz x0, 62f
    // Same label -> increment count
    sub x9, x27, #1
    mov x10, #LT_SIZE
    madd x11, x9, x10, x26
    ldr x12, [x11, #LT_CNT]
    add x12, x12, #1
    str x12, [x11, #LT_CNT]
    b 68f
62: mov x10, #LT_SIZE
    madd x11, x27, x10, x26
    ldp x12, x13, [x24]
    stp x12, x13, [x11, #LT_LBL]
    mov x14, #1
    str x14, [x11, #LT_CNT]
    add x27, x27, #1
68: add x23, x23, #1
    b 61b
69: str x26, [x19, #LR_ITEMS]
    str x27, [x19, #LR_NITEMS]

90: mov x0, #0
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// The labels of the whole project straight from the rows. `br` asks the index over the status for the deleted issues, even where the table says something else, and
// the table `labels` for the rest. It reads nothing more of an issue
//
// A table of words: its slots, how many less one, how many are taken
#define LW_SLOTS 0
#define LW_MASK 8
#define LW_USED 16
#define LS_WORD 0
#define LS_HASH 16
#define LS_CNT 24
#define LS_SIZE 32
#define LF_DB 0
#define LF_GONE 16              // the ids of the deleted issues
#define LF_LABELS 48            // the labels
#define LF_TOTAL 80
#define LF_SIZE 96

// lw_slot(x0 = table, x1, x2 = a word, x3 = 1: a new slot with the count 0 if it isn't there yet) -> its slot, or 0
//   x19 table  x20, x21 the word  x22 its hash  x23 which  x24 the slot
.p2align 2
lw_slot:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x3, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #LW_SLOTS]
    orr x9, x9, x3
    mov x24, #0
    cbz x9, 8f
    mov x0, x1
    mov x1, x2
    bl SYM(k_hash)
    mov w22, w0
    ldr x9, [sp, #64]
    cbz x9, 3f
    ldp x9, x10, [x19, #LW_MASK]    // never more than half full
    add x9, x9, #1                  // its slots, 1 if it has none yet
    add x10, x10, #1
    lsl x10, x10, #1
    cmp x9, x10
    b.hs 3f
    lsl x23, x9, #1                 // twice as many
    mov x9, #128
    cmp x23, x9
    csel x23, x23, x9, hi
    lsl x0, x23, #5
    bl SYM(arena_alloc)
    sub x23, x23, #1
    ldp x9, x10, [x19, #LW_SLOTS]
    stp x0, x23, [x19, #LW_SLOTS]
    cbz x9, 3f
    add x10, x9, x10, lsl #5        // the last of the old ones
1:  cmp x9, x10
    b.hi 3f
    ldp x11, x12, [x9, #LS_WORD]
    cbz x11, 2f
    ldp x13, x14, [x9, #LS_HASH]
    mov x15, x13
11: and x15, x15, x23
    add x24, x0, x15, lsl #5
    add x15, x15, #1
    ldr x3, [x24, #LS_WORD]
    cbnz x3, 11b
    stp x11, x12, [x24, #LS_WORD]
    stp x13, x14, [x24, #LS_HASH]
2:  add x9, x9, #LS_SIZE
    b 1b
3:  mov x23, x22
4:  ldp x9, x10, [x19, #LW_SLOTS]
    and x23, x23, x10
    add x24, x9, x23, lsl #5
    add x23, x23, #1
    ldp x0, x10, [x24, #LS_WORD]
    cbz x0, 5f
    ldr x11, [x24, #LS_HASH]
    cmp x11, x22
    ccmp x10, x21, #0, eq
    b.ne 4b
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbz x0, 4b
    b 8f
5:  ldr x9, [sp, #64]
    cbnz x9, 6f
    mov x24, #0
    b 8f
6:  stp x20, x21, [x24, #LS_WORD]
    stp x22, xzr, [x24, #LS_HASH]
    ldr x9, [x19, #LW_USED]
    add x9, x9, #1
    str x9, [x19, #LW_USED]
8:  mov x0, x24
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lf_status_row(x0 = DB_ROW * of the index over the status, x1 = LF *): the id of a deleted issue. 0 or NOT_MINE
.p2align 2
lf_status_row:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] two DB_VAL, [sp, #80] DB_ROW
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    cmp x9, #9
    b.ne 7f
    ADDR x1, lr_s_tomb
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 7f
    ldr x9, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x0, [x19, #LF_DB]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ldr x2, [sp, #(32 + DV_SIZE + DV_INT)]
    add x3, sp, #80
    bl SYM(tree_seek)
    cbnz x0, 8f
    add x0, sp, #80
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, x19, #LF_GONE
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    mov x3, #1
    bl lw_slot
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// lf_label_row(x0 = DB_ROW * of `labels`, x1 = LF *): one more of its label, unless its issue is deleted. 0 or NOT_MINE
.p2align 2
lf_label_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] two DB_VAL: the issue and the label
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 7f                         // br reads past it
    add x0, x19, #LF_GONE
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    mov x3, #0
    bl lw_slot
    cbnz x0, 7f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    bl SYM(k_utf8)
    cbz x0, 8f
    add x0, x19, #LF_LABELS
    ldp x1, x2, [sp, #(32 + DV_SIZE + DV_PTR)]
    mov x3, #1
    bl lw_slot
    ldr x9, [x0, #LS_CNT]
    add x9, x9, #1
    str x9, [x0, #LS_CNT]
    ldr x9, [x19, #LF_TOTAL]
    add x9, x9, #1
    str x9, [x19, #LF_TOTAL]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lr_from_rows(x0 = LR_CTX *) -> 1: the labels are there, as behind lr_tally_project. 0: the issues have to be read. 2: br's error is kept
//   x19 LR  x20 LF *  x21 LT *  x22 how many  x23 the gap  x24, x25 which
.p2align 2
lr_from_rows:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    bl SYM(setup_no_db)
    cbnz x0, 8f
    ldr w9, [x19, #(LR_SETUP + SU_HAS_DB)]
    cbz w9, 8f
    add x0, x19, #LR_SETUP
    bl SYM(rows_open)
    cbz x0, 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    mov x0, #2
    cbnz x9, 9f
    b 8f
1:  ldr x21, [x19, #(LR_SETUP + SU_OPENED)]
    cbz x21, 8f
    mov x0, #LF_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    str x21, [x20, #LF_DB]
    mov x0, x21
    ldr w1, [x0, #DB_ROOT_IDX_ISSUES_STATUS]
    cbz w1, 8f
    ADDR x2, lf_status_row
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x0, [x20, #LF_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ADDR x2, lf_label_row
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 8f

    ldr x22, [x20, #(LF_LABELS + LW_USED)]
    mov x9, #LT_SIZE
    mul x0, x22, x9
    add x0, x0, #LT_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    stp x21, x22, [x19, #LR_ITEMS]
    ldr x9, [x20, #LF_TOTAL]
    str x9, [x19, #LR_TOTAL]
    cbz x22, 7f
    ldp x9, x10, [x20, #(LF_LABELS + LW_SLOTS)]
    add x10, x9, x10, lsl #5        // the last one
    mov x11, x21
2:  cmp x9, x10
    b.hi 3f
    ldp x12, x13, [x9, #LS_WORD]
    cbz x12, 21f
    ldr x14, [x9, #LS_CNT]
    stp x12, x13, [x11, #LT_LBL]
    str x14, [x11, #LT_CNT]
    add x11, x11, #LT_SIZE
21: add x9, x9, #LS_SIZE
    b 2b

3:  // by their bytes: the gaps are 1, 4, 13, 40 and so on
    mov x23, #1
31: add x9, x23, x23, lsl #1
    add x9, x9, #1
    cmp x9, x22
    b.hs 4f
    mov x23, x9
    b 31b
4:  mov x24, x23                    // which one goes to its place among those before it
5:  cmp x24, x22
    b.hs 6f
    mov x9, #LT_SIZE
    madd x9, x24, x9, x21
    ldp x10, x11, [x9, #LT_LBL]
    ldr x12, [x9, #LT_CNT]
    stp x10, x11, [x20, #LF_GONE]   // held here meanwhile
    str x12, [x20, #(LF_GONE + 16)]
    mov x25, x24
51: cmp x25, x23
    b.lo 52f
    sub x9, x25, x23
    mov x10, #LT_SIZE
    madd x0, x9, x10, x21
    add x1, x20, #LF_GONE
    bl SYM(k_compare)
    cmp x0, #0
    b.le 52f
    sub x9, x25, x23
    mov x10, #LT_SIZE
    madd x11, x9, x10, x21
    madd x12, x25, x10, x21
    ldp x13, x14, [x11, #LT_LBL]
    ldr x15, [x11, #LT_CNT]
    stp x13, x14, [x12, #LT_LBL]
    str x15, [x12, #LT_CNT]
    mov x25, x9
    b 51b
52: mov x10, #LT_SIZE
    madd x12, x25, x10, x21
    ldp x13, x14, [x20, #LF_GONE]
    ldr x15, [x20, #(LF_GONE + 16)]
    stp x13, x14, [x12, #LT_LBL]
    str x15, [x12, #LT_CNT]
    add x24, x24, #1
    b 5b
6:  cmp x23, #1
    b.eq 7f
    sub x23, x23, #1
    mov x9, #3
    udiv x23, x23, x9
    b 4b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lr_db_cfg_cb(x0=DB_ROW*, x1=STR *out): finds config key "issue_prefix" in DB
.p2align 2
lr_db_cfg_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]: DB_VAL[2] (48B)
    mov x19, x1
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + 0 * DV_SIZE + DV_PTR)]
    cmp x1, #12
    b.ne 8f
    ADDR x1, lr_s_pfx_key
    mov x2, #12
    bl SYM(k_equal)
    cbz x0, 8f
    ldp x9, x10, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// lr_resolve_prefix(x0=LR_CTX *st): populates LR_PFX matching shell/src/labels.rt (SU_PREFIX > DB config > the file's first issue, or br)
.p2align 2
lr_resolve_prefix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // st
    // 1. Configured prefix (SU_PREFIX from config.yaml / env)?
    ldp x9, x10, [x19, #(LR_SETUP + SU_PREFIX)]
    cbz x10, 1f
    stp x9, x10, [x19, #LR_PFX]
    b 9f
1:  // 2. If !F_NO_DB && SU_OPENED != 0: check DB config table for "issue_prefix"
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 2f                 // F_NO_DB
    ldr x20, [x19, #(LR_SETUP + SU_OPENED)]
    cbz x20, 2f
    ldr w1, [x20, #DB_ROOT_CONFIG]
    cbz w1, 2f
    stp xzr, xzr, [sp, #32]
    mov x0, x20
    ADDR x2, lr_db_cfg_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    ldp x9, x10, [sp, #32]
    cbz x10, 21f
    stp x9, x10, [x19, #LR_PFX]
    b 9f
21: add x0, x19, #LR_SETUP
    add x1, x19, #LR_PFX
    bl SYM(id_prefix_of_file)
    b 9f
2:  // 3. Fallback: id_first_prefix(&set)
    add x0, x19, #LR_SET
    add x1, x19, #LR_PFX
    bl SYM(id_first_prefix)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lr_emit_inline_rich_labels(x0=TXT *t, x1=LT* or STR*, x2=count, x3=stride)
// Appends `  <label>` with label_color_fg for each label (no trailing newline, matching panels.rt::label_inline_segs!).
.p2align 2
lr_emit_inline_rich_labels:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR cleaned
    mov x19, x0                     // TXT*
    mov x20, x1                     // arr
    mov x21, x2                     // count
    mov x22, x3                     // stride (LT_SIZE=24 or 16)
    mov x23, #0
1:  cmp x23, x21
    b.hs 9f
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, lr_t_sp2
    mov x3, #2
    bl SYM(txt_add)
    madd x24, x23, x22, x20
    ldp x0, x1, [x24]
    bl lr_label_style
    mov x24, x0                     // style
    madd x9, x23, x22, x20
    ldp x0, x1, [x9]
    add x2, sp, #64
    bl lr_clean_to_str
    mov x0, x19
    mov x1, x24
    ldp x2, x3, [sp, #64]
    bl SYM(txt_add)
    add x23, x23, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ============================================================================
// Public Entry Point 1: cmd_label_list (`br label list [ISSUE]`)
// ============================================================================
FN(cmd_label_list)
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111]: ID_RES (48B)
    // [sp, #112..127]: STR tmp
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #LR_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_LABEL_LIST
    add x1, x19, #LR_LINE
    bl SYM(line_command)
    cbnz x0, .Lcll_nm

    // Allow 0 or 1 positional word; reject verbose/port-jsonl
    ldr w22, [x19, #(LR_LINE + L_NWORDS)]
    cmp w22, #1
    b.hi .Lcll_nm
    add x0, x19, #LR_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcll_nm

    add x0, x19, #LR_SETUP
    bl SYM(setup_open)
    cbz x0, .Lcll_opened
    // For 0-arg `label list` (project-wide), policy_setup_compat rejects routes.jsonl/policy.yaml needlessly.
    cbnz w22, .Lcll_nm
    add x0, x19, #LR_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lcll_nm
    add x0, x19, #LR_SETUP
    add x1, sp, #112
    bl SYM(policy_load)
    cbnz x0, .Lcll_ret

.Lcll_opened:
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #LR_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #LR_IS_QUIET]

    tbz x9, #1, 100f
    add x0, x19, #LR_SETUP
    bl lr_seed_nodb_if_unset_tmpdir
100:
    cbnz w22, 101f                  // all labels of the project: the rows will do
    mov x0, x19
    bl lr_from_rows
    cmp x0, #1
    b.hi 102f
    b.ne 101f
    bl SYM(setup_no_auto_import)
    cbnz x0, 103f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 105f
103: add x0, x19, #LR_SETUP
    bl SYM(config_refused)
    cbnz x0, .Lcll_ret
    b 105f
101:
    add x0, x19, #LR_SETUP
    add x1, x19, #LR_SET
    bl SYM(issue_all)
    cbz x0, 1f
102: add x0, x19, #LR_SETUP
    bl SYM(read_failed)
    b .Lcll_ret

1:  cbnz w22, 12f
    bl SYM(setup_no_auto_import)    // for all labels it has them already if an import has looked at the database before
    cbnz x0, 12f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbz x0, 10f
12: add x0, x19, #LR_SETUP          // before it looks for the id
    bl SYM(config_refused)
    cbnz x0, .Lcll_ret
    cbnz w22, .Lcll_one
10:

    // ---- Mode A: `br label list` (no issue -> project unique labels) ----
    mov x0, x19
    bl lr_tally_project
105:
    ldp x23, x24, [x19, #LR_ITEMS]  // LT*, count

    ldr w9, [x19, #LR_IS_JSON]
    cbz w9, 10f
    // JSON string array
    ADDR x0, lr_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x22, #0
2:  cmp x22, x24
    b.hs 3f
    cbz x22, 21f
    ADDR x0, lr_j_comma
    mov x1, #1
    bl SYM(out_bytes)
21: mov x9, #LT_SIZE
    madd x10, x22, x9, x23
    ldp x0, x1, [x10, #LT_LBL]
    bl SYM(out_quoted)
    add x22, x22, #1
    b 2b
3:  ADDR x0, lr_j_rbr_nl
    mov x1, #lr_j_rbr_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b .Lcll_ret

10: ldr w9, [x19, #LR_IS_QUIET]
    cbnz w9, .Lcll_ok
    bl SYM(rich_mode)
    tbnz x0, #63, .Lcll_nm
    cbz x0, 15f
    // Rich TTY output (no panel, no trailing newline!)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    cbnz x24, 11f
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, lr_t_no_proj_b
    mov x3, #lr_t_no_proj_b_len
    bl SYM(txt_add)
    mov x0, x22
    bl SYM(txt_print)
    b .Lcll_ok
11: mov x0, x22
    mov x1, #ST_BOLD
    ADDR x2, lr_t_hdr_r1
    mov x3, #lr_t_hdr_r1_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x22
    ADDR x1, lr_t_lparen
    mov x2, #1
    bl SYM(txt_put)
    mov x0, x22
    mov x1, x24
    bl SYM(txt_number)
    mov x0, x22
    ADDR x1, lr_t_hdr_r2
    mov x2, #lr_t_hdr_r2_len
    bl SYM(txt_put)
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, #LT_SIZE
    bl lr_emit_inline_rich_labels
    mov x0, x22
    bl SYM(txt_print)
    b .Lcll_ok

15: // Plain text project labels
    cbnz x24, 16f
    ADDR x0, lr_t_no_proj
    mov x1, #lr_t_no_proj_len
    bl SYM(out_bytes)
    b .Lcll_ok
16: ADDR x0, lr_t_hdr1
    mov x1, #lr_t_hdr1_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, lr_t_hdr2
    mov x1, #lr_t_hdr2_len
    bl SYM(out_bytes)
    mov x22, #0
17: cmp x22, x24
    b.hs .Lcll_ok
    ADDR x0, lr_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    mov x9, #LT_SIZE
    madd x10, x22, x9, x23
    ldp x0, x1, [x10, #LT_LBL]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, lr_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 17b

    // ---- Mode B: `br label list ISSUE` ----
.Lcll_one:
    mov x0, x19
    bl lr_resolve_prefix
    ldr x9, [x19, #(LR_LINE + L_WORDS)]
    ldr x22, [x9]                   // raw char*
    mov x0, x22
    bl lr_c_len
    mov x3, x0
    add x0, x19, #LR_SET
    add x1, x19, #LR_PFX
    mov x2, x22
    add x4, sp, #64                 // ID_RES*
    bl SYM(id_resolve)
    cmn x0, #1
    b.eq .Lcll_nm
    cbz x0, 20f
    // Emit exact ID error (not found / ambiguous / invalid)
    add x1, sp, #64
    bl SYM(id_emit_error)
    b .Lcll_ret

20: // Found unique issue!
    ldr x9, [sp, #(64 + IDR_INDEX)]
    ldr x10, [x19, #(LR_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x22, x9, x11, x10          // ISSUE*
    ldp x9, x10, [x22, #I_ID]
    stp x9, x10, [x19, #LR_ISS_ID]
    ldr x23, [x22, #I_LABELS]       // STR* (already sorted!)
    ldr w24, [x22, #I_NLABELS]      // count

    ldr w9, [x19, #LR_IS_JSON]
    cbz w9, 30f
    // JSON string array
    ADDR x0, lr_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x22, #0
21: cmp x22, x24
    b.hs 22f
    cbz x22, 215f
    ADDR x0, lr_j_comma
    mov x1, #1
    bl SYM(out_bytes)
215: add x10, x23, x22, lsl #4
    ldp x0, x1, [x10]
    bl SYM(out_quoted)
    add x22, x22, #1
    b 21b
22: ADDR x0, lr_j_rbr_nl
    mov x1, #lr_j_rbr_nl_len
    bl SYM(out_bytes)
    b .Lcll_ok

30: ldr w9, [x19, #LR_IS_QUIET]
    cbnz w9, .Lcll_ok
    bl SYM(rich_mode)
    tbnz x0, #63, .Lcll_nm
    cbz x0, 35f
    // Rich TTY output (no panel, no trailing newline!)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    ldp x0, x1, [x19, #LR_ISS_ID]
    add x2, sp, #112
    bl lr_clean_to_str
    cbnz x24, 31f
    mov x0, x22
    mov x1, #ST_DIM
    ADDR x2, lr_t_no_for
    mov x3, #lr_t_no_for_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #112]
    bl SYM(txt_add)
    mov x0, x22
    bl SYM(txt_print)
    b .Lcll_ok
31: mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, lr_t_for
    mov x3, #lr_t_for_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #112]
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, lr_t_col
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x22
    mov x1, x23
    mov x2, x24
    mov x3, #16
    bl lr_emit_inline_rich_labels
    mov x0, x22
    bl SYM(txt_print)
    b .Lcll_ok

35: // Plain text single issue labels
    cbnz x24, 36f
    ADDR x0, lr_t_no_for
    mov x1, #lr_t_no_for_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #LR_ISS_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, lr_t_dot_nl
    mov x1, #lr_t_dot_nl_len
    bl SYM(out_bytes)
    b .Lcll_ok
36: ADDR x0, lr_t_for
    mov x1, #lr_t_for_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #LR_ISS_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, lr_t_col_nl
    mov x1, #lr_t_col_nl_len
    bl SYM(out_bytes)
    mov x22, #0
37: cmp x22, x24
    b.hs .Lcll_ok
    ADDR x0, lr_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    add x10, x23, x22, lsl #4
    ldp x0, x1, [x10]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, lr_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 37b

.Lcll_ok:
    mov x0, #0
    b .Lcll_ret
.Lcll_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcll_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret
END(cmd_label_list)

// ============================================================================
// Public Entry Point 2: cmd_label_list_all (`br label list-all`)
// ============================================================================
FN(cmd_label_list_all)
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]: STR cleaned
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]

    mov x0, #LR_SIZE
    bl SYM(arena_alloc)
    mov x19, x0

    mov x0, #CMD_LABEL_LIST_ALL
    add x1, x19, #LR_LINE
    bl SYM(line_command)
    cbnz x0, .Lcla_nm

    ldr w9, [x19, #(LR_LINE + L_NWORDS)]
    cbnz w9, .Lcla_nm
    add x0, x19, #LR_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .Lcla_nm

    add x0, x19, #LR_SETUP
    bl SYM(setup_open)
    cbz x0, .Lcla_opened
    add x0, x19, #LR_SETUP
    bl SYM(setup_open_base)
    cbnz x0, .Lcla_nm
    add x0, x19, #LR_SETUP
    add x1, sp, #80
    bl SYM(policy_load)
    cbnz x0, .Lcla_ret

.Lcla_opened:
    ldr x9, [x20, #CTX_FLAGS]
    tst x9, #F_JSON
    cset w10, ne
    str w10, [x19, #LR_IS_JSON]
    tst x9, #F_QUIET
    cset w10, ne
    str w10, [x19, #LR_IS_QUIET]

    tbz x9, #1, 100f
    add x0, x19, #LR_SETUP
    bl lr_seed_nodb_if_unset_tmpdir
100:
    mov x0, x19
    bl lr_from_rows
    cmp x0, #1
    b.eq 11f
    b.hi 102f
    add x0, x19, #LR_SETUP
    add x1, x19, #LR_SET
    bl SYM(issue_all)
    cbz x0, 1f
102: add x0, x19, #LR_SETUP
    bl SYM(read_failed)
    b .Lcla_ret

1:  mov x0, x19
    bl lr_tally_project
11: ldp x23, x24, [x19, #LR_ITEMS]  // LT*, unique count

    // JSON / TOON
    ldr w9, [x19, #LR_IS_JSON]
    cbz w9, 10f
    ADDR x0, lr_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x22, #0
2:  cmp x22, x24
    b.hs 3f
    cbz x22, 21f
    ADDR x0, lr_j_comma
    mov x1, #1
    bl SYM(out_bytes)
21: ADDR x0, lr_j_lbl
    mov x1, #lr_j_lbl_len
    bl SYM(out_bytes)
    mov x9, #LT_SIZE
    madd x25, x22, x9, x23
    ldp x0, x1, [x25, #LT_LBL]
    bl SYM(out_quoted)
    ADDR x0, lr_j_cnt
    mov x1, #lr_j_cnt_len
    bl SYM(out_bytes)
    ldr x0, [x25, #LT_CNT]
    bl SYM(out_u64)
    ADDR x0, lr_j_rcb
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 2b
3:  ADDR x0, lr_j_rbr_nl
    mov x1, #lr_j_rbr_nl_len
    bl SYM(out_bytes)
    b .Lcla_ok

10: ldr w9, [x19, #LR_IS_QUIET]
    cbnz w9, .Lcla_ok
    bl SYM(rich_mode)
    tbnz x0, #63, .Lcla_nm
    cbz x0, 40f

    // Rich TTY: empty -> bare dim line (no panel); non-empty -> panel_out("Project Labels")!
    cbnz x24, 20f
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
    mov x1, #ST_DIM
    ADDR x2, lr_t_no_proj_b
    mov x3, #lr_t_no_proj_b_len
    bl SYM(txt_add)
    mov x0, x22
    bl SYM(txt_print)
    b .Lcla_ok

20: mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0                     // TXT *body
    mov x25, #0                     // i = 0..unique-1
21: cmp x25, x24
    b.hs 30f
    cbz x25, 22f
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, lr_t_nl
    mov x3, #1
    bl SYM(txt_add)
22: mov x9, #LT_SIZE
    madd x26, x25, x9, x23          // LT*
    ldp x0, x1, [x26, #LT_LBL]
    bl lr_label_style
    mov x9, x0
    mov x0, x22
    mov x1, x9
    bl SYM(txt_open)
    ldp x0, x1, [x26, #LT_LBL]
    add x2, sp, #80
    bl lr_clean_to_str
    mov x0, x22
    ldp x1, x2, [sp, #80]
    bl SYM(txt_put)
    // Pad right to 20 UTF-8 scalar chars
    ldp x0, x1, [sp, #80]
    bl lr_utf8_chars
    cmp x0, #20
    b.hs 23f
    mov x9, #20
    sub x1, x9, x0
    mov x0, x22
    bl SYM(txt_spaces)
23: // Right-aligned 4-char count + " issue[s]" in ST_DIM
    mov x0, x22
    mov x1, #ST_DIM
    bl SYM(txt_open)
    ldr x0, [x26, #LT_CNT]
    bl lr_u64_digits
    cmp x0, #4
    b.hs 24f
    mov x9, #4
    sub x1, x9, x0
    mov x0, x22
    bl SYM(txt_spaces)
24: mov x0, x22
    ldr x1, [x26, #LT_CNT]
    bl SYM(txt_number)
    ldr x9, [x26, #LT_CNT]
    cmp x9, #1
    b.ne 25f
    ADDR x1, lr_t_r_iss1
    mov x2, #lr_t_r_iss1_len
    b 26f
25: ADDR x1, lr_t_r_issN
    mov x2, #lr_t_r_issN_len
26: mov x0, x22
    bl SYM(txt_put)
    add x25, x25, #1
    b 21b

30: // Footer: "\n\n" + ST_DIM("Total: <n> label[s] across <total> issue assignment[s]")
    mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, lr_t_nl2
    mov x3, #2
    bl SYM(txt_add)
    mov x0, x22
    mov x1, #ST_DIM
    bl SYM(txt_open)
    mov x0, x22
    ADDR x1, lr_r_tot1
    mov x2, #lr_r_tot1_len
    bl SYM(txt_put)
    mov x0, x22
    mov x1, x24
    bl SYM(txt_number)
    cmp x24, #1
    b.ne 31f
    ADDR x1, lr_r_lbl1
    mov x2, #lr_r_lbl1_len
    b 32f
31: ADDR x1, lr_r_lblN
    mov x2, #lr_r_lblN_len
32: mov x0, x22
    bl SYM(txt_put)
    mov x0, x22
    ADDR x1, lr_r_acr
    mov x2, #lr_r_acr_len
    bl SYM(txt_put)
    ldr x25, [x19, #LR_TOTAL]
    mov x0, x22
    mov x1, x25
    bl SYM(txt_number)
    cmp x25, #1
    b.ne 33f
    ADDR x1, lr_r_asgn1
    mov x2, #lr_r_asgn1_len
    b 34f
33: ADDR x1, lr_r_asgnN
    mov x2, #lr_r_asgnN_len
34: mov x0, x22
    bl SYM(txt_put)

    // Title TXT("Project Labels", ST_NONE) + panel_out
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x25, x0
    mov x1, #PC_PLAIN
    ADDR x2, lr_r_title
    mov x3, #lr_r_title_len
    bl SYM(txt_add)
    mov x0, x22
    mov x1, x25
    mov x2, #ST_NONE
    bl SYM(panel_out)
    cbnz x0, .Lcla_nm
    b .Lcla_ok

40: // Plain text list-all
    cbnz x24, 41f
    ADDR x0, lr_t_no_proj
    mov x1, #lr_t_no_proj_len
    bl SYM(out_bytes)
    b .Lcla_ok
41: ADDR x0, lr_t_hdr1
    mov x1, #lr_t_hdr1_len
    bl SYM(out_bytes)
    mov x0, x24
    bl SYM(out_u64)
    ADDR x0, lr_t_hdr2
    mov x1, #lr_t_hdr2_len
    bl SYM(out_bytes)
    mov x22, #0
42: cmp x22, x24
    b.hs .Lcla_ok
    ADDR x0, lr_t_sp2
    mov x1, #2
    bl SYM(out_bytes)
    mov x9, #LT_SIZE
    madd x25, x22, x9, x23
    ldp x0, x1, [x25, #LT_LBL]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, lr_t_sp_lparen
    mov x1, #lr_t_sp_lparen_len
    bl SYM(out_bytes)
    ldr x0, [x25, #LT_CNT]
    bl SYM(out_u64)
    ldr x9, [x25, #LT_CNT]
    cmp x9, #1
    b.ne 43f
    ADDR x0, lr_t_iss1
    mov x1, #lr_t_iss1_len
    b 44f
43: ADDR x0, lr_t_issN
    mov x1, #lr_t_issN_len
44: bl SYM(out_bytes)
    add x22, x22, #1
    b 42b

.Lcla_ok:
    mov x0, #0
    b .Lcla_ret
.Lcla_nm:
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lcla_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret
END(cmd_label_list_all)

NOTE_STACK
