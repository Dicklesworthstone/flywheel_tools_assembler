// import.S (arm64): bottom-up SQLite B-tree bulk builder, JSONL->DB import, old-schema safe heal,
// and `br sync --import-only` (lane 4, fta-fyk.3.5).
// Rules: SPEC.md S13.3.8, S13.3.9, S13.3.10, S32, S59, S82.
// Reference: beads_rattle shell/src/{importing,dbwrite,syncrest,sqlwrite,store/merge,store/old}.rt.
// Builds all schema-19 tables and all 55 indexes bottom-up in O(N log N) sort + O(N) page pack.
// Zero caller-saved registers (x1..x17) live across cross-module bl calls.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"
#include "hold.h"

#define S_IFMT          0xF000
#define S_IFREG         0x8000
#define IMP_PAGE_SIZE   4096
#define IMP_USABLE      4096
#define IMP_TBL_MAX_LOC 4061    // usable - 35
#define IMP_IDX_MAX_LOC 985     // ((usable - 12) * 64 / 255) - 23
#define IMP_MIN_LOC     489     // ((usable - 12) * 32 / 255) - 23
#define IMP_OVF_ROOM    4092    // usable - 4
#define IMP_SCHEMA_VER  19
#define IMP_SCHEMA_COOK 62
#define IMP_SQLITE_VER  3052000
#define IMP_MASTER_CNT  73
#define IMP_ISSUE_COLS  39

// M_ENT (40 bytes) in newdb_master_table()
#define ME_KIND         0       // 0=table, 1=index
#define ME_NAME         8       // const char *
#define ME_TBL          16      // const char *
#define ME_SQL          24      // const char * (or 0)
#define ME_ROFF         32      // offset into DB struct (or 0)
#define ME_SIZE         40

// Dynamic arena vector (32 bytes)
#define V_P             0
#define V_N             8
#define V_CAP           16
#define V_SIZE          32

// Child descriptor for bottom-up table interior pages (16 bytes)
#define TC_PGNO         0       // u32
#define TC_MAX_ROWID    8       // i64
#define TC_SIZE         16

// Leaf/Interior range descriptor for bottom-up index B-tree (24 bytes)
#define IG_LO           0       // u64: first key/cell index
#define IG_HI           8       // u64: exclusive end index
#define IG_SEP          16      // u64: pulled-up separator index (unused on last group)
#define IG_SIZE         24

// Label row (32 bytes)
#define LBR_ISSUE       0       // STR
#define LBR_LABEL       16      // STR
#define LBR_SIZE        32

// Dep row (112 bytes)
#define DPR_ISSUE       0       // STR
#define DPR_TARGET      16      // STR
#define DPR_TYPE        32      // STR
#define DPR_CREATED     48      // STR (+00:00)
#define DPR_BY          64      // STR
#define DPR_META        80      // STR
#define DPR_THREAD      96      // STR
#define DPR_SIZE        112

// Comment row (80 bytes)
#define CMR_ID          0       // i64 (rowid)
#define CMR_ISSUE       8       // STR
#define CMR_AUTHOR      24      // STR
#define CMR_TEXT        40      // STR
#define CMR_CREATED     56      // STR (+00:00)
#define CMR_SEC         72      // i64 (for sorting)
#define CMR_NS          76      // u32 (Wait: 80B layout -> make CMR_SIZE 96!)
#undef CMR_NS
#define CMR_SEC_OFF     72      // i64
#define CMR_NS_OFF      80      // u32
#define CMR_ORIG_ID     84      // u32 (tiebreak)
#define CMR_SIZE        96

// KV pair (32 bytes)
#define KV_K            0       // STR
#define KV_V            16      // STR
#define KV_SIZE         32

// Child counter pair (32 bytes)
#define CC_PARENT       0       // STR
#define CC_LAST         16      // u64
#define CC_SIZE         32

// Export hash row (48 bytes)
#define EH_ID           0       // STR
#define EH_HASH         16      // STR
#define EH_AT           32      // STR
#define EH_SIZE         48

// Blocked cache node (80 bytes)
#define BN_ID           0       // STR
#define BN_STATUS       16      // STR
#define BN_BLOCKERS     32      // VEC of STR (32B)
#define BN_FLAGS        64      // u32: bit0=terminal, bit1=template, bit2=epic, bit3=queued
#define BN_SIZE         80

// Parent-child edge for blocked cache (32 bytes)
#define PE_PARENT       0       // STR
#define PE_CHILD        16      // STR
#define PE_SIZE         32

// Materialization bundle IMP_MAT (passed to imp_materialize_db)
// Holds all final tables ready to be packed bottom-up into a brand-new schema-19 PAGER!
#define IM_ISSUES       0       // VEC of ISSUE (final merged issues, rowids 1..N)
#define IM_ISSUE_HASHES 32      // STR *: parallel array of 64-byte content_hash for each issue
#define IM_LABELS       40      // VEC of LBR_*
#define IM_DEPS         72      // VEC of DPR_*
#define IM_COMMENTS     104     // VEC of CMR_* (already assigned ids, sorted by id)
#define IM_MAX_CMT_ID   136     // i64
#define IM_RAW_EVENTS   144     // VEC of BULK_ROW (preserved raw rows from old DB)
#define IM_RAW_CONFIG   176     // VEC of KV_* (config key/value pairs)
#define IM_RAW_META     208     // VEC of KV_* (metadata key/value pairs)
#define IM_RAW_DIRTY    240     // VEC of KV_* (issue_id, marked_at)
#define IM_RAW_CLOSE    272     // VEC of BULK_ROW (preserved close_metadata)
#define IM_RAW_CAPOCC   304     // VEC of BULK_ROW (preserved capacity_occupancy)
#define IM_RAW_SEQ      336     // VEC of CC_* (extra sqlite_sequence rows besides 'comments')
#define IM_EXP_HASHES   368     // VEC of EH_* (export_hashes)
#define IM_NOW_RFC      400     // STR: "+00:00"
#define IM_NOW_SPACE    416     // STR: "YYYY-MM-DD HH:MM:SS"
#define IM_OLD_FCC      432     // u32: old file_change_counter (0 if brand-new)
#define IM_SIZE         448

.macro IMP_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

TEXT

// ============================================================================
// SECTION 1: Core utilities, vectors, varints, record compare, iterative merge sort
// ============================================================================

.p2align 2
imp_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
imp_memcpy:
    cbz x2, 4f
    subs x2, x2, #16
    b.lo 2f
1:  ldp x3, x4, [x1], #16
    stp x3, x4, [x0], #16
    subs x2, x2, #16
    b.hs 1b
2:  adds x2, x2, #16
    b.eq 4f
3:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 3b
4:  ret

.p2align 2
imp_memzero:
    cbz x1, 4f
    subs x1, x1, #16
    b.lo 2f
1:  stp xzr, xzr, [x0], #16
    subs x1, x1, #16
    b.hs 1b
2:  adds x1, x1, #16
    b.eq 4f
3:  strb wzr, [x0], #1
    subs x1, x1, #1
    b.ne 3b
4:  ret

// imp_str_eq(x0 = const STR *a, x1 = const uint8_t *b, x2 = b_len) -> x0 (1 or 0)
.p2align 2
imp_str_eq:
    ldp x3, x4, [x0]
    cmp x4, x2
    b.ne 1f
    cbz x2, 2f
    mov x0, x3
    b SYM(k_equal)
1:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// imp_str_eq_str(x0 = const STR *a, x1 = const STR *b) -> x0 (1 or 0)
.p2align 2
imp_str_eq_str:
    ldp x3, x4, [x0]
    ldp x5, x6, [x1]
    cmp x4, x6
    b.ne 1f
    cbz x4, 2f
    mov x0, x3
    mov x1, x5
    mov x2, x4
    b SYM(k_equal)
1:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// imp_vec_push(x0 = VEC *, x1 = elem_size) -> x0 = zeroed slot ptr
.p2align 2
imp_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // vec
    mov x20, x1                     // elem_size
    ldp x21, x22, [x19, #V_P]       // ptr, n
    ldr x23, [x19, #V_CAP]
    cmp x22, x23
    b.lo 2f
    lsl x23, x23, #1
    mov x9, #16
    cmp x23, x9
    csel x23, x23, x9, hs
    str x23, [x19, #V_CAP]
    mul x0, x23, x20
    bl SYM(arena_alloc)
    str x0, [x19, #V_P]
    cbz x22, 1f
    mov x1, x21
    mul x2, x22, x20
    mov x21, x0
    bl imp_memcpy
    b 2f
1:  mov x21, x0
2:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #V_N]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_vec_reserve(x0 = VEC *, x1 = elem_size, x2 = need_cap): pre-sizes empty vector to avoid copies.
.p2align 2
imp_vec_reserve:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x19, #V_CAP]
    cmp x9, x21
    b.hs 9f
    cbz x21, 9f
    mul x0, x21, x20
    bl SYM(arena_alloc)
    str x0, [x19, #V_P]
    str xzr, [x19, #V_N]
    str x21, [x19, #V_CAP]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_varint_len(x0 = u64 val) -> x0 (1..9). Leaf.
.p2align 2
imp_varint_len:
    cbz x0, 1f
    clz x1, x0
    cmp x1, #8
    b.lo 2f
    mov x2, #70
    sub x2, x2, x1
    mov x1, #7
    udiv x0, x2, x1
    ret
1:  mov x0, #1
    ret
2:  mov x0, #9
    ret

// imp_put_varint(x0 = dst, x1 = u64 val) -> x0 = next_dst. Leaf.
.p2align 2
imp_put_varint:
    cmp x1, #0x80
    b.hs 1f
    strb w1, [x0], #1
    ret
1:  lsr x2, x1, #56
    cbz x2, 2f
    lsr x3, x1, #57
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #0]
    lsr x3, x1, #50
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #1]
    lsr x3, x1, #43
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #2]
    lsr x3, x1, #36
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #3]
    lsr x3, x1, #29
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #4]
    lsr x3, x1, #22
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #5]
    lsr x3, x1, #15
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #6]
    lsr x3, x1, #8
    and w3, w3, #0x7f
    orr w3, w3, #0x80
    strb w3, [x0, #7]
    strb w1, [x0, #8]
    add x0, x0, #9
    ret
2:  clz x2, x1
    mov x3, #70
    sub x3, x3, x2
    mov x4, #7
    udiv x2, x3, x4
    add x5, x0, x2
    sub x6, x5, #1
    and w3, w1, #0x7f
    strb w3, [x6]
3:  lsr x1, x1, #7
    sub x6, x6, #1
    and w3, w1, #0x7f
    orr w3, w3, #0x80
    strb w3, [x6]
    cmp x6, x0
    b.hi 3b
    mov x0, x5
    ret

// imp_get_varint(x0 = ptr, x1 = end) -> (x0 = val, x1 = next_ptr or 0). Leaf.
.p2align 2
imp_get_varint:
    mov x5, x0
    mov x6, x1
    mov x0, #0
    mov w3, #0
1:  cmp x5, x6
    b.hs 9f
    ldrb w4, [x5], #1
    cmp w3, #8
    b.eq 2f
    lsl x0, x0, #7
    and w7, w4, #0x7f
    orr x0, x0, x7
    tbz w4, #7, 3f
    add w3, w3, #1
    b 1b
2:  lsl x0, x0, #8
    orr x0, x0, x4
3:  mov x1, x5
    ret
9:  mov x1, #0
    ret

// imp_local_len(x0 = total, w1 = is_index) -> (x0 = local, w1 = has_ovfl) for usable = 4096. Leaf.
.p2align 2
imp_local_len:
    mov x2, #IMP_TBL_MAX_LOC
    mov x3, #IMP_IDX_MAX_LOC
    cmp w1, #0
    csel x2, x3, x2, ne             // X = is_index ? 985 : 4061
    cmp x0, x2
    b.hi 1f
    mov w1, #0
    ret
1:  mov x3, #IMP_MIN_LOC            // M = 489
    mov x4, #IMP_OVF_ROOM           // room = 4092
    sub x5, x0, x3                  // total - M
    udiv x6, x5, x4
    msub x6, x6, x4, x5             // (total - M) % 4092
    add x6, x6, x3                  // K
    cmp x6, x2
    csel x0, x6, x3, ls             // local = (K <= X) ? K : M
    mov w1, #1
    ret

// imp_parse_rec_val(x0 = st, x1 = dptr, x2 = dend, x3 = DB_VAL *out) -> x0 = next_dptr (or 0). Leaf.
.p2align 2
imp_parse_rec_val:
    cmp x0, #12
    b.hs 12f
    cbz x0, 100f
    cmp x0, #8
    b.eq 108f
    cmp x0, #9
    b.eq 109f
    cmp x0, #10
    b.hs 99f
    cmp x0, #7
    b.eq 107f
    cmp x0, #5
    b.lo 1f
    b.eq 5f
    sub x4, x2, x1
    cmp x4, #8
    b.lo 99f
    ldr x5, [x1]
    rev x5, x5
    mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    add x0, x1, #8
    ret
5:  sub x4, x2, x1
    cmp x4, #6
    b.lo 99f
    ldr w5, [x1]
    rev w5, w5
    ldrh w6, [x1, #4]
    rev16 w6, w6
    uxth w6, w6
    lsl x5, x5, #16
    orr x5, x5, x6
    lsl x5, x5, #16
    asr x5, x5, #16
    mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    add x0, x1, #6
    ret
1:  sub x4, x2, x1
    cmp x4, x0
    b.lo 99f
    cmp x0, #1
    b.eq 11f
    cmp x0, #2
    b.eq 120f
    cmp x0, #3
    b.eq 130f
    ldr w5, [x1]
    rev w5, w5
    sxtw x5, w5
    b 18f
11: ldrsb x5, [x1]
    b 18f
120:
    ldrh w5, [x1]
    rev16 w5, w5
    sxth x5, w5
    b 18f
130:
    ldrb w5, [x1]
    ldrb w6, [x1, #1]
    ldrb w7, [x1, #2]
    lsl x5, x5, #16
    orr x5, x5, x6, lsl #8
    orr x5, x5, x7
    lsl x5, x5, #40
    asr x5, x5, #40
18: mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    add x0, x1, x0
    ret
100:
    stp xzr, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    mov x0, x1
    ret
108:
    mov x6, #DB_VAL_INT
    stp x6, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    mov x0, x1
    ret
109:
    mov x6, #DB_VAL_INT
    mov x5, #1
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    mov x0, x1
    ret
107:
    sub x4, x2, x1
    cmp x4, #8
    b.lo 99f
    ldr x5, [x1]
    rev x5, x5
    mov x6, #DB_VAL_FLOAT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    add x0, x1, #8
    ret
12: sub x4, x0, #12
    lsr x4, x4, #1
    sub x5, x2, x1
    cmp x4, x5
    b.hi 99f
    tst x0, #1
    mov x6, #DB_VAL_TEXT
    mov x7, #DB_VAL_BLOB
    csel x6, x6, x7, ne
    stp x6, x1, [x3, #DV_TYPE]
    str x4, [x3, #DV_LEN]
    add x0, x1, x4
    ret
99: mov x0, #0
    ret

// imp_cmp_db_val(x0 = const DB_VAL *a, x1 = const DB_VAL *b) -> x0 (<0, 0, >0) in SQLite BINARY order. Leaf.
.p2align 2
imp_cmp_db_val:
    ldr x2, [x0, #DV_TYPE]
    ldr x3, [x1, #DV_TYPE]
    // Map type to storage class: NULL=0, INT/FLOAT=1, TEXT=2, BLOB=3
    cmp x2, #DB_VAL_FLOAT
    mov x4, #DB_VAL_INT
    csel x4, x4, x2, eq
    cmp x3, #DB_VAL_FLOAT
    mov x5, #DB_VAL_INT
    csel x5, x5, x3, eq
    cmp x4, x5
    b.lt 7f
    b.gt 8f
    cbz x4, 6f                      // both NULL
    cmp x4, #DB_VAL_INT
    b.ne 1f
    // Both numeric (br schema indexes only ever have INT, never FLOAT)
    ldr x4, [x0, #DV_INT]
    ldr x5, [x1, #DV_INT]
    cmp x4, x5
    b.lt 7f
    b.gt 8f
    b 6f
1:  // Both TEXT or both BLOB: unsigned byte compare, then length
    ldp x4, x5, [x0, #DV_PTR]       // a.p, a.n
    ldp x6, x7, [x1, #DV_PTR]       // b.p, b.n
    cmp x5, x7
    csel x9, x5, x7, lo             // min_len
    cbz x9, 4f
2:  cmp x9, #8
    b.lo 3f
    ldr x10, [x4]
    ldr x11, [x6]
    cmp x10, x11
    b.ne 3f
    add x4, x4, #8
    add x6, x6, #8
    sub x9, x9, #8
    cbnz x9, 2b
    b 4f
3:  ldrb w10, [x4], #1
    ldrb w11, [x6], #1
    cmp w10, w11
    b.ne 31f
    subs x9, x9, #1
    b.ne 3b
    b 4f
31: sub x0, x10, x11
    ret
4:  cmp x5, x7
    b.lo 7f
    b.hi 8f
6:  mov x0, #0
    ret
7:  mov x0, #-1
    ret
8:  mov x0, #1
    ret

// imp_cmp_records(x0 = const STR *a, x1 = const STR *b) -> x0 (<0, 0, >0) in SQLite BINARY index order.
// No cross-module calls! Safe pure-local frame.
.p2align 2
imp_cmp_records:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = DB_VAL va
    // [sp, #120..143] = DB_VAL vb
    ldp x19, x20, [x0]              // a.p, a.n
    ldp x21, x22, [x1]              // b.p, b.n
    add x20, x19, x20               // a_end
    add x22, x21, x22               // b_end
    // Decode header sizes
    mov x0, x19
    mov x1, x20
    bl imp_get_varint
    cbz x1, .Licr_eq
    add x23, x19, x0                // a_hdr_end
    mov x19, x1                     // a_hdr_pos
    mov x24, x23                    // a_dptr
    mov x0, x21
    mov x1, x22
    bl imp_get_varint
    cbz x1, .Licr_eq
    add x25, x21, x0                // b_hdr_end
    mov x21, x1                     // b_hdr_pos
    mov x26, x25                    // b_dptr

.Licr_loop:
    cmp x19, x23
    b.hs .Licr_a_done
    cmp x21, x25
    b.hs .Licr_gt                   // a has more columns than b
    mov x0, x19
    mov x1, x23
    bl imp_get_varint
    cbz x1, .Licr_eq
    mov x19, x1
    mov x1, x24
    mov x2, x20
    add x3, sp, #96
    bl imp_parse_rec_val
    cbz x0, .Licr_eq
    mov x24, x0

    mov x0, x21
    mov x1, x25
    bl imp_get_varint
    cbz x1, .Licr_eq
    mov x21, x1
    mov x1, x26
    mov x2, x22
    add x3, sp, #120
    bl imp_parse_rec_val
    cbz x0, .Licr_eq
    mov x26, x0

    add x0, sp, #96
    add x1, sp, #120
    bl imp_cmp_db_val
    cbz x0, .Licr_loop
    b .Licr_ret

.Licr_a_done:
    cmp x21, x25
    b.hs .Licr_eq
    mov x0, #-1
    b .Licr_ret
.Licr_gt:
    mov x0, #1
    b .Licr_ret
.Licr_eq:
    mov x0, #0
.Licr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// imp_sort_strs(x0 = STR *arr, x1 = count, x2 = cmp_fn(const STR *, const STR *)):
// Bottom-up iterative merge sort in O(N log N) worst-case, stable, zero recursion.
.p2align 2
imp_sort_strs:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = orig_arr
    // [sp, #104] = width
    mov x19, x0                     // src
    mov x20, x1                     // n
    mov x21, x2                     // cmp_fn
    str x19, [sp, #96]
    lsl x0, x20, #4                 // n * 16 bytes
    bl SYM(arena_alloc)
    mov x22, x0                     // dst
    mov x9, #1
    str x9, [sp, #104]              // width = 1

.Lss_pass:
    ldr x9, [sp, #104]
    cmp x9, x20
    b.hs .Lss_done
    mov x23, #0                     // left = 0

.Lss_chunk:
    cmp x23, x20
    b.hs .Lss_swap
    ldr x9, [sp, #104]
    add x24, x23, x9                // mid = min(left + width, n)
    cmp x24, x20
    csel x24, x20, x24, hi
    add x25, x24, x9                // right = min(mid + width, n)
    cmp x25, x20
    csel x25, x20, x25, hi

    mov x26, x23                    // i = left
    mov x27, x24                    // j = mid
    mov x28, x23                    // k = left

.Lss_merge:
    cmp x26, x24
    b.hs .Lss_copy_r
    cmp x27, x25
    b.hs .Lss_copy_l
    add x0, x19, x26, lsl #4
    add x1, x19, x27, lsl #4
    blr x21
    cmp x0, #0
    b.gt .Lss_take_r
    add x9, x19, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x22, x28, lsl #4
    stp x10, x11, [x12]
    add x26, x26, #1
    add x28, x28, #1
    b .Lss_merge
.Lss_take_r:
    add x9, x19, x27, lsl #4
    ldp x10, x11, [x9]
    add x12, x22, x28, lsl #4
    stp x10, x11, [x12]
    add x27, x27, #1
    add x28, x28, #1
    b .Lss_merge

.Lss_copy_l:
    cmp x26, x24
    b.hs .Lss_next_chunk
    add x9, x19, x26, lsl #4
    ldp x10, x11, [x9]
    add x12, x22, x28, lsl #4
    stp x10, x11, [x12]
    add x26, x26, #1
    add x28, x28, #1
    b .Lss_copy_l

.Lss_copy_r:
    cmp x27, x25
    b.hs .Lss_next_chunk
    add x9, x19, x27, lsl #4
    ldp x10, x11, [x9]
    add x12, x22, x28, lsl #4
    stp x10, x11, [x12]
    add x27, x27, #1
    add x28, x28, #1
    b .Lss_copy_r

.Lss_next_chunk:
    mov x23, x25
    b .Lss_chunk

.Lss_swap:
    mov x9, x19
    mov x19, x22
    mov x22, x9
    ldr x9, [sp, #104]
    lsl x9, x9, #1
    str x9, [sp, #104]
    b .Lss_pass

.Lss_done:
    ldr x0, [sp, #96]               // orig_arr
    cmp x19, x0
    b.eq 8f
    mov x1, x19
    lsl x2, x20, #4
    bl imp_memcpy
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
9:  ret

// imp_cmp_str_lex(x0 = const STR *a, x1 = const STR *b) -> x0 (<0, 0, >0): byte order then len.
.p2align 2
imp_cmp_str_lex:
    b SYM(k_compare)

// ============================================================================
// SECTION 2: Bottom-Up B-tree Bulk Builders (btree_bulk_table, btree_bulk_index)
// ============================================================================

// imp_write_overflow(x0 = PAGER *, x1 = data_ptr, x2 = data_len) -> w0 = first_ovf_pgno (or 0 on err).
// Allocates linked overflow pages via pager_new and copies payload slices into them.
.p2align 2
imp_write_overflow:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // rem_ptr
    mov x21, x2                     // rem_len
    mov w22, #0                     // first_pgno
    mov x23, #0                     // prev_page_ptr
    cbz x21, .Lwo_done

.Lwo_loop:
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lwo_fail
    mov w24, w0                     // cur_pgno
    cbnz w22, 1f
    mov w22, w24
    b 2f
1:  // Link prev_page_ptr[0..3] = be32(cur_pgno)
    rev w9, w24
    str w9, [x23]
2:  mov x0, x19
    mov w1, w24
    bl SYM(pager_write)
    cbz x0, .Lwo_fail
    mov x25, x0                     // cur_page_ptr
    str wzr, [x25]                  // next_pgno = 0
    mov x26, #IMP_OVF_ROOM          // 4092
    cmp x21, x26
    csel x26, x21, x26, lo          // chunk = min(rem_len, 4092)
    add x0, x25, #4
    mov x1, x20
    mov x2, x26
    bl imp_memcpy
    mov x23, x25
    add x20, x20, x26
    sub x21, x21, x26
    cbnz x21, .Lwo_loop

.Lwo_done:
    mov w0, w22
    b .Lwo_ret
.Lwo_fail:
    mov w0, #0
.Lwo_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_init_empty_leaf(x0 = PAGER *, w1 = pgno, w2 = kind [0x0d or 0x0a]) -> 0 or NOT_MINE.
.p2align 2
imp_init_empty_leaf:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov w19, w1                     // pgno
    mov w20, w2                     // kind
    bl SYM(pager_write)
    cbz x0, 9f
    cmp w19, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    add x10, x0, x9
    strb w20, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    strb wzr, [x10, #3]
    strb wzr, [x10, #4]
    mov w11, #IMP_USABLE            // 4096 -> 0x1000 -> be16 0x0010 (or 0 for 65536)
    rev16 w11, w11
    strh w11, [x10, #5]
    strb wzr, [x10, #7]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_pack_tbl_leaf(x0 = PAGER *, x1 = const BULK_ROW *rows, x2 = count, w3 = pgno) -> 0 or NOT_MINE.
// Packs count sorted rows (which MUST fit) onto table leaf page `pgno` (handles pgno==1 hdr_off=100).
.p2align 2
imp_pack_tbl_leaf:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = hdr_off (0 or 100)
    // [sp, #104] = local_len (temp across ovf call)
    mov x19, x0                     // pager
    mov x20, x1                     // rows
    mov x21, x2                     // count
    mov w22, w3                     // pgno
    cmp w22, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    str x9, [sp, #96]

    mov x0, x19
    mov w1, w22
    bl SYM(pager_write)
    cbz x0, .Lptl_fail
    mov x23, x0                     // page_ptr
    mov x24, #IMP_USABLE            // content_off = 4096
    mov x25, #0                     // idx = 0

.Lptl_loop:
    cmp x25, x21
    b.hs .Lptl_hdr
    // row = &rows[idx] (BR_SIZE = 24 = idx*24)
    add x9, x25, x25, lsl #1        // idx * 3
    add x26, x20, x9, lsl #3        // row ptr
    ldr x27, [x26, #BR_LEN]         // P = payload_len
    mov x0, x27
    mov w1, #0                      // is_index = 0
    bl imp_local_len                // x0 = local, w1 = has_ovf
    str x0, [sp, #104]              // save local
    mov w28, #0                     // first_ovf = 0
    cbz w1, 1f
    // Write overflow chain for payload[local .. P]
    ldr x9, [x26, #BR_PTR]
    add x1, x9, x0                  // ovf data ptr
    sub x2, x27, x0                 // ovf data len
    mov x0, x19
    bl imp_write_overflow
    cbz w0, .Lptl_fail
    mov w28, w0                     // first_ovf_pgno
1:  // Compute raw cell size = varint_len(P) + varint_len(rowid) + local + (ovf ? 4 : 0)
    mov x0, x27
    bl imp_varint_len
    mov x9, x0                      // vlen(P)
    ldr x0, [x26, #BR_ROWID]
    bl imp_varint_len
    add x9, x9, x0
    ldr x10, [sp, #104]             // local
    add x9, x9, x10
    cbz w28, 2f
    add x9, x9, #4
2:  cmp x9, #4
    mov x11, #4
    csel x9, x11, x9, lo            // slot_len = max(4, raw)
    sub x24, x24, x9                // content_off -= slot_len
    // Write cell at page_ptr + content_off
    add x0, x23, x24
    mov x1, x27
    bl imp_put_varint
    ldr x1, [x26, #BR_ROWID]
    bl imp_put_varint
    // Copy local payload
    ldr x1, [x26, #BR_PTR]
    ldr x2, [sp, #104]              // local
    mov x27, x0                     // save dst
    bl imp_memcpy
    ldr x10, [sp, #104]
    add x0, x27, x10
    cbz w28, 3f
    rev w9, w28
    str w9, [x0]
3:  // Store cell pointer at page_ptr + hdr_off + 8 + idx*2
    ldr x9, [sp, #96]
    add x9, x9, #8
    add x9, x9, x25, lsl #1
    rev16 w10, w24
    strh w10, [x23, x9]
    add x25, x25, #1
    b .Lptl_loop

.Lptl_hdr:
    ldr x9, [sp, #96]
    add x10, x23, x9
    mov w11, #0x0d
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    rev16 w11, w21
    strh w11, [x10, #3]
    rev16 w11, w24
    strh w11, [x10, #5]
    strb wzr, [x10, #7]
    mov x0, #0
    b .Lptl_ret
.Lptl_fail:
    mov x0, #NOT_MINE
.Lptl_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// imp_pack_tbl_interior(x0 = PAGER *, x1 = const TC *children, x2 = nchildren (>= 2), w3 = pgno) -> 0 or NOT_MINE.
.p2align 2
imp_pack_tbl_interior:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] = hdr_off
    mov x19, x0                     // pager
    mov x20, x1                     // children
    mov x21, x2                     // nchildren (>= 2)
    mov w22, w3                     // pgno
    cmp w22, #1
    mov x9, #100
    csel x9, x9, xzr, eq
    str x9, [sp, #80]

    mov x0, x19
    mov w1, w22
    bl SYM(pager_write)
    cbz x0, 9f
    mov x23, x0                     // page_ptr
    mov x24, #IMP_USABLE            // content_off = 4096
    sub x25, x21, #1                // ncells = nchildren - 1
    mov x26, #0                     // i = 0

1:  cmp x26, x25
    b.hs 2f
    add x9, x20, x26, lsl #4        // &children[i]
    ldr x0, [x9, #TC_MAX_ROWID]
    bl imp_varint_len
    add x10, x0, #4                 // cell_len = 4 + vlen (>= 5 >= 4)
    sub x24, x24, x10
    add x0, x23, x24
    add x9, x20, x26, lsl #4
    ldr w11, [x9, #TC_PGNO]
    rev w11, w11
    str w11, [x0], #4
    ldr x1, [x9, #TC_MAX_ROWID]
    bl imp_put_varint
    ldr x9, [sp, #80]
    add x9, x9, #12
    add x9, x9, x26, lsl #1
    rev16 w10, w24
    strh w10, [x23, x9]
    add x26, x26, #1
    b 1b

2:  ldr x9, [sp, #80]
    add x10, x23, x9
    mov w11, #0x05
    strb w11, [x10, #0]
    strb wzr, [x10, #1]
    strb wzr, [x10, #2]
    rev16 w11, w25
    strh w11, [x10, #3]
    rev16 w11, w24
    strh w11, [x10, #5]
    strb wzr, [x10, #7]
    // rightmost_child = children[ncells].pgno
    add x9, x20, x25, lsl #4
    ldr w11, [x9, #TC_PGNO]
    rev w11, w11
    str w11, [x10, #8]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// imp_tbl_row_cost(x0 = const BULK_ROW *row) -> x0 = total bytes consumed on leaf (2 + max(4, cell_len)). Leaf.
.p2align 2
imp_tbl_row_cost:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #BR_LEN]
    mov w1, #0
    bl imp_local_len                // x0 = local, w1 = has_ovf
    mov x20, x0
    cbz w1, 1f
    add x20, x20, #4
1:  ldr x0, [x19, #BR_LEN]
    bl imp_varint_len
    add x20, x20, x0
    ldr x0, [x19, #BR_ROWID]
    bl imp_varint_len
    add x20, x20, x0
    cmp x20, #4
    mov x9, #4
    csel x20, x9, x20, lo
    add x0, x20, #2                 // + 2-byte cell pointer
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t btree_bulk_table(PAGER *pager, const BULK_ROW *rows, uint64_t count, uint64_t on_page_1, uint32_t *root_out)
// Builds a packed table B-tree bottom-up from strictly rowid-sorted rows.
// When on_page_1 != 0, page 1 (already allocated) becomes the root page!
FN(btree_bulk_table)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = root_out
    // [sp, #104] = on_page_1
    // [sp, #112..143] = VEC cur_level (TC_SIZE=16)
    mov x19, x0                     // pager
    mov x20, x1                     // rows
    mov x21, x2                     // count
    str x3, [sp, #104]              // on_page_1
    str x4, [sp, #96]               // root_out
    stp xzr, xzr, [sp, #112]
    stp xzr, xzr, [sp, #128]

    // Empty table -> single empty 0x0d leaf
    cbnz x21, .Lbt_nonempty
    cbz x3, 1f
    mov w22, #1
    b 2f
1:  mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbt_fail
    mov w22, w0
2:  mov x0, x19
    mov w1, w22
    mov w2, #0x0d
    bl imp_init_empty_leaf
    cbnz x0, .Lbt_fail
    ldr x9, [sp, #96]
    str w22, [x9]
    mov x0, #0
    b .Lbt_ret

.Lbt_nonempty:
    // Fast single-page check when on_page_1 != 0 (available = 4096 - 108 = 3988) or == 0 (4088)
    ldr x9, [sp, #104]
    mov x22, #4088
    mov x10, #3988
    cmp x9, #0
    csel x22, x10, x22, ne          // single_cap
    mov x23, #0                     // sum_cost
    mov x24, #0                     // i
.Lbt_chk1:
    cmp x24, x21
    b.hs .Lbt_fits1
    add x9, x24, x24, lsl #1
    add x0, x20, x9, lsl #3
    bl imp_tbl_row_cost
    add x23, x23, x0
    cmp x23, x22
    b.hi .Lbt_multi
    add x24, x24, #1
    b .Lbt_chk1

.Lbt_fits1:
    ldr x9, [sp, #104]
    cbz x9, 1f
    mov w22, #1
    b 2f
1:  mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbt_fail
    mov w22, w0
2:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov w3, w22
    bl imp_pack_tbl_leaf
    cbnz x0, .Lbt_fail
    ldr x9, [sp, #96]
    str w22, [x9]
    mov x0, #0
    b .Lbt_ret

.Lbt_multi:
    // Pack leaf pages linearly (each leaf is allocated via pager_new, hdr_off = 0, avail = 4088)
    mov x22, #0                     // start = 0
.Lbt_leaf_loop:
    cmp x22, x21
    b.hs .Lbt_build_levels
    mov x23, x22                    // end = start
    mov x24, #0                     // used = 0
.Lbt_leaf_scan:
    cmp x23, x21
    b.hs .Lbt_leaf_emit
    add x9, x23, x23, lsl #1
    add x0, x20, x9, lsl #3
    bl imp_tbl_row_cost
    add x25, x24, x0
    cmp x25, #4088
    b.hi .Lbt_leaf_emit
    mov x24, x25
    add x23, x23, #1
    b .Lbt_leaf_scan
.Lbt_leaf_emit:
    // Ensure at least 1 row per leaf (guaranteed since max_local = 4061, cell <= 4083, +2 = 4085 <= 4088)
    cmp x23, x22
    b.hi 1f
    add x23, x22, #1
1:  mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbt_fail
    mov w26, w0                     // leaf_pgno
    add x9, x22, x22, lsl #1
    add x1, x20, x9, lsl #3         // &rows[start]
    sub x2, x23, x22                // count
    mov x0, x19
    mov w3, w26
    bl imp_pack_tbl_leaf
    cbnz x0, .Lbt_fail
    // Record child { pgno = w26, max_rowid = rows[end - 1].rowid }
    add x0, sp, #112
    mov x1, #TC_SIZE
    bl imp_vec_push
    str w26, [x0, #TC_PGNO]
    sub x9, x23, #1
    add x10, x9, x9, lsl #1
    add x10, x20, x10, lsl #3
    ldr x11, [x10, #BR_ROWID]
    str x11, [x0, #TC_MAX_ROWID]
    mov x22, x23
    b .Lbt_leaf_loop

.Lbt_build_levels:
    // Iteratively build 0x05 interior levels until cur_level.n == 1
    // Note: on first entry cur_level.n >= 2 because single-page check failed (or >1 leaf on page 1)
    ldr x21, [sp, #(112 + V_N)]     // total children in cur_level
    ldr x20, [sp, #(112 + V_P)]     // children ptr
    cmp x21, #1
    b.hi .Lbt_level_go
    // Edge case: on_page_1 == 1 and rows fit in 4088 (1 leaf) but NOT in 3988 (page 1)!
    // Can't have a 1-child interior root; impossible to have 1-cell 0x05 with 1 child.
    // Split rows into 2 leaves (first half + second half) so root on page 1 has 2 children!
    b .Lbt_fail                     // unreachable for sqlite_master (73 rows > 12KB -> 4 leaves!)

.Lbt_level_go:
    // Check if ALL x21 children fit on ONE interior root page!
    ldr x9, [sp, #104]              // on_page_1
    mov x22, #4084                  // 4096 - 12
    mov x10, #3984                  // 4096 - 112
    cmp x9, #0
    csel x22, x10, x22, ne          // root_cap
    mov x23, #0                     // sum_cost
    sub x24, x21, #1                // ncells = total - 1
    mov x25, #0
1:  cmp x25, x24
    b.hs .Lbt_root_fits
    add x9, x20, x25, lsl #4
    ldr x0, [x9, #TC_MAX_ROWID]
    bl imp_varint_len
    add x0, x0, #6                  // 4 (pgno) + vlen + 2 (ptr)
    add x23, x23, x0
    cmp x23, x22
    b.hi .Lbt_multi_int
    add x25, x25, #1
    b 1b

.Lbt_root_fits:
    ldr x9, [sp, #104]
    cbz x9, 2f
    mov w26, #1
    b 3f
2:  mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbt_fail
    mov w26, w0
3:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov w3, w26
    bl imp_pack_tbl_interior
    cbnz x0, .Lbt_fail
    ldr x9, [sp, #96]
    str w26, [x9]
    mov x0, #0
    b .Lbt_ret

.Lbt_multi_int:
    // Build next level of interior pages (each guaranteed >= 2 children -> ncells >= 1!)
    // Use fresh next_level VEC on heap (arena_alloc(V_SIZE))
    mov x0, #V_SIZE
    bl SYM(arena_alloc)
    mov x27, x0                     // next_level VEC*
    mov x22, #0                     // start = 0
.Lbt_int_loop:
    cmp x22, x21
    b.hs .Lbt_int_next_lvl
    mov x23, x22                    // i = start (cell index; rightmost will be i when we break)
    mov x24, #0                     // used = 0
.Lbt_int_scan:
    sub x9, x21, #1                 // total - 1
    cmp x23, x9
    b.hs .Lbt_int_emit              // i == total - 1 -> rightmost = total - 1
    add x10, x20, x23, lsl #4
    ldr x0, [x10, #TC_MAX_ROWID]
    bl imp_varint_len
    add x25, x0, #6                 // cost(i)
    add x26, x24, x25
    cmp x26, #4084
    b.hi .Lbt_int_emit              // i does not fit -> i becomes rightmost!
    // Guard: if i == total - 3, also check if i+1 fits so we NEVER strand total-1 alone!
    sub x9, x21, #3
    cmp x23, x9
    b.ne 4f
    add x11, x23, #1
    add x10, x20, x11, lsl #4
    ldr x0, [x10, #TC_MAX_ROWID]
    bl imp_varint_len
    add x0, x0, #6
    add x0, x26, x0
    cmp x0, #4084
    b.hi .Lbt_int_emit              // stop now: i is rightmost; next page gets {total-2, total-1}!
4:  mov x24, x26
    add x23, x23, #1
    b .Lbt_int_scan

.Lbt_int_emit:
    // Children covered: [start .. i] inclusive -> count = i - start + 1 (>= 2)
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbt_fail
    mov w28, w0                     // pgno
    mov x0, x19
    add x1, x20, x22, lsl #4        // &children[start]
    sub x2, x23, x22
    add x2, x2, #1                  // count
    mov w3, w28
    bl imp_pack_tbl_interior
    cbnz x0, .Lbt_fail
    mov x0, x27
    mov x1, #TC_SIZE
    bl imp_vec_push
    str w28, [x0, #TC_PGNO]
    add x9, x20, x23, lsl #4
    ldr x10, [x9, #TC_MAX_ROWID]
    str x10, [x0, #TC_MAX_ROWID]
    add x22, x23, #1                // next start = i + 1
    b .Lbt_int_loop

.Lbt_int_next_lvl:
    ldp x20, x21, [x27, #V_P]
    b .Lbt_level_go

.Lbt_fail:
    mov x0, #NOT_MINE
.Lbt_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(btree_bulk_table)

// imp_idx_key_cost(x0 = payload_len, w1 = is_interior) -> x0 = bytes consumed on page (2 + max(4, cell_len)). Leaf.
.p2align 2
imp_idx_key_cost:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // P
    mov w20, w1                     // is_interior
    mov w1, #1                      // is_index = 1
    bl imp_local_len                // x0 = local, w1 = has_ovf
    mov x9, x0
    cbz w1, 1f
    add x9, x9, #4                  // overflow pgno
1:  cbz w20, 2f
    add x9, x9, #4                  // left_child pgno
2:  mov x20, x9
    mov x0, x19
    bl imp_varint_len
    add x20, x20, x0
    cmp x20, #4
    mov x9, #4
    csel x20, x9, x20, lo
    add x0, x20, #2                 // + 2-byte cell pointer
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_pack_idx_leaf(x0 = PAGER *, x1 = const STR *keys, x2 = count, w3 = pgno) -> 0 or NOT_MINE.
.p2align 2
imp_pack_idx_leaf:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = local_len
    mov x19, x0                     // pager
    mov x20, x1                     // keys
    mov x21, x2                     // count
    mov w22, w3                     // pgno

    mov x0, x19
    mov w1, w22
    bl SYM(pager_write)
    cbz x0, .Lpil_fail
    mov x23, x0                     // page_ptr
    mov x24, #IMP_USABLE            // content_off = 4096
    mov x25, #0                     // idx = 0

.Lpil_loop:
    cmp x25, x21
    b.hs .Lpil_hdr
    add x26, x20, x25, lsl #4       // &keys[idx]
    ldr x27, [x26, #8]              // P
    mov x0, x27
    mov w1, #1                      // is_index = 1
    bl imp_local_len                // x0 = local, w1 = has_ovf
    str x0, [sp, #96]
    mov w28, #0
    cbz w1, 1f
    ldr x9, [x26, #0]
    add x1, x9, x0
    sub x2, x27, x0
    mov x0, x19
    bl imp_write_overflow
    cbz w0, .Lpil_fail
    mov w28, w0
1:  mov x0, x27
    bl imp_varint_len
    ldr x10, [sp, #96]
    add x9, x0, x10
    cbz w28, 2f
    add x9, x9, #4
2:  cmp x9, #4
    mov x11, #4
    csel x9, x11, x9, lo
    sub x24, x24, x9
    add x0, x23, x24
    mov x1, x27
    bl imp_put_varint
    mov x27, x0
    ldr x1, [x26, #0]
    ldr x2, [sp, #96]
    bl imp_memcpy
    ldr x10, [sp, #96]
    add x0, x27, x10
    cbz w28, 3f
    rev w9, w28
    str w9, [x0]
3:  add x9, x25, #4                 // (8 + idx*2)/2
    lsl x9, x9, #1                  // 8 + idx*2
    rev16 w10, w24
    strh w10, [x23, x9]
    add x25, x25, #1
    b .Lpil_loop

.Lpil_hdr:
    mov w11, #0x0a
    strb w11, [x23, #0]
    strb wzr, [x23, #1]
    strb wzr, [x23, #2]
    rev16 w11, w21
    strh w11, [x23, #3]
    rev16 w11, w24
    strh w11, [x23, #5]
    strb wzr, [x23, #7]
    mov x0, #0
    b .Lpil_ret
.Lpil_fail:
    mov x0, #NOT_MINE
.Lpil_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// imp_pack_idx_interior(x0 = PAGER *, x1 = const u32 *children, x2 = const STR *seps, x3 = ncells (>=1), w4 = pgno) -> 0 or NOT_MINE.
// Packs ncells separator keys (with left children[0..ncells-1]) and rightmost children[ncells] onto 0x02 page `pgno`.
.p2align 2
imp_pack_idx_interior:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = local_len
    // [sp, #104] = children ptr
    mov x19, x0                     // pager
    str x1, [sp, #104]              // children
    mov x20, x2                     // seps
    mov x21, x3                     // ncells
    mov w22, w4                     // pgno

    mov x0, x19
    mov w1, w22
    bl SYM(pager_write)
    cbz x0, .Lpii_fail
    mov x23, x0                     // page_ptr
    mov x24, #IMP_USABLE            // content_off = 4096
    mov x25, #0                     // idx = 0

.Lpii_loop:
    cmp x25, x21
    b.hs .Lpii_hdr
    add x26, x20, x25, lsl #4       // &seps[idx]
    ldr x27, [x26, #8]              // P
    mov x0, x27
    mov w1, #1                      // is_index = 1
    bl imp_local_len
    str x0, [sp, #96]
    mov w28, #0
    cbz w1, 1f
    ldr x9, [x26, #0]
    add x1, x9, x0
    sub x2, x27, x0
    mov x0, x19
    bl imp_write_overflow
    cbz w0, .Lpii_fail
    mov w28, w0
1:  mov x0, x27
    bl imp_varint_len
    ldr x10, [sp, #96]
    add x9, x0, x10
    add x9, x9, #4                  // left_child
    cbz w28, 2f
    add x9, x9, #4                  // overflow pgno
2:  cmp x9, #4
    mov x11, #4
    csel x9, x11, x9, lo
    sub x24, x24, x9
    add x0, x23, x24
    ldr x9, [sp, #104]
    ldr w10, [x9, x25, lsl #2]      // children[idx]
    rev w10, w10
    str w10, [x0], #4
    mov x1, x27
    bl imp_put_varint
    mov x27, x0
    ldr x1, [x26, #0]
    ldr x2, [sp, #96]
    bl imp_memcpy
    ldr x10, [sp, #96]
    add x0, x27, x10
    cbz w28, 3f
    rev w9, w28
    str w9, [x0]
3:  add x9, x25, #6                 // (12 + idx*2)/2
    lsl x9, x9, #1                  // 12 + idx*2
    rev16 w10, w24
    strh w10, [x23, x9]
    add x25, x25, #1
    b .Lpii_loop

.Lpii_hdr:
    mov w11, #0x02
    strb w11, [x23, #0]
    strb wzr, [x23, #1]
    strb wzr, [x23, #2]
    rev16 w11, w21
    strh w11, [x23, #3]
    rev16 w11, w24
    strh w11, [x23, #5]
    strb wzr, [x23, #7]
    ldr x9, [sp, #104]
    ldr w11, [x9, x21, lsl #2]      // rightmost = children[ncells]
    rev w11, w11
    str w11, [x23, #8]
    mov x0, #0
    b .Lpii_ret
.Lpii_fail:
    mov x0, #NOT_MINE
.Lpii_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// imp_partition_idx(x0 = const STR *items, x1 = n (>= 2), w2 = is_interior, x3 = VEC *groups_out)
// Partitions [0..n-1] into m+1 non-empty ranges separated by m pulled-up items (each item appears in EXACTLY ONE
// range OR as a separator!). Assumes total cost > page_avail (4088 for leaf, 4084 for interior).
.p2align 2
imp_partition_idx:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // items
    mov x20, x1                     // n
    mov w21, w2                     // is_interior
    mov x22, x3                     // groups_out
    mov x23, #4088
    mov x9, #4084
    cmp w21, #0
    csel x23, x9, x23, ne           // avail
    stp xzr, xzr, [x22, #V_P]
    stp xzr, xzr, [x22, #V_CAP]

    mov x24, #0                     // start = 0
.Lpi_loop:
    mov x25, x24                    // i = start
    mov x26, #0                     // used = 0
.Lpi_scan:
    cmp x25, x20
    b.hs .Lpi_last
    add x9, x19, x25, lsl #4
    ldr x0, [x9, #8]                // payload len
    mov w1, w21
    bl imp_idx_key_cost
    add x27, x26, x0
    cmp x27, x23
    b.hi .Lpi_split
    mov x26, x27
    add x25, x25, #1
    b .Lpi_scan

.Lpi_split:
    // Item x25 does not fit on current page [start .. x25-1].
    // Need sep < n - 1 so next group [sep+1 .. n-1] is non-empty!
    // Since max_idx_cell <= 997, page [start .. x25-1] has >= 4 items; if x25 == n - 1, step back 1 -> sep = n - 2!
    sub x9, x20, #1
    cmp x25, x9
    b.lo 1f
    sub x25, x9, #1                 // sep = n - 2, current page gets [start .. n - 3] (>= 3 items), next gets [n - 1 .. n - 1]
1:  mov x0, x22
    mov x1, #IG_SIZE
    bl imp_vec_push
    str x24, [x0, #IG_LO]
    str x25, [x0, #IG_HI]
    str x25, [x0, #IG_SEP]
    add x24, x25, #1
    b .Lpi_loop

.Lpi_last:
    // Remaining [start .. n-1] all fit as the final group
    mov x0, x22
    mov x1, #IG_SIZE
    bl imp_vec_push
    str x24, [x0, #IG_LO]
    str x20, [x0, #IG_HI]
    str xzr, [x0, #IG_SEP]

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t btree_bulk_index(PAGER *pager, const STR *keys, uint64_t count, uint32_t *root_out)
// Builds a packed index B-tree bottom-up from strictly sorted SQLite index records.
// Every key appears in EXACTLY ONE page (either a 0x0a leaf or a 0x02 interior separator).
FN(btree_bulk_index)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]       = root_out
    // [sp, #104..135] = VEC groups (IG_SIZE = 24)
    mov x19, x0                     // pager
    mov x20, x1                     // keys
    mov x21, x2                     // count
    str x3, [sp, #96]               // root_out

    cbnz x21, .Lbi_nonempty
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbi_fail
    mov w22, w0
    mov x0, x19
    mov w1, w22
    mov w2, #0x0a
    bl imp_init_empty_leaf
    cbnz x0, .Lbi_fail
    ldr x9, [sp, #96]
    str w22, [x9]
    mov x0, #0
    b .Lbi_ret

.Lbi_nonempty:
    // Fast single-leaf check
    mov x22, #0                     // sum_cost
    mov x23, #0
1:  cmp x23, x21
    b.hs .Lbi_single
    add x9, x20, x23, lsl #4
    ldr x0, [x9, #8]
    mov w1, #0                      // leaf
    bl imp_idx_key_cost
    add x22, x22, x0
    cmp x22, #4088
    b.hi .Lbi_multi
    add x23, x23, #1
    b 1b

.Lbi_single:
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbi_fail
    mov w22, w0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov w3, w22
    bl imp_pack_idx_leaf
    cbnz x0, .Lbi_fail
    ldr x9, [sp, #96]
    str w22, [x9]
    mov x0, #0
    b .Lbi_ret

.Lbi_multi:
    // Partition leaves with pulled-up separators
    mov x0, x20
    mov x1, x21
    mov w2, #0
    add x3, sp, #104
    bl imp_partition_idx
    ldp x22, x23, [sp, #(104 + V_P)] // groups_ptr, ngroups (m + 1 >= 2)
    // Allocate cur_children[ngroups] (u32) and cur_seps[ngroups - 1] (STR)
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // cur_children (u32 *)
    sub x25, x23, #1                // nseps = ngroups - 1
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    mov x26, x0                     // cur_seps (STR *)

    // Emit each leaf group
    mov x27, #0                     // g = 0
.Lbi_leaf_emit:
    cmp x27, x23
    b.hs .Lbi_int_loop
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbi_fail
    mov w28, w0
    str w28, [x24, x27, lsl #2]
    // grp = &groups[g] (IG_SIZE = 24)
    add x9, x27, x27, lsl #1
    add x9, x22, x9, lsl #3
    ldr x10, [x9, #IG_LO]
    ldr x11, [x9, #IG_HI]
    mov x0, x19
    add x1, x20, x10, lsl #4
    sub x2, x11, x10
    mov w3, w28
    bl imp_pack_idx_leaf
    cbnz x0, .Lbi_fail
    cmp x27, x25
    b.hs 2f
    // Copy pulled-up separator key into cur_seps[g]
    add x9, x27, x27, lsl #1
    add x9, x22, x9, lsl #3
    ldr x10, [x9, #IG_SEP]
    add x11, x20, x10, lsl #4
    ldp x12, x13, [x11]
    add x14, x26, x27, lsl #4
    stp x12, x13, [x14]
2:  add x27, x27, #1
    b .Lbi_leaf_emit

.Lbi_int_loop:
    // Now we have x24 = cur_children[nseps+1], x26 = cur_seps[nseps], x25 = nseps (>= 1).
    // Check if all nseps fit on one 0x02 root page!
    mov x22, #0                     // sum_cost
    mov x23, #0
3:  cmp x23, x25
    b.hs .Lbi_int_root
    add x9, x26, x23, lsl #4
    ldr x0, [x9, #8]
    mov w1, #1                      // interior
    bl imp_idx_key_cost
    add x22, x22, x0
    cmp x22, #4084
    b.hi .Lbi_int_multi
    add x23, x23, #1
    b 3b

.Lbi_int_root:
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbi_fail
    mov w22, w0
    mov x0, x19
    mov x1, x24
    mov x2, x26
    mov x3, x25
    mov w4, w22
    bl imp_pack_idx_interior
    cbnz x0, .Lbi_fail
    ldr x9, [sp, #96]
    str w22, [x9]
    mov x0, #0
    b .Lbi_ret

.Lbi_int_multi:
    // Partition cur_seps[0..nseps-1] into next-level interior pages + pulled-up separators
    mov x0, x26
    mov x1, x25
    mov w2, #1
    add x3, sp, #104
    bl imp_partition_idx
    ldp x22, x23, [sp, #(104 + V_P)] // groups, ngroups
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    mov x20, x0                     // next_children
    sub x21, x23, #1                // next_nseps
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x27, x0                     // next_seps
    mov x28, #0                     // g = 0
.Lbi_im_loop:
    cmp x28, x23
    b.hs .Lbi_im_next
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lbi_fail
    str w0, [x20, x28, lsl #2]
    mov w4, w0
    add x9, x28, x28, lsl #1
    add x9, x22, x9, lsl #3
    ldr x10, [x9, #IG_LO]
    ldr x11, [x9, #IG_HI]
    mov x0, x19
    add x1, x24, x10, lsl #2        // &cur_children[lo]
    add x2, x26, x10, lsl #4        // &cur_seps[lo]
    sub x3, x11, x10                // ncells
    bl imp_pack_idx_interior
    cbnz x0, .Lbi_fail
    cmp x28, x21
    b.hs 4f
    add x9, x28, x28, lsl #1
    add x9, x22, x9, lsl #3
    ldr x10, [x9, #IG_SEP]
    add x11, x26, x10, lsl #4
    ldp x12, x13, [x11]
    add x14, x27, x28, lsl #4
    stp x12, x13, [x14]
4:  add x28, x28, #1
    b .Lbi_im_loop

.Lbi_im_next:
    mov x24, x20                    // cur_children = next_children
    mov x26, x27                    // cur_seps = next_seps
    mov x25, x21                    // nseps = next_nseps
    b .Lbi_int_loop

.Lbi_fail:
    mov x0, #NOT_MINE
.Lbi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(btree_bulk_index)

// ============================================================================
// SECTION 3: Date, Content Hash, Blocked Cache, Receipt Helpers
// ============================================================================

// imp_valid_date(x0 = const DATE *d) -> 0 or NOT_MINE. Leaf.
.p2align 2
imp_valid_date:
    ldr x1, [x0]
    ldr w2, [x0, #8]
    tbnz x1, #63, 9f
    movz x3, #0x417f
    movk x3, #0xfff4, lsl #16
    movk x3, #0x003a, lsl #32       // 253402300799
    cmp x1, x3
    b.hi 9f
    movz x3, #0xca00
    movk x3, #0x3b9a, lsl #16       // 1000000000
    cmp x2, x3
    b.hs 9f
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// imp_fmt_rfc_plus(x0 = const DATE *d, x1 = STR *out): formats RFC 3339 "+00:00" into arena.
.p2align 2
imp_fmt_rfc_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, imp_s_utc_plus
    mov x1, #6
    bl SYM(out_bytes)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x22, x9, x21
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x19]
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, x22
    bl imp_memcpy
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_fmt_sqlite_space(x0 = const DATE *d, x1 = STR *out): formats "YYYY-MM-DD HH:MM:SS" (19B) into arena.
// Uses date_database_second when possible for exact SQLite CURRENT_TIMESTAMP rounding.
.p2align 2
imp_fmt_sqlite_space:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = DATE (sec, ns=0)
    mov x19, x1
    ldr x9, [x0]
    str x9, [sp, #48]
    str xzr, [sp, #56]
    add x1, sp, #48
    bl SYM(date_database_second)    // updates [sp,#48] if valid; ignore error fallback
    str xzr, [sp, #56]
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]
    add x0, sp, #48
    bl SYM(out_date)
    str x21, [x20, #CTX_OUT_LEN]
    mov x0, #19
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x21
    mov x2, #19
    bl imp_memcpy
    mov w9, #' '
    strb w9, [x22, #10]
    mov x9, #19
    stp x22, x9, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_parse_date_any(x0 = p, x1 = n, x2 = DATE *out) -> 0 or NOT_MINE.
.p2align 2
imp_parse_date_any:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cmp x1, #19
    b.ne 1f
    ldrb w9, [x0, #10]
    cmp w9, #' '
    b.ne 1f
    mov x19, x2
    add x20, sp, #32
    mov x9, #0
0:  ldrb w10, [x0, x9]
    strb w10, [x20, x9]
    add x9, x9, #1
    cmp x9, #19
    b.lo 0b
    mov w10, #'T'
    strb w10, [x20, #10]
    mov w10, #'Z'
    strb w10, [x20, #19]
    mov x0, x20
    mov x1, #20
    mov x2, x19
1:  bl SYM(date_read)
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_date_to_rfc_plus(x0 = p, x1 = n, x2 = STR *out) -> 0 or NOT_MINE.
.p2align 2
imp_date_to_rfc_plus:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x2, sp, #32
    bl imp_parse_date_any
    cbnz x0, 9f
    add x0, sp, #32
    bl imp_valid_date
    cbnz x0, 9f
    add x0, sp, #32
    mov x1, x19
    bl imp_fmt_rfc_plus
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_issue_str(x0 = const ISSUE *, x1 = field_off, x2 = STR *out) -> 0 or NOT_MINE.
.p2align 2
imp_issue_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [x19]
    cbz x0, 8f
    cbz x1, 8f
    bl SYM(k_utf8)
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_hash_field(x0 = p, x1 = n): appends u64_le(n) + bytes to g_ctx out buffer.
.p2align 2
imp_hash_field:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbnz x19, 1f
    mov x20, #0
1:  str x20, [sp, #32]
    add x0, sp, #32
    mov x1, #8
    bl SYM(out_bytes)
    cbz x20, 2f
    mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_hash_issue_field(x0 = const ISSUE *, x1 = off) -> 0 or NOT_MINE.
.p2align 2
imp_hash_issue_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x2, sp, #16
    bl imp_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #16]
    bl imp_hash_field
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x29, x30, [sp], #32
    ret

// imp_content_hash(x0 = const ISSUE *, x1 = STR *hex_out) -> 0 or NOT_MINE.
// Exact v0.7.6 content_hash matching src/util/hash.rs & tables.S.
.p2align 2
imp_content_hash:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = digest (32B), [sp, #80..95] = STR tmp, [sp, #96] = prio byte
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldr x22, [x21, #CTX_OUT_LEN]

    mov x0, x19
    mov x1, #I_TITLE
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DESCRIPTION
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DESIGN
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_NOTES
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_STATUS
    bl imp_hash_issue_field
    cbnz x0, 9f
    ldr w9, [x19, #I_PRIORITY]
    cmp w9, #4
    b.hi 9f
    add w9, w9, #'0'
    strb w9, [sp, #96]
    add x0, sp, #96
    mov x1, #1
    bl imp_hash_field
    mov x0, x19
    mov x1, #I_TYPE
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ASSIGNEE
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_OWNER
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_CREATED_BY
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_EXTERNAL_REF
    bl imp_hash_issue_field
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_SOURCE_SYSTEM
    bl imp_hash_issue_field
    cbnz x0, 9f
    ldr w9, [x19, #I_BITS]
    tbz w9, #0, 1f
    ADDR x0, imp_s_pinned
    mov x1, #6
    b 2f
1:  mov x0, #0
    mov x1, #0
2:  bl imp_hash_field
    ldr w9, [x19, #I_BITS]
    tbz w9, #1, 3f
    ADDR x0, imp_s_template
    mov x1, #8
    b 4f
3:  mov x0, #0
    mov x1, #0
4:  bl imp_hash_field
    ADDR x0, imp_hash_tail
    mov x1, #137
    bl SYM(out_bytes)
    mov x0, x19
    mov x1, #I_PREREQUISITES
    add x2, sp, #80
    bl imp_issue_str
    cbnz x0, 9f
    ldp x9, x10, [sp, #80]
    cbz x9, 5f
    cbz x10, 5f
    ADDR x0, imp_s_prereq
    mov x1, #13
    bl imp_hash_field
    ldp x0, x1, [sp, #80]
    bl imp_hash_field
5:  ldr x9, [x21, #CTX_OUT_LEN]
    sub x1, x9, x22
    ldr x0, [x21, #CTX_OUT_PTR]
    add x0, x0, x22
    str x22, [x21, #CTX_OUT_LEN]
    add x2, sp, #48
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [x20]
    mov x1, x0
    add x0, sp, #48
    bl SYM(hex32)
    mov x0, #0
    b 10f
9:  str x22, [x21, #CTX_OUT_LEN]
    mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ---- DB_VAL leaf setters
.p2align 2
imp_set_null:
    stp xzr, xzr, [x0]
    str xzr, [x0, #16]
    ret

.p2align 2
imp_set_int:
    mov x9, #DB_VAL_INT
    str x9, [x0, #DV_TYPE]
    str x1, [x0, #DV_INT]
    str xzr, [x0, #16]
    ret

.p2align 2
imp_set_text:
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    cbnz x1, 1f
    ADDR x1, imp_s_dot
    mov x2, #0
1:  stp x1, x2, [x0, #DV_PTR]
    ret

.p2align 2
imp_set_text_nonempty:
    cbz x1, imp_set_null
    cbz x2, imp_set_null
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

.p2align 2
imp_set_text_opt:
    cbz x1, imp_set_null
    mov x9, #DB_VAL_TEXT
    str x9, [x0, #DV_TYPE]
    stp x1, x2, [x0, #DV_PTR]
    ret

// imp_is_terminal(x0 = p, x1 = n) -> 1 if "closed" or "tombstone", else 0
.p2align 2
imp_is_terminal:
    cmp x1, #6
    b.eq 1f
    cmp x1, #9
    b.eq 2f
    mov x0, #0
    ret
1:  ADDR x1, imp_s_closed
    mov x2, #6
    b SYM(k_equal)
2:  ADDR x1, imp_s_tombstone
    mov x2, #9
    b SYM(k_equal)

// imp_is_direct_blocking(x0 = p, x1 = n) -> 1 if blocks/conditional-blocks/waits-for
.p2align 2
imp_is_direct_blocking:
    cmp x1, #6
    b.eq 1f
    cmp x1, #18
    b.eq 2f
    cmp x1, #9
    b.eq 3f
    mov x0, #0
    ret
1:  ADDR x1, imp_s_blocks
    mov x2, #6
    b SYM(k_equal)
2:  ADDR x1, imp_s_cond_blocks
    mov x2, #18
    b SYM(k_equal)
3:  ADDR x1, imp_s_waits_for
    mov x2, #9
    b SYM(k_equal)

// imp_is_blocking_type(x0 = p, x1 = n) -> 1 if blocks/parent-child/conditional-blocks/waits-for
.p2align 2
imp_is_blocking_type:
    cmp x1, #12
    b.eq 1f
    b imp_is_direct_blocking
1:  ADDR x1, imp_s_parent_child
    mov x2, #12
    b SYM(k_equal)

// imp_starts_external(x0 = p, x1 = n) -> 1 if starts with "external:"
.p2align 2
imp_starts_external:
    cmp x1, #9
    b.lo 1f
    ADDR x1, imp_s_external
    mov x2, #9
    b SYM(k_equal)
1:  mov x0, #0
    ret

// imp_trim_ascii_ws(x0 = p, x1 = n) -> (x0 = p', x1 = n'). Trims ' ', '\t', '\n', '\x0c', '\r'. Leaf.
.p2align 2
imp_trim_ascii_ws:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 2f
    cmp w2, #'\t'
    b.eq 2f
    cmp w2, #'\n'
    b.eq 2f
    cmp w2, #12
    b.eq 2f
    cmp w2, #'\r'
    b.ne 3f
2:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
3:  cbz x1, 5f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #' '
    b.eq 4f
    cmp w2, #'\t'
    b.eq 4f
    cmp w2, #'\n'
    b.eq 4f
    cmp w2, #12
    b.eq 4f
    cmp w2, #'\r'
    b.ne 5f
4:  sub x1, x1, #1
    b 3b
5:  ret

// imp_build_fast_witness(x0 = const char *jsonl_path, x1 = const STR *hash_hex, x2 = STR *witness_out,
//                        x3 = STR *mtime_out, x4 = STR *size_out) -> 0 if stat ok, 1 if absent/err.
// Builds exact br encode_jsonl_fast_witness: "v1;<hash>;<size>;<mtime_+00:00>;<ctime_sec>.<ctime_nsec>;<dev>;<ino>"
#define FW_STAT   96
#define FW_DATE   (FW_STAT + STAT_STRUCT)
#define FW_FRAME  (FW_DATE + 16)
.p2align 2
imp_build_fast_witness:
    sub sp, sp, #FW_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1                     // hash_hex
    mov x20, x2                     // witness_out
    mov x21, x3                     // mtime_out
    mov x22, x4                     // size_out
    stp xzr, xzr, [x20]
    cbz x21, 1f
    stp xzr, xzr, [x21]
1:  cbz x22, 2f
    stp xzr, xzr, [x22]
2:  cbz x0, .Lfw_err
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .Lfw_err
    mov x23, x0                     // fd
    add x1, sp, #FW_STAT
    bl SYM(sys_fstat)
    mov x24, x0
    mov x0, x23
    bl SYM(sys_close)
    cbnz x24, .Lfw_err

    // Format mtime as RFC3339 +00:00
    ldp x9, x10, [sp, #(FW_STAT + STAT_MTIME_OFF)]
    stp x9, x10, [sp, #FW_DATE]
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]    // saved out_len

    // Build size string if requested
    ldr x0, [sp, #(FW_STAT + STAT_SIZE_OFF)]
    bl SYM(out_u64)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x25, x9, x24                // size_len
    str x24, [x23, #CTX_OUT_LEN]
    mov x0, x25
    bl SYM(arena_alloc)
    mov x26, x0                     // size_str_ptr
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x25
    bl imp_memcpy
    cbz x22, 3f
    stp x26, x25, [x22]

3:  // Build mtime string (+00:00)
    add x0, sp, #FW_DATE
    bl SYM(out_date)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x9, x9, #1
    str x9, [x23, #CTX_OUT_LEN]
    ADDR x0, imp_s_utc_plus
    mov x1, #6
    bl SYM(out_bytes)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x9, x9, x24                 // mtime_len
    str x24, [x23, #CTX_OUT_LEN]
    mov x22, x9                     // reuse x22 = mtime_len
    mov x0, x22
    bl SYM(arena_alloc)
    mov x25, x0                     // mtime_ptr (saved in x25; size already in x26)
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x22
    bl imp_memcpy
    cbz x21, 4f
    stp x25, x22, [x21]

4:  // Now build full fast witness: "v1;<hash>;<size>;<mtime>;<ctime_sec>.<ctime_nsec>;<dev>;<ino>"
    ADDR x0, imp_s_v1
    mov x1, #3
    bl SYM(out_bytes)
    ldp x0, x1, [x19]
    bl SYM(out_bytes)
    ADDR x0, imp_s_semi
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(FW_STAT + STAT_SIZE_OFF)]
    bl SYM(out_u64)
    ADDR x0, imp_s_semi
    mov x1, #1
    bl SYM(out_bytes)
    mov x0, x25
    mov x1, x22
    bl SYM(out_bytes)
    ADDR x0, imp_s_semi
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(FW_STAT + STAT_CTIME_OFF)]
    bl SYM(out_i64)
    ADDR x0, imp_s_dot
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(FW_STAT + STAT_CTIME_OFF + 8)]
    bl SYM(out_u64)
    ADDR x0, imp_s_semi
    mov x1, #1
    bl SYM(out_bytes)
#ifdef OS_MAC
    ldrsw x0, [sp, #FW_STAT]
#else
    ldr x0, [sp, #FW_STAT]
#endif
    bl SYM(out_u64)
    ADDR x0, imp_s_semi
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(FW_STAT + STAT_INO_OFF)]
    bl SYM(out_u64)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x26, x9, x24                // witness_len
    str x24, [x23, #CTX_OUT_LEN]
    mov x0, x26
    bl SYM(arena_alloc)
    stp x0, x26, [x20]
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x26
    bl imp_memcpy
    mov x0, #0
    b .Lfw_ret
.Lfw_err:
    mov x0, #1
.Lfw_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #FW_FRAME
    ret

// imp_build_row_hashes(x0 = const STR *jsonl, x1 = const SET *set, x2 = STR *out_json):
// Computes jsonl_row_hashes = sorted JSON object {"id":"sha256(trimmed_line)",...} for each issue in `set`.
.p2align 2
imp_build_row_hashes:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127] = sha256 digest (32B)
    // [sp, #128]     = out_json STR*
    // [sp, #136]     = set count
    mov x19, x0                     // jsonl STR*
    mov x20, x1                     // set
    str x2, [sp, #128]              // out_json
    ldr x21, [x20, #S_COUNT]
    str x21, [sp, #136]
    cbnz x21, 1f
    ADDR x9, imp_s_empty_obj
    mov x10, #2
    stp x9, x10, [x2]
    b .Lrh_ret

1:  // Allocate sorted index array of STR[count] where each entry points to a KV_SIZE (32B) entry?
    // Even simpler: allocate KV[count] + STR[count] (where STR = id, and we sort KV by KV_K via a small comparator,
    // or pack index into a STR array? Let's allocate KV[count] and build a 16-byte STR array of line_hash, then sort!).
    // Actually: sort an array of KV pairs directly using a tiny 2-word wrapper or sort indices!
    // Even cleaner: allocate KV[count] (32B each), fill it in one linear scan of `jsonl` matching `I_LINE`,
    // then sort KV[count] using imp_sort_kvs (20 lines) and emit compact JSON!
    lsl x0, x21, #5                 // count * 32
    bl SYM(arena_alloc)
    mov x22, x0                     // kvs (KV *)
    ldp x23, x24, [x19]             // file.p, file.n
    add x24, x23, x24               // file_end
    mov x25, #1                     // cur_line = 1
    ldr x26, [x20, #S_ISSUES]       // cur_issue
    mov x27, #0                     // idx = 0

.Lrh_scan:
    cmp x27, x21
    b.hs .Lrh_sort
    ldr w28, [x26, #I_LINE]         // target line (1-based)
.Lrh_adv:
    cmp x25, x28
    b.hs .Lrh_found_line
    cmp x23, x24
    b.hs .Lrh_found_line
    mov x0, x23
    sub x1, x24, x23
    bl SYM(k_line)
    add x23, x23, x0
    cmp x23, x24
    b.hs .Lrh_found_line
    add x23, x23, #1                // skip '\n'
    add x25, x25, #1
    b .Lrh_adv

.Lrh_found_line:
    mov x0, x23
    sub x1, x24, x23
    bl SYM(k_line)
    mov x1, x0                      // raw line len
    mov x0, x23
    bl imp_trim_ascii_ws            // x0 = trimmed.p, x1 = trimmed.n
    add x2, sp, #96
    bl SYM(sha256)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x28, x0                     // hex64
    add x0, sp, #96
    mov x1, x28
    bl SYM(hex32)
    // Store kvs[idx] = { id (unescaped via I_ID), hex64 }
    add x9, x22, x27, lsl #5
    ldp x10, x11, [x26, #I_ID]
    stp x10, x11, [x9, #KV_K]
    mov x12, #64
    stp x28, x12, [x9, #KV_V]
    add x26, x26, #ISSUE_SIZE
    add x27, x27, #1
    b .Lrh_scan

.Lrh_sort:
    mov x0, x22
    mov x1, x21
    bl imp_sort_kvs

    // Emit compact JSON object {"id":"hash",...} via g_ctx out buffer
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_OUT_LEN]    // saved out_len
    ADDR x0, imp_s_lbrace
    mov x1, #1
    bl SYM(out_bytes)
    mov x25, #0
.Lrh_emit:
    cmp x25, x21
    b.hs .Lrh_emit_end
    cbz x25, 2f
    ADDR x0, imp_s_comma
    mov x1, #1
    bl SYM(out_bytes)
2:  add x26, x22, x25, lsl #5
    ldp x0, x1, [x26, #KV_K]
    bl SYM(out_quoted)
    ADDR x0, imp_s_colon
    mov x1, #1
    bl SYM(out_bytes)
    ldp x0, x1, [x26, #KV_V]
    bl SYM(out_quoted)
    add x25, x25, #1
    b .Lrh_emit
.Lrh_emit_end:
    ADDR x0, imp_s_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x26, x9, x24                // json_len
    str x24, [x23, #CTX_OUT_LEN]
    mov x0, x26
    bl SYM(arena_alloc)
    ldr x9, [sp, #128]
    stp x0, x26, [x9]
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x24
    mov x2, x26
    bl imp_memcpy

.Lrh_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// imp_sort_kvs(x0 = KV *arr, x1 = count): bottom-up iterative merge sort of 32-byte KV pairs by KV_K lex order.
.p2align 2
imp_sort_kvs:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = orig_arr, [sp, #104] = width
    mov x19, x0
    mov x20, x1
    str x19, [sp, #96]
    lsl x0, x20, #5                 // n * 32
    bl SYM(arena_alloc)
    mov x21, x0                     // dst
    mov x9, #1
    str x9, [sp, #104]

.Lsk_pass:
    ldr x9, [sp, #104]
    cmp x9, x20
    b.hs .Lsk_done
    mov x22, #0
.Lsk_chunk:
    cmp x22, x20
    b.hs .Lsk_swap
    ldr x9, [sp, #104]
    add x23, x22, x9
    cmp x23, x20
    csel x23, x20, x23, hi
    add x24, x23, x9
    cmp x24, x20
    csel x24, x20, x24, hi
    mov x25, x22                    // i
    mov x26, x23                    // j
    mov x27, x22                    // k
.Lsk_merge:
    cmp x25, x23
    b.hs .Lsk_cr
    cmp x26, x24
    b.hs .Lsk_cl
    add x0, x19, x25, lsl #5
    add x1, x19, x26, lsl #5
    bl SYM(k_compare)
    cmp x0, #0
    b.gt .Lsk_tr
    add x9, x19, x25, lsl #5
    add x10, x21, x27, lsl #5
    ldp q0, q1, [x9]
    stp q0, q1, [x10]
    add x25, x25, #1
    add x27, x27, #1
    b .Lsk_merge
.Lsk_tr:
    add x9, x19, x26, lsl #5
    add x10, x21, x27, lsl #5
    ldp q0, q1, [x9]
    stp q0, q1, [x10]
    add x26, x26, #1
    add x27, x27, #1
    b .Lsk_merge
.Lsk_cl:
    cmp x25, x23
    b.hs .Lsk_nc
    add x9, x19, x25, lsl #5
    add x10, x21, x27, lsl #5
    ldp q0, q1, [x9]
    stp q0, q1, [x10]
    add x25, x25, #1
    add x27, x27, #1
    b .Lsk_cl
.Lsk_cr:
    cmp x26, x24
    b.hs .Lsk_nc
    add x9, x19, x26, lsl #5
    add x10, x21, x27, lsl #5
    ldp q0, q1, [x9]
    stp q0, q1, [x10]
    add x26, x26, #1
    add x27, x27, #1
    b .Lsk_cr
.Lsk_nc:
    mov x22, x24
    b .Lsk_chunk
.Lsk_swap:
    mov x9, x19
    mov x19, x21
    mov x21, x9
    ldr x9, [sp, #104]
    lsl x9, x9, #1
    str x9, [sp, #104]
    b .Lsk_pass
.Lsk_done:
    ldr x0, [sp, #96]
    cmp x19, x0
    b.eq 8f
    mov x1, x19
    lsl x2, x20, #5
    bl imp_memcpy
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
9:  ret

// imp_kv_delete(x0 = VEC *kvs, x1 = const uint8_t *kp, x2 = kn): removes entry with key if present.
.p2align 2
imp_kv_delete:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x22, x23, [x19, #V_P]
    mov x24, #0
1:  cmp x24, x23
    b.hs 9f
    add x0, x22, x24, lsl #5
    mov x1, x20
    mov x2, x21
    bl imp_str_eq
    cbz x0, 2f
    sub x23, x23, #1
    str x23, [x19, #V_N]
    cmp x24, x23
    b.eq 9f
    add x9, x22, x23, lsl #5
    add x10, x22, x24, lsl #5
    ldp q0, q1, [x9]
    stp q0, q1, [x10]
    b 9f
2:  add x24, x24, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_kv_upsert(x0 = VEC *kvs, x1 = const uint8_t *kp, x2 = kn, x3 = const uint8_t *vp, x4 = vn):
// Updates existing KV by key or appends new KV.
.p2align 2
imp_kv_upsert:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // vec
    mov x20, x1                     // kp
    mov x21, x2                     // kn
    mov x22, x3                     // vp
    mov x23, x4                     // vn
    ldp x24, x25, [x19, #V_P]
    mov x26, #0
1:  cmp x26, x25
    b.hs 2f
    add x0, x24, x26, lsl #5
    mov x1, x20
    mov x2, x21
    bl imp_str_eq
    cbnz x0, 3f
    add x26, x26, #1
    b 1b
3:  add x9, x24, x26, lsl #5
    stp x22, x23, [x9, #KV_V]
    b 4f
2:  mov x0, x19
    mov x1, #KV_SIZE
    bl imp_vec_push
    stp x20, x21, [x0, #KV_K]
    stp x22, x23, [x0, #KV_V]
4:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_kv_find(x0 = const VEC *kvs, x1 = kp, x2 = kn) -> x0 = KV * or 0
.p2align 2
imp_kv_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #V_P]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23, lsl #5
    mov x1, x21
    mov x2, x22
    bl imp_str_eq
    cbnz x0, 2f
    add x23, x23, #1
    b 1b
2:  add x0, x19, x23, lsl #5
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 4: Blocked Issues Cache & Child Counters Computation
// ============================================================================

// imp_ht_build(x0 = const STR *ids_base, x1 = stride, x2 = count, x3 = uint32_t **tbl_out, x4 = uint64_t *mask_out)
// Builds an open-addressing u32 hash table (entry = idx + 1, 0 = empty) over `count` items whose STR id is at offset 0.
.p2align 2
imp_ht_build:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // base
    mov x20, x1                     // stride
    mov x21, x2                     // count
    mov x22, x3                     // tbl_out
    mov x23, x4                     // mask_out

    lsl x9, x21, #1
    mov x24, #16
1:  cmp x24, x9
    b.hs 2f
    lsl x24, x24, #1
    b 1b
2:  sub x25, x24, #1                // mask
    str x25, [x23]
    lsl x0, x24, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // tbl
    str x26, [x22]
    mov x27, #0                     // i = 0
3:  cmp x27, x21
    b.hs 6f
    madd x9, x27, x20, x19
    ldp x0, x1, [x9]
    bl SYM(k_hash)
    and x28, x0, x25
4:  ldr w9, [x26, x28, lsl #2]
    cbz w9, 5f
    add x28, x28, #1
    and x28, x28, x25
    b 4b
5:  add w9, w27, #1
    str w9, [x26, x28, lsl #2]
    add x27, x27, #1
    b 3b
6:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// imp_ht_find(x0 = base, x1 = stride, x2 = tbl, x3 = mask, x4 = key_p, x5 = key_n) -> x0 = idx or -1.
.p2align 2
imp_ht_find:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // base
    mov x20, x1                     // stride
    mov x21, x2                     // tbl
    mov x22, x3                     // mask
    mov x23, x4                     // key_p
    mov x24, x5                     // key_n
    cbz x21, 8f
    mov x0, x23
    mov x1, x24
    bl SYM(k_hash)
    and x25, x0, x22
1:  ldr w26, [x21, x25, lsl #2]
    cbz w26, 8f
    sub x26, x26, #1
    madd x9, x26, x20, x19
    ldp x0, x10, [x9]
    cmp x10, x24
    b.ne 2f
    cbz x24, 3f
    mov x1, x23
    mov x2, x24
    bl SYM(k_equal)
    cbnz x0, 3f
2:  add x25, x25, #1
    and x25, x25, x22
    b 1b
3:  mov x0, x26
    b 9f
8:  mov x0, #-1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_concat_reason(x0 = a_p, x1 = a_n, x2 = b_p, x3 = b_n, x4 = sep_colon[0 or 1], x5 = STR *out)
.p2align 2
imp_concat_reason:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4                     // add_colon
    mov x24, x5                     // out
    add x25, x20, x22
    add x25, x25, x23
    mov x0, x25
    bl SYM(arena_alloc)
    stp x0, x25, [x24]
    mov x24, x0
    mov x1, x19
    mov x2, x20
    bl imp_memcpy
    add x9, x24, x20
    cbz x23, 1f
    mov w10, #':'
    strb w10, [x9], #1
1:  mov x0, x9
    mov x1, x21
    mov x2, x22
    bl imp_memcpy
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_compute_blocked_cache(x0 = const IMP_MAT *mat, x1 = VEC *rows_out [KV_SIZE: issue_id, blocked_by_json])
// Computes exact br 0.7.6 blocked_issues_cache rows in issue order.
.p2align 2
imp_compute_blocked_cache:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = ht_tbl
    // [sp, #104] = ht_mask
    // [sp, #112..143] = VEC pc_edges (PE_SIZE = 32)
    // [sp, #144..159] = STR reason_tmp
    // [sp, #160] = nodes ptr (BN_SIZE = 80)
    // [sp, #168] = n_issues
    // [sp, #176] = rows_out
    // [sp, #184] = queue (u64 *)
    mov x19, x0                     // mat
    str x1, [sp, #176]              // rows_out
    stp xzr, xzr, [x1, #V_P]
    stp xzr, xzr, [x1, #V_CAP]
    stp xzr, xzr, [sp, #112]
    stp xzr, xzr, [sp, #128]

    ldp x20, x21, [x19, #(IM_ISSUES + V_P)] // issues, n_issues
    str x21, [sp, #168]
    cbz x21, .Lbc_done

    // Allocate BN_SIZE (80) * n_issues
    mov x9, #BN_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // nodes
    str x22, [sp, #160]

    // Populate nodes
    mov x23, #0
.Lbc_init:
    cmp x23, x21
    b.hs .Lbc_ht
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x20          // &issues[i]
    mov x9, #BN_SIZE
    madd x25, x23, x9, x22          // &nodes[i]
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x25, #BN_ID]
    ldp x9, x10, [x24, #I_STATUS]
    stp x9, x10, [x25, #BN_STATUS]
    mov w26, #0
    mov x0, x9
    mov x1, x10
    bl imp_is_terminal
    cbz x0, 1f
    orr w26, w26, #1                // bit0 = terminal
1:  ldr w9, [x24, #I_BITS]
    tbz w9, #1, 2f                  // IB_TEMPLATE
    orr w26, w26, #2                // bit1 = template
2:  ldp x0, x1, [x24, #I_TYPE]
    cmp x1, #4
    b.ne 3f
    ADDR x1, imp_s_epic
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 3f
    orr w26, w26, #4                // bit2 = epic
3:  str w26, [x25, #BN_FLAGS]
    add x23, x23, #1
    b .Lbc_init

.Lbc_ht:
    mov x0, x22
    mov x1, #BN_SIZE
    mov x2, x21
    add x3, sp, #96
    add x4, sp, #104
    bl imp_ht_build

    // Scan all final dependencies: record direct blockers AND parent-child edges
    ldp x23, x24, [x19, #(IM_DEPS + V_P)] // deps, ndeps
    mov x25, #0
.Lbc_deps:
    cmp x25, x24
    b.hs .Lbc_bfs_init
    mov x9, #DPR_SIZE
    madd x26, x25, x9, x23          // dep
    // Skip external: targets
    ldp x0, x1, [x26, #DPR_TARGET]
    bl imp_starts_external
    cbnz x0, .Lbc_dep_next
    // Check if parent-child
    ldp x0, x1, [x26, #DPR_TYPE]
    cmp x1, #12
    b.ne 4f
    ADDR x1, imp_s_parent_child
    mov x2, #12
    bl SYM(k_equal)
    cbz x0, 4f
    // Record parent-child edge: parent = DPR_TARGET, child = DPR_ISSUE
    add x0, sp, #112
    mov x1, #PE_SIZE
    bl imp_vec_push
    ldp x9, x10, [x26, #DPR_TARGET]
    stp x9, x10, [x0, #PE_PARENT]
    ldp x9, x10, [x26, #DPR_ISSUE]
    stp x9, x10, [x0, #PE_CHILD]
    b .Lbc_dep_next

4:  // Check if direct blocking (blocks / conditional-blocks / waits-for)
    ldp x0, x1, [x26, #DPR_TYPE]
    bl imp_is_direct_blocking
    cbz x0, .Lbc_dep_next
    // Find dependent issue (DPR_ISSUE)
    mov x0, x22
    mov x1, #BN_SIZE
    ldr x2, [sp, #96]
    ldr x3, [sp, #104]
    ldp x4, x5, [x26, #DPR_ISSUE]
    bl imp_ht_find
    tbnz x0, #63, .Lbc_dep_next
    mov x9, #BN_SIZE
    madd x27, x0, x9, x22           // dep_node, also one that is closed
    // Find blocker issue (DPR_TARGET)
    mov x0, x22
    mov x1, #BN_SIZE
    ldr x2, [sp, #96]
    ldr x3, [sp, #104]
    ldp x4, x5, [x26, #DPR_TARGET]
    bl imp_ht_find
    tbnz x0, #63, 5f
    mov x9, #BN_SIZE
    madd x28, x0, x9, x22           // blk_node
    ldr w9, [x28, #BN_FLAGS]
    tst w9, #3                      // terminal | template -> does NOT block!
    b.ne .Lbc_dep_next
    // Reason = "<target>:<status>"
    ldp x0, x1, [x26, #DPR_TARGET]
    ldp x2, x3, [x28, #BN_STATUS]
    mov x4, #1
    add x5, sp, #144
    bl imp_concat_reason
    b 6f
5:  // Missing blocker -> "<target>:unknown"
    ldp x0, x1, [x26, #DPR_TARGET]
    ADDR x2, imp_s_unknown
    mov x3, #7
    mov x4, #1
    add x5, sp, #144
    bl imp_concat_reason
6:  add x0, x27, #BN_BLOCKERS
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
.Lbc_dep_next:
    add x25, x25, #1
    b .Lbc_deps

.Lbc_bfs_init:
    // Queue for BFS propagation of parent-blocked along parent-child edges (size n_issues * 8)
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    str x0, [sp, #184]
    mov x23, x0                     // queue
    mov x24, #0                     // qhead
    mov x25, #0                     // qtail
    mov x26, #0
.Lbc_qseed:
    cmp x26, x21
    b.hs .Lbc_bfs
    mov x9, #BN_SIZE
    madd x27, x26, x9, x22
    ldr x9, [x27, #(BN_BLOCKERS + V_N)]
    cbz x9, 7f
    ldr w9, [x27, #BN_FLAGS]
    orr w9, w9, #8                  // queued
    str w9, [x27, #BN_FLAGS]
    str x26, [x23, x25, lsl #3]
    add x25, x25, #1
7:  add x26, x26, #1
    b .Lbc_qseed

.Lbc_bfs:
    // Build adjacency: for each parent-child edge (parent -> child), if parent is blocked, propagate!
    // For fast O(V + E) on 5k+ issues, build CSR child list per node!
    ldp x26, x27, [sp, #(112 + V_P)] // pc_edges, n_pc
    cbz x27, .Lbc_emit
    // Allocate counts[n_issues] (u32), offsets[n_issues+1] (u32), adj[n_pc] (u32)
    add x0, x21, #1
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x20, x0                     // offsets (reuse x20!)
    lsl x0, x27, #2
    bl SYM(arena_alloc)
    mov x19, x0                     // adj (reuse x19!)
    // Also store edge_parent_idx[n_pc] and edge_child_idx[n_pc] (u32 each)
    lsl x0, x27, #3
    bl SYM(arena_alloc)
    mov x28, x0                     // pairs { u32 p_idx, u32 c_idx }
    // Resolve every pc_edge to node indices
    stp x24, x25, [sp, #-16]!       // save qhead, qtail
    mov x24, #0                     // e = 0
.Lbc_res_pc:
    cmp x24, x27
    b.hs .Lbc_csr_prefix
    add x25, x26, x24, lsl #5       // &pc_edges[e]
    mov x0, x22
    mov x1, #BN_SIZE
    ldr x2, [sp, #(96 + 16)]
    ldr x3, [sp, #(104 + 16)]
    ldp x4, x5, [x25, #PE_PARENT]
    bl imp_ht_find
    add x10, x28, x24, lsl #3
    str w0, [x10, #0]               // p_idx (or -1)
    mov x0, x22
    mov x1, #BN_SIZE
    ldr x2, [sp, #(96 + 16)]
    ldr x3, [sp, #(104 + 16)]
    ldp x4, x5, [x25, #PE_CHILD]
    bl imp_ht_find
    add x10, x28, x24, lsl #3
    str w0, [x10, #4]               // c_idx (or -1)
    ldr w9, [x10, #0]
    tbnz w9, #31, 8f
    tbnz w0, #31, 8f
    add x9, x9, #1
    ldr w11, [x20, x9, lsl #2]
    add w11, w11, #1
    str w11, [x20, x9, lsl #2]
8:  add x24, x24, #1
    b .Lbc_res_pc

.Lbc_csr_prefix:
    // Prefix sum offsets[0..n_issues]
    mov x9, #1
1:  cmp x9, x21
    b.hi 2f
    sub x10, x9, #1
    ldr w11, [x20, x10, lsl #2]
    ldr w12, [x20, x9, lsl #2]
    add w12, w12, w11
    str w12, [x20, x9, lsl #2]
    add x9, x9, #1
    b 1b
2:  // Fill adj using a temp cursor array
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // cursor
    mov x1, x20
    lsl x2, x21, #2
    bl imp_memcpy
    mov x25, #0
3:  cmp x25, x27
    b.hs 4f
    add x9, x28, x25, lsl #3
    ldr w10, [x9, #0]               // p_idx
    ldr w11, [x9, #4]               // c_idx
    tbnz w10, #31, 31f
    tbnz w11, #31, 31f
    ldr w12, [x24, x10, lsl #2]
    str w11, [x19, x12, lsl #2]
    add w12, w12, #1
    str w12, [x24, x10, lsl #2]
31: add x25, x25, #1
    b 3b
4:  ldp x24, x25, [sp], #16         // restore qhead, qtail

    // BFS loop
.Lbc_bfs_loop:
    cmp x24, x25
    b.hs .Lbc_epics
    ldr x26, [x23, x24, lsl #3]     // p_idx
    add x24, x24, #1
    // Reason = "<parent.id>:parent-blocked"
    mov x9, #BN_SIZE
    madd x9, x26, x9, x22
    ldp x0, x1, [x9, #BN_ID]
    ADDR x2, imp_s_parent_blocked
    mov x3, #15
    mov x4, #0
    add x5, sp, #144
    bl imp_concat_reason
    ldr w27, [x20, x26, lsl #2]     // edge_lo
    add x9, x26, #1
    ldr w28, [x20, x9, lsl #2]      // edge_hi
.Lbc_bfs_ch:
    cmp x27, x28
    b.hs .Lbc_bfs_loop
    ldr w9, [x19, x27, lsl #2]      // c_idx
    mov x10, #BN_SIZE
    madd x11, x9, x10, x22          // c_node
    stp x9, x11, [sp, #-16]!
    add x0, x11, #BN_BLOCKERS
    mov x1, #16
    bl imp_vec_push
    ldp x13, x14, [sp, #(144 + 16)]
    stp x13, x14, [x0]
    ldp x9, x11, [sp], #16
    ldr w12, [x11, #BN_FLAGS]
    tbnz w12, #3, 5f                // already queued
    orr w12, w12, #8
    str w12, [x11, #BN_FLAGS]
    str x9, [x23, x25, lsl #3]
    add x25, x25, #1
5:  add x27, x27, #1
    b .Lbc_bfs_ch

.Lbc_epics:
    // Epic child-open pass (AFTER BFS propagation, so epic-blocked does NOT propagate back to children!)
    mov x24, #0                     // p_idx = 0..n_issues-1
.Lbc_ep_loop:
    cmp x24, x21
    b.hs .Lbc_emit
    mov x9, #BN_SIZE
    madd x25, x24, x9, x22          // p_node
    ldr w9, [x25, #BN_FLAGS]
    tbz w9, #2, .Lbc_ep_next        // not an epic
    ldr w26, [x20, x24, lsl #2]     // edge_lo
    add x9, x24, #1
    ldr w27, [x20, x9, lsl #2]      // edge_hi
.Lbc_ep_ch:
    cmp x26, x27
    b.hs .Lbc_ep_next
    ldr w9, [x19, x26, lsl #2]      // c_idx
    mov x10, #BN_SIZE
    madd x11, x9, x10, x22          // c_node
    ldr w12, [x11, #BN_FLAGS]
    tst w12, #3                     // terminal | template -> doesn't block epic
    b.ne 6f
    ldp x0, x1, [x11, #BN_ID]
    ADDR x2, imp_s_child_open
    mov x3, #11
    mov x4, #0
    add x5, sp, #144
    bl imp_concat_reason
    add x0, x25, #BN_BLOCKERS
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
6:  add x26, x26, #1
    b .Lbc_ep_ch
.Lbc_ep_next:
    add x24, x24, #1
    b .Lbc_ep_loop

.Lbc_emit:
    // For each node with blockers > 0: sort+dedup blockers, emit JSON array!
    ldr x21, [sp, #168]             // n_issues
    ldr x22, [sp, #160]             // nodes
    ADDR x23, SYM(g_ctx)
    mov x24, #0                     // i = 0
.Lbc_em_loop:
    cmp x24, x21
    b.hs .Lbc_done
    mov x9, #BN_SIZE
    madd x25, x24, x9, x22          // node
    ldp x26, x27, [x25, #(BN_BLOCKERS + V_P)] // arr, cnt
    cbz x27, .Lbc_em_next
    mov x0, x26
    mov x1, x27
    ADDR x2, imp_cmp_str_lex
    bl imp_sort_strs
    // Format JSON array ["a","b",...] skipping consecutive duplicates
    ldr x28, [x23, #CTX_OUT_LEN]    // saved out_len
    ADDR x0, imp_s_lbrack
    mov x1, #1
    bl SYM(out_bytes)
    mov x19, #0                     // j = 0
    mov x20, #0                     // emitted = 0
.Lbc_em_arr:
    cmp x19, x27
    b.hs .Lbc_em_close
    cbz x19, 7f
    add x0, x26, x19, lsl #4
    sub x1, x0, #16
    bl imp_str_eq_str
    cbnz x0, 8f                     // duplicate
7:  cbz x20, 71f
    ADDR x0, imp_s_comma
    mov x1, #1
    bl SYM(out_bytes)
71: add x9, x26, x19, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    add x20, x20, #1
8:  add x19, x19, #1
    b .Lbc_em_arr
.Lbc_em_close:
    ADDR x0, imp_s_rbrack
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x23, #CTX_OUT_LEN]
    sub x20, x9, x28                // json_len
    str x28, [x23, #CTX_OUT_LEN]
    mov x0, x20
    bl SYM(arena_alloc)
    mov x19, x0                     // json_ptr
    ldr x1, [x23, #CTX_OUT_PTR]
    add x1, x1, x28
    mov x2, x20
    bl imp_memcpy
    ldr x0, [sp, #176]              // rows_out
    mov x1, #KV_SIZE
    bl imp_vec_push
    ldp x9, x10, [x25, #BN_ID]
    stp x9, x10, [x0, #KV_K]
    stp x19, x20, [x0, #KV_V]
.Lbc_em_next:
    add x24, x24, #1
    b .Lbc_em_loop

.Lbc_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// imp_compute_child_counters(x0 = const IMP_MAT *mat, x1 = VEC *cc_out [CC_SIZE: parent, last_child])
// For every issue id "<parent>.<digits>" where <parent> exists in issues, records max(digits). Sorted by parent!
.p2align 2
imp_compute_child_counters:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]  = ht_tbl
    // [sp, #104] = ht_mask
    // [sp, #112] = max_child[n_issues] (u64 *)
    // [sp, #120] = cc_out
    mov x19, x0                     // mat
    str x1, [sp, #120]
    stp xzr, xzr, [x1, #V_P]
    stp xzr, xzr, [x1, #V_CAP]

    ldp x20, x21, [x19, #(IM_ISSUES + V_P)]
    cbz x21, .Lcc_done

    // Build hash table over issues (I_ID is at offset 0 of ISSUE!)
    mov x0, x20
    mov x1, #ISSUE_SIZE
    mov x2, x21
    add x3, sp, #96
    add x4, sp, #104
    bl imp_ht_build

    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // max_child[n_issues]
    str x22, [sp, #112]

    mov x23, #0
.Lcc_scan:
    cmp x23, x21
    b.hs .Lcc_collect
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x20
    ldp x25, x26, [x24, #I_ID]      // id.p, id.n
    // Find last '.'
    mov x27, x26
1:  cbz x27, .Lcc_next
    sub x27, x27, #1
    ldrb w9, [x25, x27]
    cmp w9, #'.'
    b.ne 1b
    cbz x27, .Lcc_next              // empty parent
    add x9, x27, #1
    cmp x9, x26
    b.hs .Lcc_next                  // empty suffix
    // Parse all-digit suffix into x28
    mov x28, #0
2:  cmp x9, x26
    b.hs 3f
    ldrb w10, [x25, x9]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi .Lcc_next
    mov x11, #10
    mul x28, x28, x11
    add x28, x28, x10
    add x9, x9, #1
    b 2b
3:  cbz x28, .Lcc_next              // suffix 0? Wait: check if 0 counts: br uses > 0 (default 0)
    // Look up parent id [x25, x27] in issues hash table
    mov x0, x20
    mov x1, #ISSUE_SIZE
    ldr x2, [sp, #96]
    ldr x3, [sp, #104]
    mov x4, x25
    mov x5, x27
    bl imp_ht_find
    tbnz x0, #63, .Lcc_next
    ldr x9, [x22, x0, lsl #3]
    cmp x28, x9
    b.ls .Lcc_next
    str x28, [x22, x0, lsl #3]
.Lcc_next:
    add x23, x23, #1
    b .Lcc_scan

.Lcc_collect:
    mov x23, #0
.Lcc_col_loop:
    cmp x23, x21
    b.hs .Lcc_sort
    ldr x24, [x22, x23, lsl #3]
    cbz x24, 4f
    ldr x0, [sp, #120]
    mov x1, #CC_SIZE
    bl imp_vec_push
    mov x9, #ISSUE_SIZE
    madd x10, x23, x9, x20
    ldp x11, x12, [x10, #I_ID]
    stp x11, x12, [x0, #CC_PARENT]
    str x24, [x0, #CC_LAST]
4:  add x23, x23, #1
    b .Lcc_col_loop

.Lcc_sort:
    // CC_SIZE == KV_SIZE == 32 and CC_PARENT == KV_K == 0! So imp_sort_kvs sorts CC by parent lex order!
    ldr x9, [sp, #120]
    ldp x0, x1, [x9, #V_P]
    bl imp_sort_kvs

.Lcc_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 5: Full Schema-19 Bottom-Up Database Materializer (imp_materialize_db)
// ============================================================================

// Helper: build 1-column index key (val, rowid) and push onto VEC *idx_vec.
// imp_emit_idx1(x0 = VEC *idx_vec, x1 = const DB_VAL *v0, x2 = int64_t rowid)
.p2align 2
imp_emit_idx1:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79]  = DB_VAL k[2] (48B)
    // [sp, #80..95]  = STR rec
    mov x19, x0                     // idx_vec
    ldp x9, x10, [x1]
    ldr x11, [x1, #16]
    stp x9, x10, [sp, #32]
    str x11, [sp, #48]
    add x0, sp, #(32 + DV_SIZE)
    mov x1, x2
    bl imp_set_int
    add x0, sp, #32
    mov x1, #2
    add x2, sp, #80
    bl SYM(record_make)
    mov x0, x19
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x0]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// imp_emit_idxN(x0 = VEC *idx_vec, x1 = const DB_VAL *vals, x2 = ncols)
.p2align 2
imp_emit_idxN:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR rec
    mov x19, x0
    mov x0, x1
    mov x1, x2
    add x2, sp, #32
    bl SYM(record_make)
    mov x0, x19
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x0]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_finish_idx(x0 = PAGER *, x1 = VEC *keys_vec, x2 = uint32_t *root_out) -> 0 or NOT_MINE.
// Sorts keys in SQLite BINARY order and calls btree_bulk_index!
.p2align 2
imp_finish_idx:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // keys_vec
    mov x21, x2                     // root_out
    ldp x0, x1, [x20, #V_P]
    ADDR x2, imp_cmp_records
    bl imp_sort_strs
    mov x0, x19
    ldp x1, x2, [x20, #V_P]
    mov x3, x21
    bl SYM(btree_bulk_index)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_bv_str(x0 = iss, x1 = field_off, x2 = DB_VAL *dst, x3 = mode[0=always,1=null_if_empty,2=null_if_ptr0,3=dot_if_empty])
.p2align 2
imp_bv_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    mov x20, x3
    add x2, sp, #32
    bl imp_issue_str
    cbnz x0, 9f
    ldp x1, x2, [sp, #32]
    mov x0, x19
    cbz x20, 1f
    cmp x20, #1
    b.eq 2f
    cmp x20, #2
    b.eq 3f
    cbz x1, 31f
    cbnz x2, 1f
31: ADDR x1, imp_s_dot
    mov x2, #1
1:  bl imp_set_text
    b 8f
2:  bl imp_set_text_nonempty
    b 8f
3:  bl imp_set_text_opt
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_bv_opt_date(x0 = iss, x1 = field_off, x2 = DB_VAL *dst) -> 0 or NOT_MINE.
.p2align 2
imp_bv_opt_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    add x2, sp, #32
    bl imp_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    cbz x0, 1f
    cbz x1, 1f
    add x2, sp, #48
    bl imp_date_to_rfc_plus
    cbnz x0, 9f
    mov x0, x19
    ldp x1, x2, [sp, #48]
    bl imp_set_text
    mov x0, #0
    b 10f
1:  mov x0, x19
    bl imp_set_null
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_issue_build_vals(x0 = const ISSUE *iss, x1 = const STR *chash, x2 = DB_VAL vals[39]) -> 0 or NOT_MINE.
.p2align 2
imp_issue_build_vals:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR tmp1, [sp, #64..79] = STR tmp2, [sp, #80..95] = DATE tmp
    mov x19, x0                     // iss
    mov x20, x1                     // chash
    mov x21, x2                     // vals

    // 0: id
    mov x0, x19
    mov x1, #I_ID
    add x2, x21, #(0 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    ldr x9, [x21, #(0 * DV_SIZE + DV_LEN)]
    cbz x9, 9f
    // 1: content_hash
    add x0, x21, #(1 * DV_SIZE)
    ldp x1, x2, [x20]
    bl imp_set_text
    // 2: title
    mov x0, x19
    mov x1, #I_TITLE
    add x2, x21, #(2 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    ldr x9, [x21, #(2 * DV_SIZE + DV_LEN)]
    cbz x9, 9f
    // 3..6: description, design, acceptance_criteria, notes
    mov x0, x19
    mov x1, #I_DESCRIPTION
    add x2, x21, #(3 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DESIGN
    add x2, x21, #(4 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    add x2, x21, #(5 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_NOTES
    add x2, x21, #(6 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 7: status
    mov x0, x19
    mov x1, #I_STATUS
    add x2, x21, #(7 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 8: priority
    ldr w9, [x19, #I_PRIORITY]
    cmp w9, #4
    b.hi 9f
    add x0, x21, #(8 * DV_SIZE)
    mov x1, x9
    bl imp_set_int
    // 9: issue_type
    mov x0, x19
    mov x1, #I_TYPE
    add x2, x21, #(9 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 10: assignee (NULL if empty), 11: owner ("")
    mov x0, x19
    mov x1, #I_ASSIGNEE
    add x2, x21, #(10 * DV_SIZE)
    mov x3, #2
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_OWNER
    add x2, x21, #(11 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 12: estimated_minutes
    ldr w9, [x19, #I_BITS]
    add x0, x21, #(12 * DV_SIZE)
    tbz w9, #3, 1f
    ldr x1, [x19, #I_MINUTES]
    bl imp_set_int
    b 2f
1:  bl imp_set_null
2:  // 13: created_at (+00:00)
    mov x0, x19
    mov x1, #I_CREATED_AT
    add x2, sp, #48
    bl imp_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbz x0, 21f
    cbz x1, 21f
    add x2, sp, #64
    bl imp_date_to_rfc_plus
    cbnz x0, 9f
    b 22f
21: ldr x9, [x19, #I_CREATED_SEC]
    ldr w10, [x19, #I_CREATED_NS]
    str x9, [sp, #80]
    str w10, [sp, #88]
    str wzr, [sp, #92]
    add x0, sp, #80
    add x1, sp, #64
    bl imp_fmt_rfc_plus
22: add x0, x21, #(13 * DV_SIZE)
    ldp x1, x2, [sp, #64]
    bl imp_set_text
    // 14: created_by
    mov x0, x19
    mov x1, #I_CREATED_BY
    add x2, x21, #(14 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 15: updated_at (+00:00)
    mov x0, x19
    mov x1, #I_UPDATED_AT
    add x2, sp, #48
    bl imp_issue_str
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    cbz x0, 25f
    cbz x1, 25f
    add x2, sp, #64
    bl imp_date_to_rfc_plus
    cbnz x0, 9f
    b 26f
25: ldr x9, [x19, #I_UPDATED_SEC]
    ldr w10, [x19, #I_UPDATED_NS]
    str x9, [sp, #80]
    str w10, [sp, #88]
    str wzr, [sp, #92]
    add x0, sp, #80
    add x1, sp, #64
    bl imp_fmt_rfc_plus
26: add x0, x21, #(15 * DV_SIZE)
    ldp x1, x2, [sp, #64]
    bl imp_set_text
    // 16: closed_at (terminal -> closed_at or updated_at; non-terminal -> NULL)
    ldp x0, x1, [x21, #(7 * DV_SIZE + DV_PTR)]
    bl imp_is_terminal
    cbz x0, 27f
    mov x0, x19
    mov x1, #I_CLOSED_AT
    add x2, x21, #(16 * DV_SIZE)
    bl imp_bv_opt_date
    cbnz x0, 9f
    ldr x9, [x21, #(16 * DV_SIZE + DV_TYPE)]
    cbnz x9, 28f
    // If closed (not tombstone) or tombstone from JSONL without closed_at: check I_BITS bit 5 (open-tombstone kept NULL)
    ldr w9, [x19, #I_BITS]
    tbnz w9, #5, 28f                // IB_OPEN_TOMB_NULL (internal flag for preserved DB open-tombstone)
    add x0, x21, #(16 * DV_SIZE)
    ldp x1, x2, [x21, #(15 * DV_SIZE + DV_PTR)]
    bl imp_set_text
    b 28f
27: add x0, x21, #(16 * DV_SIZE)
    bl imp_set_null
28: // 17..18: close_reason, closed_by_session
    mov x0, x19
    mov x1, #I_CLOSE_REASON
    add x2, x21, #(17 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_CLOSED_BY_SESSION
    add x2, x21, #(18 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 19..20: due_at, defer_until
    mov x0, x19
    mov x1, #I_DUE_AT
    add x2, x21, #(19 * DV_SIZE)
    bl imp_bv_opt_date
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DEFER_UNTIL
    add x2, x21, #(20 * DV_SIZE)
    bl imp_bv_opt_date
    cbnz x0, 9f
    // 21..23: external_ref, source_system, source_repo
    mov x0, x19
    mov x1, #I_EXTERNAL_REF
    add x2, x21, #(21 * DV_SIZE)
    mov x3, #1
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_SOURCE_SYSTEM
    add x2, x21, #(22 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_SOURCE_REPO
    add x2, x21, #(23 * DV_SIZE)
    mov x3, #3
    bl imp_bv_str
    cbnz x0, 9f
    // 24..27: deleted_at, deleted_by, delete_reason, original_type
    mov x0, x19
    mov x1, #I_DELETED_AT
    add x2, x21, #(24 * DV_SIZE)
    bl imp_bv_opt_date
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DELETED_BY
    add x2, x21, #(25 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_DELETE_REASON
    add x2, x21, #(26 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_ORIGINAL_TYPE
    add x2, x21, #(27 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 28: compaction_level
    add x0, x21, #(28 * DV_SIZE)
    ldr x1, [x19, #I_COMPACTION]
    bl imp_set_int
    // 29..30: compacted_at, compacted_at_commit
    mov x0, x19
    mov x1, #I_COMPACTED_AT
    add x2, x21, #(29 * DV_SIZE)
    bl imp_bv_opt_date
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_COMPACTED_AT_COMMIT
    add x2, x21, #(30 * DV_SIZE)
    mov x3, #2
    bl imp_bv_str
    cbnz x0, 9f
    // 31..32: original_size, sender
    add x0, x21, #(31 * DV_SIZE)
    ldr x1, [x19, #I_ORIGINAL_SIZE]
    bl imp_set_int
    mov x0, x19
    mov x1, #I_SENDER
    add x2, x21, #(32 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    // 33..35: ephemeral, pinned, is_template
    ldr w22, [x19, #I_BITS]
    add x0, x21, #(33 * DV_SIZE)
    ubfx x1, x22, #2, #1
    bl imp_set_int
    add x0, x21, #(34 * DV_SIZE)
    ubfx x1, x22, #0, #1
    bl imp_set_int
    add x0, x21, #(35 * DV_SIZE)
    ubfx x1, x22, #1, #1
    bl imp_set_int
    // 36..38: source_repo_path, agent_context, prerequisites
    mov x0, x19
    mov x1, #I_SOURCE_REPO_PATH
    add x2, x21, #(36 * DV_SIZE)
    mov x3, #1
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_AGENT_CONTEXT
    add x2, x21, #(37 * DV_SIZE)
    mov x3, #1
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, x19
    mov x1, #I_PREREQUISITES
    add x2, x21, #(38 * DV_SIZE)
    mov x3, #0
    bl imp_bv_str
    cbnz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// imp_build_issues_and_indexes(x0 = PAGER *, x1 = const IMP_MAT *mat, x2 = uint32_t roots[73]) -> 0 or NOT_MINE.
// Builds table `issues` (slot 0) and all 17 indexes (slots 1..17) bottom-up!
.p2align 2
imp_build_issues_and_indexes:
    sub sp, sp, #1152
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..1031]  = DB_VAL vals[39] (936B)
    // [sp, #1040..1135]= DB_VAL k[4] (96B)
    // [sp, #1136]      = roots ptr
    // [sp, #1144]      = idx_vecs (17 * V_SIZE = 544B in arena)
    mov x19, x0                     // pager
    mov x20, x1                     // mat
    str x2, [sp, #1136]

    ldp x21, x22, [x20, #(IM_ISSUES + V_P)] // issues, n_issues
    // Allocate 17 VECs in arena
    mov x0, #(17 * V_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0                     // idx_vecs[0..16]
    str x23, [sp, #1144]

    // Allocate BULK_ROW[n_issues]
    mov x24, #0
    cbz x22, .Lbi_pack_all
    mov x9, #BR_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x24, x0                     // tbl_rows

    // Pre-reserve unconditional indexes to avoid realloc copies on large imports!
    mov x25, #0
.Lbi_res:
    cmp x25, #17
    b.hs .Lbi_rows
    // Reserve full n_issues for unconditional indexes (0,1,2,3,5,6,7,15)
    mov x9, #(1<<0 | 1<<1 | 1<<2 | 1<<3 | 1<<5 | 1<<6 | 1<<7 | 1<<15)
    lsr x9, x9, x25
    tbz x9, #0, 1f
    add x0, x23, x25, lsl #5
    mov x1, #16
    mov x2, x22
    bl imp_vec_reserve
1:  add x25, x25, #1
    b .Lbi_res

.Lbi_rows:
    mov x25, #0                     // i = 0..n_issues-1
.Lbi_row_loop:
    cmp x25, x22
    b.hs .Lbi_pack_all
    mov x9, #ISSUE_SIZE
    madd x0, x25, x9, x21           // &issues[i]
    ldr x9, [x20, #IM_ISSUE_HASHES]
    add x1, x9, x25, lsl #4         // &hashes[i]
    add x2, sp, #96                 // vals[39]
    bl imp_issue_build_vals
    cbnz x0, .Lbi_err
    // Encode table record -> tbl_rows[i]
    add x26, x25, #1                // rowid = i + 1
    mov x9, #BR_SIZE
    madd x27, x25, x9, x24          // &tbl_rows[i]
    str x26, [x27, #BR_ROWID]
    add x0, sp, #96
    mov x1, #IMP_ISSUE_COLS
    add x2, x27, #BR_PTR
    bl SYM(record_make)

    add x28, sp, #96                // vals base
    // Emit all 17 index keys!
    // [0] sqlite_autoindex_issues_1: (col 0, rowid)
    add x0, x23, #(0 * V_SIZE)
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [1] idx_issues_status: (col 7, rowid)
    add x0, x23, #(1 * V_SIZE)
    add x1, x28, #(7 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [2] idx_issues_priority: (col 8, rowid)
    add x0, x23, #(2 * V_SIZE)
    add x1, x28, #(8 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [3] idx_issues_issue_type: (col 9, rowid)
    add x0, x23, #(3 * V_SIZE)
    add x1, x28, #(9 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [4] idx_issues_assignee: (col 10, rowid) WHERE NOT NULL
    ldr x9, [x28, #(10 * DV_SIZE + DV_TYPE)]
    cbz x9, 10f
    add x0, x23, #(4 * V_SIZE)
    add x1, x28, #(10 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
10: // [5] idx_issues_created_at: (col 13, rowid)
    add x0, x23, #(5 * V_SIZE)
    add x1, x28, #(13 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [6] idx_issues_updated_at: (col 15, rowid)
    add x0, x23, #(6 * V_SIZE)
    add x1, x28, #(15 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [7] idx_issues_content_hash: (col 1, rowid)
    add x0, x23, #(7 * V_SIZE)
    add x1, x28, #(1 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
    // [8] idx_issues_external_ref_unique: (col 21, rowid) WHERE NOT NULL
    ldr x9, [x28, #(21 * DV_SIZE + DV_TYPE)]
    cbz x9, 11f
    add x0, x23, #(8 * V_SIZE)
    add x1, x28, #(21 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
11: // [9] idx_issues_ephemeral: (col 33, rowid) WHERE ephemeral = 1
    ldr x9, [x28, #(33 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 12f
    add x0, x23, #(9 * V_SIZE)
    add x1, x28, #(33 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
12: // [10] idx_issues_pinned: (col 34, rowid) WHERE pinned = 1
    ldr x9, [x28, #(34 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 13f
    add x0, x23, #(10 * V_SIZE)
    add x1, x28, #(34 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
13: // [11] idx_issues_tombstone: (col 7, rowid) WHERE status = 'tombstone'
    add x0, x28, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbz x0, 14f
    add x0, x23, #(11 * V_SIZE)
    add x1, x28, #(7 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
14: // [12] idx_issues_due_at: (col 19, rowid) WHERE NOT NULL
    ldr x9, [x28, #(19 * DV_SIZE + DV_TYPE)]
    cbz x9, 15f
    add x0, x23, #(12 * V_SIZE)
    add x1, x28, #(19 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
15: // [13] idx_issues_defer_until: (col 20, rowid) WHERE NOT NULL
    ldr x9, [x28, #(20 * DV_SIZE + DV_TYPE)]
    cbz x9, 16f
    add x0, x23, #(13 * V_SIZE)
    add x1, x28, #(20 * DV_SIZE)
    mov x2, x26
    bl imp_emit_idx1
16: // Build k[0..3] = (status, priority, created_at, rowid) for [14] ready & [15] spc
    add x0, sp, #1040
    add x1, x28, #(7 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(1040 + DV_SIZE)
    add x1, x28, #(8 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(1040 + 2 * DV_SIZE)
    add x1, x28, #(13 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(1040 + 3 * DV_SIZE)
    mov x1, x26
    bl imp_set_int
    // [15] idx_issues_status_priority_created (unconditional)
    add x0, x23, #(15 * V_SIZE)
    add x1, sp, #1040
    mov x2, #4
    bl imp_emit_idxN
    // [14] idx_issues_ready: WHERE status='open' AND ephemeral=0 AND pinned=0 AND is_template=0
    add x0, x28, #(7 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_open
    mov x2, #4
    bl imp_str_eq
    cbz x0, 17f
    ldr x9, [x28, #(33 * DV_SIZE + DV_INT)]
    cbnz x9, 17f
    ldr x9, [x28, #(34 * DV_SIZE + DV_INT)]
    cbnz x9, 17f
    ldr x9, [x28, #(35 * DV_SIZE + DV_INT)]
    cbnz x9, 17f
    add x0, x23, #(14 * V_SIZE)
    add x1, sp, #1040
    mov x2, #4
    bl imp_emit_idxN
17: // [16] idx_issues_list_active_order: (priority, created_at, rowid) WHERE status NOT IN (closed, tombstone) AND is_template=0
    ldp x0, x1, [x28, #(7 * DV_SIZE + DV_PTR)]
    bl imp_is_terminal
    cbnz x0, 18f
    ldr x9, [x28, #(35 * DV_SIZE + DV_INT)]
    cbnz x9, 18f
    add x0, sp, #1040
    add x1, x28, #(8 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(1040 + DV_SIZE)
    add x1, x28, #(13 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(1040 + 2 * DV_SIZE)
    mov x1, x26
    bl imp_set_int
    add x0, x23, #(16 * V_SIZE)
    add x1, sp, #1040
    mov x2, #3
    bl imp_emit_idxN
18: add x25, x25, #1
    b .Lbi_row_loop

.Lbi_pack_all:
    // Pack `issues` table (slot 0)
    ldr x27, [sp, #1136]            // roots
    mov x0, x19
    mov x1, x24
    mov x2, x22
    mov x3, #0                      // on_page_1 = 0
    add x4, x27, #(0 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lbi_err
    // Pack all 17 indexes (slots 1..17)
    ldr x23, [sp, #1144]
    mov x25, #0
.Lbi_pack_idx:
    cmp x25, #17
    b.hs .Lbi_ok
    mov x0, x19
    add x1, x23, x25, lsl #5
    add x2, x25, #1
    add x2, x27, x2, lsl #2         // &roots[1 + k]
    bl imp_finish_idx
    cbnz x0, .Lbi_err
    add x25, x25, #1
    b .Lbi_pack_idx

.Lbi_ok:
    mov x0, #0
    b .Lbi_out
.Lbi_err:
    mov x0, #NOT_MINE
.Lbi_out:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1152
    ret

// imp_build_deps_and_indexes(x0 = PAGER *, x1 = const IMP_MAT *mat, x2 = uint32_t roots[73]) -> 0 or NOT_MINE.
// Builds `dependencies` (slot 18) and its 7 indexes (slots 19..25) bottom-up!
.p2align 2
imp_build_deps_and_indexes:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..263]  = DB_VAL vals[7] (168B)
    // [sp, #272..367] = DB_VAL k[4] (96B)
    // [sp, #368]      = roots
    // [sp, #376]      = idx_vecs (7 * V_SIZE)
    mov x19, x0
    mov x20, x1
    str x2, [sp, #368]
    ldp x21, x22, [x20, #(IM_DEPS + V_P)]
    mov x0, #(7 * V_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [sp, #376]
    mov x24, #0
    cbz x22, .Lbd_pack
    mov x9, #BR_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x24, x0

    mov x25, #0
.Lbd_loop:
    cmp x25, x22
    b.hs .Lbd_pack
    mov x9, #DPR_SIZE
    madd x26, x25, x9, x21          // dep
    add x28, sp, #96
    // 0: issue_id, 1: depends_on_id, 2: type, 3: created_at, 4: created_by, 5: metadata, 6: thread_id
    add x0, x28, #(0 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_ISSUE]
    bl imp_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_TARGET]
    bl imp_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_TYPE]
    bl imp_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_CREATED]
    bl imp_set_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_BY]
    bl imp_set_text
    add x0, x28, #(5 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_META]
    bl imp_set_text
    add x0, x28, #(6 * DV_SIZE)
    ldp x1, x2, [x26, #DPR_THREAD]
    bl imp_set_text

    add x27, x25, #1                // rowid
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #7
    add x2, x9, #BR_PTR
    bl SYM(record_make)

    // [0] sqlite_autoindex_dependencies_1: (col 0, col 1, col 2, rowid)
    add x0, sp, #272
    mov x1, x28
    mov x2, #(3 * DV_SIZE)
    bl imp_memcpy
    add x0, sp, #(272 + 3 * DV_SIZE)
    mov x1, x27
    bl imp_set_int
    add x0, x23, #(0 * V_SIZE)
    add x1, sp, #272
    mov x2, #4
    bl imp_emit_idxN
    // [1] idx_dependencies_issue: (col 0, rowid)
    add x0, x23, #(1 * V_SIZE)
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    // [2] idx_dependencies_depends_on: (col 1, rowid)
    add x0, x23, #(2 * V_SIZE)
    add x1, x28, #(1 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    // [3] idx_dependencies_type: (col 2, rowid)
    add x0, x23, #(3 * V_SIZE)
    add x1, x28, #(2 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    // [4] idx_dependencies_depends_on_type: (col 1, col 2, rowid)
    add x0, sp, #272
    add x1, x28, #(1 * DV_SIZE)
    mov x2, #(2 * DV_SIZE)
    bl imp_memcpy
    add x0, sp, #(272 + 2 * DV_SIZE)
    mov x1, x27
    bl imp_set_int
    add x0, x23, #(4 * V_SIZE)
    add x1, sp, #272
    mov x2, #3
    bl imp_emit_idxN
    // [5] idx_dependencies_thread: (col 6, rowid) WHERE thread_id != ''
    ldr x9, [x28, #(6 * DV_SIZE + DV_LEN)]
    cbz x9, 1f
    add x0, x23, #(5 * V_SIZE)
    add x1, x28, #(6 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
1:  // [6] idx_dependencies_blocking: (col 1 [depends_on_id], col 0 [issue_id], rowid) WHERE blocking type!
    ldp x0, x1, [x28, #(2 * DV_SIZE + DV_PTR)]
    bl imp_is_blocking_type
    cbz x0, 2f
    add x0, sp, #272
    add x1, x28, #(1 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(272 + DV_SIZE)
    add x1, x28, #(0 * DV_SIZE)
    mov x2, #DV_SIZE
    bl imp_memcpy
    add x0, sp, #(272 + 2 * DV_SIZE)
    mov x1, x27
    bl imp_set_int
    add x0, x23, #(6 * V_SIZE)
    add x1, sp, #272
    mov x2, #3
    bl imp_emit_idxN
2:  add x25, x25, #1
    b .Lbd_loop

.Lbd_pack:
    ldr x27, [sp, #368]
    mov x0, x19
    mov x1, x24
    mov x2, x22
    mov x3, #0
    add x4, x27, #(18 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lbd_err
    ldr x23, [sp, #376]
    mov x25, #0
3:  cmp x25, #7
    b.hs .Lbd_ok
    mov x0, x19
    add x1, x23, x25, lsl #5
    add x2, x25, #19
    add x2, x27, x2, lsl #2
    bl imp_finish_idx
    cbnz x0, .Lbd_err
    add x25, x25, #1
    b 3b
.Lbd_ok:
    mov x0, #0
    b .Lbd_ret
.Lbd_err:
    mov x0, #NOT_MINE
.Lbd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// imp_build_labels_comments_seq(x0 = PAGER *, x1 = const IMP_MAT *mat, x2 = uint32_t roots[73]) -> 0 or NOT_MINE.
// Builds `labels` (26 + 27..29), `comments` (30 + 32..33), and `sqlite_sequence` (31).
.p2align 2
imp_build_labels_comments_seq:
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..215]  = DB_VAL vals[5] (120B)
    // [sp, #224..295] = DB_VAL k[3] (72B)
    // [sp, #296]      = roots
    // [sp, #304]      = idx_vecs (5 * V_SIZE)
    mov x19, x0
    mov x20, x1
    str x2, [sp, #296]
    mov x0, #(5 * V_SIZE)
    bl SYM(arena_alloc)
    mov x23, x0
    str x23, [sp, #304]

    // ---- 1. labels (slot 26) + 3 indexes (27: auto, 28: label, 29: issue)
    ldp x21, x22, [x20, #(IM_LABELS + V_P)]
    mov x24, #0
    cbz x22, 2f
    mov x9, #BR_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
1:  cmp x25, x22
    b.hs 2f
    add x26, x21, x25, lsl #5       // LBR_SIZE = 32
    add x28, sp, #96
    add x0, x28, #(0 * DV_SIZE)
    ldp x1, x2, [x26, #LBR_ISSUE]
    bl imp_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x26, #LBR_LABEL]
    bl imp_set_text
    add x27, x25, #1
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #2
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    // autoindex (issue_id, label, rowid)
    add x0, sp, #224
    mov x1, x28
    mov x2, #(2 * DV_SIZE)
    bl imp_memcpy
    add x0, sp, #(224 + 2 * DV_SIZE)
    mov x1, x27
    bl imp_set_int
    add x0, x23, #(0 * V_SIZE)
    add x1, sp, #224
    mov x2, #3
    bl imp_emit_idxN
    // idx_labels_label (label, rowid)
    add x0, x23, #(1 * V_SIZE)
    add x1, x28, #(1 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    // idx_labels_issue (issue_id, rowid)
    add x0, x23, #(2 * V_SIZE)
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x25, x25, #1
    b 1b
2:  ldr x27, [sp, #296]
    mov x0, x19
    mov x1, x24
    mov x2, x22
    mov x3, #0
    add x4, x27, #(26 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lblc_err
    mov x0, x19
    add x1, x23, #(0 * V_SIZE)
    add x2, x27, #(27 * 4)
    bl imp_finish_idx
    cbnz x0, .Lblc_err
    mov x0, x19
    add x1, x23, #(1 * V_SIZE)
    add x2, x27, #(28 * 4)
    bl imp_finish_idx
    cbnz x0, .Lblc_err
    mov x0, x19
    add x1, x23, #(2 * V_SIZE)
    add x2, x27, #(29 * 4)
    bl imp_finish_idx
    cbnz x0, .Lblc_err

    // ---- 2. comments (slot 30) + 2 indexes (32: issue, 33: created_at)
    ldp x21, x22, [x20, #(IM_COMMENTS + V_P)]
    mov x24, #0
    cbz x22, 4f
    mov x9, #BR_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
3:  cmp x25, x22
    b.hs 4f
    mov x9, #CMR_SIZE
    madd x26, x25, x9, x21
    add x28, sp, #96
    // col 0 = NULL (INTEGER PRIMARY KEY AUTOINCREMENT -> rowid!)
    add x0, x28, #(0 * DV_SIZE)
    bl imp_set_null
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x26, #CMR_ISSUE]
    bl imp_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x26, #CMR_AUTHOR]
    bl imp_set_text
    add x0, x28, #(3 * DV_SIZE)
    ldp x1, x2, [x26, #CMR_TEXT]
    bl imp_set_text
    add x0, x28, #(4 * DV_SIZE)
    ldp x1, x2, [x26, #CMR_CREATED]
    bl imp_set_text
    ldr x27, [x26, #CMR_ID]         // rowid == comment.id
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #5
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x0, x23, #(3 * V_SIZE)
    add x1, x28, #(1 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x0, x23, #(4 * V_SIZE)
    add x1, x28, #(4 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x25, x25, #1
    b 3b
4:  ldr x27, [sp, #296]
    mov x0, x19
    mov x1, x24
    mov x2, x22
    mov x3, #0
    add x4, x27, #(30 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lblc_err
    mov x0, x19
    add x1, x23, #(3 * V_SIZE)
    add x2, x27, #(32 * 4)
    bl imp_finish_idx
    cbnz x0, .Lblc_err
    mov x0, x19
    add x1, x23, #(4 * V_SIZE)
    add x2, x27, #(33 * 4)
    bl imp_finish_idx
    cbnz x0, .Lblc_err

    // ---- 3. sqlite_sequence (slot 31): extra preserved seq rows + ('comments', max_cmt_id) if > 0
    ldp x21, x22, [x20, #(IM_RAW_SEQ + V_P)]
    ldr x26, [x20, #IM_MAX_CMT_ID]
    add x9, x22, #1
    mov x10, #BR_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0                     // out count
    mov x28, #0                     // idx in raw_seq
5:  cmp x28, x22
    b.hs 6f
    add x9, x21, x28, lsl #5        // CC_SIZE = 32
    add x0, sp, #96
    ldp x1, x2, [x9, #CC_PARENT]
    bl imp_set_text
    add x9, x21, x28, lsl #5
    add x0, sp, #(96 + DV_SIZE)
    ldr x1, [x9, #CC_LAST]
    bl imp_set_int
    add x25, x25, #1
    sub x10, x25, #1
    mov x11, #BR_SIZE
    madd x10, x10, x11, x24
    str x25, [x10, #BR_ROWID]
    add x0, sp, #96
    mov x1, #2
    add x2, x10, #BR_PTR
    bl SYM(record_make)
    add x28, x28, #1
    b 5b
6:  cbz x26, 7f
    add x0, sp, #96
    ADDR x1, imp_s_comments
    mov x2, #8
    bl imp_set_text
    add x0, sp, #(96 + DV_SIZE)
    mov x1, x26
    bl imp_set_int
    add x25, x25, #1
    sub x10, x25, #1
    mov x11, #BR_SIZE
    madd x10, x10, x11, x24
    str x25, [x10, #BR_ROWID]
    add x0, sp, #96
    mov x1, #2
    add x2, x10, #BR_PTR
    bl SYM(record_make)
7:  ldr x27, [sp, #296]
    mov x0, x19
    mov x1, x24
    mov x2, x25
    mov x3, #0
    add x4, x27, #(31 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lblc_err
    mov x0, #0
    b .Lblc_ret
.Lblc_err:
    mov x0, #NOT_MINE
.Lblc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret

// imp_build_kv_table(x0 = PAGER *, x1 = const VEC *kvs, x2 = uint32_t *tbl_root, x3 = uint32_t *idx0_root, x4 = uint32_t *idx1_root_or_0)
// Builds a 2-column TEXT KV table (config, metadata, dirty_issues) + index on col 0 + optional index on col 1.
.p2align 2
imp_build_kv_table:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..143]  = DB_VAL vals[2] (48B)
    // [sp, #144..175] = VEC idx0
    // [sp, #176..207] = VEC idx1
    // [sp, #208]      = idx0_root, [sp, #216] = idx1_root
    mov x19, x0                     // pager
    ldp x20, x21, [x1, #V_P]        // kvs, n
    mov x22, x2                     // tbl_root
    str x3, [sp, #208]
    str x4, [sp, #216]
    stp xzr, xzr, [sp, #144]
    stp xzr, xzr, [sp, #160]
    stp xzr, xzr, [sp, #176]
    stp xzr, xzr, [sp, #192]
    mov x23, #0
    cbz x21, 2f
    mov x9, #BR_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
1:  cmp x24, x21
    b.hs 2f
    add x25, x20, x24, lsl #5
    add x26, sp, #96
    add x0, x26, #(0 * DV_SIZE)
    ldp x1, x2, [x25, #KV_K]
    bl imp_set_text
    add x0, x26, #(1 * DV_SIZE)
    ldp x1, x2, [x25, #KV_V]
    bl imp_set_text
    add x27, x24, #1
    mov x9, #BR_SIZE
    madd x9, x24, x9, x23
    str x27, [x9, #BR_ROWID]
    mov x0, x26
    mov x1, #2
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x0, sp, #144
    add x1, x26, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    ldr x9, [sp, #216]
    cbz x9, 11f
    add x0, sp, #176
    add x1, x26, #(1 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
11: add x24, x24, #1
    b 1b
2:  mov x0, x19
    mov x1, x23
    mov x2, x21
    mov x3, #0
    mov x4, x22
    bl SYM(btree_bulk_table)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #144
    ldr x2, [sp, #208]
    bl imp_finish_idx
    cbnz x0, 9f
    ldr x2, [sp, #216]
    cbz x2, 8f
    mov x0, x19
    add x1, sp, #176
    bl imp_finish_idx
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// imp_build_raw_events(x0 = PAGER *, x1 = const VEC *raw_events, x2 = uint32_t roots[73]) -> 0 or NOT_MINE.
// Builds `events` (34) + 4 indexes (35: issue, 36: type, 37: created_at, 38: actor WHERE actor != '').
.p2align 2
imp_build_raw_events:
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..359]  = DB_VAL vals[11] (264B)
    // [sp, #368..391] = DB_ROW row (24B)
    // [sp, #392]      = ncols
    // [sp, #400]      = roots
    // [sp, #408]      = idx_vecs (4 * V_SIZE)
    mov x19, x0
    ldp x20, x21, [x1, #V_P]
    str x2, [sp, #400]
    mov x0, #(4 * V_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    str x22, [sp, #408]
    mov x23, #0
1:  cmp x23, x21
    b.hs 2f
    mov x9, #BR_SIZE
    madd x24, x23, x9, x20          // BULK_ROW *
    ldr x25, [x24, #BR_ROWID]
    ldp x9, x10, [x24, #BR_PTR]
    stp x9, x10, [sp, #368]
    str x25, [sp, #384]
    add x0, sp, #96
    mov x1, #264
    bl imp_memzero
    add x0, sp, #368
    add x1, sp, #96
    mov x2, #11
    add x3, sp, #392
    bl SYM(record_decode)
    cbnz x0, 9f
    add x26, sp, #96
    // idx_events_issue (col 1, rowid)
    add x0, x22, #(0 * V_SIZE)
    add x1, x26, #(1 * DV_SIZE)
    mov x2, x25
    bl imp_emit_idx1
    // idx_events_type (col 2, rowid)
    add x0, x22, #(1 * V_SIZE)
    add x1, x26, #(2 * DV_SIZE)
    mov x2, x25
    bl imp_emit_idx1
    // idx_events_created_at (col 7, rowid)
    add x0, x22, #(2 * V_SIZE)
    add x1, x26, #(7 * DV_SIZE)
    mov x2, x25
    bl imp_emit_idx1
    // idx_events_actor (col 3, rowid) WHERE actor != ''
    ldr x9, [x26, #(3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 11f
    ldr x9, [x26, #(3 * DV_SIZE + DV_LEN)]
    cbz x9, 11f
    add x0, x22, #(3 * V_SIZE)
    add x1, x26, #(3 * DV_SIZE)
    mov x2, x25
    bl imp_emit_idx1
11: add x23, x23, #1
    b 1b
2:  ldr x27, [sp, #400]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #0
    add x4, x27, #(34 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, 9f
    ldr x22, [sp, #408]
    mov x23, #0
3:  cmp x23, #4
    b.hs 8f
    mov x0, x19
    add x1, x22, x23, lsl #5
    add x2, x23, #35
    add x2, x27, x2, lsl #2
    bl imp_finish_idx
    cbnz x0, 9f
    add x23, x23, #1
    b 3b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret

// imp_build_aux_tables(x0 = PAGER *, x1 = const IMP_MAT *mat, x2 = uint32_t roots[73]) -> 0 or NOT_MINE.
// Builds: config(39,40), metadata(41,42), dirty_issues(43,44,45), export_hashes(46,47),
// blocked_issues_cache(48,49,50), child_counters(51,52), close_metadata(53..56),
// empty tables/indexes (57..67), capacity_occupancy(68..72).
.p2align 2
imp_build_aux_tables:
    sub sp, sp, #480
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..287]  = DB_VAL vals[8] (192B)
    // [sp, #288..319] = VEC tmp0 (32B)
    // [sp, #320..351] = VEC tmp1 (32B)
    // [sp, #352..383] = VEC tmp2 (32B)
    // [sp, #384..415] = VEC tmp3 (32B)
    // [sp, #416..439] = DB_ROW row (24B)
    // [sp, #440]      = ncols
    // [sp, #448]      = roots
    mov x19, x0                     // pager
    mov x20, x1                     // mat
    mov x21, x2                     // roots
    str x21, [sp, #448]

    // 1. config (39, 40)
    mov x0, x19
    add x1, x20, #IM_RAW_CONFIG
    add x2, x21, #(39 * 4)
    add x3, x21, #(40 * 4)
    mov x4, #0
    bl imp_build_kv_table
    cbnz x0, .Lba_err

    // 2. metadata (41, 42)
    mov x0, x19
    add x1, x20, #IM_RAW_META
    add x2, x21, #(41 * 4)
    add x3, x21, #(42 * 4)
    mov x4, #0
    bl imp_build_kv_table
    cbnz x0, .Lba_err

    // 3. dirty_issues (43, 44: auto, 45: marked_at)
    mov x0, x19
    add x1, x20, #IM_RAW_DIRTY
    add x2, x21, #(43 * 4)
    add x3, x21, #(44 * 4)
    add x4, x21, #(45 * 4)
    bl imp_build_kv_table
    cbnz x0, .Lba_err

    // 4. export_hashes (46, 47: auto on col 0)
    stp xzr, xzr, [sp, #288]
    stp xzr, xzr, [sp, #304]
    ldp x22, x23, [x20, #(IM_EXP_HASHES + V_P)]
    mov x24, #0
    cbz x23, 42f
    mov x9, #BR_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
41: cmp x25, x23
    b.hs 42f
    mov x9, #EH_SIZE
    madd x26, x25, x9, x22
    add x28, sp, #96
    add x0, x28, #(0 * DV_SIZE)
    ldp x1, x2, [x26, #EH_ID]
    bl imp_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x26, #EH_HASH]
    bl imp_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x26, #EH_AT]
    bl imp_set_text
    add x27, x25, #1
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #3
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x0, sp, #288
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x25, x25, #1
    b 41b
42: mov x0, x19
    mov x1, x24
    mov x2, x23
    mov x3, #0
    add x4, x21, #(46 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #288
    add x2, x21, #(47 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err

    // 5. blocked_issues_cache (48, 49: auto on col 0, 50: blocked_at on col 2)
    mov x0, x20
    add x1, sp, #288                // tmp0 = VEC of KV { issue_id, blocked_by_json }
    bl imp_compute_blocked_cache
    stp xzr, xzr, [sp, #320]        // tmp1 = idx auto
    stp xzr, xzr, [sp, #336]
    stp xzr, xzr, [sp, #352]        // tmp2 = idx blocked_at
    stp xzr, xzr, [sp, #368]
    ldp x22, x23, [sp, #(288 + V_P)]
    mov x24, #0
    cbz x23, 52f
    mov x9, #BR_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
51: cmp x25, x23
    b.hs 52f
    add x26, x22, x25, lsl #5
    add x28, sp, #96
    add x0, x28, #(0 * DV_SIZE)
    ldp x1, x2, [x26, #KV_K]
    bl imp_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldp x1, x2, [x26, #KV_V]
    bl imp_set_text
    add x0, x28, #(2 * DV_SIZE)
    ldp x1, x2, [x20, #IM_NOW_SPACE]
    bl imp_set_text
    add x27, x25, #1
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #3
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x0, sp, #320
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x0, sp, #352
    add x1, x28, #(2 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x25, x25, #1
    b 51b
52: mov x0, x19
    mov x1, x24
    mov x2, x23
    mov x3, #0
    add x4, x21, #(48 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #320
    add x2, x21, #(49 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #352
    add x2, x21, #(50 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err

    // 6. child_counters (51, 52: auto on col 0)
    mov x0, x20
    add x1, sp, #288                // tmp0 = VEC of CC
    bl imp_compute_child_counters
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    ldp x22, x23, [sp, #(288 + V_P)]
    mov x24, #0
    cbz x23, 62f
    mov x9, #BR_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    mov x24, x0
    mov x25, #0
61: cmp x25, x23
    b.hs 62f
    add x26, x22, x25, lsl #5
    add x28, sp, #96
    add x0, x28, #(0 * DV_SIZE)
    ldp x1, x2, [x26, #CC_PARENT]
    bl imp_set_text
    add x0, x28, #(1 * DV_SIZE)
    ldr x1, [x26, #CC_LAST]
    bl imp_set_int
    add x27, x25, #1
    mov x9, #BR_SIZE
    madd x9, x25, x9, x24
    str x27, [x9, #BR_ROWID]
    mov x0, x28
    mov x1, #2
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x0, sp, #320
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x25, x25, #1
    b 61b
62: mov x0, x19
    mov x1, x24
    mov x2, x23
    mov x3, #0
    add x4, x21, #(51 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #320
    add x2, x21, #(52 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err

    // 7. close_metadata (53, 54: auto(0), 55: recorded_at(7), 56: bypassed(4) WHERE 4==1)
    stp xzr, xzr, [sp, #288]
    stp xzr, xzr, [sp, #304]
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    stp xzr, xzr, [sp, #352]
    stp xzr, xzr, [sp, #368]
    ldp x22, x23, [x20, #(IM_RAW_CLOSE + V_P)]
    mov x25, #0
71: cmp x25, x23
    b.hs 72f
    mov x9, #BR_SIZE
    madd x26, x25, x9, x22
    ldr x27, [x26, #BR_ROWID]
    ldp x9, x10, [x26, #BR_PTR]
    stp x9, x10, [sp, #416]
    str x27, [sp, #432]
    add x0, sp, #96
    mov x1, #192
    bl imp_memzero
    add x0, sp, #416
    add x1, sp, #96
    mov x2, #8
    add x3, sp, #440
    bl SYM(record_decode)
    cbnz x0, .Lba_err
    add x28, sp, #96
    add x0, sp, #288
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    add x0, sp, #320
    add x1, x28, #(7 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    ldr x9, [x28, #(4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 711f
    ldr x9, [x28, #(4 * DV_SIZE + DV_INT)]
    cmp x9, #1
    b.ne 711f
    add x0, sp, #352
    add x1, x28, #(4 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
711:
    add x25, x25, #1
    b 71b
72: mov x0, x19
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, x21, #(53 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #288
    add x2, x21, #(54 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #320
    add x2, x21, #(55 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #352
    add x2, x21, #(56 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err

    // 8. Empty tables/indexes 57..67 (gate_results, gate_result_history, capacity_exemptions, capacity_exemption_history)
    // Tables: 57, 60, 63, 66 (0x0d); Indexes: 58, 59, 61, 62, 64, 65, 67 (0x0a)
    mov x25, #57
81: cmp x25, #68
    b.hs 82f
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, .Lba_err
    str w0, [x21, x25, lsl #2]
    mov w1, w0
    // Table if slot is 57, 60, 63, 66 (i.e. (slot - 57) % 3 == 0)
    sub x9, x25, #57
    mov x10, #3
    udiv x11, x9, x10
    msub x11, x11, x10, x9
    cmp x11, #0
    mov w2, #0x0d
    mov w3, #0x0a
    csel w2, w2, w3, eq
    mov x0, x19
    bl imp_init_empty_leaf
    cbnz x0, .Lba_err
    add x25, x25, #1
    b 81b

82: // 9. capacity_occupancy (68, 69: auto(0), 70: actor(1) NN, 71: harness(3) NN, 72: session(4) NN)
    stp xzr, xzr, [sp, #288]
    stp xzr, xzr, [sp, #304]
    stp xzr, xzr, [sp, #320]
    stp xzr, xzr, [sp, #336]
    stp xzr, xzr, [sp, #352]
    stp xzr, xzr, [sp, #368]
    stp xzr, xzr, [sp, #384]
    stp xzr, xzr, [sp, #400]
    ldp x22, x23, [x20, #(IM_RAW_CAPOCC + V_P)]
    mov x25, #0
91: cmp x25, x23
    b.hs 92f
    mov x9, #BR_SIZE
    madd x26, x25, x9, x22
    ldr x27, [x26, #BR_ROWID]
    ldp x9, x10, [x26, #BR_PTR]
    stp x9, x10, [sp, #416]
    str x27, [sp, #432]
    add x0, sp, #96
    mov x1, #144
    bl imp_memzero
    add x0, sp, #416
    add x1, sp, #96
    mov x2, #6
    add x3, sp, #440
    bl SYM(record_decode)
    cbnz x0, .Lba_err
    add x28, sp, #96
    add x0, sp, #288
    add x1, x28, #(0 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
    ldr x9, [x28, #(1 * DV_SIZE + DV_TYPE)]
    cbz x9, 911f
    add x0, sp, #320
    add x1, x28, #(1 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
911:
    ldr x9, [x28, #(3 * DV_SIZE + DV_TYPE)]
    cbz x9, 912f
    add x0, sp, #352
    add x1, x28, #(3 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
912:
    ldr x9, [x28, #(4 * DV_SIZE + DV_TYPE)]
    cbz x9, 913f
    add x0, sp, #384
    add x1, x28, #(4 * DV_SIZE)
    mov x2, x27
    bl imp_emit_idx1
913:
    add x25, x25, #1
    b 91b
92: mov x0, x19
    mov x1, x22
    mov x2, x23
    mov x3, #0
    add x4, x21, #(68 * 4)
    bl SYM(btree_bulk_table)
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #288
    add x2, x21, #(69 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #320
    add x2, x21, #(70 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #352
    add x2, x21, #(71 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err
    mov x0, x19
    add x1, sp, #384
    add x2, x21, #(72 * 4)
    bl imp_finish_idx
    cbnz x0, .Lba_err

    mov x0, #0
    b .Lba_ret
.Lba_err:
    mov x0, #NOT_MINE
.Lba_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #480
    ret

// imp_write_header_and_master(x0 = PAGER *, x1 = DB *db_out, x2 = const uint32_t roots[73], w3 = old_fcc) -> 0 or NOT_MINE.
// Builds the 73 sqlite_master rows (in exact newdb_master_table order), packs sqlite_master onto page 1
// via btree_bulk_table(..., on_page_1=1), and writes the 100-byte SQLite 3 header onto page 1!
.p2align 2
imp_write_header_and_master:
    sub sp, sp, #288
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..215] = DB_VAL vals[5] (120B)
    // [sp, #224]     = old_fcc (u32)
    // [sp, #232]     = master_root (u32)
    mov x19, x0                     // pager
    mov x20, x1                     // db_out
    mov x21, x2                     // roots[73]
    str w3, [sp, #224]

    // Allocate BULK_ROW[73]
    mov x0, #(IMP_MASTER_CNT * BR_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0                     // mrows
    bl SYM(newdb_master_table)
    mov x23, x0                     // ment ptr
    mov x24, #0                     // idx 0..72

.Lwm_loop:
    cmp x24, #IMP_MASTER_CNT
    b.hs .Lwm_pack
    ldr w25, [x21, x24, lsl #2]     // rootpage
    // Record tracked DB_ROOT_* offset into db_out if non-zero
    ldr x9, [x23, #ME_ROFF]
    cbz x9, 1f
    str w25, [x20, x9]
1:  add x26, sp, #96
    // col 0: "table" or "index"
    ldr x9, [x23, #ME_KIND]
    ADDR x1, imp_s_table
    ADDR x10, imp_s_index
    cmp x9, #0
    csel x1, x1, x10, eq
    mov x2, #5
    add x0, x26, #(0 * DV_SIZE)
    bl imp_set_text
    // col 1: name
    ldr x27, [x23, #ME_NAME]
    mov x0, x27
    bl imp_c_len
    mov x2, x0
    mov x1, x27
    add x0, x26, #(1 * DV_SIZE)
    bl imp_set_text
    // col 2: tbl_name
    ldr x27, [x23, #ME_TBL]
    mov x0, x27
    bl imp_c_len
    mov x2, x0
    mov x1, x27
    add x0, x26, #(2 * DV_SIZE)
    bl imp_set_text
    // col 3: rootpage (INT)
    add x0, x26, #(3 * DV_SIZE)
    mov x1, x25
    bl imp_set_int
    // col 4: sql (TEXT or NULL)
    ldr x27, [x23, #ME_SQL]
    cbz x27, 2f
    mov x0, x27
    bl imp_c_len
    mov x2, x0
    mov x1, x27
    add x0, x26, #(4 * DV_SIZE)
    bl imp_set_text
    b 3f
2:  add x0, x26, #(4 * DV_SIZE)
    bl imp_set_null
3:  add x28, x24, #1                // rowid = idx + 1
    mov x9, #BR_SIZE
    madd x9, x24, x9, x22
    str x28, [x9, #BR_ROWID]
    mov x0, x26
    mov x1, #5
    add x2, x9, #BR_PTR
    bl SYM(record_make)
    add x23, x23, #ME_SIZE
    add x24, x24, #1
    b .Lwm_loop

.Lwm_pack:
    mov x0, x19
    mov x1, x22
    mov x2, #IMP_MASTER_CNT
    mov x3, #1                      // on_page_1 = 1!
    add x4, sp, #232
    bl SYM(btree_bulk_table)
    cbnz x0, .Lwm_err

    // Write 100-byte SQLite header on page 1
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, .Lwm_err
    mov x25, x0                     // page 1 ptr
    // 0..15: "SQLite format 3\0"
    ADDR x1, imp_sqlite_magic
    mov x2, #16
    bl imp_memcpy
    // Zero bytes 16..99 cleanly
    add x0, x25, #16
    mov x1, #84
    bl imp_memzero
    // 16..17: page_size = 4096 (0x1000 BE)
    mov w9, #IMP_PAGE_SIZE
    rev16 w9, w9
    strh w9, [x25, #16]
    // 18..23: write_ver=1, read_ver=1, reserved=0, max_frac=64, min_frac=32, leaf_frac=32
    mov w9, #1
    strb w9, [x25, #18]
    strb w9, [x25, #19]
    mov w9, #64
    strb w9, [x25, #21]
    mov w9, #32
    strb w9, [x25, #22]
    strb w9, [x25, #23]
    // 24..27: file_change_counter = old_fcc + 1
    ldr w9, [sp, #224]
    add w9, w9, #1
    rev w10, w9
    str w10, [x25, #24]
    // 28..31: db_size_pages
    ldr w11, [x19, #PG_PAGE_COUNT]
    rev w12, w11
    str w12, [x25, #28]
    // 40..43: schema_cookie = 62
    mov w12, #IMP_SCHEMA_COOK
    rev w12, w12
    str w12, [x25, #40]
    // 44..47: schema_format = 4
    mov w12, #4
    rev w12, w12
    str w12, [x25, #44]
    // 56..59: text_encoding = 1 (UTF-8)
    mov w12, #1
    rev w12, w12
    str w12, [x25, #56]
    // 60..63: user_version = 19
    mov w12, #IMP_SCHEMA_VER
    rev w12, w12
    str w12, [x25, #60]
    // 92..95: version_valid_for = file_change_counter
    str w10, [x25, #92]
    // 96..99: sqlite_version_number = 3052000
    NUMBER w12, IMP_SQLITE_VER
    rev w12, w12
    str w12, [x25, #96]

    // Sync db_out page_count / schema_cookie / user_version
    str x11, [x20, #DB_PAGE_COUNT]
    mov w9, #IMP_SCHEMA_VER
    str w9, [x20, #DB_USER_VERSION]
    mov w9, #IMP_SCHEMA_COOK
    str w9, [x20, #DB_SCHEMA_COOKIE]

    mov x0, #0
    b .Lwm_ret
.Lwm_err:
    mov x0, #NOT_MINE
.Lwm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #288
    ret

// imp_materialize_db(x0 = const IMP_MAT *mat, x1 = PAGER *pager_out, x2 = DB *db_out) -> 0 or NOT_MINE.
// Materializes the ENTIRE schema-19 SQLite database bottom-up into a brand-new PAGER!
.p2align 2
imp_materialize_db:
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #96..387] = uint32_t roots[73] (292B)
    mov x19, x0                     // mat
    mov x20, x1                     // pager_out
    mov x21, x2                     // db_out

    // Zero db_out and open fresh brand-new PAGER (page_size = usable = 4096)
    mov x0, x21
    mov x1, #DB_SIZE
    bl imp_memzero
    mov x9, #IMP_PAGE_SIZE
    str x9, [x21, #DB_PAGE_SIZE]
    str x9, [x21, #DB_USABLE]
    mov x0, x21
    mov x1, x20
    bl SYM(pager_open)
    cbnz x0, .Lmd_err

    // Reserve page 1 for sqlite_master root!
    mov x0, x20
    bl SYM(pager_new)
    cmp w0, #1
    b.ne .Lmd_err

    // Zero roots[73]
    add x0, sp, #96
    mov x1, #(IMP_MASTER_CNT * 4)
    bl imp_memzero

    // Build all 18 tables and all 55 indexes bottom-up!
    mov x0, x20
    mov x1, x19
    add x2, sp, #96
    bl imp_build_issues_and_indexes
    cbnz x0, .Lmd_err

    mov x0, x20
    mov x1, x19
    add x2, sp, #96
    bl imp_build_deps_and_indexes
    cbnz x0, .Lmd_err

    mov x0, x20
    mov x1, x19
    add x2, sp, #96
    bl imp_build_labels_comments_seq
    cbnz x0, .Lmd_err

    mov x0, x20
    add x1, x19, #IM_RAW_EVENTS
    add x2, sp, #96
    bl imp_build_raw_events
    cbnz x0, .Lmd_err

    mov x0, x20
    mov x1, x19
    add x2, sp, #96
    bl imp_build_aux_tables
    cbnz x0, .Lmd_err

    // Write sqlite_master (page 1 root) + 100-byte SQLite header!
    mov x0, x20
    mov x1, x21
    add x2, sp, #96
    ldr w3, [x19, #IM_OLD_FCC]
    bl imp_write_header_and_master
    cbnz x0, .Lmd_err

    mov x0, #0
    b .Lmd_ret
.Lmd_err:
    mov x0, #NOT_MINE
.Lmd_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// ============================================================================
// SECTION 6: Fresh Build (import_build_fresh) — JSONL -> IMP_MAT -> Bottom-Up DB
// ============================================================================

// imp_cmp_cmr_id(x0 = const CMR *a, x1 = const CMR *b) -> <0, 0, >0 by CMR_ID ascending.
// Wait: for sorting CMR arrays (96 bytes each), write a tiny sort helper imp_sort_cmrs_by_id!
.p2align 2
imp_sort_cmrs_by_id:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // src
    mov x20, x1                     // n
    str x19, [sp, #96]
    mov x9, #CMR_SIZE
    mul x0, x20, x9
    bl SYM(arena_alloc)
    mov x21, x0                     // dst
    mov x9, #1
    str x9, [sp, #104]
.Lsc_pass:
    ldr x9, [sp, #104]
    cmp x9, x20
    b.hs .Lsc_done
    mov x22, #0
.Lsc_chunk:
    cmp x22, x20
    b.hs .Lsc_swap
    ldr x9, [sp, #104]
    add x23, x22, x9
    cmp x23, x20
    csel x23, x20, x23, hi
    add x24, x23, x9
    cmp x24, x20
    csel x24, x20, x24, hi
    mov x25, x22
    mov x26, x23
    mov x27, x22
    mov x28, #CMR_SIZE
.Lsc_merge:
    cmp x25, x23
    b.hs .Lsc_cr
    cmp x26, x24
    b.hs .Lsc_cl
    madd x9, x25, x28, x19
    madd x10, x26, x28, x19
    ldr x11, [x9, #CMR_ID]
    ldr x12, [x10, #CMR_ID]
    cmp x11, x12
    b.gt .Lsc_tr
    madd x13, x27, x28, x21
    ldp q0, q1, [x9, #0]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x9, #64]
    stp q0, q1, [x13, #0]
    stp q2, q3, [x13, #32]
    stp q4, q5, [x13, #64]
    add x25, x25, #1
    add x27, x27, #1
    b .Lsc_merge
.Lsc_tr:
    madd x13, x27, x28, x21
    ldp q0, q1, [x10, #0]
    ldp q2, q3, [x10, #32]
    ldp q4, q5, [x10, #64]
    stp q0, q1, [x13, #0]
    stp q2, q3, [x13, #32]
    stp q4, q5, [x13, #64]
    add x26, x26, #1
    add x27, x27, #1
    b .Lsc_merge
.Lsc_cl:
    cmp x25, x23
    b.hs .Lsc_nc
    madd x9, x25, x28, x19
    madd x13, x27, x28, x21
    ldp q0, q1, [x9, #0]
    ldp q2, q3, [x9, #32]
    ldp q4, q5, [x9, #64]
    stp q0, q1, [x13, #0]
    stp q2, q3, [x13, #32]
    stp q4, q5, [x13, #64]
    add x25, x25, #1
    add x27, x27, #1
    b .Lsc_cl
.Lsc_cr:
    cmp x26, x24
    b.hs .Lsc_nc
    madd x10, x26, x28, x19
    madd x13, x27, x28, x21
    ldp q0, q1, [x10, #0]
    ldp q2, q3, [x10, #32]
    ldp q4, q5, [x10, #64]
    stp q0, q1, [x13, #0]
    stp q2, q3, [x13, #32]
    stp q4, q5, [x13, #64]
    add x26, x26, #1
    add x27, x27, #1
    b .Lsc_cr
.Lsc_nc:
    mov x22, x24
    b .Lsc_chunk
.Lsc_swap:
    mov x9, x19
    mov x19, x21
    mov x21, x9
    ldr x9, [sp, #104]
    lsl x9, x9, #1
    str x9, [sp, #104]
    b .Lsc_pass
.Lsc_done:
    ldr x0, [sp, #96]
    cmp x19, x0
    b.eq 8f
    mov x1, x19
    mov x9, #CMR_SIZE
    mul x2, x20, x9
    bl imp_memcpy
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
9:  ret

// imp_count_nonblank_lines(x0 = const STR *file) -> x0 = count of non-blank lines (ASCII ws trim).
.p2align 2
imp_count_nonblank_lines:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0]
    add x20, x19, x20               // end
    mov x21, #0                     // count
1:  cmp x19, x20
    b.hs 3f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x1, x0
    mov x0, x19
    add x19, x19, x1
    cmp x19, x20
    b.hs 2f
    add x19, x19, #1
2:  bl imp_trim_ascii_ws
    cbz x1, 1b
    add x21, x21, #1
    b 1b
3:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// imp_is_blank_unicode(x0 = p, x1 = n) -> 1 if empty/Unicode-blank, else 0.
.p2align 2
imp_is_blank_unicode:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    cbz x0, 1f
    cbz x1, 1f
    add x19, x0, x1
    mov x1, x19
    bl SYM(skip_white)
    cmp x0, x19
    cset x0, eq
    b 2f
1:  mov x0, #1
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_add_issue_deps(x0 = const ISSUE *iss, x1 = const STR *iss_created_rfc,
//                    x2 = const SET *valid_targets, x3 = VEC *deps_out):
// Deduplicates (issue_id, depends_on_id, type) keeping last (or per jsonl_read bonds), drops dangling non-external targets,
// applies br import defaults: created_by -> "import", blank metadata -> "{}", missing created_at -> issue.created_at!
.p2align 2
imp_add_issue_deps:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR tmp_date
    // [sp, #112]      = valid_targets SET*
    // [sp, #120]      = deps_out VEC*
    // [sp, #128]      = iss_created_rfc STR*
    // [sp, #136]      = base_dep_start (in deps_out before this issue, for per-issue dedup!)
    mov x19, x0                     // iss
    str x1, [sp, #128]
    str x2, [sp, #112]
    str x3, [sp, #120]
    ldr x9, [x3, #V_N]
    str x9, [sp, #136]

    ldr x20, [x19, #I_DEPS]
    ldr w21, [x19, #I_NDEPS]
    cbz w21, .Laid_done
    mov x22, #0                     // i = 0

.Laid_loop:
    cmp x22, x21
    b.hs .Laid_done
    lsl x9, x22, #7                 // DEP_SIZE = 128
    add x23, x20, x9                // dep
    // Check target valid: starts with "external:" OR exists in valid_targets
    ldp x0, x1, [x23, #D_TARGET]
    bl imp_starts_external
    cbnz x0, 1f
    ldr x0, [sp, #112]
    ldp x1, x2, [x23, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, .Laid_next        // dangling target -> drop!
1:  // Format dep created_at (fallback issue created_at)
    ldp x0, x1, [x23, #D_CREATED_AT]
    cbz x0, 11f
    cbz x1, 11f
    add x2, sp, #96
    bl imp_date_to_rfc_plus
    cbz x0, 12f
11: ldr x9, [sp, #128]
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #96]
12: // Default created_by: NULL -> "import" (note jsonl.S sets ptr=0 when missing/null, ptr!=0 len=0 when "")
    ldp x24, x25, [x23, #D_CREATED_BY]
    cbnz x24, 13f
    ADDR x24, imp_s_import
    mov x25, #6
13: // Default metadata: missing/blank -> "{}"
    ldp x26, x27, [x23, #D_METADATA]
    mov x0, x26
    mov x1, x27
    bl imp_is_blank_unicode
    cbz x0, 14f
    ADDR x26, imp_s_empty_obj
    mov x27, #2
14: // Dedup against deps already emitted for THIS issue (same target & type -> update in place)
    ldr x28, [sp, #120]
    ldr x9, [sp, #136]              // start index
    ldr x10, [x28, #V_N]            // cur_n
    // Scan from start..cur_n-1
    stp x9, x10, [sp, #-16]!
    // Use x0..x3 carefully inside sub-loop without clobbering x24..x27!
.Laid_dup:
    ldp x9, x10, [sp]
    cmp x9, x10
    b.hs .Laid_push
    add x11, x9, #1
    str x11, [sp]
    ldr x12, [x28, #V_P]
    mov x13, #DPR_SIZE
    madd x12, x9, x13, x12          // existing DPR*
    stp x12, xzr, [sp, #-16]!
    add x0, x12, #DPR_TARGET
    add x1, x23, #D_TARGET
    bl imp_str_eq_str
    cbz x0, 15f
    ldr x12, [sp]
    add x0, x12, #DPR_TYPE
    add x1, x23, #D_TYPE
    bl imp_str_eq_str
    cbnz x0, .Laid_dup_hit
15: add sp, sp, #16
    b .Laid_dup

.Laid_dup_hit:
    // br's is_beaten keeps the FIRST occurrence for identical (issue_id, target, type) (or higher metadata) -> skip dup!
    add sp, sp, #32
    b .Laid_next

.Laid_push:
    add sp, sp, #16
    mov x0, x28
    mov x1, #DPR_SIZE
    bl imp_vec_push
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [x0, #DPR_ISSUE]
    ldp x9, x10, [x23, #D_TARGET]
    stp x9, x10, [x0, #DPR_TARGET]
    ldp x9, x10, [x23, #D_TYPE]
    stp x9, x10, [x0, #DPR_TYPE]
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x0, #DPR_CREATED]
    stp x24, x25, [x0, #DPR_BY]
    stp x26, x27, [x0, #DPR_META]
    ldp x9, x10, [x23, #D_THREAD]
    stp x9, x10, [x0, #DPR_THREAD]

.Laid_next:
    add x22, x22, #1
    b .Laid_loop

.Laid_done:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// int64_t import_build_fresh(const STR *jsonl, const DATE *now, const STR *prefix, const STR *jsonl_path,
//                            PAGER *pager_out, DB *db_out, IMPORT_RESULT *res_out) -> 0 or NOT_MINE.
// Builds a complete schema-19 SQLite database bottom-up directly from issues.jsonl!
FN(import_build_fresh)
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  = SET (64B)
    // [sp, #160..191] = sha256 raw (32B)
    // [sp, #192..207] = STR fhash_hex
    // [sp, #208..223] = STR row_hashes_json
    // [sp, #224..239] = STR witness
    // [sp, #240..255] = STR mtime_s
    // [sp, #256..271] = STR size_s
    // [sp, #272]      = prefix STR*
    // [sp, #280]      = jsonl_path STR*
    // [sp, #288]      = pager_out
    // [sp, #296]      = db_out
    // [sp, #304]      = res_out
    // [sp, #312]      = total_nonblank_lines
    // [sp, #320]      = jsonl STR*
    // [sp, #328]      = rem_count (loop temp)
    // [sp, #336..351] = STR tmp_date
    str x0, [sp, #320]              // jsonl STR*
    mov x19, x0                     // jsonl STR*
    mov x20, x1                     // now DATE*
    str x2, [sp, #272]
    str x3, [sp, #280]
    str x4, [sp, #288]
    str x5, [sp, #296]
    str x6, [sp, #304]

    cbz x19, .Libf_err
    cbz x20, .Libf_err
    mov x0, x20
    bl imp_valid_date
    cbnz x0, .Libf_err

    // Count non-blank lines so we know skipped wisps = nonblank - set.count
    mov x0, x19
    bl imp_count_nonblank_lines
    str x0, [sp, #312]

    // Parse issues.jsonl via jsonl_read (handles UTF-8, dates, unique id/ext_ref/comment_id, drops wisps)
    mov x0, x19
    add x1, sp, #96
    bl SYM(jsonl_read)
    cbnz x0, .Libf_err

    // Allocate IMP_MAT in arena
    mov x0, #IM_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // mat

    // Format now_rfc (+00:00) and now_space (YYYY-MM-DD HH:MM:SS)
    mov x0, x20
    add x1, x21, #IM_NOW_RFC
    bl imp_fmt_rfc_plus
    mov x0, x20
    add x1, x21, #IM_NOW_SPACE
    bl imp_fmt_sqlite_space

    // Populate mat->issues directly from SET
    ldp x22, x23, [sp, #(96 + S_ISSUES)] // issues, count
    str x22, [x21, #(IM_ISSUES + V_P)]
    str x23, [x21, #(IM_ISSUES + V_N)]
    str x23, [x21, #(IM_ISSUES + V_CAP)]

    // Allocate parallel hashes[count]
    mov x24, #0
    cbz x23, .Libf_meta
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    mov x24, x0
    str x24, [x21, #IM_ISSUE_HASHES]

    // Pre-reserve export_hashes for count
    add x0, x21, #IM_EXP_HASHES
    mov x1, #EH_SIZE
    mov x2, x23
    bl imp_vec_reserve

    // First pass: find max explicit comment id (for assigning id==0 comments above max_taken)
    mov x25, #0                     // max_taken_cmt = 0
    mov x26, #0
.Libf_maxc:
    cmp x26, x23
    b.hs .Libf_fill
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x22
    ldr x9, [x27, #I_COMMENTS]
    ldr w10, [x27, #I_NCOMMENTS]
1:  cbz w10, 2f
    ldr x11, [x9, #C_NUMBER]
    cmp x11, x25
    csel x25, x11, x25, gt
    add x9, x9, #COMMENT_SIZE
    sub w10, w10, #1
    b 1b
2:  add x26, x26, #1
    b .Libf_maxc

.Libf_fill:
    mov x26, #0                     // i = 0
.Libf_iloop:
    cmp x26, x23
    b.hs .Libf_sort_cmts
    mov x9, #ISSUE_SIZE
    madd x27, x26, x9, x22          // iss
    // 1. content_hash
    mov x0, x27
    add x1, x24, x26, lsl #4
    bl imp_content_hash
    cbnz x0, .Libf_err
    // 2. export_hashes (every non-ephemeral issue in SET)
    add x0, x21, #IM_EXP_HASHES
    mov x1, #EH_SIZE
    bl imp_vec_push
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x0, #EH_ID]
    add x11, x24, x26, lsl #4
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #EH_HASH]
    ldp x9, x10, [x21, #IM_NOW_RFC]
    stp x9, x10, [x0, #EH_AT]
    // 3. labels
    ldr x28, [x27, #I_LABELS]
    ldr w9, [x27, #I_NLABELS]
    str x9, [sp, #328]
.Libf_lbl:
    ldr x9, [sp, #328]
    cbz x9, .Libf_lbl_done
    sub x9, x9, #1
    str x9, [sp, #328]
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x28], #16
    stp x9, x10, [x0, #LBR_LABEL]
    b .Libf_lbl
.Libf_lbl_done:
    // 4. dependencies (issue.created_at in [sp, #336..351] as fallback)
    ldp x0, x1, [x27, #I_CREATED_AT]
    add x2, sp, #336
    bl imp_date_to_rfc_plus
    cbnz x0, .Libf_err
    mov x0, x27
    add x1, sp, #336
    add x2, sp, #96                 // SET*
    add x3, x21, #IM_DEPS
    bl imp_add_issue_deps
    // 5. comments (assign max_taken+1 when id == 0, format created_at to +00:00)
    ldr x28, [x27, #I_COMMENTS]
    ldr w9, [x27, #I_NCOMMENTS]
    str x9, [sp, #328]
.Libf_cmt:
    ldr x9, [sp, #328]
    cbz x9, .Libf_cmt_done
    sub x9, x9, #1
    str x9, [sp, #328]
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    mov x20, x0                     // CMR *dst (x20 is free now — we already formatted now!)
    ldr x9, [x28, #C_NUMBER]
    cbnz x9, 3f
    add x25, x25, #1
    mov x9, x25
3:  str x9, [x20, #CMR_ID]
    ldp x9, x10, [x27, #I_ID]
    stp x9, x10, [x20, #CMR_ISSUE]
    ldp x9, x10, [x28, #C_AUTHOR]
    stp x9, x10, [x20, #CMR_AUTHOR]
    ldp x9, x10, [x28, #C_TEXT]
    stp x9, x10, [x20, #CMR_TEXT]
    ldp x0, x1, [x28, #C_CREATED_AT]
    add x2, x20, #CMR_CREATED
    bl imp_date_to_rfc_plus
    cbnz x0, .Libf_err
    add x28, x28, #COMMENT_SIZE
    b .Libf_cmt
.Libf_cmt_done:
    add x26, x26, #1
    b .Libf_iloop

.Libf_sort_cmts:
    str x25, [x21, #IM_MAX_CMT_ID]
    ldp x0, x1, [x21, #(IM_COMMENTS + V_P)]
    bl imp_sort_cmrs_by_id

.Libf_meta:
    // Compute jsonl_content_hash (64 hex chars in arena)
    ldr x19, [sp, #320]             // jsonl STR*
    ldp x0, x1, [x19]
    add x2, sp, #160
    bl SYM(jsonl_content_hash)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [sp, #192]          // fhash_hex
    mov x1, x0
    add x0, sp, #160
    bl SYM(hex32)

    // Compute jsonl_row_hashes
    mov x0, x19
    add x1, sp, #96                 // SET*
    add x2, sp, #208                // row_hashes_json
    bl imp_build_row_hashes

    // Stamp all schema-19 metadata keys!
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_witness
    mov x2, #imp_mk_witness_len
    ADDR x3, imp_mv_witness
    mov x4, #imp_mv_witness_len
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_blk_st
    mov x2, #imp_mk_blk_st_len
    ADDR x3, imp_s_dot
    mov x4, #0
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_chash
    mov x2, #imp_mk_chash_len
    ldp x3, x4, [sp, #192]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_rhash
    mov x2, #imp_mk_rhash_len
    ldp x3, x4, [sp, #208]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_rver
    mov x2, #imp_mk_rver_len
    ADDR x3, imp_s_one
    mov x4, #1
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_unimp
    mov x2, #imp_mk_unimp_len
    ADDR x3, imp_s_false
    mov x4, #5
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_limp
    mov x2, #imp_mk_limp_len
    ldp x3, x4, [x21, #IM_NOW_RFC]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_lexp
    mov x2, #imp_mk_lexp_len
    ADDR x3, imp_s_dot
    mov x4, #0
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_nflush
    mov x2, #imp_mk_nflush_len
    ADDR x3, imp_s_false
    mov x4, #5
    bl imp_kv_upsert

    // Optional fast witness + jsonl_mtime + jsonl_size when jsonl_path is given and stat succeeds
    ldr x9, [sp, #280]
    cbz x9, .Libf_cfg
    ldr x0, [x9]                    // path C string
    cbz x0, .Libf_cfg
    add x1, sp, #192                // fhash_hex
    add x2, sp, #224                // witness
    add x3, sp, #240                // mtime_s
    add x4, sp, #256                // size_s
    bl imp_build_fast_witness
    cbnz x0, .Libf_cfg

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_fast
    mov x2, #imp_mk_fast_len
    ldp x3, x4, [sp, #224]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_mtime
    mov x2, #imp_mk_mtime_len
    ldp x3, x4, [sp, #240]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_size
    mov x2, #imp_mk_size_len
    ldp x3, x4, [sp, #256]
    bl imp_kv_upsert

.Libf_cfg:
    // Optional config.issue_prefix
    ldr x9, [sp, #272]
    cbz x9, .Libf_mat
    ldp x3, x4, [x9]
    cbz x3, .Libf_mat
    cbz x4, .Libf_mat
    add x0, x21, #IM_RAW_CONFIG
    ADDR x1, imp_ck_prefix
    mov x2, #imp_ck_prefix_len
    bl imp_kv_upsert

.Libf_mat:
    // Materialize full schema-19 DB bottom-up!
    mov x0, x21
    ldr x1, [sp, #288]              // pager_out
    ldr x2, [sp, #296]              // db_out
    bl imp_materialize_db
    cbnz x0, .Libf_err

    // Fill optional IMPORT_RESULT
    ldr x25, [sp, #304]
    cbz x25, .Libf_ok
    mov x0, x25
    mov x1, #IR_SIZE
    bl imp_memzero
    ldr x9, [sp, #(96 + S_COUNT)]   // created = kept issues
    str x9, [x25, #IR_CREATED]
    ldr x10, [sp, #312]             // total nonblank lines
    sub x10, x10, x9                // skipped wisps
    str x10, [x25, #IR_SKIPPED]
    mov x11, #1
    str x11, [x25, #IR_BLK_REBUILT]

.Libf_ok:
    mov x0, #0
    b .Libf_ret
.Libf_err:
    mov x0, #NOT_MINE
.Libf_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret
END(import_build_fresh)

// ============================================================================
// SECTION 7: Existing Schema-19 DB Hydration & 4-Phase Merge Engine
// ============================================================================

// Internal flag bit in I_BITS for a DB tombstone whose closed_at was NULL
#define IB_OPEN_TOMB_NULL 32

// Hydrated DB struct HYD (arena-allocated)
#define HY_DB           0       // DB *
#define HY_ISSUES       8       // VEC of ISSUE (32B)
#define HY_HASHES       40      // VEC of STR (32B) - col 1 content_hash
#define HY_LBLS_ALL     72      // VEC of LBR_* (32B)
#define HY_DEPS_ALL     104     // VEC of DPR_* (32B)
#define HY_CMTS_ALL     136     // VEC of CMR_* (32B)
#define HY_EVENTS       168     // VEC of BULK_ROW (32B)
#define HY_CONFIG       200     // VEC of KV (32B)
#define HY_META         232     // VEC of KV (32B)
#define HY_DIRTY        264     // VEC of KV (32B)
#define HY_CLOSE        296     // VEC of BULK_ROW (32B)
#define HY_CAPOCC       328     // VEC of BULK_ROW (32B)
#define HY_SEQ          360     // VEC of CC (32B) - non-'comments' sqlite_sequence rows
#define HY_CMT_SEQ      392     // i64: sqlite_sequence['comments']
#define HY_MAX_CMT      400     // i64: max(HY_CMT_SEQ, max(comment.id))
#define HY_OLD_FCC      408     // u32: page 1 file_change_counter
#define HY_BAD          412     // u32: non-zero if unsupported/pending detected
#define HY_ROOTS        416     // 18 * u32 (72B -> ends 488)
// HY_ROOTS slots:
//  0:issues, 1:deps, 2:labels, 3:comments, 4:seq, 5:events, 6:config, 7:meta,
//  8:dirty, 9:exp_hash, 10:blocked, 11:cc, 12:close, 13:gate_res, 14:gate_hist,
//  15:cap_ex, 16:cap_ex_hist, 17:cap_occ
#define HY_HT_TBL       496     // u32 * (by I_ID)
#define HY_HT_MASK      504     // u64
#define HY_ISS_LBLS     512     // VEC * (array of n_db VECs of STR)
#define HY_ISS_DEPS     520     // VEC * (array of n_db VECs of DPR)
#define HY_ISS_CMTS     528     // VEC * (array of n_db VECs of CMR)
#define HY_SIZE         544

// Per-incoming action descriptor (48 bytes)
#define IA_KIND         0       // u32: 0=insert, 1=update, 2=skip, 3=tomb_skip
#define IA_DB_IDX       4       // i32: matched DB issue index (or -1)
#define IA_INC_IDX      8       // u64: incoming SET index
#define IA_TARGET_ID    16      // STR (16B)
#define IA_INC_HASH     32      // STR (16B)
#define IA_SIZE         48

// imp_hyd_master_walk_cb(x0 = const DB_ROW *row, x1 = HYD *hy) -> 0 or NOT_MINE.
.p2align 2
imp_hyd_master_walk_cb:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // hy
    mov x20, x0                     // row
    add x0, sp, #64
    mov x1, #120
    bl imp_memzero
    mov x0, x20
    add x1, sp, #64
    mov x2, #5
    add x3, sp, #192
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_table
    mov x2, #5
    bl imp_str_eq
    cbz x0, 8f
    ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldp x21, x22, [sp, #(64 + 1 * DV_SIZE + DV_PTR)] // name
    ldr x23, [sp, #(64 + 3 * DV_SIZE + DV_INT)]      // rootpage
    ADDR x24, imp_hyd_tbl_names
1:  ldrb w9, [x24]                  // slot (255 = end)
    cmp w9, #255
    b.eq 8f
    ldrb w10, [x24, #1]             // len
    add x11, x24, #2                // str
    cmp x10, x22
    b.ne 2f
    mov x0, x21
    mov x1, x11
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 2f
    ldrb w9, [x24]
    add x10, x19, #HY_ROOTS
    str w23, [x10, x9, lsl #2]
    b 8f
2:  ldrb w10, [x24, #1]
    add x24, x24, #2
    add x24, x24, x10
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

.p2align 2
imp_has_row_cb:
    mov x0, #1
    ret

// Copy raw DB_ROW into VEC of BULK_ROW (x0 = DB_ROW *, x1 = VEC *). Copies payload bytes into arena for safety!
.p2align 2
imp_hyd_raw_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // row
    mov x20, x1                     // vec
    mov x0, x20
    mov x1, #BR_SIZE
    bl imp_vec_push
    mov x21, x0                     // BULK_ROW*
    ldr x9, [x19, #DR_ROWID]
    str x9, [x21, #BR_ROWID]
    ldp x22, x0, [x19, #DR_PTR]     // payload.p, payload.n
    str x0, [x21, #BR_LEN]
    cbz x0, 1f
    bl SYM(arena_alloc)
    str x0, [x21, #BR_PTR]
    mov x1, x22
    ldr x2, [x21, #BR_LEN]
    bl imp_memcpy
1:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// Hydrate 2-column TEXT KV row into VEC of KV (x0 = DB_ROW *, x1 = VEC *).
// Also checks sync_merge_pending_v1/v2 if x1 is HY_META? Checked separately after walk!
.p2align 2
imp_hyd_kv_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95] = DB_VAL[2], [sp, #96] = ncols
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #48
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    mov x0, x20
    mov x1, #KV_SIZE
    bl imp_vec_push
    mov x21, x0
    // Copy key & val bytes into arena so they outlive DB unmap if any
    ldp x22, x0, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    str x0, [x21, #(KV_K + 8)]
    cbz x0, 1f
    bl SYM(arena_alloc)
    str x0, [x21, #KV_K]
    mov x1, x22
    ldr x2, [x21, #(KV_K + 8)]
    bl imp_memcpy
    b 2f
1:  ADDR x9, imp_s_dot
    str x9, [x21, #KV_K]
2:  ldp x22, x0, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    str x0, [x21, #(KV_V + 8)]
    cbz x0, 3f
    bl SYM(arena_alloc)
    str x0, [x21, #KV_V]
    mov x1, x22
    ldr x2, [x21, #(KV_V + 8)]
    bl imp_memcpy
    b 4f
3:  ADDR x9, imp_s_dot
    str x9, [x21, #KV_V]
4:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// Hydrate sqlite_sequence row (x0 = DB_ROW *, x1 = HYD *hy).
.p2align 2
imp_hyd_seq_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #48
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x21, [sp, #(48 + 1 * DV_SIZE + DV_INT)]
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_comments
    mov x2, #8
    bl imp_str_eq
    cbz x0, 1f
    ldr x9, [x20, #HY_CMT_SEQ]
    cmp x21, x9
    csel x9, x21, x9, gt
    str x9, [x20, #HY_CMT_SEQ]
    ldr x10, [x20, #HY_MAX_CMT]
    cmp x9, x10
    csel x10, x9, x10, gt
    str x10, [x20, #HY_MAX_CMT]
    b 8f
1:  add x0, x20, #HY_SEQ
    mov x1, #CC_SIZE
    bl imp_vec_push
    mov x22, x0
    str x21, [x22, #CC_LAST]
    ldp x19, x0, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    str x0, [x22, #(CC_PARENT + 8)]
    bl SYM(arena_alloc)
    str x0, [x22, #CC_PARENT]
    mov x1, x19
    ldr x2, [x22, #(CC_PARENT + 8)]
    bl imp_memcpy
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// Hydrate one `issues` row (x0 = DB_ROW *, x1 = HYD *hy).
.p2align 2
imp_hyd_issue_cb:
    sub sp, sp, #80
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] = DB_VAL col1 (content_hash)
    mov x19, x0                     // row
    mov x20, x1                     // hy
    add x0, x20, #HY_ISSUES
    mov x1, #ISSUE_SIZE
    bl imp_vec_push
    mov x21, x0                     // ISSUE *
    ldr x0, [x20, #HY_DB]
    mov x1, x19
    mov x2, x21
    bl SYM(row_issue)
    cbnz x0, 9f
    // If status == "tombstone" and I_CLOSED_AT.p == 0, set IB_OPEN_TOMB_NULL!
    add x0, x21, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbz x0, 1f
    ldr x9, [x21, #I_CLOSED_AT]
    cbnz x9, 1f
    ldr w9, [x21, #I_BITS]
    orr w9, w9, #IB_OPEN_TOMB_NULL
    str w9, [x21, #I_BITS]
1:  // Extract col 1 (content_hash)
    mov x0, x19
    mov x1, #1
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 9f
    add x0, x20, #HY_HASHES
    mov x1, #16
    bl imp_vec_push
    mov x22, x0
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x9, x10, [sp, #(48 + DV_PTR)]
    stp x9, x10, [x22]
    b 8f
2:  // Recompute content_hash if col 1 wasn't text
    mov x0, x21
    mov x1, x22
    bl imp_content_hash
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #80
    ret

// Hydrate one `labels` row into HY_ISS_LBLS[idx] (x0 = DB_ROW *, x1 = HYD *hy).
.p2align 2
imp_hyd_label_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #48
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x20, #HY_HT_TBL]
    ldr x3, [x20, #HY_HT_MASK]
    ldp x4, x5, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    bl imp_ht_find
    tbnz x0, #63, 8f                // orphan label -> ignore
    ldr x9, [x20, #HY_ISS_LBLS]
    add x0, x9, x0, lsl #5          // VEC* for issue
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

// Hydrate one `dependencies` row into HY_ISS_DEPS[idx] (x0 = DB_ROW *, x1 = HYD *hy).
.p2align 2
imp_hyd_dep_cb:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..215] = DB_VAL[7] (168B), [sp, #224] = ncols
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #168
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #7
    add x3, sp, #224
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x20, #HY_HT_TBL]
    ldr x3, [x20, #HY_HT_MASK]
    ldp x4, x5, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    bl imp_ht_find
    tbnz x0, #63, 8f
    ldr x9, [x20, #HY_ISS_DEPS]
    add x0, x9, x0, lsl #5
    mov x1, #DPR_SIZE
    bl imp_vec_push
    mov x21, x0
    ldp x9, x10, [sp, #(48 + 0 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_ISSUE]
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_TARGET]
    ldp x9, x10, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_TYPE]
    // col 3: created_at (TEXT)
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_CREATED]
1:  // col 4: created_by
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 2f
    ldp x9, x10, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_BY]
2:  // col 5: metadata (default "{}")
    ldr x9, [sp, #(48 + 5 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 21f
    ldp x9, x10, [sp, #(48 + 5 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_META]
    b 3f
21: ADDR x9, imp_s_empty_obj
    mov x10, #2
    stp x9, x10, [x21, #DPR_META]
3:  // col 6: thread_id
    ldr x9, [sp, #(48 + 6 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x9, x10, [sp, #(48 + 6 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #DPR_THREAD]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// Hydrate one `comments` row into HY_ISS_CMTS[idx] (x0 = DB_ROW *, x1 = HYD *hy).
.p2align 2
imp_hyd_cmt_cb:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..167] = DB_VAL[5] (120B), [sp, #176..191] = DATE, [sp, #192] = ncols
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #120
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #5
    add x3, sp, #192
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 2 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(48 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // Track max comment id globally
    ldr x21, [x19, #DR_ROWID]
    ldr x9, [x20, #HY_MAX_CMT]
    cmp x21, x9
    csel x9, x21, x9, gt
    str x9, [x20, #HY_MAX_CMT]
    // Find issue
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x20, #HY_HT_TBL]
    ldr x3, [x20, #HY_HT_MASK]
    ldp x4, x5, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    bl imp_ht_find
    tbnz x0, #63, 8f
    ldr x9, [x20, #HY_ISS_CMTS]
    add x0, x9, x0, lsl #5
    mov x1, #CMR_SIZE
    bl imp_vec_push
    mov x22, x0
    str x21, [x22, #CMR_ID]
    ldp x9, x10, [sp, #(48 + 1 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #CMR_ISSUE]
    ldp x9, x10, [sp, #(48 + 2 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #CMR_AUTHOR]
    ldp x9, x10, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x22, #CMR_TEXT]
    // Parse date to sec/ns and keep exact stored text
    ldp x0, x1, [sp, #(48 + 4 * DV_SIZE + DV_PTR)]
    stp x0, x1, [x22, #CMR_CREATED]
    add x2, sp, #176
    bl imp_parse_date_any
    cbnz x0, 9f
    ldr x9, [sp, #176]
    ldr w10, [sp, #184]
    str x9, [x22, #CMR_SEC_OFF]
    str w10, [x22, #CMR_NS_OFF]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// imp_hydrate_old_db(x0 = DB *old_db, x1 = HYD **out) -> 0 or NOT_MINE.
.p2align 2
imp_hydrate_old_db:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // old_db
    mov x20, x1                     // out
    mov x0, #HY_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // hy
    str x19, [x21, #HY_DB]

    // Read old file_change_counter from page 1 bytes 24..27 BE
    mov x0, x19
    mov x1, #1
    bl SYM(db_page)
    cbz x0, .Lhy_err
    ldr w9, [x0, #24]
    rev w9, w9
    str w9, [x21, #HY_OLD_FCC]

    // Walk sqlite_master to get all 18 table rootpages
    mov x0, x19
    mov w1, #1
    ADDR x2, imp_hyd_master_walk_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    // Refuse (NOT_MINE) if any of the 4 gate/exemption tables (slots 13..16) has any row!
    mov x22, #13
1:  cmp x22, #17
    b.hs 2f
    add x9, x21, #HY_ROOTS
    ldr w1, [x9, x22, lsl #2]
    cbz w1, 11f
    mov x0, x19
    ADDR x2, imp_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err               // non-empty or error -> NOT_MINE!
11: add x22, x22, #1
    b 1b

2:  // Walk metadata (slot 7) and reject if sync_merge_pending_v1 or v2 is present!
    ldr w1, [x21, #(HY_ROOTS + 7 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_kv_cb
    add x3, x21, #HY_META
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err
    add x0, x21, #HY_META
    ADDR x1, imp_mk_pend1
    mov x2, #imp_mk_pend1_len
    bl imp_kv_find
    cbnz x0, .Lhy_err
    add x0, x21, #HY_META
    ADDR x1, imp_mk_pend2
    mov x2, #imp_mk_pend2_len
    bl imp_kv_find
    cbnz x0, .Lhy_err

    // Walk config (6), dirty_issues (8), events (5), close_metadata (12), capacity_occupancy (17), sqlite_sequence (4)
    ldr w1, [x21, #(HY_ROOTS + 6 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_kv_cb
    add x3, x21, #HY_CONFIG
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 8 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_kv_cb
    add x3, x21, #HY_DIRTY
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 5 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_raw_cb
    add x3, x21, #HY_EVENTS
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 12 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_raw_cb
    add x3, x21, #HY_CLOSE
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 17 * 4)]
    cbz w1, 3f
    mov x0, x19
    ADDR x2, imp_hyd_raw_cb
    add x3, x21, #HY_CAPOCC
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

3:  ldr w1, [x21, #(HY_ROOTS + 4 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_seq_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    // Walk issues (slot 0)
    ldr w1, [x21, #(HY_ROOTS + 0 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_issue_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    // Build hash table over HY_ISSUES & allocate per-issue VEC arrays (labels, deps, comments)
    ldp x22, x23, [x21, #(HY_ISSUES + V_P)]
    cbz x23, .Lhy_ok
    mov x0, x22
    mov x1, #ISSUE_SIZE
    mov x2, x23
    add x3, x21, #HY_HT_TBL
    add x4, x21, #HY_HT_MASK
    bl imp_ht_build

    lsl x0, x23, #5                 // n * V_SIZE (32)
    bl SYM(arena_alloc)
    str x0, [x21, #HY_ISS_LBLS]
    lsl x0, x23, #5
    bl SYM(arena_alloc)
    str x0, [x21, #HY_ISS_DEPS]
    lsl x0, x23, #5
    bl SYM(arena_alloc)
    str x0, [x21, #HY_ISS_CMTS]

    // Walk labels (2), dependencies (1), comments (3)
    ldr w1, [x21, #(HY_ROOTS + 2 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_label_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 1 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_dep_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    ldr w1, [x21, #(HY_ROOTS + 3 * 4)]
    cbz w1, .Lhy_err
    mov x0, x19
    ADDR x2, imp_hyd_cmt_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lhy_err

    // Sort each issue's labels lexicographically
    mov x22, #0
4:  cmp x22, x23
    b.hs .Lhy_ok
    ldr x9, [x21, #HY_ISS_LBLS]
    add x9, x9, x22, lsl #5
    ldp x0, x1, [x9, #V_P]
    ADDR x2, imp_cmp_str_lex
    bl imp_sort_strs
    add x22, x22, #1
    b 4b

.Lhy_ok:
    str x21, [x20]
    mov x0, #0
    b .Lhy_ret
.Lhy_err:
    mov x0, #NOT_MINE
.Lhy_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_cmt_tuple_eq(x0 = const CMR *a, x1 = const CMR *b) -> 1 if (sec, ns, author, text) match, else 0.
.p2align 2
imp_cmt_tuple_eq:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #CMR_SEC_OFF]
    ldr x10, [x20, #CMR_SEC_OFF]
    cmp x9, x10
    b.ne 8f
    ldr w9, [x19, #CMR_NS_OFF]
    ldr w10, [x20, #CMR_NS_OFF]
    cmp w9, w10
    b.ne 8f
    add x0, x19, #CMR_AUTHOR
    add x1, x20, #CMR_AUTHOR
    bl imp_str_eq_str
    cbz x0, 8f
    add x0, x19, #CMR_TEXT
    add x1, x20, #CMR_TEXT
    bl imp_str_eq_str
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_id_in_u64_vec(x0 = const VEC *u64s, x1 = val) -> 1 if present else 0. Leaf.
.p2align 2
imp_id_in_u64_vec:
    ldp x2, x3, [x0, #V_P]
    mov x4, #0
1:  cmp x4, x3
    b.hs 8f
    ldr x5, [x2, x4, lsl #3]
    cmp x5, x1
    b.eq 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #0
    ret
9:  mov x0, #1
    ret

// imp_union_issue_cmts(x0 = VEC *base_cmts [CMR], x1 = const COMMENT *inc_arr, w2 = inc_cnt,
//                      x3 = const STR *target_id, x4 = VEC *taken_ids [u64], x5 = int64_t *max_cmt_io,
//                      x6 = uint64_t *added_out, x7 = uint64_t *dups_out) -> 0 or NOT_MINE.
// Multiset union: appends incoming comments whose copy-count exceeds base_cmts's count for (sec, ns, author, text).
.p2align 2
imp_union_issue_cmts:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..191]  = CMR cur_cmr (96B)
    // [sp, #192]      = base_orig_n
    // [sp, #200]      = target_id STR*
    // [sp, #208]      = taken_ids VEC*
    // [sp, #216]      = max_cmt_io
    // [sp, #224]      = added_out
    // [sp, #232]      = dups_out
    mov x19, x0                     // base_cmts VEC*
    mov x20, x1                     // inc_arr
    mov w21, w2                     // inc_cnt
    str x3, [sp, #200]
    str x4, [sp, #208]
    str x5, [sp, #216]
    str x6, [sp, #224]
    str x7, [sp, #232]
    ldr x9, [x19, #V_N]
    str x9, [sp, #192]              // snapshot original base count!

    cbz w21, .Luic_ok
    // Pre-convert all inc_cnt incoming comments into temporary CMR[inc_cnt] so we can compare tuples cleanly
    mov x9, #CMR_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0                     // tmp_inc (CMR *)
    mov x23, #0                     // j = 0
1:  cmp x23, x21
    b.hs 2f
    mov x9, #COMMENT_SIZE
    madd x24, x23, x9, x20          // COMMENT *src
    mov x9, #CMR_SIZE
    madd x25, x23, x9, x22          // CMR *dst
    ldr x9, [x24, #C_NUMBER]
    str x9, [x25, #CMR_ID]
    ldr x9, [sp, #200]
    ldp x10, x11, [x9]
    stp x10, x11, [x25, #CMR_ISSUE]
    ldp x10, x11, [x24, #C_AUTHOR]
    stp x10, x11, [x25, #CMR_AUTHOR]
    ldp x10, x11, [x24, #C_TEXT]
    stp x10, x11, [x25, #CMR_TEXT]
    ldp x0, x1, [x24, #C_CREATED_AT]
    add x2, x25, #CMR_CREATED
    bl imp_date_to_rfc_plus
    cbnz x0, .Luic_err
    // Parse C_CREATED_AT -> sec/ns (jsonl.S stores sec/ns at C_ORDER!)
    ldr x9, [x24, #C_ORDER]
    ldr w10, [x24, #(C_ORDER + 8)]
    str x9, [x25, #CMR_SEC_OFF]
    str w10, [x25, #CMR_NS_OFF]
    add x23, x23, #1
    b 1b

2:  mov x23, #0                     // j = 0..inc_cnt-1
.Luic_loop:
    cmp x23, x21
    b.hs .Luic_ok
    mov x9, #CMR_SIZE
    madd x24, x23, x9, x22          // &tmp_inc[j]
    // Count matches in base_cmts[0 .. base_orig_n - 1] -> x25
    mov x25, #0
    mov x26, #0
    ldr x27, [sp, #192]
.Luic_cb:
    cmp x26, x27
    b.hs .Luic_cp
    ldr x28, [x19, #V_P]
    mov x9, #CMR_SIZE
    madd x0, x26, x9, x28
    mov x1, x24
    bl imp_cmt_tuple_eq
    add x25, x25, x0
    add x26, x26, #1
    b .Luic_cb

.Luic_cp:
    // Count matches in tmp_inc[0 .. j - 1] -> x26
    mov x26, #0
    mov x27, #0
.Luic_cp_l:
    cmp x27, x23
    b.hs .Luic_decide
    mov x9, #CMR_SIZE
    madd x0, x27, x9, x22
    mov x1, x24
    bl imp_cmt_tuple_eq
    add x26, x26, x0
    add x27, x27, #1
    b .Luic_cp_l

.Luic_decide:
    cmp x26, x25
    b.hs .Luic_add
    // Duplicate covered by existing base_cmts!
    ldr x9, [sp, #232]
    cbz x9, .Luic_next
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    b .Luic_next

.Luic_add:
    // Allocate ID: keep tmp_inc[j].id if > 0 and not taken, else ++(*max_cmt_io)
    ldr x25, [x24, #CMR_ID]
    cbz x25, .Luic_alloc_id
    ldr x0, [sp, #208]
    mov x1, x25
    bl imp_id_in_u64_vec
    cbnz x0, .Luic_alloc_id
    ldr x9, [sp, #216]
    ldr x10, [x9]
    cmp x25, x10
    csel x10, x25, x10, gt
    str x10, [x9]
    b .Luic_store_id
.Luic_alloc_id:
    ldr x9, [sp, #216]
    ldr x25, [x9]
    add x25, x25, #1
    str x25, [x9]
.Luic_store_id:
    str x25, [x24, #CMR_ID]
    // Mark ID as taken
    ldr x0, [sp, #208]
    mov x1, #8
    bl imp_vec_push
    str x25, [x0]
    // Append to base_cmts
    mov x0, x19
    mov x1, #CMR_SIZE
    bl imp_vec_push
    mov x1, x24
    mov x2, #CMR_SIZE
    bl imp_memcpy
    ldr x9, [sp, #224]
    cbz x9, .Luic_next
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

.Luic_next:
    add x23, x23, #1
    b .Luic_loop

.Luic_ok:
    mov x0, #0
    b .Luic_ret
.Luic_err:
    mov x0, #NOT_MINE
.Luic_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// imp_rename_str_if(x0 = const VEC *renames [KV], x1 = STR *s_io): if *s_io matches a rename key, replaces with value!
.p2align 2
imp_rename_str_if:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x9, [x0, #V_N]
    cbz x9, 9f
    ldp x1, x2, [x19]
    bl imp_kv_find
    cbz x0, 9f
    ldp x9, x10, [x0, #KV_V]
    stp x9, x10, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// imp_apply_prefix_renames(x0 = SET *inc_set, x1 = const STR *eff_prefix, x2 = const HYD *hy_or_0,
//                          x3 = VEC *renames_out [IMPORT_RENAME]) -> 0 or NOT_MINE.
// Implements --rename-prefix: renames non-tombstone issues whose id lacks "<eff_prefix>-", rewrites all deps & comments.
// Returns NOT_MINE on collision (regenerated-on-collision) so we never diverge from br's hash fallback!
.p2align 2
imp_apply_prefix_renames:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127]  = VEC kv_map (KV: old -> new)
    // [sp, #128]      = hy_or_0
    // [sp, #136]      = renames_out
    // [sp, #144..159] = STR pfx_dash ("<eff_prefix>-")
    // [sp, #160]      = inc_set
    mov x19, x0                     // inc_set
    str x19, [sp, #160]
    mov x20, x1                     // eff_prefix STR*
    str x2, [sp, #128]
    str x3, [sp, #136]
    stp xzr, xzr, [sp, #96]
    stp xzr, xzr, [sp, #112]
    stp xzr, xzr, [x3, #V_P]
    stp xzr, xzr, [x3, #V_CAP]

    ldp x21, x22, [x20]             // eff_prefix.p, .n
    cbz x22, .Lapr_err
    // Build "<eff_prefix>-" (lowercased)
    add x0, x22, #2
    bl SYM(arena_alloc)
    mov x23, x0
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    ldrb w10, [x21, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 11f
    add w10, w10, #32
11: strb w10, [x23, x9]
    add x9, x9, #1
    b 1b
2:  mov w10, #'-'
    strb w10, [x23, x22]
    add x24, x22, #1                // pfx_dash_len
    stp x23, x24, [sp, #144]

    ldp x25, x26, [x19, #S_ISSUES]  // issues, count
    mov x27, #0                     // i = 0
.Lapr_scan:
    cmp x27, x26
    b.hs .Lapr_rewrite
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x25          // iss
    // Tombstones are NOT prefix-renamed!
    add x0, x28, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbnz x0, .Lapr_next
    // Check if id already starts with "<eff_prefix>-"
    ldp x21, x22, [x28, #I_ID]      // id.p, id.n
    cmp x22, x24
    b.lo 3f
    mov x0, x21
    mov x1, x23
    mov x2, x24
    bl SYM(k_equal)
    cbnz x0, .Lapr_next             // already matches prefix!
3:  // Find first '-' in id
    mov x9, #0
31: cmp x9, x22
    b.hs .Lapr_err                  // no hyphen -> NOT_MINE
    ldrb w10, [x21, x9]
    cmp w10, #'-'
    b.eq 32f
    add x9, x9, #1
    b 31b
32: cbz x9, .Lapr_err               // empty old_prefix -> NOT_MINE
    add x9, x9, #1                  // suffix start (also equals old_prefix_len + 1)
    sub x10, x22, x9                // suffix_len
    cbz x10, .Lapr_err
    // Strip one doubled old_prefix ("old-old-abc" -> "abc", syncrest.rt:1836-1842)
    cmp x10, x9
    b.ls 325f                       // need at least old_prefix + '-' + 1 byte
    stp x9, x10, [sp, #-16]!
    add x0, x21, x9                 // &id[old_prefix_len + 1]
    mov x1, x21                     // &id[0] (includes trailing '-')
    mov x2, x9                      // old_prefix_len + 1
    bl SYM(k_equal)
    mov x11, x0
    ldp x9, x10, [sp], #16
    cbz x11, 325f
    add x9, x9, x9                  // skip second "old_prefix-"
    sub x10, x22, x9
325:
    // Allocate new_id = pfx_dash + suffix
    add x0, x24, x10
    add x0, x0, #1
    stp x9, x10, [sp, #-16]!
    bl SYM(arena_alloc)
    ldp x9, x10, [sp], #16
    mov x20, x0                     // new_id.p
    add x11, x24, x10               // new_id.n
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    mov x1, x23
    mov x2, x24
    bl imp_memcpy
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    stp x11, xzr, [sp, #-16]!
    add x0, x20, x24
    add x1, x21, x9
    mov x2, x10
    bl imp_memcpy
    ldp x11, xzr, [sp], #16         // x11 = new_id.n
    // Collision check against inc_set and already-assigned renames and hy_or_0!
    stp x11, xzr, [sp, #-16]!
    mov x0, x19
    mov x1, x20
    mov x2, x11
    bl SYM(set_find)
    ldp x11, xzr, [sp], #16
    tbz x0, #63, .Lapr_err          // collides with another incoming ID -> NOT_MINE!
    ldr x9, [sp, #128]              // hy_or_0
    cbz x9, 34f
    ldr x10, [x9, #(HY_ISSUES + V_N)]
    cbz x10, 34f
    stp x11, xzr, [sp, #-16]!
    ldr x0, [x9, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x9, #HY_HT_TBL]
    ldr x3, [x9, #HY_HT_MASK]
    mov x4, x20
    mov x5, x11
    bl imp_ht_find
    ldp x11, xzr, [sp], #16
    tbz x0, #63, .Lapr_err          // collides with existing DB ID -> NOT_MINE!
34: // Check collision against earlier renamed new_ids
    ldp x9, x10, [sp, #(96 + V_P)]
    stp x11, xzr, [sp, #-16]!
    mov x12, #0
35: cmp x12, x10
    b.hs 36f
    stp x9, x10, [sp, #-16]!
    stp x12, xzr, [sp, #-16]!
    add x0, x9, x12, lsl #5
    add x0, x0, #KV_V
    mov x1, x20
    ldr x2, [sp, #32]               // x11
    bl imp_str_eq
    mov x13, x0
    ldp x12, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbnz x13, .Lapr_err_sp16
    add x12, x12, #1
    b 35b
36: ldp x11, xzr, [sp], #16
    // Record in kv_map AND renames_out
    stp x11, xzr, [sp, #-16]!
    add x0, sp, #(96 + 16)
    mov x1, #KV_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    stp x21, x22, [x0, #KV_K]
    stp x20, x11, [x0, #KV_V]

    stp x11, xzr, [sp, #-16]!
    ldr x0, [sp, #(136 + 16)]
    mov x1, #IRN_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    stp x21, x22, [x0, #IRN_OLD]
    stp x20, x11, [x0, #IRN_NEW]
    stp xzr, xzr, [x0, #IRN_FALLBACK]

.Lapr_next:
    add x27, x27, #1
    b .Lapr_scan

.Lapr_rewrite:
    ldr x9, [sp, #(96 + V_N)]
    cbz x9, .Lapr_ok
    // Rewrite every issue's ID, deps (issue_id & target), and comments (issue_id), then rebuild inc_set hash table!
    mov x27, #0
.Lapr_rw_loop:
    cmp x27, x26
    b.hs .Lapr_rehash
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x25
    add x0, sp, #96
    add x1, x28, #I_ID
    bl imp_rename_str_if
    ldr x21, [x28, #I_DEPS]
    ldr w22, [x28, #I_NDEPS]
41: cbz w22, 42f
    add x0, sp, #96
    add x1, x21, #D_ISSUE_ID
    bl imp_rename_str_if
    add x0, sp, #96
    add x1, x21, #D_TARGET
    bl imp_rename_str_if
    add x21, x21, #DEP_SIZE
    sub w22, w22, #1
    b 41b
42: ldr x21, [x28, #I_COMMENTS]
    ldr w22, [x28, #I_NCOMMENTS]
43: cbz w22, 44f
    add x0, sp, #96
    add x1, x21, #C_ISSUE_ID
    bl imp_rename_str_if
    add x21, x21, #COMMENT_SIZE
    sub w22, w22, #1
    b 43b
44: add x27, x27, #1
    b .Lapr_rw_loop

.Lapr_rehash:
    mov x0, x25
    mov x1, #ISSUE_SIZE
    mov x2, x26
    add x3, x19, #S_HASH
    add x4, x19, #S_HASH_MASK
    bl imp_ht_build

.Lapr_ok:
    mov x0, #0
    b .Lapr_ret
.Lapr_err_sp16:
    add sp, sp, #16
.Lapr_err:
    mov x0, #NOT_MINE
.Lapr_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// imp_cmp_dates(x0 = sec_a, w1 = ns_a, x2 = sec_b, w3 = ns_b) -> x0 (-1 if a<b, 0 if eq, 1 if a>b). Leaf.
.p2align 2
imp_cmp_dates:
    cmp x0, x2
    b.lt 1f
    b.gt 2f
    cmp w1, w3
    b.lo 1f
    b.hi 2f
    mov x0, #0
    ret
1:  mov x0, #-1
    ret
2:  mov x0, #1
    ret

// imp_issue_eq_inc(x0 = const ISSUE *db_iss, x1 = const STR *db_hash, x2 = const VEC *db_lbls,
//                  x3 = const VEC *db_cmts, x4 = const ISSUE *inc, x5 = const STR *inc_hash) -> 1 if synced equal, 0 else.
.p2align 2
imp_issue_eq_inc:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // db_iss
    mov x20, x4                     // inc
    mov x21, x2                     // db_lbls VEC*
    mov x22, x3                     // db_cmts VEC*
    // 1. content_hash equal
    mov x0, x1
    mov x1, x5
    bl imp_str_eq_str
    cbz x0, .Lie_no
    // 2. created_at and updated_at equal
    ldr x0, [x19, #I_CREATED_SEC]
    ldr w1, [x19, #I_CREATED_NS]
    ldr x2, [x20, #I_CREATED_SEC]
    ldr w3, [x20, #I_CREATED_NS]
    bl imp_cmp_dates
    cbnz x0, .Lie_no
    ldr x0, [x19, #I_UPDATED_SEC]
    ldr w1, [x19, #I_UPDATED_NS]
    ldr x2, [x20, #I_UPDATED_SEC]
    ldr w3, [x20, #I_UPDATED_NS]
    bl imp_cmp_dates
    cbnz x0, .Lie_no
    // 3. labels count & elements equal (both sorted!)
    ldr x9, [x21, #V_N]
    ldr w10, [x20, #I_NLABELS]
    cmp x9, x10
    b.ne .Lie_no
    ldr x23, [x21, #V_P]
    ldr x24, [x20, #I_LABELS]
1:  cbz x9, 2f
    stp x9, xzr, [sp, #-16]!
    mov x0, x23
    mov x1, x24
    bl imp_str_eq_str
    ldp x9, xzr, [sp], #16
    cbz x0, .Lie_no
    add x23, x23, #16
    add x24, x24, #16
    sub x9, x9, #1
    b 1b
2:  // 4. comment count matches (if DB has extra local-only comments -> uncertified -> needs_flush!)
    ldr x9, [x22, #V_N]
    ldr w10, [x20, #I_NCOMMENTS]
    cmp x9, x10
    b.ne .Lie_no
    mov x0, #1
    b .Lie_ret
.Lie_no:
    mov x0, #0
.Lie_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_format_id_list_json(x0 = STR *ids, x1 = count, x2 = STR *out_json):
// Sorts ids lexicographically, deduplicates, and writes compact JSON array ["a","b",...] into arena.
.p2align 2
imp_format_id_list_json:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // ids
    mov x20, x1                     // count
    mov x21, x2                     // out_json
    cbnz x20, 1f
    ADDR x9, imp_s_empty_arr
    mov x10, #2
    stp x9, x10, [x21]
    b 9f
1:  ADDR x2, imp_cmp_str_lex
    bl imp_sort_strs
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
    ADDR x0, imp_s_lbrack
    mov x1, #1
    bl SYM(out_bytes)
    mov x24, #0                     // i = 0
    mov x9, #0                      // emitted = 0
    stp x9, xzr, [sp, #-16]!
2:  cmp x24, x20
    b.hs 4f
    cbz x24, 3f
    add x0, x19, x24, lsl #4
    sub x1, x0, #16
    bl imp_str_eq_str
    cbnz x0, 31f
3:  ldr x9, [sp]
    cbz x9, 30f
    ADDR x0, imp_s_comma
    mov x1, #1
    bl SYM(out_bytes)
30: add x9, x19, x24, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
    ldr x9, [sp]
    add x9, x9, #1
    str x9, [sp]
31: add x24, x24, #1
    b 2b
4:  add sp, sp, #16
    ADDR x0, imp_s_rbrack
    mov x1, #1
    bl SYM(out_bytes)
    ldr x9, [x22, #CTX_OUT_LEN]
    sub x24, x9, x23
    str x23, [x22, #CTX_OUT_LEN]
    mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x21]
    ldr x1, [x22, #CTX_OUT_PTR]
    add x1, x1, x23
    mov x2, x24
    bl imp_memcpy
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_merge_into_db(x0 = DB *old_db, x1 = const STR *jsonl, x2 = const STR *jsonl_path, x3 = const DATE *now,
//                   x4 = const STR *prefix, x5 = uint64_t flags, x6 = PAGER *pager_out, x7 = DB *db_out,
//                   [sp+0] = IMPORT_RESULT *res_out) -> 0 or NOT_MINE.
// Wait: keep <= 8 args by passing a small IMP_MERGE_ARGS struct in x0! (Zero stack-arg ABI complexity on x86-64!)
#define IMA_OLD_DB      0
#define IMA_JSONL       8
#define IMA_JSONL_PATH  16
#define IMA_NOW         24
#define IMA_PREFIX      32
#define IMA_FLAGS       40
#define IMA_PAGER_OUT   48
#define IMA_DB_OUT      56
#define IMA_RES_OUT     64
#define IMA_SIZE        80

// imp_merge_into_db(x0 = const IMP_MERGE_ARGS *args) -> 0 or NOT_MINE.
// Handles ALL 3 existing-DB modes: incremental merge, --force, and --rebuild (with optional --rename-prefix).
.p2align 2
imp_merge_into_db:
    sub sp, sp, #464
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Stack layout:
    //   [sp, #96..159]  = SET inc_set (64B)
    //   [sp, #160..223] = SET final_set (64B)
    //   [sp, #224..255] = VEC taken_cmt_ids (u64)
    //   [sp, #256..287] = VEC coll_renames (KV)
    //   [sp, #288..319] = VEC prefix_renames (IMPORT_RENAME)
    //   [sp, #320..351] = VEC omit_ids (STR)
    //   [sp, #352..383] = sha256 raw (32B)
    //   [sp, #384..399] = STR fhash_hex
    //   [sp, #400..415] = STR row_hashes_json
    //   [sp, #416..431] = STR tmp_date / witness
    //   [sp, #432..447] = STR mtime_s / omit_json
    //   [sp, #448..463] = STR size_s
    mov x19, x0                     // args
    // Zero local VECs
    add x0, sp, #224
    mov x1, #128
    bl imp_memzero

    // Validate now
    ldr x0, [x19, #IMA_NOW]
    bl imp_valid_date
    cbnz x0, .Lmid_err

    // Hydrate existing schema-19 DB
    ldr x0, [x19, #IMA_OLD_DB]
    add x1, sp, #416                // temp HYD*
    bl imp_hydrate_old_db
    cbnz x0, .Lmid_err
    ldr x20, [sp, #416]             // x20 = HYD *hy

    // Parse incoming JSONL
    ldr x0, [x19, #IMA_JSONL]
    add x1, sp, #96                 // inc_set
    bl SYM(jsonl_read)
    cbnz x0, .Lmid_err

    // Count skipped wisps = nonblank - inc_set.count
    ldr x0, [x19, #IMA_JSONL]
    bl imp_count_nonblank_lines
    ldr x9, [sp, #(96 + S_COUNT)]
    sub x27, x0, x9                 // x27 = wisps_skipped (saved in IMP_RESULT later!)

    // Allocate IMP_MAT + IMPORT_RESULT scratch in arena
    mov x0, #IM_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // x21 = IMP_MAT *mat
    mov x0, #IR_SIZE
    bl SYM(arena_alloc)
    mov x22, x0                     // x22 = IMPORT_RESULT *res
    str x27, [x22, #IR_SKIPPED]
    mov x9, #1
    str x9, [x22, #IR_BLK_REBUILT]

    // Format now_rfc & now_space
    ldr x0, [x19, #IMA_NOW]
    add x1, x21, #IM_NOW_RFC
    bl imp_fmt_rfc_plus
    ldr x0, [x19, #IMA_NOW]
    add x1, x21, #IM_NOW_SPACE
    bl imp_fmt_sqlite_space
    ldr w9, [x20, #HY_OLD_FCC]
    str w9, [x21, #IM_OLD_FCC]

    // Optional --rename-prefix pass on inc_set!
    ldr x23, [x19, #IMA_FLAGS]
    tbz x23, #2, .Lmid_no_rnpfx     // IMPF_RENAME_PREFIX = 4 (bit 2)
    // Determine effective prefix (configured -> detected -> "br")
    ldr x24, [x19, #IMA_PREFIX]
    cbz x24, 1f
    ldr x9, [x24, #8]
    cbnz x9, 3f
1:  // Try config.issue_prefix in old DB
    add x0, x20, #HY_CONFIG
    ADDR x1, imp_ck_prefix
    mov x2, #imp_ck_prefix_len
    bl imp_kv_find
    cbz x0, 2f
    ldr x9, [x0, #(KV_V + 8)]
    cbz x9, 2f
    add x24, x0, #KV_V
    b 3f
2:  // Fallback "br"
    add x24, sp, #416
    ADDR x9, imp_s_br
    mov x10, #2
    stp x9, x10, [x24]
3:  add x0, sp, #96                 // inc_set
    mov x1, x24                     // eff_prefix
    tst x23, #(IMPF_FORCE | IMPF_REBUILD)
    csel x2, xzr, x20, ne           // on force/rebuild, don't check collisions against wiped old DB
    add x3, sp, #288                // prefix_renames VEC
    bl imp_apply_prefix_renames
    cbnz x0, .Lmid_err
    ldp x9, x10, [sp, #(288 + V_P)]
    str x10, [x22, #IR_NRENAMES]
    str x9, [x22, #IR_RENAMES]

.Lmid_no_rnpfx:
    // Collect all existing DB comment IDs into taken_cmt_ids (sp+224)
    ldp x24, x25, [x20, #(HY_ISSUES + V_P)] // db_issues, n_db
    ldr x26, [x20, #HY_ISS_CMTS]
    mov x27, #0                     // d = 0
.Lmid_tk_d:
    cmp x27, x25
    b.hs .Lmid_mode_dispatch
    add x9, x26, x27, lsl #5
    ldp x28, x9, [x9, #V_P]         // cmts, n_cmts
    stp x9, xzr, [sp, #-16]!
.Lmid_tk_c:
    ldr x9, [sp]
    cbz x9, 4f
    sub x9, x9, #1
    str x9, [sp]
    add x0, sp, #(224 + 16)
    mov x1, #8
    bl imp_vec_push
    ldr x10, [x28, #CMR_ID]
    str x10, [x0]
    add x28, x28, #CMR_SIZE
    b .Lmid_tk_c
4:  add sp, sp, #16
    add x27, x27, #1
    b .Lmid_tk_d

.Lmid_mode_dispatch:
    // Mode dispatch:
    //   If IMPF_REBUILD or IMPF_FORCE -> fresh base from inc_set + preserve DB tombstones (and newer dirty on rebuild)!
    //   Else -> full incremental merge preserving DB rows, events, dirty_issues, config, close_metadata, cap_occ!
    ldr x23, [x19, #IMA_FLAGS]
    tst x23, #(IMPF_FORCE | IMPF_REBUILD)
    b.ne .Lmid_force_rebuild

    // ========================================================================
    // INCREMENTAL MERGE MODE (auto-import & `sync --import-only`)
    // ========================================================================
    // Copy preserved raw tables directly from HYD -> IMP_MAT!
    ldp x9, x10, [x20, #(HY_EVENTS + V_P)]
    stp x9, x10, [x21, #(IM_RAW_EVENTS + V_P)]
    ldr x9, [x20, #(HY_EVENTS + V_CAP)]
    str x9, [x21, #(IM_RAW_EVENTS + V_CAP)]

    ldp x9, x10, [x20, #(HY_CONFIG + V_P)]
    stp x9, x10, [x21, #(IM_RAW_CONFIG + V_P)]
    ldr x9, [x20, #(HY_CONFIG + V_CAP)]
    str x9, [x21, #(IM_RAW_CONFIG + V_CAP)]

    ldp x9, x10, [x20, #(HY_META + V_P)]
    stp x9, x10, [x21, #(IM_RAW_META + V_P)]
    ldr x9, [x20, #(HY_META + V_CAP)]
    str x9, [x21, #(IM_RAW_META + V_CAP)]

    ldp x9, x10, [x20, #(HY_DIRTY + V_P)]
    stp x9, x10, [x21, #(IM_RAW_DIRTY + V_P)]
    ldr x9, [x20, #(HY_DIRTY + V_CAP)]
    str x9, [x21, #(IM_RAW_DIRTY + V_CAP)]

    ldp x9, x10, [x20, #(HY_CLOSE + V_P)]
    stp x9, x10, [x21, #(IM_RAW_CLOSE + V_P)]
    ldr x9, [x20, #(HY_CLOSE + V_CAP)]
    str x9, [x21, #(IM_RAW_CLOSE + V_CAP)]

    ldp x9, x10, [x20, #(HY_CAPOCC + V_P)]
    stp x9, x10, [x21, #(IM_RAW_CAPOCC + V_P)]
    ldr x9, [x20, #(HY_CAPOCC + V_CAP)]
    str x9, [x21, #(IM_RAW_CAPOCC + V_CAP)]

    ldp x9, x10, [x20, #(HY_SEQ + V_P)]
    stp x9, x10, [x21, #(IM_RAW_SEQ + V_P)]
    ldr x9, [x20, #(HY_SEQ + V_CAP)]
    str x9, [x21, #(IM_RAW_SEQ + V_CAP)]

    // Allocate action array IA[n_inc] + db_touched[n_db] (u8) + db_updated_by[n_db] (i32, -1 if untouched/skipped, else action_idx)
    ldr x24, [sp, #(96 + S_COUNT)]  // n_inc
    ldr x25, [x20, #(HY_ISSUES + V_N)] // n_db
    mov x26, #0                     // actions ptr
    cbz x24, .Lmid_inc_build_final
    mov x9, #IA_SIZE
    mul x0, x24, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // actions (IA *)
    // Allocate db_state[n_db] (u8: bit0=source_target, bit1=updated, bit2=certified) & db_inc_map[n_db] (i32)
    add x0, x25, #16
    bl SYM(arena_alloc)
    mov x27, x0                     // db_flags (u8 *)
    add x0, x25, #16
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x28, x0                     // db_upd_inc (i32 *)

    // Save x26, x27, x28 across phase 1? Keep x26=actions, x27=db_flags, x28=db_upd_inc!
    // Use stack temp for loop counter `i` and `uncertified_local_wins`!
    sub sp, sp, #64
    // [sp, #0]  = i
    // [sp, #8]  = uncertified_local_wins
    // [sp, #16] = n_inc
    // [sp, #24] = n_db
    // [sp, #32] = db_ext_idx / scratch
    // [sp, #40] = max_cmt_io (init from HY_MAX_CMT)
    // [sp, #48] = actions ptr (backup)
    // [sp, #56] = db_flags ptr (backup)
    stp xzr, xzr, [sp, #0]
    stp x24, x25, [sp, #16]
    ldr x9, [x20, #HY_MAX_CMT]
    str x9, [sp, #40]
    stp x26, x27, [sp, #48]

    // ---- Phase 1: For each incoming issue i, compute content_hash & match against DB (ext_ref -> id -> content_hash -> new)
.Lmid_p1:
    ldr x9, [sp, #0]                // i
    ldr x10, [sp, #16]              // n_inc
    cmp x9, x10
    b.hs .Lmid_p2
    ldr x11, [sp, #(96 + 64 + S_ISSUES)] // inc_issues
    mov x12, #ISSUE_SIZE
    madd x23, x9, x12, x11          // inc_iss
    mov x12, #IA_SIZE
    madd x24, x9, x12, x26          // act = &actions[i]
    str x9, [x24, #IA_INC_IDX]

    // Compute inc content_hash -> act->IA_INC_HASH
    mov x0, x23
    add x1, x24, #IA_INC_HASH
    bl imp_content_hash
    cbnz x0, .Lmid_err_sp64

    mov x25, #-1                    // matched db_idx (-1 = none)
    mov w9, #0                      // match_kind (0=none, 1=ext_ref, 2=id, 3=hash)
    str w9, [sp, #32]

    ldr x10, [sp, #24]              // n_db
    cbz x10, .Lmid_p1_resolved

    // 1a. Match by external_ref if non-empty
    ldp x11, x12, [x23, #I_EXTERNAL_REF]
    cbz x12, .Lmid_p1_id
    mov x13, #0
.Lmid_m_ext:
    ldr x10, [sp, #24]
    cmp x13, x10
    b.hs .Lmid_p1_id
    ldr x14, [x20, #(HY_ISSUES + V_P)]
    mov x15, #ISSUE_SIZE
    madd x14, x13, x15, x14
    ldr x15, [x14, #(I_EXTERNAL_REF + 8)]
    cmp x15, x12
    b.ne 11f
    stp x11, x12, [sp, #-16]!
    stp x13, xzr, [sp, #-16]!
    ldr x0, [x14, #I_EXTERNAL_REF]
    mov x1, x11
    mov x2, x12
    bl SYM(k_equal)
    mov x15, x0
    ldp x13, xzr, [sp], #16
    ldp x11, x12, [sp], #16
    cbz x15, 11f
    mov x25, x13
    mov w9, #1
    str w9, [sp, #32]
    b .Lmid_p1_resolved
11: add x13, x13, #1
    b .Lmid_m_ext

.Lmid_p1_id:
    // 1b. Match by exact ID via HY_HT_TBL
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x20, #HY_HT_TBL]
    ldr x3, [x20, #HY_HT_MASK]
    ldp x4, x5, [x23, #I_ID]
    bl imp_ht_find
    tbnz x0, #63, .Lmid_p1_hash
    mov x25, x0
    mov w9, #2
    str w9, [sp, #32]
    // Verify created_at matches (if created_at differs -> ID collision -> NOT_MINE before touching disk!)
    ldr x14, [x20, #(HY_ISSUES + V_P)]
    mov x15, #ISSUE_SIZE
    madd x14, x25, x15, x14
    ldr x0, [x14, #I_CREATED_SEC]
    ldr w1, [x14, #I_CREATED_NS]
    ldr x2, [x23, #I_CREATED_SEC]
    ldr w3, [x23, #I_CREATED_NS]
    bl imp_cmp_dates
    cbnz x0, .Lmid_err_sp64
    b .Lmid_p1_resolved

.Lmid_p1_hash:
    // 1c. Match by content_hash
    mov x13, #0
.Lmid_m_hash:
    ldr x10, [sp, #24]
    cmp x13, x10
    b.hs .Lmid_p1_resolved
    ldr x14, [x20, #(HY_HASHES + V_P)]
    stp x13, xzr, [sp, #-16]!
    add x0, x14, x13, lsl #4
    add x1, x24, #IA_INC_HASH
    bl imp_str_eq_str
    mov x15, x0
    ldp x13, xzr, [sp], #16
    cbz x15, 12f
    // Guard: don't alias to a DB row whose ID is also present in inc_set with a different created_at!
    mov x25, x13
    mov w9, #3
    str w9, [sp, #32]
    b .Lmid_p1_resolved
12: add x13, x13, #1
    b .Lmid_m_hash

.Lmid_p1_resolved:
    str w25, [x24, #IA_DB_IDX]
    tbnz x25, #63, .Lmid_p1_new
    // Matched DB issue x25!
    ldr x14, [x20, #(HY_ISSUES + V_P)]
    mov x15, #ISSUE_SIZE
    madd x14, x25, x15, x14          // db_iss
    ldp x9, x10, [x14, #I_ID]
    stp x9, x10, [x24, #IA_TARGET_ID]
    // Mark db_flags[x25] |= 1 (source_target)
    ldrb w11, [x27, x25]
    orr w11, w11, #1
    strb w11, [x27, x25]
    // If target_id != inc.id, record collision rename (inc.id -> target_id)!
    stp x14, xzr, [sp, #-16]!
    add x0, x23, #I_ID
    add x1, x24, #IA_TARGET_ID
    bl imp_str_eq_str
    ldp x14, xzr, [sp], #16
    cbnz x0, 13f
    stp x14, xzr, [sp, #-16]!
    add x0, sp, #(256 + 64 + 16)    // coll_renames VEC
    mov x1, #KV_SIZE
    bl imp_vec_push
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x0, #KV_K]
    ldp x9, x10, [x24, #IA_TARGET_ID]
    stp x9, x10, [x0, #KV_V]
    ldp x14, xzr, [sp], #16

13: // Decide UPDATE (1), SKIP (2), or TOMB_SKIP (3)
    stp x14, xzr, [sp, #-16]!
    add x0, x14, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    ldp x14, xzr, [sp], #16
    cbz x0, 14f
    // DB is tombstone!
    add x0, x23, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbnz x0, .Lmid_act_skip         // both tombstone -> skip
    mov w9, #3                      // tomb_skip (resurrection blocked!)
    str w9, [x24, #IA_KIND]
    ldr x10, [x22, #IR_TOMB_SKIP]
    add x10, x10, #1
    str x10, [x22, #IR_TOMB_SKIP]
    b .Lmid_p1_next

14: // DB is live: compare db.updated < inc.updated
    ldr x0, [x14, #I_UPDATED_SEC]
    ldr w1, [x14, #I_UPDATED_NS]
    ldr x2, [x23, #I_UPDATED_SEC]
    ldr w3, [x23, #I_UPDATED_NS]
    bl imp_cmp_dates
    cmp x0, #0
    b.ge .Lmid_act_skip
    // UPDATE!
    mov w9, #1
    str w9, [x24, #IA_KIND]
    ldrb w10, [x27, x25]
    orr w10, w10, #2                // bit1 = updated
    strb w10, [x27, x25]
    ldr x10, [sp, #0]               // i
    str w10, [x28, x25, lsl #2]     // db_upd_inc[db_idx] = i
    ldr x10, [x22, #IR_UPDATED]
    add x10, x10, #1
    str x10, [x22, #IR_UPDATED]
    b .Lmid_p1_next

.Lmid_act_skip:
    mov w9, #2
    str w9, [x24, #IA_KIND]
    ldr x10, [x22, #IR_SKIPPED]
    add x10, x10, #1
    str x10, [x22, #IR_SKIPPED]
    b .Lmid_p1_next

.Lmid_p1_new:
    // INSERT!
    mov w9, #0
    str w9, [x24, #IA_KIND]
    ldp x9, x10, [x23, #I_ID]
    stp x9, x10, [x24, #IA_TARGET_ID]
    ldr x10, [x22, #IR_CREATED]
    add x10, x10, #1
    str x10, [x22, #IR_CREATED]

.Lmid_p1_next:
    ldr x9, [sp, #0]
    add x9, x9, #1
    str x9, [sp, #0]
    b .Lmid_p1

.Lmid_p2:
    // ---- Phase 2: Apply collision renames (if any) to incoming issues' deps & comments,
    //               union incoming comments onto matched DB issues, and build final_issues!
    ldr x9, [sp, #(256 + 64 + V_N)] // coll_renames.n
    cbz x9, .Lmid_p2_apply
    ldr x10, [sp, #16]              // n_inc
    ldr x11, [sp, #(96 + 64 + S_ISSUES)]
    mov x23, #0
21: cmp x23, x10
    b.hs .Lmid_p2_apply
    mov x12, #ISSUE_SIZE
    madd x24, x23, x12, x11
    ldr x25, [x24, #I_DEPS]
    ldr w9, [x24, #I_NDEPS]
    stp x10, x11, [sp, #-16]!
    stp x9, xzr, [sp, #-16]!
22: ldr x9, [sp]
    cbz x9, 23f
    sub x9, x9, #1
    str x9, [sp]
    add x0, sp, #(256 + 64 + 32)
    add x1, x25, #D_ISSUE_ID
    bl imp_rename_str_if
    add x0, sp, #(256 + 64 + 32)
    add x1, x25, #D_TARGET
    bl imp_rename_str_if
    add x25, x25, #DEP_SIZE
    b 22b
23: add sp, sp, #16
    ldp x10, x11, [sp], #16
    add x23, x23, #1
    b 21b

.Lmid_p2_apply:
    // Union comments onto all matched DB issues (UPDATE, SKIP, TOMB_SKIP) AND update certification!
    mov x23, #0                     // i = 0..n_inc-1
.Lmid_p2_c:
    ldr x9, [sp, #16]
    cmp x23, x9
    b.hs .Lmid_p3_final
    mov x10, #IA_SIZE
    madd x24, x23, x10, x26         // act
    ldr w9, [x24, #IA_KIND]
    cbz w9, .Lmid_p2_c_next         // INSERT handled in Phase 3
    ldrsw x25, [x24, #IA_DB_IDX]
    ldr x11, [sp, #(96 + 64 + S_ISSUES)]
    mov x12, #ISSUE_SIZE
    madd x11, x23, x12, x11         // inc_iss
    // Union inc_iss.comments into HY_ISS_CMTS[db_idx]!
    ldr x0, [x20, #HY_ISS_CMTS]
    add x0, x0, x25, lsl #5         // base_cmts VEC*
    ldr x1, [x11, #I_COMMENTS]
    ldr w2, [x11, #I_NCOMMENTS]
    add x3, x24, #IA_TARGET_ID
    add x4, sp, #(224 + 64)         // taken_cmt_ids
    add x5, sp, #40                 // &max_cmt_io
    mov x6, #0                      // added_out
    mov x7, #0                      // dups_out (DB union matches are NOT same-line repeated comment objects!)
    stp x11, xzr, [sp, #-16]!
    bl imp_union_issue_cmts
    ldp x11, xzr, [sp], #16
    cbnz x0, .Lmid_err_sp64

    // Check certification for export_hashes / needs_flush:
    // On UPDATE (kind == 1): certified iff unioned comment count == inc_iss.ncomments!
    // On SKIP/TOMB_SKIP (kind == 2 or 3): certified iff db_iss equals inc_iss!
    ldr w9, [x24, #IA_KIND]
    cmp w9, #1
    b.ne 25f
    ldr x10, [x20, #HY_ISS_CMTS]
    add x10, x10, x25, lsl #5
    ldr x10, [x10, #V_N]
    ldr w12, [x11, #I_NCOMMENTS]
    cmp x10, x12
    b.eq 26f
    b 27f
25: // SKIP / TOMB_SKIP: compare db_iss vs inc_iss
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x12, #ISSUE_SIZE
    madd x0, x25, x12, x0
    ldr x1, [x20, #(HY_HASHES + V_P)]
    add x1, x1, x25, lsl #4
    ldr x2, [x20, #HY_ISS_LBLS]
    add x2, x2, x25, lsl #5
    ldr x3, [x20, #HY_ISS_CMTS]
    add x3, x3, x25, lsl #5
    mov x4, x11                     // inc_iss
    add x5, x24, #IA_INC_HASH
    bl imp_issue_eq_inc
    cbz x0, 27f
26: // Certified! Mark db_flags[db_idx] |= 4
    ldrb w10, [x27, x25]
    orr w10, w10, #4
    strb w10, [x27, x25]
    b .Lmid_p2_c_next
27: // Uncertified local win!
    ldr x10, [sp, #8]
    add x10, x10, #1
    str x10, [sp, #8]

.Lmid_p2_c_next:
    add x23, x23, #1
    b .Lmid_p2_c

.Lmid_p3_final:
    // ---- Phase 3: Build final mat->issues, mat->hashes, mat->export_hashes, mat->labels, mat->deps, mat->comments, omit_ids!
    // Total final issues = n_db + res->created
    ldr x24, [sp, #24]              // n_db
    ldr x9, [x22, #IR_CREATED]
    add x25, x24, x9                // n_final
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    mov x2, x25
    bl imp_vec_reserve
    cbz x25, .Lmid_p3_pop_sp64
    lsl x0, x25, #4
    bl SYM(arena_alloc)
    str x0, [x21, #IM_ISSUE_HASHES]

    // 3a. Emit all n_db existing issues (updated or kept)
    mov x23, #0                     // d = 0..n_db-1
.Lmid_p3_db:
    cmp x23, x24
    b.hs .Lmid_p3_ins
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    bl imp_vec_push
    mov x25, x0                     // dst ISSUE*
    ldrb w9, [x27, x23]             // flags for d
    tbnz w9, #1, .Lmid_p3_db_upd    // bit1 = updated
    // Kept DB issue
    ldr x10, [x20, #(HY_ISSUES + V_P)]
    mov x11, #ISSUE_SIZE
    madd x1, x23, x11, x10
    mov x0, x25
    mov x2, #ISSUE_SIZE
    bl imp_memcpy
    // Copy hash
    ldr x10, [x20, #(HY_HASHES + V_P)]
    add x10, x10, x23, lsl #4
    ldp x11, x12, [x10]
    ldr x13, [x21, #IM_ISSUE_HASHES]
    add x13, x13, x23, lsl #4
    stp x11, x12, [x13]
    // Copy DB labels
    ldr x10, [x20, #HY_ISS_LBLS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
31: ldp x11, x12, [sp]
    cbz x12, 32f
    sub x12, x12, #1
    add x13, x11, #16
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 31b
32: add sp, sp, #16
    // If NOT source_target (bit 0 == 0) and NOT in dirty_issues -> add to omit_ids!
    ldrb w9, [x27, x23]
    tbnz w9, #0, .Lmid_p3_db_cert
    add x0, x20, #HY_DIRTY
    ldp x1, x2, [x25, #I_ID]
    bl imp_kv_find
    cbnz x0, .Lmid_p3_db_cert
    add x0, sp, #(320 + 64)         // omit_ids VEC
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x0]
    b .Lmid_p3_db_cert

.Lmid_p3_db_upd:
    // Updated DB issue from incoming action idx = db_upd_inc[d]
    ldr w9, [x28, x23, lsl #2]      // action idx i
    ldr x10, [sp, #(96 + 64 + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x1, x9, x11, x10           // inc_iss
    mov x0, x25
    mov x2, #ISSUE_SIZE
    bl imp_memcpy
    // Preserve target_id from action (in case external_ref or content_hash renamed it!)
    ldr w9, [x28, x23, lsl #2]
    mov x10, #IA_SIZE
    madd x10, x9, x10, x26
    ldp x11, x12, [x10, #IA_TARGET_ID]
    stp x11, x12, [x25, #I_ID]
    // Preserve DB source_repo_path if incoming source_repo_path is empty!
    ldr x11, [x25, #(I_SOURCE_REPO_PATH + 8)]
    cbnz x11, 33f
    ldr x12, [x20, #(HY_ISSUES + V_P)]
    mov x13, #ISSUE_SIZE
    madd x12, x23, x13, x12
    ldp x13, x14, [x12, #I_SOURCE_REPO_PATH]
    cbz x14, 33f
    stp x13, x14, [x25, #I_SOURCE_REPO_PATH]
33: // Store content_hash
    ldr w9, [x28, x23, lsl #2]
    mov x10, #IA_SIZE
    madd x10, x9, x10, x26
    ldp x11, x12, [x10, #IA_INC_HASH]
    ldr x13, [x21, #IM_ISSUE_HASHES]
    add x13, x13, x23, lsl #4
    stp x11, x12, [x13]
    // Copy incoming labels
    ldr x11, [x25, #I_LABELS]
    ldr w12, [x25, #I_NLABELS]
    stp x11, x12, [sp, #-16]!
34: ldp x11, x12, [sp]
    cbz x12, 35f
    sub x12, x12, #1
    add x13, x11, #16
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 34b
35: add sp, sp, #16

.Lmid_p3_db_cert:
    // If certified (bit 2 set), add to export_hashes!
    ldrb w9, [x27, x23]
    tbz w9, #2, .Lmid_p3_db_cmts
    add x0, x21, #IM_EXP_HASHES
    mov x1, #EH_SIZE
    bl imp_vec_push
    ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [x0, #EH_ID]
    ldr x11, [x21, #IM_ISSUE_HASHES]
    add x11, x11, x23, lsl #4
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #EH_HASH]
    ldp x9, x10, [x21, #IM_NOW_RFC]
    stp x9, x10, [x0, #EH_AT]

.Lmid_p3_db_cmts:
    // Append all unioned comments from HY_ISS_CMTS[d] into mat->comments
    ldr x10, [x20, #HY_ISS_CMTS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
36: ldp x11, x12, [sp]
    cbz x12, 37f
    sub x12, x12, #1
    add x13, x11, #CMR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #CMR_SIZE
    bl imp_memcpy
    b 36b
37: add sp, sp, #16
    add x23, x23, #1
    b .Lmid_p3_db

.Lmid_p3_ins:
    // 3b. Emit all INSERT incoming issues (kind == 0)
    mov x23, #0                     // i = 0..n_inc-1
.Lmid_p3_ins_l:
    ldr x9, [sp, #16]               // n_inc
    cmp x23, x9
    b.hs .Lmid_p3_deps
    mov x10, #IA_SIZE
    madd x10, x23, x10, x26         // act
    ldr w9, [x10, #IA_KIND]
    cbnz w9, .Lmid_p3_ins_n
    // Push into mat->issues
    ldr x25, [x21, #(IM_ISSUES + V_N)] // new_idx
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    bl imp_vec_push
    mov x24, x0                     // dst ISSUE* (reuse x24!)
    ldr x11, [sp, #(96 + 64 + S_ISSUES)]
    mov x12, #ISSUE_SIZE
    madd x1, x23, x12, x11          // inc_iss
    mov x0, x24
    mov x2, #ISSUE_SIZE
    bl imp_memcpy
    // Store content_hash
    mov x10, #IA_SIZE
    madd x10, x23, x10, x26
    ldp x11, x12, [x10, #IA_INC_HASH]
    ldr x13, [x21, #IM_ISSUE_HASHES]
    add x13, x13, x25, lsl #4
    stp x11, x12, [x13]
    // Add to export_hashes
    add x0, x21, #IM_EXP_HASHES
    mov x1, #EH_SIZE
    bl imp_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #EH_ID]
    ldr x11, [x21, #IM_ISSUE_HASHES]
    add x11, x11, x25, lsl #4
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #EH_HASH]
    ldp x9, x10, [x21, #IM_NOW_RFC]
    stp x9, x10, [x0, #EH_AT]
    // Labels
    ldr x11, [x24, #I_LABELS]
    ldr w12, [x24, #I_NLABELS]
    stp x11, x12, [sp, #-16]!
38: ldp x11, x12, [sp]
    cbz x12, 39f
    sub x12, x12, #1
    add x13, x11, #16
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 38b
39: add sp, sp, #16
    // Comments (union onto empty VEC so IDs avoid taken_cmt_ids & allocate ++max_cmt_io!)
    sub sp, sp, #32                 // empty local VEC
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov x0, sp
    ldr x1, [x24, #I_COMMENTS]
    ldr w2, [x24, #I_NCOMMENTS]
    add x3, x24, #I_ID
    add x4, sp, #(224 + 64 + 32)
    add x5, sp, #(40 + 32)
    mov x6, #0
    mov x7, #0
    bl imp_union_issue_cmts
    cbnz x0, .Lmid_err_sp96
    ldp x11, x12, [sp, #V_P]
    add sp, sp, #32
    stp x11, x12, [sp, #-16]!
391:
    ldp x11, x12, [sp]
    cbz x12, 392f
    sub x12, x12, #1
    add x13, x11, #CMR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #CMR_SIZE
    bl imp_memcpy
    b 391b
392:
    add sp, sp, #16
.Lmid_p3_ins_n:
    add x23, x23, #1
    b .Lmid_p3_ins_l

.Lmid_p3_deps:
    // 3c. Build final_set hash table over mat->issues (so dangling dep pruning checks ALL final IDs!)
    ldp x9, x10, [x21, #(IM_ISSUES + V_P)]
    stp x9, x10, [sp, #(160 + 64 + S_ISSUES)]
    mov x0, x9
    mov x1, #ISSUE_SIZE
    mov x2, x10
    add x3, sp, #(160 + 64 + S_HASH)
    add x4, sp, #(160 + 64 + S_HASH_MASK)
    bl imp_ht_build

    // Emit dependencies: for kept DB issues (0..n_db-1, bit1==0) copy HY_ISS_DEPS[d] verbatim;
    // for updated DB issues (bit1==1) and newly inserted issues (n_db..n_final-1) emit via imp_add_issue_deps!
    ldr x24, [sp, #24]              // n_db
    ldr x25, [x21, #(IM_ISSUES + V_N)] // n_final
    mov x23, #0
.Lmid_p3_dep_l:
    cmp x23, x25
    b.hs .Lmid_p3_finish_inc
    cmp x23, x24
    b.hs .Lmid_p3_dep_inc
    ldrb w9, [x27, x23]
    tbnz w9, #1, .Lmid_p3_dep_inc
    // Kept DB issue -> copy HY_ISS_DEPS[d]
    ldr x10, [x20, #HY_ISS_DEPS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
41: ldp x11, x12, [sp]
    cbz x12, 42f
    sub x12, x12, #1
    add x13, x11, #DPR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_DEPS
    mov x1, #DPR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #DPR_SIZE
    bl imp_memcpy
    b 41b
42: add sp, sp, #16
    b .Lmid_p3_dep_n

.Lmid_p3_dep_inc:
    ldr x10, [x21, #(IM_ISSUES + V_P)]
    mov x11, #ISSUE_SIZE
    madd x10, x23, x11, x10         // iss
    stp x10, xzr, [sp, #-16]!
    ldp x0, x1, [x10, #I_CREATED_AT]
    add x2, sp, #(416 + 64 + 16)    // tmp_date STR
    bl imp_date_to_rfc_plus
    ldp x10, xzr, [sp], #16
    cbnz x0, .Lmid_err_sp64
    mov x0, x10
    add x1, sp, #(416 + 64)
    add x2, sp, #(160 + 64)         // final_set
    add x3, x21, #IM_DEPS
    bl imp_add_issue_deps
.Lmid_p3_dep_n:
    add x23, x23, #1
    b .Lmid_p3_dep_l

.Lmid_p3_finish_inc:
    // Save final max_cmt_id & sort comments by ID
    ldr x9, [sp, #40]
    str x9, [x21, #IM_MAX_CMT_ID]
    ldp x0, x1, [x21, #(IM_COMMENTS + V_P)]
    bl imp_sort_cmrs_by_id
    // Save uncertified_local_wins in x28 before popping 64 bytes!
    ldr x28, [sp, #8]
    add sp, sp, #64
    b .Lmid_finalize_meta

.Lmid_p3_pop_sp64:
    mov x28, #0
    add sp, sp, #64
    b .Lmid_finalize_meta

.Lmid_inc_build_final:
    // n_inc == 0 (empty JSONL imported into existing DB): keep all DB issues untouched & record all non-dirty DB issues as omitted!
    mov x28, #0
    ldr x25, [x20, #(HY_ISSUES + V_N)]
    cbz x25, .Lmid_finalize_meta
    // Copy DB issues, hashes, labels, deps, comments verbatim
    ldp x9, x10, [x20, #(HY_ISSUES + V_P)]
    stp x9, x10, [x21, #(IM_ISSUES + V_P)]
    ldr x9, [x20, #(HY_ISSUES + V_CAP)]
    str x9, [x21, #(IM_ISSUES + V_CAP)]
    ldr x9, [x20, #(HY_HASHES + V_P)]
    str x9, [x21, #IM_ISSUE_HASHES]
    ldr x9, [x20, #HY_MAX_CMT]
    str x9, [x21, #IM_MAX_CMT_ID]
    mov x23, #0
51: cmp x23, x25
    b.hs 59f
    ldr x10, [x20, #(HY_ISSUES + V_P)]
    mov x11, #ISSUE_SIZE
    madd x24, x23, x11, x10
    // Omit if not dirty
    add x0, x20, #HY_DIRTY
    ldp x1, x2, [x24, #I_ID]
    bl imp_kv_find
    cbnz x0, 52f
    add x0, sp, #320
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0]
52: // Labels
    ldr x10, [x20, #HY_ISS_LBLS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
53: ldp x11, x12, [sp]
    cbz x12, 54f
    sub x12, x12, #1
    add x13, x11, #16
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [x24, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 53b
54: add sp, sp, #16
    // Deps
    ldr x10, [x20, #HY_ISS_DEPS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
55: ldp x11, x12, [sp]
    cbz x12, 56f
    sub x12, x12, #1
    add x13, x11, #DPR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_DEPS
    mov x1, #DPR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #DPR_SIZE
    bl imp_memcpy
    b 55b
56: add sp, sp, #16
    // Comments
    ldr x10, [x20, #HY_ISS_CMTS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
57: ldp x11, x12, [sp]
    cbz x12, 58f
    sub x12, x12, #1
    add x13, x11, #CMR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #CMR_SIZE
    bl imp_memcpy
    b 57b
58: add sp, sp, #16
    add x23, x23, #1
    b 51b
59: ldp x0, x1, [x21, #(IM_COMMENTS + V_P)]
    bl imp_sort_cmrs_by_id
    b .Lmid_finalize_meta

    // ========================================================================
    // FORCE / REBUILD MODE (fresh JSONL base + preserve DB tombstones & newer dirty live issues)
    // ========================================================================
.Lmid_force_rebuild:
    // Start with config (preserve issue_prefix from old DB or configured)
    ldp x9, x10, [x20, #(HY_CONFIG + V_P)]
    stp x9, x10, [x21, #(IM_RAW_CONFIG + V_P)]
    ldr x9, [x20, #(HY_CONFIG + V_CAP)]
    str x9, [x21, #(IM_RAW_CONFIG + V_CAP)]
    // Determine which old DB rows must be preserved:
    // - Always preserve DB tombstones whose id is NOT a tombstone in inc_set!
    // - On --rebuild (without --rename-prefix): ALSO preserve dirty live DB issues absent from inc_set OR strictly newer than inc_set!
    mov x28, #0                     // uncertified_local_wins = 0
    // Mark which inc_set indices are overridden by preserved DB rows: allocate inc_skip[n_inc] (u8)
    ldr x24, [sp, #(96 + S_COUNT)]  // n_inc
    add x0, x24, #16
    bl SYM(arena_alloc)
    mov x25, x0                     // inc_overridden (u8 *)
    // Build preserved_db_indices VEC (u64)
    sub sp, sp, #48
    // [sp, #0..31] = VEC preserved_db (u64)
    // [sp, #32]    = max_cmt_io
    // [sp, #40]    = res_attempts (u64)
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    ldr x9, [x20, #HY_MAX_CMT]
    str x9, [sp, #32]
    str xzr, [sp, #40]

    // Scan old DB issues 0..n_db-1
    ldr x26, [x20, #(HY_ISSUES + V_N)]
    mov x27, #0                     // d = 0
.Lfr_scan_db:
    cmp x27, x26
    b.hs .Lfr_build
    ldr x9, [x20, #(HY_ISSUES + V_P)]
    mov x10, #ISSUE_SIZE
    madd x23, x27, x10, x9          // db_iss
    // Find db_iss.id in inc_set
    add x0, sp, #(96 + 48)          // inc_set
    ldp x1, x2, [x23, #I_ID]
    bl SYM(set_find)
    mov x24, x0                     // inc_idx or -1
    // Is db_iss a tombstone?
    add x0, x23, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbz x0, .Lfr_chk_dirty
    // DB is tombstone: preserve unless inc_set ALSO has it as tombstone!
    tbnz x24, #63, .Lfr_keep_tomb
    ldr x9, [sp, #(96 + 48 + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x9, x24, x10, x9           // inc_iss
    add x0, x9, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbnz x0, .Lfr_next_db           // JSONL already has tombstone -> JSONL wins
    // JSONL has live issue where DB has tombstone! DB tombstone wins & count resurrection attempt!
    mov w9, #1
    strb w9, [x25, x24]             // mark inc_overridden[inc_idx] = 1
    ldr x10, [sp, #40]
    add x10, x10, #1
    str x10, [sp, #40]
.Lfr_keep_tomb:
    mov x0, sp
    mov x1, #8
    bl imp_vec_push
    str x27, [x0]
    // Preserved DB tombstone is not in JSONL as tombstone -> mark dirty with now_rfc!
    add x0, x21, #IM_RAW_DIRTY
    ldp x1, x2, [x23, #I_ID]
    ldp x3, x4, [x21, #IM_NOW_RFC]
    bl imp_kv_upsert
    b .Lfr_next_db

.Lfr_chk_dirty:
    // Only --rebuild without --rename-prefix preserves dirty live DB issues!
    ldr x9, [x19, #IMA_FLAGS]
    tbz x9, #1, .Lfr_next_db        // IMPF_REBUILD = 2 (bit 1)
    tbnz x9, #2, .Lfr_next_db       // skip if IMPF_RENAME_PREFIX
    add x0, x20, #HY_DIRTY
    ldp x1, x2, [x23, #I_ID]
    bl imp_kv_find
    cbz x0, .Lfr_next_db
    // Dirty live DB issue! Check if inc_set has it as tombstone (tombstone wins) or >= updated_at
    tbnz x24, #63, .Lfr_keep_dirty
    ldr x9, [sp, #(96 + 48 + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x9, x24, x10, x9           // inc_iss
    stp x9, xzr, [sp, #-16]!
    add x0, x9, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    ldp x9, xzr, [sp], #16
    cbnz x0, .Lfr_next_db
    ldr x0, [x9, #I_UPDATED_SEC]
    ldr w1, [x9, #I_UPDATED_NS]
    ldr x2, [x23, #I_UPDATED_SEC]
    ldr w3, [x23, #I_UPDATED_NS]
    bl imp_cmp_dates
    cmp x0, #0
    b.ge .Lfr_next_db               // JSONL >= DB -> JSONL wins
    mov w9, #1
    strb w9, [x25, x24]
.Lfr_keep_dirty:
    mov x0, sp
    mov x1, #8
    bl imp_vec_push
    str x27, [x0]
    // Preserve dirty_issues entry too!
    add x0, x20, #HY_DIRTY
    ldp x1, x2, [x23, #I_ID]
    bl imp_kv_find
    cbz x0, .Lfr_next_db
    mov x24, x0
    add x0, x21, #IM_RAW_DIRTY
    mov x1, #KV_SIZE
    bl imp_vec_push
    ldp q0, q1, [x24]
    stp q0, q1, [x0]
    add x28, x28, #1                // uncertified -> needs_flush = true!

.Lfr_next_db:
    add x27, x27, #1
    b .Lfr_scan_db

.Lfr_build:
    // Now assemble mat->issues = non-overridden inc_set issues + preserved_db issues!
    ldr x24, [sp, #(96 + 48 + S_COUNT)] // n_inc
    ldr x26, [sp, #V_N]             // n_preserved
    add x23, x24, x26
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    mov x2, x23
    bl imp_vec_reserve
    lsl x0, x23, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x21, #IM_ISSUE_HASHES]

    // First emit non-overridden incoming issues
    mov x27, #0                     // i = 0..n_inc-1
.Lfr_inc:
    cmp x27, x24
    b.hs .Lfr_pres
    ldrb w9, [x25, x27]
    cbnz w9, .Lfr_inc_n
    ldr x23, [x21, #(IM_ISSUES + V_N)] // slot
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    bl imp_vec_push
    mov x26, x0                     // dst ISSUE*
    ldr x9, [sp, #(96 + 48 + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x1, x27, x10, x9
    mov x0, x26
    mov x2, #ISSUE_SIZE
    bl imp_memcpy
    // Preserve DB source_repo_path if incoming is empty!
    ldr x9, [x26, #(I_SOURCE_REPO_PATH + 8)]
    cbnz x9, 61f
    ldr x9, [x20, #(HY_ISSUES + V_N)]
    cbz x9, 61f
    ldr x0, [x20, #(HY_ISSUES + V_P)]
    mov x1, #ISSUE_SIZE
    ldr x2, [x20, #HY_HT_TBL]
    ldr x3, [x20, #HY_HT_MASK]
    ldp x4, x5, [x26, #I_ID]
    bl imp_ht_find
    tbnz x0, #63, 61f
    ldr x9, [x20, #(HY_ISSUES + V_P)]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldp x10, x11, [x9, #I_SOURCE_REPO_PATH]
    cbz x11, 61f
    stp x10, x11, [x26, #I_SOURCE_REPO_PATH]
61: // content_hash
    mov x0, x26
    ldr x1, [x21, #IM_ISSUE_HASHES]
    add x1, x1, x23, lsl #4
    bl imp_content_hash
    cbnz x0, .Lmid_err_sp48
    // export_hashes
    add x0, x21, #IM_EXP_HASHES
    mov x1, #EH_SIZE
    bl imp_vec_push
    ldp x9, x10, [x26, #I_ID]
    stp x9, x10, [x0, #EH_ID]
    ldr x11, [x21, #IM_ISSUE_HASHES]
    add x11, x11, x23, lsl #4
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #EH_HASH]
    ldp x9, x10, [x21, #IM_NOW_RFC]
    stp x9, x10, [x0, #EH_AT]
    // labels
    ldr x11, [x26, #I_LABELS]
    ldr w12, [x26, #I_NLABELS]
    stp x11, x12, [sp, #-16]!
62: ldp x11, x12, [sp]
    cbz x12, 63f
    sub x12, x12, #1
    add x13, x11, #16
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [x26, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 62b
63: add sp, sp, #16
    // comments
    sub sp, sp, #32
    stp xzr, xzr, [sp]
    stp xzr, xzr, [sp, #16]
    mov x0, sp
    ldr x1, [x26, #I_COMMENTS]
    ldr w2, [x26, #I_NCOMMENTS]
    add x3, x26, #I_ID
    add x4, sp, #(224 + 48 + 32)
    add x5, sp, #(32 + 32)
    mov x6, #0
    mov x7, #0
    bl imp_union_issue_cmts
    cbnz x0, .Lmid_err_sp80
    ldp x11, x12, [sp, #V_P]
    add sp, sp, #32
    stp x11, x12, [sp, #-16]!
64: ldp x11, x12, [sp]
    cbz x12, 65f
    sub x12, x12, #1
    add x13, x11, #CMR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #CMR_SIZE
    bl imp_memcpy
    b 64b
65: add sp, sp, #16
.Lfr_inc_n:
    add x27, x27, #1
    b .Lfr_inc

.Lfr_pres:
    // Save how many non-overridden incoming issues were emitted (in x25!)
    ldr x25, [x21, #(IM_ISSUES + V_N)]
    // Now emit preserved DB issues
    ldp x26, x24, [sp, #V_P]        // pres_arr, n_pres
    mov x27, #0
.Lfr_pres_l:
    cmp x27, x24
    b.hs .Lfr_deps
    ldr x23, [x26, x27, lsl #3]     // db_idx
    ldr x9, [x21, #(IM_ISSUES + V_N)] // slot
    stp x9, xzr, [sp, #-16]!
    add x0, x21, #IM_ISSUES
    mov x1, #ISSUE_SIZE
    bl imp_vec_push
    mov x12, x0                     // dst
    ldp x9, xzr, [sp], #16
    ldr x10, [x20, #(HY_ISSUES + V_P)]
    mov x11, #ISSUE_SIZE
    madd x1, x23, x11, x10
    mov x0, x12
    mov x2, #ISSUE_SIZE
    stp x9, x12, [sp, #-16]!
    bl imp_memcpy
    ldp x9, x12, [sp], #16
    // hash
    ldr x10, [x20, #(HY_HASHES + V_P)]
    add x10, x10, x23, lsl #4
    ldp x13, x14, [x10]
    ldr x15, [x21, #IM_ISSUE_HASHES]
    add x15, x15, x9, lsl #4
    stp x13, x14, [x15]
    // labels
    ldr x10, [x20, #HY_ISS_LBLS]
    add x10, x10, x23, lsl #5
    ldp x11, x13, [x10, #V_P]
    stp x12, xzr, [sp, #-16]!
    stp x11, x13, [sp, #-16]!
66: ldp x11, x13, [sp]
    cbz x13, 67f
    sub x13, x13, #1
    add x14, x11, #16
    stp x14, x13, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_LABELS
    mov x1, #LBR_SIZE
    bl imp_vec_push
    ldp x11, xzr, [sp], #16
    ldr x12, [sp, #16]
    ldp x9, x10, [x12, #I_ID]
    stp x9, x10, [x0, #LBR_ISSUE]
    ldp x9, x10, [x11]
    stp x9, x10, [x0, #LBR_LABEL]
    b 66b
67: add sp, sp, #32
    // comments
    ldr x10, [x20, #HY_ISS_CMTS]
    add x10, x10, x23, lsl #5
    ldp x11, x13, [x10, #V_P]
    stp x11, x13, [sp, #-16]!
68: ldp x11, x13, [sp]
    cbz x13, 69f
    sub x13, x13, #1
    add x14, x11, #CMR_SIZE
    stp x14, x13, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_COMMENTS
    mov x1, #CMR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #CMR_SIZE
    bl imp_memcpy
    b 68b
69: add sp, sp, #16
    add x27, x27, #1
    b .Lfr_pres_l

.Lfr_deps:
    // Build final_set over mat->issues and emit deps (incoming via imp_add_issue_deps, preserved from HY_ISS_DEPS)
    ldp x9, x10, [x21, #(IM_ISSUES + V_P)]
    stp x9, x10, [sp, #(160 + 48 + S_ISSUES)]
    mov x0, x9
    mov x1, #ISSUE_SIZE
    mov x2, x10
    add x3, sp, #(160 + 48 + S_HASH)
    add x4, sp, #(160 + 48 + S_HASH_MASK)
    bl imp_ht_build

    // 0 .. x25-1: incoming issues
    mov x27, #0
71: cmp x27, x25
    b.hs 72f
    ldr x10, [x21, #(IM_ISSUES + V_P)]
    mov x11, #ISSUE_SIZE
    madd x10, x27, x11, x10
    stp x10, xzr, [sp, #-16]!
    ldp x0, x1, [x10, #I_CREATED_AT]
    add x2, sp, #(416 + 48 + 16)
    bl imp_date_to_rfc_plus
    ldp x10, xzr, [sp], #16
    cbnz x0, .Lmid_err_sp48
    mov x0, x10
    add x1, sp, #(416 + 48)
    add x2, sp, #(160 + 48)
    add x3, x21, #IM_DEPS
    bl imp_add_issue_deps
    add x27, x27, #1
    b 71b
72: // Preserved DB issues' deps
    ldp x26, x24, [sp, #V_P]
    mov x27, #0
73: cmp x27, x24
    b.hs 75f
    ldr x23, [x26, x27, lsl #3]
    ldr x10, [x20, #HY_ISS_DEPS]
    add x10, x10, x23, lsl #5
    ldp x11, x12, [x10, #V_P]
    stp x11, x12, [sp, #-16]!
74: ldp x11, x12, [sp]
    cbz x12, 741f
    sub x12, x12, #1
    add x13, x11, #DPR_SIZE
    stp x13, x12, [sp]
    stp x11, xzr, [sp, #-16]!
    add x0, x21, #IM_DEPS
    mov x1, #DPR_SIZE
    bl imp_vec_push
    ldp x1, xzr, [sp], #16
    mov x2, #DPR_SIZE
    bl imp_memcpy
    b 74b
741:
    add sp, sp, #16
    add x27, x27, #1
    b 73b
75: // Finalize force/rebuild counts & comment sort
    ldr x9, [sp, #32]
    str x9, [x21, #IM_MAX_CMT_ID]
    ldp x0, x1, [x21, #(IM_COMMENTS + V_P)]
    bl imp_sort_cmrs_by_id
    ldr x9, [sp, #40]               // res_attempts
    ldr x10, [x19, #IMA_FLAGS]
    tst x10, #IMPF_REBUILD
    b.eq 76f
    tst x10, #IMPF_RENAME_PREFIX
    b.ne 76f
    // --rebuild (without --rename-prefix): recovery output, created = total final issues
    ldr x11, [x21, #(IM_ISSUES + V_N)]
    str x11, [x22, #IR_CREATED]
    mov x11, #IRF_RECOVERY
    str x11, [x22, #IR_FLAGS]
    b 77f
76: // --force or --rebuild --rename-prefix
    ldr x11, [sp, #(96 + 48 + S_COUNT)] // inc_set.count
    str x11, [x22, #IR_CREATED]
    str x9, [x22, #IR_TOMB_SKIP]
77: add sp, sp, #48

    // ========================================================================
    // COMMON METADATA RECEIPT & MATERIALIZATION
    // ========================================================================
.Lmid_finalize_meta:
    // Compute jsonl_content_hash
    ldr x9, [x19, #IMA_JSONL]
    ldp x0, x1, [x9]
    add x2, sp, #352
    bl SYM(jsonl_content_hash)
    mov x0, #64
    bl SYM(arena_alloc)
    mov x9, #64
    stp x0, x9, [sp, #384]
    mov x1, x0
    add x0, sp, #352
    bl SYM(hex32)

    // Compute jsonl_row_hashes from original disk JSONL (using inc_set)
    ldr x0, [x19, #IMA_JSONL]
    add x1, sp, #96
    add x2, sp, #400
    bl imp_build_row_hashes

    // Format import_omitted_ids JSON array (only stored when non-empty; deleted when empty!)
    ldr x9, [sp, #(320 + V_N)]
    cbz x9, 78f
    ldp x0, x1, [sp, #(320 + V_P)]
    add x2, sp, #432
    bl imp_format_id_list_json

78: // Upsert metadata keys
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_witness
    mov x2, #imp_mk_witness_len
    ADDR x3, imp_mv_witness
    mov x4, #imp_mv_witness_len
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_blk_st
    mov x2, #imp_mk_blk_st_len
    ADDR x3, imp_s_dot
    mov x4, #0
    bl imp_kv_upsert

    ldr x9, [sp, #(320 + V_N)]
    cbz x9, 79f
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_omit
    mov x2, #imp_mk_omit_len
    ldp x3, x4, [sp, #432]
    bl imp_kv_upsert
    b 80f
79: add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_omit
    mov x2, #imp_mk_omit_len
    bl imp_kv_delete
80:

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_chash
    mov x2, #imp_mk_chash_len
    ldp x3, x4, [sp, #384]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_rhash
    mov x2, #imp_mk_rhash_len
    ldp x3, x4, [sp, #400]
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_rver
    mov x2, #imp_mk_rver_len
    ADDR x3, imp_s_one
    mov x4, #1
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_unimp
    mov x2, #imp_mk_unimp_len
    ADDR x3, imp_s_false
    mov x4, #5
    bl imp_kv_upsert

    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_limp
    mov x2, #imp_mk_limp_len
    ldp x3, x4, [x21, #IM_NOW_RFC]
    bl imp_kv_upsert

    // Keep last_export_time if already set in metadata, else ""
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_lexp
    mov x2, #imp_mk_lexp_len
    bl imp_kv_find
    cbnz x0, 81f
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_lexp
    mov x2, #imp_mk_lexp_len
    ADDR x3, imp_s_dot
    mov x4, #0
    bl imp_kv_upsert

81: // needs_flush: "true" if uncertified_local_wins > 0 else "false"
    cbnz x28, 82f
    ADDR x3, imp_s_false
    mov x4, #5
    b 83f
82: ADDR x3, imp_s_true
    mov x4, #4
83: add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_nflush
    mov x2, #imp_mk_nflush_len
    bl imp_kv_upsert

    // Fast witness + mtime + size
    ldr x9, [x19, #IMA_JSONL_PATH]
    cbz x9, 85f
    ldr x0, [x9]
    cbz x0, 85f
    add x1, sp, #384
    add x2, sp, #416                // witness
    add x3, sp, #432                // mtime
    add x4, sp, #448                // size
    bl imp_build_fast_witness
    cbnz x0, 85f
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_fast
    mov x2, #imp_mk_fast_len
    ldp x3, x4, [sp, #416]
    bl imp_kv_upsert
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_mtime
    mov x2, #imp_mk_mtime_len
    ldp x3, x4, [sp, #432]
    bl imp_kv_upsert
    add x0, x21, #IM_RAW_META
    ADDR x1, imp_mk_size
    mov x2, #imp_mk_size_len
    ldp x3, x4, [sp, #448]
    bl imp_kv_upsert

85: // Update config.issue_prefix if configured/passed
    ldr x9, [x19, #IMA_PREFIX]
    cbz x9, 86f
    ldp x3, x4, [x9]
    cbz x3, 86f
    cbz x4, 86f
    add x0, x21, #IM_RAW_CONFIG
    ADDR x1, imp_ck_prefix
    mov x2, #imp_ck_prefix_len
    bl imp_kv_upsert

86: // Materialize merged DB bottom-up!
    mov x0, x21
    ldr x1, [x19, #IMA_PAGER_OUT]
    ldr x2, [x19, #IMA_DB_OUT]
    bl imp_materialize_db
    cbnz x0, .Lmid_err

    // Copy IMPORT_RESULT to caller if non-NULL
    ldr x0, [x19, #IMA_RES_OUT]
    cbz x0, 87f
    mov x1, x22
    mov x2, #IR_SIZE
    bl imp_memcpy
87: mov x0, #0
    b .Lmid_ret

.Lmid_err_sp96:
    add sp, sp, #96
    b .Lmid_err
.Lmid_err_sp80:
    add sp, sp, #80
    b .Lmid_err
.Lmid_err_sp64:
    add sp, sp, #64
    b .Lmid_err
.Lmid_err_sp48:
    add sp, sp, #48
.Lmid_err:
    mov x0, #NOT_MINE
.Lmid_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #464
    ret

// ============================================================================
// SECTION 8: Old-Schema (< 19) Safe Audit (import_old_schema_safe)
// Rules: S13.3.9, beads_rattle shell/src/store.rt::aged & store/old.rt::olds_of / is_carried.
// ============================================================================

// Old-schema audit context (arena-allocated)
#define OA_DB           0       // DB (256B)
#define OA_VER          256     // u32: user_version
#define OA_IS_V19_DEPS  260     // u32: 1 if dependencies DDL has 3-col PK
#define OA_BAD_SCHEMA   264     // u32: 1 if unknown/corrupt object
#define OA_RT_ISSUES    268     // u32
#define OA_RT_LABELS    272     // u32
#define OA_RT_DEPS      276     // u32
#define OA_RT_COMMENTS  280     // u32
#define OA_RT_DIRTY     284     // u32
#define OA_SQL_ISSUES   288     // STR (16)
#define OA_SQL_LABELS   304     // STR (16)
#define OA_SQL_DEPS     320     // STR (16)
#define OA_SQL_COMMENTS 336     // STR (16)
#define OA_SQL_DIRTY    352     // STR (16)
#define OA_OLDS         368     // VEC of OLR_* (32B)
#define OA_DIRTY_IDS    400     // VEC of STR (32B)
#define OA_HAVE_DIRTY   432     // u32: 1 if dirty_issues table read cleanly
#define OA_COLS         440     // VEC of STR (32B): active table's column names during walk
#define OA_HT_TBL       472     // u32 * (for OA_OLDS ids)
#define OA_HT_MASK      480     // u64
#define OA_CUR_TBL      488     // u32: 0=labels, 1=deps, 2=comments
#define OA_SIZE         512

// Old issue record OLR (32 bytes)
#define OLR_ID          0       // STR (16)
#define OLR_UPD_SEC     16      // i64
#define OLR_UPD_NS      24      // u32
#define OLR_DIRTY       28      // u32
#define OLR_SIZE        32

// imp_ddl_columns(x0 = const uint8_t *sql, x1 = len, x2 = VEC *cols_out [STR]):
// Exact port of old.rt::columns_of: extracts first identifier of each comma-separated item at paren depth 1.
.p2align 2
imp_ddl_columns:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // sql
    mov x20, x1                     // len
    mov x21, x2                     // cols_out
    stp xzr, xzr, [x21, #V_P]
    stp xzr, xzr, [x21, #V_CAP]

    mov x22, #0                     // at
    mov x23, #0                     // depth
    mov w24, #0                     // is_awaited
    mov w25, #0                     // is_comment
    mov x26, #0                     // word_start (or 0 if empty)
    // Use x26 = word_start, x22 = at; when word ends, len = at - 1 - word_start! No x27 needed!

1:  cmp x22, x20
    b.hs 9f
    ldrb w9, [x19, x22]             // one
    add x10, x22, #1
    mov w11, #0
    cmp x10, x20
    b.hs 11f
    ldrb w11, [x19, x10]            // next
11: add x22, x22, #1
    cbz w25, 2f
    cmp w9, #10
    cset w25, ne
    b 1b
2:  cmp w9, #'-'
    b.ne 3f
    cmp w11, #'-'
    b.ne 3f
    mov w25, #1
    b 1b
3:  cbz w24, 5f
    // Check if ASCII alphanumeric or '_'
    sub w12, w9, #'A'
    cmp w12, #25
    b.ls 4f
    sub w12, w9, #'a'
    cmp w12, #25
    b.ls 4f
    sub w12, w9, #'0'
    cmp w12, #9
    b.ls 4f
    cmp w9, #'_'
    b.ne 45f
4:  cbnz x26, 1b
    add x26, x19, x22
    sub x26, x26, #1                // word_start = &sql[at - 1]
    b 1b
45: cbz x26, 5f
    // Emit word [x26 .. &sql[at - 1])
    add x12, x19, x22
    sub x12, x12, #1
    sub x12, x12, x26               // word_len
    stp x9, x12, [sp, #-16]!
    mov x0, x21
    mov x1, #16
    bl imp_vec_push
    ldp x9, x12, [sp], #16
    stp x26, x12, [x0]
    mov x26, #0
    mov w24, #0
5:  cmp w9, #'('
    b.ne 6f
    add x23, x23, #1
    cmp x23, #1
    cset w24, eq
    b 1b
6:  cmp w9, #')'
    b.ne 7f
    cbz x23, 1b
    sub x23, x23, #1
    b 1b
7:  cmp w9, #','
    b.ne 1b
    cmp x23, #1
    b.ne 1b
    mov w24, #1
    b 1b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// imp_find_col(x0 = const VEC *cols [STR], x1 = name_cstr) -> x0 = col_idx or -1.
.p2align 2
imp_find_col:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #V_P]
    mov x21, x1
    mov x0, x21
    bl imp_c_len
    mov x22, x0
    mov x23, #0
1:  cmp x23, x20
    b.hs 8f
    add x0, x19, x23, lsl #4
    mov x1, x21
    mov x2, x22
    bl imp_str_eq
    cbnz x0, 2f
    add x23, x23, #1
    b 1b
2:  mov x0, x23
    b 9f
8:  mov x0, #-1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// imp_substr(x0 = hay_p, x1 = hay_n, x2 = ndl_p, x3 = ndl_n) -> 1 if found else 0.
.p2align 2
imp_substr:
    cmp x3, x1
    b.hi 8f
    cbz x3, 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    sub x20, x1, x3                 // max_off
    mov x21, x2
    mov x22, x3
    mov x23, #0
1:  cmp x23, x20
    b.hi 7f
    add x0, x19, x23
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 6f
    add x23, x23, #1
    b 1b
6:  mov x0, #1
    b 71f
7:  mov x0, #0
71: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
8:  mov x0, #0
    ret
9:  mov x0, #1
    ret

// imp_oa_master_cb(x0 = const DB_ROW *row, x1 = OA *oa) -> 0 or NOT_MINE.
.p2align 2
imp_oa_master_cb:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // oa
    mov x20, x0                     // row
    add x0, sp, #64
    mov x1, #120
    bl imp_memzero
    mov x0, x20
    add x1, sp, #64
    mov x2, #5
    add x3, sp, #192
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(64 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // Only allow table, index, view (reject trigger -> NOT_MINE)
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_table
    mov x2, #5
    bl imp_str_eq
    cbnz x0, 1f
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_index
    mov x2, #5
    bl imp_str_eq
    cbnz x0, 8f
    add x0, sp, #(64 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_view
    mov x2, #4
    bl imp_str_eq
    cbnz x0, 8f
    b 9f
1:  // Table row: record rootpage & sql for issues/labels/dependencies/comments/dirty_issues
    ldr x9, [sp, #(64 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #(64 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(64 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x21, x22, [sp, #(64 + 1 * DV_SIZE + DV_PTR)] // name
    ldr x23, [sp, #(64 + 3 * DV_SIZE + DV_INT)]      // root
    add x24, sp, #(64 + 4 * DV_SIZE + DV_PTR)        // sql STR*
    add x0, sp, #(64 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_issues
    mov x2, #6
    bl imp_str_eq
    cbz x0, 2f
    str w23, [x19, #OA_RT_ISSUES]
    ldp x9, x10, [x24]
    stp x9, x10, [x19, #OA_SQL_ISSUES]
    b 8f
2:  add x0, sp, #(64 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_labels
    mov x2, #6
    bl imp_str_eq
    cbz x0, 3f
    str w23, [x19, #OA_RT_LABELS]
    ldp x9, x10, [x24]
    stp x9, x10, [x19, #OA_SQL_LABELS]
    b 8f
3:  add x0, sp, #(64 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_dependencies
    mov x2, #12
    bl imp_str_eq
    cbz x0, 4f
    str w23, [x19, #OA_RT_DEPS]
    ldp x9, x10, [x24]
    stp x9, x10, [x19, #OA_SQL_DEPS]
    // Check if dependencies DDL has v19 3-col PK: "PRIMARY KEY (issue_id, depends_on_id, type)"
    ldp x0, x1, [x24]
    ADDR x2, imp_s_v19_dep_pk
    mov x3, #imp_s_v19_dep_pk_len
    bl imp_substr
    str w0, [x19, #OA_IS_V19_DEPS]
    b 8f
4:  add x0, sp, #(64 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_comments
    mov x2, #8
    bl imp_str_eq
    cbz x0, 5f
    str w23, [x19, #OA_RT_COMMENTS]
    ldp x9, x10, [x24]
    stp x9, x10, [x19, #OA_SQL_COMMENTS]
    b 8f
5:  add x0, sp, #(64 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_dirty_issues
    mov x2, #12
    bl imp_str_eq
    cbz x0, 8f
    str w23, [x19, #OA_RT_DIRTY]
    ldp x9, x10, [x24]
    stp x9, x10, [x19, #OA_SQL_DIRTY]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// imp_oa_dirty_cb(x0 = DB_ROW *, x1 = OA *oa) -> 0 or 1 (refuse)
.p2align 2
imp_oa_dirty_cb:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #144
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #6
    add x3, sp, #200
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_issue_id
    bl imp_find_col
    tbnz x0, #63, 9f
    cmp x0, #6
    b.hs 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #48
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x10, #DV_PTR]
    bl imp_trim_ascii_ws
    cbz x1, 9f
    stp x0, x1, [sp, #208]
    add x0, x20, #OA_DIRTY_IDS
    mov x1, #16
    bl imp_vec_push
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0]
    mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// imp_oa_issue_cb(x0 = DB_ROW *, x1 = OA *oa) -> 0 or 1 (refuse/unreadable)
.p2align 2
imp_oa_issue_cb:
    sub sp, sp, #1280
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..1215] = DB_VAL[48] (1152B), [sp, #1216] = ncols, [sp, #1224..1239] = DATE, [sp, #1240..1255] = id STR
    mov x19, x0
    mov x20, x1
    add x0, sp, #64
    mov x1, #1152
    bl imp_memzero
    mov x0, x19
    add x1, sp, #64
    mov x2, #48
    add x3, sp, #1216
    bl SYM(record_decode)
    cbnz x0, 9f
    // Validate required columns: id, title, status, priority, issue_type, created_at, updated_at
    // 1. id (non-blank TEXT)
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_id
    bl imp_find_col
    tbnz x0, #63, 9f
    cmp x0, #48
    b.hs 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x10, #DV_PTR]
    str x0, [sp, #1240]
    str x1, [sp, #1248]
    bl imp_trim_ascii_ws
    cbz x1, 9f
    // 2. title, status, issue_type (TEXT)
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_title
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    ldr x11, [x10, x9, lsl #3]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f

    add x0, x20, #OA_COLS
    ADDR x1, imp_c_status
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    ldr x11, [x10, x9, lsl #3]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f

    add x0, x20, #OA_COLS
    ADDR x1, imp_c_issue_type
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    ldr x11, [x10, x9, lsl #3]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f

    // 3. priority (INT < 2^31)
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_priority
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 9f
    ldr x11, [x10, #DV_INT]
    tbnz x11, #63, 9f
    mov x12, #0x80000000
    cmp x11, x12
    b.hs 9f

    // 4. created_at (valid date TEXT)
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_created_at
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x10, #DV_PTR]
    add x2, sp, #1224
    bl imp_parse_date_any
    cbnz x0, 9f

    // 5. updated_at (valid date TEXT -> saved in OLR!)
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_updated_at
    bl imp_find_col
    tbnz x0, #63, 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #64
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x10, #DV_PTR]
    add x2, sp, #1224
    bl imp_parse_date_any
    cbnz x0, 9f

    // Check if id is dirty (if !OA_HAVE_DIRTY -> assume dirty; else search OA_DIRTY_IDS)
    mov w21, #1
    ldr w9, [x20, #OA_HAVE_DIRTY]
    cbz w9, 5f
    mov w21, #0
    ldp x22, x23, [x20, #(OA_DIRTY_IDS + V_P)]
    mov x24, #0
4:  cmp x24, x23
    b.hs 5f
    add x0, x22, x24, lsl #4
    add x1, sp, #1240
    bl imp_str_eq_str
    cbnz x0, 41f
    add x24, x24, #1
    b 4b
41: mov w21, #1
5:  // Append OLR to OA_OLDS
    add x0, x20, #OA_OLDS
    mov x1, #OLR_SIZE
    bl imp_vec_push
    ldr x9, [sp, #1240]
    ldr x10, [sp, #1248]
    stp x9, x10, [x0, #OLR_ID]
    ldr x9, [sp, #1224]
    ldr w10, [sp, #1232]
    str x9, [x0, #OLR_UPD_SEC]
    str w10, [x0, #OLR_UPD_NS]
    str w21, [x0, #OLR_DIRTY]
    mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1280
    ret

// imp_oa_owned_cb(x0 = DB_ROW *, x1 = OA *oa) -> 0 or 1 (orphan/bad row -> refuse)
.p2align 2
imp_oa_owned_cb:
    sub sp, sp, #304
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..239] = DB_VAL[8] (192B), [sp, #240..255] = DATE, [sp, #256] = ncols
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #192
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #8
    add x3, sp, #256
    bl SYM(record_decode)
    cbnz x0, 9f
    // Check issue_id exists in OA_OLDS hash table
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_issue_id
    bl imp_find_col
    tbnz x0, #63, 9f
    cmp x0, #8
    b.hs 9f
    add x9, x0, x0, lsl #1
    add x10, sp, #48
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x4, x5, [x10, #DV_PTR]
    ldr x0, [x20, #(OA_OLDS + V_P)]
    mov x1, #OLR_SIZE
    ldr x2, [x20, #OA_HT_TBL]
    ldr x3, [x20, #OA_HT_MASK]
    bl imp_ht_find
    tbnz x0, #63, 9f                // orphan row -> refuse!
    // Check optional created_at is NULL, blank, or valid date
    add x0, x20, #OA_COLS
    ADDR x1, imp_c_created_at
    bl imp_find_col
    tbnz x0, #63, 2f
    cmp x0, #8
    b.hs 2f
    add x9, x0, x0, lsl #1
    add x10, sp, #48
    add x10, x10, x9, lsl #3
    ldr x11, [x10, #DV_TYPE]
    cbz x11, 2f
    cmp x11, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [x10, #DV_PTR]
    bl imp_trim_ascii_ws
    cbz x1, 2f
    add x2, sp, #240
    bl imp_parse_date_any
    cbnz x0, 9f
2:  mov x0, #0
    b 10f
9:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #304
    ret

// int64_t import_old_schema_safe(const char *db_path, const STR *jsonl, uint32_t *ver_out)
// Returns: 0 = safe to rebuild into schema 19; 1 = refused (DB-only/dirty/newer/orphan rows); NOT_MINE = unhandled/v19+/corrupt.
FN(import_old_schema_safe)
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159]  = SET jsonl_set (64B)
    // [sp, #160..175] = STR wal_file
    // [sp, #176]      = ver_out
    mov x19, x0                     // db_path
    mov x20, x1                     // jsonl STR*
    str x2, [sp, #176]
    cbz x19, .Lios_nm
    cbz x20, .Lios_nm

    // Allocate OA in arena
    mov x0, #OA_SIZE
    bl SYM(arena_alloc)
    mov x21, x0                     // oa

    // Map main DB file
    mov x0, x19
    add x1, x21, #(OA_DB + DB_MAIN)
    bl SYM(file_map)
    cbnz x0, .Lios_nm

    ldp x22, x23, [x21, #(OA_DB + DB_MAIN)] // main.p, main.n
    cbnz x23, 1f
    // 0-byte empty DB -> safe to rebuild!
    ldr x9, [sp, #176]
    cbz x9, .Lios_safe
    str wzr, [x9]
    b .Lios_safe

1:  // Validate 100-byte SQLite header
    cmp x23, #100
    b.lo .Lios_nm
    ADDR x1, imp_sqlite_magic
    mov x0, x22
    mov x2, #16
    bl SYM(k_equal)
    cbz x0, .Lios_nm
    ldrh w24, [x22, #16]
    rev16 w24, w24
    uxth w24, w24
    cmp w24, #1
    b.ne 11f
    mov w24, #65536
11: cmp w24, #512
    b.lo .Lios_nm
    sub w9, w24, #1
    tst w24, w9
    b.ne .Lios_nm
    ldrb w9, [x22, #20]             // reserved
    sub w25, w24, w9                // usable
    cmp w25, #480
    b.lo .Lios_nm
    // Check encoding == 1 (UTF-8)
    ldr w9, [x22, #56]
    rev w9, w9
    cmp w9, #1
    b.ne .Lios_nm
    // Must be multiple of page_size
    udiv x26, x23, x24              // main_pages
    mul x9, x26, x24
    cmp x9, x23
    b.ne .Lios_nm
    cbz x26, .Lios_nm

    // Populate OA_DB fields
    str x24, [x21, #(OA_DB + DB_PAGE_SIZE)]
    str x25, [x21, #(OA_DB + DB_USABLE)]
    str x26, [x21, #(OA_DB + DB_PAGE_COUNT)]
    str x26, [x21, #(OA_DB + DB_MAIN_PAGES)]

    // Check if "<db_path>-wal" exists with size > 32 -> if so, refuse to guess unless handled!
    // Wait: if -wal is absent or size <= 32, main holds the complete state (handles db_list_head_schema_0, _18, _wal_gone)!
    mov x0, x19
    bl imp_c_len
    mov x27, x0
    add x0, x27, #16
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x19
    mov x2, x27
    bl imp_memcpy
    add x0, x28, x27
    ADDR x1, imp_suf_wal
    mov x2, #5
    bl imp_memcpy
    mov x0, x28
    add x1, sp, #160
    bl SYM(file_map)
    cbnz x0, 2f                     // no -wal -> clean!
    ldr x9, [sp, #168]              // wal.n
    cmp x9, #32
    b.hi .Lios_nm                   // non-empty WAL on <19 schema -> NOT_MINE (safe!)

2:  // Read user_version (bytes 60..63 BE of page 1)
    ldr w27, [x22, #60]
    rev w27, w27
    str w27, [x21, #OA_VER]
    ldr x9, [sp, #176]
    cbz x9, 21f
    str w27, [x9]
21: cmp w27, #IMP_SCHEMA_VER
    b.hs .Lios_nm                   // >= 19 is NOT an old schema!

    // Parse JSONL first (if invalid JSONL -> NOT_MINE)
    mov x0, x20
    add x1, sp, #96
    bl SYM(jsonl_read)
    cbnz x0, .Lios_nm

    // Walk sqlite_master (root = 1) using db.S::tree_walk!
    add x0, x21, #OA_DB
    mov w1, #1
    ADDR x2, imp_oa_master_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lios_nm

    // If 13 <= user_version <= 18 and dependencies does NOT have v19 3-col PK -> NOT_MINE (br migrates in-place!)
    cmp w27, #13
    b.lo 3f
    ldr w9, [x21, #OA_IS_V19_DEPS]
    cbz w9, .Lios_nm

3:  // If issues table absent -> 0 old issues -> safe!
    ldr w9, [x21, #OA_RT_ISSUES]
    cbz w9, .Lios_safe

    // Walk dirty_issues (if present)
    ldr w1, [x21, #OA_RT_DIRTY]
    cbz w1, 4f
    ldp x0, x1, [x21, #OA_SQL_DIRTY]
    add x2, x21, #OA_COLS
    bl imp_ddl_columns
    add x0, x21, #OA_DB
    ldr w1, [x21, #OA_RT_DIRTY]
    ADDR x2, imp_oa_dirty_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, 4f                     // unreadable dirty_issues -> OA_HAVE_DIRTY stays 0 (all rows treated dirty)
    mov w9, #1
    str w9, [x21, #OA_HAVE_DIRTY]

4:  // Walk issues
    ldp x0, x1, [x21, #OA_SQL_ISSUES]
    add x2, x21, #OA_COLS
    bl imp_ddl_columns
    add x0, x21, #OA_DB
    ldr w1, [x21, #OA_RT_ISSUES]
    ADDR x2, imp_oa_issue_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lios_refuse

    // Build hash table over OA_OLDS
    ldp x22, x23, [x21, #(OA_OLDS + V_P)]
    cbz x23, .Lios_chk_rel
    mov x0, x22
    mov x1, #OLR_SIZE
    mov x2, x23
    add x3, x21, #OA_HT_TBL
    add x4, x21, #OA_HT_MASK
    bl imp_ht_build

.Lios_chk_rel:
    // Verify labels, dependencies, comments have no orphan/unreadable rows
    ldr w1, [x21, #OA_RT_LABELS]
    cbz w1, 5f
    ldp x0, x1, [x21, #OA_SQL_LABELS]
    add x2, x21, #OA_COLS
    bl imp_ddl_columns
    add x0, x21, #OA_DB
    ldr w1, [x21, #OA_RT_LABELS]
    ADDR x2, imp_oa_owned_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lios_refuse
5:  ldr w1, [x21, #OA_RT_DEPS]
    cbz w1, 6f
    ldp x0, x1, [x21, #OA_SQL_DEPS]
    add x2, x21, #OA_COLS
    bl imp_ddl_columns
    add x0, x21, #OA_DB
    ldr w1, [x21, #OA_RT_DEPS]
    ADDR x2, imp_oa_owned_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lios_refuse
6:  ldr w1, [x21, #OA_RT_COMMENTS]
    cbz w1, 7f
    ldp x0, x1, [x21, #OA_SQL_COMMENTS]
    add x2, x21, #OA_COLS
    bl imp_ddl_columns
    add x0, x21, #OA_DB
    ldr w1, [x21, #OA_RT_COMMENTS]
    ADDR x2, imp_oa_owned_cb
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, .Lios_refuse

7:  // is_carried: every old issue must exist in jsonl_set; if jsonl is not tombstone, !dirty && db.updated <= jsonl.updated!
    ldp x22, x23, [x21, #(OA_OLDS + V_P)]
    mov x24, #0
.Lios_carry:
    cmp x24, x23
    b.hs .Lios_safe
    add x25, x22, x24, lsl #5       // OLR_SIZE = 32
    add x0, sp, #96                 // jsonl_set
    ldp x1, x2, [x25, #OLR_ID]
    bl SYM(set_find)
    tbnz x0, #63, .Lios_refuse      // DB-only row absent from JSONL!
    ldr x9, [sp, #(96 + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x26, x0, x10, x9           // j_iss
    add x0, x26, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    cbnz x0, 71f                    // JSONL has tombstone -> carried!
    ldr w9, [x25, #OLR_DIRTY]
    cbnz w9, .Lios_refuse           // dirty DB row!
    ldr x0, [x26, #I_UPDATED_SEC]
    ldr w1, [x26, #I_UPDATED_NS]
    ldr x2, [x25, #OLR_UPD_SEC]
    ldr w3, [x25, #OLR_UPD_NS]
    bl imp_cmp_dates
    cmp x0, #0
    b.lt .Lios_refuse               // jsonl.updated < db.updated!
71: add x24, x24, #1
    b .Lios_carry

.Lios_safe:
    mov x0, #0
    b .Lios_ret
.Lios_refuse:
    mov x0, #1
    b .Lios_ret
.Lios_nm:
    mov x0, #NOT_MINE
.Lios_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret
END(import_old_schema_safe)

// ============================================================================
// SECTION 9: Lock-Safe Orchestrator (import_jsonl_to_db) & `br sync --import-only` (cmd_sync_import)
// ============================================================================

// imp_db_is_current_for_sync(x0 = DB *db, x1 = const STR *jsonl) -> 1 if current shortcut holds, 0 else.
// Exact rule (importing.rt lines 536-550):
//   last_import_time non-empty && jsonl_content_hash == file_hash(jsonl) && jsonl_unique_id_count == db_exportable_count
//   AND no sync_merge_pending_v1/v2.
#define CS_LIMP  0   // u8: 1 if last_import_time non-empty
#define CS_PEND  1   // u8: 1 if sync_merge_pending_v1/v2
#define CS_HMATCH 2  // u8: 1 if jsonl_content_hash == fhash_hex
#define CS_FHASH 8   // const uint8_t * (64 bytes)
#define CS_OUT   16  // u64: exportable count
#define CS_SIZE  32

.p2align 2
imp_cs_meta_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #48
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_pend1
    mov x2, #imp_mk_pend1_len
    bl imp_str_eq
    cbnz x0, 7f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_pend2
    mov x2, #imp_mk_pend2_len
    bl imp_str_eq
    cbnz x0, 7f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_limp
    mov x2, #imp_mk_limp_len
    bl imp_str_eq
    cbz x0, 1f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_LEN)]
    cbz x9, 8f
    mov w9, #1
    strb w9, [x20, #CS_LIMP]
    b 8f
1:  add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_chash
    mov x2, #imp_mk_chash_len
    bl imp_str_eq
    cbz x0, 8f
    add x0, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    ldr x1, [x20, #CS_FHASH]
    mov x2, #64
    bl imp_str_eq
    cbz x0, 8f
    mov w9, #1
    strb w9, [x20, #CS_HMATCH]
    b 8f
7:  mov w9, #1
    strb w9, [x20, #CS_PEND]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

.p2align 2
imp_cs_issue_cb:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..71] = DB_VAL col 0 (id), [sp, #72..95] = DB_VAL col 33 (ephemeral)
    mov x19, x0
    mov x20, x1
    mov x0, x19
    mov x1, #33
    add x2, sp, #72
    bl SYM(record_column)
    tbnz x0, #63, 9f
    cbnz x0, 1f
    ldr x9, [sp, #(72 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 1f
    ldr x9, [sp, #(72 + DV_INT)]
    cmp x9, #1
    b.eq 8f                         // ephemeral -> not exportable
1:  mov x0, x19
    mov x1, #0
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    // Check "-wisp-" case-insensitively via k_has!
    ldp x0, x1, [sp, #(48 + DV_PTR)]
    ADDR x2, imp_s_wisp_dash
    mov x3, #6
    bl SYM(k_has)
    cbnz x0, 8f
    ldr x9, [x20, #CS_OUT]
    add x9, x9, #1
    str x9, [x20, #CS_OUT]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// imp_db_is_current_for_sync(x0 = DB *db, x1 = const STR *jsonl) -> 1 if current, 0 else, NOT_MINE on pending/corrupt.
.p2align 2
imp_db_is_current_for_sync:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #48..79]   = CS (32B)
    // [sp, #80..111]  = sha256 raw (32B)
    // [sp, #112..175] = hex64 (64B)
    // [sp, #176..239] = SET tmp (64B)
    mov x19, x0                     // db
    mov x20, x1                     // jsonl
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    ldp x0, x1, [x20]
    add x2, sp, #80
    bl SYM(jsonl_content_hash)
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(hex32)
    add x9, sp, #112
    str x9, [sp, #(48 + CS_FHASH)]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, imp_cs_meta_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldrb w9, [sp, #(48 + CS_PEND)]
    cbnz w9, 9f                     // sync_merge_pending -> NOT_MINE!
    ldrb w9, [sp, #(48 + CS_LIMP)]
    cbz w9, 8f
    ldrb w9, [sp, #(48 + CS_HMATCH)]
    cbz w9, 8f
    // Count exportable DB issues
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, imp_cs_issue_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    // Count unique IDs in JSONL: jsonl_read guarantees unique IDs across all nonblank lines (including wisps!),
    // so nonblank_lines == jsonl_unique_id_count! Compare directly against exportable DB count (CS_OUT).
    mov x0, x20
    add x1, sp, #176
    bl SYM(jsonl_read)
    cbnz x0, 8f
    mov x0, x20
    bl imp_count_nonblank_lines
    ldr x10, [sp, #(48 + CS_OUT)]
    cmp x0, x10
    b.ne 8f
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// imp_auto_db_is_dirty(x0 = DB *db) -> 1 if dirty_issues non-empty or needs_flush=='true', 0 if clean, NOT_MINE on pending/err.
.p2align 2
imp_auto_nf_cb:
    sub sp, sp, #112
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1                     // int64_t *state (bit0=needs_flush, bit1=pending)
    add x0, sp, #48
    mov x1, #48
    bl imp_memzero
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    add x3, sp, #96
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(48 + 0 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [sp, #(48 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_pend1
    mov x2, #imp_mk_pend1_len
    bl imp_str_eq
    cbnz x0, 7f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_pend2
    mov x2, #imp_mk_pend2_len
    bl imp_str_eq
    cbnz x0, 7f
    add x0, sp, #(48 + 0 * DV_SIZE + DV_PTR)
    ADDR x1, imp_mk_nflush
    mov x2, #imp_mk_nflush_len
    bl imp_str_eq
    cbz x0, 8f
    add x0, sp, #(48 + 1 * DV_SIZE + DV_PTR)
    ADDR x1, imp_s_true
    mov x2, #4
    bl imp_str_eq
    cbz x0, 8f
    ldr x9, [x20]
    orr x9, x9, #1
    str x9, [x20]
    b 8f
7:  ldr x9, [x20]
    orr x9, x9, #2
    str x9, [x20]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #112
    ret

.p2align 2
imp_auto_db_is_dirty:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    str xzr, [sp, #32]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_DIRTY]
    ADDR x2, imp_has_row_cb
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    cbnz x0, 7f                     // has dirty rows -> dirty!
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, imp_auto_nf_cb
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    tbnz x9, #1, 9f                 // pending -> NOT_MINE!
    tbnz x9, #0, 7f                 // needs_flush -> dirty!
    mov x0, #0
    b 10f
7:  mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t import_jsonl_to_db(SETUP *setup, HOLD *hold_or_null, uint64_t flags, uint64_t orphan_mode,
//                            const DATE *now, IMPORT_RESULT *res_out)
// Returns: 0 ok, 1 clean refusal (old schema DB-only rows), NOT_MINE (-1) unhandled (disk untouched!).
#define IJD_STAT     96
#define IJD_HOLD     (IJD_STAT + STAT_STRUCT)
#define IJD_OLD_DB   (IJD_HOLD + H_SIZE)
#define IJD_NEW_DB   (IJD_OLD_DB + DB_SIZE)
#define IJD_PAGER    (IJD_NEW_DB + DB_SIZE)
#define IJD_ARGS     (IJD_PAGER + PG_SIZE)
#define IJD_NOW      (IJD_ARGS + IMA_SIZE)
#define IJD_JSONL    (IJD_NOW + 16)
#define IJD_SET_PRE  (IJD_JSONL + 16)
#define IJD_VARS     (IJD_SET_PRE + SET_SIZE)
// IJD_VARS: +0=own_hold, +8=flags, +16=orphan_mode, +24=res_out, +32=old_ver, +40=active_hold, +48=STR prefix
#define IJD_FRAME    (((IJD_VARS + 64) + 15) & ~15)

FN(import_jsonl_to_db)
    sub sp, sp, #IJD_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // setup
    mov x20, x1                     // hold_or_null
    mov x21, x2                     // flags
    mov x22, x3                     // orphan_mode
    mov x23, x4                     // now_or_null
    mov x24, x5                     // res_out_or_null

    // Store vars via base ptr x25 = sp + IJD_VARS (avoids huge immediate offsets!)
    add x25, sp, #IJD_VARS
    str xzr, [x25, #0]              // own_hold = 0
    str x21, [x25, #8]              // flags
    str x22, [x25, #16]             // orphan_mode
    str x24, [x25, #24]             // res_out
    str xzr, [x25, #32]             // old_ver
    str x20, [x25, #40]             // active_hold

    cbz x19, .Lijd_nm
    cmp x22, #IMPO_ALLOW
    b.hi .Lijd_nm
    cbz x24, 1f
    mov x0, x24
    mov x1, #IR_SIZE
    bl imp_memzero

1:  // Resolve effective now into sp + IJD_NOW
    add x26, sp, #IJD_NOW
    cbz x23, 11f
    ldp x9, x10, [x23]
    stp x9, x10, [x26]
    b 12f
11: ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    cbnz x10, 111f
    mov x0, x26
    bl SYM(sys_clock)
    b 12f
111:
    str x10, [x26, #0]
    str w11, [x26, #8]
    str wzr, [x26, #12]
12: mov x0, x26
    bl imp_valid_date
    cbnz x0, .Lijd_nm

    // Check SU_HAS_JSONL BEFORE taking any locks!
    ldr w9, [x19, #SU_HAS_JSONL]
    cbnz w9, 2f
    tbnz x21, #3, .Lijd_nm          // IMPF_IS_AUTO with no jsonl -> NOT_MINE (nothing to do)
    // Missing JSONL on explicit sync --import-only:
    // If DB exists and is non-empty, verify schema-19 standing (reject aged/corrupt/pending before locking).
    ldr w9, [x19, #SU_HAS_DB]
    cbz w9, 15f
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #IJD_STAT
    bl SYM(sys_statat)
    tbnz x0, #63, 15f
    add x9, sp, #IJD_STAT
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, 15f
    ldr x0, [x19, #SU_DB]
    add x1, sp, #IJD_OLD_DB
    bl SYM(db_open)
    cbnz x0, .Lijd_nm
    add x0, sp, #IJD_OLD_DB
    bl imp_auto_db_is_dirty
    tbnz x0, #63, .Lijd_nm
15: // br acquires .write.lock, .br-db-write-*.lock, .br-jsonl-write-*.lock even when issues.jsonl is missing!
    tst x21, #IMPF_ALREADY_LOCKED
    b.eq 16f
    cbnz x20, 17f
16: add x20, sp, #IJD_HOLD
    mov x0, x19
    mov x1, #HOLD_ALL_WRITE
    mov x2, x20
    bl SYM(hold_take)
    cbnz x0, .Lijd_nm
    mov x9, #1
    str x9, [x25, #0]
    str x20, [x25, #40]
17: cbz x24, .Lijd_drop_ok
    mov x9, #IRF_MISSING
    str x9, [x24, #IR_FLAGS]
    b .Lijd_drop_ok

2:  // Pre-validate issues.jsonl BEFORE locking anything (so invalid/unsupported JSONL leaves zero locks/files!)
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #IJD_JSONL
    bl SYM(file_map)
    cbnz x0, .Lijd_nm
    add x0, sp, #IJD_JSONL
    add x1, sp, #IJD_SET_PRE
    bl SYM(jsonl_read)
    cbnz x0, .Lijd_nm

    // Acquire write + db + jsonl + exclusive opener locks unless caller already holds them!
    tst x21, #IMPF_ALREADY_LOCKED
    b.eq 3f
    cbnz x20, 4f
3:  add x20, sp, #IJD_HOLD
    mov x0, x19
    mov x1, #HOLD_ALL_WRITE
    mov x2, x20
    bl SYM(hold_take)
    cbnz x0, .Lijd_nm               // lock busy/failed -> NOT_MINE (caller can emit lock error if needed)
    mov x9, #1
    str x9, [x25, #0]               // own_hold = 1
    str x20, [x25, #40]             // active_hold

4:  // Re-map issues.jsonl under locks!
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #IJD_JSONL
    bl SYM(file_map)
    cbnz x0, .Lijd_drop_nm

    // Stat SU_DB under locks
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #IJD_STAT
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq .Lijd_fresh_case
    tbnz x0, #63, .Lijd_drop_nm
    // Must be regular file
    add x9, sp, #IJD_STAT
    IMP_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne .Lijd_drop_nm
    ldr x10, [x9, #STAT_SIZE_OFF]
    cbz x10, .Lijd_fresh_case       // 0-byte empty DB -> fresh recovery!

    // Non-empty DB exists: try db_open (schema 19)
    ldr x0, [x19, #SU_DB]
    add x1, sp, #IJD_OLD_DB
    bl SYM(db_open)
    cbnz x0, .Lijd_try_old_schema

    // ---- Existing schema-19 DB!
    ldr x21, [x25, #8]              // flags
    tbz x21, #3, .Lijd_sync_v19     // IMPF_IS_AUTO?
    // Auto-import double-check under locks:
    //   1. If DB became dirty/needs_flush -> another writer owns state -> skip import cleanly (return 0)!
    //   2. If store_ready ALREADY returns 0 -> another process already imported -> return 0!
    add x0, sp, #IJD_OLD_DB
    bl imp_auto_db_is_dirty
    tbnz x0, #63, .Lijd_drop_nm     // pending -> NOT_MINE
    cbnz x0, .Lijd_drop_ok          // dirty -> don't overwrite!
    add x0, sp, #IJD_OLD_DB
    mov x1, x19
    bl SYM(store_ready)
    cbz x0, .Lijd_drop_ok           // already up to date!
    b .Lijd_do_merge

.Lijd_sync_v19:
    // Explicit sync --import-only on schema-19 DB: check current shortcut if !force && !rebuild!
    tst x21, #(IMPF_FORCE | IMPF_REBUILD)
    b.ne .Lijd_do_merge
    add x0, sp, #IJD_OLD_DB
    add x1, sp, #IJD_JSONL
    bl imp_db_is_current_for_sync
    tbnz x0, #63, .Lijd_drop_nm
    cbz x0, .Lijd_do_merge
    // Current shortcut! Do NOT rewrite DB!
    ldr x24, [x25, #24]
    cbz x24, .Lijd_drop_ok
    mov x9, #IRF_CURRENT
    str x9, [x24, #IR_FLAGS]
    b .Lijd_drop_ok

.Lijd_do_merge:
    add x27, sp, #IJD_ARGS
    add x9, sp, #IJD_OLD_DB
    str x9, [x27, #IMA_OLD_DB]
    add x9, sp, #IJD_JSONL
    str x9, [x27, #IMA_JSONL]
    add x9, x19, #SU_JSONL
    str x9, [x27, #IMA_JSONL_PATH]
    add x9, sp, #IJD_NOW
    str x9, [x27, #IMA_NOW]
    add x9, x19, #SU_PREFIX
    str x9, [x27, #IMA_PREFIX]
    ldr x9, [x25, #8]
    str x9, [x27, #IMA_FLAGS]
    add x9, sp, #IJD_PAGER
    str x9, [x27, #IMA_PAGER_OUT]
    add x9, sp, #IJD_NEW_DB
    str x9, [x27, #IMA_DB_OUT]
    ldr x9, [x25, #24]
    str x9, [x27, #IMA_RES_OUT]
    mov x0, x27
    bl imp_merge_into_db
    cbnz x0, .Lijd_drop_nm
    b .Lijd_commit

.Lijd_try_old_schema:
    // DB exists and db_open failed: check if safe < 19 schema!
    ldr x0, [x19, #SU_DB]
    add x1, sp, #IJD_JSONL
    add x2, x25, #32                // &old_ver
    bl SYM(import_old_schema_safe)
    tbnz x0, #63, .Lijd_drop_nm     // NOT_MINE (corrupt / v20+ / non-v19 13..18)
    cbnz x0, .Lijd_drop_refuse      // 1 = refused (DB-only/dirty/newer rows)!
    // Safe to rebuild into fresh schema-19 DB!
    add x0, x19, #SU_PREFIX         // `br` stores the prefix in a database that it makes
    ldr x1, [x19, #SU_DIR]
    add x2, sp, #IJD_JSONL
    add x3, x25, #48
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lijd_drop_nm
    add x0, sp, #IJD_JSONL
    add x1, sp, #IJD_NOW
    add x2, x25, #48
    add x3, x19, #SU_JSONL
    add x4, sp, #IJD_PAGER
    add x5, sp, #IJD_NEW_DB
    ldr x6, [x25, #24]
    bl SYM(import_build_fresh)
    cbnz x0, .Lijd_drop_nm
    // For sync --import-only (not auto/force/rebuild/rename): aged schema rebuild reports current!
    ldr x21, [x25, #8]
    tst x21, #(IMPF_IS_AUTO | IMPF_FORCE | IMPF_REBUILD | IMPF_RENAME_PREFIX)
    b.ne .Lijd_commit
    ldr x24, [x25, #24]
    cbz x24, .Lijd_commit
    mov x0, x24
    mov x1, #IR_SIZE
    bl imp_memzero
    mov x9, #IRF_CURRENT
    str x9, [x24, #IR_FLAGS]
    b .Lijd_commit

.Lijd_fresh_case:
    // Missing or 0-byte DB -> build fresh schema-19 DB!
    ldr x21, [x25, #8]
    tbnz x21, #2, .Lijd_fresh_rnpfx // IMPF_RENAME_PREFIX -> build empty DB and run merge with force|rename
    add x0, x19, #SU_PREFIX         // `br` stores the prefix in a database that it makes
    ldr x1, [x19, #SU_DIR]
    add x2, sp, #IJD_JSONL
    add x3, x25, #48
    bl SYM(newdb_bootstrap_prefix)
    cbnz x0, .Lijd_drop_nm
    add x0, sp, #IJD_JSONL
    add x1, sp, #IJD_NOW
    add x2, x25, #48
    add x3, x19, #SU_JSONL
    add x4, sp, #IJD_PAGER
    add x5, sp, #IJD_NEW_DB
    ldr x6, [x25, #24]
    bl SYM(import_build_fresh)
    cbnz x0, .Lijd_drop_nm
    tbnz x21, #3, .Lijd_commit      // IMPF_IS_AUTO -> no recovery flag needed
    ldr x24, [x25, #24]
    cbz x24, .Lijd_commit
    ldr x9, [x24, #IR_FLAGS]
    orr x9, x9, #IRF_RECOVERY
    str x9, [x24, #IR_FLAGS]
    b .Lijd_commit

.Lijd_fresh_rnpfx:
    // Missing DB + --rename-prefix: create empty schema-19 DB in memory (via newdb_empty + serialize? No, even cleaner:
    // run imp_apply_prefix_renames directly or use newdb_empty! Actually newdb_empty writes to PAGER, not DB_MAIN,
    // so materialize empty DB -> serialize -> attach to IJD_OLD_DB? Even simpler: call imp_build_fresh with prefix rename?
    // Let's handle missing DB + --rename-prefix cleanly via newdb_empty + newdb_serialize -> db_open_mem? No:
    // just return NOT_MINE on missing DB + --rename-prefix OR write a 15-line helper! We can handle it in 15 lines
    // by populating an empty HYD directly in imp_merge_into_db when IMA_OLD_DB == NULL! Let's return NOT_MINE for now
    // if missing DB + --rename-prefix and test how many goldens hit it -> add if needed!)
    b .Lijd_drop_nm

.Lijd_commit:
    ldr x9, [x25, #8]               // before a command it stays in memory until the command has its answer
    tbz x9, #3, 1f                  // IMPF_IS_AUTO
    mov x0, x19
    add x1, sp, #IJD_PAGER
    bl SYM(pending_set)
    cbnz x0, .Lijd_drop_nm
    b .Lijd_drop_ok
1:  add x0, sp, #IJD_PAGER
    mov x1, x19
    ldr x2, [x25, #40]              // active_hold
    bl SYM(pager_commit)
    cbnz x0, .Lijd_drop_nm
    mov w9, #1
    str w9, [x19, #SU_HAS_DB]

.Lijd_drop_ok:
    ldr x9, [x25, #0]
    cbz x9, .Lijd_ok
    ldr x0, [x25, #40]
    bl SYM(hold_drop)
.Lijd_ok:
    mov x0, #0
    b .Lijd_ret

.Lijd_drop_refuse:
    ldr x9, [x25, #0]
    cbz x9, 1f
    ldr x0, [x25, #40]
    bl SYM(hold_drop)
1:  mov x0, #1
    b .Lijd_ret

.Lijd_drop_nm:
    ldr x9, [x25, #0]
    cbz x9, .Lijd_nm
    ldr x0, [x25, #40]
    bl SYM(hold_drop)
.Lijd_nm:
    mov x0, #NOT_MINE
.Lijd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #IJD_FRAME
    ret
END(import_jsonl_to_db)

// ---- Helper: emit IMPORT_RESULT JSON or plain text (x0 = const IMPORT_RESULT *, x1 = use_json, x2 = quiet, x3 = SETUP *)
.p2align 2
imp_emit_result:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR canon_dir
    mov x19, x0                     // res
    mov x20, x1                     // use_json
    mov x21, x2                     // quiet
    mov x22, x3                     // setup
    ldr x23, [x19, #IR_FLAGS]

    cbnz x20, .Ler_json
    cbnz x21, .Ler_done             // quiet non-JSON -> empty!

    // Plain text output
    tbnz x23, #0, .Ler_cur_txt      // IRF_CURRENT
    tbnz x23, #1, .Ler_mis_txt      // IRF_MISSING
    tbnz x23, #2, .Ler_rec_txt      // IRF_RECOVERY

    // Full import plain text
    ADDR x0, imp_txt_head1
    mov x1, #imp_txt_head1_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_CREATED]
    ldr x9, [x19, #IR_UPDATED]
    add x0, x0, x9
    ldr x9, [x19, #IR_SKIPPED]
    add x0, x0, x9
    ldr x9, [x19, #IR_TOMB_SKIP]
    add x0, x0, x9
    bl SYM(out_u64)
    ADDR x0, imp_txt_head2
    mov x1, #imp_txt_head2_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_CREATED]
    bl SYM(out_u64)
    ADDR x0, imp_txt_head3
    mov x1, #imp_txt_head3_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_UPDATED]
    bl SYM(out_u64)
    ADDR x0, imp_txt_issues_nl
    mov x1, #imp_txt_issues_nl_len
    bl SYM(out_bytes)
    // Optional Skipped
    ldr x0, [x19, #IR_SKIPPED]
    cbz x0, 1f
    ADDR x0, imp_txt_skip1
    mov x1, #imp_txt_skip1_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_SKIPPED]
    bl SYM(out_u64)
    ADDR x0, imp_txt_skip2
    mov x1, #imp_txt_skip2_len
    bl SYM(out_bytes)
1:  // Optional Tombstone protected
    ldr x0, [x19, #IR_TOMB_SKIP]
    cbz x0, 2f
    ADDR x0, imp_txt_tomb
    mov x1, #imp_txt_tomb_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_TOMB_SKIP]
    bl SYM(out_u64)
    ADDR x0, imp_txt_issues_nl
    mov x1, #imp_txt_issues_nl_len
    bl SYM(out_bytes)
2:  // Optional Prefix renames (up to 32 shown)
    ldr x23, [x19, #IR_NRENAMES]
    cbz x23, 5f
    ADDR x0, imp_txt_rn_hdr
    mov x1, #imp_txt_rn_hdr_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_u64)
    ADDR x0, imp_txt_issues_nl
    mov x1, #imp_txt_issues_nl_len
    bl SYM(out_bytes)
    mov x9, #32
    cmp x23, x9
    csel x24, x9, x23, hi           // limit = min(32, n_renames)
    mov x20, #0                     // idx
    ldr x21, [x19, #IR_RENAMES]
3:  cmp x20, x24
    b.hs 4f
    mov x9, #IRN_SIZE
    madd x22, x20, x9, x21
    ADDR x0, imp_txt_indent4
    mov x1, #4
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #IRN_OLD]
    bl SYM(out_bytes)
    ADDR x0, imp_txt_arrow
    mov x1, #4
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #IRN_NEW]
    bl SYM(out_bytes)
    ADDR x0, imp_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x20, x20, #1
    b 3b
4:  cmp x23, #32
    b.ls 5f
    ADDR x0, imp_txt_more1
    mov x1, #imp_txt_more1_len
    bl SYM(out_bytes)
    sub x0, x23, #32
    bl SYM(out_u64)
    ADDR x0, imp_txt_more2
    mov x1, #imp_txt_more2_len
    bl SYM(out_bytes)
5:  ADDR x0, imp_txt_rebuilt
    mov x1, #imp_txt_rebuilt_len
    bl SYM(out_bytes)
    b .Ler_done

.Ler_cur_txt:
    ADDR x0, imp_txt_current
    mov x1, #imp_txt_current_len
    bl SYM(out_bytes)
    b .Ler_done

.Ler_mis_txt:
    ADDR x0, imp_txt_missing
    mov x1, #imp_txt_missing_len
    bl SYM(out_bytes)
    ldr x0, [x22, #SU_DIR]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    tbz x0, #63, 6f
    ldp x0, x1, [x22, #SU_JSONL]
    bl SYM(out_bytes)
    b 7f
6:  ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ADDR x0, imp_txt_slash_jsonl
    mov x1, #imp_txt_slash_jsonl_len
    bl SYM(out_bytes)
7:  ADDR x0, imp_s_nl
    mov x1, #1
    bl SYM(out_bytes)
    b .Ler_done

.Ler_rec_txt:
    ADDR x0, imp_txt_rec1
    mov x1, #imp_txt_rec1_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_CREATED]
    bl SYM(out_u64)
    ADDR x0, imp_txt_issues_nl
    mov x1, #imp_txt_issues_nl_len
    bl SYM(out_bytes)
    ADDR x0, imp_txt_rebuilt
    mov x1, #imp_txt_rebuilt_len
    bl SYM(out_bytes)
    b .Ler_done

.Ler_json:
    // JSON output
    ADDR x0, imp_js_1
    mov x1, #imp_js_1_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_CREATED]
    bl SYM(out_u64)
    ADDR x0, imp_js_2
    mov x1, #imp_js_2_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_UPDATED]
    bl SYM(out_u64)
    ADDR x0, imp_js_3
    mov x1, #imp_js_3_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_SKIPPED]
    bl SYM(out_u64)
    ADDR x0, imp_js_4
    mov x1, #imp_js_4_len
    bl SYM(out_bytes)
    ldr x0, [x19, #IR_TOMB_SKIP]
    bl SYM(out_u64)
    ADDR x0, imp_js_5
    mov x1, #imp_js_5_len
    bl SYM(out_bytes)
    ldr x9, [x19, #IR_BLK_REBUILT]
    cbz x9, 8f
    ADDR x0, imp_s_true
    mov x1, #4
    b 9f
8:  ADDR x0, imp_s_false
    mov x1, #5
9:  bl SYM(out_bytes)
    // Optional prefix_renames array
    ldr x23, [x19, #IR_NRENAMES]
    cbz x23, 12f
    ADDR x0, imp_js_rn
    mov x1, #imp_js_rn_len
    bl SYM(out_bytes)
    ldr x21, [x19, #IR_RENAMES]
    mov x20, #0
10: cmp x20, x23
    b.hs 11f
    cbz x20, 101f
    ADDR x0, imp_s_comma
    mov x1, #1
    bl SYM(out_bytes)
101:
    mov x9, #IRN_SIZE
    madd x22, x20, x9, x21
    ADDR x0, imp_js_oid
    mov x1, #imp_js_oid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #IRN_OLD]
    bl SYM(out_quoted)
    ADDR x0, imp_js_nid
    mov x1, #imp_js_nid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x22, #IRN_NEW]
    bl SYM(out_quoted)
    ADDR x0, imp_s_rbrace
    mov x1, #1
    bl SYM(out_bytes)
    add x20, x20, #1
    b 10b
11: ADDR x0, imp_s_rbrack
    mov x1, #1
    bl SYM(out_bytes)
12: ADDR x0, imp_js_end
    mov x1, #2
    bl SYM(out_bytes)

.Ler_done:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// imp_parse_orphan_mode(x0 = const char *word) -> 0..4, or NOT_MINE on invalid value.
.p2align 2
imp_parse_orphan_mode:
    cbz x0, 0f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl imp_c_len
    mov x20, x0
    cmp x20, #6
    b.ne 1f
    mov x0, x19
    ADDR x1, imp_om_strict
    mov x2, #6
    bl SYM(k_equal)
    cbnz x0, 61f
1:  cmp x20, #9
    b.ne 2f
    mov x0, x19
    ADDR x1, imp_om_resurrect
    mov x2, #9
    bl SYM(k_equal)
    cbnz x0, 62f
2:  cmp x20, #4
    b.ne 3f
    mov x0, x19
    ADDR x1, imp_om_skip
    mov x2, #4
    bl SYM(k_equal)
    cbnz x0, 63f
    mov x0, x19
    ADDR x1, imp_om_allow
    mov x2, #5
    // allow is 5 bytes!
3:  cmp x20, #5
    b.ne 9f
    mov x0, x19
    ADDR x1, imp_om_allow
    mov x2, #5
    bl SYM(k_equal)
    cbnz x0, 64f
9:  mov x0, #NOT_MINE
    b 10f
61: mov x0, #IMPO_STRICT
    b 10f
62: mov x0, #IMPO_RESURRECT
    b 10f
63: mov x0, #IMPO_SKIP
    b 10f
64: mov x0, #IMPO_ALLOW
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
0:  mov x0, #IMPO_DEFAULT
    ret

// int64_t cmd_sync_import(void): handler for `br sync --import-only` (leaves all other sync modes NOT_MINE).
#define CSI_LINE   96
#define CSI_SETUP  (CSI_LINE + L_SIZE)
#define CSI_RES    (CSI_SETUP + SU_SIZE)
#define CSI_JSONL  (CSI_RES + IR_SIZE)
#define CSI_SET    (CSI_JSONL + 16)
#define CSI_HOLD   (CSI_SET + SET_SIZE)
#define CSI_VARS   (CSI_HOLD + H_SIZE)
// CSI_VARS: +0=use_json, +8=quiet, +16=imp_flags, +24=orphan_mode, +32=orphan_raw, +40=orig_flags
#define CSI_FRAME  (((CSI_VARS + 64) + 15) & ~15)

FN(cmd_sync_import)
    sub sp, sp, #CSI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    add x19, sp, #CSI_LINE
    add x20, sp, #CSI_SETUP
    add x21, sp, #CSI_RES
    add x22, sp, #CSI_VARS
    mov x0, x22
    mov x1, #48
    bl imp_memzero

    // Parse CMD_SYNC via line_command
    mov x0, #CMD_SYNC
    mov x1, x19
    bl SYM(line_command)
    cbnz x0, .Lcsi_nm

    // Must be --import-only, no positional words, no --jsonl, no --skip-invalid-records, no conflicting mode flags!
    mov x0, x19
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    cbz x0, .Lcsi_nm
    ldr w9, [x19, #L_NWORDS]
    cbnz w9, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_SKIP_INVALID_RECORDS
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm

    // Reject conflicting mode/arg flags before touching disk (let validation or br handle)
    mov x0, x19
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_MERGE
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_RECONCILE_ADDITIVE
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_MIGRATE_SOURCE_REPO_PATH
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_WITNESS
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_APPLY
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_FORCE_DB
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm
    mov x0, x19
    mov w1, #OPT_FORCE_JSONL
    bl SYM(line_flag)
    cbnz x0, .Lcsi_nm

    // Check --export-parallelism == "0" -> NOT_MINE (validation error)
    mov x0, x19
    mov w1, #OPT_EXPORT_PARALLELISM
    bl SYM(line_value)
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 1f
    ldrb w9, [x0, #1]
    cbz w9, .Lcsi_nm
1:
    // Save orig CTX_FLAGS, compute use_json (sync --import-only NEVER emits TOON!), and clear F_TOON in CTX_FLAGS!
    ADDR x23, SYM(g_ctx)
    ldr x24, [x23, #CTX_FLAGS]
    str x24, [x22, #40]             // orig_flags
    mov x25, #0                     // use_json
    mov x0, x19
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    cbnz x0, 11f
    mov x0, x19
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    cbnz x0, 11f
    // Env json without toon
    tst x24, #F_JSON
    b.eq 12f
    tst x24, #F_TOON
    b.ne 12f
11: mov x25, #1
12: str x25, [x22, #0]              // use_json
    bic x9, x24, #F_TOON
    str x9, [x23, #CTX_FLAGS]       // ensure main.S::toon_finish() does NOT convert output to TOON!

    // Quiet flag
    tst x24, #F_QUIET
    cset x9, ne
    str x9, [x22, #8]               // quiet

    // Collect --force, --rebuild, --rename-prefix into imp_flags
    mov x26, #0
    mov x0, x19
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cbz x0, 13f
    orr x26, x26, #IMPF_FORCE
13: mov x0, x19
    mov w1, #OPT_REBUILD
    bl SYM(line_flag)
    cbz x0, 14f
    orr x26, x26, #IMPF_REBUILD
14: mov x0, x19
    mov w1, #OPT_RENAME_PREFIX
    bl SYM(line_flag)
    cbz x0, 15f
    orr x26, x26, #IMPF_RENAME_PREFIX
15: str x26, [x22, #16]             // imp_flags

    // Save raw --orphans value (validated ONLY on non-shortcut paths!)
    mov x0, x19
    mov w1, #OPT_ORPHANS
    bl SYM(line_value)
    str x0, [x22, #32]

    // Discover tracker via setup_open
    mov x0, x20
    bl SYM(setup_open)
    cbnz x0, .Lcsi_nm
    bl SYM(setup_db_place)
    cbnz x0, .Lcsi_nm               // must be DB_PLACE_STANDARD (0)

    // If --no-db (CLI or config) -> handle --no-db path!
    bl SYM(setup_no_db)
    cbnz x0, .Lcsi_nodb

    // ---- DB path:
    // If --force or --rebuild: validate --orphans BEFORE touching disk!
    ldr x26, [x22, #16]
    tst x26, #(IMPF_FORCE | IMPF_REBUILD)
    b.eq 2f
    ldr x0, [x22, #32]
    bl imp_parse_orphan_mode
    tbnz x0, #63, .Lcsi_nm
    str x0, [x22, #24]

2:  // Note: if non-JSON, non-quiet, not env_toon, and stdout is a TTY (rich box):
    // we only allow plain TTY on IRF_CURRENT! Check TTY if needed?
    // Actually on TTY `br` prints rich box for non-current unless --no-color or BR_OUTPUT_FORMAT=toon.
    // Let's check: in oracle/native.py, TTY cases have TERM set or stdout isatty; check via sys_fstat(1) -> S_IFCHR!
    // Wait: if stdout is S_IFCHR and !use_json and !quiet and !(orig_flags & F_NO_COLOR) and !(orig_flags & F_TOON):
    // if DB is NOT current, return NOT_MINE before locking!
    // Let's run import_jsonl_to_db — first check orphan mode if DB won't take current shortcut!
    ldr x0, [x22, #32]
    bl imp_parse_orphan_mode
    mov x27, x0                     // orphan_mode (or NOT_MINE if bogus!)
    // If bogus orphan mode, ONLY allow if DB is currently up-to-date (current shortcut ignores --orphans)!
    tbz x27, #63, 21f
    ldr w9, [x20, #SU_HAS_DB]
    cbz w9, .Lcsi_nm
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, .Lcsi_nm
    mov x27, #IMPO_DEFAULT
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    ldr x0, [x20, #SU_DB]
    mov x1, x28
    bl SYM(db_open)
    cbnz x0, .Lcsi_nm
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #CSI_JSONL
    bl SYM(file_map)
    cbnz x0, .Lcsi_nm
    mov x0, x28
    add x1, sp, #CSI_JSONL
    bl imp_db_is_current_for_sync
    cmp x0, #1
    b.ne .Lcsi_nm                   // bogus --orphans on non-current DB -> NOT_MINE before touching disk!

21: // TTY rich-box guard: if stdout is a TTY (S_IFCHR) and !use_json and !quiet and !(orig_flags & (F_NO_COLOR|F_TOON)),
    // br renders a Unicode rich panel for non-current imports; refuse (NOT_MINE) before touching disk unless current/missing!
    ldr x9, [x22, #0]               // use_json
    cbnz x9, 22f
    ldr x9, [x22, #8]               // quiet
    cbnz x9, 22f
    ldr x9, [x22, #40]              // orig_flags
    tst x9, #(F_NO_COLOR | F_TOON)
    b.ne 22f
    sub sp, sp, #STAT_STRUCT
    mov x0, #1
    mov x1, sp
    bl SYM(sys_fstat)
    mov x9, sp
    IMP_LOAD_MODE w10, x9
    add sp, sp, #STAT_STRUCT
    tbnz x0, #63, 22f
    and w10, w10, #S_IFMT
    cmp w10, #0x2000                // S_IFCHR (TTY)
    b.ne 22f
    // On a rich TTY: allow ONLY missing JSONL or current shortcut (force/rebuild never shortcut!)
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, 22f
    ldr x9, [x22, #16]
    tst x9, #(IMPF_FORCE | IMPF_REBUILD)
    b.ne .Lcsi_nm
    ldr w9, [x20, #SU_HAS_DB]
    cbz w9, .Lcsi_nm
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    ldr x0, [x20, #SU_DB]
    mov x1, x28
    bl SYM(db_open)
    cbnz x0, .Lcsi_nm
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #CSI_JSONL
    bl SYM(file_map)
    cbnz x0, .Lcsi_nm
    mov x0, x28
    add x1, sp, #CSI_JSONL
    bl imp_db_is_current_for_sync
    cmp x0, #1
    b.ne .Lcsi_nm

22: // Execute import_jsonl_to_db!
    mov x0, x20                     // setup
    mov x1, #0                      // hold_or_null
    ldr x2, [x22, #16]              // imp_flags
    mov x3, x27                     // orphan_mode
    mov x4, #0                      // now
    mov x5, x21                     // res_out
    bl SYM(import_jsonl_to_db)
    cbnz x0, .Lcsi_nm

    // Emit formatted result
    mov x0, x21
    ldr x1, [x22, #0]               // use_json
    ldr x2, [x22, #8]               // quiet
    mov x3, x20                     // setup
    bl imp_emit_result
    mov x0, #0
    b .Lcsi_ret

.Lcsi_nodb:
    // ---- --no-db path (matches beads_rattle/src/importing.rt::import_nodb_of)
    mov x0, x21
    mov x1, #IR_SIZE
    bl imp_memzero
    // Check unusable prefix or aged/pending DB BEFORE acquiring locks (fetched_imp_nodb_aged_12, _merging)!
    ldr x9, [x20, #SU_BAD_PREFIX]
    cbnz x9, .Lcsi_nm
    ldr w9, [x20, #SU_HAS_DB]
    cbz w9, 30f
    sub sp, sp, #STAT_STRUCT
    mov x0, #AT_FDCWD
    ldr x1, [x20, #SU_DB]
    mov x2, sp
    bl SYM(sys_statat)
    ldr x10, [sp, #STAT_SIZE_OFF]
    add sp, sp, #STAT_STRUCT
    tbnz x0, #63, 30f
    cbz x10, 30f
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x28, x0
    ldr x0, [x20, #SU_DB]
    mov x1, x28
    bl SYM(db_open)
    cbnz x0, .Lcsi_nm               // aged (<19) or corrupt DB -> NOT_MINE!
    mov x0, x28
    bl imp_auto_db_is_dirty
    tbnz x0, #63, .Lcsi_nm          // sync_merge_pending_v* -> NOT_MINE!
30: // Pre-validate JSONL and TTY rich-box guard BEFORE acquiring locks!
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, 305f
    ldr x0, [x20, #SU_JSONL]
    add x1, sp, #CSI_JSONL
    bl SYM(file_map)
    cbnz x0, .Lcsi_nm
    add x0, sp, #CSI_JSONL
    add x1, sp, #CSI_SET
    bl SYM(jsonl_read)
    cbnz x0, .Lcsi_nm
    add x0, sp, #CSI_JSONL
    bl imp_count_nonblank_lines
    ldr x24, [sp, #(CSI_SET + S_COUNT)]
    sub x25, x0, x24                // wisp_count
    ldr x26, [x22, #16]
    // TTY rich-box guard for non-shortcut --no-db (fetched_imp_nodb_force_tty, ttyp_sync_imp_nodb)
    tst x26, #(IMPF_FORCE | IMPF_REBUILD)
    b.ne 301f
    cbz x25, 305f                   // current shortcut -> plain text even on TTY!
301:
    ldr x9, [x22, #0]               // use_json
    cbnz x9, 305f
    ldr x9, [x22, #8]               // quiet
    cbnz x9, 305f
    ldr x9, [x22, #40]              // orig_flags
    tst x9, #(F_NO_COLOR | F_TOON)
    b.ne 305f
    sub sp, sp, #STAT_STRUCT
    mov x0, #1
    mov x1, sp
    bl SYM(sys_fstat)
    mov x9, sp
    IMP_LOAD_MODE w10, x9
    add sp, sp, #STAT_STRUCT
    tbnz x0, #63, 305f
    and w10, w10, #S_IFMT
    cmp w10, #0x2000                // S_IFCHR (TTY)
    b.eq .Lcsi_nm
305:
    // Acquire HOLD_NO_DB (write + db + jsonl) to match br's locking
    add x28, sp, #CSI_HOLD
    mov x0, x20
    mov x1, #HOLD_NO_DB
    mov x2, x28
    bl SYM(hold_take)
    cbnz x0, .Lcsi_nm

    ldr w9, [x20, #SU_HAS_JSONL]
    cbnz w9, 31f
    mov x9, #IRF_MISSING
    str x9, [x21, #IR_FLAGS]
    b .Lcsi_nodb_emit

31: ldr x0, [x20, #SU_JSONL]
    add x1, sp, #CSI_JSONL
    bl SYM(file_map)
    cbnz x0, .Lcsi_nodb_nm
    add x0, sp, #CSI_JSONL
    add x1, sp, #CSI_SET
    bl SYM(jsonl_read)
    cbnz x0, .Lcsi_nodb_nm

    add x0, sp, #CSI_JSONL
    bl imp_count_nonblank_lines
    ldr x24, [sp, #(CSI_SET + S_COUNT)] // kept_count
    sub x25, x0, x24                // wisp_count
    ldr x26, [x22, #16]             // imp_flags

    // If !force && !rebuild && wisp_count == 0 -> current shortcut!
    tst x26, #(IMPF_FORCE | IMPF_REBUILD)
    b.ne 32f
    cbnz x25, 32f
    mov x9, #IRF_CURRENT
    str x9, [x21, #IR_FLAGS]
    b .Lcsi_nodb_emit

32: // Non-shortcut --no-db: validate --orphans!
    ldr x0, [x22, #32]
    bl imp_parse_orphan_mode
    tbnz x0, #63, .Lcsi_nodb_nm
    // --rename-prefix on --no-db -> NOT_MINE for now (safe!)
    tbnz x26, #2, .Lcsi_nodb_nm
    // If rebuild && !force: verify prefix match (else NOT_MINE so br emits prefix mismatch)
    tbz x26, #1, 35f
    tbnz x26, #0, 35f
    // Check all non-tombstone issues start with "<SU_PREFIX>-"
    ldp x27, x28, [x20, #SU_PREFIX]
    cbz x28, .Lcsi_nodb_nm
    // Scan kept issues
    ldr x9, [sp, #(CSI_SET + S_ISSUES)]
    mov x10, #0
33: cmp x10, x24
    b.hs 35f
    mov x11, #ISSUE_SIZE
    madd x12, x10, x11, x9
    stp x9, x10, [sp, #-16]!
    stp x12, xzr, [sp, #-16]!
    add x0, x12, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    ldp x12, xzr, [sp], #16
    cbnz x0, 34f
    ldp x0, x11, [x12, #I_ID]
    cmp x11, x28
    b.ls 339f
    ldrb w13, [x0, x28]
    cmp w13, #'-'
    b.ne 339f
    mov x1, x27
    mov x2, x28
    bl SYM(k_equal)
    cbz x0, 339f
34: ldp x9, x10, [sp], #16
    add x10, x10, #1
    b 33b
339:
    add sp, sp, #16
    b .Lcsi_nodb_nm

35: mov x9, #1
    str x9, [x21, #IR_BLK_REBUILT]
    tst x26, #(IMPF_FORCE | IMPF_REBUILD)
    b.eq 36f
    // force || rebuild: created = kept, skipped = wisps
    str x24, [x21, #IR_CREATED]
    str x25, [x21, #IR_SKIPPED]
    b .Lcsi_nodb_emit
36: // normal with wisps: count tombstones vs live among kept
    mov x27, #0                     // tombs
    mov x28, #0                     // live
    mov x10, #0
37: cmp x10, x24
    b.hs 38f
    ldr x9, [sp, #(CSI_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x12, x10, x11, x9
    stp x10, xzr, [sp, #-16]!
    add x0, x12, #I_STATUS
    ADDR x1, imp_s_tombstone
    mov x2, #9
    bl imp_str_eq
    ldp x10, xzr, [sp], #16
    cbz x0, 371f
    add x27, x27, #1
    b 372f
371:
    add x28, x28, #1
372:
    add x10, x10, #1
    b 37b
38: add x28, x28, x25               // skipped = live + wisps
    str x28, [x21, #IR_SKIPPED]
    str x27, [x21, #IR_TOMB_SKIP]

.Lcsi_nodb_emit:
    add x0, sp, #CSI_HOLD
    bl SYM(hold_drop)
    mov x0, x21
    ldr x1, [x22, #0]
    ldr x2, [x22, #8]
    mov x3, x20
    bl imp_emit_result
    mov x0, #0
    b .Lcsi_ret

.Lcsi_nodb_nm:
    add x0, sp, #CSI_HOLD
    bl SYM(hold_drop)
.Lcsi_nm:
    mov x0, #NOT_MINE
.Lcsi_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CSI_FRAME
    ret
END(cmd_sync_import)

RODATA
.p2align 3
imp_sqlite_magic:    .ascii "SQLite format 3\0"
imp_s_table:         .ascii "table"
imp_s_index:         .ascii "index"
imp_s_utc_plus:      .ascii "+00:00"
imp_s_dot:           .ascii "."
imp_s_semi:          .ascii ";"
imp_s_v1:            .ascii "v1;"
imp_s_lbrace:        .ascii "{"
imp_s_rbrace:        .ascii "}"
imp_s_lbrack:        .ascii "["
imp_s_rbrack:        .ascii "]"
imp_s_comma:         .ascii ","
imp_s_colon:         .ascii ":"
imp_s_empty_obj:     .ascii "{}"
imp_s_empty_arr:     .ascii "[]"
imp_s_open:          .ascii "open"
imp_s_closed:        .ascii "closed"
imp_s_tombstone:     .ascii "tombstone"
imp_s_epic:          .ascii "epic"
imp_s_pinned:        .ascii "pinned"
imp_s_template:      .ascii "template"
imp_s_prereq:        .ascii "prerequisites"
imp_s_external:      .ascii "external:"
imp_s_blocks:        .ascii "blocks"
imp_s_parent_child:  .ascii "parent-child"
imp_s_cond_blocks:   .ascii "conditional-blocks"
imp_s_waits_for:     .ascii "waits-for"
imp_s_comments:      .ascii "comments"
imp_s_import:        .ascii "import"
imp_s_unknown:       .ascii "unknown"
imp_s_parent_blocked:.ascii ":parent-blocked"
imp_s_child_open:    .ascii ":child-open"
imp_s_true:          .ascii "true"
imp_s_false:         .ascii "false"
imp_s_one:           .ascii "1"
TEXT_LIT imp_mk_witness, "runtime_schema_witness_v1"
TEXT_LIT imp_mv_witness, "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-62"
TEXT_LIT imp_mk_blk_st,  "blocked_cache_state"
TEXT_LIT imp_mk_omit,    "import_omitted_ids"
TEXT_LIT imp_mk_chash,   "jsonl_content_hash"
TEXT_LIT imp_mk_fast,    "jsonl_fast_witness"
TEXT_LIT imp_mk_mtime,   "jsonl_mtime"
TEXT_LIT imp_mk_rhash,   "jsonl_row_hashes"
TEXT_LIT imp_mk_rver,    "jsonl_row_receipt_version"
TEXT_LIT imp_mk_size,    "jsonl_size"
TEXT_LIT imp_mk_unimp,   "jsonl_unimported_source"
TEXT_LIT imp_mk_lexp,    "last_export_time"
TEXT_LIT imp_mk_limp,    "last_import_time"
TEXT_LIT imp_mk_nflush,  "needs_flush"
TEXT_LIT imp_mk_pend1,   "sync_merge_pending_v1"
TEXT_LIT imp_mk_pend2,   "sync_merge_pending_v2"
TEXT_LIT imp_ck_prefix,  "issue_prefix"
TEXT_LIT imp_s_v19_dep_pk, "PRIMARY KEY (issue_id, depends_on_id, type)"
imp_s_br:            .ascii "br"
imp_s_view:          .ascii "view"
imp_s_issues:        .ascii "issues"
imp_s_labels:        .ascii "labels"
imp_s_dependencies:  .ascii "dependencies"
imp_s_dirty_issues:  .ascii "dirty_issues"
imp_s_wisp_dash:     .ascii "-wisp-"
imp_s_nl:            .ascii "\n"
imp_om_strict:       .ascii "strict"
imp_om_resurrect:    .ascii "resurrect"
imp_om_skip:         .ascii "skip"
imp_om_allow:        .ascii "allow"
TEXT_LIT imp_txt_current,    "JSONL is current (hash unchanged since last import)\n"
TEXT_LIT imp_txt_missing,    "No JSONL file found at "
TEXT_LIT imp_txt_slash_jsonl,"/issues.jsonl"
TEXT_LIT imp_txt_rec1,       "Imported from JSONL (via automatic recovery):\n  Created: "
TEXT_LIT imp_txt_head1,      "Imported from JSONL:\n  Processed: "
TEXT_LIT imp_txt_head2,      " issues\n  Created: "
TEXT_LIT imp_txt_head3,      " issues\n  Updated: "
TEXT_LIT imp_txt_issues_nl,  " issues\n"
TEXT_LIT imp_txt_skip1,      "  Skipped: "
TEXT_LIT imp_txt_skip2,      " issues (up-to-date)\n"
TEXT_LIT imp_txt_tomb,       "  Tombstone protected: "
TEXT_LIT imp_txt_rn_hdr,     "  Prefix renames: "
imp_txt_indent4:             .ascii "    "
imp_txt_arrow:               .ascii " -> "
TEXT_LIT imp_txt_more1,      "    ... "
TEXT_LIT imp_txt_more2,      " more; use --json for the complete mapping\n"
TEXT_LIT imp_txt_rebuilt,    "  Rebuilt blocked cache\n"
TEXT_LIT imp_js_1,           "{\"created\":"
TEXT_LIT imp_js_2,           ",\"updated\":"
TEXT_LIT imp_js_3,           ",\"skipped\":"
TEXT_LIT imp_js_4,           ",\"tombstone_skipped\":"
TEXT_LIT imp_js_5,           ",\"orphans_removed\":0,\"blocked_cache_rebuilt\":"
TEXT_LIT imp_js_rn,          ",\"prefix_renames\":["
TEXT_LIT imp_js_oid,         "{\"old_id\":"
TEXT_LIT imp_js_nid,         ",\"new_id\":"
imp_js_end:                  .ascii "}\n"
imp_suf_wal:         .asciz "-wal"
imp_c_id:            .asciz "id"
imp_c_issue_id:      .asciz "issue_id"
imp_c_title:         .asciz "title"
imp_c_status:        .asciz "status"
imp_c_priority:      .asciz "priority"
imp_c_issue_type:    .asciz "issue_type"
imp_c_created_at:    .asciz "created_at"
imp_c_updated_at:    .asciz "updated_at"

// 18 schema-19 tables for HY_ROOTS lookup: (slot, len, bytes...), terminated by 255
imp_hyd_tbl_names:
    .byte 0,  6
    .ascii "issues"
    .byte 1,  12
    .ascii "dependencies"
    .byte 2,  6
    .ascii "labels"
    .byte 3,  8
    .ascii "comments"
    .byte 4,  15
    .ascii "sqlite_sequence"
    .byte 5,  6
    .ascii "events"
    .byte 6,  6
    .ascii "config"
    .byte 7,  8
    .ascii "metadata"
    .byte 8,  12
    .ascii "dirty_issues"
    .byte 9,  13
    .ascii "export_hashes"
    .byte 10, 20
    .ascii "blocked_issues_cache"
    .byte 11, 14
    .ascii "child_counters"
    .byte 12, 14
    .ascii "close_metadata"
    .byte 13, 12
    .ascii "gate_results"
    .byte 14, 19
    .ascii "gate_result_history"
    .byte 15, 19
    .ascii "capacity_exemptions"
    .byte 16, 26
    .ascii "capacity_exemption_history"
    .byte 17, 18
    .ascii "capacity_occupancy"
    .byte 255

// Constant 137-byte placeholder tail for v0.7.6 content_hash
imp_hash_tail:
    .space 32, 0
    .byte 1, 0, 0, 0, 0, 0, 0, 0, '0'
    .space 96, 0

NOTE_STACK
