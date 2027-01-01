// db.S (arm64): br's SQLite file, read in place (lane 4).
// Maps beads.db, beads.db-wal, beads.db-shm; verifies header, committed WAL frames, and all 73 schema rows of br 0.7.6.
// Bounds-checked throughout: any damaged, unknown, or recovery-needed file returns NOT_MINE (-1) and never faults.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"

#define S_IFMT  0xf000
#define S_IFREG 0x8000
#define WAL_HDR_SZ 32
#define SHM_MIN_SZ 32768
#define SCHEMA_VER 19
#define OWN_TOTAL  73
#define OWN_HASHES 165
#define OLD_HASHES 164
#define CANON_HASHES 64
#define OLD_MOST   256   // rows of an older schema
#define MAX_DEPTH  64

// B-tree walk/seek stack frame: 32 bytes
#define BF_PAGE  0   // const uint8_t *
#define BF_PGNO  8   // u32
#define BF_KIND  12  // u32
#define BF_CELLS 16  // u32
#define BF_PSTART 20 // u32
#define BF_IDX   24  // u32
#define BF_SIZE  32

// Schema walk context (passed to L_schema_cb)
#define SC_DB          0   // DB *
#define SC_BITMAP      8   // uint8_t * (rootpage uniqueness bitmap)
#define SC_NAMES       16  // STR * (seen names)
#define SC_COUNT       24  // uint64_t (total recorded non-trigger rows)
#define SC_BUF         32  // uint8_t * (4096-byte scratch buffer for sha256 input)
#define SC_OLD         40  // u64: 1=older schema, 2=v19 --no-db, 3=v19 normal
#define SC_ROWS        48  // DB_VAL[5] * (up to OLD_MOST rows)
#define SC_OWN         56  // uint64_t (count of L_own_rows matched)
#define SC_ADDED       64  // uint64_t (count of added user indexes)
#define SC_ADDED_ROOTS 72  // uint32_t * (up to OLD_MOST rootpages of added indexes)
#define SC_ADDED_FLAGS 80  // uint64_t (bit 0 = flush-unsafe tbl, bit 1 = add-unsafe tbl)
#define SC_FOREIGN     96  // uint64_t (rows that touch none of br's own tables). Not there where SC_OLD is 1
#define SC_SIZE        112
#define SC_ROW         (5 * DV_SIZE)

// Last table_seek successor-page corruption witness: [0]=db, [8]=root, [16]=rowid, [24]=succ_pg
BSS_SYM(db_seek_miss, 32, 3)

TEXT

