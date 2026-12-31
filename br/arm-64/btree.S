// btree.S (arm64): SQLite 3 page cache, freelist, record encoding, and B-tree writer (lane 4).
// Implements pager_open, pager_read, pager_write, pager_new, pager_free, record_make,
// table_put, table_drop, table_last, index_put, index_drop (api.h / page.h).
// Supports page sizes 512..65536 (with reserved bytes), payloads 1 byte to 5+ MB (overflow chains),
// multi-level splits/merges/redistributions, exact SQLite BINARY + NUMERIC (int/float) key ordering,
// and fast rightmost append for tables.
#include "asm.h"
#include "layout.h"
#include "db.h"
#include "page.h"

#define MAX_DEPTH      64
#define PATH_ENTRY_SZ  16   // { u32 pgno (0), u32 idx (4), u32 kind (8), u32 ncells (12) }
#define PE_PGNO        0
#define PE_IDX         4
#define PE_KIND        8
#define PE_NCELLS      12

#define DESC_SZ        16   // { uint8_t *ptr (0), uint64_t slot_len (8) }
#define DS_PTR         0
#define DS_LEN         8

#define SQLITE_VER_NUM 3052000

TEXT

// ============================================================================
// SECTION 1: Low-level memory, varint, overflow-math, and scratch helpers
// ============================================================================

// L_bt_memcpy(x0=dst, x1=src, x2=n): forward copy (non-overlapping). Clobbers x0-x5.
.p2align 2
L_bt_memcpy:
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

// L_bt_memmove(x0=dst, x1=src, x2=n): overlap-safe copy. Clobbers x0-x5.
.p2align 2
L_bt_memmove:
    cbz x2, 9f
    cmp x0, x1
    b.eq 9f
    b.lo L_bt_memcpy
    // Backward copy: dst > src
    add x0, x0, x2
    add x1, x1, x2
1:  cmp x2, #8
    b.lo 2f
    sub x0, x0, #8
    sub x1, x1, #8
    ldr x3, [x1]
    str x3, [x0]
    sub x2, x2, #8
    cbnz x2, 1b
    ret
2:  sub x0, x0, #1
    sub x1, x1, #1
    ldrb w3, [x1]
    strb w3, [x0]
    subs x2, x2, #1
    b.ne 2b
9:  ret

// L_bt_memzero(x0=dst, x1=n): zeroes n bytes. Clobbers x0-x3.
.p2align 2
L_bt_memzero:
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

// L_bt_varint_len(x0=val) -> x0 (1..9). Clobbers x0-x2.
.p2align 2
L_bt_varint_len:
    cbz x0, 1f
    clz x1, x0
    cmp x1, #8
    b.lo 2f                         // bits > 56 -> 9 bytes
    mov x2, #70
    sub x2, x2, x1                  // (64 - clz) + 6
    mov x1, #7
    udiv x0, x2, x1                 // 1..8
    ret
1:  mov x0, #1
    ret
2:  mov x0, #9
    ret

// L_bt_put_varint(x0=dst, x1=val) -> x0=next_dst. Clobbers x0-x6.
.p2align 2
L_bt_put_varint:
    cmp x1, #0x80
    b.hs 1f
    strb w1, [x0], #1
    ret
1:  // Check >= (1 << 56): 9-byte SQLite varint (last byte holds full 8 bits)
    lsr x2, x1, #56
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
2:  // 2..8 bytes: compute byte count n = (70 - clz(val)) / 7
    clz x2, x1
    mov x3, #70
    sub x3, x3, x2
    mov x4, #7
    udiv x2, x3, x4                 // n in 2..8
    add x5, x0, x2                  // next_dst
    sub x6, x5, #1                  // write from LSB backwards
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

// L_bt_get_varint(x0=ptr, x1=end) -> (x0=val, x1=next_ptr or 0). Clobbers x0-x7.
.p2align 2
L_bt_get_varint:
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

// L_bt_local_len(x0=usable, x1=total, w2=is_index) -> (x0=local, w1=has_ovfl). Clobbers x0-x6.
// SQLite fileformat2 §1.6:
//   X = is_index ? ((U - 12) * 64 / 255 - 23) : (U - 35)
//   M = ((U - 12) * 32 / 255) - 23
//   if total <= X: local = total, has_ovfl = 0
//   else: K = M + ((total - M) % (U - 4)); local = (K <= X) ? K : M; has_ovfl = 1
.p2align 2
L_bt_local_len:
    cbnz w2, 1f
    sub x3, x0, #35                 // X for table leaf
    b 2f
1:  sub x3, x0, #12
    lsl x3, x3, #6
    mov x4, #255
    udiv x3, x3, x4
    sub x3, x3, #23                 // X for index
2:  cmp x1, x3
    b.hi 3f
    mov x0, x1
    mov w1, #0
    ret
3:  sub x4, x0, #12
    lsl x4, x4, #5
    mov x5, #255
    udiv x4, x4, x5
    sub x4, x4, #23                 // M
    sub x5, x0, #4                  // room = U - 4
    sub x6, x1, x4                  // total - M
    udiv x2, x6, x5
    msub x2, x2, x5, x6             // (total - M) % room
    add x2, x4, x2                  // K
    cmp x2, x3
    csel x0, x2, x4, ls             // local = (K <= X) ? K : M
    mov w1, #1
    ret

