// jsonl.S (arm64): issues.jsonl to a SET of ISSUEs (layout.h), and set_find by id.
// SPEC.md S2 & S3, specs/Issues.antt, Fields.antt, Json.antt; fast.rt, issues.rt.
// Never guesses: any malformed line, validation failure, or rare form (duplicate comment id, NUL in a value)
// returns NOT_MINE (-1).
#include "asm.h"
#include "layout.h"
#include "db.h"

// Internal parser state on jsonl_read's stack (80 bytes)
#define PS_ISSUES    0
#define PS_COUNT     8
#define PS_HASH      16
#define PS_HASH_MASK 24
#define PS_EXT_TBL   32
#define PS_EXT_CAP   40
#define PS_EXT_CNT   48
#define PS_CID_TBL   56
#define PS_CID_CAP   64
#define PS_CID_CNT   72
#define PS_CID_LAST  88     // the highest number of a comment so far. 80 is taken: is there a wisp
#define PS_DUP_CMTS  96     // comments that were there twice
#define PS_SIZE      112

#define JL_EMPTY_TEXT 256   // in I_BITS while a line is read: source_repo or agent_context is ""

// Required issue fields bitmask: id(0), title(1), created_at(11), updated_at(13)
#define ISSUE_REQ_MASK 0x2803

// Issue field kinds in issue_key_desc
#define FK_ID          0
#define FK_TITLE       1
#define FK_TEXT        2
#define FK_SHORT       3
#define FK_FULL_TEXT   4
#define FK_STATUS      5
#define FK_TYPE        6
#define FK_EXT_REF     7
#define FK_DATE_REQ    8
#define FK_DATE_OPT    9
#define FK_PRIORITY    10
#define FK_MINUTES     11
#define FK_I32_OPT     12
#define FK_EPHEMERAL   13
#define FK_FLAG        14
#define FK_BYPASS_FLAG 15
#define FK_LABELS      16
#define FK_DEPS        17
#define FK_COMMENTS    18
#define FK_GATES       19

BSS_SYM(jl_seq_full, 8, 3)
#define JL_OPEN_SIZE 4096
BSS_SYM(jl_open, JL_OPEN_SIZE, 4)
BSS_SYM(jl_no_value, 8, 3)
BSS_SYM(g_jl_allow_dup_extref, 8, 3)
// 1: a line whose links br wouldn't store is read, and marked with IB_ODD_LINK. An import only cares for them in the lines that it writes
BSS_SYM(g_jl_links, 8, 3)

// byte_class[0..127] bit masks
#define BC_JSON_WS   0x01
#define BC_ASCII_WS  0x02
#define BC_SMALL     0x04
#define BC_ID_PREFIX 0x08
#define BC_LABEL     0x10
#define BC_DELIM     0x20
#define BC_SHORT_ESC 0x40
#define BC_HEX       0x80

TEXT

