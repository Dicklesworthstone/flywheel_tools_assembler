// export.S (arm64): issues.jsonl as br 0.7.6 writes it (SPEC.md S12.7, S12.8; Write.antt; src/sync/mod.rs).
// export_line(const ISSUE *): one issue as a JSONL line (without trailing '\n'), appended via out_*. 0 or NOT_MINE.
// export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out): old file with changed lines anew,
// in br's order (in place when all changed ids exist and no non-wisp tombstone is present, else sorted by id as bytes).
#include "asm.h"
#include "layout.h"

// Field kinds for ex_fields table (32-byte aligned entries)
#define EF_ALWAYS    0      // text, always emitted
#define EF_TEXT      1      // text, emitted if non-empty
#define EF_GIVEN     2      // text, emitted if p != 0 (even if empty "")
#define EF_PRIORITY  3      // u32 at I_PRIORITY -> out_u64
#define EF_MINUTES   4      // i64 at I_MINUTES if IB_MINUTES set -> out_i64
#define EF_NUMBER    5      // i64 at offset -> out_i64 (0 if none)
#define EF_DATE_REQ  6      // required UTC date (created_at / updated_at)
#define EF_DATE_OPT  7      // optional UTC date (emitted if non-empty)
#define EF_CLOSED    8      // closed_at (S2.6.5 + br delete)
#define EF_REPO      9      // source_repo ("." if empty)
#define EF_FLAG      10     // boolean flag in I_BITS (offset = IB_*)
#define EF_END       11

// DEP_PREP (64 bytes, shift 6): prepared dependency for sorting and emission
#define DP_DEP       0      // const DEP *
#define DP_SEC       8      // i64
#define DP_NS        16     // u32 (zero at 20)
#define DP_BY        24     // STR (effective created_by)
#define DP_META      40     // STR (effective metadata)
#define DP_SIZE      64

// CMT_PREP (32 bytes, shift 5): prepared comment for sorting and emission
#define CP_CMT       0      // const COMMENT *
#define CP_SEC       8      // i64
#define CP_NS        16     // u32 (zero at 20)
#define CP_SIZE      32

// CH_REC (48 bytes): prepared changed issue for export_file
#define CH_ID        0      // STR
#define CH_LINE      16     // STR
#define CH_MATCHED   32     // u64 (0 or 1)
#define CH_SIZE      48

// LINE_REC (32 bytes, shift 5): one output line in export_file
#define LR_ID        0      // STR
#define LR_LINE      16     // STR
#define LR_SIZE      32

// byte_class bits for JSON line scanning in export_file
#define BC_JSON_WS   0x01
#define BC_DELIM     0x02
#define BC_SHORT_ESC 0x04

RODATA
.macro EX_FIELD kind, offset, name
    .p2align 5
    .byte \kind, 882f - 881f
    .hword \offset
881: .ascii "\name"
882:
.endm

ex_fields:
    EX_FIELD EF_ALWAYS,   I_ID,                  "{\"id\":"
    EX_FIELD EF_ALWAYS,   I_TITLE,               ",\"title\":"
    EX_FIELD EF_TEXT,     I_DESCRIPTION,         ",\"description\":"
    EX_FIELD EF_TEXT,     I_DESIGN,              ",\"design\":"
    EX_FIELD EF_TEXT,     I_ACCEPTANCE,          ",\"acceptance_criteria\":"
    EX_FIELD EF_TEXT,     I_PREREQUISITES,       ",\"prerequisites\":"
    EX_FIELD EF_TEXT,     I_NOTES,               ",\"notes\":"
    EX_FIELD EF_ALWAYS,   I_STATUS,              ",\"status\":"
    EX_FIELD EF_PRIORITY, 0,                     ",\"priority\":"
    EX_FIELD EF_ALWAYS,   I_TYPE,                ",\"issue_type\":"
    EX_FIELD EF_TEXT,     I_ASSIGNEE,            ",\"assignee\":"
    EX_FIELD EF_TEXT,     I_OWNER,               ",\"owner\":"
    EX_FIELD EF_MINUTES,  I_MINUTES,             ",\"estimated_minutes\":"
    EX_FIELD EF_DATE_REQ, I_CREATED_AT,          ",\"created_at\":"
    EX_FIELD EF_TEXT,     I_CREATED_BY,          ",\"created_by\":"
    EX_FIELD EF_DATE_REQ, I_UPDATED_AT,          ",\"updated_at\":"
    EX_FIELD EF_CLOSED,   I_CLOSED_AT,           ",\"closed_at\":"
    EX_FIELD EF_TEXT,     I_CLOSE_REASON,        ",\"close_reason\":"
    EX_FIELD EF_TEXT,     I_CLOSED_BY_SESSION,   ",\"closed_by_session\":"
    EX_FIELD EF_DATE_OPT, I_DUE_AT,              ",\"due_at\":"
    EX_FIELD EF_DATE_OPT, I_DEFER_UNTIL,         ",\"defer_until\":"
    EX_FIELD EF_TEXT,     I_EXTERNAL_REF,        ",\"external_ref\":"
    EX_FIELD EF_TEXT,     I_SOURCE_SYSTEM,       ",\"source_system\":"
    EX_FIELD EF_REPO,     I_SOURCE_REPO,         ",\"source_repo\":"
    EX_FIELD EF_TEXT,     I_AGENT_CONTEXT,       ",\"agent_context\":"
    EX_FIELD EF_DATE_OPT, I_DELETED_AT,          ",\"deleted_at\":"
    EX_FIELD EF_TEXT,     I_DELETED_BY,          ",\"deleted_by\":"
    EX_FIELD EF_TEXT,     I_DELETE_REASON,       ",\"delete_reason\":"
    EX_FIELD EF_TEXT,     I_ORIGINAL_TYPE,       ",\"original_type\":"
    EX_FIELD EF_NUMBER,   I_COMPACTION,          ",\"compaction_level\":"
    EX_FIELD EF_DATE_OPT, I_COMPACTED_AT,        ",\"compacted_at\":"
    EX_FIELD EF_GIVEN,    I_COMPACTED_AT_COMMIT, ",\"compacted_at_commit\":"
    EX_FIELD EF_NUMBER,   I_ORIGINAL_SIZE,       ",\"original_size\":"
    EX_FIELD EF_TEXT,     I_SENDER,              ",\"sender\":"
    EX_FIELD EF_FLAG,     IB_PINNED,             ",\"pinned\":"
    EX_FIELD EF_FLAG,     IB_TEMPLATE,           ",\"is_template\":"
    EX_FIELD EF_END,      0,                     ""

TEXT_LIT ex_lit_quote,      "\""
TEXT_LIT ex_lit_comma,      ","
TEXT_LIT ex_lit_rbrack,     "]"
TEXT_LIT ex_lit_rbrace,     "}"
TEXT_LIT ex_lit_dot,        "."
TEXT_LIT ex_lit_true,       "true"
TEXT_LIT ex_lit_import,     "import"
TEXT_LIT ex_lit_empty_obj,  "{}"
TEXT_LIT ex_lit_labels,     ",\"labels\":["
TEXT_LIT ex_lit_deps,       ",\"dependencies\":["
TEXT_LIT ex_lit_cmts,       ",\"comments\":["

TEXT_LIT ex_dep_k_iid,      "{\"issue_id\":"
TEXT_LIT ex_dep_k_target,   ",\"depends_on_id\":"
TEXT_LIT ex_dep_k_type,     ",\"type\":"
TEXT_LIT ex_dep_k_cat,      ",\"created_at\":"
TEXT_LIT ex_dep_k_cby,      ",\"created_by\":"
TEXT_LIT ex_dep_k_meta,     ",\"metadata\":"
TEXT_LIT ex_dep_k_thread,   ",\"thread_id\":"

TEXT_LIT ex_cmt_k_id,       "{\"id\":"
TEXT_LIT ex_cmt_k_iid,      ",\"issue_id\":"
TEXT_LIT ex_cmt_k_author,   ",\"author\":"
TEXT_LIT ex_cmt_k_text,     ",\"text\":"
TEXT_LIT ex_cmt_k_cat,      ",\"created_at\":"

ex_s_closed:     .ascii "closed"
ex_s_tombstone:  .ascii "tombstone"
ex_s_status:     .ascii "status"
ex_s_ephemeral:  .ascii "ephemeral"
ex_s_wisp:       .ascii "-wisp-"