// L_bt_ensure_scratch(x0=pager) -> x0=scratch (3 * page_size)
.p2align 2
L_bt_ensure_scratch:
    ldr x1, [x0, #PG_SCRATCH]
    cbnz x1, 1f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PG_PAGE_SIZE]
    add x0, x0, x0, lsl #1          // 3 * page_size
    bl SYM(arena_alloc)
    str x0, [x19, #PG_SCRATCH]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
1:  mov x0, x1
    ret

// L_bt_ensure_split_buf(x0=pager) -> x0=split_buf (9 * page_size)
.p2align 2
L_bt_ensure_split_buf:
    ldr x1, [x0, #PG_SPLIT_BUF]
    cbnz x1, 1f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #PG_PAGE_SIZE]
    add x0, x0, x0, lsl #3          // 9 * page_size
    str x0, [x19, #PG_SPLIT_CAP]
    bl SYM(arena_alloc)
    str x0, [x19, #PG_SPLIT_BUF]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
1:  mov x0, x1
    ret

// L_bt_ensure_ovf_buf(x0=pager, x1=need) -> x0=ovf_buf
.p2align 2
L_bt_ensure_ovf_buf:
    ldr x2, [x0, #PG_OVF_CAP]
    cmp x1, x2
    b.hi 1f
    ldr x0, [x0, #PG_OVF_BUF]
    cbnz x0, 2f
1:  stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    // Grow to max(need, 4096, old_cap * 2)
    ldr x2, [x19, #PG_OVF_CAP]
    lsl x2, x2, #1
    mov x3, #4096
    cmp x2, x3
    csel x2, x2, x3, hi
    cmp x20, x2
    csel x20, x20, x2, hi
    mov x0, x20
    bl SYM(arena_alloc)
    str x0, [x19, #PG_OVF_BUF]
    str x20, [x19, #PG_OVF_CAP]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
2:  ret

// ============================================================================
// SECTION 2: Pager and Freelist (pager_open, pager_read, pager_write, pager_new, pager_free)
// ============================================================================

// int64_t pager_open(DB *db, PAGER *out): 0 on success, NOT_MINE on invalid DB.
// Also supports brand-new DB when db->page_count == 0 && db->main.p == 0 (sets PGF_NO_COUNTER).
FN(pager_open)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // out
    bl SYM(mend_begin)
    // Zero PAGER (PG_SIZE = 128 bytes)
    mov x0, x20
    mov x1, #PG_SIZE
    bl L_bt_memzero
    cbz x19, 9f
    ldr x21, [x19, #DB_PAGE_SIZE]
    ldr x22, [x19, #DB_USABLE]
    // Validate page_size: power of 2 in [512, 65536]
    cmp x21, #512
    b.lo 9f
    mov x0, #65536
    cmp x21, x0
    b.hi 9f
    sub x0, x21, #1
    tst x21, x0
    b.ne 9f
    // Validate usable in [480, page_size]
    cmp x22, #480
    b.lo 9f
    cmp x22, x21
    b.hi 9f
    ldr x9, [x19, #DB_PAGE_COUNT]
    mov x10, #0x7fffffff
    cmp x9, x10
    b.hi 9f
    cbnz x9, 1f
    // page_count == 0: only valid if db->main.p == 0 (fresh DB)
    ldr x10, [x19, #DB_MAIN]
    cbnz x10, 9f
    mov w10, #PGF_NO_COUNTER
    str w10, [x20, #PG_FLAGS]
    b 2f
1:  // Existing DB: verify page 1 readable, no auto-vacuum (largest_root == 0), UTF-8 encoding (1)
    mov x0, x19
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 9f
    ldr w1, [x0, #52]               // largest_root_btree_page
    cbnz w1, 9f
    ldr w1, [x0, #56]               // text encoding (0 or 1 = UTF-8)
    rev w1, w1
    cmp w1, #1
    b.hi 9f
    ldr x9, [x19, #DB_PAGE_COUNT]
2:  str x19, [x20, #PG_DB]
    str x21, [x20, #PG_PAGE_SIZE]
    str x22, [x20, #PG_USABLE]
    str w9, [x20, #PG_PAGE_COUNT]
    str w9, [x20, #PG_ORIG_PAGES]
    // Allocate pages pointer table: cap = max(page_count + 64, 128)
    add x21, x9, #64
    cmp x21, #128
    mov x0, #128
    csel x21, x21, x0, hs
    str w21, [x20, #PG_CAP]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    str x0, [x20, #PG_PAGES]
    // Allocate dirty list: dirty_cap = 64
    mov w21, #64
    str w21, [x20, #PG_DIRTY_CAP]
    mov x0, #(64 * 4)
    bl SYM(arena_alloc)
    str x0, [x20, #PG_DIRTY]
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(pager_open)

// const uint8_t *pager_read(PAGER *pager, uint32_t page): O(1) read in place or dirty copy, 0 if out of range.
FN(pager_read)
    mov w1, w1                      // zero-extend pgno
    cbz x1, 9f
    ldr w2, [x0, #PG_PAGE_COUNT]
    cmp x1, x2
    b.hi 9f
    ldr w3, [x0, #PG_CAP]
    cmp x1, x3
    b.hs 1f
    ldr x4, [x0, #PG_PAGES]
    ldr x5, [x4, x1, lsl #3]
    cbnz x5, 2f
1:  ldr x0, [x0, #PG_DB]
    cbz x0, 9f
    b SYM(db_page)
2:  mov x0, x5
    ret
9:  mov x0, #0
    ret
END(pager_read)

// Internal helper: L_bt_pager_grow_pages(x0=pager, x1=need_pgno) -> x0=pages_ptr
.p2align 2
L_bt_pager_grow_pages:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr w20, [x19, #PG_CAP]         // old_cap
    lsl x21, x20, #1
    add x22, x1, #64
    cmp x21, x22
    csel x21, x21, x22, hs          // new_cap
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0                     // new_pages
    ldr x1, [x19, #PG_PAGES]        // old_pages
    lsl x2, x20, #3                 // old_cap * 8
    bl L_bt_memcpy
    str x22, [x19, #PG_PAGES]
    str w21, [x19, #PG_CAP]
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// uint8_t *pager_write(PAGER *pager, uint32_t page): copy-on-first-write into arena; bumps page 1 counters on first write.
FN(pager_write)
    mov w1, w1                      // zero-extend pgno
    cbz x1, 9f
    ldr w2, [x0, #PG_PAGE_COUNT]
    cmp x1, x2
    b.hi 9f
    // Fast path: already dirty and within cap
    ldr w3, [x0, #PG_CAP]
    cmp x1, x3
    b.hs 1f
    ldr x4, [x0, #PG_PAGES]
    ldr x5, [x4, x1, lsl #3]
    cbnz x5, 8f
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // pgno
    // On first write to an existing DB, ensure page 1 counters are bumped first
    ldr w2, [x19, #PG_FLAGS]
    tst w2, #(PGF_MODIFIED | PGF_NO_COUNTER)
    b.ne 2f
    cmp x20, #1
    b.eq 2f
    // Mark PGF_MODIFIED and dirty page 1 (which bumps counters below)
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
2:  // Ensure PG_PAGES has capacity > pgno
    ldr w3, [x19, #PG_CAP]
    cmp x20, x3
    b.lo 3f
    mov x0, x19
    mov x1, x20
    bl L_bt_pager_grow_pages
3:  // Allocate page_size bytes (zeroed by arena_alloc)
    ldr x21, [x19, #PG_PAGE_SIZE]
    mov x0, x21
    bl SYM(arena_alloc)
    mov x22, x0                     // new buf
    // If pgno <= orig_pages && db != 0, copy existing bytes
    ldr w2, [x19, #PG_ORIG_PAGES]
    cmp x20, x2
    b.hi 4f
    ldr x0, [x19, #PG_DB]
    cbz x0, 4f
    mov x1, x20
    bl SYM(db_page)
    cbz x0, 4f
    mov x1, x0                      // src
    mov x0, x22                     // dst
    mov x2, x21                     // page_size
    bl L_bt_memcpy
4:  // Record pages[pgno] = buf
    ldr x4, [x19, #PG_PAGES]
    str x22, [x4, x20, lsl #3]
    // Append pgno to dirty list
    ldr w5, [x19, #PG_NDIRTY]
    ldr w6, [x19, #PG_DIRTY_CAP]
    cmp w5, w6
    b.lo 5f
    lsl w6, w6, #1
    str w6, [x19, #PG_DIRTY_CAP]
    lsl x0, x6, #2
    bl SYM(arena_alloc)
    mov x21, x0                     // new dirty list
    ldr x1, [x19, #PG_DIRTY]
    ldr w5, [x19, #PG_NDIRTY]
    lsl x2, x5, #2
    bl L_bt_memcpy
    str x21, [x19, #PG_DIRTY]
    ldr w5, [x19, #PG_NDIRTY]
5:  ldr x4, [x19, #PG_DIRTY]
    str w20, [x4, x5, lsl #2]
    add w5, w5, #1
    str w5, [x19, #PG_NDIRTY]
    // If page == 1 and !(flags & (PGF_MODIFIED | PGF_NO_COUNTER)), bump change_counter & version_valid_for
    cmp x20, #1
    b.ne 6f
    ldr w2, [x19, #PG_FLAGS]
    tst w2, #(PGF_MODIFIED | PGF_NO_COUNTER)
    b.ne 6f
    orr w2, w2, #PGF_MODIFIED
    str w2, [x19, #PG_FLAGS]
    ldr w3, [x22, #24]
    rev w3, w3
    add w3, w3, #1
    rev w3, w3
    str w3, [x22, #24]              // file_change_counter
    str w3, [x22, #92]              // version_valid_for
    ldr w4, [x19, #PG_PAGE_COUNT]
    rev w4, w4
    str w4, [x22, #28]              // db_size_pages
    ldr w4, [x22, #96]
    cbnz w4, 6f
    NUMBER w4, SQLITE_VER_NUM
    rev w4, w4
    str w4, [x22, #96]
6:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
8:  mov x0, x5
    ret
9:  mov x0, #0
    ret
END(pager_write)

// Internal helper: L_bt_pending_pgno(x0=page_size) -> x0 = (0x40000000 / page_size) + 1
.p2align 2
L_bt_pending_pgno:
    mov x1, #1
    lsl x1, x1, #30                 // 0x40000000
    udiv x0, x1, x0
    add x0, x0, #1
    ret

// uint32_t pager_new(PAGER *pager): allocates from freelist if non-empty, else grows DB (skipping lock-byte page).
// Returns pgno (>= 1), or 0 on corrupt freelist.
FN(pager_new)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // pager
    ldr w20, [x19, #PG_PAGE_COUNT]
    cbz w20, 20f                    // brand-new DB: allocate page 1 directly
    ldr w1, [x19, #PG_FLAGS]
    tbnz w1, #1, 20f                // PGF_NO_COUNTER: no freelist yet
    // Inspect page 1 freelist header
    mov x0, x19
    mov w1, #1
    bl SYM(pager_read)
    cbz x0, 99f
    ldr w21, [x0, #32]
    rev w21, w21                    // trunk pgno
    ldr w22, [x0, #36]
    rev w22, w22                    // freelist count
    cbz w21, 15f
    cbz w22, 99f                    // trunk != 0 && count == 0 -> corrupt
    // Validate trunk in [2..page_count]
    cmp w21, #2
    b.lo 99f
    cmp w21, w20
    b.hi 99f
    mov x0, x19
    mov w1, w21
    bl SYM(pager_read)
    cbz x0, 99f
    ldr w23, [x0, #0]
    rev w23, w23                    // next_trunk
    ldr w24, [x0, #4]
    rev w24, w24                    // nleaves
    // Validate nleaves <= (usable - 8) / 4 and next_trunk <= page_count and next_trunk != trunk
    ldr x1, [x19, #PG_USABLE]
    sub x1, x1, #8
    lsr x1, x1, #2
    cmp x24, x1
    b.hi 99f
    cmp w23, w20
    b.hi 99f
    cmp w23, w21
    b.eq 99f
    cbz w24, 10f
    // Pop last leaf from trunk
    sub w24, w24, #1
    add x2, x0, #8
    ldr w23, [x2, x24, lsl #2]
    rev w23, w23                    // leaf pgno
    cmp w23, #2
    b.lo 99f
    cmp w23, w20
    b.hi 99f
    // Reject pending-byte page if ever in corrupt freelist
    ldr x0, [x19, #PG_PAGE_SIZE]
    bl L_bt_pending_pgno
    cmp x23, x0
    b.eq 99f
    // Update trunk page
    mov x0, x19
    mov w1, w21
    bl SYM(pager_write)
    cbz x0, 99f
    rev w1, w24
    str w1, [x0, #4]
    add x2, x0, #8
    str wzr, [x2, x24, lsl #2]
    // Update page 1 freelist count
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 99f
    sub w22, w22, #1
    rev w1, w22
    str w1, [x0, #36]
    // Dirty and zero the popped leaf page
    mov x0, x19
    mov w1, w23
    bl SYM(pager_write)
    cbz x0, 99f
    ldr x1, [x19, #PG_PAGE_SIZE]
    bl L_bt_memzero
    mov w0, w23
    b 90f

10: // Trunk has 0 leaves: pop trunk itself!
    sub w22, w22, #1
    // Consistency: (count == 0) iff (next_trunk == 0)
    cbz w22, 11f
    cbz w23, 99f
    b 12f
11: cbnz w23, 99f
12: mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 99f
    rev w1, w23
    str w1, [x0, #32]
    rev w1, w22
    str w1, [x0, #36]
    // Dirty and zero the popped trunk page
    mov x0, x19
    mov w1, w21
    bl SYM(pager_write)
    cbz x0, 99f
    ldr x1, [x19, #PG_PAGE_SIZE]
    bl L_bt_memzero
    mov w0, w21
    b 90f

15: cbnz w22, 99f                   // trunk == 0 && count != 0 -> corrupt
20: // Allocate past the end of the database
    add w21, w20, #1
    cmp w21, w20
    b.ls 99f                        // u32 overflow guard
    ldr x0, [x19, #PG_PAGE_SIZE]
    bl L_bt_pending_pgno
    cmp x21, x0
    b.ne 21f
    // Skip SQLite pending-byte page (leave it zeroed)
    str w21, [x19, #PG_PAGE_COUNT]
    mov x0, x19
    mov w1, w21
    bl SYM(pager_write)
    cbz x0, 99f
    add w21, w21, #1
21: str w21, [x19, #PG_PAGE_COUNT]
    mov x0, x19
    mov w1, w21
    bl SYM(pager_write)
    cbz x0, 99f
    // Zero it in case it was somehow reused
    ldr x1, [x19, #PG_PAGE_SIZE]
    bl L_bt_memzero
    // Update page 1 db_size_pages (offset 28) if pgno > 1 and not PGF_NO_COUNTER
    cmp w21, #1
    b.eq 22f
    ldr w1, [x19, #PG_FLAGS]
    tbnz w1, #1, 22f
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 99f
    rev w1, w21
    str w1, [x0, #28]
22: mov w0, w21
    b 90f

99: mov w0, #0
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(pager_new)

// void pager_free(PAGER *pager, uint32_t page): pushes page onto SQLite freelist.
FN(pager_free)
    mov w1, w1
    cmp w1, #2
    b.lo 99f                        // never free page 0 or page 1
    ldr w2, [x0, #PG_PAGE_COUNT]
    cmp w1, w2
    b.hi 99f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov w20, w1                     // page to free
    // Never free pending-byte page
    ldr x0, [x19, #PG_PAGE_SIZE]
    bl L_bt_pending_pgno
    cmp x20, x0
    b.eq 90f
    // Read/dirty page 1
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 90f
    mov x21, x0                     // p1
    ldr w22, [x21, #32]
    rev w22, w22                    // trunk
    cbz w22, 10f
    // Try appending page as a leaf on existing trunk
    mov x0, x19
    mov w1, w22
    bl SYM(pager_read)
    cbz x0, 10f
    ldr w2, [x0, #4]
    rev w2, w2                      // nleaves
    ldr x3, [x19, #PG_USABLE]
    sub x3, x3, #8
    lsr x3, x3, #2                  // max_leaves = (usable - 8) / 4
    cmp x2, x3
    b.hs 10f                        // trunk full -> make `page` new trunk
    // Dirty trunk and append leaf
    mov x0, x19
    mov w1, w22
    bl SYM(pager_write)
    cbz x0, 90f
    ldr w2, [x0, #4]
    rev w2, w2
    add x3, x0, #8
    rev w4, w20
    str w4, [x3, x2, lsl #2]
    add w2, w2, #1
    rev w2, w2
    str w2, [x0, #4]
    // Increment page 1 freelist count
    ldr w3, [x21, #36]
    rev w3, w3
    add w3, w3, #1
    rev w3, w3
    str w3, [x21, #36]
    b 90f

10: // Make `page` the new first trunk page (next = old trunk, nleaves = 0)
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 90f
    stp x0, xzr, [sp, #-16]!
    ldr x1, [x19, #PG_PAGE_SIZE]
    bl L_bt_memzero
    ldp x0, xzr, [sp], #16
    rev w1, w22
    str w1, [x0, #0]                // next_trunk = old trunk
    str wzr, [x0, #4]               // nleaves = 0
    // Update page 1 first_trunk & freelist_count
    rev w1, w20
    str w1, [x21, #32]
    ldr w3, [x21, #36]
    rev w3, w3
    add w3, w3, #1
    rev w3, w3
    str w3, [x21, #36]
90: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
99: ret
END(pager_free)

// ============================================================================
// SECTION 3: record_make & exact SQLite record comparison (NULL < NUM < TEXT < BLOB)
// ============================================================================

// Internal leaf helper: L_bt_val_serial(x0=const DB_VAL *v) -> (x0=serial_type, x1=body_len).
// Shortest integer encoding; NaN float -> NULL (0). Clobbers x0-x5.
.p2align 2
L_bt_val_serial:
    ldr x2, [x0, #DV_TYPE]
    cbz x2, 10f                     // NULL
    cmp x2, #DB_VAL_INT
    b.eq 20f
    cmp x2, #DB_VAL_FLOAT
    b.eq 30f
    cmp x2, #DB_VAL_TEXT
    b.eq 40f
    cmp x2, #DB_VAL_BLOB
    b.eq 50f
10: mov x0, #0
    mov x1, #0
    ret
20: ldr x3, [x0, #DV_INT]
    cbz x3, 28f                     // 0 -> st 8
    cmp x3, #1
    b.eq 29f                        // 1 -> st 9
    sxtb x4, w3
    cmp x4, x3
    b.eq 21f                        // 1 byte -> st 1
    sxth x4, w3
    cmp x4, x3
    b.eq 22f                        // 2 bytes -> st 2
    lsl x4, x3, #40
    asr x4, x4, #40
    cmp x4, x3
    b.eq 23f                        // 3 bytes -> st 3
    sxtw x4, w3
    cmp x4, x3
    b.eq 24f                        // 4 bytes -> st 4
    lsl x4, x3, #16
    asr x4, x4, #16
    cmp x4, x3
    b.eq 25f                        // 6 bytes -> st 5
    mov x0, #6
    mov x1, #8
    ret
21: mov x0, #1
    mov x1, #1
    ret
22: mov x0, #2
    mov x1, #2
    ret
23: mov x0, #3
    mov x1, #3
    ret
24: mov x0, #4
    mov x1, #4
    ret
25: mov x0, #5
    mov x1, #6
    ret
28: mov x0, #8
    mov x1, #0
    ret
29: mov x0, #9
    mov x1, #0
    ret
30: // FLOAT: check NaN (exp == 0x7ff && frac != 0) -> NULL
    ldr x3, [x0, #DV_INT]
    ubfx x4, x3, #52, #11
    cmp x4, #0x7ff
    b.ne 31f
    ubfx x5, x3, #0, #52
    cbnz x5, 10b
31: mov x0, #7
    mov x1, #8
    ret
40: ldr x1, [x0, #DV_LEN]
    lsl x0, x1, #1
    add x0, x0, #13
    ret
50: ldr x1, [x0, #DV_LEN]
    lsl x0, x1, #1
    add x0, x0, #12
    ret

// void record_make(const DB_VAL *values, uint64_t count, STR *out)
// Encodes SQLite record into arena_alloc'd buffer with shortest integer serial types.
FN(record_make)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // values
    mov x20, x1                     // count
    mov x21, x2                     // out
    // Pass 1: sum types_bytes (x22) and body_bytes (x23)
    mov x22, #0
    mov x23, #0
    mov x24, #0                     // i
1:  cmp x24, x20
    b.hs 2f
    add x0, x24, x24, lsl #1        // i * 3
    add x0, x19, x0, lsl #3         // &values[i]
    bl L_bt_val_serial              // x0=st, x1=blen
    add x23, x23, x1
    bl L_bt_varint_len
    add x22, x22, x0
    add x24, x24, #1
    b 1b
2:  // Solve hlen_len = varint_len(types_bytes + hlen_len)
    mov x24, #1                     // hlen_len
3:  add x25, x22, x24               // hdr_size
    mov x0, x25
    bl L_bt_varint_len
    cmp x0, x24
    b.eq 4f
    mov x24, x0
    b 3b
4:  // total_size = hdr_size (x25) + body_bytes (x23)
    add x26, x25, x23
    mov x0, x26
    bl SYM(arena_alloc)
    stp x0, x26, [x21]
    // Pass 2: write header and body
    add x23, x0, x25                // x23 = bcur
    mov x1, x25
    bl L_bt_put_varint
    mov x22, x0                     // x22 = hcur
    mov x24, #0                     // i
5:  cmp x24, x20
    b.hs 9f
    add x25, x24, x24, lsl #1
    add x25, x19, x25, lsl #3       // &values[i]
    mov x0, x25
    bl L_bt_val_serial              // x0=st, x1=blen
    mov x26, x0                     // save st
    mov x1, x0
    mov x0, x22
    bl L_bt_put_varint
    mov x22, x0
    // Write body for serial type x26
    cmp x26, #12
    b.hs 60f                        // TEXT or BLOB
    cbz x26, 70f                    // NULL
    cmp x26, #8
    b.hs 70f                        // 8 (0) or 9 (1)
    ldr x1, [x25, #DV_INT]
    cmp x26, #1
    b.eq 51f
    cmp x26, #2
    b.eq 52f
    cmp x26, #3
    b.eq 53f
    cmp x26, #4
    b.eq 54f
    cmp x26, #5
    b.eq 55f
    // st 6 (8-byte int) or st 7 (8-byte float): BE 64-bit
    rev x1, x1
    str x1, [x23], #8
    b 70f
51: strb w1, [x23], #1
    b 70f
52: rev16 w1, w1
    strh w1, [x23], #2
    b 70f
53: lsr x2, x1, #16
    strb w2, [x23, #0]
    lsr x2, x1, #8
    strb w2, [x23, #1]
    strb w1, [x23, #2]
    add x23, x23, #3
    b 70f
54: rev w1, w1
    str w1, [x23], #4
    b 70f
55: // 6-byte BE int
    lsr x2, x1, #16
    rev w2, w2
    str w2, [x23, #0]
    rev16 w1, w1
    strh w1, [x23, #4]
    add x23, x23, #6
    b 70f
60: // TEXT or BLOB: copy DV_LEN bytes from DV_PTR
    ldp x1, x2, [x25, #DV_PTR]
    cbz x2, 70f
    mov x0, x23
    add x23, x23, x2
    bl L_bt_memcpy
70: add x24, x24, #1
    b 5b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(record_make)

// Internal leaf helper: L_bt_parse_val(x0=st, x1=dptr, x2=dend, x3=DB_VAL *out_or_0) -> x0=next_dptr or 0.
// Same rules as db.S::L_parse_val; NaN float normalized to DB_VAL_NULL. Clobbers x0-x7.
.p2align 2
L_bt_parse_val:
    cmp x0, #12
    b.hs 12f
    cbz x0, 100f
    cmp x0, #8
    b.eq 108f
    cmp x0, #9
    b.eq 109f
    cmp x0, #10
    b.hs 99f                        // 10, 11 reserved
    cmp x0, #7
    b.eq 107f
    cmp x0, #5
    b.lo 1f
    b.eq 5f
    // st == 6: 8-byte int
    sub x4, x2, x1
    cmp x4, #8
    b.lo 99f
    cbz x3, 60f
    ldr x5, [x1]
    rev x5, x5
    mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
60: add x0, x1, #8
    ret
5:  // st == 5: 6-byte BE signed int
    sub x4, x2, x1
    cmp x4, #6
    b.lo 99f
    cbz x3, 50f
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
50: add x0, x1, #6
    ret
1:  sub x4, x2, x1
    cmp x4, x0
    b.lo 99f
    cbz x3, 19f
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
19: add x0, x1, x0
    ret
100:
    cbz x3, 1001f
    stp xzr, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1001:
    mov x0, x1
    ret
108:
    cbz x3, 1081f
    mov x6, #DB_VAL_INT
    stp x6, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1081:
    mov x0, x1
    ret
109:
    cbz x3, 1091f
    mov x6, #DB_VAL_INT
    mov x5, #1
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1091:
    mov x0, x1
    ret
107:
    sub x4, x2, x1
    cmp x4, #8
    b.lo 99f
    cbz x3, 1071f
    ldr x5, [x1]
    rev x5, x5
    // Treat NaN as NULL for SQLite ordering
    ubfx x6, x5, #52, #11
    cmp x6, #0x7ff
    b.ne 1070f
    ubfx x7, x5, #0, #52
    cbz x7, 1070f
    stp xzr, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
    b 1071f
1070:
    mov x6, #DB_VAL_FLOAT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1071:
    add x0, x1, #8
    ret
12: sub x4, x0, #12
    lsr x4, x4, #1
    sub x5, x2, x1
    cmp x4, x5
    b.hi 99f
    cbz x3, 121f
    tst x0, #1
    mov x6, #DB_VAL_TEXT
    mov x7, #DB_VAL_BLOB
    csel x6, x6, x7, ne
    stp x6, x1, [x3, #DV_TYPE]
    str x4, [x3, #DV_LEN]
121:
    add x0, x1, x4
    ret
99: mov x0, #0
    ret

// Internal leaf helper: L_bt_cmp_int_float(x0=int64 i, x1=uint64 f_bits) -> x0 (-1, 0, +1).
// Exact mathematical comparison matching sqlite3IntFloatCompare, pure integer bit ops (a2x-safe).
// Clobbers x0-x7.
.p2align 2
L_bt_cmp_int_float:
    // Check f == +/-0.0
    lsl x2, x1, #1
    cbnz x2, 1f
    cmp x0, #0
    b.lt 80f
    b.gt 81f
    mov x0, #0
    ret
1:  // sign = x2 (0 pos, 1 neg)
    lsr x2, x1, #63
    cbnz x2, 2f
    // f > 0: if i <= 0 -> i < f (-1)
    cmp x0, #0
    b.le 80f
    mov x3, x0                      // abs_i = i
    b 3f
2:  // f < 0: if i >= 0 -> i > f (+1)
    cmp x0, #0
    b.ge 81f
    neg x3, x0                      // abs_i = -i (works for INT64_MIN -> 2^63)
3:  // Compare abs_i (x3 >= 1) vs |f|; negate final answer if sign (x2) == 1.
    ubfx x4, x1, #52, #11           // exp (biased by 1023)
    ubfx x5, x1, #0, #52            // frac
    cmp x4, #0x7ff
    b.eq 40f                        // |f| == +inf -> abs_i < |f|
    cmp x4, #1023
    b.lo 41f                        // |f| < 1.0 -> abs_i > |f|
    cmp x4, #1086
    b.hi 40f                        // |f| >= 2^64 -> abs_i < |f|
    b.eq 35f                        // exp == 1086: |f| in [2^63, 2^64)
    // 1023 <= exp <= 1085 -> e = exp - 1023 in [0..62]
    sub x4, x4, #1023               // e
    mov x6, #1
    lsl x6, x6, #52
    orr x5, x5, x6                  // sig = (1 << 52) | frac
    cmp x4, #52
    b.lo 32f
    // e >= 52: |f| is exact integer sig << (e - 52)
    sub x6, x4, #52
    lsl x5, x5, x6
    cmp x3, x5
    b.lo 40f
    b.hi 41f
    mov x0, #0
    ret
32: // 0 <= e < 52: f_int = sig >> (52 - e), f_rem = sig << (12 + e)
    mov x6, #52
    sub x6, x6, x4
    lsr x7, x5, x6                  // f_int
    cmp x3, x7
    b.lo 40f
    b.hi 41f
    add x6, x4, #12
    lsl x7, x5, x6                  // fractional bits
    cbnz x7, 40f                    // abs_i == floor(|f|) < |f|
    mov x0, #0
    ret
35: // exp == 1086: abs_i <= 2^63; equal iff abs_i == 2^63 && frac == 0
    mov x6, #1
    lsl x6, x6, #63
    cmp x3, x6
    b.lo 40f
    cbnz x5, 40f
    mov x0, #0
    ret
40: // abs_i < |f|: return -1 if pos, +1 if neg
    mov x0, #-1
    mov x1, #1
    cmp x2, #0
    csel x0, x0, x1, eq
    ret
41: // abs_i > |f|: return +1 if pos, -1 if neg
    mov x0, #1
    mov x1, #-1
    cmp x2, #0
    csel x0, x0, x1, eq
    ret
80: mov x0, #-1
    ret
81: mov x0, #1
    ret

// Internal leaf helper: L_bt_cmp_val(x0=const DB_VAL *a, x1=const DB_VAL *b) -> x0 (-1, 0, +1).
// Exact SQLite BINARY storage-class ordering: NULL < (INT, FLOAT) < TEXT < BLOB. Clobbers x0-x7.
.p2align 2
L_bt_cmp_val:
    ldr x2, [x0, #DV_TYPE]
    ldr x3, [x1, #DV_TYPE]
    // Map type to storage class: NULL(0)->0, INT(1)/FLOAT(2)->1, TEXT(3)->2, BLOB(4)->3
    mov x4, #1
    cmp x2, #DB_VAL_FLOAT
    csel x4, x4, x2, eq
    mov x5, #1
    cmp x3, #DB_VAL_FLOAT
    csel x5, x5, x3, eq
    cmp x4, x5
    b.lo 80f
    b.hi 81f
    // Same storage class (x4 == x5)
    cbz x4, 82f                     // NULL == NULL
    cmp x4, #1
    b.ne 30f                        // TEXT or BLOB
    // NUMERIC: INT/FLOAT
    ldr x4, [x0, #DV_INT]
    ldr x5, [x1, #DV_INT]
    cmp x2, x3
    b.ne 20f
    cmp x2, #DB_VAL_FLOAT
    b.eq 10f
    // INT vs INT
    cmp x4, x5
    b.lt 80f
    b.gt 81f
    mov x0, #0
    ret
10: // FLOAT vs FLOAT: map IEEE-754 non-NaN bits to unsigned monotone key
    lsl x6, x4, #1
    cmp x6, #0
    csel x4, xzr, x4, eq            // -0.0 -> +0.0
    lsl x6, x5, #1
    cmp x6, #0
    csel x5, xzr, x5, eq
    mov x7, #1
    lsl x7, x7, #63
    asr x6, x4, #63
    orr x6, x6, x7
    eor x4, x4, x6
    asr x6, x5, #63
    orr x6, x6, x7
    eor x5, x5, x6
    cmp x4, x5
    b.lo 80f
    b.hi 81f
    mov x0, #0
    ret
20: // Mixed INT vs FLOAT
    cmp x2, #DB_VAL_INT
    b.ne 21f
    mov x0, x4
    mov x1, x5
    b L_bt_cmp_int_float
21: // FLOAT vs INT: negate cmp_int_float(b, a)
    mov x0, x5
    mov x1, x4
    mov x15, x30
    bl L_bt_cmp_int_float
    neg x0, x0
    ret x15
30: // TEXT vs TEXT or BLOB vs BLOB: unsigned bytes then length
    ldp x2, x3, [x0, #DV_PTR]       // a.p, a.n
    ldp x4, x5, [x1, #DV_PTR]       // b.p, b.n
    cmp x3, x5
    csel x6, x3, x5, lo             // min_len
    cbz x6, 35f
31: cmp x6, #8
    b.lo 33f
    ldr x0, [x2]
    ldr x1, [x4]
    cmp x0, x1
    b.ne 32f
    add x2, x2, #8
    add x4, x4, #8
    sub x6, x6, #8
    cbnz x6, 31b
    b 35f
32: rev x0, x0
    rev x1, x1
    cmp x0, x1
    b.lo 80f
    b 81f
33: ldrb w0, [x2], #1
    ldrb w1, [x4], #1
    cmp w0, w1
    b.lo 80f
    b.hi 81f
    subs x6, x6, #1
    b.ne 33b
35: cmp x3, x5
    b.lo 80f
    b.hi 81f
82: mov x0, #0
    ret
80: mov x0, #-1
    ret
81: mov x0, #1
    ret

// L_bt_record_validate(x0=p, x1=n) -> x0 (0 if valid SQLite record, NOT_MINE else).
.p2align 2
L_bt_record_validate:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x0, 9f
    cbz x1, 9f
    mov x19, x0                     // start
    add x20, x0, x1                 // end
    mov x1, x20
    bl L_bt_get_varint
    cbz x1, 9f
    sub x2, x20, x19
    cmp x0, x2
    b.hi 9f
    add x21, x19, x0                // hdr_end
    cmp x1, x21
    b.hi 9f
    mov x19, x1                     // hcur
    mov x22, x21                    // dcur
1:  cmp x19, x21
    b.hs 2f
    mov x0, x19
    mov x1, x21
    bl L_bt_get_varint
    cbz x1, 9f
    mov x19, x1
    mov x1, x22
    mov x2, x20
    mov x3, #0
    bl L_bt_parse_val
    cbz x0, 9f
    mov x22, x0
    b 1b
2:  cmp x19, x21
    b.ne 9f
    cmp x22, x20
    b.ne 9f
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// L_bt_record_cmp(x0=a_p, x1=a_n, x2=b_p, x3=b_n) -> x0 (-1, 0, +1, or -2 on corrupt record).
// Streaming parallel decode: early-exits on first differing column with zero allocation.
.p2align 2
L_bt_record_cmp:
    // Frame: 96 saved regs + 48 bytes for two DB_VALs (sp+96, sp+120) = 144 bytes
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    cbz x0, 99f
    cbz x1, 99f
    cbz x2, 99f
    cbz x3, 99f
    mov x19, x0                     // a_start
    add x20, x0, x1                 // a_end
    mov x23, x2                     // b_start
    add x24, x2, x3                 // b_end
    // Decode A header size
    mov x0, x19
    mov x1, x20
    bl L_bt_get_varint
    cbz x1, 99f
    sub x2, x20, x19
    cmp x0, x2
    b.hi 99f
    add x21, x19, x0                // a_hdr_end
    cmp x1, x21
    b.hi 99f
    mov x19, x1                     // a_hcur
    mov x22, x21                    // a_dcur
    // Decode B header size
    mov x0, x23
    mov x1, x24
    bl L_bt_get_varint
    cbz x1, 99f
    sub x2, x24, x23
    cmp x0, x2
    b.hi 99f
    add x25, x23, x0                // b_hdr_end
    cmp x1, x25
    b.hi 99f
    mov x23, x1                     // b_hcur
    mov x26, x25                    // b_dcur
    // Compare column by column
1:  cmp x19, x21
    b.hs 5f
    cmp x23, x25
    b.hs 6f                         // A has more cols than B -> +1
    // Parse one column from A into [sp, #96]
    mov x0, x19
    mov x1, x21
    bl L_bt_get_varint
    cbz x1, 99f
    mov x19, x1
    mov x1, x22
    mov x2, x20
    add x3, sp, #96
    bl L_bt_parse_val
    cbz x0, 99f
    mov x22, x0
    // Parse one column from B into [sp, #120]
    mov x0, x23
    mov x1, x25
    bl L_bt_get_varint
    cbz x1, 99f
    mov x23, x1
    mov x1, x26
    mov x2, x24
    add x3, sp, #120
    bl L_bt_parse_val
    cbz x0, 99f
    mov x26, x0
    // Compare valA vs valB
    add x0, sp, #96
    add x1, sp, #120
    bl L_bt_cmp_val
    cbnz x0, 90f
    b 1b
5:  cmp x23, x25
    b.lo 7f                         // B has more cols than A -> -1
    mov x0, #0
    b 90f
6:  mov x0, #1
    b 90f
7:  mov x0, #-1
    b 90f
99: mov x0, #-2
90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ============================================================================
// SECTION 4: Page Header Validation, Cell Inspection, Overflow, Drop, Insert, Defrag, Rebuild
// ============================================================================

// L_bt_check_page(x0=pager, w1=pgno, w2=want_index [0=tbl, 1=idx, 2=any])
// Returns: (x0=page_ptr or 0, w1=kind, w2=ncells, w3=ptr_start).
.p2align 2
L_bt_check_page:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov w20, w1                     // pgno
    mov w21, w2                     // want_index
    bl SYM(pager_read)
    cbz x0, 9f
    mov x22, x0
    cmp w20, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    ldrb w1, [x22, x4]              // kind
    cmp w21, #0
    b.eq 1f
    cmp w21, #1
    b.eq 2f
    cmp w1, #0x0d
    b.eq 3f
    cmp w1, #0x05
    b.eq 3f
    cmp w1, #0x0a
    b.eq 3f
    cmp w1, #0x02
    b.eq 3f
    b 9f
1:  cmp w1, #0x0d
    b.eq 3f
    cmp w1, #0x05
    b.eq 3f
    b 9f
2:  cmp w1, #0x0a
    b.eq 3f
    cmp w1, #0x02
    b.ne 9f
3:  mov w5, #8
    cmp w1, #0x05
    b.eq 4f
    cmp w1, #0x02
    b.ne 5f
4:  mov w5, #12
5:  add w3, w4, w5                  // ptr_start
    add x6, x22, x4                 // page + head
    ldrb w10, [x6, #7]              // frag_bytes
    cmp w10, #60
    b.hi 9f
    ldrh w2, [x6, #3]
    rev16 w2, w2
    uxth w2, w2                     // ncells
    ldr x7, [x19, #PG_USABLE]
    add x8, x3, x2, lsl #1          // ptr_end
    cmp x8, x7
    b.hi 9f
    cbz w2, 8f                      // empty page: ignore odd content_start (odd_begin_empty)
    ldrh w9, [x6, #5]
    rev16 w9, w9
    uxth w9, w9                     // content_start (0 => 65536)
    cbnz w9, 6f
    mov w9, #65536
6:  cmp x9, x8
    b.lo 9f
    cmp x9, x7
    b.hi 9f
    // Check all cell pointers in [ptr_end, usable - 4] (tolerates late content_start; write paths defrag)
    sub x13, x7, #4
    add x10, x22, x3
    mov w11, w2
7:  ldrh w12, [x10], #2
    rev16 w12, w12
    uxth w12, w12
    cmp x12, x8
    b.lo 9f
    cmp x12, x13
    b.hi 9f
    subs w11, w11, #1
    b.ne 7b
8:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
9:  ADDR x9, SYM(g_hurt)            // hurt_touched asks for it
    ldr x10, [x9, #HU_TOUCHED]
    cbnz x10, 91f
    uxtw x10, w20
    str x10, [x9, #HU_TOUCHED]
91: mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// L_bt_cell_info(x0=usable, x1=page, w2=kind, w3=off) -> (x0=slot_len or 0, x1=ovfl_pgno, x2=payload_off, x3=plen)
// Validates cell fits in [off, usable]. Ensures slot_len = max(4, raw_len).
.p2align 2
L_bt_cell_info:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // usable
    mov x20, x1                     // page
    mov w21, w2                     // kind
    mov w22, w3                     // off (zero-extended)
    cmp x22, x19
    b.hs 9f
    add x23, x20, x19               // page_end = page + usable
    cmp w21, #0x05
    b.eq 50f
    // Table leaf (0x0d), Index leaf (0x0a), Index interior (0x02)
    add x24, x20, x22               // cur = page + off
    cmp w21, #0x02
    b.ne 1f
    add x24, x24, #4
    cmp x24, x23
    b.hs 9f
1:  // Read payload_len varint
    mov x0, x24
    mov x1, x23
    bl L_bt_get_varint
    cbz x1, 9f
    mov x24, x0                     // plen
    cmp w21, #0x0d
    b.ne 2f
    // Table leaf: read rowid varint too
    mov x0, x1
    mov x1, x23
    bl L_bt_get_varint
    cbz x1, 9f
2:  sub x10, x1, x20                // payload_off
    stp x10, xzr, [sp, #-16]!
    mov x0, x19                     // usable
    mov x1, x24                     // plen
    cmp w21, #0x0d
    cset w2, ne                     // is_index = (kind != 0x0d)
    bl L_bt_local_len               // x0=local, w1=has_ovfl
    ldp x10, xzr, [sp], #16
    add x11, x10, x0                // end_of_local_off
    mov w12, #0                     // ovfl_pgno = 0
    cbz w1, 3f
    add x13, x11, #4
    cmp x13, x19
    b.hi 9f
    ldr w12, [x20, x11]
    rev w12, w12                    // ovfl_pgno
    mov x11, x13
    b 4f
3:  cmp x11, x19
    b.hi 9f
4:  sub x0, x11, x22                // raw_len
    cmp x0, #4
    mov x4, #4
    csel x0, x4, x0, lo             // slot_len = max(4, raw_len)
    add x5, x22, x0
    cmp x5, x19
    b.hi 9f
    mov w1, w12                     // ovfl_pgno
    mov x2, x10                     // payload_off
    mov x3, x24                     // plen
    b 8f

50: // Table interior (0x05): 4-byte left_child + varint(rowid)
    add x0, x22, #4
    cmp x0, x19
    b.hs 9f
    add x0, x20, x0
    mov x1, x23
    bl L_bt_get_varint
    cbz x1, 9f
    sub x11, x1, x20
    sub x0, x11, x22                // raw_len (>= 5)
    mov x1, #0                      // ovfl_pgno = 0
    mov x2, #0
    mov x3, #0
    b 8f

9:  mov x0, #0
    mov x1, #0
    mov x2, #0
    mov x3, #0
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_bt_read_cell_payload(x0=pager, x1=page, w2=kind, w3=off, x4=STR *out) -> x0=0 or NOT_MINE.
// Inline payload points directly into `page` (zero copy). Overflow payload assembled in pager->ovf_buf.
.p2align 2
L_bt_read_cell_payload:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // page
    mov w21, w2                     // kind
    mov x22, x4                     // out
    ldr x0, [x19, #PG_USABLE]
    // x1=page, w2=kind, w3=off already set
    bl L_bt_cell_info               // x0=slot_len, x1=ovfl_pgno, x2=payload_off, x3=plen
    cbz x0, 9f
    mov w23, w1                     // ovfl_pgno
    mov x24, x2                     // payload_off
    mov x25, x3                     // plen
    cbnz w23, 2f
    // Inline!
    add x0, x20, x24
    stp x0, x25, [x22]
    mov x0, #0
    b 8f
2:  // Overflow: compute local_len, guard total against page_count * room
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    cmp w21, #0x0d
    cset w2, ne
    bl L_bt_local_len               // x0=local
    mov x26, x0                     // local
    ldr x1, [x19, #PG_USABLE]
    sub x1, x1, #4                  // room
    sub x2, x25, x26                // rem > 0
    sub x3, x2, #1
    udiv x3, x3, x1
    add x3, x3, #1                  // pages_needed
    ldr w4, [x19, #PG_PAGE_COUNT]
    cmp x3, x4
    b.hi 9f
    // Ensure reusable ovf_buf
    mov x0, x19
    mov x1, x25
    bl L_bt_ensure_ovf_buf
    stp x0, x25, [x22]
    // Copy local bytes
    mov x21, x0                     // write cursor
    add x1, x20, x24                // src = page + payload_off
    mov x2, x26                     // local
    bl L_bt_memcpy
    add x21, x21, x26
    sub x25, x25, x26               // remaining
    ldr x24, [x19, #PG_USABLE]
    sub x24, x24, #4                // room = usable - 4
    mov x26, #0                     // hops
    ldr w20, [x19, #PG_PAGE_COUNT]  // max hops
4:  cbz x25, 6f
    cbz w23, 9f
    add x26, x26, #1
    cmp x26, x20
    b.hi 9f
    mov x0, x19
    mov w1, w23
    bl SYM(pager_read)
    cbz x0, 9f
    ldr w23, [x0]
    rev w23, w23                    // next_pgno
    cmp x25, x24
    csel x2, x25, x24, lo           // chunk
    stp x2, xzr, [sp, #-16]!
    add x1, x0, #4
    mov x0, x21
    bl L_bt_memcpy
    ldp x2, xzr, [sp], #16
    add x21, x21, x2
    sub x25, x25, x2
    b 4b
6:  cbnz w23, 9f                    // trailing ovfl ptr must be 0
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_bt_write_overflow(x0=pager, x1=data_p, x2=data_n) -> w0=first_ovfl_pgno (0 on error).
// Allocates sequential overflow pages, links them, and copies data_n bytes.
.p2align 2
L_bt_write_overflow:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // cur_src
    mov x21, x2                     // rem
    ldr x22, [x19, #PG_USABLE]
    sub x22, x22, #4                // room = usable - 4
    // Allocate first overflow page
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 9f
    mov w23, w0                     // first_pgno
    mov w24, w0                     // cur_pgno
1:  cmp x21, x22
    csel x25, x21, x22, lo          // chunk = min(rem, room)
    sub x21, x21, x25               // next_rem
    mov w26, #0                     // next_pgno = 0
    cbz x21, 2f
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 9f
    mov w26, w0
2:  mov x0, x19
    mov w1, w24
    bl SYM(pager_write)
    cbz x0, 9f
    rev w1, w26
    str w1, [x0, #0]
    add x0, x0, #4
    mov x1, x20
    mov x2, x25
    bl L_bt_memcpy
    add x20, x20, x25
    mov w24, w26
    cbnz w24, 1b
    mov w0, w23
    b 8f
9:  mov w0, #0
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_bt_free_overflow(x0=pager, w1=first_ovfl_pgno) -> x0=0 or NOT_MINE.
.p2align 2
L_bt_free_overflow:
    cbz w1, 99f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // pager
    mov w20, w1                     // cur_pgno
    ldr w21, [x19, #PG_PAGE_COUNT]  // max hops
    mov w22, #0
1:  cbz w20, 7f
    add w22, w22, #1
    cmp w22, w21
    b.hi 9f
    mov x0, x19
    mov w1, w20
    bl SYM(pager_read)
    cbz x0, 9f
    ldr w3, [x0]
    rev w3, w3                      // next_pgno
    stp x3, xzr, [sp, #-16]!
    mov x0, x19
    mov w1, w20
    bl SYM(pager_free)
    ldp x20, xzr, [sp], #16
    b 1b
7:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
99: mov x0, #0
    ret

// L_bt_build_table_leaf_cell(x0=pager, x1=rowid, x2=const STR *rec, x3=dst_buf) -> x0=slot_len (0 on error)
.p2align 2
L_bt_build_table_leaf_cell:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // rowid
    ldp x21, x22, [x2]              // rec.p, rec.n
    mov x23, x3                     // dst_start
    // Write varint(rec.n)
    mov x0, x23
    mov x1, x22
    bl L_bt_put_varint
    // Write varint(rowid)
    mov x1, x20
    bl L_bt_put_varint
    mov x24, x0                     // cur
    // Compute local_len, has_ovfl
    ldr x0, [x19, #PG_USABLE]
    mov x1, x22
    mov w2, #0                      // is_index = 0
    bl L_bt_local_len               // x0=local, w1=has_ovfl
    mov x25, x0                     // local
    mov w26, w1                     // has_ovfl
    // Copy local bytes
    mov x0, x24
    mov x1, x21
    mov x2, x25
    bl L_bt_memcpy
    add x24, x24, x25
    cbz w26, 2f
    // Write overflow chain
    mov x0, x19
    add x1, x21, x25
    sub x2, x22, x25
    bl L_bt_write_overflow
    cbz w0, 9f
    rev w0, w0
    str w0, [x24], #4
2:  sub x0, x24, x23                // raw_len
    // Pad to minimum 4 bytes if raw_len < 4
3:  cmp x0, #4
    b.hs 8f
    strb wzr, [x23, x0]
    add x0, x0, #1
    b 3b
9:  mov x0, #0
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_bt_build_index_cell(x0=pager, w1=left_child, w2=is_interior, x3=const STR *key, x4=dst_buf) -> x0=slot_len (0 on error)
.p2align 2
L_bt_build_index_cell:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    ldp x21, x22, [x3]              // key.p, key.n
    mov x23, x4                     // dst_start
    mov x24, x4                     // cur
    cbz w2, 1f
    rev w1, w1
    str w1, [x24], #4
1:  mov x0, x24
    mov x1, x22
    bl L_bt_put_varint
    mov x24, x0
    ldr x0, [x19, #PG_USABLE]
    mov x1, x22
    mov w2, #1                      // is_index = 1
    bl L_bt_local_len               // x0=local, w1=has_ovfl
    mov x25, x0                     // local
    mov w26, w1                     // has_ovfl
    mov x0, x24
    mov x1, x21
    mov x2, x25
    bl L_bt_memcpy
    add x24, x24, x25
    cbz w26, 2f
    mov x0, x19
    add x1, x21, x25
    sub x2, x22, x25
    bl L_bt_write_overflow
    cbz w0, 9f
    rev w0, w0
    str w0, [x24], #4
2:  sub x0, x24, x23                // raw_len
3:  cmp x0, #4
    b.hs 8f
    strb wzr, [x23, x0]
    add x0, x0, #1
    b 3b
9:  mov x0, #0
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_bt_page_used_bytes(x0=usable, x1=page, w2=pgno, w3=kind) -> x0=sum(slot_len + 2) or NOT_MINE
.p2align 2
L_bt_page_used_bytes:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // usable
    mov x20, x1                     // page
    mov w21, w3                     // kind
    cmp w2, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    mov w5, #8
    cmp w21, #0x05
    b.eq 1f
    cmp w21, #0x02
    b.ne 2f
1:  mov w5, #12
2:  add x6, x20, x4
    ldrh w22, [x6, #3]
    rev16 w22, w22
    uxth w22, w22                   // ncells
    add x23, x6, x5                 // &page[ptr_start]
    mov x24, #0                     // used
    mov w9, #0                      // i
3:  cmp w9, w22
    b.hs 7f
    ldrh w3, [x23, x9, lsl #1]
    rev16 w3, w3
    uxth w3, w3
    stp x9, xzr, [sp, #-16]!
    mov x0, x19
    mov x1, x20
    mov w2, w21
    bl L_bt_cell_info
    ldp x9, xzr, [sp], #16
    cbz x0, 9f
    add x24, x24, x0
    add x24, x24, #2
    add w9, w9, #1
    b 3b
7:  mov x0, x24
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_bt_page_defrag(x0=pager, x1=page, w2=pgno, w3=kind) -> x0=0 or NOT_MINE
// Packs all live cells contiguously from usable down using scratch+page_size; clears freeblocks and frag_bytes.
.p2align 2
L_bt_page_defrag:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // pager
    mov x20, x1                     // page
    mov w21, w2                     // pgno
    mov w22, w3                     // kind
    bl L_bt_ensure_scratch
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x23, x0, x1                 // tmp = scratch + page_size
    cmp w21, #1
    mov w24, #100
    csel w24, w24, wzr, eq          // head
    mov w5, #8
    cmp w22, #0x05
    b.eq 1f
    cmp w22, #0x02
    b.ne 2f
1:  mov w5, #12
2:  add x25, x24, x5                // ptr_start
    add x6, x20, x24
    ldrh w26, [x6, #3]
    rev16 w26, w26
    uxth w26, w26                   // ncells
    ldr x9, [x19, #PG_USABLE]       // dst_off = usable
    add x10, x25, x26, lsl #1       // ptr_end
    mov w11, #0                     // i
3:  cmp w11, w26
    b.hs 4f
    add x12, x20, x25
    ldrh w3, [x12, x11, lsl #1]
    rev16 w3, w3
    uxth w3, w3                     // old_off
    stp x9, x10, [sp, #-16]!
    stp x11, x3, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x20
    mov w2, w22
    bl L_bt_cell_info               // x0=slot_len
    ldp x11, x3, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x0, 9f
    sub x9, x9, x0                  // dst_off -= slot_len
    cmp x9, x10
    b.lo 9f
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    add x1, x20, x3                 // src = page + old_off
    mov x2, x0                      // slot_len
    add x0, x23, x9                 // dst = tmp + dst_off
    bl L_bt_memcpy
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    add x12, x20, x25
    rev16 w13, w9
    strh w13, [x12, x11, lsl #1]    // update cell pointer
    add w11, w11, #1
    b 3b
4:  // Copy packed content [dst_off..usable) back to page
    ldr x2, [x19, #PG_USABLE]
    sub x2, x2, x9
    stp x9, x10, [sp, #-16]!
    add x0, x20, x9
    add x1, x23, x9
    bl L_bt_memcpy
    ldp x9, x10, [sp], #16
    // Zero gap [ptr_end..dst_off)
    sub x1, x9, x10
    stp x9, xzr, [sp, #-16]!
    add x0, x20, x10
    bl L_bt_memzero
    ldp x9, xzr, [sp], #16
    // Update page header: first_fb = 0, content_start = dst_off (65536->0), frag_bytes = 0
    add x6, x20, x24
    strh wzr, [x6, #1]
    and w9, w9, #0xffff
    rev16 w9, w9
    strh w9, [x6, #5]
    strb wzr, [x6, #7]
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_bt_page_insert_cell(x0=pager, x1=page, w2=pgno, w3=pos, x4=cell_buf, x5=slot_len)
// Inserts cell of slot_len bytes (>= 4) at index `pos` on dirty page `page`.
// Returns: 0 (ok), 1 (page full -> caller must split), NOT_MINE (-1) on corruption.
.p2align 2
L_bt_page_insert_cell:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov x20, x1                     // page
    mov w21, w2                     // pgno
    mov w22, w3                     // pos
    mov x23, x4                     // cell_buf
    mov x24, x5                     // slot_len
    cmp w21, #1
    mov w25, #100
    csel w25, w25, wzr, eq          // head
    ldrb w26, [x20, x25]            // kind
    mov w5, #8
    cmp w26, #0x05
    b.eq 1f
    cmp w26, #0x02
    b.ne 2f
1:  mov w5, #12
2:  add x27, x25, x5                // ptr_start
    add x6, x20, x25                // hdr = page + head
    ldrh w28, [x6, #3]
    rev16 w28, w28
    uxth w28, w28                   // ncells
    // 1. FAST PATH: check unallocated gap [ptr_end .. content_start)
    add x9, x27, x28, lsl #1        // ptr_end
    cbnz w28, 25f
    // Empty page: reset odd content_start/freeblocks/frag cleanly to PG_USABLE
    strh wzr, [x6, #1]
    strb wzr, [x6, #7]
    ldr x10, [x19, #PG_USABLE]
    b 3f
25: ldrh w10, [x6, #5]
    rev16 w10, w10
    uxth w10, w10
    cbnz w10, 26f
    mov w10, #65536
26: // If any existing cell starts before content_start (odd_begin_late / part_odd), defrag first so we never overwrite live cells!
    add x13, x20, x27
    mov w14, w28
27: ldrh w15, [x13], #2
    rev16 w15, w15
    uxth w15, w15
    cmp w15, w10
    b.lo 305f
    subs w14, w14, #1
    b.ne 27b
3:  sub x11, x10, x9                // unalloc
    add x12, x24, #2                // need = slot_len + 2
    cmp x11, x12
    b.lo 10f
    // Fits directly at content_start - slot_len!
    sub x10, x10, x24               // new_off
    and w13, w10, #0xffff
    rev16 w13, w13
    strh w13, [x6, #5]              // update content_start
    b 50f

10: // 2. FREEBLOCK PATH (if unalloc >= 2 and first_fb != 0)
    cmp x11, #2
    b.lo 30f
    ldrh w12, [x6, #1]
    rev16 w12, w12
    uxth w12, w12                   // cur_fb
    cbz w12, 30f
    add x13, x25, #1                // prev_ptr_off = head + 1
    ldr x14, [x19, #PG_USABLE]
    mov w15, #0                     // loop guard
11: cbz w12, 30f
    add w15, w15, #1
    cmp w15, #16384
    b.hi 99f
    add x1, x12, #4
    cmp x1, x14
    b.hi 99f
    ldrh w2, [x20, x12]             // fb_next
    rev16 w2, w2
    uxth w2, w2
    add x1, x12, #2
    ldrh w3, [x20, x1]              // fb_sz
    rev16 w3, w3
    uxth w3, w3
    cmp w3, #4
    b.lo 99f
    add x1, x12, x3
    cmp x1, x14
    b.hi 99f
    cmp x3, x24                     // fb_sz >= slot_len?
    b.lo 15f
    sub x4, x3, x24                 // rem = fb_sz - slot_len
    cbz x4, 12f
    cmp x4, #4
    b.hs 13f
    // 1 <= rem <= 3: usable if frag_bytes + rem <= 60
    ldrb w5, [x6, #7]
    add w5, w5, w4
    cmp w5, #60
    b.hi 15f
    strb w5, [x6, #7]
12: // Exact fit or absorbed into frag: unlink fb, place cell at cur_fb
    rev16 w2, w2
    strh w2, [x20, x13]
    mov x10, x12                    // new_off = cur_fb
    b 50f
13: // Shrink freeblock in place; place cell at cur_fb + rem
    add x1, x12, #2
    rev16 w5, w4
    strh w5, [x20, x1]
    add x10, x12, x4                // new_off = cur_fb + rem
    b 50f
15: mov x13, x12
    mov w12, w2
    b 11b

30: // 3. DEFRAG PATH: only useful if first_fb != 0 || frag_bytes != 0
    ldrh w12, [x6, #1]
    ldrb w13, [x6, #7]
    orr w12, w12, w13
    cbz w12, 90f                    // already defragmented -> truly full!
305:
    mov x0, x19
    mov x1, x20
    mov w2, w21
    mov w3, w26
    bl L_bt_page_defrag
    tbnz x0, #63, 99f
    // Re-check unalloc gap
    add x6, x20, x25
    add x9, x27, x28, lsl #1
    ldrh w10, [x6, #5]
    rev16 w10, w10
    uxth w10, w10
    cbnz w10, 31f
    mov w10, #65536
31: sub x11, x10, x9
    add x12, x24, #2
    cmp x11, x12
    b.lo 90f                        // still full -> split!
    sub x10, x10, x24
    and w13, w10, #0xffff
    rev16 w13, w13
    strh w13, [x6, #5]

50: // Place cell bytes at page + x10, insert cell pointer at pos (w22), bump ncells
    stp x10, xzr, [sp, #-16]!
    add x0, x20, x10
    mov x1, x23
    mov x2, x24
    bl L_bt_memcpy
    ldp x10, xzr, [sp], #16
    // Shift pointers [pos .. ncells - 1] right by 2 bytes (zero work on append!)
    sub w2, w28, w22
    cbz w2, 51f
    lsl x2, x2, #1
    add x1, x20, x27
    add x1, x1, x22, lsl #1
    add x0, x1, #2
    stp x10, xzr, [sp, #-16]!
    bl L_bt_memmove
    ldp x10, xzr, [sp], #16
51: add x1, x20, x27
    rev16 w10, w10
    strh w10, [x1, x22, lsl #1]
    add w28, w28, #1
    rev16 w28, w28
    add x6, x20, x25
    strh w28, [x6, #3]
    mov x0, #0
    b 95f

90: mov x0, #1                      // page full
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// L_bt_page_drop_cell(x0=pager, x1=page, w2=pgno, w3=pos, w4=free_ovfl) -> x0=0 or NOT_MINE.
// Drops cell at `pos`, optionally frees overflow chain, inserts coalesced freeblock, advances content_start if adjacent.
.p2align 2
L_bt_page_drop_cell:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov x20, x1                     // page
    mov w21, w2                     // pgno
    mov w22, w3                     // pos
    mov w23, w4                     // free_ovfl
    cmp w21, #1
    mov w24, #100
    csel w24, w24, wzr, eq          // head
    ldrb w25, [x20, x24]            // kind
    mov w5, #8
    cmp w25, #0x05
    b.eq 1f
    cmp w25, #0x02
    b.ne 2f
1:  mov w5, #12
2:  add x26, x24, x5                // ptr_start
    add x6, x20, x24
    ldrh w27, [x6, #3]
    rev16 w27, w27
    uxth w27, w27                   // ncells
    cmp w22, w27
    b.hs 99f
    add x7, x20, x26
    ldrh w28, [x7, x22, lsl #1]
    rev16 w28, w28
    uxth w28, w28                   // cell_off
    // Get cell slot_len and ovfl_pgno
    ldr x0, [x19, #PG_USABLE]
    mov x1, x20
    mov w2, w25
    mov w3, w28
    bl L_bt_cell_info               // x0=slot_len, x1=ovfl_pgno
    cbz x0, 99f
    mov x25, x0                     // slot_len (>= 4)
    cbz w23, 3f
    cbz w1, 3f
    mov x0, x19
    // w1 = ovfl_pgno already
    bl L_bt_free_overflow
    tbnz x0, #63, 99f
3:  // Shift cell pointers [pos+1 .. ncells-1] left by 2
    sub w27, w27, #1
    sub w2, w27, w22
    cbz w2, 4f
    lsl x2, x2, #1
    add x0, x20, x26
    add x0, x0, x22, lsl #1
    add x1, x0, #2
    bl L_bt_memmove
4:  // Clear vacated pointer slot and store new ncells
    add x0, x20, x26
    strh wzr, [x0, x27, lsl #1]
    add x6, x20, x24
    rev16 w1, w27
    strh w1, [x6, #3]
    // If ncells == 0, reset page cleanly!
    cbnz w27, 10f
    strh wzr, [x6, #1]              // first_fb = 0
    ldr x0, [x19, #PG_USABLE]
    and w0, w0, #0xffff
    rev16 w0, w0
    strh w0, [x6, #5]               // content_start = usable
    strb wzr, [x6, #7]              // frag_bytes = 0
    mov x0, #0
    b 95f

10: // If dropped cell started before content_start (odd_begin_late / part_odd), defrag remaining live cells cleanly!
    ldrh w10, [x6, #5]
    rev16 w10, w10
    uxth w10, w10
    cbnz w10, 101f
    mov w10, #65536
101: cmp w28, w10
    b.lo 165f
    // Insert [cell_off (x28), cell_off + slot_len (x25)) into sorted freeblock list & coalesce
    ldrh w9, [x6, #1]
    rev16 w9, w9
    uxth w9, w9                     // cur = first_fb
    add x10, x24, #1                // prev_ptr_off = head + 1
    mov x11, #0                     // prev_off = 0
    mov x12, #0                     // prev_sz = 0
    ldr x14, [x19, #PG_USABLE]
    mov w15, #0                     // guard
11: cbz w9, 12f
    cmp w9, w28
    b.hs 12f
    add w15, w15, #1
    cmp w15, #16384
    b.hi 99f
    add x1, x9, #4
    cmp x1, x14
    b.hi 99f
    mov x11, x9                     // prev_off = cur
    mov x10, x9                     // prev_ptr_off = cur
    add x1, x9, #2
    ldrh w12, [x20, x1]
    rev16 w12, w12
    uxth w12, w12                   // prev_sz
    ldrh w9, [x20, x9]
    rev16 w9, w9
    uxth w9, w9                     // cur = next
    b 11b
12: // Validate no overlap with prev or cur
    cbz x11, 13f
    add x1, x11, x12
    cmp x1, x28
    b.hi 99f
13: cbz w9, 14f
    add x1, x28, x25                // end = cell_off + slot_len
    cmp x1, x9
    b.hi 99f
    // Coalesce with cur (next) if gap = cur - end <= 3 (SQLite requires >= 4 bytes between freeblocks!)
    sub x3, x9, x1                  // gap
    cmp x3, #3
    b.hi 14f
    cbz x3, 131f
    ldrb w4, [x6, #7]
    cmp w4, w3
    b.lo 99f
    sub w4, w4, w3
    strb w4, [x6, #7]               // frag_bytes -= gap
131:
    add x1, x9, #2
    ldrh w2, [x20, x1]
    rev16 w2, w2
    uxth w2, w2                     // cur_sz
    add x25, x25, x3                // slot_len += gap
    add x25, x25, x2                // slot_len += cur_sz
    ldrh w9, [x20, x9]
    rev16 w9, w9
    uxth w9, w9                     // cur = cur->next
14: // Coalesce with prev if prev_off != 0 && cell_off - (prev_off + prev_sz) <= 3
    cbz x11, 15f
    add x1, x11, x12                // prev_end
    sub x3, x28, x1                 // gap
    cmp x3, #3
    b.hi 15f
    cbz x3, 141f
    ldrb w4, [x6, #7]
    cmp w4, w3
    b.lo 99f
    sub w4, w4, w3
    strb w4, [x6, #7]               // frag_bytes -= gap
141:
    add x25, x25, x3                // new_sz = prev_sz + gap + slot_len
    add x25, x25, x12
    rev16 w2, w9
    strh w2, [x20, x11]             // prev->next = cur
    add x1, x11, #2
    rev16 w2, w25
    strh w2, [x20, x1]              // prev->sz = new_sz
    b 16f
15: // New freeblock node at cell_off
    rev16 w2, w9
    strh w2, [x20, x28]             // fb->next = cur
    add x1, x28, #2
    rev16 w2, w25
    strh w2, [x20, x1]              // fb->sz = slot_len
    rev16 w2, w28
    strh w2, [x20, x10]             // *prev_ptr = cell_off
16: // While first_fb != 0 && first_fb - content_start <= 3, absorb gap + first_fb into content_start
    add x6, x20, x24
160:
    ldrh w9, [x6, #1]
    rev16 w9, w9
    uxth w9, w9                     // first_fb
    cbz w9, 17f
    ldrh w10, [x6, #5]
    rev16 w10, w10
    uxth w10, w10
    cbnz w10, 161f
    mov w10, #65536
161:
    cmp w9, w10
    b.lo 165f
    sub x3, x9, x10                 // gap = first_fb - content_start
    cmp x3, #3
    b.hi 17f
    cbz x3, 162f
    ldrb w4, [x6, #7]
    cmp w4, w3
    b.lo 99f
    sub w4, w4, w3
    strb w4, [x6, #7]               // frag_bytes -= gap
162:
    ldrh w11, [x20, x9]             // fb_next (already BE!)
    add x1, x9, #2
    ldrh w12, [x20, x1]
    rev16 w12, w12
    uxth w12, w12                   // fb_sz
    strh w11, [x6, #1]
    add w10, w9, w12                // new content_start = first_fb + fb_sz
    and w10, w10, #0xffff
    rev16 w10, w10
    strh w10, [x6, #5]
    b 160b
17: mov x0, #0
    b 95f

165: // Heal odd content_start by defragmenting the remaining live cells on this page
    mov x0, x19
    mov x1, x20
    mov w2, w21
    ldrb w3, [x20, x24]             // kind
    bl L_bt_page_defrag
    b 95f

99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// L_bt_rebuild_page(x0=pager, w1=pgno, w2=kind, w3=right_child, x4=DESC *descs, x5=count) -> x0=0 or NOT_MINE.
// Writes a pristine, zero-fragmentation B-tree page (preserving bytes 0..99 if pgno == 1).
// Note: descs[i].ptr must NOT alias the destination page (they live in split_buf).
.p2align 2
L_bt_rebuild_page:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov w20, w1                     // pgno
    mov w21, w2                     // kind
    mov w22, w3                     // right_child
    mov x23, x4                     // descs
    mov x24, x5                     // count
    // Dirty destination page
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x25, x0                     // page
    cmp w20, #1
    mov w26, #100
    csel w26, w26, wzr, eq          // head
    // Zero page[head .. usable)
    ldr x1, [x19, #PG_USABLE]
    sub x1, x1, x26
    add x0, x25, x26
    bl L_bt_memzero
    // Write B-tree page header
    add x6, x25, x26
    strb w21, [x6, #0]
    strh wzr, [x6, #1]              // first_fb = 0
    rev16 w1, w24
    strh w1, [x6, #3]               // ncells
    strb wzr, [x6, #7]              // frag_bytes = 0
    mov w5, #8
    cmp w21, #0x05
    b.eq 1f
    cmp w21, #0x02
    b.ne 2f
1:  mov w5, #12
    rev w1, w22
    str w1, [x6, #8]                // right_child
2:  add x27, x26, x5                // ptr_start
    ldr x28, [x19, #PG_USABLE]      // content_cur = usable
    add x9, x27, x24, lsl #1        // ptr_end
    mov x10, #0                     // i
3:  cmp x10, x24
    b.hs 4f
    add x11, x23, x10, lsl #4       // &descs[i]
    ldp x1, x2, [x11, #DS_PTR]      // src, slot_len
    sub x28, x28, x2
    cmp x28, x9
    b.lo 99f
    stp x9, x10, [sp, #-16]!
    add x0, x25, x28
    bl L_bt_memcpy
    ldp x9, x10, [sp], #16
    add x11, x25, x27
    rev16 w12, w28
    strh w12, [x11, x10, lsl #1]
    add x10, x10, #1
    b 3b
4:  add x6, x25, x26
    and w28, w28, #0xffff
    rev16 w28, w28
    strh w28, [x6, #5]              // content_start (65536 -> 0)
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// Internal helper: L_bt_collect_page_cells(x0=usable, x1=page, w2=pgno, w3=kind, x4=byte_cur, x5=desc_cur)
// Copies all cells from `page` into split_buf starting at byte_cur, appending descriptors at desc_cur.
// Returns: (x0=new_byte_cur or 0 on corrupt, x1=new_desc_cur).
.p2align 2
L_bt_collect_page_cells:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // usable
    mov x20, x1                     // page
    mov w21, w3                     // kind
    mov x22, x4                     // byte_cur
    mov x23, x5                     // desc_cur
    cmp w2, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    mov w5, #8
    cmp w21, #0x05
    b.eq 1f
    cmp w21, #0x02
    b.ne 2f
1:  mov w5, #12
2:  add x6, x20, x4
    ldrh w24, [x6, #3]
    rev16 w24, w24
    uxth w24, w24                   // ncells
    add x25, x6, x5                 // &page[ptr_start]
    mov w26, #0                     // i
3:  cmp w26, w24
    b.hs 7f
    ldrh w3, [x25, x26, lsl #1]
    rev16 w3, w3
    uxth w3, w3                     // off
    stp x3, xzr, [sp, #-16]!
    mov x0, x19
    mov x1, x20
    mov w2, w21
    bl L_bt_cell_info               // x0=slot_len
    ldp x3, xzr, [sp], #16
    cbz x0, 9f
    stp x22, x0, [x23, #DS_PTR]
    add x23, x23, #DESC_SZ
    mov x2, x0
    add x1, x20, x3
    mov x0, x22
    add x22, x22, x2
    bl L_bt_memcpy
    add w26, w26, #1
    b 3b
7:  mov x0, x22
    mov x1, x23
    b 8f
9:  mov x0, #0
    mov x1, #0
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// Internal helper: L_bt_get_child(x0=usable, x1=page, w2=pgno, w3=cidx) -> w0=child_pgno (0 on corrupt).
// Reads left_child(cidx) if cidx < ncells, else right_child, for an interior page (0x05 or 0x02).
.p2align 2
L_bt_get_child:
    cmp w2, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    add x5, x1, x4
    ldrh w6, [x5, #3]
    rev16 w6, w6
    uxth w6, w6                     // ncells
    cmp w3, w6
    b.hi 9f
    b.eq 1f
    add x7, x5, #12                 // ptr_start
    ldrh w7, [x7, x3, lsl #1]
    rev16 w7, w7
    uxth w7, w7                     // cell_off
    add x8, x7, #4
    cmp x8, x0
    b.hi 9f
    ldr w0, [x1, x7]
    rev w0, w0
    ret
1:  ldr w0, [x5, #8]
    rev w0, w0
    ret
9:  mov w0, #0
    ret

// Internal helper: L_bt_set_child(x0=page, w1=pgno, w2=cidx, w3=new_child_pgno).
// Updates left_child(cidx) if cidx < ncells, else right_child, in place on a dirty interior page.
.p2align 2
L_bt_set_child:
    cmp w1, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x5, x0, x4
    ldrh w6, [x5, #3]
    rev16 w6, w6
    uxth w6, w6
    rev w3, w3
    cmp w2, w6
    b.hs 1f
    add x7, x5, #12
    ldrh w7, [x7, x2, lsl #1]
    rev16 w7, w7
    uxth w7, w7
    str w3, [x0, x7]
    ret
1:  str w3, [x5, #8]
    ret

// ============================================================================
// SECTION 5: Table B-tree (table_last, table_put, table_drop, split, rebalance)
// ============================================================================

// SPLIT_INFO (32 bytes, on stack): passed to L_bt_table_insert_up
#define SI_CH0    0   // u32
#define SI_CH1    4   // u32
#define SI_RIGHT  8   // u32
#define SI_COUNT  12  // u32 (1 or 2)
#define SI_SEP0   16  // i64
#define SI_SEP1   24  // i64
#define SI_SIZE   32

// Internal helper: L_bt_table_leaf_rowid(x0=usable, x1=page, w2=ptr_start, w3=idx) -> (x0=rowid, x1=1 ok / 0 bad)
.p2align 2
L_bt_table_leaf_rowid:
    mov x15, x30
    add x4, x1, x2
    ldrh w5, [x4, x3, lsl #1]
    rev16 w5, w5
    uxth w5, w5                     // off
    add x6, x1, x0                  // end = page + usable
    add x0, x1, x5                  // cell = page + off
    mov x1, x6
    stp x6, xzr, [sp, #-16]!
    bl L_bt_get_varint              // skip plen
    ldp x6, xzr, [sp], #16
    cbz x1, 9f
    mov x0, x1
    mov x1, x6
    bl L_bt_get_varint              // x0 = rowid
    cbz x1, 9f
    mov x1, #1
    ret x15
9:  mov x0, #0
    mov x1, #0
    ret x15

// Internal helper: L_bt_table_desc_rowid(x0=cell_ptr, x1=slot_len) -> x0=rowid
.p2align 2
L_bt_table_desc_rowid:
    mov x15, x30
    add x6, x0, x1                  // end
    mov x1, x6
    stp x6, xzr, [sp, #-16]!
    bl L_bt_get_varint              // skip plen
    ldp x6, xzr, [sp], #16
    cbz x1, 9f
    mov x0, x1
    mov x1, x6
    bl L_bt_get_varint
    ret x15
9:  mov x0, #0
    ret x15

// Internal helper: L_bt_table_int_sep(x0=usable, x1=page, w2=ptr_start, w3=idx) -> (x0=sep, x1=1 ok / 0 bad)
.p2align 2
L_bt_table_int_sep:
    mov x15, x30
    add x4, x1, x2
    ldrh w5, [x4, x3, lsl #1]
    rev16 w5, w5
    uxth w5, w5
    add x6, x5, #4
    cmp x6, x0
    b.hs 9f
    add x7, x1, x0                  // end
    add x0, x1, x6
    mov x1, x7
    bl L_bt_get_varint
    cbz x1, 9f
    mov x1, #1
    ret x15
9:  mov x0, #0
    mov x1, #0
    ret x15

// int64_t table_last(PAGER *pager, uint32_t root, int64_t *rowid): highest rowid, or 0 for empty table.
FN(table_last)
    // Frame: 96 saved regs + 512 DFS stack (64 * 8: {u32 pgno, s32 next_cidx}) = 608 bytes
    sub sp, sp, #608
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov w20, w1                     // root
    mov x21, x2                     // rowid_out
    cbz x19, 99f
    cbz x21, 99f
    add x22, sp, #96                // stack base
    // Check root
    mov x0, x19
    mov w1, w20
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    // Fast path: root is a leaf!
    cmp w1, #0x0d
    b.ne 1f
    cbz w2, 80f                     // empty table -> 0
    mov x1, x0
    ldr x0, [x19, #PG_USABLE]
    mov w2, w3                      // ptr_start
    // w2 was overwritten? Careful: preserve ncells before overwriting w2!
    // Reload ncells cleanly:
    b 2f
1:  // Interior root: push (root, ncells) onto stack (cidx goes from ncells down to 0)
    str w20, [x22, #0]
    str w2, [x22, #4]               // next_cidx = ncells (right_child first)
    mov x23, #1                     // depth = 1
    b 10f
2:  // Leaf root non-empty: read cell ncells - 1
    cmp w20, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x5, x1, x4
    ldrh w6, [x5, #3]
    rev16 w6, w6
    uxth w6, w6
    sub w3, w6, #1
    bl L_bt_table_leaf_rowid
    cbz x1, 99f
    str x0, [x21]
    mov x0, #0
    b 95f

10: // Rightmost-first DFS loop for multi-level table
    cbz x23, 80f                    // all leaves empty -> 0
    sub x5, x23, #1
    add x24, x22, x5, lsl #3        // top = &stack[depth - 1]
    ldr w25, [x24, #0]              // pgno
    ldr w26, [x24, #4]              // cidx (signed: <0 means popped)
    tbnz w26, #31, 19f
    sub w6, w26, #1
    str w6, [x24, #4]               // decrement next_cidx for backtracking
    mov x0, x19
    mov w1, w25
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    mov x27, x0                     // page
    ldr x0, [x19, #PG_USABLE]
    mov x1, x27
    mov w2, w25
    mov w3, w26
    bl L_bt_get_child
    cbz w0, 99f
    mov w28, w0                     // child_pgno
    // Cycle guard
    cmp x23, #MAX_DEPTH
    b.hs 99f
    mov x6, #0
11: cmp x6, x23
    b.hs 12f
    add x7, x22, x6, lsl #3
    ldr w7, [x7]
    cmp w7, w28
    b.eq 99f
    add x6, x6, #1
    b 11b
12: mov x0, x19
    mov w1, w28
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, #0x0d
    b.eq 15f
    // Interior child: push (child_pgno, ncells)
    add x6, x22, x23, lsl #3
    str w28, [x6, #0]
    str w2, [x6, #4]
    add x23, x23, #1
    b 10b
15: // Leaf child
    cbz w2, 10b                     // empty leaf -> backtrack to previous sibling
    mov x1, x0                      // page
    mov w4, w2                      // ncells
    ldr x0, [x19, #PG_USABLE]
    mov w2, w3                      // ptr_start
    sub w3, w4, #1                  // last cell
    bl L_bt_table_leaf_rowid
    cbz x1, 99f
    str x0, [x21]
    mov x0, #0
    b 95f
19: sub x23, x23, #1
    b 10b

80: str xzr, [x21]
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #608
    ret
END(table_last)

// Internal helper: L_bt_make_table_int_cell(x0=dst, w1=left_child, x2=sep_rowid) -> x0=cell_len (5..13)
.p2align 2
L_bt_make_table_int_cell:
    mov x15, x30
    mov x9, x0
    rev w1, w1
    str w1, [x0], #4
    mov x1, x2
    bl L_bt_put_varint
    sub x0, x0, x9
    ret x15

// Internal helper: L_bt_table_insert_up(x0=pager, x1=path, w2=parent_depth, x3=SPLIT_INFO *si) -> x0=0 or NOT_MINE.
// Updates slot cidx on path[parent_depth] to si->right, inserts 1 or 2 separator cells at cidx,
// and splits interior pages upward to root if full.
.p2align 2
L_bt_table_insert_up:
    // Frame: 96 saved regs + 64 locals (two 16-byte cell bufs at sp+96, sp+112; saved vars at sp+128..159) = 160 bytes
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov x20, x1                     // path
    mov w21, w2                     // cur_depth (>= 0)
    mov x22, x3                     // si

1:  // Loop at cur_depth (w21)
    add x5, x20, x21, lsl #4        // &path[cur_depth]
    ldr w23, [x5, #PE_PGNO]         // parent_pgno
    ldr w24, [x5, #PE_IDX]          // cidx
    mov x0, x19
    mov w1, w23
    bl SYM(pager_write)
    cbz x0, 99f
    mov x25, x0                     // parent page (dirty)
    // Update child pointer at cidx to si->right
    mov x0, x25
    mov w1, w23
    mov w2, w24
    ldr w3, [x22, #SI_RIGHT]
    bl L_bt_set_child
    // Encode cell 0 into [sp, #96]
    add x0, sp, #96
    ldr w1, [x22, #SI_CH0]
    ldr x2, [x22, #SI_SEP0]
    bl L_bt_make_table_int_cell
    mov x26, x0                     // len0
    // Try inserting cell 0 at cidx
    mov x0, x19
    mov x1, x25
    mov w2, w23
    mov w3, w24
    add x4, sp, #96
    mov x5, x26
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbnz x0, 10f                    // full -> split parent with all pending cells!
    // Cell 0 inserted! Check if count == 2
    ldr w1, [x22, #SI_COUNT]
    cmp w1, #1
    b.eq 90f                        // done!
    // Cell 1: shift si down to 1 pending cell at cidx + 1
    add w24, w24, #1
    ldr w1, [x22, #SI_CH1]
    ldr x2, [x22, #SI_SEP1]
    str w1, [x22, #SI_CH0]
    str x2, [x22, #SI_SEP0]
    mov w3, #1
    str w3, [x22, #SI_COUNT]
    add x0, sp, #96
    bl L_bt_make_table_int_cell
    mov x26, x0                     // len0 (now cell 1)
    mov x0, x19
    mov x1, x25
    mov w2, w23
    mov w3, w24
    add x4, sp, #96
    mov x5, x26
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f                     // inserted!

10: // Split interior table page `parent_pgno` (w23) with si->count pending cell(s) at cidx (w24)
    // Encode cell 1 into [sp, #112] if si->count == 2
    ldr w1, [x22, #SI_COUNT]
    str xzr, [sp, #128]             // len1 = 0
    cmp w1, #2
    b.ne 11f
    add x0, sp, #112
    ldr w1, [x22, #SI_CH1]
    ldr x2, [x22, #SI_SEP1]
    bl L_bt_make_table_int_cell
    str x0, [sp, #128]              // len1
11: // Save old_right_child and old_ncells
    cmp w23, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    add x6, x25, x4
    ldr w7, [x6, #8]
    rev w7, w7
    str w7, [sp, #136]              // old_rc
    ldrh w27, [x6, #3]
    rev16 w27, w27
    uxth w27, w27                   // old_ncells
    // Prepare split_buf: bytes at [0..3*ps), descs at [3*ps..)
    mov x0, x19
    bl L_bt_ensure_split_buf
    mov x28, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1          // 3 * page_size
    add x1, x0, x1                  // desc_base
    str x1, [sp, #144]              // save desc_base
    mov x9, x1                      // desc_cur
    // Copy cells [0 .. old_ncells - 1], inserting pending cell(s) at i == cidx
    cmp w23, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x4, x4, #12                 // ptr_start
    str w4, [sp, #140]              // save ptr_start
    mov w10, #0                     // i = 0
12: cmp w10, w24
    b.ne 14f
    // Insert pending cell 0 (len = x26, at sp+96)
    stp x9, x10, [sp, #-16]!
    mov x0, x28
    add x1, sp, #(96 + 16)
    mov x2, x26
    bl L_bt_memcpy
    ldp x9, x10, [sp], #16
    stp x28, x26, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    add x28, x28, x26
    ldr x11, [sp, #128]             // len1
    cbz x11, 14f
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    mov x0, x28
    add x1, sp, #(112 + 32)
    mov x2, x11
    bl L_bt_memcpy
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    stp x28, x11, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    add x28, x28, x11
14: cmp w10, w27
    b.hs 15f
    // Copy existing cell i from parent
    ldr w4, [sp, #140]
    add x5, x25, x4
    ldrh w3, [x5, x10, lsl #1]
    rev16 w3, w3
    uxth w3, w3                     // off
    stp x9, x10, [sp, #-16]!
    stp x3, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, #0x05
    bl L_bt_cell_info               // x0 = slot_len
    ldp x3, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x0, 99f
    stp x28, x0, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    stp x9, x10, [sp, #-16]!
    stp x0, xzr, [sp, #-16]!
    mov x2, x0
    add x1, x25, x3
    mov x0, x28
    bl L_bt_memcpy
    ldp x0, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    add x28, x28, x0
    add w10, w10, #1
    b 12b

15: // Total descriptors M = (desc_cur - desc_base) / 16
    ldr x25, [sp, #144]             // desc_base
    sub x26, x9, x25
    lsr x26, x26, #4                // M (>= 3)
    cmp x26, #3
    b.lo 99f
    lsr x27, x26, #1                // mid = M / 2
    // Extract promoted separator from desc[mid]: left_rc = be32(ptr), prom_sep = varint(ptr + 4)
    add x5, x25, x27, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    ldr w6, [x0]
    rev w6, w6                      // left_rc
    str w6, [sp, #152]
    add x1, x0, x1                  // end
    add x0, x0, #4
    bl L_bt_get_varint
    cbz x1, 99f
    mov x28, x0                     // prom_sep
    // Branch on root split (cur_depth == 0) vs non-root split
    cbz w21, 20f
    // Non-root interior split: L_pg = parent_pgno (w23), R_pg = pager_new
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w24, w0                     // R_pg
    // Rebuild L_pg with descs[0..mid-1], rc = left_rc
    mov x0, x19
    mov w1, w23
    mov w2, #0x05
    ldr w3, [sp, #152]
    mov x4, x25
    mov x5, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg with descs[mid+1..M-1], rc = old_rc
    mov x0, x19
    mov w1, w24
    mov w2, #0x05
    ldr w3, [sp, #136]
    add x5, x27, #1
    add x4, x25, x5, lsl #4
    sub x5, x26, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Prepare si for parent level (cur_depth - 1)
    str w23, [x22, #SI_CH0]
    str w24, [x22, #SI_RIGHT]
    mov w1, #1
    str w1, [x22, #SI_COUNT]
    str x28, [x22, #SI_SEP0]
    sub w21, w21, #1
    b 1b

20: // Root interior split (cur_depth == 0, parent_pgno == root): allocate L_pg and R_pg
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w24, w0                     // L_pg
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    str w0, [sp, #156]              // R_pg
    // Rebuild L_pg with descs[0..mid-1], rc = left_rc
    mov x0, x19
    mov w1, w24
    mov w2, #0x05
    ldr w3, [sp, #152]
    mov x4, x25
    mov x5, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg with descs[mid+1..M-1], rc = old_rc
    mov x0, x19
    ldr w1, [sp, #156]
    mov w2, #0x05
    ldr w3, [sp, #136]
    add x5, x27, #1
    add x4, x25, x5, lsl #4
    sub x5, x26, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Build single cell (L_pg, prom_sep) at [sp, #96], 1 desc at [sp, #112]
    add x0, sp, #96
    mov w1, w24
    mov x2, x28
    bl L_bt_make_table_int_cell
    add x1, sp, #96
    stp x1, x0, [sp, #112]
    // Rebuild root (w23) as 0x05 with rc = R_pg and 1 cell
    mov x0, x19
    mov w1, w23
    mov w2, #0x05
    ldr w3, [sp, #156]
    add x4, sp, #112
    mov x5, #1
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f

90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// int64_t table_put(PAGER *pager, uint32_t root, int64_t rowid, const STR *record) -> 0 or NOT_MINE.
// Fast rightmost append path; handles in-place replacement, overflow chains, 2-way/3-way leaf splits,
// page-1 single-cell overflow, and recursive interior splits.
FN(table_put)
    // Frame: 96 saved regs + 64 locals (SI 32 + vars 32) + 1024 path (64 * 16) = 1184 bytes
    sub sp, sp, #1184
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..127]:  SPLIT_INFO (32)
    //   [sp, #128]:      cell_buf (scratch)
    //   [sp, #136]:      slot_len
    //   [sp, #144]:      found (u32), pos (u32)
    //   [sp, #152]:      desc_base
    //   [sp, #160..1183]: path[64] (1024)
    mov x19, x0                     // pager
    mov w20, w1                     // cur_pgno = root
    mov x21, x2                     // rowid
    mov x22, x3                     // record
    cbz x19, 99f
    cbz x22, 99f
    ldp x0, x1, [x22]
    cbz x0, 99f
    cbz x1, 99f
    add x23, sp, #160               // path base
    mov w24, #0                     // depth = 0

    // ---- Step 1: Descend from root to leaf, fast-checking rightmost key ----
1:  cmp w24, #MAX_DEPTH
    b.hs 99f
    // Cycle guard
    mov w5, #0
2:  cmp w5, w24
    b.hs 3f
    add x6, x23, x5, lsl #4
    ldr w7, [x6, #PE_PGNO]
    cmp w7, w20
    b.eq 99f
    add w5, w5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #0                      // table only
    bl L_bt_check_page
    cbz x0, 99f
    mov x25, x0                     // page
    mov w26, w1                     // kind
    mov w27, w2                     // ncells
    mov w28, w3                     // ptr_start
    cmp w26, #0x0d
    b.eq 20f
    // ---- Interior table page (0x05) ----
    mov w9, w27                     // default cidx = ncells (right_child)
    cbz w27, 15f
    // Fast append check: if rowid > sep[ncells - 1], immediately descend right_child!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w28
    sub w3, w27, #1
    bl L_bt_table_int_sep
    cbz x1, 99f
    cmp x21, x0
    b.gt 15f                        // rowid > last_sep -> right_child!
    // Binary search smallest lo in [0, ncells) with sep[lo] >= rowid
    mov w9, #0                      // lo
    mov w10, w27                    // hi
10: cmp w9, w10
    b.hs 15f
    add w11, w9, w10
    lsr w11, w11, #1                // mid
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w28
    mov w3, w11
    bl L_bt_table_int_sep
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x1, 99f
    cmp x0, x21
    b.lt 11f
    mov w10, w11
    b 10b
11: add w9, w11, #1
    b 10b
15: // Record path[depth++] = (cur_pgno, cidx=w9, kind, ncells)
    add x6, x23, x24, lsl #4
    str w20, [x6, #PE_PGNO]
    str w9, [x6, #PE_IDX]
    str w26, [x6, #PE_KIND]
    str w27, [x6, #PE_NCELLS]
    add w24, w24, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w20
    mov w3, w9
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 1b

20: // ---- Leaf table page (0x0d): find pos & found (matches fsqlite search_integer_key_table_leaf) ----
    mov w9, #0                      // pos = 0
    mov w10, #0                     // found = 0
    cbz w27, 30f
    // Check cell[0] first (matches fsqlite: if target <= first_rowid, lands at 0)
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w28
    mov w3, #0
    bl L_bt_table_leaf_rowid
    cbz x1, 99f
    cmp x21, x0
    b.lt 201f                       // target < cell[0] -> insert at 0
    b.eq 202f                       // target == cell[0] -> replace 0!
    // Fast append check: compare with last cell (ncells - 1)
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w28
    sub w3, w27, #1
    bl L_bt_table_leaf_rowid
    cbz x1, 99f
    cmp x21, x0
    b.gt 21f                        // strictly after last -> append!
    b.eq 22f                        // equal to last -> replace last!
    // Binary search [1, ncells - 1)
    mov w9, #1                      // lo
    sub w11, w27, #1                // hi = ncells - 1 (already know cell[0] < rowid < cell[ncells-1])
23: cmp w9, w11
    b.hs 30f
    add w12, w9, w11
    lsr w12, w12, #1                // mid
    stp x9, x11, [sp, #-16]!
    stp x12, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, w28
    mov w3, w12
    bl L_bt_table_leaf_rowid
    ldp x12, xzr, [sp], #16
    ldp x9, x11, [sp], #16
    cbz x1, 99f
    cmp x0, x21
    b.eq 24f
    b.lt 25f
    mov w11, w12
    b 23b
25: add w9, w12, #1
    b 23b
24: mov w9, w12
    mov w10, #1
    b 30f
201: mov w9, #0
    mov w10, #0
    b 30f
202: mov w9, #0
    mov w10, #1
    b 30f
21: mov w9, w27                     // pos = ncells
    mov w10, #0
    b 30f
22: sub w9, w27, #1                 // pos = ncells - 1
    mov w10, #1

30: // Push leaf onto path[depth++]
    add x6, x23, x24, lsl #4
    str w20, [x6, #PE_PGNO]
    str w9, [x6, #PE_IDX]
    str w26, [x6, #PE_KIND]
    str w27, [x6, #PE_NCELLS]
    add w24, w24, #1
    str w10, [sp, #144]             // found
    str w9, [sp, #148]              // pos
    // Dirty leaf page
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x25, x0                     // dirty leaf page
    // If replacing existing row (found == 1), drop old cell (frees old overflow chain for reuse!)
    ldr w10, [sp, #144]
    cbz w10, 31f
    mov x0, x19
    mov x1, x25
    mov w2, w20
    ldr w3, [sp, #148]
    mov w4, #1                      // free_ovfl = 1
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    sub w27, w27, #1                // ncells decremented
31: // Build new cell into scratch+0
    mov x0, x19
    bl L_bt_ensure_scratch
    str x0, [sp, #128]              // cell_buf
    mov x3, x0
    mov x0, x19
    mov x1, x21                     // rowid
    mov x2, x22                     // record
    bl L_bt_build_table_leaf_cell
    cbz x0, 99f
    str x0, [sp, #136]              // slot_len
    // Try inserting into leaf page
    mov x5, x0                      // slot_len
    mov x0, x19
    mov x1, x25                     // leaf
    mov w2, w20                     // leaf_pgno
    ldr w3, [sp, #148]              // pos
    ldr x4, [sp, #128]              // cell_buf
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f                     // inserted! (FAST PATH EXIT!)

    // ---- Step 4: Leaf Split (2-way, rightmost-append, 3-way middle-giant, or page-1 single-cell) ----
    mov x0, x19
    bl L_bt_ensure_split_buf
    mov x28, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x9, x0, x1                  // desc_cur = desc_base
    str x9, [sp, #152]
    // Collect leaf's `w27` cells, inserting new cell at `pos`
    cmp w20, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add w26, w4, #8                 // ptr_start for 0x0d
    ldr w21, [sp, #148]             // pos (rowid no longer needed)
    mov w22, #0                     // i = 0
40: cmp w22, w21
    b.ne 41f
    // Insert new cell from cell_buf
    ldr x1, [sp, #128]
    ldr x2, [sp, #136]
    stp x9, x2, [sp, #-16]!
    mov x0, x28
    bl L_bt_memcpy
    ldp x9, x2, [sp], #16
    stp x28, x2, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    add x28, x28, x2
41: cmp w22, w27
    b.hs 42f
    add x5, x25, x26
    ldrh w3, [x5, x22, lsl #1]
    rev16 w3, w3
    uxth w3, w3
    stp x9, x3, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x25
    mov w2, #0x0d
    bl L_bt_cell_info
    ldp x9, x3, [sp], #16
    cbz x0, 99f
    stp x28, x0, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    stp x9, x0, [sp, #-16]!
    mov x2, x0
    add x1, x25, x3
    mov x0, x28
    bl L_bt_memcpy
    ldp x9, x0, [sp], #16
    add x28, x28, x0
    add w22, w22, #1
    b 40b

42: // M = ncells + 1 = (desc_cur - desc_base) / 16
    ldr x25, [sp, #152]             // desc_base
    sub x26, x9, x25
    lsr x26, x26, #4                // M
    ldr x28, [x19, #PG_USABLE]
    sub x28, x28, #8                // child_cap = usable - 8
    // Special case: M == 1 (page 1 single cell too big for usable - 108)
    cmp x26, #1
    b.ne 45f
    cmp w24, #1
    b.ne 99f
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w22, w0                     // c0
    mov x0, x19
    mov w1, w22
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, #1
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rewrite root (page 1) as 0x05 with 0 cells, right_child = c0
    mov x0, x19
    mov w1, w20
    mov w2, #0x05
    mov w3, w22
    mov x4, x25
    mov x5, #0
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    b 90f

45: // M >= 2: check rightmost append optimization (pos == old_ncells == M - 1)
    cmp w21, w27
    b.ne 46f
    sub x10, x26, #1                // best_k = M - 1 (2-way rightmost append split!)
    b 50f

46: // General 2-way balanced split search over k = 1..M-1
    // First compute total_bytes = sum(desc[i].len + 2)
    mov x9, #0                      // total_bytes
    mov x11, #0
461:
    cmp x11, x26
    b.hs 462f
    add x12, x25, x11, lsl #4
    ldr x13, [x12, #DS_LEN]
    add x9, x9, x13
    add x9, x9, #2
    add x11, x11, #1
    b 461b
462:
    mov x10, #0                     // best_k = 0 (none yet)
    mov x11, #-1                    // best_diff = UINT64_MAX
    mov x12, #0                     // prefix_bytes
    mov x13, #1                     // k = 1 .. M - 1
463:
    cmp x13, x26
    b.hs 47f
    sub x14, x13, #1
    add x14, x25, x14, lsl #4
    ldr x15, [x14, #DS_LEN]
    add x12, x12, x15
    add x12, x12, #2                // prefix_bytes for [0..k-1]
    sub x15, x9, x12                // suffix_bytes for [k..M-1]
    cmp x12, x28
    b.hi 464f
    cmp x15, x28
    b.hi 464f
    // diff = |prefix - suffix|
    subs x14, x12, x15
    b.hs 4631f
    neg x14, x14
4631:
    cmp x14, x11
    b.hs 464f
    mov x11, x14
    mov x10, x13
464:
    add x13, x13, #1
    b 463b

47: cbz x10, 60f                    // no 2-way split fits -> 3-way split around pos!

50: // ---- Execute 2-way table leaf split at k = x10 ----
    mov x27, x10                    // k
    // Read sep0 = rowid(desc[k - 1])
    sub x5, x27, #1
    add x5, x25, x5, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    bl L_bt_table_desc_rowid
    mov x28, x0                     // sep0
    cmp w24, #1
    b.eq 55f
    // Non-root leaf split: L_pg = leaf_pgno (w20), R_pg = pager_new
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w22, w0                     // R_pg
    // Rebuild L_pg [0..k-1]
    mov x0, x19
    mov w1, w20
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg [k..M-1]
    mov x0, x19
    mov w1, w22
    mov w2, #0x0d
    mov w3, #0
    add x4, x25, x27, lsl #4
    sub x5, x26, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Propagate up to parent (depth - 2)
    add x3, sp, #96
    str w20, [x3, #SI_CH0]
    str w22, [x3, #SI_RIGHT]
    mov w1, #1
    str w1, [x3, #SI_COUNT]
    str x28, [x3, #SI_SEP0]
    mov x0, x19
    mov x1, x23
    sub w2, w24, #2
    bl L_bt_table_insert_up
    b 95f

55: // Root leaf 2-way split (depth == 1): allocate c0 and c1, rewrite root as 0x05
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w21, w0                     // c0
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w22, w0                     // c1
    mov x0, x19
    mov w1, w21
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    mov w1, w22
    mov w2, #0x0d
    mov w3, #0
    add x4, x25, x27, lsl #4
    sub x5, x26, x27
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Build 1 interior cell (c0, sep0) in scratch+0, 1 desc in SPLIT_INFO stack space [sp, #96]
    ldr x0, [sp, #128]
    mov w1, w21
    mov x2, x28
    bl L_bt_make_table_int_cell
    ldr x1, [sp, #128]
    stp x1, x0, [sp, #96]
    mov x0, x19
    mov w1, w20
    mov w2, #0x05
    mov w3, w22
    add x4, sp, #96
    mov x5, #1
    bl L_bt_rebuild_page
    b 95f

60: // ---- Execute 3-way table leaf split around pos (w21): [0..pos-1], [pos..pos], [pos+1..M-1] ----
    // Guaranteed 1 <= pos <= M - 2
    sub x5, x21, #1
    add x5, x25, x5, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    bl L_bt_table_desc_rowid
    str x0, [sp, #(96 + SI_SEP0)]   // sep0
    add x5, x25, x21, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    bl L_bt_table_desc_rowid
    str x0, [sp, #(96 + SI_SEP1)]   // sep1
    cmp w24, #1
    b.eq 65f
    // Non-root 3-way: c0 = leaf_pgno (w20), c1 = new, c2 = new
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w27, w0                     // c1
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w28, w0                     // c2
    // Rebuild c0 [0..pos-1]
    mov x0, x19
    mov w1, w20
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, x21
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild c1 [pos..pos]
    mov x0, x19
    mov w1, w27
    mov w2, #0x0d
    mov w3, #0
    add x4, x25, x21, lsl #4
    mov x5, #1
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild c2 [pos+1..M-1]
    mov x0, x19
    mov w1, w28
    mov w2, #0x0d
    mov w3, #0
    add x5, x21, #1
    add x4, x25, x5, lsl #4
    sub x5, x26, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Propagate 2 separators up to parent
    add x3, sp, #96
    str w20, [x3, #SI_CH0]
    str w27, [x3, #SI_CH1]
    str w28, [x3, #SI_RIGHT]
    mov w1, #2
    str w1, [x3, #SI_COUNT]
    mov x0, x19
    mov x1, x23
    sub w2, w24, #2
    bl L_bt_table_insert_up
    b 95f

65: // Root leaf 3-way split: allocate c0, c1, c2; rebuild root as 0x05 with 2 cells
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w22, w0                     // c0
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w27, w0                     // c1
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w28, w0                     // c2
    // Rebuild c0, c1, c2
    mov x0, x19
    mov w1, w22
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, x21
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    mov w1, w27
    mov w2, #0x0d
    mov w3, #0
    add x4, x25, x21, lsl #4
    mov x5, #1
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    mov w1, w28
    mov w2, #0x0d
    mov w3, #0
    add x5, x21, #1
    add x4, x25, x5, lsl #4
    sub x5, x26, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Build 2 interior cells in scratch+0, 2 descs at [sp, #96..127] (load sep0/sep1 first!)
    ldr x21, [sp, #(96 + SI_SEP0)]
    ldr x26, [sp, #(96 + SI_SEP1)]
    ldr x25, [sp, #128]             // scratch+0
    mov x0, x25
    mov w1, w22
    mov x2, x21
    bl L_bt_make_table_int_cell
    stp x25, x0, [sp, #96]          // desc[0]
    add x25, x25, #16
    mov x0, x25
    mov w1, w27
    mov x2, x26
    bl L_bt_make_table_int_cell
    stp x25, x0, [sp, #112]         // desc[1]
    mov x0, x19
    mov w1, w20
    mov w2, #0x05
    mov w3, w28
    add x4, sp, #96
    mov x5, #2
    bl L_bt_rebuild_page
    b 95f

90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1184
    ret
END(table_put)

// int64_t table_drop(PAGER *pager, uint32_t root, int64_t rowid) -> 0 (deleted), 1 (not found), NOT_MINE (-1).
// Drops row, frees overflow chain, merges or redistributes underfull pages, and collapses empty root.
FN(table_drop)
    // Frame: 96 saved regs + 96 locals (SI 32 + bridge 16 + vars 48) + 1024 path = 1216 bytes
    sub sp, sp, #1216
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..127]:  SPLIT_INFO (32)
    //   [sp, #128..143]: bridge cell buf (16)
    //   [sp, #144]:      L_pg (u32), R_pg (u32)
    //   [sp, #152]:      sidx (u32), kind (u32)
    //   [sp, #160]:      parent_pgno (u32), root_pgno (u32)
    //   [sp, #168]:      desc_base
    //   [sp, #176]:      R_rc (u32), L_rc (u32)
    //   [sp, #184]:      total_bytes
    //   [sp, #192..1215]: path[64]
    mov x19, x0                     // pager
    mov w20, w1                     // cur_pgno
    mov x21, x2                     // rowid
    cbz x19, 99f
    str w20, [sp, #164]             // root_pgno
    add x22, sp, #192               // path base
    mov w23, #0                     // depth = 0

    // ---- Step 1: Descend to leaf ----
1:  cmp w23, #MAX_DEPTH
    b.hs 99f
    mov w5, #0
2:  cmp w5, w23
    b.hs 3f
    add x6, x22, x5, lsl #4
    ldr w7, [x6, #PE_PGNO]
    cmp w7, w20
    b.eq 99f
    add w5, w5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0                     // page
    mov w25, w1                     // kind
    mov w26, w2                     // ncells
    mov w27, w3                     // ptr_start
    cmp w25, #0x0d
    b.eq 15f
    // Interior: binary search smallest lo with sep[lo] >= rowid
    mov w9, #0
    mov w10, w26
10: cmp w9, w10
    b.hs 12f
    add w11, w9, w10
    lsr w11, w11, #1
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w27
    mov w3, w11
    bl L_bt_table_int_sep
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x1, 99f
    cmp x0, x21
    b.lt 11f
    mov w10, w11
    b 10b
11: add w9, w11, #1
    b 10b
12: add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w9, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w9
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 1b

15: // Leaf: binary search for exact rowid
    mov w9, #0
    mov w10, w26
16: cmp w9, w10
    b.hs 91f                        // not found -> return 1!
    add w11, w9, w10
    lsr w11, w11, #1
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w27
    mov w3, w11
    bl L_bt_table_leaf_rowid
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x1, 99f
    cmp x0, x21
    b.eq 18f
    b.lt 17f
    mov w10, w11
    b 16b
17: add w9, w11, #1
    b 16b

18: // Found at pos = w11 on leaf w20! Push leaf and drop cell.
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w11, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    mov w21, w11                    // save pos
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x1, x0
    mov x0, x19
    mov w2, w20
    mov w3, w21
    mov w4, #1                      // free_ovfl = 1
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f

    // ---- Step 2: Rebalance loop from d = depth - 1 down to 1 ----
    sub w24, w23, #1                // d
20: cbz w24, 70f                    // reached root -> check root collapse
    add x6, x22, x24, lsl #4
    ldr w25, [x6, #PE_PGNO]         // P = path[d].pgno
    mov x0, x19
    mov w1, w25
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    // x0=page, w1=kind, w2=ncells
    mov x26, x0
    mov w27, w1                     // kind (0x0d or 0x05)
    str w27, [sp, #156]
    cbz w2, 22f                     // empty non-root page -> MUST rebalance!
    // Check used < cap / 3
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    mov w2, w25
    mov w3, w27
    bl L_bt_page_used_bytes
    tbnz x0, #63, 99f
    ldr x1, [x19, #PG_USABLE]
    mov x2, #8
    cmp w27, #0x05
    mov x3, #12
    csel x2, x3, x2, eq
    sub x1, x1, x2                  // cap
    mov x3, #3
    udiv x1, x1, x3                 // cap / 3
    cmp x0, x1
    b.hs 90f                        // healthy fill -> done!

22: // Underfull non-root page P at depth d (w24): inspect parent at d - 1
    sub w5, w24, #1
    add x6, x22, x5, lsl #4
    ldr w28, [x6, #PE_PGNO]         // parent_pgno
    ldr w21, [x6, #PE_IDX]          // cidx
    str w28, [sp, #160]
    mov x0, x19
    mov w1, w28
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    // w2 = parent_ncells
    cbz w2, 70f                     // parent has 0 cells (e.g. page 1 with 1 big child) -> check root collapse
    mov x26, x0                     // parent_page
    mov w20, w3                     // parent_ptr_start
    // Choose sibling: left if cidx > 0, else right
    cbz w21, 23f
    sub w5, w21, #1                 // sidx = cidx - 1
    str w5, [sp, #152]
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    mov w2, w28
    mov w3, w5
    bl L_bt_get_child               // L_pg = left_child(cidx - 1)
    cbz w0, 99f
    str w0, [sp, #144]              // L_pg
    str w25, [sp, #148]             // R_pg = P
    b 24f
23: str wzr, [sp, #152]             // sidx = 0
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    mov w2, w28
    mov w3, #1
    bl L_bt_get_child               // R_pg = child(1)
    cbz w0, 99f
    str w25, [sp, #144]             // L_pg = P
    str w0, [sp, #148]              // R_pg

24: // Collect all cells of L_pg (+ bridge cell if 0x05) + R_pg into split_buf
    mov x0, x19
    bl L_bt_ensure_split_buf
    mov x25, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x28, x0, x1                 // desc_cur = desc_base
    str x28, [sp, #168]
    // Validate L_pg and collect its cells
    mov x0, x19
    ldr w1, [sp, #144]
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, w27
    b.ne 99f
    // If interior (0x05), save L_rc
    cmp w27, #0x05
    b.ne 25f
    ldr w3, [x0, #8]                // non-root page so head == 0
    rev w3, w3
    str w3, [sp, #180]              // L_rc
25: mov x1, x0                      // L_page
    ldr x0, [x19, #PG_USABLE]
    ldr w2, [sp, #144]
    mov w3, w27
    mov x4, x25
    mov x5, x28
    bl L_bt_collect_page_cells
    cbz x0, 99f
    mov x25, x0
    mov x28, x1
    // If interior (0x05), append bridge cell (L_rc, sep[sidx])
    cmp w27, #0x05
    b.ne 26f
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26                     // parent_page
    mov w2, w20                     // parent_ptr_start
    ldr w3, [sp, #152]              // sidx
    bl L_bt_table_int_sep
    cbz x1, 99f
    mov x2, x0                      // sep
    mov x0, x25                     // write directly at byte_cur!
    ldr w1, [sp, #180]              // L_rc
    bl L_bt_make_table_int_cell
    stp x25, x0, [x28, #DS_PTR]
    add x28, x28, #DESC_SZ
    add x25, x25, x0
26: // Validate R_pg and collect its cells
    mov x0, x19
    ldr w1, [sp, #148]
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, w27
    b.ne 99f
    cmp w27, #0x05
    b.ne 27f
    ldr w3, [x0, #8]
    rev w3, w3
    str w3, [sp, #176]              // R_rc
27: mov x1, x0                      // R_page
    ldr x0, [x19, #PG_USABLE]
    ldr w2, [sp, #148]
    mov w3, w27
    mov x4, x25
    mov x5, x28
    bl L_bt_collect_page_cells
    cbz x0, 99f
    // Compute M and total_bytes = sum(desc[i].len + 2)
    ldr x25, [sp, #168]             // desc_base
    sub x26, x1, x25
    lsr x26, x26, #4                // M
    mov x9, #0                      // total_bytes
    mov x10, #0
28: cmp x10, x26
    b.hs 29f
    add x11, x25, x10, lsl #4
    ldr x12, [x11, #DS_LEN]
    add x9, x9, x12
    add x9, x9, #2
    add x10, x10, #1
    b 28b
29: str x9, [sp, #184]              // total_bytes
    ldr x10, [x19, #PG_USABLE]
    mov x11, #8
    cmp w27, #0x05
    mov x12, #12
    csel x11, x12, x11, eq
    sub x10, x10, x11               // cap (usable - 8 or usable - 12)
    cmp x9, x10
    b.hi 40f                        // doesn't fit in 1 page -> REDISTRIBUTE!

    // ---- Subcase A: MERGE L_pg and R_pg into L_pg ----
    mov x0, x19
    ldr w1, [sp, #144]              // L_pg
    mov w2, w27
    ldr w3, [sp, #176]              // R_rc (ignored for 0x0d)
    mov x4, x25
    mov x5, x26                     // M
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // In parent: update slot (sidx + 1) to L_pg, then drop separator cell sidx
    mov x0, x19
    ldr w1, [sp, #160]
    bl SYM(pager_write)
    cbz x0, 99f
    mov x28, x0                     // dirty parent
    ldr w1, [sp, #160]
    ldr w2, [sp, #152]
    add w2, w2, #1                  // sidx + 1
    ldr w3, [sp, #144]              // L_pg
    bl L_bt_set_child
    mov x0, x19
    mov x1, x28
    ldr w2, [sp, #160]
    ldr w3, [sp, #152]              // sidx
    mov w4, #0
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    // Free R_pg
    mov x0, x19
    ldr w1, [sp, #148]
    bl SYM(pager_free)
    // Continue rebalancing upward at parent (d - 1)
    sub w24, w24, #1
    b 20b

40: // ---- Subcase B: REDISTRIBUTE L_pg and R_pg ----
    cmp w27, #0x05
    b.eq 50f
    // Leaf redistribute (0x0d): find best split k in 1..M-1 fitting both halves in cap (x10)
    ldr x9, [sp, #184]              // total_bytes
    mov x11, #0                     // best_k
    mov x12, #-1                    // best_diff
    mov x13, #0                     // prefix
    mov x14, #1                     // k
41: cmp x14, x26
    b.hs 43f
    sub x15, x14, #1
    add x15, x25, x15, lsl #4
    ldr x5, [x15, #DS_LEN]
    add x13, x13, x5
    add x13, x13, #2
    sub x5, x9, x13                 // suffix
    cmp x13, x10
    b.hi 42f
    cmp x5, x10
    b.hi 42f
    subs x6, x13, x5
    b.hs 411f
    neg x6, x6
411:
    cmp x6, x12
    b.hs 42f
    mov x12, x6
    mov x11, x14
42: add x14, x14, #1
    b 41b
43: cbz x11, 90f                    // defensive: keep as-is if no split found
    mov x28, x11                    // k
    // Rebuild L_pg [0..k-1] and R_pg [k..M-1]
    mov x0, x19
    ldr w1, [sp, #144]
    mov w2, #0x0d
    mov w3, #0
    mov x4, x25
    mov x5, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    ldr w1, [sp, #148]
    mov w2, #0x0d
    mov w3, #0
    add x4, x25, x28, lsl #4
    sub x5, x26, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // new_sep = rowid(desc[k - 1])
    sub x5, x28, #1
    add x5, x25, x5, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    bl L_bt_table_desc_rowid
    mov x21, x0                     // new_sep
    b 60f

50: // Interior redistribute (0x05): split at mid = M / 2
    cmp x26, #3
    b.lo 90f
    lsr x28, x26, #1                // mid
    add x5, x25, x28, lsl #4
    ldp x0, x1, [x5, #DS_PTR]
    ldr w6, [x0]
    rev w6, w6                      // mid_left_rc
    str w6, [sp, #180]
    add x1, x0, x1
    add x0, x0, #4
    bl L_bt_get_varint
    cbz x1, 99f
    mov x21, x0                     // new_sep = sep(mid)
    // Rebuild L_pg [0..mid-1], rc = mid_left_rc
    mov x0, x19
    ldr w1, [sp, #144]
    mov w2, #0x05
    ldr w3, [sp, #180]
    mov x4, x25
    mov x5, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg [mid+1..M-1], rc = R_rc
    mov x0, x19
    ldr w1, [sp, #148]
    mov w2, #0x05
    ldr w3, [sp, #176]
    add x5, x28, #1
    add x4, x25, x5, lsl #4
    sub x5, x26, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f

60: // Replace separator cell sidx in parent with (L_pg, new_sep (x21))
    mov x0, x19
    ldr w1, [sp, #160]
    bl SYM(pager_write)
    cbz x0, 99f
    mov x1, x0
    mov x0, x19
    ldr w2, [sp, #160]
    ldr w3, [sp, #152]              // sidx
    mov w4, #0
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    // Insert (L_pg, new_sep) at (parent_depth = d - 1, idx = sidx) via L_bt_table_insert_up!
    sub w2, w24, #1
    add x6, x22, x2, lsl #4
    ldr w3, [sp, #152]
    str w3, [x6, #PE_IDX]
    add x3, sp, #96
    ldr w4, [sp, #144]
    str w4, [x3, #SI_CH0]
    ldr w4, [sp, #148]
    str w4, [x3, #SI_RIGHT]
    mov w4, #1
    str w4, [x3, #SI_COUNT]
    str x21, [x3, #SI_SEP0]
    mov x0, x19
    mov x1, x22
    bl L_bt_table_insert_up
    b 95f

70: // ---- Step 3: Root collapse check (if root is 0x05 with 0 cells and child fits in root) ----
    ldr w20, [sp, #164]             // root_pgno
71: mov x0, x19
    mov w1, w20
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, #0x05
    b.ne 90f
    cbnz w2, 90f                    // root has >= 1 cell -> done
    // root is 0x05 with 0 cells: inspect right_child
    cmp w20, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x5, x0, x4
    ldr w25, [x5, #8]
    rev w25, w25                    // child_pgno
    mov x0, x19
    mov w1, w25
    mov w2, #0
    bl L_bt_check_page
    cbz x0, 99f
    mov x26, x0                     // child_page
    mov w27, w1                     // child_kind
    // Check child_used <= root_cap
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    mov w2, w25
    mov w3, w27
    bl L_bt_page_used_bytes
    tbnz x0, #63, 99f
    ldr x1, [x19, #PG_USABLE]
    cmp w20, #1
    mov x2, #100
    csel x2, x2, xzr, eq
    sub x1, x1, x2
    mov x3, #8
    cmp w27, #0x05
    mov x4, #12
    csel x3, x4, x3, eq
    sub x1, x1, x3                  // root_cap
    cmp x0, x1
    b.hi 90f                        // child too big for page 1 -> leave root as 0x05 with 0 cells!
    // Copy child into root and free child!
    mov w28, #0
    cmp w27, #0x05
    b.ne 72f
    ldr w28, [x26, #8]
    rev w28, w28                    // child_rc
72: mov x0, x19
    bl L_bt_ensure_split_buf
    mov x21, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x22, x0, x1                 // desc_base (path no longer needed)
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    mov w2, w25
    mov w3, w27
    mov x4, x21
    mov x5, x22
    bl L_bt_collect_page_cells
    cbz x0, 99f
    sub x5, x1, x22
    lsr x5, x5, #4                  // count
    mov x0, x19
    mov w1, w20                     // root
    mov w2, w27
    mov w3, w28
    mov x4, x22
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    mov w1, w25
    bl SYM(pager_free)
    b 71b                           // re-check in case root is still empty interior

90: mov x0, #0
    b 95f
91: mov x0, #1
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1216
    ret
END(table_drop)

// ============================================================================
// SECTION 6: Index B-tree (index_put, index_drop, split, rebalance)
// ============================================================================

// Internal helper: L_bt_index_raw_len(x0=usable, x1=payload_cell_ptr, x2=end) -> x0=raw_len (0 on corrupt).
// `payload_cell_ptr` points at varint(plen) (i.e. cell start for 0x0a, cell+4 for 0x02).
// Returns unpadded raw byte length = varint_len(plen) + local + (has_ovfl ? 4 : 0).
.p2align 2
L_bt_index_raw_len:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0                     // usable
    mov x20, x1                     // start
    mov x0, x1
    mov x1, x2
    bl L_bt_get_varint              // x0=plen, x1=after_varint
    cbz x1, 9f
    sub x10, x1, x20                // vlen
    stp x10, xzr, [sp, #-16]!
    mov x1, x0                      // plen
    mov x0, x19                     // usable
    mov w2, #1                      // is_index = 1
    bl L_bt_local_len               // x0=local, w1=has_ovfl
    ldp x10, xzr, [sp], #16
    add x0, x0, x10                 // vlen + local
    cbz w1, 8f
    add x0, x0, #4                  // + 4-byte ovfl ptr
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Internal helper: L_bt_index_split_up(x0=pager, x1=path, w2=cur_depth, w3=pos, x4=cell_buf, x5=slot_len) -> 0 or NOT_MINE.
// Handles splitting an overfull index page (0x0a leaf or 0x02 interior) at path[cur_depth], propagating up to root.
// `cell_buf` must be scratch+0 (not aliasing split_buf).
.p2align 2
L_bt_index_split_up:
    // Frame: 96 saved regs + 64 locals = 160 bytes
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96]:  desc_base
    //   [sp, #104]: prom_len
    //   [sp, #112]: old_rc (u32), left_rc (u32)
    //   [sp, #120]: kind (u32), ptr_start (u32)
    //   [sp, #128]: L_pg (u32), R_pg (u32)
    //   [sp, #136]: single desc (16 bytes: 136..151) for root split
    mov x19, x0                     // pager
    mov x20, x1                     // path
    mov w21, w2                     // cur_depth
    mov w22, w3                     // pos
    mov x23, x4                     // cell_buf (always scratch+0)
    mov x24, x5                     // slot_len

1:  // Split page P = path[cur_depth].pgno with cell_buf[0..slot_len) inserted at pos (w22)
    add x5, x20, x21, lsl #4
    ldr w25, [x5, #PE_PGNO]         // P
    mov x0, x19
    mov w1, w25
    bl SYM(pager_write)
    cbz x0, 99f
    mov x26, x0                     // dirty P
    // Note: index pages are never page 1 (head == 0), still handle head cleanly just in case
    cmp w25, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    add x6, x26, x4
    ldrb w7, [x6, #0]               // kind (0x0a or 0x02)
    str w7, [sp, #120]
    ldrh w27, [x6, #3]
    rev16 w27, w27
    uxth w27, w27                   // old_ncells
    mov w8, #8
    str wzr, [sp, #112]             // old_rc = 0
    cmp w7, #0x02
    b.ne 2f
    mov w8, #12
    ldr w9, [x6, #8]
    rev w9, w9
    str w9, [sp, #112]              // old_rc
2:  add w8, w8, w4                  // ptr_start
    str w8, [sp, #124]
    // Collect all M = old_ncells + 1 cells into split_buf
    mov x0, x19
    bl L_bt_ensure_split_buf
    mov x28, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x9, x0, x1                  // desc_cur = desc_base
    str x9, [sp, #96]
    mov w10, #0                     // i = 0
3:  cmp w10, w22
    b.ne 4f
    // Insert pending cell_buf (x23, x24)
    stp x9, x10, [sp, #-16]!
    mov x0, x28
    mov x1, x23
    mov x2, x24
    bl L_bt_memcpy
    ldp x9, x10, [sp], #16
    stp x28, x24, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    add x28, x28, x24
4:  cmp w10, w27
    b.hs 5f
    ldr w8, [sp, #124]
    add x5, x26, x8
    ldrh w3, [x5, x10, lsl #1]
    rev16 w3, w3
    uxth w3, w3                     // off
    stp x9, x10, [sp, #-16]!
    stp x3, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x26
    ldr w2, [sp, #(120 + 32)]       // kind
    bl L_bt_cell_info               // x0 = slot_len
    ldp x3, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x0, 99f
    stp x28, x0, [x9, #DS_PTR]
    add x9, x9, #DESC_SZ
    stp x9, x10, [sp, #-16]!
    stp x0, xzr, [sp, #-16]!
    mov x2, x0
    add x1, x26, x3
    mov x0, x28
    bl L_bt_memcpy
    ldp x0, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    add x28, x28, x0
    add w10, w10, #1
    b 3b

5:  // M = (desc_cur - desc_base) / 16 (guaranteed >= 3 for index pages!)
    ldr x26, [sp, #96]              // desc_base
    sub x27, x9, x26
    lsr x27, x27, #4                // M
    cmp x27, #3
    b.lo 99f
    // Compute total_bytes and choose mid in [1 .. M - 2] closest to total_bytes / 2
    mov x9, #0
    mov x10, #0
6:  cmp x10, x27
    b.hs 7f
    add x11, x26, x10, lsl #4
    ldr x12, [x11, #DS_LEN]
    add x9, x9, x12
    add x9, x9, #2
    add x10, x10, #1
    b 6b
7:  // Choose mid in [1 .. M - 2] with left_bytes <= cap && right_bytes <= cap, minimizing |left - right|
    ldr x10, [x19, #PG_USABLE]
    ldr w11, [sp, #120]
    mov x12, #8
    cmp w11, #0x02
    mov x13, #12
    csel x12, x13, x12, eq
    sub x10, x10, x12               // cap
    mov x28, #0                     // best_mid = 0
    mov x11, #-1                    // best_diff = UINT64_MAX
    mov x12, #0                     // left_bytes = sum(0..m-1)
    mov x13, #1                     // m = 1 .. M - 2
    sub x14, x27, #1                // M - 1
8:  cmp x13, x14
    b.hs 85f
    sub x15, x13, #1
    add x15, x26, x15, lsl #4
    ldr x5, [x15, #DS_LEN]
    add x12, x12, x5
    add x12, x12, #2                // left_bytes
    add x15, x26, x13, lsl #4
    ldr x5, [x15, #DS_LEN]          // mid cell len
    add x5, x5, #2
    sub x6, x9, x12
    sub x6, x6, x5                  // right_bytes = total - left - mid_cell
    cmp x12, x10
    b.hi 82f
    cmp x6, x10
    b.hi 82f
    subs x7, x12, x6
    b.hs 81f
    neg x7, x7
81: cmp x7, x11
    b.hs 82f
    mov x11, x7
    mov x28, x13
82: add x13, x13, #1
    b 8b
85: cbz x28, 99f

9:  // Build promoted interior cell in scratch+0 (x23) from desc[mid] (x28):
    //   If kind == 0x02: left_rc = be32(ptr), payload_part = ptr + 4
    //   If kind == 0x0a: left_rc = 0, payload_part = ptr
    add x5, x26, x28, lsl #4
    ldp x1, x2, [x5, #DS_PTR]       // ptr, slot_len
    add x2, x1, x2                  // end
    ldr w7, [sp, #120]              // kind
    str wzr, [sp, #116]             // left_rc = 0
    cmp w7, #0x02
    b.ne 10f
    ldr w6, [x1]
    rev w6, w6
    str w6, [sp, #116]              // left_rc
    add x1, x1, #4
10: stp x1, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    // x1=payload_part, x2=end
    bl L_bt_index_raw_len           // x0 = raw_len (unpadded!)
    ldp x1, xzr, [sp], #16
    cbz x0, 99f
    add x24, x0, #4                 // prom_len = 4 + raw_len (>= 5)
    str x24, [sp, #104]
    // Copy raw_len bytes to scratch+0 + 4 (left_child at +0 filled once L_pg is known)
    mov x2, x0
    add x0, x23, #4
    bl L_bt_memcpy
    // Allocate child page(s)
    cbz w21, 20f
    // Non-root split: L_pg = P (w25), R_pg = pager_new
    str w25, [sp, #128]
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    str w0, [sp, #132]              // R_pg
    // Rebuild L_pg [0..mid-1]
    mov x0, x19
    mov w1, w25
    ldr w2, [sp, #120]
    ldr w3, [sp, #116]              // left_rc
    mov x4, x26
    mov x5, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg [mid+1..M-1]
    mov x0, x19
    ldr w1, [sp, #132]
    ldr w2, [sp, #120]
    ldr w3, [sp, #112]              // old_rc
    add x5, x28, #1
    add x4, x26, x5, lsl #4
    sub x5, x27, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Stamp L_pg into scratch+0[0..3]
    rev w1, w25
    str w1, [x23, #0]
    // Insert promoted cell into parent = path[cur_depth - 1]
    sub w21, w21, #1
    add x5, x20, x21, lsl #4
    ldr w25, [x5, #PE_PGNO]         // parent_pgno
    ldr w22, [x5, #PE_IDX]          // cidx
    mov x0, x19
    mov w1, w25
    bl SYM(pager_write)
    cbz x0, 99f
    mov x26, x0                     // dirty parent
    // Update child slot cidx to R_pg
    mov w1, w25
    mov w2, w22
    ldr w3, [sp, #132]
    bl L_bt_set_child
    // Try inserting promoted cell (x23, x24) at cidx
    mov x0, x19
    mov x1, x26
    mov w2, w25
    mov w3, w22
    mov x4, x23
    ldr x5, [sp, #104]
    mov x24, x5
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f                     // fit in parent -> done!
    b 1b                            // parent full -> loop upward!

20: // Root split (cur_depth == 0): allocate L_pg and R_pg, rewrite root as 0x02
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    str w0, [sp, #128]              // L_pg
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    str w0, [sp, #132]              // R_pg
    // Rebuild L_pg [0..mid-1]
    mov x0, x19
    ldr w1, [sp, #128]
    ldr w2, [sp, #120]
    ldr w3, [sp, #116]              // left_rc
    mov x4, x26
    mov x5, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Rebuild R_pg [mid+1..M-1]
    mov x0, x19
    ldr w1, [sp, #132]
    ldr w2, [sp, #120]
    ldr w3, [sp, #112]              // old_rc
    add x5, x28, #1
    add x4, x26, x5, lsl #4
    sub x5, x27, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Stamp L_pg into scratch+0[0..3], rebuild root (w25) as 0x02 with rc = R_pg and 1 cell
    ldr w1, [sp, #128]
    rev w1, w1
    str w1, [x23, #0]
    ldr x0, [sp, #104]
    stp x23, x0, [sp, #136]
    mov x0, x19
    mov w1, w25
    mov w2, #0x02
    ldr w3, [sp, #132]
    add x4, sp, #136
    mov x5, #1
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f

90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// Internal helper: L_bt_index_rebalance(x0=pager, x1=path, w2=start_depth, w3=root) -> 0 or NOT_MINE.
// Merges or redistributes underfull index pages (0x0a or 0x02) upward and collapses empty root.
.p2align 2
L_bt_index_rebalance:
    // Frame: 96 saved regs + 80 locals = 176 bytes
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96]:  L_pg (u32), R_pg (u32)
    //   [sp, #104]: sidx (u32), kind (u32)
    //   [sp, #112]: parent_pgno (u32), root_pgno (u32)
    //   [sp, #120]: L_rc (u32), R_rc (u32)
    //   [sp, #128]: desc_base
    //   [sp, #136]: total_bytes
    //   [sp, #144]: prom_len
    //   [sp, #152]: mid_left_rc (u32), parent_ptr_start (u32)
    mov x19, x0                     // pager
    mov x20, x1                     // path
    mov w21, w2                     // d = start_depth
    str w3, [sp, #116]              // root_pgno

1:  cbz w21, 70f                    // reached root -> collapse check
    add x6, x20, x21, lsl #4
    ldr w22, [x6, #PE_PGNO]         // P = path[d].pgno
    mov x0, x19
    mov w1, w22
    mov w2, #1                      // index only
    bl L_bt_check_page
    cbz x0, 99f
    mov x23, x0                     // page P
    mov w24, w1                     // kind (0x0a or 0x02)
    str w24, [sp, #108]
    cbz w2, 2f                      // empty non-root page -> MUST rebalance
    ldr x0, [x19, #PG_USABLE]
    mov x1, x23
    mov w2, w22
    mov w3, w24
    bl L_bt_page_used_bytes
    tbnz x0, #63, 99f
    ldr x1, [x19, #PG_USABLE]
    mov x2, #8
    cmp w24, #0x02
    mov x3, #12
    csel x2, x3, x2, eq
    sub x1, x1, x2                  // cap
    mov x3, #3
    udiv x1, x1, x3                 // cap / 3
    cmp x0, x1
    b.hs 90f                        // healthy fill -> done

2:  // Inspect parent at d - 1
    sub w5, w21, #1
    add x6, x20, x5, lsl #4
    ldr w25, [x6, #PE_PGNO]         // parent_pgno
    ldr w26, [x6, #PE_IDX]          // cidx
    str w25, [sp, #112]
    mov x0, x19
    mov w1, w25
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    cbz w2, 70f
    mov x27, x0                     // parent_page
    str w3, [sp, #156]              // parent_ptr_start
    // Pick sibling (left if cidx > 0, else right)
    cbz w26, 3f
    sub w5, w26, #1                 // sidx = cidx - 1
    str w5, [sp, #104]
    ldr x0, [x19, #PG_USABLE]
    mov x1, x27
    mov w2, w25
    mov w3, w5
    bl L_bt_get_child
    cbz w0, 99f
    str w0, [sp, #96]               // L_pg
    str w22, [sp, #100]             // R_pg = P
    b 4f
3:  str wzr, [sp, #104]             // sidx = 0
    ldr x0, [x19, #PG_USABLE]
    mov x1, x27
    mov w2, w25
    mov w3, #1
    bl L_bt_get_child
    cbz w0, 99f
    str w22, [sp, #96]              // L_pg = P
    str w0, [sp, #100]              // R_pg

4:  // Collect L_pg + demoted/adjusted parent separator cell[sidx] + R_pg into split_buf
    mov x0, x19
    bl L_bt_ensure_split_buf
    mov x22, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x28, x0, x1                 // desc_cur = desc_base
    str x28, [sp, #128]
    // Collect L_pg
    mov x0, x19
    ldr w1, [sp, #96]
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, w24
    b.ne 99f
    str wzr, [sp, #120]             // L_rc = 0
    cmp w24, #0x02
    b.ne 5f
    ldr w3, [x0, #8]
    rev w3, w3
    str w3, [sp, #120]              // L_rc
5:  mov x1, x0
    ldr x0, [x19, #PG_USABLE]
    ldr w2, [sp, #96]
    mov w3, w24
    mov x4, x22
    mov x5, x28
    bl L_bt_collect_page_cells
    cbz x0, 99f
    mov x22, x0
    mov x28, x1
    // Append parent separator cell sidx (converting 0x02 -> kind)
    ldr w3, [sp, #156]              // parent_ptr_start
    ldr w4, [sp, #104]              // sidx
    add x5, x27, x3
    ldrh w6, [x5, x4, lsl #1]
    rev16 w6, w6
    uxth w6, w6                     // sep_off on parent_page
    ldr x0, [x19, #PG_USABLE]
    add x1, x27, x6
    add x1, x1, #4                  // sep payload cell starts after 4-byte left_child
    add x2, x27, x0                 // parent_page + usable
    stp x1, xzr, [sp, #-16]!
    bl L_bt_index_raw_len           // x0 = raw_len
    ldp x1, xzr, [sp], #16
    cbz x0, 99f
    mov x23, x0                     // raw_len
    cmp w24, #0x02
    b.eq 6f
    // Demoting to leaf (0x0a): copy raw_len bytes to byte_cur, pad to max(4, raw_len)
    mov x0, x22
    mov x2, x23
    bl L_bt_memcpy
    mov x3, x23
51: cmp x3, #4
    b.hs 52f
    strb wzr, [x22, x3]
    add x3, x3, #1
    b 51b
52: stp x22, x3, [x28, #DS_PTR]
    add x28, x28, #DESC_SZ
    add x22, x22, x3
    b 7f
6:  // Keeping as interior (0x02): prepend L_rc (4 bytes) + raw_len bytes
    ldr w3, [sp, #120]              // L_rc
    rev w3, w3
    str w3, [x22, #0]
    add x0, x22, #4
    mov x2, x23
    bl L_bt_memcpy
    add x3, x23, #4
    stp x22, x3, [x28, #DS_PTR]
    add x28, x28, #DESC_SZ
    add x22, x22, x3
7:  // Collect R_pg
    mov x0, x19
    ldr w1, [sp, #100]
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, w24
    b.ne 99f
    str wzr, [sp, #124]             // R_rc = 0
    cmp w24, #0x02
    b.ne 8f
    ldr w3, [x0, #8]
    rev w3, w3
    str w3, [sp, #124]              // R_rc
8:  mov x1, x0
    ldr x0, [x19, #PG_USABLE]
    ldr w2, [sp, #100]
    mov w3, w24
    mov x4, x22
    mov x5, x28
    bl L_bt_collect_page_cells
    cbz x0, 99f
    // Compute M and total_bytes
    ldr x22, [sp, #128]             // desc_base
    sub x23, x1, x22
    lsr x23, x23, #4                // M
    mov x9, #0
    mov x10, #0
9:  cmp x10, x23
    b.hs 10f
    add x11, x22, x10, lsl #4
    ldr x12, [x11, #DS_LEN]
    add x9, x9, x12
    add x9, x9, #2
    add x10, x10, #1
    b 9b
10: str x9, [sp, #136]              // total_bytes
    ldr x10, [x19, #PG_USABLE]
    mov x11, #8
    cmp w24, #0x02
    mov x12, #12
    csel x11, x12, x11, eq
    sub x10, x10, x11               // cap
    cmp x9, x10
    b.hi 40f                        // doesn't fit in 1 page -> REDISTRIBUTE

    // ---- Subcase A: MERGE into L_pg ----
    mov x0, x19
    ldr w1, [sp, #96]               // L_pg
    mov w2, w24
    ldr w3, [sp, #124]              // R_rc
    mov x4, x22
    mov x5, x23
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // In parent: update slot (sidx + 1) to L_pg, drop cell sidx with free_ovfl = 0
    mov x0, x19
    ldr w1, [sp, #112]
    bl SYM(pager_write)
    cbz x0, 99f
    mov x27, x0
    ldr w1, [sp, #112]
    ldr w2, [sp, #104]
    add w2, w2, #1
    ldr w3, [sp, #96]               // L_pg
    bl L_bt_set_child
    mov x0, x19
    mov x1, x27
    ldr w2, [sp, #112]
    ldr w3, [sp, #104]
    mov w4, #0                      // free_ovfl = 0 (separator moved into L_pg!)
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    // Free R_pg
    mov x0, x19
    ldr w1, [sp, #100]
    bl SYM(pager_free)
    sub w21, w21, #1
    b 1b

40: // ---- Subcase B: REDISTRIBUTE L_pg and R_pg around mid ----
    cmp x23, #3
    b.lo 90f
    // x10 already holds cap (usable - 8 or usable - 12); x9 holds total_bytes
    ldr x9, [sp, #136]
    mov x28, #0                     // best_mid = 0
    mov x11, #-1                    // best_diff = UINT64_MAX
    mov x12, #0                     // left_bytes
    mov x13, #1                     // m = 1 .. M - 2
    sub x14, x23, #1                // M - 1
41: cmp x13, x14
    b.hs 415f
    sub x15, x13, #1
    add x15, x22, x15, lsl #4
    ldr x5, [x15, #DS_LEN]
    add x12, x12, x5
    add x12, x12, #2
    add x15, x22, x13, lsl #4
    ldr x5, [x15, #DS_LEN]
    add x5, x5, #2
    sub x6, x9, x12
    sub x6, x6, x5                  // right_bytes
    cmp x12, x10
    b.hi 412f
    cmp x6, x10
    b.hi 412f
    subs x7, x12, x6
    b.hs 411f
    neg x7, x7
411:
    cmp x7, x11
    b.hs 412f
    mov x11, x7
    mov x28, x13
412:
    add x13, x13, #1
    b 41b
415:
    cbz x28, 90f
42: // Build new promoted parent separator (L_pg + raw_payload(desc[mid])) in scratch+0
    mov x0, x19
    bl L_bt_ensure_scratch
    mov x26, x0                     // scratch+0
    add x5, x22, x28, lsl #4
    ldp x1, x2, [x5, #DS_PTR]
    add x2, x1, x2                  // end
    str wzr, [sp, #152]             // mid_left_rc = 0
    cmp w24, #0x02
    b.ne 43f
    ldr w6, [x1]
    rev w6, w6
    str w6, [sp, #152]              // mid_left_rc
    add x1, x1, #4
43: stp x1, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    bl L_bt_index_raw_len
    ldp x1, xzr, [sp], #16
    cbz x0, 99f
    add x3, x0, #4
    str x3, [sp, #144]              // prom_len
    ldr w4, [sp, #96]               // L_pg
    rev w4, w4
    str w4, [x26, #0]
    mov x2, x0
    add x0, x26, #4
    bl L_bt_memcpy
    // Rebuild L_pg [0..mid-1] and R_pg [mid+1..M-1]
    mov x0, x19
    ldr w1, [sp, #96]
    mov w2, w24
    ldr w3, [sp, #152]              // mid_left_rc
    mov x4, x22
    mov x5, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    ldr w1, [sp, #100]
    mov w2, w24
    ldr w3, [sp, #124]              // R_rc
    add x5, x28, #1
    add x4, x22, x5, lsl #4
    sub x5, x23, x5
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    // Replace separator cell sidx in parent: drop old (free_ovfl=0), insert promoted (scratch+0, prom_len)
    mov x0, x19
    ldr w1, [sp, #112]
    bl SYM(pager_write)
    cbz x0, 99f
    mov x27, x0
    mov x1, x0
    mov x0, x19
    ldr w2, [sp, #112]
    ldr w3, [sp, #104]
    mov w4, #0                      // free_ovfl = 0
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    mov x0, x19
    mov x1, x27
    ldr w2, [sp, #112]
    ldr w3, [sp, #104]
    mov x4, x26
    ldr x5, [sp, #144]
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f                     // fit! done!
    // Parent overflowed due to larger promoted separator -> split parent upward!
    mov x0, x19
    mov x1, x20
    sub w2, w21, #1
    ldr w3, [sp, #104]
    mov x4, x26
    ldr x5, [sp, #144]
    bl L_bt_index_split_up
    b 95f

70: // Root collapse check: if root is 0x02 with 0 cells, copy right_child into root and free it
    ldr w22, [sp, #116]             // root_pgno
71: mov x0, x19
    mov w1, w22
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    cmp w1, #0x02
    b.ne 90f
    cbnz w2, 90f
    // root is 0x02 with 0 cells: read right_child (head = 0 for index root, handle page 1 safely too)
    cmp w22, #1
    mov w4, #100
    csel w4, w4, wzr, eq
    add x5, x0, x4
    ldr w23, [x5, #8]
    rev w23, w23                    // child_pgno
    mov x0, x19
    mov w1, w23
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0                     // child_page
    mov w25, w1                     // child_kind
    mov w26, #0
    cmp w25, #0x02
    b.ne 72f
    ldr w26, [x24, #8]
    rev w26, w26                    // child_rc
72: mov x0, x19
    bl L_bt_ensure_split_buf
    mov x27, x0                     // byte_cur
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x1, x1, x1, lsl #1
    add x28, x0, x1                 // desc_base
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w23
    mov w3, w25
    mov x4, x27
    mov x5, x28
    bl L_bt_collect_page_cells
    cbz x0, 99f
    sub x5, x1, x28
    lsr x5, x5, #4                  // count
    mov x0, x19
    mov w1, w22                     // root
    mov w2, w25
    mov w3, w26
    mov x4, x28
    bl L_bt_rebuild_page
    tbnz x0, #63, 99f
    mov x0, x19
    mov w1, w23
    bl SYM(pager_free)
    b 71b

90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// Internal helper: L_bt_bytes_eq(x0=a, x1=b, x2=n) -> x0 (1 if equal, 0 else). Clobbers x0-x5.
.p2align 2
L_bt_bytes_eq:
    cbz x2, 3f
1:  cmp x2, #8
    b.lo 2f
    ldr x3, [x0], #8
    ldr x4, [x1], #8
    cmp x3, x4
    b.ne 4f
    sub x2, x2, #8
    cbnz x2, 1b
    b 3f
2:  ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 4f
    subs x2, x2, #1
    b.ne 2b
3:  mov x0, #1
    ret
4:  mov x0, #0
    ret

// int64_t index_put(PAGER *pager, uint32_t root, const STR *key) -> 0 or NOT_MINE.
// Inserts or replaces `key` (a SQLite record ending with rowid) in index B-tree `root`.
FN(index_put)
    // Frame: 96 saved regs + 64 locals (STR cell_pay 16 + vars 48) + 1024 path = 1184 bytes
    sub sp, sp, #1184
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..111]:  STR cell_payload
    //   [sp, #112]:      key_p, key_n -> kept in [sp, #112], [sp, #120]
    //   [sp, #128]:      left_child (u32), is_interior (u32)
    //   [sp, #136]:      key STR *
    //   [sp, #160..1183]: path[64]
    mov x19, x0                     // pager
    mov w20, w1                     // cur_pgno
    mov x21, x2                     // key
    cbz x19, 99f
    cbz x21, 99f
    str x21, [sp, #136]
    ldp x0, x1, [x21]
    stp x0, x1, [sp, #112]
    bl L_bt_record_validate
    tbnz x0, #63, 99f
    add x22, sp, #160               // path base
    mov w23, #0                     // depth

1:  cmp w23, #MAX_DEPTH
    b.hs 99f
    mov w5, #0
2:  cmp w5, w23
    b.hs 3f
    add x6, x22, x5, lsl #4
    ldr w7, [x6, #PE_PGNO]
    cmp w7, w20
    b.eq 99f
    add w5, w5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #1                      // index only
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0                     // page
    mov w25, w1                     // kind (0x02 or 0x0a)
    mov w26, w2                     // ncells
    mov w27, w3                     // ptr_start
    // Binary search [0, ncells) comparing `key` vs cell[mid]
    mov w28, #0                     // lo
    mov w9, w26                     // hi
10: cmp w28, w9
    b.hs 20f
    add w10, w28, w9
    lsr w10, w10, #1                // mid
    add x5, x24, x27
    ldrh w3, [x5, x10, lsl #1]
    rev16 w3, w3
    uxth w3, w3                     // cell_off
    stp x9, x10, [sp, #-16]!
    mov x0, x19
    mov x1, x24
    mov w2, w25
    add x4, sp, #(96 + 16)          // &cell_payload
    bl L_bt_read_cell_payload
    ldp x9, x10, [sp], #16
    tbnz x0, #63, 99f
    stp x9, x10, [sp, #-16]!
    ldp x0, x1, [sp, #(112 + 16)]   // key.p, key.n
    ldp x2, x3, [sp, #(96 + 16)]    // cell_payload.p, cell_payload.n
    bl L_bt_record_cmp
    ldp x9, x10, [sp], #16
    cmp x0, #-2
    b.eq 99f
    cbz x0, 30f                     // EXACT MATCH at (cur_pgno, mid=w10)!
    tbnz x0, #63, 11f               // key < cell -> hi = mid
    add w28, w10, #1                // key > cell -> lo = mid + 1
    b 10b
11: mov w9, w10
    b 10b

20: // Not found on this page; record path[depth++] = (cur_pgno, lo, kind, ncells)
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w28, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    cmp w25, #0x0a
    b.eq 25f
    // Interior (0x02): descend to child(lo)
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w28
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 1b

25: // Leaf insert at pos = w28 on leaf w20
    mov x0, x19
    bl L_bt_ensure_scratch
    mov x26, x0                     // scratch+0
    mov x0, x19
    mov w1, #0
    mov w2, #0                      // is_interior = 0
    ldr x3, [sp, #136]
    mov x4, x26
    bl L_bt_build_index_cell
    cbz x0, 99f
    mov x27, x0                     // slot_len
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x1, x0
    mov x0, x19
    mov w2, w20
    mov w3, w28                     // pos
    mov x4, x26                     // scratch+0
    mov x5, x27                     // slot_len
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f                     // fit!
    // Leaf full -> split upward!
    mov x0, x19
    mov x1, x22
    sub w2, w23, #1
    mov w3, w28
    mov x4, x26
    mov x5, x27
    bl L_bt_index_split_up
    b 95f

30: // Exact SQLite match at (cur_pgno = w20, mid = w10, kind = w25):
    // If payload bytes are already identical, return 0 without dirtying!
    ldp x0, x1, [sp, #112]          // key.p, key.n
    ldp x2, x3, [sp, #96]           // cell_payload.p, cell_payload.n
    cmp x1, x3
    b.ne 31f
    stp x10, xzr, [sp, #-16]!
    mov x3, x2
    mov x2, x1
    mov x1, x3
    bl L_bt_bytes_eq
    ldp x10, xzr, [sp], #16
    cbnz x0, 90f                    // byte-for-byte identical -> no-op!
31: // Replace in place (preserving left_child if interior 0x02)
    mov w28, w10                    // pos = mid
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w28, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    str wzr, [sp, #128]             // left_child = 0
    str wzr, [sp, #132]             // is_interior = 0
    cmp w25, #0x02
    b.ne 32f
    mov w1, #1
    str w1, [sp, #132]
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w28
    bl L_bt_get_child
    cbz w0, 99f
    str w0, [sp, #128]              // left_child
32: mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x24, x0                     // dirty page
    mov x1, x0
    mov x0, x19
    mov w2, w20
    mov w3, w28
    mov w4, #1                      // free_ovfl = 1
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    mov x0, x19
    bl L_bt_ensure_scratch
    mov x26, x0                     // scratch+0
    mov x0, x19
    ldr w1, [sp, #128]
    ldr w2, [sp, #132]
    ldr x3, [sp, #136]
    mov x4, x26
    bl L_bt_build_index_cell
    cbz x0, 99f
    mov x27, x0                     // slot_len
    mov x0, x19
    mov x1, x24
    mov w2, w20
    mov w3, w28
    mov x4, x26
    mov x5, x27
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbz x0, 90f
    // Replacement overflowed page -> split at depth - 1!
    mov x0, x19
    mov x1, x22
    sub w2, w23, #1
    mov w3, w28
    mov x4, x26
    mov x5, x27
    bl L_bt_index_split_up
    b 95f

90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1184
    ret
END(index_put)

// int64_t index_drop(PAGER *pager, uint32_t root, const STR *key) -> 0 (deleted), 1 (not found), NOT_MINE (-1).
// Handles leaf delete, interior delete (via in-order successor swap, including rare interior split + path re-find),
// underflow merge/redistribute, and root collapse.
FN(index_drop)
    // Frame: 96 saved regs + 96 locals + 1024 path = 1216 bytes
    sub sp, sp, #1216
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..111]:  STR cell_payload
    //   [sp, #112..127]: STR key (p, n)
    //   [sp, #128]:      root_pgno (u32), hit_depth (u32)
    //   [sp, #136]:      int_pgno (u32), int_mid (u32)
    //   [sp, #144]:      old_left_child (u32), succ_leaf_pgno (u32)
    //   [sp, #152]:      new_int_cell_len
    //   [sp, #160..175]: STR succ_key_copy (only used on rare interior split)
    //   [sp, #192..1215]: path[64]
    mov x19, x0                     // pager
    mov w20, w1                     // cur_pgno
    mov x21, x2                     // key
    cbz x19, 99f
    cbz x21, 99f
    str w20, [sp, #128]             // root_pgno
    ldp x0, x1, [x21]
    stp x0, x1, [sp, #112]
    bl L_bt_record_validate
    tbnz x0, #63, 99f
    add x22, sp, #192               // path base
    mov w23, #0                     // depth = 0

    // ---- Step 1: Descend searching for key ----
1:  cmp w23, #MAX_DEPTH
    b.hs 99f
    mov w5, #0
2:  cmp w5, w23
    b.hs 3f
    add x6, x22, x5, lsl #4
    ldr w7, [x6, #PE_PGNO]
    cmp w7, w20
    b.eq 99f
    add w5, w5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0                     // page
    mov w25, w1                     // kind
    mov w26, w2                     // ncells
    mov w27, w3                     // ptr_start
    mov w28, #0                     // lo
    mov w9, w26                     // hi
10: cmp w28, w9
    b.hs 15f
    add w10, w28, w9
    lsr w10, w10, #1                // mid
    add x5, x24, x27
    ldrh w3, [x5, x10, lsl #1]
    rev16 w3, w3
    uxth w3, w3
    stp x9, x10, [sp, #-16]!
    mov x0, x19
    mov x1, x24
    mov w2, w25
    add x4, sp, #(96 + 16)
    bl L_bt_read_cell_payload
    ldp x9, x10, [sp], #16
    tbnz x0, #63, 99f
    stp x9, x10, [sp, #-16]!
    ldp x0, x1, [sp, #(112 + 16)]
    ldp x2, x3, [sp, #(96 + 16)]
    bl L_bt_record_cmp
    ldp x9, x10, [sp], #16
    cmp x0, #-2
    b.eq 99f
    cbz x0, 20f                     // FOUND at (cur_pgno, mid = w10)!
    tbnz x0, #63, 11f
    add w28, w10, #1
    b 10b
11: mov w9, w10
    b 10b

15: cmp w25, #0x0a
    b.eq 91f                        // reached leaf, not found -> return 1!
    // Interior: push (cur_pgno, lo) and descend
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w28, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w28
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 1b

20: // FOUND at (cur_pgno = w20, mid = w10, kind = w25)
    cmp w25, #0x02
    b.eq 30f
    // ---- Case A: Leaf delete ----
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w10, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    mov w28, w10                    // pos
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x1, x0
    mov x0, x19
    mov w2, w20
    mov w3, w28
    mov w4, #1                      // free_ovfl = 1
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    mov x0, x19
    mov x1, x22
    sub w2, w23, #1
    ldr w3, [sp, #128]
    bl L_bt_index_rebalance
    b 95f

30: // ---- Case B: Interior delete at (int_pgno = w20, int_mid = w10, hit_depth = w23) ----
    str w23, [sp, #132]             // hit_depth
    str w20, [sp, #136]             // int_pgno
    str w10, [sp, #140]             // int_mid
    // Save old_left_child = child(int_mid)
    stp x10, xzr, [sp, #-16]!
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w10
    bl L_bt_get_child
    ldp x10, xzr, [sp], #16
    cbz w0, 99f
    str w0, [sp, #144]              // old_left_child
    // Push (int_pgno, int_mid + 1) and descend into right child of int_mid
    add w11, w10, #1
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w11, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w11
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0                     // cur child
    // Walk leftmost down to successor leaf
31: cmp w23, #MAX_DEPTH
    b.hs 99f
    mov w5, #0
32: cmp w5, w23
    b.hs 33f
    add x6, x22, x5, lsl #4
    ldr w7, [x6, #PE_PGNO]
    cmp w7, w20
    b.eq 99f
    add w5, w5, #1
    b 32b
33: mov x0, x19
    mov w1, w20
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0
    mov w25, w1
    mov w26, w2
    mov w27, w3
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str wzr, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    cmp w25, #0x0a
    b.eq 35f
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, #0
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 31b

35: // Reached successor leaf (w20): must have >= 1 cell
    cbz w26, 99f
    str w20, [sp, #148]             // succ_leaf_pgno
    // Read cell 0 of succ_leaf and build replacement interior cell in scratch + 2*page_size
    add x5, x24, x27
    ldrh w28, [x5, #0]
    rev16 w28, w28
    uxth w28, w28                   // cell0_off
    ldr x0, [x19, #PG_USABLE]
    add x1, x24, x28                // cell0 ptr
    add x2, x24, x0                 // page + usable
    bl L_bt_index_raw_len
    cbz x0, 99f
    mov x26, x0                     // raw_len
    mov x0, x19
    bl L_bt_ensure_scratch
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x25, x0, x1, lsl #1         // scratch + 2*page_size
    ldr w2, [sp, #144]              // old_left_child
    rev w2, w2
    str w2, [x25, #0]
    add x0, x25, #4
    add x1, x24, x28
    mov x2, x26
    bl L_bt_memcpy
    add x26, x26, #4                // new_int_cell_len = 4 + raw_len
    str x26, [sp, #152]
    // Drop cell 0 from succ_leaf WITHOUT freeing its overflow chain (moving to int_pgno!)
    mov x0, x19
    mov w1, w20
    bl SYM(pager_write)
    cbz x0, 99f
    mov x1, x0
    mov x0, x19
    mov w2, w20
    mov w3, #0
    mov w4, #0                      // free_ovfl = 0!
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    // Replace int_mid on int_pgno: drop old cell (free_ovfl = 1!), then insert replacement cell (x25, x26)
    mov x0, x19
    ldr w1, [sp, #136]
    bl SYM(pager_write)
    cbz x0, 99f
    mov x24, x0                     // dirty int_pgno
    mov x1, x0
    mov x0, x19
    ldr w2, [sp, #136]
    ldr w3, [sp, #140]
    mov w4, #1                      // free_ovfl = 1 (frees deleted key's overflow!)
    bl L_bt_page_drop_cell
    tbnz x0, #63, 99f
    mov x0, x19
    mov x1, x24
    ldr w2, [sp, #136]
    ldr w3, [sp, #140]
    mov x4, x25
    mov x5, x26
    bl L_bt_page_insert_cell
    tbnz x0, #63, 99f
    cbnz x0, 40f                    // rare: successor cell larger than deleted cell & int_pgno full!
    // Fast 99.99% path: path[0..depth-1] is intact; rebalance from succ_leaf upward!
    mov x0, x19
    mov x1, x22
    sub w2, w23, #1
    ldr w3, [sp, #128]
    bl L_bt_index_rebalance
    b 95f

40: // Rare path: int_pgno overflowed on successor replacement!
    // 1. Materialize successor key payload into arena so we can re-locate succ_leaf after int_pgno splits
    //    Use L_bt_read_cell_payload by passing page = x25, kind = 0x02, off = 0!
    //    Wait: L_bt_cell_info checks off < usable and reads within usable; x25 has 1*page_size >= usable!
    mov x0, x19
    mov x1, x25
    mov w2, #0x02
    mov w3, #0
    add x4, sp, #96                 // &cell_payload
    bl L_bt_read_cell_payload
    tbnz x0, #63, 99f
    ldp x27, x28, [sp, #96]         // succ_pay.p, succ_pay.n
    mov x0, x28
    bl SYM(arena_alloc)
    stp x0, x28, [sp, #160]         // succ_key_copy
    mov x1, x27
    mov x2, x28
    bl L_bt_memcpy
    // 2. Copy replacement cell to scratch+0 and split int_pgno upward!
    mov x0, x19
    bl L_bt_ensure_scratch
    mov x24, x0                     // scratch+0
    mov x1, x25
    mov x2, x26
    bl L_bt_memcpy
    mov x0, x19
    mov x1, x22
    ldr w2, [sp, #132]              // hit_depth
    ldr w3, [sp, #140]              // int_mid
    mov x4, x24
    mov x5, x26
    bl L_bt_index_split_up
    tbnz x0, #63, 99f
    // 3. Re-walk from root searching for succ_key_copy to recover exact fresh path to succ_leaf!
    ldr w20, [sp, #128]             // root
    mov w23, #0                     // new_depth = 0
41: cmp w23, #MAX_DEPTH
    b.hs 99f
    mov x0, x19
    mov w1, w20
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    mov x24, x0
    mov w25, w1
    mov w26, w2
    mov w27, w3
    mov w28, #0
    mov w9, w26
42: cmp w28, w9
    b.hs 45f
    add w10, w28, w9
    lsr w10, w10, #1
    add x5, x24, x27
    ldrh w3, [x5, x10, lsl #1]
    rev16 w3, w3
    uxth w3, w3
    stp x9, x10, [sp, #-16]!
    mov x0, x19
    mov x1, x24
    mov w2, w25
    add x4, sp, #(96 + 16)
    bl L_bt_read_cell_payload
    ldp x9, x10, [sp], #16
    tbnz x0, #63, 99f
    stp x9, x10, [sp, #-16]!
    ldp x0, x1, [sp, #(160 + 16)]   // succ_key_copy
    ldp x2, x3, [sp, #(96 + 16)]
    bl L_bt_record_cmp
    ldp x9, x10, [sp], #16
    cmp x0, #-2
    b.eq 99f
    cbz x0, 46f                     // Found succ_key_copy!
    tbnz x0, #63, 43f
    add w28, w10, #1
    b 42b
43: mov w9, w10
    b 42b
45: cmp w25, #0x0a
    b.eq 99f                        // must find succ_key_copy on interior!
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w28, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w28
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 41b
46: // Found succ_key_copy on page w20 at w10; if it's on a leaf, succ_leaf is no longer below it (already rebalanced? No, split only promotes upward, never pushes down to leaf — still guard!)
    cmp w25, #0x0a
    b.eq 90f
    add w11, w10, #1
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str w11, [x6, #PE_IDX]
    str w25, [x6, #PE_KIND]
    str w26, [x6, #PE_NCELLS]
    add w23, w23, #1
    ldr x0, [x19, #PG_USABLE]
    mov x1, x24
    mov w2, w20
    mov w3, w11
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    // Walk leftmost to succ_leaf
47: cmp w23, #MAX_DEPTH
    b.hs 99f
    mov x0, x19
    mov w1, w20
    mov w2, #1
    bl L_bt_check_page
    cbz x0, 99f
    add x6, x22, x23, lsl #4
    str w20, [x6, #PE_PGNO]
    str wzr, [x6, #PE_IDX]
    str w1, [x6, #PE_KIND]
    str w2, [x6, #PE_NCELLS]
    add w23, w23, #1
    cmp w1, #0x0a
    b.eq 48f
    mov x1, x0
    ldr x0, [x19, #PG_USABLE]
    mov w2, w20
    mov w3, #0
    bl L_bt_get_child
    cbz w0, 99f
    mov w20, w0
    b 47b
48: // Rebalance from fresh succ_leaf path!
    mov x0, x19
    mov x1, x22
    sub w2, w23, #1
    ldr w3, [sp, #128]
    bl L_bt_index_rebalance
    b 95f

90: mov x0, #0
    b 95f
91: mov x0, #1
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #1216
    ret
END(index_drop)

NOTE_STACK
