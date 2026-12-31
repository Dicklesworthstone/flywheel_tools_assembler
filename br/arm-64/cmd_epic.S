// cmd_epic.S (arm64): `br epic close-eligible` (SPEC.md S25.8-S25.10, S100, S101; lane 6, fta-fyk.5.6).
// Closes all open non-template epics whose non-template parent-child children are all terminal
// (closed or tombstone), via write_run (write.S), change_issue/change_comment (tables.S),
// policy.S, order.S, record.S, and errors.S.
// `br epic status` lives in another session's code; cmd_epic returns NOT_MINE for CMD_EPIC_STATUS until wired.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "line.h"
#include "panel.h"
#include "capacity.h"
#include "closeq.h"

// CHANGE & WISH offsets (matching api.h & tables.S)
#define CH_PAGER        0
#define CH_DB           8
#define CH_SETUP        16
#define CH_ACTOR        24
#define CH_NOW          40
#define CH_WISH         56
#define CH_SIZE         64

#define WH_IN           0
#define WH_OUT          16
#define WH_SET          32
#define WH_SETS         48
#define WH_TITLE        56
#define WH_WRITTEN      64
#define WH_COMMENT      72
#define WH_SIZE         96

// WRITE_CTX offsets (matching write.S)
#define WC_SET          0
#define WC_CHANGE       8
#define WC_IS_NO_DB     72
#define WC_HAS_WISP     80
#define WC_CHANGED      88
#define WC_NCHANGED     96
#define WC_TOUCHED      104
#define WC_NO_FLUSH     120

// Policy struct offsets (matching api.h & policy.S)
#define PMC_ID          0
#define PMC_FROM        16
#define PMC_TO          32
#define PMC_TYPE        48
#define PMC_ACCEPT      64
#define PMC_PREREQ      80
#define PMC_DESC        96
#define PMC_DESIGN      112
#define PMC_NOTES       128
#define PMC_LABELS      144
#define PMC_NLABELS     152
#define PMC_PRIO        160
#define PMC_COMMENT     168
#define PMC_HAS_CMT     184
#define PMC_SIZE        192

#define PMF_CHECK_GRAPH         1
#define PMF_HAS_DB_GATE_HISTORY 2

// Eligible epic entry for output
#define EE_ISSUE        0       // const ISSUE *
#define EE_TOTAL        8       // u64
#define EE_CLOSED       16      // u64
#define EE_WORDS        24      // STR[2]: what `close_policy` has against closing it, and that as a JSON list (--dry-run)
#define EE_SIZE         56

// EC_CTX: command state allocated in arena (zeroed)
#define EC_RAW_CMT      0       // STR (16)
#define EC_CMT_TRIM     16      // STR (16)
#define EC_ENTRIES      32      // EE * (eligible epics in newest_key order)
#define EC_NENTRIES     40      // u64
#define EC_HAS_CMT      48      // u32
#define EC_DRY_RUN      52      // u32
#define EC_IS_JSON      56      // u32
#define EC_IS_QUIET     60      // u32
#define EC_IS_NO_DB     64      // u32
#define EC_IS_RICH      68      // u32 (1 = rich TTY panel)
#define EC_LINE         80      // LINE (32)
#define EC_SETUP        112     // SETUP (128)
#define EC_SET          240     // SET (64) used by --dry-run --no-db
#define EC_WARNS        304     // the soft limits of workflow.capacity that were reached
#define EC_NWARNS       312     // u64
#define EC_POLICY       320     // POLICY * of --dry-run --no-db
#define EC_SIZE         336
#define EC_REASON_LEN   22      // of ec_s_reason

RODATA
ec_env_rust_log: .asciz "RUST_LOG="

ec_s_epic:       .ascii "epic"
ec_s_closed:     .ascii "closed"
ec_s_pchild:     .ascii "parent-child"
ec_s_reason:     .ascii "All children completed"
ec_s_ghist:      .ascii "gate_result_history"

ec_ec_val_fail:  .asciz "VALIDATION_FAILED"
ec_f_content:    .asciz "content"
ec_f_author:     .asciz "author"
ec_f_updated_at: .asciz "updated_at"
ec_f_closed_at:  .asciz "closed_at"
ec_k_field:      .asciz "field"
ec_k_message:    .asciz "message"
ec_k_errors:     .asciz "errors"

TEXT_LIT ec_e_db_full, "database is full"
TEXT_LIT ec_v_empty,     "cannot be empty"
TEXT_LIT ec_v_nul,       "cannot contain NUL bytes"
TEXT_LIT ec_v_200,       "exceeds 200 characters"
TEXT_LIT ec_v_before,    "cannot be before created_at"
TEXT_LIT ec_ve_open,     "Validation errors: ["
TEXT_LIT ec_ve_sep,      ", "
TEXT_LIT ec_ve_item1,    "ValidationError { field: "
TEXT_LIT ec_ve_item2,    ", message: "
TEXT_LIT ec_ve_item3,    " }"
TEXT_LIT ec_ve_close,    "]"
TEXT_LIT ec_j_lbr,       "["
TEXT_LIT ec_j_rbr,       "]"
TEXT_LIT ec_j_rbr_nl,    "]\n"
TEXT_LIT ec_j_comma,     ","

TEXT_LIT ec_j_epic,      "{\"epic\":"
TEXT_LIT ec_j_tot,       "},\"total_children\":"
TEXT_LIT ec_j_cls,       ",\"closed_children\":"
TEXT_LIT ec_j_elig,      ",\"eligible_for_close\":true"
TEXT_LIT ec_j_summary,   ",\"policy_summary\":"
TEXT_LIT ec_j_against,   ",\"policy_violations\":"
TEXT_LIT ec_j_rbrace,    "}"

TEXT_LIT ec_j_closed,    "{\"closed\":["
TEXT_LIT ec_j_count,     "],\"count\":"
TEXT_LIT ec_j_end,       "}\n"
TEXT_LIT ec_j_none,      "{\"closed\":[],\"count\":0}\n"

TEXT_LIT ec_t_dry_1,     "Would close "
TEXT_LIT ec_t_dry_2,     " epic(s):\n"
TEXT_LIT ec_t_bullet,    "  - "
TEXT_LIT ec_t_colon,     ": "
TEXT_LIT ec_t_nl,        "\n"
TEXT_LIT ec_t_done_1,    "\xe2\x9c\x93 Closed "
TEXT_LIT ec_t_done_2,    " epic(s)\n"
TEXT_LIT ec_t_none,      "No epics eligible for closure\n"
TEXT_LIT ec_t_refuse,    "Close policy would refuse "
TEXT_LIT ec_p_refuse,    "close policy would refuse "
TEXT_LIT ec_t_batch,     "The real run would refuse the whole batch; nothing would be closed.\n"

