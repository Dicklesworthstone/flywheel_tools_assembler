// newdb.S (arm64): brand-new schema-19 SQLite database builder, schema version/prefix helpers, and `br init` (lane 4, fta-fyk.3.4).
// Rules: SPEC.md S33, S50, S58, S60, S74. Code: beads_rattle shell/src/{starting,sqlwrite,dbmade}.rt, core/{starting,toon_start}.rt.
// Uses btree.S for all B-tree/page construction, file.S for atomic writes/locks/canonicalization, commit.S for existing-DB updates,
// errors.S for structured errors, and toon.S for TOON output.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "db.h"
#include "page.h"
#include "hold.h"
#include "panel.h"

#define S_IFMT         0xF000
#define S_IFDIR        0x4000
#define S_IFREG        0x8000

#define ND_PAGE_SIZE   4096
#define ND_SCHEMA_VER  19
#define ND_SCHEMA_COOK 62
#define ND_SQLITE_VER  3052000
#define ND_YAML_NULL   0
#define ND_YAML_MAP    4

// M_ENT (40 bytes) in nd_master_table
#define ME_KIND        0   // 0=table, 1=index
#define ME_NAME        8   // const char *
#define ME_TBL         16  // const char *
#define ME_SQL         24  // const char * (or 0)
#define ME_ROFF        32  // offset into DB struct (or 0)
#define ME_SIZE        40

// Output modes for cmd_init
#define IM_PLAIN       0
#define IM_JSON        1
#define IM_QUIET       2
#define IM_TOON        3
#define IM_RICH        4

// InitFiles status flags packed in INIT_CTX
#define IC_LINE        0   // LINE (32)
#define IC_HOLD        32  // HOLD (128)
#define IC_CWD         160 // STR (16): canonical cwd
#define IC_TARGET      176 // STR (16): target_beads path (NUL-terminated)
#define IC_DISPLAY     192 // STR (16): display_beads (e.g. "./.beads")
#define IC_PREFIX      208 // STR (16): user/dir prefix (lowercased, unstripped)
#define IC_DB_PATH     224 // STR (16): target_beads + "/beads.db"
#define IC_CANON_DIR   240 // STR (16): canonical target_beads
#define IC_CANON_DB    256 // STR (16): canonical db_path
#define IC_LOCK_SETUP  272 // SETUP (128)
#define IC_DB          400 // DB (256)
#define IC_PAGER       656 // PAGER (128)
#define IC_MODE        784 // u32
#define IC_FORCE       792 // u32
#define IC_HAVE_HOLD   796 // u32
#define IC_DIR_CR      800 // u32 (0 existing, 1 created)
#define IC_DB_CR       804 // u32 (0 existing, 1 created)
#define IC_META_ST     808 // u32 (0 existing, 1 created, 2 updated)
#define IC_CFG_CR      812 // u32
#define IC_GIT_CR      816 // u32
#define IC_JSONL_CR    820 // u32
#define IC_DB_EXISTED  824 // u32
#define IC_DIR_EXISTED 828 // u32
#define IC_CACHE       832 // STR (16): the folder of the database: IC_TARGET, or BEADS_CACHE_DIR
#define IC_ODD         848 // u32: 1 if something else than a file stands in the place of the database
#define IC_ASKED_DB    864 // const char *: --db, or 0
#define IC_SIZE        880

.macro ND_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

TEXT

// ============================================================================
// SECTION 1: Small string, path, prefix, width, and setup helpers
// ============================================================================

.p2align 2
nd_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

.p2align 2
nd_memcpy:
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
nd_memzero:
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

// nd_bytes_eq(x0=a, x1=b, x2=n) -> x0 (1 eq, 0 ne)
.p2align 2
nd_bytes_eq:
    cbz x2, 3f
1:  ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 4f
    subs x2, x2, #1
    b.ne 1b
3:  mov x0, #1
    ret
4:  mov x0, #0
    ret

// nd_ci_eq_c(x0=p, x1=n, x2=lower_cstr) -> x0 (1 if ASCII case-insensitive equal)
.p2align 2
nd_ci_eq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    cbz w3, 4f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    sub w5, w4, #'A'
    cmp w5, #25
    b.hi 11f
    add w4, w4, #32
11: cmp w3, w4
    b.eq 1b
4:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// nd_trim_ascii(x0=p, x1=n) -> (x0=new_p, x1=new_n)
.p2align 2
nd_trim_ascii:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #32
    b.eq 2f
    sub w3, w2, #9
    cmp w3, #4
    b.hi 3f
2:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
3:  cbz x1, 5f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #32
    b.eq 4f
    sub w4, w2, #9
    cmp w4, #4
    b.hi 5f
4:  sub x1, x1, #1
    b 3b
5:  ret

// nd_join_path(x0=dir_p, x1=dir_n, x2=name_cstr, x3=STR *out) -> x0=out->p (NUL-terminated)
// Joins dir + "/" + name (avoiding double slash if dir ends with '/').
.p2align 2
nd_join_path:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // dir_p
    mov x20, x1                     // dir_n
    mov x21, x2                     // name_cstr
    mov x22, x3                     // out
    mov x0, x21
    bl nd_c_len
    mov x23, x0                     // name_n
    // Need trailing separator if dir_n > 0 && dir[dir_n - 1] is not a separator
    mov x24, #0
    cbz x20, 1f
    sub x4, x20, #1
    ldrb w5, [x19, x4]
    cmp w5, #'/'
    b.eq 1f
#ifdef OS_WIN
    cmp w5, #'\\'
    b.eq 1f
#endif
    mov x24, #1                     // add_slash