// ============================================================================
// db_page(const DB *db, uint64_t pgno) -> const uint8_t * (or 0)
// O(1) page lookup. Fast path (no WAL frames): db->main.p + (pgno - 1) * page_size.
// ============================================================================
FN(db_page)
    cbz x1, 9f
    ldr x2, [x0, #DB_PAGE_COUNT]
    cmp x1, x2
    b.hi 9f
    ldr x3, [x0, #DB_WAL_TABLE]
    cbz x3, 1f
    ldr x4, [x3, x1, lsl #3]
    cbnz x4, 2f
    ldr x5, [x0, #DB_MAIN_PAGES]
    cmp x1, x5
    b.hi 9f
1:  sub x1, x1, #1
    ldr x2, [x0, #DB_PAGE_SIZE]
    ldr x0, [x0, #DB_MAIN]
    madd x0, x1, x2, x0
    ret
2:  mov x0, x4
    ret
9:  mov x0, #0
    ret
END(db_page)

// ============================================================================
// Internal leaf helper: L_varint(x0=ptr, x1=end) -> (x0=val, x1=next_ptr or 0)
// Clobbers: x0-x7
// ============================================================================
L_varint:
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

// ============================================================================
L_wal_checksum:
    cbz x1, 3f
    cbnz w2, 2f
1:  ldp w5, w6, [x0], #8
    add w3, w3, w5
    add w3, w3, w4
    add w4, w4, w6
    add w4, w4, w3
    subs x1, x1, #8
    b.ne 1b
    b 3f
2:  ldp w5, w6, [x0], #8
    rev w5, w5
    rev w6, w6
    add w3, w3, w5
    add w3, w3, w4
    add w4, w4, w6
    add w4, w4, w3
    subs x1, x1, #8
    b.ne 2b
3:  mov w0, w3
    mov w1, w4
    ret

// ============================================================================
// Internal leaf helper: L_mem_eq(x0=a, x1=b, x2=n) -> x0 (1 if equal, 0 else)
// Clobbers: x0-x5
// ============================================================================
L_mem_eq:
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

// ============================================================================
// Internal leaf helper: L_memcpy(x0=dst, x1=src, x2=n)
// Clobbers: x0-x5
// ============================================================================
L_memcpy:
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

// ============================================================================
// Internal leaf helper: L_cmp_val_text(x0=const DB_VAL *v, x1=key, x2=key_len)
// SQLite BINARY order: NULL/INT/FLOAT < TEXT < BLOB; TEXT by unsigned bytes then length.
// Returns x0 < 0, 0, or > 0. Clobbers: x0-x7
// ============================================================================
L_cmp_val_text:
    ldr x3, [x0, #DV_TYPE]
    cmp x3, #DB_VAL_TEXT
    b.eq 1f
    b.lo 7f                         // NULL (0), INT (1), FLOAT (2) < TEXT
    mov x0, #1                      // BLOB (4) > TEXT
    ret
7:  mov x0, #-1
    ret
1:  ldr x4, [x0, #DV_PTR]
    ldr x5, [x0, #DV_LEN]
    // min_len = min(x5, x2)
    cmp x5, x2
    csel x6, x5, x2, lo
    cbz x6, 4f
2:  ldrb w3, [x4], #1
    ldrb w7, [x1], #1
    cmp w3, w7
    b.ne 3f
    subs x6, x6, #1
    b.ne 2b
    b 4f
3:  sub x0, x3, x7
    ret
4:  cmp x5, x2
    b.lo 7b
    b.hi 5f
    mov x0, #0
    ret
5:  mov x0, #1
    ret

// ============================================================================
// Internal leaf helper: L_check_header(x0=hdr, x1=len) -> (x0=page_size or NOT_MINE, x1=usable)
// Validates 100-byte SQLite header as store.rt `page_size` + UTF-8 encoding (1).
// Clobbers: x0-x7
// ============================================================================
L_check_header:
    cmp x1, #100
    b.lo 9f
    ADDR x2, L_sqlite_magic
    ldp x3, x4, [x0]
    ldp x5, x6, [x2]
    cmp x3, x5
    ccmp x4, x6, #0, eq
    b.ne 9f
    // page_size = be16(hdr, 16); 1 means 65536
    ldrh w2, [x0, #16]
    rev16 w2, w2
    uxth w2, w2
    cmp w2, #1
    b.ne 1f
    mov w2, #65536
    b 2f
1:  cmp w2, #512
    b.lo 9f
    sub w3, w2, #1
    tst w2, w3
    b.ne 9f
2:  // read version <= 2 (offset 19)
    ldrb w3, [x0, #19]
    cmp w3, #2
    b.hi 9f
    // usable = page_size - reserved (offset 20); must be >= 480
    ldrb w3, [x0, #20]
    sub w4, w2, w3
    cmp w4, #480
    b.lo 9f
    // fractions: 64, 32, 32 at offsets 21, 22, 23
    ldrb w3, [x0, #21]
    cmp w3, #64
    b.ne 9f
    ldrb w3, [x0, #22]
    cmp w3, #32
    b.ne 9f
    ldrb w3, [x0, #23]
    cmp w3, #32
    b.ne 9f
    // schema format at 44: must be 4 or 0
    ldr w3, [x0, #44]
    rev w3, w3
    cbz w3, 3f
    cmp w3, #4
    b.ne 9f
3:  // largest_root_btree_page at 52: must be 0
    ldr w3, [x0, #52]
    cbnz w3, 9f
    // text encoding at 56: must be 0 or 1 (UTF-8; store.rt:1633)
    ldr w3, [x0, #56]
    rev w3, w3
    cmp w3, #1
    b.hi 9f
    // engine version at 72: must be <= 1
    ldr w3, [x0, #72]
    rev w3, w3
    cmp w3, #1
    b.hi 9f
    mov w0, w2
    mov w1, w4
    ret
9:  mov x0, #NOT_MINE
    ret

// ============================================================================
// int64_t root_check(DB *db, uint32_t root, uint32_t is_index): 0 if the first page of the table or index is sound, else NOT_MINE
FN(root_check)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl L_check_page_hdr
    cmp x0, #0
    csetm x0, eq
    ldp x29, x30, [sp], #16
    ret
END(root_check)

// L_bit(bitmap, page): 1 if the page's bit is set, else 0
.p2align 2
L_bit:
    lsr x9, x1, #3
    and w10, w1, #7
    ldrb w9, [x0, x9]
    lsr w9, w9, w10
    and x0, x9, #1
    ret

// L_bit_set(bitmap, page)
.p2align 2
L_bit_set:
    lsr x9, x1, #3
    and w10, w1, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x0, x9]
    orr w12, w12, w11
    strb w12, [x0, x9]
    ret

// L_str_eq_lit(x0 = p, x1 = n, x2 = lit, x3 = lit_len) -> 1 if equal, else 0 (leaf)
.p2align 2
L_str_eq_lit:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

RODATA
L_tc_s_config:      .ascii "config"
L_tc_s_occ:         .ascii "capacity_occupancy"
L_tc_s_dep_auto:    .ascii "sqlite_autoindex_dependencies_1"
L_tc_s_dep_iss:     .ascii "idx_dependencies_issue"
L_tc_s_dep_on:      .ascii "idx_dependencies_depends_on"
L_tc_s_iss_stat:    .ascii "idx_issues_status"
L_tc_s_lbl_auto:    .ascii "sqlite_autoindex_labels_1"
L_tc_s_cmt_cr:      .ascii "idx_comments_created_at"
TEXT

RODATA
L_unsure:                           // `br` counts the entries of some of these by their pages' heads, and looks for a key in others before it loads them
    .byte 16
    .ascii "idx_metadata_key"
    .byte 27
    .ascii "idx_close_metadata_bypassed"
    .byte 21
    .ascii "idx_dependencies_type"
    .byte 17
    .ascii "idx_issues_status"
    .byte 16
    .ascii "idx_events_issue"
    .byte 31
    .ascii "sqlite_autoindex_dirty_issues_1"
    .byte 38
    .ascii "sqlite_autoindex_capacity_exemptions_1"
    .byte 25
    .ascii "sqlite_autoindex_labels_1"
    .byte 25
    .ascii "sqlite_autoindex_issues_1"
    .byte 31
    .ascii "sqlite_autoindex_dependencies_1"
    .byte 0
TEXT

// L_tree_unsure(x0 = name_p, x1 = name_n) -> 1 if what `br` does beside a broken head of this index isn't what it does beside a page of no kind
//   x19 the name  x20 its length  x21 the next one
.p2align 2
L_tree_unsure:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, L_unsure
1:  ldrb w3, [x21], #1
    cbz w3, 9f
    mov x2, x21
    add x21, x21, x3
    mov x0, x19
    mov x1, x20
    bl L_str_eq_lit
    cbz x0, 1b
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// L_tree_skip(x0 = mode, x1 = name_p, x2 = name_n, x3 = tbl_p, x4 = tbl_n) -> 1 if this root header may be skipped
.p2align 2
L_tree_skip:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // mode
    mov x20, x1                     // name_p
    mov x21, x2                     // name_n
    mov x22, x3                     // tbl_p
    mov x23, x4                     // tbl_n

    cmp x19, #2                     // Use::Import (!has_links)
    b.eq 20f
    cmp x19, #3                     // Use::Import (has_links)
    b.eq 20f
    cmp x19, #4                     // Use::Add (comments add)
    b.eq 40f
    cmp x19, #5                     // Non-comment mutation
    b.eq 50f
    b 9f

20: // Use::Import: skip tbl in {"config", "capacity_occupancy"}
    mov x0, x22
    mov x1, x23
    ADDR x2, L_tc_s_config
    mov x3, #6
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x22
    mov x1, x23
    ADDR x2, L_tc_s_occ
    mov x3, #18
    bl L_str_eq_lit
    cbnz x0, 8f
    cmp x19, #3
    b.eq 9f
    // !has_links: also skip sqlite_autoindex_dependencies_1 & idx_dependencies_issue
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_dep_auto
    mov x3, #31
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_dep_iss
    mov x3, #22
    bl L_str_eq_lit
    cbnz x0, 8f
    b 9f

40: // Use::Add (comments add): skip config*, sqlite_autoindex_issues_1, idx_issues_status, dep indexes, sqlite_autoindex_labels_1
    mov x0, x22
    mov x1, x23
    ADDR x2, L_tc_s_config
    mov x3, #6
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_nm_idx_issues_id
    mov x3, #25
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_iss_stat
    mov x3, #17
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_dep_auto
    mov x3, #31
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_dep_iss
    mov x3, #22
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_nm_idx_deps_tg
    mov x3, #27
    bl L_str_eq_lit
    cbnz x0, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_lbl_auto
    mov x3, #25
    bl L_str_eq_lit
    cbnz x0, 8f
    b 9f

50: // Non-comment mutations: skip idx_comments_created_at
    mov x0, x20
    mov x1, x21
    ADDR x2, L_tc_s_cmt_cr
    mov x3, #23
    bl L_str_eq_lit
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t schema_text_odd(const uint8_t *text, uint64_t len): 1 where the word "without" or "virtual" stands in it, in any case. Neither
// damage.S nor heal.S knows which first pages and indexes such a table has: without a wrong word about them it's a gap
//   x9 the words  x10 place  x11 in the word
FN(schema_text_odd)
    ADDR x9, L_odd_words
1:  mov x10, #0
2:  add x11, x10, #7
    cmp x11, x1
    b.hi 5f
    mov x11, #0
3:  add x12, x0, x10
    ldrb w12, [x12, x11]
    orr w12, w12, #0x20
    ldrb w13, [x9, x11]
    cmp w12, w13
    b.ne 4f
    add x11, x11, #1
    cmp x11, #7
    b.lo 3b
    mov x0, #1
    ret
4:  add x10, x10, #1
    b 2b
5:  add x9, x9, #7
    ldrb w12, [x9]
    cbnz w12, 1b
    mov x0, #0
    ret
END(schema_text_odd)

BSS_SYM(g_hurt, HU_SIZE, 4)

// L_tree_cb(const DB_ROW *row, uint64_t more[3]): a row of the schema. more: the DB, the bitmap that gets the row's root page, and mode
// (0=freelist only, 1=strict all 73, 2=Use::Import no links, 3=Use::Import with links, 4=Use::Add, 5=non-comment write, TREES_NOTE: g_hurt has
// the ones that aren't sound, and that is no refusal). 0 or NOT_MINE.
.p2align 2
L_tree_cb:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = number of columns, [sp, #40..159] = DB_VAL[5]
    mov x19, x1
    add x1, sp, #40
    mov x2, #5
    add x3, sp, #32
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(40 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x20, [sp, #(40 + 3 * DV_SIZE + DV_INT)]
    cbz x20, 8f                     // a view, or a virtual table: db_open has looked at it
    ldr x9, [x19]
    ldr x9, [x9, #DB_PAGE_COUNT]
    cmp x20, x9
    b.hi 9f
    ldr x0, [x19, #8]
    mov x1, x20
    bl L_bit_set
    ldr x9, [x19, #16]
    cbz x9, 8f
    ldr x10, [sp, #(40 + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    cmp x9, #1
    b.eq 7f
    ldr x10, [sp, #(40 + 1 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    ldr x10, [sp, #(40 + 2 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    mov x0, x9
    ldp x1, x2, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    ldp x3, x4, [sp, #(40 + 2 * DV_SIZE + DV_PTR)]
    bl L_tree_skip
    cbnz x0, 8f
7:  ldr x9, [sp, #(40 + DV_PTR)]
    ldrb w9, [x9]
    cmp w9, #'i'                    // "index", or else "table"
    cset w2, eq
    str x2, [sp, #160]
    ldr x0, [x19]
    mov x1, x20
    bl L_check_page_hdr
    cbnz x0, 8f
    ldr x9, [x19, #16]
    cmp x9, #TREES_NOTE
    b.ne 9f
    ldr x0, [x19]
    mov x1, x20
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w9, [x0]                   // only a byte that no page begins with. A page of zeros is an empty tree to `br`'s engine once it writes there,
    ADDR x10, SYM(g_hurt)           // and one of another kind of tree is something else again
    cbz w9, 78f
    ldr x11, [sp, #160]
    cbz x11, 73f
    cmp w9, #2
    ccmp w9, #10, #4, ne
    b.eq 76f                        // the right kind, and something else is wrong with it
    cmp w9, #5
    ccmp w9, #13, #4, ne
    b.eq 77f
    b 74f
73: cmp w9, #5
    ccmp w9, #13, #4, ne
    b.eq 74f
    cmp w9, #2
    ccmp w9, #10, #4, ne
    b.ne 74f
    b 77f
76: ldp x0, x1, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    bl L_tree_unsure
    cbz x0, 74f
78: ADDR x10, SYM(g_hurt)
    str xzr, [x10, #HU_READ]
    ldr x9, [x10, #HU_KIND]
    ldr x11, [x10, #HU_COUNT]
    orr x9, x9, x11
    cbnz x9, 77f
    mov x9, #2
    str x9, [x10, #HU_KIND]
    ldr x11, [sp, #160]
    stp x20, x11, [x10, #HU_PAGE]
    ldp x11, x12, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    stp x11, x12, [x10, #HU_NAME]
    b 8f
77: ADDR x10, SYM(g_hurt)
    mov x9, #1
    str x9, [x10, #HU_KIND]
    b 9f
74: ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_READ]
    ldr x10, [x9, #HU_COUNT]
    add x11, x10, #1
    str x11, [x9, #HU_COUNT]
    cbz x10, 740f
    cmp x10, #3
    b.hi 8f
    sub x10, x10, #1
    mov x12, #HU_MORE_SIZE
    madd x9, x10, x12, x9
    add x9, x9, #HU_MORE
    ldr x11, [sp, #160]
    stp x20, x11, [x9]
    ldp x10, x11, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    stp x10, x11, [x9, #16]
    str xzr, [x9, #32]
    add x9, x9, #32
    b 741f
740:
    ldr x11, [sp, #160]
    stp x20, x11, [x9, #HU_PAGE]
    ldp x10, x11, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    stp x10, x11, [x9, #HU_NAME]
    add x9, x9, #HU_PARTIAL
741:
    ldr x10, [sp, #(40 + 4 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldp x10, x11, [sp, #(40 + 4 * DV_SIZE + DV_PTR)]
    NUMBER w12, 0x52454857          // "WHER", as br's own schema has it
71: cmp x11, #5
    b.lo 8f
    ldr w13, [x10]
    cmp w13, w12
    b.eq 72f
    add x10, x10, #1
    sub x11, x11, #1
    b 71b
72: mov x10, #1
    str x10, [x9]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// int64_t trees_check(DB *db, uint64_t is_strict): before a write. The list of free pages is one that `br` takes pages from (S40.1: no trunk
// with more leaves than fit, no first page of a table or index on it), and with is_strict the first page of each of the 73 tables and
// indexes is sound. 0 or NOT_MINE.
FN(trees_check)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] = more[3] of L_tree_cb
    mov x19, x0
    str x1, [sp, #96]
    ADDR x9, SYM(g_hurt)
    stp xzr, xzr, [x9, #HU_COUNT]
    stp xzr, xzr, [x9, #HU_INDEX]
    stp xzr, xzr, [x9, #(HU_NAME + 8)]
    stp x19, xzr, [x9, #HU_DB]
    stp xzr, xzr, [x9, #HU_PARTIAL]
    str xzr, [x9, #(HU_LEFT + 8)]
    str xzr, [x9, #HU_KIND]
    ldr x20, [x19, #DB_PAGE_COUNT]
    lsr x21, x20, #3
    add x21, x21, #1                // bytes of a bitmap
    lsl x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0                     // the first pages of the trees, and behind them the trunks that came
    stp x19, x22, [sp, #80]
    mov x0, x19
    mov w1, #1
    ADDR x2, L_tree_cb
    add x3, sp, #80
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x19
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 9f
    ldr w23, [x0, #32]              // first trunk
    rev w23, w23
    ldr w9, [x0, #36]               // free pages
    cbz w9, 8f                      // none, says the head: `br` doesn't look at the first
1:  cbz x23, 8f
    cmp x23, x20
    b.hi 8f
    add x0, x22, x21
    mov x1, x23
    bl L_bit
    cbnz x0, 8f                     // a ring ends here
    add x0, x22, x21
    mov x1, x23
    bl L_bit_set
    mov x0, x22
    mov x1, x23
    bl L_bit
    cbnz x0, 9f
    mov x0, x19
    mov x1, x23
    bl SYM(db_page)
    cbz x0, 9f
    ldr w23, [x0]                   // next trunk
    rev w23, w23
    ldr w24, [x0, #4]               // leaves
    rev w24, w24
    ldr x9, [x19, #DB_USABLE]
    lsr x9, x9, #2
    sub x9, x9, #2
    cmp x24, x9
    b.hi 9f
    add x25, x0, #8
2:  cbz x24, 1b
    ldr w1, [x25], #4
    rev w1, w1
    sub x24, x24, #1
    cmp x1, #2
    b.lo 2b
    cmp x1, x20
    b.hi 2b
    mov x0, x22
    bl L_bit
    cbz x0, 2b
    b 9f
8:  ADDR x9, SYM(g_hurt)
    ldr x10, [x9, #HU_KIND]
    mov x0, #0
    cbz x10, 10f
    ldr x11, [x9, #HU_COUNT]        // one of zeros, and another one that is hurt in another way
    cbz x11, 9f
    mov x10, #1
    str x10, [x9, #HU_KIND]
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(trees_check)

// Internal helper: L_check_page_hdr(x0=db, x1=pgno, w2=want_index [0=tbl,1=idx,2=any])
// Returns: x0=page_ptr (or 0 on error), w1=kind, w2=cells, w3=ptr_start
// Validates page number, page type, cell pointer array, content offset, and every cell pointer.
// ============================================================================
L_check_page_hdr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // pgno
    mov w21, w2                     // want_index
    bl SYM(db_page)
    cbz x0, 9f
    mov x22, x0                     // page_ptr
    // head = (pgno == 1) ? 100 : 0
    cmp x20, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // w4 = head
    ldrb w1, [x22, x4]              // w1 = kind
    // Check kind against want_index
    cmp w21, #0
    b.eq 1f
    cmp w21, #1
    b.eq 2f
    // want_index == 2 (any valid B-tree page)
    cmp w1, #0x0d
    b.eq 3f
    cmp w1, #0x05
    b.eq 3f
    cmp w1, #0x0a
    b.eq 3f
    cmp w1, #0x02
    b.eq 3f
    b 9f
1:  // table only: 0x0d or 0x05
    cmp w1, #0x0d
    b.eq 3f
    cmp w1, #0x05
    b.eq 3f
    b 9f
2:  // index only: 0x0a or 0x02
    cmp w1, #0x0a
    b.eq 3f
    cmp w1, #0x02
    b.ne 9f
3:  // hdr_sz = (kind == 0x05 || kind == 0x02) ? 12 : 8
    mov w5, #8
    cmp w1, #0x05
    b.eq 4f
    cmp w1, #0x02
    b.ne 5f
4:  mov w5, #12
5:  add w3, w4, w5                  // w3 = ptr_start
    add x6, x22, x4                 // page + head
    ldrh w2, [x6, #3]
    rev16 w2, w2
    uxth w2, w2                     // w2 = cells
    ldr x7, [x19, #DB_USABLE]       // x7 = usable
    add x8, x3, x2, lsl #1          // x8 = ptr_end = ptr_start + cells*2
    cmp x8, x7
    b.hi 9f
    cbz w2, 8f
    // content offset at head + 5; 0 means 65536
    ldrh w9, [x6, #5]
    rev16 w9, w9
    uxth w9, w9
    cbnz w9, 6f
    mov w9, #65536
6:  cmp x9, x8
    b.lo 9f
    cmp x9, x7
    b.hi 9f
    // Verify all cell pointers in [ptr_end, usable)
    add x10, x22, x3                // &page[ptr_start]
    mov w11, w2
7:  ldrh w12, [x10], #2
    rev16 w12, w12
    uxth w12, w12
    cmp x12, x8
    b.lo 9f
    cmp x12, x7
    b.hs 9f
    subs w11, w11, #1
    b.ne 7b
8:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
9:  ADDR x9, SYM(g_hurt)            // hurt_touched asks for it
    ldr x10, [x9, #HU_READ]
    cbnz x10, 91f
    str x20, [x9, #HU_READ]
91: mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Internal helper: L_cell_payload(x0=db, x1=page, x2=at, x3=total, w4=is_index, x5=STR *out)
// Extracts inline payload directly into *out (zero alloc), or joins overflow pages in arena.
// Returns 0 on success, NOT_MINE on any bounds/cycle error.
// ============================================================================
L_cell_payload:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // db
    mov x20, x1                     // page
    mov x21, x2                     // at
    mov x22, x3                     // total
    mov x23, x5                     // STR *out
    ldr x24, [x19, #DB_USABLE]      // U = usable (>= 480)
    // X = is_index ? ((U - 12) * 64 / 255 - 23) : (U - 35)
    cbnz w4, 1f
    sub x9, x24, #35
    b 2f
1:  sub x9, x24, #12
    lsl x9, x9, #6                  // (U - 12) * 64
    mov x10, #255
    udiv x9, x9, x10
    sub x9, x9, #23
2:  cmp x22, x9
    b.hi 3f
    // Inline payload: verify total <= U and at <= U - total
    cmp x22, x24
    b.hi 9f
    sub x10, x24, x22
    cmp x21, x10
    b.hi 9f
    add x0, x20, x21
    stp x0, x22, [x23]
    mov x0, #0
    b 8f
3:  // Overflow payload: M = (U - 12) * 32 / 255 - 23
    sub x10, x24, #12
    lsl x10, x10, #5
    mov x11, #255
    udiv x10, x10, x11
    sub x10, x10, #23               // x10 = M
    sub x25, x24, #4                // x25 = room = U - 4
    // K = M + ((total - M) % room)
    sub x11, x22, x10
    udiv x12, x11, x25
    msub x12, x12, x25, x11         // remainder
    add x12, x10, x12               // K
    cmp x12, x9
    csel x26, x12, x10, ls          // x26 = local = (K <= X) ? K : M
    // Check at + local + 4 <= U
    add x11, x21, x26
    add x11, x11, #4
    cmp x11, x24
    b.hi 9f
    // Guard total against page_count * room + local (prevents absurd allocation on corrupt varint)
    ldr x12, [x19, #DB_PAGE_COUNT]
    // overflow-safe: check (total - local) <= page_count * room
    sub x13, x22, x26               // rem = total - local
    // max_pages_needed = (rem + room - 1) / room <= page_count
    // Equivalent without overflow: udiv(rem - 1, room) + 1 <= page_count (since rem > 0)
    sub x14, x13, #1
    udiv x14, x14, x25
    add x14, x14, #1
    cmp x14, x12
    b.hi 9f
    // Read first overflow pgno before arena_alloc
    add x11, x20, x21
    add x11, x11, x26
    ldr w15, [x11]
    rev w15, w15                    // first overflow pgno
    // Save first overflow pgno on stack? Use x20 (we still need page + at to copy local first)
    // Allocate total bytes in arena
    stp x15, xzr, [sp, #-16]!
    mov x0, x22
    bl SYM(arena_alloc)
    ldp x15, xzr, [sp], #16
    // Store out = {buf, total}
    stp x0, x22, [x23]
    // Copy local bytes from page + at into buf
    mov x24, x0                     // x24 = write cursor
    add x1, x20, x21
    mov x2, x26
    // Keep x15 (next pgno) safe across L_memcpy (L_memcpy clobbers x0-x5)
    mov x20, x15                    // x20 = next overflow pgno
    bl L_memcpy
    add x24, x24, x26               // advance write cursor by local
    sub x22, x22, x26               // x22 = remaining bytes
    mov x21, #0                     // x21 = hops
    ldr x26, [x19, #DB_PAGE_COUNT]  // x26 = page_count
4:  cbz x22, 6f
    add x21, x21, #1
    cbz x20, 9f
    cmp x21, x26
    b.hi 9f
    mov x0, x19
    mov x1, x20
    bl SYM(db_page)
    cbz x0, 9f
    ldr w20, [x0]
    rev w20, w20                    // next pgno
    // chunk = min(room, remaining)
    cmp x22, x25
    csel x2, x22, x25, lo
    mov x13, x2                     // save chunk
    add x1, x0, #4                  // src = over + 4
    mov x0, x24                     // dst
    // L_memcpy uses x0-x5, so x13 is safe!
    bl L_memcpy
    add x24, x24, x13
    sub x22, x22, x13
    b 4b
6:  // After filling total bytes, trailing overflow pointer MUST be 0
    cbnz x20, 9f
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// Internal leaf helper: L_parse_val(x0=st, x1=dptr, x2=dend, x3=DB_VAL *out_or_null)
// Validates serial type & bounds; writes *out if x3 != 0.
// Returns x0 = next_dptr (or 0 on error). Clobbers: x0-x7
// ============================================================================
L_parse_val:
    cmp x0, #12
    b.hs 12f
    // Serial types 0..11
    cbz x0, 100f                    // 0: NULL
    cmp x0, #8
    b.eq 108f                       // 8: int 0
    cmp x0, #9
    b.eq 109f                       // 9: int 1
    cmp x0, #10
    b.hs 99f                        // 10, 11: reserved -> error
    cmp x0, #7
    b.eq 107f                       // 7: float64 (8 bytes)
    // Signed ints: st = 1,2,3,4,5,6 -> widths 1,2,3,4,6,8
    cmp x0, #5
    b.lo 1f
    b.eq 5f
    // st == 6: 8 bytes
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
5:  // st == 5: 6 bytes BE signed
    sub x4, x2, x1
    cmp x4, #6
    b.lo 99f
    cbz x3, 50f
    ldr w5, [x1]
    rev w5, w5                      // upper 32 bits (zero-extended in x5)
    ldrh w6, [x1, #4]
    rev16 w6, w6
    uxth w6, w6
    lsl x5, x5, #16
    orr x5, x5, x6
    lsl x5, x5, #16
    asr x5, x5, #16                 // sign-extend 48 -> 64
    mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
50: add x0, x1, #6
    ret
1:  // st in 1..4
    sub x4, x2, x1
    cmp x4, x0
    b.lo 99f
    cbz x3, 19f
    cmp x0, #1
    b.eq 11f
    cmp x0, #2
    b.eq 120f
    cmp x0, #3
    b.eq 130f
    // st == 4: 4 bytes BE signed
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
    asr x5, x5, #40                 // sign-extend 24 -> 64
18: mov x6, #DB_VAL_INT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
19: add x0, x1, x0
    ret

100: // NULL
    cbz x3, 1001f
    stp xzr, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1001:
    mov x0, x1
    ret
108: // INT 0
    cbz x3, 1081f
    mov x6, #DB_VAL_INT
    stp x6, xzr, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1081:
    mov x0, x1
    ret
109: // INT 1
    cbz x3, 1091f
    mov x6, #DB_VAL_INT
    mov x5, #1
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1091:
    mov x0, x1
    ret
107: // FLOAT64 (8 bytes BE)
    sub x4, x2, x1
    cmp x4, #8
    b.lo 99f
    cbz x3, 1071f
    ldr x5, [x1]
    rev x5, x5
    mov x6, #DB_VAL_FLOAT
    stp x6, x5, [x3, #DV_TYPE]
    str xzr, [x3, #DV_LEN]
1071:
    add x0, x1, #8
    ret
12: // st >= 12: width = (st - 12) >> 1; odd -> TEXT, even -> BLOB
    sub x4, x0, #12
    lsr x4, x4, #1                  // width
    sub x5, x2, x1                  // avail = dend - dptr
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

// ============================================================================
// record_column(const DB_ROW *row, uint64_t col, DB_VAL *out) -> 0 (ok), 1 (past end), NOT_MINE (-1)
// Validates the entire record header and payload length (no trailing bytes).
// ============================================================================
FN(record_column)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #DR_PTR]     // x19 = payload.p, x20 = payload.n
    mov x21, x1                     // target col
    mov x22, x2                     // DB_VAL *out
    cbz x19, 9f
    cbz x20, 9f
    add x20, x19, x20               // x20 = payload_end
    mov x0, x19
    mov x1, x20
    bl L_varint
    cbz x1, 9f                      // x0 = hdr_size, x1 = hdr_pos
    sub x2, x20, x19                // payload_len
    cmp x0, x2
    b.hi 9f
    add x23, x19, x0                // x23 = hdr_end
    cmp x1, x23
    b.hi 9f
    mov x19, x1                     // x19 = hdr_pos
    mov x24, x23                    // x24 = dptr (starts at hdr_end)
    mov x9, #0                      // cur_col
    mov w10, #0                     // found flag
1:  cmp x19, x23
    b.hs 2f
    stp x9, x10, [sp, #-16]!
    mov x0, x19
    mov x1, x23
    bl L_varint
    ldp x9, x10, [sp], #16
    cbz x1, 9f
    mov x19, x1                     // advance hdr_pos
    // x0 = serial type
    mov x1, x24
    mov x2, x20
    cmp x9, x21
    csel x3, x22, xzr, eq
    b.ne 11f
    mov w10, #1
11: stp x9, x10, [sp, #-16]!
    bl L_parse_val
    ldp x9, x10, [sp], #16
    cbz x0, 9f
    mov x24, x0
    add x9, x9, #1
    b 1b
2:  cmp x19, x23
    b.ne 9f
    cmp x24, x20
    b.ne 9f
    cbnz w10, 3f
    // Past last column: zero *out and return 1
    stp xzr, xzr, [x22, #DV_TYPE]
    str xzr, [x22, #DV_LEN]
    mov x0, #1
    b 8f
3:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(record_column)

// ============================================================================
// record_decode(const DB_ROW *row, DB_VAL *vals, uint64_t max_cols, uint64_t *out_ncols) -> 0 or NOT_MINE
// Single-pass decode of all columns; validates full record bounds and exact payload end.
// ============================================================================
FN(record_decode)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldp x19, x20, [x0, #DR_PTR]     // x19 = payload.p, x20 = payload.n
    mov x21, x1                     // vals
    mov x22, x2                     // max_cols
    mov x25, x3                     // out_ncols
    cbz x19, 9f
    cbz x20, 9f
    add x20, x19, x20               // x20 = payload_end
    mov x0, x19
    mov x1, x20
    bl L_varint
    cbz x1, 9f
    sub x2, x20, x19
    cmp x0, x2
    b.hi 9f
    add x23, x19, x0                // x23 = hdr_end
    cmp x1, x23
    b.hi 9f
    mov x19, x1                     // hdr_pos
    mov x24, x23                    // dptr
    mov x26, #0                     // cur_col
1:  cmp x19, x23
    b.hs 2f
    mov x0, x19
    mov x1, x23
    bl L_varint
    cbz x1, 9f
    mov x19, x1
    mov x1, x24
    mov x2, x20
    cmp x26, x22
    b.hs 11f
    mov x3, x21
    add x21, x21, #DV_SIZE
    b 12f
11: mov x3, #0
12: bl L_parse_val
    cbz x0, 9f
    mov x24, x0
    add x26, x26, #1
    b 1b
2:  cmp x19, x23
    b.ne 9f
    cmp x24, x20
    b.ne 9f
    cbz x25, 3f
    str x26, [x25]
3:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(record_decode)

// ============================================================================
// L_row_slot(x0 = the DB, w1 = the table's root, x2 = DB_ROW *) -> 0 or NOT_MINE
// `comments` and `events` begin with their row's number, and a row has a NULL in its place. An early engine of br's left that out, and br's
// engine sees it by the first value, which is another one then, in a row that is shorter than its table. It gets the NULL back here.
// ============================================================================
L_row_slot:
    ldr w9, [x0, #DB_ROOT_COMMENTS]
    mov x11, #5                     // its columns
    cmp w1, w9
    b.eq 1f
    ldr w9, [x0, #DB_ROOT_EVENTS]
    mov x11, #11
    cmp w1, w9
    b.ne 7f
1:  ldp x9, x10, [x2, #DR_PTR]
    cmp x10, #2
    b.lo 7f
    ldrb w12, [x9]                  // the length of its head
    cmp w12, #2
    b.lo 7f
    ldrb w13, [x9, #1]
    cmp w13, #10                    // NULL or a number: older ones have the row's number there
    b.lo 7f
    cmp w12, #126
    b.hi 9f
    cmp x12, x10
    b.hi 9f
    mov x13, #0                     // how many columns it has
    mov x14, #1
2:  cmp x14, x12
    b.hs 3f
    ldrb w16, [x9, x14]
    add x14, x14, #1
    tbnz w16, #7, 2b
    add x13, x13, #1
    b 2b
3:  cmp x13, x11
    b.hs 7f                         // all of them
    cmp x13, #8                     // before schema 14 `events` had no more than these
    b.eq 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    mov x20, x9
    mov x21, x10
    add x0, x21, #1
    bl SYM(arena_alloc)
    ldrb w9, [x20]
    add w9, w9, #1
    strb w9, [x0]
    strb wzr, [x0, #1]
    add x10, x21, #1
    stp x0, x10, [x19, #DR_PTR]
    add x0, x0, #2
    mov x9, #1
4:  cmp x9, x21
    b.hs 5f
    ldrb w10, [x20, x9]
    strb w10, [x0], #1
    add x9, x9, #1
    b 4b
5:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
7:  mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// ============================================================================
// tree_walk(const DB *db, uint32_t root, db_row_cb cb, void *ctx) -> 0, cb_rc, or NOT_MINE
// ============================================================================
FN(tree_walk)
    mov x4, #0
    b L_tree_walk_impl
END(tree_walk)

// Internal: L_tree_walk_impl(x0=db, w1=root, x2=cb, x3=ctx, x4=ext_bitmap_or_null)
// Walks table (0x0d/0x05) or index (0x0a/0x02) B-tree in exact SQLite order.
L_tree_walk_impl:
    // Frame: 96 bytes saved regs + 32 bytes locals (DB_ROW + vars) + 2048 bytes stack (64 * 32) = 2176 bytes
    sub sp, sp, #2176
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals at [sp, #96..127]:
    //   [sp, #96]:  DB_ROW (24 bytes: 96..119)
    //   [sp, #120]: uint32_t root_pgno, uint32_t is_index
    // B-tree stack at [sp, #128 .. #2175] (64 * 32 bytes)
    mov x19, x0                     // db
    mov w20, w1                     // root
    mov x21, x2                     // cb
    mov x22, x3                     // ctx
    mov x23, x4                     // bitmap (may be 0)
    str w20, [sp, #120]
    // Validate root page header (auto-detect table vs index)
    mov x0, x19
    mov w1, w20
    mov w2, #2
    bl L_check_page_hdr
    cbz x0, 9f
    // x0=page, w1=kind, w2=cells, w3=ptr_start
    // is_index = (kind == 0x0a || kind == 0x02) ? 1 : 0
    mov w24, #0
    cmp w1, #0x0a
    b.eq 1f
    cmp w1, #0x02
    b.ne 2f
1:  mov w24, #1
2:  str w24, [sp, #124]
    // Save root page info into stack[0]
    add x25, sp, #128               // stack base
    str x0, [x25, #BF_PAGE]
    str w20, [x25, #BF_PGNO]
    str w1, [x25, #BF_KIND]
    str w2, [x25, #BF_CELLS]
    str w3, [x25, #BF_PSTART]
    str wzr, [x25, #BF_IDX]
    // Allocate bitmap if x23 == 0 AND root is interior (0x05 or 0x02)
    cbnz x23, 3f
    cmp w1, #0x05
    b.eq 21f
    cmp w1, #0x02
    b.ne 4f                         // single-page leaf: no bitmap needed!
21: ldr x0, [x19, #DB_PAGE_COUNT]
    add x0, x0, #8
    lsr x0, x0, #3
    bl SYM(arena_alloc)
    mov x23, x0
3:  // Mark root bit in bitmap (error if already set!)
    lsr x5, x20, #3
    and w6, w20, #7
    mov w7, #1
    lsl w7, w7, w6
    ldrb w8, [x23, x5]
    tst w8, w7
    b.ne 9f
    orr w8, w8, w7
    strb w8, [x23, x5]
4:  mov x26, #1                     // sp_depth = 1
    mov x27, #0                     // has_least = 0
    mov x28, #0                     // prev_key = 0
    // Main DFS loop
10: cbz x26, 7f
    sub x5, x26, #1
    add x5, x25, x5, lsl #5         // f = &stack[sp_depth - 1]
    ldr w6, [x5, #BF_KIND]
    cmp w6, #0x0d
    b.eq 20f
    cmp w6, #0x0a
    b.eq 20f
    // ---- Interior page (0x05 or 0x02) ----
    ldr w7, [x5, #BF_IDX]           // step
    ldr w8, [x5, #BF_CELLS]         // N
    lsl w9, w8, #1                  // 2*N
    cmp w7, w9
    b.hi 19f                        // step > 2*N -> pop
    add w10, w7, #1
    str w10, [x5, #BF_IDX]          // f->idx = step + 1
    tbnz w7, #0, 30f                // odd step -> separator cell k = step >> 1
    // Even step: descend into child k = step >> 1
    lsr w7, w7, #1                  // k
    ldr x10, [x5, #BF_PAGE]
    ldr x11, [x19, #DB_USABLE]
    cmp w7, w8
    b.hs 12f
    // left_child(k)
    ldr w12, [x5, #BF_PSTART]
    add w12, w12, w7, lsl #1
    ldrh w13, [x10, x12]
    rev16 w13, w13
    uxth w13, w13                   // ptr
    add x14, x13, #4
    cmp x14, x11
    b.hi 9f
    ldr w14, [x10, x13]
    rev w14, w14                    // child_pgno
    b 13f
12: // right_child (k == N)
    ldr w12, [x5, #BF_PGNO]
    cmp w12, #1
    mov w13, #100
    csel w13, w13, wzr, eq
    add w13, w13, #8
    ldr w14, [x10, x13]
    rev w14, w14                    // child_pgno
13: // Check depth < MAX_DEPTH and pgno in [1..page_count]
    cmp x26, #MAX_DEPTH
    b.hs 9f
    cbz w14, 9f
    ldr x11, [x19, #DB_PAGE_COUNT]
    cmp x14, x11
    b.hi 9f
    // Check & set bitmap bit for child_pgno (x23 is guaranteed non-zero since root was interior)
    lsr x11, x14, #3
    and w12, w14, #7
    mov w13, #1
    lsl w13, w13, w12
    ldrb w15, [x23, x11]
    tst w15, w13
    b.ne 9f
    orr w15, w15, w13
    strb w15, [x23, x11]
    // Validate child page header
    mov x0, x19
    mov w1, w14
    mov w2, w24                     // is_index (0=table, 1=index)
    stp x14, xzr, [sp, #-16]!
    bl L_check_page_hdr
    ldp x14, xzr, [sp], #16
    cbz x0, 9f
    // Push child frame at stack[sp_depth]
    add x5, x25, x26, lsl #5
    str x0, [x5, #BF_PAGE]
    str w14, [x5, #BF_PGNO]
    str w1, [x5, #BF_KIND]
    str w2, [x5, #BF_CELLS]
    str w3, [x5, #BF_PSTART]
    str wzr, [x5, #BF_IDX]
    add x26, x26, #1
    b 10b

19: // Pop frame
    sub x26, x26, #1
    b 10b

30: // Odd step on interior page: cell k = step >> 1
    lsr w7, w7, #1
    ldr x10, [x5, #BF_PAGE]
    ldr x11, [x19, #DB_USABLE]
    ldr w12, [x5, #BF_PSTART]
    add w12, w12, w7, lsl #1
    ldrh w13, [x10, x12]
    rev16 w13, w13
    uxth w13, w13                   // ptr
    add x14, x13, #4
    cmp x14, x11
    b.hi 9f
    add x0, x10, x14                // page + ptr + 4
    add x1, x10, x11                // page + usable
    stp x10, xzr, [sp, #-16]!
    bl L_varint
    ldp x10, xzr, [sp], #16
    cbz x1, 9f
    cbnz w24, 32f
    // Table interior (0x05): x0 = separator rowid
    cbnz x21, 31f                   // full table scans (cb != 0) do not enforce separator order
    ldr w12, [sp, #120]             // root_pgno
    cmp w12, #1
    b.eq 10b                        // matches store.rt: skip sep check on root 1
    cbz x27, 31f
    cmp x0, x28
    b.lt 9f                         // signed sep < prev_key -> corrupt
31: mov x27, #1
    mov x28, x0
    b 10b
32: // Index interior (0x02): x0 = payload_len, x1 = payload_start_ptr
    mov x3, x0                      // total
    sub x2, x1, x10                 // at
    mov x0, x19                     // db
    mov x1, x10                     // page
    mov w4, #1                      // is_index = 1
    add x5, sp, #96                 // &row.payload
    bl L_cell_payload
    tbnz x0, #63, 9f
    str xzr, [sp, #(96 + DR_ROWID)]
    add x0, sp, #96
    mov x1, x22
    cbz x21, 9f                     // a table was asked for: only its order counts without a callback
    blr x21
    cbnz x0, 8f
    b 10b

20: // ---- Leaf page (0x0d or 0x0a) ----
    ldr w7, [x5, #BF_IDX]
    ldr w8, [x5, #BF_CELLS]
    cmp w7, w8
    b.hs 19b                        // pop
    add w9, w7, #1
    str w9, [x5, #BF_IDX]
    ldr x10, [x5, #BF_PAGE]
    ldr x11, [x19, #DB_USABLE]
    ldr w12, [x5, #BF_PSTART]
    add w12, w12, w7, lsl #1
    ldrh w13, [x10, x12]
    rev16 w13, w13
    uxth w13, w13                   // ptr
    add x0, x10, x13                // page + ptr
    add x1, x10, x11                // page + usable
    stp x10, x11, [sp, #-16]!
    bl L_varint                     // x0 = payload_len, x1 = p1
    ldp x10, x11, [sp], #16
    cbz x1, 9f
    cbnz w24, 25f
    // Table leaf (0x0d): read rowid varint
    mov x12, x0                     // save payload_len
    mov x0, x1                      // p1
    add x1, x10, x11                // page + usable
    stp x10, x12, [sp, #-16]!
    bl L_varint                     // x0 = rowid, x1 = p2
    ldp x10, x12, [sp], #16
    cbz x1, 9f
    // Enforce strictly increasing signed rowid only when cb == 0 (rows_check order audit)
    cbnz x21, 21f
    cbz x27, 21f
    cmp x0, x28
    b.le 9f
21: mov x27, #1
    mov x28, x0
    str x0, [sp, #(96 + DR_ROWID)]
    cbz x21, 10b                    // without a callback only the order counts
    mov x3, x12                     // total
    sub x2, x1, x10                 // at = p2 - page
    mov x0, x19                     // db
    mov x1, x10                     // page
    mov w4, #0                      // is_index = 0
    add x5, sp, #96
    bl L_cell_payload
    tbnz x0, #63, 9f
    mov x0, x19
    ldr w1, [sp, #120]
    add x2, sp, #96
    bl L_row_slot
    tbnz x0, #63, 9f
    add x0, sp, #96
    mov x1, x22
    blr x21
    cbnz x0, 8f
    b 10b
25: // Index leaf (0x0a)
    mov x3, x0                      // total
    sub x2, x1, x10                 // at
    mov x0, x19
    mov x1, x10
    mov w4, #1
    add x5, sp, #96
    bl L_cell_payload
    tbnz x0, #63, 9f
    str xzr, [sp, #(96 + DR_ROWID)]
    add x0, sp, #96
    mov x1, x22
    cbz x21, 9f                     // a table was asked for: only its order counts without a callback
    blr x21
    cbnz x0, 8f
    b 10b

7:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #2176
    ret

// ============================================================================
// int64_t db_get_seek_miss(const DB *db, uint32_t root, int64_t *rowid_out, uint64_t *succ_out) -> 1 if recorded, else 0
// ============================================================================
FN(db_get_seek_miss)
    ADDR x9, SYM(db_seek_miss)
    ldr x10, [x9, #0]
    cmp x10, x0
    b.ne 9f
    ldr x10, [x9, #8]
    uxtw x11, w1
    cmp x10, x11
    b.ne 9f
    ldp x10, x11, [x9, #16]
    cbz x2, 1f
    str x10, [x2]
1:  cbz x3, 2f
    str x11, [x3]
2:  mov x0, #1
    ret
9:  mov x0, #0
    ret
END(db_get_seek_miss)

// Helper: L_leaf_cell_rowid(x0=page, x1=usable, w2=ptr_start, w3=idx) -> x0=rowid, x1=p2 (0 err), x2=plen
.p2align 2
L_leaf_cell_rowid:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // page
    add x20, x0, x1                 // end = page + usable
    add w9, w2, w3, lsl #1
    ldrh w10, [x19, x9]
    rev16 w10, w10
    uxth w10, w10                   // ptr
    add x0, x19, x10
    mov x1, x20
    bl L_varint                     // x0 = plen, x1 = p1
    cbz x1, 9f
    mov x21, x0                     // save plen
    mov x0, x1
    mov x1, x20
    bl L_varint                     // x0 = rowid, x1 = p2
    cbz x1, 9f
    mov x2, x21
    b 10f
9:  mov x1, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// Helper: L_leftmost_leaf_rowid(x0=db, w1=start_pgno, x2=uint64_t *pg_out, x3=int64_t *rid_out)
// Returns 1 if non-empty leaf found, 0 if subtree is empty, -1 on corruption/cycle.
.p2align 2
L_leftmost_leaf_rowid:
    sub sp, sp, #2176
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: step_limit, [sp, #104]: steps
    // [sp, #128..2175]: stack[64] * 32
    mov x19, x0                     // db
    mov w20, w1                     // start_pgno
    mov x21, x2                     // pg_out
    mov x22, x3                     // rid_out
    add x23, sp, #128               // stack base
    mov x24, #0                     // depth
    mov x9, #4096
    str x9, [sp, #96]
    str xzr, [sp, #104]
    // Push start_pgno
    mov x0, x19
    mov w1, w20
    mov w2, #0
    bl L_check_page_hdr
    cbz x0, 9f
    str x0, [x23, #BF_PAGE]
    str w20, [x23, #BF_PGNO]
    str w1, [x23, #BF_KIND]
    str w2, [x23, #BF_CELLS]
    str w3, [x23, #BF_PSTART]
    str wzr, [x23, #BF_IDX]
    mov x24, #1

1:  cbz x24, 7f
    ldr x9, [sp, #104]
    add x9, x9, #1
    str x9, [sp, #104]
    ldr x10, [sp, #96]
    cmp x9, x10
    b.hi 9f
    sub x5, x24, #1
    add x25, x23, x5, lsl #5        // top frame
    ldr w6, [x25, #BF_KIND]
    cmp w6, #0x0d
    b.ne 2f
    // Leaf: pop and check cells > 0
    sub x24, x24, #1
    ldr w7, [x25, #BF_CELLS]
    cbz w7, 1b
    ldr x0, [x25, #BF_PAGE]
    ldr x1, [x19, #DB_USABLE]
    ldr w2, [x25, #BF_PSTART]
    mov w3, #0
    bl L_leaf_cell_rowid
    cbz x1, 9f
    ldr w9, [x25, #BF_PGNO]
    str x9, [x21]
    str x0, [x22]
    mov x0, #1
    b 8f

2:  // Interior: pop if idx > cells
    ldr w7, [x25, #BF_IDX]
    ldr w8, [x25, #BF_CELLS]
    cmp w7, w8
    b.ls 3f
    sub x24, x24, #1
    b 1b
3:  add w9, w7, #1
    str w9, [x25, #BF_IDX]
    ldr x10, [x25, #BF_PAGE]
    ldr x11, [x19, #DB_USABLE]
    cmp w7, w8
    b.hs 4f
    ldr w12, [x25, #BF_PSTART]
    add w12, w12, w7, lsl #1
    ldrh w13, [x10, x12]
    rev16 w13, w13
    uxth w13, w13
    add x14, x13, #4
    cmp x14, x11
    b.hi 9f
    ldr w26, [x10, x13]
    rev w26, w26
    b 5f
4:  ldr w12, [x25, #BF_PGNO]
    cmp w12, #1
    mov w13, #100
    csel w13, w13, wzr, eq
    add w13, w13, #8
    ldr w26, [x10, x13]
    rev w26, w26
5:  cmp x24, #MAX_DEPTH
    b.hs 9f
    // Cycle check against active stack
    mov x5, #0
51: cmp x5, x24
    b.hs 52f
    add x6, x23, x5, lsl #5
    ldr w9, [x6, #BF_PGNO]
    cmp w9, w26
    b.eq 9f
    add x5, x5, #1
    b 51b
52: mov x0, x19
    mov w1, w26
    mov w2, #0
    bl L_check_page_hdr
    cbz x0, 9f
    add x5, x23, x24, lsl #5
    str x0, [x5, #BF_PAGE]
    str w26, [x5, #BF_PGNO]
    str w1, [x5, #BF_KIND]
    str w2, [x5, #BF_CELLS]
    str w3, [x5, #BF_PSTART]
    str wzr, [x5, #BF_IDX]
    add x24, x24, #1
    b 1b

7:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #2176
    ret

// ============================================================================
// tree_seek(const DB *db, uint32_t root, int64_t rowid, DB_ROW *out) -> 0 (found), 1 (not found), NOT_MINE (-1)
// Exact fsqlite-btree-0.4.10 table_seek: interior binary search, search_integer_key_table_leaf
// (first/last bounds, dense fast path, 3 interpolation probes, fallback binary search), and
// right-edge successor-page scan-visible rowid check (records db_seek_miss on corruption).
// ============================================================================
FN(tree_seek)
    sub sp, sp, #2208
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals [sp, #96..159]:
    //   [sp, #96]  = root_pgno (u32), [sp, #100] = depth (u32)
    //   [sp, #104] = lo_rowid (i64)
    //   [sp, #112] = hi_rowid (i64)
    //   [sp, #120] = probe (u64)
    //   [sp, #128] = succ_pg (u64)
    //   [sp, #136] = succ_rid (i64)
    //   [sp, #160..2207] = interior ancestor stack (64 * 32)
    ADDR x9, SYM(db_seek_miss)
    str xzr, [x9]                   // clear stale seek miss
    mov x19, x0                     // db
    mov w20, w1                     // cur_pgno
    mov x21, x2                     // target rowid
    mov x22, x3                     // DB_ROW *out
    str w1, [sp, #96]               // root_pgno
    mov w23, #0                     // depth = 0
1:  cmp w23, #MAX_DEPTH
    b.hs 9f
    // Cycle guard against ancestor stack
    add x6, sp, #160
    mov w5, #0
2:  cmp w5, w23
    b.hs 3f
    add x7, x6, x5, lsl #5
    ldr w8, [x7, #BF_PGNO]
    cmp w8, w20
    b.eq 9f
    add w5, w5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #0                      // table only
    bl L_check_page_hdr
    cbz x0, 9f
    mov x24, x0                     // page
    mov w25, w2                     // cells
    mov w26, w3                     // ptr_start
    ldr x27, [x19, #DB_USABLE]      // usable
    cmp w1, #0x0d
    b.eq 20f
    // ---- Interior table page (0x05): binary search smallest lo with sep[lo] >= rowid ----
    mov w28, #0                     // lo
    mov w9, w25                     // hi = cells
10: cmp w28, w9
    b.hs 12f
    add w10, w28, w9
    lsr w10, w10, #1                // mid
    add w11, w26, w10, lsl #1
    ldrh w12, [x24, x11]
    rev16 w12, w12
    uxth w12, w12                   // ptr
    add x13, x12, #4
    cmp x13, x27
    b.hi 9f
    add x0, x24, x13
    add x1, x24, x27
    stp x9, x10, [sp, #-16]!
    bl L_varint                     // x0 = sep
    ldp x9, x10, [sp], #16
    cbz x1, 9f
    cmp x0, x21
    b.lt 11f
    mov w9, w10                     // hi = mid
    b 10b
11: add w28, w10, #1                // lo = mid + 1
    b 10b
12: // Record interior ancestor frame at stack[depth++]
    add x6, sp, #160
    add x6, x6, x23, lsl #5
    str x24, [x6, #BF_PAGE]
    str w20, [x6, #BF_PGNO]
    mov w11, #0x05
    str w11, [x6, #BF_KIND]
    str w25, [x6, #BF_CELLS]
    str w26, [x6, #BF_PSTART]
    str w28, [x6, #BF_IDX]
    add w23, w23, #1
    cmp w28, w25
    b.hs 13f
    add w11, w26, w28, lsl #1
    ldrh w12, [x24, x11]
    rev16 w12, w12
    uxth w12, w12
    add x13, x12, #4
    cmp x13, x27
    b.hi 9f
    ldr w20, [x24, x12]
    rev w20, w20                    // left_child(lo)
    b 1b
13: cmp w20, #1
    mov w11, #100
    csel w11, w11, wzr, eq
    add w11, w11, #8
    ldr w20, [x24, x11]
    rev w20, w20                    // right_child
    b 1b

20: // ---- Leaf table page (0x0d): exact fsqlite search_integer_key_table_leaf ----
    str w23, [sp, #100]             // save interior ancestor depth
    cbz w25, 261f                   // empty leaf: insert_idx = 0 >= 0 (at_eof!)
    // Check cell[0] (first_rowid)
    mov x0, x24
    mov x1, x27
    mov w2, w26
    mov w3, #0
    bl L_leaf_cell_rowid
    cbz x1, 9f
    cmp x21, x0
    b.eq 25f
    b.lt 260f                       // target < first_rowid -> Err(0), !at_eof
    str x0, [sp, #104]              // lo_rowid = first_rowid
    // Check cell[cells - 1] (last_rowid)
    mov x0, x24
    mov x1, x27
    mov w2, w26
    sub w3, w25, #1
    bl L_leaf_cell_rowid
    cbz x1, 9f
    cmp x21, x0
    b.eq 25f
    b.gt 261f                       // target > last_rowid -> Err(cells), at_eof!
    str x0, [sp, #112]              // hi_rowid = last_rowid
    // Dense fast path: first_rowid + (cells - 1) == last_rowid
    ldr x9, [sp, #104]
    sub x10, x0, x9                 // last - first (unsigned, > 0 since first < target < last)
    sub w11, w25, #1
    uxtw x11, w11
    cmp x10, x11
    b.ne 202f
    sub x12, x21, x9                // offset = target - first (< cells)
    mov x0, x24
    mov x1, x27
    mov w2, w26
    mov w3, w12
    bl L_leaf_cell_rowid
    cbz x1, 9f
    cmp x0, x21
    b.eq 25f
202: // Interpolation search (up to 3 probes)
    mov w28, #0                     // lo
    mov w23, w25                    // hi = cells
    str xzr, [sp, #120]             // probe = 0
203: ldr x9, [sp, #120]
    cmp x9, #3
    b.hs 21f
    add x9, x9, #1
    str x9, [sp, #120]
    sub w9, w23, w28                // window_len = hi - lo
    cbz w9, 26f
    ldr x10, [sp, #104]             // lo_rowid
    ldr x11, [sp, #112]             // hi_rowid
    cmp x11, x10
    b.le 21f                        // non-increasing bounds -> fallback binary search
    sub w12, w9, #1                 // max_off
    cmp x21, x10
    b.gt 204f
    mov w15, #0
    b 206f
204: cmp x21, x11
    b.lt 205f
    mov w15, w12
    b 206f
205: sub x13, x21, x10              // num = target - lo_rowid
    sub x14, x11, x10               // denom = hi_rowid - lo_rowid
    uxtw x9, w9
    lsr x15, x13, #48
    cbz x15, 2055f
    lsr x13, x13, #16
    lsr x14, x14, #16
2055: mul x15, x13, x9
    udiv x15, x15, x14
    uxtw x12, w12
    cmp x15, x12
    csel w15, w12, w15, hi
206: add w20, w28, w15              // probe_idx (w20 is free on leaf!)
    mov x0, x24
    mov x1, x27
    mov w2, w26
    mov w3, w20
    bl L_leaf_cell_rowid
    cbz x1, 9f
    cmp x0, x21
    b.eq 25f
    b.gt 207f
    add w28, w20, #1                // lo = probe_idx + 1
    cmp w28, w23
    b.hs 26f
    mov x0, x24
    mov x1, x27
    mov w2, w26
    mov w3, w28
    bl L_leaf_cell_rowid
    cbz x1, 9f
    str x0, [sp, #104]              // lo_rowid = leaf_rowid(lo)
    b 203b
207: mov w23, w20                   // hi = probe_idx
    cmp w28, w23
    b.hs 26f
    mov x0, x24
    mov x1, x27
    mov w2, w26
    sub w3, w23, #1
    bl L_leaf_cell_rowid
    cbz x1, 9f
    str x0, [sp, #112]              // hi_rowid = leaf_rowid(hi - 1)
    b 203b

21: // Fallback binary search over [lo=w28, hi=w23)
    cmp w28, w23
    b.hs 26f
    sub w20, w23, w28
    lsr w20, w20, #1
    add w20, w28, w20               // mid
    mov x0, x24
    mov x1, x27
    mov w2, w26
    mov w3, w20
    bl L_leaf_cell_rowid
    cbz x1, 9f
    cmp x0, x21
    b.eq 25f
    b.lt 22f
    mov w23, w20                    // hi = mid
    b 21b
22: add w28, w20, #1                // lo = mid + 1
    b 21b

25: // Found! x1 = p2, x2 = plen. Extract payload into *out
    mov x3, x2                      // total = plen
    sub x2, x1, x24                 // at = p2 - page
    mov x0, x19
    mov x1, x24
    mov w4, #0
    mov x5, x22
    bl L_cell_payload
    tbnz x0, #63, 9f
    str x21, [x22, #DR_ROWID]
    mov x0, x19
    ldr w1, [sp, #96]
    mov x2, x22
    bl L_row_slot
    tbnz x0, #63, 9f
    mov x0, #0
    b 8f

26: // NotFound at insert_idx = w28: check right-edge at_eof (insert_idx >= cells)
    cmp w28, w25
    b.lo 260f
261: // at_eof: walk interior ancestor stack to check successor leaf's first rowid
    ldr w23, [sp, #100]             // ancestor depth
    add x24, sp, #160               // stack base
262: cbz w23, 260f
    sub w23, w23, #1
    add x25, x24, x23, lsl #5       // parent frame
    ldr w26, [x25, #BF_IDX]         // child_idx
    ldr w28, [x25, #BF_CELLS]       // cell_count
    cmp w26, w28
    b.hs 262b                       // already at right_child, pop up
    add w26, w26, #1                // next_idx = child_idx + 1
263: cmp w26, w28
    b.hi 262b
    ldr x10, [x25, #BF_PAGE]
    cmp w26, w28
    b.hs 264f
    ldr w12, [x25, #BF_PSTART]
    add w12, w12, w26, lsl #1
    ldrh w13, [x10, x12]
    rev16 w13, w13
    uxth w13, w13
    add x14, x13, #4
    cmp x14, x27
    b.hi 9f
    ldr w1, [x10, x13]
    rev w1, w1                      // left_child(next_idx)
    b 265f
264: ldr w12, [x25, #BF_PGNO]
    cmp w12, #1
    mov w13, #100
    csel w13, w13, wzr, eq
    add w13, w13, #8
    ldr w1, [x10, x13]
    rev w1, w1                      // right_child
265: mov x0, x19
    add x2, sp, #128                // &succ_pg
    add x3, sp, #136                // &succ_rid
    bl L_leftmost_leaf_rowid
    tbnz x0, #63, 9f
    cbnz x0, 266f
    add w26, w26, #1
    b 263b
266: // Found first successor leaf: if its first rowid == target_rowid -> DatabaseCorrupt!
    ldr x9, [sp, #136]
    cmp x9, x21
    b.ne 260f
    ADDR x10, SYM(db_seek_miss)
    str x19, [x10, #0]
    ldr w11, [sp, #96]
    uxtw x11, w11
    str x11, [x10, #8]
    ldr x12, [sp, #128]
    stp x21, x12, [x10, #16]
    b 9f
260: mov x0, #1
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #2208
    ret
END(tree_seek)

// ============================================================================
// index_seek(const DB *db, uint32_t root, const uint8_t *key, uint64_t key_len, db_row_cb cb, void *ctx)
// Yields every index entry whose col0 is TEXT == (key, key_len) in exact B-tree order.
// Returns 0 (done), cb's nonzero rc, or NOT_MINE (-1) on corruption/bounds error.
// ============================================================================
FN(index_seek)
    // Frame: 96 saved regs + 64 locals (DB_ROW 24 + DB_VAL 24 + saved args 16) + 2048 B-tree stack = 2208
    sub sp, sp, #2208
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..119]:  DB_ROW (24)
    //   [sp, #120..143]: DB_VAL (24)
    //   [sp, #144]:      cb
    //   [sp, #152]:      ctx
    //   [sp, #160..2207]: B-tree stack (64 * 32)
    mov x19, x0                     // db
    mov w20, w1                     // cur_pgno
    mov x21, x2                     // key
    mov x22, x3                     // key_len
    str x4, [sp, #144]              // cb
    str x5, [sp, #152]              // ctx
    add x23, sp, #160               // stack base
    mov x24, #0                     // sp_depth = 0
    // ---- Phase 1: descend to lower bound (first entry with col0 >= key) ----
1:  cmp x24, #MAX_DEPTH
    b.hs 9f
    // Cycle guard: ensure cur_pgno not already on stack
    mov x5, #0
2:  cmp x5, x24
    b.hs 3f
    add x6, x23, x5, lsl #5
    ldr w7, [x6, #BF_PGNO]
    cmp w7, w20
    b.eq 9f
    add x5, x5, #1
    b 2b
3:  mov x0, x19
    mov w1, w20
    mov w2, #1                      // index only
    bl L_check_page_hdr
    cbnz x0, 31f
    cbnz x24, 9f
    mov x0, x19                     // its first page
    mov w1, w20
    mov x2, x21
    mov x3, x22
    ldp x4, x5, [sp, #144]
    bl SYM(hurt_index_rows)
    b 8f
31:
    mov x25, x0                     // page
    mov w26, w1                     // kind (0x02 or 0x0a)
    mov w27, w2                     // cells
    mov w28, w3                     // ptr_start
    // Binary search [lo=0, hi=cells] for first cell with col0 >= key
    mov w9, #0                      // lo
    mov w10, w27                    // hi
10: cmp w9, w10
    b.hs 15f
    add w11, w9, w10
    lsr w11, w11, #1                // mid
    add w12, w28, w11, lsl #1
    ldrh w13, [x25, x12]
    rev16 w13, w13
    uxth w13, w13                   // ptr
    ldr x14, [x19, #DB_USABLE]
    cmp w26, #0x02
    b.ne 11f
    add x13, x13, #4
    cmp x13, x14
    b.hi 9f
11: add x0, x25, x13
    add x1, x25, x14
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    bl L_varint                     // x0 = plen, x1 = p1
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbz x1, 9f
    mov x3, x0                      // total
    sub x2, x1, x25                 // at
    mov x0, x19
    mov x1, x25
    mov w4, #1                      // is_index
    add x5, sp, #96                 // &row.payload
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    bl L_cell_payload
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    tbnz x0, #63, 9f
    add x0, sp, #96
    mov x1, #0
    add x2, sp, #120                // &val
    stp x9, x10, [sp, #-16]!
    stp x11, xzr, [sp, #-16]!
    bl SYM(record_column)
    ldp x11, xzr, [sp], #16
    ldp x9, x10, [sp], #16
    cbnz x0, 9f                     // must be 0 (valid col 0)
    add x0, sp, #120
    mov x1, x21
    mov x2, x22
    bl L_cmp_val_text
    tbnz x0, #63, 12f               // col0 < key -> lo = mid + 1
    mov w10, w11                    // hi = mid
    b 10b
12: add w9, w11, #1
    b 10b
15: // Push frame (page, pgno, kind, cells, ptr_start, idx=lo)
    add x5, x23, x24, lsl #5
    str x25, [x5, #BF_PAGE]
    str w20, [x5, #BF_PGNO]
    str w26, [x5, #BF_KIND]
    str w27, [x5, #BF_CELLS]
    str w28, [x5, #BF_PSTART]
    str w9, [x5, #BF_IDX]
    add x24, x24, #1
    cmp w26, #0x0a
    b.eq 20f                        // reached leaf -> start Phase 2!
    // Interior: descend to left_child(lo) if lo < cells else right_child
    ldr x14, [x19, #DB_USABLE]
    cmp w9, w27
    b.hs 16f
    add w12, w28, w9, lsl #1
    ldrh w13, [x25, x12]
    rev16 w13, w13
    uxth w13, w13
    add x15, x13, #4
    cmp x15, x14
    b.hi 9f
    ldr w20, [x25, x13]
    rev w20, w20
    b 1b
16: cmp w20, #1
    mov w12, #100
    csel w12, w12, wzr, eq
    add w12, w12, #8
    ldr w20, [x25, x12]
    rev w20, w20
    b 1b

    // ---- Phase 2: in-order advance while col0 == key ----
20: cbz x24, 7f
    sub x5, x24, #1
    add x5, x23, x5, lsl #5         // f = &stack[sp_depth - 1]
    ldr w9, [x5, #BF_IDX]
    ldr w27, [x5, #BF_CELLS]
    cmp w9, w27
    b.hs 29f                        // pop frame
    ldr x25, [x5, #BF_PAGE]
    ldr w26, [x5, #BF_KIND]
    ldr w28, [x5, #BF_PSTART]
    add w12, w28, w9, lsl #1
    ldrh w13, [x25, x12]
    rev16 w13, w13
    uxth w13, w13                   // ptr
    ldr x14, [x19, #DB_USABLE]
    cmp w26, #0x02
    b.ne 21f
    add x13, x13, #4
    cmp x13, x14
    b.hi 9f
21: add x0, x25, x13
    add x1, x25, x14
    stp x5, x9, [sp, #-16]!
    bl L_varint
    ldp x5, x9, [sp], #16
    cbz x1, 9f
    mov x3, x0
    sub x2, x1, x25
    mov x0, x19
    mov x1, x25
    mov w4, #1
    stp x5, x9, [sp, #-16]!
    add x5, sp, #(96 + 16)          // sp was decremented by 16!
    bl L_cell_payload
    ldp x5, x9, [sp], #16
    tbnz x0, #63, 9f
    str xzr, [sp, #(96 + DR_ROWID)]
    add x0, sp, #96
    mov x1, #0
    add x2, sp, #120
    stp x5, x9, [sp, #-16]!
    bl SYM(record_column)
    ldp x5, x9, [sp], #16
    cbnz x0, 9f
    add x0, sp, #120
    mov x1, x21
    mov x2, x22
    bl L_cmp_val_text
    tbnz x0, #63, 9f                // col0 < key after lower bound -> corrupt index!
    cbnz x0, 7f                     // col0 > key -> done!
    // Match! Invoke cb(&row, ctx)
    sub x5, x24, #1                 // the comparison changed x5
    add x5, x23, x5, lsl #5
    stp x5, x9, [sp, #-16]!
    add x0, sp, #(96 + 16)
    ldr x1, [sp, #(152 + 16)]       // ctx
    ldr x2, [sp, #(144 + 16)]       // cb
    blr x2
    ldp x5, x9, [sp], #16
    cbnz x0, 8f
    // Advance f->idx
    add w9, w9, #1
    str w9, [x5, #BF_IDX]
    cmp w26, #0x02
    b.ne 20b
    // Interior cell just visited: descend leftmost into child right of cell (w9 - 1)
    ldr x14, [x19, #DB_USABLE]
    cmp w9, w27
    b.hs 23f
    add w12, w28, w9, lsl #1
    ldrh w13, [x25, x12]
    rev16 w13, w13
    uxth w13, w13
    add x15, x13, #4
    cmp x15, x14
    b.hi 9f
    ldr w20, [x25, x13]
    rev w20, w20
    b 24f
23: ldr w11, [x5, #BF_PGNO]
    cmp w11, #1
    mov w12, #100
    csel w12, w12, wzr, eq
    add w12, w12, #8
    ldr w20, [x25, x12]
    rev w20, w20
24: // Leftmost descent loop from cur_pgno = w20
    cmp x24, #MAX_DEPTH
    b.hs 9f
    // Cycle guard
    mov x6, #0
25: cmp x6, x24
    b.hs 26f
    add x7, x23, x6, lsl #5
    ldr w8, [x7, #BF_PGNO]
    cmp w8, w20
    b.eq 9f
    add x6, x6, #1
    b 25b
26: mov x0, x19
    mov w1, w20
    mov w2, #1
    bl L_check_page_hdr
    cbz x0, 9f
    add x5, x23, x24, lsl #5
    str x0, [x5, #BF_PAGE]
    str w20, [x5, #BF_PGNO]
    str w1, [x5, #BF_KIND]
    str w2, [x5, #BF_CELLS]
    str w3, [x5, #BF_PSTART]
    str wzr, [x5, #BF_IDX]
    add x24, x24, #1
    cmp w1, #0x0a
    b.eq 20b                        // reached leaf
    // Interior: descend to left_child(0) if cells > 0 else right_child
    ldr x14, [x19, #DB_USABLE]
    cbz w2, 27f
    ldrh w13, [x0, x3]
    rev16 w13, w13
    uxth w13, w13
    add x15, x13, #4
    cmp x15, x14
    b.hi 9f
    ldr w20, [x0, x13]
    rev w20, w20
    b 24b
27: cmp w20, #1
    mov w12, #100
    csel w12, w12, wzr, eq
    add w12, w12, #8
    ldr w20, [x0, x12]
    rev w20, w20
    b 24b

29: sub x24, x24, #1
    b 20b

7:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #2208
    ret
END(index_seek)

// ============================================================================
// Internal helper: L_open_reg(x0=path, w1=oflags, x2=uint16_t *out_mode, x3=int64_t *out_size)
// Opens path with oflags; stats it; verifies S_IFREG; returns fd >= 0, -AT_ENOENT (-2), or NOT_MINE (-1)
// ============================================================================
L_open_reg:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2                     // out_mode
    mov x20, x3                     // out_size
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    mov x21, x0                     // fd
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 8f
    ldrh w1, [sp, #(48 + STAT_MODE_OFF)]
    and w2, w1, #S_IFMT
    cmp w2, #S_IFREG
    b.ne 8f
    ldr x3, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x19, 1f
    strh w1, [x19]
1:  cbz x20, 2f
    str x3, [x20]
2:  mov x0, x21
    b 9f
7:  cmn x0, #AT_ENOENT
    b.eq 9f                         // return -AT_ENOENT
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, x21
    bl SYM(sys_close)
    mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// ============================================================================
// Internal helper: L_check_env() -> 0 if OK, NOT_MINE if FSQLITE_TRUSTED_UNIX_* is set
// ============================================================================
L_check_env:
    ADDR x0, SYM(g_ctx)
    ldr x0, [x0, #CTX_ENVP]
    cbz x0, 8f
    ADDR x1, L_env_db
    ADDR x2, L_env_gid
1:  ldr x3, [x0], #8
    cbz x3, 8f
    // Check L_env_db
    mov x4, x3
    mov x5, x1
2:  ldrb w6, [x5], #1
    cbz w6, 9f
    ldrb w7, [x4], #1
    cmp w6, w7
    b.eq 2b
    // Check L_env_gid
    mov x4, x3
    mov x5, x2
3:  ldrb w6, [x5], #1
    cbz w6, 9f
    ldrb w7, [x4], #1
    cmp w6, w7
    b.eq 3b
    b 1b
8:  mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// ============================================================================
// Internal helper: L_bsearch_own(x0=uint64_t hash64) -> 1 if in OWN_ROWS, 0 else
// Clobbers: x0-x6
// ============================================================================
L_bsearch_own:
    ADDR x1, L_own_rows
    mov x3, #OWN_HASHES             // hi
    b 0f
L_bsearch_canon:
    ADDR x1, L_canon_rows
    mov x3, #CANON_HASHES
    b 0f
L_bsearch_old:
    ADDR x1, L_old_rows
    mov x3, #OLD_HASHES
0:  mov x2, #0                      // lo
1:  cmp x2, x3
    b.hs 4f
    add x4, x2, x3
    lsr x4, x4, #1                  // mid
    ldr x5, [x1, x4, lsl #3]
    cmp x5, x0
    b.eq 3f
    b.lo 2f
    mov x3, x4
    b 1b
2:  add x2, x4, #1
    b 1b
3:  mov x0, #1
    ret
4:  mov x0, #0
    ret

// ============================================================================
// L_canon(x0 = const STR *sql, x1 = STR *out) -> 1: the statement's tokens with one blank behind each, without comments, IF NOT EXISTS and
// quotes round a plain name. 0 for one that it can't read, none of br's
// ============================================================================
.p2align 2
L_canon:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0]
    mov x23, x1
    add x0, x20, x20
    add x0, x0, #16
    add x20, x20, x19               // the text's end
    bl SYM(arena_alloc)
    mov x21, x0                     // where the next token goes
    mov x22, x0
    ADDR x11, L_canon_word
1:  cmp x19, x20
    b.hs 20f
    ldrb w9, [x19]
    cmp w9, #32
    b.eq 2f
    sub w10, w9, #9
    cmp w10, #4
    b.hi 3f
    cmp w9, #11
    b.eq 90f
2:  add x19, x19, #1
    b 1b
3:  cmp w9, #'-'
    b.ne 5f
    add x10, x19, #1
    cmp x10, x20
    b.hs 14f
    ldrb w10, [x10]
    cmp w10, #'-'
    b.ne 14f
4:  add x19, x19, #1                // a comment, to the end of its line
    cmp x19, x20
    b.hs 20f
    ldrb w9, [x19]
    cmp w9, #10
    b.ne 4b
    b 2b
5:  cmp w9, #'/'
    b.eq 90f
    cmp w9, #39
    b.ne 8f
    strb w9, [x21], #1              // a text stays as it is
    add x19, x19, #1
6:  cmp x19, x20
    b.hs 90f
    ldrb w9, [x19], #1
    strb w9, [x21], #1
    cmp w9, #39
    b.ne 6b
    cmp x19, x20
    b.hs 15f
    ldrb w9, [x19]
    cmp w9, #39
    b.ne 15f
    strb w9, [x21], #1
    add x19, x19, #1
    b 6b
8:  mov w12, w9
    cmp w9, #34
    b.eq 9f
    cmp w9, #96
    b.eq 9f
    mov w12, #93
    cmp w9, #91
    b.ne 12f
9:  add x19, x19, #1                // a name in quotes
    mov x13, x21
10: cmp x19, x20
    b.hs 90f
    ldrb w9, [x19], #1
    cmp w9, w12
    b.eq 11f
    ldrb w10, [x11, x9]
    cbz w10, 90f
    strb w9, [x21], #1
    b 10b
11: cmp x21, x13
    b.eq 90f
    b 15f
12: ldrb w10, [x11, x9]
    cbz w10, 14f
13: strb w9, [x21], #1
    add x19, x19, #1
    cmp x19, x20
    b.hs 15f
    ldrb w9, [x19]
    ldrb w10, [x11, x9]
    cbnz w10, 13b
    b 15f
14: cmp w9, #128
    b.hs 90f
    strb w9, [x21], #1
    add x19, x19, #1
15: mov w9, #32
    strb w9, [x21], #1
    b 1b
20: mov x9, x22                     // IF NOT EXISTS behind the second word, or the third
    mov x12, #0
21: cmp x9, x21
    b.hs 30f
    ldrb w10, [x9], #1
    cmp w10, #32
    b.ne 21b
    add x12, x12, #1
    cmp x12, #2
    b.lo 21b
    sub x10, x21, x9
    cmp x10, #14
    b.lo 30f
    ADDR x11, L_canon_if
    mov x10, #0
22: ldrb w13, [x11, x10]
    ldrb w14, [x9, x10]
    cmp w13, w14
    b.ne 25f
    add x10, x10, #1
    cmp x10, #14
    b.lo 22b
    add x10, x9, #14
23: cmp x10, x21
    b.hs 24f
    ldrb w13, [x10], #1
    strb w13, [x9], #1
    b 23b
24: mov x21, x9
    b 30f
25: cmp x12, #2
    b.eq 21b
30: sub x9, x21, x22
    stp x22, x9, [x23]
    mov x0, #1
    b 99f
90: mov x0, #0
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_is_own_spelt(x0 = DB_VAL vals[5]) -> 1 if this row of sqlite_master is one of br's, whatever the statement's spelling
.p2align 2
L_is_own_spelt:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: STR parts[4], and the digest in their place
    mov x19, x0
    ldr x9, [x19, #(4*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x9, x10, [x19, #(0*DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #48]
    ldp x9, x10, [x19, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #64]
    ldp x9, x10, [x19, #(2*DV_SIZE + DV_PTR)]
    stp x9, x10, [sp, #80]
    add x0, x19, #(4*DV_SIZE + DV_PTR)
    add x1, sp, #96
    bl L_canon
    cbz x0, 9f
    ldr x9, [sp, #56]
    ldr x10, [sp, #72]
    ldr x11, [sp, #88]
    ldr x12, [sp, #104]
    add x9, x9, x10
    add x9, x9, x11
    add x9, x9, x12
    add x0, x9, #32
    bl SYM(arena_alloc)
    mov x20, x0
    mov x21, x0
    mov x22, #0
1:  add x9, sp, #48
    add x9, x9, x22, lsl #4
    ldp x1, x2, [x9]
    str x2, [x21], #8
    mov x0, x21
    add x21, x21, x2
    bl L_memcpy
    add x22, x22, #1
    cmp x22, #4
    b.lo 1b
    mov x0, x20
    sub x1, x21, x20
    add x2, sp, #48
    bl SYM(sha256)
    ldr x0, [sp, #48]
    rev x0, x0
    bl L_bsearch_canon
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// L_is_own_table(x0 = DB_VAL vals[5]: a row of the schema) -> 1 if it is a table that has the name of one of br's own, but not `metadata`, and the command isn't one that shows
// what is in the database, with --no-db, too
//   x19 vals  x20 a line of newdb_master_table  x21 how many are left
#define OT_LINES    73
#define OT_LINE     40                  // the kind (0: a table), and behind it the name
.p2align 2
L_is_own_table:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl SYM(line_cmd_id)
    cmp x0, #CMD_INFO
    b.eq 8f
    ldr x9, [x19, #(0*DV_SIZE + DV_PTR)]
    ldrb w9, [x9]
    cmp w9, #'t'                    // "table", or "trigger", which has no page and came by before
    b.ne 8f
    ldr x9, [x19, #(4*DV_SIZE + DV_LEN)]
    cbz x9, 8f
    bl SYM(newdb_master_table)
    mov x20, x0
    mov x21, #OT_LINES
1:  ldr x9, [x20]
    cbnz x9, 2f
    ldr x0, [x20, #8]
    bl SYM(c_length)
    ldr x9, [x19, #(1*DV_SIZE + DV_LEN)]
    cmp x0, x9
    b.ne 2f
    mov x2, x0
    ldr x0, [x20, #8]
    ldr x1, [x19, #(1*DV_SIZE + DV_PTR)]
    bl L_mem_eq
    cbnz x0, 3f
2:  add x20, x20, #OT_LINE
    sub x21, x21, #1
    cbnz x21, 1b
8:  mov x0, #0
    b 9f
3:  ldr x9, [x19, #(1*DV_SIZE + DV_LEN)]    // metadata
    cmp x9, #8
    b.ne 4f
    ldr x9, [x19, #(1*DV_SIZE + DV_PTR)]
    ldrb w9, [x9]
    cmp w9, #'m'
    b.eq 8b
4:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ============================================================================
// Internal callback: L_schema_cb(const DB_ROW *row, void *sctx) -> 0 or NOT_MINE
// Verifies each row of sqlite_master against OWN_ROWS (via sha256), distinct names,
// distinct valid rootpages (not aliasing schema pages), and records all 35 tracked roots.
// ============================================================================
L_schema_cb:
    // Frame: 96 saved regs + 128 DB_VAL[5] (5*24=120, pad to 128) + 32 digest + 16 ncols = 272 bytes
    sub sp, sp, #272
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x1                     // sctx
    // Must have < OWN_TOTAL (73) rows so far
    ldr x20, [x19, #SC_COUNT]
    mov x9, #OWN_TOTAL
    mov x10, #OLD_MOST
    ldr x11, [x19, #SC_OLD]
    cmp x11, #0
    csel x9, x10, x9, ne
    cmp x20, x9
    b.hs 9f
    // Decode 5 columns: type(0), name(1), tbl_name(2), rootpage(3), sql(4)
    // DB_VAL vals[5] at [sp, #96..215]; ncols at [sp, #224]; digest[32] at [sp, #240..271]
    add x1, sp, #96
    mov x2, #5
    add x3, sp, #224
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x0, [sp, #224]
    cmp x0, #5
    b.ne 9f
    // Check col0 (type), col1 (name), col2 (tbl_name) are non-empty TEXT
    add x21, sp, #96                // &vals[0]
    ldr x0, [x21, #(0*DV_SIZE + DV_TYPE)]
    cmp x0, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x21, #(0*DV_SIZE + DV_LEN)]
    cbz x0, 9f
    ldr x0, [x21, #(1*DV_SIZE + DV_TYPE)]
    cmp x0, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x21, #(1*DV_SIZE + DV_LEN)]
    cbz x0, 9f
    ldr x0, [x21, #(2*DV_SIZE + DV_TYPE)]
    cmp x0, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x21, #(2*DV_SIZE + DV_LEN)]
    cbz x0, 9f
    // Check col3 (rootpage) is INT in [2, db->page_count]
    ldr x0, [x21, #(3*DV_SIZE + DV_TYPE)]
    cmp x0, #DB_VAL_INT
    b.ne 9f
    ldr x22, [x21, #(3*DV_SIZE + DV_INT)]   // x22 = rootpage
    ldr x23, [x19, #SC_DB]                  // x23 = db
    ldr x0, [x19, #SC_OLD]
    cmp x0, #2
    b.ne 31f
    // Under --no-db (SC_OLD == 2): triggers (rootpage == 0) are ignored by br (store.rt:2924)
    cbnz x22, 0f
    ldr x0, [x21, #(0*DV_SIZE + DV_LEN)]
    cmp x0, #7
    b.ne 9f
    ldr x0, [x21, #(0*DV_SIZE + DV_PTR)]
    ADDR x1, L_s_trigger
    mov x2, #7
    bl L_mem_eq
    cbz x0, 9f
    ldr x0, [x21, #(4*DV_SIZE + DV_TYPE)]
    cbz x0, 7f
    cmp x0, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x21, #(4*DV_SIZE + DV_LEN)]
    cbz x0, 9f
    b 7f
31: cbnz x22, 0f
    cmp x0, #3
    b.ne 32f
    mov x0, x21                     // a view, or a virtual table
    bl L_is_foreign
    cbz x0, 9f
    b 33f
32: cmp x0, #1
    b.ne 0f
    ldr x0, [x21, #(0*DV_SIZE + DV_PTR)]    // only a view has no page
    ldr x1, [x21, #(0*DV_SIZE + DV_LEN)]
    cmp x1, #4
    b.ne 9f
    ldrb w0, [x0]
    cmp w0, #'v'
    b.ne 9f
    b 33f
0:  cmp x22, #2
    b.lt 9f
    ldr x0, [x23, #DB_PAGE_COUNT]
    cmp x22, x0
    b.hi 9f
    // Check & set bitmap bit for rootpage (catches aliasing schema pages AND duplicate rootpages!)
    ldr x24, [x19, #SC_BITMAP]
    lsr x0, x22, #3
    and w1, w22, #7
    mov w2, #1
    lsl w2, w2, w1
    ldrb w3, [x24, x0]
    tst w3, w2
    b.ne 9f
    orr w3, w3, w2
    strb w3, [x24, x0]
33: // Check col4 (sql): NULL or non-empty TEXT
    ldr x0, [x21, #(4*DV_SIZE + DV_TYPE)]
    cbz x0, 1f                      // DB_VAL_NULL (0) -> len = 0
    cmp x0, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x21, #(4*DV_SIZE + DV_LEN)]
    cbz x0, 9f
    b 2f
1:  str xzr, [x21, #(4*DV_SIZE + DV_LEN)]
2:  // Check name is distinct from seen_names[0..count-1]
    ldr x25, [x21, #(1*DV_SIZE + DV_PTR)]   // name.p
    ldr x26, [x21, #(1*DV_SIZE + DV_LEN)]   // name.n
    ldr x27, [x19, #SC_NAMES]
    mov x28, #0
3:  cmp x28, x20
    b.hs 4f
    add x16, x27, x28, lsl #4
    ldp x0, x1, [x16]
    cmp x1, x26
    b.ne 31f
    mov x1, x25
    mov x2, x26
    bl L_mem_eq
    cbnz x0, 9f                     // duplicate name!
31: add x28, x28, #1
    b 3b
4:  // Append name to seen_names[count], increment count
    add x0, x27, x20, lsl #4
    stp x25, x26, [x0]
    add x20, x20, #1
    str x20, [x19, #SC_COUNT]
    // Build sha256 input: push_sized(col0) + push_sized(col1) + push_sized(col2) + push_sized(col4)
    ldr x0, [x21, #(0*DV_SIZE + DV_LEN)]
    ldr x1, [x21, #(1*DV_SIZE + DV_LEN)]
    ldr x2, [x21, #(2*DV_SIZE + DV_LEN)]
    ldr x3, [x21, #(4*DV_SIZE + DV_LEN)]
    add x27, x0, x1
    add x27, x27, x2
    add x27, x27, x3
    add x27, x27, #32               // 4 * 8-byte length prefixes
    cmp x27, #4096
    b.hi 5f
    ldr x28, [x19, #SC_BUF]
    b 6f
5:  mov x0, x27
    bl SYM(arena_alloc)
    mov x28, x0
6:  // Fill buffer at x28
    mov x24, x28
    // col0
    ldr x1, [x21, #(0*DV_SIZE + DV_PTR)]
    ldr x2, [x21, #(0*DV_SIZE + DV_LEN)]
    str x2, [x24], #8
    mov x0, x24
    add x24, x24, x2
    bl L_memcpy
    // col1
    ldr x1, [x21, #(1*DV_SIZE + DV_PTR)]
    ldr x2, [x21, #(1*DV_SIZE + DV_LEN)]
    str x2, [x24], #8
    mov x0, x24
    add x24, x24, x2
    bl L_memcpy
    // col2
    ldr x1, [x21, #(2*DV_SIZE + DV_PTR)]
    ldr x2, [x21, #(2*DV_SIZE + DV_LEN)]
    str x2, [x24], #8
    mov x0, x24
    add x24, x24, x2
    bl L_memcpy
    // col4 (may be NULL -> len 0)
    ldr x2, [x21, #(4*DV_SIZE + DV_LEN)]
    str x2, [x24], #8
    cbz x2, 61f
    ldr x1, [x21, #(4*DV_SIZE + DV_PTR)]
    mov x0, x24
    bl L_memcpy
61: // sha256(buf, total_len, digest)
    mov x0, x28
    mov x1, x27
    add x2, sp, #240
    bl SYM(sha256)
    // First 8 bytes of digest as big-endian u64 -> binary search L_own_rows
    ldr x0, [sp, #240]
    rev x0, x0
    bl L_bsearch_own
    cbnz x0, 609f
    ldr x9, [x19, #SC_OLD]
    cmp x9, #1
    b.eq 610f
    mov x0, x21
    bl L_is_own_spelt
    cbz x0, 610f
609:
    ldr x9, [x19, #SC_OWN]
    add x9, x9, #1
    str x9, [x19, #SC_OWN]
    mov x28, #1                     // is_own = 1
    b 611f
610:
    mov x28, #0                     // is_own = 0
    ldr x9, [x19, #SC_OLD]
    cbz x9, 9f
    cmp x9, #1
    b.ne 6105f
    ldr x0, [sp, #240]
    rev x0, x0
    bl L_bsearch_old
    cbz x0, 9f
    b 611f
6105:
    mov x0, x21                     // `br` doesn't look at it. Not kept in SC_ROWS, which are for br's own tables
    bl L_is_foreign
    cbz x0, 6106f
    ldr x9, [x19, #SC_FOREIGN]
    add x9, x9, #1
    str x9, [x19, #SC_FOREIGN]
    b 7f
6106:
    ldr x9, [x19, #SC_OLD]
    cmp x9, #2
    b.ne 6107f
    mov x0, x21                     // one of br's own tables with other columns: it asks `metadata` whether a merge waits, and none of the others
    bl L_is_own_table
    cbnz x0, 609b
6107:
    // SC_OLD == 2 (--no-db) or 3 (normal v19): permit plain user-added indexes (store.rt::is_added_index)
    mov x0, x21
    bl L_is_added_index
    cbz x0, 9f
    ldr x9, [x19, #SC_ADDED]
    ldr x10, [x19, #SC_ADDED_ROOTS]
    str w22, [x10, x9, lsl #2]
    add x9, x9, #1
    str x9, [x19, #SC_ADDED]
    ldp x0, x1, [x21, #(2*DV_SIZE + DV_PTR)]
    ldp x2, x3, [x21, #(4*DV_SIZE + DV_PTR)]
    bl L_added_tbl_flags
    ldr x9, [x19, #SC_ADDED_FLAGS]
    orr x9, x9, x0
    str x9, [x19, #SC_ADDED_FLAGS]
611:
    ldr x9, [x19, #SC_OLD]
    cbz x9, 613f
    ldr x9, [x19, #SC_ROWS]
    sub x10, x20, #1
    mov x11, #SC_ROW
    madd x9, x10, x11, x9
    mov x10, #0
612:
    ldr x11, [x21, x10]
    str x11, [x9, x10]
    add x10, x10, #8
    cmp x10, #SC_ROW
    b.lo 612b
613:
    cbz x28, 7f                     // added user index cannot be one of br's 35 tracked schema objects
    // Match against our 35 tracked schema objects
    // Determine is_table (col0 == "table") vs is_index (col0 == "index")
    ldr x0, [x21, #(0*DV_SIZE + DV_PTR)]
    ldr x1, [x21, #(0*DV_SIZE + DV_LEN)]
    cmp x1, #5
    b.ne 7f                         // neither "table" nor "index" (e.g. view? OWN_ROWS has only table/index)
    ldrb w2, [x0]
    mov w24, #0                     // want_kind: 0=table, 1=index
    cmp w2, #'t'
    b.eq 62f
    cmp w2, #'i'
    b.ne 7f
    mov w24, #1
62: ADDR x27, L_tracked_schema
    // Each entry: .quad name_ptr, .quad (len | (kind << 32) | (db_off << 40)) -- or 3 quads (24 bytes): ptr, len, kind_and_off
    // Let's use 24 bytes: +0 ptr, +8 len, +16 kind (u32), +20 db_off (u32); ptr==0 terminates.
63: ldr x0, [x27, #0]
    cbz x0, 7f
    ldr x1, [x27, #8]
    cmp x1, x26                     // name.n
    b.ne 64f
    ldr w2, [x27, #16]
    cmp w2, w24                     // kind
    b.ne 64f
    mov x1, x25                     // name.p
    mov x2, x26
    bl L_mem_eq
    cbz x0, 64f
    ldr w3, [x27, #20]              // db_off
    str w22, [x23, x3]              // db->root_* = rootpage
    b 7f
64: add x27, x27, #24
    b 63b
7:  mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #272
    ret

// ============================================================================
// db_open(const char *path, DB *out) -> 0 or NOT_MINE (-1)
// ============================================================================
BSS_SYM(g_pending, PN_SIZE, 4)
BSS_SYM(g_in_db_open, 8, 3)         // 1 inside db_open() (0 for direct db_open_image() probes such as import_locks)
TEXT

// int64_t db_open(const char *path, DB *out): the database at `path`. Where an import made one in memory for this path, that one, but only
// while the files are what they were under the import's locks: if somebody has committed since, theirs counts, and ours is dropped.
FN(db_open)
    stp x29, x30, [sp, #-(48 + LOOK_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_pending)
    ldr x9, [x21, #PN_IMAGE]
    cbz x9, 1f
    ldr x0, [x21, #PN_SETUP]
    ldr x9, [x0, #SU_DB]
    cmp x9, x19
    b.ne 1f
    add x1, sp, #48
    bl SYM(store_look)
    add x0, sp, #48
    add x1, x21, #PN_LOOK
    mov x2, #LOOK_SIZE
    bl SYM(k_equal)
    mov x2, x21
    cbnz x0, 2f
    stp xzr, xzr, [x21, #PN_IMAGE]
1:  mov x2, #0
2:  ADDR x9, SYM(g_in_db_open)
    mov x10, #1
    str x10, [x9]
    mov x0, x19
    mov x1, x20
    bl SYM(db_open_image)
    ADDR x9, SYM(g_in_db_open)
    str xzr, [x9]
    cbnz x0, 3f
    mov x0, x20
    bl SYM(indexes_ready)
    mov x0, #0
3:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + LOOK_SIZE)
    ret
END(db_open)

// int64_t pending_set(SETUP *setup, PAGER *pager): what `pager` holds is this tracker's database from here on, in memory. Under the locks.
FN(pending_set)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR image
    mov x19, x0
    ADDR x20, SYM(g_pending)
    str x1, [sp, #32]
    bl SYM(file_is_shut)
    cbnz x0, 8f
    ldr x0, [sp, #32]
    add x1, sp, #32
    bl SYM(newdb_serialize)
    cbnz x0, 9f
    mov x0, x19
    add x1, x20, #PN_LOOK
    bl SYM(store_look)
    ldr w9, [x19, #SU_HAS_DB]
    str x9, [x20, #(PN_SETUP + 8)]
    mov w9, #1
    str w9, [x19, #SU_HAS_DB]
    mov x0, #SU_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #PN_SETUP]        // its own copy: a command may have it on its stack, and pending_settle comes when that is gone
    mov x9, #0
1:  add x10, x19, x9
    add x12, x0, x9
    ldp x10, x11, [x10]
    stp x10, x11, [x12]
    add x9, x9, #16
    cmp x9, #SU_SIZE
    b.lo 1b
    str xzr, [x0, #SU_CACHE]
    str xzr, [x0, #SU_OPENED]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20, #PN_IMAGE]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(pending_set)

// int64_t db_open_image(const char *path, DB *out, const STR *image): the database file at `path` with its -wal, or, where image isn't 0, that one.
FN(db_open_image)
    // Stack frame:
    //   0..95:     saved regs (x29,x30,x19..x28)
    //   96..111:   u16 main_mode, u16 side_mode, pad, i64 tmp_size
    //   112..159:  SC (48 bytes: schema walk ctx)
    //   160..1327: STR seen_names[73] (73 * 16 = 1168 bytes)
    //   1328..5423: uint8_t sha_buf[4096] (4096 bytes)
    //   Total = 5424 bytes (16-aligned: 5424 = 339 * 16). Split as 4096 + 1328.
    sub sp, sp, #4096
    sub sp, sp, #1328
    stp x29, x30, [sp, #0]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // path
    mov x20, x1                     // DB *out
    mov x23, x2                     // STR *image
.Ldb_look_again:
    // Zero DB struct (256 bytes)
    mov x2, #0
0:
    add x16, x20, x2
    stp xzr, xzr, [x16]
    add x2, x2, #16
    cmp x2, #DB_SIZE
    b.lo 0b
    mov x0, x20
    mov x1, x19
    mov x2, x23
    bl SYM(stamp_db)                // which file this is, before the first byte is read: a commit asks whether it still is
    // 1. Check FSQLITE_TRUSTED_UNIX_* env vars
    bl L_check_env
    cbnz x0, 9f
    // 2. Measure path length
    mov x21, #0
1:  ldrb w2, [x19, x21]
    cbz w2, 2f
    add x21, x21, #1
    cmp x21, #4000
    b.hi 9f
    b 1b
2:  cbz x21, 9f
    // Allocate sidecar path buffer (plen + 32) in arena and copy path
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x22, x0                     // x22 = pbuf
    mov x1, x19
    mov x2, x21
    bl L_memcpy
    cbz x23, 3f
    mov w9, #1
    str w9, [sp, #100]              // is_image = 1
    ldp x24, x25, [x23]
    stp x24, x25, [x20, #DB_MAIN]
    b 40f
3:  // 3. Open & map main db (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    str wzr, [sp, #100]             // is_image = 0
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #96                 // &main_mode
    add x3, sp, #104                // &main_size
    bl L_open_reg
    tbnz x0, #63, 9f
    mov x23, x0                     // fd
    ldr x24, [sp, #104]             // main_size
    cbz x24, 31f
    mov x0, x24
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x23
    bl SYM(sys_mmap)
    mov x25, x0                     // addr
    mov x0, x23
    bl SYM(sys_close)
    tbnz x25, #63, 9f
    stp x25, x24, [x20, #DB_MAIN]
    b 40f
31: mov x0, x23
    bl SYM(sys_close)

40: // 8. Validate main SQLite 100-byte header
    ldp x0, x1, [x20, #DB_MAIN]
    bl L_check_header
    tbz x0, #63, 41f
    // Main header invalid or < 100 bytes: leave DB_PAGE_SIZE == 0; still let wal_load diagnose WAL refusals on disk.
    ldr w9, [sp, #100]
    cbnz w9, 9f
    b 42f
41: str x0, [x20, #DB_PAGE_SIZE]
    str x1, [x20, #DB_USABLE]
    mov x23, x0                     // x23 = page_size
    ldr x1, [x20, #(DB_MAIN + 8)]
    udiv x24, x1, x23               // x24 = main_pages (in_file)
    str x24, [x20, #DB_MAIN_PAGES]
    str x24, [x20, #DB_PAGE_COUNT]

42: // 9. Hook into wal.S for sidecars (-journal, -fsqlite-ns-*, -wal, -shm), WAL frames, and WAL refusals
    ldr w9, [sp, #100]
    cbnz w9, 60f                    // in-memory image: skip disk sidecars
    mov x0, x20                     // DB *out
    mov x1, x22                     // pbuf (path[0..plen] + >= 32 spare bytes)
    mov x2, x21                     // plen
    ldrh w3, [sp, #96]              // main_mode
    bl SYM(wal_load)
    cbz x0, 420f
    mov x0, x19
    mov x1, x21
    bl SYM(wal_moving)
    cbz x0, 9f
    mov x23, #0
    b .Ldb_look_again
420:
    ldr x9, [x20, #DB_PAGE_SIZE]
    cbz x9, 9f
    b 60f

60: // 10. Validate effective page 1 header (may have been updated by WAL)
    ldr x0, [x20, #DB_PAGE_COUNT]
    cbz x0, 9f
    mov x0, x20
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 9f
    mov x21, x0                     // effective page 1
    mov x1, x23                     // page_size
    bl L_check_header
    tbnz x0, #63, 9f
    cmp x0, x23
    b.ne 9f
    ldr x2, [x20, #DB_USABLE]
    cmp x1, x2
    b.ne 9f
    ldr w9, [x20, #DB_FLAGS]
    tbz w9, #2, 600f                // DBF_PRIVATE_WAL: `br` reads a copy then, and looks at all of it (S40.9)
    mov x0, x20
    bl SYM(pages_all_taken)
    cbz x0, 9f
    ldr w0, [x21, #60]
    rev w0, w0
    cmp w0, #SCHEMA_VER
    b.ne 600f
    stp x19, xzr, [sp, #-16]!       // STR
    mov x0, sp
    bl SYM(copy_index_fault)
    add sp, sp, #16
    cbz x0, 600f
    cmp x0, #1
    b.ne 9f
    ADDR x9, SYM(g_copy_faults)
    mov x10, #CPF_ROWS
    str x10, [x9]
    b 9f
600:
    // user_version at offset 60 MUST be 19 (except `br info --no-db` which displays non-zero schema versions)
    ldr w0, [x21, #60]
    rev w0, w0
    cmp w0, #SCHEMA_VER
    b.eq 601f
    cbz w0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 9f
    mov x27, x0
    bl SYM(line_cmd_id)
    cmp x0, #CMD_INFO
    b.ne 9f
    mov w0, w27
601: str w0, [x20, #DB_USER_VERSION]
    // schema_cookie at offset 40
    ldr w0, [x21, #40]
    rev w0, w0
    str w0, [x20, #DB_SCHEMA_COOKIE]

    // 11. Walk sqlite_master (root = 1) with separate schema-page bitmap and row-rootpage bitmap
    ldr x0, [x20, #DB_PAGE_COUNT]
    add x0, x0, #8
    lsr x24, x0, #3                 // x24 = bmp_bytes
    mov x0, x24
    bl SYM(arena_alloc)
    mov x22, x0                     // x22 = schema_pages_bmp
    mov x0, x24
    bl SYM(arena_alloc)
    mov x25, x0                     // x25 = row_roots_bmp
    mov x0, #SC_SIZE
    bl SYM(arena_alloc)
    mov x23, x0                     // x23 = SC *sctx
    str x20, [x23, #SC_DB]
    str x25, [x23, #SC_BITMAP]
    mov x0, #(OLD_MOST * 16)
    bl SYM(arena_alloc)
    str x0, [x23, #SC_NAMES]
    str xzr, [x23, #SC_COUNT]
    add x0, sp, #1328               // sha_buf[4096]
    str x0, [x23, #SC_BUF]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x10, #3                     // normal v19
    mov x11, #2                     // --no-db v19
    tst x9, #F_NO_DB
    csel x10, x11, x10, ne
    str x10, [x23, #SC_OLD]
    mov x0, #(OLD_MOST * SC_ROW)
    bl SYM(arena_alloc)
    str x0, [x23, #SC_ROWS]
    str xzr, [x23, #SC_OWN]
    str xzr, [x23, #SC_ADDED]
    mov x0, #(OLD_MOST * 4)
    bl SYM(arena_alloc)
    str x0, [x23, #SC_ADDED_ROOTS]
    str xzr, [x23, #SC_ADDED_FLAGS]
    mov x0, x20
    mov w1, #1
    ADDR x2, L_schema_cb
    mov x3, x23
    mov x4, x22
    bl L_tree_walk_impl
    cbnz x0, 9f
    // Must have seen all 73 OWN rows
    ldr x0, [x23, #SC_OWN]
    cmp x0, #OWN_TOTAL
    b.eq 604f
    mov x0, x20
    bl L_short_does
    cbz x0, 9f
604:
    ldr x0, [x23, #SC_FOREIGN]
    cbz x0, 605f
    mov x0, x20
    bl SYM(heal_schema_opens)
    cbnz x0, 9f
605:
    // Verify all 35 tracked rootpages (offsets 104..240) are non-zero
    ldr x0, [x23, #SC_OWN]
    cmp x0, #OWN_TOTAL
    b.ne 615f
    mov x1, #DB_ROOT_ISSUES
61: ldr w2, [x20, x1]
    cbz w2, 9f
    add x1, x1, #4
    cmp x1, #(DB_ROOT_IDX_DEPS_TARGET_TYPE + 4)
    b.lo 61b
615:

    // Check overlap between sqlite_master pages (x22) and schema row rootpages (x25):
    // Only labels.rootpage (!= 1, non-private-WAL) may alias a sqlite_master leaf page (store.rt:2964).
    ldr w26, [x20, #DB_ROOT_LABELS]
    lsr x27, x26, #3                // lbl_byte
    and w9, w26, #7
    mov w28, #1
    lsl w28, w28, w9                // lbl_mask
    mov x10, #0                     // has_lbl_alias
    mov x11, #0                     // byte index
62: cmp x11, x24
    b.hs 63f
    ldrb w12, [x22, x11]
    ldrb w13, [x25, x11]
    and w12, w12, w13
    cbz w12, 625f
    cmp x11, x27
    b.ne 9f
    tst w12, w28
    b.eq 9f
    bic w12, w12, w28
    cbnz w12, 9f
    mov x10, #1
625: add x11, x11, #1
    b 62b
63: cbz x10, 64f
    cmp w26, #1
    b.eq 9f
    ldr w9, [x20, #DB_FLAGS]
    tbnz w9, #2, 9f                 // DBF_PRIVATE_WAL -> disallow labels aliasing schema
    orr w9, w9, #DBF_LABELS_ALIAS
    str w9, [x20, #DB_FLAGS]
    ldr x9, [x23, #SC_OLD]
    cmp x9, #2
    b.eq 64f                        // --no-db allows labels alias directly
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.eq 635f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD       // comments add emits exact 5-col / alias-import error in write.S & import.S
    b.ne 9f
635:
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, L_has_any_cb
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 9f                     // sqlite_autoindex_labels_1 must be valid and empty (store.rt:3181)

64: // If any user-added indexes were present: verify L_is_fitting, and for non---no-db verify witness & index roots
    ldr x26, [x23, #SC_ADDED]
    cbz x26, 66f
    ldr x0, [x23, #SC_ROWS]
    ldr x1, [x23, #SC_COUNT]
    bl L_is_fitting
    cbz x0, 9f
    ldr w9, [x20, #DB_FLAGS]
    orr w9, w9, #DBF_ADDED_IDX
    ldr x10, [x23, #SC_ADDED_FLAGS]
    tbz x10, #0, 641f
    orr w9, w9, #DBF_ADDED_FLUSH_UNSAFE
641: tbz x10, #1, 642f
    orr w9, w9, #DBF_ADDED_ADD_UNSAFE
642: str w9, [x20, #DB_FLAGS]
    ldr x9, [x23, #SC_OLD]
    cmp x9, #2
    b.eq 66f                        // --no-db skips witness check (sync_flush_db_indexed_no_db, add_db_indexed_no_db)
    mov x0, x20
    bl L_check_witness
    cbnz x0, 9f
    ldr x27, [x23, #SC_ADDED_ROOTS]
    mov x28, #0
65: cmp x28, x26
    b.hs 66f
    mov x0, x20
    ldr w1, [x27, x28, lsl #2]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    add x28, x28, #1
    b 65b

66: mov x0, x20
    bl SYM(stamp_index)
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp, #0]
    add sp, sp, #1328
    add sp, sp, #4096
    ret
END(db_open_image)

// L_short_does(DB *): the schema lacks some of br's own tables or indexes. 1 if this command does without: it changes no row of the database, and br makes nothing for it either (for all others,
// lacking.S). A tree that isn't there has the root 0, which can't be read
.p2align 2
L_short_does:
    ldr w9, [x0, #DB_ROOT_ISSUES]
    cbz w9, 8f
    ldr w9, [x0, #DB_ROOT_METADATA]
    cbz w9, 8f
    ldr w9, [x0, #DB_ROOT_CONFIG]
    cbz w9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 7f
    stp x29, x30, [sp, #-16]!
    bl SYM(line_cmd_id)
    ldp x29, x30, [sp], #16
    cmp x0, #CMD_INFO
    b.eq 7f
    cmp x0, #CMD_INIT
    b.eq 7f
    cmp x0, #CMD_CONFIG_SET
    b.eq 7f
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// ---- do the rows of an older schema fit each other? `br`'s engine wants that before it reads anything else: each index is on a table that
// is there and has its columns, and each table has as many indexes of SQLite's own as its text calls for (store.rt is_fitting)

// L_has_column(table text, n, name, m): 1 if a piece of the text, behind a bracket or a comma, begins with the name and a blank or a quote.
// A comment, from -- to the end of the line, is no piece.
.p2align 2
L_has_column:
    mov x4, #0                      // where
    mov w5, #0                      // may a piece begin here?
    mov w6, #0                      // in a comment?
1:  cmp x4, x1
    b.hs 8f
    ldrb w7, [x0, x4]
    cbz w6, 2f
    cmp w7, #10
    b.ne 6f
    mov w6, #0
    b 3f
2:  cmp w7, #'-'
    b.ne 3f
    add x9, x4, #1
    cmp x9, x1
    b.hs 3f
    ldrb w9, [x0, x9]
    cmp w9, #'-'
    b.ne 3f
    mov w6, #1
    b 6f
3:  cbz w5, 5f
    sub x9, x1, x4
    cmp x9, x3
    b.ls 5f
    mov x9, #0
4:  cmp x9, x3
    b.hs 41f
    add x10, x4, x9
    ldrb w10, [x0, x10]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    cmp w10, w11
    b.eq 4b
    b 5f
41: add x10, x4, x3
    ldrb w10, [x0, x10]
    cmp w10, #32
    b.eq 7f
    cmp w10, #34
    b.eq 7f
5:  cmp w7, #'('
    b.eq 51f
    cmp w7, #','
    b.eq 51f
    cmp w7, #32
    b.eq 6f
    cmp w7, #10
    b.eq 6f
    cmp w7, #9
    b.eq 6f
    cmp w7, #34
    b.eq 6f
    mov w5, #0
    b 6f
51: mov w5, #1
6:  add x4, x4, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// L_has_columns(table text, n, index text, m): 1 if the table has each column in the first brackets of the index's text. A word of SQL has
// capitals there.
.p2align 2
L_has_columns:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x22, x2, x3
    mov x23, #0                     // inside the brackets?
    mov x24, #0                     // where a word began
1:  cmp x21, x22
    b.hs 7f
    ldrb w25, [x21]
    cbz x23, 3f
    orr w9, w25, #32
    sub w9, w9, #'a'
    cmp w9, #26
    b.lo 2f
    sub w9, w25, #'0'
    cmp w9, #10
    b.lo 2f
    cmp w25, #'_'
    b.ne 3f
2:  cbnz x24, 6f
    mov x24, x21
    b 6f
3:  cbz x24, 5f
    ldrb w9, [x24]
    sub w9, w9, #'a'
    cmp w9, #26
    b.hs 4f
    mov x0, x19
    mov x1, x20
    mov x2, x24
    sub x3, x21, x24
    bl L_has_column
    cbz x0, 9f
4:  mov x24, #0
5:  cmp w25, #')'
    b.eq 7f
    cmp w25, #'('
    b.ne 6f
    mov x23, #1
6:  add x21, x21, #1
    b 1b
7:  mov x0, #1
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_own_indexes(table text, n): how many indexes SQLite makes by itself for this table: one for each UNIQUE and each PRIMARY KEY, unless that
// is the number of the row
.p2align 2
L_own_indexes:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
    mov x22, #0
1:  cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    sub x10, x20, x21
    add x0, x19, x21
    cmp w9, #'U'
    b.eq 2f
    cmp w9, #'P'
    b.ne 8f
    cmp x10, #11
    b.lo 8f
    ADDR x1, L_w_primary
    mov x2, #11
    bl L_mem_eq
    cbz x0, 8f
    cmp x21, #8
    b.lo 7f
    add x0, x19, x21
    sub x0, x0, #8
    ADDR x1, L_w_integer
    mov x2, #8
    bl L_mem_eq
    cbnz x0, 8f
    b 7f
2:  cmp x10, #6
    b.lo 8f
    ADDR x1, L_w_unique
    mov x2, #6
    bl L_mem_eq
    cbz x0, 8f
7:  add x22, x22, #1
8:  add x21, x21, #1
    b 1b
9:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// L_is_fitting(rows, each DB_VAL[5], and their number): 1 or 0
.p2align 2
L_is_fitting:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  cmp x21, x20
    b.hs 7f
    mov x9, #SC_ROW
    madd x22, x21, x9, x19
    add x21, x21, #1
    ldr x9, [x22, #DV_LEN]
    cmp x9, #5                      // "index" or "table"
    b.ne 1b
    ldr x9, [x22, #DV_PTR]
    ldrb w9, [x9]
    cmp w9, #'t'
    b.eq 4f
    mov x23, #0                     // the index's table
2:  cmp x23, x20
    b.hs 8f
    mov x9, #SC_ROW
    madd x24, x23, x9, x19
    add x23, x23, #1
    ldr x9, [x24, #DV_LEN]
    cmp x9, #5
    b.ne 2b
    ldr x9, [x24, #DV_PTR]
    ldrb w9, [x9]
    cmp w9, #'t'
    b.ne 2b
    ldr x2, [x24, #(1 * DV_SIZE + DV_LEN)]
    ldr x9, [x22, #(2 * DV_SIZE + DV_LEN)]
    cmp x2, x9
    b.ne 2b
    ldr x0, [x24, #(1 * DV_SIZE + DV_PTR)]
    ldr x1, [x22, #(2 * DV_SIZE + DV_PTR)]
    bl L_mem_eq
    cbz x0, 2b
    ldr x9, [x24, #(4 * DV_SIZE + DV_TYPE)]
    cbz x9, 8f
    ldr x9, [x22, #(4 * DV_SIZE + DV_TYPE)]
    cbz x9, 1b                      // one of SQLite's own
    ldp x0, x1, [x24, #(4 * DV_SIZE + DV_PTR)]
    ldp x2, x3, [x22, #(4 * DV_SIZE + DV_PTR)]
    bl L_has_columns
    cbz x0, 8f
    b 1b
4:  mov x23, #0                     // the table's indexes of SQLite's own
    mov x25, #0
5:  cmp x23, x20
    b.hs 6f
    mov x9, #SC_ROW
    madd x24, x23, x9, x19
    add x23, x23, #1
    ldr x9, [x24, #(4 * DV_SIZE + DV_TYPE)]
    cbnz x9, 5b
    ldr x2, [x24, #(2 * DV_SIZE + DV_LEN)]
    ldr x9, [x22, #(2 * DV_SIZE + DV_LEN)]
    cmp x2, x9
    b.ne 5b
    ldr x0, [x24, #(2 * DV_SIZE + DV_PTR)]
    ldr x1, [x22, #(2 * DV_SIZE + DV_PTR)]
    bl L_mem_eq
    add x25, x25, x0
    b 5b
6:  ldr x0, [x22, #(4 * DV_SIZE + DV_PTR)]
    ldr x1, [x22, #(4 * DV_SIZE + DV_LEN)]
    bl L_own_indexes
    cmp x0, x25
    b.eq 1b
8:  mov x0, #0
    b 9f
7:  mov x0, #1
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_meta_entry_cb(const DB_ROW *entry, uint64_t more[2]): an entry of the index for a key: only one with the rowid more[0] is right, and
// more[1] counts them
.p2align 2
L_meta_entry_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..55] = DB_VAL
    mov x19, x1
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + DV_INT)]
    ldp x10, x11, [x19]
    cmp x9, x10
    b.ne 9f
    add x11, x11, #1
    str x11, [x19, #8]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_meta_row_cb(const DB_ROW *row, const DB *db): 0 if the index of metadata's keys has this row, once
.p2align 2
L_meta_row_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..55] = DB_VAL, [sp, #64..79] = the rowid and how many
    mov x19, x1
    ldr x9, [x0, #DR_ROWID]
    stp x9, xzr, [sp, #64]
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    ldp x2, x3, [sp, #(32 + DV_PTR)]
    ADDR x4, L_meta_entry_cb
    add x5, sp, #64
    bl SYM(index_seek)
    cbnz x0, 9f
    ldr x9, [sp, #72]
    cmp x9, #1
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_noop_cb(const DB_ROW *, void *) -> 0: structural walk without enforcing key order
.p2align 2
L_noop_cb:
    mov x0, #0
    ret

// int64_t rows_check(const DB *db): before a write: 0 if the rows of each table that `br` reads then stand in their order, and the index of
// metadata's keys has each of them, else NOT_MINE
FN(rows_check)
    mov x1, #0
    b L_rows_check
END(rows_check)

// int64_t rows_check_noted(const DB *db): the same, but a table whose first page is hurt is left to trees_check(db, TREES_NOTE) and hurt_decide
FN(rows_check_noted)
    mov x1, #1
    b L_rows_check
END(rows_check_noted)

.p2align 2
L_rows_check:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x1, [sp, #32]
    mov x19, x0
    bl SYM(line_cmd_id)
    mov x21, x0                     // cmd_id
    ADDR x20, L_checked_roots
1:  ldrh w9, [x20], #2
    cbz w9, 2f
    ldr w1, [x19, x9]
    cbz w1, 1b
    mov x2, #0                      // default: enforce strict rowid/separator order
    cmp w9, #DB_ROOT_DEPS
    b.ne 12f
    cmp x21, #CMD_COMMENTS_ADD
    b.ne 14f
    ADDR x2, L_noop_cb              // comments add tolerates out-of-order dependencies (structural check only)
    b 14f
12: cmp w9, #DB_ROOT_ISSUES
    b.ne 14f
    cmp x21, #CMD_COMMENTS_ADD
    b.eq 13f
    cmp x21, #CMD_UPDATE
    b.ne 14f
13: ADDR x2, L_noop_cb              // comments add / update handle out-of-order issues via exact table_seek
14: mov x0, x19
    mov x3, #0
    ldr x9, [sp, #40]
    cbz x9, 15f
    ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_READ]
15: bl SYM(tree_walk)
    cbz x0, 1b
    ldr x9, [sp, #40]
    cbz x9, 9f
    ADDR x9, SYM(g_hurt)
    ldr x9, [x9, #HU_READ]
    ldrh w10, [x20, #-2]
    ldr w10, [x19, x10]
    cmp x9, x10
    b.eq 1b
    mov x0, #NOT_MINE
    b 9f
2:  ldr w1, [x19, #DB_ROOT_METADATA]
    cbz w1, 8f
    ldr w9, [x19, #DB_ROOT_IDX_METADATA_KEY]
    cbz w9, 8f
    mov x0, x19
    ADDR x2, L_meta_row_cb
    mov x3, x19
    bl SYM(tree_walk)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t db_meta_index_bad(const DB *db): 1 if metadata & idx_metadata_key have valid root pages
// yet metadata's keys disagree with idx_metadata_key (e.g. add_db_odd_key), else 0.
FN(db_meta_index_bad)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_METADATA]
    cbz w1, 8f
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    cbz w1, 8f
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, L_meta_row_cb
    mov x3, x19
    bl SYM(tree_walk)
    cmp x0, #0
    cset x0, ne
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(db_meta_index_bad)

// L_meta_gap_cb(const DB_ROW *row, const DB *db) -> 1 if the index hasn't this key. Without the witness of the file's times `br` only looks at the file itself
.p2align 2
L_meta_gap_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] DB_VAL
    mov x19, x0
    bl L_meta_row_cb
    cbz x0, 9f
    mov x0, x19
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldp x0, x2, [sp, #(32 + DV_PTR)]
    cmp x2, #18
    b.ne 8f
    ADDR x1, L_s_fast_witness
    bl SYM(k_equal)
    eor x0, x0, #1
    b 9f
8:  mov x0, #1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_meta_in_line(x0 = DB *) -> 1 if each of the two trees of metadata is one page, and they name the same keys with the same rowids, as in every healthy database; else 0, and then
// the long way has to tell. It reads the cells themselves: the record of each row begins with its key
#define ML_MOST 64
//   x19 DB  x20 the page  x21 its end  x22 where its cells are  x23 i  x24 how many  [sp, #64]: STR[ML_MOST]: the keys  [sp, #(64 + 16 * ML_MOST)]: u64[ML_MOST]: their rowids
.p2align 2
L_meta_in_line:
    sub sp, sp, #(64 + 24 * ML_MOST)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_METADATA]
    bl SYM(db_page)
    cbz x0, 8f
    mov x20, x0
    ldrb w9, [x20]
    cmp w9, #13
    b.ne 8f
    ldrb w9, [x20, #3]
    ldrb w24, [x20, #4]
    orr w24, w24, w9, lsl #8
    cmp w24, #ML_MOST
    b.hs 8f
    ldr x9, [x19, #DB_PAGE_SIZE]
    add x21, x20, x9
    mov x23, #0
2:  cmp x23, x24
    b.hs 4f
    add x9, x20, x23, lsl #1
    ldrb w10, [x9, #8]
    ldrb w11, [x9, #9]
    orr w10, w11, w10, lsl #8
    add x9, x20, x10
    add x10, x9, #16
    cmp x10, x21
    b.hs 8f
3:  ldrb w10, [x9], #1              // how long the record is
    tbnz w10, #7, 3b
    cmp x9, x21
    b.hs 8f
    mov x11, #0                     // the rowid
35: ldrb w10, [x9], #1
    and x12, x10, #0x7f
    orr x11, x12, x11, lsl #7
    tbnz w10, #7, 35b
    cmp x9, x21
    b.hs 8f
    ldrb w12, [x9]                  // the length of its header, and the kind of its key
    ldrb w13, [x9, #1]
    orr w10, w12, w13
    tbnz w10, #7, 8f
    cmp w13, #13
    b.lo 8f
    tbz w13, #0, 8f
    sub w13, w13, #13
    lsr w13, w13, #1
    add x9, x9, x12
    add x10, x9, x13
    cmp x10, x21
    b.hi 8f
    add x10, sp, #64
    add x10, x10, x23, lsl #4
    stp x9, x13, [x10]
    add x10, sp, #(64 + 16 * ML_MOST)
    str x11, [x10, x23, lsl #3]
    add x23, x23, #1
    b 2b
4:  mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    bl SYM(db_page)
    cbz x0, 8f
    mov x20, x0
    ldrb w9, [x20]
    cmp w9, #10
    b.ne 8f
    ldrb w9, [x20, #3]
    ldrb w10, [x20, #4]
    orr w10, w10, w9, lsl #8
    cmp w10, w24
    b.ne 8f
    ldr x9, [x19, #DB_PAGE_SIZE]
    add x21, x20, x9
    mov x23, #0
5:  cmp x23, x24
    b.hs 7f
    add x9, x20, x23, lsl #1
    ldrb w10, [x9, #8]
    ldrb w11, [x9, #9]
    orr w10, w11, w10, lsl #8
    add x9, x20, x10
    add x10, x9, #4
    cmp x10, x21
    b.hs 8f
    ldrb w10, [x9]                  // its length, one byte, and a header of three: the key and the rowid
    tbnz w10, #7, 8f
    ldrb w11, [x9, #1]
    cmp w11, #3
    b.ne 8f
    ldrb w13, [x9, #2]
    tbnz w13, #7, 8f
    cmp w13, #13
    b.lo 8f
    sub w13, w13, #13
    lsr w13, w13, #1
    ldrb w12, [x9, #3]
    add x0, x9, #4
    add x10, x0, x13
    cmp x10, x21
    b.hi 8f
    mov x11, #1                     // kind 9 is the number 1
    cmp w12, #9
    b.eq 6f
    cmp w12, #4                     // and 1 to 4 are one of so many bytes
    b.hi 8f
    cbz w12, 8f
    add x9, x10, x12
    cmp x9, x21
    b.hi 8f
    ldrsb x11, [x10], #1
55: subs w12, w12, #1
    b.eq 6f
    ldrb w9, [x10], #1
    orr x11, x9, x11, lsl #8
    b 55b
6:  add x10, sp, #(64 + 16 * ML_MOST)
    mov x9, #0
65: cmp x9, x24
    b.hs 8f
    ldr x12, [x10, x9, lsl #3]
    cmp x12, x11
    b.eq 66f
    add x9, x9, #1
    b 65b
66: add x10, sp, #64
    add x10, x10, x9, lsl #4
    ldp x1, x2, [x10]
    cbz x1, 8f
    cmp x2, x13
    b.ne 8f
    str xzr, [x10]                  // once
    bl SYM(k_equal)
    cbz x0, 8f
    add x23, x23, #1
    b 5b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + 24 * ML_MOST)
    ret

// int64_t db_meta_gap(const DB *db): 1 if the index of metadata's keys lacks one that `br` asks it for, 0 if not, or if one of the two first pages is damaged, or NOT_MINE
FN(db_meta_gap)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_METADATA]
    cbz w1, 8f
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    cbz w1, 8f
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, x19
    bl L_meta_in_line
    cbnz x0, 8f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, L_meta_gap_cb
    mov x3, x19
    bl SYM(tree_walk)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(db_meta_gap)

// int64_t db_old_schema(DB *db): 0 if each row of this older database's schema is one that some `br` or `bd` has written, with a name and a
// first page of its own, and they fit each other, else NOT_MINE. `br`'s engine reads all of the schema before anything else, and fails at a
// row that it can't read
FN(db_old_schema)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..127] = SC_* (96 bytes)
    mov x19, x0
    add x20, sp, #32
    stp xzr, xzr, [x20, #SC_OWN]
    stp xzr, xzr, [x20, #SC_ADDED_ROOTS]
    ldr x0, [x19, #DB_PAGE_COUNT]
    add x0, x0, #8
    lsr x0, x0, #3
    bl SYM(arena_alloc)
    stp x19, x0, [x20, #SC_DB]
    mov x0, #(OLD_MOST * 16)
    bl SYM(arena_alloc)
    stp x0, xzr, [x20, #SC_NAMES]
    mov x0, #4096
    bl SYM(arena_alloc)
    str x0, [x20, #SC_BUF]
    mov x0, #(OLD_MOST * SC_ROW)
    bl SYM(arena_alloc)
    str x0, [x20, #SC_ROWS]
    mov x9, #1
    str x9, [x20, #SC_OLD]
    mov x0, x19
    mov w1, #1
    ADDR x2, L_schema_cb
    mov x3, x20
    ldr x4, [x20, #SC_BITMAP]
    bl L_tree_walk_impl
    cbnz x0, 9f
    ldr x0, [x20, #SC_ROWS]
    ldr x1, [x20, #SC_COUNT]
    bl L_is_fitting
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(db_old_schema)

// ---- is each page in use? `br`'s engine looks at the copy that it reads a write-ahead log without its index from, as sqlite3's integrity check does

// L_pt_root(const DB_ROW *row, uint64_t more[4]): a row of the schema. more: the DB, a list of page numbers (u32), how many are in it, and how many fit
.p2align 2
L_pt_root:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = number of columns, [sp, #40..159] = DB_VAL[5]
    mov x19, x1
    add x1, sp, #40
    mov x2, #5
    add x3, sp, #32
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(40 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f                         // a view or a trigger may have NULL there
    ldr x9, [sp, #(40 + 3 * DV_SIZE + DV_INT)]
    cbz x9, 8f
    lsr x10, x9, #32
    cbnz x10, 9f
    ldp x10, x11, [x19, #8]
    ldr x12, [x19, #24]
    cmp x11, x12
    b.hs 9f
    str w9, [x10, x11, lsl #2]
    add x11, x11, #1
    str x11, [x19, #16]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// L_pt_take(x0 = page; x20 pages, x21 bitmap, x24 taken so far) -> 1, or 0 if there is no such page or it is taken already
L_pt_take:
    cbz x0, 9f
    cmp x0, x20
    b.hi 9f
    lsr x9, x0, #3
    and w10, w0, #7
    mov w11, #1
    lsl w11, w11, w10
    ldrb w12, [x21, x9]
    tst w12, w11
    b.ne 9f
    orr w12, w12, w11
    strb w12, [x21, x9]
    add x24, x24, #1
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// uint64_t pages_all_taken(const DB *db): 1 if each page is in one tree of the schema, with its overflow pages, or on the list of free pages, none of them
// twice, and the head counts as many free pages as that list has
//   x19 db  x20 pages  x21 bitmap  x22 the pages of trees still to be read (u32)  x23 how many  x24 taken  x25 page  x26 its cells left
//   x27 the next cell's pointer  x28 kind
BSS_SYM(g_copy_faults, 8, 3)            // CPF_*: what is wrong with the pages of the last database that it looked through
FN(pages_all_taken)
    ADDR x9, SYM(g_copy_faults)
    str xzr, [x9]
    mov w1, #0
    b L_pages
END(pages_all_taken)

// const uint8_t *pages_of_tree(const DB *db, uint32_t root): a bit for each page of this tree, with its overflow pages. 0 if it can't be read
FN(pages_of_tree)
    b L_pages
END(pages_of_tree)

// L_pages(x0 = DB *, w1 = one root, or 0 for all of the schema, and the free ones)
.p2align 2
L_pages:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..127] = more[4] of L_pt_root, [sp, #128] = free pages, [sp, #136] = the end of the page, [sp, #144] = overflow pages a cell needs, [sp, #152] = the one root
    mov x19, x0
    mov w9, w1
    str x9, [sp, #152]
    ldr x20, [x19, #DB_PAGE_COUNT]
    lsr x0, x20, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x21, x0
    add x0, x20, #8
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    mov x22, x0
    add x0, x20, #8
    lsl x0, x0, #2
    bl SYM(arena_alloc)
    add x9, x20, #8
    stp x19, x0, [sp, #96]
    stp xzr, x9, [sp, #112]
    mov x24, #0
    ldr x0, [sp, #152]
    cbz x0, 2f
    str w0, [x22]
    mov x23, #1
    bl L_pt_take
    cbz x0, 90f
    b 10f
2:  mov x0, x19
    mov w1, #1
    ADDR x2, L_pt_root
    add x3, sp, #96
    bl SYM(tree_walk)
    cbnz x0, 90f
    mov x0, #1
    bl L_pt_take
    cbz x0, 90f
    mov w9, #1
    str w9, [x22]
    mov x23, #1
1:  ldp x9, x10, [sp, #104]         // the first pages of all trees
    cbz x10, 10f
    sub x10, x10, #1
    str x10, [sp, #112]
    ldr w0, [x9, x10, lsl #2]
    str w0, [x22, x23, lsl #2]
    add x23, x23, #1
    bl L_pt_take
    cbz x0, 90f
    b 1b

10: cbz x23, 50f                    // the next page
    sub x23, x23, #1
    ldr w1, [x22, x23, lsl #2]
    mov x26, x1
    mov x0, x19
    bl SYM(db_page)
    cbz x0, 90f
    mov x25, x0
    ldr x9, [x19, #DB_USABLE]
    add x9, x25, x9
    str x9, [sp, #136]
    mov x27, x25
    cmp x26, #1
    b.ne 11f
    add x27, x27, #100
11: ldrb w28, [x27]
    ldrb w26, [x27, #3]
    ldrb w9, [x27, #4]
    orr w26, w9, w26, lsl #8
    cmp w28, #0x0d
    b.eq 12f
    cmp w28, #0x0a
    b.eq 12f
    cmp w28, #0x05
    b.eq 13f
    cmp w28, #0x02
    b.eq 13f
    b 90f
12: add x27, x27, #8
    b 14f
13: ldr w0, [x27, #8]
    rev w0, w0
    str w0, [x22, x23, lsl #2]
    add x23, x23, #1
    bl L_pt_take
    cbz x0, 90f
    add x27, x27, #12
14: ldr x9, [sp, #136]
    add x10, x27, x26, lsl #1
    cmp x10, x9
    b.hi 90f

20: cbz x26, 10b                    // its next cell
    sub x26, x26, #1
    ldrb w0, [x27], #1
    ldrb w9, [x27], #1
    orr w0, w9, w0, lsl #8
    add x0, x25, x0
    ldr x1, [sp, #136]
    add x9, x0, #4
    cmp x9, x1
    b.hi 90f
    tbnz w28, #3, 22f               // a leaf
    ldr w9, [x0]
    rev w9, w9
    str x0, [sp, #144]
    mov x0, x9
    str w0, [x22, x23, lsl #2]
    add x23, x23, #1
    bl L_pt_take
    cbz x0, 90f
    cmp w28, #0x05
    b.eq 20b                        // behind the page there is only a rowid
    ldr x0, [sp, #144]
    add x0, x0, #4
    ldr x1, [sp, #136]
22: bl L_varint                     // how many bytes the row has
    cbz x1, 90f
    cmp w28, #0x0d
    b.ne 23f
    str x0, [sp, #144]
    mov x0, x1
    ldr x1, [sp, #136]
    bl L_varint
    cbz x1, 90f
    ldr x0, [sp, #144]
23: ldr x9, [x19, #DB_USABLE]
    sub x10, x9, #12
    lsl x11, x10, #6
    lsl x12, x10, #5
    mov x13, #255
    udiv x11, x11, x13
    sub x11, x11, #23               // the most that stays in the page, for an index
    udiv x12, x12, x13
    sub x12, x12, #23               // the least
    cmp w28, #0x0d
    b.ne 24f
    sub x11, x9, #35
24: cmp x0, x11
    b.ls 20b
    sub x13, x9, #4                 // in an overflow page
    sub x14, x0, x12
    udiv x15, x14, x13
    msub x15, x15, x13, x14
    add x15, x15, x12
    cmp x15, x11
    csel x15, x15, x12, ls          // what stays here
    sub x14, x0, x15
    add x14, x14, x13
    sub x14, x14, #1
    udiv x14, x14, x13
    str x14, [sp, #144]
    add x9, x1, x15
    cmp x9, x1
    b.lo 90f
    add x10, x9, #4
    ldr x11, [sp, #136]
    cmp x10, x11
    b.hi 90f
    ldr w0, [x9]
25: rev w0, w0                      // its next overflow page
    ldr x9, [sp, #144]
    cbz x0, 26f
    cbz x9, 90f
    sub x9, x9, #1
    str x9, [sp, #144]
    str x0, [sp, #128]
    bl L_pt_take
    cbz x0, 90f
    mov x0, x19
    ldr x1, [sp, #128]
    bl SYM(db_page)
    cbz x0, 90f
    ldr w0, [x0]
    b 25b
26: cbnz x9, 90f
    b 20b

50: ldr x9, [sp, #152]
    cbz x9, 501f
    mov x0, x21
    b 98f
501:
    mov x0, x19                     // the free ones
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 90f
    ldr w28, [x0, #32]
    rev w28, w28
    ldr w9, [x0, #36]
    rev w9, w9
    str x9, [sp, #128]
    mov x23, x24
51: cbz w28, 55f
    mov w0, w28
    bl L_pt_take
    cbz x0, 90f
    mov x0, x19
    mov w1, w28
    bl SYM(db_page)
    cbz x0, 90f
    ldr w28, [x0]
    rev w28, w28
    ldr w26, [x0, #4]
    rev w26, w26
    ldr x9, [x19, #DB_USABLE]
    lsr x9, x9, #2
    sub x9, x9, #2
    cmp x26, x9
    b.hi 90f
    add x25, x0, #8
52: cbz x26, 51b
    sub x26, x26, #1
    ldr w0, [x25], #4
    rev w0, w0
    bl L_pt_take
    cbz x0, 90f
    b 52b
55: sub x23, x24, x23
    ldr x9, [sp, #128]
    mov x26, #CPF_ABOVE
    mov x10, #CPF_BELOW
    cmp x9, x23
    csel x26, x10, x26, lo
    csel x26, xzr, x26, eq
    ldr x9, [x19, #DB_PAGE_SIZE]    // the page with the bytes that are only locked is in nothing
    mov x0, #0x40000000
    udiv x0, x0, x9
    add x0, x0, #1
    cmp x0, x20
    b.hi 56f
    bl L_pt_take
    cbz x0, 90f
56: orr x9, x26, #CPF_ORPHANED
    cmp x24, x20
    csel x26, x26, x9, eq
    mov x0, #1
    cbz x26, 98f
    mov x0, x19                     // what the head says about its length has to be true, too
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 90f
    ldr w9, [x0, #28]
    rev w9, w9
    cmp x9, x20
    b.ne 90f
    ADDR x9, SYM(g_copy_faults)
    str x26, [x9]
90: mov x0, #0
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// ============================================================================
// User-added index validation (store.rt::is_added_index, WITNESS) and alias helpers
// ============================================================================

// L_is_ident(x0=p, x1=n) -> 1 if [a-z][a-z0-9_]*, else 0.
.p2align 2
L_is_ident:
    cbz x1, 9f
    ldrb w9, [x0]
    sub w9, w9, #'a'
    cmp w9, #26
    b.hs 9f
    mov x10, #1
1:  cmp x10, x1
    b.hs 8f
    ldrb w9, [x0, x10]
    sub w11, w9, #'a'
    cmp w11, #26
    b.lo 2f
    sub w11, w9, #'0'
    cmp w11, #10
    b.lo 2f
    cmp w9, #'_'
    b.ne 9f
2:  add x10, x10, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// L_is_digits(x0=p, x1=n) -> 1 if [0-9]+, else 0.
.p2align 2
L_is_digits:
    cbz x1, 9f
    mov x10, #0
1:  cmp x10, x1
    b.hs 8f
    ldrb w9, [x0, x10]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 9f
    add x10, x10, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// L_is_sql_word(x0=p, x1=n) -> 1 if in store.rt WORDS[58], else 0.
.p2align 2
L_is_sql_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, L_sql_words
1:  ldrb w22, [x21], #1
    cbz w22, 9f
    cmp x22, x20
    b.ne 2f
    mov x0, x19
    mov x1, x21
    mov x2, x20
    bl L_mem_eq
    cbnz x0, 8f
2:  add x21, x21, x22
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// L_is_foreign(x0=DB_VAL vals[5]) -> 1 if this row of the schema has nothing to do with br's tables: a table, a view or an index of another
// program. Else 0, also for each trigger: with one, `br` refuses to write
.p2align 2
L_is_foreign:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #(2*DV_SIZE + DV_PTR)]
    mov x2, #0
    bl SYM(newdb_own_row)
    cbnz x0, 8f
    ldp x9, x2, [x19, #DV_PTR]
    ldr x10, [x19, #(3*DV_SIZE + DV_INT)]
    ldrb w9, [x9]
    cmp x2, #4
    b.eq 1f
    cmp x2, #5
    b.ne 8f
    cmp w9, #'i'
    b.eq 2f
    cmp w9, #'t'
    b.ne 8f
    cbnz x10, 7f
    ldr x9, [x19, #(4*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x2, [x19, #(4*DV_SIZE + DV_PTR)]
    mov x9, #L_s_virtual_len
    cmp x2, x9
    b.lo 8f
    ADDR x1, L_s_virtual
    mov x2, #L_s_virtual_len
    bl L_mem_eq
    b 9f
1:  cmp w9, #'v'
    b.ne 8f
    cbz x10, 7f
    b 8f
2:  cbz x10, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// L_is_added_index(x0=DB_VAL vals[5]) -> 1 if plain CREATE INDEX name ON tbl(col,...), else 0.
.p2align 2
L_is_added_index:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    // col0 == "index"
    ldr x9, [x19, #(0*DV_SIZE + DV_LEN)]
    cmp x9, #5
    b.ne 9f
    ldr x0, [x19, #(0*DV_SIZE + DV_PTR)]
    ADDR x1, L_s_index
    mov x2, #5
    bl L_mem_eq
    cbz x0, 9f
    // col1 (name): is_ident && !is_sql_word
    ldp x20, x21, [x19, #(1*DV_SIZE + DV_PTR)]
    mov x0, x20
    mov x1, x21
    bl L_is_ident
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    bl L_is_sql_word
    cbnz x0, 9f
    // col4 (sql): non-empty TEXT
    ldr x9, [x19, #(4*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x22, x23, [x19, #(4*DV_SIZE + DV_PTR)]  // sql_p, sql_n
    ldp x24, x25, [x19, #(2*DV_SIZE + DV_PTR)]  // tbl_p, tbl_n
    // Need sql_n >= 13 + name_n + 4 + tbl_n + 2
    add x9, x21, x25
    add x9, x9, #19
    cmp x23, x9
    b.lo 9f
    // Starts with "CREATE INDEX "
    mov x0, x22
    ADDR x1, L_s_create_idx
    mov x2, #13
    bl L_mem_eq
    cbz x0, 9f
    add x26, x22, #13
    // Followed by name
    mov x0, x26
    mov x1, x20
    mov x2, x21
    bl L_mem_eq
    cbz x0, 9f
    add x26, x26, x21
    // Followed by " ON " or " on "
    mov x0, x26
    ADDR x1, L_s_on_up
    mov x2, #4
    bl L_mem_eq
    cbnz x0, 1f
    mov x0, x26
    ADDR x1, L_s_on_lo
    mov x2, #4
    bl L_mem_eq
    cbz x0, 9f
1:  add x26, x26, #4
    // Followed by tbl_name
    mov x0, x26
    mov x1, x24
    mov x2, x25
    bl L_mem_eq
    cbz x0, 9f
    add x26, x26, x25
    // Followed by '(' and ends with ')'
    ldrb w9, [x26], #1
    cmp w9, #'('
    b.ne 9f
    add x24, x22, x23               // sql_end
    sub x24, x24, #1
    ldrb w9, [x24]
    cmp w9, #')'
    b.ne 9f
    // Split [x26 .. x24) on ',', each trimmed part must be is_ident || is_digits
2:  mov x20, x26                    // part start
3:  cmp x26, x24
    b.hs 4f
    ldrb w9, [x26]
    cmp w9, #','
    b.eq 4f
    add x26, x26, #1
    b 3b
4:  mov x21, x26                    // part end
    // trim leading ASCII whitespace (0x20, 0x09, 0x0a, 0x0c, 0x0d)
5:  cmp x20, x21
    b.hs 9f                         // empty column -> invalid
    ldrb w9, [x20]
    cmp w9, #0x20
    b.eq 51f
    cmp w9, #0x09
    b.eq 51f
    cmp w9, #0x0a
    b.eq 51f
    cmp w9, #0x0c
    b.eq 51f
    cmp w9, #0x0d
    b.ne 6f
51: add x20, x20, #1
    b 5b
6:  // trim trailing ASCII whitespace
    cmp x21, x20
    b.ls 9f
    ldrb w9, [x21, #-1]
    cmp w9, #0x20
    b.eq 61f
    cmp w9, #0x09
    b.eq 61f
    cmp w9, #0x0a
    b.eq 61f
    cmp w9, #0x0c
    b.eq 61f
    cmp w9, #0x0d
    b.ne 7f
61: sub x21, x21, #1
    b 6b
7:  mov x0, x20
    sub x1, x21, x20
    bl L_is_ident
    cbnz x0, 75f
    mov x0, x20
    sub x1, x21, x20
    bl L_is_digits
    cbz x0, 9f
75: cmp x26, x24
    b.hs 8f
    add x26, x26, #1                // skip ','
    b 2b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// L_added_tbl_flags(x0=tbl_p, x1=tbl_n, x2=sql_p, x3=sql_n) -> bit0=flush-unsafe, bit1=add-unsafe.
.p2align 2
L_added_tbl_flags:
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
    // Flush-unsafe (bit 0) AND add-unsafe (bit 1): metadata, dirty_issues
    ADDR x2, L_nm_metadata
    mov x3, #L_nm_metadata_len
    bl L_str_eq_lit
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, L_nm_dirty
    mov x3, #L_nm_dirty_len
    bl L_str_eq_lit
    cbz x0, 2f
1:  orr x23, x23, #3
    b 8f
2:  // Flush-unsafe only (bit 0): export_hashes
    mov x0, x19
    mov x1, x20
    ADDR x2, L_s_export_hashes
    mov x3, #13
    bl L_str_eq_lit
    cbz x0, 3f
    orr x23, x23, #1
    b 8f
3:  // Add-unsafe only (bit 1): comments, events, sqlite_sequence
    mov x0, x19
    mov x1, x20
    ADDR x2, L_nm_comments
    mov x3, #L_nm_comments_len
    bl L_str_eq_lit
    cbnz x0, 35f
    mov x0, x19
    mov x1, x20
    ADDR x2, L_nm_events
    mov x3, #L_nm_events_len
    bl L_str_eq_lit
    cbnz x0, 35f
    mov x0, x19
    mov x1, x20
    ADDR x2, L_nm_sequence
    mov x3, #L_nm_sequence_len
    bl L_str_eq_lit
    cbz x0, 4f
35: orr x23, x23, #2
    b 8f
4:  // issues: add-unsafe iff sql mentions "updated_at" (comments add only updates issues.updated_at in place)
    mov x0, x19
    mov x1, x20
    ADDR x2, L_nm_issues
    mov x3, #L_nm_issues_len
    bl L_str_eq_lit
    cbz x0, 8f
    cmp x22, #10
    b.lo 8f
    sub x19, x22, #10
    mov x20, #0
41: cmp x20, x19
    b.hi 8f
    add x0, x21, x20
    ADDR x1, L_s_updated_at
    mov x2, #10
    bl L_mem_eq
    cbz x0, 42f
    orr x23, x23, #2
    b 8f
42: add x20, x20, #1
    b 41b
8:  mov x0, x23
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// L_has_any_cb(row, ctx) -> NOT_MINE (verifies index is empty during tree_walk)
.p2align 2
L_has_any_cb:
    mov x0, #NOT_MINE
    ret

// L_witness_cb(x0=DB_ROW*, x1=ctx { STR exp; u64 seen; }) -> 0 or NOT_MINE
.p2align 2
L_witness_cb:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..79] = DB_VAL[2]
    mov x19, x0
    mov x20, x1
    add x1, sp, #32
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ADDR x2, L_s_witness_key
    mov x3, #25
    bl L_str_eq_lit
    cbz x0, 8f
    ldr x9, [x20, #16]
    cbnz x9, 9f                     // duplicate witness key
    ldr x9, [sp, #(32 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(32 + DV_SIZE + DV_PTR)]
    ldp x2, x3, [x20, #0]
    cmp x1, x3
    b.ne 9f
    mov x1, x2
    mov x2, x3
    bl L_mem_eq
    cbz x0, 9f
    mov x9, #1
    str x9, [x20, #16]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t db_witness_fits(const DB *db): 0 if the database's own word for its schema names the cookie of its header, else NOT_MINE. Behind a WAL that
// got lost it may not. br writes it anew where it opens a tracker for everything (another one that a route names, init --force), and not for a read of its own
FN(db_witness_fits)
    b L_check_witness
END(db_witness_fits)

// L_check_witness(x0=DB *db) -> 0 if metadata['runtime_schema_witness_v1'] == WITNESS + cookie, else NOT_MINE.
.p2align 2
L_check_witness:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..159]  = expected witness string buffer (128 bytes)
    // [sp, #160..183] = ctx { STR exp; u64 seen; }
    mov x19, x0
    add x0, sp, #32
    ADDR x1, L_s_witness_pfx
    mov x2, #88                     // L_s_witness_pfx_len
    bl L_memcpy
    // Format u32 schema_cookie as decimal behind prefix
    add x20, sp, #(32 + 88)
    ldr w9, [x19, #DB_SCHEMA_COOKIE]
    mov x10, #0                     // digit count
    add x11, sp, #144               // temp reversed digits
1:  mov w12, #10
    udiv w13, w9, w12
    msub w14, w13, w12, w9
    add w14, w14, #'0'
    strb w14, [x11, x10]
    add x10, x10, #1
    mov w9, w13
    cbnz w9, 1b
2:  sub x10, x10, #1
    ldrb w14, [x11, x10]
    strb w14, [x20], #1
    cbnz x10, 2b
    add x9, sp, #32
    sub x10, x20, x9                // total len
    stp x9, x10, [sp, #160]
    str xzr, [sp, #176]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, L_witness_cb
    add x3, sp, #160
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr x9, [sp, #176]
    cmp x9, #1
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// ============================================================================
// Constants and Tables
// ============================================================================
RODATA
.p2align 3
L_sqlite_magic:
    .ascii "SQLite format 3\0"

L_checked_roots:
    .hword DB_ROOT_ISSUES, DB_ROOT_LABELS, DB_ROOT_DEPS, DB_ROOT_COMMENTS, DB_ROOT_METADATA, DB_ROOT_DIRTY, 0
L_w_unique:  .ascii "UNIQUE"
L_w_primary: .ascii "PRIMARY KEY"
L_w_integer: .ascii "INTEGER "
L_s_trigger: .ascii "trigger"
L_s_index:   .ascii "index"
TEXT_LIT L_s_virtual, "CREATE VIRTUAL TABLE "
L_odd_words: .asciz "withoutvirtual"
L_s_create_idx: .ascii "CREATE INDEX "
L_s_on_up:   .ascii " ON "
L_s_on_lo:   .ascii " on "
L_s_export_hashes: .ascii "export_hashes"
L_s_fast_witness: .ascii "jsonl_fast_witness"
L_s_updated_at: .ascii "updated_at"
L_s_witness_key: .ascii "runtime_schema_witness_v1"
TEXT_LIT L_s_witness_pfx, "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-"
L_sql_words:
    .byte 3; .ascii "add"
    .byte 3; .ascii "all"
    .byte 5; .ascii "alter"
    .byte 3; .ascii "and"
    .byte 2; .ascii "as"
    .byte 13; .ascii "autoincrement"
    .byte 7; .ascii "between"
    .byte 4; .ascii "case"
    .byte 5; .ascii "check"
    .byte 7; .ascii "collate"
    .byte 6; .ascii "commit"
    .byte 10; .ascii "constraint"
    .byte 6; .ascii "create"
    .byte 7; .ascii "default"
    .byte 10; .ascii "deferrable"
    .byte 6; .ascii "delete"
    .byte 8; .ascii "distinct"
    .byte 4; .ascii "drop"
    .byte 4; .ascii "else"
    .byte 6; .ascii "escape"
    .byte 6; .ascii "except"
    .byte 6; .ascii "exists"
    .byte 7; .ascii "foreign"
    .byte 4; .ascii "from"
    .byte 5; .ascii "group"
    .byte 6; .ascii "having"
    .byte 2; .ascii "in"
    .byte 5; .ascii "index"
    .byte 6; .ascii "insert"
    .byte 9; .ascii "intersect"
    .byte 4; .ascii "into"
    .byte 2; .ascii "is"
    .byte 6; .ascii "isnull"
    .byte 4; .ascii "join"
    .byte 5; .ascii "limit"
    .byte 3; .ascii "not"
    .byte 7; .ascii "nothing"
    .byte 7; .ascii "notnull"
    .byte 4; .ascii "null"
    .byte 2; .ascii "on"
    .byte 2; .ascii "or"
    .byte 5; .ascii "order"
    .byte 7; .ascii "primary"
    .byte 10; .ascii "references"
    .byte 9; .ascii "returning"
    .byte 6; .ascii "select"
    .byte 3; .ascii "set"
    .byte 5; .ascii "table"
    .byte 4; .ascii "then"
    .byte 2; .ascii "to"
    .byte 11; .ascii "transaction"
    .byte 5; .ascii "union"
    .byte 6; .ascii "unique"
    .byte 6; .ascii "update"
    .byte 5; .ascii "using"
    .byte 6; .ascii "values"
    .byte 4; .ascii "when"
    .byte 5; .ascii "where"
    .byte 0
L_env_db:  .asciz "FSQLITE_TRUSTED_UNIX_DATABASE="
L_env_gid: .asciz "FSQLITE_TRUSTED_UNIX_GID="


// 164 more, of schemas older than 13 (store.rt OLD_ROWS)
.p2align 3
L_old_rows:
    .quad 0x023d5b9c27dda009, 0x05935c0003086335, 0x0a2ec10af71d3099, 0x0a7f65002b35a5a7
    .quad 0x0c7ee12d7de6cf7e, 0x0d6585cacac246c9, 0x0d661aef438ec0d3, 0x0d666e5363bdb353
    .quad 0x136dbb10823d91e1, 0x13d5c687076ac242, 0x141f90b1bf7b5970, 0x17439805a24caded
    .quad 0x1865966264825016, 0x1a3916c7b067e8c4, 0x1d50c6157eb5a4db, 0x1ddb5d8ad1b6cee4
    .quad 0x1e85cbccf740d331, 0x1fc016852b768d56, 0x20eae4453c4c60ff, 0x234bbd2345812a53
    .quad 0x2521bbaccd1276c4, 0x28e8e5ad2b8729d4, 0x299eb194087dd3c0, 0x2e3fc064eb988692
    .quad 0x3492abe80f789d92, 0x349b64493f32af5d, 0x36185bbf84f4daaf, 0x369732c7247908e3
    .quad 0x382d7f2217260ec8, 0x3862b5cf6d325c0c, 0x41245389ac2ed726, 0x41b4675b7fb58f24
    .quad 0x43910fd5d0dae651, 0x45f08afd6bab377b, 0x464355671510ca18, 0x46c97efc9e050bdb
    .quad 0x47aa4b829440b2a4, 0x48c2415258868af7, 0x48ee81c7062c6cd6, 0x4963d61805bc6f09
    .quad 0x49ef00c1d320d444, 0x4b6fd97b738c2c0d, 0x4d26a9b708c4aec5, 0x4d30eddee52f53f4
    .quad 0x4d828b7f32f75318, 0x4f1f759420111009, 0x4f637a6e79b58dfb, 0x4ff270552454d105
    .quad 0x51aa82cd556ab2ed, 0x5465e00892b6147b, 0x55797301aa089f93, 0x59399c0d386527be
    .quad 0x5aeeda1736d2e1ac, 0x5bd58f7230f237cc, 0x5d204a58a174619e, 0x5d2c5b85fd12e8e3
    .quad 0x5d769033866c6eee, 0x61519ac2b318135e, 0x62e8d10cdc5dbcaf, 0x63857b67bca0df97
    .quad 0x63bfcdbd3cdc4cf4, 0x6403fc78bf8c7019, 0x64efd5b71869bac3, 0x6756234aa71c6641
    .quad 0x692a198f035084a7, 0x69eecae66b39868d, 0x6ef2ce6c92f29e70, 0x6f2ecb7e6267c52f
    .quad 0x6fe49908171be870, 0x7320cb5c5b4ed612, 0x73475b46be0b562e, 0x74503b7c68de4f09
    .quad 0x761e297d6c6a19ec, 0x76697aa870ede423, 0x76f85df2d039fd2b, 0x7843c8c579369826
    .quad 0x7f000d3063d30408, 0x81106743462f2804, 0x85c704ad85491cd5, 0x86b98f70ad606b35
    .quad 0x86e45314b877772a, 0x89d03b967623a2c3, 0x89ddbfae51850d94, 0x8a08673655e26e64
    .quad 0x8ac79221e909a56a, 0x8b9fd4899a72562c, 0x8e54fce6f5f5d645, 0x8e616f13e1efc536
    .quad 0x90bda13f86f078c8, 0x9151a59b60779444, 0x919513be203b216e, 0x9398f135bd9a1c40
    .quad 0x93e2131251c46547, 0x968d4fd0cac5e01a, 0x98395d39245086fa, 0x9bdde59eea93ade6
    .quad 0x9c32dd04b98bfe14, 0x9c49fab9712236f8, 0x9ea699e16de31e3e, 0x9edb4887617ec0d8
    .quad 0x9f5961bf06194ced, 0x9faf8f3d6dd66815, 0xa11843170c003717, 0xa48921ad929209d8
    .quad 0xa4b39148426ca8f5, 0xa4d44ee76f7a7ed4, 0xa4f0e3aa850a8520, 0xa7fdfe33c3b33e9c
    .quad 0xac2b683be3536aef, 0xadabc155aa233405, 0xae393313e95f3d74, 0xaeb8f2a0c784e7ab
    .quad 0xaf7a43b54de5d618, 0xafdd7d4303efc311, 0xb0e75fcd8ac2b9bc, 0xb3ad72fade6423fd
    .quad 0xb45aee889448d502, 0xb4e905f8c6faeb5a, 0xb630c681d4571c78, 0xb6af4a3c55eab11b
    .quad 0xb7d3dfab64790592, 0xb81253d2547c9f8b, 0xb9f8c2f572ca40ef, 0xbae67118c6e11be9
    .quad 0xbb2b558828c420bb, 0xbbde2f34ab16cd4d, 0xbcc41aabbfee2196, 0xbdf965fe8c790759
    .quad 0xbf5c62e569f18e88, 0xc0f2625e640956ea, 0xc112a75a8b29d5f0, 0xc68e14230f9302e5
    .quad 0xc6cfa3ba940f5ebd, 0xc6e6c5d918cd6f43, 0xc766dce6ae335bbe, 0xc78d91c665335bb5
    .quad 0xc8507baf8d3f5670, 0xc8bd2327e51305f2, 0xcac7ddef8ade410b, 0xcba0131852e411fc
    .quad 0xce3a8a4a3cfec465, 0xcf5bd1831408c524, 0xd32602a0fba7ff81, 0xd50b5cf2ee9b65bb
    .quad 0xd6694c33110974b1, 0xd6e6c89d2155c918, 0xda980b2239c08681, 0xdaa805f31d1bdfa0
    .quad 0xdb0148822bdec8bc, 0xde507e71851addfa, 0xde8ed41917515486, 0xdebe06f7356295bc
    .quad 0xdef74b39557b5835, 0xe17c1a7d75dc38eb, 0xe2e3fd6bfd717536, 0xe61969c85684538c
    .quad 0xe649d7e9966e625c, 0xe68c49e4d309ae8a, 0xed4d70403575e09a, 0xeda332bbf6c8ec48
    .quad 0xeec8b6cd87c848bd, 0xf1f72e4c3c035af8, 0xf22a84830300f7da, 0xfe9d3399df17a1d0
// The same of br's statements as L_canon has them; `issues` also with the brackets that the engine puts into its checks
.p2align 3
L_canon_rows:
    .quad 0x015e7d457f6e41c7, 0x016a1a36861db805, 0x02f7eb3773bd68d4, 0x053ab7c6a4aa3a3b
    .quad 0x0d35f9c7c328b11d, 0x116214cab7f9e22d, 0x1585747f0b836f99, 0x165b9b3ea6dc1e06
    .quad 0x18da714de7c38a91, 0x1a978b54c7f4dd57, 0x1f00619566f52744, 0x257d05c52de99963
    .quad 0x285cd78c59fbc19e, 0x2dbf6008061954cf, 0x305c04792463aef4, 0x31b3979090435983
    .quad 0x3312d152d575713c, 0x36a2c80c0476005d, 0x390b62a2a48b9076, 0x3fc00dfa3db32c65
    .quad 0x480a16d0e43618d9, 0x4ae944467e65ed2a, 0x4b555fa8207695ea, 0x50a813818f4f8fdf
    .quad 0x511a603f0bffb199, 0x5584b2bed1a86853, 0x6a52ed083c65dc43, 0x6a73ab0ec614a358
    .quad 0x6cd5e049b6c60571, 0x794e4d7f76b09bfd, 0x7d0427ef7e84deba, 0x7d4da7fe0c46616c
    .quad 0x7e08e99a75d67c21, 0x83eb1c96d9acdcf3, 0x842ef636b94a522e, 0x85641fcc482fd006
    .quad 0x97e8340c4706efeb, 0x990906b55b3aa6bc, 0xa5318d28910b32dc, 0xa5b1f7efa5e510de
    .quad 0xa9c711d2de06f0ca, 0xad05800eabde7c22, 0xb02ee4eb4b377d8b, 0xb0ed940de8767f9f
    .quad 0xb3ecbdb1331f93ab, 0xb77f54c663d2b684, 0xbac9369b23c8cdb2, 0xc28ba3f482016b83
    .quad 0xc8fd2176761d6ee7, 0xc96fc930467a8dbd, 0xd038d835d315af29, 0xd4ba8036d70f2466
    .quad 0xd56701c0f3b9b096, 0xd758131b5e66fd6d, 0xd7d86c9d1a51efd8, 0xd7f557c2c15bbf4a
    .quad 0xdace9e87c76810b6, 0xdd9bbe3ea8d2f86b, 0xea8407ce60605656, 0xeb7c98081525cafe
    .quad 0xf171912660e3fe84, 0xf6d7c14dcc2404b3, 0xfa498ee4e2373f63, 0xfcbc6aadad98a119
// 1 for a letter, a figure or _
L_canon_word:
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0
    .byte 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1
    .byte 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
L_canon_if:
    .ascii "IF NOT EXISTS "
// All 165 sorted 64-bit SHA-256 prefixes of br 0.7.6 schema rows (store.rt OWN_ROWS)
.p2align 3
L_own_rows:
    .quad 0x02d3e160b6b59910, 0x076536f7589e2df2, 0x08d0df0d216f5e15, 0x09b3b5f33ffb3aa1
    .quad 0x0bbef87ad5d4f58d, 0x0d2201fae7fbf252, 0x0dae94744109de08, 0x0f7e3b56b3b48605
    .quad 0x1032218ccb6d900f, 0x117707622e95cb9f, 0x14c796e7b7cfeeff, 0x14f5ce1ff0081ce1
    .quad 0x166c189ae7d1e5b0, 0x16b7830bff8b09d9, 0x19f7f15eb3ea31b9, 0x1c5b395bad4d1651
    .quad 0x21252f3e33aee3ec, 0x21326da3c405f345, 0x22c9ff5e2763044f, 0x2393e75b78574657
    .quad 0x29234d88984a9ad0, 0x2a799049bebcceb8, 0x2a8cd42abace8caa, 0x2ab40b03ec611a7a
    .quad 0x2b0f544aab586d31, 0x2b334d8a26458e16, 0x2e24944442f3d711, 0x2fecb3609efe3828
    .quad 0x315bd799947bc9c9, 0x3196afa63d263f4c, 0x3750e4752d02121d, 0x39640d5e4275182a
    .quad 0x3a3ebb7cdfaf0366, 0x3a946ba1eb2ac43f, 0x3bd6c56c5b9090c0, 0x3c1f31e62354a22b
    .quad 0x3c2b8228bdbfd11e, 0x3ec5c5dede107bd4, 0x400b856e88794b9e, 0x432fa4826369b7e1
    .quad 0x44ee3f580c51b98c, 0x46934d7510cd2781, 0x491a0dc394723c16, 0x494dc8c0cc63fbd2
    .quad 0x49a487c31bf8285a, 0x49bd1c0b0c1304af, 0x4a9bf9c2d45baa0b, 0x4c83c40e31254b2b
    .quad 0x4e46be3648de2539, 0x4eeedb073e74eb54, 0x4eef34e9443356c7, 0x4f64e9204165221b
    .quad 0x501117d7b9c1a6d2, 0x5011d568440b4bdc, 0x5021fae752ae7ddd, 0x5072a14bb59fc4f7
    .quad 0x542dc82156ad51d5, 0x55957f55859d38e9, 0x568b2a11382f4c94, 0x59a375ff2c9197e0
    .quad 0x5c1cc4d99da6bb04, 0x5cb77b7790088faa, 0x60441115447ab2ea, 0x61b09cb0bcc50b5f
    .quad 0x61d6af8a993398bd, 0x623d6b4f0eda99e0, 0x62417268050d02bf, 0x633c6b305ac99c9c
    .quad 0x6676c2aa1a8a5cee, 0x689406a6e3dd6ba8, 0x6897db3e52ab1568, 0x6a603afd2a5e1d0d
    .quad 0x6b3d5047a0e76d23, 0x6f60648fdcded1c8, 0x718da11eb078dc6e, 0x76141740c91da0f3
    .quad 0x7661146032348d2f, 0x768e662bdf9c2d7c, 0x78bf519119302727, 0x78e4a6949b9b1436
    .quad 0x7a0133c3945fdabe, 0x7a8fc71fdaf88d18, 0x7aa2091f0b624e5c, 0x7c7352d89e8a5b85
    .quad 0x7e4bc7ba62a2d679, 0x7f97b40c650ec19b, 0x80266603187040f3, 0x809a59017ecb8073
    .quad 0x8426b20e1d6ba26f, 0x87a7c529aea247be, 0x87d704b3520050c6, 0x8a5a04b3e204c60d
    .quad 0x8d2cbd5bd8b8eb24, 0x8d42b50741725c3f, 0x94a45c3eb850aa24, 0x99b629a01d35352e
    .quad 0x9b6cfd9d9467ba06, 0x9bd94af191d33488, 0x9cf04d114b24d066, 0x9db781ad3cc9bba3
    .quad 0xa0095140767ba453, 0xa035edd15a7f7dfc, 0xa2e440485f271843, 0xa437d2fdb60d4c7e
    .quad 0xa4b8745e79951d5f, 0xa57c9579e3f8cc3a, 0xa67bcd9988052148, 0xa719a6fc629c3a60
    .quad 0xaa843a34b01666fc, 0xaa904d09af12bb9e, 0xaf593763fb7f208b, 0xb061e755a3e12dd1
    .quad 0xb64a0710a0583574, 0xb852cbaeccdadf69, 0xb9d6e9ace1469c1b, 0xba3126f95bb8374a
    .quad 0xbc61fc78c73adbdf, 0xbf468c77a2d28ff5, 0xc0c9a2d9cd1239a7, 0xc2894cc35690738a
    .quad 0xc42bd14a21d4c69f, 0xc69c40c4b48d1652, 0xc6d748062d0b61c7, 0xc8d337deefbdf11c
    .quad 0xc934aade2dafb749, 0xcb3290b1ed286959, 0xcbf82e30873c67bd, 0xcc387827462097fe
    .quad 0xce3a714a827f4024, 0xcf06b55627c35d68, 0xcf67beb14c54e3b7, 0xcfa1d31de798da43
    .quad 0xd0f2f71d83f3b4ec, 0xd1dc96822342eff3, 0xd1f16bba4831bbc9, 0xd2b09efad3ddccb3
    .quad 0xd356aa27c1e04217, 0xd47a621c3afeae5c, 0xd632f2dae6ba0edd, 0xd8146736109d1826
    .quad 0xda51c9fad251ea75, 0xde9bcccb799c398f, 0xdfca425cbbb43cf6, 0xe2bbe61ca8ccba5b
    .quad 0xe47d99f4caa0d3d9, 0xe7191efccbf0628e, 0xe735caf4164dfa6f, 0xe7df8bb89ffff649
    .quad 0xea9bddc58b6bab2f, 0xecb09d545ed49d9d, 0xed2a4e25f7390e6c, 0xed616c3fd6784b37
    .quad 0xed94b882d484bd67, 0xef51dbe5e1ca23ad, 0xf0910e482e6a0122, 0xf1adb7f70f75afbe
    .quad 0xf3c78036e1f29d94, 0xf72529cd346c736d, 0xf780815fd1ae291a, 0xf79b672d6c2c90d8
    .quad 0xf851f4ad214b6f47, 0xfa9fab2f1d6302ae, 0xfdaa440021baf056, 0xfdae4daf2c546ba9
    .quad 0xfde82b12c284ad85

// Tracked schema object names
TEXT_LIT L_nm_issues,           "issues"
TEXT_LIT L_nm_labels,           "labels"
TEXT_LIT L_nm_deps,             "dependencies"
TEXT_LIT L_nm_comments,         "comments"
TEXT_LIT L_nm_metadata,         "metadata"
TEXT_LIT L_nm_dirty,            "dirty_issues"
TEXT_LIT L_nm_config,           "config"
TEXT_LIT L_nm_blocked,          "blocked_issues_cache"
TEXT_LIT L_nm_sequence,         "sqlite_sequence"
TEXT_LIT L_nm_close_meta,       "close_metadata"
TEXT_LIT L_nm_events,           "events"
TEXT_LIT L_nm_child_counters,   "child_counters"
TEXT_LIT L_nm_idx_issues_id,    "sqlite_autoindex_issues_1"
TEXT_LIT L_nm_idx_issues_st,    "idx_issues_status"
TEXT_LIT L_nm_idx_issues_pr,    "idx_issues_priority"
TEXT_LIT L_nm_idx_issues_ty,    "idx_issues_issue_type"
TEXT_LIT L_nm_idx_issues_as,    "idx_issues_assignee"
TEXT_LIT L_nm_idx_issues_rd,    "idx_issues_ready"
TEXT_LIT L_nm_idx_issues_ac,    "idx_issues_list_active_order"
TEXT_LIT L_nm_idx_labels_au,    "sqlite_autoindex_labels_1"
TEXT_LIT L_nm_idx_labels_is,    "idx_labels_issue"
TEXT_LIT L_nm_idx_labels_la,    "idx_labels_label"
TEXT_LIT L_nm_idx_deps_au,      "sqlite_autoindex_dependencies_1"
TEXT_LIT L_nm_idx_deps_is,      "idx_dependencies_issue"
TEXT_LIT L_nm_idx_deps_tg,      "idx_dependencies_depends_on"
TEXT_LIT L_nm_idx_deps_bl,      "idx_dependencies_blocking"
TEXT_LIT L_nm_idx_deps_ty,      "idx_dependencies_type"
TEXT_LIT L_nm_idx_deps_tt,      "idx_dependencies_depends_on_type"
TEXT_LIT L_nm_idx_comm_is,      "idx_comments_issue"
TEXT_LIT L_nm_idx_comm_dt,      "idx_comments_created_at"
TEXT_LIT L_nm_idx_meta_ky,      "idx_metadata_key"
TEXT_LIT L_nm_idx_dirty_au,     "sqlite_autoindex_dirty_issues_1"
TEXT_LIT L_nm_idx_dirty_mk,     "idx_dirty_issues_marked_at"
TEXT_LIT L_nm_idx_cfg_ky,       "idx_config_key"
TEXT_LIT L_nm_idx_blk_au,       "sqlite_autoindex_blocked_issues_cache_1"

RELRO
.p2align 3
.macro SCHEMA_ENT lbl, kind, off
    .quad \lbl
    .quad \lbl\()_len
    .long \kind
    .long \off
.endm
L_tracked_schema:
    SCHEMA_ENT L_nm_issues,         0, DB_ROOT_ISSUES
    SCHEMA_ENT L_nm_labels,         0, DB_ROOT_LABELS
    SCHEMA_ENT L_nm_deps,           0, DB_ROOT_DEPS
    SCHEMA_ENT L_nm_comments,       0, DB_ROOT_COMMENTS
    SCHEMA_ENT L_nm_metadata,       0, DB_ROOT_METADATA
    SCHEMA_ENT L_nm_dirty,          0, DB_ROOT_DIRTY
    SCHEMA_ENT L_nm_config,         0, DB_ROOT_CONFIG
    SCHEMA_ENT L_nm_blocked,        0, DB_ROOT_BLOCKED
    SCHEMA_ENT L_nm_sequence,       0, DB_ROOT_SEQUENCE
    SCHEMA_ENT L_nm_close_meta,     0, DB_ROOT_CLOSE_META
    SCHEMA_ENT L_nm_events,         0, DB_ROOT_EVENTS
    SCHEMA_ENT L_nm_child_counters, 0, DB_ROOT_CHILD_COUNTERS
    SCHEMA_ENT L_nm_idx_issues_id,  1, DB_ROOT_IDX_ISSUES_ID
    SCHEMA_ENT L_nm_idx_issues_st,  1, DB_ROOT_IDX_ISSUES_STATUS
    SCHEMA_ENT L_nm_idx_issues_pr,  1, DB_ROOT_IDX_ISSUES_PRIORITY
    SCHEMA_ENT L_nm_idx_issues_ty,  1, DB_ROOT_IDX_ISSUES_TYPE
    SCHEMA_ENT L_nm_idx_issues_as,  1, DB_ROOT_IDX_ISSUES_ASSIGNEE
    SCHEMA_ENT L_nm_idx_issues_rd,  1, DB_ROOT_IDX_ISSUES_READY
    SCHEMA_ENT L_nm_idx_issues_ac,  1, DB_ROOT_IDX_ISSUES_ACTIVE
    SCHEMA_ENT L_nm_idx_labels_au,  1, DB_ROOT_IDX_LABELS_AUTO
    SCHEMA_ENT L_nm_idx_labels_is,  1, DB_ROOT_IDX_LABELS_ISSUE
    SCHEMA_ENT L_nm_idx_labels_la,  1, DB_ROOT_IDX_LABELS_LABEL
    SCHEMA_ENT L_nm_idx_deps_au,    1, DB_ROOT_IDX_DEPS_AUTO
    SCHEMA_ENT L_nm_idx_deps_is,    1, DB_ROOT_IDX_DEPS_ISSUE
    SCHEMA_ENT L_nm_idx_deps_tg,    1, DB_ROOT_IDX_DEPS_TARGET
    SCHEMA_ENT L_nm_idx_deps_bl,    1, DB_ROOT_IDX_DEPS_BLOCKING
    SCHEMA_ENT L_nm_idx_deps_ty,    1, DB_ROOT_IDX_DEPS_TYPE
    SCHEMA_ENT L_nm_idx_deps_tt,    1, DB_ROOT_IDX_DEPS_TARGET_TYPE
    SCHEMA_ENT L_nm_idx_comm_is,    1, DB_ROOT_IDX_COMMENTS_ISSUE
    SCHEMA_ENT L_nm_idx_comm_dt,    1, DB_ROOT_IDX_COMMENTS_DATE
    SCHEMA_ENT L_nm_idx_meta_ky,    1, DB_ROOT_IDX_METADATA_KEY
    SCHEMA_ENT L_nm_idx_dirty_au,   1, DB_ROOT_IDX_DIRTY_AUTO
    SCHEMA_ENT L_nm_idx_dirty_mk,   1, DB_ROOT_IDX_DIRTY_MARKED
    SCHEMA_ENT L_nm_idx_cfg_ky,     1, DB_ROOT_IDX_CONFIG_KEY
    SCHEMA_ENT L_nm_idx_blk_au,     1, DB_ROOT_IDX_BLOCKED_AUTO
    .quad 0

NOTE_STACK