// Rich TTY panel literals (epic.rs) & empty-DB bootstrap metadata
TEXT_LIT ec_p_title,     "Epic Close"
TEXT_LIT ec_p_dry_title, "Epic Close (Dry Run)"
TEXT_LIT ec_p_none_txt,  "No epics eligible for closure"
TEXT_LIT ec_p_dry_hdr1,  "\xe2\x9a\xa1 Dry-run mode "
TEXT_LIT ec_p_dry_hdr2,  "(no changes will be made)\n\n"
TEXT_LIT ec_p_dry_w1,    "Would close "
TEXT_LIT ec_p_epic_sg,   " epic:\n\n"
TEXT_LIT ec_p_epic_pl,   " epics:\n\n"
TEXT_LIT ec_p_cls_chk,   "\xe2\x9c\x93 "
TEXT_LIT ec_p_cls_1,     "Closed "
TEXT_LIT ec_p_cls_sg,    " epic\n"
TEXT_LIT ec_p_cls_pl,    " epics\n"
TEXT_LIT ec_p_bul,       "  \xe2\x80\xa2 "
TEXT_LIT ec_p_sp,        " "

TEXT

// ============================================================================
// Local helpers
// ============================================================================

// ec_c_len(x0 = const char *) -> x0 = length. Clobbers x1, w2.
.p2align 2
ec_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// ec_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims Unicode White_Space from both ends.
.p2align 2
ec_trim_utf8:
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

// ec_cat(x0 = const STR *parts, x1 = nparts, x2 = STR *out): concatenates parts into arena.
.p2align 2
ec_cat:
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
    mov x9, #0
3:  cmp x9, x20
    b.hs 6f
    add x10, x19, x9, lsl #4
    ldp x11, x12, [x10]
    mov x13, #0
4:  cmp x13, x12
    b.hs 5f
    ldrb w14, [x11, x13]
    strb w14, [x0], #1
    add x13, x13, #1
    b 4b
5:  add x9, x9, #1
    b 3b
6:  strb wzr, [x0]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ec_emit_val_errors(x0 = const char *const *fields, x1 = const STR *msgs, x2 = count) -> exit status 4.
// Exact br ValidationErrors (single -> error_validation; >1 -> VALIDATION_FAILED with Validation errors: [...]).
.p2align 2
ec_emit_val_errors:
    cmp x2, #1
    b.ne 10f
    ldr x0, [x0]
    ldp x1, x2, [x1]
    b SYM(error_validation)
10: stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR tmp1
    // [sp, #96..111]  = STR tmp2
    // [sp, #112..127] = STR ctx_str
    mov x19, x0                     // fields
    mov x20, x1                     // msgs
    mov x21, x2                     // count

    mov x9, #6
    madd x0, x21, x9, xzr
    add x0, x0, #2
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // mparts
    add x0, x21, x21
    add x0, x0, #4
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x24, x0                     // rparts

    ADDR x9, ec_ve_open
    mov x10, #ec_ve_open_len
    stp x9, x10, [x22]
    mov x23, #1
    ADDR x9, ec_j_lbr
    mov x10, #1
    stp x9, x10, [x24]
    mov x25, #1

    mov x26, #0
