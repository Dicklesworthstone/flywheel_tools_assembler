// export.S (arm64): issues.jsonl as br 0.7.6 writes it (SPEC.md S12.7, S12.8; Write.antt; src/sync/mod.rs).
// export_line(const ISSUE *): one issue as a JSONL line (without trailing '\n'), appended via out_*. 0 or NOT_MINE.
// export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out): old file with changed lines anew,
// in br's order (in place when all changed ids exist and no non-wisp tombstone is present, else sorted by id as bytes).
#include "asm.h"
#include "layout.h"
#include "db.h"
#include "page.h"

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
#define EF_BYPASS    11     // optional close_metadata bypass JSON fragment
#define EF_END       12

// EXPORT_BYPASS (32 bytes, shift 5): one close_metadata row with bypassed_policy==1
#define EXB_ID       0      // STR (16)
#define EXB_EXTRA    16     // STR (16)
#define EXB_SIZE     32

// JSONV constants (matching api.h & jsonv.S)
#define EX_JV_STR    5
#define EX_JV_ARRAY  6
#define EX_JV_SIZE   24
#define EX_JERR_SIZE 32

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
    EX_FIELD EF_BYPASS,   0,                     ""
    EX_FIELD EF_DATE_OPT, I_DUE_AT,              ",\"due_at\":"
    EX_FIELD EF_DATE_OPT, I_DEFER_UNTIL,         ",\"defer_until\":"
    EX_FIELD EF_GIVEN,    I_EXTERNAL_REF,        ",\"external_ref\":"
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
TEXT_LIT ex_lit_nl,         "\n"
TEXT_LIT ex_lit_rbrack,     "]"
TEXT_LIT ex_lit_rbrace,     "}"
TEXT_LIT ex_lit_dot,        "."
TEXT_LIT ex_lit_true,       "true"
TEXT_LIT ex_lit_import,     "import"
TEXT_LIT ex_lit_empty_obj,  "{}"
TEXT_LIT ex_lit_labels,     ",\"labels\":["
TEXT_LIT ex_lit_deps,       ",\"dependencies\":["
TEXT_LIT ex_lit_cmts,       ",\"comments\":["
TEXT_LIT ex_lit_byp_pol,    ",\"bypassed_policy\":true"
TEXT_LIT ex_lit_byp_reason, ",\"bypass_reason\":"
TEXT_LIT ex_lit_byp_gates,  ",\"policy_gates_fired\":["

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
// close_metadata bypass audit export (shared by export_file_db, export_line_db, cmd_sync)
// ============================================================================