.p2align 4
ex_byte_class:
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x03, 0x00, 0x00, 0x03, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x03, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x04
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
    .byte 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x02, 0x00, 0x00
    .byte 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00
    .byte 0x00, 0x00, 0x04, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00

TEXT

// ============================================================================
// Small leaf helpers
// ============================================================================

// ex_bytes_eq(x0=a, x1=b, x2=n) -> x0 (1 equal, 0 not). Leaf.
.p2align 2
ex_bytes_eq:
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

// ex_has_wisp(x0=p, x1=n) -> x0 (1 if "-wisp-" is a substring of p[0..n], else 0). Leaf.
.p2align 2
ex_has_wisp:
    cmp x1, #6
    b.lo 9f
    sub x2, x1, #6                  // max start index
    mov x3, #0
1:  cmp x3, x2
    b.hi 9f
    add x4, x0, x3
    ldrb w5, [x4]
    cmp w5, #'-'
    b.ne 2f
    ldrb w5, [x4, #1]
    cmp w5, #'w'
    b.ne 2f
    ldrb w5, [x4, #2]
    cmp w5, #'i'
    b.ne 2f
    ldrb w5, [x4, #3]
    cmp w5, #'s'
    b.ne 2f
    ldrb w5, [x4, #4]
    cmp w5, #'p'
    b.ne 2f
    ldrb w5, [x4, #5]
    cmp w5, #'-'
    b.eq 8f
2:  add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ex_memcpy(x0=dst, x1=src, x2=n): copies n bytes (handles n==0). Leaf.
.p2align 2
ex_memcpy:
    subs x2, x2, #32
    b.lo 2f
1:  ldp q0, q1, [x1], #32
    stp q0, q1, [x0], #32
    subs x2, x2, #32
    b.hs 1b
2:  adds x2, x2, #32
    b.eq 4f
3:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  ret

// ex_mergesort(void **arr, uint64_t n, int64_t (*cmp)(const void*, const void*)):
// Stable bottom-up O(n log n) merge sort of pointer array.
.p2align 2
ex_mergesort:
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
4:  cmp x27, x25
    b.hs 6f
    add x9, x27, x28
    sub x9, x9, x25
    ldr x10, [x19, x27, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x27, x27, #1
    b 4b
5:  cmp x28, x26
    b.hs 6f
    add x9, x27, x28
    sub x9, x9, x25
    ldr x10, [x19, x28, lsl #3]
    str x10, [x22, x9, lsl #3]
    add x28, x28, #1
    b 5b
6:  mov x24, x26
    b 2b
80: mov x9, #0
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

// ============================================================================
// Date & Issue STR helpers
// ============================================================================

// ex_parse_date(x0=p, x1=n, x2=DATE* out) -> x0 (0 ok, NOT_MINE err)
// Accepts any RFC 3339 date accepted by date_read, plus SQLite's 19-byte "YYYY-MM-DD HH:MM:SS" (UTC).
.p2align 2
ex_parse_date:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..79] = 32-byte scratch for 19-byte SQLite date + 'Z'
    cbz x1, 9f
    cbz x0, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(date_read)
    cbz x0, 8f
    cmp x20, #19
    b.ne 9f
    ldrb w9, [x19, #10]
    cmp w9, #' '
    b.ne 9f
    add x10, sp, #48
    mov x11, #0
1:  ldrb w9, [x19, x11]
    strb w9, [x10, x11]
    add x11, x11, #1
    cmp x11, #19
    b.lo 1b
    mov w9, #'T'
    strb w9, [x10, #10]
    mov w9, #'Z'
    strb w9, [x10, #19]
    mov x0, x10
    mov x1, #20
    mov x2, x21
    bl SYM(date_read)
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ex_out_date_quoted(x0=const DATE*): emits '"' + out_date(d) + '"'
.p2align 2
ex_out_date_quoted:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x0, ex_lit_quote
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x19
    bl SYM(out_date)
    ADDR x0, ex_lit_quote
    mov x1, #1
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ex_issue_str(x0=const ISSUE*, x1=field_off, x2=STR* out) -> x0 (0 ok, NOT_MINE err)
// Reads STR at issue+field_off and unescapes if I_RAW bit (field_off >> 4) is set.
.p2align 2
ex_issue_str:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    add x9, x0, x1
    ldp x3, x4, [x9]
    stp x3, x4, [x2]
    cbz x3, 1f
    cbz x4, 1f
    ldr x5, [x0, #I_RAW]
    lsr x6, x1, #4
    lsr x5, x5, x6
    tbz x5, #0, 1f
    mov x0, x3
    mov x1, x4
    bl SYM(json_unescape)
    b 2f
1:  mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret

// ex_name(x20 = pointer to ex_fields entry): emits field key prefix (e.g. ',"title":')
.p2align 2
ex_name:
    add x0, x20, #4
    ldrb w1, [x20, #1]
    b SYM(out_bytes)

// ============================================================================
// Comparators for export_line sorting
// ============================================================================

.p2align 2
ex_cmp_str:
    b SYM(k_compare)

// ex_cmp_dep(x0 = const DEP_PREP*, x1 = const DEP_PREP*) -> x0 (<0, 0, >0)
// Order: depends_on_id, type, created_sec, created_ns, eff_created_by, eff_metadata, thread_id
.p2align 2
ex_cmp_dep:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #DP_DEP]
    ldr x22, [x20, #DP_DEP]

    // 1. depends_on_id
    add x0, x21, #D_TARGET
    add x1, x22, #D_TARGET
    bl SYM(k_compare)
    cbnz x0, 9f

    // 2. type
    add x0, x21, #D_TYPE
    add x1, x22, #D_TYPE
    bl SYM(k_compare)
    cbnz x0, 9f

    // 3. created_sec (signed i64)
    ldr x9, [x19, #DP_SEC]
    ldr x10, [x20, #DP_SEC]
    cmp x9, x10
    b.lt 7f
    b.gt 8f

    // 4. created_ns (unsigned u32)
    ldr w9, [x19, #DP_NS]
    ldr w10, [x20, #DP_NS]
    cmp w9, w10
    b.lo 7f
    b.hi 8f

    // 5. effective created_by
    add x0, x19, #DP_BY
    add x1, x20, #DP_BY
    bl SYM(k_compare)
    cbnz x0, 9f

    // 6. effective metadata
    add x0, x19, #DP_META
    add x1, x20, #DP_META
    bl SYM(k_compare)
    cbnz x0, 9f

    // 7. thread_id
    add x0, x21, #D_THREAD
    add x1, x22, #D_THREAD
    bl SYM(k_compare)
    b 9f
7:  mov x0, #-1
    b 9f
8:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ex_cmp_cmt(x0 = const CMT_PREP*, x1 = const CMT_PREP*) -> x0 (<0, 0, >0)
// Order: created_sec, created_ns, author, text, number (S12.8.2 & normalize_issue_for_export)
.p2align 2
ex_cmp_cmt:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1

    // 1. created_sec (signed i64)
    ldr x9, [x19, #CP_SEC]
    ldr x10, [x20, #CP_SEC]
    cmp x9, x10
    b.lt 7f
    b.gt 8f

    // 2. created_ns (unsigned u32)
    ldr w9, [x19, #CP_NS]
    ldr w10, [x20, #CP_NS]
    cmp w9, w10
    b.lo 7f
    b.hi 8f

    ldr x21, [x19, #CP_CMT]
    ldr x22, [x20, #CP_CMT]

    // 3. author
    add x0, x21, #C_AUTHOR
    add x1, x22, #C_AUTHOR
    bl SYM(k_compare)
    cbnz x0, 9f

    // 4. text
    add x0, x21, #C_TEXT
    add x1, x22, #C_TEXT
    bl SYM(k_compare)
    cbnz x0, 9f

    // 5. id (signed i64)
    ldr x9, [x21, #C_NUMBER]
    ldr x10, [x22, #C_NUMBER]
    cmp x9, x10
    b.lt 7f
    b.gt 8f
    mov x0, #0
    b 9f
7:  mov x0, #-1
    b 9f
8:  mov x0, #1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ex_cmp_linerec(x0 = const LINE_REC*, x1 = const LINE_REC*) -> x0
.p2align 2
ex_cmp_linerec:
    b SYM(k_compare)                // LR_ID is at offset 0

// ============================================================================
// int64_t export_line(const ISSUE *issue)
// Appends one JSONL line (without trailing '\n') to out_*. Returns 0 or NOT_MINE.
// On NOT_MINE, restores CTX_OUT_LEN so nothing partial remains in out_.
// ============================================================================
FN(export_line)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack locals:
    //   [sp, #96]       = orig_out_len (u64)
    //   [sp, #104]      = status_kind (0=other, 1=closed, 2=tombstone)
    //   [sp, #112..127] = STR scratch / unescaped id
    //   [sp, #128..143] = DATE scratch
    //   [sp, #144..159] = STR issue_id (unescaped, saved for deps & comments)

    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]

    cbz x0, .Lel_fail
    mov x19, x0                     // const ISSUE *issue

    // Reject wisps (IB_WISP or "-wisp-" in id)
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_WISP
    b.ne .Lel_fail

    // Validate & save unescaped id
    mov x0, x19
    mov x1, #I_ID
    add x2, sp, #144
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #144]
    cbz x0, .Lel_fail
    cbz x1, .Lel_fail
    bl ex_has_wisp
    cbnz x0, .Lel_fail

    // Validate status & classify (0=other, 1=closed, 2=tombstone); empty "" is valid Custom("")
    mov x0, x19
    mov x1, #I_STATUS
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #112]
    mov x9, #0
    cmp x1, #6
    b.ne .Lel_chk_tomb
    ADDR x1, ex_s_closed
    mov x2, #6
    bl ex_bytes_eq
    mov x9, x0                      // 1 if "closed"
    b .Lel_set_st
.Lel_chk_tomb:
    cmp x1, #9
    b.ne .Lel_set_st
    ADDR x1, ex_s_tombstone
    mov x2, #9
    bl ex_bytes_eq
    lsl x9, x0, #1                  // 2 if "tombstone"
.Lel_set_st:
    str x9, [sp, #104]

    // ---- Scalar fields table loop ----
    ADDR x20, ex_fields
.Lel_fld_loop:
    ldrb w21, [x20]                 // kind
    ldrh w22, [x20, #2]             // offset
    cmp w21, #EF_END
    b.eq .Lel_labels

    cmp w21, #EF_PRIORITY
    b.lo .Lel_fld_str
    b.eq .Lel_fld_prio
    cmp w21, #EF_MINUTES
    b.eq .Lel_fld_min
    cmp w21, #EF_NUMBER
    b.eq .Lel_fld_num
    cmp w21, #EF_DATE_REQ
    b.eq .Lel_fld_dreq
    cmp w21, #EF_DATE_OPT
    b.eq .Lel_fld_dopt
    cmp w21, #EF_CLOSED
    b.eq .Lel_fld_closed
    cmp w21, #EF_REPO
    b.eq .Lel_fld_repo
    // EF_FLAG
    ldr w9, [x19, #I_BITS]
    tst w9, w22
    b.eq .Lel_fld_next
    bl ex_name
    ADDR x0, ex_lit_true
    mov x1, #4
    bl SYM(out_bytes)
    b .Lel_fld_next

.Lel_fld_prio:
    bl ex_name
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    b .Lel_fld_next

.Lel_fld_min:
    ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq .Lel_fld_next
.Lel_fld_num:
    bl ex_name
    ldr x0, [x19, x22]
    bl SYM(out_i64)
    b .Lel_fld_next

.Lel_fld_repo:
    mov x0, x19
    mov x1, x22
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    bl ex_name
    ldp x0, x1, [sp, #112]
    cbnz x1, .Lel_emit_q
    ADDR x0, ex_lit_dot
    mov x1, #1
    b .Lel_emit_q

.Lel_fld_dreq:
    mov x0, x19
    mov x1, x22
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #112]
    cbnz x1, .Lel_dreq_parse
    cbnz x0, .Lel_fail              // empty non-null string for required date -> invalid
    // Fallback to numeric sec/ns when STR.p == 0
    cmp w22, #I_CREATED_AT
    b.ne .Lel_dreq_upd_fb
    ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    b .Lel_dreq_fb_chk
.Lel_dreq_upd_fb:
    ldr x9, [x19, #I_UPDATED_SEC]
    ldr w10, [x19, #I_UPDATED_NS]
.Lel_dreq_fb_chk:
    orr x11, x9, x10
    cbz x11, .Lel_fail
    str x9, [sp, #128]
    str w10, [sp, #136]
    str wzr, [sp, #140]
    b .Lel_emit_date
.Lel_dreq_parse:
    add x2, sp, #128
    bl ex_parse_date
    cbnz x0, .Lel_fail
.Lel_emit_date:
    bl ex_name
    add x0, sp, #128
    bl ex_out_date_quoted
    b .Lel_fld_next

.Lel_fld_dopt:
    mov x0, x19
    mov x1, x22
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #112]
    cbz x1, .Lel_fld_next
    add x2, sp, #128
    bl ex_parse_date
    cbnz x0, .Lel_fail
    b .Lel_emit_date

.Lel_fld_closed:
    ldr x9, [sp, #104]              // 0=other, 1=closed, 2=tombstone
    cbz x9, .Lel_fld_next
    mov x0, x19
    mov x1, #I_CLOSED_AT
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #112]
    cbnz x1, .Lel_dreq_parse
    // closed_at is absent:
    // - for "closed": fallback to updated_at (S2.6.5)
    // - for "tombstone": fallback to updated_at iff I_LINE != 0 (imported from JSONL), else omit (br delete)
    ldr x9, [sp, #104]
    cmp x9, #1
    b.eq .Lel_cls_fb
    ldr w10, [x19, #I_LINE]
    cbz w10, .Lel_fld_next
.Lel_cls_fb:
    mov w22, #I_UPDATED_AT
    b .Lel_fld_dreq

.Lel_fld_str:
    // EF_ALWAYS (0), EF_TEXT (1), EF_GIVEN (2)
    mov x0, x19
    mov x1, x22
    add x2, sp, #112
    bl ex_issue_str
    cbnz x0, .Lel_fail
    ldp x0, x1, [sp, #112]
    cmp w21, #EF_ALWAYS
    b.eq .Lel_str_emit
    cbz x0, .Lel_fld_next
    cbnz x1, .Lel_str_emit
    cmp w21, #EF_GIVEN
    b.ne .Lel_fld_next
.Lel_str_emit:
    bl ex_name
    ldp x0, x1, [sp, #112]
.Lel_emit_q:
    bl SYM(out_quoted)
.Lel_fld_next:
    add x20, x20, #32
    b .Lel_fld_loop

    // ---- Labels (sorted & deduplicated) ----
.Lel_labels:
    ldr w21, [x19, #I_NLABELS]
    cbz w21, .Lel_deps
    ldr x22, [x19, #I_LABELS]
    cbz x22, .Lel_fail

    // Fast check: strictly increasing already?
    cmp w21, #1
    b.eq .Lel_lbl_fast
    mov x23, #0
    sub x24, x21, #1
.Lel_lbl_chk:
    add x0, x22, x23, lsl #4
    add x1, x0, #16
    bl SYM(k_compare)
    cmp x0, #0
    b.ge .Lel_lbl_sort              // out of order or duplicate
    add x23, x23, #1
    cmp x23, x24
    b.lo .Lel_lbl_chk

.Lel_lbl_fast:
    ADDR x0, ex_lit_labels
    mov x1, #ex_lit_labels_len
    bl SYM(out_bytes)
    mov x23, #0
.Lel_lbl_fl:
    cbz x23, .Lel_lbl_f1
    ADDR x0, ex_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
.Lel_lbl_f1:
    add x9, x22, x23, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x23, x23, #1
    cmp x23, x21
    b.lo .Lel_lbl_fl
    ADDR x0, ex_lit_rbrack
    mov x1, #1
    bl SYM(out_bytes)
    b .Lel_deps

.Lel_lbl_sort:
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // const STR **ptrs
    mov x9, #0
.Lel_lbl_fill:
    add x10, x22, x9, lsl #4
    str x10, [x23, x9, lsl #3]
    add x9, x9, #1
    cmp x9, x21
    b.lo .Lel_lbl_fill
    mov x0, x23
    mov x1, x21
    ADDR x2, ex_cmp_str
    bl ex_mergesort

    ADDR x0, ex_lit_labels
    mov x1, #ex_lit_labels_len
    bl SYM(out_bytes)
    mov x24, #0                     // i
    mov x25, #0                     // prev STR * (0 = none)
.Lel_lbl_sl:
    ldr x26, [x23, x24, lsl #3]
    cbz x25, .Lel_lbl_se
    mov x0, x25
    mov x1, x26
    bl SYM(k_compare)
    cbz x0, .Lel_lbl_sn             // skip duplicate
    ADDR x0, ex_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
.Lel_lbl_se:
    ldp x0, x1, [x26]
    bl SYM(out_quoted)
    mov x25, x26
.Lel_lbl_sn:
    add x24, x24, #1
    cmp x24, x21
    b.lo .Lel_lbl_sl
    ADDR x0, ex_lit_rbrack
    mov x1, #1
    bl SYM(out_bytes)

    // ---- Dependencies (sorted by target, type, created_at, created_by, metadata, thread_id) ----
.Lel_deps:
    ldr w21, [x19, #I_NDEPS]
    cbz w21, .Lel_cmts
    ldr x22, [x19, #I_DEPS]
    cbz x22, .Lel_fail

    // Allocate DEP_PREP[ndeps] (64 bytes each) and ptrs[ndeps] (8 bytes each)
    lsl x0, x21, #6
    bl SYM(arena_alloc)
    mov x23, x0                     // DEP_PREP *preps
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // DEP_PREP **ptrs

    mov x25, #0                     // i
.Lel_dep_prep:
    add x26, x22, x25, lsl #7       // const DEP *dep
    add x27, x23, x25, lsl #6       // DEP_PREP *dp
    str x27, [x24, x25, lsl #3]
    str x26, [x27, #DP_DEP]

    // Parse dep->created_at (fallback to D_CREATED_SEC/NS if D_CREATED_AT.p == 0)
    ldp x0, x1, [x26, #D_CREATED_AT]
    cbnz x1, .Lel_dep_dp
    cbnz x0, .Lel_fail
    ldr x9, [x26, #D_CREATED_SEC]
    ldr w10, [x26, #D_CREATED_NS]
    orr x11, x9, x10
    cbz x11, .Lel_fail
    str x9, [x27, #DP_SEC]
    str w10, [x27, #DP_NS]
    b .Lel_dep_by
.Lel_dep_dp:
    add x2, x27, #DP_SEC
    bl ex_parse_date
    cbnz x0, .Lel_fail

.Lel_dep_by:
    // Effective created_by: "import" if D_CREATED_BY.p == 0, else D_CREATED_BY
    ldp x9, x10, [x26, #D_CREATED_BY]
    cbnz x9, .Lel_dep_by_set
    ADDR x9, ex_lit_import
    mov x10, #ex_lit_import_len
.Lel_dep_by_set:
    stp x9, x10, [x27, #DP_BY]

    // Effective metadata: "{}" if D_METADATA.p == 0 or blank (skip_white == end), else D_METADATA
    ldp x0, x1, [x26, #D_METADATA]
    cbz x0, .Lel_dep_m_def
    cbz x1, .Lel_dep_m_def
    add x28, x0, x1
    mov x1, x28
    bl SYM(skip_white)
    cmp x0, x28
    b.hs .Lel_dep_m_def
    ldp x9, x10, [x26, #D_METADATA]
    b .Lel_dep_m_set
.Lel_dep_m_def:
    ADDR x9, ex_lit_empty_obj
    mov x10, #ex_lit_empty_obj_len
.Lel_dep_m_set:
    stp x9, x10, [x27, #DP_META]

    add x25, x25, #1
    cmp x25, x21
    b.lo .Lel_dep_prep

    // Sort ptrs if ndeps > 1
    cmp x21, #1
    b.ls .Lel_dep_emit
    mov x0, x24
    mov x1, x21
    ADDR x2, ex_cmp_dep
    bl ex_mergesort

.Lel_dep_emit:
    ADDR x0, ex_lit_deps
    mov x1, #ex_lit_deps_len
    bl SYM(out_bytes)
    mov x25, #0
.Lel_dep_el:
    cbz x25, .Lel_dep_e1
    ADDR x0, ex_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
.Lel_dep_e1:
    ldr x27, [x24, x25, lsl #3]     // DEP_PREP *dp
    ldr x26, [x27, #DP_DEP]         // const DEP *dep

    ADDR x0, ex_dep_k_iid
    mov x1, #ex_dep_k_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #144]          // issue->id
    bl SYM(out_quoted)

    ADDR x0, ex_dep_k_target
    mov x1, #ex_dep_k_target_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #D_TARGET]
    bl SYM(out_quoted)

    ADDR x0, ex_dep_k_type
    mov x1, #ex_dep_k_type_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #D_TYPE]
    bl SYM(out_quoted)

    ADDR x0, ex_dep_k_cat
    mov x1, #ex_dep_k_cat_len
    bl SYM(out_bytes)
    add x0, x27, #DP_SEC
    bl ex_out_date_quoted

    ADDR x0, ex_dep_k_cby
    mov x1, #ex_dep_k_cby_len
    bl SYM(out_bytes)
    ldp x0, x1, [x27, #DP_BY]
    bl SYM(out_quoted)

    ADDR x0, ex_dep_k_meta
    mov x1, #ex_dep_k_meta_len
    bl SYM(out_bytes)
    ldp x0, x1, [x27, #DP_META]
    bl SYM(out_quoted)

    ADDR x0, ex_dep_k_thread
    mov x1, #ex_dep_k_thread_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #D_THREAD]
    bl SYM(out_quoted)

    ADDR x0, ex_lit_rbrace
    mov x1, #1
    bl SYM(out_bytes)

    add x25, x25, #1
    cmp x25, x21
    b.lo .Lel_dep_el

    ADDR x0, ex_lit_rbrack
    mov x1, #1
    bl SYM(out_bytes)

    // ---- Comments (sorted by created_at, author, text, id) ----
.Lel_cmts:
    ldr w21, [x19, #I_NCOMMENTS]
    cbz w21, .Lel_end_obj
    ldr x22, [x19, #I_COMMENTS]
    cbz x22, .Lel_fail

    // Allocate CMT_PREP[ncomments] (32 bytes each) and ptrs[ncomments] (8 bytes each)
    lsl x0, x21, #5
    bl SYM(arena_alloc)
    mov x23, x0                     // CMT_PREP *preps
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x24, x0                     // CMT_PREP **ptrs

    mov x25, #0
.Lel_cmt_prep:
    mov x9, #COMMENT_SIZE
    madd x26, x25, x9, x22          // const COMMENT *cmt
    add x27, x23, x25, lsl #5       // CMT_PREP *cp
    str x27, [x24, x25, lsl #3]
    str x26, [x27, #CP_CMT]
    ldp x0, x1, [x26, #C_CREATED_AT]
    add x2, x27, #CP_SEC
    bl ex_parse_date
    cbnz x0, .Lel_fail
    add x25, x25, #1
    cmp x25, x21
    b.lo .Lel_cmt_prep

    cmp x21, #1
    b.ls .Lel_cmt_emit
    mov x0, x24
    mov x1, x21
    ADDR x2, ex_cmp_cmt
    bl ex_mergesort

.Lel_cmt_emit:
    ADDR x0, ex_lit_cmts
    mov x1, #ex_lit_cmts_len
    bl SYM(out_bytes)
    mov x25, #0
.Lel_cmt_el:
    cbz x25, .Lel_cmt_e1
    ADDR x0, ex_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
.Lel_cmt_e1:
    ldr x27, [x24, x25, lsl #3]     // CMT_PREP *cp
    ldr x26, [x27, #CP_CMT]         // const COMMENT *cmt

    ADDR x0, ex_cmt_k_id
    mov x1, #ex_cmt_k_id_len
    bl SYM(out_bytes)
    ldr x0, [x26, #C_NUMBER]
    bl SYM(out_i64)

    ADDR x0, ex_cmt_k_iid
    mov x1, #ex_cmt_k_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #144]          // issue->id
    bl SYM(out_quoted)

    ADDR x0, ex_cmt_k_author
    mov x1, #ex_cmt_k_author_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #C_AUTHOR]
    bl SYM(out_quoted)

    ADDR x0, ex_cmt_k_text
    mov x1, #ex_cmt_k_text_len
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #C_TEXT]
    bl SYM(out_quoted)

    ADDR x0, ex_cmt_k_cat
    mov x1, #ex_cmt_k_cat_len
    bl SYM(out_bytes)
    add x0, x27, #CP_SEC
    bl ex_out_date_quoted

    ADDR x0, ex_lit_rbrace
    mov x1, #1
    bl SYM(out_bytes)

    add x25, x25, #1
    cmp x25, x21
    b.lo .Lel_cmt_el

    ADDR x0, ex_lit_rbrack
    mov x1, #1
    bl SYM(out_bytes)

.Lel_end_obj:
    ADDR x0, ex_lit_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, #0
    b .Lel_ret

.Lel_fail:
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #96]
    str x10, [x9, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
.Lel_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(export_line)

// ============================================================================
// Strict JSON line scanner for export_file
// Validates RFC 8259 JSON object syntax, extracts "id", detects "status":"tombstone"
// and "ephemeral":true / "-wisp-". Uses SIMD k_plain for fast string scanning.
// ============================================================================

// ex_skip_ws(x0=p, x1=end) -> x0=p'. Leaf. Preserves x1, x4..x30.
.p2align 2
ex_skip_ws:
    cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #32
    b.hi 2f
    ADDR x3, ex_byte_class
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #127
    b.hi 2f
    ldrb w2, [x3, x2]
    tbz w2, #0, 2f                  // BC_JSON_WS
    add x0, x0, #1
    b 1b
2:  ret

// ex_hex4(x0=p) -> x0=value (0..0xFFFF) or -1. Leaf.
.p2align 2
ex_hex4:
    mov x1, #0
    mov x2, #4
1:  ldrb w3, [x0], #1
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls 2f
    orr w3, w3, #0x20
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

// ex_scan_string(x0=p, x1=end) -> x0=next_p (0 err), x1=raw_p, x2=raw_n, x3=had_esc
.p2align 2
ex_scan_string:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    cmp x0, x1
    b.hs .Lxs_err
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne .Lxs_err
    add x19, x0, #1                 // raw_start
    mov x20, x19                    // cur
    mov x21, x1                     // end
    mov x22, #0                     // had_escape
    ADDR x23, ex_byte_class
.Lxs_loop:
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_plain)
    add x20, x20, x0
    cmp x20, x21
    b.hs .Lxs_err
    ldrb w9, [x20]
    cmp w9, #'"'
    b.eq .Lxs_ok
    cmp w9, #'\\'
    b.ne .Lxs_err
    mov x22, #1
    add x20, x20, #1
    cmp x20, x21
    b.hs .Lxs_err
    ldrb w9, [x20], #1
    cmp w9, #'u'
    b.eq .Lxs_u
    cmp w9, #127
    b.hi .Lxs_err
    ldrb w10, [x23, x9]
    tbz w10, #2, .Lxs_err           // BC_SHORT_ESC = bit 2
    b .Lxs_loop
.Lxs_u:
    sub x9, x21, x20
    cmp x9, #4
    b.lo .Lxs_err
    mov x0, x20
    bl ex_hex4
    tbnz x0, #63, .Lxs_err
    cbz x0, .Lxs_err                // reject \u0000
    add x20, x20, #4
    lsr x9, x0, #10
    cmp x9, #0x36                   // high surrogate
    b.eq .Lxs_high
    cmp x9, #0x37                   // lone low surrogate
    b.eq .Lxs_err
    b .Lxs_loop
.Lxs_high:
    sub x9, x21, x20
    cmp x9, #6
    b.lo .Lxs_err
    ldrb w9, [x20]
    cmp w9, #'\\'
    b.ne .Lxs_err
    ldrb w9, [x20, #1]
    cmp w9, #'u'
    b.ne .Lxs_err
    add x0, x20, #2
    bl ex_hex4
    tbnz x0, #63, .Lxs_err
    lsr x9, x0, #10
    cmp x9, #0x37
    b.ne .Lxs_err
    add x20, x20, #6
    b .Lxs_loop
.Lxs_ok:
    sub x2, x20, x19
    add x0, x20, #1
    mov x1, x19
    mov x3, x22
    b .Lxs_ret
.Lxs_err:
    mov x0, #0
.Lxs_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ex_parse_bool(x0=p, x1=end) -> x0=next_p (0 err), x1=0/1. Leaf.
.p2align 2
ex_parse_bool:
    cmp x0, x1
    b.hs 9f
    ldrb w2, [x0]
    cmp w2, #'t'
    b.eq 1f
    cmp w2, #'f'
    b.ne 9f
    sub x3, x1, x0
    cmp x3, #5
    b.lo 9f
    ldrb w2, [x0, #1]
    cmp w2, #'a'
    b.ne 9f
    ldrb w2, [x0, #2]
    cmp w2, #'l'
    b.ne 9f
    ldrb w2, [x0, #3]
    cmp w2, #'s'
    b.ne 9f
    ldrb w2, [x0, #4]
    cmp w2, #'e'
    b.ne 9f
    add x0, x0, #5
    mov x2, #0
    b 2f
1:  sub x3, x1, x0
    cmp x3, #4
    b.lo 9f
    ldrb w2, [x0, #1]
    cmp w2, #'r'
    b.ne 9f
    ldrb w2, [x0, #2]
    cmp w2, #'u'
    b.ne 9f
    ldrb w2, [x0, #3]
    cmp w2, #'e'
    b.ne 9f
    add x0, x0, #4
    mov x2, #1
2:  cmp x0, x1
    b.hs 3f
    ldrb w3, [x0]
    cmp w3, #127
    b.hi 9f
    ADDR x4, ex_byte_class
    ldrb w3, [x4, x3]
    tbz w3, #1, 9f                  // BC_DELIM = bit 1
3:  mov x1, x2
    ret
9:  mov x0, #0
    ret

// ex_parse_null(x0=p, x1=end) -> x0=next_p (0 err). Leaf.
.p2align 2
ex_parse_null:
    sub x2, x1, x0
    cmp x2, #4
    b.lo 9f
    ldrb w2, [x0]
    cmp w2, #'n'
    b.ne 9f
    ldrb w2, [x0, #1]
    cmp w2, #'u'
    b.ne 9f
    ldrb w2, [x0, #2]
    cmp w2, #'l'
    b.ne 9f
    ldrb w2, [x0, #3]
    cmp w2, #'l'
    b.ne 9f
    add x0, x0, #4
    cmp x0, x1
    b.hs 1f
    ldrb w2, [x0]
    cmp w2, #127
    b.hi 9f
    ADDR x3, ex_byte_class
    ldrb w2, [x3, x2]
    tbz w2, #1, 9f
1:  ret
9:  mov x0, #0
    ret

// ex_skip_value(x0=p, x1=end, x2=depth) -> x0=next_p (0 err)
// Strict RFC 8259 JSON value skipper (depth <= 64, conservative f64 check: no exponents or >300-byte numbers).
.p2align 2
ex_skip_value:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x20, x1
    mov x21, x2
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq .Lxv_str
    cmp w9, #'{'
    b.eq .Lxv_obj
    cmp w9, #'['
    b.eq .Lxv_arr
    cmp w9, #'t'
    b.eq .Lxv_bool
    cmp w9, #'f'
    b.eq .Lxv_bool
    cmp w9, #'n'
    b.eq .Lxv_null
    b .Lxv_num

.Lxv_str:
    mov x0, x19
    mov x1, x20
    bl ex_scan_string
    b .Lxv_ret
.Lxv_bool:
    mov x0, x19
    mov x1, x20
    bl ex_parse_bool
    b .Lxv_ret
.Lxv_null:
    mov x0, x19
    mov x1, x20
    bl ex_parse_null
    b .Lxv_ret

.Lxv_num:
    mov x10, x19
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne .Lxv_ni
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
.Lxv_ni:
    cmp w9, #'0'
    b.ne .Lxv_nnz
    add x19, x19, #1
    b .Lxv_nf
.Lxv_nnz:
    sub w11, w9, #'1'
    cmp w11, #8
    b.hi .Lxv_err
    add x19, x19, #1
.Lxv_nid:
    cmp x19, x20
    b.hs .Lxv_nfin
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lxv_nf
    add x19, x19, #1
    b .Lxv_nid
.Lxv_nf:
    cmp x19, x20
    b.hs .Lxv_nfin
    ldrb w9, [x19]
    cmp w9, #'.'
    b.ne .Lxv_ne
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lxv_err
    add x19, x19, #1
.Lxv_nfd:
    cmp x19, x20
    b.hs .Lxv_nfin
    ldrb w9, [x19]
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi .Lxv_ne
    add x19, x19, #1
    b .Lxv_nfd
.Lxv_ne:
    cmp x19, x20
    b.hs .Lxv_nfin
    ldrb w9, [x19]
    orr w11, w9, #0x20
    cmp w11, #'e'
    b.eq .Lxv_err                   // conservative: reject exponents -> NOT_MINE
.Lxv_nfin:
    cmp x19, x20
    b.hs .Lxv_nlen
    ldrb w9, [x19]
    cmp w9, #127
    b.hi .Lxv_err
    ADDR x11, ex_byte_class
    ldrb w9, [x11, x9]
    tbz w9, #1, .Lxv_err
.Lxv_nlen:
    sub x11, x19, x10
    cmp x11, #300
    b.hi .Lxv_err
    mov x0, x19
    b .Lxv_ret

.Lxv_obj:
    cmp x21, #64
    b.hs .Lxv_err
    add x0, x19, #1
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.ne .Lxv_okv
    add x0, x19, #1
    b .Lxv_ret
.Lxv_okv:
    mov x0, x19
    mov x1, x20
    bl ex_scan_string
    cbz x0, .Lxv_err
    mov x1, x20
    bl ex_skip_ws
    cmp x0, x20
    b.hs .Lxv_err
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne .Lxv_err
    add x0, x0, #1
    mov x1, x20
    add x2, x21, #1
    bl ex_skip_value
    cbz x0, .Lxv_err
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lxv_onext
    cmp w9, #'}'
    b.ne .Lxv_err
    add x0, x19, #1
    b .Lxv_ret
.Lxv_onext:
    add x0, x19, #1
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    b .Lxv_okv

.Lxv_arr:
    cmp x21, #64
    b.hs .Lxv_err
    add x0, x19, #1
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    cmp w9, #']'
    b.ne .Lxv_ael
    add x0, x19, #1
    b .Lxv_ret
.Lxv_ael:
    mov x0, x19
    mov x1, x20
    add x2, x21, #1
    bl ex_skip_value
    cbz x0, .Lxv_err
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lxv_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lxv_anext
    cmp w9, #']'
    b.ne .Lxv_err
    add x0, x19, #1
    b .Lxv_ret
.Lxv_anext:
    add x0, x19, #1
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    b .Lxv_ael

.Lxv_err:
    mov x0, #0
.Lxv_ret:
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ex_is_conflict(x0=p, x1=end) -> x0 (1 if line starts with <<<<<<<, =======, >>>>>>>, or |||||||)
.p2align 2
ex_is_conflict:
    sub x2, x1, x0
    cmp x2, #7
    b.lo 9f
    ldrb w3, [x0]
    cmp w3, #'<'
    b.eq 1f
    cmp w3, #'='
    b.eq 1f
    cmp w3, #'>'
    b.eq 1f
    cmp w3, #'|'
    b.ne 9f
1:  mov x4, #1
2:  ldrb w5, [x0, x4]
    cmp w5, w3
    b.ne 9f
    add x4, x4, #1
    cmp x4, #7
    b.lo 2b
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// ex_scan_line(x0=p, x1=end, x2=STR* id_out, x3=uint64_t* flags_out) -> x0 (0 ok, NOT_MINE err)
// flags_out: bit 0 = status is "tombstone" (ASCII case-insensitive), bit 1 = wisp (ephemeral:true or "-wisp-" in id).
.p2align 2
ex_scan_line:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x20, x1                     // end
    mov x21, x2                     // id_out
    mov x22, x3                     // flags_out
    stp xzr, xzr, [x21]
    str xzr, [x22]
    mov x23, #0                     // seen_id (0 or 1)
    mov x24, #0                     // flags

    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'{'
    b.ne .Lsl_err
    add x0, x19, #1
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'}'
    b.eq .Lsl_err                   // empty object lacks "id"

.Lsl_kv:
    // Fast inline unescaped key scan via k_plain (rejects escaped keys)
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err
    add x25, x19, #1                // key.p
    mov x0, x25
    sub x1, x20, x25
    bl SYM(k_plain)
    mov x26, x0                     // key.n
    add x19, x25, x26
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err                   // escaped key or control byte -> NOT_MINE
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #':'
    b.eq .Lsl_colon_ok
    mov x0, x19
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #':'
    b.ne .Lsl_err
.Lsl_colon_ok:
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #32
    b.hi .Lsl_val_ok
    mov x0, x19
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsl_err
.Lsl_val_ok:

    // Match "id" (2), "status" (6), "ephemeral" (9)
    cmp x26, #2
    b.eq .Lsl_k2
    cmp x26, #6
    b.eq .Lsl_k6
    cmp x26, #9
    b.eq .Lsl_k9
    b .Lsl_kskip

.Lsl_k2:
    ldrb w9, [x25]
    cmp w9, #'i'
    b.ne .Lsl_kskip
    ldrb w9, [x25, #1]
    cmp w9, #'d'
    b.ne .Lsl_kskip
    cbnz x23, .Lsl_err              // duplicate "id"
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err
    add x25, x19, #1                // id.p
    mov x0, x25
    sub x1, x20, x25
    bl SYM(k_plain)
    mov x26, x0                     // id.n
    cbz x26, .Lsl_err               // empty id -> NOT_MINE
    add x19, x25, x26
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err                   // escaped id or control -> NOT_MINE
    add x19, x19, #1
    stp x25, x26, [x21]
    mov x23, #1
    mov x0, x25
    mov x1, x26
    bl ex_has_wisp
    cbz x0, .Lsl_next
    orr x24, x24, #2                // wisp
    b .Lsl_next

.Lsl_k6:
    mov x0, x25
    ADDR x1, ex_s_status
    mov x2, #6
    bl ex_bytes_eq
    cbz x0, .Lsl_kskip
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err
    add x25, x19, #1                // status.p
    mov x0, x25
    sub x1, x20, x25
    bl SYM(k_plain)
    mov x26, x0                     // status.n
    add x19, x25, x26
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_err                   // escaped status -> NOT_MINE
    add x19, x19, #1
    cmp x26, #9
    b.ne .Lsl_next
    // Case-insensitive ASCII compare with "tombstone"
    ADDR x9, ex_s_tombstone
    mov x10, #0
.Lsl_tomb_c:
    ldrb w11, [x25, x10]
    orr w11, w11, #0x20
    ldrb w12, [x9, x10]
    cmp w11, w12
    b.ne .Lsl_next
    add x10, x10, #1
    cmp x10, #9
    b.lo .Lsl_tomb_c
    orr x24, x24, #1                // tombstone
    b .Lsl_next

.Lsl_k9:
    mov x0, x25
    ADDR x1, ex_s_ephemeral
    mov x2, #9
    bl ex_bytes_eq
    cbz x0, .Lsl_kskip
    mov x0, x19
    mov x1, x20
    bl ex_parse_bool
    cbz x0, .Lsl_err
    mov x19, x0
    cbz x1, .Lsl_next
    orr x24, x24, #2                // wisp
    b .Lsl_next

.Lsl_kskip:
    // Fast path for plain strings & simple non-negative integers in compact JSON
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne .Lsl_kskip_num
    add x0, x19, #1
    sub x1, x20, x0
    bl SYM(k_plain)
    add x10, x19, #1
    add x10, x10, x0
    cmp x10, x20
    b.hs .Lsl_err
    ldrb w9, [x10]
    cmp w9, #'"'
    b.ne .Lsl_kskip_slow
    add x19, x10, #1
    b .Lsl_next
.Lsl_kskip_num:
    cmp w9, #'0'
    b.eq .Lsl_kskip_z
    sub w10, w9, #'1'
    cmp w10, #8
    b.hi .Lsl_kskip_slow
    add x10, x19, #1
.Lsl_kskip_d:
    cmp x10, x20
    b.hs .Lsl_kskip_slow
    ldrb w9, [x10]
    sub w11, w9, #'0'
    cmp w11, #9
    b.ls .Lsl_kskip_da
    cmp w9, #','
    b.eq .Lsl_kskip_dok
    cmp w9, #'}'
    b.ne .Lsl_kskip_slow
.Lsl_kskip_dok:
    sub x11, x10, x19
    cmp x11, #300
    b.hi .Lsl_err
    mov x19, x10
    b .Lsl_next
.Lsl_kskip_da:
    add x10, x10, #1
    b .Lsl_kskip_d
.Lsl_kskip_z:
    add x10, x19, #1
    cmp x10, x20
    b.hs .Lsl_kskip_slow
    ldrb w9, [x10]
    cmp w9, #','
    b.eq .Lsl_kskip_dok
    cmp w9, #'}'
    b.eq .Lsl_kskip_dok
.Lsl_kskip_slow:
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl ex_skip_value
    cbz x0, .Lsl_err
    mov x19, x0

.Lsl_next:
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lsl_more
    cmp w9, #'}'
    b.eq .Lsl_close
    mov x0, x19
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #','
    b.eq .Lsl_more
    cmp w9, #'}'
    b.ne .Lsl_err
.Lsl_close:
    add x19, x19, #1
    cmp x19, x20
    b.eq .Lsl_done
    mov x0, x19
    mov x1, x20
    bl ex_skip_ws
    cmp x0, x20                     // trailing bytes after '}'
    b.ne .Lsl_err
.Lsl_done:
    cbz x23, .Lsl_err               // missing "id"
    str x24, [x22]
    mov x0, #0
    b .Lsl_ret

.Lsl_more:
    add x19, x19, #1
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #32
    b.hi .Lsl_kv
    mov x0, x19
    mov x1, x20
    bl ex_skip_ws
    mov x19, x0
    b .Lsl_kv

.Lsl_err:
    mov x0, #NOT_MINE
.Lsl_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// int64_t export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out)
// Returns 0 on success (with *out populated from arena), or NOT_MINE (-1) if unhandled/invalid.
// ============================================================================
// Stack layout for export_file (208 bytes):
//   [sp, #96]  = const STR *old
//   [sp, #104] = const ISSUE *const *changed
//   [sp, #112] = uint64_t count
//   [sp, #120] = STR *out
//   [sp, #128] = CH_REC *ch_recs
//   [sp, #136] = uint32_t *ch_hash
//   [sp, #144] = uint64_t ch_mask
//   [sp, #152] = uint64_t need_sort (0 or 1)
//   [sp, #160] = LINE_REC *recs
//   [sp, #168] = uint64_t rec_cnt
//   [sp, #176] = uint32_t *old_hash
//   [sp, #184] = uint64_t old_mask
//   [sp, #192..207] = scratch STR (id_out)
//   [sp, #208] = scratch flags_out (frame size 224)
FN(export_file)
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    cbz x3, .Lef_fail
    stp xzr, xzr, [x3]
    str x0, [sp, #96]               // old
    str x1, [sp, #104]              // changed
    str x2, [sp, #112]              // count
    str x3, [sp, #120]              // out
    stp xzr, xzr, [sp, #128]        // ch_recs, ch_hash
    stp xzr, xzr, [sp, #144]        // ch_mask, need_sort
    stp xzr, xzr, [sp, #160]        // recs, rec_cnt
    stp xzr, xzr, [sp, #176]        // old_hash, old_mask

    mov x19, x2                     // count
    cbz x19, .Lef_old_stage
    cbz x1, .Lef_fail

    // ---- Stage 1: serialize every changed[i] and hash its id ----
    mov x9, #CH_SIZE
    mul x0, x19, x9
    bl SYM(arena_alloc)
    str x0, [sp, #128]              // ch_recs

    // Allocate ch_hash: next_pow2(max(16, count * 2)) * 4
    lsl x9, x19, #1
    mov x20, #16
.Lef_ch_pow2:
    cmp x20, x9
    b.hs .Lef_ch_pow2_d
    lsl x20, x20, #1
    b .Lef_ch_pow2
.Lef_ch_pow2_d:
    sub x9, x20, #1
    str x9, [sp, #144]              // ch_mask
    lsl x0, x20, #2
    bl SYM(arena_alloc)
    str x0, [sp, #136]              // ch_hash

    mov x20, #0                     // i = 0..count-1
.Lef_ch_loop:
    ldr x21, [sp, #104]             // changed
    ldr x22, [x21, x20, lsl #3]     // const ISSUE *iss
    cbz x22, .Lef_fail

    // Save CTX_OUT_LEN, run export_line(iss), copy result into arena, restore CTX_OUT_LEN
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]
    mov x0, x22
    bl SYM(export_line)
    cbnz x0, .Lef_fail
    ldr x25, [x23, #CTX_OUT_LEN]
    str x24, [x23, #CTX_OUT_LEN]    // restore out buffer length
    sub x26, x25, x24               // line_len
    ldr x27, [x23, #CTX_OUT_PTR]
    add x27, x27, x24               // src
    mov x0, x26
    bl SYM(arena_alloc)
    mov x28, x0                     // dst
    mov x1, x27
    mov x2, x26
    bl ex_memcpy

    // Fill CH_REC[i]
    ldr x9, [sp, #128]
    mov x10, #CH_SIZE
    madd x23, x20, x10, x9          // CH_REC *cr
    stp x28, x26, [x23, #CH_LINE]
    str xzr, [x23, #CH_MATCHED]

    // Unescaped id -> CH_ID
    mov x0, x22
    mov x1, #I_ID
    add x2, x23, #CH_ID
    bl ex_issue_str
    cbnz x0, .Lef_fail

    // Check if changed[i] is a tombstone -> need_sort = 1
    mov x0, x22
    mov x1, #I_STATUS
    add x2, sp, #192
    bl ex_issue_str
    cbnz x0, .Lef_fail
    ldp x0, x1, [sp, #192]
    cmp x1, #9
    b.ne .Lef_ch_ins
    ADDR x1, ex_s_tombstone
    mov x2, #9
    bl ex_bytes_eq
    cbz x0, .Lef_ch_ins
    mov x9, #1
    str x9, [sp, #152]              // need_sort = 1

.Lef_ch_ins:
    // Insert i into ch_hash, rejecting duplicate id in changed[]
    ldp x0, x1, [x23, #CH_ID]
    bl SYM(k_hash)
    ldr x24, [sp, #144]             // ch_mask
    ldr x25, [sp, #136]             // ch_hash
    ldr x26, [sp, #128]             // ch_recs
    and x27, x0, x24                // slot
.Lef_ch_hl:
    ldr w9, [x25, x27, lsl #2]
    cbz w9, .Lef_ch_hs
    sub x9, x9, #1
    mov x10, #CH_SIZE
    madd x10, x9, x10, x26
    ldp x0, x11, [x10, #CH_ID]
    ldp x1, x12, [x23, #CH_ID]
    cmp x11, x12
    b.ne .Lef_ch_hn
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, .Lef_fail              // duplicate id in changed[]
.Lef_ch_hn:
    add x27, x27, #1
    and x27, x27, x24
    b .Lef_ch_hl
.Lef_ch_hs:
    add w9, w20, #1
    str w9, [x25, x27, lsl #2]

    add x20, x20, #1
    cmp x20, x19
    b.lo .Lef_ch_loop

    // ---- Stage 2: check old file ----
.Lef_old_stage:
    ldr x9, [sp, #96]               // old
    cbz x9, .Lef_no_old
    ldp x19, x20, [x9]              // old->p, old->n
    cbz x20, .Lef_no_old
    cbz x19, .Lef_fail

    // Validate UTF-8 over whole old file
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, .Lef_fail

    // Count non-empty lines with SIMD k_line
    add x21, x19, x20               // old_end
    mov x22, x19                    // cur
    mov x23, #0                     // nlines
.Lef_cnt_l:
    cmp x22, x21
    b.hs .Lef_cnt_d
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    cbz x0, .Lef_cnt_a
    add x23, x23, #1
.Lef_cnt_a:
    add x22, x22, x0
    cmp x22, x21
    b.hs .Lef_cnt_d
    add x22, x22, #1
    b .Lef_cnt_l
.Lef_cnt_d:
    mov x9, #(1 << 24)
    cmp x23, x9
    b.hi .Lef_fail

    // Allocate LINE_REC[nlines + count]
    ldr x9, [sp, #112]              // count
    add x10, x23, x9
    cbz x10, .Lef_ok_empty
    lsl x0, x10, #5                 // * LR_SIZE (32)
    bl SYM(arena_alloc)
    str x0, [sp, #160]              // recs

    // Allocate old_hash: next_pow2(max(16, nlines * 2)) * 4
    lsl x9, x23, #1
    mov x24, #16
.Lef_oh_pow2:
    cmp x24, x9
    b.hs .Lef_oh_pow2_d
    lsl x24, x24, #1
    b .Lef_oh_pow2
.Lef_oh_pow2_d:
    sub x9, x24, #1
    str x9, [sp, #184]              // old_mask
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [sp, #176]              // old_hash

    // ---- Stage 3: scan every line of old ----
    mov x22, x19                    // cur
.Lef_scan_l:
    cmp x22, x21
    b.hs .Lef_append_new
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    add x23, x22, x0                // raw_end
    mov x24, x23                    // next_cur
    cmp x24, x21
    b.hs .Lef_no_nl
    add x24, x24, #1
.Lef_no_nl:
    // Check conflict markers before stripping
    mov x0, x22
    mov x1, x23
    bl ex_is_conflict
    cbnz x0, .Lef_fail

    // Strip trailing '\r'
.Lef_strip_cr:
    cmp x23, x22
    b.ls .Lef_scan_next
    ldrb w9, [x23, #-1]
    cmp w9, #13
    b.ne .Lef_chk_blank
    sub x23, x23, #1
    b .Lef_strip_cr

.Lef_chk_blank:
    // Drop blank line (all Unicode whitespace per skip_white)
    mov x0, x22
    mov x1, x23
    bl SYM(skip_white)
    cmp x0, x23
    b.hs .Lef_scan_next

    // Strict JSON object scan: extract id & tombstone/wisp flags
    mov x0, x22
    mov x1, x23
    add x2, sp, #192                // id_out
    add x3, sp, #208                // flags_out
    bl ex_scan_line
    cbnz x0, .Lef_fail

    // If non-wisp tombstone, force sort by id (S12.7)
    ldr x9, [sp, #208]
    and x9, x9, #3
    cmp x9, #1                      // bit 0 set (tombstone) && bit 1 clear (!wisp)
    b.ne .Lef_old_ins
    mov x10, #1
    str x10, [sp, #152]

.Lef_old_ins:
    // Check duplicate id in old via old_hash
    ldp x0, x1, [sp, #192]
    bl SYM(k_hash)
    mov x25, x0                     // save hash
    ldr x26, [sp, #184]             // old_mask
    ldr x27, [sp, #176]             // old_hash
    ldr x28, [sp, #160]             // recs
    and x20, x25, x26               // slot
.Lef_oh_l:
    ldr w9, [x27, x20, lsl #2]
    cbz w9, .Lef_oh_s
    sub x9, x9, #1
    add x10, x28, x9, lsl #5
    ldp x0, x11, [x10, #LR_ID]
    ldp x1, x12, [sp, #192]
    cmp x11, x12
    b.ne .Lef_oh_n
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, .Lef_fail              // duplicate id in old file!
.Lef_oh_n:
    add x20, x20, #1
    and x20, x20, x26
    b .Lef_oh_l
.Lef_oh_s:
    ldr x19, [sp, #168]             // rec_cnt
    add w9, w19, #1
    str w9, [x27, x20, lsl #2]

    // Store LR_ID and default verbatim LR_LINE = {cur, line_end - cur}
    add x26, x28, x19, lsl #5       // LINE_REC *lr
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x26, #LR_ID]
    sub x11, x23, x22
    stp x22, x11, [x26, #LR_LINE]

    // Look up id in ch_hash (if count > 0)
    ldr x27, [sp, #136]             // ch_hash
    cbz x27, .Lef_rec_inc
    ldr x28, [sp, #144]             // ch_mask
    ldr x20, [sp, #128]             // ch_recs
    and x25, x25, x28               // slot
.Lef_cl_l:
    ldr w9, [x27, x25, lsl #2]
    cbz w9, .Lef_rec_inc
    sub x9, x9, #1
    mov x10, #CH_SIZE
    madd x10, x9, x10, x20          // CH_REC *cr
    ldp x0, x11, [x10, #CH_ID]
    ldp x1, x12, [sp, #192]
    cmp x11, x12
    b.ne .Lef_cl_n
    mov x2, x11
    bl SYM(k_equal)
    cbz x0, .Lef_cl_n
    // Matched changed[ci]! Replace LR_LINE and mark CH_MATCHED = 1
    ldr w9, [x27, x25, lsl #2]
    sub x9, x9, #1
    mov x10, #CH_SIZE
    madd x10, x9, x10, x20
    mov x11, #1
    str x11, [x10, #CH_MATCHED]
    ldp x11, x12, [x10, #CH_LINE]
    stp x11, x12, [x26, #LR_LINE]
    b .Lef_rec_inc
.Lef_cl_n:
    add x25, x25, #1
    and x25, x25, x28
    b .Lef_cl_l

.Lef_rec_inc:
    add x19, x19, #1
    str x19, [sp, #168]

.Lef_scan_next:
    mov x22, x24
    b .Lef_scan_l

.Lef_no_old:
    // No old file (or empty): emit all changed[] sorted by id
    ldr x19, [sp, #112]             // count
    cbz x19, .Lef_ok_empty
    lsl x0, x19, #5
    bl SYM(arena_alloc)
    str x0, [sp, #160]
    mov x9, #1
    str x9, [sp, #152]              // need_sort = 1

    // ---- Stage 4: append any unmatched changed[] items (new issues -> need_sort = 1) ----
.Lef_append_new:
    ldr x19, [sp, #112]             // count
    cbz x19, .Lef_emit_stage
    ldr x20, [sp, #128]             // ch_recs
    ldr x21, [sp, #160]             // recs
    ldr x22, [sp, #168]             // rec_cnt
    mov x23, #0                     // ci
.Lef_app_l:
    mov x9, #CH_SIZE
    madd x24, x23, x9, x20
    ldr x9, [x24, #CH_MATCHED]
    cbnz x9, .Lef_app_n
    add x25, x21, x22, lsl #5
    ldp x9, x10, [x24, #CH_ID]
    stp x9, x10, [x25, #LR_ID]
    ldp x9, x10, [x24, #CH_LINE]
    stp x9, x10, [x25, #LR_LINE]
    add x22, x22, #1
    mov x9, #1
    str x9, [sp, #152]              // new issue -> canonical id-sorted order
.Lef_app_n:
    add x23, x23, #1
    cmp x23, x19
    b.lo .Lef_app_l
    str x22, [sp, #168]

    // ---- Stage 5: sort if needed, then materialize output into arena ----
.Lef_emit_stage:
    ldr x19, [sp, #168]             // rec_cnt
    cbz x19, .Lef_ok_empty
    ldr x20, [sp, #160]             // recs
    ldr x21, [sp, #152]             // need_sort

    // Compute total output bytes = sum(rec[i].line.n + 1)
    mov x22, #0                     // total_bytes
    mov x9, #0
.Lef_sum_l:
    add x10, x20, x9, lsl #5
    ldr x11, [x10, #(LR_LINE + 8)]
    add x22, x22, x11
    add x22, x22, #1                // '\n'
    add x9, x9, #1
    cmp x9, x19
    b.lo .Lef_sum_l

    cbz x21, .Lef_copy_inplace
    cmp x19, #1
    b.ls .Lef_copy_inplace

    // Check if already sorted by id before allocating pointer array
    mov x23, #0
    sub x24, x19, #1
.Lef_chk_ord:
    add x0, x20, x23, lsl #5
    add x1, x0, #LR_SIZE
    bl SYM(k_compare)
    cmp x0, #0
    b.gt .Lef_do_sort
    add x23, x23, #1
    cmp x23, x24
    b.lo .Lef_chk_ord
    b .Lef_copy_inplace

.Lef_do_sort:
    lsl x0, x19, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // LINE_REC **ptrs
    mov x9, #0
.Lef_fill_p:
    add x10, x20, x9, lsl #5
    str x10, [x23, x9, lsl #3]
    add x9, x9, #1
    cmp x9, x19
    b.lo .Lef_fill_p
    mov x0, x23
    mov x1, x19
    ADDR x2, ex_cmp_linerec
    bl ex_mergesort

    // Materialize in sorted pointer order
    mov x0, x22
    bl SYM(arena_alloc)
    mov x24, x0                     // buf start
    mov x25, x0                     // dst cursor
    mov x26, #0
.Lef_cp_s:
    ldr x27, [x23, x26, lsl #3]
    ldp x1, x2, [x27, #LR_LINE]
    mov x0, x25
    add x25, x25, x2
    bl ex_memcpy
    mov w9, #10
    strb w9, [x25], #1
    add x26, x26, #1
    cmp x26, x19
    b.lo .Lef_cp_s
    b .Lef_store_out

.Lef_copy_inplace:
    mov x0, x22
    bl SYM(arena_alloc)
    mov x24, x0                     // buf start
    mov x25, x0                     // dst cursor
    mov x26, #0
.Lef_cp_i:
    add x27, x20, x26, lsl #5
    ldp x1, x2, [x27, #LR_LINE]
    mov x0, x25
    add x25, x25, x2
    bl ex_memcpy
    mov w9, #10
    strb w9, [x25], #1
    add x26, x26, #1
    cmp x26, x19
    b.lo .Lef_cp_i

.Lef_store_out:
    ldr x9, [sp, #120]              // out
    stp x24, x22, [x9]
.Lef_ok_empty:
    mov x0, #0
    b .Lef_ret

.Lef_fail:
    mov x0, #NOT_MINE
.Lef_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret
END(export_file)

NOTE_STACK