// ============================================================================
// int64_t set_find(const SET *set, const uint8_t *p, uint64_t n)
// Returns 0-based index into S_ISSUES, or -1 if absent. Never returns NOT_MINE
// for any error; -1 always means "not found".
// ============================================================================
FN(set_find)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    ldr x19, [x0, #S_COUNT]
    cbz x19, .Lsf_none
    ldr x20, [x0, #S_HASH]
    cbz x20, .Lsf_none
    ldr x21, [x0, #S_ISSUES]
    ldr x22, [x0, #S_HASH_MASK]
    mov x23, x1                     // p
    mov x24, x2                     // n

    mov x0, x23
    mov x1, x24
    bl SYM(k_hash)
    and x25, x0, x22                // slot = hash & mask

.Lsf_loop:
    ldr w26, [x20, x25, lsl #2]
    cbz w26, .Lsf_none
    sub x26, x26, #1                // idx = entry - 1
    // issue_ptr = issues + idx * 640  (640 = 5 * 128)
    add x9, x26, x26, lsl #2
    add x9, x21, x9, lsl #7
    ldp x0, x10, [x9, #I_ID]        // id.p, id.n
    cmp x10, x24
    b.ne .Lsf_next
    mov x1, x23
    mov x2, x24
    bl SYM(k_equal)
    cbnz x0, .Lsf_found
.Lsf_next:
    add x25, x25, #1
    and x25, x25, x22
    b .Lsf_loop

.Lsf_found:
    mov x0, x26
    b .Lsf_ret
.Lsf_none:
    mov x0, #-1
.Lsf_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(set_find)

// ============================================================================
// int64_t jsonl_read(const STR *file, SET *out)
// Parses every line of issues.jsonl into *out (S_ISSUES, S_COUNT, S_HASH, S_HASH_MASK).
// Returns 0 on success, NOT_MINE (-1) if anything is invalid or unhandled.
// ============================================================================
FN(jsonl_read)
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96 .. #207] = PSTATE (112 bytes), in it [sp, #176] = is there a wisp
    ADDR x9, SYM(jl_seq_full)
    str xzr, [x9]
    ADDR x9, SYM(jl_no_value)
    str xzr, [x9]
    str xzr, [sp, #176]
    str xzr, [sp, #(96 + PS_DUP_CMTS)]

    mov x19, x1                     // SET *out
    // Zero *out (64 bytes)
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]

    ldp x20, x21, [x0]              // file.p, file.n
    mov x26, #0
    cbz x21, .Ljr_ok_empty
    cbz x20, .Ljr_fail

    // 1. Validate UTF-8 over whole file in one SIMD pass
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, .Ljr_fail

    // 2. Count non-empty lines with k_line for one-shot allocation
    add x22, x20, x21               // file_end
    mov x23, x20                    // cur
    mov x24, #0                     // nlines
.Ljr_cnt_loop:
    cmp x23, x22
    b.hs .Ljr_cnt_done
    mov x0, x23
    sub x1, x22, x23
    bl SYM(k_line)
    cbz x0, .Ljr_cnt_adv
    add x24, x24, #1
.Ljr_cnt_adv:
    add x23, x23, x0
    cmp x23, x22
    b.hs .Ljr_cnt_done
    add x23, x23, #1                // skip '\n'
    b .Ljr_cnt_loop

.Ljr_cnt_done:
    cbz x24, .Ljr_ok_empty
    mov x9, #(1 << 24)
    cmp x24, x9
    b.hi .Ljr_fail

    // Zero PSTATE on stack
    add x25, sp, #96                // PSTATE *ps
    stp xzr, xzr, [x25, #0]
    stp xzr, xzr, [x25, #16]
    stp xzr, xzr, [x25, #32]
    stp xzr, xzr, [x25, #48]
    stp xzr, xzr, [x25, #64]
    str xzr, [x25, #PS_CID_LAST]

    // Allocate issues array: nlines * 640
    add x0, x24, x24, lsl #2
    lsl x0, x0, #7
    bl SYM(arena_alloc)
    str x0, [x25, #PS_ISSUES]

    // Allocate id hash table: next_pow2(max(16, nlines * 2)) * 4
    lsl x9, x24, #1
    mov x26, #16
.Ljr_pow2:
    cmp x26, x9
    b.hs .Ljr_pow2_done
    lsl x26, x26, #1
    b .Ljr_pow2
.Ljr_pow2_done:
    sub x9, x26, #1
    str x9, [x25, #PS_HASH_MASK]
    lsl x0, x26, #2
    bl SYM(arena_alloc)
    str x0, [x25, #PS_HASH]

    // 3. Parse every line
    mov x23, x20                    // cur
    mov x26, #1                     // line_no (1-based)
.Ljr_line_loop:
    cmp x23, x22
    b.hs .Ljr_done
    mov x0, x23
    sub x1, x22, x23
    bl SYM(k_line)
    add x27, x23, x0                // line_end
    mov x28, x27                    // next_cur
    cmp x28, x22
    b.hs .Ljr_no_nl
    add x28, x28, #1
.Ljr_no_nl:
    // Skip leading JSON whitespace on line
    mov x0, x23
    mov x1, x27
    bl jl_skip_ws
    cmp x0, x27
    b.hs .Ljr_next_line             // blank line

    // Compute ISSUE *it = issues + count * 640
    ldr x9, [x25, #PS_COUNT]
    ldr x10, [x25, #PS_ISSUES]
    add x11, x9, x9, lsl #2
    add x24, x10, x11, lsl #7       // it (save in x24 across parse_issue)

    mov x1, x27                     // line_end
    mov x2, x24                     // it
    mov x3, x25                     // ps
    bl jl_parse_issue
    cbnz x0, .Ljr_fail

    // Store 1-based line number
    str w26, [x24, #I_LINE]

    // Insert it->id into PS_HASH (reject duplicate id)
    ldr x20, [x25, #PS_COUNT]       // current index
    ldp x0, x1, [x24, #I_ID]
    bl SYM(k_hash)
    ldr x9, [x25, #PS_HASH_MASK]
    ldr x10, [x25, #PS_HASH]
    ldr x11, [x25, #PS_ISSUES]
    and x21, x0, x9                 // slot
.Ljr_hins_loop:
    ldr w12, [x10, x21, lsl #2]
    cbz w12, .Ljr_hins_store
    // Check if existing issue has same id
    sub x12, x12, #1
    add x13, x12, x12, lsl #2
    add x13, x11, x13, lsl #7
    ldp x0, x14, [x13, #I_ID]
    ldp x1, x15, [x24, #I_ID]
    cmp x14, x15
    b.ne .Ljr_hins_next
    mov x2, x14
    bl SYM(k_equal)
    cbnz x0, .Ljr_fail              // duplicate id!
    ldr x9, [x25, #PS_HASH_MASK]
    ldr x10, [x25, #PS_HASH]
    ldr x11, [x25, #PS_ISSUES]
.Ljr_hins_next:
    add x21, x21, #1
    and x21, x21, x9
    b .Ljr_hins_loop
.Ljr_hins_store:
    add w12, w20, #1
    str w12, [x10, x21, lsl #2]

    ldr w9, [x24, #I_BITS]
    tst w9, #IB_WISP
    b.eq 1f
    str x24, [sp, #176]             // and its external_ref may be another one's, too
    mov x0, x25
    mov x1, x24
    bl jl_count_twice
    b .Ljr_inc_cnt
1:  mov x0, x25
    mov x1, x24
    bl jl_number_comments
    cbnz x0, .Ljr_fail
    // If external_ref is non-empty, check uniqueness across file (unless caller permits duplicates e.g. --rename-prefix)
    ldp x1, x2, [x24, #I_EXTERNAL_REF]
    cbz x2, .Ljr_inc_cnt
    ADDR x9, SYM(g_jl_allow_dup_extref)
    ldr x9, [x9]
    cbnz x9, .Ljr_inc_cnt
    mov x0, x25
    bl jl_ext_insert
    cbnz x0, .Ljr_fail

.Ljr_inc_cnt:
    add x20, x20, #1
    str x20, [x25, #PS_COUNT]

.Ljr_next_line:
    add x26, x26, #1
    mov x23, x28
    b .Ljr_line_loop

.Ljr_done:
    ldr x26, [x25, #PS_COUNT]       // all records, with the wisps
    ldr x9, [sp, #176]
    cbz x9, 1f
    mov x0, x25
    bl jl_drop_wisps
1:  ldr x9, [x25, #PS_COUNT]
    cbz x9, .Ljr_ok_empty
    ldr x10, [x25, #PS_ISSUES]
    ldr x11, [x25, #PS_HASH]
    ldr x12, [x25, #PS_HASH_MASK]
    stp x10, x9, [x19, #S_ISSUES]
    stp x11, x12, [x19, #S_HASH]
.Ljr_ok_empty:
    ldr x9, [sp, #(96 + PS_DUP_CMTS)]
    str x9, [x19, #S_DUP_CMTS]
    mov x0, #3
    mov x1, x26
    bl SYM(bars_opened)
    mov x0, #0
    b .Ljr_ret
.Ljr_fail:
    mov x0, #NOT_MINE
.Ljr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret
END(jsonl_read)

// int64_t jsonl_seq_full(void): 1 if the last jsonl_read overflowed i64::MAX comment AUTOINCREMENT, else 0.
FN(jsonl_seq_full)
    ADDR x9, SYM(jl_seq_full)
    ldr x0, [x9]
    ret
END(jsonl_seq_full)

// int64_t jsonl_no_value(void): not 0 if the last jsonl_read met a line with IB_NO_VALUE
FN(jsonl_no_value)
    ADDR x9, SYM(jl_no_value)
    ldr x0, [x9]
    ret
END(jsonl_no_value)

// jl_drop_wisps(x0 = PSTATE *): the issues without the wisps, closed up, and their table made again
jl_drop_wisps:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr x20, [x19, #PS_ISSUES]
    ldr x21, [x19, #PS_COUNT]
    mov x9, x20                     // the next one's place
    mov x10, x20                    // the next to look at
    mov x11, #ISSUE_SIZE
    madd x12, x21, x11, x20
1:  cmp x10, x12
    b.hs 4f
    ldr w13, [x10, #I_BITS]
    tst w13, #IB_WISP
    b.eq 2f
    add x10, x10, #ISSUE_SIZE
    sub x21, x21, #1
    b 1b
2:  mov x13, #ISSUE_SIZE
3:  ldp q0, q1, [x10], #32
    stp q0, q1, [x9], #32
    subs x13, x13, #32
    b.ne 3b
    b 1b
4:  str x21, [x19, #PS_COUNT]
    ldr x22, [x19, #PS_HASH_MASK]
    ldr x23, [x19, #PS_HASH]
    add x9, x22, #1                 // 16 of them at least
    mov x10, x23
5:  stp xzr, xzr, [x10], #16
    subs x9, x9, #4
    b.ne 5b
    mov x24, #0
6:  cmp x24, x21
    b.hs 9f
    ldp x0, x1, [x20, #I_ID]
    bl SYM(k_hash)
7:  and x9, x0, x22
    ldr w10, [x23, x9, lsl #2]
    cbz w10, 8f
    add x0, x9, #1
    b 7b
8:  add x24, x24, #1
    str w24, [x23, x9, lsl #2]
    add x20, x20, #ISSUE_SIZE
    b 6b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// jl_skip_ws(x0=p, x1=end) -> x0=p'
// Skips JSON whitespace (' ', '\t', '\r', '\n'). Leaf, preserves x1, x4..x30.
// ============================================================================
jl_skip_ws:
    cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #32
    b.hi 2f                         // fast path: printable ASCII / UTF-8
    ADDR x3, byte_class
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #127
    b.hi 2f
    ldrb w2, [x3, x2]
    tbz w2, #0, 2f                  // BC_JSON_WS = bit 0
    add x0, x0, #1
    b 1b
2:  ret

// ============================================================================
// jl_hex4(x0=p) -> x0=value (0..0xFFFF) or -1. Leaf. Caller checks p+4 <= end.
// Clobbers x1, x2, x3.
// ============================================================================
jl_hex4:
    mov x1, #0
    mov x2, #4
1:  ldrb w3, [x0], #1
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 2f
    orr w3, w3, #0x20               // tolower ASCII
    sub w4, w3, #'a'
    cmp w4, #5
    b.hi 3f
    add w4, w4, #10
2:  lsl x1, x1, #4
    orr x1, x1, x4
    subs x2, x2, #1
    b.ne 1b
    mov x0, x1
    ret
3:  mov x0, #-1
    ret

// ============================================================================
// jl_scan_string(x0=p, x1=end) -> x0=next_p (0 on err), x1=raw_start, x2=raw_len, x3=had_escape
// Strict RFC 8259 string scanner using SIMD k_plain. Rejects control < 0x20,
// invalid escapes, \u0000, and lone surrogates. jl_scan_any lets \u0000 through.
// ============================================================================
.p2align 2
jl_scan_any:
    mov x2, #1
    b jl_scan
.p2align 2
jl_scan_string:
    mov x2, #0
jl_scan:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x24, x2                     // is \u0000 fine?

    cmp x0, x1
    b.hs .Lss_err
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne .Lss_err

    add x19, x0, #1                 // raw_start
    mov x20, x19                    // cur
    mov x21, x1                     // end
    mov x22, #0                     // had_escape
    ADDR x23, byte_class

.Lss_loop:
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_plain)
    add x20, x20, x0
    cmp x20, x21
    b.hs .Lss_err
    ldrb w9, [x20]
    cmp w9, #'"'
    b.eq .Lss_ok
    cmp w9, #'\\'
    b.ne .Lss_err                   // raw control byte < 0x20

    mov x22, #1
    add x20, x20, #1                // skip '\'
    cmp x20, x21
    b.hs .Lss_err
    ldrb w9, [x20], #1
    cmp w9, #'u'
    b.eq .Lss_u
    cmp w9, #127
    b.hi .Lss_err
    ldrb w10, [x23, x9]
    tbz w10, #6, .Lss_err           // BC_SHORT_ESC = bit 6
    b .Lss_loop

.Lss_u:
    sub x9, x21, x20
    cmp x9, #4
    b.lo .Lss_err
    mov x0, x20
    bl jl_hex4
    tbnz x0, #63, .Lss_err
    orr x9, x0, x24
    cbz x9, .Lss_err                // reject \u0000
    add x20, x20, #4
    // Check surrogate range 0xD800..0xDFFF
    lsr x9, x0, #10
    cmp x9, #0x36                   // 0xD800..0xDBFF (high surrogate)
    b.eq .Lss_high
    cmp x9, #0x37                   // 0xDC00..0xDFFF (lone low surrogate)
    b.eq .Lss_err
    b .Lss_loop

.Lss_high:
    // Must be immediately followed by \uDC00..\uDFFF
    sub x9, x21, x20
    cmp x9, #6
    b.lo .Lss_err
    ldrb w9, [x20]
    cmp w9, #'\\'
    b.ne .Lss_err
    ldrb w9, [x20, #1]
    cmp w9, #'u'
    b.ne .Lss_err
    add x0, x20, #2
    bl jl_hex4
    tbnz x0, #63, .Lss_err
    lsr x9, x0, #10
    cmp x9, #0x37                   // must be 0xDC00..0xDFFF
    b.ne .Lss_err
    add x20, x20, #6
    b .Lss_loop

.Lss_ok:
    sub x2, x20, x19                // raw_len
    add x0, x20, #1                 // next_p (after closing '"')
    mov x1, x19                     // raw_start
    mov x3, x22                     // had_escape
    b .Lss_ret
.Lss_err:
    mov x0, #0
.Lss_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// jl_is_blank_utf8(x0=p, x1=n) -> x0 (1 if blank per Text.antt Unicode ws, 0 else)
// Leaf. Assumes valid UTF-8.
// ============================================================================
jl_is_blank_utf8:
    add x2, x0, x1                  // end
.Lbu_loop:
    cmp x0, x2
    b.hs .Lbu_yes
    ldrb w3, [x0]
    cmp w3, #128
    b.hs .Lbu_wide
    cmp w3, #32
    b.eq .Lbu_adv1
    sub w4, w3, #9
    cmp w4, #4                      // 9..13
    b.ls .Lbu_adv1
    mov x0, #0
    ret
.Lbu_adv1:
    add x0, x0, #1
    b .Lbu_loop
.Lbu_wide:
    cmp w3, #0xC2
    b.ne .Lbu_w3
    sub x4, x2, x0
    cmp x4, #2
    b.lo .Lbu_no
    ldrb w4, [x0, #1]
    cmp w4, #0x85
    b.eq .Lbu_adv2
    cmp w4, #0xA0
    b.ne .Lbu_no
.Lbu_adv2:
    add x0, x0, #2
    b .Lbu_loop
.Lbu_w3:
    sub x4, x2, x0
    cmp x4, #3
    b.lo .Lbu_no
    ldrb w4, [x0, #1]
    ldrb w5, [x0, #2]
    cmp w3, #0xE1
    b.ne .Lbu_e2
    cmp w4, #0x9A
    b.ne .Lbu_no
    cmp w5, #0x80
    b.ne .Lbu_no
    b .Lbu_adv3
.Lbu_e2:
    cmp w3, #0xE2
    b.ne .Lbu_e3
    cmp w4, #0x80
    b.ne .Lbu_e281
    sub w6, w5, #0x80
    cmp w6, #10                     // 0x80..0x8A
    b.ls .Lbu_adv3
    sub w6, w5, #0xA8
    cmp w6, #1                      // 0xA8..0xA9
    b.ls .Lbu_adv3
    cmp w5, #0xAF
    b.eq .Lbu_adv3
    b .Lbu_no
.Lbu_e281:
    cmp w4, #0x81
    b.ne .Lbu_no
    cmp w5, #0x9F
    b.ne .Lbu_no
    b .Lbu_adv3
.Lbu_e3:
    cmp w3, #0xE3
    b.ne .Lbu_no
    cmp w4, #0x80
    b.ne .Lbu_no
    cmp w5, #0x80
    b.ne .Lbu_no
.Lbu_adv3:
    add x0, x0, #3
    b .Lbu_loop
.Lbu_no:
    mov x0, #0
    ret
.Lbu_yes:
    mov x0, #1
    ret

// ============================================================================
// jl_check_chars(x0=p, x1=n, x2=max_chars) -> x0 (1 if scalar count <= max_chars, 0 else)
// Leaf. Fast path: bytes <= max_chars => always ok.
// ============================================================================
jl_check_chars:
    cmp x1, x2
    b.ls 3f
    add x3, x0, x1                  // end
    mov x4, #0                      // count
1:  cmp x0, x3
    b.hs 2f
    ldrb w5, [x0], #1
    and w5, w5, #0xC0
    cmp w5, #0x80                   // UTF-8 continuation byte?
    b.eq 1b
    add x4, x4, #1
    b 1b
2:  cmp x4, x2
    cset x0, ls
    ret
3:  mov x0, #1
    ret

// ============================================================================
// jl_is_id(x0=p, x1=n) -> x0 (1 if it is an id (S2.7), 2 if it is a wisp's, else 0)
// Leaf.
// ============================================================================
jl_is_id:
    mov x10, #1
    cbz x1, .Lid_no
    cmp x1, #105
    b.hi .Lid_no
    // Find last '-' (45)
    mov x2, #0                      // i
    mov x3, #0                      // dash
1:  cmp x2, x1
    b.hs 2f
    ldrb w4, [x0, x2]
    cmp w4, #'-'
    csel x3, x2, x3, eq
    add x2, x2, #1
    b 1b
2:  cbz x3, .Lid_no                 // dash >= 1
    cmp x3, #64
    b.hi .Lid_no                    // dash <= 64

    // Check prefix p[0..dash-1] has only BC_ID_PREFIX
    ADDR x5, byte_class
    mov x2, #0
3:  cmp x2, x3
    b.hs 4f
    ldrb w4, [x0, x2]
    cmp w4, #127
    b.hi .Lid_no
    ldrb w6, [x5, x4]
    tbz w6, #3, .Lid_no             // BC_ID_PREFIX = bit 3
    add x2, x2, #1
    b 3b

4:  // "-wisp-" anywhere (can only end at <= dash, since dash is last '-')
    cmp x3, #5
    b.lo 6f
    sub x6, x3, #5                  // last valid start index
    mov x2, #0
5:  cmp x2, x6
    b.hi 6f
    ldrb w4, [x0, x2]
    cmp w4, #'-'
    b.ne 55f
    ldrb w4, [x0, x2]               // already '-'
    add x7, x0, x2
    ldrb w4, [x7, #1]
    cmp w4, #'w'
    b.ne 55f
    ldrb w4, [x7, #2]
    cmp w4, #'i'
    b.ne 55f
    ldrb w4, [x7, #3]
    cmp w4, #'s'
    b.ne 55f
    ldrb w4, [x7, #4]
    cmp w4, #'p'
    b.ne 55f
    ldrb w4, [x7, #5]
    cmp w4, #'-'
    b.ne 55f
    mov x10, #2
    b 6f
55: add x2, x2, #1
    b 5b

6:  // Check suffix p[dash+1..n-1]: name (1..40 of a-z0-9), optional .u32(.u32)*
    add x2, x3, #1                  // cur index
    mov x6, #0                      // name_len
7:  cmp x2, x1
    b.hs 8f
    ldrb w4, [x0, x2]
    cmp w4, #'.'
    b.eq 9f
    cmp w4, #127
    b.hi .Lid_no
    ldrb w7, [x5, x4]
    tbz w7, #2, .Lid_no             // BC_SMALL = bit 2
    add x6, x6, #1
    cmp x6, #40
    b.hi .Lid_no
    add x2, x2, #1
    b 7b
8:  cbz x6, .Lid_no
    mov x0, x10
    ret

9:  // Encountered '.' -> name_len must be > 0, then path segments
    cbz x6, .Lid_no
    mov x8, #10
    mov x9, #0xFFFFFFFF
.Lid_seg:
    add x2, x2, #1                  // skip '.'
    mov x6, #0                      // seg_digits
    mov x7, #0                      // val
.Lid_dig:
    cmp x2, x1
    b.hs .Lid_seg_end
    ldrb w4, [x0, x2]
    cmp w4, #'.'
    b.eq .Lid_seg_dot
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi .Lid_no
    madd x7, x7, x8, x4
    cmp x7, x9
    b.hi .Lid_no
    mov x6, #1
    add x2, x2, #1
    b .Lid_dig
.Lid_seg_dot:
    cbz x6, .Lid_no
    b .Lid_seg
.Lid_seg_end:
    cbz x6, .Lid_no
    mov x0, x10
    ret
.Lid_no:
    mov x0, #0
    ret

// ============================================================================
// jl_parse_i64(x0=p, x1=end, x2=min_val, x3=max_val) -> x0=next_p (0 err), x1=val
// Strict whole JSON integer (rejects -0, leading 0, floats, exponents). Leaf.
// ============================================================================
jl_parse_i64:
    cmp x0, x1
    b.hs .Lpi_err
    mov x4, #0                      // neg
    ldrb w5, [x0]
    cmp w5, #'-'
    b.ne .Lpi_pos
    mov x4, #1
    add x0, x0, #1
    cmp x0, x1
    b.hs .Lpi_err
    ldrb w5, [x0]
    sub w6, w5, #'1'                // must be '1'..'9' (rejects -0 and -01)
    cmp w6, #8
    b.hi .Lpi_err
    b .Lpi_digits

.Lpi_pos:
    cmp w5, #'0'
    b.ne .Lpi_nz
    add x0, x0, #1
    mov x7, #0                      // val = 0
    b .Lpi_delim

.Lpi_nz:
    sub w6, w5, #'1'
    cmp w6, #8
    b.hi .Lpi_err

.Lpi_digits:
    mov x7, #0                      // u
    mov x8, #10
    // max_u_div10 = 922337203685477580 = 0x0CCCCCCCCCCCCCCC
    movz x9, #0xCCCC
    movk x9, #0xCCCC, lsl #16
    movk x9, #0xCCCC, lsl #32
    movk x9, #0x0CCC, lsl #48
    add x10, x4, #7                 // last allowed digit: 7 if pos, 8 if neg
.Lpi_dloop:
    cmp x0, x1
    b.hs .Lpi_sign
    ldrb w5, [x0]
    sub w6, w5, #'0'
    cmp w6, #9
    b.hi .Lpi_sign
    cmp x7, x9
    b.hi .Lpi_err
    b.lo .Lpi_acc
    cmp x6, x10
    b.hi .Lpi_err
.Lpi_acc:
    madd x7, x7, x8, x6
    add x0, x0, #1
    b .Lpi_dloop

.Lpi_sign:
    cbz x4, .Lpi_delim
    neg x7, x7

.Lpi_delim:
    // Must end at end or JSON delimiter (ws, ',', '}', ']')
    cmp x0, x1
    b.hs .Lpi_range
    ldrb w5, [x0]
    cmp w5, #127
    b.hi .Lpi_err
    ADDR x6, byte_class
    ldrb w5, [x6, x5]
    tbz w5, #5, .Lpi_err            // BC_DELIM = bit 5

.Lpi_range:
    cmp x7, x2
    b.lt .Lpi_err
    cmp x7, x3
    b.gt .Lpi_err
    mov x1, x7
    ret
.Lpi_err:
    mov x0, #0
    ret

// ============================================================================
// jl_parse_bool(x0=p, x1=end) -> x0=next_p (0 err), x1=0/1. Leaf.
// ============================================================================
jl_parse_bool:
    cmp x0, x1
    b.hs .Lpb_err
    ldrb w2, [x0]
    cmp w2, #'t'
    b.eq .Lpb_true
    cmp w2, #'f'
    b.ne .Lpb_err
    sub x3, x1, x0
    cmp x3, #5
    b.lo .Lpb_err
    ldrb w2, [x0, #1]
    cmp w2, #'a'
    b.ne .Lpb_err
    ldrb w2, [x0, #2]
    cmp w2, #'l'
    b.ne .Lpb_err
    ldrb w2, [x0, #3]
    cmp w2, #'s'
    b.ne .Lpb_err
    ldrb w2, [x0, #4]
    cmp w2, #'e'
    b.ne .Lpb_err
    add x0, x0, #5
    mov x2, #0
    b .Lpb_delim
.Lpb_true:
    sub x3, x1, x0
    cmp x3, #4
    b.lo .Lpb_err
    ldrb w2, [x0, #1]
    cmp w2, #'r'
    b.ne .Lpb_err
    ldrb w2, [x0, #2]
    cmp w2, #'u'
    b.ne .Lpb_err
    ldrb w2, [x0, #3]
    cmp w2, #'e'
    b.ne .Lpb_err
    add x0, x0, #4
    mov x2, #1
.Lpb_delim:
    cmp x0, x1
    b.hs .Lpb_ok
    ldrb w3, [x0]
    cmp w3, #127
    b.hi .Lpb_err
    ADDR x4, byte_class
    ldrb w3, [x4, x3]
    tbz w3, #5, .Lpb_err
.Lpb_ok:
    mov x1, x2
    ret
.Lpb_err:
    mov x0, #0
    ret

// ============================================================================
// jl_parse_null(x0=p, x1=end) -> x0=next_p (0 err). Leaf.
// ============================================================================
jl_parse_null:
    sub x2, x1, x0
    cmp x2, #4
    b.lo .Lpn_err
    ldrb w2, [x0]
    cmp w2, #'n'
    b.ne .Lpn_err
    ldrb w2, [x0, #1]
    cmp w2, #'u'
    b.ne .Lpn_err
    ldrb w2, [x0, #2]
    cmp w2, #'l'
    b.ne .Lpn_err
    ldrb w2, [x0, #3]
    cmp w2, #'l'
    b.ne .Lpn_err
    add x0, x0, #4
    cmp x0, x1
    b.hs .Lpn_ok
    ldrb w2, [x0]
    cmp w2, #127
    b.hi .Lpn_err
    ADDR x3, byte_class
    ldrb w2, [x3, x2]
    tbz w2, #5, .Lpn_err
.Lpn_ok:
    ret
.Lpn_err:
    mov x0, #0
    ret

// ============================================================================
// jl_skip_value(x0=p, x1=end, x2=depth, x3=check_f64) -> x0=next_p (0 on err)
// Strict RFC 8259 JSON value skipper (depth <= 127). If check_f64 != 0,
// a number has to have an f64, which 1e309 hasn't.
// ============================================================================
jl_skip_value:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = f64

    mov x20, x1                     // end
    mov x21, x2                     // depth
    mov x22, x3                     // check_f64
    bl jl_skip_ws
    mov x19, x0                     // p
    cmp x19, x20
    b.hs .Lsv_err

    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq .Lsv_str
    cmp w9, #'{'
    b.eq .Lsv_obj
    cmp w9, #'['
    b.eq .Lsv_arr
    cmp w9, #'t'
    b.eq .Lsv_bool
    cmp w9, #'f'
    b.eq .Lsv_bool
    cmp w9, #'n'
    b.eq .Lsv_null
    b .Lsv_num

.Lsv_str:
    mov x0, x19
    mov x1, x20
    bl jl_scan_any
    b .Lsv_ret

.Lsv_bool:
    mov x0, x19
    mov x1, x20
    bl jl_parse_bool
    b .Lsv_ret

.Lsv_null:
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    b .Lsv_ret

.Lsv_num:
    mov x10, x19                    // num_start
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne .Lsv_nint
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
.Lsv_nint:
    cmp w9, #'0'
    b.ne .Lsv_nnz
    add x19, x19, #1
    b .Lsv_nfrac
.Lsv_nnz:
    sub w11, w9, #'1'
    cmp w11, #8
    b.hi .Lsv_err
    add x19, x19, #1
.Lsv_nid:
    cmp x19, x20
    b.hs .Lsv_nfin
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lsv_nfrac
    add x19, x19, #1
    b .Lsv_nid
.Lsv_nfrac:
    cmp x19, x20
    b.hs .Lsv_nfin
    ldrb w9, [x19]
    cmp w9, #'.'
    b.ne .Lsv_nexp
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lsv_err
    add x19, x19, #1
.Lsv_nfd:
    cmp x19, x20
    b.hs .Lsv_nfin
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lsv_nexp
    add x19, x19, #1
    b .Lsv_nfd
.Lsv_nexp:
    cmp x19, x20
    b.hs .Lsv_nfin
    ldrb w9, [x19]
    orr w11, w9, #0x20
    cmp w11, #'e'
    b.ne .Lsv_nfin
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    cmp w9, #'+'
    b.eq .Lsv_nes
    cmp w9, #'-'
    b.ne .Lsv_ned0
.Lsv_nes:
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
.Lsv_ned0:
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lsv_err
    add x19, x19, #1
.Lsv_ned:
    cmp x19, x20
    b.hs .Lsv_nfin
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lsv_nfin
    add x19, x19, #1
    b .Lsv_ned
.Lsv_nfin:
    // Check delimiter
    cmp x19, x20
    b.hs .Lsv_nf64
    ldrb w9, [x19]
    cmp w9, #127
    b.hi .Lsv_err
    ADDR x11, byte_class
    ldrb w9, [x11, x9]
    tbz w9, #5, .Lsv_err
.Lsv_nf64:
    cbz x22, .Lsv_nok
    mov x0, x10
    sub x1, x19, x10
    add x2, sp, #48
    bl SYM(f64_parse)
    cbnz x0, .Lsv_err
.Lsv_nok:
    mov x0, x19
    b .Lsv_ret

.Lsv_obj:
    cmp x21, #127
    b.hs .Lsv_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.ne .Lsv_okv
    add x0, x19, #1
    b .Lsv_ret
.Lsv_okv:
    mov x0, x19
    mov x1, x20
    bl jl_scan_any
    cbz x0, .Lsv_err
    mov x1, x20
    bl jl_skip_ws
    cmp x0, x20
    b.hs .Lsv_err
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Lsv_err
    add x0, x0, #1
    mov x1, x20
    add x2, x21, #1
    mov x3, x22
    bl jl_skip_value
    cbz x0, .Lsv_err
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lsv_onext
    cmp w9, #'}'
    b.ne .Lsv_err
    add x0, x19, #1
    b .Lsv_ret
.Lsv_onext:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lsv_okv

.Lsv_arr:
    cmp x21, #127
    b.hs .Lsv_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne .Lsv_ael
    add x0, x19, #1
    b .Lsv_ret
.Lsv_ael:
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    mov x3, x22
    bl jl_skip_value
    cbz x0, .Lsv_err
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsv_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lsv_anext
    cmp w9, #']'
    b.ne .Lsv_err
    add x0, x19, #1
    b .Lsv_ret
.Lsv_anext:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lsv_ael

.Lsv_err:
    mov x0, #0
.Lsv_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// jl_parse_date(x0=raw_p, x1=raw_n, x2=DATE* d_out, x3=STR* s_out) -> x0 (0 ok, -1 err)
// Calls date_read, and gives the text as `shown` prints it: the raw one if that is it already.
// ============================================================================
jl_parse_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    mov x19, x0                     // raw_p
    mov x20, x1                     // raw_n
    mov x21, x2                     // d_out
    mov x22, x3                     // s_out

    bl SYM(date_read)
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(date_read_loose)
    cbnz x0, .Lpd_err
    b .Lpd_print
1:

    // Anything but YYYY-MM-DDTHH:MM:SS[.<digits>]Z is printed again: offsets, spaces, small letters, a leap second
    ldr w23, [x21, #8]              // d_out->ns
    movz w9, #0xCA00
    movk w9, #0x3B9A, lsl #16       // 1,000,000,000
    cmp w23, w9
    b.hs .Lpd_print

    cmp x20, #20
    b.lo .Lpd_print
    sub x9, x20, #1
    ldrb w10, [x19, x9]
    cmp w10, #'Z'
    b.ne .Lpd_print
    ldrb w10, [x19, #4]
    cmp w10, #'-'
    b.ne .Lpd_print
    ldrb w10, [x19, #7]
    cmp w10, #'-'
    b.ne .Lpd_print
    ldrb w10, [x19, #10]
    cmp w10, #'T'
    b.ne .Lpd_print
    ldrb w10, [x19, #13]
    cmp w10, #':'
    b.ne .Lpd_print
    ldrb w10, [x19, #16]
    cmp w10, #':'
    b.ne .Lpd_print

    // Verify all 14 digit positions in [0..18] (mask 0x6DB6F: bits 0-3,5-6,8-9,11-12,14-15,17-18)
    movz w11, #0xDB6F
    movk w11, #0x0006, lsl #16
    mov x12, #0
.Lpd_chk19:
    tbz w11, #0, .Lpd_chk19_n
    ldrb w10, [x19, x12]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi .Lpd_print
.Lpd_chk19_n:
    lsr w11, w11, #1
    add x12, x12, #1
    cmp x12, #19
    b.lo .Lpd_chk19

    // If raw_n > 20, verify p[19] == '.' and p[20..raw_n-2] are digits
    cmp x20, #20
    b.eq .Lpd_chk_canon
    ldrb w10, [x19, #19]
    cmp w10, #'.'
    b.ne .Lpd_print
    cmp x20, #22
    b.lo .Lpd_print                   // ".Z" invalid
    mov x12, #20
    sub x13, x20, #1
.Lpd_chkf:
    ldrb w10, [x19, x12]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi .Lpd_print
    add x12, x12, #1
    cmp x12, x13
    b.lo .Lpd_chkf

.Lpd_chk_canon:
    // Determine canonical length: 20 (ns==0), 24 (ns%1e6==0), 27 (ns%1e3==0), 30 (else)
    cbz w23, .Lpd_want20
    movz w9, #0x4240
    movk w9, #0x000F, lsl #16       // 1,000,000
    udiv w10, w23, w9
    msub w11, w10, w9, w23          // ns % 1,000,000
    cbz w11, .Lpd_want24
    mov w9, #1000
    udiv w10, w23, w9
    msub w11, w10, w9, w23          // ns % 1,000
    cbz w11, .Lpd_want27
    mov x24, #30
    b .Lpd_cmp_len
.Lpd_want20:
    mov x24, #20
    b .Lpd_cmp_len
.Lpd_want24:
    mov x24, #24
    b .Lpd_cmp_len
.Lpd_want27:
    mov x24, #27

.Lpd_cmp_len:
    cmp x20, x24
    b.ne .Lpd_format
    // Already canonical: zero-copy!
    stp x19, x20, [x22]
    mov x0, #0
    b .Lpd_ret

.Lpd_format:
    // Copy YYYY-MM-DDTHH:MM:SS + canonical fraction + 'Z' into 32-byte arena slice
    mov x0, #32
    bl SYM(arena_alloc)
    // Copy 19 bytes (16 + 3)
    ldr q0, [x19]
    str q0, [x0]
    ldrb w9, [x19, #16]
    strb w9, [x0, #16]
    ldrb w9, [x19, #17]
    strb w9, [x0, #17]
    ldrb w9, [x19, #18]
    strb w9, [x0, #18]
    add x10, x0, #19
    cbz w23, .Lpd_putz
    mov w9, #'.'
    strb w9, [x10], #1
    // First 3 digits: ns / 1,000,000
    movz w9, #0x4240
    movk w9, #0x000F, lsl #16
    udiv w11, w23, w9
    msub w23, w11, w9, w23          // rem = ns % 1,000,000
    mov w12, #100
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    strb w13, [x10], #1
    mov w12, #10
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    add w11, w11, #'0'
    strb w13, [x10], #1
    strb w11, [x10], #1
    cbz w23, .Lpd_putz
    // Second 3 digits: rem / 1,000
    mov w9, #1000
    udiv w11, w23, w9
    msub w23, w11, w9, w23          // rem2 = ns % 1,000
    mov w12, #100
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    strb w13, [x10], #1
    mov w12, #10
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    add w11, w11, #'0'
    strb w13, [x10], #1
    strb w11, [x10], #1
    cbz w23, .Lpd_putz
    // Third 3 digits: rem2
    mov w11, w23
    mov w12, #100
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    strb w13, [x10], #1
    mov w12, #10
    udiv w13, w11, w12
    msub w11, w13, w12, w11
    add w13, w13, #'0'
    add w11, w11, #'0'
    strb w13, [x10], #1
    strb w11, [x10], #1
.Lpd_putz:
    mov w9, #'Z'
    strb w9, [x10], #1
    sub x11, x10, x0
    stp x0, x11, [x22]
    mov x0, #0
    b .Lpd_ret

.Lpd_print:                         // behind the answer, and then taken off
    ADDR x24, SYM(g_ctx)
    ldr x23, [x24, #CTX_OUT_LEN]
    mov x0, x21
    bl SYM(out_date)
    ldr x20, [x24, #CTX_OUT_LEN]
    str x23, [x24, #CTX_OUT_LEN]
    sub x20, x20, x23
    ldr x19, [x24, #CTX_OUT_PTR]
    add x19, x19, x23
    mov x0, #32                     // it has at most 30
    bl SYM(arena_alloc)
    stp x0, x20, [x22]
    ldr q0, [x19]
    ldr q1, [x19, #16]
    stp q0, q1, [x0]
    mov x0, #0
    b .Lpd_ret

.Lpd_err:
    mov x0, #NOT_MINE
.Lpd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jl_text(x0=p, x1=end) -> x0=next_p (0 on err), x1, x2 = what the JSON string there stands for. jl_key, jl_any_text: the same, and \u0000 is a letter as others
.p2align 2
jl_key:
jl_any_text:
    mov x2, #1
    b jl_plain_text
.p2align 2
jl_text:
    mov x2, #0
jl_plain_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR
    bl jl_scan
    cbz x0, 9f
    cbz x3, 9f
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #32
    bl SYM(json_unescape)
    cbnz x0, 8f
    mov x0, x19
    ldp x1, x2, [sp, #32]
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jl_pass_string(x0=p, x1=end) -> behind a string that nobody looks at, or 0. serde wants four hex digits after \u, whatever they are
//   x19 p  x20 end
.p2align 2
jl_pass_string:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19], #1
    cmp w9, #'"'
    b.ne 8f
1:  mov x0, x19
    sub x1, x20, x19
    bl SYM(k_plain)
    add x19, x19, x0
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19], #1
    cmp w9, #'"'
    b.eq 7f
    cmp w9, #'\\'
    b.ne 8f
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19], #1
    cmp w9, #'u'
    b.eq 2f
    cmp w9, #127
    b.hi 8f
    ADDR x10, byte_class
    ldrb w10, [x10, x9]
    tbz w10, #6, 8f                 // BC_SHORT_ESC
    b 1b
2:  sub x9, x20, x19
    cmp x9, #4
    b.lo 8f
    mov x0, x19
    bl jl_hex4
    tbnz x0, #63, 8f
    add x19, x19, #4
    b 1b
7:  mov x0, x19
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// const uint8_t *json_pass(const uint8_t *p, const uint8_t *end): behind a value that nobody looks at, however deep it goes, or 0
//   x19 p  x20 end  x21 what is open, one byte each  x22 how many  x23 room for so many
FN(json_pass)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(jl_open)
    mov x22, #0
    mov x23, #JL_OPEN_SIZE
1:  mov x0, x19                     // a value
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    cmp w9, #'['
    b.eq 3f
    cmp w9, #'{'
    b.eq 3f
    mov x0, x19
    mov x1, x20
    cmp w9, #'"'
    b.ne 2f
    bl jl_pass_string
    b 21f
2:  mov x2, #0
    mov x3, #0
    bl jl_skip_value
21: cbz x0, 9f
    mov x19, x0
    b 6f
3:  cmp x22, x23
    b.lo 5f
    lsl x0, x23, #1                 // more room
    bl SYM(arena_alloc)
    mov x9, #0
4:  ldr x10, [x21, x9]
    str x10, [x0, x9]
    add x9, x9, #8
    cmp x9, x23
    b.lo 4b
    mov x21, x0
    lsl x23, x23, #1
    ldrb w9, [x19]
5:  strb w9, [x21, x22]
    add x22, x22, #1
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    sub x9, x22, #1
    ldrb w9, [x21, x9]
    ldrb w10, [x19]
    add w11, w9, #2                 // ] is two behind [, and } two behind {
    cmp w10, w11
    b.eq 7f
    cmp w9, #'['
    b.eq 1b
    b 8f
6:  cbz x22, 10f                    // behind a value
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    sub x9, x22, #1
    ldrb w9, [x21, x9]
    ldrb w10, [x19]
    cmp w10, #','
    b.eq 75f
    add w11, w9, #2
    cmp w10, w11
    b.ne 9f
7:  add x19, x19, #1
    sub x22, x22, #1
    b 6b
75: add x19, x19, #1
    cmp w9, #'['
    b.eq 1b
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
8:  mov x0, x19                     // a key
    mov x1, x20
    bl jl_pass_string
    cbz x0, 9f
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 9f
    ldrb w9, [x19], #1
    cmp w9, #':'
    b.eq 1b
9:  mov x0, #0
    b 11f
10: mov x0, x19
11: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(json_pass)

// const uint8_t *json_skip(const uint8_t *p, const uint8_t *end, uint64_t open): behind a value that serde_json::Value takes, in so many open
// arrays and objects, or 0
FN(json_skip)
    mov x3, #1
    b jl_skip_value
END(json_skip)

// jl_unknown(x0=p, x1=end, x2=how many are open around it, x3=ISSUE *) -> behind the value of a key that an issue doesn't have, or 0. serde skips it
// without a look, but where `br` reads the line as JSON of any kind, such a line may be none: IB_NO_VALUE
//   x19 p  x20 end  x21 ISSUE *
.p2align 2
jl_unknown:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x3
    mov x3, #1
    bl jl_skip_value
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(json_pass)
    cbz x0, 9f
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_NO_VALUE
    str w9, [x21, #I_BITS]
    ADDR x9, SYM(jl_no_value)
    str x0, [x9]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// jl_lower_ascii(x0=p, x1=n) -> x0=out_p, x1=n: in small letters, all of Unicode
// Zero-copy if already all lowercase ASCII; else copies lowercased into arena.
// ============================================================================
jl_lower_ascii:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]

    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, #0                     // has_upper
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    cmp w10, #127
    b.hi 9f
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 15f
    mov x21, #1
15: add x9, x9, #1
    b 1b

2:  cbz x21, 3f
    mov x0, x20
    bl SYM(arena_alloc)
    mov x9, #0
25: cmp x9, x20
    b.hs 4f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 26f
    add w10, w10, #32
26: strb w10, [x0, x9]
    add x9, x9, #1
    b 25b
3:  mov x0, x19
4:  mov x1, x20
    b 10f
9:  stp x19, x20, [sp, #48]
    add x0, sp, #48
    add x1, sp, #48
    bl SYM(text_lower)
    ldp x0, x1, [sp, #48]
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// jl_bytes_eq(x0=a, x1=b, x2=n) -> x0 (1 equal, 0 not). Leaf. Small fixed strings.
// ============================================================================
jl_bytes_eq:
    cbz x2, 2f
1:  ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 3f
    subs x2, x2, #1
    b.ne 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// jl_decoded(p, n, has escapes) -> the text that a JSON string stands for, or 0 for NOT_MINE; x1 its length. No NUL: br's own validator refuses that
jl_decoded:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    cbz x2, 9f
    add x2, sp, #16
    bl SYM(json_unescape)
    cbnz x0, 8f
    ldp x0, x1, [sp, #16]
    mov x9, #0
1:  cmp x9, x1
    b.hs 9f
    ldrb w10, [x0, x9]
    add x9, x9, #1
    cbnz w10, 1b
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// ============================================================================
// jl_norm_status(x0=p, x1=n) -> x0=out_p (0 on err), x1=out_n
// Normalizes ASCII status (len <= 50) per Issues.antt `status_of`.
// ============================================================================
jl_norm_status:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]

    cmp x1, #50
    b.hi .Lns_err
    bl jl_lower_ascii
    cbz x0, .Lns_err
    mov x19, x0                     // small.p
    mov x20, x1                     // small.n

    // Check "inprogress" (10 bytes, untrimmed)
    cmp x20, #10
    b.ne .Lns_trim
    ADDR x1, s_inprogress
    mov x2, #10
    bl jl_bytes_eq
    cbz x0, .Lns_trim
    ADDR x0, s_in_progress
    mov x1, #11
    b .Lns_ret

.Lns_trim:
    // Without white space at its ends: is_closed_too
    stp x19, x20, [sp, #48]
    add x0, sp, #48
    bl SYM(text_trim)
    ldp x21, x12, [sp, #48]
    cmp x12, #4
    b.eq .Lns_c4
    cmp x12, #8
    b.eq .Lns_c8
    cmp x12, #9
    b.eq .Lns_c9
    b .Lns_keep

.Lns_c4:
    mov x0, x21
    ADDR x1, s_done
    mov x2, #4
    bl jl_bytes_eq
    cbnz x0, .Lns_closed
    b .Lns_keep

.Lns_c8:
    mov x0, x21
    ADDR x1, s_complete
    mov x2, #8
    bl jl_bytes_eq
    cbnz x0, .Lns_closed
    mov x0, x21
    ADDR x1, s_finished
    mov x2, #8
    bl jl_bytes_eq
    cbnz x0, .Lns_closed
    mov x0, x21
    ADDR x1, s_resolved
    mov x2, #8
    bl jl_bytes_eq
    cbnz x0, .Lns_closed
    b .Lns_keep

.Lns_c9:
    mov x0, x21
    ADDR x1, s_completed
    mov x2, #9
    bl jl_bytes_eq
    cbnz x0, .Lns_closed
    b .Lns_keep

.Lns_closed:
    ADDR x0, s_closed
    mov x1, #6
    b .Lns_ret
.Lns_keep:
    mov x0, x19
    mov x1, x20
    b .Lns_ret
.Lns_err:
    mov x0, #0
.Lns_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// jl_norm_dep_type(x0=p, x1=n) -> x0=out_p (0 on err), x1=out_n
// Normalizes ASCII dep type per Issues.antt `kind_shown`.
// ============================================================================
jl_norm_dep_type:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..#79] = 32-byte dashed scratch buffer

    bl jl_lower_ascii
    cbz x0, .Ldt_err
    mov x19, x0                     // lp
    mov x20, x1                     // n
    cmp x20, #18
    b.hi .Ldt_keep
    cmp x20, #6
    b.lo .Ldt_keep

    // Copy to stack replacing '_' (95) with '-' (45)
    add x21, sp, #48
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    cmp w10, #'_'
    mov w11, #'-'
    csel w10, w11, w10, eq
    strb w10, [x21, x9]
    add x9, x9, #1
    b 1b

2:  // Scan 11 known kinds in dep_kind_desc
    ADDR x22, dep_kind_desc
    mov x9, #11
3:  ldrb w10, [x22, #2]             // kind len
    cmp x10, x20
    b.ne 4f
    ldrh w11, [x22, #0]             // pool offset
    ADDR x12, dep_kind_pool
    add x1, x12, x11
    mov x0, x21
    mov x2, x20
    // save x9 across leaf jl_bytes_eq (jl_bytes_eq only clobbers x0..x4)
    bl jl_bytes_eq
    cbz x0, 4f
    ldrh w11, [x22, #0]
    ADDR x12, dep_kind_pool
    add x0, x12, x11
    mov x1, x20
    b .Ldt_ret
4:  add x22, x22, #4
    subs x9, x9, #1
    b.ne 3b

.Ldt_keep:
    mov x0, x19
    mov x1, x20
    b .Ldt_ret
.Ldt_err:
    mov x0, #0
.Ldt_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// jl_cid_insert(x0=ps, x1=id) -> x0 (0 ok, -1 dup)
// Lazy open-addressing hash set of positive u64 comment IDs.
// ============================================================================
jl_cid_insert:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    mov x19, x0                     // ps
    mov x20, x1                     // id (> 0)
    ldr x21, [x19, #PS_CID_TBL]
    ldr x22, [x19, #PS_CID_CAP]
    ldr x23, [x19, #PS_CID_CNT]

    // Grow if tbl == 0 or cnt * 2 >= cap
    cbz x21, .Lci_grow
    lsl x9, x23, #1
    cmp x9, x22
    b.lo .Lci_ins

.Lci_grow:
    lsl x24, x22, #1
    mov x9, #64
    cmp x22, #0
    csel x24, x9, x24, eq           // new_cap
    lsl x0, x24, #3
    bl SYM(arena_alloc)
    mov x9, x0                      // new_tbl
    sub x10, x24, #1                // new_mask
    cbz x21, .Lci_gdone
    // Rehash old entries
    mov x11, #0
    movz x12, #0x7C15
    movk x12, #0x7F4A, lsl #16
    movk x12, #0x79B9, lsl #32
    movk x12, #0x9E37, lsl #48      // golden ratio 64-bit
.Lci_rh:
    cmp x11, x22
    b.hs .Lci_gdone
    ldr x13, [x21, x11, lsl #3]
    cbz x13, .Lci_rhn
    mul x14, x13, x12
    lsr x14, x14, #32
    and x14, x14, x10
.Lci_rhp:
    ldr x15, [x9, x14, lsl #3]
    cbz x15, .Lci_rhs
    add x14, x14, #1
    and x14, x14, x10
    b .Lci_rhp
.Lci_rhs:
    str x13, [x9, x14, lsl #3]
.Lci_rhn:
    add x11, x11, #1
    b .Lci_rh
.Lci_gdone:
    mov x21, x9
    mov x22, x24
    str x21, [x19, #PS_CID_TBL]
    str x22, [x19, #PS_CID_CAP]

.Lci_ins:
    sub x10, x22, #1                // mask
    movz x12, #0x7C15
    movk x12, #0x7F4A, lsl #16
    movk x12, #0x79B9, lsl #32
    movk x12, #0x9E37, lsl #48
    mul x14, x20, x12
    lsr x14, x14, #32
    and x14, x14, x10
.Lci_probe:
    ldr x15, [x21, x14, lsl #3]
    cbz x15, .Lci_store
    cmp x15, x20
    b.eq .Lci_dup
    add x14, x14, #1
    and x14, x14, x10
    b .Lci_probe
.Lci_store:
    str x20, [x21, x14, lsl #3]
    add x23, x23, #1
    str x23, [x19, #PS_CID_CNT]
    mov x0, #0
    b .Lci_ret
.Lci_dup:
    mov x0, #NOT_MINE
.Lci_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jl_number_comments(x0 = PSTATE *, x1 = ISSUE *): the numbers that a new database gives the line's comments: their own one if it is above 0
// and free, else the next one behind the highest so far. C_GIVEN keeps the file's. A comment that is there twice, the same in all, is one.
// NOT_MINE if two others have one number, which br refuses.
jl_number_comments:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x25, x1
    ldr x20, [x1, #I_COMMENTS]
    ldr w21, [x1, #I_NCOMMENTS]
    mov x22, x20                    // the first one
    mov x24, x20                    // the place of the next one that stays
1:  cbz x21, 8f
    cmp x20, x24
    b.eq 15f
    ldp q0, q1, [x20]
    ldp q2, q3, [x20, #32]
    ldp q4, q5, [x20, #64]
    stp q0, q1, [x24]
    stp q2, q3, [x24, #32]
    stp q4, q5, [x24, #64]
15: ldr x23, [x24, #C_NUMBER]
    str x23, [x24, #C_GIVEN]
    cmp x23, #0
    b.le 2f
    mov x0, x19
    mov x1, x23
    bl jl_cid_insert
    cbz x0, 5f
2:  mov x0, x22                     // taken: by this line?
    mov x1, x24
    bl jl_same_comment
    cbz x0, 4f
    cmp x0, #1
    b.eq 6f
    cmp x23, #0
    b.gt 9f
4:  ldr x23, [x19, #PS_CID_LAST]
    adds x23, x23, #1
    b.vs 95f
    str x23, [x24, #C_NUMBER]
    mov x0, x19
    mov x1, x23
    bl jl_cid_insert
    cbnz x0, 9f
5:  ldr x9, [x19, #PS_CID_LAST]
    cmp x23, x9
    csel x9, x23, x9, gt
    str x9, [x19, #PS_CID_LAST]
    add x24, x24, #COMMENT_SIZE
    b 7f
6:  ldr x9, [x19, #PS_DUP_CMTS]
    add x9, x9, #1
    str x9, [x19, #PS_DUP_CMTS]
    ldr w9, [x25, #I_NCOMMENTS]
    sub w9, w9, #1
    str w9, [x25, #I_NCOMMENTS]
7:  add x20, x20, #COMMENT_SIZE
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
95: ADDR x9, SYM(jl_seq_full)
    mov x10, #1
    str x10, [x9]
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// void jl_count_twice(x0 = PSTATE *, x1 = ISSUE *): counts the comments that are there twice, the same in all. For a line that no import writes
jl_count_twice:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x1, #I_COMMENTS]
    ldr w21, [x1, #I_NCOMMENTS]
    mov x22, x20
1:  cbz x21, 3f
    ldr x9, [x22, #C_NUMBER]
    str x9, [x22, #C_GIVEN]
    mov x0, x20
    mov x1, x22
    bl jl_same_comment
    cmp x0, #1
    b.ne 2f
    ldr x9, [x19, #PS_DUP_CMTS]
    add x9, x9, #1
    str x9, [x19, #PS_DUP_CMTS]
2:  add x22, x22, #COMMENT_SIZE
    sub x21, x21, #1
    b 1b
3:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// jl_same_comment(x0 = the line's first COMMENT *, x1 = this one) -> 0 if none before it has its number, 1 if one is the same in all, 2 if not
jl_same_comment:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x19, x20
    b.hs 8f
    ldr x9, [x19, #C_GIVEN]
    ldr x10, [x20, #C_GIVEN]
    cmp x9, x10
    b.ne 2f
    mov x21, #2
    ldp x9, x10, [x19, #C_ORDER]
    ldp x11, x12, [x20, #C_ORDER]
    cmp x9, x11
    b.ne 2f
    cmp x10, x12
    b.ne 2f
    add x0, x19, #C_AUTHOR
    add x1, x20, #C_AUTHOR
    bl SYM(k_compare)
    cbnz x0, 2f
    add x0, x19, #C_TEXT
    add x1, x20, #C_TEXT
    bl SYM(k_compare)
    cbnz x0, 2f
    mov x0, #1
    b 9f
2:  add x19, x19, #COMMENT_SIZE
    b 1b
8:  mov x0, x21
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// jl_ext_insert(x0=ps, x1=p, x2=n) -> x0 (0 ok, -1 dup)
// Lazy open-addressing hash set of non-empty external_ref STRs.
// ============================================================================
jl_ext_insert:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                     // ps
    mov x20, x1                     // p
    mov x21, x2                     // n
    ldr x22, [x19, #PS_EXT_TBL]
    ldr x23, [x19, #PS_EXT_CAP]
    ldr x24, [x19, #PS_EXT_CNT]

    cbz x22, .Lei_grow
    lsl x9, x24, #1
    cmp x9, x23
    b.lo .Lei_ins

.Lei_grow:
    lsl x25, x23, #1
    mov x9, #64
    cmp x23, #0
    csel x25, x9, x25, eq           // new_cap
    lsl x0, x25, #4                 // 16 bytes per STR
    bl SYM(arena_alloc)
    mov x26, x0                     // new_tbl
    cbz x22, .Lei_gdone
    mov x19, x19                    // ps still in x19
    // Rehash old entries: loop i = 0..old_cap-1 (save i on stack? no, use temp loop)
    sub sp, sp, #32
    stp x20, x21, [sp, #0]
    stp x24, xzr, [sp, #16]
    mov x20, #0                     // i
    sub x21, x25, #1                // new_mask
.Lei_rh:
    cmp x20, x23
    b.hs .Lei_rh_end
    add x9, x22, x20, lsl #4
    ldp x0, x1, [x9]
    cbz x0, .Lei_rhn
    mov x24, x0
    // hash(x0, x1)
    bl SYM(k_hash)
    and x10, x0, x21
.Lei_rhp:
    add x11, x26, x10, lsl #4
    ldr x12, [x11]
    cbz x12, .Lei_rhs
    add x10, x10, #1
    and x10, x10, x21
    b .Lei_rhp
.Lei_rhs:
    add x9, x22, x20, lsl #4
    ldp x12, x13, [x9]
    stp x12, x13, [x11]
.Lei_rhn:
    add x20, x20, #1
    b .Lei_rh
.Lei_rh_end:
    ldp x20, x21, [sp, #0]
    ldp x24, xzr, [sp, #16]
    add sp, sp, #32
.Lei_gdone:
    mov x22, x26
    mov x23, x25
    str x22, [x19, #PS_EXT_TBL]
    str x23, [x19, #PS_EXT_CAP]

.Lei_ins:
    mov x0, x20
    mov x1, x21
    bl SYM(k_hash)
    sub x25, x23, #1                // mask
    and x26, x0, x25                // slot
.Lei_probe:
    add x9, x22, x26, lsl #4
    ldp x0, x10, [x9]
    cbz x0, .Lei_store
    cmp x10, x21
    b.ne .Lei_next
    mov x1, x20
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, .Lei_dup
.Lei_next:
    add x26, x26, #1
    and x26, x26, x25
    b .Lei_probe
.Lei_store:
    add x9, x22, x26, lsl #4
    stp x20, x21, [x9]
    add x24, x24, #1
    str x24, [x19, #PS_EXT_CNT]
    mov x0, #0
    b .Lei_ret
.Lei_dup:
    mov x0, #NOT_MINE
.Lei_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// jl_parse_labels(x0=p, x1=end, x2=ISSUE* it) -> x0=next_p (0 on err)
// Parses JSON array of valid labels (1..50 of [a-zA-Z0-9-_:]), deduplicated
// and sorted in byte order, at most 64 unique labels.
// ============================================================================
jl_parse_labels:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // Allocate 1056 bytes on stack: [sp+0..15] = tmp STR, [sp+16..1039] = STR labels[64]
    sub sp, sp, #1056

    mov x19, x0                     // p
    mov x20, x1                     // end
    mov x21, x2                     // it
    mov x22, #0                     // count

    cmp x19, x20
    b.hs .Lpl_err
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne .Lpl_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lpl_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq .Lpl_empty

.Lpl_elem:
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Lpl_err
    mov x19, x0
    // Validate label: 1 <= len <= 50, all bytes BC_LABEL (bit 4)
    cbz x2, .Lpl_err
    cmp x2, #50
    b.hi .Lpl_err
    ADDR x9, byte_class
    mov x10, #0
.Lpl_chk:
    ldrb w11, [x1, x10]
    cmp w11, #127
    b.hi .Lpl_err
    ldrb w12, [x9, x11]
    tbz w12, #4, .Lpl_err           // BC_LABEL = bit 4
    add x10, x10, #1
    cmp x10, x2
    b.lo .Lpl_chk

    // Store candidate STR at [sp, #0]
    stp x1, x2, [sp, #0]
    // Insertion sort + dedup into labels[0..count-1] at [sp, #16]
    mov x23, #0                     // idx
    add x24, sp, #16
.Lpl_find:
    cmp x23, x22
    b.hs .Lpl_insert
    mov x0, sp                      // &candidate
    add x1, x24, x23, lsl #4        // &labels[idx]
    bl SYM(k_compare)
    cbz x0, .Lpl_after_elem         // duplicate -> ignore
    tbnz x0, #63, .Lpl_insert       // candidate < labels[idx] -> insert here
    add x23, x23, #1
    b .Lpl_find

.Lpl_insert:
    cmp x22, #64
    b.hs .Lpl_err                   // > 64 unique labels!
    // Shift labels[idx..count-1] right by 1
    mov x25, x22
.Lpl_shift:
    cmp x25, x23
    b.ls .Lpl_place
    sub x9, x25, #1
    add x10, x24, x9, lsl #4
    ldp x11, x12, [x10]
    add x10, x24, x25, lsl #4
    stp x11, x12, [x10]
    mov x25, x9
    b .Lpl_shift
.Lpl_place:
    ldp x11, x12, [sp, #0]
    add x10, x24, x23, lsl #4
    stp x11, x12, [x10]
    add x22, x22, #1

.Lpl_after_elem:
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lpl_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lpl_next
    cmp w9, #']'
    b.ne .Lpl_err
    add x19, x19, #1
    // Copy count * 16 bytes to arena
    cbz x22, .Lpl_done
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    str x0, [x21, #I_LABELS]
    str w22, [x21, #I_NLABELS]
    add x24, sp, #16
    mov x9, #0
.Lpl_cp:
    add x16, x24, x9
    ldp x10, x11, [x16]
    add x16, x0, x9
    stp x10, x11, [x16]
    add x9, x9, #16
    cmp x9, x22, lsl #4
    b.lo .Lpl_cp
    b .Lpl_done

.Lpl_next:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lpl_elem

.Lpl_empty:
    add x19, x19, #1
.Lpl_done:
    mov x0, x19
    b .Lpl_ret
.Lpl_err:
    mov x0, #0
.Lpl_ret:
    add sp, sp, #1056
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// jl_parse_deps(x0=p, x1=end, x2=ISSUE* it) -> x0=next_p (0 on err)
// Parses JSON array of DEP objects into growable arena array.
// ============================================================================
jl_parse_deps:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] = scratch DATE (16 bytes)

    mov x19, x0                     // p
    mov x20, x1                     // end
    mov x21, x2                     // it
    mov x22, #0                     // deps ptr
    mov x23, #0                     // cap
    mov x24, #0                     // count

    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne .Ldp_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq .Ldp_empty

.Ldp_elem:
    // Ensure capacity in deps array
    cmp x24, x23
    b.lo .Ldp_have_cap
    lsl x25, x23, #1
    mov x9, #8
    cmp x23, #0
    csel x25, x9, x25, eq           // new_cap
    lsl x0, x25, #7                 // * DEP_SIZE (128)
    bl SYM(arena_alloc)
    cbz x24, .Ldp_set_arr
    // Copy old count * 128 bytes
    mov x9, #0
    lsl x10, x24, #7
.Ldp_cp:
    add x16, x22, x9
    ldp q0, q1, [x16]
    add x16, x0, x9
    stp q0, q1, [x16]
    add x9, x9, #32
    cmp x9, x10
    b.lo .Ldp_cp
.Ldp_set_arr:
    mov x22, x0
    mov x23, x25
.Ldp_have_cap:
    add x25, x22, x24, lsl #7       // DEP *dep = &deps[count]
    mov x26, #0                     // dep_seen bitmask (7 bits)

    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne .Ldp_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq .Ldp_err                   // missing required fields

.Ldp_kv:
    mov x0, x19
    mov x1, x20
    bl jl_key
    cbz x0, .Ldp_err
    mov x27, x1                     // key.p
    mov x28, x2                     // key.n
    mov x1, x20
    bl jl_skip_ws
    cmp x0, x20
    b.hs .Ldp_err
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Ldp_err
    add x0, x0, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0                     // value start
    cmp x19, x20
    b.hs .Ldp_err

    // Match 7 known dependency keys by length
    cmp x28, #4
    b.eq .Ldp_k4
    cmp x28, #8
    b.eq .Ldp_k8
    cmp x28, #9
    b.eq .Ldp_k9
    cmp x28, #10
    b.eq .Ldp_k10
    cmp x28, #13
    b.eq .Ldp_k13
    b .Ldp_kunk

.Ldp_k4:
    mov x0, x27
    ADDR x1, s_type
    mov x2, #4
    bl jl_bytes_eq
    cbz x0, .Ldp_kunk
    tbnz x26, #2, .Ldp_err
    orr x26, x26, #(1 << 2)
    mov x0, x19
    mov x1, x20
    bl jl_any_text
    cbz x0, .Ldp_err
    mov x19, x0
    mov x0, x1
    mov x1, x2
    bl jl_norm_dep_type
    cbz x0, .Ldp_err
    stp x0, x1, [x25, #D_TYPE]
    b .Ldp_kv_next

.Ldp_k8:
    mov x0, x27
    ADDR x1, s_issue_id
    mov x2, #8
    bl jl_bytes_eq
    cbnz x0, .Ldp_f_iid
    mov x0, x27
    ADDR x1, s_metadata
    mov x2, #8
    bl jl_bytes_eq
    cbz x0, .Ldp_kunk
    // metadata (bit 5, nullable, unescape if backslash)
    tbnz x26, #5, .Ldp_err
    orr x26, x26, #(1 << 5)
    mov x27, #D_METADATA
    b .Ldp_opt_str

.Ldp_f_iid:
    tbnz x26, #0, .Ldp_err
    orr x26, x26, #(1 << 0)
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Ldp_err
    mov x19, x0
    stp x1, x2, [x25, #D_ISSUE_ID]
    b .Ldp_kv_next

.Ldp_k9:
    mov x0, x27
    ADDR x1, s_thread_id
    mov x2, #9
    bl jl_bytes_eq
    cbz x0, .Ldp_kunk
    tbnz x26, #6, .Ldp_err
    orr x26, x26, #(1 << 6)
    mov x27, #D_THREAD
    b .Ldp_opt_str

.Ldp_k10:
    mov x0, x27
    ADDR x1, s_created_at
    mov x2, #10
    bl jl_bytes_eq
    cbnz x0, .Ldp_f_cat
    mov x0, x27
    ADDR x1, s_created_by
    mov x2, #10
    bl jl_bytes_eq
    cbz x0, .Ldp_kunk
    tbnz x26, #4, .Ldp_err
    orr x26, x26, #(1 << 4)
    mov x27, #D_CREATED_BY
    b .Ldp_opt_str

.Ldp_f_cat:
    tbnz x26, #3, .Ldp_err
    orr x26, x26, #(1 << 3)
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Ldp_err
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #96                 // DATE scratch
    add x3, x25, #D_CREATED_AT
    bl jl_parse_date
    cbnz x0, .Ldp_err
    ldr x9, [sp, #96]               // sec
    ldr w10, [sp, #104]             // ns
    str x9, [x25, #D_CREATED_SEC]
    str w10, [x25, #D_CREATED_NS]
    b .Ldp_kv_next

.Ldp_k13:
    mov x0, x27
    ADDR x1, s_depends_on_id
    mov x2, #13
    bl jl_bytes_eq
    cbz x0, .Ldp_kunk
    tbnz x26, #1, .Ldp_err
    orr x26, x26, #(1 << 1)
    mov x0, x19
    mov x1, x20
    bl jl_any_text
    cbz x0, .Ldp_err
    mov x19, x0
    // Another project's is fine, but external: in other letters isn't: `br` asks with LIKE in some places and exactly in others
    cmp x2, #9
    b.lo .Ldp_t_ok
    ADDR x10, s_external_colon
    mov x11, #0
    mov w13, #0                     // the difference in any letter
.Ldp_ext_c:
    ldrb w9, [x1, x11]
    ldrb w12, [x10, x11]
    eor w14, w9, w12
    orr w13, w13, w14
    and w14, w14, #0xffffffdf
    cmp w14, #0
    b.ne .Ldp_t_ok
    add x11, x11, #1
    cmp x11, #9
    b.lo .Ldp_ext_c
    cbnz w13, .Ldp_err
.Ldp_t_ok:
    stp x1, x2, [x25, #D_TARGET]
    b .Ldp_kv_next

.Ldp_opt_str:
    // Nullable string stored at [x25, x27]; unescape if had_escape
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Ldp_os_s
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Ldp_err
    mov x19, x0
    b .Ldp_kv_next
.Ldp_os_s:
    mov x0, x19
    mov x1, x20
    bl jl_scan_any
    cbz x0, .Ldp_err
    mov x19, x0
    add x9, x25, x27
    cbz x3, .Ldp_os_raw
    mov x0, x1
    mov x1, x2
    mov x2, x9
    bl SYM(json_unescape)
    cbnz x0, .Ldp_err
    b .Ldp_kv_next
.Ldp_os_raw:
    stp x1, x2, [x9]
    b .Ldp_kv_next

.Ldp_kunk:
    mov x0, x19
    mov x1, x20
    mov x2, #3
    mov x3, x21
    bl jl_unknown
    cbz x0, .Ldp_err
    mov x19, x0

.Ldp_kv_next:
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Ldp_kv_more
    cmp w9, #'}'
    b.ne .Ldp_err
    add x19, x19, #1
    // Verify required dep fields: bits 0..3 (0x0F)
    and x9, x26, #0x0F
    cmp x9, #0x0F
    b.ne .Ldp_err
    add x24, x24, #1

    // Next array element or ']'
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Ldp_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Ldp_arr_more
    cmp w9, #']'
    b.ne .Ldp_err
    add x19, x19, #1
    str x22, [x21, #I_DEPS]
    str w24, [x21, #I_NDEPS]
    mov x0, x19
    b .Ldp_ret

.Ldp_kv_more:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Ldp_kv

.Ldp_arr_more:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Ldp_elem

.Ldp_empty:
    add x0, x19, #1
    b .Ldp_ret
.Ldp_err:
    mov x0, #0
.Ldp_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ============================================================================
// jl_parse_comments(x0=p, x1=end, x2=ISSUE* it, x3=PSTATE* ps) -> x0=next_p (0 on err)
// Parses JSON array of COMMENT objects into growable arena array.
// ============================================================================
jl_parse_comments:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..103] = PSTATE *ps, [sp, #104..111] = ISSUE *it, [sp, #112..127] = DATE scratch

    mov x19, x0                     // p
    mov x20, x1                     // end
    str x2, [sp, #104]              // it
    str x3, [sp, #96]               // ps
    mov x21, #0                     // comments ptr
    mov x22, #0                     // cap
    mov x23, #0                     // count

    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne .Lcm_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq .Lcm_empty

.Lcm_elem:
    cmp x23, x22
    b.lo .Lcm_have_cap
    lsl x24, x22, #1
    mov x9, #8
    cmp x22, #0
    csel x24, x9, x24, eq           // new_cap
    mov x9, #COMMENT_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    cbz x23, .Lcm_set_arr
    mov x9, #COMMENT_SIZE           // the ones so far, 8 bytes at a time
    mul x10, x23, x9
    mov x9, #0
.Lcm_cp:
    ldr x11, [x21, x9]
    str x11, [x0, x9]
    add x9, x9, #8
    cmp x9, x10
    b.lo .Lcm_cp
.Lcm_set_arr:
    mov x21, x0
    mov x22, x24
.Lcm_have_cap:
    mov x9, #COMMENT_SIZE
    madd x24, x23, x9, x21
    mov x25, #0                     // cmt_seen bitmask (5 bits)

    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne .Lcm_err
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq .Lcm_err

.Lcm_kv:
    mov x0, x19
    mov x1, x20
    bl jl_key
    cbz x0, .Lcm_err
    mov x26, x1                     // key.p
    mov x27, x2                     // key.n
    mov x1, x20
    bl jl_skip_ws
    cmp x0, x20
    b.hs .Lcm_err
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Lcm_err
    add x0, x0, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcm_err

    // Match 5 known comment keys by length: 2(id), 4(text), 6(author), 8(issue_id), 10(created_at)
    cmp x27, #2
    b.eq .Lcm_k2
    cmp x27, #4
    b.eq .Lcm_k4
    cmp x27, #6
    b.eq .Lcm_k6
    cmp x27, #8
    b.eq .Lcm_k8
    cmp x27, #10
    b.eq .Lcm_k10
    b .Lcm_kunk

.Lcm_k2:
    ldrb w9, [x26]
    cmp w9, #'i'
    b.ne .Lcm_kunk
    ldrb w9, [x26, #1]
    cmp w9, #'d'
    b.ne .Lcm_kunk
    tbnz x25, #0, .Lcm_err
    orr x25, x25, #(1 << 0)
    mov x0, x19
    mov x1, x20
    mov x3, #1
    lsl x3, x3, #63
    mov x2, x3
    sub x3, x3, #1                  // all of i64
    bl jl_parse_i64
    cbz x0, .Lcm_err
    mov x19, x0
    str x1, [x24, #C_NUMBER]
    b .Lcm_kv_next

.Lcm_k4:
    mov x0, x26
    ADDR x1, s_text
    mov x2, #4
    bl jl_bytes_eq
    cbz x0, .Lcm_kunk
    tbnz x25, #3, .Lcm_err
    orr x25, x25, #(1 << 3)
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lcm_err
    mov x19, x0
    add x28, x24, #C_TEXT
    cbz x3, .Lcm_txt_raw
    mov x0, x1
    mov x1, x2
    mov x2, x28
    bl SYM(json_unescape)
    cbnz x0, .Lcm_err
    b .Lcm_txt_chk
.Lcm_txt_raw:
    stp x1, x2, [x28]
.Lcm_txt_chk:
    ldp x0, x1, [x28]
    bl jl_is_blank_utf8
    cbnz x0, .Lcm_err
    b .Lcm_kv_next

.Lcm_k6:
    mov x0, x26
    ADDR x1, s_author
    mov x2, #6
    bl jl_bytes_eq
    cbz x0, .Lcm_kunk
    tbnz x25, #2, .Lcm_err
    orr x25, x25, #(1 << 2)
    mov x0, x19
    mov x1, x20
    bl jl_scan_any
    cbz x0, .Lcm_err
    mov x19, x0
    add x28, x24, #C_AUTHOR
    cbz x3, .Lcm_aut_raw
    mov x0, x1
    mov x1, x2
    mov x2, x28
    bl SYM(json_unescape)
    cbnz x0, .Lcm_err
    b .Lcm_aut_chk
.Lcm_aut_raw:
    stp x1, x2, [x28]
.Lcm_aut_chk:
    ldp x0, x1, [x28]
    cmp x1, #200                    // S2.13: author <= 200 BYTES
    b.hi .Lcm_err
    bl jl_is_blank_utf8
    cbnz x0, .Lcm_err
    b .Lcm_kv_next

.Lcm_k8:
    mov x0, x26
    ADDR x1, s_issue_id
    mov x2, #8
    bl jl_bytes_eq
    cbz x0, .Lcm_kunk
    tbnz x25, #1, .Lcm_err
    orr x25, x25, #(1 << 1)
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Lcm_err
    mov x19, x0
    stp x1, x2, [x24, #C_ISSUE_ID]
    b .Lcm_kv_next

.Lcm_k10:
    mov x0, x26
    ADDR x1, s_created_at
    mov x2, #10
    bl jl_bytes_eq
    cbz x0, .Lcm_kunk
    tbnz x25, #4, .Lcm_err
    orr x25, x25, #(1 << 4)
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Lcm_err
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #112                // DATE scratch
    add x3, x24, #C_CREATED_AT
    bl jl_parse_date
    cbnz x0, .Lcm_err
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x24, #C_ORDER]
    b .Lcm_kv_next

.Lcm_kunk:
    mov x0, x19
    mov x1, x20
    mov x2, #3
    ldr x3, [sp, #104]
    bl jl_unknown
    cbz x0, .Lcm_err
    mov x19, x0

.Lcm_kv_next:
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lcm_kv_more
    cmp w9, #'}'
    b.ne .Lcm_err
    add x19, x19, #1
    cmp x25, #0x1F                  // all 5 required keys
    b.ne .Lcm_err

    add x23, x23, #1

    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lcm_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lcm_arr_more
    cmp w9, #']'
    b.ne .Lcm_err
    add x19, x19, #1
    ldr x9, [sp, #104]              // it
    str x21, [x9, #I_COMMENTS]
    str w23, [x9, #I_NCOMMENTS]
    mov x0, x19
    b .Lcm_ret

.Lcm_kv_more:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lcm_kv

.Lcm_arr_more:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lcm_elem

.Lcm_empty:
    add x0, x19, #1
    b .Lcm_ret
.Lcm_err:
    mov x0, #0
.Lcm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// jl_bypass(x0 = ISSUE *) -> its I_BYPASS, made now if there is none: DB_VAL[8], all NULL but bypassed_policy = 0
.p2align 2
jl_bypass:
    ldr x9, [x0, #I_BYPASS]
    cbz x9, 1f
    mov x0, x9
    ret
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #(8 * DV_SIZE)
    bl SYM(arena_alloc)
    mov x9, #DB_VAL_INT
    str x9, [x0, #(4 * DV_SIZE + DV_TYPE)]
    str x0, [x19, #I_BYPASS]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// jl_bypass_reason(x0 = ISSUE *, x1 = p, x2 = n, x3 = 1 if it has escapes) -> 0 or NOT_MINE
.p2align 2
jl_bypass_reason:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR
    mov x19, x1
    mov x20, x2
    mov x21, x3
    bl jl_bypass
    mov x22, x0
    cbz x21, 1f
    mov x0, x19
    mov x1, x20
    add x2, sp, #48
    bl SYM(json_unescape)
    cbnz x0, 2f
    ldp x19, x20, [sp, #48]
1:  mov x9, #DB_VAL_TEXT
    str x9, [x22, #(5 * DV_SIZE + DV_TYPE)]
    stp x19, x20, [x22, #(5 * DV_SIZE + DV_PTR)]
    mov x0, #0
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// jl_gates(x0 = p, x1 = end, x2 = ISSUE *) -> behind the array, or 0. policy_gates_fired as br stores it: serde's text of the list
.p2align 2
jl_gates:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR
    mov x19, x0
    mov x20, x1
    mov x0, x2
    bl jl_bypass
    mov x21, x0
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]    // it's written behind the output, copied, and taken back
    ldrb w9, [x19]
    cmp w9, #'['
    b.ne 8f
    ADDR x0, jl_marks
    mov x1, #1
    bl SYM(out_bytes)
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq 5f
1:  mov x0, x19
    mov x1, x20
    bl jl_any_text
    cbz x0, 8f
    mov x19, x0
    mov x0, x1
    mov x1, x2
    bl SYM(out_quoted)
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq 5f
    cmp w9, #','
    b.ne 8f
    ADDR x0, jl_marks
    add x0, x0, #1
    mov x1, #1
    bl SYM(out_bytes)
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.lo 1b
    b 8f
5:  ADDR x0, jl_marks
    add x0, x0, #2
    mov x1, #1
    bl SYM(out_bytes)
    ldr x24, [x22, #CTX_OUT_LEN]
    str x23, [x22, #CTX_OUT_LEN]
    sub x24, x24, x23
    mov x0, x24
    bl SYM(arena_alloc)
    mov x9, #DB_VAL_TEXT
    str x9, [x21, #(6 * DV_SIZE + DV_TYPE)]
    stp x0, x24, [x21, #(6 * DV_SIZE + DV_PTR)]
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
6:  ldrb w9, [x1], #1
    strb w9, [x0], #1
    subs x24, x24, #1
    b.ne 6b
    add x0, x19, #1
    b 9f
8:  str x23, [x22, #CTX_OUT_LEN]
    mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

RODATA
jl_marks: .ascii "[,]"
TEXT

// ============================================================================
// jl_parse_issue(x0=p, x1=end, x2=ISSUE* it, x3=PSTATE* ps) -> x0 (0 ok, -1 err)
// Parses one JSONL issue object, validates all S2/S3 rules, populates *it.
// ============================================================================
jl_parse_issue:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack locals:
    //   [sp, #96]  = PSTATE *ps
    //   [sp, #104] = raw_upd_sec (i64)
    //   [sp, #112] = raw_upd_ns (u32), has_closed (u32 at #116)
    //   [sp, #120] = closed_sec (i64)
    //   [sp, #128] = closed_ns (u32)
    //   [sp, #136] = DATE scratch (16 bytes: #136..#151)
    //   [sp, #152] = STR scratch (16 bytes: #152..#167)

    mov x19, x0                     // p
    mov x20, x1                     // end
    mov x21, x2                     // ISSUE *it
    str x3, [sp, #96]               // ps
    stp xzr, xzr, [sp, #104]
    stp xzr, xzr, [sp, #120]

    // Initialize defaults on *it
    mov w9, #2
    str w9, [x21, #I_PRIORITY]
    mov x9, #(1 << 63)              // INT64_MIN
    str x9, [x21, #I_DEFER_SEC]
    ADDR x9, s_open
    mov x10, #4
    stp x9, x10, [x21, #I_STATUS]
    ADDR x9, s_task
    stp x9, x10, [x21, #I_TYPE]

    cmp x19, x20
    b.hs .Lpi_fail
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne .Lpi_fail
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lpi_fail
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq .Lpi_fail                  // empty object misses required fields

    mov x22, #0                     // seen_mask (44 bits)

.Lpi_kv:
    mov x0, x19
    mov x1, x20
    bl jl_key
    cbz x0, .Lpi_fail
    mov x23, x1                     // key.p
    mov x24, x2                     // key.n
    mov x1, x20
    bl jl_skip_ws
    cmp x0, x20
    b.hs .Lpi_fail
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Lpi_fail
    add x0, x0, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0                     // value start
    cmp x19, x20
    b.hs .Lpi_fail

    // O(1) perfect hash lookup of key (2 <= len <= 19)
    cmp x24, #2
    b.lo .Lpi_unknown
    cmp x24, #19
    b.hi .Lpi_unknown
    ldrb w9, [x23]                  // k[0]
    sub x10, x24, #2
    ldrb w11, [x23, x10]            // k[len-2]
    add x10, x10, #1
    ldrb w12, [x23, x10]            // k[len-1]
    orr w9, w9, w11, lsl #8
    orr w9, w9, w12, lsl #16
    orr w9, w9, w24, lsl #24
    movz w10, #0x96B7
    movk w10, #0x1F63, lsl #16      // 0x1f6396b7
    mul w9, w9, w10
    lsr w9, w9, #25                 // h in 0..127
    ADDR x10, issue_key_hash
    ldrb w25, [x10, x9]             // fid (0..43 or 255)
    cmp w25, #255
    b.eq .Lpi_unknown

    // Verify key length & exact bytes against issue_key_desc[fid]
    ADDR x26, issue_key_desc
    add x26, x26, x25, lsl #3       // desc ptr (8 bytes per entry)
    ldrb w9, [x26, #2]              // name_len
    cmp w9, w24
    b.ne .Lpi_unknown
    ldrh w10, [x26, #0]             // pool_off
    ADDR x11, issue_key_pool
    add x1, x11, x10
    mov x0, x23
    mov x2, x24
    bl jl_bytes_eq
    cbz x0, .Lpi_unknown

    // Known field fid in x25: reject duplicates!
    mov x9, #1
    lsl x9, x9, x25
    tst x22, x9
    b.ne .Lpi_fail
    orr x22, x22, x9

    // Load kind (x27), field_off (x28), extra (w23)
    ldrb w27, [x26, #3]             // kind
    ldrh w28, [x26, #4]             // field_off
    ldrb w23, [x26, #6]             // extra

    // Dispatch on kind (0..19) via compact compare ladder / table
    cmp x27, #FK_TEXT
    b.eq .Lfk_text
    cmp x27, #FK_DATE_REQ
    b.eq .Lfk_date_req
    cmp x27, #FK_DATE_OPT
    b.eq .Lfk_date_opt
    cmp x27, #FK_SHORT
    b.eq .Lfk_short
    cmp x27, #FK_ID
    b.eq .Lfk_id
    cmp x27, #FK_TITLE
    b.eq .Lfk_title
    cmp x27, #FK_STATUS
    b.eq .Lfk_status
    cmp x27, #FK_TYPE
    b.eq .Lfk_type
    cmp x27, #FK_PRIORITY
    b.eq .Lfk_priority
    cmp x27, #FK_I32_OPT
    b.eq .Lfk_i32_opt
    cmp x27, #FK_FULL_TEXT
    b.eq .Lfk_full_text
    cmp x27, #FK_LABELS
    b.eq .Lfk_labels
    cmp x27, #FK_DEPS
    b.eq .Lfk_deps
    cmp x27, #FK_COMMENTS
    b.eq .Lfk_comments
    cmp x27, #FK_FLAG
    b.eq .Lfk_flag
    cmp x27, #FK_MINUTES
    b.eq .Lfk_minutes
    cmp x27, #FK_EXT_REF
    b.eq .Lfk_ext_ref
    cmp x27, #FK_EPHEMERAL
    b.eq .Lfk_ephemeral
    cmp x27, #FK_BYPASS_FLAG
    b.eq .Lfk_bypass_flag
    // FK_GATES (19)
    b .Lfk_gates

// ---- Field handlers ----

.Lfk_id:
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x24, x1
    mov x25, x2
    mov x0, x1
    mov x1, x2
    bl jl_is_id
    cbz x0, .Lpi_fail
    stp x24, x25, [x21, #I_ID]
    cmp x0, #2
    b.ne .Lpi_kv_next
    mov x0, x19
    b .Lfk_wisp
    b .Lpi_kv_next

.Lfk_title:
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lpi_fail
    mov x19, x0
    add x24, x21, #I_TITLE
    cbz x3, .Lfk_t_raw
    mov x0, x1
    mov x1, x2
    mov x2, x24
    bl SYM(json_unescape)
    cbnz x0, .Lpi_fail
    b .Lfk_t_chk
.Lfk_t_raw:
    stp x1, x2, [x24]
.Lfk_t_chk:
    ldp x0, x1, [x24]
    cbz x1, .Lpi_fail
    mov x2, #500
    bl jl_check_chars
    cbz x0, .Lpi_fail
    ldp x0, x1, [x24]
    bl jl_is_blank_utf8
    cbnz x0, .Lpi_fail
    b .Lpi_kv_next

.Lfk_text:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_tx_s
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_tx_s:
    mov x0, x19
    mov x1, x20
    cmp x28, #I_CLOSE_REASON        // br's validator looks for NUL in the ones before it
    cset x2, hs
    bl jl_scan
    cbz x0, .Lpi_fail
    mov x19, x0
    mov w16, #0xFFFF                // bypass_reason
    cmp w28, w16
    b.eq .Lfk_bypass_reason
    add x9, x21, x28
    stp x1, x2, [x9]
    cbz x3, .Lpi_kv_next
    ldr x10, [x21, #I_RAW]
    mov x11, #1
    lsl x11, x11, x23               // bit = extra = field_off / 16
    orr x10, x10, x11
    str x10, [x21, #I_RAW]
    b .Lpi_kv_next

.Lfk_short:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_sh_s
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_sh_s:
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lpi_fail
    mov x19, x0
    add x24, x21, x28
    cbz x3, .Lfk_sh_raw
    mov x0, x1
    mov x1, x2
    mov x2, x24
    bl SYM(json_unescape)
    cbnz x0, .Lpi_fail
    b .Lfk_sh_chk
.Lfk_sh_raw:
    stp x1, x2, [x24]
.Lfk_sh_chk:
    ldp x0, x1, [x24]
    mov x2, #200
    bl jl_check_chars
    cbz x0, .Lpi_fail
    b .Lpi_kv_next

.Lfk_full_text:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_ft_s
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_ft_s:
    mov x0, x19
    mov x1, x20
    bl jl_scan_any
    cbz x0, .Lpi_fail
    mov x19, x0
    cbz x2, .Lfk_ft_empty
    add x9, x21, x28
    stp x1, x2, [x9]
    cbz x3, .Lpi_kv_next
    ldr x10, [x21, #I_RAW]
    mov x11, #1
    lsl x11, x11, x23
    orr x10, x10, x11
    str x10, [x21, #I_RAW]
    b .Lpi_kv_next
.Lfk_ft_empty:                      // source_repo and agent_context can't be "" but in a wisp, and what it is comes out at the end
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #JL_EMPTY_TEXT
    str w9, [x21, #I_BITS]
    b .Lpi_kv_next

.Lfk_status:
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x0, x1
    mov x1, x2
    mov x2, x3
    bl jl_decoded
    cbz x0, .Lpi_fail
    bl jl_norm_status
    cbz x0, .Lpi_fail
    stp x0, x1, [x21, #I_STATUS]
    b .Lpi_kv_next

.Lfk_type:
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x0, x1
    mov x1, x2
    mov x2, x3
    bl jl_decoded
    cbz x0, .Lpi_fail
    cmp x1, #50
    b.hi .Lpi_fail
    bl jl_lower_ascii
    cbz x0, .Lpi_fail
    stp x0, x1, [x21, #I_TYPE]
    b .Lpi_kv_next

.Lfk_ext_ref:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_er_s
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_er_s:
    mov x0, x19
    mov x1, x20
    bl jl_scan_string
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x0, x1
    mov x1, x2
    mov x2, x3
    bl jl_decoded
    cbz x0, .Lpi_fail
    mov x2, x1
    mov x1, x0
    // White space at its ends doesn't count, and inside there is none
    ADDR x9, byte_class
    mov x10, #0
.Lfk_er_asc:
    cmp x10, x2
    b.hs .Lfk_er_tr
    ldrb w11, [x1, x10]
    cmp w11, #127
    b.hi .Lfk_er_wide
    add x10, x10, #1
    b .Lfk_er_asc
.Lfk_er_wide:
    add x23, x21, #I_EXTERNAL_REF
    stp x1, x2, [x23]
    mov x0, x23
    bl SYM(text_trim)
    ldp x24, x9, [x23]
    cbnz x9, 1f
    stp xzr, xzr, [x23]             // blank -> treated as absent ({0, 0})
    b .Lpi_kv_next
1:  cmp x9, #200
    b.hi .Lpi_fail
    add x23, x24, x9
.Lfk_er_wn:
    cmp x24, x23
    b.hs .Lpi_kv_next
    mov x0, x24
    mov x1, x23
    bl SYM(white)
    cbnz x0, .Lpi_fail
    add x24, x24, #1
    b .Lfk_er_wn
.Lfk_er_tr:
    add x10, x1, x2                 // end
.Lfk_er_tl:
    cmp x1, x10
    b.hs .Lpi_kv_next               // blank -> treated as absent ({0, 0})
    ldrb w11, [x1]
    ldrb w12, [x9, x11]
    tbz w12, #1, .Lfk_er_tr2
    add x1, x1, #1
    b .Lfk_er_tl
.Lfk_er_tr2:
    sub x13, x10, #1
    ldrb w11, [x13]
    ldrb w12, [x9, x11]
    tbz w12, #1, .Lfk_er_chk
    mov x10, x13
    b .Lfk_er_tr2
.Lfk_er_chk:
    sub x2, x10, x1
    cmp x2, #200
    b.hi .Lpi_fail
    // Reject any internal whitespace
    mov x13, #0
.Lfk_er_nw:
    ldrb w11, [x1, x13]
    ldrb w12, [x9, x11]
    tbnz w12, #1, .Lpi_fail
    add x13, x13, #1
    cmp x13, x2
    b.lo .Lfk_er_nw
    stp x1, x2, [x21, #I_EXTERNAL_REF]
    b .Lpi_kv_next

.Lfk_date_opt:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_date_req
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next

.Lfk_date_req:
    mov x0, x19
    mov x1, x20
    bl jl_text
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #136                // DATE scratch
    add x3, x21, x28                // STR *dst
    bl jl_parse_date
    cbnz x0, .Lpi_fail
    // Save parsed sec/ns where needed
    ldr x9, [sp, #136]              // sec
    ldr w10, [sp, #144]             // ns
    cmp x27, #FK_DATE_REQ
    b.ne .Lfk_dopt_post
    cbnz w23, .Lfk_d_upd
    // created_at
    str x9, [x21, #I_CREATED_SEC]
    str w10, [x21, #I_CREATED_NS]
    b .Lpi_kv_next
.Lfk_d_upd:
    // updated_at (save raw on stack for S2.6.4/S2.6.5)
    str x9, [sp, #104]
    str w10, [sp, #112]
    b .Lpi_kv_next
.Lfk_dopt_post:
    cmp w23, #1
    b.eq .Lfk_d_cls
    cmp w23, #2
    b.ne .Lpi_kv_next
    // defer_until
    LATER_THAN_ALL w10, x9, x11
    str x9, [x21, #I_DEFER_SEC]
    b .Lpi_kv_next
.Lfk_d_cls:
    // closed_at
    str x9, [sp, #120]
    str w10, [sp, #128]
    mov w11, #1
    str w11, [sp, #116]             // has_closed = 1
    b .Lpi_kv_next

.Lfk_priority:
    mov x0, x19
    mov x1, x20
    mov x2, #0
    mov x3, #4
    bl jl_parse_i64
    cbz x0, .Lpi_fail
    mov x19, x0
    str w1, [x21, #I_PRIORITY]
    b .Lpi_kv_next

.Lfk_minutes:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_min_n
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_min_n:
    mov x0, x19
    mov x1, x20
    mov x2, #0
    movz x3, #0x0688
    movk x3, #0x0008, lsl #16       // 525960
    bl jl_parse_i64
    cbz x0, .Lpi_fail
    mov x19, x0
    str x1, [x21, #I_MINUTES]
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_MINUTES
    str w9, [x21, #I_BITS]
    b .Lpi_kv_next

.Lfk_i32_opt:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_i32_n
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_i32_n:
    mov x0, x19
    mov x1, x20
    mov x2, #-2147483648
    mov x3, #2147483647
    bl jl_parse_i64
    cbz x0, .Lpi_fail
    mov x19, x0
    str x1, [x21, x28]
    b .Lpi_kv_next

.Lfk_ephemeral:
    mov x0, x19
    mov x1, x20
    bl jl_parse_bool
    cbz x0, .Lpi_fail
    mov x19, x0
    cbz x1, .Lpi_kv_next
.Lfk_wisp:                          // it is checked as the others are, which is more than `br` wants of it
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_WISP
    str w9, [x21, #I_BITS]
    b .Lpi_kv_next

.Lfk_flag:
    mov x0, x19
    mov x1, x20
    bl jl_parse_bool
    cbz x0, .Lpi_fail
    mov x19, x0
    cbz x1, .Lpi_kv_next
    ldr w9, [x21, #I_BITS]
    orr w9, w9, w23                 // IB_PINNED or IB_TEMPLATE
    str w9, [x21, #I_BITS]
    b .Lpi_kv_next

.Lfk_bypass_flag:
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_bf_b
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_bf_b:
    mov x0, x19
    mov x1, x20
    bl jl_parse_bool
    cbz x0, .Lpi_fail
    mov x19, x0
    mov x24, x1
    mov x0, x21
    bl jl_bypass
    str x24, [x0, #(4 * DV_SIZE + DV_INT)]
    b .Lpi_kv_next

.Lfk_bypass_reason:
    mov x0, x21                     // x1 to x3 are the scanned text's
    bl jl_bypass_reason
    cbnz x0, .Lpi_fail
    b .Lpi_kv_next

.Lfk_labels:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl jl_parse_labels
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next

.Lfk_deps:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl jl_parse_deps
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next

.Lfk_comments:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    ldr x3, [sp, #96]               // ps
    bl jl_parse_comments
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next

.Lfk_gates:
    // policy_gates_fired: null or array of strings
    ldrb w9, [x19]
    cmp w9, #'n'
    b.ne .Lfk_ga_arr
    mov x0, x19
    mov x1, x20
    bl jl_parse_null
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next
.Lfk_ga_arr:
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl jl_gates
    cbz x0, .Lpi_fail
    mov x19, x0
    b .Lpi_kv_next

.Lpi_unknown:
    mov x0, x19
    mov x1, x20
    mov x2, #1
    mov x3, x21
    bl jl_unknown
    cbz x0, .Lpi_fail
    mov x19, x0

.Lpi_kv_next:
    mov x0, x19
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lpi_fail
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lpi_kv_more
    cmp w9, #'}'
    b.ne .Lpi_fail
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    cmp x0, x20                     // trailing bytes after '}' -> invalid!
    b.ne .Lpi_fail
    b .Lpi_post

.Lpi_kv_more:
    add x0, x19, #1
    mov x1, x20
    bl jl_skip_ws
    mov x19, x0
    b .Lpi_kv

// ---- Post-parse validations (order-independent!) ----
.Lpi_post:
    // 1. Verify required fields: id(0), title(1), created_at(11), updated_at(13)
    mov w9, #ISSUE_REQ_MASK
    and x10, x22, x9
    cmp x10, x9
    b.ne .Lpi_fail

    // 2. Check IB_TERMINAL (status == "closed" or "tombstone") & S2.6.5
    ldp x23, x24, [x21, #I_STATUS]
    mov x25, #0                     // is_term
    cmp x24, #6
    b.ne .Lpi_chk_tomb
    mov x0, x23
    ADDR x1, s_closed
    mov x2, #6
    bl jl_bytes_eq
    mov x25, x0
    b .Lpi_term_res
.Lpi_chk_tomb:
    cmp x24, #9
    b.ne .Lpi_term_res
    mov x0, x23
    ADDR x1, s_tombstone
    mov x2, #9
    bl jl_bytes_eq
    mov x25, x0
.Lpi_term_res:
    ldr x23, [x21, #I_CREATED_SEC]
    ldr w24, [x21, #I_CREATED_NS]
    cbz x25, .Lpi_s264

    // Set IB_TERMINAL and verify eff_closed >= created
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x21, #I_BITS]
    ldr w9, [sp, #116]              // has_closed
    cbz w9, .Lpi_cls_use_upd
    ldr x10, [sp, #120]             // closed_sec
    ldr w11, [sp, #128]             // closed_ns
    b .Lpi_cls_cmp
.Lpi_cls_use_upd:
    ldr x10, [sp, #104]             // raw_upd_sec
    ldr w11, [sp, #112]             // raw_upd_ns
.Lpi_cls_cmp:
    cmp x10, x23
    b.lt .Lpi_fail
    b.gt .Lpi_s264
    cmp w11, w24
    b.lo .Lpi_fail

.Lpi_s264:
    // S2.6.4: if raw_updated < created, created takes its place
    ldr x10, [sp, #104]             // raw_upd_sec
    ldr w11, [sp, #112]             // raw_upd_ns
    cmp x10, x23
    b.lt .Lpi_upd_clamp
    b.gt .Lpi_upd_keep
    cmp w11, w24
    b.hs .Lpi_upd_keep
.Lpi_upd_clamp:
    str x23, [x21, #I_UPDATED_SEC]
    str w24, [x21, #I_UPDATED_NS]
    ldp x9, x12, [x21, #I_CREATED_AT]
    stp x9, x12, [x21, #I_UPDATED_AT]
    b .Lpi_post_deps
.Lpi_upd_keep:
    str x10, [x21, #I_UPDATED_SEC]
    str w11, [x21, #I_UPDATED_NS]

.Lpi_post_deps:
    ldr w9, [x21, #I_BITS]
    tst w9, #IB_WISP
    b.eq 1f
    and w9, w9, #(JL_EMPTY_TEXT - 1)
    str w9, [x21, #I_BITS]
    b .Lpi_ok                       // nobody imports it, and jl_drop_wisps takes it away
1:  tst w9, #JL_EMPTY_TEXT
    b.ne .Lpi_fail
    // 3. Validate dependencies against it->id, S3.2 best dedup, and metadata JSON
    ldr w22, [x21, #I_NDEPS]
    cbz w22, .Lpi_post_cmts
    ldr x23, [x21, #I_DEPS]
    // Pass 1: dep.issue_id == it->id && dep.target != it->id
    mov x24, #0                     // i
.Lpi_dp1:
    add x25, x23, x24, lsl #7
    ldp x0, x9, [x25, #D_ISSUE_ID]
    ldp x1, x10, [x21, #I_ID]
    cmp x9, x10
    b.ne .Lpi_odd_link
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, .Lpi_odd_link
    ldp x0, x9, [x25, #D_TARGET]
    ldp x1, x10, [x21, #I_ID]
    cmp x9, x10
    b.ne .Lpi_dp1_n
    mov x2, x9
    bl SYM(k_equal)
    cbnz x0, .Lpi_odd_link          // self-dependency!
.Lpi_dp1_n:
    add x0, x25, #D_TYPE
    add x1, x21, #I_ID
    add x2, x25, #D_TARGET
    bl SYM(link_outside)
    cbnz x0, .Lpi_odd_link          // a parent in another project
    add x24, x24, #1
    cmp x24, x22
    b.lo .Lpi_dp1

    // Pass 2: S3.2 best dedup (only if ndeps > 1)
    cmp x22, #1
    b.ls .Lpi_dp3
    // Allocate keep[ndeps] byte flags from arena (rare: only when ndeps > 1)
    mov x0, x22
    bl SYM(arena_alloc)
    mov x26, x0                     // keep[]
    mov x24, #0                     // i
.Lpi_dd_i:
    add x25, x23, x24, lsl #7       // dep_i
    mov x27, #0                     // j
    mov x28, #1                     // kept = 1
.Lpi_dd_j:
    cmp x27, x22
    b.hs .Lpi_dd_set
    cmp x27, x24
    b.eq .Lpi_dd_jn
    add x19, x23, x27, lsl #7       // dep_j
    // Same target?
    ldp x0, x9, [x25, #D_TARGET]
    ldp x1, x10, [x19, #D_TARGET]
    cmp x9, x10
    b.ne .Lpi_dd_jn
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, .Lpi_dd_jn
    // Same type?
    ldp x0, x9, [x25, #D_TYPE]
    ldp x1, x10, [x19, #D_TYPE]
    cmp x9, x10
    b.ne .Lpi_dd_jn
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, .Lpi_dd_jn
    // Compare timestamps: does j beat i?
    // j beats i iff (j.sec > i.sec) || (j.sec == i.sec && (j.ns > i.ns || (j.ns == i.ns && j < i)))
    ldr x9, [x19, #D_CREATED_SEC]
    ldr x10, [x25, #D_CREATED_SEC]
    cmp x9, x10
    b.gt .Lpi_dd_beat
    b.lt .Lpi_dd_jn
    ldr w9, [x19, #D_CREATED_NS]
    ldr w10, [x25, #D_CREATED_NS]
    cmp w9, w10
    b.hi .Lpi_dd_beat
    b.lo .Lpi_dd_jn
    cmp x27, x24
    b.lo .Lpi_dd_beat
.Lpi_dd_jn:
    add x27, x27, #1
    b .Lpi_dd_j
.Lpi_dd_beat:
    mov x28, #0
.Lpi_dd_set:
    strb w28, [x26, x24]
    add x24, x24, #1
    cmp x24, x22
    b.lo .Lpi_dd_i

    // Compact kept deps in place preserving order
    mov x24, #0                     // src i
    mov x27, #0                     // dst k
.Lpi_dd_cmp:
    ldrb w9, [x26, x24]
    cbz w9, .Lpi_dd_cn
    cmp x27, x24
    b.eq .Lpi_dd_ck
    add x10, x23, x24, lsl #7
    add x11, x23, x27, lsl #7
    ldp q0, q1, [x10, #0]
    ldp q2, q3, [x10, #32]
    stp q0, q1, [x11, #0]
    stp q2, q3, [x11, #32]
    ldp q0, q1, [x10, #64]
    ldp q2, q3, [x10, #96]
    stp q0, q1, [x11, #64]
    stp q2, q3, [x11, #96]
.Lpi_dd_ck:
    add x27, x27, #1
.Lpi_dd_cn:
    add x24, x24, #1
    cmp x24, x22
    b.lo .Lpi_dd_cmp
    mov x22, x27
    str w22, [x21, #I_NDEPS]

.Lpi_dp3:
    // Pass 3: validate metadata JSON on each kept dep
    mov x24, #0
.Lpi_dm:
    add x25, x23, x24, lsl #7
    ldp x19, x20, [x25, #D_METADATA]
    cbz x20, .Lpi_dm_n
    // Fast path for "{}"
    cmp x20, #2
    b.ne .Lpi_dm_slow
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne .Lpi_dm_slow
    ldrb w9, [x19, #1]
    cmp w9, #'}'
    b.eq .Lpi_dm_n
.Lpi_dm_slow:
    mov x0, x19
    mov x1, x20
    bl jl_is_blank_utf8
    cbnz x0, .Lpi_dm_n
    mov x0, x19
    add x26, x19, x20
    mov x1, x26
    mov x2, #0
    mov x3, #1                      // check_f64 = 1
    bl jl_skip_value
    cbz x0, .Lpi_odd_link
    mov x1, x26
    bl jl_skip_ws
    cmp x0, x26
    b.ne .Lpi_odd_link
.Lpi_dm_n:
    add x24, x24, #1
    cmp x24, x22
    b.lo .Lpi_dm

    b .Lpi_post_cmts
.Lpi_odd_link:
    ADDR x9, SYM(g_jl_links)
    ldr x9, [x9]
    cbz x9, .Lpi_fail
    ldr w9, [x21, #I_BITS]
    mov w10, #IB_ODD_LINK
    orr w9, w9, w10
    str w9, [x21, #I_BITS]
.Lpi_post_cmts:
    // 4. Validate comments issue_id == it->id
    ldr w22, [x21, #I_NCOMMENTS]
    cbz w22, .Lpi_ok
    ldr x23, [x21, #I_COMMENTS]
    mov x24, #0
.Lpi_cm1:
    mov x9, #COMMENT_SIZE
    madd x25, x24, x9, x23
    ldp x0, x9, [x25, #C_ISSUE_ID]
    ldp x1, x10, [x21, #I_ID]
    cmp x9, x10
    b.ne .Lpi_fail
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, .Lpi_fail
    add x24, x24, #1
    cmp x24, x22
    b.lo .Lpi_cm1

.Lpi_ok:
    mov x0, #0
    b .Lpi_ret
.Lpi_fail:
    mov x0, #NOT_MINE
.Lpi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ============================================================================
// RODATA tables
// ============================================================================
RODATA

.macro DESC pool_off, name_len, kind, field_off, extra
    .short \pool_off
    .byte \name_len, \kind
    .short \field_off
    .byte \extra, 0
.endm

.p2align 4
byte_class:
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x23, 0x23, 0x02, 0x02, 0x23, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x23, 0x00, 0x40, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x18, 0x08, 0x40
    .byte 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x9c, 0x18, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x90, 0x90, 0x90, 0x90, 0x90, 0x90, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10
    .byte 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x00, 0x40, 0x20, 0x00, 0x18
    .byte 0x00, 0x9c, 0xdc, 0x9c, 0x9c, 0x9c, 0xdc, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x5c, 0x1c
    .byte 0x1c, 0x1c, 0x5c, 0x1c, 0x5c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x1c, 0x00, 0x00, 0x20, 0x00, 0x00

.p2align 4
issue_key_hash:
    .byte 255, 255,   5,   0, 255, 255,   8,   6,   2, 255, 255, 255, 255, 255, 255, 255
    .byte 255,  35, 255, 255,  23, 255, 255,  36, 255, 255, 255, 255, 255,  16, 255,  39
    .byte  43, 255,   1, 255, 255, 255,  19, 255,  11,  37, 255, 255, 255, 255,   9, 255
    .byte   3, 255, 255, 255, 255, 255,   4,  24, 255,  33, 255, 255, 255, 255,  38,  26
    .byte 255, 255,  13,  32, 255, 255,  18, 255, 255,  17, 255,  10,  14,   7, 255, 255
    .byte 255, 255,  12, 255,  15, 255, 255, 255,  41, 255, 255, 255, 255, 255, 255,  28
    .byte 255,  42,  25, 255, 255,  30, 255, 255,  31,  34,  40, 255, 255,  20,  29, 255
    .byte 255,  21,  22, 255, 255, 255, 255,  27, 255, 255, 255, 255, 255, 255, 255, 255

.p2align 3
issue_key_desc:
    DESC   0,  2, FK_ID,          I_ID,                  0
    DESC   2,  5, FK_TITLE,       I_TITLE,               0
    DESC   7, 11, FK_TEXT,        I_DESCRIPTION,         2
    DESC  18,  6, FK_TEXT,        I_DESIGN,              3
    DESC  24, 19, FK_TEXT,        I_ACCEPTANCE,          4
    DESC  43, 13, FK_TEXT,        I_PREREQUISITES,       5
    DESC  56,  5, FK_TEXT,        I_NOTES,               6
    DESC  61,  6, FK_STATUS,      I_STATUS,              0
    DESC  67, 10, FK_TYPE,        I_TYPE,                0
    DESC  77,  8, FK_SHORT,       I_ASSIGNEE,            0
    DESC  85,  5, FK_SHORT,       I_OWNER,               0
    DESC  90, 10, FK_DATE_REQ,    I_CREATED_AT,          0
    DESC 100, 10, FK_SHORT,       I_CREATED_BY,          0
    DESC 110, 10, FK_DATE_REQ,    I_UPDATED_AT,          1
    DESC 120,  9, FK_DATE_OPT,    I_CLOSED_AT,           1
    DESC 129, 12, FK_TEXT,        I_CLOSE_REASON,       15
    DESC 141, 17, FK_TEXT,        I_CLOSED_BY_SESSION,  16
    DESC 158,  6, FK_DATE_OPT,    I_DUE_AT,              0
    DESC 164, 11, FK_DATE_OPT,    I_DEFER_UNTIL,         2
    DESC 175, 12, FK_EXT_REF,     I_EXTERNAL_REF,        0
    DESC 187, 13, FK_SHORT,       I_SOURCE_SYSTEM,       0
    DESC 200, 11, FK_FULL_TEXT,   I_SOURCE_REPO,        21
    DESC 211, 16, FK_TEXT,        I_SOURCE_REPO_PATH,   22
    DESC 227, 13, FK_FULL_TEXT,   I_AGENT_CONTEXT,      23
    DESC 240, 10, FK_DATE_OPT,    I_DELETED_AT,          0
    DESC 250, 10, FK_TEXT,        I_DELETED_BY,         25
    DESC 260, 13, FK_TEXT,        I_DELETE_REASON,      26
    DESC 273, 13, FK_TEXT,        I_ORIGINAL_TYPE,      27
    DESC 286, 12, FK_DATE_OPT,    I_COMPACTED_AT,        0
    DESC 298, 19, FK_TEXT,        I_COMPACTED_AT_COMMIT,29
    DESC 317,  6, FK_TEXT,        I_SENDER,             30
    DESC 323,  8, FK_PRIORITY,    I_PRIORITY,            0
    DESC 331, 17, FK_MINUTES,     I_MINUTES,             0
    DESC 348, 16, FK_I32_OPT,     I_COMPACTION,          0
    DESC 364, 13, FK_I32_OPT,     I_ORIGINAL_SIZE,       0
    DESC 377,  9, FK_EPHEMERAL,   0,                     0
    DESC 386,  6, FK_FLAG,        0,             IB_PINNED
    DESC 392, 11, FK_FLAG,        0,           IB_TEMPLATE
    DESC 403, 15, FK_BYPASS_FLAG, 0,                     0
    DESC 418,  6, FK_LABELS,      0,                     0
    DESC 424, 12, FK_DEPS,        0,                     0
    DESC 436,  8, FK_COMMENTS,    0,                     0
    DESC 444, 18, FK_GATES,       0,                     0
    DESC 462, 13, FK_TEXT,        0xFFFF,                0

issue_key_pool:
    .ascii "id"
    .ascii "title"
    .ascii "description"
    .ascii "design"
    .ascii "acceptance_criteria"
    .ascii "prerequisites"
    .ascii "notes"
    .ascii "status"
    .ascii "issue_type"
    .ascii "assignee"
    .ascii "owner"
    .ascii "created_at"
    .ascii "created_by"
    .ascii "updated_at"
    .ascii "closed_at"
    .ascii "close_reason"
    .ascii "closed_by_session"
    .ascii "due_at"
    .ascii "defer_until"
    .ascii "external_ref"
    .ascii "source_system"
    .ascii "source_repo"
    .ascii "source_repo_path"
    .ascii "agent_context"
    .ascii "deleted_at"
    .ascii "deleted_by"
    .ascii "delete_reason"
    .ascii "original_type"
    .ascii "compacted_at"
    .ascii "compacted_at_commit"
    .ascii "sender"
    .ascii "priority"
    .ascii "estimated_minutes"
    .ascii "compaction_level"
    .ascii "original_size"
    .ascii "ephemeral"
    .ascii "pinned"
    .ascii "is_template"
    .ascii "bypassed_policy"
    .ascii "labels"
    .ascii "dependencies"
    .ascii "comments"
    .ascii "policy_gates_fired"
    .ascii "bypass_reason"

.macro DK off, len
    .short \off
    .byte \len, 0
.endm

.p2align 2
dep_kind_desc:
    DK   0,  6
    DK   6,  7
    DK  13,  9
    DK  22,  9
    DK  31, 10
    DK  41, 10
    DK  51, 10
    DK  61, 10
    DK  71, 12
    DK  83, 15
    DK  98, 18

dep_kind_pool:
    .ascii "blocks"
    .ascii "related"
    .ascii "waits-for"
    .ascii "caused-by"
    .ascii "duplicates"
    .ascii "relates-to"
    .ascii "replies-to"
    .ascii "supersedes"
    .ascii "parent-child"
    .ascii "discovered-from"
    .ascii "conditional-blocks"

s_open:           .ascii "open"
s_task:           .ascii "task"
s_closed:         .ascii "closed"
s_tombstone:      .ascii "tombstone"
s_inprogress:     .ascii "inprogress"
s_in_progress:    .ascii "in_progress"
s_done:           .ascii "done"
s_complete:       .ascii "complete"
s_completed:      .ascii "completed"
s_finished:       .ascii "finished"
s_resolved:       .ascii "resolved"
s_type:           .ascii "type"
s_issue_id:       .ascii "issue_id"
s_depends_on_id:  .ascii "depends_on_id"
s_created_at:     .ascii "created_at"
s_created_by:     .ascii "created_by"
s_metadata:       .ascii "metadata"
s_thread_id:      .ascii "thread_id"
s_text:           .ascii "text"
s_author:         .ascii "author"
s_external_colon: .ascii "external:"

NOTE_STACK