// ex_format_bypass(x0 = const DB_VAL vals[7], x1 = STR *out) -> x0 (0 ok, NOT_MINE err)
// Formats ',"bypassed_policy":true[,"bypass_reason":...][,"policy_gates_fired":[...]]' into arena when col 4 == 1.
.p2align 2
ex_format_bypass:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]   = JSONV (24 bytes)
    // [sp, #96..127]  = JSONV_ERR (32 bytes)
    mov x19, x0                     // vals
    mov x20, x1                     // out
    stp xzr, xzr, [x20]

    // Only bypassed_policy == INT(1)
    ldr x9, [x19, #(4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Lfb_ok
    ldr x9, [x19, #(4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne .Lfb_ok

    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    ADDR x0, ex_lit_byp_pol
    mov x1, #ex_lit_byp_pol_len
    bl SYM(out_bytes)

    // col 5: bypass_reason (TEXT, emitted even when empty "")
    ldr x9, [x19, #(5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lfb_gates
    ADDR x0, ex_lit_byp_reason
    mov x1, #ex_lit_byp_reason_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #(5 * DV_SIZE + DV_PTR)]
    bl SYM(out_quoted)

.Lfb_gates:
    // col 6: policy_gates_fired (TEXT -> valid JSON array of strings, matching store.rt::close_fragment)
    ldr x9, [x19, #(6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lfb_finish
    ldp x0, x1, [x19, #(6 * DV_SIZE + DV_PTR)]
    add x2, sp, #64
    add x3, sp, #96
    bl SYM(jsonv_parse)
    cbnz x0, .Lfb_finish
    ldr x9, [sp, #64]               // jv.kind
    cmp x9, #EX_JV_ARRAY
    b.ne .Lfb_finish
    ldp x23, x24, [sp, #72]         // elems (JSONV *), count
    mov x9, #0
.Lfb_chk_strs:
    cmp x9, x24
    b.hs .Lfb_emit_gates
    mov x10, #EX_JV_SIZE
    madd x10, x9, x10, x23
    ldr x11, [x10]
    cmp x11, #EX_JV_STR
    b.ne .Lfb_finish                // non-string element -> omit policy_gates_fired
    add x9, x9, #1
    b .Lfb_chk_strs

.Lfb_emit_gates:
    ADDR x0, ex_lit_byp_gates
    mov x1, #ex_lit_byp_gates_len
    bl SYM(out_bytes)
    mov x19, #0                     // reuse x19 as loop idx
.Lfb_gl:
    cmp x19, x24
    b.hs .Lfb_gd
    cbz x19, .Lfb_g1
    ADDR x0, ex_lit_comma
    mov x1, #1
    bl SYM(out_bytes)
.Lfb_g1:
    mov x10, #EX_JV_SIZE
    madd x10, x19, x10, x23
    ldp x0, x1, [x10, #8]           // JV_STR a=p, b=n
    bl SYM(out_quoted)
    add x19, x19, #1
    b .Lfb_gl
.Lfb_gd:
    ADDR x0, ex_lit_rbrack
    mov x1, #1
    bl SYM(out_bytes)

.Lfb_finish:
    ldr x9, [x21, #CTX_OUT_LEN]
    sub x23, x9, x22                // extra_len
    str x22, [x21, #CTX_OUT_LEN]
    add x0, x23, #1
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x21, #CTX_OUT_PTR]
    add x1, x1, x22
    mov x2, x23
    bl ex_memcpy
    stp x24, x23, [x20]
.Lfb_ok:
    mov x0, #0
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ex_bypass_walk_cb(x0 = const DB_ROW *row, x1 = { EXPORT_BYPASS *ptr, u64 cnt, u64 cap } *acc) -> 0 or NOT_MINE
.p2align 2
ex_bypass_walk_cb:
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..231]  = DB_VAL[7] (168B)
    // [sp, #240..255] = STR extra
    mov x19, x1                     // acc
    add x1, sp, #64
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .Lbw_ok
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Lbw_ok
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne .Lbw_ok
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lbw_fail

    // Copy id into arena
    ldp x20, x21, [sp, #(64 + 0 * DV_SIZE + DV_PTR)]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // id_copy
    mov x1, x20
    mov x2, x21
    bl ex_memcpy

    add x0, sp, #64
    add x1, sp, #240
    bl ex_format_bypass
    cbnz x0, .Lbw_fail

    // Append to acc
    ldp x9, x10, [x19, #0]          // ptr, cnt
    ldr x11, [x19, #16]             // cap
    cmp x10, x11
    b.lo .Lbw_store
    lsl x11, x11, #1
    mov x12, #8
    cmp x11, x12
    csel x11, x11, x12, hs
    str x11, [x19, #16]
    lsl x0, x11, #5                 // * 32
    bl SYM(arena_alloc)
    mov x23, x0
    ldr x1, [x19, #0]
    ldr x2, [x19, #8]
    lsl x2, x2, #5
    bl ex_memcpy
    str x23, [x19, #0]
    mov x9, x23
    ldr x10, [x19, #8]
.Lbw_store:
    add x11, x9, x10, lsl #5
    stp x22, x21, [x11, #EXB_ID]
    ldp x12, x13, [sp, #240]
    stp x12, x13, [x11, #EXB_EXTRA]
    add x10, x10, #1
    str x10, [x19, #8]
.Lbw_ok:
    mov x0, #0
    b .Lbw_ret
.Lbw_fail:
    mov x0, #NOT_MINE
.Lbw_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret

// int64_t export_bypass_load(const DB *db, EXPORT_BYPASS **out, uint64_t *count)
// Loads all close_metadata rows with bypassed_policy == 1 into an arena array. Returns 0 or NOT_MINE.
FN(export_bypass_load)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = { ptr, cnt, cap }
    mov x19, x1                     // out
    mov x20, x2                     // count
    str xzr, [x19]
    str xzr, [x20]
    cbz x0, .Lbl_ok
    ldr w1, [x0, #DB_ROOT_CLOSE_META]
    cbz w1, .Lbl_ok
    stp xzr, xzr, [sp, #32]
    str xzr, [sp, #48]
    ADDR x2, ex_bypass_walk_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, .Lbl_fail
    ldp x9, x10, [sp, #32]
    str x9, [x19]
    str x10, [x20]
.Lbl_ok:
    mov x0, #0
    b .Lbl_ret
.Lbl_fail:
    mov x0, #NOT_MINE
.Lbl_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(export_bypass_load)

// const STR *export_bypass_find(const EXPORT_BYPASS *arr, uint64_t count, const uint8_t *id_p, uint64_t id_n)
// Returns pointer to EXB_EXTRA STR if issue_id is in arr, else 0.
FN(export_bypass_find)
    cbz x1, .Lbf_none
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // count
    mov x21, x2                     // id_p
    mov x22, x3                     // id_n
    mov x23, #0
.Lbf_loop:
    cmp x23, x20
    b.hs .Lbf_ret0
    add x24, x19, x23, lsl #5
    ldp x0, x9, [x24, #EXB_ID]
    cmp x9, x22
    b.ne .Lbf_next
    mov x1, x21
    mov x2, x22
    bl ex_bytes_eq
    cbz x0, .Lbf_next
    add x0, x24, #EXB_EXTRA
    b .Lbf_done
.Lbf_next:
    add x23, x23, #1
    b .Lbf_loop
.Lbf_ret0:
    mov x0, #0
.Lbf_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
.Lbf_none:
    mov x0, #0
    ret
END(export_bypass_find)

// ex_bypass_one_cb(x0 = const DB_ROW *row, x1 = { STR target_id; STR out_extra; } *ctx) -> 0 continue, 1 found, NOT_MINE err
.p2align 2
ex_bypass_one_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..215] = DB_VAL[7] (168B)
    mov x19, x1
    add x1, sp, #48
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, .Lbo_cont
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne .Lbo_cont
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne .Lbo_cont
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne .Lbo_fail
    ldp x0, x9, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    ldp x1, x10, [x19, #0]
    cmp x9, x10
    b.ne .Lbo_cont
    mov x2, x9
    bl ex_bytes_eq
    cbz x0, .Lbo_cont
    add x0, sp, #48
    add x1, x19, #16
    bl ex_format_bypass
    cbnz x0, .Lbo_fail
    mov x0, #1                      // stop walk
    b .Lbo_ret
.Lbo_cont:
    mov x0, #0
    b .Lbo_ret
.Lbo_fail:
    mov x0, #NOT_MINE
.Lbo_ret:
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// void export_pager_view(const DB *db, const PAGER *pager, DB *view_out)
// Builds a read-only DB view overlaying all dirty pages of `pager` on top of `db`.
FN(export_pager_view)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // pager
    mov x21, x2                     // view_out
    mov x0, x21
    mov x1, x19
    mov x2, #DB_SIZE
    bl ex_memcpy
    cbz x20, .Lpv_ret
    ldr w22, [x20, #PG_PAGE_COUNT]  // cur_pc
    str x22, [x21, #DB_PAGE_COUNT]
    add x0, x22, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x21, #DB_WAL_TABLE]
    // Copy committed db->wal_table[1..min(db->page_count, cur_pc)]
    ldr x9, [x19, #DB_WAL_TABLE]
    cbz x9, 2f
    ldr x10, [x19, #DB_PAGE_COUNT]
    cmp x10, x22
    csel x10, x22, x10, hi
    mov x11, #1
1:  cmp x11, x10
    b.hi 2f
    ldr x12, [x9, x11, lsl #3]
    str x12, [x0, x11, lsl #3]
    add x11, x11, #1
    b 1b
2:  // Overlay pager->dirty[0..ndirty-1]
    ldr w9, [x20, #PG_NDIRTY]
    ldr x10, [x20, #PG_DIRTY]
    ldr x11, [x20, #PG_PAGES]
    mov x12, #0
3:  cmp x12, x9
    b.hs .Lpv_ret
    ldr w13, [x10, x12, lsl #2]     // pgno
    cbz w13, 4f
    cmp x13, x22
    b.hi 4f
    ldr x14, [x11, x13, lsl #3]
    str x14, [x0, x13, lsl #3]
4:  add x12, x12, #1
    b 3b
.Lpv_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(export_pager_view)

// ============================================================================
// int64_t export_line(const ISSUE *issue)
// int64_t export_line_db(const ISSUE *issue, const DB *db)
// int64_t export_line_extra(const ISSUE *issue, const STR *extra)
// Appends one JSONL line (without trailing '\n') to out_*. Returns 0 or NOT_MINE.
// On NOT_MINE, restores CTX_OUT_LEN so nothing partial remains in out_.
// ============================================================================
FN(export_line)
    cbz x0, 1f
    ldr x9, [x0, #I_BYPASS]         // an issue of a line has it with itself
    cbnz x9, 2f
1:  mov x1, #0
    b SYM(export_line_extra)
2:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR
    mov x19, x0
    mov x0, x9
    add x1, sp, #32
    bl ex_format_bypass
    cbnz x0, 3f
    mov x0, x19
    add x1, sp, #32
    bl SYM(export_line_extra)
3:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(export_line)

FN(bypass_text)
    b ex_format_bypass
END(bypass_text)

FN(export_line_db)
    cbz x1, 1f
    ldr w9, [x1, #DB_ROOT_CLOSE_META]
    cbnz w9, 2f
1:  mov x1, #0
    b SYM(export_line_extra)
2:  stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR target_id
    // [sp, #48..63] = STR out_extra
    mov x19, x0                     // issue
    mov x20, x1                     // db
    cbz x19, 9f
    stp xzr, xzr, [sp, #48]
    mov x0, x19
    mov x1, #I_ID
    add x2, sp, #32
    bl ex_issue_str
    cbnz x0, 9f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_CLOSE_META]
    ADDR x2, ex_bypass_one_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    mov x0, x19
    add x1, sp, #48
    bl SYM(export_line_extra)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(export_line_db)

FN(export_line_extra)
    stp x29, x30, [sp, #-176]!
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
    //   [sp, #160]      = const STR *extra (bypass JSON fragment, or 0)

    str x1, [sp, #160]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    str x10, [sp, #96]

    cbz x0, .Lel_fail
    mov x19, x0                     // const ISSUE *issue
    bl SYM(unread_line)             // a date that `br` can't read
    cbnz x0, .Lel_fail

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
    cmp w21, #EF_BYPASS
    b.eq .Lel_fld_bypass
    // EF_FLAG
    ldr w9, [x19, #I_BITS]
    tst w9, w22
    b.eq .Lel_fld_next
    bl ex_name
    ADDR x0, ex_lit_true
    mov x1, #4
    bl SYM(out_bytes)
    b .Lel_fld_next

.Lel_fld_bypass:
    ldr x9, [sp, #160]
    cbz x9, .Lel_fld_next
    ldp x0, x1, [x9]
    cbz x1, .Lel_fld_next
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
    ldr x0, [x19, x22]
    mov x9, #(1 << 63)
    cmp x0, x9
    b.eq .Lel_fld_next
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
    ldp x29, x30, [sp], #176
    ret
END(export_line_extra)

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

// int64_t line_id(const uint8_t *p, uint64_t n, STR *id): the id of a line of issues.jsonl, as it stands there. 0 or NOT_MINE
FN(line_id)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x1, x0, x1
    add x3, sp, #16
    bl ex_scan_line
    ldp x29, x30, [sp], #32
    ret
END(line_id)

// ex_escaped(x0=p, x1=end) -> behind the string there, or 0, and what it says in x1 and x2
.p2align 2
ex_escaped:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    bl ex_scan_string
    mov x19, x0
    cbz x0, 9f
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
    // Fast inline unescaped key scan via k_plain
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
    b.eq .Lsl_key_end
    sub x0, x25, #1
    mov x1, x20
    bl ex_escaped
    cbz x0, .Lsl_err
    mov x25, x1
    mov x26, x2
    sub x19, x0, #1
.Lsl_key_end:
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
    add x19, x25, x26
    cmp x19, x20
    b.hs .Lsl_err
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq .Lsl_id_end
    sub x0, x25, #1
    mov x1, x20
    bl ex_escaped
    cbz x0, .Lsl_err
    mov x25, x1
    mov x26, x2
    sub x19, x0, #1
.Lsl_id_end:
    add x19, x19, #1
    cbz x26, .Lsl_err               // empty id -> NOT_MINE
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
    add x10, x25, x26
    cmp x10, x20
    b.hs .Lsl_err
    ldrb w9, [x10]
    cmp w9, #'"'
    b.ne .Lsl_k6_esc
    add x19, x10, #1
    b .Lsl_k6_chk
.Lsl_k6_esc:
    mov x0, x19
    mov x1, x20
    bl ex_escaped
    cbz x0, .Lsl_err
    mov x19, x0
    mov x25, x1
    mov x26, x2
.Lsl_k6_chk:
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
    bl SYM(json_pass)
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

// ---- what `br` certifies before it exports the changed rows alone: the line of each issue in the file is the one that the database has a
// receipt of, in metadata jsonl_row_hashes, {"id":"sha256 of the line",...} sorted by id; and the tombstones
#define RH_ID   0       // STR
#define RH_HEX  16      // const uint8_t *, 64 of them
#define RH_SIZE 24

#define EM_KEY  0       // STR
#define EM_VAL  16      // STR
#define EM_HAS  32      // u64
#define EM_SIZE 48

// fields of export_file_db's frame that ex_tomb_cb reads
#define XF_CH_RECS  128
#define XF_CH_HASH  136 // and the mask behind it
#define XF_SORT     152
#define XF_RECS     160
#define XF_OLD_HASH 176 // and the mask behind it
#define XF_DB       232
#define XF_OMIT     264
#define XF_OMIT_CNT 272
#define XF_SKIP_CERT 280

RODATA
TEXT_LIT ex_mk_rhash, "jsonl_row_hashes"
TEXT_LIT ex_mk_omit,  "import_omitted_ids"
TEXT

// ex_meta_cb(const DB_ROW *, EM_*): 1 at the row of the key, with its value
.p2align 2
ex_meta_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x9, [sp, #(32 + DV_PTR)]
    ldp x1, x2, [x20, #EM_KEY]
    cmp x9, x2
    b.ne 8f
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    stp x9, x10, [x20, #EM_VAL]
    mov x0, #1
    str x0, [x20, #EM_HAS]
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ex_receipts(const DB *db, uint64_t out[2]): the receipts and their number, 0 of them where there are none. 0, or NOT_MINE for a text that
// isn't as `br` writes it
.p2align 2
ex_receipts:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..127] = EM_*
    mov x19, x1
    stp xzr, xzr, [x19]
    ADDR x9, ex_mk_rhash
    mov x10, #ex_mk_rhash_len
    stp x9, x10, [sp, #(80 + EM_KEY)]
    str xzr, [sp, #(80 + EM_HAS)]
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, ex_meta_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    cbz x0, 8f
    ldp x20, x21, [sp, #(80 + EM_VAL)]
    add x21, x20, x21               // its end
    sub x9, x21, x20
    cmp x9, #2
    b.lo 9f
    ldrb w10, [x20], #1
    cmp w10, #'{'
    b.ne 9f
    ldrb w10, [x20]
    cmp w10, #'}'
    b.ne 1f
    cmp x9, #2
    b.ne 9f
    b 8f
1:  lsr x9, x9, #6                  // each takes more than 64 bytes
    add x9, x9, #1
    mov x10, #RH_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    mov x22, x0
    str x0, [x19]
    mov x23, #0                     // how many
2:  mov x9, #RH_SIZE                // "id":"64 digits" and then , or }
    madd x24, x23, x9, x22
    sub x9, x21, x20
    cmp x9, #70
    b.lo 9f
    ldrb w9, [x20], #1
    cmp w9, #'"'
    b.ne 9f
    mov x25, x20
3:  cmp x20, x21
    b.hs 9f
    ldrb w9, [x20]
    cmp w9, #'"'
    b.eq 4f
    cmp w9, #'\\'
    b.eq 9f
    cmp w9, #32
    b.lo 9f
    add x20, x20, #1
    b 3b
4:  sub x9, x20, x25
    cbz x9, 9f
    stp x25, x9, [x24, #RH_ID]
    sub x9, x21, x20
    cmp x9, #69                     // ":" 64 digits, " and one more
    b.lo 9f
    ldrb w9, [x20, #1]
    cmp w9, #':'
    b.ne 9f
    ldrb w9, [x20, #2]
    cmp w9, #'"'
    b.ne 9f
    add x9, x20, #3
    str x9, [x24, #RH_HEX]
    add x20, x20, #67
    ldrb w9, [x20], #1
    cmp w9, #'"'
    b.ne 9f
    cbz x23, 5f
    sub x0, x24, #RH_SIZE           // sorted, and each once
    mov x1, x24
    bl SYM(k_compare)
    tbz x0, #63, 9f
5:  add x23, x23, #1
    ldrb w9, [x20], #1
    cmp w9, #','
    b.eq 2b
    cmp w9, #'}'
    b.ne 9f
    cmp x20, x21
    b.ne 9f
    str x23, [x19, #8]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ex_certify(const RH_* *, uint64_t n, uint64_t place, const LINE_REC *): 0 if the receipt for this line of the file is that of the line as
// it is, else NOT_MINE. The lines are mostly in the order of the receipts, so the one at the same place is the first to look at.
.p2align 2
ex_certify:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..111] = sha256, [sp, #112..175] = in hex
    mov x19, x0
    mov x20, x1
    mov x21, x3
    cmp x2, x1
    b.hs 1f
    mov x9, #RH_SIZE
    madd x22, x2, x9, x19
    mov x0, x22
    add x1, x21, #LR_ID
    bl SYM(k_compare)
    cbz x0, 5f
1:  mov x23, #0
    mov x24, x20
2:  cmp x23, x24
    b.hs 9f
    add x25, x23, x24
    lsr x25, x25, #1
    mov x9, #RH_SIZE
    madd x22, x25, x9, x19
    mov x0, x22
    add x1, x21, #LR_ID
    bl SYM(k_compare)
    cbz x0, 5f
    tbz x0, #63, 3f
    add x23, x25, #1
    b 2b
3:  mov x24, x25
    b 2b
5:  ldp x0, x1, [x21, #LR_LINE]
    cmp x1, #2
    b.lo 9f
    ldrb w9, [x0]                   // `br` hashes it without the blanks around it
    cmp w9, #'{'
    b.ne 9f
    add x9, x0, x1
    ldrb w9, [x9, #-1]
    cmp w9, #'}'
    b.ne 9f
    add x2, sp, #80
    bl SYM(sha256)
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(hex32)
    ldr x0, [x22, #RH_HEX]
    add x1, sp, #112
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ex_is_in(const uint32_t *table, uint64_t mask, const uint8_t *records, uint64_t size, const STR *id): 1 if a record begins with this id
.p2align 2
ex_is_in:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    cbz x0, 8f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    ldp x0, x1, [x23]
    bl SYM(k_hash)
    and x24, x0, x20
1:  ldr w9, [x19, x24, lsl #2]
    cbz w9, 8f
    sub x9, x9, #1
    madd x0, x9, x22, x21
    mov x1, x23
    bl SYM(k_compare)
    cbz x0, 7f
    add x24, x24, #1
    and x24, x24, x20
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ex_tomb_cb(const DB_ROW *entry, the frame of export_file_db): an entry of the index of issues.status, for a tombstone. One that isn't a wisp
// makes `br` write the file sorted by id, and so does one that is past its days, which it takes out. It puts one in that the file misses: that
// one isn't here yet, nor is the taking out.
.p2align 2
// ex_omitted_json(x0 = const DB *db, x1 = {const STR **ptrs, u64 cnt} *out) -> 0 ok, NOT_MINE on invalid metadata.
.p2align 2
ex_omitted_json:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]   = EM_* (48B)
    // [sp, #96..119]  = JSONV (24B)
    // [sp, #128..159] = JSONV_ERR (32B)
    mov x19, x1
    stp xzr, xzr, [x19]
    ADDR x9, ex_mk_omit
    mov x10, #ex_mk_omit_len
    stp x9, x10, [sp, #(48 + EM_KEY)]
    str xzr, [sp, #(48 + EM_HAS)]
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, ex_meta_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    tbnz x0, #63, .Leoj_bad
    cbz x0, .Leoj_ok                // absent -> empty set
    add x0, sp, #(48 + EM_VAL)
    add x1, sp, #96
    bl SYM(omitted_ids_read)
    cbnz x0, .Leoj_bad
    ldp x0, x1, [sp, #(48 + EM_VAL)]
    add x2, sp, #96
    add x3, sp, #128
    bl SYM(jsonv_parse)
    cbnz x0, .Leoj_bad
    ldr x9, [sp, #96]
    cmp x9, #EX_JV_ARRAY
    b.ne .Leoj_bad
    ldp x20, x21, [sp, #104]        // JSONV *arr, count
    cbz x21, .Leoj_ok
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // const STR **ptrs
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    mov x10, #24                    // JSONV_SIZE
    madd x11, x9, x10, x20          // &arr[i]
    ldr x12, [x11, #0]              // kind
    cmp x12, #5                     // JV_STR
    b.ne .Leoj_bad
    ldr x12, [x11, #16]             // str len
    cbz x12, .Leoj_bad
    add x11, x11, #8                // &arr[i].a (STR {p, n})
    str x11, [x22, x9, lsl #3]
    add x9, x9, #1
    b 1b
2:  cmp x21, #1
    b.ls 4f
    mov x0, x22
    mov x1, x21
    ADDR x2, ex_cmp_str
    bl ex_mergesort
    // Verify unique entries
    mov x20, #0
    sub x12, x21, #1
3:  cmp x20, x12
    b.hs 4f
    ldr x0, [x22, x20, lsl #3]
    add x9, x20, #1
    ldr x1, [x22, x9, lsl #3]
    bl SYM(k_compare)
    cbz x0, .Leoj_bad
    add x20, x20, #1
    sub x12, x21, #1
    b 3b
4:  stp x22, x21, [x19]
.Leoj_ok:
    mov x0, #0
    b .Leoj_ret
.Leoj_bad:
    mov x0, #NOT_MINE
.Leoj_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ex_omitted_has(x0 = const STR **ptrs, x1 = cnt, x2 = const STR *id) -> 1 if found, else 0.
.p2align 2
ex_omitted_has:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ptrs
    mov x20, #0                     // lo
    mov x21, x1                     // hi
    mov x22, x2                     // id
1:  cmp x20, x21
    b.hs 8f
    add x23, x20, x21
    lsr x23, x23, #1                // mid
    ldr x0, [x19, x23, lsl #3]
    mov x1, x22
    bl SYM(k_compare)
    cbz x0, 7f
    tbz x0, #63, 2f
    add x20, x23, #1
    b 1b
2:  mov x21, x23
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ex_tomb_scan_cb(x0 = const DB_ROW *row, x1 = frame_sp):
// Fallback scan of `issues` table when idx_issues_status is damaged (add_db_page_issues_status).
.p2align 2
ex_tomb_scan_cb:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL, [sp, #56..79] = DB_ROW copy, [sp, #80..95] = STR id, [sp, #96..111] = DATE, [sp, #112] = days
    mov x19, x1                     // frame_sp
    mov x20, x0                     // row
    mov x1, #7                      // status
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    cmp x1, #9
    b.ne 8f
    ADDR x1, ex_s_tombstone
    mov x2, #9
    bl ex_bytes_eq
    cbz x0, 8f
    // Copy *row into [sp, #56] and check same rules as ex_tomb_cb
    ldp x9, x10, [x20]
    ldr x11, [x20, #16]
    stp x9, x10, [sp, #56]
    str x11, [sp, #72]
    add x0, sp, #56
    mov x1, #0                      // id
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    stp x0, x1, [sp, #80]
    ADDR x2, ex_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 8f
    add x0, sp, #56
    mov x1, #33                     // ephemeral
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cbz x9, 1f
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + DV_INT)]
    cbnz x9, 8f
1:  mov x9, #1
    str x9, [x19, #XF_SORT]
    add x0, sp, #112
    bl SYM(setup_retention_days)
    cbz x0, 2f
    ldr x9, [sp, #112]
    cbz x9, 2f
    lsr x10, x9, #20
    cbnz x10, 9f
    add x0, sp, #56
    mov x1, #24
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cbz x9, 2f
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    add x2, sp, #96
    bl SYM(date_read)
    cbnz x0, 9f
    ldr x9, [sp, #112]
    mov x10, #0x5180
    movk x10, #1, lsl #16
    mul x9, x9, x10
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_NOW_SEC]
    sub x10, x10, x9
    ldr x9, [sp, #96]
    cmp x9, x10
    b.le 9f
2:  ldp x0, x1, [x19, #XF_OLD_HASH]
    ldr x2, [x19, #XF_RECS]
    mov x3, #LR_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 8f
    ldp x0, x1, [x19, #XF_CH_HASH]
    ldr x2, [x19, #XF_CH_RECS]
    mov x3, #CH_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 8f
    ldp x0, x1, [x19, #XF_OMIT]
    add x2, sp, #80
    bl ex_omitted_has
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

ex_tomb_cb:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL, [sp, #56..79] = DB_ROW, [sp, #80..95] = STR id, [sp, #96..111] = DATE, [sp, #112] = the days
    mov x19, x1
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x2, [sp, #(32 + DV_INT)]
    ldr x0, [x19, #XF_DB]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    add x3, sp, #56
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #56
    mov x1, #0                      // id
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    stp x0, x1, [sp, #80]
    ADDR x2, ex_s_wisp              // LIKE: great or small letters are the same
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 8f
    add x0, sp, #56
    mov x1, #33                     // ephemeral
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cbz x9, 1f
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + DV_INT)]
    cbnz x9, 8f
1:  mov x9, #1
    str x9, [x19, #XF_SORT]
    add x0, sp, #112
    bl SYM(setup_retention_days)
    cbz x0, 2f
    ldr x9, [sp, #112]
    cbz x9, 2f
    lsr x10, x9, #20
    cbnz x10, 9f
    add x0, sp, #56
    mov x1, #24                     // deleted_at
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cbz x9, 2f                      // without it one stays
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    add x2, sp, #96
    bl SYM(date_read)
    cbnz x0, 9f
    ldr x9, [sp, #112]
    mov x10, #0x5180
    movk x10, #1, lsl #16           // seconds of a day
    mul x9, x9, x10
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_NOW_SEC]
    sub x10, x10, x9
    ldr x9, [sp, #96]
    cmp x9, x10
    b.le 3f
2:  ldp x0, x1, [x19, #XF_OLD_HASH]
    ldr x2, [x19, #XF_RECS]
    mov x3, #LR_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 8f
    ldp x0, x1, [x19, #XF_CH_HASH]
    ldr x2, [x19, #XF_CH_RECS]
    mov x3, #CH_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 8f
    ldp x0, x1, [x19, #XF_OMIT]
    add x2, sp, #80
    bl ex_omitted_has
    cbz x0, 9f
    b 8f
3:  // Expired tombstone: safe no-op (besides XF_SORT=1) if already absent from old, changed, and jsonl_row_hashes
    ldr x9, [x19, #XF_SKIP_CERT]
    cbz x9, 9f
    ldp x0, x1, [x19, #XF_OLD_HASH]
    ldr x2, [x19, #XF_RECS]
    mov x3, #LR_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 9f
    ldp x0, x1, [x19, #XF_CH_HASH]
    ldr x2, [x19, #XF_CH_RECS]
    mov x3, #CH_SIZE
    add x4, sp, #80
    bl ex_is_in
    cbnz x0, 9f
    ldr x0, [x19, #XF_DB]
    add x1, sp, #112                // reuse [sp, #112..127] for { ptrs, cnt }
    bl ex_receipts_json
    cbnz x0, 9f
    ldp x20, x9, [sp, #112]         // ptrs, hi = cnt
    mov x10, #0                     // lo
31: cmp x10, x9
    b.hs 8f                         // absent from receipts too -> already pruned!
    add x11, x10, x9
    lsr x11, x11, #1
    ldr x0, [x20, x11, lsl #3]
    add x1, sp, #80
    stp x9, x10, [sp, #96]
    str x11, [sp, #112]
    bl SYM(k_compare)
    ldp x9, x10, [sp, #96]
    ldr x11, [sp, #112]
    cbz x0, 9f                      // still has receipt -> needs removal -> NOT_MINE
    tbz x0, #63, 32f
    add x10, x11, #1
    b 31b
32: mov x9, x11
    b 31b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ============================================================================
// int64_t export_file(const STR *old, const ISSUE *const *changed, uint64_t count, STR *out)
// int64_t export_file_db(const STR *old, const ISSUE *const *changed, uint64_t count, const DB *db, STR *out)
// Returns 0 on success (with *out populated from arena), or NOT_MINE (-1) if unhandled/invalid.
// With a database, *out is *old itself where no line changes: then `br` doesn't write the file, nor put a copy into .br_history.
// ============================================================================
FN(export_file)
    mov x4, x3
    mov x3, #0
    b SYM(export_file_db)
END(export_file)

FN(export_file_db_certified)
    mov x5, #1
    b ex_file_db_impl
END(export_file_db_certified)

// Stack layout for export_file_db (272 bytes):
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
//   [sp, #208] = scratch flags_out
//   [sp, #216] = EXPORT_BYPASS *byp_arr
//   [sp, #224] = uint64_t byp_cnt
//   [sp, #232] = const DB *db
//   [sp, #240] = the receipts of the lines, #248 = their number, #256 = does a line change?
//   [sp, #264] = the ids that the import left out, #272 = their number
//   [sp, #280] = skip_cert (0 for export_file_db, 1 for export_file_db_certified)
FN(export_file_db)
    mov x5, #0
ex_file_db_impl:
    stp x29, x30, [sp, #-288]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    cbz x4, .Lef_fail
    stp xzr, xzr, [x4]
    str x0, [sp, #96]               // old
    str x1, [sp, #104]              // changed
    str x2, [sp, #112]              // count
    str x4, [sp, #120]              // out
    str x3, [sp, #232]              // db
    str x5, [sp, #XF_SKIP_CERT]
    stp xzr, xzr, [sp, #128]        // ch_recs, ch_hash
    stp xzr, xzr, [sp, #144]        // ch_mask, need_sort
    stp xzr, xzr, [sp, #160]        // recs, rec_cnt
    stp xzr, xzr, [sp, #176]        // old_hash, old_mask
    stp xzr, xzr, [sp, #216]        // byp_arr, byp_cnt
    stp xzr, xzr, [sp, #240]
    str xzr, [sp, #256]
    stp xzr, xzr, [sp, #264]        // XF_OMIT, XF_OMIT_CNT
    cbz x3, .Lef_no_receipts
    cbnz x5, .Lef_no_receipts
    mov x0, x3
    add x1, sp, #240
    bl ex_receipts
    cbnz x0, .Lef_fail
    ldr x1, [sp, #104]
    ldr x2, [sp, #112]
.Lef_no_receipts:

    mov x19, x2                     // count
    cbz x19, .Lef_old_stage
    cbz x1, .Lef_fail

    // Load close_metadata bypass audit rows if db != 0
    ldr x0, [sp, #232]
    cbz x0, .Lef_ch_alloc
    add x1, sp, #216
    add x2, sp, #224
    bl SYM(export_bypass_load)
    cbnz x0, .Lef_fail

.Lef_ch_alloc:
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

    // Fill CH_REC[i].CH_ID first so we can look up close_metadata bypass entry
    ldr x9, [sp, #128]
    mov x10, #CH_SIZE
    madd x23, x20, x10, x9          // CH_REC *cr
    str xzr, [x23, #CH_MATCHED]
    mov x0, x22
    mov x1, #I_ID
    add x2, x23, #CH_ID
    bl ex_issue_str
    cbnz x0, .Lef_fail

    // Lookup bypass extra if any
    mov x28, #0                     // extra ptr
    ldr x9, [sp, #232]
    cbnz x9, 1f
    ldr x0, [x22, #I_BYPASS]        // without a database it's the line's own
    cbz x0, .Lef_ch_ser
    add x1, sp, #192
    bl ex_format_bypass
    cbnz x0, .Lef_fail
    add x28, sp, #192
    b .Lef_ch_ser
1:
    ldr x1, [sp, #224]
    cbz x1, .Lef_ch_ser
    ldr x0, [sp, #216]
    ldp x2, x3, [x23, #CH_ID]
    bl SYM(export_bypass_find)
    mov x28, x0
.Lef_ch_ser:
    // Save CTX_OUT_LEN, run export_line_extra(iss, extra), copy result into arena, restore CTX_OUT_LEN
    ADDR x24, SYM(g_ctx)
    ldr x25, [x24, #CTX_OUT_LEN]
    mov x0, x22
    mov x1, x28
    bl SYM(export_line_extra)
    cbnz x0, .Lef_fail
    ldr x26, [x24, #CTX_OUT_LEN]
    str x25, [x24, #CTX_OUT_LEN]    // restore out buffer length
    sub x26, x26, x25               // line_len
    ldr x27, [x24, #CTX_OUT_PTR]
    add x27, x27, x25               // src
    mov x0, x26
    bl SYM(arena_alloc)
    mov x28, x0                     // dst
    mov x1, x27
    mov x2, x26
    bl ex_memcpy
    stp x28, x26, [x23, #CH_LINE]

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
    ldr x9, [sp, #232]              // of a database, its own tombstones say it
    cbnz x9, .Lef_ch_ins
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
    ldr x10, [sp, #232]
    cbnz x10, .Lef_old_ins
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

    ldr x9, [sp, #232]
    cbz x9, .Lef_certified
    ldr x9, [sp, #XF_SKIP_CERT]
    cbnz x9, .Lef_certified
    ldp x0, x1, [sp, #240]
    mov x2, x19
    mov x3, x26
    bl ex_certify
    cbnz x0, .Lef_fail              // the line isn't the one that the database knows: `br` warns, or marks the file as not imported
.Lef_certified:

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
    ldp x0, x2, [x10, #CH_LINE]
    ldp x1, x12, [x26, #LR_LINE]
    stp x0, x2, [x26, #LR_LINE]
    cmp x2, x12
    b.ne .Lef_line_new
    bl SYM(k_equal)
    cbnz x0, .Lef_rec_inc
.Lef_line_new:
    mov x9, #1
    str x9, [sp, #256]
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
    ldr x0, [sp, #232]
    cbz x0, .Lef_no_tombs
    ldr x9, [sp, #XF_SKIP_CERT]
    cbnz x9, .Lef_chk_tombs
    ldr x9, [sp, #168]              // a line for each receipt
    ldr x10, [sp, #248]
    cmp x9, x10
    b.ne .Lef_fail
.Lef_chk_tombs:
    add x1, sp, #XF_OMIT
    bl ex_omitted_json
    cbnz x0, .Lef_fail
    ldr x0, [sp, #232]
    ldr w1, [x0, #DB_ROOT_IDX_ISSUES_STATUS]
    cbz w1, .Lef_fail
    ADDR x2, ex_s_tombstone
    mov x3, #9
    ADDR x4, ex_tomb_cb
    mov x5, sp
    bl SYM(index_seek)
    cbz x0, .Lef_no_tombs
    // If idx_issues_status itself is damaged, fall back to scanning DB_ROOT_ISSUES
    ldr x0, [sp, #232]
    ldr w1, [x0, #DB_ROOT_IDX_ISSUES_STATUS]
    mov w2, #1
    bl SYM(root_check)
    cbz x0, .Lef_fail               // index was sound -> ex_tomb_cb genuinely refused
    ldr x0, [sp, #232]
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, ex_tomb_scan_cb
    mov x3, sp
    bl SYM(tree_walk)
    cbnz x0, .Lef_fail
.Lef_no_tombs:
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
    str x9, [sp, #256]
.Lef_app_n:
    add x23, x23, #1
    cmp x23, x19
    b.lo .Lef_app_l
    str x22, [sp, #168]

    // ---- Stage 5: sort if needed, then materialize output into arena ----
.Lef_emit_stage:
    ldr x9, [sp, #232]
    cbz x9, .Lef_changes
    ldr x9, [sp, #256]
    cbnz x9, .Lef_changes
    ldr x9, [sp, #96]               // nothing changes: the file stays as it is, sorted or not
    cbz x9, .Lef_changes
    ldp x24, x22, [x9]
    b .Lef_store_out
.Lef_changes:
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
    ldp x29, x30, [sp], #288
    ret
END(export_file_db)

// ============================================================================
// int64_t export_all(const DB *view, const ISSUES *all, STR *out)
// Full-database JSONL export from a pre-sorted, pre-filtered ISSUES list (`change_all`).
// Attaches close_metadata bypass fields from `view` (if non-zero) in one load.
// Returns 0 on success (with *out populated from arena), or NOT_MINE (-1) on error.
// ============================================================================
FN(export_all)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = orig_out_len
    // [sp, #104]      = STR *out
    // [sp, #112]      = EXPORT_BYPASS *byp_arr
    // [sp, #120]      = uint64_t byp_cnt
    // [sp, #128..143] = STR prev_id
    // [sp, #144..159] = STR cur_id

    cbz x1, .Lea_fail
    cbz x2, .Lea_fail
    stp xzr, xzr, [x2]
    str x2, [sp, #104]
    stp xzr, xzr, [sp, #112]

    ldp x19, x20, [x1]              // ptrs (const ISSUE *const *), count
    cbz x20, .Lea_ok_empty
    cbz x19, .Lea_fail

    // Load close_metadata bypass entries once if view != 0
    cbz x0, .Lea_ser
    add x1, sp, #112
    add x2, sp, #120
    bl SYM(export_bypass_load)
    cbnz x0, .Lea_fail

.Lea_ser:
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]
    str x22, [sp, #96]
    mov x23, #0                     // i = 0..count-1
.Lea_loop:
    cmp x23, x20
    b.hs .Lea_finish
    ldr x24, [x19, x23, lsl #3]     // const ISSUE *iss
    cbz x24, .Lea_fail_restore

    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #144
    bl ex_issue_str
    cbnz x0, .Lea_fail_restore
    ldr x9, [sp, #152]
    cbz x9, .Lea_fail_restore

    cbz x23, .Lea_ord_ok
    add x0, sp, #128                // prev_id
    add x1, sp, #144                // cur_id
    bl SYM(k_compare)
    tbz x0, #63, .Lea_fail_restore  // must be strictly ascending (prev < cur)
.Lea_ord_ok:
    ldp x9, x10, [sp, #144]
    stp x9, x10, [sp, #128]

    mov x25, #0                     // extra
    ldr x1, [sp, #120]
    cbz x1, .Lea_emit
    ldr x0, [sp, #112]
    ldp x2, x3, [sp, #144]
    bl SYM(export_bypass_find)
    mov x25, x0

.Lea_emit:
    mov x0, x24
    mov x1, x25
    bl SYM(export_line_extra)
    cbnz x0, .Lea_fail_restore
    ADDR x0, ex_lit_nl
    mov x1, #1
    bl SYM(out_bytes)

    add x23, x23, #1
    b .Lea_loop

.Lea_finish:
    ldr x26, [x21, #CTX_OUT_LEN]
    ldr x22, [sp, #96]
    str x22, [x21, #CTX_OUT_LEN]
    sub x26, x26, x22               // total_len
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x27, x0                     // dst
    ldr x1, [x21, #CTX_OUT_PTR]
    add x1, x1, x22
    mov x2, x26
    bl ex_memcpy
    ldr x9, [sp, #104]
    stp x27, x26, [x9]
.Lea_ok_empty:
    mov x0, #0
    b .Lea_ret

.Lea_fail_restore:
    ldr x22, [sp, #96]
    str x22, [x21, #CTX_OUT_LEN]
.Lea_fail:
    mov x0, #NOT_MINE
.Lea_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(export_all)

// ============================================================================
// int64_t export_old_ids(const STR *old, STR **ids_out, uint64_t *count_out)
// Strictly validates UTF-8, rejects merge-conflict markers, parses every non-blank
// JSONL line, rejects duplicate IDs, and returns the unique IDs in file order.
// Returns 0 on success, or NOT_MINE (-1) if invalid/conflicted/duplicate.
// ============================================================================
FN(export_old_ids)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = STR **ids_out
    // [sp, #104]      = uint64_t *count_out
    // [sp, #112]      = STR *ids
    // [sp, #120]      = uint32_t *htab
    // [sp, #128]      = uint64_t hmask
    // [sp, #136..151] = STR id_tmp
    // [sp, #152]      = flags_tmp

    cbz x1, .Loi_fail
    cbz x2, .Loi_fail
    str xzr, [x1]
    str xzr, [x2]
    str x1, [sp, #96]
    str x2, [sp, #104]
    cbz x0, .Loi_ok
    ldp x19, x20, [x0]              // old->p, old->n
    cbz x20, .Loi_ok
    cbz x19, .Loi_fail

    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, .Loi_fail

    // Pass 1: count non-empty lines
    add x21, x19, x20               // end
    mov x22, x19                    // cur
    mov x23, #0                     // nlines
.Loi_c1:
    cmp x22, x21
    b.hs .Loi_c2
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    cbz x0, .Loi_c1a
    add x23, x23, #1
.Loi_c1a:
    add x22, x22, x0
    cmp x22, x21
    b.hs .Loi_c2
    add x22, x22, #1
    b .Loi_c1
.Loi_c2:
    cbz x23, .Loi_ok
    mov x9, #(1 << 24)
    cmp x23, x9
    b.hi .Loi_fail

    lsl x0, x23, #4                 // nlines * 16
    bl SYM(arena_alloc)
    str x0, [sp, #112]              // ids

    lsl x9, x23, #1
    mov x24, #16
.Loi_pow2:
    cmp x24, x9
    b.hs .Loi_pow2_d
    lsl x24, x24, #1
    b .Loi_pow2
.Loi_pow2_d:
    sub x9, x24, #1
    str x9, [sp, #128]              // hmask
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [sp, #120]              // htab

    // Pass 2: scan every line
    mov x22, x19                    // cur
    mov x25, #0                     // cnt
.Loi_sl:
    cmp x22, x21
    b.hs .Loi_done
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    add x23, x22, x0                // raw_end
    mov x24, x23                    // next_cur
    cmp x24, x21
    b.hs .Loi_no_nl
    add x24, x24, #1
.Loi_no_nl:
    mov x0, x22
    mov x1, x23
    bl ex_is_conflict
    cbnz x0, .Loi_fail
.Loi_cr:
    cmp x23, x22
    b.ls .Loi_next
    ldrb w9, [x23, #-1]
    cmp w9, #13
    b.ne .Loi_blank
    sub x23, x23, #1
    b .Loi_cr
.Loi_blank:
    mov x0, x22
    mov x1, x23
    bl SYM(skip_white)
    cmp x0, x23
    b.hs .Loi_next

    mov x0, x22
    mov x1, x23
    add x2, sp, #136
    add x3, sp, #152
    bl ex_scan_line
    cbnz x0, .Loi_fail

    // Deduplicate via htab
    ldp x0, x1, [sp, #136]
    bl SYM(k_hash)
    ldr x26, [sp, #128]             // hmask
    ldr x27, [sp, #120]             // htab
    ldr x28, [sp, #112]             // ids
    and x20, x0, x26                // slot
.Loi_hl:
    ldr w9, [x27, x20, lsl #2]
    cbz w9, .Loi_hs
    sub x9, x9, #1
    add x10, x28, x9, lsl #4
    ldp x0, x11, [x10]
    ldp x1, x12, [sp, #136]
    cmp x11, x12
    b.ne .Loi_hn
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, .Loi_fail              // duplicate ID
.Loi_hn:
    add x20, x20, #1
    and x20, x20, x26
    b .Loi_hl
.Loi_hs:
    add w9, w25, #1
    str w9, [x27, x20, lsl #2]
    add x10, x28, x25, lsl #4
    ldp x9, x11, [sp, #136]
    stp x9, x11, [x10]
    add x25, x25, #1

.Loi_next:
    mov x22, x24
    b .Loi_sl

.Loi_done:
    ldr x9, [sp, #96]
    ldr x10, [sp, #112]
    str x10, [x9]
    ldr x9, [sp, #104]
    str x25, [x9]
.Loi_ok:
    mov x0, #0
    b .Loi_ret
.Loi_fail:
    mov x0, #NOT_MINE
.Loi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(export_old_ids)

// ============================================================================
// int64_t export_certify_incremental(const STR *old, const ISSUE *const *changed,
//                                    uint64_t count, const DB *db, STR *conflict_id_out)
// Exact match of v0.7.6 certify_incremental_source_changes (src/sync/mod.rs:13707):
//   - Parses baseline receipts from metadata['jsonl_row_hashes'] (empty if absent)
//   - Serializes & hashes each changed issue's canonical line, sorted ascending by id
//   - Scans old JSONL (strict UTF-8, no conflict markers, valid JSON, unique IDs), hashing
//     each trimmed non-blank line
//   - Checks each changed id in ascending id order: if current[id] != baseline[id] &&
//     current[id] != sha256(new_line[id]), stores *conflict_id_out = id and returns 1.
// Returns 0 (all changed ids certified), 1 (conflict id stored), or NOT_MINE (-1).
// ============================================================================
#define EC_ID   0       // STR (16B)
#define EC_HEX  16      // uint8_t[64] (64B)
#define EC_SIZE 80

// ex_trim_ascii(x0 = start, x1 = end) -> x0 = new_start, x1 = new_end (Rust str::trim_ascii). Leaf.
.p2align 2
ex_trim_ascii:
1:  cmp x0, x1
    b.hs 4f
    ldrb w9, [x0]
    cmp w9, #' '
    b.eq 11f
    sub w10, w9, #9
    cmp w10, #5
    b.hs 2f
11: add x0, x0, #1
    b 1b
2:  cmp x1, x0
    b.ls 4f
    ldrb w9, [x1, #-1]
    cmp w9, #' '
    b.eq 21f
    sub w10, w9, #9
    cmp w10, #5
    b.hs 4f
21: sub x1, x1, #1
    b 2b
4:  ret

// ex_receipts_json(x0 = const DB *db, x1 = { JSONV_KV **sorted_ptrs, uint64_t n } *out) -> 0 or NOT_MINE.
// Exact match of serde_json::from_str::<BTreeMap<String, String>>(metadata['jsonl_row_hashes']).
// Returns {0, 0} if metadata key absent; requires JSON object where every value is a JSON string.
// Sorts unique key pointers ascending via ex_mergesort(ex_cmp_str) for O(log N) lookup.
#define EJ_JV_STR   5
#define EJ_JV_OBJ   7
#define EJ_KV_SIZE  40

.p2align 2
ex_receipts_json:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]   = EM_* (48B)
    // [sp, #96..119]  = JSONV (24B)
    // [sp, #128..159] = JSONV_ERR (32B)
    mov x19, x1
    stp xzr, xzr, [x19]
    ADDR x9, ex_mk_rhash
    mov x10, #ex_mk_rhash_len
    stp x9, x10, [sp, #(48 + EM_KEY)]
    str xzr, [sp, #(48 + EM_HAS)]
    ldr w1, [x0, #DB_ROOT_METADATA]
    ADDR x2, ex_meta_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    tbnz x0, #63, .Lerj_bad
    cbz x0, .Lerj_ok                // absent -> empty map
    ldp x0, x1, [sp, #(48 + EM_VAL)]
    add x2, sp, #96
    add x3, sp, #128
    bl SYM(jsonv_parse)
    cbnz x0, .Lerj_bad
    ldr x9, [sp, #96]
    cmp x9, #EJ_JV_OBJ
    b.ne .Lerj_bad
    ldp x20, x21, [sp, #104]        // kvs (JSONV_KV *), count
    cbz x21, .Lerj_ok
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // JSONV_KV **ptrs
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    mov x10, #EJ_KV_SIZE
    madd x11, x9, x10, x20          // &kvs[i]
    ldr x12, [x11, #16]             // val.kind
    cmp x12, #EJ_JV_STR
    b.ne .Lerj_bad                  // value must be string
    str x11, [x22, x9, lsl #3]
    add x9, x9, #1
    b 1b
2:  cmp x21, #1
    b.ls 3f
    mov x0, x22
    mov x1, x21
    ADDR x2, ex_cmp_str             // JSONV_KV starts with STR key at offset 0
    bl ex_mergesort
3:  stp x22, x21, [x19]
.Lerj_ok:
    mov x0, #0
    b .Lerj_ret
.Lerj_bad:
    mov x0, #NOT_MINE
.Lerj_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

FN(export_certify_incremental)
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = const STR *old
    // [sp, #104]      = const ISSUE *const *changed
    // [sp, #112]      = uint64_t count
    // [sp, #120]      = const DB *db
    // [sp, #128]      = STR *conflict_id_out
    // [sp, #136..151] = { RH *rcpts, u64 rcpt_cnt }
    // [sp, #152..167] = { EXPORT_BYPASS *byp, u64 byp_cnt }
    // [sp, #168]      = uint64_t retention_days
    // [sp, #176]      = EC *items
    // [sp, #184]      = EC **item_ptrs
    // [sp, #192]      = EC *cur_recs
    // [sp, #200]      = uint64_t cur_cnt
    // [sp, #208]      = uint32_t *cur_hash
    // [sp, #216]      = uint64_t cur_mask
    // [sp, #224..239] = STR tmp_str
    // [sp, #240]      = uint64_t tmp_flags
    // [sp, #248..279] = uint8_t sha32[32]

    cbz x3, .Lci_fail
    cbz x4, .Lci_fail
    stp xzr, xzr, [x4]
    str x0, [sp, #96]
    str x1, [sp, #104]
    str x2, [sp, #112]
    str x3, [sp, #120]
    str x4, [sp, #128]
    stp xzr, xzr, [sp, #136]
    stp xzr, xzr, [sp, #152]
    str xzr, [sp, #168]
    stp xzr, xzr, [sp, #192]
    stp xzr, xzr, [sp, #208]

    cbz x2, .Lci_ok
    cbz x1, .Lci_fail

    // 1. Load baseline jsonl_row_hashes via serde_json-compatible parser (empty if absent)
    mov x0, x3
    add x1, sp, #136
    bl ex_receipts_json
    cbnz x0, .Lci_fail

    ldr x0, [sp, #120]
    add x1, sp, #152
    add x2, sp, #160
    bl SYM(export_bypass_load)
    cbnz x0, .Lci_fail

    add x0, sp, #168
    bl SYM(setup_retention_days)
    cbnz x0, 1f
    str xzr, [sp, #168]

1:  // 2. Build EC[count] + EC*[count] for changed[], rejecting wisps / retention tombstones
    ldr x19, [sp, #112]             // count
    mov x9, #EC_SIZE
    mul x0, x19, x9
    bl SYM(arena_alloc)
    str x0, [sp, #176]              // items
    lsl x0, x19, #3
    bl SYM(arena_alloc)
    str x0, [sp, #184]              // item_ptrs

    mov x20, #0                     // i
.Lci_ch_l:
    cmp x20, x19
    b.hs .Lci_ch_sort
    ldr x9, [sp, #104]
    ldr x21, [x9, x20, lsl #3]      // const ISSUE *iss
    cbz x21, .Lci_fail
    ldr x9, [sp, #176]
    mov x10, #EC_SIZE
    madd x22, x20, x10, x9          // EC *it
    ldr x9, [sp, #184]
    str x22, [x9, x20, lsl #3]

    // Refuse wisp in changed[]
    ldr w9, [x21, #I_BITS]
    tbnz w9, #2, .Lci_fail
    mov x0, x21
    mov x1, #I_ID
    add x2, x22, #EC_ID
    bl ex_issue_str
    cbnz x0, .Lci_fail
    ldp x0, x1, [x22, #EC_ID]
    cbz x1, .Lci_fail
    ADDR x2, ex_s_wisp
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, .Lci_fail

    // Refuse tombstone when retention_days > 0
    ldr x9, [sp, #168]
    cbz x9, .Lci_ch_ser
    mov x0, x21
    mov x1, #I_STATUS
    add x2, sp, #224
    bl ex_issue_str
    cbnz x0, .Lci_fail
    ldp x0, x1, [sp, #224]
    cmp x1, #9
    b.ne .Lci_ch_ser
    ADDR x1, ex_s_tombstone
    mov x2, #9
    bl ex_bytes_eq
    cbnz x0, .Lci_fail

.Lci_ch_ser:
    // Serialize canonical line and hash into it->EC_HEX
    mov x23, #0
    ldr x1, [sp, #160]
    cbz x1, 2f
    ldr x0, [sp, #152]
    ldp x2, x3, [x22, #EC_ID]
    bl SYM(export_bypass_find)
    mov x23, x0
2:  ADDR x24, SYM(g_ctx)
    ldr x25, [x24, #CTX_OUT_LEN]
    mov x0, x21
    mov x1, x23
    bl SYM(export_line_extra)
    cbnz x0, .Lci_fail
    ldr x26, [x24, #CTX_OUT_LEN]
    str x25, [x24, #CTX_OUT_LEN]
    ldr x0, [x24, #CTX_OUT_PTR]
    add x0, x0, x25
    sub x1, x26, x25
    add x2, sp, #248
    bl SYM(sha256)
    add x0, sp, #248
    add x1, x22, #EC_HEX
    bl SYM(hex32)

    add x20, x20, #1
    b .Lci_ch_l

.Lci_ch_sort:
    cmp x19, #1
    b.ls .Lci_scan_old
    ldr x0, [sp, #184]
    mov x1, x19
    ADDR x2, ex_cmp_str
    bl ex_mergesort
    // Reject duplicate changed IDs
    ldr x20, [sp, #184]
    mov x21, #0
    sub x22, x19, #1
3:  cmp x21, x22
    b.hs .Lci_scan_old
    ldr x0, [x20, x21, lsl #3]
    add x9, x21, #1
    ldr x1, [x20, x9, lsl #3]
    bl SYM(k_compare)
    cbz x0, .Lci_fail
    add x21, x21, #1
    b 3b

    // 3. Scan old JSONL -> current[id] = sha256(trimmed_line)
.Lci_scan_old:
    ldr x9, [sp, #96]
    cbz x9, .Lci_check
    ldp x19, x20, [x9]              // old->p, old->n
    cbz x20, .Lci_check
    cbz x19, .Lci_fail
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, .Lci_fail

    // Count non-empty lines
    add x21, x19, x20               // end
    mov x22, x19                    // cur
    mov x23, #0                     // nlines
4:  cmp x22, x21
    b.hs 5f
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    cbz x0, 41f
    add x23, x23, #1
41: add x22, x22, x0
    cmp x22, x21
    b.hs 5f
    add x22, x22, #1
    b 4b
5:  cbz x23, .Lci_check
    mov x9, #(1 << 24)
    cmp x23, x9
    b.hi .Lci_fail

    mov x9, #EC_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [sp, #192]              // cur_recs
    lsl x9, x23, #1
    mov x24, #16
6:  cmp x24, x9
    b.hs 61f
    lsl x24, x24, #1
    b 6b
61: sub x9, x24, #1
    str x9, [sp, #216]              // cur_mask
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [sp, #208]              // cur_hash

    mov x22, x19                    // cur
    mov x25, #0                     // cur_cnt
.Lci_sl:
    cmp x22, x21
    b.hs .Lci_sl_done
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    add x23, x22, x0                // raw_end
    mov x24, x23                    // next_cur
    cmp x24, x21
    b.hs 7f
    add x24, x24, #1
7:  mov x0, x22
    mov x1, x23
    bl ex_is_conflict
    cbnz x0, .Lci_fail
    // Skip blank lines
    mov x0, x22
    mov x1, x23
    bl SYM(skip_white)
    cmp x0, x23
    b.hs .Lci_sl_next
    // Trim ASCII whitespace for sha256 (matching Rust str::trim_ascii)
    mov x0, x22
    mov x1, x23
    bl ex_trim_ascii
    mov x26, x0                     // trim_start
    mov x27, x1                     // trim_end
    // Validate JSON object and extract id
    mov x0, x26
    mov x1, x27
    add x2, sp, #224
    add x3, sp, #240
    bl ex_scan_line
    cbnz x0, .Lci_fail

    // Insert into cur_hash (reject duplicate ID)
    ldp x0, x1, [sp, #224]
    bl SYM(k_hash)
    ldr x28, [sp, #216]             // cur_mask
    and x20, x0, x28                // slot
    ldr x19, [sp, #208]             // cur_hash
.Lci_hl:
    ldr w9, [x19, x20, lsl #2]
    cbz w9, .Lci_hs
    sub x9, x9, #1
    ldr x10, [sp, #192]
    mov x11, #EC_SIZE
    madd x10, x9, x11, x10
    ldp x0, x11, [x10, #EC_ID]
    ldp x1, x12, [sp, #224]
    cmp x11, x12
    b.ne .Lci_hn
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, .Lci_fail
.Lci_hn:
    add x20, x20, #1
    and x20, x20, x28
    b .Lci_hl
.Lci_hs:
    add w9, w25, #1
    str w9, [x19, x20, lsl #2]
    ldr x10, [sp, #192]
    mov x11, #EC_SIZE
    madd x28, x25, x11, x10         // EC *rec
    ldp x9, x11, [sp, #224]
    stp x9, x11, [x28, #EC_ID]
    mov x0, x26
    sub x1, x27, x26
    add x2, sp, #248
    bl SYM(sha256)
    add x0, sp, #248
    add x1, x28, #EC_HEX
    bl SYM(hex32)
    add x25, x25, #1

.Lci_sl_next:
    mov x22, x24
    b .Lci_sl

.Lci_sl_done:
    str x25, [sp, #200]

    // 4. Verify each changed item in sorted id order
.Lci_check:
    ldr x19, [sp, #184]             // item_ptrs
    ldr x20, [sp, #112]             // count
    mov x21, #0                     // i
.Lci_ck_l:
    cmp x21, x20
    b.hs .Lci_ok
    ldr x22, [x19, x21, lsl #3]     // EC *item

    // Lookup current[id] -> x23 (ptr to 64-byte hex, or 0)
    mov x23, #0
    ldr x24, [sp, #208]             // cur_hash
    cbz x24, .Lci_find_base
    ldp x0, x1, [x22, #EC_ID]
    bl SYM(k_hash)
    ldr x25, [sp, #216]             // cur_mask
    and x26, x0, x25                // slot
    ldr x27, [sp, #192]             // cur_recs
.Lci_cl:
    ldr w9, [x24, x26, lsl #2]
    cbz w9, .Lci_find_base
    sub x9, x9, #1
    mov x10, #EC_SIZE
    madd x28, x9, x10, x27
    ldp x0, x10, [x28, #EC_ID]
    ldp x1, x11, [x22, #EC_ID]
    cmp x10, x11
    b.ne .Lci_cn
    mov x2, x10
    bl SYM(k_equal)
    cbz x0, .Lci_cn
    add x23, x28, #EC_HEX
    b .Lci_find_base
.Lci_cn:
    add x26, x26, #1
    and x26, x26, x25
    b .Lci_cl

.Lci_find_base:
    // Binary search baseline[id] in sorted JSONV_KV* ptrs[0..rcpt_cnt) -> x24 (STR.p, or 0), x25 (STR.n)
    mov x24, #0
    mov x25, #0
    ldp x26, x27, [sp, #136]        // ptrs, hi = rcpt_cnt
    mov x28, #0                     // lo = 0
.Lci_bl:
    cmp x28, x27
    b.hs .Lci_cmp
    add x19, x28, x27
    lsr x19, x19, #1                // mid
    ldr x0, [x26, x19, lsl #3]      // &kv->key (offset 0)
    mov x1, x22                     // &item->EC_ID
    bl SYM(k_compare)
    cbz x0, .Lci_bf
    tbz x0, #63, 8f
    add x28, x19, #1
    b .Lci_bl
8:  mov x27, x19
    b .Lci_bl
.Lci_bf:
    ldr x9, [x26, x19, lsl #3]      // JSONV_KV *kv
    ldp x24, x25, [x9, #24]         // kv->val.a (str ptr), kv->val.b (str len); mark found via x24 |= (non-null; use x26=1!)
    // Note: if kv->val.b == 0, kv->val.a might be non-null; handle empty string by checking x24 != 0 vs x25 != 64 below!
    cbnz x24, .Lci_cmp
    // Empty string with ptr == 0: point to non-null dummy so x24 != 0 means "present"
    ADDR x24, ex_s_wisp

.Lci_cmp:
    // Restore x19 = item_ptrs before continuing
    ldr x19, [sp, #184]
    // Match if current == baseline
    cbnz x23, 9f
    cbz x24, .Lci_ck_next           // both absent -> ok
    b .Lci_conflict                 // current absent, baseline present
9:  cbz x24, 91f                    // current present, baseline absent -> check already_published
    cmp x25, #64
    b.ne 91f                        // baseline value length != 64 (e.g. "x") -> cannot match 64-byte current sha256!
    mov x0, x23
    mov x1, x24
    mov x2, #64
    bl SYM(k_equal)
    cbnz x0, .Lci_ck_next           // current == baseline -> ok
91: // Check current == already_published (item->EC_HEX)
    mov x0, x23
    add x1, x22, #EC_HEX
    mov x2, #64
    bl SYM(k_equal)
    cbnz x0, .Lci_ck_next           // already published -> ok

.Lci_conflict:
    // Copy id to arena and return 1
    ldp x25, x26, [x22, #EC_ID]
    mov x0, x26
    bl SYM(arena_alloc)
    mov x27, x0
    mov x1, x25
    mov x2, x26
    bl ex_memcpy
    ldr x9, [sp, #128]
    stp x27, x26, [x9]
    mov x0, #1
    b .Lci_ret

.Lci_ck_next:
    add x21, x21, #1
    b .Lci_ck_l

.Lci_ok:
    // Compute source_has_unimported_changes = (published != baseline_after):
    // Returns 0 if every non-changed entry matches between current and baseline (and counts match),
    // or 2 if any untouched line differs, was added, or was removed.
    ldr x19, [sp, #192]             // cur_recs
    ldr x20, [sp, #200]             // cur_cnt
    mov x21, #0                     // i over cur_recs
    mov x22, #0                     // cur_unmatched count
.Lci_u_cur:
    cmp x21, x20
    b.hs .Lci_u_base_init
    mov x9, #EC_SIZE
    madd x23, x21, x9, x19          // EC *rec
    // Binary search rec->EC_ID in sorted item_ptrs[0..count)
    ldr x24, [sp, #184]             // item_ptrs
    mov x25, #0                     // lo
    ldr x26, [sp, #112]             // hi = count
.Lci_u_ci:
    cmp x25, x26
    b.hs .Lci_u_chk_b
    add x27, x25, x26
    lsr x27, x27, #1
    ldr x0, [x24, x27, lsl #3]
    mov x1, x23
    bl SYM(k_compare)
    cbz x0, .Lci_u_cur_n            // in changed[] -> skip
    tbz x0, #63, 1f
    add x25, x27, #1
    b .Lci_u_ci
1:  mov x26, x27
    b .Lci_u_ci
.Lci_u_chk_b:
    // Not in changed[]: must exist in baseline with matching 64-byte hex
    add x22, x22, #1
    ldp x24, x26, [sp, #136]        // baseline ptrs, hi = rcpt_cnt
    mov x25, #0                     // lo
.Lci_u_cb:
    cmp x25, x26
    b.hs .Lci_ok_unimp              // absent from baseline -> unimported!
    add x27, x25, x26
    lsr x27, x27, #1
    ldr x0, [x24, x27, lsl #3]      // &kv->key
    mov x1, x23
    bl SYM(k_compare)
    cbz x0, .Lci_u_cb_f
    tbz x0, #63, 2f
    add x25, x27, #1
    b .Lci_u_cb
2:  mov x26, x27
    b .Lci_u_cb
.Lci_u_cb_f:
    ldr x9, [x24, x27, lsl #3]      // JSONV_KV *kv
    ldp x0, x10, [x9, #24]          // val.a, val.b
    cmp x10, #64
    b.ne .Lci_ok_unimp
    add x1, x23, #EC_HEX
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, .Lci_ok_unimp
.Lci_u_cur_n:
    add x21, x21, #1
    b .Lci_u_cur

.Lci_u_base_init:
    // Count baseline entries not in changed[]
    ldp x19, x20, [sp, #136]        // baseline ptrs, rcpt_cnt
    mov x21, #0                     // j
    mov x23, #0                     // base_unmatched
.Lci_u_bl:
    cmp x21, x20
    b.hs .Lci_u_done
    ldr x28, [x19, x21, lsl #3]     // JSONV_KV *kv (key at offset 0)
    ldr x24, [sp, #184]             // item_ptrs
    mov x25, #0                     // lo
    ldr x26, [sp, #112]             // hi = count
.Lci_u_bi:
    cmp x25, x26
    b.hs .Lci_u_b_inc
    add x27, x25, x26
    lsr x27, x27, #1
    ldr x0, [x24, x27, lsl #3]
    mov x1, x28
    bl SYM(k_compare)
    cbz x0, .Lci_u_bn               // in changed[] -> skip
    tbz x0, #63, 3f
    add x25, x27, #1
    b .Lci_u_bi
3:  mov x26, x27
    b .Lci_u_bi
.Lci_u_b_inc:
    add x23, x23, #1
.Lci_u_bn:
    add x21, x21, #1
    b .Lci_u_bl

.Lci_u_done:
    cmp x22, x23
    b.ne .Lci_ok_unimp
    mov x0, #0
    b .Lci_ret
.Lci_ok_unimp:
    mov x0, #2
    b .Lci_ret
.Lci_fail:
    mov x0, #NOT_MINE
.Lci_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret
END(export_certify_incremental)

// ES_REC (96 bytes): one scanned JSONL line for export_strip_removed (ES_ID at offset 0 for ex_cmp_str)
#define ES_ID        0      // STR (16)
#define ES_LINE      16     // STR (16)
#define ES_HEX       32     // uint8_t[64]
#define ES_SIZE      96

// ex_rcpt_find(x0 = JSONV_KV **ptrs, x1 = uint64_t cnt, x2 = const STR *id, x3 = STR *val_out) -> 1 found, 0 absent
.p2align 2
ex_rcpt_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // ptrs
    mov x20, x1                     // hi
    mov x21, x2                     // id
    mov x22, x3                     // val_out
    mov x23, #0                     // lo
1:  cmp x23, x20
    b.hs 8f
    add x24, x23, x20
    lsr x24, x24, #1
    ldr x0, [x19, x24, lsl #3]      // &kv->key (offset 0)
    mov x1, x21
    bl SYM(k_compare)
    cbz x0, 2f
    tbz x0, #63, 3f
    add x23, x24, #1
    b 1b
3:  mov x20, x24
    b 1b
2:  cbz x22, 4f
    ldr x9, [x19, x24, lsl #3]
    ldp x10, x11, [x9, #24]
    stp x10, x11, [x22]
4:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t export_strip_removed(const STR *old, const STR *removed, uint64_t rcnt, const DB *db, STR *out_or_conflict)
// Certifies removed[] (dirty ephemeral/wisp IDs) against metadata['jsonl_row_hashes'] and removes matching
// lines from old (returning sorted stripped JSONL).
// Returns: 0 = none of removed[] in old or baseline (no-op); 1 = conflict (*out_or_conflict = id);
//          2 = >=1 line removed & unimported=0; 3 = >=1 line removed & unimported=1; NOT_MINE on error.
FN(export_strip_removed)
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = old
    // [sp, #104]      = removed
    // [sp, #112]      = rcnt
    // [sp, #120]      = db
    // [sp, #128]      = out_or_conflict
    // [sp, #136..151] = { JSONV_KV **rcpts, u64 rcpt_cnt }
    // [sp, #152]      = ES_REC *recs
    // [sp, #160]      = ES_REC **kept_ptrs
    // [sp, #168]      = uint64_t kept_cnt
    // [sp, #176]      = uint32_t *cur_hash
    // [sp, #184]      = uint64_t cur_mask
    // [sp, #192]      = uint8_t *seen_rem
    // [sp, #200]      = uint64_t removed_in_old
    // [sp, #208]      = uint64_t removed_in_base
    // [sp, #216..231] = STR tmp_id
    // [sp, #232]      = uint64_t tmp_flags
    // [sp, #240..255] = STR tmp_val
    // [sp, #256..287] = uint8_t sha32[32]
    // [sp, #288]      = uint64_t seen_cnt

    cbz x3, .Lsr_fail
    cbz x4, .Lsr_fail
    stp xzr, xzr, [x4]
    cbz x2, .Lsr_none
    cbz x1, .Lsr_fail
    str x0, [sp, #96]
    str x1, [sp, #104]
    str x2, [sp, #112]
    str x3, [sp, #120]
    str x4, [sp, #128]
    stp xzr, xzr, [sp, #136]
    stp xzr, xzr, [sp, #152]
    stp xzr, xzr, [sp, #168]
    stp xzr, xzr, [sp, #184]
    stp xzr, xzr, [sp, #200]
    str xzr, [sp, #288]

    // 1. Load baseline receipts
    mov x0, x3
    add x1, sp, #136
    bl ex_receipts_json
    cbnz x0, .Lsr_fail

    // Allocate seen_rem[rcnt] (arena_alloc returns zeroed memory)
    ldr x0, [sp, #112]
    bl SYM(arena_alloc)
    str x0, [sp, #192]

    // 2. Check old file
    ldr x9, [sp, #96]
    cbz x9, .Lsr_chk_missing
    ldp x19, x20, [x9]              // old->p, old->n
    cbz x20, .Lsr_chk_missing
    cbz x19, .Lsr_fail
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cbz x0, .Lsr_fail

    // Count non-empty lines
    add x21, x19, x20
    mov x22, x19
    mov x23, #0
.Lsr_c1:
    cmp x22, x21
    b.hs .Lsr_c2
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    cbz x0, .Lsr_c1a
    add x23, x23, #1
.Lsr_c1a:
    add x22, x22, x0
    cmp x22, x21
    b.hs .Lsr_c2
    add x22, x22, #1
    b .Lsr_c1
.Lsr_c2:
    cbz x23, .Lsr_chk_missing
    mov x9, #(1 << 24)
    cmp x23, x9
    b.hi .Lsr_fail

    mov x9, #ES_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [sp, #152]              // recs
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    str x0, [sp, #160]              // kept_ptrs
    lsl x9, x23, #1
    mov x24, #16
.Lsr_p2:
    cmp x24, x9
    b.hs .Lsr_p2d
    lsl x24, x24, #1
    b .Lsr_p2
.Lsr_p2d:
    sub x9, x24, #1
    str x9, [sp, #184]              // cur_mask
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [sp, #176]              // cur_hash

    // 3. Scan every non-blank line
    mov x22, x19                    // cur
.Lsr_sl:
    cmp x22, x21
    b.hs .Lsr_chk_missing
    mov x0, x22
    sub x1, x21, x22
    bl SYM(k_line)
    add x23, x22, x0                // raw_end
    mov x24, x23                    // next_cur
    cmp x24, x21
    b.hs 1f
    add x24, x24, #1
1:  mov x0, x22
    mov x1, x23
    bl ex_is_conflict
    cbnz x0, .Lsr_fail
    mov x0, x22
    mov x1, x23
    bl SYM(skip_white)
    cmp x0, x23
    b.hs .Lsr_sl_next
    mov x0, x22
    mov x1, x23
    bl ex_trim_ascii
    mov x26, x0                     // trim_start
    mov x27, x1                     // trim_end
    mov x0, x26
    mov x1, x27
    add x2, sp, #216
    add x3, sp, #232
    bl ex_scan_line
    cbnz x0, .Lsr_fail

    // Dup check via cur_hash
    ldp x0, x1, [sp, #216]
    bl SYM(k_hash)
    ldr x28, [sp, #184]             // cur_mask
    and x20, x0, x28
    ldr x19, [sp, #176]             // cur_hash
.Lsr_hl:
    ldr w9, [x19, x20, lsl #2]
    cbz w9, .Lsr_hs
    sub x9, x9, #1
    ldr x10, [sp, #152]
    mov x11, #ES_SIZE
    madd x10, x9, x11, x10
    ldp x0, x11, [x10, #ES_ID]
    ldp x1, x12, [sp, #216]
    cmp x11, x12
    b.ne .Lsr_hn
    mov x2, x11
    bl SYM(k_equal)
    cbnz x0, .Lsr_fail
.Lsr_hn:
    add x20, x20, #1
    and x20, x20, x28
    b .Lsr_hl
.Lsr_hs:
    ldr x25, [sp, #288]             // seen_cnt
    add w9, w25, #1
    str w9, [x19, x20, lsl #2]
    ldr x10, [sp, #152]
    mov x11, #ES_SIZE
    madd x28, x25, x11, x10         // ES_REC *rec
    add x25, x25, #1
    str x25, [sp, #288]
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x28, #ES_ID]
    sub x9, x27, x26
    stp x26, x9, [x28, #ES_LINE]
    mov x0, x26
    mov x1, x9
    add x2, sp, #256
    bl SYM(sha256)
    add x0, sp, #256
    add x1, x28, #ES_HEX
    bl SYM(hex32)

    // Check if rec->ES_ID matches any removed[0..rcnt-1]
    ldr x19, [sp, #104]             // removed
    ldr x20, [sp, #112]             // rcnt
    mov x25, #0                     // j
.Lsr_rm_l:
    cmp x25, x20
    b.hs .Lsr_keep
    add x9, x19, x25, lsl #4
    ldp x0, x10, [x9]
    ldp x1, x11, [x28, #ES_ID]
    cmp x10, x11
    b.ne .Lsr_rm_n
    mov x2, x10
    bl SYM(k_equal)
    cbnz x0, .Lsr_rm_hit
.Lsr_rm_n:
    add x25, x25, #1
    b .Lsr_rm_l

.Lsr_rm_hit:
    // Mark seen_rem[j] = 1 and certify current line sha256 == baseline[id]
    ldr x9, [sp, #192]
    mov w10, #1
    strb w10, [x9, x25]
    ldp x0, x1, [sp, #136]          // rcpts, rcpt_cnt
    add x2, x28, #ES_ID
    add x3, sp, #240
    bl ex_rcpt_find
    cbz x0, .Lsr_conflict_rec
    ldp x1, x9, [sp, #240]
    cmp x9, #64
    b.ne .Lsr_conflict_rec
    add x0, x28, #ES_HEX
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, .Lsr_conflict_rec
    ldr x9, [sp, #200]
    add x9, x9, #1
    str x9, [sp, #200]
    ldr x9, [sp, #208]
    add x9, x9, #1
    str x9, [sp, #208]
    b .Lsr_sl_next

.Lsr_keep:
    ldr x9, [sp, #160]              // kept_ptrs
    ldr x10, [sp, #168]             // kept_cnt
    str x28, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [sp, #168]

.Lsr_sl_next:
    mov x22, x24
    b .Lsr_sl

.Lsr_conflict_rec:
    add x19, x28, #ES_ID
.Lsr_conflict_str:
    ldp x25, x26, [x19]
    mov x0, x26
    bl SYM(arena_alloc)
    mov x27, x0
    mov x1, x25
    mov x2, x26
    bl ex_memcpy
    ldr x9, [sp, #128]
    stp x27, x26, [x9]
    mov x0, #1
    b .Lsr_ret

    // 4. Verify no unseen removed[j] still exists in baseline (absent from current, present in baseline -> conflict)
.Lsr_chk_missing:
    ldr x19, [sp, #104]             // removed
    ldr x20, [sp, #112]             // rcnt
    ldr x21, [sp, #192]             // seen_rem
    mov x22, #0
.Lsr_cm_l:
    cmp x22, x20
    b.hs .Lsr_after_cm
    ldrb w9, [x21, x22]
    cbnz w9, .Lsr_cm_n
    ldp x0, x1, [sp, #136]
    add x2, x19, x22, lsl #4
    mov x3, #0
    bl ex_rcpt_find
    cbz x0, .Lsr_cm_n
    add x19, x19, x22, lsl #4
    b .Lsr_conflict_str
.Lsr_cm_n:
    add x22, x22, #1
    b .Lsr_cm_l

.Lsr_after_cm:
    ldr x9, [sp, #200]              // removed_in_old
    cbz x9, .Lsr_none

    // 5. Sort kept_ptrs by ID
    ldr x19, [sp, #160]             // kept_ptrs
    ldr x20, [sp, #168]             // kept_cnt
    cmp x20, #1
    b.ls .Lsr_unimp
    mov x0, x19
    mov x1, x20
    ADDR x2, ex_cmp_str
    bl ex_mergesort

    // 6. Compute source_has_unimported_changes (0 or 1 in x28)
.Lsr_unimp:
    mov x28, #1                     // default unimported=1
    ldr x9, [sp, #144]              // rcpt_cnt
    ldr x10, [sp, #208]             // removed_in_base
    sub x9, x9, x10
    cmp x20, x9
    b.ne .Lsr_join
    mov x21, #0
.Lsr_ui_l:
    cmp x21, x20
    b.hs .Lsr_ui_clean
    ldr x22, [x19, x21, lsl #3]     // ES_REC *rec
    ldp x0, x1, [sp, #136]
    add x2, x22, #ES_ID
    add x3, sp, #240
    bl ex_rcpt_find
    cbz x0, .Lsr_join
    ldp x1, x9, [sp, #240]
    cmp x9, #64
    b.ne .Lsr_join
    add x0, x22, #ES_HEX
    mov x2, #64
    bl SYM(k_equal)
    cbz x0, .Lsr_join
    add x21, x21, #1
    b .Lsr_ui_l
.Lsr_ui_clean:
    mov x28, #0

    // 7. Join kept_ptrs[0..kept_cnt-1] into *out_or_conflict
.Lsr_join:
    cbz x20, .Lsr_join_empty
    mov x21, #0                     // i
    mov x22, #0                     // total_len
.Lsr_jl1:
    cmp x21, x20
    b.hs .Lsr_jalloc
    ldr x23, [x19, x21, lsl #3]
    ldr x9, [x23, #(ES_LINE + 8)]
    add x22, x22, x9
    add x22, x22, #1                // '\n'
    add x21, x21, #1
    b .Lsr_jl1
.Lsr_jalloc:
    add x0, x22, #1
    bl SYM(arena_alloc)
    mov x24, x0                     // dst_start
    mov x25, x0                     // cur
    mov x21, #0
.Lsr_jl2:
    cmp x21, x20
    b.hs .Lsr_jdone
    ldr x23, [x19, x21, lsl #3]
    ldp x1, x2, [x23, #ES_LINE]
    mov x0, x25
    add x25, x25, x2
    bl ex_memcpy
    mov w9, #'\n'
    strb w9, [x25], #1
    add x21, x21, #1
    b .Lsr_jl2
.Lsr_jdone:
    ldr x9, [sp, #128]
    stp x24, x22, [x9]
    orr x0, x28, #2                 // 2 or 3
    b .Lsr_ret
.Lsr_join_empty:
    ldr x9, [sp, #128]
    stp xzr, xzr, [x9]
    orr x0, x28, #2                 // 2 or 3
    b .Lsr_ret

.Lsr_none:
    mov x0, #0
    b .Lsr_ret
.Lsr_fail:
    mov x0, #NOT_MINE
.Lsr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret
END(export_strip_removed)

NOTE_STACK