1:  cmp x26, x21
    b.hs 5f
    cbz x26, 2f
    ADDR x9, ec_ve_sep
    mov x10, #ec_ve_sep_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, ec_j_comma
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
2:  ADDR x9, ec_ve_item1
    mov x10, #ec_ve_item1_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ldr x0, [x19, x26, lsl #3]
    bl ec_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, ec_ve_item2
    mov x10, #ec_ve_item2_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #80
    bl SYM(err_debug_quote)
    ldp x9, x10, [sp, #80]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ADDR x9, ec_ve_item3
    mov x10, #ec_ve_item3_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1

    ldr x0, [x19, x26, lsl #3]
    bl ec_c_len
    mov x1, x0
    ldr x0, [x19, x26, lsl #3]
    add x2, sp, #80
    bl SYM(err_jtext)
    add x9, x20, x26, lsl #4
    ldp x0, x1, [x9]
    add x2, sp, #96
    bl SYM(err_jtext)
    mov x0, #16
    bl SYM(arena_alloc)
    ADDR x9, ec_k_field
    ADDR x10, ec_k_message
    stp x9, x10, [x0]
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #112
    bl SYM(err_ctx_object)
    ldp x9, x10, [sp, #112]
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    add x26, x26, #1
    b 1b

5:  ADDR x9, ec_ve_close
    mov x10, #ec_ve_close_len
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    ADDR x9, ec_j_rbr
    mov x10, #1
    add x11, x24, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1

    mov x0, x24
    mov x1, x25
    add x2, sp, #80
    bl ec_cat
    mov x0, #8
    bl SYM(arena_alloc)
    ADDR x9, ec_k_errors
    str x9, [x0]
    add x1, sp, #80
    mov x2, #1
    add x3, sp, #112
    bl SYM(err_ctx_object)

    ADDR x0, ec_ec_val_fail
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, sp, #112
    bl SYM(error_put)
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ec_master_ghist_cb(x0 = const DB_ROW *row, x1 = uint32_t *root_out) -> 0 or NOT_MINE.
.p2align 2
ec_master_ghist_cb:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #160
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #160]
    cmp x9, #4
    b.lo 8f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(32 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x0, x9, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    cmp x9, #19
    b.ne 8f
    ADDR x1, ec_s_ghist
    mov x2, #19
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x20, [sp, #(32 + 3 * DV_SIZE + DV_INT)]
    str w20, [x19]
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// ec_count_children(x0 = const SET *set, x1 = const STR *epic_id, x2 = uint64_t *total_out, x3 = uint64_t *closed_out)
// S25.5: counts non-template issues with at least one parent-child dependency targeting epic_id.
.p2align 2
ec_count_children:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    ldp x19, x20, [x0, #S_ISSUES]   // issues, count
    ldp x21, x22, [x1]              // epic_id.p, epic_id.n
    mov x23, x2                     // total_out
    mov x24, x3                     // closed_out
    mov x25, #0                     // total
    mov x26, #0                     // closed
    mov x27, #0                     // i = 0..count-1
1:  cmp x27, x20
    b.hs 9f
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x19          // &issues[i]
    ldr w9, [x28, #I_BITS]
    tbnz w9, #1, 8f                 // skip IB_TEMPLATE
    ldr w9, [x28, #I_NDEPS]
    cbz w9, 8f
    ldr x10, [x28, #I_DEPS]
    // Check if any dep has D_TYPE == "parent-child" and D_TARGET == epic_id
2:  cbz w9, 8f
    ldp x11, x12, [x10, #D_TYPE]
    cmp x12, #12
    b.ne 3f
    stp x9, x10, [sp, #-16]!
    mov x0, x11
    ADDR x1, ec_s_pchild
    mov x2, #12
    bl SYM(k_equal)
    ldp x9, x10, [sp], #16
    cbz x0, 3f
    ldp x11, x12, [x10, #D_TARGET]
    cmp x12, x22
    b.ne 3f
    stp x9, x10, [sp, #-16]!
    mov x0, x11
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    ldp x9, x10, [sp], #16
    cbnz x0, 5f                     // is_child_of!
3:  add x10, x10, #DEP_SIZE
    sub w9, w9, #1
    b 2b
5:  add x25, x25, #1                // total++
    ldr w9, [x28, #I_BITS]
    tbz w9, #4, 8f                  // IB_TERMINAL (closed or tombstone)
    add x26, x26, #1                // closed++
8:  add x27, x27, #1
    b 1b
9:  str x25, [x23]
    str x26, [x24]
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ec_find_eligible(x0 = const SET *set, x1 = EE **out_entries, x2 = uint64_t *out_count) -> 0 or NOT_MINE.
// Finds all open non-template epics with total > 0 && closed == total, sorted by newest_key (order.S).
.p2align 2
ec_find_eligible:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR type_str
    // [sp, #112..119] = total
    // [sp, #120..127] = closed
    // [sp, #128..135] = out_entries
    // [sp, #136..143] = out_count
    mov x19, x0                     // set
    str x1, [sp, #128]
    str x2, [sp, #136]
    str xzr, [x1]
    str xzr, [x2]
    ldp x20, x21, [x19, #S_ISSUES]  // issues, count
    cbz x21, .efe_ok

    // Allocate worst-case KEY array (count * 16) + temp total array (count * 8)
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // KEY *keys
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x23, x0                     // u64 *totals_by_idx
    mov x24, #0                     // nelig
    mov x25, #0                     // i = 0..count-1
1:  cmp x25, x21
    b.hs 5f
    mov x9, #ISSUE_SIZE
    madd x26, x25, x9, x20          // &issues[i]
    ldr w9, [x26, #I_BITS]
    tbnz w9, #1, 4f                 // IB_TEMPLATE
    tbnz w9, #4, 4f                 // IB_TERMINAL
    mov x0, x26
    mov x1, #I_TYPE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, .efe_fail
    ldp x0, x9, [sp, #96]
    cmp x9, #4
    b.ne 4f
    ADDR x1, ec_s_epic
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 4f
    // Count children
    mov x0, x19
    add x1, x26, #I_ID
    add x2, sp, #112
    add x3, sp, #120
    bl ec_count_children
    ldp x9, x10, [sp, #112]         // total, closed
    cbz x9, 4f
    cmp x9, x10
    b.ne 4f
    // Eligible! Store newest_key into keys[nelig] and total into totals_by_idx[i]
    str x9, [x23, x25, lsl #3]
    ldr x9, [x26, #I_CREATED_SEC]
    ldr w10, [x26, #I_CREATED_NS]
    mov x11, #0x8000000000
    add x9, x9, x11
    mov x13, #0xffffffffff
    eor x9, x9, x13
    mvn w10, w10
    ldr w12, [x26, #I_PRIORITY]
    and w12, w12, #255
    orr x9, x9, x12, lsl #40
    add x14, x22, x24, lsl #4
    str x9, [x14, #K_HIGH]
    stp w10, w25, [x14, #K_LOW]     // K_LOW = ~created_ns, K_INDEX = i
    add x24, x24, #1
4:  add x25, x25, #1
    b 1b

5:  cbz x24, .efe_ok
    // Sort keys by newest_key via order.S keys_sorted
    mov x0, x22
    mov x1, x24
    mov x2, x20
    bl SYM(keys_sorted)
    mov x22, x0                     // sorted keys

    // Build EE[nelig] array
    mov x9, #EE_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x27, x0                     // EE *entries
    mov x25, #0
6:  cmp x25, x24
    b.hs 7f
    add x9, x22, x25, lsl #4
    ldr w10, [x9, #K_INDEX]         // issue idx
    mov x11, #ISSUE_SIZE
    madd x12, x10, x11, x20         // ISSUE *iss
    ldr x13, [x23, x10, lsl #3]     // total (== closed)
    mov x14, #EE_SIZE
    madd x15, x25, x14, x27
    str x12, [x15, #EE_ISSUE]
    str x13, [x15, #EE_TOTAL]
    str x13, [x15, #EE_CLOSED]
    add x25, x25, #1
    b 6b
7:  ldr x9, [sp, #128]
    str x27, [x9]
    ldr x9, [sp, #136]
    str x24, [x9]
.efe_ok:
    mov x0, #0
    b .efe_ret
.efe_fail:
    mov x0, #NOT_MINE
.efe_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ec_copy_issue(x0 = ISSUE *dst, x1 = const ISSUE *src): copies ISSUE_SIZE (640) bytes. Leaf.
.p2align 2
ec_copy_issue:
    mov x2, #0
1:  add x3, x1, x2
    ldp q0, q1, [x3]
    add x4, x0, x2
    stp q0, q1, [x4]
    add x2, x2, #32
    cmp x2, #ISSUE_SIZE
    b.lo 1b
    ret

// ec_append_comment(x0 = ISSUE *iss, x1 = const COMMENT *cmt): appends 1 COMMENT to iss->I_COMMENTS.
.p2align 2
ec_append_comment:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // iss
    mov x20, x1                     // new_cmt
    ldr w21, [x19, #I_NCOMMENTS]
    add w22, w21, #1
    mov x9, #COMMENT_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #0
    mov x11, #COMMENT_SIZE
    mul x12, x21, x11
1:  cmp x10, x12
    b.hs 2f
    add x13, x9, x10
    ldp q0, q1, [x13]
    add x14, x0, x10
    stp q0, q1, [x14]
    add x10, x10, #32
    b 1b
2:  add x14, x0, x12
    ldp q0, q1, [x20]
    ldp q2, q3, [x20, #32]
    ldp q4, q5, [x20, #64]
    stp q0, q1, [x14]
    stp q2, q3, [x14, #32]
    stp q4, q5, [x14, #64]
    str x0, [x19, #I_COMMENTS]
    str w22, [x19, #I_NCOMMENTS]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ec_emit_dry_page(x0 = EC_CTX *ctx) -> 0 or NOT_MINE.
.p2align 2
ec_emit_dry_page:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR tmp
    mov x19, x0                     // ctx
    ldr x20, [x19, #EC_ENTRIES]
    ldr x21, [x19, #EC_NENTRIES]
    ldr w9, [x19, #EC_IS_JSON]
    cbz w9, 20f

    // JSON: [{"epic":{<out_fields without labels>},"total_children":N,"closed_children":N,"eligible_for_close":true},...]\n
    ADDR x0, ec_j_lbr
    mov x1, #1
    bl SYM(out_bytes)
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    cbz x22, 2f
    ADDR x0, ec_j_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  ADDR x0, ec_j_epic
    mov x1, #ec_j_epic_len
    bl SYM(out_bytes)
    mov x9, #EE_SIZE
    madd x23, x22, x9, x20          // &entries[i]
    ldr x24, [x23, #EE_ISSUE]
    // Temporarily suppress I_NLABELS so out_fields omits "labels" (S25.6 / epic.rt::without_labels)
    ldr w9, [x24, #I_NLABELS]
    str w9, [sp, #64]
    str wzr, [x24, #I_NLABELS]
    mov x0, x24
    bl SYM(out_fields)
    ldr w9, [sp, #64]
    str w9, [x24, #I_NLABELS]
    cbnz x0, .edp_fail
    ADDR x0, ec_j_tot
    mov x1, #ec_j_tot_len
    bl SYM(out_bytes)
    ldr x0, [x23, #EE_TOTAL]
    bl SYM(out_u64)
    ADDR x0, ec_j_cls
    mov x1, #ec_j_cls_len
    bl SYM(out_bytes)
    ldr x0, [x23, #EE_CLOSED]
    bl SYM(out_u64)
    ADDR x0, ec_j_elig
    mov x1, #ec_j_elig_len
    bl SYM(out_bytes)
    ldr x9, [x23, #(EE_WORDS + 8)]
    cbz x9, 3f
    ADDR x0, ec_j_summary
    mov x1, #ec_j_summary_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #EE_WORDS]
    bl SYM(out_quoted)
    ADDR x0, ec_j_against
    mov x1, #ec_j_against_len
    bl SYM(out_bytes)
    ldp x0, x1, [x23, #(EE_WORDS + 16)]
    bl SYM(out_bytes)
3:  ADDR x0, ec_j_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 1b
9:  ADDR x0, ec_j_rbr_nl
    mov x1, #ec_j_rbr_nl_len
    bl SYM(out_bytes)
    mov x0, #0
    b .edp_ret

20: // Plain text or Rich TTY panel (unless -q)
    ldr w9, [x19, #EC_IS_QUIET]
    cbnz w9, 29f
    ldr w9, [x19, #EC_IS_RICH]
    cbnz w9, 30f
    ADDR x0, ec_t_dry_1
    mov x1, #ec_t_dry_1_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ADDR x0, ec_t_dry_2
    mov x1, #ec_t_dry_2_len
    bl SYM(out_bytes)
    mov x22, #0
21: cmp x22, x21
    b.hs 40f
    mov x9, #EE_SIZE
    madd x23, x22, x9, x20
    ldr x24, [x23, #EE_ISSUE]
    ADDR x0, ec_t_bullet
    mov x1, #ec_t_bullet_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .edp_fail
    ldp x0, x1, [sp, #64]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ec_t_colon
    mov x1, #ec_t_colon_len
    bl SYM(out_bytes)
    mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .edp_fail
    ldp x0, x1, [sp, #64]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ec_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 21b

30: // Rich TTY panel for dry-run (border = ST_NONE), also when there is no epic to close
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x23, x0                     // body TXT *
    mov x1, #ST_WARNING
    ADDR x2, ec_p_dry_hdr1
    mov x3, #ec_p_dry_hdr1_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, ec_p_dry_hdr2
    mov x3, #ec_p_dry_hdr2_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, ec_p_dry_w1
    mov x3, #ec_p_dry_w1_len
    bl SYM(txt_add)
    mov x0, x23
    mov x1, x21
    bl SYM(txt_number)
    mov x0, x23
    mov x1, #PC_PLAIN
    cmp x21, #1
    b.ne 32f
    ADDR x2, ec_p_epic_sg
    mov x3, #ec_p_epic_sg_len
    b 33f
32: ADDR x2, ec_p_epic_pl
    mov x3, #ec_p_epic_pl_len
33: bl SYM(txt_add)
    mov x22, #0
34: cmp x22, x21
    b.hs 36f
    mov x9, #EE_SIZE
    madd x9, x22, x9, x20
    ldr x24, [x9, #EE_ISSUE]
    mov x0, x23
    mov x1, #ST_DIM
    ADDR x2, ec_p_bul
    mov x3, #ec_p_bul_len
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #I_ID
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .edp_fail
    ldp x0, x1, [sp, #64]
    add x2, sp, #64
    bl ec_clean_str
    mov x0, x23
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #64]
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, ec_p_sp
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .edp_fail
    ldp x0, x1, [sp, #64]
    add x2, sp, #64
    bl ec_clean_str
    mov x0, x23
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #64]
    bl SYM(txt_add)
    mov x0, x23
    mov x1, #PC_PLAIN
    ADDR x2, ec_t_nl
    mov x3, #1
    bl SYM(txt_add)
    add x22, x22, #1
    b 34b
36: mov x0, #ST_BOLD
    ADDR x1, ec_p_dry_title
    mov x2, #ec_p_dry_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x23
    mov x2, #ST_NONE
    bl SYM(panel_out)

40: // What `close_policy` has against them, each in one line
    mov x22, #0
    mov x23, #0                     // how many it would refuse
41: cmp x22, x21
    b.hs 45f
    mov x9, #EE_SIZE
    madd x24, x22, x9, x20
    add x22, x22, #1
    ldr x9, [x24, #(EE_WORDS + 8)]
    cbz x9, 41b
    add x23, x23, #1
    ldr x0, [x24, #EE_ISSUE]
    mov x1, #I_ID
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, .edp_fail
    ldr w9, [x19, #EC_IS_RICH]
    cbnz w9, 43f
    ADDR x0, ec_t_refuse
    mov x1, #ec_t_refuse_len
    bl SYM(out_bytes)
    ldp x0, x1, [sp, #64]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ec_t_colon
    mov x1, #ec_t_colon_len
    bl SYM(out_bytes)
    ldp x0, x1, [x24, #EE_WORDS]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ec_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    b 41b
43: ldp x9, x10, [sp, #64]
    sub sp, sp, #80                 // STR[4], and the text of them all
    stp x9, x10, [sp, #16]
    ADDR x9, ec_p_refuse
    mov x10, #ec_p_refuse_len
    stp x9, x10, [sp]
    ADDR x9, ec_t_colon
    mov x10, #ec_t_colon_len
    stp x9, x10, [sp, #32]
    ldp x9, x10, [x24, #EE_WORDS]
    stp x9, x10, [sp, #48]
    mov x0, sp
    mov x1, #4
    add x2, sp, #64
    bl ec_cat
    add x0, sp, #64
    bl SYM(warning_rich)
    add sp, sp, #80
    b 41b
45: cbz x23, 29f
    ADDR x0, ec_t_batch
    mov x1, #ec_t_batch_len
    bl SYM(out_bytes)
29: mov x0, #0
    b .edp_ret
.edp_fail:
    mov x0, #NOT_MINE
.edp_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ec_weigh(EC_CTX *ctx, const POLICY *pol or 0, const SET *set, DB *db or 0, const STR *actor or 0) -> 0, an error's status or NOT_MINE: what `close_policy`
// has against closing each of them. With --dry-run it goes into EE_WORDS, else the first ends the command
.p2align 2
ec_weigh:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..119] = CLOSEQ
    mov x19, x0
    mov x0, #0
    cbz x1, 9f
    add x22, sp, #48
    str x2, [x22, #KQ_SET]
    stp x3, x1, [x22, #KQ_DB]
    stp xzr, xzr, [x22, #KQ_ACTOR]
    cbz x4, 1f
    ldp x9, x10, [x4]
    stp x9, x10, [x22, #KQ_ACTOR]
1:  ADDR x9, ec_s_reason
    mov x10, #EC_REASON_LEN
    stp x9, x10, [x22, #KQ_REASON]
    ldp x20, x21, [x19, #EC_ENTRIES]
2:  mov x0, #0
    cbz x21, 9f
    ldr x9, [x20, #EE_ISSUE]
    str x9, [x22, #KQ_ISSUE]
    ldr w9, [x19, #EC_DRY_RUN]
    add x10, x20, #EE_WORDS
    cmp w9, #0
    csel x10, x10, xzr, ne
    str x10, [x22, #KQ_WORDS]
    mov x0, x22
    bl SYM(close_weighed)
    cbnz x0, 9f
    add x20, x20, #EE_SIZE
    sub x21, x21, #1
    b 2b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ============================================================================
// Write callback under locks: ec_apply(WRITE_CTX *wc, EC_CTX *ctx)
// ============================================================================
// Frame layout (736 bytes):
//   [sp, #0..95]     saved x29, x30, x19..x28
//   [sp, #96..103]   POLICY *pol
//   [sp, #104..111]  uint64_t pm_flags
//   [sp, #112..127]  STR now_rfc
//   [sp, #128..143]  STR whole_now_rfc
//   [sp, #144..159]  DATE whole_now
//   [sp, #160..167]  uint64_t new_cmt_id / max_cmt_id
//   [sp, #168..175]  uint32_t root_ghist / scratch
//   [sp, #176..207]  const char *vfields[4] (32B)
//   [sp, #208..271]  STR vmsgs[4] (64B)
//   [sp, #272..463]  POLICY_MOVE_CTX pmc (192B)
//   [sp, #464..559]  WISH wish (96B)
//   [sp, #560..655]  COMMENT new_cmt (96B)
//   [sp, #656..735]  scratch / ISSUE **changed / before / after
#define ECA_FRAME 736
.p2align 2
ec_apply:
    sub sp, sp, #ECA_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // wc
    mov x20, x1                     // ctx

    // 1. Load & validate policy.yaml (emits unknown-key warning once)
    str xzr, [sp, #96]
    add x0, x20, #EC_SETUP
    add x1, sp, #96
    bl SYM(policy_load)
    cbnz x0, .eca_ret
    ldr x21, [sp, #96]              // pol (may be 0)

    // 2. Find eligible open epics sorted by newest_key
    ldr x0, [x19, #WC_SET]
    add x1, x20, #EC_ENTRIES
    add x2, x20, #EC_NENTRIES
    bl ec_find_eligible
    cbnz x0, .eca_not_mine
    mov x0, x20
    mov x1, x21
    ldr x2, [x19, #WC_SET]
    ldr x3, [x19, #(WC_CHANGE + CH_DB)]
    ldr x9, [x19, #WC_IS_NO_DB]
    cmp x9, #0
    csel x3, x3, xzr, eq
    add x4, x19, #(WC_CHANGE + CH_ACTOR)
    bl ec_weigh
    cbnz x0, .eca_ret

    // If --dry-run (DB mode): no mutations, no last-touched
    ldr w9, [x20, #EC_DRY_RUN]
    cbz w9, 1f
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .eca_ret

1:  // If 0 eligible epics: no-op (even if --transition-comment is blank!)
    ldr x22, [x20, #EC_NENTRIES]
    cbnz x22, 2f
    str xzr, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED]
    mov x0, #0
    b .eca_ret

2:  // 3. Policy checks for each eligible epic (when policy.yaml exists)
    cbz x21, 10f

    // Detect if DB has gate_result_history rows (so policy_check_move returns NOT_MINE if a gate fails)
    mov x23, #PMF_CHECK_GRAPH
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 3f
    mov x0, x21
    bl SYM(policy_has_gates)
    cbz x0, 3f
    ldr x0, [x19, #(WC_CHANGE + CH_DB)]
    cbz x0, 3f
    str wzr, [sp, #168]
    mov w1, #1
    ADDR x2, ec_master_ghist_cb
    add x3, sp, #168
    bl SYM(tree_walk)
    tbnz x0, #63, .eca_not_mine
    ldr w1, [sp, #168]
    cbz w1, 3f
    ldr x0, [x19, #(WC_CHANGE + CH_PAGER)]
    add x2, sp, #160
    bl SYM(table_last)
    cbnz x0, .eca_not_mine
    ldr x9, [sp, #160]
    cbz x9, 3f
    orr x23, x23, #PMF_HAS_DB_GATE_HISTORY
3:  str x23, [sp, #104]             // pm_flags
    ldr x0, [x19, #(WC_CHANGE + CH_DB)]
    bl SYM(policy_results_in)

    ldr x24, [x20, #EC_ENTRIES]
    mov x25, #0
4:  cmp x25, x22
    b.hs 45f
    mov x9, #EE_SIZE
    madd x9, x25, x9, x24
    ldr x26, [x9, #EE_ISSUE]        // ISSUE *iss
    add x27, sp, #272               // POLICY_MOVE_CTX *pmc
    mov x9, #0
41: add x10, x27, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #PMC_SIZE
    b.lo 41b
    mov x0, x26
    mov x1, #I_ID
    add x2, x27, #PMC_ID
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    mov x0, x26
    mov x1, #I_STATUS
    add x2, x27, #PMC_FROM
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    ADDR x9, ec_s_closed
    mov x10, #6
    stp x9, x10, [x27, #PMC_TO]
    ADDR x9, ec_s_epic
    mov x10, #4
    stp x9, x10, [x27, #PMC_TYPE]
    mov x0, x26
    mov x1, #I_ACCEPTANCE
    add x2, x27, #PMC_ACCEPT
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    mov x0, x26
    mov x1, #I_PREREQUISITES
    add x2, x27, #PMC_PREREQ
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    mov x0, x26
    mov x1, #I_DESCRIPTION
    add x2, x27, #PMC_DESC
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    mov x0, x26
    mov x1, #I_DESIGN
    add x2, x27, #PMC_DESIGN
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    mov x0, x26
    mov x1, #I_NOTES
    add x2, x27, #PMC_NOTES
    bl SYM(issue_text)
    cbnz x0, .eca_not_mine
    ldr x9, [x26, #I_LABELS]
    ldr w10, [x26, #I_NLABELS]
    str x9, [x27, #PMC_LABELS]
    str x10, [x27, #PMC_NLABELS]
    ldr w9, [x26, #I_PRIORITY]
    str x9, [x27, #PMC_PRIO]
    ldr w9, [x20, #EC_HAS_CMT]
    str x9, [x27, #PMC_HAS_CMT]
    cbz w9, 42f
    ldp x9, x10, [x20, #EC_RAW_CMT]
    stp x9, x10, [x27, #PMC_COMMENT]
42: mov x0, x21
    mov x1, x27
    ldr x2, [sp, #104]
    mov x3, #0
    mov x4, #0
    bl SYM(policy_check_move)
    cbnz x0, .eca_ret
    add x25, x25, #1
    b 4b

45: // workflow.capacity for all of them together. br says nothing about who acts here
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    add x27, sp, #272               // CAPQ
    stp x0, x22, [x27, #CQ_ISSUES]
    mov x9, #0
46: cmp x9, x22
    b.hs 47f
    ldr x10, [x24, #EE_ISSUE]
    add x24, x24, #EE_SIZE
    str x10, [x0, x9, lsl #3]
    add x9, x9, #1
    b 46b
47: stp x19, x21, [x27, #CQ_WC]
    add x9, x20, #EC_LINE
    stp x9, xzr, [x27, #CQ_LINE]
    add x9, x19, #(WC_CHANGE + CH_ACTOR)
    ldr x10, [x19, #(WC_CHANGE + CH_NOW)]
    stp x9, x10, [x27, #CQ_ACTOR]
    ADDR x9, ec_s_closed
    mov x10, #6
    stp x9, x10, [sp, #112]
    add x9, sp, #112
    str x9, [x27, #CQ_TO]
    mov x0, x27
    bl SYM(capacity_check)
    ldp x9, x10, [x27, #CQ_WARNS]
    stp x9, x10, [x20, #EC_WARNS]
    cbnz x0, .eca_ret

10: // 4. Validate --transition-comment and clock for each eligible epic (diagnose_epic_close_error order)
    ldr w9, [x20, #EC_HAS_CMT]
    cbz w9, 12f
    ldp x0, x1, [x20, #EC_RAW_CMT]
    add x2, x20, #EC_CMT_TRIM
    bl ec_trim_utf8
    // Collect validation errors into vfields[4], vmsgs[4]
    mov x25, #0                     // nerrs
    add x26, sp, #176               // vfields
    add x27, sp, #208               // vmsgs
    ldp x0, x1, [x20, #EC_CMT_TRIM]
    cbnz x1, 101f
    ADDR x9, ec_f_content
    str x9, [x26, x25, lsl #3]
    ADDR x9, ec_v_empty
    mov x10, #ec_v_empty_len
    add x11, x27, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
    b 103f
101:
    // Check embedded NUL byte
    mov x9, #0
102:
    cmp x9, x1
    b.hs 103f
    ldrb w10, [x0, x9]
    cbnz w10, 1025f
    ADDR x9, ec_f_content
    str x9, [x26, x25, lsl #3]
    ADDR x9, ec_v_nul
    mov x10, #ec_v_nul_len
    add x11, x27, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
    b 103f
1025:
    add x9, x9, #1
    b 102b
103:
    ldp x0, x1, [x19, #(WC_CHANGE + CH_ACTOR)]
    bl SYM(write_is_blank)
    cbz x0, 104f
    ADDR x9, ec_f_author
    str x9, [x26, x25, lsl #3]
    ADDR x9, ec_v_empty
    mov x10, #ec_v_empty_len
    add x11, x27, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
104:
    ldr x9, [x19, #(WC_CHANGE + CH_ACTOR + 8)]
    cmp x9, #200
    b.ls 105f
    ADDR x9, ec_f_author
    str x9, [x26, x25, lsl #3]
    ADDR x9, ec_v_200
    mov x10, #ec_v_200_len
    add x11, x27, x25, lsl #4
    stp x9, x10, [x11]
    add x25, x25, #1
105:
    cbz x25, 12f
    mov x0, x26
    mov x1, x27
    mov x2, x25
    bl ec_emit_val_errors
    b .eca_ret

12: // Check clock >= created_at for every eligible epic
    ldr x24, [x20, #EC_ENTRIES]
    ldr x25, [x19, #(WC_CHANGE + CH_NOW)]     // now_sec
    ldr w26, [x19, #(WC_CHANGE + CH_NOW + 8)] // now_ns
    mov x27, #0
13: cmp x27, x22
    b.hs 15f
    mov x9, #EE_SIZE
    madd x9, x27, x9, x24
    ldr x28, [x9, #EE_ISSUE]
    ldr x9, [x28, #I_CREATED_SEC]
    cmp x25, x9
    b.lt 14f
    b.gt 135f
    ldr w10, [x28, #I_CREATED_NS]
    cmp w26, w10
    b.lo 14f
135:
    add x27, x27, #1
    b 13b
14: // updated_at & closed_at cannot be before created_at
    add x26, sp, #176
    add x27, sp, #208
    ADDR x9, ec_f_updated_at
    str x9, [x26]
    ADDR x9, ec_f_closed_at
    str x9, [x26, #8]
    ADDR x9, ec_v_before
    mov x10, #ec_v_before_len
    stp x9, x10, [x27]
    stp x9, x10, [x27, #16]
    mov x0, x26
    mov x1, x27
    mov x2, #2
    bl ec_emit_val_errors
    b .eca_ret

15: // Compute max_cmt_id for --no-db comments (write_run handles WC_HAS_WISP via w_nodb_wisp_fail)
    ldr x9, [x19, #WC_IS_NO_DB]
    cbz x9, 20f
    str xzr, [sp, #160]
    ldr w9, [x20, #EC_HAS_CMT]
    cbz w9, 20f
    ldr x9, [x19, #WC_SET]
    ldp x24, x25, [x9, #S_ISSUES]
    mov x26, #0                     // max_cmt_id
16: cbz x25, 18f
    ldr x9, [x24, #I_COMMENTS]
    ldr w10, [x24, #I_NCOMMENTS]
17: cbz w10, 175f
    ldr x11, [x9, #C_NUMBER]
    cmp x11, x26
    csel x26, x11, x26, hi
    add x9, x9, #COMMENT_SIZE
    sub w10, w10, #1
    b 17b
175:
    add x24, x24, #ISSUE_SIZE
    sub x25, x25, #1
    b 16b
18: mov x9, #0x7fffffffffffffff
    sub x9, x9, x22
    cmp x26, x9
    b.hi .eca_full
    str x26, [sp, #160]

20: // 5. Format now_rfc (with nanos) and whole_now_rfc (ns = 0 for comment created_at)
    add x0, x19, #(WC_CHANGE + CH_NOW)
    add x1, sp, #112
    bl SYM(write_date_str)
    ldr x9, [x19, #(WC_CHANGE + CH_NOW)]
    str x9, [sp, #144]
    str xzr, [sp, #152]
    add x0, sp, #144
    add x1, sp, #128
    bl SYM(write_date_str)

    // Initialize WISH at [sp, #464..559] (zeroed, WH_COMMENT set if --transition-comment)
    add x23, sp, #464
    mov x9, #0
21: add x10, x23, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #WH_SIZE
    b.lo 21b
    ldr w9, [x20, #EC_HAS_CMT]
    cbz w9, 22f
    ldp x9, x10, [x20, #EC_CMT_TRIM]
    stp x9, x10, [x23, #WH_COMMENT]
22: str x23, [x19, #(WC_CHANGE + CH_WISH)]

    // Allocate const ISSUE *changed[nelig]
    lsl x0, x22, #3
    bl SYM(arena_alloc)
    str x0, [sp, #656]              // changed array

    // 6. Close each eligible epic in newest_key order
    mov x24, #0                     // i = 0..nelig-1
30: cmp x24, x22
    b.hs 50f
    ldr x9, [x20, #EC_ENTRIES]
    mov x10, #EE_SIZE
    madd x9, x24, x10, x9
    ldr x25, [x9, #EE_ISSUE]        // set issue ptr

    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x26, x0                     // before ISSUE*
    mov x0, #ISSUE_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // after ISSUE*

    // Load full issue (including comments!) into `before`
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 31f
    add x0, x20, #EC_SETUP
    ldp x1, x2, [x25, #I_ID]
    mov x3, x26
    bl SYM(issue_one)
    cbnz x0, .eca_not_mine
    b 32f
31: mov x0, x26
    mov x1, x25
    bl ec_copy_issue

32: mov x0, x27
    mov x1, x26
    bl ec_copy_issue

    // Mutate `after`: status="closed", closed_at=now_rfc, updated_at=now_rfc, close_reason="All children completed", clear deleted_*
    ADDR x9, ec_s_closed
    mov x10, #6
    stp x9, x10, [x27, #I_STATUS]
    ldr w9, [x27, #I_BITS]
    orr w9, w9, #IB_TERMINAL
    str w9, [x27, #I_BITS]

    ldp x9, x10, [sp, #112]         // now_rfc
    stp x9, x10, [x27, #I_UPDATED_AT]
    stp x9, x10, [x27, #I_CLOSED_AT]
    ldr x9, [x19, #(WC_CHANGE + CH_NOW)]
    ldr w10, [x19, #(WC_CHANGE + CH_NOW + 8)]
    str x9, [x27, #I_UPDATED_SEC]
    str w10, [x27, #I_UPDATED_NS]

    ADDR x9, ec_s_reason
    mov x10, #22
    stp x9, x10, [x27, #I_CLOSE_REASON]

    ldr x9, [x27, #(I_DELETED_AT + 8)]   // as `close` does: without a date the other three stay
    cbz x9, 33f
    // Clear deleted_* & original_type (push_undeleted)
    stp xzr, xzr, [x27, #I_DELETED_AT]
    stp xzr, xzr, [x27, #I_DELETED_BY]
    stp xzr, xzr, [x27, #I_DELETE_REASON]
    stp xzr, xzr, [x27, #I_ORIGINAL_TYPE]
    ldr x9, [x27, #I_RAW]
    mov x10, #1
    lsl x11, x10, #(I_DELETED_AT / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_DELETED_BY / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_DELETE_REASON / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_ORIGINAL_TYPE / 16)
    bic x9, x9, x11
    str x9, [x27, #I_RAW]
33:
    // Clear I_RAW bits for every mutated STR field
    ldr x9, [x27, #I_RAW]
    mov x10, #1
    lsl x11, x10, #(I_STATUS / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_UPDATED_AT / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_CLOSED_AT / 16)
    bic x9, x9, x11
    lsl x11, x10, #(I_CLOSE_REASON / 16)
    bic x9, x9, x11
    str x9, [x27, #I_RAW]

    // DB update: change_issue + optional change_comment
    ldr x9, [x19, #WC_IS_NO_DB]
    cbnz x9, 35f

    bl SYM(change_closes)
    add x0, x19, #WC_CHANGE
    mov x1, x26                     // before
    mov x2, x27                     // after
    bl SYM(change_issue)
    cbnz x0, .eca_not_mine

    ldr w9, [x20, #EC_HAS_CMT]
    cbz w9, 38f
    // Build COMMENT at [sp, #560]
    add x28, sp, #560
    str xzr, [x28, #C_NUMBER]
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x28, #C_ISSUE_ID]
    ldp x9, x10, [x19, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x28, #C_AUTHOR]
    ldp x9, x10, [x20, #EC_CMT_TRIM]
    stp x9, x10, [x28, #C_TEXT]
    ldp x9, x10, [sp, #128]         // whole_now_rfc
    stp x9, x10, [x28, #C_CREATED_AT]
    ldr x9, [sp, #144]              // whole_now.sec
    str x9, [x28, #C_ORDER]
    str xzr, [x28, #(C_ORDER + 8)]
    add x0, x19, #WC_CHANGE
    mov x1, x27
    mov x2, x28
    add x3, sp, #160                // &new_cmt_id
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .eca_full
    cbnz x0, .eca_not_mine
    ldr x9, [sp, #160]
    str x9, [x28, #C_NUMBER]
    mov x0, x27
    mov x1, x28
    bl ec_append_comment
    b 38f

35: // --no-db optional comment
    ldr w9, [x20, #EC_HAS_CMT]
    cbz w9, 38f
    ldr x9, [sp, #160]
    add x9, x9, #1
    str x9, [sp, #160]
    add x28, sp, #560
    str x9, [x28, #C_NUMBER]
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x28, #C_ISSUE_ID]
    ldp x9, x10, [x19, #(WC_CHANGE + CH_ACTOR)]
    stp x9, x10, [x28, #C_AUTHOR]
    ldp x9, x10, [x20, #EC_CMT_TRIM]
    stp x9, x10, [x28, #C_TEXT]
    ldp x9, x10, [sp, #128]
    stp x9, x10, [x28, #C_CREATED_AT]
    ldr x9, [sp, #144]
    str x9, [x28, #C_ORDER]
    str xzr, [x28, #(C_ORDER + 8)]
    mov x0, x27
    mov x1, x28
    bl ec_append_comment

38: ldr x9, [sp, #656]
    str x27, [x9, x24, lsl #3]      // changed[i] = after
    add x24, x24, #1
    b 30b

50: ldr x9, [sp, #656]
    str x9, [x19, #WC_CHANGED]
    str x22, [x19, #WC_NCHANGED]
    stp xzr, xzr, [x19, #WC_TOUCHED] // epic close-eligible NEVER writes last-touched
    mov x0, #0
    b .eca_ret

.eca_full:                          // no number is left
    ADDR x0, ec_e_db_full
    mov x1, #ec_e_db_full_len
    bl SYM(error_database)
    b .eca_ret
.eca_not_mine:
    mov x0, #NOT_MINE
.eca_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #ECA_FRAME
    ret

// ec_clean_str(x0 = p, x1 = n, x2 = STR *out): sanitizes text via out_clean into arena.
.p2align 2
ec_clean_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    add x0, x22, #1
    bl SYM(arena_alloc)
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
    str x21, [x20, #CTX_OUT_LEN]
    stp x0, x22, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ec_emit_none_rich(void): renders "No epics eligible for closure" panel (border = ST_NONE).
.p2align 2
ec_emit_none_rich:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    mov x1, #ST_DIM
    ADDR x2, ec_p_none_txt
    mov x3, #ec_p_none_txt_len
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ec_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, #ST_BOLD
    ADDR x1, ec_p_title
    mov x2, #ec_p_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ============================================================================
// Public entry points: cmd_epic, cmd_epic_close_eligible
// ============================================================================

// int64_t cmd_epic(void): dispatches `br epic close-eligible` (returns NOT_MINE for `epic status` until wired).
FN(cmd_epic)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(line_cmd_id)
    cmp x0, #CMD_EPIC_CLOSE_ELIGIBLE
    b.eq 1f
    cmp x0, #CMD_EPIC_STATUS
    b.eq 2f
    mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
1:  ldp x29, x30, [sp], #16
    b SYM(cmd_epic_close_eligible)
2:  ldp x29, x30, [sp], #16
    b SYM(cmd_epic_status)
END(cmd_epic)

// int64_t cmd_epic_close_eligible(void): `br epic close-eligible [--dry-run] [--transition-comment TEXT]`
FN(cmd_epic_close_eligible)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR tmp

    // Refuse non-empty RUST_LOG
    ADDR x0, ec_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .cec_not_mine

1:  mov x0, #EC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // EC_CTX *ctx

    mov x0, #CMD_EPIC_CLOSE_ELIGIBLE
    add x1, x19, #EC_LINE
    bl SYM(line_command)
    cbnz x0, .cec_not_mine

    add x20, x19, #EC_LINE
    mov x0, x20
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .cec_not_mine

    // No positional words allowed
    ldr w9, [x20, #L_NWORDS]
    cbnz w9, .cec_not_mine

    mov x0, x20
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #EC_DRY_RUN]

    mov x0, x20
    mov w1, #OPT_TRANSITION_COMMENT
    bl SYM(line_value)
    cbz x0, 2f
    mov x21, x0
    bl ec_c_len
    mov x22, x0
    stp x21, x22, [x19, #EC_RAW_CMT]
    mov w9, #1
    str w9, [x19, #EC_HAS_CMT]
    cbz x22, 2f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbz x0, .cec_not_mine

2:  // Open tracker without blanket policy.yaml refusal
    add x0, x19, #EC_SETUP
    bl SYM(setup_open_change)
    cbnz x0, .cec_ret
    bl SYM(setup_prefix_unusable)
    cbz x0, 25f
    add x0, x19, #EC_SETUP
    bl SYM(setup_config_said)
    b .cec_not_mine
25:

    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_FLAGS]
    and w10, w21, #F_JSON
    str w10, [x19, #EC_IS_JSON]
    and w11, w21, #F_QUIET
    str w11, [x19, #EC_IS_QUIET]
    ubfx w12, w21, #1, #1           // F_NO_DB
    str w12, [x19, #EC_IS_NO_DB]

    // Detect rich TTY panel mode BEFORE taking locks or mutating files
    cbnz w10, 3f
    cbnz w11, 3f
    tst x21, #F_TOON
    b.ne 3f
    bl SYM(rich_mode)
    tbnz x0, #63, .cec_not_mine
    cbz x0, 3f
    bl SYM(rich_width)
    tbnz x0, #63, .cec_not_mine
    mov w9, #1
    str w9, [x19, #EC_IS_RICH]

3:
35: // Special read-only path for --dry-run --no-db (no lock files created!)
    ldr w9, [x19, #EC_DRY_RUN]
    cbz w9, 10f
    ldr w10, [x19, #EC_IS_NO_DB]
    cbz w10, 10f
    add x0, x19, #EC_SETUP
    add x1, x19, #EC_SET
    bl SYM(issue_all)
    cbnz x0, .cec_not_mine
    add x0, x19, #EC_SET
    add x1, x19, #EC_ENTRIES
    add x2, x19, #EC_NENTRIES
    bl ec_find_eligible
    cbnz x0, .cec_not_mine
    add x0, x19, #EC_SETUP
    add x1, x19, #EC_POLICY
    bl SYM(policy_load)
    cbnz x0, .cec_ret
    mov x0, x19
    ldr x1, [x19, #EC_POLICY]
    add x2, x19, #EC_SET
    mov x3, #0
    mov x4, #0
    bl ec_weigh
    cbnz x0, .cec_ret
    mov x0, x19
    bl ec_emit_dry_page
    b .cec_ret

10: // All other cases (including DB --dry-run) run under write_run
    add x0, x19, #EC_SETUP
    ldr w1, [x19, #EC_DRY_RUN]      // WRF_NO_EXPORT: br counts a dry run among the commands that change nothing
    ADDR x9, SYM(g_sync)            // and so it doesn't touch .sync.lock (sync_settle, commit.S)
    str x1, [x9, #16]
    cmp w1, #0
    cset x1, ne
    ADDR x2, ec_apply
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .cec_ret

    // ---- Step 5: emit answer ----
    ldr w9, [x19, #EC_DRY_RUN]
    cbz w9, 20f
    mov x0, x19
    bl ec_emit_dry_page
    b .cec_ret

20: ldr x21, [x19, #EC_NENTRIES]
    ldr w9, [x19, #EC_IS_JSON]
    cbz w9, 40f

    // JSON output
    cbnz x21, 21f
    ADDR x0, ec_j_none
    mov x1, #ec_j_none_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cec_ret
21: ADDR x0, ec_j_closed
    mov x1, #ec_j_closed_len
    bl SYM(out_bytes)
    ldr x20, [x19, #EC_ENTRIES]
    mov x22, #0
22: cmp x22, x21
    b.hs 24f
    cbz x22, 23f
    ADDR x0, ec_j_comma
    mov x1, #1
    bl SYM(out_bytes)
23: mov x9, #EE_SIZE
    madd x9, x22, x9, x20
    ldr x0, [x9, #EE_ISSUE]
    mov x1, #I_ID
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, .cec_not_mine
    ldp x0, x1, [sp, #48]
    bl SYM(out_quoted)
    add x22, x22, #1
    b 22b
24: ADDR x0, ec_j_count
    mov x1, #ec_j_count_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ldp x0, x1, [x19, #EC_WARNS]
    bl SYM(capacity_json)
    ADDR x0, ec_j_end
    mov x1, #ec_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cec_ret

40: // Plain text or Rich TTY panel output (unless -q)
    ldr w9, [x19, #EC_IS_QUIET]
    cbnz w9, 49f
    ldr w9, [x19, #EC_IS_RICH]
    cbnz w9, 45f
    cbnz x21, 41f
    ADDR x0, ec_t_none
    mov x1, #ec_t_none_len
    bl SYM(out_bytes)
    mov x0, #0
    b .cec_ret
41: ADDR x0, ec_t_done_1
    mov x1, #ec_t_done_1_len
    bl SYM(out_bytes)
    mov x0, x21
    bl SYM(out_u64)
    ADDR x0, ec_t_done_2
    mov x1, #ec_t_done_2_len
    bl SYM(out_bytes)
    ldr x20, [x19, #EC_ENTRIES]
    mov x22, #0
42: cmp x22, x21
    b.hs 485f
    ADDR x0, ec_t_bullet
    mov x1, #ec_t_bullet_len
    bl SYM(out_bytes)
    mov x9, #EE_SIZE
    madd x9, x22, x9, x20
    ldr x0, [x9, #EE_ISSUE]
    mov x1, #I_ID
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, .cec_not_mine
    ldp x0, x1, [sp, #48]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ec_t_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x22, x22, #1
    b 42b

45: // Rich TTY panel: "Epic Close" (border = ST_NONE)
    cbnz x21, 46f
    bl ec_emit_none_rich
    b 49f
46: mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0                     // body TXT *
    mov x1, #ST_SUCCESS
    ADDR x2, ec_p_cls_chk
    mov x3, #ec_p_cls_chk_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #ST_SUCCESS
    ADDR x2, ec_p_cls_1
    mov x3, #ec_p_cls_1_len
    bl SYM(txt_add)
    mov x0, x20
    mov x1, x21
    bl SYM(txt_number)
    mov x0, x20
    cmp x21, #1
    b.ne 461f
    ADDR x1, ec_p_cls_sg
    mov x2, #ec_p_cls_sg_len
    b 462f
461: ADDR x1, ec_p_cls_pl
    mov x2, #ec_p_cls_pl_len
462: bl SYM(txt_put)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, ec_t_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x22, #0
47: cmp x22, x21
    b.hs 48f
    mov x0, x20
    mov x1, #ST_DIM
    ADDR x2, ec_p_bul
    mov x3, #ec_p_bul_len
    bl SYM(txt_add)
    ldr x9, [x19, #EC_ENTRIES]
    mov x10, #EE_SIZE
    madd x9, x22, x10, x9
    ldr x0, [x9, #EE_ISSUE]
    mov x1, #I_ID
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, .cec_not_mine
    ldp x0, x1, [sp, #48]
    add x2, sp, #48
    bl ec_clean_str
    mov x0, x20
    mov x1, #ST_SECTION
    ldp x2, x3, [sp, #48]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, ec_t_nl
    mov x3, #1
    bl SYM(txt_add)
    add x22, x22, #1
    b 47b
48: mov x0, #ST_BOLD
    ADDR x1, ec_p_title
    mov x2, #ec_p_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_NONE
    bl SYM(panel_out)
485:
    ldp x0, x1, [x19, #EC_WARNS]
    ldr w2, [x19, #EC_IS_RICH]
    bl SYM(capacity_say)
49: mov x0, #0
    b .cec_ret

.cec_not_mine:
    mov x0, #NOT_MINE
.cec_ret:
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_epic_close_eligible)

NOTE_STACK