1:  add x0, x20, x24
    add x0, x0, x23
    add x0, x0, #1                  // + NUL
    bl SYM(arena_alloc)
    mov x9, x0                      // buf
    add x10, x20, x24
    add x10, x10, x23               // total len without NUL
    stp x9, x10, [x22]
    stp x9, xzr, [sp, #-16]!
    mov x1, x19
    mov x2, x20
    bl nd_memcpy
    ldp x9, xzr, [sp], #16
    add x11, x9, x20
    cbz x24, 2f
#ifdef OS_WIN
    mov w4, #'\\'
#else
    mov w4, #'/'
#endif
    strb w4, [x11], #1
2:  stp x9, xzr, [sp, #-16]!
    mov x0, x11
    mov x1, x21
    mov x2, x23
    bl nd_memcpy
    ldp x0, xzr, [sp], #16          // return buf
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_join_cstr(x0=a_p, x1=a_n, x2=b_cstr, x3=STR *out) -> x0=out->p (direct concat, NUL-terminated)
.p2align 2
nd_join_cstr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, x21
    bl nd_c_len
    mov x23, x0
    add x0, x20, x23
    add x0, x0, #1
    bl SYM(arena_alloc)
    add x1, x20, x23
    stp x0, x1, [x22]
    stp x0, xzr, [sp, #-16]!
    mov x1, x19
    mov x2, x20
    bl nd_memcpy
    ldp x9, xzr, [sp], #16
    stp x9, xzr, [sp, #-16]!
    add x0, x9, x20
    mov x1, x21
    mov x2, x23
    bl nd_memcpy
    ldp x0, xzr, [sp], #16
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_is_sep(w0=byte) -> w0 (1 if '_' '-' '.' ':' '#', else 0)
.p2align 2
nd_is_sep:
    cmp w0, #'_'
    b.eq 1f
    cmp w0, #'-'
    b.eq 1f
    cmp w0, #'.'
    b.eq 1f
    cmp w0, #':'
    b.eq 1f
    cmp w0, #'#'
    b.eq 1f
    mov w0, #0
    ret
1:  mov w0, #1
    ret

// nd_normalize_db_prefix(x0=raw_p, x1=raw_n, x2=STR *out):
// Exact match to starting.rt::normalize_db_prefix (trim ASCII ws, lowercase ASCII, keep [a-z0-9_.\-:#] max 64,
// strip trailing separators, fallback "br" if empty).
.p2align 2
nd_normalize_db_prefix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x21, x2                     // out
    bl nd_trim_ascii
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x0, #80
    bl SYM(arena_alloc)
    mov x22, x0                     // dst
    mov x9, #0                      // out_len
    mov x10, #0                     // i
1:  cmp x10, x20
    b.hs 4f
    cmp x9, #64
    b.hs 4f
    ldrb w0, [x19, x10]
    add x10, x10, #1
    sub w1, w0, #'A'
    cmp w1, #25
    b.hi 2f
    add w0, w0, #32
2:  sub w1, w0, #'a'
    cmp w1, #25
    b.ls 3f
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls 3f
    mov w2, w0
    bl nd_is_sep
    cbz w0, 1b
    mov w0, w2
3:  strb w0, [x22, x9]
    add x9, x9, #1
    b 1b
4:  // Strip trailing separators
    cbz x9, 5f
    sub x10, x9, #1
    ldrb w0, [x22, x10]
    bl nd_is_sep
    cbz w0, 6f
    sub x9, x9, #1
    b 4b
5:  // Fallback "br"
    mov w0, #'b'
    strb w0, [x22, #0]
    mov w0, #'r'
    strb w0, [x22, #1]
    mov x9, #2
6:  strb wzr, [x22, x9]
    stp x22, x9, [x21]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// nd_prefix_of(x0=asked_cstr_or_0, x1=dir_p, x2=dir_n, x3=STR *out):
// Exact match to core starting.rt::prefix_of:
//   asked != 0: ASCII-lowercase asked (preserving non-ASCII verbatim, empty stays empty)
//   asked == 0: keep [0-9A-Za-z_-] lowercased from dir_name; if empty -> "br".
.p2align 2
nd_prefix_of:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // asked
    mov x20, x1                     // dir_p
    mov x21, x2                     // dir_n
    mov x22, x3                     // out
    cbz x19, 10f
    // Asked prefix: ASCII lowercase copy
    mov x0, x19
    bl nd_c_len
    mov x23, x0                     // len
    add x0, x23, #1
    bl SYM(arena_alloc)
    stp x0, x23, [x22]
    mov x9, #0
1:  cmp x9, x23
    b.hs 90f
    ldrb w1, [x19, x9]
    sub w2, w1, #'A'
    cmp w2, #25
    b.hi 2f
    add w1, w1, #32
2:  strb w1, [x0, x9]
    add x9, x9, #1
    b 1b
10: // From dir_name: keep [0-9A-Za-z_-] lowercased
    add x0, x21, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // dst
    mov x9, #0                      // out_len
    mov x10, #0                     // i
11: cmp x10, x21
    b.hs 14f
    ldrb w1, [x20, x10]
    add x10, x10, #1
    sub w2, w1, #'A'
    cmp w2, #25
    b.hi 12f
    add w1, w1, #32
    b 13f
12: sub w2, w1, #'a'
    cmp w2, #25
    b.ls 13f
    sub w2, w1, #'0'
    cmp w2, #9
    b.ls 13f
    cmp w1, #'-'
    b.eq 13f
    cmp w1, #'_'
    b.ne 11b
13: strb w1, [x23, x9]
    add x9, x9, #1
    b 11b
14: cbnz x9, 15f
    mov w1, #'b'
    strb w1, [x23, #0]
    mov w1, #'r'
    strb w1, [x23, #1]
    mov x9, #2
15: strb wzr, [x23, x9]
    stp x23, x9, [x22]
90: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 2: Core Schema-19 Database Creation, Upsert, Serialization & Inspection
// ============================================================================

// Internal helper: L_nd_get_varint(x0=p, x1=end) -> (x0=val, x1=next or 0)
.p2align 2
L_nd_get_varint:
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

// Internal helper: L_nd_init_leaf_page(x0=pager, w1=pgno, w2=kind [0x0d or 0x0a]) -> 0 or NOT_MINE
.p2align 2
L_nd_init_leaf_page:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov w20, w2
    bl SYM(pager_write)
    cbz x0, 9f
    strb w20, [x0, #0]
    strh wzr, [x0, #1]
    strh wzr, [x0, #3]
    ldr x1, [x19, #PG_USABLE]
    and w1, w1, #0xffff
    rev16 w1, w1
    strh w1, [x0, #5]
    strb wzr, [x0, #7]
    mov x0, #0
    b 8f
9:  mov x0, #NOT_MINE
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// Internal helper: L_nd_find_kv_rowid(x0=pager, w1=tbl_root, x2=key_p, x3=key_n) -> x0=rowid (>0 if found, 0 if not found, -1 error)
// Scans a 2-column (key TEXT, val TEXT) table B-tree via pager_read (handles multi-level trees via small DFS stack).
.p2align 2
L_nd_find_kv_rowid:
    // Frame: 96 saved regs + 64 locals + 512 DFS stack (64 * 8: {u32 pgno, u32 idx}) = 672 bytes
    sub sp, sp, #672
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov x20, x2                     // key_p
    mov x21, x3                     // key_n
    add x22, sp, #160               // stack base
    str w1, [x22, #0]
    str wzr, [x22, #4]
    mov x23, #1                     // depth = 1
1:  cbz x23, 80f                    // not found -> 0
    sub x5, x23, #1
    add x24, x22, x5, lsl #3
    ldr w25, [x24, #0]              // pgno
    ldr w26, [x24, #4]              // idx
    mov x0, x19
    mov w1, w25
    bl SYM(pager_read)
    cbz x0, 99f
    mov x27, x0                     // page
    cmp w25, #1
    mov w4, #100
    csel w4, w4, wzr, eq            // head
    add x6, x27, x4
    ldrb w28, [x6, #0]              // kind
    ldrh w9, [x6, #3]
    rev16 w9, w9
    uxth w9, w9                     // ncells
    cmp w28, #0x05
    b.eq 20f
    cmp w28, #0x0d
    b.ne 99f
    // Leaf (0x0d)
    cmp w26, w9
    b.hs 19f                        // pop
    add w10, w26, #1
    str w10, [x24, #4]
    add x11, x6, #8                 // &ptrs[0]
    ldrh w12, [x11, x26, lsl #1]
    rev16 w12, w12
    uxth w12, w12                   // cell_off
    ldr x13, [x19, #PG_USABLE]
    add x14, x27, x13               // page_end
    // Parse plen, rowid (store page_end / plen in fixed frame slots [sp, #104], [sp, #112])
    str x14, [sp, #104]
    add x0, x27, x12
    mov x1, x14
    bl L_nd_get_varint              // x0=plen, x1=p1
    ldr x14, [sp, #104]
    cbz x1, 99f
    str x0, [sp, #112]              // plen
    mov x0, x1
    mov x1, x14
    bl L_nd_get_varint              // x0=rowid, x1=payload_p
    ldr x14, [sp, #104]
    ldr x15, [sp, #112]             // plen
    cbz x1, 99f
    str x0, [sp, #96]               // save rowid
    // Clamp local inline window to min(payload_p + plen, page_end) so short col0 keys work even when col1 overflows!
    mov x25, x1                     // rec_start
    sub x2, x14, x1                 // bytes left on page
    cmp x15, x2
    csel x3, x15, x2, ls            // local_avail = min(plen, page_end - payload_p)
    add x26, x1, x3                 // local_end
    // Decode record header: hdr_sz, st0 (must be TEXT: odd >= 13), compare col0 with (key_p, key_n)
    mov x0, x25
    mov x1, x26
    bl L_nd_get_varint              // x0=hdr_sz, x1=after_hdr_sz
    cbz x1, 99f
    add x28, x25, x0                // data_start = hdr_end
    cmp x28, x26
    b.hi 99f
    mov x0, x1
    mov x1, x28
    bl L_nd_get_varint              // x0=st0
    cbz x1, 99f
    cmp x0, #13
    b.lo 1b                         // not TEXT
    tbz x0, #0, 1b                  // even -> BLOB
    sub x0, x0, #13
    lsr x0, x0, #1                  // col0_len
    cmp x0, x21
    b.ne 1b
    add x2, x28, x0
    cmp x2, x26
    b.hi 99f
    mov x0, x28
    mov x1, x20
    mov x2, x21
    bl nd_bytes_eq
    cbz x0, 1b
    // Match! Return rowid
    ldr x0, [sp, #96]
    b 95f

20: // Interior (0x05): descend children 0..ncells
    cmp w26, w9
    b.hi 19f                        // pop
    add w10, w26, #1
    str w10, [x24, #4]
    cmp w26, w9
    b.eq 21f
    add x11, x6, #12
    ldrh w12, [x11, x26, lsl #1]
    rev16 w12, w12
    uxth w12, w12
    ldr w13, [x27, x12]
    rev w13, w13                    // left_child
    b 22f
21: ldr w13, [x6, #8]
    rev w13, w13                    // right_child
22: cmp x23, #64
    b.hs 99f
    add x6, x22, x23, lsl #3
    str w13, [x6, #0]
    str wzr, [x6, #4]
    add x23, x23, #1
    b 1b

19: sub x23, x23, #1
    b 1b
80: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #672
    ret

// Internal helper: L_nd_upsert_kv(x0=pager, w1=tbl_root, w2=idx_root, x3=key_p, x4=key_n, x5=STR *val) -> 0 or NOT_MINE.
.p2align 2
L_nd_upsert_kv:
    // Frame: 96 saved regs + 96 locals (DB_VAL[2] 48 + STR rec 16 + rowid 8 + pad 24) = 192 bytes
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager
    mov w20, w1                     // tbl_root
    mov w21, w2                     // idx_root
    mov x22, x3                     // key_p
    mov x23, x4                     // key_n
    ldp x24, x25, [x5]              // val_p, val_n
    // Search for existing rowid
    mov x0, x19
    mov w1, w20
    mov x2, x22
    mov x3, x23
    bl L_nd_find_kv_rowid
    tbnz x0, #63, 99f
    mov x26, x0                     // existing rowid (or 0)
    mov w27, #0                     // is_new = 0
    cbnz x26, 1f
    mov w27, #1                     // is_new = 1
    mov x0, x19
    mov w1, w20
    add x2, sp, #160
    bl SYM(table_last)
    tbnz x0, #63, 99f
    ldr x26, [sp, #160]
    add x26, x26, #1
1:  // Build table record (key TEXT, val TEXT)
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(96 + 0*DV_SIZE + DV_TYPE)]
    stp x22, x23, [sp, #(96 + 0*DV_SIZE + DV_PTR)]
    str x9, [sp, #(96 + 1*DV_SIZE + DV_TYPE)]
    stp x24, x25, [sp, #(96 + 1*DV_SIZE + DV_PTR)]
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #144                // STR rec
    bl SYM(record_make)
    mov x0, x19
    mov w1, w20
    mov x2, x26                     // rowid
    add x3, sp, #144
    bl SYM(table_put)
    tbnz x0, #63, 99f
    cbz w27, 90f                    // updated in place -> index (key, rowid) unchanged!
    cbz w21, 90f
    // Insert index record (key TEXT, rowid INT)
    mov x9, #DB_VAL_TEXT
    str x9, [sp, #(96 + 0*DV_SIZE + DV_TYPE)]
    stp x22, x23, [sp, #(96 + 0*DV_SIZE + DV_PTR)]
    mov x9, #DB_VAL_INT
    str x9, [sp, #(96 + 1*DV_SIZE + DV_TYPE)]
    str x26, [sp, #(96 + 1*DV_SIZE + DV_INT)]
    str xzr, [sp, #(96 + 1*DV_SIZE + DV_LEN)]
    add x0, sp, #96
    mov x1, #2
    add x2, sp, #144
    bl SYM(record_make)
    mov x0, x19
    mov w1, w21
    add x2, sp, #144
    bl SYM(index_put)
    tbnz x0, #63, 99f
90: mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// int64_t newdb_set_metadata(PAGER *pager, const DB *db, const uint8_t *key, uint64_t klen, const uint8_t *val, uint64_t vlen)
FN(newdb_set_metadata)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x4, x5, [sp, #16]           // STR val on stack
    ldr w9, [x1, #DB_ROOT_METADATA]
    ldr w10, [x1, #DB_ROOT_IDX_METADATA_KEY]
    mov x4, x3                      // key_n
    mov x3, x2                      // key_p
    mov w1, w9                      // tbl_root
    mov w2, w10                     // idx_root
    add x5, sp, #16                 // &val
    bl L_nd_upsert_kv
    ldp x29, x30, [sp], #32
    ret
END(newdb_set_metadata)

// int64_t newdb_set_config(PAGER *pager, const DB *db, const uint8_t *key, uint64_t klen, const uint8_t *val, uint64_t vlen)
FN(newdb_set_config)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x4, x5, [sp, #16]
    ldr w9, [x1, #DB_ROOT_CONFIG]
    ldr w10, [x1, #DB_ROOT_IDX_CONFIG_KEY]
    mov x4, x3
    mov x3, x2
    mov w1, w9
    mov w2, w10
    add x5, sp, #16
    bl L_nd_upsert_kv
    ldp x29, x30, [sp], #32
    ret
END(newdb_set_config)

// int64_t newdb_empty(PAGER *pager_out, DB *db_out) -> 0 or NOT_MINE.
// Builds a complete, pristine schema-19 SQLite database in memory (all 73 sqlite_master rows, all 73 rootpages,
// runtime_schema_witness_v1 stamped in metadata + idx_metadata_key, db_out fully populated).
FN(newdb_empty)
    // Frame: 96 saved regs + 144 locals (DB_VAL[5] 120 + STR rec 16 + pad 8) = 240 bytes
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // pager_out
    mov x20, x1                     // db_out
    cbz x19, 99f
    cbz x20, 99f
    // Zero db_out and set initial fields for brand-new 4096-byte DB
    mov x0, x20
    mov x1, #DB_SIZE
    bl nd_memzero
    mov x9, #ND_PAGE_SIZE
    str x9, [x20, #DB_PAGE_SIZE]
    str x9, [x20, #DB_USABLE]
    mov w9, #ND_SCHEMA_VER
    str w9, [x20, #DB_USER_VERSION]
    mov w9, #ND_SCHEMA_COOK
    str w9, [x20, #DB_SCHEMA_COOKIE]
    // Open empty pager (sets PGF_NO_COUNTER because page_count == 0)
    mov x0, x20
    mov x1, x19
    bl SYM(pager_open)
    tbnz x0, #63, 99f
    // Allocate page 1 and write 100-byte SQLite 3 header + empty 0x0d leaf B-tree header
    mov x0, x19
    bl SYM(pager_new)
    cmp w0, #1
    b.ne 99f
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 99f
    mov x21, x0                     // p1
    ADDR x1, nd_sqlite_magic
    ldp x2, x3, [x1]
    stp x2, x3, [x21]               // "SQLite format 3\0"
    mov w2, #ND_PAGE_SIZE
    rev16 w2, w2
    strh w2, [x21, #16]             // page_size = 4096
    mov w2, #1
    strb w2, [x21, #18]             // write_ver = 1
    strb w2, [x21, #19]             // read_ver = 1
    strb wzr, [x21, #20]            // reserved = 0
    mov w2, #64
    strb w2, [x21, #21]             // max_payload_frac
    mov w2, #32
    strb w2, [x21, #22]             // min_payload_frac
    strb w2, [x21, #23]             // leaf_payload_frac
    mov w2, #1
    rev w2, w2
    str w2, [x21, #24]              // file_change_counter = 1
    str w2, [x21, #92]              // version_valid_for = 1
    mov w2, #ND_SCHEMA_COOK
    rev w2, w2
    str w2, [x21, #40]              // schema_cookie = 62
    mov w2, #4
    rev w2, w2
    str w2, [x21, #44]              // schema_format = 4
    mov w2, #1
    rev w2, w2
    str w2, [x21, #56]              // text_encoding = 1 (UTF-8)
    mov w2, #ND_SCHEMA_VER
    rev w2, w2
    str w2, [x21, #60]              // user_version = 19
    NUMBER w2, ND_SQLITE_VER
    rev w2, w2
    str w2, [x21, #96]              // sqlite_version = 3052000
    // Empty table leaf B-tree header at offset 100
    mov w2, #0x0d
    strb w2, [x21, #100]
    mov w2, #ND_PAGE_SIZE
    rev16 w2, w2
    strh w2, [x21, #105]            // content_start = 4096

    // Loop over all 73 MASTER_19 entries
    ADDR x22, nd_master_table
    mov x23, #1                     // rowid = 1..73
1:  ldr x24, [x22, #ME_NAME]
    cbz x24, 5f
    ldr x25, [x22, #ME_KIND]        // 0=table, 1=index
    // Allocate root page for this table/index and initialize as empty leaf
    mov x0, x19
    bl SYM(pager_new)
    cbz w0, 99f
    mov w26, w0                     // root_pg
    mov x0, x19
    mov w1, w26
    cmp x25, #0
    mov w2, #0x0d
    mov w3, #0x0a
    csel w2, w2, w3, eq
    bl L_nd_init_leaf_page
    tbnz x0, #63, 99f
    // Record tracked DB_ROOT_* offset if non-zero
    ldr x27, [x22, #ME_ROFF]
    cbz x27, 2f
    str w26, [x20, x27]
2:  // Build 5-column sqlite_master record at [sp, #96..215]
    add x28, sp, #96
    // col 0: "table" or "index" (both len 5)
    mov x9, #DB_VAL_TEXT
    str x9, [x28, #(0*DV_SIZE + DV_TYPE)]
    ADDR x10, nd_str_table
    ADDR x11, nd_str_index
    cmp x25, #0
    csel x10, x10, x11, eq
    mov x11, #5
    stp x10, x11, [x28, #(0*DV_SIZE + DV_PTR)]
    // col 1: name
    str x9, [x28, #(1*DV_SIZE + DV_TYPE)]
    mov x0, x24
    bl nd_c_len
    stp x24, x0, [x28, #(1*DV_SIZE + DV_PTR)]
    // col 2: tbl_name
    ldr x27, [x22, #ME_TBL]
    str x9, [x28, #(2*DV_SIZE + DV_TYPE)]
    mov x0, x27
    bl nd_c_len
    stp x27, x0, [x28, #(2*DV_SIZE + DV_PTR)]
    // col 3: rootpage (INT)
    mov x9, #DB_VAL_INT
    str x9, [x28, #(3*DV_SIZE + DV_TYPE)]
    str x26, [x28, #(3*DV_SIZE + DV_INT)]
    str xzr, [x28, #(3*DV_SIZE + DV_LEN)]
    // col 4: sql (TEXT or NULL)
    ldr x27, [x22, #ME_SQL]
    cbz x27, 3f
    mov x9, #DB_VAL_TEXT
    str x9, [x28, #(4*DV_SIZE + DV_TYPE)]
    mov x0, x27
    bl nd_c_len
    stp x27, x0, [x28, #(4*DV_SIZE + DV_PTR)]
    b 4f
3:  stp xzr, xzr, [x28, #(4*DV_SIZE + DV_TYPE)]
    str xzr, [x28, #(4*DV_SIZE + DV_LEN)]
4:  mov x0, x28
    mov x1, #5
    add x2, sp, #216                // STR rec
    bl SYM(record_make)
    mov x0, x19
    mov w1, #1                      // sqlite_master root = 1
    mov x2, x23                     // rowid
    add x3, sp, #216
    bl SYM(table_put)
    tbnz x0, #63, 99f
    add x22, x22, #ME_SIZE
    add x23, x23, #1
    b 1b

5:  // Stamp runtime_schema_witness_v1 in metadata + idx_metadata_key
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_mk_witness
    mov x3, #nd_mk_witness_len
    ADDR x4, nd_mv_witness
    mov x5, #nd_mv_witness_len
    bl SYM(newdb_set_metadata)
    tbnz x0, #63, 99f
    // Update page 1 db_size_pages and db_out->page_count, set PGF_MODIFIED (clear PGF_NO_COUNTER)
    ldr w9, [x19, #PG_PAGE_COUNT]
    str x9, [x20, #DB_PAGE_COUNT]
    rev w9, w9
    str w9, [x21, #28]
    mov w9, #PGF_MODIFIED
    str w9, [x19, #PG_FLAGS]
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret
END(newdb_empty)

// int64_t newdb_fresh(PAGER *pager_out, DB *db_out) -> 0 or NOT_MINE.
// A database without issues as br makes it where there is none: newdb_empty with the cookie 61, and the 7 metadata rows of a tracker with nothing to export.
// It has no issue_prefix: br stores that only for init, or when it imports.
FN(newdb_fresh)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // pager
    mov x20, x1                     // db
    bl SYM(newdb_empty)
    tbnz x0, #63, 9f
    ADDR x21, nd_init_meta_table
1:  ldr x2, [x21, #0]
    cbz x2, 2f
    ldr x3, [x21, #8]
    ldr x4, [x21, #16]
    ldr x5, [x21, #24]
    mov x0, x19
    mov x1, x20
    bl SYM(newdb_set_metadata)
    tbnz x0, #63, 9f
    add x21, x21, #32
    b 1b
2:  // br counts one change of the schema less where it imports nothing: the cookie, and the witness of it
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_mk_witness
    mov x3, #nd_mk_witness_len
    ADDR x4, nd_mv_witness61
    mov x5, #nd_mv_witness61_len
    bl SYM(newdb_set_metadata)
    tbnz x0, #63, 9f
    // the size in page 1, in case a table grew
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 8f
    mov w9, #61
    rev w9, w9
    str w9, [x0, #40]
    ldr w9, [x19, #PG_PAGE_COUNT]
    str x9, [x20, #DB_PAGE_COUNT]
    rev w9, w9
    str w9, [x0, #28]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(newdb_fresh)

// int64_t newdb_init_db(PAGER *pager_out, DB *db_out, const uint8_t *prefix, uint64_t prefix_n) -> 0 or NOT_MINE.
// Creates a schema-19 DB populated with br init's 7 metadata rows and normalized config.issue_prefix.
FN(newdb_init_db)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR norm_prefix
    mov x19, x0                     // pager
    mov x20, x1                     // db
    mov x21, x2                     // prefix_p
    mov x22, x3                     // prefix_n
    bl SYM(newdb_fresh)
    tbnz x0, #63, 99f
    // Normalize prefix and store config.issue_prefix
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl nd_normalize_db_prefix
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_ck_issue_prefix
    mov x3, #nd_ck_issue_prefix_len
    ldp x4, x5, [sp, #64]
    bl SYM(newdb_set_config)
    tbnz x0, #63, 99f
    // Refresh page 1 db_size_pages in case any page grew
    mov x0, x19
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 99f
    ldr w9, [x19, #PG_PAGE_COUNT]
    str x9, [x20, #DB_PAGE_COUNT]
    rev w9, w9
    str w9, [x0, #28]
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(newdb_init_db)

// int64_t newdb_serialize(PAGER *pager, STR *out) -> 0 or NOT_MINE.
// Materializes pager pages 1..page_count into a contiguous arena buffer (with header db_size_pages synced).
FN(newdb_serialize)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // pager
    mov x20, x1                     // out
    cbz x19, 99f
    cbz x20, 99f
    ldr w21, [x19, #PG_PAGE_COUNT]
    cbz w21, 99f
    ldr x22, [x19, #PG_PAGE_SIZE]
    mul x23, x21, x22               // total bytes
    mov x0, x23
    bl SYM(arena_alloc)
    mov x24, x0                     // dst_base
    stp x24, x23, [x20]
    mov w9, #1                      // pgno = 1..page_count
    mov x10, x24                    // dst_cur
1:  cmp w9, w21
    b.hi 2f
    stp x9, x10, [sp, #-16]!
    mov x0, x19
    mov w1, w9
    bl SYM(pager_read)
    ldp x9, x10, [sp], #16
    cbz x0, 99f
    stp x9, x10, [sp, #-16]!
    mov x1, x0
    mov x0, x10
    mov x2, x22
    bl nd_memcpy
    ldp x9, x10, [sp], #16
    add x10, x10, x22
    add w9, w9, #1
    b 1b
2:  // Ensure header db_size_pages (offset 28) matches page_count
    rev w1, w21
    str w1, [x24, #28]
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(newdb_serialize)

// int64_t newdb_schema_version(const char *db_path, uint32_t *ver_out) -> 0 (valid SQLite header) or NOT_MINE.
// Reads the 100-byte SQLite header (and checks page 1 in -wal if a valid WAL header/frame exists) to report user_version.
FN(newdb_schema_version)
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..147]: 100-byte header buf
    mov x19, x0                     // path
    mov x20, x1                     // ver_out
    cbz x19, 99f
    cbz x20, 99f
    mov x0, x19
    mov w1, #O_RDONLY
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 99f
    mov x21, x0                     // fd
    add x1, sp, #48
    mov x2, #100
    mov x3, #0
    bl SYM(sys_pread)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    cmp x22, #100
    b.ne 99f
    // Verify "SQLite format 3\0" magic and valid page_size
    add x0, sp, #48
    ADDR x1, nd_sqlite_magic
    ldp x2, x3, [x0]
    ldp x4, x5, [x1]
    cmp x2, x4
    ccmp x3, x5, #0, eq
    b.ne 99f
    ldrh w2, [x0, #16]
    rev16 w2, w2
    uxth w2, w2
    cmp w2, #1
    b.eq 1f
    cmp w2, #512
    b.lo 99f
    sub w3, w2, #1
    tst w2, w3
    b.ne 99f
1:  // Verify fractions 64, 32, 32
    ldrb w2, [x0, #21]
    cmp w2, #64
    b.ne 99f
    ldrb w2, [x0, #22]
    cmp w2, #32
    b.ne 99f
    ldrb w2, [x0, #23]
    cmp w2, #32
    b.ne 99f
    ldr w2, [x0, #60]
    rev w2, w2
    str w2, [x20]
    mov x0, #0
    b 95f
99: mov x0, #NOT_MINE
95: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret
END(newdb_schema_version)

RODATA
TEXT_LIT nd_key_id, "id"
TEXT_LIT nd_key_status, "status"
TEXT_LIT nd_tombstone, "tombstone"

TEXT
#define JV_STR 5
#define JV_OBJECT 7
// int64_t newdb_seen_prefix(const STR *jsonl, STR *out): config.rs::first_prefix_from_jsonl_reader: what stands before the last - of the first
// line's id that isn't a tombstone's and has something on both sides of it. Wisps count. A line that is no JSON for serde_json::Value
// is passed over. 1, or 0 if there is none
FN(newdb_seen_prefix)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    // [sp, #48] = the line, a STR; [sp, #64] = JSONV; [sp, #96] = JSONV_ERR
    mov x21, x1
    cbz x0, 6f
    ldp x22, x24, [x0]
    cbz x22, 6f
    add x24, x22, x24               // the file's end
31: cmp x22, x24
    b.hs 6f
    mov x0, x22
    sub x1, x24, x22
    bl SYM(k_line)
    add x23, x22, x0                // the line's end
    stp x22, x0, [sp, #48]
    add x0, sp, #48
    bl SYM(text_trim)
    ldp x0, x1, [sp, #48]
    cbz x1, 39f
    add x2, sp, #64
    add x3, sp, #96
    bl SYM(jsonv_parse)
    cbnz x0, 39f
    ldr x9, [sp, #64]
    cmp x9, #JV_OBJECT
    b.ne 39f
    add x0, sp, #64
    ADDR x1, nd_key_status
    mov x2, #nd_key_status_len
    bl SYM(jsonv_get)
    cbz x0, 34f
    ldp x9, x10, [x0]
    ldr x1, [x0, #16]
    cmp x9, #JV_STR
    b.ne 34f
    cmp x1, #9                      // nd_tombstone_len: cmp takes no name of a length
    b.ne 34f
    mov x0, x10
    ADDR x1, nd_tombstone
    mov x2, #nd_tombstone_len
    bl nd_bytes_eq
    cbnz x0, 39f
34: add x0, sp, #64
    ADDR x1, nd_key_id
    mov x2, #nd_key_id_len
    bl SYM(jsonv_get)
    cbz x0, 39f
    ldp x9, x10, [x0]
    ldr x1, [x0, #16]
    cmp x9, #JV_STR
    b.ne 39f
    mov x0, x10
    mov x2, x1                      // up to its last -
35: cbz x2, 39f
    sub x2, x2, #1
    ldrb w3, [x0, x2]
    cmp w3, #'-'
    b.ne 35b
    cbz x2, 39f
    add x3, x2, #1
    cmp x3, x1
    b.hs 39f
    mov x1, x2
    mov x2, x21
    bl nd_normalize_db_prefix
    mov x0, #1
    b 95f
39: add x22, x23, #1
    b 31b
6:  mov x0, #0
95: ldp x23, x24, [sp, #32]
    ldp x21, x22, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(newdb_seen_prefix)

// nd_abbreviated(x0 = p, x1 = n, x2 = STR *out): util/id.rs, abbreviate_prefix: the name in the letters of a prefix; one of more than six of them
// becomes the first letters of its words, or, if it is one word, its first three letters or digits
//   x19 out  x20 the name's letters  x21 their number  x22 the short one
.p2align 2
nd_abbreviated:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    bl nd_normalize_db_prefix
    ldp x20, x21, [x19]
    cmp x21, #6
    b.ls 9f
    mov x0, #80
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0                      // where
    mov x10, #0                     // words
    mov x11, #0                     // 1 in a word
1:  cmp x9, x21
    b.hs 4f
    ldrb w12, [x20, x9]
    add x9, x9, #1
    sub w13, w12, #'0'
    cmp w13, #9
    b.ls 2f
    sub w13, w12, #'a'
    cmp w13, #25
    b.ls 2f
    mov x11, #0
    b 1b
2:  cbnz x11, 1b
    mov x11, #1
    strb w12, [x22, x10]
    add x10, x10, #1
    b 1b
4:  cmp x10, #1
    b.hi 8f
    mov x9, #0                      // one word
    mov x10, #0
5:  cmp x9, x21
    b.hs 8f
    ldrb w12, [x20, x9]
    add x9, x9, #1
    sub w13, w12, #'0'
    cmp w13, #9
    b.ls 6f
    sub w13, w12, #'a'
    cmp w13, #25
    b.hi 5b
6:  strb w12, [x22, x10]
    add x10, x10, #1
    cmp x10, #3
    b.lo 5b
8:  cbz x10, 9f
    stp x22, x10, [x19]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t newdb_bootstrap_prefix(const STR *settings, const char *beads_dir, const STR *jsonl, STR *out) -> 0 or NOT_MINE.
// The prefix that br stores in a database that it makes of a file: the one of the settings and the environment (SU_PREFIX), else what stands
// before the last - of the file's first id whose status isn't `tombstone`, a wisp's too, else the name of the folder above beads_dir, abbreviated.
FN(newdb_bootstrap_prefix)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]: STR the folder's path
    mov x19, x1                     // beads_dir
    mov x20, x2                     // the file
    mov x21, x3                     // out
    ldp x1, x2, [x0]
    cbz x2, 30f
    mov x0, x1
    mov x1, x2
    mov x2, x21
    bl nd_normalize_db_prefix
    mov x0, #0
    b 95f
30: mov x0, x20
    mov x1, x21
    bl SYM(newdb_seen_prefix)
    cbz x0, 6f
    tbnz x0, #63, 95f
    mov x0, #0
    b 95f
6:  // 4. Parent directory name of canonical beads_dir (or ".")
    mov x0, x19
    cbnz x0, 61f
    ADDR x0, nd_dot
61: add x1, sp, #64
    bl SYM(file_canon_dir)
    tbnz x0, #63, 7f
    ldp x0, x1, [sp, #64]
    // Strip last component (".beads") if beads_dir != 0
    cbz x19, 63f
62: cbz x1, 7f
    sub x1, x1, #1
    ldrb w2, [x0, x1]
    CMP_SEP w2
    b.ne 62b
63: // Take basename after last '/'
    mov x2, x1
64: cbz x2, 65f
    sub x3, x2, #1
    ldrb w4, [x0, x3]
    CMP_SEP w4
    b.eq 65f
    mov x2, x3
    b 64b
65: add x1, x0, x1
    add x0, x0, x2
    sub x1, x1, x0
    stp x0, x1, [sp, #64]
    bl SYM(k_utf8)
    cbz x0, 7f
    ldp x0, x1, [sp, #64]
    mov x2, x21
    bl nd_abbreviated
    mov x0, #0
    b 95f
7:  ADDR x0, nd_str_br
    mov x1, #2
    stp x0, x1, [x21]
    mov x0, #0
95: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(newdb_bootstrap_prefix)

// ============================================================================
// SECTION 3: `br init` Helpers, Rich Panel Renderer, and `cmd_init`
// ============================================================================

// nd_json_skip_ws(x0=cur, x1=end) -> x0
.p2align 2
nd_json_skip_ws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.eq 11f
    cmp w2, #'\n'
    b.eq 11f
    cmp w2, #'\r'
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// nd_is_hex(w0=ch) -> w0 (1 hex, 0 else)
.p2align 2
nd_is_hex:
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls 1f
    sub w1, w0, #'a'
    cmp w1, #5
    b.ls 1f
    sub w1, w0, #'A'
    cmp w1, #5
    b.ls 1f
    mov w0, #0
    ret
1:  mov w0, #1
    ret

// nd_json_skip_str(x0=cur, x1=end, x2=STR *inner_out_or_0) -> x0 (ptr after closing '"', or 0 on error)
.p2align 2
nd_json_skip_str:
    cmp x0, x1
    b.hs 9f
    ldrb w3, [x0]
    cmp w3, #'"'
    b.ne 9f
    add x0, x0, #1
    mov x4, x0                      // inner_start
1:  cmp x0, x1
    b.hs 9f
    ldrb w3, [x0], #1
    cmp w3, #'"'
    b.eq 8f
    cmp w3, #0x20
    b.lo 9f
    cmp w3, #'\\'
    b.ne 1b
    cmp x0, x1
    b.hs 9f
    ldrb w3, [x0], #1
    cmp w3, #'"'
    b.eq 1b
    cmp w3, #'\\'
    b.eq 1b
    cmp w3, #'/'
    b.eq 1b
    cmp w3, #'b'
    b.eq 1b
    cmp w3, #'f'
    b.eq 1b
    cmp w3, #'n'
    b.eq 1b
    cmp w3, #'r'
    b.eq 1b
    cmp w3, #'t'
    b.eq 1b
    cmp w3, #'u'
    b.ne 9f
    // 4 hex digits
    add x5, x0, #4
    cmp x5, x1
    b.hi 9f
    mov x6, #4
2:  ldrb w3, [x0], #1
    sub w7, w3, #'0'
    cmp w7, #9
    b.ls 3f
    sub w7, w3, #'a'
    cmp w7, #5
    b.ls 3f
    sub w7, w3, #'A'
    cmp w7, #5
    b.hi 9f
3:  subs x6, x6, #1
    b.ne 2b
    b 1b
8:  cbz x2, 81f
    sub x5, x0, #1
    sub x5, x5, x4
    stp x4, x5, [x2]
81: ret
9:  mov x0, #0
    ret

// nd_json_skip_val(x0=cur, x1=end, x2=depth) -> x0 (next ptr, or 0 on error)
.p2align 2
nd_json_skip_val:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x2, #16
    b.hi 99f
    mov x20, x1                     // end
    mov x21, x2                     // depth
    bl nd_json_skip_ws
    mov x19, x0                     // cur
    cmp x19, x20
    b.hs 99f
    ldrb w3, [x19]
    cmp w3, #'"'
    b.ne 10f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl nd_json_skip_str
    b 95f
10: cmp w3, #'{'
    b.ne 20f
    add x0, x19, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 99f
    ldrb w3, [x19]
    cmp w3, #'}'
    b.ne 12f
    add x0, x19, #1
    b 95f
12: mov x0, x19
    mov x1, x20
    mov x2, #0
    bl nd_json_skip_str
    cbz x0, 99f
    mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #':'
    b.ne 99f
    add x0, x0, #1
    mov x1, x20
    add x2, x21, #1
    bl nd_json_skip_val
    cbz x0, 99f
    mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #'}'
    b.ne 13f
    add x0, x0, #1
    b 95f
13: cmp w3, #','
    b.ne 99f
    add x0, x0, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    b 12b
20: cmp w3, #'['
    b.ne 30f
    add x0, x19, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 99f
    ldrb w3, [x19]
    cmp w3, #']'
    b.ne 22f
    add x0, x19, #1
    b 95f
22: mov x0, x19
    mov x1, x20
    add x2, x21, #1
    bl nd_json_skip_val
    cbz x0, 99f
    mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #']'
    b.ne 23f
    add x0, x0, #1
    b 95f
23: cmp w3, #','
    b.ne 99f
    add x0, x0, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    b 22b
30: // true / false / null
    cmp w3, #'t'
    b.ne 31f
    add x4, x19, #4
    cmp x4, x20
    b.hi 99f
    mov x0, x19
    ADDR x1, nd_kw_true
    mov x2, #4
    bl nd_bytes_eq
    cbz x0, 99f
    add x0, x19, #4
    b 95f
31: cmp w3, #'f'
    b.ne 32f
    add x4, x19, #5
    cmp x4, x20
    b.hi 99f
    mov x0, x19
    ADDR x1, nd_kw_false
    mov x2, #5
    bl nd_bytes_eq
    cbz x0, 99f
    add x0, x19, #5
    b 95f
32: cmp w3, #'n'
    b.ne 40f
    add x4, x19, #4
    cmp x4, x20
    b.hi 99f
    mov x0, x19
    ADDR x1, nd_kw_null
    mov x2, #4
    bl nd_bytes_eq
    cbz x0, 99f
    add x0, x19, #4
    b 95f
40: // Number
    mov x0, x19
    cmp w3, #'-'
    b.ne 41f
    add x0, x0, #1
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
41: cmp w3, #'0'
    b.ne 42f
    add x0, x0, #1
    b 44f
42: sub w4, w3, #'1'
    cmp w4, #8
    b.hi 99f
    add x0, x0, #1
43: cmp x0, x20
    b.hs 44f
    ldrb w3, [x0]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 44f
    add x0, x0, #1
    b 43b
44: cmp x0, x20
    b.hs 95f
    ldrb w3, [x0]
    cmp w3, #'.'
    b.ne 46f
    add x0, x0, #1
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 99f
    add x0, x0, #1
45: cmp x0, x20
    b.hs 46f
    ldrb w3, [x0]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 46f
    add x0, x0, #1
    b 45b
46: cmp x0, x20
    b.hs 95f
    ldrb w3, [x0]
    cmp w3, #'e'
    b.eq 47f
    cmp w3, #'E'
    b.ne 95f
47: add x0, x0, #1
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #'+'
    b.eq 471f
    cmp w3, #'-'
    b.ne 472f
471:
    add x0, x0, #1
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
472:
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 99f
    add x0, x0, #1
48: cmp x0, x20
    b.hs 95f
    ldrb w3, [x0]
    sub w4, w3, #'0'
    cmp w4, #9
    b.hi 95f
    add x0, x0, #1
    b 48b
99: mov x0, #0
95: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// nd_parse_metadata_json(x0=p, x1=n, x2=STR *db_name_out) -> x0 (1 valid, 0 invalid)
// Validates UTF-8 + JSON object + string type for "database"/"jsonl_export", extracting non-blank "database" into *db_name_out.
.p2align 2
nd_parse_metadata_json:
    // Frame: 64 saved regs + 64 locals (STR key 16 + STR val 16 + STR unesc 16 + pad 16) = 128 bytes
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    add x20, x0, x1                 // end
    mov x21, x2                     // db_name_out
    bl SYM(k_utf8)
    cbz x0, 99f
    mov x0, x19
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 99f
    ldrb w3, [x19]
    cmp w3, #'{'
    b.ne 99f
    add x0, x19, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs 99f
    ldrb w3, [x19]
    cmp w3, #'}'
    b.ne 1f
    add x0, x19, #1
    b 80f
1:  // Parse key
    mov x0, x19
    mov x1, x20
    add x2, sp, #64                 // key STR
    bl nd_json_skip_str
    cbz x0, 99f
    mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #':'
    b.ne 99f
    add x0, x0, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    // Unescape key to check if "database" or "jsonl_export"
    ldp x0, x1, [sp, #64]
    add x2, sp, #96
    bl SYM(json_unescape)
    tbnz x0, #63, 99f
    ldp x22, x23, [sp, #96]         // key.p, key.n
    mov x24, #0                     // 0=other, 1=database, 2=jsonl_export
    cmp x23, #8
    b.ne 2f
    mov x0, x22
    ADDR x1, nd_mk_database
    mov x2, #8
    bl nd_bytes_eq
    cbz x0, 2f
    mov x24, #1
    b 3f
2:  cmp x23, #12
    b.ne 3f
    mov x0, x22
    ADDR x1, nd_mk_jsonl_export
    mov x2, #12
    bl nd_bytes_eq
    cbz x0, 3f
    mov x24, #2
3:  cbz x24, 5f
    // Must be JSON string!
    mov x0, x19
    mov x1, x20
    add x2, sp, #80                 // val raw STR
    bl nd_json_skip_str
    cbz x0, 99f
    mov x19, x0                     // after val
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl SYM(json_unescape)
    tbnz x0, #63, 99f
    cmp x24, #1
    b.ne 6f
    // "database": if non-blank, store NUL-terminated copy in *db_name_out
    ldp x0, x1, [sp, #96]
    bl nd_trim_ascii
    cbz x1, 6f
    ldp x22, x23, [sp, #96]
    add x0, x23, #1
    bl SYM(arena_alloc)
    stp x0, x23, [x21]
    mov x1, x22
    mov x2, x23
    bl nd_memcpy
    b 6f
5:  // Other key: skip any JSON value
    mov x0, x19
    mov x1, x20
    mov x2, #1
    bl nd_json_skip_val
    cbz x0, 99f
    mov x19, x0
6:  mov x0, x19
    mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.hs 99f
    ldrb w3, [x0]
    cmp w3, #'}'
    b.ne 7f
    add x0, x0, #1
    b 80f
7:  cmp w3, #','
    b.ne 99f
    add x0, x0, #1
    mov x1, x20
    bl nd_json_skip_ws
    mov x19, x0
    b 1b
80: mov x1, x20
    bl nd_json_skip_ws
    cmp x0, x20
    b.ne 99f
    mov x0, #1
    b 95f
99: mov x0, #0
95: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// nd_is_readable_setup(x0=dir_p, x1=dir_n, x2=STR *db_name_out) -> x0 (1 readable, 0 not)
.p2align 2
nd_is_readable_setup:
    // Frame: 48 saved regs + 64 locals (path STR 16 + file STR 16 + YAML_NODE 32) = 112 bytes
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0                     // dir_p
    mov x20, x1                     // dir_n
    mov x21, x2                     // db_name_out
    // Default db_name = "beads.db"
    ADDR x9, nd_f_beads_db
    mov x10, #8
    stp x9, x10, [x21]
    // 1. Check config.yaml
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_f_config_yaml
    add x3, sp, #48
    bl nd_join_path
    add x1, sp, #64
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 2f
    tbnz x0, #63, 99f
    ldp x0, x1, [sp, #64]
    add x2, sp, #80                 // YAML_NODE (32B)
    bl SYM(yaml_parse)
    tbnz x0, #63, 99f
    ldr x9, [sp, #80]               // ynode.kind
    cmp x9, #ND_YAML_NULL
    b.eq 2f
    cmp x9, #ND_YAML_MAP
    b.ne 99f
2:  // 2. Check metadata.json
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_f_metadata_json
    add x3, sp, #48
    bl nd_join_path
    add x1, sp, #64
    bl SYM(file_map)
    cmn x0, #E_NOENT
    b.eq 90f
    tbnz x0, #63, 99f
    ldp x0, x1, [sp, #64]
    mov x2, x21
    bl nd_parse_metadata_json
    b 95f
90: mov x0, #1
    b 95f
99: mov x0, #0
95: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// nd_discover_existing_dir(x0=env_beads_or_0, x1=cwd_p, x2=cwd_n, x3=STR *out) -> x0 (1 found, 0 not)
.p2align 2
nd_discover_existing_dir:
    // Frame: 64 saved + 32 locals + STAT_STRUCT (144) = 240 bytes
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // env_beads
    mov x20, x1                     // cwd_p
    mov x21, x2                     // cur_len
    mov x22, x3                     // out
    cbz x19, 10f
    // BEADS_DIR set: check if existing directory
    mov x0, x19
    add x1, sp, #96
    bl SYM(sys_stat)
    cbnz x0, 90f
    add x1, sp, #96
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.ne 90f
    mov x0, x19
    bl nd_c_len
    stp x19, x0, [x22]
    mov x0, #1
    b 95f
10: // Walk up from cwd checking .beads then _beads
    cbz x21, 90f
    mov x0, x20
    mov x1, x21
    ADDR x2, nd_f_dot_beads
    add x3, sp, #64
    bl nd_join_path
    add x1, sp, #96
    bl SYM(sys_stat)
    cbnz x0, 11f
    add x1, sp, #96
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.eq 80f
11: mov x0, x20
    mov x1, x21
    ADDR x2, nd_f_under_beads
    add x3, sp, #64
    bl nd_join_path
    add x1, sp, #96
    bl SYM(sys_stat)
    cbnz x0, 12f
    add x1, sp, #96
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.eq 80f
12: // Pop one path component
    cmp x21, #1
    b.ls 90f
    sub x9, x21, #1
13: cbz x9, 14f
    ldrb w10, [x20, x9]
    CMP_SEP w10
    b.eq 15f
    sub x9, x9, #1
    b 13b
14: // Hit index 0
    ldrb w10, [x20]
    CMP_SEP w10
    b.ne 90f
    mov x21, #1
    b 10b
15: mov x21, x9
    b 10b
80: ldp x0, x1, [sp, #64]
    stp x0, x1, [x22]
    mov x0, #1
    b 95f
90: mov x0, #0
95: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// nd_u64_to_str(x0=val, x1=STR *out): formats unsigned decimal into arena.
.p2align 2
nd_u64_to_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    mov x9, x0                      // buf
    add x10, sp, #63                // write backwards into [sp, #32..63]
    mov x11, #10
    mov x12, #0                     // len
    cbnz x19, 1f
    mov w13, #'0'
    strb w13, [x9]
    mov x12, #1
    b 3f
1:  cbz x19, 2f
    udiv x13, x19, x11
    msub x14, x13, x11, x19
    add w14, w14, #'0'
    strb w14, [x10], #-1
    add x12, x12, #1
    mov x19, x13
    b 1b
2:  add x10, x10, #1
    mov x13, #0
21: cmp x13, x12
    b.hs 3f
    ldrb w14, [x10, x13]
    strb w14, [x9, x13]
    add x13, x13, #1
    b 21b
3:  strb wzr, [x9, x12]
    stp x9, x12, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// nd_emit_schema_mismatch_no_upgrade(w0=found_ver) -> x0 (exit status or NOT_MINE)
.p2align 2
nd_emit_schema_mismatch_no_upgrade:
    // Frame: 32 saved + 160 locals = 192 bytes
    //   [sp, #32..79]:   jvals[3] (48B: "19", found_str, jwrap)
    //   [sp, #80..103]:  keys[3] (24B)
    //   [sp, #112..159]: parts[3] (48B)
    //   [sp, #160..175]: ctx STR (16B)
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    str x19, [sp, #16]
    mov w19, w0
    // jvals[0] = "19"
    ADDR x9, nd_str_19
    mov x10, #2
    stp x9, x10, [sp, #32]
    // jvals[1] = found_ver decimal
    mov x0, x19
    add x1, sp, #48
    bl nd_u64_to_str
    // jvals[2] = err_jtext(NO_UPGRADE_CONTEXT)
    ADDR x0, nd_no_upgrade_ctx
    mov x1, #nd_no_upgrade_ctx_len
    add x2, sp, #64
    bl SYM(err_jtext)
    // keys[3]
    ADDR x9, nd_ek_expected
    ADDR x10, nd_ek_found
    ADDR x11, nd_ek_wrapper_ctx
    stp x9, x10, [sp, #80]
    str x11, [sp, #96]
    add x0, sp, #80
    add x1, sp, #32
    mov x2, #3
    add x3, sp, #160
    bl SYM(err_ctx_object)
    // parts[3] = [NO_UPGRADE_CONTEXT, ": Schema version mismatch: expected 19, found ", found_str]
    ADDR x9, nd_no_upgrade_ctx
    mov x10, #nd_no_upgrade_ctx_len
    stp x9, x10, [sp, #112]
    ADDR x9, nd_sm_mid
    mov x10, #nd_sm_mid_len
    stp x9, x10, [sp, #128]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #144]
    ADDR x0, nd_ec_schema_mismatch
    add x1, sp, #112
    mov x2, #3
    mov x3, #0
    add x4, sp, #160
    bl SYM(error_put)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// nd_env_fmt_one(x0=env_name_eq) -> x0 (0=unset/unknown, 1=plain/text/csv, 2=json, 3=toon)
.p2align 2
nd_env_fmt_one:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl SYM(env_find)
    cbz x0, 90f
    mov x19, x0
    bl nd_c_len
    mov x1, x0
    mov x0, x19
    bl nd_trim_ascii
    mov x19, x0
    mov x20, x1
    cbz x20, 90f
    ADDR x2, nd_fmt_json
    bl nd_ci_eq_c
    cbnz x0, 82f
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_fmt_toon
    bl nd_ci_eq_c
    cbnz x0, 83f
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_fmt_text
    bl nd_ci_eq_c
    cbnz x0, 81f
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_fmt_plain
    bl nd_ci_eq_c
    cbnz x0, 81f
    mov x0, x19
    mov x1, x20
    ADDR x2, nd_fmt_csv
    bl nd_ci_eq_c
    cbnz x0, 81f
90: mov x0, #0
    b 95f
81: mov x0, #1
    b 95f
82: mov x0, #2
    b 95f
83: mov x0, #3
95: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// nd_emit_step_json(w0=status [0 existing, 1 created, 2 updated]): writes quoted word to out
.p2align 2
nd_emit_step_json:
    cmp w0, #1
    b.eq 1f
    cmp w0, #2
    b.eq 2f
    ADDR x0, nd_jq_existing
    mov x1, #nd_jq_existing_len
    b SYM(out_bytes)
1:  ADDR x0, nd_jq_created
    mov x1, #nd_jq_created_len
    b SYM(out_bytes)
2:  ADDR x0, nd_jq_updated
    mov x1, #nd_jq_updated_len
    b SYM(out_bytes)

// nd_emit_init_json(x0=INIT_CTX *ic)
.p2align 2
nd_emit_init_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x0, nd_j_init_open
    mov x1, #nd_j_init_open_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #IC_CANON_DIR]
    bl SYM(out_quoted)
    ADDR x0, nd_j_init_db
    mov x1, #nd_j_init_db_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #IC_CANON_DB]
    bl SYM(out_quoted)
    ADDR x0, nd_j_init_pfx
    mov x1, #nd_j_init_pfx_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #IC_PREFIX]
    bl SYM(out_quoted)
    ADDR x0, nd_j_init_f_dir
    mov x1, #nd_j_init_f_dir_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_DIR_CR]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_f_db
    mov x1, #nd_j_init_f_db_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_DB_CR]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_f_meta
    mov x1, #nd_j_init_f_meta_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_META_ST]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_f_cfg
    mov x1, #nd_j_init_f_cfg_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_CFG_CR]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_f_git
    mov x1, #nd_j_init_f_git_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_GIT_CR]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_f_jl
    mov x1, #nd_j_init_f_jl_len
    bl SYM(out_bytes)
    ldr w0, [x19, #IC_JSONL_CR]
    bl nd_emit_step_json
    ADDR x0, nd_j_init_close
    mov x1, #nd_j_init_close_len
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// nd_emit_init_plain(x0=INIT_CTX *ic)
.p2align 2
nd_emit_init_plain:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x0, nd_p_pfx
    mov x1, #nd_p_pfx_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #IC_PREFIX]
    bl SYM(out_bytes)
    ADDR x0, nd_p_dir
    mov x1, #nd_p_dir_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #IC_DISPLAY]
    bl SYM(out_bytes)
    ADDR x0, nd_nl
    mov x1, #1
    bl SYM(out_bytes)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// nd_emit_init_rich(x0=INIT_CTX *ic): what init says at a terminal (init.rs render_init_rich). rich_mode and rich_width have answered
.p2align 2
nd_emit_init_rich:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0
    ADDR x1, nd_rich_head
    add x2, x19, #IC_DISPLAY
    bl SYM(txt_fmt)
    ADDR x21, nd_rich_steps
1:  ldr x9, [x21]
    cbz x9, 2f
    ldr w9, [x19, x9]               // 0 it was there, 1 created, 2 updated
    ADDR x10, nd_rich_styles
    ldrh w10, [x10, x9, lsl #1]
    ADDR x3, nd_rich_tags
    add x3, x3, x9, lsl #2
    mov x4, #4
    stp x10, x3, [sp, #48]          // [sp, #48]: style, tag (STR), label (STR)
    str x4, [sp, #64]
    ldp x3, x4, [x21, #8]
    stp x3, x4, [sp, #72]
    mov x0, x20
    ADDR x1, nd_rich_step
    add x2, sp, #48
    bl SYM(txt_fmt)
    add x21, x21, #24
    b 1b
2:  mov x0, x20
    ADDR x1, nd_rich_rest
    add x2, x19, #IC_PREFIX
    bl SYM(txt_fmt)
    mov x0, #ST_NONE
    ADDR x1, nd_r_title
    mov x2, #nd_r_title_len
    bl SYM(txt_of)
    mov x1, x0
    mov x0, x20
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// nd_db_is_set() -> 1 if BD_DB or a db: in the settings names another database, where br then locks first; else 0. Settings that can't be read count
// as none: this command goes on without them
nd_db_is_set:
    sub sp, sp, #(48 + SU_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16]: STR. [sp, #32]: the output's length. [sp, #40]: the flags, which reading the settings sets, too. [sp, #48]: SETUP
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_LEN]
    ldr x11, [x9, #CTX_FLAGS]
    stp x10, x11, [sp, #32]
    add x0, sp, #48
    bl SYM(setup_settings)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [sp, #32]
    str x10, [x9, #CTX_OUT_LEN]
    str x11, [x9, #CTX_FLAGS]
    str xzr, [x9, #CTX_FAULT]
    stp xzr, xzr, [x9, #CTX_NOTE]
    cbnz x0, 8f
    add x0, sp, #16
    bl SYM(setup_db_setting)
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(48 + SU_SIZE)
    ret

// int64_t newdb_merge_waits(const DB *db): 1 if its metadata has a row of an interrupted `sync --merge`, 0 if not, -1 if that can't be read: `br` asks by the index of its keys
//   x19 db  x20 pager
FN(newdb_merge_waits)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 8f
    mov x0, #PG_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x0, x19
    mov x1, x20
    bl SYM(pager_open)
    tbnz x0, #63, 8f
    mov x0, x20
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, nd_mk_merge_v2
    mov x3, #nd_mk_merge_v2_len
    bl L_nd_find_kv_rowid
    tbnz x0, #63, 8f
    cbnz x0, 7f
    mov x0, x20
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, nd_mk_merge_v1
    mov x3, #nd_mk_merge_v1_len
    bl L_nd_find_kv_rowid
    tbnz x0, #63, 8f
    cbz x0, 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(newdb_merge_waits)

RODATA
nd_s_log: .asciz "-wal"
nd_s_shm: .asciz "-shm"
TEXT
// nd_gate(x0 = SETUP * with folder and database, x1 = DB *, x2 = --force) -> 0 if br comes to init itself: it looks at the tracker of this folder first, as
// before each command that changes something, for its schema and for a pending merge. Else NOT_MINE, with br's error kept or not
//   x19 setup  x20 db
.p2align 2
nd_gate:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov w21, w2
    mov x0, #AT_FDCWD
    ldr x1, [x19, #SU_DB]
    add x2, sp, #64
    bl SYM(sys_statat)
    cbnz x0, 8f                     // there is none
    add x9, sp, #64
    ND_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    NUMBER w11, S_IFREG
    cmp w10, w11
    b.ne 7f
    mov w9, #1
    str w9, [x19, #SU_HAS_DB]
    ldr x0, [x19, #SU_DB]
    bl SYM(file_is_foreign)
    cbz x0, 1f
    cbz w21, 8f                     // no database at all: it has no merge
    ldr x9, [sp, #(64 + STAT_SIZE_OFF)]
    cbnz x9, 5f                     // but --force opens it
    ldp x0, x1, [x19, #SU_DB]       // an empty one is a new database for the engine, unless its log has something
    ADDR x2, nd_s_log
    add x3, sp, #40
    bl nd_join_cstr
    mov x0, #AT_FDCWD
    ldr x1, [sp, #40]
    add x2, sp, #64
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 8f
    cbnz x0, 5f
    ldr x9, [sp, #(64 + STAT_SIZE_OFF)]
    cmp x9, #32
    b.ls 8f
    b 5f
1:  mov x0, x19
    mov x1, #1
    bl SYM(heal_startup)            // schemas
    cbnz x0, 7f
    ldr x0, [x19, #SU_DB]
    mov x1, x20
    bl SYM(db_open)
    cbnz x0, 5f
    mov x0, x20
    bl SYM(newdb_merge_waits)
    cbz x0, 8f
5:  bl SYM(setup_no_db)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    ubfx x9, x9, #1, #1             // F_NO_DB
    orr x0, x0, x9
    lsl x1, x0, #1                  // DMG_NO_DB
    mov x0, x19
    bl SYM(damage_open_failed)
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  str wzr, [x19, #SU_HAS_DB]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// ============================================================================
// `cmd_init(void)` — full `br init` command handler (S33.1..S33.3, S50.2)
// ============================================================================
FN(cmd_init)
    // Frame: 96 saved + 160 locals + STAT_STRUCT (144) = 400 bytes
    //   [sp, #96..111]:  STR tmp1
    //   [sp, #112..127]: STR tmp2
    //   [sp, #128..143]: STR tmp3 (e.g. meta_db_name / emsg / db_bytes)
    //   [sp, #144..151]: uint32_t ver_out (at #144), uint32_t schema_mismatch_ver (at #148)
    //   [sp, #152..159]: const char *env_beads_cstr
    //   [sp, #160..167]: const char *asked_prefix
    //   [sp, #168..255]: spare / commit_setup? No, reuse IC_LOCK_SETUP after lock!
    //   [sp, #256..399]: STAT_STRUCT (144 bytes)
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    // Allocate zeroed INIT_CTX in arena
    mov x0, #IC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // ic

    // 1. Parse command line via line_command(CMD_INIT, &ic->line)
    mov x0, #CMD_INIT
    add x1, x19, #IC_LINE
    bl SYM(line_command)
    tbnz x0, #63, .Lci_notmine
    ldr w9, [x19, #(IC_LINE + L_NWORDS)]
    cbnz w9, .Lci_notmine

    // Reject port-only --jsonl (defer to clap usage error)
    add x0, x19, #IC_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_flag)
    cbnz x0, .Lci_notmine

    // Check RUST_LOG (non-empty -> NOT_MINE)
    ADDR x0, nd_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .Lci_notmine
1:  mov w0, #OPT_DB                 // the locks that br takes first lie beside this database
    bl SYM(line_global)
    str x0, [x19, #IC_ASKED_DB]
    cbz x0, 20f
    add x0, x19, #IC_CACHE          // empty until now
    mov x1, x0
    bl SYM(cache_folder)
    ldr x9, [x19, #IC_CACHE]
    cbnz x9, .Lci_notmine
20: bl nd_db_is_set
    cbnz x0, .Lci_notmine
    // 2. Determine output mode and flags
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]       // F_JSON=1, F_NO_DB=2, F_QUIET=4, F_NO_COLOR=8
    // Also check --robot and --format json
    tbnz x20, #0, 21f
    add x0, x19, #IC_LINE
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    cbnz x0, 21f
    add x0, x19, #IC_LINE
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 22f
    mov x21, x0
    bl nd_c_len
    mov x1, x0
    mov x0, x21
    ADDR x2, nd_fmt_json
    bl nd_ci_eq_c
    cbz x0, 22f
21: mov w9, #IM_JSON
    str w9, [x19, #IC_MODE]
    b 29f
22: tbnz x20, #2, 23f               // F_QUIET
    b 24f
23: mov w9, #IM_QUIET
    str w9, [x19, #IC_MODE]
    b 29f
24: // Check BR_OUTPUT_FORMAT then TOON_DEFAULT_FORMAT
    ADDR x0, nd_env_br_fmt
    bl nd_env_fmt_one
    cbnz x0, 241f
    ADDR x0, nd_env_toon_fmt
    bl nd_env_fmt_one
241:
    cmp x0, #2
    b.eq 21b                        // IM_JSON
    cmp x0, #3
    b.ne 25f
    mov w9, #IM_TOON
    str w9, [x19, #IC_MODE]
    b 29f
25: bl SYM(rich_mode)
    tbnz x0, #63, .Lci_notmine
    cbz x0, 28f
    bl SYM(rich_width)              // a terminal without a size: not a file is touched yet
    tbnz x0, #63, .Lci_notmine
    mov w9, #IM_RICH
    str w9, [x19, #IC_MODE]
    b 29f
28: mov w9, #IM_PLAIN
    str w9, [x19, #IC_MODE]

29: // Read --prefix and --force
    add x0, x19, #IC_LINE
    mov w1, #OPT_PREFIX
    bl SYM(line_value)
    str x0, [sp, #160]              // asked_prefix (or 0)
    add x0, x19, #IC_LINE
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    cmp x0, #0
    cset w9, ne
    str w9, [x19, #IC_FORCE]

    // 3. Resolve BEADS_DIR and canonical cwd
    str xzr, [sp, #152]             // env_beads_cstr = 0
    ADDR x0, nd_env_beads_dir
    bl SYM(env_find)
    cbz x0, 31f
    mov x20, x0
    bl nd_c_len
    mov x1, x0
    mov x0, x20
    bl nd_trim_ascii
    cbz x1, 31f
    mov x20, x0
    mov x21, x1
    add x0, x21, #1
    bl SYM(arena_alloc)
    str x0, [sp, #152]
    stp x0, x21, [x19, #IC_TARGET]
    stp x0, x21, [x19, #IC_DISPLAY]
    mov x1, x20
    mov x2, x21
    bl nd_memcpy
31: ADDR x0, nd_dot
    add x1, x19, #IC_CWD
    bl SYM(file_canon_dir)
    tbnz x0, #63, .Lci_notmine
    ldr x9, [sp, #152]
    cbnz x9, 32f
    // target = cwd + "/.beads", display = "./.beads"
    ldp x0, x1, [x19, #IC_CWD]
    ADDR x2, nd_f_dot_beads
    add x3, x19, #IC_TARGET
    bl nd_join_path
    ADDR x9, nd_disp_dot_beads
    mov x10, #nd_disp_dot_beads_len
    stp x9, x10, [x19, #IC_DISPLAY]

32: // Compute prefix = prefix_of(asked_prefix, basename(cwd))
    ldp x20, x21, [x19, #IC_CWD]
    mov x9, x21
321:
    cbz x9, 322f
    sub x10, x9, #1
    ldrb w11, [x20, x10]
    CMP_SEP w11
    b.eq 322f
    mov x9, x10
    b 321b
322:
    add x1, x20, x9                 // dir_name.p
    sub x2, x21, x9                 // dir_name.n
    ldr x0, [sp, #160]              // asked_prefix
    add x3, x19, #IC_PREFIX
    bl nd_prefix_of

    // panel.S reads UTF-8 only
    ldr w9, [x19, #IC_MODE]
    cmp w9, #IM_RICH
    b.ne 33f
    ldp x0, x1, [x19, #IC_DISPLAY]
    bl SYM(k_utf8)
    cbz x0, .Lci_notmine
    ldp x0, x1, [x19, #IC_PREFIX]
    bl SYM(k_utf8)
    cbz x0, .Lci_notmine

33: // Build db_path = target + "/beads.db"
    add x0, x19, #IC_TARGET
    add x1, x19, #IC_CACHE
    bl SYM(cache_folder)
    add x9, x19, #IC_CACHE
    ldp x0, x1, [x9]
    ADDR x2, nd_f_beads_db
    add x3, x19, #IC_DB_PATH
    bl nd_join_path

    // 4. Pre-check existing DB on `init --force` BEFORE taking any locks so NOT_MINE never locks disk!
    str wzr, [sp, #148]             // schema_mismatch_ver = 0
    str xzr, [sp, #168]             // 1: the database is a file of 0 bytes, which gets its tables like one that wasn't there
    mov x0, #AT_FDCWD
    ldr x1, [x19, #IC_DB_PATH]
    add x2, sp, #256
    bl SYM(sys_statat)
    cbnz x0, 339f
    add x1, sp, #256
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFREG
    b.eq 339f
    mov w9, #1
    str w9, [x19, #IC_ODD]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbz x9, #1, 40f                 // br says so when it asks what a killed br has left (recover_startup). With --no-db it says so in other words
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x9, x10, [x19, #IC_TARGET]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldp x9, x10, [x19, #IC_DB_PATH]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_LOCK_SETUP
    add x1, sp, #96
    bl SYM(file_check_db_leaf_err)
    cbz x0, .Lci_notmine
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lci_ret
339:
    add x0, x19, #IC_LOCK_SETUP     // 2: a file that can't be opened to be written. br finds out behind its locks, before it asks anything else
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x9, x10, [x19, #IC_TARGET]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldp x9, x10, [x19, #IC_DB_PATH]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_LOCK_SETUP
    add x1, sp, #96
    bl SYM(file_db_shut)
    lsl w0, w0, #1
    str w0, [x19, #IC_ODD]
    cbnz w0, 40f
    ldr x0, [x19, #IC_TARGET]
    add x1, sp, #256
    bl SYM(sys_stat)
    cbnz x0, 40f
    add x1, sp, #256
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.ne 40f
    ldr x0, [x19, #IC_DB_PATH]
    add x1, sp, #256
    bl SYM(sys_stat)
    cbnz x0, 40f
    ldr w9, [x19, #IC_FORCE]
    cbz w9, 40f                     // !force -> ALREADY_INITIALIZED (known!)
    // db exists && force: pre-check schema version, db_open, and pending sync merge!
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x9, x10, [x19, #IC_TARGET]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldp x9, x10, [x19, #IC_DB_PATH]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_LOCK_SETUP
    bl SYM(db_file_empty)
    cmp x0, #1
    b.ne 338f
    str x0, [sp, #168]
    b 40f
338:
    ldr x0, [x19, #IC_DB_PATH]
    add x1, sp, #144
    bl SYM(newdb_schema_version)
    tbnz x0, #63, 339f
    ldr w20, [sp, #144]             // ver
    cmp w20, #ND_SCHEMA_VER
    b.eq 34f
    // Non-19 schema version: known exact SCHEMA_MISMATCH error! Proceed to take startup locks then emit error.
    str w20, [sp, #148]
    b 40f
339: ldp x0, x1, [x19, #IC_DB_PATH]   // it isn't a database, or an empty file beside a log
    ADDR x2, nd_s_shm
    add x3, sp, #96
    bl nd_join_cstr
    mov x0, #AT_FDCWD
    ldr x1, [sp, #96]
    add x2, sp, #256
    bl SYM(sys_statat)
    cbz x0, 3391f
    ldp x0, x1, [x19, #IC_DB_PATH]
    ADDR x2, nd_s_log
    add x3, sp, #96
    bl nd_join_cstr
    mov x0, #AT_FDCWD
    ldr x1, [sp, #96]
    add x2, sp, #256
    bl SYM(sys_statat)
    cbnz x0, 3391f
    ldr x9, [sp, #(256 + STAT_SIZE_OFF)]
    cmp x9, #32
    b.hi 39f                        // frames without a -shm: it is the engine's recovery that refuses, and damage_open_failed has its words
3391: mov w9, #1
    str w9, [x19, #(IC_LOCK_SETUP + SU_HAS_DB)]
    add x0, x19, #IC_LOCK_SETUP
    bl SYM(wal_check_no_header)
    cbnz x0, .Lci_notmine           // br's words are kept
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #0
    bl SYM(wal_not_database)
    cbz x0, 39f                     // corrupt header -> let damage_open_failed diagnose & emit SYNC_CONFLICT!
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #1
    bl SYM(wal_not_database_says)
    b .Lci_ret
34: // Schema 19: verify db_open + pager_open + no sync_merge_pending_v1/v2 BEFORE locking
    ldr x0, [x19, #IC_DB_PATH]
    add x1, x19, #IC_DB
    bl SYM(db_open)
    cbnz x0, 39f
    add x0, x19, #IC_DB
    bl SYM(db_witness_fits)
    cbnz x0, 39f
    add x0, x19, #IC_DB
    add x1, x19, #IC_PAGER
    bl SYM(pager_open)
    tbnz x0, #63, 39f
    add x0, x19, #IC_PAGER
    ldr w1, [x19, #(IC_DB + DB_ROOT_METADATA)]
    ADDR x2, nd_mk_merge_v2
    mov x3, #nd_mk_merge_v2_len
    bl L_nd_find_kv_rowid
    cbnz x0, 39f                    // found (>0) or error (<0)
    add x0, x19, #IC_PAGER
    ldr w1, [x19, #(IC_DB + DB_ROOT_METADATA)]
    ADDR x2, nd_mk_merge_v1
    mov x3, #nd_mk_merge_v1_len
    bl L_nd_find_kv_rowid
    cbz x0, 40f
39: mov w9, #-1                     // not ported, unless br refuses before it comes there
    str w9, [sp, #148]

40: // 5. Discover existing workspace and acquire startup locks (HOLD_TWO) if setup is readable
    ldr x0, [x19, #IC_ASKED_DB]
    cbz x0, 401f
    add x1, sp, #96
    bl SYM(setup_dir_of_db)
    cbz x0, 401f
    ldr x0, [sp, #96]
    add x1, sp, #256
    bl SYM(sys_stat)
    cbnz x0, 50f                    // no tracker: no locks
    add x1, sp, #256
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.ne 50f
    b 402f
401:
    ldr x0, [sp, #152]              // env_beads_cstr
    ldp x1, x2, [x19, #IC_CWD]
    add x3, sp, #96                 // discovered STR
    bl nd_discover_existing_dir
    cbz x0, 50f
402:
    ldp x0, x1, [sp, #96]
    add x2, sp, #96
    bl SYM(setup_follow_redirects)
    cbz x0, 50f                     // where its redirect leads, or no lock
    ldp x0, x1, [sp, #96]
    add x2, sp, #128                // meta_db_name STR
    bl nd_is_readable_setup
    cbz x0, 50f
    // Populate lock_setup and call hold_take(HOLD_TWO)
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x0, x1, [sp, #96]
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldr x20, [x19, #IC_ASKED_DB]
    cbz x20, 403f
    mov x0, x20
    bl nd_c_len
    mov x21, x0
404: cmp x21, #1
    b.ls 405f
    add x9, x20, x21
    ldurb w9, [x9, #-1]
    CMP_SEP w9
    b.ne 405f
    sub x21, x21, #1
    b 404b
405: add x0, x21, #1
    bl SYM(arena_alloc)             // zeros
    stp x0, x21, [x19, #(IC_LOCK_SETUP + SU_DB)]
    mov x1, x20
    mov x2, x21
    bl nd_memcpy
    mov x9, x21
406: cbz x9, 407f
    sub x9, x9, #1
    ldrb w10, [x20, x9]
    CMP_SEP w10
    b.ne 406b
    b 42f
407: ldp x0, x1, [x19, #IC_CWD]
    ldr x2, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x3, x19, #(IC_LOCK_SETUP + SU_DB)
    bl nd_join_path
    b 42f
403: add x0, sp, #96
    mov x1, x0
    bl SYM(cache_folder)
    ldp x0, x1, [sp, #96]
    ldr x2, [sp, #128]              // meta_db_name cstr
    ldrb w9, [x2]
    CMP_ABS x2, w9
    b.ne 41f
    ldp x0, x1, [sp, #128]          // a whole path
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DB)]
    b 42f
41: add x3, x19, #(IC_LOCK_SETUP + SU_DB)
    bl nd_join_path
42: add x0, x19, #IC_LOCK_SETUP
    mov x1, #1
    bl SYM(setup_db_folder_error)
    tbnz x0, #63, .Lci_notmine
    cbnz x0, .Lci_ret
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #0
    bl SYM(recover_startup)
    ldr w9, [x19, #IC_ODD]
    cmp w9, #1
    b.eq .Lci_notmine
    add x0, x19, #IC_LOCK_SETUP
    ldr x9, [x19, #IC_ASKED_DB]
    cbz x9, 408f
    ldr x0, [x19, #IC_DB_PATH]
    add x1, sp, #256
    bl SYM(sys_stat)
    mov w2, #0
    cbnz x0, 409f
408: ldr w2, [x19, #IC_FORCE]
409: add x0, x19, #IC_LOCK_SETUP
    add x1, x19, #IC_DB
    bl nd_gate
    cbnz x0, .Lci_notmine
    ldr w9, [sp, #148]
    cmn w9, #1
    b.eq .Lci_notmine
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #HOLD_TWO
    add x2, x19, #IC_HOLD
    bl SYM(hold_take)
    tbnz x0, #63, .Lci_notmine
    cbnz x0, .Lci_ret               // hold_take emitted br's lock error
    mov w9, #1
    str w9, [x19, #IC_HAVE_HOLD]
    ldr x0, [x19, #(IC_LOCK_SETUP + SU_DB)]
    bl SYM(commit_tighten_ns)
    add x0, x19, #IC_LOCK_SETUP
    add x1, sp, #96
    bl SYM(file_db_shut)
    cbz x0, 50f
    bl .Lci_drop_hold
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lci_ret

50: ldr w9, [x19, #IC_ODD]
    cbnz w9, .Lci_notmine
    // 6. Check target_beads directory and existing beads.db
    ldr x0, [x19, #IC_TARGET]
    add x1, sp, #256
    bl SYM(sys_stat)
    cbnz x0, 52f
    add x1, sp, #256
    ND_LOAD_MODE w9, x1
    and w9, w9, #S_IFMT
    cmp w9, #S_IFDIR
    b.eq 51f
    // Exists and is not a directory -> IO_ERROR("File exists (os error 17)")
    mov x0, #-E_EXIST
    b .Lci_io_err
51: ldr w9, [sp, #148]
    cmn w9, #1
    b.eq .Lci_notmine
    mov w9, #1
    str w9, [x19, #IC_DIR_EXISTED]
    ldr x0, [x19, #IC_DB_PATH]
    add x1, sp, #256
    bl SYM(sys_stat)
    cbnz x0, 52f
    mov w9, #1
    str w9, [x19, #IC_DB_EXISTED]
52: ldr w9, [x19, #IC_DB_EXISTED]
    cbz w9, 60f
    ldr w10, [x19, #IC_FORCE]
    cbnz w10, 53f
    // Already initialized!
    bl .Lci_drop_hold
    add x0, x19, #IC_DISPLAY
    add x1, sp, #96
    bl SYM(cache_folder)
    ldp x0, x1, [sp, #96]
    ADDR x2, nd_f_beads_db
    add x3, sp, #96
    bl nd_join_path
    ldp x0, x1, [sp, #96]
    bl SYM(error_already_initialized)
    b .Lci_ret

53: // db_existed && force
    ldr x9, [sp, #168]
    cbnz x9, 60f
    ldr w20, [sp, #148]             // pre-checked schema_mismatch_ver
    cbz w20, 54f
    bl .Lci_drop_hold
    mov w0, w20
    bl nd_emit_schema_mismatch_no_upgrade
    b .Lci_ret
54: // Re-open existing schema-19 DB under lock, update config.issue_prefix, commit via pager_commit
    add x0, x19, #IC_LOCK_SETUP
    add x1, sp, #96
    bl SYM(file_lease_refused)
    cmp x0, #1
    b.ne 541f
    bl .Lci_drop_hold
    ldp x0, x1, [sp, #96]
    bl SYM(error_config)
    b .Lci_ret
541:
    ldr x0, [x19, #IC_DB_PATH]
    add x1, x19, #IC_DB
    bl SYM(db_open)
    cbnz x0, .Lci_db_io_fail
    add x0, x19, #IC_DB
    add x1, x19, #IC_PAGER
    bl SYM(pager_open)
    tbnz x0, #63, .Lci_db_io_fail
    ldp x0, x1, [x19, #IC_PREFIX]
    add x2, sp, #96                 // norm_pfx STR
    bl nd_normalize_db_prefix
    add x0, x19, #IC_PAGER
    add x1, x19, #IC_DB
    ADDR x2, nd_ck_issue_prefix
    mov x3, #nd_ck_issue_prefix_len
    ldp x4, x5, [sp, #96]
    bl SYM(newdb_set_config)
    tbnz x0, #63, .Lci_db_io_fail
    // Set up commit SETUP (reuse IC_LOCK_SETUP)
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x0, x1, [x19, #IC_TARGET]
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldp x0, x1, [x19, #IC_DB_PATH]
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_PAGER
    add x1, x19, #IC_LOCK_SETUP
    ldr w9, [x19, #IC_HAVE_HOLD]
    add x2, x19, #IC_HOLD
    cmp w9, #0
    csel x2, x2, xzr, ne
    bl SYM(pager_commit)
    tbnz x0, #63, .Lci_io_err
    b 70f

60: // 7. Create target_beads dir if needed, quarantine orphaned sidecars, build & write fresh beads.db
    ldr w9, [x19, #IC_DIR_EXISTED]
    cbnz w9, 61f
    ldr x0, [x19, #IC_TARGET]
    mov x1, #0777
    bl SYM(sys_mkdir)
    tbnz x0, #63, .Lci_io_err
61: ldr x0, [x19, #IC_DB_PATH]
    bl SYM(file_folders)
    cbnz x0, .Lci_io_err
    add x0, x19, #IC_LOCK_SETUP     // the lease of those that have the database open, alone, before there is one
    mov x1, #SU_SIZE
    bl nd_memzero
    ldp x0, x1, [x19, #IC_TARGET]
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DIR)]
    ldp x0, x1, [x19, #IC_DB_PATH]
    stp x0, x1, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_LOCK_SETUP
    mov x1, #HOLD_OPENERS_EX
    mov x10, #(HOLD_OPENERS_EX | HOLD_ADD)
    ldr w9, [x19, #IC_HAVE_HOLD]
    cmp w9, #0
    csel x1, x10, x1, ne
    str wzr, [x19, #IC_HAVE_HOLD]   // without it hold_take lets go of the others, too
    add x2, x19, #IC_HOLD
    bl SYM(hold_take)
    tbnz x0, #63, .Lci_notmine
    cbnz x0, .Lci_ret
    mov w9, #1
    str w9, [x19, #IC_HAVE_HOLD]
    ldp x9, x10, [x19, #IC_DB_PATH]
    stp x9, x10, [x19, #(IC_LOCK_SETUP + SU_DB)]
    add x0, x19, #IC_LOCK_SETUP     // only its database is asked
    bl SYM(file_quarantine_orphans)
    cbnz x0, .Lci_notmine
    add x0, x19, #IC_PAGER
    add x1, x19, #IC_DB
    ldp x2, x3, [x19, #IC_PREFIX]
    bl SYM(newdb_init_db)
    tbnz x0, #63, .Lci_db_io_fail
    add x0, x19, #IC_PAGER
    add x1, sp, #128                // db_bytes STR
    bl SYM(newdb_serialize)
    tbnz x0, #63, .Lci_db_io_fail
#ifndef OS_WIN
    ldr x9, [sp, #128]              // with a -wal, as every other new one (commit.S)
    mov w10, #0x0202
    strh w10, [x9, #18]
#endif
    ldr x0, [x19, #IC_DB_PATH]
    ldp x1, x2, [sp, #128]
    mov x3, #0                      // default umask (0644), NOT 0600!
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    ldr x0, [x19, #(IC_DB_PATH + 8)]
    add x0, x0, #32
    bl SYM(arena_alloc)             // with room for a suffix
    mov x20, x0
    ldp x1, x2, [x19, #IC_DB_PATH]
    bl nd_memcpy
    add x0, x19, #IC_PAGER
    add x1, x19, #IC_LOCK_SETUP
    mov x2, x20
    ldr x3, [x19, #IC_TARGET]
    bl SYM(commit_new_log)
    mov x0, x20
    ldr x1, [x19, #(IC_DB_PATH + 8)]
    mov x2, #1
    bl SYM(commit_mark_db)

70: // 8. Write / update metadata.json, config.yaml, .gitignore, issues.jsonl
    ldr w9, [x19, #IC_DIR_EXISTED]
    eor w9, w9, #1
    str w9, [x19, #IC_DIR_CR]
    ldr w9, [x19, #IC_DB_EXISTED]
    eor w9, w9, #1
    str w9, [x19, #IC_DB_CR]

    // 8a. metadata.json
    ldp x0, x1, [x19, #IC_TARGET]
    ADDR x2, nd_f_metadata_json
    add x3, sp, #96
    bl nd_join_path
    mov x20, x0                     // meta_path
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #256
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 71f
    mov x0, x20
    ADDR x1, nd_tpl_meta
    mov x2, #nd_tpl_meta_len
    mov x3, #0
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    mov w9, #1
    str w9, [x19, #IC_META_ST]
    b 72f
71: tbnz x0, #63, .Lci_io_err
    ldr w9, [x19, #IC_FORCE]
    cbz w9, 72f
    add x2, sp, #256
    ND_LOAD_MODE w9, x2
    and w10, w9, #S_IFMT
    cmp w10, #S_IFREG
    and w9, w9, #07777
    csel x3, x9, xzr, eq            // preserve regular file mode, else 0 (e.g. dangling symlink)
    mov x0, x20
    ADDR x1, nd_tpl_meta
    mov x2, #nd_tpl_meta_len
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    mov w9, #2
    str w9, [x19, #IC_META_ST]

72: // 8b. config.yaml
    ldp x0, x1, [x19, #IC_TARGET]
    ADDR x2, nd_f_config_yaml
    add x3, sp, #96
    bl nd_join_path
    mov x20, x0                     // cfg_path
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #256
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 73f
    // Build config.yaml content in arena
    ldp x21, x22, [x19, #IC_PREFIX]
    mov x24, #nd_tpl_cfg1_len
    mov x25, #nd_tpl_cfg2_len
    add x0, x22, x24
    add x0, x0, x25
    add x0, x0, #8
    bl SYM(arena_alloc)
    mov x23, x0                     // buf
    ADDR x1, nd_tpl_cfg1
    mov x2, x24
    bl nd_memcpy
    add x0, x23, x24
    mov x1, x21
    mov x2, x22
    bl nd_memcpy
    add x0, x23, x24
    add x0, x0, x22
    ADDR x1, nd_tpl_cfg2
    mov x2, x25
    bl nd_memcpy
    mov x0, x20
    mov x1, x23
    add x2, x22, x24
    add x2, x2, x25
    mov x3, #0
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    mov w9, #1
    str w9, [x19, #IC_CFG_CR]
    b 74f
73: tbnz x0, #63, .Lci_io_err

74: // 8c. .gitignore
    ldp x0, x1, [x19, #IC_TARGET]
    ADDR x2, nd_f_gitignore
    add x3, sp, #96
    bl nd_join_path
    mov x20, x0
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #256
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 75f
    mov x0, x20
    ADDR x1, nd_tpl_gitignore
    mov x2, #nd_tpl_gitignore_len
    mov x3, #0
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    mov w9, #1
    str w9, [x19, #IC_GIT_CR]
    b 76f
75: tbnz x0, #63, .Lci_io_err

76: // 8d. issues.jsonl
    ldp x0, x1, [x19, #IC_TARGET]
    ADDR x2, nd_f_issues_jsonl
    add x3, sp, #96
    bl nd_join_path
    mov x20, x0
    mov x0, #AT_FDCWD
    mov x1, x20
    add x2, sp, #256
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 77f
    mov x0, x20
    ADDR x1, nd_dot
    mov x2, #0
    mov x3, #0
    bl SYM(file_put_mode)
    tbnz x0, #63, .Lci_io_err
    mov w9, #1
    str w9, [x19, #IC_JSONL_CR]
    b 80f
77: tbnz x0, #63, .Lci_io_err

80: // 9. Drop startup locks
    bl .Lci_drop_hold

    // 10. Render output
    ldr w9, [x19, #IC_MODE]
    cmp w9, #IM_QUIET
    b.eq .Lci_ok
    cmp w9, #IM_PLAIN
    b.ne 81f
    mov x0, x19
    bl nd_emit_init_plain
    b .Lci_ok
81: cmp w9, #IM_RICH
    b.ne 82f
    mov x0, x19
    bl nd_emit_init_rich
    b .Lci_ok
82: // IM_JSON or IM_TOON: canonicalize target_beads
    ldr x0, [x19, #IC_TARGET]
    add x1, x19, #IC_CANON_DIR
    bl SYM(file_canon_dir)
    tbz x0, #63, 83f
    ldp x0, x1, [x19, #IC_TARGET]
    stp x0, x1, [x19, #IC_CANON_DIR]
83: ldr x0, [x19, #IC_CACHE]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, .Lci_io_err
    ldp x0, x1, [sp, #96]
    ADDR x2, nd_f_beads_db
    add x3, x19, #IC_CANON_DB
    bl nd_join_path
    mov x0, x19
    bl nd_emit_init_json
    ldr w9, [x19, #IC_MODE]
    cmp w9, #IM_TOON
    b.ne .Lci_ok
    mov x0, #0
    mov x1, #0
    bl SYM(toon_answer)
    tbnz x0, #63, .Lci_notmine
.Lci_ok:
    mov x0, #0
    b .Lci_ret

.Lci_db_io_fail:
    mov x0, #-5                     // -EIO fallback
.Lci_io_err:
    mov x20, x0                     // neg_errno
    bl .Lci_drop_hold
    mov x0, x20
    add x1, sp, #128
    bl SYM(error_os)
    tbnz x0, #63, .Lci_notmine
    ldp x0, x1, [sp, #128]
    bl SYM(error_io)
    b .Lci_ret

.Lci_notmine:
    mov x0, #NOT_MINE
.Lci_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret

// Local helper inside cmd_init frame (preserves x19): drops hold if held
.Lci_drop_hold:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr w9, [x19, #IC_HAVE_HOLD]
    cbz w9, 1f
    str wzr, [x19, #IC_HAVE_HOLD]
    add x0, x19, #IC_HOLD
    bl SYM(hold_drop)
1:  ldp x29, x30, [sp], #16
    ret
END(cmd_init)

// const void *newdb_master_table(void): returns pointer to the 73-entry schema-19 master table.
FN(newdb_master_table)
    ADDR x0, nd_master_table
    ret
END(newdb_master_table)

// const STR *newdb_issues_text(void): the text of `issues` in that table
FN(newdb_issues_text)
    ADDR x0, nd_issues_str
    ret
END(newdb_issues_text)

// const void *newdb_own_row(const uint8_t *name, uint64_t len, int64_t kind): the line of that table with br's own object of this name.
// kind 0 a table, 1 an index, -1 either. 0 if br has none
//   x19 the line  x20 name  x21 len  x22 kind  x23 lines left
FN(newdb_own_row)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x20, x0
    mov x21, x1
    mov x22, x2
    ADDR x19, nd_master_table
    mov x23, #73
1:  ldr w9, [x19]
    tbnz x22, #63, 2f
    cmp x9, x22
    b.ne 3f
2:  ldr x0, [x19, #8]
    bl SYM(c_length)
    cmp x0, x21
    b.ne 3f
    mov x2, x0
    ldr x0, [x19, #8]
    mov x1, x20
    bl SYM(k_equal)
    cbnz x0, 4f
3:  add x19, x19, #40
    sub x23, x23, #1
    cbnz x23, 1b
    mov x0, #0
    b 5f
4:  mov x0, x19
5:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(newdb_own_row)

// ============================================================================
// SECTION 4: Read-only Data, Templates & Verbatim MASTER_19
// ============================================================================
RODATA
.p2align 3
nd_sqlite_magic:     .ascii "SQLite format 3\0"
nd_str_table:        .ascii "table"
nd_str_index:        .ascii "index"
nd_str_br:           .ascii "br"
nd_str_19:           .ascii "19"
nd_kw_true:          .ascii "true"
nd_kw_false:         .ascii "false"
nd_kw_null:          .ascii "null"
nd_mk_database:      .ascii "database"
nd_mk_jsonl_export:  .ascii "jsonl_export"

nd_dot:              .asciz "."
nd_f_dot_beads:      .asciz ".beads"
nd_f_under_beads:    .asciz "_beads"
nd_f_beads_db:       .asciz "beads.db"
nd_f_config_yaml:    .asciz "config.yaml"
nd_f_metadata_json:  .asciz "metadata.json"
nd_f_gitignore:      .asciz ".gitignore"
nd_f_issues_jsonl:   .asciz "issues.jsonl"

nd_env_beads_dir:    .asciz "BEADS_DIR="
nd_env_rust_log:     .asciz "RUST_LOG="
nd_env_br_fmt:       .asciz "BR_OUTPUT_FORMAT="
nd_env_toon_fmt:     .asciz "TOON_DEFAULT_FORMAT="

nd_fmt_json:         .asciz "json"
nd_fmt_toon:         .asciz "toon"
nd_fmt_text:         .asciz "text"
nd_fmt_plain:        .asciz "plain"
nd_fmt_csv:          .asciz "csv"

nd_ec_schema_mismatch: .asciz "SCHEMA_MISMATCH"
nd_ek_expected:        .asciz "expected"
nd_ek_found:           .asciz "found"
nd_ek_wrapper_ctx:     .asciz "wrapper_context"
TEXT_LIT nd_no_upgrade_ctx, "this command does not upgrade the tracker database; run `br doctor migrate-schema heal` (backs up the database, then migrates or rebuilds it from issues.jsonl, keeping database-only issues), or review `br doctor migrate-schema plan` first"
TEXT_LIT nd_sm_mid, ": Schema version mismatch: expected 19, found "

// Schema-19 witness & init metadata/config keys
TEXT_LIT nd_mk_witness,      "runtime_schema_witness_v1"
TEXT_LIT nd_mv_witness,      "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-62"
TEXT_LIT nd_mv_witness61,    "schema-19.contract-v19-typed-dependencies-exact-ddl-version-domain-cookie-fenced.cookie-61"
TEXT_LIT nd_mk_merge_v1,     "sync_merge_pending_v1"
TEXT_LIT nd_mk_merge_v2,     "sync_merge_pending_v2"
TEXT_LIT nd_ck_issue_prefix, "issue_prefix"

TEXT_LIT nd_im_k0, "blocked_cache_state"
TEXT_LIT nd_im_k1, "needs_flush"
TEXT_LIT nd_im_v1, "false"
TEXT_LIT nd_im_k2, "jsonl_content_hash"
TEXT_LIT nd_im_k3, "jsonl_mtime"
TEXT_LIT nd_im_k4, "jsonl_size"
TEXT_LIT nd_im_k5, "last_export_time"
TEXT_LIT nd_im_k6, "last_import_time"
nd_empty_str: .byte 0

// Templates (verbatim from beads_rattle/beads_rattle/src/starting.rt)
#ifdef OS_WIN
TEXT_LIT nd_disp_dot_beads, ".\\.beads"
#else
TEXT_LIT nd_disp_dot_beads, "./.beads"
#endif
    .byte 0                         // nd_db_is_here gives it to the kernel
TEXT_LIT nd_tpl_meta, "{\n  \"database\": \"beads.db\",\n  \"jsonl_export\": \"issues.jsonl\"\n}"
TEXT_LIT nd_tpl_cfg1, "# Beads Project Configuration\n# issue_prefix: "
TEXT_LIT nd_tpl_cfg2, "\n# default_priority: 2\n# default_type: task\n"

nd_tpl_gitignore:
    .ascii "# Database\n*.db\n*.db-journal\n*.db-shm\n# -wal plus fsqlite 0.2+'s -wal-cert / -wal-cert-head durability sidecars\n*.db-wal*\n# fsqlite multi-process namespace sidecars (-fsqlite-ns-gate / -fsqlite-ns-use),\n# including the `.<db>.schema-migration-<run>.vacuum-*` copies left by\n# `br doctor migrate-schema` (#427)\n*-fsqlite-ns-gate\n*-fsqlite-ns-use\n*.vacuum-wal-cert*\n# fsqlite 0.3.6+ engine-upgrade bookkeeping written beside the database\n*.fsqlite-migration-state\n\n# Lock files\n.write.lock\n.write-waiters.lock/\n*.lock\n\n# Temporary\nlast-touched\n*.tmp\n\n# Local history backups\n.br_history/\n\n# DB-family recovery artifacts (truncated WAL/SHM, quarantined sidecars)\n# "
    .byte 226, 128, 148
    .ascii " same lifecycle as .br_history/, written by recovery paths and\n# `br doctor --repair`. Recovery artifacts live under their own directory\n# rather than relying on the database globs above (#271).\n.br_recovery/\n# WAL-index quarantine evidence retained beside the database\n.br-wal-index-*/\n\n# Sync state (local-only, per-machine)\n.sync.lock\nsync_base.jsonl\n\n# Merge artifacts (temporary files from 3-way merge)\nbeads.base.jsonl\nbeads.base.meta.json\nbeads.left.jsonl\nbeads.left.meta.json\nbeads.right.jsonl\nbeads.right.meta.json\n\n# Daemon runtime files\ndaemon.lock\ndaemon.log\ndaemon.pid\nbd.sock\nsync-state.json\n\n# Worktree redirect file\nredirect\n\n# bv (beads viewer) lock file\n.bv.lock\n"
    .set nd_tpl_gitignore_len, . - nd_tpl_gitignore

// JSON and Plain init output literals
TEXT_LIT nd_j_init_open,   "{\"initialized\":true,\"beads_dir\":"
TEXT_LIT nd_j_init_db,     ",\"database_path\":"
TEXT_LIT nd_j_init_pfx,    ",\"prefix\":"
TEXT_LIT nd_j_init_f_dir,  ",\"files\":{\"directory\":"
TEXT_LIT nd_j_init_f_db,   ",\"database\":"
TEXT_LIT nd_j_init_f_meta, ",\"metadata\":"
TEXT_LIT nd_j_init_f_cfg,  ",\"config\":"
TEXT_LIT nd_j_init_f_git,  ",\"gitignore\":"
TEXT_LIT nd_j_init_f_jl,   ",\"jsonl\":"
TEXT_LIT nd_j_init_close,  "}}\n"
TEXT_LIT nd_jq_existing,   "\"existing\""
TEXT_LIT nd_jq_created,    "\"created\""
TEXT_LIT nd_jq_updated,    "\"updated\""
TEXT_LIT nd_p_pfx,         "Prefix set to: "
TEXT_LIT nd_p_dir,         "\nInitialized beads workspace in "
nd_nl: .byte 10

// Init's panel, for txt_fmt
TEXT_LIT nd_r_title,   "Beads Initialized"
TEXT_LIT nd_r_s_dir,   ".beads/ directory"
TEXT_LIT nd_r_s_db,    "SQLite database (beads.db)"
TEXT_LIT nd_r_s_meta,  "metadata.json"
TEXT_LIT nd_r_s_cfg,   "config.yaml"
TEXT_LIT nd_r_s_git,   ".gitignore"
TEXT_LIT nd_r_s_jl,    "issues.jsonl (for bv compatibility)"
nd_rich_tags: .ascii "[=] [+] [*] "
.p2align 1
nd_rich_styles: .hword ST_DIM, ST_SUCCESS, ST_WARNING
nd_rich_head:                       // args: the folder
    T_STYLE ST_BOLD
    .ascii "Workspace initialized\n"
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Location: "
    T_STYLE ST_ACCENT
    T_ARG 0
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_BOLD
    .ascii "Steps:\n"
    T_END
nd_rich_step:                       // args: the tag's style, the tag, the label
    T_STYLE_ARG 0
    T_ARG 1
    T_STYLE ST_BOLD
    T_ARG 3
    T_PLAIN
    .ascii "\n"
    T_END
nd_rich_rest:                       // args: the prefix
    T_STYLE ST_WARNING
    .ascii "[*] "
    T_STYLE ST_BOLD
    .ascii "Issue prefix set to '"
    T_ARG 0
    .ascii "'"
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_BOLD
    .ascii "Layout:\n"
    T_PLAIN
    .ascii "  .beads/\n    |-- beads.db\n    |-- metadata.json\n    |-- config.yaml\n    |-- .gitignore\n    `-- issues.jsonl\n\n"
    T_STYLE ST_BOLD
    .ascii "Next steps:\n"
    T_PLAIN
    .ascii "  br create \"My first issue\"\n  br list\n"
    T_END

RELRO
.p2align 3
nd_rich_steps:                      // where INIT_CTX says what happened, and the label
    .quad IC_DIR_CR, nd_r_s_dir, nd_r_s_dir_len
    .quad IC_DB_CR, nd_r_s_db, nd_r_s_db_len
    .quad IC_META_ST, nd_r_s_meta, nd_r_s_meta_len
    .quad IC_CFG_CR, nd_r_s_cfg, nd_r_s_cfg_len
    .quad IC_GIT_CR, nd_r_s_git, nd_r_s_git_len
    .quad IC_JSONL_CR, nd_r_s_jl, nd_r_s_jl_len
    .quad 0

.p2align 3
nd_init_meta_table:
    .quad nd_im_k0, nd_im_k0_len, nd_empty_str, 0
    .quad nd_im_k1, nd_im_k1_len, nd_im_v1, nd_im_v1_len
    .quad nd_im_k2, nd_im_k2_len, nd_empty_str, 0
    .quad nd_im_k3, nd_im_k3_len, nd_empty_str, 0
    .quad nd_im_k4, nd_im_k4_len, nd_empty_str, 0
    .quad nd_im_k5, nd_im_k5_len, nd_empty_str, 0
    .quad nd_im_k6, nd_im_k6_len, nd_empty_str, 0
    .quad 0, 0, 0, 0
nd_issues_str: .quad nd_m_sq_0, nd_issues_text
// Auto-extracted verbatim MASTER_19 schema (73 entries, br 0.7.6)
RODATA
nd_m_nm_0: .asciz "issues"
nd_m_sq_0:
    .ascii "CREATE TABLE issues (\n        id TEXT PRIMARY KEY,\n        content_hash TEXT,\n        title TEXT NOT NULL CHECK(length(t"
    .ascii "itle) <= 500),\n        description TEXT NOT NULL DEFAULT '',\n        design TEXT NOT NULL DEFAULT '',\n        acceptance"
    .ascii "_criteria TEXT NOT NULL DEFAULT '',\n        notes TEXT NOT NULL DEFAULT '',\n        status TEXT NOT NULL DEFAULT 'open',"
    .ascii "\n        priority INTEGER NOT NULL DEFAULT 2 CHECK(priority >= 0 AND priority <= 4),\n        issue_type TEXT NOT NULL DE"
    .ascii "FAULT 'task',\n        assignee TEXT,\n        owner TEXT DEFAULT '',\n        estimated_minutes INTEGER,\n        created_a"
    .ascii "t DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        created_by TEXT DEFAULT '',\n        updated_at DATETIME NOT NULL "
    .ascii "DEFAULT CURRENT_TIMESTAMP,\n        closed_at DATETIME,\n        close_reason TEXT DEFAULT '',\n        closed_by_session T"
    .ascii "EXT DEFAULT '',\n        due_at DATETIME,\n        defer_until DATETIME,\n        external_ref TEXT,\n        source_system "
    .ascii "TEXT DEFAULT '',\n        source_repo TEXT NOT NULL DEFAULT '.',\n        deleted_at DATETIME,\n        deleted_by TEXT DEF"
    .ascii "AULT '',\n        delete_reason TEXT DEFAULT '',\n        original_type TEXT DEFAULT '',\n        compaction_level INTEGER "
    .ascii "DEFAULT 0,\n        compacted_at DATETIME,\n        compacted_at_commit TEXT,\n        original_size INTEGER,\n        sende"
    .ascii "r TEXT DEFAULT '',\n        ephemeral INTEGER NOT NULL DEFAULT 0,\n        pinned INTEGER NOT NULL DEFAULT 0,\n        is_t"
    .ascii "emplate INTEGER NOT NULL DEFAULT 0,\n        -- The repo-path column is appended at the end (after the template\n        -"
    .ascii "- flag) to match the position SQLite assigns to ALTER TABLE ADD\n        -- COLUMN on existing DBs. This keeps `EXPECTED_"
    .ascii "ISSUE_COLUMN_ORDER`\n        -- consistent for both freshly-created and migrated databases.\n        -- Column names are d"
    .ascii "eliberately not repeated in these comments:\n        -- fsqlite 0.3+ stores the CREATE TABLE text faithfully (comments\n  "
    .ascii "      -- included), and schema audits count declaration tokens. See #289.\n        source_repo_path TEXT,\n        -- agen"
    .ascii "t_context (schema v11, #297) carries canonical-JSON governing\n        -- instructions inherited by descendants on br upd"
    .ascii "ate --status\n        -- in_progress / --claim and br show. The on-disk shape is a JSON\n        -- string; serde_json val"
    .ascii "idation happens at the CLI boundary so the\n        -- column itself stays a TEXT bag. NULL means no inherited context;\n "
    .ascii "       -- emission for descendants silently skips ancestors with NULL.\n        agent_context TEXT,\n        prerequisites"
    .ascii " TEXT NOT NULL DEFAULT '',\n        CHECK (\n            (status = 'closed' AND closed_at IS NOT NULL) OR\n            (sta"
    .ascii "tus = 'tombstone') OR\n            (status NOT IN ('closed', 'tombstone') AND closed_at IS NULL)\n        )\n    )"
.equ nd_issues_text, . - nd_m_sq_0
    .byte 0
nd_m_nm_1: .asciz "sqlite_autoindex_issues_1"
nd_m_tb_1: .asciz "issues"
nd_m_nm_2: .asciz "idx_issues_status"
nd_m_tb_2: .asciz "issues"
nd_m_sq_2:
    .ascii "CREATE INDEX idx_issues_status ON issues(status)"
    .byte 0
nd_m_nm_3: .asciz "idx_issues_priority"
nd_m_tb_3: .asciz "issues"
nd_m_sq_3:
    .ascii "CREATE INDEX idx_issues_priority ON issues(priority)"
    .byte 0
nd_m_nm_4: .asciz "idx_issues_issue_type"
nd_m_tb_4: .asciz "issues"
nd_m_sq_4:
    .ascii "CREATE INDEX idx_issues_issue_type ON issues(issue_type)"
    .byte 0
nd_m_nm_5: .asciz "idx_issues_assignee"
nd_m_tb_5: .asciz "issues"
nd_m_sq_5:
    .ascii "CREATE INDEX idx_issues_assignee ON issues(assignee) WHERE assignee IS NOT NULL"
    .byte 0
nd_m_nm_6: .asciz "idx_issues_created_at"
nd_m_tb_6: .asciz "issues"
nd_m_sq_6:
    .ascii "CREATE INDEX idx_issues_created_at ON issues(created_at)"
    .byte 0
nd_m_nm_7: .asciz "idx_issues_updated_at"
nd_m_tb_7: .asciz "issues"
nd_m_sq_7:
    .ascii "CREATE INDEX idx_issues_updated_at ON issues(updated_at)"
    .byte 0
nd_m_nm_8: .asciz "idx_issues_content_hash"
nd_m_tb_8: .asciz "issues"
nd_m_sq_8:
    .ascii "CREATE INDEX idx_issues_content_hash ON issues(content_hash)"
    .byte 0
nd_m_nm_9: .asciz "idx_issues_external_ref_unique"
nd_m_tb_9: .asciz "issues"
nd_m_sq_9:
    .ascii "CREATE UNIQUE INDEX idx_issues_external_ref_unique ON issues(external_ref) WHERE external_ref IS NOT NULL"
    .byte 0
nd_m_nm_10: .asciz "idx_issues_ephemeral"
nd_m_tb_10: .asciz "issues"
nd_m_sq_10:
    .ascii "CREATE INDEX idx_issues_ephemeral ON issues(ephemeral) WHERE ephemeral = 1"
    .byte 0
nd_m_nm_11: .asciz "idx_issues_pinned"
nd_m_tb_11: .asciz "issues"
nd_m_sq_11:
    .ascii "CREATE INDEX idx_issues_pinned ON issues(pinned) WHERE pinned = 1"
    .byte 0
nd_m_nm_12: .asciz "idx_issues_tombstone"
nd_m_tb_12: .asciz "issues"
nd_m_sq_12:
    .ascii "CREATE INDEX idx_issues_tombstone ON issues(status) WHERE status = 'tombstone'"
    .byte 0
nd_m_nm_13: .asciz "idx_issues_due_at"
nd_m_tb_13: .asciz "issues"
nd_m_sq_13:
    .ascii "CREATE INDEX idx_issues_due_at ON issues(due_at) WHERE due_at IS NOT NULL"
    .byte 0
nd_m_nm_14: .asciz "idx_issues_defer_until"
nd_m_tb_14: .asciz "issues"
nd_m_sq_14:
    .ascii "CREATE INDEX idx_issues_defer_until ON issues(defer_until) WHERE defer_until IS NOT NULL"
    .byte 0
nd_m_nm_15: .asciz "idx_issues_ready"
nd_m_tb_15: .asciz "issues"
nd_m_sq_15:
    .ascii "CREATE INDEX idx_issues_ready\n        ON issues(status, priority, created_at)\n        WHERE status = 'open'\n        AND "
    .ascii "ephemeral = 0\n        AND pinned = 0\n        AND is_template = 0"
    .byte 0
nd_m_nm_16: .asciz "idx_issues_status_priority_created"
nd_m_tb_16: .asciz "issues"
nd_m_sq_16:
    .ascii "CREATE INDEX idx_issues_status_priority_created\n        ON issues(status, priority, created_at)"
    .byte 0
nd_m_nm_17: .asciz "idx_issues_list_active_order"
nd_m_tb_17: .asciz "issues"
nd_m_sq_17:
    .ascii "CREATE INDEX idx_issues_list_active_order\n        ON issues(priority, created_at)\n        WHERE status NOT IN ('closed',"
    .ascii " 'tombstone')\n        AND (is_template = 0 OR is_template IS NULL)"
    .byte 0
nd_m_nm_18: .asciz "dependencies"
nd_m_sq_18:
    .ascii "CREATE TABLE dependencies (\n        issue_id TEXT NOT NULL,\n        depends_on_id TEXT NOT NULL,\n        type TEXT NOT N"
    .ascii "ULL DEFAULT 'blocks',\n        created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        created_by TEXT NOT NULL D"
    .ascii "EFAULT '',\n        metadata TEXT DEFAULT '{}',\n        thread_id TEXT DEFAULT '',\n        PRIMARY KEY (issue_id, depends"
    .ascii "_on_id, type),\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n        -- Note: depends_on_id FK "
    .ascii "intentionally removed to allow external issue references\n    )"
    .byte 0
nd_m_nm_19: .asciz "sqlite_autoindex_dependencies_1"
nd_m_tb_19: .asciz "dependencies"
nd_m_nm_20: .asciz "idx_dependencies_issue"
nd_m_tb_20: .asciz "dependencies"
nd_m_sq_20:
    .ascii "CREATE INDEX idx_dependencies_issue ON dependencies(issue_id)"
    .byte 0
nd_m_nm_21: .asciz "idx_dependencies_depends_on"
nd_m_tb_21: .asciz "dependencies"
nd_m_sq_21:
    .ascii "CREATE INDEX idx_dependencies_depends_on ON dependencies(depends_on_id)"
    .byte 0
nd_m_nm_22: .asciz "idx_dependencies_type"
nd_m_tb_22: .asciz "dependencies"
nd_m_sq_22:
    .ascii "CREATE INDEX idx_dependencies_type ON dependencies(type)"
    .byte 0
nd_m_nm_23: .asciz "idx_dependencies_depends_on_type"
nd_m_tb_23: .asciz "dependencies"
nd_m_sq_23:
    .ascii "CREATE INDEX idx_dependencies_depends_on_type ON dependencies(depends_on_id, type)"
    .byte 0
nd_m_nm_24: .asciz "idx_dependencies_thread"
nd_m_tb_24: .asciz "dependencies"
nd_m_sq_24:
    .ascii "CREATE INDEX idx_dependencies_thread ON dependencies(thread_id) WHERE thread_id != ''"
    .byte 0
nd_m_nm_25: .asciz "idx_dependencies_blocking"
nd_m_tb_25: .asciz "dependencies"
nd_m_sq_25:
    .ascii "CREATE INDEX idx_dependencies_blocking\n        ON dependencies(depends_on_id, issue_id)\n        WHERE (type = 'blocks' O"
    .ascii "R type = 'parent-child' OR type = 'conditional-blocks' OR type = 'waits-for')"
    .byte 0
nd_m_nm_26: .asciz "labels"
nd_m_sq_26:
    .ascii "CREATE TABLE labels (\n        issue_id TEXT NOT NULL,\n        label TEXT NOT NULL,\n        PRIMARY KEY (issue_id, label)"
    .ascii ",\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_27: .asciz "sqlite_autoindex_labels_1"
nd_m_tb_27: .asciz "labels"
nd_m_nm_28: .asciz "idx_labels_label"
nd_m_tb_28: .asciz "labels"
nd_m_sq_28:
    .ascii "CREATE INDEX idx_labels_label ON labels(label)"
    .byte 0
nd_m_nm_29: .asciz "idx_labels_issue"
nd_m_tb_29: .asciz "labels"
nd_m_sq_29:
    .ascii "CREATE INDEX idx_labels_issue ON labels(issue_id)"
    .byte 0
nd_m_nm_30: .asciz "comments"
nd_m_sq_30:
    .ascii "CREATE TABLE comments (\n        id INTEGER PRIMARY KEY AUTOINCREMENT,\n        issue_id TEXT NOT NULL,\n        author TEX"
    .ascii "T NOT NULL,\n        text TEXT NOT NULL,\n        created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN "
    .ascii "KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_31: .asciz "idx_comments_issue"
nd_m_tb_31: .asciz "comments"
nd_m_sq_31:
    .ascii "CREATE INDEX idx_comments_issue ON comments(issue_id)"
    .byte 0
nd_m_nm_32: .asciz "idx_comments_created_at"
nd_m_tb_32: .asciz "comments"
nd_m_sq_32:
    .ascii "CREATE INDEX idx_comments_created_at ON comments(created_at)"
    .byte 0
nd_m_nm_33: .asciz "sqlite_sequence"
nd_m_sq_33:
    .ascii "CREATE TABLE sqlite_sequence(name,seq)"
    .byte 0
nd_m_nm_34: .asciz "events"
nd_m_sq_34:
    .ascii "CREATE TABLE events (\n        id INTEGER PRIMARY KEY AUTOINCREMENT,\n        issue_id TEXT NOT NULL,\n        event_type T"
    .ascii "EXT NOT NULL,\n        actor TEXT NOT NULL DEFAULT '',\n        old_value TEXT,\n        new_value TEXT,\n        comment TE"
    .ascii "XT,\n        created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        -- Tier 1 attribution captured on status-mut"
    .ascii "ating commands (issue #312,\n        -- Layer 3 capture-only). Self-reported agent/harness/model identity is\n        -- r"
    .ascii "ecorded as an audit trail ONLY \xe2\x80\x94 never gated/enforced on. All three\n        -- are nullable so events without attribut"
    .ascii "ion (the common case) and\n        -- older databases stay valid. Like `close_metadata` attribution these\n        -- colu"
    .ascii "mns are DB-only and are not part of the JSONL sync surface.\n        agent_name TEXT,\n        harness TEXT,\n        model"
    .ascii " TEXT,\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_35: .asciz "idx_events_issue"
nd_m_tb_35: .asciz "events"
nd_m_sq_35:
    .ascii "CREATE INDEX idx_events_issue ON events(issue_id)"
    .byte 0
nd_m_nm_36: .asciz "idx_events_type"
nd_m_tb_36: .asciz "events"
nd_m_sq_36:
    .ascii "CREATE INDEX idx_events_type ON events(event_type)"
    .byte 0
nd_m_nm_37: .asciz "idx_events_created_at"
nd_m_tb_37: .asciz "events"
nd_m_sq_37:
    .ascii "CREATE INDEX idx_events_created_at ON events(created_at)"
    .byte 0
nd_m_nm_38: .asciz "idx_events_actor"
nd_m_tb_38: .asciz "events"
nd_m_sq_38:
    .ascii "CREATE INDEX idx_events_actor ON events(actor) WHERE actor != ''"
    .byte 0
nd_m_nm_39: .asciz "config"
nd_m_sq_39:
    .ascii "CREATE TABLE config (\n        key TEXT NOT NULL,\n        value TEXT NOT NULL\n    )"
    .byte 0
nd_m_nm_40: .asciz "idx_config_key"
nd_m_tb_40: .asciz "config"
nd_m_sq_40:
    .ascii "CREATE INDEX idx_config_key ON config(key)"
    .byte 0
nd_m_nm_41: .asciz "metadata"
nd_m_sq_41:
    .ascii "CREATE TABLE metadata (\n        key TEXT NOT NULL,\n        value TEXT NOT NULL\n    )"
    .byte 0
nd_m_nm_42: .asciz "idx_metadata_key"
nd_m_tb_42: .asciz "metadata"
nd_m_sq_42:
    .ascii "CREATE INDEX idx_metadata_key ON metadata(key)"
    .byte 0
nd_m_nm_43: .asciz "dirty_issues"
nd_m_sq_43:
    .ascii "CREATE TABLE dirty_issues (\n        issue_id TEXT PRIMARY KEY,\n        marked_at DATETIME NOT NULL DEFAULT CURRENT_TIMES"
    .ascii "TAMP,\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_44: .asciz "sqlite_autoindex_dirty_issues_1"
nd_m_tb_44: .asciz "dirty_issues"
nd_m_nm_45: .asciz "idx_dirty_issues_marked_at"
nd_m_tb_45: .asciz "dirty_issues"
nd_m_sq_45:
    .ascii "CREATE INDEX idx_dirty_issues_marked_at ON dirty_issues(marked_at)"
    .byte 0
nd_m_nm_46: .asciz "export_hashes"
nd_m_sq_46:
    .ascii "CREATE TABLE export_hashes (\n        issue_id TEXT PRIMARY KEY,\n        content_hash TEXT NOT NULL,\n        exported_at "
    .ascii "DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    "
    .ascii ")"
    .byte 0
nd_m_nm_47: .asciz "sqlite_autoindex_export_hashes_1"
nd_m_tb_47: .asciz "export_hashes"
nd_m_nm_48: .asciz "blocked_issues_cache"
nd_m_sq_48:
    .ascii "CREATE TABLE blocked_issues_cache (\n        issue_id TEXT PRIMARY KEY,\n        blocked_by TEXT NOT NULL,\n        blocked"
    .ascii "_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n"
    .ascii "    )"
    .byte 0
nd_m_nm_49: .asciz "sqlite_autoindex_blocked_issues_cache_1"
nd_m_tb_49: .asciz "blocked_issues_cache"
nd_m_nm_50: .asciz "idx_blocked_cache_blocked_at"
nd_m_tb_50: .asciz "blocked_issues_cache"
nd_m_sq_50:
    .ascii "CREATE INDEX idx_blocked_cache_blocked_at ON blocked_issues_cache(blocked_at)"
    .byte 0
nd_m_nm_51: .asciz "child_counters"
nd_m_sq_51:
    .ascii "CREATE TABLE child_counters (\n        parent_id TEXT PRIMARY KEY,\n        last_child INTEGER NOT NULL DEFAULT 0,\n       "
    .ascii " FOREIGN KEY (parent_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_52: .asciz "sqlite_autoindex_child_counters_1"
nd_m_tb_52: .asciz "child_counters"
nd_m_nm_53: .asciz "close_metadata"
nd_m_sq_53:
    .ascii "CREATE TABLE close_metadata (\n        issue_id TEXT PRIMARY KEY,\n        closed_by_agent_name TEXT,\n        closed_by_ha"
    .ascii "rness TEXT,\n        closed_by_model TEXT,\n        bypassed_policy INTEGER NOT NULL DEFAULT 0,\n        bypass_reason TEXT"
    .ascii ",\n        policy_gates_fired TEXT,\n        recorded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN KEY "
    .ascii "(issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_54: .asciz "sqlite_autoindex_close_metadata_1"
nd_m_tb_54: .asciz "close_metadata"
nd_m_nm_55: .asciz "idx_close_metadata_recorded_at"
nd_m_tb_55: .asciz "close_metadata"
nd_m_sq_55:
    .ascii "CREATE INDEX idx_close_metadata_recorded_at ON close_metadata(recorded_at)"
    .byte 0
nd_m_nm_56: .asciz "idx_close_metadata_bypassed"
nd_m_tb_56: .asciz "close_metadata"
nd_m_sq_56:
    .ascii "CREATE INDEX idx_close_metadata_bypassed\n        ON close_metadata(bypassed_policy)\n        WHERE bypassed_policy = 1"
    .byte 0
nd_m_nm_57: .asciz "gate_results"
nd_m_sq_57:
    .ascii "CREATE TABLE gate_results (\n        issue_id TEXT NOT NULL,\n        gate TEXT NOT NULL,\n        provider TEXT NOT NULL,\n"
    .ascii "        passed INTEGER NOT NULL DEFAULT 0,\n        note TEXT,\n        recorded_by TEXT,\n        recorded_at DATETIME NOT"
    .ascii " NULL DEFAULT CURRENT_TIMESTAMP,\n        PRIMARY KEY (issue_id, gate, provider),\n        FOREIGN KEY (issue_id) REFERENC"
    .ascii "ES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_58: .asciz "sqlite_autoindex_gate_results_1"
nd_m_tb_58: .asciz "gate_results"
nd_m_nm_59: .asciz "idx_gate_results_issue"
nd_m_tb_59: .asciz "gate_results"
nd_m_sq_59:
    .ascii "CREATE INDEX idx_gate_results_issue ON gate_results(issue_id)"
    .byte 0
nd_m_nm_60: .asciz "gate_result_history"
nd_m_sq_60:
    .ascii "CREATE TABLE gate_result_history (\n        id INTEGER PRIMARY KEY AUTOINCREMENT,\n        issue_id TEXT NOT NULL,\n       "
    .ascii " from_status TEXT NOT NULL,\n        to_status TEXT NOT NULL,\n        status_revision INTEGER NOT NULL,\n        gate TEXT"
    .ascii " NOT NULL,\n        provider TEXT NOT NULL,\n        passed INTEGER NOT NULL DEFAULT 0,\n        note TEXT,\n        recorde"
    .ascii "d_by TEXT,\n        recorded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN KEY (issue_id) REFERENCES is"
    .ascii "sues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_61: .asciz "idx_gate_result_history_issue"
nd_m_tb_61: .asciz "gate_result_history"
nd_m_sq_61:
    .ascii "CREATE INDEX idx_gate_result_history_issue\n        ON gate_result_history(issue_id, id)"
    .byte 0
nd_m_nm_62: .asciz "idx_gate_result_history_scope"
nd_m_tb_62: .asciz "gate_result_history"
nd_m_sq_62:
    .ascii "CREATE INDEX idx_gate_result_history_scope\n        ON gate_result_history(issue_id, from_status, to_status, status_revis"
    .ascii "ion, id)"
    .byte 0
nd_m_nm_63: .asciz "capacity_exemptions"
nd_m_sq_63:
    .ascii "CREATE TABLE capacity_exemptions (\n        issue_id TEXT NOT NULL,\n        capacity_kind TEXT NOT NULL,\n        capacity"
    .ascii "_name TEXT NOT NULL,\n        provider TEXT NOT NULL,\n        reason TEXT NOT NULL,\n        granted_by TEXT NOT NULL,\n   "
    .ascii "     granted_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        expires_at DATETIME,\n        ended_at DATETIME,\n   "
    .ascii "     ended_action TEXT,\n        ended_by TEXT,\n        PRIMARY KEY (issue_id, capacity_kind, capacity_name),\n        FOR"
    .ascii "EIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_64: .asciz "sqlite_autoindex_capacity_exemptions_1"
nd_m_tb_64: .asciz "capacity_exemptions"
nd_m_nm_65: .asciz "idx_capacity_exemptions_capacity"
nd_m_tb_65: .asciz "capacity_exemptions"
nd_m_sq_65:
    .ascii "CREATE INDEX idx_capacity_exemptions_capacity\n        ON capacity_exemptions(capacity_kind, capacity_name)"
    .byte 0
nd_m_nm_66: .asciz "capacity_exemption_history"
nd_m_sq_66:
    .ascii "CREATE TABLE capacity_exemption_history (\n        id INTEGER PRIMARY KEY AUTOINCREMENT,\n        issue_id TEXT NOT NULL,\n"
    .ascii "        capacity_kind TEXT NOT NULL,\n        capacity_name TEXT NOT NULL,\n        action TEXT NOT NULL,\n        provider"
    .ascii " TEXT NOT NULL,\n        reason TEXT,\n        actor TEXT NOT NULL,\n        expires_at DATETIME,\n        recorded_at DATET"
    .ascii "IME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN KEY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_67: .asciz "idx_capacity_exemption_history_issue"
nd_m_tb_67: .asciz "capacity_exemption_history"
nd_m_sq_67:
    .ascii "CREATE INDEX idx_capacity_exemption_history_issue\n        ON capacity_exemption_history(issue_id, id)"
    .byte 0
nd_m_nm_68: .asciz "capacity_occupancy"
nd_m_sq_68:
    .ascii "CREATE TABLE capacity_occupancy (\n        issue_id TEXT PRIMARY KEY,\n        actor TEXT,\n        agent_name TEXT,\n      "
    .ascii "  harness TEXT,\n        session TEXT,\n        recorded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n        FOREIGN K"
    .ascii "EY (issue_id) REFERENCES issues(id) ON DELETE CASCADE\n    )"
    .byte 0
nd_m_nm_69: .asciz "sqlite_autoindex_capacity_occupancy_1"
nd_m_tb_69: .asciz "capacity_occupancy"
nd_m_nm_70: .asciz "idx_capacity_occupancy_actor"
nd_m_tb_70: .asciz "capacity_occupancy"
nd_m_sq_70:
    .ascii "CREATE INDEX idx_capacity_occupancy_actor\n        ON capacity_occupancy(actor) WHERE actor IS NOT NULL"
    .byte 0
nd_m_nm_71: .asciz "idx_capacity_occupancy_harness"
nd_m_tb_71: .asciz "capacity_occupancy"
nd_m_sq_71:
    .ascii "CREATE INDEX idx_capacity_occupancy_harness\n        ON capacity_occupancy(harness) WHERE harness IS NOT NULL"
    .byte 0
nd_m_nm_72: .asciz "idx_capacity_occupancy_session"
nd_m_tb_72: .asciz "capacity_occupancy"
nd_m_sq_72:
    .ascii "CREATE INDEX idx_capacity_occupancy_session\n        ON capacity_occupancy(session) WHERE session IS NOT NULL"
    .byte 0

RELRO
.p2align 3
nd_master_table:
    .quad 0, nd_m_nm_0, nd_m_nm_0, nd_m_sq_0, DB_ROOT_ISSUES
    .quad 1, nd_m_nm_1, nd_m_tb_1, 0, DB_ROOT_IDX_ISSUES_ID
    .quad 1, nd_m_nm_2, nd_m_tb_2, nd_m_sq_2, DB_ROOT_IDX_ISSUES_STATUS
    .quad 1, nd_m_nm_3, nd_m_tb_3, nd_m_sq_3, DB_ROOT_IDX_ISSUES_PRIORITY
    .quad 1, nd_m_nm_4, nd_m_tb_4, nd_m_sq_4, DB_ROOT_IDX_ISSUES_TYPE
    .quad 1, nd_m_nm_5, nd_m_tb_5, nd_m_sq_5, DB_ROOT_IDX_ISSUES_ASSIGNEE
    .quad 1, nd_m_nm_6, nd_m_tb_6, nd_m_sq_6, 0
    .quad 1, nd_m_nm_7, nd_m_tb_7, nd_m_sq_7, 0
    .quad 1, nd_m_nm_8, nd_m_tb_8, nd_m_sq_8, 0
    .quad 1, nd_m_nm_9, nd_m_tb_9, nd_m_sq_9, 0
    .quad 1, nd_m_nm_10, nd_m_tb_10, nd_m_sq_10, 0
    .quad 1, nd_m_nm_11, nd_m_tb_11, nd_m_sq_11, 0
    .quad 1, nd_m_nm_12, nd_m_tb_12, nd_m_sq_12, 0
    .quad 1, nd_m_nm_13, nd_m_tb_13, nd_m_sq_13, 0
    .quad 1, nd_m_nm_14, nd_m_tb_14, nd_m_sq_14, 0
    .quad 1, nd_m_nm_15, nd_m_tb_15, nd_m_sq_15, DB_ROOT_IDX_ISSUES_READY
    .quad 1, nd_m_nm_16, nd_m_tb_16, nd_m_sq_16, 0
    .quad 1, nd_m_nm_17, nd_m_tb_17, nd_m_sq_17, DB_ROOT_IDX_ISSUES_ACTIVE
    .quad 0, nd_m_nm_18, nd_m_nm_18, nd_m_sq_18, DB_ROOT_DEPS
    .quad 1, nd_m_nm_19, nd_m_tb_19, 0, DB_ROOT_IDX_DEPS_AUTO
    .quad 1, nd_m_nm_20, nd_m_tb_20, nd_m_sq_20, DB_ROOT_IDX_DEPS_ISSUE
    .quad 1, nd_m_nm_21, nd_m_tb_21, nd_m_sq_21, DB_ROOT_IDX_DEPS_TARGET
    .quad 1, nd_m_nm_22, nd_m_tb_22, nd_m_sq_22, DB_ROOT_IDX_DEPS_TYPE
    .quad 1, nd_m_nm_23, nd_m_tb_23, nd_m_sq_23, DB_ROOT_IDX_DEPS_TARGET_TYPE
    .quad 1, nd_m_nm_24, nd_m_tb_24, nd_m_sq_24, 0
    .quad 1, nd_m_nm_25, nd_m_tb_25, nd_m_sq_25, DB_ROOT_IDX_DEPS_BLOCKING
    .quad 0, nd_m_nm_26, nd_m_nm_26, nd_m_sq_26, DB_ROOT_LABELS
    .quad 1, nd_m_nm_27, nd_m_tb_27, 0, DB_ROOT_IDX_LABELS_AUTO
    .quad 1, nd_m_nm_28, nd_m_tb_28, nd_m_sq_28, DB_ROOT_IDX_LABELS_LABEL
    .quad 1, nd_m_nm_29, nd_m_tb_29, nd_m_sq_29, DB_ROOT_IDX_LABELS_ISSUE
    .quad 0, nd_m_nm_30, nd_m_nm_30, nd_m_sq_30, DB_ROOT_COMMENTS
    .quad 0, nd_m_nm_33, nd_m_nm_33, nd_m_sq_33, DB_ROOT_SEQUENCE
    .quad 1, nd_m_nm_31, nd_m_tb_31, nd_m_sq_31, DB_ROOT_IDX_COMMENTS_ISSUE
    .quad 1, nd_m_nm_32, nd_m_tb_32, nd_m_sq_32, DB_ROOT_IDX_COMMENTS_DATE
    .quad 0, nd_m_nm_34, nd_m_nm_34, nd_m_sq_34, DB_ROOT_EVENTS
    .quad 1, nd_m_nm_35, nd_m_tb_35, nd_m_sq_35, 0
    .quad 1, nd_m_nm_36, nd_m_tb_36, nd_m_sq_36, 0
    .quad 1, nd_m_nm_37, nd_m_tb_37, nd_m_sq_37, 0
    .quad 1, nd_m_nm_38, nd_m_tb_38, nd_m_sq_38, 0
    .quad 0, nd_m_nm_39, nd_m_nm_39, nd_m_sq_39, DB_ROOT_CONFIG
    .quad 1, nd_m_nm_40, nd_m_tb_40, nd_m_sq_40, DB_ROOT_IDX_CONFIG_KEY
    .quad 0, nd_m_nm_41, nd_m_nm_41, nd_m_sq_41, DB_ROOT_METADATA
    .quad 1, nd_m_nm_42, nd_m_tb_42, nd_m_sq_42, DB_ROOT_IDX_METADATA_KEY
    .quad 0, nd_m_nm_43, nd_m_nm_43, nd_m_sq_43, DB_ROOT_DIRTY
    .quad 1, nd_m_nm_44, nd_m_tb_44, 0, DB_ROOT_IDX_DIRTY_AUTO
    .quad 1, nd_m_nm_45, nd_m_tb_45, nd_m_sq_45, DB_ROOT_IDX_DIRTY_MARKED
    .quad 0, nd_m_nm_46, nd_m_nm_46, nd_m_sq_46, 0
    .quad 1, nd_m_nm_47, nd_m_tb_47, 0, 0
    .quad 0, nd_m_nm_48, nd_m_nm_48, nd_m_sq_48, DB_ROOT_BLOCKED
    .quad 1, nd_m_nm_49, nd_m_tb_49, 0, DB_ROOT_IDX_BLOCKED_AUTO
    .quad 1, nd_m_nm_50, nd_m_tb_50, nd_m_sq_50, 0
    .quad 0, nd_m_nm_51, nd_m_nm_51, nd_m_sq_51, DB_ROOT_CHILD_COUNTERS
    .quad 1, nd_m_nm_52, nd_m_tb_52, 0, 0
    .quad 0, nd_m_nm_53, nd_m_nm_53, nd_m_sq_53, DB_ROOT_CLOSE_META
    .quad 1, nd_m_nm_54, nd_m_tb_54, 0, 0
    .quad 1, nd_m_nm_55, nd_m_tb_55, nd_m_sq_55, 0
    .quad 1, nd_m_nm_56, nd_m_tb_56, nd_m_sq_56, 0
    .quad 0, nd_m_nm_57, nd_m_nm_57, nd_m_sq_57, 0
    .quad 1, nd_m_nm_58, nd_m_tb_58, 0, 0
    .quad 1, nd_m_nm_59, nd_m_tb_59, nd_m_sq_59, 0
    .quad 0, nd_m_nm_60, nd_m_nm_60, nd_m_sq_60, 0
    .quad 1, nd_m_nm_61, nd_m_tb_61, nd_m_sq_61, 0
    .quad 1, nd_m_nm_62, nd_m_tb_62, nd_m_sq_62, 0
    .quad 0, nd_m_nm_63, nd_m_nm_63, nd_m_sq_63, 0
    .quad 1, nd_m_nm_64, nd_m_tb_64, 0, 0
    .quad 1, nd_m_nm_65, nd_m_tb_65, nd_m_sq_65, 0
    .quad 0, nd_m_nm_66, nd_m_nm_66, nd_m_sq_66, 0
    .quad 1, nd_m_nm_67, nd_m_tb_67, nd_m_sq_67, 0
    .quad 0, nd_m_nm_68, nd_m_nm_68, nd_m_sq_68, 0
    .quad 1, nd_m_nm_69, nd_m_tb_69, 0, 0
    .quad 1, nd_m_nm_70, nd_m_tb_70, nd_m_sq_70, 0
    .quad 1, nd_m_nm_71, nd_m_tb_71, nd_m_sq_71, 0
    .quad 1, nd_m_nm_72, nd_m_tb_72, nd_m_sq_72, 0
    .quad 0, 0, 0, 0, 0

NOTE_STACK
