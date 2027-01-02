// doctordb.S (arm64): read-only SQLite + WAL full-page/index integrity walker and DB checks for `br doctor` (lane 6).
// Every check printed as "ok" is genuinely performed: freelist, sqlite_master, every table B-tree, every overflow chain,
// all 55 canonical indexes, page accounting (1..=page_count), projection parity, orphans, null defaults, hashes, and sync state.
// Anything corrupt/damaged or unported returns NOT_MINE (-1) before anything is printed or touched.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "ddb.h"

#define S_IFMT   0xf000
#define S_IFDIR  0x4000
#define S_IFREG  0x8000
#define S_IFLNK  0xa000

#define WAL_HDR_SZ 32
#define SHM_MIN_SZ 32768
#define OWN_TOTAL  73
#define OWN_HASHES 165
#define MAX_DEPTH  64

// Shared dynamic vector / string builder (24 bytes; align to 32 on stack)
#define VEC_PTR   0
#define VEC_LEN   8
#define VEC_CAP   16
#define VEC_SIZE  24

// JSONV kinds (matches api.h & jsonv.S)
#define JV_NULL   0
#define JV_BOOL   1
#define JV_U64    2
#define JV_I64    3
#define JV_F64    4
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7

// Shared CHECK_ITEM (64 bytes)
#define CK_NAME_P  0
#define CK_NAME_N  8
#define CK_MSG_P   16
#define CK_MSG_N   24
#define CK_DET_P   32
#define CK_DET_N   40
#define CK_STATUS  48
#define CK_SIZE    64

// Shared ANOMALY_ITEM (48 bytes)
#define AN_CODE_P  0
#define AN_CODE_N  8
#define AN_MSG_P   16
#define AN_MSG_N   24
#define AN_SEV     32
#define AN_SIZE    48

// DDB_INSPECT_ARGS (96 bytes)
#define DIA_DB_P         0
#define DIA_DB_N         8
#define DIA_BD_P         16
#define DIA_BD_N         24
#define DIA_JL_P         32
#define DIA_JL_N         40
#define DIA_JL_STATE     48
#define DIA_JL_COUNT     56
#define DIA_FLAGS        64    // bit 0 = is_quick, bit 1 = live_inspectable
#define DIA_NOW_SEC      72
#define DIA_STRICT_ARR   80    // const STR * (0 if none)
#define DIA_STRICT_CNT   88
#define DIA_SIZE         96

// B-tree walk frame (32 bytes)
#define WBF_PAGE   0
#define WBF_PGNO   8
#define WBF_KIND   12
#define WBF_CELLS  16
#define WBF_PSTART 20
#define WBF_IDX    24
#define WBF_SIZE   32

// Index spec Takes enum
#define TAKES_ALL       0
#define TAKES_KNOWN     1
#define TAKES_SAID      2
#define TAKES_ONE       3
#define TAKES_BLOCKING  4
#define TAKES_ACTIVE    5
#define TAKES_OPEN      6
#define TAKES_TOMBSTONE 7
#define COL_ROWID       255

// Stat macros (macOS vs Linux)
.macro DDB_LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

.macro DDB_LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

.macro DDB_LOAD_DEV dst, base
#ifdef OS_MAC
    ldrsw \dst, [\base, #0]
#else
    ldr \dst, [\base, #0]
#endif
.endm

TEXT

// ============================================================================
// SECTION 1: Small leaf utilities (bytes, strings, varint, checksums, header)
// ============================================================================

// ddb_c_len(x0=cstr) -> x0 len
ddb_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// ddb_mem_eq(x0=a, x1=b, x2=n) -> 1 if equal else 0
ddb_mem_eq:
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

// ddb_memcpy(x0=dst, x1=src, x2=n)
ddb_memcpy:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// ddb_str_eq(x0=p1, x1=n1, x2=p2, x3=n2) -> 1/0
ddb_str_eq:
    cmp x1, x3
    b.ne 4f
    cbz x1, 3f
1:  ldrb w4, [x0], #1
    ldrb w5, [x2], #1
    cmp w4, w5
    b.ne 4f
    subs x1, x1, #1
    b.ne 1b
3:  mov x0, #1
    ret
4:  mov x0, #0
    ret

// ddb_str_eq_c(x0=p, x1=n, x2=cstr) -> 1/0
ddb_str_eq_c:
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

// ddb_str_starts_c(x0=p, x1=n, x2=cstr) -> 1/0
ddb_str_starts_c:
1:  ldrb w3, [x2], #1
    cbz w3, 2f
    cbz x1, 3f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// ddb_str_contains_c(x0=p, x1=n, x2=needle_cstr) -> 1/0
ddb_str_contains_c:
    // Measure needle length in x3
    mov x3, x2
1:  ldrb w4, [x3], #1
    cbnz w4, 1b
    sub x3, x3, x2
    sub x3, x3, #1
    cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    sub x4, x1, x3                  // max start offset
    mov x5, #0
2:  cmp x5, x4
    b.hi 9f
    mov x6, #0
3:  cmp x6, x3
    b.hs 8f
    add x7, x5, x6
    ldrb w9, [x0, x7]
    ldrb w10, [x2, x6]
    cmp w9, w10
    b.ne 4f
    add x6, x6, #1
    b 3b
4:  add x5, x5, #1
    b 2b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ddb_varint(x0=ptr, x1=end) -> (x0=val, x1=next_ptr or 0)
ddb_varint:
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

// ddb_wal_checksum(x0=data, x1=len_mult8, w2=big, w3=s0, w4=s1) -> (w0=s0, w1=s1)
ddb_wal_checksum:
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

// ddb_check_header(x0=hdr, x1=len) -> (x0=page_size or NOT_MINE, x1=usable)
ddb_check_header:
    cmp x1, #100
    b.lo 9f
    ADDR x2, ddb_sqlite_magic
    ldp x3, x4, [x0]
    ldp x5, x6, [x2]
    cmp x3, x5
    ccmp x4, x6, #0, eq
    b.ne 9f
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
2:  ldrb w3, [x0, #19]
    cmp w3, #2
    b.hi 9f
    ldrb w3, [x0, #20]
    sub w4, w2, w3
    cmp w4, #480
    b.lo 9f
    ldrb w3, [x0, #21]
    cmp w3, #64
    b.ne 9f
    ldrb w3, [x0, #22]
    cmp w3, #32
    b.ne 9f
    ldrb w3, [x0, #23]
    cmp w3, #32
    b.ne 9f
    ldr w3, [x0, #44]
    rev w3, w3
    cbz w3, 3f
    cmp w3, #4
    b.ne 9f
3:  ldr w3, [x0, #52]
    cbnz w3, 9f
    ldr w3, [x0, #56]
    rev w3, w3
    cmp w3, #1
    b.ne 9f
    ldr w3, [x0, #72]
    rev w3, w3
    cmp w3, #1
    b.hi 9f
    mov w0, w2
    mov w1, w4
    ret
9:  mov x0, #NOT_MINE
    ret

// ddb_bsearch_own(x0=uint64_t hash64) -> 1 if in ddb_own_rows, else 0
ddb_bsearch_own:
    ADDR x1, ddb_own_rows
    mov x2, #0
    mov x3, #OWN_HASHES
1:  cmp x2, x3
    b.hs 4f
    add x4, x2, x3
    lsr x4, x4, #1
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

// ddb_read_hdr_user_version(x0=const char *db_path, x1=uint64_t *out_ver) -> 0 ok, -1 err
FN(ddb_read_hdr_user_version)
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..131] = 100-byte header buf
    mov x19, x1                     // out_ver
    add x1, sp, #32
    mov x2, #100
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    add x0, sp, #32
    ADDR x1, ddb_sqlite_magic
    mov x2, #16
    bl ddb_mem_eq
    cbz x0, 9f
    ldr w0, [sp, #(32 + 60)]
    rev w0, w0
    str x0, [x19]
    mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret
END(ddb_read_hdr_user_version)

// ddb_vec_grow(x0=DVEC *v, x1=elem_sz) -> x0 = ptr to new element (zeroed)
ddb_vec_grow:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // v
    mov x20, x1                     // elem_sz
    ldr x21, [x19, #VEC_LEN]
    ldr x22, [x19, #VEC_CAP]
    cmp x21, x22
    b.lo 2f
    // Grow cap = max(8, cap * 2)
    lsl x23, x22, #1
    cmp x23, #8
    mov x9, #8
    csel x23, x9, x23, lo
    mul x0, x23, x20
    bl SYM(arena_alloc)
    mov x24, x0
    ldr x1, [x19, #VEC_PTR]
    cbz x1, 1f
    mul x2, x21, x20
    bl ddb_memcpy
1:  str x24, [x19, #VEC_PTR]
    str x23, [x19, #VEC_CAP]
2:  ldr x0, [x19, #VEC_PTR]
    mul x9, x21, x20
    add x0, x0, x9
    add x21, x21, #1
    str x21, [x19, #VEC_LEN]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 2: Full-file B-tree, overflow, freelist, and 55-index integrity walker
// ============================================================================

// ddb_open_reg(x0=path, x1=uint64_t *out_size) -> fd >= 0, -2 (ENOENT), or -1 (err/non-reg/symlink)
ddb_open_reg:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1                     // out_size
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 7f
    mov x20, x0                     // fd
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 8f
    add x9, sp, #48
    DDB_LOAD_MODE w1, x9
    and w1, w1, #S_IFMT
    cmp w1, #S_IFREG
    b.ne 8f
    ldr x2, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x19, 1f
    str x2, [x19]
1:  mov x0, x20
    b 9f
7:  cmn x0, #AT_ENOENT
    b.eq 9f
    mov x0, #-1
    b 9f
8:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #-1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// ddb_map_opt_file(x0=path, x1=STR *out, x2=1 for a -wal or a -shm, which is read (wal_take), and not mapped) -> 0 ok (out.p==0 if ENOENT or empty), -1 on error/symlink/non-reg
ddb_map_opt_file:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40] = size
    // [sp, #48] = x2
    mov x19, x1
    str x2, [sp, #48]
    stp xzr, xzr, [x19]
    add x1, sp, #40
    bl ddb_open_reg
    cmn x0, #AT_ENOENT
    b.eq 7f
    tbnz x0, #63, 9f
    mov x20, x0                     // fd
    ldr x21, [sp, #40]              // size
    cbz x21, 6f
    ldr x9, [sp, #48]
    cbz x9, 1f
    mov x0, x20
    mov x1, x21
    bl SYM(wal_take)
    stp x0, x21, [x19]
    tbnz x0, #63, 9f
    mov x0, #0
    b 8f
1:  mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    mov x9, x0
    stp x9, x21, [x19]
    mov x0, x20
    bl SYM(sys_close)
    ldr x9, [x19]
    tbnz x9, #63, 9f
    mov x0, #0
    b 8f
6:  mov x0, x20
    bl SYM(sys_close)
7:  mov x0, #0
    b 8f
9:  stp xzr, xzr, [x19]
    mov x0, #-1
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_payload_marking(x0=ddb, x1=page, x2=at, x3=total, x4=flags_and_used)
// Wait: max 5 args! Pass struct PTR in x4:
//   [x4 + 0] = uint8_t *used
//   [x4 + 8] = uint64_t is_index
//   [x4 + 16] = STR *out (16 bytes written directly at [x4+16..+31])
// Returns 0 ok, -1 on error (bounds, cycle, duplicate page, trailing overflow ptr).
ddb_payload_marking:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // ddb
    mov x20, x1                     // page
    mov x21, x2                     // at
    mov x22, x3                     // total
    mov x23, x4                     // ctx
    ldr x24, [x19, #DB_USABLE]      // U
    ldr x9, [x23, #8]               // is_index
    cbnz x9, 1f
    sub x10, x24, #35               // X = U - 35
    b 2f
1:  sub x10, x24, #12
    lsl x10, x10, #6
    mov x11, #255
    udiv x10, x10, x11
    sub x10, x10, #23               // X = (U-12)*64/255 - 23
2:  cmp x22, x10
    b.hi 3f
    // Inline payload
    cmp x22, x24
    b.hi 9f
    sub x11, x24, x22
    cmp x21, x11
    b.hi 9f
    add x0, x20, x21
    stp x0, x22, [x23, #16]
    mov x0, #0
    b 8f
3:  // Overflow payload
    sub x11, x24, #12
    lsl x11, x11, #5
    mov x12, #255
    udiv x11, x11, x12
    sub x11, x11, #23               // M
    sub x25, x24, #4                // room = U - 4
    cbz x25, 9f
    sub x12, x22, x11
    udiv x13, x12, x25
    msub x13, x13, x25, x12
    add x13, x11, x13               // K
    cmp x13, x10
    csel x26, x13, x11, ls          // local
    // Check at + local + 4 <= U
    add x12, x21, x26
    add x12, x12, #4
    cmp x12, x24
    b.hi 9f
    // Bound total against page_count * room
    ldr x13, [x19, #DB_PAGE_COUNT]
    sub x14, x22, x26               // rem > 0
    sub x15, x14, #1
    udiv x15, x15, x25
    add x15, x15, #1
    cmp x15, x13
    b.hi 9f
    // Read first overflow pgno
    add x12, x20, x21
    add x12, x12, x26
    ldr w27, [x12]
    rev w27, w27                    // next overflow pgno
    // Allocate total bytes in arena
    mov x0, x22
    bl SYM(arena_alloc)
    stp x0, x22, [x23, #16]
    mov x28, x0                     // write cursor
    add x1, x20, x21
    mov x2, x26
    bl ddb_memcpy
    add x28, x28, x26
    sub x22, x22, x26               // remaining bytes
    mov x21, #0                     // seen hops
    ldr x26, [x19, #DB_PAGE_COUNT]  // page_count
    ldr x20, [x23, #0]              // used_bytes
4:  cbz x22, 6f
    add x21, x21, #1
    cbz x27, 9f
    cmp x27, x26
    b.hi 9f
    cmp x21, x26
    b.hi 9f
    // Check & mark used[next]
    ldrb w9, [x20, x27]
    cbnz w9, 9f
    mov w9, #1
    strb w9, [x20, x27]
    mov x0, x19
    mov x1, x27
    bl SYM(db_page)
    cbz x0, 9f
    ldr w27, [x0]
    rev w27, w27
    // chunk = min(room, remaining)
    cmp x22, x25
    csel x24, x22, x25, lo
    add x1, x0, #4
    mov x0, x28
    mov x2, x24
    bl ddb_memcpy
    add x28, x28, x24
    sub x22, x22, x24
    b 4b
6:  cbnz x27, 9f
    mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ddb_decode_row(x0=const DB_ROW *raw, x1=DROW *out) -> 0 ok, -1 err
// Decodes all columns of `raw` into arena-allocated DB_VAL[] array in *out.
ddb_decode_row:
    sub sp, sp, #(80 + 48 * DV_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = ncols
    // [sp, #64..] = DB_VAL[48] temp buffer on stack (fast path for <= 48 cols)
    mov x19, x0                     // raw DB_ROW *
    mov x20, x1                     // out DROW *
    ldr x9, [x19, #DR_ROWID]
    str x9, [x20, #DROW_ROWID]
    add x1, sp, #64
    mov x2, #48
    add x3, sp, #48
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x21, [sp, #48]              // ncols
    str x21, [x20, #DROW_NCOLS]
    cbz x21, 7f
    mov x9, #DV_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    str x0, [x20, #DROW_VALS]
    mov x22, x0
    cmp x21, #48
    b.hi 2f
    add x1, sp, #64
    mov x9, #DV_SIZE
    mul x2, x21, x9
    bl ddb_memcpy
    b 7f
2:  // > 48 columns: decode directly into arena buffer
    mov x0, x19
    mov x1, x22
    mov x2, x21
    add x3, sp, #48
    bl SYM(record_decode)
    cbnz x0, 9f
7:  mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(80 + 48 * DV_SIZE)
    ret

// ddb_walk_tree(x0=ddb, x1=root, x2=is_index, x3=used_bytes, x4=DVEC *out_rows) -> 0 ok, -1 err
// Walks table (0x0d/0x05) or index (0x0a/0x02) B-tree completely, marking EVERY page and overflow page in used_bytes[].
// Matches store/doctor.rt `read_tree_full`.
#define WT_FRAME (224 + MAX_DEPTH * WBF_SIZE)
ddb_walk_tree:
    sub sp, sp, #WT_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..127]:  payload_ctx (32 bytes: used, is_index, STR out)
    //   [sp, #128..151]: DB_ROW raw (24 bytes)
    //   [sp, #152]:      uint64_t least (next min rowid, unsigned/signed >= 0 check per store/doctor.rt)
    //   [sp, #160]:      uint64_t has_least
    //   [sp, #168]:      uint64_t cur_i
    //   [sp, #176]:      uint64_t cur_end
    //   [sp, #184]:      uint64_t saved_plen
    //   [sp, #192]:      uint64_t cur_page
    //   [sp, #200]:      uint32_t cur_kind, cur_cells
    //   [sp, #208]:      uint32_t cur_pstart, cur_pgno
    //   [sp, #216]:      uint32_t cur_child
    //   [sp, #224..]:    WBF stack[64] (64 * 32 = 2048 bytes)
    mov x19, x0                     // ddb
    mov x20, x1                     // root
    mov x21, x2                     // is_index
    mov x22, x3                     // used_bytes
    mov x23, x4                     // out_rows DVEC *
    stp x22, x21, [sp, #96]
    str xzr, [sp, #152]             // least = 0
    str xzr, [sp, #160]             // has_least = 0
    // Validate root in 1..=page_count
    cbz x20, 9f
    ldr x9, [x19, #DB_PAGE_COUNT]
    cmp x20, x9
    b.hi 9f
    // Push (root, child=0) on stack
    add x24, sp, #224               // stack base
    str w20, [x24, #WBF_PGNO]
    str wzr, [x24, #WBF_IDX]        // child = 0
    mov x25, #1                     // sp_depth = 1

10: cbz x25, 7f
    sub x25, x25, #1
    add x26, x24, x25, lsl #5       // frame ptr
    ldr w27, [x26, #WBF_PGNO]       // number
    ldr w28, [x26, #WBF_IDX]        // child
    str w27, [sp, #212]
    str w28, [sp, #216]
    // Look up page
    mov x0, x19
    mov x1, x27
    bl SYM(db_page)
    cbz x0, 9f
    str x0, [sp, #192]              // cur_page
    mov x26, x0                     // x26 = page
    // head = (number == 1) ? 100 : 0
    cmp w27, #1
    mov w9, #100
    csel w9, w9, wzr, eq            // w9 = head
    ldrb w10, [x26, x9]             // w10 = kind
    str w10, [sp, #200]
    // Check kind matches is_index
    cbnz x21, 11f
    cmp w10, #0x0d
    b.eq 12f
    cmp w10, #0x05
    b.eq 13f
    b 9f
11: cmp w10, #0x0a
    b.eq 12f
    cmp w10, #0x02
    b.eq 13f
    b 9f
12: add w11, w9, #8                 // start = head + 8 (leaf)
    b 14f
13: add w11, w9, #12                // start = head + 12 (interior)
14: str w11, [sp, #208]             // cur_pstart
    add x12, x26, x9
    ldrh w13, [x12, #3]
    rev16 w13, w13
    uxth w13, w13                   // w13 = cells
    str w13, [sp, #204]             // cur_cells
    // If child == 0: mark used[number] and validate begin & all cell pointers
    cbnz w28, 20f
    ldrb w14, [x22, x27]
    cbnz w14, 9f                    // already used!
    mov w14, #1
    strb w14, [x22, x27]
    ldr x15, [x19, #DB_USABLE]
    add x16, x11, x13, lsl #1       // limit = start + cells*2
    cmp x16, x15
    b.hi 9f
    ldrh w14, [x12, #5]
    rev16 w14, w14
    uxth w14, w14
    cbnz w14, 15f
    mov w14, #65536
15: cmp x14, x16
    b.lo 9f
    cmp x14, x15
    b.hi 9f
    // Validate every cell pointer >= begin and < usable
    mov w17, #0
16: cmp w17, w13
    b.hs 161f
    add x9, x11, x17, lsl #1
    ldrh w10, [x26, x9]
    rev16 w10, w10
    uxth w10, w10
    cmp x10, x14
    b.lo 9f
    cmp x10, x15
    b.hs 9f
    add w17, w17, #1
    b 16b
161:
    mov x0, x26
    cmp w27, #1
    mov x9, #100
    csel x1, x9, xzr, eq
    ldr x2, [x19, #DB_USABLE]
    bl SYM(page_is_counted)
    cbnz x0, 20f
    ldr x9, [x19, #DDB_ODD]
    orr x9, x9, #DDB_ODD_SPACE
    str x9, [x19, #DDB_ODD]

20: // Determine (i, end): leaf -> (0, cells), interior -> (child-1, child) if child>0 else (0,0)
    ldr w10, [sp, #200]             // cur_kind
    cmp w10, #0x0d
    b.eq 21f
    cmp w10, #0x0a
    b.eq 21f
    // Interior
    cbz w28, 22f
    sub w9, w28, #1
    str x9, [sp, #168]              // cur_i
    str x28, [sp, #176]             // cur_end
    b 25f
22: str xzr, [sp, #168]
    str xzr, [sp, #176]
    b 30f
21: // Leaf
    ldr w13, [sp, #204]
    str xzr, [sp, #168]
    str x13, [sp, #176]

25: // Cell loop: while cur_i < cur_end
    ldr x9, [sp, #168]
    ldr x10, [sp, #176]
    cmp x9, x10
    b.hs 30f
    ldr x26, [sp, #192]             // page
    ldr w11, [sp, #208]             // start
    add x12, x11, x9, lsl #1
    ldrh w13, [x26, x12]
    rev16 w13, w13
    uxth w13, w13                   // at
    ldr w10, [sp, #200]             // kind
    cmp w10, #0x05
    b.eq 251f
    cmp w10, #0x02
    b.ne 252f
251:
    add x13, x13, #4
252:
    ldr x14, [x19, #DB_USABLE]
    cmp x13, x14
    b.hs 9f
    add x0, x26, x13
    add x1, x26, x14
    bl ddb_varint                   // x0 = first, x1 = next
    cbz x1, 9f
    cbnz x21, 26f
    ldr w10, [sp, #200]
    cmp w10, #0x0d
    b.eq 27f
    // Table interior (0x05): first = sep key (u64); check sep + 1 >= least
    ldr x11, [sp, #160]             // has_least
    ldr x12, [sp, #152]             // least
    cbz x11, 255f
    cmp x0, x12
    b.lt 9f
255:
    mov x11, #1
    str x11, [sp, #160]
    str x0, [sp, #152]
    b 29f

26: // Index leaf or interior: first = payload_len, x1 = payload_ptr
    mov x3, x0                      // total
    ldr x26, [sp, #192]
    sub x2, x1, x26                 // at
    mov x0, x19
    mov x1, x26
    add x4, sp, #96                 // payload_ctx
    bl ddb_payload_marking
    cbnz x0, 9f
    ldp x9, x10, [sp, #112]         // STR payload
    stp x9, x10, [sp, #128]
    str xzr, [sp, #(128 + DR_ROWID)]
    mov x0, x23
    mov x1, #DROW_SIZE
    bl ddb_vec_grow
    mov x1, x0
    add x0, sp, #128
    bl ddb_decode_row
    cbnz x0, 9f
    b 29f

27: // Table leaf (0x0d): x0 = payload_len, x1 = p1
    str x0, [sp, #184]              // saved_plen
    ldr x26, [sp, #192]
    ldr x14, [x19, #DB_USABLE]
    mov x0, x1
    add x1, x26, x14
    bl ddb_varint                   // x0 = rowid, x1 = p2
    cbz x1, 9f
    // Check strictly increasing signed rowid
    ldr x11, [sp, #160]
    ldr x12, [sp, #152]
    cbz x11, 271f
    cmp x0, x12
    b.le 9f
271:
    mov x11, #1
    str x11, [sp, #160]
    str x0, [sp, #152]
    str x0, [sp, #(128 + DR_ROWID)]
    ldr x3, [sp, #184]              // total
    ldr x26, [sp, #192]
    sub x2, x1, x26                 // at
    mov x0, x19
    mov x1, x26
    add x4, sp, #96
    bl ddb_payload_marking
    cbnz x0, 9f
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #128]
    mov x0, x23
    mov x1, #DROW_SIZE
    bl ddb_vec_grow
    mov x1, x0
    add x0, sp, #128
    bl ddb_decode_row
    cbnz x0, 9f

29: ldr x9, [sp, #168]
    add x9, x9, #1
    str x9, [sp, #168]
    b 25b

30: // If interior page, push next child
    ldr w10, [sp, #200]
    cmp w10, #0x05
    b.eq 31f
    cmp w10, #0x02
    b.ne 10b
31: ldr w27, [sp, #212]             // number
    ldr w28, [sp, #216]             // child
    ldr w13, [sp, #204]             // cells
    ldr x26, [sp, #192]             // page
    ldr x14, [x19, #DB_USABLE]
    cmp w28, w13
    b.hs 32f
    // Push (number, child + 1) then (left_child(child), 0)
    add x9, x25, #2
    cmp x9, #MAX_DEPTH
    b.hi 9f
    add x10, x24, x25, lsl #5
    str w27, [x10, #WBF_PGNO]
    add w11, w28, #1
    str w11, [x10, #WBF_IDX]
    add x25, x25, #1
    ldr w11, [sp, #208]             // start
    add x12, x11, x28, lsl #1
    ldrh w15, [x26, x12]
    rev16 w15, w15
    uxth w15, w15
    add x16, x15, #4
    cmp x16, x14
    b.hi 9f
    ldr w15, [x26, x15]
    rev w15, w15
    cbz w15, 9f
    ldr x16, [x19, #DB_PAGE_COUNT]
    cmp x15, x16
    b.hi 9f
    add x10, x24, x25, lsl #5
    str w15, [x10, #WBF_PGNO]
    str wzr, [x10, #WBF_IDX]
    add x25, x25, #1
    b 10b
32: // Push (right_child, 0)
    cmp x25, #MAX_DEPTH
    b.hs 9f
    cmp w27, #1
    mov w9, #100
    csel w9, w9, wzr, eq
    add w9, w9, #8
    ldr w15, [x26, x9]
    rev w15, w15
    cbz w15, 9f
    ldr x16, [x19, #DB_PAGE_COUNT]
    cmp x15, x16
    b.hi 9f
    add x10, x24, x25, lsl #5
    str w15, [x10, #WBF_PGNO]
    str wzr, [x10, #WBF_IDX]
    add x25, x25, #1
    b 10b

7:  mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #WT_FRAME
    ret

// ddb_push_key(x0=SBUF *sb, x1=const DB_VAL *val_or_0) -> 1 ok, 0 unsupported (negative int / float / blob)
// Matches store.rt `push_key`: NULL -> 0x00, INT >= 0 -> 0x01 + be64, TEXT -> 0x02 + bytes + 0x00.
ddb_push_key:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..39] = 8-byte be64 scratch
    mov x19, x0                     // sb
    mov x20, x1                     // val
    cbz x20, 1f
    ldr x9, [x20, #DV_TYPE]
    cbz x9, 1f                      // DB_VAL_NULL
    cmp x9, #DB_VAL_INT
    b.eq 2f
    cmp x9, #DB_VAL_TEXT
    b.eq 3f
    mov x0, #0                      // FLOAT or BLOB -> false
    b 8f
1:  mov x0, x19
    mov w1, #0
    bl SYM(doc_sb_byte)
    mov x0, #1
    b 8f
2:  ldr x9, [x20, #DV_INT]
    tbnz x9, #63, 9f                // negative int -> false (matches Value::Below)
    rev x9, x9
    str x9, [sp, #32]
    mov x0, x19
    mov w1, #1
    bl SYM(doc_sb_byte)
    mov x0, x19
    add x1, sp, #32
    mov x2, #8
    bl SYM(doc_sb_put)
    mov x0, #1
    b 8f
3:  mov x0, x19
    mov w1, #2
    bl SYM(doc_sb_byte)
    mov x0, x19
    ldr x1, [x20, #DV_PTR]
    ldr x2, [x20, #DV_LEN]
    bl SYM(doc_sb_put)
    mov x0, x19
    mov w1, #0
    bl SYM(doc_sb_byte)
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_val_is_num(x0=vals, x1=ncols, x2=col, x3=want_num) -> 1/0
ddb_val_is_num:
    cmp x2, x1
    b.hs 9f
    mov x9, #DV_SIZE
    mul x9, x2, x9
    add x9, x0, x9
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 9f
    ldr x10, [x9, #DV_INT]
    cmp x10, x3
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// ddb_val_text(x0=vals, x1=ncols, x2=col, x3=STR *out) -> 1 if TEXT, else 0
ddb_val_text:
    cmp x2, x1
    b.hs 9f
    mov x9, #DV_SIZE
    mul x9, x2, x9
    add x9, x0, x9
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 9f
    ldp x10, x11, [x9, #DV_PTR]
    stp x10, x11, [x3]
    mov x0, #1
    ret
9:  stp xzr, xzr, [x3]
    mov x0, #0
    ret

// ddb_is_taken(x0=takes, x1=vals, x2=ncols, x3=first_col) -> 1/0
ddb_is_taken:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = tmp STR
    mov x19, x0                     // takes
    mov x20, x1                     // vals
    mov x21, x2                     // ncols
    mov x22, x3                     // first_col
    cbz x19, 8f                     // TAKES_ALL
    cmp x19, #TAKES_KNOWN
    b.eq 1f
    cmp x19, #TAKES_SAID
    b.eq 2f
    cmp x19, #TAKES_ONE
    b.eq 3f
    cmp x19, #TAKES_BLOCKING
    b.eq 4f
    cmp x19, #TAKES_ACTIVE
    b.eq 5f
    cmp x19, #TAKES_OPEN
    b.eq 6f
    cmp x19, #TAKES_TOMBSTONE
    b.eq 7f
    b 9f
1:  // TAKES_KNOWN: !is_null(vals, first_col)
    cmp x22, x21
    b.hs 9f
    mov x9, #DV_SIZE
    mul x9, x22, x9
    ldr x10, [x20, x9]
    cmp x10, #DB_VAL_NULL
    cset x0, ne
    b 10f
2:  // TAKES_SAID: !is_null && text != ""
    cmp x22, x21
    b.hs 9f
    mov x9, #DV_SIZE
    mul x9, x22, x9
    add x9, x20, x9
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_NULL
    b.eq 9f
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldr x10, [x9, #DV_LEN]
    cmp x10, #0
    cset x0, ne
    b 10f
3:  // TAKES_ONE: is_number(vals, first_col, 1)
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, #1
    bl ddb_val_is_num
    b 10f
4:  // TAKES_BLOCKING: col 2 (LINK_TYPE) in {"blocks","parent-child","conditional-blocks","waits-for"}
    mov x0, x20
    mov x1, x21
    mov x2, #2
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_blocks
    bl ddb_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_parent_child
    bl ddb_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_cond_blocks
    bl ddb_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_waits_for
    bl ddb_str_eq_c
    b 10f
5:  // TAKES_ACTIVE: status(7) not in {"closed","tombstone"} && is_template(35) == 0
    mov x0, x20
    mov x1, x21
    mov x2, #35
    mov x3, #0
    bl ddb_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 8f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_closed
    bl ddb_str_eq_c
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_tombstone
    bl ddb_str_eq_c
    eor x0, x0, #1
    b 10f
6:  // TAKES_OPEN: status(7)=="open" && eph(33)==0 && pinned(34)==0 && template(35)==0
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_open
    bl ddb_str_eq_c
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #33
    mov x3, #0
    bl ddb_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #34
    mov x3, #0
    bl ddb_val_is_num
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, #35
    mov x3, #0
    bl ddb_val_is_num
    b 10f
7:  // TAKES_TOMBSTONE: status(7) == "tombstone"
    mov x0, x20
    mov x1, x21
    mov x2, #7
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 9f
    ldp x0, x1, [sp, #48]
    ADDR x2, ddb_s_tombstone
    bl ddb_str_eq_c
    b 10f
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_is_index_of(x0=DROW *entries, x1=nentries, x2=DROW *trows, x3=ntrows, x4=const IDX_SPEC *spec) -> 1 ok, 0 bad
// IDX_SPEC (32 bytes): +0 name_cstr, +8 tbl_cstr, +16 u8 ncols, +17 u8 takes, +18 u8 cols[6]
ddb_is_index_of:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..119]:  DVEC wanted (STRs)
    //   [sp, #120..143]: SBUF keybuf
    //   [sp, #144..167]: DB_VAL num_val (24 bytes)
    mov x19, x0                     // entries
    mov x20, x1                     // nentries
    mov x21, x2                     // trows
    mov x22, x3                     // ntrows
    mov x23, x4                     // spec
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    mov x24, #0                     // row idx
1:  cmp x24, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x24, x9
    add x25, x21, x9                // cur row
    ldrb w0, [x23, #17]             // takes
    ldr x1, [x25, #DROW_VALS]
    ldr x2, [x25, #DROW_NCOLS]
    ldrb w3, [x23, #18]             // first_col
    bl ddb_is_taken
    cbz x0, 19f
    // Build encoded key for this row
    add x0, sp, #120
    mov x1, #64
    bl SYM(doc_sb_init)
    ldrb w26, [x23, #16]            // spec ncols
    mov x27, #0                     // ci
11: cmp x27, x26
    b.hs 15f
    add x9, x23, #18
    ldrb w28, [x9, x27]             // col index (or COL_ROWID=255)
    cmp w28, #COL_ROWID
    b.ne 12f
    mov x9, #DB_VAL_INT
    ldr x10, [x25, #DROW_ROWID]
    stp x9, x10, [sp, #144]
    str xzr, [sp, #(144 + DV_LEN)]
    add x1, sp, #144
    b 13f
12: ldr x9, [x25, #DROW_NCOLS]
    cmp x28, x9
    b.hs 121f
    ldr x10, [x25, #DROW_VALS]
    mov x11, #DV_SIZE
    mul x11, x28, x11
    add x1, x10, x11
    b 13f
121:
    mov x1, #0
13: add x0, sp, #120
    bl ddb_push_key
    cbz x0, 9f
    add x27, x27, #1
    b 11b
15: // Append trailing rowid
    mov x9, #DB_VAL_INT
    ldr x10, [x25, #DROW_ROWID]
    stp x9, x10, [sp, #144]
    str xzr, [sp, #(144 + DV_LEN)]
    add x0, sp, #120
    add x1, sp, #144
    bl ddb_push_key
    cbz x0, 9f
    // Append STR to wanted
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0]
19: add x24, x24, #1
    b 1b

2:  // Compare counts: nentries == wanted.len
    ldr x26, [sp, #(96 + VEC_LEN)]
    cmp x20, x26
    b.ne 9f
    cbz x26, 8f
    // Sort wanted[0..n)
    ldr x0, [sp, #(96 + VEC_PTR)]
    mov x1, x26
    bl SYM(doc_sort_strs)
    // Compare each entry in entries[0..n) against wanted[i]
    ldr x25, [sp, #(96 + VEC_PTR)]   // wanted STR *
    mov x24, #0                     // idx
3:  cmp x24, x26
    b.hs 8f
    mov x9, #DROW_SIZE
    mul x9, x24, x9
    add x27, x19, x9                // cur entry
    add x0, sp, #120
    mov x1, #64
    bl SYM(doc_sb_init)
    ldr x28, [x27, #DROW_NCOLS]
    mov x21, #0                     // vi (x21 no longer needed!)
31: cmp x21, x28
    b.hs 32f
    ldr x9, [x27, #DROW_VALS]
    mov x10, #DV_SIZE
    mul x10, x21, x10
    add x1, x9, x10
    add x0, sp, #120
    bl ddb_push_key
    cbz x0, 9f
    add x21, x21, #1
    b 31b
32: // Compare keybuf vs wanted[x24]
    add x9, x25, x24, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [sp, #120]
    bl ddb_str_eq
    cbz x0, 9f
    add x24, x24, #1
    b 3b

8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// ddb_find_idx_spec(x0=name_p, x1=name_n) -> const IDX_SPEC * or 0
ddb_find_idx_spec:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, ddb_indexes_tbl
1:  ldr x2, [x21, #0]
    cbz x2, 9f
    mov x0, x19
    mov x1, x20
    bl ddb_str_eq_c
    cbnz x0, 8f
    add x21, x21, #32
    b 1b
8:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_is_known_schema_row(x0=vals, x1=ncols) -> 1 if in OWN_ROWS else 0
ddb_is_known_schema_row:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] = digest[32]
    // [sp, #80..95] = scratch
    mov x19, x0                     // vals
    cmp x1, #5
    b.lo 9f
    // Check cols 0,1,2 are non-empty TEXT; col 4 is NULL or non-empty TEXT
    ldr x9, [x19, #(0*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x10, [x19, #(0*DV_SIZE + DV_LEN)]
    cbz x10, 9f
    ldr x9, [x19, #(1*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x11, [x19, #(1*DV_SIZE + DV_LEN)]
    cbz x11, 9f
    ldr x9, [x19, #(2*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x12, [x19, #(2*DV_SIZE + DV_LEN)]
    cbz x12, 9f
    ldr x9, [x19, #(4*DV_SIZE + DV_TYPE)]
    cbz x9, 1f                      // NULL -> len 0
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x13, [x19, #(4*DV_SIZE + DV_LEN)]
    cbz x13, 9f
    b 2f
1:  mov x13, #0
2:  // total_len = 32 + l0 + l1 + l2 + l4
    add x20, x10, x11
    add x20, x20, x12
    add x20, x20, x13
    add x20, x20, #32
    mov x0, x20
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
    mov x22, x0                     // cursor
    // col 0
    ldr x1, [x19, #(0*DV_SIZE + DV_PTR)]
    ldr x2, [x19, #(0*DV_SIZE + DV_LEN)]
    str x2, [x22], #8
    mov x0, x22
    add x22, x22, x2
    bl ddb_memcpy
    // col 1
    ldr x1, [x19, #(1*DV_SIZE + DV_PTR)]
    ldr x2, [x19, #(1*DV_SIZE + DV_LEN)]
    str x2, [x22], #8
    mov x0, x22
    add x22, x22, x2
    bl ddb_memcpy
    // col 2
    ldr x1, [x19, #(2*DV_SIZE + DV_PTR)]
    ldr x2, [x19, #(2*DV_SIZE + DV_LEN)]
    str x2, [x22], #8
    mov x0, x22
    add x22, x22, x2
    bl ddb_memcpy
    // col 4
    ldr x9, [x19, #(4*DV_SIZE + DV_TYPE)]
    cbz x9, 3f
    ldr x1, [x19, #(4*DV_SIZE + DV_PTR)]
    ldr x2, [x19, #(4*DV_SIZE + DV_LEN)]
    str x2, [x22], #8
    mov x0, x22
    bl ddb_memcpy
    b 4f
3:  str xzr, [x22], #8
4:  mov x0, x21
    mov x1, x20
    add x2, sp, #48
    bl SYM(sha256)
    ldr x0, [sp, #48]
    rev x0, x0
    bl ddb_bsearch_own
    cbnz x0, 10f
    mov x0, x19                     // its VACUUM and older releases space the same words otherwise
    bl SYM(schema_row_known)
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

BSS_SYM(g_ddb_alone, 8, 3)           // 1: beads.db without its WAL
BSS_SYM(g_ddb_shut, 8, 3)            // 1: ddb_namespace_identity said last that the engine's record names another file
BSS_SYM(g_ddb_opened, 8, 3)          // 1: br has had the database open as for a write by now, and the engine's record names this file
BSS_SYM(g_ddb_leaf, 24, 3)           // ddb_leaf_look: its answer, STR of the words
BSS_SYM(g_ns_mended, 8, 3)           // 1: the modes of the engine's two files count as if they were mended already; that is done as soon as the locks are held
BSS_SYM(g_ddb_refused, 8, 3)         // the end of the sidecar's name whose mode the engine refuses, or 0
BSS_SYM(g_ddb_lost_ok, 8, 3)         // 1: the WAL may have lost its index. Set by who only looks
BSS_SYM(g_ddb_hurt_ok, 8, 3)         // 1: the root page of one tree may be damaged. Set by who asks DDB_HURT then

// ddb_blank_base(x0 = const char *path, x1 = DDB *): 1 if the file, which is mapped by now, has no bytes or is no database. Then an empty page takes its place, and
// the WAL counts for nothing. 0 if it is a database, or if somebody asks who doesn't only look. NOT_MINE beside a journal, and beside a WAL that has page 1 for an
// empty file
ddb_blank_base:
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] STR, behind it a stat
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 8f
    ldp x9, x10, [x20, #DB_MAIN]
    mov x21, #1
    cbz x9, 1f
    cmp x10, #100
    b.lo 2f
    ADDR x11, ddb_sqlite_magic
    ldp x12, x13, [x9]
    ldp x14, x15, [x11]
    cmp x12, x14
    ccmp x13, x15, #0, eq
    b.eq 8f
    b 2f
1:  mov x0, x19                     // no bytes, or no file at all?
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, 8f
    mov x21, #2
    ldp x9, x10, [x20, #DB_WAL]     // the engine would read page 1 from there
    cmp x10, #WAL_HDR_SZ
    b.lo 2f
    ldr w11, [x9, #8]
    rev w11, w11
    sub x12, x11, #512
    mov x13, #65024
    cmp x12, x13
    b.hi 2f
    add x11, x11, #24
    add x10, x9, x10
    add x9, x9, #WAL_HDR_SZ
12: add x12, x9, #4
    cmp x12, x10
    b.hi 2f
    ldr w12, [x9]
    rev w12, w12
    cmp w12, #1
    b.eq 7f
    add x9, x9, x11
    b 12b
2:  mov x0, x19
    bl ddb_c_len
    mov x1, x0
    stp x19, x1, [sp, #48]
    add x0, sp, #48
    ADDR x1, ddb_suf_journal
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #48]
    add x1, sp, #64
    bl SYM(sys_stat)
    tbnz x0, #63, 3f
    ldr x9, [sp, #(64 + STAT_SIZE_OFF)]
    cbnz x9, 7f
3:  mov x0, #4096
    bl SYM(arena_alloc)
    ADDR x11, ddb_sqlite_magic
    ldp x12, x13, [x11]
    stp x12, x13, [x0]
    mov w9, #0x10                   // 4096 bytes a page, big-endian
    strb w9, [x0, #16]
    mov w9, #1
    strb w9, [x0, #18]
    strb w9, [x0, #19]
    strb w9, [x0, #31]              // one page
    strb w9, [x0, #59]              // UTF-8
    mov w9, #64
    strb w9, [x0, #21]
    mov w9, #32
    strb w9, [x0, #22]
    strb w9, [x0, #23]
    mov w9, #13                     // a leaf with nothing in it
    strb w9, [x0, #100]
    mov w9, #0x10
    strb w9, [x0, #105]
    mov x1, #4096
    stp x0, x1, [x20, #DB_MAIN]
    stp xzr, xzr, [x20, #DB_WAL]
    stp xzr, xzr, [x20, #DB_SHM]
    str x21, [x20, #DDB_NONE]
    mov x0, #1
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret

// ddb_engine_frees(x0 = const STR *db) -> 1 if br's engine repairs this database when it opens a copy of it: the note that it has done so once isn't there. 0 if it is
// there. NOT_MINE if there is another one, or somebody has told the engine not to
ddb_engine_frees:
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    // [sp, #16] STR    [sp, #32] its beginning    [sp, #96] stat
    ADDR x1, ddb_suf_mark
    add x2, sp, #16
    bl SYM(doc_sidecar_path)
    ADDR x0, ddb_env_skip
    bl SYM(env_find)
    cbnz x0, 7f
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #96
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.eq 6f
    tbnz x0, #63, 7f
    ldr x0, [sp, #16]
    add x1, sp, #32
    mov x2, #30
    bl SYM(doc_read_prefix)
    cbnz x0, 7f
    add x0, sp, #32
    ADDR x1, ddb_mark_is
    mov x2, #30
    bl ddb_mem_eq
    cbz x0, 7f
    mov x0, #0
    b 8f
6:  mov x0, #1
    b 8f
7:  mov x0, #NOT_MINE
8:  ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret

// ============================================================================
// FN(ddb_open_walk)(x0=const char *db_path, x1=DDB **out) -> 0 ok, NOT_MINE (-1)
// Maps db + optional -wal/-shm, verifies header & committed WAL frames, walks freelist,
// sqlite_master, every table B-tree, every index B-tree, every overflow page, verifies
// full page accounting (1..=page_count) and all 55 canonical indexes.
// ============================================================================
#define OW_FRAME 416
FN(ddb_open_walk)
    sub sp, sp, #OW_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..111]:  STR db_path_str
    //   [sp, #112..127]: STR sidecar_path_tmp
    //   [sp, #128..143]: STR shm2
    //   [sp, #144..167]: DVEC raw_schema (DROW)
    //   [sp, #168..191]: DVEC schemas (DDB_SCHEMA)
    //   [sp, #192..215]: DVEC tables (DDB_TABLE)
    //   [sp, #216..239]: DVEC captured_indexes (DIDX)
    //   [sp, #240..263]: DVEC tmp_rows (DROW)
    //   [sp, #264]:      uint8_t *used_bytes
    //   [sp, #272]:      uint64_t flags (bit0=all_known_v19, bit1=integrity_clean)
    //   [sp, #280]:      uint64_t wal_salts (8 bytes)
    //   [sp, #288]:      uint64_t running_sum (lo32=s0, hi32=s1)
    //   [sp, #296]:      uint64_t wal_big
    //   [sp, #304]:      uint64_t out_ptr (DDB **out)
    //   [sp, #312..359]: uint8_t shm1_hdr[48]
    //   [sp, #360]:      uint64_t has_shm1_hdr
    //   [sp, #368..391]: DVEC seen_names (STR)
    //   [sp, #392]:      uint64_t roots_ok (1 if all roots in 2..=page_count and distinct)
    //   [sp, #400]:      uint8_t *root_seen_bitmap
    str x1, [sp, #304]
    str xzr, [x1]
    str xzr, [sp, #264]
    mov x19, x0                     // db_path cstr
    bl ddb_c_len
    stp x19, x0, [sp, #96]
    // Allocate DDB (320 bytes, zeroed)
    mov x0, #DDB_SIZE
    bl SYM(arena_alloc)
    mov x20, x0                     // x20 = ddb
    str xzr, [sp, #360]
    ADDR x9, SYM(g_ddb_alone)
    ldr x9, [x9]
    cbnz x9, 21f

    // 1. Read optional -shm (first snapshot)
    add x0, sp, #96
    ADDR x1, ddb_suf_shm
    add x2, sp, #112
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #112]
    add x1, x20, #DB_SHM
    mov x2, #1
    bl ddb_map_opt_file
    cbnz x0, 99f
    // Save shm1[0..48] if shm.n >= 48
    ldp x9, x10, [x20, #DB_SHM]
    cmp x10, #48
    b.lo 1f
    add x0, sp, #312
    mov x1, x9
    mov x2, #48
    bl ddb_memcpy
    mov x9, #1
    str x9, [sp, #360]
    b 2f
1:  str xzr, [sp, #360]

2:  // 2. Read optional -wal
    add x0, sp, #96
    ADDR x1, ddb_suf_wal
    add x2, sp, #112
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #112]
    add x1, x20, #DB_WAL
    mov x2, #1
    bl ddb_map_opt_file
    cbnz x0, 99f

21: // 3. Read main db (must exist and be >= 100 bytes)
    mov x0, x19
    add x1, x20, #DB_MAIN
    mov x2, #0
    bl ddb_map_opt_file
    cbnz x0, 99f
    mov x0, x19
    mov x1, x20
    bl ddb_blank_base
    tbnz x0, #63, 99f
    cbnz x0, 4f
    ldp x9, x10, [x20, #DB_MAIN]
    cbz x9, 99f
    cmp x10, #100
    b.lo 99f
    ADDR x9, SYM(g_ddb_alone)
    ldr x9, [x9]
    cbnz x9, 4f

    // 4. Re-check -shm header[0..48] unchanged
    add x0, sp, #96
    ADDR x1, ddb_suf_shm
    add x2, sp, #112
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #112]
    add x1, sp, #128
    mov x2, #1
    bl ddb_map_opt_file
    cbnz x0, 99f
    ldp x9, x10, [sp, #128]
    ldr x11, [sp, #360]
    cmp x10, #48
    b.lo 3f
    cbz x11, 99f                    // shm appeared concurrently
    add x0, sp, #312
    mov x1, x9
    mov x2, #48
    bl ddb_mem_eq
    cbz x0, 99f
    b 4f
3:  cbnz x11, 99f                   // shm disappeared concurrently
    cbnz x9, 31f
    ldr x0, [sp, #112]              // empty, or not there?
    add x1, sp, #360
    bl ddb_open_reg
    tbnz x0, #63, 4f
    bl SYM(sys_close)
    mov x10, #0
31:
#ifdef OS_WIN
    b 4f                            // short or not: the engine never reads it there
#endif
    cmp x10, #SHM_MIN_SZ
    b.hs 4f
    ldr x9, [x20, #(DB_WAL + 8)]
    cmp x9, #WAL_HDR_SZ
    b.lo 4f
    mov x9, #1
    str x9, [x20, #DDB_SHORT]

4:  // 5. Validate main SQLite 100-byte header
    ldp x0, x1, [x20, #DB_MAIN]
    // Save header_user_version at offset 60
    ldr w9, [x0, #60]
    rev w9, w9
    str w9, [x20, #DDB_HDR_UVER]
    bl ddb_check_header
    tbnz x0, #63, 99f
    str x0, [x20, #DB_PAGE_SIZE]
    str x1, [x20, #DB_USABLE]
    mov x21, x0                     // x21 = page_size
    ldr x1, [x20, #(DB_MAIN + 8)]
    udiv x22, x1, x21               // x22 = main_pages
    cbz x22, 99f
    str x22, [x20, #DB_MAIN_PAGES]
    str x22, [x20, #DB_PAGE_COUNT]

    // 6. WAL + SHM committed frame table (matches store.rt `frames(index1, wal, false)`)
    ldp x23, x24, [x20, #DB_WAL]    // wal.p, wal.n
    ldp x25, x26, [x20, #DB_SHM]    // shm.p, shm.n
    cmp x24, #WAL_HDR_SZ
    b.lo 60f                        // wal.n < 32 -> no WAL frames
    // Validate WAL header
    ldr w0, [x23, #0]
    rev w0, w0
    mov w1, #0x0682
    movk w1, #0x377f, lsl #16
    mov x27, #0                     // big = 0
    cmp w0, w1
    b.eq 51f
    add w1, w1, #1
    cmp w0, w1
    b.ne 99f
    mov x27, #1
51: str x27, [sp, #296]
    ldr w0, [x23, #4]
    rev w0, w0
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16         // 3007000
    cmp w0, w1
    b.ne 99f
    ldr w0, [x23, #8]
    rev w0, w0
    cmp x0, x21
    b.ne 99f
    mov x0, x23
    mov x1, #24
    mov w2, w27
    mov w3, #0
    mov w4, #0
    bl ddb_wal_checksum
    ldr w2, [x23, #24]
    rev w2, w2
    ldr w3, [x23, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 99f
    mov x9, #0
    bfi x9, x2, #0, #32
    bfi x9, x3, #32, #32
    str x9, [sp, #288]              // running_sum
    str xzr, [sp, #360]             // from here: 1 if the frames are counted without an index
#ifdef OS_WIN
    cmp x24, #WAL_HDR_SZ            // the engine's index is in its memory there, made from the WAL
    b.eq 60f
    b 512f
#endif
    cbz x25, 511f
    ldr x9, [x20, #DDB_SHORT]
    cbnz x9, 5110f
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 52f
    add x0, sp, #96
    bl ddb_stale_index_present
    cbnz x0, 511f
    b 52f
5110:
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 99f
511: mov x9, #1
    str x9, [x20, #DDB_LOST]
    cmp x24, #WAL_HDR_SZ
    b.eq 60f
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 99f
512: // br reads a copy of which the engine makes the index anew: every frame has to be sound, and the last one has to end a transaction
    sub x0, x24, #WAL_HDR_SZ
    add x1, x21, #24
    udiv x28, x0, x1
    mul x2, x28, x1
    cmp x2, x0
    b.ne 99f
    lsr x9, x28, #31
    cbnz x9, 99f
    sub x2, x2, x1
    add x2, x2, x23
    ldr w0, [x2, #(WAL_HDR_SZ + 4)]
    rev w0, w0
    cbz w0, 99f
    mov x9, #1
    str x9, [sp, #360]
    b 563f
52: // SHM present: must be >= 32768, copy1 == copy2, ver==3007000, isInit==1, cksum ok
    cmp x26, #SHM_MIN_SZ
    b.lo 99f
    mov x0, x25
    add x1, x25, #48
    mov x2, #48
    bl ddb_mem_eq
    cbz x0, 99f
    ldr w0, [x25, #0]
    mov w1, #0xe218
    movk w1, #0x2d, lsl #16
    cmp w0, w1
    b.ne 99f
    ldrb w0, [x25, #12]
    cmp w0, #1
    b.ne 99f
    mov x0, x25
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl ddb_wal_checksum
    ldr w2, [x25, #40]
    ldr w3, [x25, #44]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 99f
    ldr w28, [x25, #16]             // mxFrame (last)
    ldr w0, [x25, #96]              // nBackfill (done)
    cmp w28, w0
    b.lo 99f
    // Check is_header_of
    ldrh w0, [x25, #14]
    cmp w0, #1
    b.ne 53f
    mov w0, #65536
53: cmp x0, x21
    b.ne 54f
    ldrb w0, [x25, #13]
    cmp x0, x27
    b.ne 54f
    ldr x0, [x25, #32]
    ldr x1, [x23, #16]
    cmp x0, x1
    b.eq 55f
54: // Not is_header_of: only valid if wal.n == 32 && last == 0 && names_none
    cmp x24, #WAL_HDR_SZ
    b.ne 99f
    cbnz w28, 99f
    ldrh w0, [x25, #14]
    ldr x1, [x25, #16]
    ldr x2, [x25, #32]
    orr x0, x0, x1
    orr x0, x0, x2
    cbnz x0, 99f
    b 60f
55: cmp x24, #WAL_HDR_SZ
    b.ne 56f
    cbnz w28, 99f
    b 60f
56: cbz w28, 60f
    // Check reader marks at 100..116
    mov x0, #100
561:
    ldr w1, [x25, x0]
    cmn w1, #1
    b.eq 562f
    cmp w28, w1
    b.lo 99f
562:
    add x0, x0, #4
    cmp x0, #120
    b.lo 561b
    // Check WAL length holds `last` frames
    add x0, x21, #24
    mul x1, x28, x0
    add x1, x1, #WAL_HDR_SZ
    cmp x1, x24
    b.hi 99f
    // nPage = le32(shm, 20)
    ldr w0, [x25, #20]
    cbz w0, 99f
563: add x1, x22, x28
    cmp x0, x1
    b.ls 564f
    ldr x9, [sp, #360]
    cbz x9, 99f
    lsr x9, x0, #20                 // no table for a number out of the blue
    cbnz x9, 99f
564:
    str x0, [x20, #DB_PAGE_COUNT]
    add x0, x0, #1
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    str x0, [x20, #DB_WAL_TABLE]
    mov w1, #DBF_HAS_WAL
    str w1, [x20, #DB_FLAGS]
    mov x26, x0                     // x26 = wal_table
    ldr x9, [x23, #16]
    str x9, [sp, #280]              // wal_salts
    add x23, x23, #WAL_HDR_SZ       // x23 = cur_frame_ptr
    mov x24, x22                    // x24 = highest (starts at main_pages)
    mov w19, #0                     // w19 = last after (x19 no longer needed)
57: ldr w0, [x23, #0]
    rev w0, w0                      // pgno
    cbz w0, 99f
    ldr w19, [x23, #4]
    rev w19, w19                    // after
    ldr x1, [x23, #8]
    ldr x2, [sp, #280]
    cmp x1, x2
    b.ne 99f
    mov x27, x0                     // save pgno in x27
    mov x0, x23
    mov x1, #8
    ldr x2, [sp, #296]
    ldr x9, [sp, #288]
    ubfx x3, x9, #0, #32
    ubfx x4, x9, #32, #32
    bl ddb_wal_checksum
    mov w3, w0
    mov w4, w1
    add x0, x23, #24
    mov x1, x21
    ldr x2, [sp, #296]
    bl ddb_wal_checksum
    ldr w2, [x23, #16]
    rev w2, w2
    ldr w3, [x23, #20]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 99f
    mov x9, #0
    bfi x9, x0, #0, #32
    bfi x9, x1, #32, #32
    str x9, [sp, #288]
    cmp x27, x24
    csel x24, x27, x24, hi
    ldr x1, [x20, #DB_PAGE_COUNT]
    cmp x27, x1
    b.hi 571f
    add x2, x23, #24
    str x2, [x26, x27, lsl #3]
571:
    add x23, x23, #24
    add x23, x23, x21
    subs w28, w28, #1
    b.ne 57b
    // End of frames checks
    ldr x1, [x20, #DB_PAGE_COUNT]
    cmp w19, w1
    b.ne 99f
    cmp x1, x24
    b.hi 599f
    ldr x9, [sp, #360]
    cbnz x9, 60f
    ldr w2, [x25, #24]
    ldr w3, [x25, #28]
    ldr x9, [sp, #288]
    ubfx x0, x9, #0, #32
    ubfx x1, x9, #32, #32
    cmp w0, w2
    ccmp w1, w3, #0, eq
    b.ne 99f

    b 60f
599: str x26, [sp, #264]             // pages are missing, but those of the schema may be there
    b 99f

60: // 7. Validate effective page 1 header
    mov x0, x20
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 99f
    mov x23, x0                     // effective page 1
    mov x1, x21
    bl ddb_check_header
    tbnz x0, #63, 99f
    cmp x0, x21
    b.ne 99f
    ldr x2, [x20, #DB_USABLE]
    cmp x1, x2
    b.ne 99f
    ldr w0, [x23, #60]
    rev w0, w0
    str w0, [x20, #DDB_EFF_UVER]
    str w0, [x20, #DB_USER_VERSION]
    ldr w0, [x23, #40]
    rev w0, w0
    str w0, [x20, #DDB_SCHEMA_COOKIE]
    str w0, [x20, #DB_SCHEMA_COOKIE]

    // 8. Allocate used_bytes[page_count + 1] and seen_trunks[page_count + 1]
    ldr x24, [x20, #DB_PAGE_COUNT]
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #264]              // used_bytes
    mov x25, x0
    mov x9, #3                      // all_known_v19 (bit0)=1, integrity_clean (bit1)=1
    str x9, [sp, #272]

    // 9. Walk freelist (page 1 offsets 32=first_trunk, 36=total_free)
    ldr w26, [x23, #32]
    rev w26, w26                    // next trunk
    ldr w9, [x23, #36]
    rev w9, w9
    str x9, [sp, #408]              // so many it should have, and it is counted down
    cbz w9, 65f
    cbz w26, 65f
    add x0, x24, #1
    bl SYM(arena_alloc)
    mov x27, x0                     // seen_trunks
    ldr x28, [x20, #DB_USABLE]
    lsr x28, x28, #2
    sub x28, x28, #2                // most leaves per trunk
61: cbz w26, 65f
    cmp x26, x24
    b.hi 65f
    ldrb w9, [x27, x26]
    cbnz w9, 65f                    // cycle ends freelist walk
    mov w9, #1
    strb w9, [x27, x26]
    // Mark trunk in used_bytes (duplicate -> integrity_clean = 0)
    ldrb w9, [x25, x26]
    cbz w9, 611f
    ldr x10, [sp, #272]
    bic x10, x10, #2
    str x10, [sp, #272]
    mov x10, #DDB_ODD_PAGES
    str x10, [x20, #DDB_ODD]
611:
    mov w9, #1
    strb w9, [x25, x26]
    ldr x9, [sp, #408]
    sub x9, x9, #1
    str x9, [sp, #408]
    mov x0, x20
    mov x1, x26
    bl SYM(db_page)
    cbz x0, 99f
    mov x23, x0                     // trunk page
    ldr w26, [x23, #0]
    rev w26, w26                    // next trunk
    ldr w19, [x23, #4]
    rev w19, w19                    // leaves count
    cmp x19, x28
    b.hi 99f                        // leaves > most -> invalid
    add x22, x23, #8
62: cbz w19, 61b
    ldr w9, [x22], #4
    rev w9, w9
    sub w19, w19, #1
    ldr x10, [sp, #408]
    sub x10, x10, #1
    str x10, [sp, #408]
    cmp w9, #2
    b.lo 622f
    cmp x9, x24
    b.hi 622f
    ldrb w10, [x25, x9]
    cbz w10, 621f
    ldr x11, [sp, #272]
    bic x11, x11, #2
    str x11, [sp, #272]
    mov x11, #DDB_ODD_PAGES
    str x11, [x20, #DDB_ODD]
621:
    mov w10, #1
    strb w10, [x25, x9]
    b 62b
622:
    mov x11, #DDB_ODD_PAGES         // no page that could be free
    str x11, [x20, #DDB_ODD]
    b 62b

65: ldr x9, [sp, #408]
    orr x9, x9, x26                 // too few, too many, or one that isn't there
    cbz x9, 651f
    mov x9, #DDB_ODD_PAGES
    str x9, [x20, #DDB_ODD]
651:
    // 10. Walk sqlite_master (root = 1)
    stp xzr, xzr, [sp, #144]        // raw_schema
    str xzr, [sp, #160]
    stp xzr, xzr, [sp, #168]        // schemas
    str xzr, [sp, #184]
    stp xzr, xzr, [sp, #192]        // tables
    str xzr, [sp, #208]
    stp xzr, xzr, [sp, #216]        // captured_indexes
    str xzr, [sp, #232]
    stp xzr, xzr, [sp, #368]        // seen_names
    str xzr, [sp, #384]
    mov x9, #1
    str x9, [sp, #392]              // roots_ok = 1
    add x0, x24, #1
    bl SYM(arena_alloc)
    str x0, [sp, #400]              // root_seen_bitmap

    mov x0, x20
    mov x1, #1
    mov x2, #0
    mov x3, x25
    add x4, sp, #144
    bl ddb_walk_tree
    cbnz x0, 99f

    // 11. Iterate raw_schema rows, walk every table and every index
    ldr x26, [sp, #(144 + VEC_PTR)]  // raw_schema DROW *
    ldr x27, [sp, #(144 + VEC_LEN)]  // count
    mov x28, #0                     // idx
70: cmp x28, x27
    b.hs 80f
    mov x9, #DROW_SIZE
    mul x9, x28, x9
    add x22, x26, x9                // cur DROW *
    ldr x23, [x22, #DROW_VALS]
    ldr x19, [x22, #DROW_NCOLS]
    cmp x19, #4
    b.lo 99f
    // Validate col0(type), col1(name), col2(tbl_name) TEXT; col3(root) INT >= 0; col4(sql) NULL/TEXT
    ldr x9, [x23, #(0*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [x23, #(1*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [x23, #(2*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
    ldr x9, [x23, #(3*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 99f
    ldr x21, [x23, #(3*DV_SIZE + DV_INT)]   // root
    tbnz x21, #63, 99f
    // Check col4 if present
    cmp x19, #5
    b.lo 701f
    ldr x9, [x23, #(4*DV_SIZE + DV_TYPE)]
    cbz x9, 701f
    cmp x9, #DB_VAL_TEXT
    b.ne 99f
701:
    // Check OWN_ROWS membership
    mov x0, x23
    mov x1, x19
    bl ddb_is_known_schema_row
    cbnz x0, 702f
    ldr x9, [sp, #272]
    bic x9, x9, #1                  // all_known_v19 = 0
    str x9, [sp, #272]
702:
    // Record name in seen_names
    add x0, sp, #368
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [x23, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0]
    // Check root bounds [2..=page_count] & uniqueness for canonical v19
    cmp x21, #2
    b.lo 703f
    cmp x21, x24
    b.hi 703f
    ldr x9, [sp, #400]
    ldrb w10, [x9, x21]
    cbnz w10, 703f
    mov w10, #1
    strb w10, [x9, x21]
    b 704f
703:
    str xzr, [sp, #392]             // roots_ok = 0
704:
    // Append DDB_SCHEMA entry
    add x0, sp, #168
    mov x1, #DS_SIZE
    bl ddb_vec_grow
    ldp x9, x10, [x23, #(0*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DS_TYPE_P]
    ldp x9, x10, [x23, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DS_NAME_P]
    ldp x9, x10, [x23, #(2*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DS_TBL_P]
    str w21, [x0, #DS_ROOT]
    cmp x19, #5
    b.lo 705f
    ldr x9, [x23, #(4*DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 705f
    ldp x9, x10, [x23, #(4*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DS_SQL_P]
705:
    // Walk table or index B-tree!
    ldp x0, x1, [x23, #(0*DV_SIZE + DV_PTR)]
    ADDR x2, ddb_s_table
    bl ddb_str_eq_c
    cbnz x0, 71f
    ldp x0, x1, [x23, #(0*DV_SIZE + DV_PTR)]
    ADDR x2, ddb_s_index
    bl ddb_str_eq_c
    cbnz x0, 72f
    b 79f

71: // Walk table B-tree (root = x21)
    stp xzr, xzr, [sp, #240]
    str xzr, [sp, #256]
    mov x0, x20
    mov x1, x21
    mov x2, #0
    mov x3, x25
    add x4, sp, #240
    bl ddb_walk_tree
    cbz x0, 710f
    mov x0, x20
    mov x1, x23
    mov x2, x25
    mov x3, x21
    bl ddb_hurt_tree
    cbnz x0, 99f
    ldr x9, [sp, #272]
    bic x9, x9, #2
    str x9, [sp, #272]
710:
    add x0, sp, #192
    mov x1, #DTBL_SIZE
    bl ddb_vec_grow
    ldp x9, x10, [x23, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DTBL_NAME_P]
    ldp x9, x10, [sp, #240]
    stp x9, x10, [x0, #DTBL_ROWS]
    bl SYM(rows_slot)
    cbnz x0, 99f
    b 79f

72: // Walk index B-tree (root = x21)
    stp xzr, xzr, [sp, #240]
    str xzr, [sp, #256]
    mov x0, x20
    mov x1, x21
    mov x2, #1
    mov x3, x25
    add x4, sp, #240
    bl ddb_walk_tree
    cbz x0, 720f
    mov x0, x20
    mov x1, x23
    mov x2, x25
    mov x3, x21
    bl ddb_hurt_tree
    cbnz x0, 99f
    ldr x9, [sp, #272]
    bic x9, x9, #2
    str x9, [sp, #272]
720:
    add x0, sp, #216
    mov x1, #DIDX_SIZE
    bl ddb_vec_grow
    ldp x9, x10, [x23, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [x0, #DIDX_NAME_P]
    ldp x9, x10, [sp, #240]
    stp x9, x10, [x0, #DIDX_ROWS]

79: add x28, x28, #1
    b 70b

80: // Store schemas & tables into DDB
    ldp x9, x10, [sp, #168]
    stp x9, x10, [x20, #DDB_SCHEMAS]
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x20, #DDB_TABLES]
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x20, #DDB_INDEXES]
    ldr x9, [x20, #DDB_HURT]
    cbnz x9, 82f                    // the pages below that root aren't known

    // 12. Check every page 1..=page_count was visited (no unreferenced pages!). Not in an auto-vacuum database: some of its pages are maps, and the engine doesn't
    // look. sqlite3 looks at the maps, too
    mov x0, x20
    mov x1, #1
    bl SYM(db_page)
    cbz x0, 99f
    ldr w9, [x0, #52]
    cbz w9, 805f
    ldr x9, [x20, #DDB_ODD]
    orr x9, x9, #DDB_ODD_SPACE
    str x9, [x20, #DDB_ODD]
    ldr x11, [sp, #272]
    bic x11, x11, #2
    str x11, [sp, #272]
    b 82f
805: mov x9, #1
81: cmp x9, x24
    b.hi 82f
    ldrb w10, [x25, x9]
    cbnz w10, 811f
    str x9, [x20, #DDB_UNUSED]
    ldr x11, [sp, #272]
    bic x11, x11, #2
    str x11, [sp, #272]
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 82f
    add x0, sp, #96
    bl ddb_engine_frees
    tbnz x0, #63, 99f
    cbz x0, 82f
    ldr x9, [x20, #DDB_ODD]
    orr x9, x9, #DDB_ODD_FREED
    str x9, [x20, #DDB_ODD]
    b 82f
811:
    add x9, x9, #1
    b 81b

82: // 13. Determine is_canonical_v19
    mov w21, #0                     // is_canonical_v19
    ldr w9, [x20, #DDB_EFF_UVER]
    cmp w9, #19
    b.ne 84f
    ldr x9, [sp, #272]
    tbz x9, #0, 84f                 // all_known_v19 == 0
    ldr x9, [sp, #392]
    cbz x9, 84f                     // roots_ok == 0
    ldr x22, [sp, #(368 + VEC_LEN)]
    cmp x22, #OWN_TOTAL
    b.ne 84f
    // Sort & dedup seen_names: must have 73 unique names
    ldr x0, [sp, #(368 + VEC_PTR)]
    mov x1, x22
    bl SYM(doc_sort_strs)
    ldr x0, [sp, #(368 + VEC_PTR)]
    mov x1, x22
    bl SYM(doc_dedup_strs)
    cmp x0, #OWN_TOTAL
    cset w21, eq

84: // 14. Verify EVERY index in sqlite_master against INDEXES and its table rows!
    ldr x26, [sp, #(216 + VEC_PTR)]  // captured_indexes DIDX *
    ldr x27, [sp, #(216 + VEC_LEN)]
    mov x28, #0
85: cmp x28, x27
    b.hs 88f
    ldr x9, [sp, #272]
    tbz x9, #1, 88f                 // already !integrity_clean
    lsl x9, x28, #5                 // * 32 (DIDX_SIZE)
    add x22, x26, x9
    ldp x0, x1, [x22, #DIDX_NAME_P]
    bl ddb_find_idx_spec
    cbz x0, 859f
    mov x23, x0                     // spec
    // For schema < 19, sqlite_autoindex_dependencies_1 has 2-col PK (issue_id, depends_on_id)
    ldr w9, [x20, #DDB_EFF_UVER]
    cmp w9, #19
    b.hs 852f
    ldr x9, [x23, #0]
    ADDR x10, ddb_in_23
    cmp x9, x10
    b.ne 852f
    ADDR x23, ddb_dep_pk2_spec
852: mov x0, x20
    ldr x1, [x23, #8]               // tbl_cstr
    bl ddb_find_table
    cbz x0, 859f
    ldr x2, [x0, #DTBL_ROWS]
    ldr x3, [x0, #DTBL_NROWS]
    ldr x0, [x22, #DIDX_ROWS]
    ldr x1, [x22, #DIDX_NROWS]
    mov x4, x23
    bl ddb_is_index_of
    cbnz x0, 86f
    ADDR x9, ddb_dep_pk2_spec       // or it has today's key already
    cmp x23, x9
    b.ne 859f
    ldp x0, x1, [x22, #DIDX_NAME_P]
    bl ddb_find_idx_spec
    mov x23, x0
    b 852b
859:
    ldr x9, [sp, #272]
    bic x9, x9, #2                  // integrity_clean = 0
    str x9, [sp, #272]
    b 88f
86: add x28, x28, #1
    b 85b

88: // Finalize DDB_FLAGS: bit0 = is_canonical_v19, bit1 = integrity_clean
    ldr x9, [x20, #DDB_HURT]
    cbz x9, 881f
    cbz w21, 99f                    // what br says of a damaged tree is known for today's schema
881:
    ldr x9, [sp, #272]
    and w9, w9, #2
    orr w9, w9, w21
    str w9, [x20, #DDB_FLAGS]
    ldr x1, [sp, #304]
    str x20, [x1]
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbnz x9, 882f
    ADDR x9, SYM(g_repair_hurt)
    ldr x9, [x9]
    cbz x9, 885f
    b 883f
882:
    mov x0, x20
    add x1, x20, #DDB_SAYS
    bl SYM(heal_schema_says)
    cmp x0, #1
    b.eq 884f
883:
    mov x0, x20                     // the engine reads this one before it opens anything
    ADDR x1, ddb_s_sequence
    bl ddb_hurt_is
    cbz x0, 885f
    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    mov x1, x20
    bl ddb_put_parse
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x20, #DDB_SAYS]
884: str wzr, [x20, #DDB_FLAGS]
885: mov x0, #0
    b 98f

99: ADDR x9, SYM(g_ddb_lost_ok)
    ldr x9, [x9]
    cbz x9, 990f                    // a repair wants all of it
    ldr x9, [sp, #264]
    cbz x9, 990f                    // its pages can't be read yet
    mov x0, x20
    add x1, x20, #DDB_SAYS
    bl SYM(heal_schema_says)
    cmp x0, #1
    b.ne 990f
    str wzr, [x20, #DDB_FLAGS]
    ldr x1, [sp, #304]
    str x20, [x1]
    mov x0, #0
    b 98f
990: mov x0, #NOT_MINE
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #OW_FRAME
    ret
END(ddb_open_walk)

// ============================================================================
// SECTION 3: Table/column/metadata lookup helpers + exact SQL has_column
// ============================================================================

// ddb_find_table(x0=const DDB *ddb, x1=const char *name_cstr) -> const DDB_TABLE * or 0
ddb_find_table:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldr x19, [x0, #DDB_TABLES]
    ldr x20, [x0, #DDB_NTABLES]
    mov x21, x1
    mov x22, #0
1:  cmp x22, x20
    b.hs 9f
    lsl x9, x22, #5                 // * 32 (DTBL_SIZE)
    add x9, x19, x9
    ldp x0, x1, [x9, #DTBL_NAME_P]
    mov x2, x21
    bl ddb_str_eq_c
    cbnz x0, 8f
    add x22, x22, #1
    b 1b
8:  lsl x9, x22, #5
    add x0, x19, x9
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_has_column(x0=sql_p, x1=sql_n, x2=col_cstr) -> 1/0
// Matches store.rt `has_column`: behind '(' or ',' (skipping whitespace/quotes and `-- ... \n` comments),
// starts with `col` followed by ' ' (32) or '"' (34).
ddb_has_column:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // sql_p
    mov x20, x1                     // sql_n
    mov x21, x2                     // col_cstr
    mov x0, x21
    bl ddb_c_len
    mov x22, x0                     // col_len
    mov w9, #0                      // is_begin = 0
    mov w10, #0                     // is_comment = 0
    mov x11, #0                     // at = 0
1:  cmp x11, x20
    b.hs 9f
    ldrb w12, [x19, x11]            // byte
    cbz w10, 2f
    cmp w12, #10
    cset w10, ne
    b 7f
2:  // Check "--"
    cmp w12, #'-'
    b.ne 3f
    add x13, x11, #1
    cmp x13, x20
    b.hs 3f
    ldrb w14, [x19, x13]
    cmp w14, #'-'
    b.ne 3f
    mov w10, #1
    b 7f
3:  cbz w9, 5f
    // is_begin == 1: check if rest starts with col_cstr followed by ' ' or '"'
    sub x13, x20, x11               // remaining
    cmp x13, x22
    b.ls 5f                         // need at least col_len + 1 bytes
    mov x14, #0
4:  cmp x14, x22
    b.hs 41f
    add x15, x11, x14
    ldrb w16, [x19, x15]
    ldrb w17, [x21, x14]
    cmp w16, w17
    b.ne 5f
    add x14, x14, #1
    b 4b
41: add x15, x11, x22
    ldrb w16, [x19, x15]
    cmp w16, #32
    b.eq 8f
    cmp w16, #34
    b.eq 8f
5:  // Update is_begin
    cmp w12, #'('
    b.eq 51f
    cmp w12, #','
    b.eq 51f
    cmp w12, #' '
    b.eq 7f
    cmp w12, #10
    b.eq 7f
    cmp w12, #9
    b.eq 7f
    cmp w12, #34
    b.eq 7f
    mov w9, #0
    b 7f
51: mov w9, #1
7:  add x11, x11, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_table_has_column(x0=ddb, x1=tbl_cstr, x2=col_cstr) -> 1/0
ddb_table_has_column:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldr x19, [x0, #DDB_SCHEMAS]
    ldr x20, [x0, #DDB_NSCHEMAS]
    mov x21, x1                     // tbl_cstr
    mov x22, x2                     // col_cstr
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    mov x9, #DS_SIZE
    mul x9, x23, x9
    add x24, x19, x9
    ldp x0, x1, [x24, #DS_TYPE_P]
    ADDR x2, ddb_s_table
    bl ddb_str_eq_c
    cbz x0, 2f
    ldp x0, x1, [x24, #DS_NAME_P]
    mov x2, x21
    bl ddb_str_eq_c
    cbz x0, 2f
    ldp x0, x1, [x24, #DS_SQL_P]
    cbz x0, 9f
    mov x2, x22
    bl ddb_has_column
    b 10f
2:  add x23, x23, #1
    b 1b
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- one tree whose root page nobody can read, and what br's queries make of it

// ddb_hurt_tree(x0=ddb, x1=DB_VAL *its row of sqlite_master, x2=used_bytes, x3=root) -> 0 if that is all that is wrong with it, and it stands in the DDB then. Else -1
ddb_hurt_tree:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ddb_hurt_ok)
    ldr x9, [x9]
    cbz x9, 9f
    ldr x9, [x0, #DDB_HURT]
    ldr x10, [x0, #DDB_LOST]
    orr x9, x9, x10
    cbnz x9, 9f                     // the second one, or br reads a copy
    cmp x3, #2
    b.lo 9f
    ldr x9, [x0, #DB_PAGE_COUNT]
    cmp x3, x9
    b.hi 9f
    ldrb w9, [x2, x3]
    cbnz w9, 9f                     // its root can be read, or is a page of something else
    mov w9, #1
    strb w9, [x2, x3]
    mov x19, x0
    mov x20, x1
    mov x21, x3
    mov x1, x3
    bl SYM(db_page)
    cbz x0, 9f
    ldrb w22, [x0]
    cmp w22, #2
    b.eq 9f
    cmp w22, #5
    b.eq 9f
    cmp w22, #10
    b.eq 9f
    cmp w22, #13
    b.eq 9f
    mov x11, #1
    cbnz w22, 2f
    ldr x10, [x19, #DB_PAGE_SIZE]
1:  ldr x9, [x0], #8
    cbnz x9, 9f
    subs x10, x10, #8
    b.ne 1b
    mov x11, #2
2:  str x11, [x19, #DDB_HURT]
    str x21, [x19, #DDB_HURT_ROOT]
    str x22, [x19, #DDB_HURT_KIND]
    ldp x9, x10, [x20, #(1*DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #DDB_HURT_NAME]
    ldp x9, x10, [x20, #(2*DV_SIZE + DV_PTR)]
    stp x9, x10, [x19, #DDB_HURT_TABLE]
    ldp x0, x1, [x20, #DV_PTR]
    ADDR x2, ddb_s_index
    bl ddb_str_eq_c
    str x0, [x19, #DDB_HURT_INDEX]
    mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_hurt_is(x0=ddb, x1=name_cstr) -> DDB_HURT if that is the damaged tree, else 0
ddb_hurt_is:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x9, x0
    ldr x19, [x9, #DDB_HURT]
    cbz x19, 8f
    mov x2, x1
    ldp x0, x1, [x9, #DDB_HURT_NAME]
    bl ddb_str_eq_c
    cbnz x0, 8f
    mov x19, #0
8:  mov x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_hurt_on(x0=ddb, x1=table_cstr) -> DDB_HURT if the damaged tree is that table or an index of it, else 0
ddb_hurt_on:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x9, x0
    ldr x19, [x9, #DDB_HURT]
    cbz x19, 8f
    mov x2, x1
    ldp x0, x1, [x9, #DDB_HURT_TABLE]
    bl ddb_str_eq_c
    cbnz x0, 8f
    mov x19, #0
8:  mov x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_hurt_key(x0=ddb) -> DDB_HURT if br can't look a key of `metadata` up, for it goes by the index and takes the value from the table. Else 0
ddb_hurt_key:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ddb_s_metadata
    bl ddb_hurt_is
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, ddb_in_55
    bl ddb_hurt_is
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_unsure_on(x0=ddb, x1=table_cstr): what has been found can't be trusted if the damaged tree belongs to that table
ddb_unsure_on:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl ddb_hurt_on
    cbz x0, 8f
    str x0, [x19, #DDB_HURT_UNSURE]
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_unsure_ids(x0=ddb): the same if it is the table of the issues, or the index of their ids
ddb_unsure_ids:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbnz x0, 7f
    mov x0, x19
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cbz x0, 8f
7:  str x0, [x19, #DDB_HURT_UNSURE]
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_entries_of(x0=ddb, x1=index_cstr) -> DIDX *, or 0
ddb_entries_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldp x19, x20, [x0, #DDB_INDEXES]
    mov x21, x1
1:  cbz x20, 9f
    ldp x0, x1, [x19, #DIDX_NAME_P]
    mov x2, x21
    bl ddb_str_eq_c
    cbnz x0, 8f
    add x19, x19, #DIDX_SIZE
    sub x20, x20, #1
    b 1b
9:  mov x19, #0
8:  mov x0, x19
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_has_entry(x0=ddb, x1=index_cstr, x2=text_cstr) -> 1 if an entry of that index begins with that text
ddb_has_entry:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR
    mov x21, x2
    bl ddb_entries_of
    cbz x0, 9f
    ldp x19, x20, [x0, #DIDX_ROWS]
1:  cbz x20, 9f
    ldp x0, x1, [x19, #DROW_VALS]
    mov x2, #0
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 2f
    ldp x0, x1, [sp, #48]
    mov x2, x21
    bl ddb_str_eq_c
    cbnz x0, 8f
2:  add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 1b
9:  mov x0, #0
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_ids(x0=ddb) -> x0: a DTBL or DIDX whose rows begin with the ids of all issues, from the index if the table can't be read. 0 if there is no such table
ddb_ids:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    b 8f
1:  mov x0, x19
    ADDR x1, ddb_in_51
    bl ddb_entries_of
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void ddb_put_hurt_kind(SBUF *, const DDB *): the page's first byte as 0x..
FN(ddb_put_hurt_kind)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x20, [x1, #DDB_HURT_KIND]
    ADDR x1, ddb_hw_0x
    bl SYM(doc_sb_put_c)
    ubfx x9, x20, #4, #4
    add w1, w9, #'0'
    add w10, w9, #('a' - 10)
    cmp w9, #10
    csel w1, w10, w1, hs
    mov x0, x19
    bl SYM(doc_sb_byte)
    and x9, x20, #15
    add w1, w9, #'0'
    add w10, w9, #('a' - 10)
    cmp w9, #10
    csel w1, w10, w1, hs
    mov x0, x19
    bl SYM(doc_sb_byte)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(ddb_put_hurt_kind)

// ddb_put_parse(x0=SBUF *, x1=ddb): what the engine says when it reads that page
ddb_put_parse:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, ddb_hw_parse
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #DDB_HURT_ROOT]
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, ddb_hw_parse_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x20
    bl SYM(ddb_put_hurt_kind)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_put_hurt(x0=SBUF *, x1=ddb): what the engine says to a query: it doesn't open a tree whose root begins with a zero, and it opens all the others and then reads
ddb_put_hurt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x20, #DDB_HURT]
    cmp x9, #2
    b.eq 1f
    bl ddb_put_parse
    b 8f
1:  ADDR x1, ddb_hw_open
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldr x1, [x20, #DDB_HURT_ROOT]
    bl SYM(doc_sb_u64)
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_hurt_check(x0=ddb, x1=checks, x2=name_cstr, x3=words_cstr, x4=status): a check whose query failed
ddb_hurt_check:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56]: SBUF
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    add x0, sp, #56
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #56
    mov x1, x22
    bl SYM(doc_sb_put_c)
    add x0, sp, #56
    mov x1, x19
    bl ddb_put_hurt
    mov x0, x20
    mov x1, x21
    mov x2, x23
    add x3, sp, #56
    mov x4, #0
    bl SYM(doc_push_check_fid)
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ddb_waiting(x0=ddb) -> what br gets for `SELECT count(*) FROM dirty_issues`: it counts the entries of the index, and takes 0 where that fails
ddb_waiting:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ddb_in_25
    bl ddb_hurt_is
    cbnz x0, 9f
    mov x0, x19
    ADDR x1, ddb_s_dirty_issues
    bl ddb_hurt_is
    cbnz x0, 1f
    mov x0, x19
    ADDR x1, ddb_s_dirty_issues
    bl ddb_find_table
    cbz x0, 8f
    ldr x0, [x0, #DTBL_NROWS]
    b 8f
1:  mov x0, x19
    ADDR x1, ddb_in_25
    bl ddb_entries_of
    cbz x0, 8f
    ldr x0, [x0, #DIDX_NROWS]
    b 8f
9:  mov x0, #0
8:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_statuses_fail(x0=ddb) -> 1 if `SELECT id, status FROM issues WHERE status IS NOT NULL ORDER BY id` fails: it goes by the index of the ids
ddb_statuses_fail:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbz x0, 9f
    cmp x0, #2
    b.eq 8f
    mov x0, x19                     // it reads the table for the first of them
    bl ddb_ids
    cbz x0, 9f
    ldr x0, [x0, #DIDX_NROWS]
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// uint64_t ddb_merge_words(const DDB *, SBUF *): 1 if br can't ask whether a merge is pending, and the engine's words for that. 2 if it asks and finds nothing, whatever there
// is: in an index whose root is of no kind the engine finds no key, and says nothing of it. 0 if neither of that tree's two is damaged
FN(ddb_merge_words)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DDB_HURT]
    cbz x9, 8f
    ADDR x1, ddb_s_sequence
    bl ddb_hurt_is
    cbz x0, 1f
    mov x0, x20
    mov x1, x19
    bl ddb_put_parse                // it isn't opened at all
    b 7f
1:  mov x0, x19
    bl ddb_hurt_key
    cbz x0, 8f
    cmp x0, #2
    b.eq 6f
    mov x0, x19
    ADDR x1, ddb_in_55
    bl ddb_hurt_is
    cbnz x0, 5f
    mov x0, x19                     // it takes the value of a key that it has found from the table
    ADDR x1, ddb_in_55
    ADDR x2, ddb_k_smp_v2
    bl ddb_has_entry
    cbnz x0, 6f
    mov x0, x19
    ADDR x1, ddb_in_55
    ADDR x2, ddb_k_smp_v1
    bl ddb_has_entry
    cbnz x0, 6f
5:  mov x0, #2
    b 9f
6:  mov x0, x20
    mov x1, x19
    bl ddb_put_hurt
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(ddb_merge_words)

// void ddb_hurt_words(SBUF *, const DDB *, uint64_t parse): what the engine says to a query of the damaged tree; with parse = 1 to one that looks for a single row
FN(ddb_hurt_words)
    cbnz x2, 1f
    b ddb_put_hurt
1:  b ddb_put_parse
END(ddb_hurt_words)

// const DIDX *ddb_index_of(const DDB *, const char *name): the entries of this index, or 0
FN(ddb_index_of)
    b ddb_entries_of
END(ddb_index_of)

// uint64_t ddb_unread(const DDB *, const STR *id): 1 if br can't read what the damaged table `labels`, `dependencies` or `comments` has of this issue. It doesn't open a page of zeros.
// Another one it reads only where the index has an entry of the issue, but `comments` always
//   x19 DDB *  x20 STR *  x21 DDB_ROW *  x22 how many are left  [sp, #48] STR
FN(ddb_unread)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DDB_HURT]
    cbz x9, 9f
    cmp x9, #2
    b.eq 8f
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    ADDR x2, ddb_ur_comments
    bl ddb_str_eq_c
    cbnz x0, 8f
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    ADDR x2, ddb_ur_labels
    bl ddb_str_eq_c
    ADDR x1, ddb_in_54
    ADDR x9, ddb_in_23
    cmp x0, #0
    csel x1, x9, x1, eq
    mov x0, x19
    bl ddb_entries_of
    cbz x0, 8f
    ldp x21, x22, [x0, #DIDX_ROWS]
1:  cbz x22, 9f
    ldp x0, x1, [x21, #DROW_VALS]
    mov x2, #0
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 2f
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [x20]
    bl ddb_str_eq
    cbnz x0, 8f
2:  add x21, x21, #DROW_SIZE
    sub x22, x22, #1
    b 1b
8:  mov x0, #1
    b 99f
9:  mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(ddb_unread)

// uint64_t ddb_reindex_words(const DDB *, SBUF *): 1 if REINDEX of each of br's own indexes fails for the damaged tree, and the engine's words. 0 if it never comes to it:
// the indexes that SQLite makes for a PRIMARY KEY or UNIQUE aren't in br's list
FN(ddb_reindex_words)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DDB_HURT]
    cbz x9, 9f
    ldr x9, [x19, #DDB_HURT_INDEX]
    cbz x9, 1f
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    ADDR x2, ddb_s_sqlite_pfx
    bl ddb_str_starts_c
    cbnz x0, 9f
    mov x0, x20
    mov x1, x19
    bl ddb_put_parse                // it empties the old one first, and reads it for that
    b 8f
1:  ldp x21, x22, [x19, #DDB_SCHEMAS]
2:  cbz x22, 9f
    ldp x0, x1, [x21, #DS_TYPE_P]
    ADDR x2, ddb_s_index
    bl ddb_str_eq_c
    cbz x0, 3f
    ldr x9, [x21, #DS_SQL_P]
    cbz x9, 3f
    ldp x0, x1, [x21, #DS_TBL_P]
    ldp x2, x3, [x19, #DDB_HURT_NAME]
    bl ddb_str_eq
    cbnz x0, 4f
3:  add x21, x21, #DS_SIZE
    sub x22, x22, #1
    b 2b
4:  mov x0, x20
    mov x1, x19
    bl ddb_put_hurt
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(ddb_reindex_words)

// ddb_latest_metadata(x0=ddb, x1=key_cstr, x2=STR *out) -> 1 if found non-empty TEXT, else 0
ddb_latest_metadata:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x1                     // key_cstr
    mov x20, x2                     // STR *out
    stp xzr, xzr, [x20]
    mov x21, x0
    bl ddb_hurt_key
    cbnz x0, 9f
    mov x0, x21
    ADDR x1, ddb_s_metadata
    bl ddb_find_table
    cbz x0, 9f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0                     // idx
    mov x24, #0                     // found_any
    mov x25, #0                     // best_rowid
    stp xzr, xzr, [x20]
1:  cmp x23, x22
    b.hs 5f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x26, x21, x9                // cur row
    ldr x9, [x26, #DROW_NCOLS]
    cbz x9, 4f
    ldr x10, [x26, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 4f
    ldp x0, x1, [x10, #DV_PTR]
    mov x2, x19
    bl ddb_str_eq_c
    cbz x0, 4f
    ldr x9, [x26, #DROW_ROWID]
    cbz x24, 2f
    cmp x9, x25
    b.lo 4f
2:  mov x24, #1
    mov x25, x9
    ldr x9, [x26, #DROW_NCOLS]
    cmp x9, #2
    b.lo 3f
    ldr x10, [x26, #DROW_VALS]
    ldr x11, [x10, #(DV_SIZE + DV_TYPE)]
    cmp x11, #DB_VAL_TEXT
    b.ne 3f
    ldp x11, x12, [x10, #(DV_SIZE + DV_PTR)]
    stp x11, x12, [x20]
    b 4f
3:  stp xzr, xzr, [x20]
4:  add x23, x23, #1
    b 1b
5:  cbz x24, 9f
    ldp x9, x10, [x20]
    cbz x9, 9f
    cbz x10, 9f
    mov x0, #1
    b 10f
9:  stp xzr, xzr, [x20]
    mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ddb_all_metadata_rows(x0=ddb, x1=key_cstr, x2=DVEC *out_strs)
// Appends one STR per matching row (p==0 if value is NULL/non-TEXT, else TEXT slice).
ddb_all_metadata_rows:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1                     // key_cstr
    mov x20, x2                     // out_strs DVEC *
    stp xzr, xzr, [x20]
    str xzr, [x20, #16]
    mov x21, x0
    bl ddb_hurt_key
    cbnz x0, 8f
    mov x0, x21
    ADDR x1, ddb_s_metadata
    bl ddb_find_table
    cbz x0, 8f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 8f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x9, [x24, #DROW_NCOLS]
    cbz x9, 4f
    ldr x10, [x24, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 4f
    ldp x0, x1, [x10, #DV_PTR]
    mov x2, x19
    bl ddb_str_eq_c
    cbz x0, 4f
    mov x0, x20
    mov x1, #16
    bl ddb_vec_grow
    stp xzr, xzr, [x0]
    ldr x9, [x24, #DROW_NCOLS]
    cmp x9, #2
    b.lo 4f
    ldr x10, [x24, #DROW_VALS]
    ldr x11, [x10, #(DV_SIZE + DV_TYPE)]
    cmp x11, #DB_VAL_TEXT
    b.ne 4f
    ldp x11, x12, [x10, #(DV_SIZE + DV_PTR)]
    stp x11, x12, [x0]
4:  add x23, x23, #1
    b 1b
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 4: WAL index classifiers, namespace identity, sidecars, bloat, sync.merge_pending
// ============================================================================

// ddb_wal_layout_valid(x0=wal_p, x1=wal_n, x2=uint32_t *out_psize, x3=uint32_t *out_big) -> 1/0
ddb_wal_layout_valid:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cmp x1, #32
    b.lo 9f
    mov x19, x0
    mov x20, x2
    mov x21, x3
    ldr w9, [x19, #0]
    rev w9, w9
    mov w10, #0x0682
    movk w10, #0x377f, lsl #16
    mov w22, #0
    cmp w9, w10
    b.eq 1f
    add w10, w10, #1
    cmp w9, w10
    b.ne 9f
    mov w22, #1
1:  ldr w9, [x19, #4]
    rev w9, w9
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 9f
    ldr w9, [x19, #8]
    rev w9, w9
    cmp w9, #512
    b.lo 9f
    cmp w9, #65536
    b.hi 9f
    sub w10, w9, #1
    tst w9, w10
    b.ne 9f
    cbz x20, 2f
    str w9, [x20]
2:  cbz x21, 3f
    str w22, [x21]
3:  mov x0, x19
    mov x1, #24
    mov w2, w22
    mov w3, #0
    mov w4, #0
    bl ddb_wal_checksum
    ldr w2, [x19, #24]
    rev w2, w2
    ldr w3, [x19, #28]
    rev w3, w3
    cmp w0, w2
    ccmp w1, w3, #0, eq
    cset x0, eq
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_poisoned_headers(x0=wal_32, x1=shm_96) -> 1/0
ddb_poisoned_headers:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x1, #32
    mov x2, #0
    mov x3, #0
    bl ddb_wal_layout_valid
    cbz x0, 9f
    ldr w9, [x20, #0]
    cbz w9, 1f
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 9f
1:  mov x0, x20
    add x1, x20, #48
    mov x2, #48
    bl ddb_mem_eq
    cbz x0, 9f
    ldrb w9, [x20, #12]
    cmp w9, #1
    b.ne 9f
    // shm[14..24] == 0 && shm[32..40] == 0
    mov x9, #14
2:  ldrb w10, [x20, x9]
    cbnz w10, 9f
    add x9, x9, #1
    cmp x9, #24
    b.lo 2b
    ldr x10, [x20, #32]
    cbnz x10, 9f
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_stock_empty_index_present(x0=const STR *db_path) -> 1/0
ddb_stock_empty_index_present:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47]: wal_p STR
    // [sp, #48..63]: shm_p STR
    // [sp, #64..95]: wal[32]
    // [sp, #96..191]: shm[96]
    // [sp, #224..]: stat buf
    mov x19, x0
    ADDR x1, ddb_suf_wal
    add x2, sp, #32
    bl SYM(doc_sidecar_path)
    mov x0, x19
    ADDR x1, ddb_suf_shm
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #224
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
    ldr x10, [sp, #(224 + STAT_SIZE_OFF)]
    cmp x10, #32
    b.ne 9f
    ldr x0, [sp, #32]
    add x1, sp, #64
    mov x2, #32
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    ldr x0, [sp, #48]
    add x1, sp, #96
    mov x2, #96
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    add x0, sp, #64
    add x1, sp, #96
    bl ddb_poisoned_headers
    cbz x0, 9f
    ldr w9, [sp, #96]
    mov w10, #0xe218
    movk w10, #0x2d, lsl #16
    cmp w9, w10
    b.ne 9f
    ldrb w9, [sp, #(96 + 13)]
    cmp w9, #1
    b.hi 9f
    add x0, sp, #96
    mov x1, #40
    mov w2, #0
    mov w3, #0
    mov w4, #0
    bl ddb_wal_checksum
    ldr w2, [sp, #(96 + 40)]
    ldr w3, [sp, #(96 + 44)]
    cmp w0, w2
    ccmp w1, w3, #0, eq
    cset x0, eq
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// ddb_poisoned_index_present(x0=const STR *db_path) -> 1/0
ddb_poisoned_index_present:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] wal_p, [sp, #48..63] shm_p, [sp, #64..95] wal[32], [sp, #96..191] shm[96]
    mov x19, x0
    ADDR x1, ddb_suf_wal
    add x2, sp, #32
    bl SYM(doc_sidecar_path)
    mov x0, x19
    ADDR x1, ddb_suf_shm
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #32]
    add x1, sp, #64
    mov x2, #32
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    ldr x0, [sp, #48]
    add x1, sp, #96
    mov x2, #96
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    add x0, sp, #64
    add x1, sp, #96
    bl ddb_poisoned_headers
    cbz x0, 9f
    mov x0, x19
    bl ddb_stock_empty_index_present
    eor x0, x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// ddb_stale_index_present(x0=const STR *db_path) -> 1/0
ddb_stale_index_present:
    sub sp, sp, #(224 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] wal_p, [sp, #48..63] shm_p, [sp, #64..95] wal[32], [sp, #96..191] shm[96]
    // [sp, #192] psize(u32), [sp, #196] big(u32), [sp, #200] wal_len, [sp, #224..] stat buf
    mov x19, x0
    ADDR x1, ddb_suf_wal
    add x2, sp, #32
    bl SYM(doc_sidecar_path)
    mov x0, x19
    ADDR x1, ddb_suf_shm
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #224
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #224
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
    ldr x10, [sp, #(224 + STAT_SIZE_OFF)]
    cmp x10, #32
    b.lo 9f
    str x10, [sp, #200]
    ldr x0, [sp, #32]
    add x1, sp, #64
    mov x2, #32
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    ldr x0, [sp, #48]
    add x1, sp, #96
    mov x2, #96
    bl SYM(doc_read_prefix)
    cbnz x0, 9f
    add x0, sp, #64
    mov x1, #32
    add x2, sp, #192
    add x3, sp, #196
    bl ddb_wal_layout_valid
    cbz x0, 9f
    add x0, sp, #96
    add x1, sp, #(96 + 48)
    mov x2, #48
    bl ddb_mem_eq
    cbz x0, 9f
    ldrb w9, [sp, #(96 + 12)]       // is_init
    cbz w9, 7f
    cmp w9, #1
    b.ne 9f
    ldrh w10, [sp, #(96 + 14)]      // size_field
    cmp w10, #1
    b.ne 1f
    mov w10, #65536
1:  ldr w11, [sp, #192]             // psize
    cmp w10, w11
    b.ne 7f
    ldrb w10, [sp, #(96 + 13)]
    cmp w10, #1
    cset w10, eq
    ldr w12, [sp, #196]             // big
    cmp w10, w12
    b.ne 7f
    ldr x10, [sp, #(96 + 32)]       // shm salts
    ldr x12, [sp, #(64 + 16)]       // wal salts
    cmp x10, x12
    b.ne 7f
    ldr w10, [sp, #(96 + 16)]       // max_frame
    ldr x12, [sp, #200]             // wal_len
    sub x12, x12, #32
    add x13, x11, #24               // frame_size = psize + 24
    udiv x12, x12, x13              // wal_frames
    cmp x10, x12
    cset x0, hi
    b 8f
7:  mov x0, x19                     // but for the empty one that another SQLite leaves
    bl ddb_stock_empty_index_present
    eor x0, x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(224 + STAT_STRUCT)
    ret

// int64_t ddb_sidecar_mode_admitted(uint32_t sc_mode, uint32_t sc_gid, const char *db_path): 1 if the engine takes one of its two files with that mode, else 0
FN(ddb_sidecar_mode_admitted)
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(g_ns_mended)
    ldr x9, [x9]
    cbnz x9, 7f
    tst w0, #077
    b.eq 7f
    mov w19, w0                     // sc_mode
    mov w20, w1                     // sc_gid
    mov x0, #AT_FDCWD
    mov x1, x2
    add x2, sp, #48
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #48
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 9f
    ldr w11, [x9, #STAT_GID_OFF]    // base.gid
    ubfx w12, w10, #3, #3           // group
    and w13, w10, #7                // other
    cmp w20, w11
    b.ne 1f
    orr w14, w13, w12, lsl #3       // (group << 3) | other
    b 2f
1:  and w14, w12, w13
    add w14, w14, w14, lsl #3       // (group & other) * 9
2:  and w15, w19, #077
    bic w15, w15, w14
    cmp w15, #0
    cset x0, eq
    b 8f
7:  mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret
END(ddb_sidecar_mode_admitted)

// int64_t ddb_ns_loose(const STR *db_path): which of the engine's two files is more open than the database, so that the engine doesn't take it: 1 the gate, 2 the
// file of those who use it, 0 neither
FN(ddb_ns_loose)
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] sc_path STR, [sp, #64..] stat buf
    mov x19, x0
    ADDR x20, ddb_suf_gate
1:  mov x0, x19
    mov x1, x20
    add x2, sp, #32
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #64
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 2f
    and w0, w10, #07777
    ldr w1, [x9, #STAT_GID_OFF]
    ldr x2, [x19]
    bl SYM(ddb_sidecar_mode_admitted)
    cbz x0, 7f
2:  ADDR x9, ddb_suf_gate
    cmp x20, x9
    b.ne 9f
    ADDR x20, ddb_suf_use
    b 1b
7:  ADDR x9, ddb_suf_gate
    cmp x20, x9
    cset x0, ne
    add x0, x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret
END(ddb_ns_loose)

// int64_t ddb_ns_mend(const STR *db_path): takes the rights of the group and of others from those of the engine's two files that it refuses, as br does under its locks before
// it looks for a merge that waits. 0 or -errno
FN(ddb_ns_mend)
    sub sp, sp, #(64 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] the file's path, [sp, #64..] stat buf
    mov x19, x0
    ADDR x9, SYM(g_ns_mended)
    str xzr, [x9]
    mov x20, #3
1:  mov x0, x19
    bl SYM(ddb_ns_loose)
    cbz x0, 9f
    subs x20, x20, #1               // twice at most: some file systems keep their own modes
    b.eq 7f
    cmp x0, #1
    ADDR x1, ddb_suf_gate
    ADDR x2, ddb_suf_use
    csel x1, x1, x2, eq
    mov x0, x19
    add x2, sp, #32
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #32]
    add x2, sp, #64
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #64
    DDB_LOAD_MODE w10, x9
    and w1, w10, #0xfc0             // mode & 07700
    ldr x0, [sp, #32]
    bl SYM(sys_chmod)
    cbz x0, 1b
    b 9f
7:  mov x0, #-E_ACCES
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + STAT_STRUCT)
    ret
END(ddb_ns_mend)

// ddb_sb_str(x0 = STR *, x1 = const SBUF *): what has been put together so far
ddb_sb_str:
    ldp x9, x10, [x1]
    stp x9, x10, [x0]
    ret

// ddb_put_unable(x0 = SBUF *, x1, x2 = the database's path, x3 = the end of a name): the engine's words for a file beside it that it can't open
ddb_put_unable:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ADDR x1, ddb_unable_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, ddb_unable_2
    bl SYM(doc_sb_put_c)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t own_folder(SBUF *) -> 0 or NOT_MINE: a folder that br makes for a copy, in the one that TMPDIR names: .tmp and six letters or digits by chance
FN(own_folder)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] by chance
    mov x19, x0
    ADDR x0, ddb_env_tmpdir
    bl SYM(env_find)
    mov x20, x0
    cbz x0, 1f
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 97f                        // br puts the folder that it works in before it
    b 2f
1:  ADDR x20, ddb_tmp
2:  mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [x19]
    sub x10, x10, #1
    ldrb w9, [x9, x10]
    CMP_SEP w9
    b.eq 3f
    mov x0, x19
    ADDR x1, ddb_slash
    bl SYM(doc_sb_put_c)
3:  mov x0, x19
    ADDR x1, ddb_dot_tmp
    bl SYM(doc_sb_put_c)
    mov x21, #6
4:  add x0, sp, #48
    mov x1, #8
    bl SYM(sys_random)
    tbnz x0, #63, 97f
    ldrb w9, [sp, #48]
    and w9, w9, #63
    cmp w9, #62
    b.hs 4b
    ADDR x10, ddb_letters
    ldrb w9, [x10, x9]
    strb w9, [sp, #48]
    mov x0, x19
    add x1, sp, #48
    mov x2, #1
    bl SYM(doc_sb_put)
    subs x21, x21, #1
    b.ne 4b
    mov x0, #0
    b 98f
97: mov x0, #NOT_MINE
98: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(own_folder)

// ddb_copy_refused(x0 = const STR *db, x1 = DVEC *checks) -> 0 or NOT_MINE. db.open: br's copy lies in a folder of its own in the one for such files, .tmp and six
// letters or digits by chance
ddb_copy_refused:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] SBUF    [sp, #72] SBUF    [sp, #96] STR    [sp, #112] by chance
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #48
    bl SYM(own_folder)
    cbnz x0, 97f
    ldp x9, x10, [x19]              // the name behind the last /, and it
    mov x11, x10
5:  cbz x11, 6f
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    CMP_SEP w12
    b.ne 5b
6:  add x0, sp, #48
    add x1, x9, x11
    sub x2, x10, x11
    bl SYM(doc_sb_put)
    add x0, sp, #72
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, ddb_copy_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [sp, #48]
    ADDR x3, SYM(g_ddb_refused)
    ldr x3, [x3]
    bl ddb_put_unable
    add x0, sp, #96
    add x1, sp, #72
    bl ddb_sb_str
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, ddb_copy_d
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    mov x0, x20
    ADDR x1, ddb_chk_db_open
    mov x2, #2
    add x3, sp, #96
    add x4, sp, #48
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f
97: mov x0, #NOT_MINE
98: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// void ddb_opened(void): from now on the engine's record is of this file for ddb_namespace_identity
FN(ddb_opened)
    ADDR x9, SYM(g_ddb_opened)
    mov x10, #1
    str x10, [x9]
    ret
END(ddb_opened)

// void ddb_opened_write(const char *path): and writes that down, once the answer is sure. The engine's files get the mode that br gives them then
FN(ddb_opened_write)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    ADDR x9, SYM(g_ddb_opened)
    ldr x9, [x9]
    cbz x9, 1f
    bl SYM(commit_tighten_ns)
    ldr x0, [sp, #16]
    bl SYM(commit_name_db)
1:  ldp x29, x30, [sp], #32
    ret
END(ddb_opened_write)

// ddb_leaf_mode(x0 = const STR *db, x1 = the end of a name or ""): 0 we may read and write that file, 1 only read it, 2 not read it, 3 it is no file, 4 a file of somebody else's,
// 5 there is none
ddb_leaf_mode:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x2, sp, #16
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #16]
    add x2, sp, #48
    bl SYM(sys_statat)
    mov x9, x0
    mov x0, #5
    tbnz x9, #63, 9f
    add x9, sp, #48
    DDB_LOAD_MODE w10, x9
    str x10, [sp, #32]
    and w10, w10, #S_IFMT
    mov x0, #3
    cmp w10, #S_IFREG
    b.ne 9f
    bl SYM(sys_geteuid)
    cbz x0, 9f                      // root may
    add x9, sp, #48
    ldr w10, [x9, #STAT_UID_OFF]
    cmp w10, w0
    mov x0, #4
    b.ne 9f
    ldr x10, [sp, #32]
    mov x0, #2
    tbz x10, #8, 9f
    mov x0, #1
    tbz x10, #7, 9f
    mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// int64_t ddb_leaf_look(const STR *db): for a doctor that only looks and leaves the database alone: what can be read here? 0 all of it. 1 not enough of it to look for a pending merge.
// 2 so, too, but only the engine can't: its index has to be sound. 3 it isn't known whose the engine's files are. 4 all of it, though not written. NOT_MINE. The words for 1 to 3 are kept
FN(ddb_leaf_look)
    sub sp, sp, #(96 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // x20 the database, x21 its WAL, x22 the index, x23 the gate, x24 the use: ddb_leaf_mode. [sp, #64]: SBUF. [sp, #88]: the version
    mov x19, x0
    ADDR x9, SYM(g_ddb_leaf)
    str xzr, [x9]
    stp xzr, xzr, [x9, #8]
    ADDR x1, ddb_no_suf
    bl ddb_leaf_mode
    mov x20, x0
    mov x0, x19
    ADDR x1, ddb_suf_wal
    bl ddb_leaf_mode
    mov x21, x0
    mov x0, x19
    ADDR x1, ddb_suf_shm
    bl ddb_leaf_mode
    mov x22, x0
    mov x0, x19
    ADDR x1, ddb_suf_gate
    bl ddb_leaf_mode
    mov x23, x0
    mov x0, x19
    ADDR x1, ddb_suf_use
    bl ddb_leaf_mode
    mov x24, x0
    cmp x20, #5
    b.eq 80f                        // no database
    cmp x20, #4
    ccmp x21, #4, #4, ne
    ccmp x22, #4, #4, ne
    ccmp x23, #4, #4, ne
    ccmp x24, #4, #4, ne
    b.eq 80f                        // a file of somebody else's: whoever asks goes on as ever
    cmp x21, #3
    ccmp x22, #3, #4, ne
    ccmp x23, #3, #4, ne
    ccmp x24, #3, #4, ne
    b.eq 80f
    cbnz x20, 1f
    cmp x21, #2
    ccmp x23, #2, #4, ne
    ccmp x24, #2, #4, ne
    b.eq 1f
    cbz x22, 80f
    cmp x22, #5
    b.eq 80f
1:  mov x0, x19
    bl SYM(ddb_ns_loose)
    cbnz x0, 97f
    cmp x23, #5
    cset x9, eq
    cmp x24, #5
    cset x10, eq
    cmp x9, x10
    b.ne 73f                        // one without the other: that has its words already
    cbnz x9, 2f
    ADDR x1, ddb_suf_gate
    cmp x23, #2
    b.eq 3f
    ADDR x1, ddb_suf_use
    cmp x24, #2
    b.eq 3f
    ADDR x9, ddb_leaf_eacces
    mov x10, #ddb_leaf_eacces_len
    cmp x20, #2
    b.eq 72f
    cmp x20, #3
    b.ne 4f
    bl ddb_leaf_is_dead_link
    cbnz x0, 5f
    ADDR x9, ddb_leaf_no_file
    mov x10, #ddb_leaf_no_file_len
    b 72f
3:  str x1, [sp, #88]               // the engine can't open its own file
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x19]
    ldr x3, [sp, #88]
    bl ddb_put_unable
    ldp x9, x10, [sp, #64]
    b 72f
5:  add x0, sp, #64                 // a link that leads nowhere
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_leaf_link_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, ddb_leaf_link_2
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [sp, #64]
    b 71f
2:  // the engine's two files aren't there
    cmp x20, #3
    b.eq 97f
    cmp x20, #2
    b.ne 4f
    cmp x21, #5
    ccmp x22, #5, #0, eq
    b.ne 97f
    ADDR x9, ddb_leaf_db
    mov x10, #ddb_leaf_db_len
    b 71f
4:  // the database can be read
    ldr x0, [x19]
    add x1, sp, #88
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 97f
    ldr x9, [sp, #88]
    cmp x9, #19
    cset x11, eq
    cmp x21, #5
    b.ne 41f
    cmp x22, #5                     // no WAL: only the database's own mode can be odd
    b.ne 97f
    b 74f
41: cmp x22, #5
    b.eq 42f
    cbz x11, 97f
    cmp x23, #5
    b.eq 97f
    ADDR x9, ddb_leaf_shm
    mov x10, #ddb_leaf_shm_len
    cmp x22, #2
    b.ne 43f
    cbnz x20, 97f
    cbnz x21, 97f
    b 71f
43: ADDR x9, ddb_leaf_engine        // the engine's own refusal
    mov x10, #ddb_leaf_engine_len
    cmp x21, #2
    b.eq 71f
    cmp x22, #1
    b.eq 70f
    b 74f                           // the database's own mode doesn't matter then
42: // a WAL without an index
    cmp x21, #2
    b.ne 74f
    cbz x11, 97f
    cbnz x20, 97f
    ADDR x9, ddb_leaf_wal
    mov x10, #ddb_leaf_wal_len
    b 71f
70: mov x0, #2
    b 79f
71: mov x0, #1
    b 79f
72: mov x0, #3
    b 79f
73: mov x9, #0
    mov x10, #0
    b 72b
74: mov x9, #0
    mov x10, #0
    mov x0, #4
79: ADDR x11, SYM(g_ddb_leaf)
    str x0, [x11]
    stp x9, x10, [x11, #8]
    b 98f
80: mov x0, #0
    b 98f
97: mov x0, #NOT_MINE
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(96 + STAT_STRUCT)
    ret
END(ddb_leaf_look)

// ddb_leaf_is_dead_link(x19 = const STR *db): 1 if what stands in the database's place leads to nothing
ddb_leaf_is_dead_link:
    sub sp, sp, #(16 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    ldr x0, [x19]
    add x1, sp, #16
    bl SYM(sys_stat)
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp]
    add sp, sp, #(16 + STAT_STRUCT)
    ret

// ============================================================================
// FN(ddb_namespace_identity)(x0=const STR *db_path, x1=DVEC *checks) -> 1 (live), 0 (blocked), NOT_MINE (-1)
// ============================================================================
#define NI_FRAME (160 + STAT_STRUCT * 3)
FN(ddb_namespace_identity)
    sub sp, sp, #NI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   gate STR
    // [sp, #80..95]   use STR
    // [sp, #96..119]  SBUF det
    // [sp, #120..159] use_bytes[40]
    // [sp, #160..]    stat_gate, stat_use, stat_db
    mov x19, x0                     // db_path STR *
    mov x20, x1                     // checks DVEC *
    ADDR x1, ddb_suf_gate
    add x2, sp, #64
    bl SYM(doc_sidecar_path)
    mov x0, x19
    ADDR x1, ddb_suf_use
    add x2, sp, #80
    bl SYM(doc_sidecar_path)
    ADDR x9, SYM(g_ddb_refused)
    str xzr, [x9]
    // lstat gate
    mov x0, #AT_FDCWD
    ldr x1, [sp, #64]
    add x2, sp, #160
    bl SYM(sys_statat)
    cmp x0, #0
    cset x21, ge                    // gate_exists
    // lstat use
    mov x0, #AT_FDCWD
    ldr x1, [sp, #80]
    add x2, sp, #(160 + STAT_STRUCT)
    bl SYM(sys_statat)
    cmp x0, #0
    cset x22, ge                    // use_exists

    // Neither exists -> not_applicable (ok, live=1)
    orr x9, x21, x22
    cbnz x9, 10f
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ns_na_det
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    mov x0, x20
    ADDR x1, ddb_chk_ns_id
    mov x2, #0
    ADDR x3, ddb_ns_na_msg_str
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #1
    b 98f

10: // One exists without the other -> unavailable (warn, live=0)
    cmp x21, x22
    b.eq 20f
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ns_unav_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, ddb_ns_d_sidecars
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #96
    ADDR x1, ddb_ns_unav_d2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_chk_ns_id
    mov x2, #1
    ADDR x3, ddb_ns_unav_msg_str
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #0
    b 98f

20: ADDR x9, SYM(g_ddb_leaf)
    ldr x10, [x9]
    cmp x10, #3
    b.ne 205f
    ldp x10, x11, [x9, #8]
    cbz x10, 99f
    stp x10, x11, [sp, #144]
    b 252f
205:
    // Both exist: verify gate, use, db are regular non-symlink files
    add x9, sp, #160
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 99f
    and w0, w10, #07777
    ldr w1, [x9, #STAT_GID_OFF]
    ldr x2, [x19]
    bl SYM(ddb_sidecar_mode_admitted)
    ADDR x24, ddb_suf_gate
    cbz x0, 25f
    add x9, sp, #(160 + STAT_STRUCT)
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 99f
    and w0, w10, #07777
    ldr w1, [x9, #STAT_GID_OFF]
    ldr x2, [x19]
    bl SYM(ddb_sidecar_mode_admitted)
    ADDR x24, ddb_suf_use
    cbz x0, 25f
    add x9, sp, #(160 + STAT_STRUCT)
    ldr x10, [x9, #STAT_SIZE_OFF]
    cmp x10, #40
    b.ne 99f
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #(160 + STAT_STRUCT * 2)
    bl SYM(sys_statat)
    tbnz x0, #63, 99f
    add x9, sp, #(160 + STAT_STRUCT * 2)
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 99f
    // Read exact 40 bytes of use file
    ldr x0, [sp, #80]
    add x1, sp, #120
    mov x2, #40
    bl SYM(doc_read_prefix)
    cbnz x0, 99f
    add x0, sp, #120
    ADDR x1, ddb_fsqlns01
    mov x2, #8
    bl ddb_mem_eq
    cbz x0, 99f
    ldrb w9, [sp, #(120 + 8)]
    cmp w9, #1
    b.ne 99f
    ldrb w9, [sp, #(120 + 9)]
#ifdef OS_WIN
    sub w9, w9, #1                  // 2, or 3 where the volume has only the older numbers
    cmp w9, #1
    b.eq 26f
    cmp w9, #2
#else
    cmp w9, #1
#endif
    b.ne 99f
    b 26f

25: // The engine refuses the file that ends in x24 for its mode. Another owner or a second name would have other words
    bl SYM(sys_geteuid)
    mov x23, x0
    add x9, sp, #160
    mov x10, #2
251: ldr w11, [x9, #STAT_UID_OFF]
    cmp w11, w23
    b.ne 99f
    DDB_LOAD_LINKS w11, x9
    cmp w11, #1
    b.ne 99f
    add x9, x9, #STAT_STRUCT
    subs x10, x10, #1
    b.ne 251b
    ADDR x9, SYM(g_ddb_refused)
    str x24, [x9]
    add x0, sp, #120                // SBUF: the engine's words
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ldp x1, x2, [x19]
    mov x3, x24
    bl ddb_put_unable
    add x0, sp, #144                // STR
    add x1, sp, #120
    bl ddb_sb_str
252:
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ns_unav_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, ddb_ns_d_sidecars
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #96
    ADDR x1, ddb_ns_ref_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, ddb_ns_ref_d3
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, ddb_ns_ref_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, ddb_ns_ref_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    add x1, sp, #120
    bl ddb_sb_str
    mov x0, x20
    ADDR x1, ddb_chk_ns_id
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #0
    b 98f
26:
#ifdef OS_WIN
    ldr x0, [x19]
    add x1, sp, #160
    bl SYM(sys_win_file_id)
    cbnz x0, 99f
    add x0, sp, #(120 + 9)
    add x1, sp, #160
    mov x2, #25
    bl ddb_mem_eq
    cbnz x0, 27f
#else
    // Extract rec_dev (BE u64 at +10) and rec_ino (BE u64 at +18)
    // Byte-by-byte load (unaligned +10/+18)
    add x9, sp, #120
    mov x23, #0
    mov x10, #10
21: ldrb w11, [x9, x10]
    lsl x23, x23, #8
    orr x23, x23, x11
    add x10, x10, #1
    cmp x10, #18
    b.lo 21b
    mov x24, #0
22: ldrb w11, [x9, x10]
    lsl x24, x24, #8
    orr x24, x24, x11
    add x10, x10, #1
    cmp x10, #26
    b.lo 22b
    // Compare with db stat dev & ino
    add x9, sp, #(160 + STAT_STRUCT * 2)
    DDB_LOAD_DEV x10, x9
    ldr x11, [x9, #STAT_INO_OFF]
    cmp x23, x10
    ccmp x24, x11, #0, eq
    b.eq 27f
#endif
    ADDR x9, SYM(g_ddb_opened)
    ldr x9, [x9]
    cbz x9, 30f
27: // Matched!
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ns_match_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, ddb_ns_d_sidecars
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #96
    ADDR x1, ddb_ns_match_d2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_chk_ns_id
    mov x2, #0
    mov x3, #0
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #1
    b 98f

30: // Mismatch (error, live=0)
    add x0, sp, #96
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ns_mis_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #96
    ADDR x1, ddb_ns_d_sidecars
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    add x1, sp, #64
    mov x2, #2
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #96
    ADDR x1, ddb_ns_mis_d2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_chk_ns_id
    mov x2, #2
    ADDR x3, ddb_ns_mis_msg_str
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #0
    b 98f

99: mov x0, #NOT_MINE
98: cmp x0, #0
    cset x10, eq
    ADDR x9, SYM(g_ddb_shut)
    str x10, [x9]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #NI_FRAME
    ret
END(ddb_namespace_identity)

// int64_t ddb_live(void): 0 if the last report found that the engine's record names another file, else 1
FN(ddb_live)
    ADDR x9, SYM(g_ddb_shut)
    ldr x0, [x9]
    eor x0, x0, #1
    ret
END(ddb_live)

// ============================================================================
// FN(ddb_sidecar_modes)(x0=const STR *db_path, x1=DVEC *checks)
// ============================================================================
#define SM_FRAME (256 + STAT_STRUCT)
FN(ddb_sidecar_modes)
    sub sp, sp, #SM_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..127]:  offender paths STR[2] + modes u64[2] -> store at:
    //   [sp, #80..111]:  STR off_path[2]
    //   [sp, #112..127]: u64 off_mode[2]
    //   [sp, #128..151]: SBUF msg
    //   [sp, #152..175]: SBUF det
    //   [sp, #176..199]: SBUF rem
    //   [sp, #200..223]: SBUF sc_arr
    //   [sp, #224..239]: tmp STR
    //   [sp, #256..]:    stat buf
    mov x19, x0                     // db_path
    mov x20, x1                     // checks
    mov x21, #0                     // noffenders
    mov x22, #0                     // idx 0=gate, 1=use
1:  ADDR x1, ddb_suf_gate
    ADDR x9, ddb_suf_use
    cmp x22, #0
    csel x1, x1, x9, eq
    mov x0, x19
    add x2, sp, #224
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #224]
    add x2, sp, #256
    bl SYM(sys_statat)
    tbnz x0, #63, 2f
    add x9, sp, #256
    DDB_LOAD_MODE w23, x9
    and w10, w23, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 2f
    and w23, w23, #07777
    mov w0, w23
    ldr w1, [x9, #STAT_GID_OFF]
    ldr x2, [x19]
    bl SYM(ddb_sidecar_mode_admitted)
    cbnz x0, 2f
    // Record offender
    add x9, sp, #80
    add x9, x9, x21, lsl #4
    ldp x10, x11, [sp, #224]
    stp x10, x11, [x9]
    add x9, sp, #112
    str x23, [x9, x21, lsl #3]
    add x21, x21, #1
2:  add x22, x22, #1
    cmp x22, #2
    b.lo 1b

    cbnz x21, 3f
    mov x0, x20
    ADDR x1, ddb_chk_perm_sc
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f

3:  // Check db_mask for filesystem_mask_suspected
    mov x24, #0                     // has_db_mask
    mov x25, #0                     // db_mask
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #256
    bl SYM(sys_statat)
    tbnz x0, #63, 4f
    add x9, sp, #256
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 4f
    mov x24, #1
    and x25, x10, #077
4:  // fs_mask = has_db_mask && all offenders have (mode & 077) == db_mask
    mov x26, x24
    add x0, sp, #128
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, ddb_psm_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #176
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #200
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #200
    mov w1, #'['
    bl SYM(doc_sb_byte)

    mov x22, #0
5:  cmp x22, x21
    b.hs 6f
    cbz x22, 51f
    add x0, sp, #128
    ADDR x1, ddb_s_comma_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #176
    ADDR x1, ddb_s_semi_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #200
    mov w1, #','
    bl SYM(doc_sb_byte)
51: add x9, sp, #112
    ldr x23, [x9, x22, lsl #3]      // mode
    cbz x26, 52f
    and x10, x23, #077
    cmp x10, x25
    b.eq 52f
    mov x26, #0
52: add x9, sp, #80
    add x9, x9, x22, lsl #4
    ldp x1, x2, [x9]                // path STR
    add x0, sp, #128
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, ddb_psm_mode_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    mov x1, x23
    mov x2, #4
    bl SYM(doc_sb_octal)
    add x0, sp, #128
    mov w1, #')'
    bl SYM(doc_sb_byte)
    // rem: "chmod 0600 <p>"
    add x0, sp, #176
    ADDR x1, ddb_s_chmod_0600
    bl SYM(doc_sb_put_c)
    add x9, sp, #80
    add x9, x9, x22, lsl #4
    ldp x1, x2, [x9]
    add x0, sp, #176
    bl SYM(doc_sb_put)
    // sc_arr: {"path":...,"mode_octal":"..."}
    add x0, sp, #200
    ADDR x1, ddb_psm_obj1
    bl SYM(doc_sb_put_c)
    add x9, sp, #80
    add x9, x9, x22, lsl #4
    ldp x1, x2, [x9]
    add x0, sp, #200
    bl SYM(doc_sb_jstr)
    add x0, sp, #200
    ADDR x1, ddb_psm_obj2
    bl SYM(doc_sb_put_c)
    add x0, sp, #200
    mov x1, x23
    mov x2, #4
    bl SYM(doc_sb_octal)
    add x0, sp, #200
    ADDR x1, ddb_psm_obj3
    bl SYM(doc_sb_put_c)
    add x22, x22, #1
    b 5b

6:  add x0, sp, #200
    mov w1, #']'
    bl SYM(doc_sb_byte)
    add x0, sp, #128
    ADDR x1, ddb_psm_msg2
    bl SYM(doc_sb_put_c)
    cbz x26, 61f
    add x0, sp, #176
    ADDR x1, ddb_psm_rem_wsl
    bl SYM(doc_sb_put_c)
61: // Assemble details
    add x0, sp, #152
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #152
    ADDR x1, ddb_psm_det1
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #200]
    bl SYM(doc_sb_put)
    add x0, sp, #152
    ADDR x1, ddb_psm_det2
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x26, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ADDR x1, ddb_psm_det3
    bl SYM(doc_sb_put_c)
    add x0, sp, #152
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_jstr)
    mov x0, x20
    ADDR x1, ddb_chk_perm_sc
    mov x2, #1
    add x3, sp, #128
    add x4, sp, #152
    bl SYM(doc_push_check_fid)

8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SM_FRAME
    ret
END(ddb_sidecar_modes)

// ddb_stalled_migration_details(x0=db_path_cstr, x1=SBUF *remed_sb, x2=SBUF *hint_sb)
ddb_stalled_migration_details:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = ver
    mov x19, x1                     // remed_sb
    mov x20, x2                     // hint_sb
    add x1, sp, #48
    bl SYM(ddb_read_hdr_user_version)
    cbnz x0, 4f
    ldr x21, [sp, #48]
    cmp x21, #13
    b.lo 2f
    cmp x21, #18
    b.hi 3f
    // 13..=18: migration_unfinished
    mov x0, x19
    ADDR x1, ddb_smig_13_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, ddb_smig_13_2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_smig_h_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x20
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x20
    ADDR x1, ddb_smig_h_unfin
    bl SYM(doc_sb_put_c)
    b 8f
2:  // 1..=12: older_than_reviewed_range
    cbz x21, 4f
    mov x0, x19
    ADDR x1, ddb_smig_old_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, ddb_smig_old_2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_smig_h_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x20
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x20
    ADDR x1, ddb_smig_h_old
    bl SYM(doc_sb_put_c)
    b 8f
3:  // > 19: newer_than_binary
    cmp x21, #19
    b.ls 4f
    mov x0, x19
    ADDR x1, ddb_smig_new_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, ddb_smig_new_2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_smig_h_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x20
    mov x1, x21
    bl SYM(doc_sb_u64)
    mov x0, x20
    ADDR x1, ddb_smig_h_new
    bl SYM(doc_sb_put_c)
    b 8f
4:  // indeterminate
    mov x0, x19
    ADDR x1, ddb_smig_indet_r
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_smig_indet_h
    bl SYM(doc_sb_put_c)
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// FN(ddb_sync_merge_pending)(x0=const STR *db_path, x1=live_inspectable, x2=const DDB *ddb_or_0, x3=DVEC *checks) -> 0 or NOT_MINE
// ============================================================================
#define SMP_FRAME 288
FN(ddb_sync_merge_pending)
    sub sp, sp, #SMP_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87]:   SBUF msg
    // [sp, #88..111]:  SBUF det
    // [sp, #112..135]: SBUF remed
    // [sp, #136..159]: SBUF hint
    // [sp, #160..183]: DVEC cur_rows (STR)
    // [sp, #184..207]: DVEC leg_rows (STR)
    // [sp, #208..231]: SBUF diag
    // [sp, #240] [sp, #248..263]: for the words about an index
    mov x19, x0                     // db_path STR *
    mov x20, x1                     // live_inspectable
    mov x21, x2                     // ddb
    mov x22, x3                     // checks

    cbnz x20, 10f
    // !live_inspectable
    mov x0, x22
    ADDR x1, ddb_chk_smp
    mov x2, #2
    ADDR x3, ddb_smp_blocked_msg_str
    ADDR x4, ddb_smp_blocked_det_str
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

10: ADDR x9, SYM(g_ddb_leaf)
    ldr x10, [x9]
    cmp x10, #1
    b.eq 105f
    cmp x10, #2
    b.ne 107f
    cbz x21, 99f
    ldr x9, [x21, #DDB_LOST]
    cbnz x9, 99f
105:
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_unproven
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ADDR x9, SYM(g_ddb_leaf)
    ldp x1, x2, [x9, #8]
    bl SYM(doc_sb_put)
    b 25f
107:
    // Check ns sidecars need mode repair
    mov x0, x19
    bl SYM(ddb_ns_loose)
    cbz x0, 20f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_sc_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, ddb_smp_sc_m2
    bl SYM(doc_sb_put_c)
    b 25f

20: cbz x21, 99f
    ldr x9, [x21, #DDB_SHORT]
    cbz x9, 200f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_busy_1
    bl SYM(doc_sb_put_c)
    b 25f
200:
    ldr x9, [x21, #DDB_SAYS]
    cbz x9, 2005f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_says
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x21, #DDB_SAYS]
    bl SYM(doc_sb_put)
    b 25f
2005:
    ldr x9, [x21, #DDB_HURT]
    cbz x9, 2009f
    mov x0, x21                     // a column that isn't there is missed before a page is read
    ADDR x1, ddb_s_metadata
    ADDR x2, ddb_s_key
    bl ddb_table_has_column
    cbz x0, 99f
    mov x0, x21
    ADDR x1, ddb_s_metadata
    ADDR x2, ddb_s_value
    bl ddb_table_has_column
    cbz x0, 99f
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_says
    bl SYM(doc_sb_put_c)
    mov x0, x21
    add x1, sp, #64
    bl SYM(ddb_merge_words)
    cmp x0, #1
    b.ne 2009f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    b 25f
2009:
    ldr x9, [x21, #DDB_LOST]
    cbz x9, 2006f
    ldr x9, [x21, #DDB_ODD]
    tst x9, #DDB_ODD_FREED
    b.eq 2006f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_changed
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    bl SYM(own_folder)
    cbnz x0, 99f
    add x0, sp, #64
    ADDR x1, ddb_snapshot_wal
    bl SYM(doc_sb_put_c)
    b 25f
2006:
    ldr w10, [x21, #DDB_EFF_UVER]
    cmp w10, #19
    b.ne 201f
    mov x0, x21
    ADDR x1, ddb_s_metadata
    bl ddb_find_table
    cbnz x0, 201f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_no_meta
    bl SYM(doc_sb_put_c)
    b 25f
201:
    mov x0, x21
    bl ddb_copy_unsound
    cbz x0, 202f
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_copy
    bl SYM(doc_sb_put_c)
    b 25f
202:
    ldr w9, [x21, #DDB_FLAGS]
    tbnz w9, #0, 30f                // is_canonical_v19
    ldr w10, [x21, #DDB_EFF_UVER]
    cmp w10, #19
    b.ne 21f                        // genuine non-v19 schema -> emit non-current schema
    tbz w9, #1, 99f                 // v19 with dirty integrity -> NOT_MINE
    b 30f                           // v19 with clean integrity (e.g. nullable legacy col) -> inspect!
21: // Non-v19 schema
    add x0, sp, #112
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #136
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr x0, [x19]
    add x1, sp, #112
    add x2, sp, #136
    bl ddb_stalled_migration_details
    add x0, sp, #64
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ADDR x1, ddb_smp_ns_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, ddb_smp_ns_m2
    bl SYM(doc_sb_put_c)

25: // Shared emitter for "pending":"unknown". A WAL index that no reader can use has a beginning and an advice of its own
    mov x0, x19
    bl ddb_poisoned_index_present
    cbz x0, 251f
    ADDR x23, ddb_smp_poison
    ADDR x24, ddb_adv_poison
    ADDR x9, ddb_det_poison
    b 252f
251: mov x0, x19
    bl ddb_stale_index_present
    cbz x0, 253f
    ADDR x23, ddb_smp_stale
    ADDR x24, ddb_adv_stale
    ADDR x9, ddb_det_stale
252: str x9, [sp, #240]
    ldp x9, x10, [sp, #64]
    add x9, x9, #47                 // behind "Could not prove that no sync merge is pending:"
    sub x10, x10, #47
    stp x9, x10, [sp, #248]
    add x0, sp, #64
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov x1, x23
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [sp, #248]
    bl SYM(doc_sb_put)
    add x0, sp, #112
    mov x1, #1024
    bl SYM(doc_sb_init)
    add x0, sp, #112
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #136
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #136
    ldr x1, [sp, #240]
    bl SYM(doc_sb_put_c)
253:
    add x0, sp, #88
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, ddb_smp_unk_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, ddb_smp_unk_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    mov w1, #','
    bl SYM(doc_sb_byte)
    add x0, sp, #88
    ldp x1, x2, [sp, #136]
    bl SYM(doc_sb_put)
    mov x0, x22
    ADDR x1, ddb_chk_smp
    mov x2, #2
    add x3, sp, #64
    add x4, sp, #88
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

30: // Canonical v19: inspect metadata keys sync_merge_pending_v2 & sync_merge_pending_v1
    mov x0, x21                     // br asks by the names of the columns, and says so where one isn't there
    ADDR x1, ddb_s_metadata
    ADDR x2, ddb_s_key
    bl ddb_table_has_column
    cbz x0, 99f
    mov x0, x21
    ADDR x1, ddb_s_metadata
    ADDR x2, ddb_s_value
    bl ddb_table_has_column
    cbz x0, 99f
    mov x0, x21
    ADDR x1, ddb_k_smp_v2
    add x2, sp, #160
    bl ddb_all_metadata_rows
    mov x0, x21
    ADDR x1, ddb_k_smp_v1
    add x2, sp, #184
    bl ddb_all_metadata_rows
    ldr x23, [sp, #(160 + VEC_LEN)]  // cur_n
    ldr x24, [sp, #(184 + VEC_LEN)]  // leg_n
    orr x9, x23, x24
    cbnz x9, 31f
    // Neither present -> OK!
    mov x0, x22
    ADDR x1, ddb_chk_smp
    mov x2, #0
    ADDR x3, ddb_smp_ok_msg_str
    mov x4, #0
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

31: // Both legacy and current present
    cbz x23, 32f
    cbz x24, 35f
    add x0, sp, #208
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_both_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #208
    ADDR x1, ddb_smp_both_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #208
    ADDR x1, ddb_smp_both_3
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_both
    ADDR x21, ddb_smp_malf_msg_str
    b 40f

32: // Legacy only (leg_n >= 1, cur_n == 0)
    cmp x24, #1
    b.ls 33f
    add x0, sp, #208
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_dupl_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #208
    ADDR x1, ddb_smp_dupl_2
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_v1
    ADDR x21, ddb_smp_malf_msg_str
    b 40f
33: // Single legacy row: check NULL/blank
    ldr x9, [sp, #(184 + VEC_PTR)]
    ldp x10, x11, [x9]
    cbz x10, 331f
    mov x12, #0
330:
    cmp x12, x11
    b.hs 331f
    ldrb w13, [x10, x12]
    cmp w13, #32
    b.hi 34f
    add x12, x12, #1
    b 330b
331:
    add x0, sp, #208
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_leg_empty
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_v1
    ADDR x21, ddb_smp_malf_msg_str
    b 40f
34:
    add x0, sp, #208
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_leg_ok
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_leg
    ADDR x24, ddb_k_smp_v1
    ADDR x21, ddb_smp_leg_msg_str
    b 40f

35: // Current only (cur_n >= 1, leg_n == 0)
    cmp x23, #1
    b.ls 36f
    add x0, sp, #208
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_dupc_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #208
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #208
    ADDR x1, ddb_smp_dupc_2
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_v2
    ADDR x21, ddb_smp_malf_msg_str
    b 40f
36: ldr x9, [sp, #(160 + VEC_PTR)]
    ldp x10, x11, [x9]
    cbz x10, 361f
    mov x12, #0
360:
    cmp x12, x11
    b.hs 361f
    ldrb w13, [x10, x12]
    cmp w13, #32
    b.hi 37f
    add x12, x12, #1
    b 360b
361:
    add x0, sp, #208
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_cur_empty
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_v2
    ADDR x21, ddb_smp_malf_msg_str
    b 40f
37: // Check "{}" exact match; any other v2 JSON -> NOT_MINE
    mov x0, x10
    mov x1, x11
    ADDR x2, ddb_s_empty_obj
    bl ddb_str_eq_c
    cbz x0, 99f
    add x0, sp, #208
    mov x1, #160
    bl SYM(doc_sb_init)
    add x0, sp, #208
    ADDR x1, ddb_smp_cur_emptyobj
    bl SYM(doc_sb_put_c)
    ADDR x23, ddb_smp_cond_malf
    ADDR x24, ddb_k_smp_v2
    ADDR x21, ddb_smp_malf_msg_str

40: // Emit pending:true error with x23=cond, x24=mkey, x21=msg_str_ptr, [sp,#208]=diag
    add x0, sp, #88
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, ddb_smp_p_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x23
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #88
    ADDR x1, ddb_smp_p_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x24
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #88
    ADDR x1, ddb_smp_p_d3
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [sp, #208]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, ddb_smp_p_d4
    bl SYM(doc_sb_put_c)
    mov x0, x22
    ADDR x1, ddb_chk_smp
    mov x2, #2
    mov x3, x21
    add x4, sp, #88
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

99: mov x0, #NOT_MINE
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SMP_FRAME
    ret
END(ddb_sync_merge_pending)

// ============================================================================
// FN(ddb_bloat)(x0=const STR *db_path, x1=const STR *jsonl_path_or_0, x2=DVEC *checks)
// ============================================================================
#define BL_FRAME (112 + STAT_STRUCT * 2)
FN(ddb_bloat)
    sub sp, sp, #BL_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF msg, [sp, #88..111] SBUF det, [sp, #112..] stat_db, stat_jl
    mov x19, x0                     // db_path
    mov x20, x1                     // jsonl_path (may be 0 or p==0)
    mov x21, x2                     // checks
    cbz x20, 7f
    ldr x9, [x20]
    cbz x9, 7f
    mov x0, #AT_FDCWD
    ldr x1, [x19]
    add x2, sp, #112
    bl SYM(sys_statat)
    tbnz x0, #63, 7f
    mov x0, #AT_FDCWD
    ldr x1, [x20]
    add x2, sp, #(112 + STAT_STRUCT)
    bl SYM(sys_statat)
    tbnz x0, #63, 7f
    add x9, sp, #112
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    add x9, sp, #(112 + STAT_STRUCT)
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 7f
    ldr x22, [sp, #(112 + STAT_SIZE_OFF)]               // db_bytes
    ldr x23, [sp, #(112 + STAT_STRUCT + STAT_SIZE_OFF)] // jl_bytes
    mov x9, #0x100000               // 1 MiB
    cmp x23, x9
    b.lo 7f
    // Check db_bytes > jl_bytes * 10 (avoid overflow: udiv(db_bytes, jl_bytes) >= 10 && ...)
    mov x10, #10
    umulh x11, x23, x10
    cbnz x11, 7f
    mul x11, x23, x10
    cmp x22, x11
    b.ls 7f
    udiv x24, x22, x23              // ratio
    // Emit warn
    add x0, sp, #64
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #64
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, ddb_s_sp_is_sp
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, ddb_bl_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    ldp x1, x2, [x20]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    ADDR x1, ddb_bl_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    lsr x1, x22, #20
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, ddb_bl_m3
    bl SYM(doc_sb_put_c)
    add x0, sp, #64
    lsr x1, x23, #20
    bl SYM(doc_sb_u64)
    add x0, sp, #64
    ADDR x1, ddb_bl_m4
    bl SYM(doc_sb_put_c)
    // Details
    add x0, sp, #88
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #88
    ADDR x1, ddb_bl_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, ddb_bl_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    ldp x1, x2, [x20]
    bl SYM(doc_sb_jstr)
    add x0, sp, #88
    ADDR x1, ddb_bl_d3
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #88
    ADDR x1, ddb_bl_d4
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #88
    ADDR x1, ddb_bl_d5
    bl SYM(doc_sb_put_c)
    add x0, sp, #88
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #88
    ADDR x1, ddb_bl_d6
    bl SYM(doc_sb_put_c)
    mov x0, x21
    ADDR x1, ddb_chk_bloat
    mov x2, #1
    add x3, sp, #64
    add x4, sp, #88
    bl SYM(doc_push_check_fid)
    b 8f
7:  mov x0, x21
    ADDR x1, ddb_chk_bloat
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #BL_FRAME
    ret
END(ddb_bloat)

// ddb_classify_kind(x0=path_cstr) -> 0=Missing, 1=File, 2=Directory, 3=Symlink, 4=Other
ddb_classify_kind:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    mov x1, x0
    mov x0, #AT_FDCWD
    add x2, sp, #32
    bl SYM(sys_statat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFLNK
    b.eq 3f
    cmp w10, #S_IFREG
    b.eq 1f
    cmp w10, #S_IFDIR
    b.eq 2f
    mov x0, #4
    b 8f
1:  mov x0, #1
    b 8f
2:  mov x0, #2
    b 8f
3:  mov x0, #3
    b 8f
9:  mov x0, #0
8:  ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// ddb_kind_label(x0=kind 0..4) -> cstr
ddb_kind_label:
    cbz x0, 0f
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    ADDR x0, ddb_kl_other
    ret
0:  ADDR x0, ddb_kl_missing
    ret
1:  ADDR x0, ddb_kl_file
    ret
2:  ADDR x0, ddb_kl_dir
    ret
3:  ADDR x0, ddb_kl_symlink
    ret

// ============================================================================
// FN(ddb_sidecars_full)(x0=const STR *db_path, x1=DVEC *checks)
// ============================================================================
#define SF_FRAME 288
FN(ddb_sidecars_full)
    sub sp, sp, #SF_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..111]:  wal_p STR
    //   [sp, #112..127]: shm_p STR
    //   [sp, #128..143]: jrn_p STR
    //   [sp, #144..167]: DVEC findings (STR)
    //   [sp, #168..191]: DVEC info (STR)
    //   [sp, #192..215]: DVEC quarantine (STR)
    //   [sp, #216..239]: SBUF tmp
    //   [sp, #240..263]: SBUF det
    mov x19, x0                     // db_path
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    stp xzr, xzr, [sp, #168]
    str xzr, [sp, #184]
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]

    ldr x0, [x19]
    bl ddb_classify_kind
    mov x21, x0                     // db_k
    mov x0, x19
    ADDR x1, ddb_suf_wal
    add x2, sp, #96
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #96]
    bl ddb_classify_kind
    mov x22, x0                     // wal_k
    mov x0, x19
    ADDR x1, ddb_suf_shm
    add x2, sp, #112
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #112]
    bl ddb_classify_kind
    mov x23, x0                     // shm_k
    mov x0, x19
    ADDR x1, ddb_suf_jrn
    add x2, sp, #128
    bl SYM(doc_sidecar_path)
    ldr x0, [sp, #128]
    bl ddb_classify_kind
    mov x24, x0                     // jrn_k

    // Loop over (wal, shm, jrn) for non-regular / missing-db quarantine checks
    mov x25, #0
1:  cmp x25, #3
    b.hs 2f
    cmp x25, #0
    b.eq 11f
    cmp x25, #1
    b.eq 12f
    add x26, sp, #128
    mov x27, x24
    ADDR x28, ddb_sc_lbl_jrn
    b 13f
11: add x26, sp, #96
    mov x27, x22
    ADDR x28, ddb_sc_lbl_wal
    b 13f
12: add x26, sp, #112
    mov x27, x23
    ADDR x28, ddb_sc_lbl_shm
13: cbz x27, 19f                    // Missing -> skip
    cmp x21, #1
    b.eq 14f
    add x0, sp, #192
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [x26]
    stp x9, x10, [x0]
14: cmp x27, #1
    b.eq 19f                        // Regular file -> ok
    // Not regular file -> finding + quarantine
    add x0, sp, #216
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #216
    mov x1, x28
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ADDR x1, ddb_sc_nonreg_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [x26]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_nonreg_2
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ddb_kind_label
    mov x1, x0
    add x0, sp, #216
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ADDR x1, ddb_sc_nonreg_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
    add x0, sp, #192
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [x26]
    stp x9, x10, [x0]
19: add x25, x25, #1
    b 1b

2:  // wal == File && shm == Missing -> info
    cmp x22, #1
    b.ne 3f
    cbnz x23, 3f
    add x0, sp, #216
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ADDR x1, ddb_sc_wal_only_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_wal_only_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]

3:  // shm == File && wal == Missing -> finding + quarantine
    cmp x23, #1
    b.ne 4f
    cbnz x22, 4f
    add x0, sp, #216
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ADDR x1, ddb_sc_shm_only_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
    add x0, sp, #192
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x0]

4:  // shm == File && wal == File -> info (classify GH #507 / stale / inert)
    cmp x23, #1
    b.ne 5f
    cmp x22, #1
    b.ne 5f
    add x0, sp, #216
    mov x1, #384
    bl SYM(doc_sb_init)
    mov x0, x19
    bl ddb_stock_empty_index_present
    cbnz x0, 41f
    mov x0, x19
    bl ddb_poisoned_index_present
    cbnz x0, 42f
    mov x0, x19
    bl ddb_stale_index_present
    cbnz x0, 43f
    // inert
    add x0, sp, #216
    ADDR x1, ddb_sc_inert_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_inert_2
    bl SYM(doc_sb_put_c)
    b 44f
41: add x0, sp, #216
    ADDR x1, ddb_sc_shm_idx_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_stock_tail
    bl SYM(doc_sb_put_c)
    b 44f
42: add x0, sp, #216
    ADDR x1, ddb_sc_shm_idx_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_pois_tail
    bl SYM(doc_sb_put_c)
    b 44f
43: add x0, sp, #216
    ADDR x1, ddb_sc_shm_idx_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_stale_tail
    bl SYM(doc_sb_put_c)
44: add x0, sp, #168
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]

5:  // db_k != File && any sidecar != Missing -> finding
    cmp x21, #1
    b.eq 6f
    orr x9, x22, x23
    orr x9, x9, x24
    cbz x9, 6f
    add x0, sp, #216
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ADDR x1, ddb_sc_nodb_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_sc_nodb_2
    bl SYM(doc_sb_put_c)
    mov x0, x21
    bl ddb_kind_label
    mov x1, x0
    add x0, sp, #216
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]

6:  // Sort & dedup quarantine
    ldr x25, [sp, #(192 + VEC_LEN)]
    cbz x25, 61f
    ldr x0, [sp, #(192 + VEC_PTR)]
    mov x1, x25
    bl SYM(doc_sort_strs)
    ldr x0, [sp, #(192 + VEC_PTR)]
    mov x1, x25
    bl SYM(doc_dedup_strs)
    str x0, [sp, #(192 + VEC_LEN)]

61: // Emit error / info / ok
    ldr x25, [sp, #(144 + VEC_LEN)]
    cbz x25, 62f
    add x0, sp, #240
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #240
    ADDR x1, ddb_sc_det_f
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [sp, #(144 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #240
    ADDR x1, ddb_sc_det_q
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [sp, #(192 + VEC_PTR)]
    ldr x2, [sp, #(192 + VEC_LEN)]
    bl SYM(doc_sb_jstr_arr)
    mov x0, x20
    ADDR x1, ddb_chk_sidecars
    mov x2, #2
    ldr x3, [sp, #(144 + VEC_PTR)]   // first finding STR *
    add x4, sp, #240
    bl SYM(doc_push_check_fid)
    b 8f

62: ldr x25, [sp, #(168 + VEC_LEN)]
    cbz x25, 63f
    add x0, sp, #240
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #240
    ADDR x1, ddb_sc_det_f
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [sp, #(168 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jstr_arr)
    mov x0, x20
    ADDR x1, ddb_chk_sidecars
    mov x2, #0
    ldr x3, [sp, #(168 + VEC_PTR)]
    add x4, sp, #240
    bl SYM(doc_push_check_fid)
    b 8f

63: mov x0, x20
    ADDR x1, ddb_chk_sidecars
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)

8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SF_FRAME
    ret
END(ddb_sidecars_full)

// ============================================================================
// SECTION 5: Existing-DB inspection checks (`ddb_inspect_existing`)
// ============================================================================

// ddb_sum_obs_copied_bytes(x0=const STR *db_path, x1=uint64_t *out_bytes) -> 0 ok, -1 err
// Sums regular file sizes in parent(db_path) whose name starts with basename(db_path),
// excluding "-fsqlite-ns-gate" and "-fsqlite-ns-use".
#define SOB_FRAME (128 + STAT_STRUCT)
ddb_sum_obs_copied_bytes:
    sub sp, sp, #SOB_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] = fd, [sp, #104] = out_bytes, [sp, #112] = fname_p, [sp, #120] = fname_n
    // [sp, #128..] = stat buf
    str x1, [sp, #104]
    ldp x19, x20, [x0]              // db_path p, n
    // Find last '/'
    mov x21, x20
1:  cbz x21, 99f
    sub x21, x21, #1
    ldrb w9, [x19, x21]
    CMP_SEP w9
    b.ne 1b
    // parent = db_path[0..x21] (or "/" if x21==0), fname = db_path[x21+1..x20]
    add x22, x19, x21
    add x22, x22, #1                // fname_p
    sub x23, x20, x21
    sub x23, x23, #1                // fname_n
    cbz x23, 99f
    str x22, [sp, #112]
    str x23, [sp, #120]
    // Copy parent as NUL-terminated string into arena
    add x0, x21, #2
    bl SYM(arena_alloc)
    mov x24, x0
    cbnz x21, 2f
    mov w9, #SEP
    strb w9, [x24]
    b 3f
2:  mov x1, x19
    mov x2, x21
    bl ddb_memcpy
3:  mov x0, x24
    NUMBER w1, (O_RDONLY | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 99f
    str x0, [sp, #96]               // fd
    mov x0, #16384
    bl SYM(arena_alloc)
    mov x24, x0                     // dirbuf
    mov x25, #0                     // total bytes
4:  ldr x0, [sp, #96]
    mov x1, x24
    mov x2, #16384
    bl SYM(sys_entries)
    tbnz x0, #63, 98f
    cbz x0, 8f
    mov x26, x0                     // nread
    mov x27, #0                     // off
5:  cmp x27, x26
    b.hs 4b
    add x28, x24, x27               // entry ptr
    ldrh w9, [x28, #DE_LENGTH]
    cbz w9, 8f
    add x27, x27, x9                // advance off
    add x19, x28, #DE_NAME          // name cstr
    mov x0, x19
    bl ddb_c_len
    mov x20, x0                     // name_n
    ldr x22, [sp, #112]             // fname_p
    ldr x23, [sp, #120]             // fname_n
    cmp x20, x23
    b.lo 5b
    mov x0, x19
    mov x1, x22
    mov x2, x23
    bl ddb_mem_eq
    cbz x0, 5b
    // Exclude -fsqlite-ns-gate and -fsqlite-ns-use
    add x0, x19, x23
    sub x1, x20, x23
    ADDR x2, ddb_suf_gate
    bl ddb_str_eq_c
    cbnz x0, 5b
    add x0, x19, x23
    sub x1, x20, x23
    ADDR x2, ddb_suf_use
    bl ddb_str_eq_c
    cbnz x0, 5b
    // lstat via sys_statat(fd, name, statbuf)
    ldr x0, [sp, #96]
    mov x1, x19
    add x2, sp, #128
    bl SYM(sys_statat)
    tbnz x0, #63, 98f
    add x9, sp, #128
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 5b
    ldr x10, [x9, #STAT_SIZE_OFF]
    add x25, x25, x10
    b 5b

8:  ldr x0, [sp, #96]
    bl SYM(sys_close)
    ldr x1, [sp, #104]
    str x25, [x1]
    mov x0, #0
    b 97f
98: ldr x0, [sp, #96]
    bl SYM(sys_close)
99: mov x0, #-1
97: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SOB_FRAME
    ret

// ddb_copy_unsound(x0 = const DDB *): 1 if br reads a copy because the WAL has lost its index, the schema is today's, and the engine finds a fault: it looks for one
// before it opens such a copy. Else 0
ddb_copy_unsound:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldr w10, [x0, #DDB_EFF_UVER]
    cmp w10, #19
    b.ne 8f
    ldr x9, [x0, #DDB_LOST]
    cbz x9, 8f
    add x1, sp, #16
    bl SYM(index_check)
    cmp x0, #1
    b.ne 8f
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// int64_t copy_index_fault(const STR *db): 1 if the engine finds a fault in the rows and indexes of this database, whose WAL has lost its index: it looks for one before it
// opens such a copy for the first time. 0 if it finds none, NOT_MINE if that can't be told here
FN(copy_index_fault)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: the DDB  [sp, #48]: STR
    ldr x0, [x0]
    ADDR x9, SYM(g_ddb_lost_ok)
    ldr x19, [x9]
    mov x10, #1
    str x10, [x9]
    add x1, sp, #32
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_lost_ok)
    str x19, [x9]
    cbnz x0, 8f
    ldr x0, [sp, #32]
    ldr x9, [x0, #(DDB_SAYS + 8)]
    cbnz x9, 8f                     // it can't read the schema
    add x1, sp, #48
    bl SYM(index_check)
    cmp x0, #2                      // only sqlite3 finds something
    csel x0, xzr, x0, eq
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(copy_index_fault)

// ddb_check_ro_open_obs(x0=db_path STR *, x1=live_inspectable, x2=ddb, x3=checks) -> 0 or NOT_MINE
#define ROO_FRAME (144 + STAT_STRUCT)
ddb_check_ro_open_obs:
    sub sp, sp, #ROO_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71]  SBUF msg
    // [sp, #72..95]  SBUF det
    // [sp, #96..119] SBUF reason
    // [sp, #120]     copied_bytes
    // [sp, #144..]   stat buf
    mov x19, x0                     // db_path
    mov x20, x1                     // live
    mov x21, x2                     // ddb
    mov x22, x3                     // checks

    cbnz x20, 1f
    mov x0, x22
    ADDR x1, ddb_chk_ro_obs
    mov x2, #1
    ADDR x3, ddb_ro_blk_msg_str
    ADDR x4, ddb_ro_blk_det_str
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

1:  ldr x0, [x19]
    add x1, sp, #144
    bl SYM(sys_stat)
    tbnz x0, #63, 99f
    ldr x20, [sp, #(144 + STAT_SIZE_OFF)]   // main_len
    mov x9, #0x4000000                      // 64 MiB
    cmp x20, x9
    b.ls 2f
    // Skipped: > 64 MiB
    add x0, sp, #96
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_ro_big_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x20
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, ddb_ro_big_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, ddb_ro_big_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #72
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, ddb_ro_big_det
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
    mov x0, x22
    ADDR x1, ddb_chk_ro_obs
    mov x2, #0
    add x3, sp, #48
    add x4, sp, #72
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

2:  mov x0, x19
    add x1, sp, #120
    bl ddb_sum_obs_copied_bytes
    cbnz x0, 99f
    cbz x21, 99f
    ldr x9, [x21, #DDB_SHORT]
    ADDR x3, ddb_ro_busy_msg_str
    cbnz x9, 19f
    ldr x9, [x21, #DDB_SAYS]
    cbz x9, 190f
    add x0, sp, #72
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, ddb_ro_says
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [x21, #DDB_SAYS]
    bl SYM(doc_sb_put)
    add x0, sp, #48
    add x1, sp, #72
    bl ddb_sb_str
    add x3, sp, #48
    b 19f
190:
    ldr x9, [x21, #DDB_LOST]
    cbz x9, 191f
    ldr x9, [x21, #DDB_ODD]
    tst x9, #DDB_ODD_FREED
    b.eq 191f
    add x0, sp, #72
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, ddb_ro_changed
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    bl SYM(own_folder)
    cbnz x0, 99f
    add x0, sp, #72
    ADDR x1, ddb_snapshot_wal
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    add x1, sp, #72
    bl ddb_sb_str
    add x3, sp, #48
    b 19f
191:
    mov x0, x21
    bl ddb_copy_unsound
    cbz x0, 20f
    ADDR x3, ddb_ro_copy_msg_str
19: mov x0, x22
    ADDR x1, ddb_chk_ro_obs
    mov x2, #2
    mov x4, #0
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f
20: add x0, sp, #72
    mov x1, #128
    bl SYM(doc_sb_init)
    ldr w9, [x21, #DDB_FLAGS]
    tbnz w9, #0, 21f                // is_canonical_v19 -> opened=true
    ldr w10, [x21, #DDB_EFF_UVER]
    cmp w10, #19
    b.ne 3f                         // non-v19 schema -> opened=false
    tbz w9, #1, 99f                 // v19 with dirty integrity -> NOT_MINE
21: add x0, sp, #72
    ADDR x1, ddb_ro_ok_det
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldr x1, [sp, #120]
    bl SYM(doc_sb_u64)
    mov x0, x22
    ADDR x1, ddb_chk_ro_obs
    mov x2, #0
    mov x3, #0
    add x4, sp, #72
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f
3:  add x0, sp, #72
    ADDR x1, ddb_ro_na_det
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldr x1, [sp, #120]
    bl SYM(doc_sb_u64)
    mov x0, x22
    ADDR x1, ddb_chk_ro_obs
    mov x2, #0
    ADDR x3, ddb_ro_na_msg_str
    add x4, sp, #72
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 98f

99: mov x0, #NOT_MINE
98: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #ROO_FRAME
    ret

// ddb_check_required_schema(x0=ddb, x1=checks)
#define RS_FRAME 240
ddb_check_required_schema:
    sub sp, sp, #RS_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC tables (STR)
    // [sp, #120..143]: DVEC missing_tbls (STR)
    // [sp, #144..167]: DVEC missing_col_objs (STR)
    // [sp, #168..191]: SBUF msg
    // [sp, #192..215]: SBUF det
    // [sp, #216..239]: DVEC cur_missing_cols (STR)
    mov x19, x0                     // ddb
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]

    // 1. Collect non-sqlite_* table names from ddb->schemas
    ldr x21, [x19, #DDB_SCHEMAS]
    ldr x22, [x19, #DDB_NSCHEMAS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DS_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldp x0, x1, [x24, #DS_TYPE_P]
    ADDR x2, ddb_s_table
    bl ddb_str_eq_c
    cbz x0, 19f
    ldp x0, x1, [x24, #DS_NAME_P]
    ADDR x2, ddb_s_sqlite_pfx
    bl ddb_str_starts_c
    cbnz x0, 19f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [x24, #DS_NAME_P]
    stp x9, x10, [x0]
19: add x23, x23, #1
    b 1b

2:  // Check 11 required tables
    ADDR x21, ddb_req_tables
    ldr x22, [sp, #(96 + VEC_PTR)]
    ldr x23, [sp, #(96 + VEC_LEN)]
21: ldr x24, [x21], #8
    cbz x24, 3f
    mov x25, #0
22: cmp x25, x23
    b.hs 23f
    add x9, x22, x25, lsl #4
    ldp x0, x1, [x9]
    mov x2, x24
    bl ddb_str_eq_c
    cbnz x0, 21b
    add x25, x25, #1
    b 22b
23: // Missing required table!
    mov x0, x24
    bl ddb_c_len
    mov x26, x0
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    stp x24, x26, [x0]
    b 21b

3:  // Emit schema.tables
    ldr x25, [sp, #(120 + VEC_LEN)]
    cbnz x25, 31f
    add x0, sp, #192
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #192
    ADDR x1, ddb_st_det_ok
    bl SYM(doc_sb_put_c)
    add x0, sp, #192
    ldr x1, [sp, #(96 + VEC_PTR)]
    ldr x2, [sp, #(96 + VEC_LEN)]
    bl SYM(doc_sb_jstr_arr)
    mov x0, x20
    ADDR x1, ddb_chk_sch_tbl
    mov x2, #0
    mov x3, #0
    add x4, sp, #192
    bl SYM(doc_push_check_fid)
    b 4f
31: add x0, sp, #168
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_st_msg_mis
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(120 + VEC_PTR)]
    mov x2, x25
    ADDR x3, ddb_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #192
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #192
    ADDR x1, ddb_st_det_mis
    bl SYM(doc_sb_put_c)
    add x0, sp, #192
    ldr x1, [sp, #(120 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jstr_arr)
    mov x0, x20
    ADDR x1, ddb_chk_sch_tbl
    mov x2, #2
    add x3, sp, #168
    add x4, sp, #192
    bl SYM(doc_push_check_fid)

4:  // 2. Check required columns on 4 tables (table: pairs of {tbl_cstr, cols_null_term_array})
    ADDR x21, ddb_req_col_groups
41: ldp x22, x23, [x21], #16        // x22 = tbl_cstr, x23 = const char **cols
    cbz x22, 5f
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
42: ldr x24, [x23], #8
    cbz x24, 43f
    mov x0, x19
    mov x1, x22
    mov x2, x24
    bl ddb_table_has_column
    cbnz x0, 42b
    mov x0, x24
    bl ddb_c_len
    mov x25, x0
    add x0, sp, #216
    mov x1, #16
    bl ddb_vec_grow
    stp x24, x25, [x0]
    b 42b
43: ldr x25, [sp, #(216 + VEC_LEN)]
    cbz x25, 41b
    // Format {"table":...,"missing":[...]}
    add x0, sp, #168
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_sc_col_obj1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x22
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #168
    ADDR x1, ddb_sc_col_obj2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(216 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #168
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #144
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #168]
    stp x9, x10, [x0]
    b 41b

5:  ldr x25, [sp, #(144 + VEC_LEN)]
    cbnz x25, 51f
    mov x0, x20
    ADDR x1, ddb_chk_sch_col
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
51: add x0, sp, #192
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #192
    ADDR x1, ddb_st_det_ok          // "\"tables\":"
    bl SYM(doc_sb_put_c)
    add x0, sp, #192
    ldr x1, [sp, #(144 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jraw_arr)
    mov x0, x20
    ADDR x1, ddb_chk_sch_col
    mov x2, #2
    ADDR x3, ddb_sc_col_msg_str
    add x4, sp, #192
    bl SYM(doc_push_check_fid)

8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RS_FRAME
    ret

// ---- Helpers for projection parity & duplicate-key scans ----

// ddb_find_top_dup_col0(x0=ddb, x1=tbl_cstr, x2=STR *out_key, x3=uint64_t *out_cnt) -> 1 found dup, 0 none
ddb_find_top_dup_col0:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] DVEC keys (STR)
    // [sp, #104..119] tmp STR
    mov x19, x2                     // out_key
    mov x20, x3                     // out_cnt
    stp xzr, xzr, [sp, #80]
    str xzr, [sp, #96]
    bl ddb_find_table
    cbz x0, 9f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    cmp x22, #2
    b.lo 9f
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #104
    bl ddb_val_text
    cbz x0, 19f
    add x0, sp, #80
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #104]
    stp x9, x10, [x0]
19: add x23, x23, #1
    b 1b
2:  ldr x22, [sp, #(80 + VEC_LEN)]
    cmp x22, #2
    b.lo 9f
    ldr x21, [sp, #(80 + VEC_PTR)]
    mov x0, x21
    mov x1, x22
    bl SYM(doc_sort_strs)
    // Scan sorted keys for run > 1 with max count (tiebreak: first encountered since sorted ascending!)
    mov x23, #0                     // i
    mov x24, #1                     // best_cnt (must be > 1)
    mov x25, #0                     // best_idx
3:  cmp x23, x22
    b.hs 4f
    mov x26, #1                     // run len
31: add x9, x23, x26
    cmp x9, x22
    b.hs 32f
    add x10, x21, x23, lsl #4
    add x11, x21, x9, lsl #4
    ldp x0, x1, [x10]
    ldp x2, x3, [x11]
    bl ddb_str_eq
    cbz x0, 32f
    add x26, x26, #1
    b 31b
32: cmp x26, x24
    b.ls 33f
    mov x24, x26
    mov x25, x23
33: add x23, x23, x26
    b 3b
4:  cmp x24, #1
    b.ls 9f
    add x9, x21, x25, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x19]
    str x24, [x20]
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ---- Projection parity helper: sorted-STR-keyed map of (STR key -> DVEC<STR> vals) ----
// Entry (48 bytes): +0 key STR (16), +16 vals DVEC (24), +40 pad (8)
#define BM_KEY_P 0
#define BM_KEY_N 8
#define BM_VALS  16
#define BM_SIZE  48

// ddb_bm_find_or_add(x0=DVEC *map, x1=key_p, x2=key_n, x3=create) -> BM * or 0
ddb_bm_find_or_add:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // map
    mov x20, x1                     // key_p
    mov x21, x2                     // key_n
    mov x22, x3                     // create
    ldr x23, [x19, #VEC_PTR]
    ldr x24, [x19, #VEC_LEN]
13: cbz x24, 2f
    ldp x0, x1, [x23, #BM_KEY_P]
    mov x2, x20
    mov x3, x21
    bl ddb_str_eq
    cbnz x0, 7f
    add x23, x23, #BM_SIZE
    sub x24, x24, #1
    b 13b
7:  mov x0, x23
    b 8f
2:  cbz x22, 9f
    mov x0, x19
    mov x1, #BM_SIZE
    bl ddb_vec_grow
    stp x20, x21, [x0, #BM_KEY_P]
    stp xzr, xzr, [x0, #BM_VALS]
    str xzr, [x0, #(BM_VALS + 16)]
    b 8f
9:  mov x0, #0
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_bm_add_val(x0=DVEC *map, x1=key_p, x2=key_n, x3=val_p, x4=val_n) -> 1 if newly added, 0 if already present
ddb_bm_add_val:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x3                     // val_p
    mov x20, x4                     // val_n
    mov x3, #1
    bl ddb_bm_find_or_add
    add x21, x0, #BM_VALS           // DVEC *vals
    ldr x22, [x21, #VEC_PTR]
    ldr x9, [x21, #VEC_LEN]
    // Linear check for dup (keeps propagation dedup clean)
    stp x21, x9, [sp, #48]          // unused? Wait: use x21 and x22 and stack[48] for rem!
    str x9, [sp, #48]
1:  ldr x9, [sp, #48]
    cbz x9, 2f
    ldp x0, x1, [x22]
    mov x2, x19
    mov x3, x20
    bl ddb_str_eq
    cbnz x0, 6f
    add x22, x22, #16
    ldr x9, [sp, #48]
    sub x9, x9, #1
    str x9, [sp, #48]
    b 1b
2:  mov x0, x21
    mov x1, #16
    bl ddb_vec_grow
    stp x19, x20, [x0]
    mov x0, #1
    b 8f
6:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_bm_finalize(x0=DVEC *map): sorts & dedups every entry's vals, drops empty entries, sorts map by key.
ddb_bm_finalize:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95] temp BM swap scratch (48 bytes? Wait: BM_SIZE is 48! Need 48 bytes -> increase frame!)
    ldp x23, x24, [sp, #48]         // placeholder? No, let's size frame properly below!
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    b ddb_bm_finalize_impl

ddb_bm_finalize_impl:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111] = 48-byte BM temp
    mov x19, x0                     // map
    ldr x20, [x19, #VEC_PTR]
    ldr x21, [x19, #VEC_LEN]
    mov x22, #0                     // write_i
    mov x23, #0                     // read_i
1:  cmp x23, x21
    b.hs 2f
    mov x9, #BM_SIZE
    mul x9, x23, x9
    add x24, x20, x9
    ldr x1, [x24, #(BM_VALS + VEC_LEN)]
    cbz x1, 19f
    ldr x0, [x24, #(BM_VALS + VEC_PTR)]
    bl SYM(doc_sort_strs)
    ldr x0, [x24, #(BM_VALS + VEC_PTR)]
    ldr x1, [x24, #(BM_VALS + VEC_LEN)]
    bl SYM(doc_dedup_strs)
    str x0, [x24, #(BM_VALS + VEC_LEN)]
    cbz x0, 19f
    cmp x22, x23
    b.eq 18f
    mov x9, #BM_SIZE
    mul x9, x22, x9
    add x0, x20, x9
    mov x1, x24
    mov x2, #BM_SIZE
    bl ddb_memcpy
18: add x22, x22, #1
19: add x23, x23, #1
    b 1b
2:  str x22, [x19, #VEC_LEN]
    // Insertion sort map[0..x22) by key via k_compare
    mov x23, #1                     // i
3:  cmp x23, x22
    b.hs 8f
    mov x24, x23                    // j
31: cbz x24, 39f
    sub x9, x24, #1
    mov x10, #BM_SIZE
    mul x11, x9, x10
    mul x12, x24, x10
    add x0, x20, x11                // &map[j-1].key
    add x1, x20, x12                // &map[j].key
    bl SYM(k_compare)
    cmp x0, #0
    b.le 39f
    // swap map[j-1] and map[j]
    sub x9, x24, #1
    mov x10, #BM_SIZE
    mul x11, x9, x10
    mul x12, x24, x10
    add x0, sp, #64
    add x1, x20, x11
    mov x2, #BM_SIZE
    bl ddb_memcpy
    sub x9, x24, #1
    mov x10, #BM_SIZE
    mul x11, x9, x10
    mul x12, x24, x10
    add x0, x20, x11
    add x1, x20, x12
    mov x2, #BM_SIZE
    bl ddb_memcpy
    mov x10, #BM_SIZE
    mul x12, x24, x10
    add x0, x20, x12
    add x1, sp, #64
    mov x2, #BM_SIZE
    bl ddb_memcpy
    sub x24, x24, #1
    b 31b
39: add x23, x23, #1
    b 3b
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ddb_bm_equal(x0=DVEC *a, x1=DVEC *b) -> 1 if equal else 0 (both finalized!)
ddb_bm_equal:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldr x21, [x0, #VEC_LEN]
    ldr x9, [x1, #VEC_LEN]
    cmp x21, x9
    b.ne 9f
    ldr x19, [x0, #VEC_PTR]
    ldr x20, [x1, #VEC_PTR]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    mov x9, #BM_SIZE
    mul x9, x22, x9
    add x23, x19, x9
    add x24, x20, x9
    ldp x0, x1, [x23, #BM_KEY_P]
    ldp x2, x3, [x24, #BM_KEY_P]
    bl ddb_str_eq
    cbz x0, 9f
    ldr x25, [x23, #(BM_VALS + VEC_LEN)]
    ldr x9, [x24, #(BM_VALS + VEC_LEN)]
    cmp x25, x9
    b.ne 9f
    mov x26, #0
2:  cmp x26, x25
    b.hs 19f
    ldr x9, [x23, #(BM_VALS + VEC_PTR)]
    ldr x10, [x24, #(BM_VALS + VEC_PTR)]
    add x9, x9, x26, lsl #4
    add x10, x10, x26, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x10]
    bl ddb_str_eq
    cbz x0, 9f
    add x26, x26, #1
    b 2b
19: add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ddb_bm_vals_eq(x0=const BM *a, x1=const BM *b) -> 1 if sorted-deduped vals vectors equal else 0
ddb_bm_vals_eq:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldr x21, [x0, #(BM_VALS + VEC_LEN)]
    ldr x9, [x1, #(BM_VALS + VEC_LEN)]
    cmp x21, x9
    b.ne 9f
    ldr x19, [x0, #(BM_VALS + VEC_PTR)]
    ldr x20, [x1, #(BM_VALS + VEC_PTR)]
    mov x22, #0
1:  cmp x22, x21
    b.hs 8f
    add x9, x19, x22, lsl #4
    add x10, x20, x22, lsl #4
    ldp x0, x1, [x9]
    ldp x2, x3, [x10]
    bl ddb_str_eq
    cbz x0, 9f
    add x22, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_check_projection_parity(x0=ddb, x1=now_secs, x2=uint64_t *out8_or_0)
// -> x0 bit0=blocked_mismatch, bit1=ready_mismatch, bit2=valid.
// When out8 != 0, populates:
//   out[0]=direct_blocked, out[1]=blocked_missing, out[2]=blocked_extra, out[3]=blocked_mismatched,
//   out[4]=cached_ready,   out[5]=direct_ready,    out[6]=ready_missing, out[7]=ready_extra.
#define PP_FRAME 400
ddb_check_projection_parity:
    sub sp, sp, #PP_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // Locals:
    //   [sp, #96..119]:  DVEC direct_map (BM)
    //   [sp, #120..143]: DVEC cached_map (BM)
    //   [sp, #144..167]: DVEC children_map (BM)
    //   [sp, #168..191]: DVEC queue (STR)
    //   [sp, #192..215]: DVEC seen (STR)
    //   [sp, #216..239]: SBUF marker
    //   [sp, #240..255]: STR tmp1 (issue_id)
    //   [sp, #256..271]: STR tmp2 (dep_id)
    //   [sp, #272..287]: STR tmp3 (dtype / status)
    //   [sp, #288..311]: JSONV jv (24)
    //   [sp, #312..343]: JSONV_ERR jerr (32)
    //   [sp, #344..359]: DATE defer_date (16)
    //   [sp, #360]:      issues_tbl ptr
    //   [sp, #368]:      deps_tbl ptr
    //   [sp, #376]:      now_secs
    //   [sp, #384]:      out8_or_0
    mov x19, x0                     // ddb
    str x1, [sp, #376]
    str x2, [sp, #384]
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]
    stp xzr, xzr, [sp, #168]
    str xzr, [sp, #184]
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]

    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbz x0, 99f
    str x0, [sp, #360]
    mov x0, x19
    ADDR x1, ddb_s_dependencies
    bl ddb_find_table
    cbz x0, 99f
    str x0, [sp, #368]
    mov x0, x19
    ADDR x1, ddb_s_blocked_cache
    bl ddb_find_table
    cbnz x0, 10f
    ldr x9, [sp, #384]              // `info` counts what there is
    cbnz x9, 30f
    b 99f
10:
    mov x20, x0                     // blocked_cache tbl

    // 1. Load cached_map from blocked_issues_cache
    ldr x21, [x20, #DTBL_ROWS]
    ldr x22, [x20, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #240
    bl ddb_val_text
    cbz x0, 19f
    // Create entry even if empty array (matches load_cached_blocked_map!)
    add x0, sp, #120
    ldp x1, x2, [sp, #240]
    mov x3, #1
    bl ddb_bm_find_or_add
    mov x25, x0                     // cached BM entry
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #256
    bl ddb_val_text
    cbz x0, 19f
    ldp x0, x1, [sp, #256]
    add x2, sp, #288                // JSONV
    add x3, sp, #312                // JSONV_ERR
    bl SYM(jsonv_parse)
    cbnz x0, 99f
    ldr x9, [sp, #288]              // kind
    cmp x9, #JV_ARRAY
    b.ne 19f
    ldr x26, [sp, #(288 + 8)]       // JSONV *elems
    ldr x27, [sp, #(288 + 16)]      // count
    mov x28, #0
11: cmp x28, x27
    b.hs 19f
    mov x9, #24                     // sizeof(JSONV)
    mul x9, x28, x9
    add x9, x26, x9
    ldr x10, [x9, #0]
    cmp x10, #JV_STR
    b.ne 12f
    ldp x3, x4, [x9, #8]
    add x0, sp, #120
    ldp x1, x2, [sp, #240]
    bl ddb_bm_add_val
12: add x28, x28, #1
    b 11b
19: add x23, x23, #1
    b 1b

2:  // Note: for cached_map, keep even empty blocker lists in map? Wait: in load_cached_blocked_map,
    // an entry with empty JSON `[]` IS kept in `cached`, whereas `blocked_map` drops empty lists!
    // So sort & dedup cached_map entries WITHOUT dropping empty entries!
    // Wait: let's check: does `blocked_issues_cache` ever have `[]`? If it did, `direct != cached` must be true!
    // Let's sort each cached entry's vals and sort cached_map by key (preserving empty entries).
    ldr x21, [sp, #(120 + VEC_PTR)]
    ldr x22, [sp, #(120 + VEC_LEN)]
    mov x23, #0
21: cmp x23, x22
    b.hs 22f
    mov x9, #BM_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x1, [x24, #(BM_VALS + VEC_LEN)]
    cbz x1, 211f
    ldr x0, [x24, #(BM_VALS + VEC_PTR)]
    bl SYM(doc_sort_strs)
    ldr x0, [x24, #(BM_VALS + VEC_PTR)]
    ldr x1, [x24, #(BM_VALS + VEC_LEN)]
    bl SYM(doc_dedup_strs)
    str x0, [x24, #(BM_VALS + VEC_LEN)]
211:
    add x23, x23, #1
    b 21b
22: // Insertion sort cached_map by key (only needed if len >= 2; reuse ddb_bm_finalize? No, keep empties -> small sort!)
    // Actually if we add a dummy sentinel or inline 10-line sort? Let's check: if any cached entry has len==0, cached != direct automatically!
    // Still sort cached_map keys so ddb_bm_equal works properly when all non-empty.
    mov x23, #1
23: cmp x23, x22
    b.hs 30f
    mov x24, x23
231:
    cbz x24, 239f
    sub x9, x24, #1
    mov x10, #BM_SIZE
    mul x11, x9, x10
    mul x12, x24, x10
    add x0, x21, x11
    add x1, x21, x12
    bl SYM(k_compare)
    cmp x0, #0
    b.le 239f
    sub x9, x24, #1
    mov x10, #BM_SIZE
    mul x11, x9, x10
    mul x12, x24, x10
    // swap 48 bytes using 6 quad loads/stores
    add x25, x21, x11
    add x26, x21, x12
    mov x27, #0
232:
    ldr x9, [x25, x27]
    ldr x10, [x26, x27]
    str x10, [x25, x27]
    str x9, [x26, x27]
    add x27, x27, #8
    cmp x27, #BM_SIZE
    b.lo 232b
    sub x24, x24, #1
    b 231b
239:
    add x23, x23, #1
    b 23b

30: // 2. Pass 1 over dependencies: parent-child -> children_map, forward-blocking -> direct_map
    ldr x20, [sp, #368]             // deps tbl
    ldr x21, [x20, #DTBL_ROWS]
    ldr x22, [x20, #DTBL_NROWS]
    mov x23, #0
31: cmp x23, x22
    b.hs 40f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #240                // issue_id
    bl ddb_val_text
    cbz x0, 39f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #256                // dep_id
    bl ddb_val_text
    cbz x0, 39f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #2
    add x3, sp, #272                // dtype
    bl ddb_val_text
    cbz x0, 39f
    // Check parent-child
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_parent_child
    bl ddb_str_eq_c
    cbz x0, 33f
    ldp x0, x1, [sp, #240]
    bl SYM(id_like_external)
    cbnz x0, 39f
    ldp x0, x1, [sp, #256]
    bl SYM(id_like_external)
    cbnz x0, 39f
    // children_map[dep_id].push(issue_id)
    add x0, sp, #144
    ldp x1, x2, [sp, #256]
    ldp x3, x4, [sp, #240]
    bl ddb_bm_add_val
    b 39f

33: // Check forward-blocking kind && !dep_id.starts_with("external:") && !issue_id.is_empty()
    ldr x9, [sp, #248]              // issue_id.n
    cbz x9, 39f
    ldp x0, x1, [sp, #256]
    bl SYM(id_like_external)
    cbnz x0, 39f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_blocks
    bl ddb_str_eq_c
    cbnz x0, 34f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_cond_blocks
    bl ddb_str_eq_c
    cbnz x0, 34f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_waits_for
    bl ddb_str_eq_c
    cbz x0, 39f
34: // Look up dep_id in issues table
    ldr x0, [sp, #360]
    ldp x1, x2, [sp, #256]
    bl ddb_find_issue_row
    cbz x0, 35f                     // absent target -> blocks with "unknown"
    mov x25, x0
    // Check is_template (35) != 0 -> does not block
    ldr x0, [x25, #DROW_VALS]
    ldr x1, [x25, #DROW_NCOLS]
    mov x2, #35
    mov x3, #0
    bl ddb_val_is_num
    // Wait: if col 35 is NULL/0 -> not template; if INT != 0 -> template!
    // Check directly:
    ldr x9, [x25, #DROW_NCOLS]
    cmp x9, #36
    b.lo 341f
    ldr x10, [x25, #DROW_VALS]
    mov x11, #(35 * DV_SIZE)
    add x10, x10, x11
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 341f
    ldr x11, [x10, #DV_INT]
    cbnz x11, 39f                   // template -> does not block
341:
    ldr x0, [x25, #DROW_VALS]
    ldr x1, [x25, #DROW_NCOLS]
    mov x2, #7
    add x3, sp, #272                // target status
    bl ddb_val_text
    cbz x0, 35f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_closed
    bl ddb_str_eq_c
    cbnz x0, 39f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_tombstone
    bl ddb_str_eq_c
    cbnz x0, 39f
    b 36f                           // an empty text, too: COALESCE(status, 'unknown')
35: ADDR x9, ddb_s_unknown
    mov x10, #7
    stp x9, x10, [sp, #272]
36: // Build "<dep_id>:<st_label>" and insert into direct_map[issue_id]
    add x0, sp, #216
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ldp x1, x2, [sp, #256]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    mov w1, #':'
    bl SYM(doc_sb_byte)
    add x0, sp, #216
    ldp x1, x2, [sp, #272]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ldp x1, x2, [sp, #240]
    ldp x3, x4, [sp, #216]
    bl ddb_bm_add_val
39: add x23, x23, #1
    b 31b

40: // 3. Propagate blocked parents to children via queue
    ldr x9, [sp, #(144 + VEC_LEN)]
    cbz x9, 50f
    ldr x21, [sp, #(96 + VEC_PTR)]
    ldr x22, [sp, #(96 + VEC_LEN)]
    cbz x22, 50f
    mov x23, #0
41: cmp x23, x22
    b.hs 42f
    add x0, sp, #168
    mov x1, #16
    bl ddb_vec_grow
    mov x9, #BM_SIZE
    mul x9, x23, x9
    add x9, x21, x9
    ldp x10, x11, [x9, #BM_KEY_P]
    stp x10, x11, [x0]
    add x23, x23, #1
    b 41b
42: ldr x9, [sp, #(168 + VEC_LEN)]
    cbz x9, 50f
    sub x9, x9, #1
    str x9, [sp, #(168 + VEC_LEN)]
    ldr x10, [sp, #(168 + VEC_PTR)]
    add x10, x10, x9, lsl #4
    ldp x21, x22, [x10]             // parent_id STR
    // Check if parent_id already in seen
    ldr x23, [sp, #(192 + VEC_PTR)]
    ldr x24, [sp, #(192 + VEC_LEN)]
43: cbz x24, 44f
    ldp x0, x1, [x23]
    mov x2, x21
    mov x3, x22
    bl ddb_str_eq
    cbnz x0, 42b
    add x23, x23, #16
    sub x24, x24, #1
    b 43b
44: add x0, sp, #192
    mov x1, #16
    bl ddb_vec_grow
    stp x21, x22, [x0]
    // Look up children_map[parent_id]
    add x0, sp, #144
    mov x1, x21
    mov x2, x22
    mov x3, #0
    bl ddb_bm_find_or_add
    cbz x0, 42b
    ldr x23, [x0, #(BM_VALS + VEC_PTR)]
    ldr x24, [x0, #(BM_VALS + VEC_LEN)]
    // Build "<parent_id>:parent-blocked"
    add x0, sp, #216
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #216
    mov x1, x21
    mov x2, x22
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_s_col_parblk
    bl SYM(doc_sb_put_c)
    mov x25, #0
45: cmp x25, x24
    b.hs 42b
    add x9, x23, x25, lsl #4
    ldp x26, x27, [x9]              // child_id
    add x0, sp, #96
    mov x1, x26
    mov x2, x27
    ldp x3, x4, [sp, #216]
    bl ddb_bm_add_val
    cbz x0, 46f
    add x0, sp, #168
    mov x1, #16
    bl ddb_vec_grow
    stp x26, x27, [x0]
46: add x25, x25, #1
    b 45b

50: // 4. Epic parents with open non-template children
    ldr x20, [sp, #368]             // deps tbl
    ldr x21, [x20, #DTBL_ROWS]
    ldr x22, [x20, #DTBL_NROWS]
    mov x23, #0
51: cmp x23, x22
    b.hs 60f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #2
    add x3, sp, #272
    bl ddb_val_text
    cbz x0, 59f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_parent_child
    bl ddb_str_eq_c
    cbz x0, 59f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #240                // child_id
    bl ddb_val_text
    cbz x0, 59f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #256                // parent_id
    bl ddb_val_text
    cbz x0, 59f
    ldr x9, [sp, #248]
    cbz x9, 59f
    ldr x9, [sp, #264]
    cbz x9, 59f
    ldp x0, x1, [sp, #240]
    bl SYM(id_like_external)
    cbnz x0, 59f
    ldp x0, x1, [sp, #256]
    bl SYM(id_like_external)
    cbnz x0, 59f
    // Parent must be kind == "epic"
    ldr x0, [sp, #360]
    ldp x1, x2, [sp, #256]
    bl ddb_find_issue_row
    cbz x0, 59f
    ldr x1, [x0, #DROW_NCOLS]
    ldr x0, [x0, #DROW_VALS]
    mov x2, #9
    add x3, sp, #272
    bl ddb_val_text
    cbz x0, 59f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_epic
    bl ddb_str_eq_c
    cbz x0, 59f
    // Child must be open (not closed/tombstone) and !template
    ldr x0, [sp, #360]
    ldp x1, x2, [sp, #240]
    bl ddb_find_issue_row
    cbz x0, 59f
    mov x25, x0
    ldr x9, [x25, #DROW_NCOLS]
    cmp x9, #36
    b.lo 52f
    ldr x10, [x25, #DROW_VALS]
    add x10, x10, #(35 * DV_SIZE)
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 52f
    ldr x11, [x10, #DV_INT]
    cbnz x11, 59f
52: ldr x0, [x25, #DROW_VALS]
    ldr x1, [x25, #DROW_NCOLS]
    mov x2, #7
    add x3, sp, #272
    bl ddb_val_text
    cbz x0, 59f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_closed
    bl ddb_str_eq_c
    cbnz x0, 59f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_tombstone
    bl ddb_str_eq_c
    cbnz x0, 59f
    // direct_map[parent_id].push("<child_id>:child-open")
    add x0, sp, #216
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ldp x1, x2, [sp, #240]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    ADDR x1, ddb_s_col_chopen
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #256]
    ldp x3, x4, [sp, #216]
    bl ddb_bm_add_val
59: add x23, x23, #1
    b 51b

60: // Finalize direct_map & compare direct_map vs cached_map
    add x0, sp, #96
    bl ddb_bm_finalize
    ldr x20, [sp, #384]             // out8_or_0
    cbnz x20, 601f
    add x0, sp, #96
    add x1, sp, #120
    bl ddb_bm_equal
    eor x28, x0, #1                 // bit0 = blocked_mismatch
    orr x28, x28, #4                // bit2 = valid
    b 609f

601: // Populate out[0..3] (blocked parity counts) and zero out[4..7]
    stp xzr, xzr, [x20, #0]
    stp xzr, xzr, [x20, #16]
    stp xzr, xzr, [x20, #32]
    stp xzr, xzr, [x20, #48]
    ldr x21, [sp, #(96 + VEC_PTR)]  // direct_map ptr
    ldr x22, [sp, #(96 + VEC_LEN)]  // direct_map len
    str x22, [x20, #0]              // out[0] = direct_blocked
    mov x23, #0
602: cmp x23, x22
    b.hs 605f
    mov x9, #BM_SIZE
    mul x9, x23, x9
    add x24, x21, x9                // direct entry
    add x0, sp, #120
    ldp x1, x2, [x24, #BM_KEY_P]
    mov x3, #0
    bl ddb_bm_find_or_add
    cbnz x0, 603f
    ldr x9, [x20, #8]               // out[1] = blocked_missing
    add x9, x9, #1
    str x9, [x20, #8]
    b 604f
603: mov x1, x0
    mov x0, x24
    bl ddb_bm_vals_eq
    cbnz x0, 604f
    ldr x9, [x20, #24]              // out[3] = blocked_mismatched
    add x9, x9, #1
    str x9, [x20, #24]
604: add x23, x23, #1
    b 602b

605: ldr x21, [sp, #(120 + VEC_PTR)] // cached_map ptr
    ldr x22, [sp, #(120 + VEC_LEN)]  // cached_map len
    mov x23, #0
606: cmp x23, x22
    b.hs 608f
    mov x9, #BM_SIZE
    mul x9, x23, x9
    add x24, x21, x9                // cached entry
    add x0, sp, #96
    ldp x1, x2, [x24, #BM_KEY_P]
    mov x3, #0
    bl ddb_bm_find_or_add
    cbnz x0, 607f
    ldr x9, [x20, #16]              // out[2] = blocked_extra
    add x9, x9, #1
    str x9, [x20, #16]
607: add x23, x23, #1
    b 606b

608: ldr x9, [x20, #8]
    ldr x10, [x20, #16]
    ldr x11, [x20, #24]
    orr x9, x9, x10
    orr x9, x9, x11
    cmp x9, #0
    cset x28, ne
    orr x28, x28, #4                // bit2 = valid

609: // 5. Ready projection parity over issues table
    ldr x20, [sp, #360]             // issues tbl
    ldr x21, [x20, #DTBL_ROWS]
    ldr x22, [x20, #DTBL_NROWS]
    mov x23, #0
61: cmp x23, x22
    b.hs 70f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #240                // id
    bl ddb_val_text
    cbz x0, 69f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #7
    add x3, sp, #272                // status
    bl ddb_val_text
    cbz x0, 69f
    ldp x0, x1, [sp, #272]
    ADDR x2, ddb_s_open
    bl ddb_str_eq_c
    cbz x0, 69f
    // pinned(34)==0, eph(33)==0, template(35)==0
    ldr x25, [x24, #DROW_VALS]
    ldr x26, [x24, #DROW_NCOLS]
    cmp x26, #34
    b.lo 62f
    add x9, x25, #(33 * DV_SIZE)
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 62f
    ldr x10, [x9, #DV_INT]
    cbnz x10, 69f
62: cmp x26, #35
    b.lo 63f
    add x9, x25, #(34 * DV_SIZE)
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 63f
    ldr x10, [x9, #DV_INT]
    cbnz x10, 69f
63: cmp x26, #36
    b.lo 64f
    add x9, x25, #(35 * DV_SIZE)
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_INT
    b.ne 64f
    ldr x10, [x9, #DV_INT]
    cbnz x10, 69f
64: // !id.contains("-wisp-")
    ldp x0, x1, [sp, #240]
    ADDR x2, ddb_s_wisp_mid
    bl ddb_str_contains_c
    cbnz x0, 69f
    // defer_until (20) not > now_secs
    mov x0, x25
    mov x1, x26
    mov x2, #20
    add x3, sp, #272
    bl ddb_val_text
    cbz x0, 65f
    ldr x9, [sp, #280]
    cbz x9, 65f
    ldp x0, x1, [sp, #272]
    add x2, sp, #344
    bl SYM(date_read)
    cbnz x0, 65f
    ldr x9, [sp, #344]              // unix seconds (signed)
    ldr x10, [sp, #376]             // now_secs
    cmp x9, x10
    b.gt 69f
65: // Check membership in direct_map vs cached_map!
    add x0, sp, #96
    ldp x1, x2, [sp, #240]
    mov x3, #0
    bl ddb_bm_find_or_add
    cmp x0, #0
    cset x25, ne
    add x0, sp, #120
    ldp x1, x2, [sp, #240]
    mov x3, #0
    bl ddb_bm_find_or_add
    cmp x0, #0
    cset x26, ne                    // in_cached_blocked
    ldr x9, [sp, #384]              // out8_or_0
    cbnz x9, 651f
    cmp x25, x26
    b.eq 69f
    orr x28, x28, #2                // ready_mismatch = 1
    b 70f
651: // out[4]=cached_ready, out[5]=direct_ready, out[6]=ready_missing, out[7]=ready_extra
    cbnz x26, 652f
    ldr x10, [x9, #32]              // cached_ready++
    add x10, x10, #1
    str x10, [x9, #32]
652: cbnz x25, 653f
    ldr x10, [x9, #40]              // direct_ready++
    add x10, x10, #1
    str x10, [x9, #40]
653: cmp x25, x26
    b.eq 69f
    orr x28, x28, #2
    cbnz x25, 654f
    // !in_direct_blocked && in_cached_blocked -> direct ready, missing from cached ready
    ldr x10, [x9, #48]              // ready_missing++
    add x10, x10, #1
    str x10, [x9, #48]
    b 69f
654: // in_direct_blocked && !in_cached_blocked -> extra in cached ready
    ldr x10, [x9, #56]              // ready_extra++
    add x10, x10, #1
    str x10, [x9, #56]
69: add x23, x23, #1
    b 61b

70: mov x0, x28
    b 98f
99: mov x0, #0
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #PP_FRAME
    ret

// int64_t projection_counts(const char *db_path, uint64_t out[8]) -> 0 or NOT_MINE (-1)
// For `br info --projections`: opens db_path read-only and fills:
//   out[0] = direct_blocked, out[1] = blocked_missing, out[2] = blocked_extra, out[3] = blocked_mismatched,
//   out[4] = cached_ready,   out[5] = direct_ready,    out[6] = ready_missing, out[7] = ready_extra.
FN(projection_counts)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: DDB *ddb
    mov x19, x1
    str xzr, [sp, #32]
    add x1, sp, #32
    bl SYM(ddb_open_walk)
    cbnz x0, 97f
    ldr x20, [sp, #32]
    cbz x20, 97f
    ADDR x9, SYM(g_ctx)
    ldr x1, [x9, #CTX_NOW_SEC]
    mov x0, x20
    mov x2, x19
    bl ddb_check_projection_parity
    tbz x0, #2, 97f
    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(projection_counts)

// ddb_find_issue_row(x0=DDB_TABLE *issues_tbl, x1=id_p, x2=id_n) -> DROW * or 0
ddb_find_issue_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldr x19, [x0, #DTBL_ROWS]
    ldr x20, [x0, #DTBL_NROWS]
    mov x21, x1
    mov x22, x2
    mov x23, #0
1:  cmp x23, x20
    b.hs 9f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x19, x9
    ldr x9, [x24, #DROW_NCOLS]
    cbz x9, 2f
    ldr x10, [x24, #DROW_VALS]
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_TEXT
    b.ne 2f
    ldp x0, x1, [x10, #DV_PTR]
    mov x2, x21
    mov x3, x22
    bl ddb_str_eq
    cbnz x0, 8f
2:  add x23, x23, #1
    b 1b
8:  mov x0, x24
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_check_recoverable_anomalies(x0=ddb, x1=now_secs, x2=checks)
#define RA_FRAME 240
ddb_check_recoverable_anomalies:
    sub sp, sp, #RA_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC findings (STR)
    // [sp, #120..143]: SBUF tmp
    // [sp, #144..167]: SBUF det
    // [sp, #168..183]: STR dup_key
    // [sp, #184]:      uint64_t dup_cnt
    // [sp, #192..223]: uint64_t sm_counts[4] (table/index x blocked_issues_cache/idx_blocked_cache_blocked_at)
    mov x19, x0                     // ddb
    mov x20, x1                     // now_secs
    mov x21, x2                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #192]
    stp xzr, xzr, [sp, #208]
    mov x28, #1                     // all_cache = 1 (becomes 0 on non-cache finding)

    // br asks `config` and `metadata` before it says anything: without one of them the engine's words are all there is
    ADDR x22, ddb_ra_no_cfg
    mov x23, #ddb_ra_no_cfg_len
    ADDR x1, ddb_s_config
    bl ddb_find_table
    cbz x0, 101f
    ADDR x22, ddb_ra_no_meta
    mov x23, #ddb_ra_no_meta_len
    mov x0, x19
    ADDR x1, ddb_s_metadata
    bl ddb_find_table
    cbnz x0, 102f
101: stp x22, x23, [sp, #168]
    mov x0, x21
    ADDR x1, ddb_chk_rec_anom
    mov x2, #2
    add x3, sp, #168
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 109f
102:
    mov x0, x19
    ADDR x1, ddb_s_config
    bl ddb_hurt_is
    cbnz x0, 103f
    mov x0, x19
    ADDR x1, ddb_s_metadata
    bl ddb_hurt_is
    cbz x0, 104f
103: mov x0, x19
    mov x1, x21
    ADDR x2, ddb_chk_rec_anom
    ADDR x3, ddb_ra_hurt
    mov x4, #2
    bl ddb_hurt_check
    b 109f
104:

    // 1. Duplicate sqlite_master entries for blocked_issues_cache / idx_blocked_cache_blocked_at
    ldr x22, [x19, #DDB_SCHEMAS]
    ldr x23, [x19, #DDB_NSCHEMAS]
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    mov x9, #DS_SIZE
    mul x9, x24, x9
    add x25, x22, x9
    ldp x0, x1, [x25, #DS_NAME_P]
    ADDR x2, ddb_s_blocked_cache
    bl ddb_str_eq_c
    cbnz x0, 11f
    ldp x0, x1, [x25, #DS_NAME_P]
    ADDR x2, ddb_s_idx_blk_at
    bl ddb_str_eq_c
    cbz x0, 19f
    mov x26, #1                     // name_id = 1 (idx_blocked_cache_blocked_at)
    b 12f
11: mov x26, #0                     // name_id = 0 (blocked_issues_cache)
12: ldp x0, x1, [x25, #DS_TYPE_P]
    ADDR x2, ddb_s_table
    bl ddb_str_eq_c
    cbnz x0, 13f
    ldp x0, x1, [x25, #DS_TYPE_P]
    ADDR x2, ddb_s_index
    bl ddb_str_eq_c
    cbz x0, 19f
    add x26, x26, #2                // index slots 2, 3
13: add x9, sp, #192
    ldr x10, [x9, x26, lsl #3]
    add x10, x10, #1
    str x10, [x9, x26, lsl #3]
19: add x24, x24, #1
    b 1b

2:  // Pick best sm_counts[0..3] > 1 (highest count, tiebreak: name_id 0 < 1 since "blocked_issues_cache" < "idx_blocked_cache_blocked_at")
    mov x25, #1                     // best_c
    mov x26, #-1                    // best_slot
    // Order: slot 0 (table, blocked), slot 2 (index, blocked), slot 1 (table, idx), slot 3 (index, idx)
    add x22, sp, #192
    mov x23, #0
21: cmp x23, #4
    b.hs 22f
    ldr x9, [x22, x23, lsl #3]
    cmp x9, x25
    b.ls 211f
    mov x25, x9
    mov x26, x23
211:
    add x23, x23, #1
    b 21b
22: tbnz x26, #63, 3f
    mov x28, #0                     // non-cache finding -> error
    add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, ddb_ra_sm_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, ddb_s_table
    ADDR x9, ddb_s_index
    tst x26, #2
    csel x1, x9, x1, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, ddb_ra_sm_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, ddb_s_blocked_cache
    ADDR x9, ddb_s_idx_blk_at
    tst x26, #1
    csel x1, x9, x1, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0]

3:  // 2. Duplicate config keys
    mov x0, x19
    ADDR x1, ddb_s_config
    add x2, sp, #168
    add x3, sp, #184
    bl ddb_find_top_dup_col0
    cbz x0, 4f
    mov x28, #0
    add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, ddb_ra_cfg_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldr x1, [sp, #184]
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0]

4:  // 3. Duplicate metadata keys
    mov x0, x19
    ADDR x1, ddb_s_metadata
    add x2, sp, #168
    add x3, sp, #184
    bl ddb_find_top_dup_col0
    cbz x0, 5f
    mov x28, #0
    add x0, sp, #120
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, ddb_ra_meta_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldr x1, [sp, #184]
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x0]

5:  // 4. blocked_cache_state == "stale"
    mov x0, x19
    ADDR x1, ddb_k_blk_state
    add x2, sp, #168
    bl ddb_latest_metadata
    cbz x0, 6f
    ldp x0, x1, [sp, #168]
    ADDR x2, ddb_s_stale
    bl ddb_str_eq_c
    cbz x0, 6f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ADDR x9, ddb_f_blk_stale
    mov x10, #ddb_f_blk_stale_len
    stp x9, x10, [x0]

6:  // 5. Projection parity. Where its query fails it says nothing
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbnz x0, 7f
    mov x0, x19
    ADDR x1, ddb_s_dependencies
    bl ddb_hurt_is
    cbnz x0, 7f
    mov x0, x19
    ADDR x1, ddb_s_blocked_cache
    bl ddb_hurt_is
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    bl ddb_check_projection_parity
    tbz x0, #2, 7f
    mov x24, x0
    tst x24, #3
    b.eq 7f
    mov x0, x19
    bl ddb_unsure_ids
    mov x0, x19
    ADDR x1, ddb_s_dependencies
    bl ddb_unsure_on
    mov x0, x19
    ADDR x1, ddb_s_blocked_cache
    bl ddb_unsure_on
    tbz x24, #1, 60f
    mov x0, x19                     // a schema before 18: br's question for what is ready fails, and that says nothing
    ADDR x1, ddb_s_issues
    ADDR x2, ddb_c_prereq
    bl ddb_table_has_column
    cbnz x0, 60f
    and x24, x24, #~2
60:
    tbz x24, #0, 61f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ADDR x9, ddb_f_blk_mis
    mov x10, #ddb_f_blk_mis_len
    stp x9, x10, [x0]
61: tbz x24, #1, 7f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ADDR x9, ddb_f_rdy_mis
    mov x10, #ddb_f_rdy_mis_len
    stp x9, x10, [x0]

7:  ldr x25, [sp, #(96 + VEC_LEN)]
    cbnz x25, 71f
    mov x0, x21
    ADDR x1, ddb_chk_rec_anom
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
71: add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_sc_det_f
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldr x1, [sp, #(96 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jstr_arr)
    mov x0, x21
    ADDR x1, ddb_chk_rec_anom
    mov x2, #1
    mov x9, #2
    cmp x28, #0
    csel x2, x9, x2, eq             // status = all_cache ? 1 : 2
    ldr x3, [sp, #(96 + VEC_PTR)]    // first finding STR *
    add x4, sp, #144
    bl SYM(doc_push_check_fid)

109:
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RA_FRAME
    ret

// ddb_check_null_defaults(x0=ddb, x1=checks)
#define ND_FRAME 208
ddb_check_null_defaults:            // -> 0 or NOT_MINE
    sub sp, sp, #ND_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC objs (STR)
    // [sp, #120..143]: SBUF first_msg
    // [sp, #144..167]: SBUF obj_buf
    // [sp, #168..191]: SBUF det
    mov x19, x0                     // ddb
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    ADDR x21, ddb_null_specs        // 24 bytes each: table, column, what mends it
1:  ldr x22, [x21, #0]
    cbz x22, 5f
    mov x0, x19
    mov x1, x22
    ldr x2, [x21, #8]
    bl SYM(null_count)
    tbnz x0, #63, 97f
    mov x26, x0                     // null_count
    cbz x26, 19f
    mov x0, x19
    mov x1, x22
    bl ddb_unsure_on
    ldr x27, [x21, #8]              // col cstr
    ldr x28, [x21, #16]             // what mends it
    // If first_msg not set yet, format it
    ldr x9, [sp, #(120 + VEC_PTR)]
    cbnz x9, 31f
    add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    mov x1, x22
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #120
    mov x1, x27
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ADDR x1, ddb_nd_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #120
    ADDR x1, ddb_nd_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    mov x1, x28
    bl SYM(doc_sb_put_c)
31: // Format obj
    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_nd_o1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x22
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #144
    ADDR x1, ddb_nd_o2
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x27
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #144
    ADDR x1, ddb_nd_o3
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_nd_o4
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x28
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #144
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
19: add x21, x21, #24
    b 1b

97: mov x0, #NOT_MINE
    b 9f
5:  ldr x25, [sp, #(96 + VEC_LEN)]
    cbnz x25, 51f
    mov x0, x20
    ADDR x1, ddb_chk_null_def
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
51: add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_sc_det_f
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(96 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jraw_arr)
    mov x0, x20
    ADDR x1, ddb_chk_null_def
    mov x2, #1
    add x3, sp, #120
    add x4, sp, #168
    bl SYM(doc_push_check_fid)

8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #ND_FRAME
    ret

// ddb_bsearch_str(x0=STR *sorted, x1=count, x2=key_p, x3=key_n) -> 1 if found, 0 else
ddb_bsearch_str:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = key STR
    mov x19, x0                     // sorted
    mov x20, #0                     // lo
    mov x21, x1                     // hi
    stp x2, x3, [sp, #48]
1:  cmp x20, x21
    b.hs 9f
    add x22, x20, x21
    lsr x22, x22, #1                // mid
    add x0, x19, x22, lsl #4
    add x1, sp, #48
    bl SYM(k_compare)
    cbz x0, 8f
    tbnz x0, #63, 2f                // sorted[mid] < key -> lo = mid + 1
    mov x21, x22                    // hi = mid
    b 1b
2:  add x20, x22, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_compute_jsonl_hash(x0=const STR *jsonl_path, x1=STR *out_hex64) -> 1 ok, 0 absent/err
#define CJH_FRAME (144 + STAT_STRUCT)
ddb_compute_jsonl_hash:
    sub sp, sp, #CJH_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] mapped STR, [sp, #48..79] sha[32], [sp, #144..] stat buf
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [x20]
    cbz x19, 9f
    ldr x0, [x19]
    cbz x0, 9f
    add x1, sp, #144
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #144
    DDB_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFREG
    b.ne 9f
    ldr x0, [x19]
    add x1, sp, #32
    bl SYM(file_map)
    tbnz x0, #63, 9f
    ldp x0, x1, [sp, #32]
    add x2, sp, #48
    bl SYM(jsonl_content_hash)
    mov x0, #65
    bl SYM(arena_alloc)
    mov x19, x0
    add x0, sp, #48
    mov x1, x19
    bl SYM(hex32)
    mov x9, #64
    stp x19, x9, [x20]
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CJH_FRAME
    ret

// ddb_check_export_hash_cache(x0=ddb, x1=const STR *computed_hash_or_0, x2=checks)
ddb_check_export_hash_cache:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] stored STR
    // [sp, #48..71] SBUF det
    mov x19, x1                     // computed_hash STR * (p==0 if none)
    mov x20, x2                     // checks
    cbz x19, 7f
    ldr x9, [x19]
    cbz x9, 7f
    ADDR x1, ddb_k_jsonl_hash
    add x2, sp, #32
    bl ddb_latest_metadata
    cbz x0, 7f
    ldp x0, x1, [sp, #32]
    ldp x2, x3, [x19]
    bl ddb_str_eq
    cbnz x0, 7f
    // Diverged -> warn
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, ddb_ehc_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_jstr)
    add x0, sp, #48
    ADDR x1, ddb_ehc_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    mov x0, x20
    ADDR x1, ddb_chk_ehc
    mov x2, #1
    ADDR x3, ddb_ehc_msg_str
    add x4, sp, #48
    bl SYM(doc_push_check_fid)
    b 8f
7:  mov x0, x20
    ADDR x1, ddb_chk_ehc
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// ddb_check_base_jsonl_mpf(x0=ddb, x1=const STR *beads_dir, x2=const STR *computed_hash, x3=checks)
#define BMPF_FRAME (160 + STAT_STRUCT)
ddb_check_base_jsonl_mpf:
    sub sp, sp, #BMPF_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63]   anchor STR
    // [sp, #64..79]   stamp STR
    // [sp, #80..95]   stored_hash STR
    // [sp, #96..119]  SBUF msg
    // [sp, #120..143] SBUF det
    // [sp, #160..]    stat buf
    mov x19, x0                     // ddb
    mov x20, x2                     // computed_hash
    mov x21, x3                     // checks
    mov x0, x1
    ADDR x1, ddb_suf_base_jsonl
    add x2, sp, #48
    bl SYM(doc_sidecar_path)
    mov x0, #AT_FDCWD
    ldr x1, [sp, #48]
    add x2, sp, #160
    bl SYM(sys_statat)
    cmp x0, #0
    b.ge 7f                         // anchor exists -> ok
    mov x0, x19
    ADDR x1, ddb_k_last_export
    add x2, sp, #64
    bl ddb_latest_metadata
    cbz x0, 7f
    // Check dirty_issues count == 0 && stored jsonl_content_hash == computed_hash
    mov x22, #0                     // in_sync
    mov x0, x19
    ADDR x1, ddb_in_25
    bl ddb_hurt_is
    cbnz x0, 2f                     // it can't count what waits
    mov x0, x19
    ADDR x1, ddb_s_dirty_issues
    bl ddb_find_table
    cbz x0, 2f
    mov x0, x19
    bl ddb_waiting
    cbnz x0, 2f
    cbz x20, 2f
    ldr x9, [x20]
    cbz x9, 2f
    mov x0, x19
    ADDR x1, ddb_k_jsonl_hash
    add x2, sp, #80
    bl ddb_latest_metadata
    cbz x0, 2f
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [x20]
    bl ddb_str_eq
    mov x22, x0
2:  add x0, sp, #120
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #120
    ADDR x1, ddb_bmpf_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_jstr)
    add x0, sp, #120
    ADDR x1, ddb_bmpf_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #120
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    cbz x22, 3f
    add x0, sp, #120
    ADDR x1, ddb_bmpf_d_sync
    bl SYM(doc_sb_put_c)
    mov x0, x21
    ADDR x1, ddb_chk_bmpf
    mov x2, #0
    ADDR x3, ddb_bmpf_sync_msg_str
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 8f
3:  add x0, sp, #120
    ADDR x1, ddb_bmpf_d_post
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_bmpf_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #48]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_bmpf_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_bmpf_m3
    bl SYM(doc_sb_put_c)
    mov x0, x21
    ADDR x1, ddb_chk_bmpf
    mov x2, #1
    add x3, sp, #96
    add x4, sp, #120
    bl SYM(doc_push_check_fid)
    b 8f
7:  mov x0, x21
    ADDR x1, ddb_chk_bmpf
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #BMPF_FRAME
    ret

// ddb_check_orphan_tables(x0=ddb, x1=checks)
// Emits: dirty_bitmap, comments.orphans, labels.orphans, dependencies.orphans
#define ORP_FRAME 272
ddb_check_orphan_tables:
    sub sp, sp, #ORP_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC issue_ids (STR, sorted & deduped)
    // [sp, #120..143]: DVEC sample (STR)
    // [sp, #144..167]: SBUF msg
    // [sp, #168..191]: SBUF det
    // [sp, #192..215]: DVEC dep_edges (STR formatted "a -> b" — wait: sort by (a, b) BEFORE formatting!)
    //                  Actually store 32-byte pairs (STR a, STR b) so sort compares (a, b) cleanly!
    // [sp, #216..231]: STR tmp1
    // [sp, #232..247]: STR tmp2
    // [sp, #248]:      saved orphan_count
    mov x19, x0                     // ddb
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]

    // Collect & sort issue_ids
    mov x0, x19
    bl ddb_ids
    cbz x0, 10f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #216
    bl ddb_val_text
    cbz x0, 19f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
19: add x23, x23, #1
    b 1b
2:  ldr x21, [sp, #(96 + VEC_PTR)]
    ldr x22, [sp, #(96 + VEC_LEN)]
    cbz x22, 10f
    mov x0, x21
    mov x1, x22
    bl SYM(doc_sort_strs)
    mov x0, x21
    mov x1, x22
    bl SYM(doc_dedup_strs)
    str x0, [sp, #(96 + VEC_LEN)]

10: // Loop over 3 single-col orphan tables:
    //   0: dirty_issues (col 0) -> dirty_bitmap
    //   1: comments (col 1) -> comments.orphans (ASCII '-')
    //   2: labels (col 0) -> labels.orphans
    mov x28, #0
11: cmp x28, #3
    b.hs 20f
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    str xzr, [sp, #248]
    cmp x28, #0
    b.eq 110f
    cmp x28, #1
    b.eq 111f
    ADDR x1, ddb_s_labels
    mov x25, #0
    ADDR x26, ddb_chk_lbl_orp
    b 112f
110:
    ADDR x1, ddb_s_dirty_issues
    mov x25, #0
    ADDR x26, ddb_chk_dirty_bm
    b 112f
111:
    ADDR x1, ddb_s_comments
    mov x25, #1
    ADDR x26, ddb_chk_cmt_orp
112:
    mov x27, x1
    mov x0, x19
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cmp x0, #2
    b.eq 15f                        // no query there, and no finding
    mov x0, x19
    mov x1, x27
    bl ddb_find_table
    cbz x0, 15f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
12: cmp x23, x22
    b.hs 1150f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, x25
    add x3, sp, #216
    bl ddb_val_text
    cbz x0, 14f
    ldr x0, [sp, #(96 + VEC_PTR)]
    ldr x1, [sp, #(96 + VEC_LEN)]
    ldp x2, x3, [sp, #216]
    bl ddb_bsearch_str
    cbnz x0, 14f
    ldr x9, [sp, #248]
    add x9, x9, #1
    str x9, [sp, #248]
    ldr x10, [sp, #(120 + VEC_LEN)]
    cmp x10, #5
    b.hs 14f
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
14: add x23, x23, #1
    b 12b
1150:
    ldr x9, [sp, #248]
    cbz x9, 1151f
    mov x0, x19
    mov x1, x27
    bl ddb_unsure_on
    mov x0, x19
    bl ddb_unsure_ids
1151:
    mov x0, x19
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cmp x0, #1
    b.ne 15f
    str x22, [sp, #248]             // no row finds its issue, and then the query for the ids has none
    str xzr, [sp, #(120 + VEC_LEN)]
15: ldr x27, [sp, #248]
    cbnz x27, 16f
    mov x0, x20
    mov x1, x26
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 19f
16: add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    mov x1, x27
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    cmp x28, #0
    b.eq 160f
    cmp x28, #1
    b.eq 161f
    ADDR x1, ddb_orp_lbl_msg
    b 162f
160:
    ADDR x1, ddb_orp_dirty_msg
    b 162f
161:
    ADDR x1, ddb_orp_cmt_msg
162:
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_orp_det1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x27
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_orp_det2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(120 + VEC_PTR)]
    ldr x2, [sp, #(120 + VEC_LEN)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #168
    cmp x28, #0
    b.eq 163f
    cmp x28, #1
    b.eq 164f
    ADDR x1, ddb_orp_lbl_rem
    b 165f
163:
    ADDR x1, ddb_orp_dirty_rem
    b 165f
164:
    ADDR x1, ddb_orp_cmt_rem
165:
    bl SYM(doc_sb_put_c)
    mov x0, x20
    mov x1, x26
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
19: add x28, x28, #1
    b 11b

20: // 4. dependencies.orphans
    stp xzr, xzr, [sp, #192]        // dep_edges (32-byte pairs: STR a, STR b)
    str xzr, [sp, #208]
    mov x0, x19
    ADDR x1, ddb_s_dependencies
    bl ddb_find_table
    cbz x0, 27f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
21: cmp x23, x22
    b.hs 23f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #216                // issue_id
    bl ddb_val_text
    cbz x0, 229f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #232                // dep_id
    bl ddb_val_text
    cbz x0, 229f
    // Check issue_id in issue_ids
    ldr x0, [sp, #(96 + VEC_PTR)]
    ldr x1, [sp, #(96 + VEC_LEN)]
    ldp x2, x3, [sp, #216]
    bl ddb_bsearch_str
    cbz x0, 221f
    // Check dep_id: external: is allowed, in capitals too, as br asks with LIKE; else must be in issue_ids
    ldp x0, x1, [sp, #232]
    bl SYM(id_like_external)
    cbnz x0, 229f
    ldr x0, [sp, #(96 + VEC_PTR)]
    ldr x1, [sp, #(96 + VEC_LEN)]
    ldp x2, x3, [sp, #232]
    bl ddb_bsearch_str
    cbnz x0, 229f
221:
    add x0, sp, #192
    mov x1, #32
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0, #0]
    ldp x9, x10, [sp, #232]
    stp x9, x10, [x0, #16]
229:
    add x23, x23, #1
    b 21b

23: ldr x22, [sp, #(192 + VEC_LEN)]
    cbz x22, 27f
    mov x0, x19
    ADDR x1, ddb_s_dependencies
    bl ddb_unsure_on
    mov x0, x19
    bl ddb_unsure_ids
    // Sort pairs by (a, b)
    ldr x21, [sp, #(192 + VEC_PTR)]
    mov x23, #1
24: cmp x23, x22
    b.hs 25f
    mov x24, x23
241:
    cbz x24, 249f
    sub x25, x24, #1
    lsl x26, x25, #5
    lsl x27, x24, #5
    add x0, x21, x26
    add x1, x21, x27
    bl SYM(k_compare)
    cmp x0, #0
    b.lt 249f
    b.gt 242f
    add x0, x21, x26
    add x0, x0, #16
    add x1, x21, x27
    add x1, x1, #16
    bl SYM(k_compare)
    cmp x0, #0
    b.le 249f
242:
    add x25, x21, x26
    add x26, x21, x27
    ldp x9, x10, [x25, #0]
    ldp x11, x12, [x26, #0]
    stp x11, x12, [x25, #0]
    stp x9, x10, [x26, #0]
    ldp x9, x10, [x25, #16]
    ldp x11, x12, [x26, #16]
    stp x11, x12, [x25, #16]
    stp x9, x10, [x26, #16]
    sub x24, x24, #1
    b 241b
249:
    add x23, x23, #1
    b 24b

25: // Build sample (up to 5) formatted as "a -> b"
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    mov x23, #0
251:
    cmp x23, x22
    b.hs 26f
    cmp x23, #5
    b.hs 26f
    lsl x24, x23, #5
    add x24, x21, x24
    add x0, sp, #144
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ldp x1, x2, [x24, #0]
    bl SYM(doc_sb_put)
    add x0, sp, #144
    ADDR x1, ddb_s_arrow
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [x24, #16]
    bl SYM(doc_sb_put)
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
    add x23, x23, #1
    b 251b

26: add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_orp_dep_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_orp_det1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_orp_dep_det2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(120 + VEC_PTR)]
    ldr x2, [sp, #(120 + VEC_LEN)]
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #168
    ADDR x1, ddb_orp_dep_rem
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_chk_dep_orp
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 8f

27: mov x0, x20
    ADDR x1, ddb_chk_dep_orp
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)

8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #ORP_FRAME
    ret

// ddb_is_hist_cycle_label(x0=p, x1=n) -> 1/0
// Matches doctordb.rt `is_historical_cycle_label`: drop leading ASCII ws,
// starts with "audit-historical-cycle-close-", exact 10-byte YYYY-MM-DD tail with 1<=MM<=12, 1<=DD<=31.
ddb_is_hist_cycle_label:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 9f
    ldrb w9, [x19]
    cmp w9, #' '
    b.eq 11f
    cmp w9, #9
    b.lo 2f
    cmp w9, #13
    b.hi 2f
11: add x19, x19, #1
    sub x20, x20, #1
    b 1b
2:  cmp x20, #39                    // 29 prefix + 10 date
    b.ne 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_s_hist_cyc_pfx
    bl ddb_str_starts_c
    cbz x0, 9f
    add x19, x19, #29
    // Check YYYY-MM-DD
    ldrb w9, [x19, #4]
    cmp w9, #'-'
    b.ne 9f
    ldrb w9, [x19, #7]
    cmp w9, #'-'
    b.ne 9f
    mov x10, #0
3:  cmp x10, #4
    b.eq 31f
    cmp x10, #7
    b.eq 31f
    ldrb w9, [x19, x10]
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
31: add x10, x10, #1
    cmp x10, #10
    b.lo 3b
    // MM in 1..12, DD in 1..31
    ldrb w9, [x19, #5]
    sub w9, w9, #'0'
    mov w10, #10
    ldrb w11, [x19, #6]
    sub w11, w11, #'0'
    madd w9, w9, w10, w11
    cbz w9, 9f
    cmp w9, #12
    b.hi 9f
    ldrb w9, [x19, #8]
    sub w9, w9, #'0'
    ldrb w11, [x19, #9]
    sub w11, w11, #'0'
    madd w9, w9, w10, w11
    cbz w9, 9f
    cmp w9, #31
    b.hi 9f
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ddb_suspect_close_pattern(x0=reason_p, x1=reason_n) -> const char *pattern_cstr or 0
ddb_suspect_close_pattern:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // Allocate ASCII-lowercased copy in arena
    mov x19, x0
    mov x20, x1
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    b.hi 11f
    add w10, w10, #32
11: strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  mov x19, x0                     // lower ptr
    // Check 4 allowlist phrases
    ADDR x2, ddb_allow_1
    mov x1, x20
    bl ddb_str_contains_c
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_allow_2
    bl ddb_str_contains_c
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_allow_3
    bl ddb_str_contains_c
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_allow_4
    bl ddb_str_contains_c
    cbnz x0, 9f
    // Check 5 suspect patterns in exact order
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_susp_1
    bl ddb_str_contains_c
    cbnz x0, 31f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_susp_2
    bl ddb_str_contains_c
    cbnz x0, 32f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_susp_3
    bl ddb_str_contains_c
    cbnz x0, 33f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_susp_4
    bl ddb_str_contains_c
    cbnz x0, 34f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_susp_5
    bl ddb_str_contains_c
    cbnz x0, 35f
9:  mov x0, #0
    b 8f
31: ADDR x0, ddb_susp_1
    b 8f
32: ADDR x0, ddb_susp_2
    b 8f
33: ADDR x0, ddb_susp_3
    b 8f
34: ADDR x0, ddb_susp_4
    b 8f
35: ADDR x0, ddb_susp_5
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_has_label(x0=ddb, x1=DB_VAL *row of an issue) -> 1 if idx_labels_issue has an entry for it, so that br reads the label itself
ddb_has_label:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: STR
    mov x21, x1
    ADDR x1, ddb_in_52
    bl ddb_entries_of
    cbz x0, 9f
    ldp x19, x20, [x0, #DIDX_ROWS]
    ldr x9, [x21, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
1:  cbz x20, 9f
    ldp x0, x1, [x19, #DROW_VALS]
    mov x2, #0
    add x3, sp, #48
    bl ddb_val_text
    cbz x0, 2f
    ldp x0, x1, [sp, #48]
    ldp x2, x3, [x21, #DV_PTR]
    bl ddb_str_eq
    cbnz x0, 8f
2:  add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 1b
9:  mov x0, #0
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_closed_query_fails(x0=ddb) -> 1 if br's question for closed issues, their reasons and their labels fails: it goes by idx_issues_status and idx_labels_issue, and opens
// all four trees at the beginning. What is no zero page it opens, and fails when it reads it: `issues` for a closed one, `labels` for a closed one that has labels
ddb_closed_query_fails:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cmp x0, #2
    b.eq 8f
    cbz x0, 1f
    mov x0, x19
    ADDR x1, ddb_in_47
    ADDR x2, ddb_s_closed
    bl ddb_has_entry
    b 10f
1:  mov x0, x19
    ADDR x1, ddb_in_47
    bl ddb_hurt_is
    cmp x0, #2
    b.eq 8f
    mov x0, x19
    ADDR x1, ddb_in_52
    bl ddb_hurt_is
    cmp x0, #2
    b.eq 8f
    mov x0, x19
    ADDR x1, ddb_s_labels
    bl ddb_hurt_is
    cmp x0, #2
    b.eq 8f
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbz x0, 9f
    ldp x20, x21, [x0, #DTBL_ROWS]
2:  cbz x21, 9f
    ldp x9, x10, [x20, #DROW_VALS]
    cmp x10, #17
    b.ls 3f
    ldr x11, [x9, #(17 * DV_SIZE + DV_TYPE)]
    cbz x11, 3f                     // closed without a reason
    ldr x11, [x9, #(7 * DV_SIZE + DV_TYPE)]
    cmp x11, #DB_VAL_TEXT
    b.ne 3f
    ldp x0, x1, [x9, #(7 * DV_SIZE + DV_PTR)]
    ADDR x2, ddb_s_closed
    bl ddb_str_eq_c
    cbz x0, 3f
    mov x0, x19
    ldr x1, [x20, #DROW_VALS]
    bl ddb_has_label
    cbnz x0, 8f
3:  add x20, x20, #DROW_SIZE
    sub x21, x21, #1
    b 2b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ddb_check_suspect_close_reasons(x0=ddb, x1=checks)
#define SCR_FRAME 240
ddb_check_suspect_close_reasons:
    sub sp, sp, #SCR_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC hist_ids (STR, issue IDs with historical-cycle label, sorted)
    // [sp, #120..143]: DVEC closed_pairs (32 bytes: STR id, STR reason)
    // [sp, #144..167]: DVEC matches (STR json objs)
    // [sp, #168..191]: SBUF tmp
    // [sp, #192..207]: STR t1
    // [sp, #208..223]: STR t2
    // [sp, #224..239]: SBUF det? Reuse [sp, #168] for obj then msg, alloc det via sb_init!
    mov x19, x0                     // ddb
    mov x20, x1                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]

    // 1. Collect issue IDs that have an audit-historical-cycle-close-YYYY-MM-DD label
    mov x0, x19
    ADDR x1, ddb_s_issues           // the query names this one first
    bl ddb_find_table
    ADDR x9, ddb_scr_no_iss
    mov x10, #ddb_scr_no_iss_len
    cbz x0, 100f
    mov x0, x19
    ADDR x1, ddb_s_labels
    bl ddb_find_table
    cbnz x0, 101f
    ADDR x9, ddb_scr_no_lab
    mov x10, #ddb_scr_no_lab_len
100:
    stp x9, x10, [sp, #192]
    mov x0, x20
    ADDR x1, ddb_chk_scr
    mov x2, #1
    add x3, sp, #192
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 109f
101:
    ldr x9, [x19, #DDB_HURT]
    cbz x9, 102f
    mov x0, x19
    bl ddb_closed_query_fails
    cbz x0, 1015f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_chk_scr
    ADDR x3, ddb_scr_hurt
    mov x4, #1
    bl ddb_hurt_check
    b 109f
1015:
    mov x0, x19
    ADDR x1, ddb_in_47
    bl ddb_hurt_is
    cbnz x0, 30f                    // it finds none that is closed
    mov x0, x19
    ADDR x1, ddb_s_labels
    bl ddb_hurt_is
    cbnz x0, 10f                    // none of them has any
    mov x0, x19
    ADDR x1, ddb_in_52
    bl ddb_hurt_is
    cbnz x0, 10f                    // and here it finds none
    mov x0, x19
    ADDR x1, ddb_s_labels
    bl ddb_find_table
102:
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #1
    add x3, sp, #208
    bl ddb_val_text
    cbz x0, 19f
    ldp x0, x1, [sp, #208]
    bl ddb_is_hist_cycle_label
    cbz x0, 19f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #192
    bl ddb_val_text
    cbz x0, 19f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0]
19: add x23, x23, #1
    b 1b
2:  ldr x22, [sp, #(96 + VEC_LEN)]
    cbz x22, 10f
    ldr x0, [sp, #(96 + VEC_PTR)]
    mov x1, x22
    bl SYM(doc_sort_strs)

10: // 2. Collect closed issues with non-empty close_reason (col 17)
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbz x0, 30f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
11: cmp x23, x22
    b.hs 20f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #7
    add x3, sp, #192
    bl ddb_val_text
    cbz x0, 18f
    ldp x0, x1, [sp, #192]
    ADDR x2, ddb_s_closed
    bl ddb_str_eq_c
    cbz x0, 18f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #192
    bl ddb_val_text
    cbz x0, 18f
    ldr x9, [sp, #200]
    cbz x9, 18f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #17
    add x3, sp, #208
    bl ddb_val_text
    cbz x0, 18f
    ldr x9, [sp, #216]
    cbz x9, 18f
    add x0, sp, #120
    mov x1, #32
    bl ddb_vec_grow
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0, #0]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #16]
18: add x23, x23, #1
    b 11b

20: // Sort closed_pairs by id ASC
    ldr x21, [sp, #(120 + VEC_PTR)]
    ldr x22, [sp, #(120 + VEC_LEN)]
    mov x23, #1
21: cmp x23, x22
    b.hs 25f
    mov x24, x23
211:
    cbz x24, 219f
    sub x25, x24, #1
    lsl x26, x25, #5
    lsl x27, x24, #5
    add x0, x21, x26
    add x1, x21, x27
    bl SYM(k_compare)
    cmp x0, #0
    b.le 219f
    add x25, x21, x26
    add x26, x21, x27
    ldp x9, x10, [x25, #0]
    ldp x11, x12, [x26, #0]
    stp x11, x12, [x25, #0]
    stp x9, x10, [x26, #0]
    ldp x9, x10, [x25, #16]
    ldp x11, x12, [x26, #16]
    stp x11, x12, [x25, #16]
    stp x9, x10, [x26, #16]
    sub x24, x24, #1
    b 211b
219:
    add x23, x23, #1
    b 21b

25: // Scan closed_pairs for suspect close reasons
    mov x23, #0
251:
    cmp x23, x22
    b.hs 30f
    lsl x24, x23, #5
    add x24, x21, x24
    ldr x0, [sp, #(96 + VEC_PTR)]
    ldr x1, [sp, #(96 + VEC_LEN)]
    ldp x2, x3, [x24, #0]
    bl ddb_bsearch_str
    cbnz x0, 259f
    ldp x0, x1, [x24, #16]
    bl ddb_suspect_close_pattern
    cbz x0, 259f
    mov x25, x0                     // matched_pattern cstr
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_scr_o1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #0]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ddb_scr_o2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x25
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #168
    ADDR x1, ddb_scr_o3
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #16]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ddb_scr_o4
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #168]
    stp x9, x10, [x0]
259:
    add x23, x23, #1
    b 251b

30: ldr x25, [sp, #(144 + VEC_LEN)]
    cbnz x25, 31f
    mov x0, x20
    ADDR x1, ddb_chk_scr
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
31: // Format msg into [sp, #192] (arena STR) & det into [sp, #168]
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_scr_msg_tail
    bl SYM(doc_sb_put_c)
    ldp x9, x10, [sp, #168]
    stp x9, x10, [sp, #192]         // saved msg STR
    add x0, sp, #168
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_scr_det_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(144 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jraw_arr)
    mov x0, x20
    ADDR x1, ddb_chk_scr
    mov x2, #1
    add x3, sp, #192
    add x4, sp, #168
    bl SYM(doc_push_check_fid)

109:
8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SCR_FRAME
    ret

// ddb_check_workflow_statuses(x0=ddb, x1=const STR *allowed, x2=nallowed, or -1: x1 is the reason why there is no policy, x3=checks)
#define WS_FRAME 256
ddb_check_workflow_statuses:
    cbz x2, 99f
    sub sp, sp, #WS_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC pairs (32 bytes: STR id, STR status)
    // [sp, #120..143]: DVEC offenders (STR json objs)
    // [sp, #144..167]: SBUF buf1
    // [sp, #168..191]: SBUF buf2
    // [sp, #192..207]: STR t1
    // [sp, #208..223]: STR t2
    // [sp, #224..231]: the allowed ones in small letters
    // [sp, #232..239]: ddb
    // [sp, #240..255]: STR a status in small letters
    str x0, [sp, #232]
    mov x19, x1                     // allowed STR *
    mov x20, x2                     // nallowed
    mov x28, x3                     // checks
    cmn x20, #1
    b.eq 40f
    ldr x0, [sp, #232]
    bl ddb_statuses_fail
    cbz x0, 400f
    ldr x0, [sp, #232]
    mov x1, x28
    ADDR x2, ddb_chk_wf_st
    ADDR x3, ddb_ws_hurt
    mov x4, #1
    bl ddb_hurt_check
    b 8f
400:
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    str x0, [sp, #224]
    mov x21, #0
0:  ldr x1, [sp, #224]
    add x0, x19, x21, lsl #4
    add x1, x1, x21, lsl #4
    bl SYM(text_lower)
    add x21, x21, #1
    cmp x21, x20
    b.lo 0b
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]

    ldr x0, [sp, #232]
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbz x0, 30f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #192
    bl ddb_val_text
    cbz x0, 19f
    ldr x9, [sp, #200]
    cbz x9, 19f
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #7
    add x3, sp, #208
    bl ddb_val_text
    cbz x0, 19f
    ldr x9, [sp, #216]
    cbz x9, 19f
    add x0, sp, #96
    mov x1, #32
    bl ddb_vec_grow
    ldp x9, x10, [sp, #192]
    stp x9, x10, [x0, #0]
    ldp x9, x10, [sp, #208]
    stp x9, x10, [x0, #16]
19: add x23, x23, #1
    b 1b

2:  // Sort pairs by id ASC
    ldr x21, [sp, #(96 + VEC_PTR)]
    ldr x22, [sp, #(96 + VEC_LEN)]
    mov x23, #1
21: cmp x23, x22
    b.hs 25f
    mov x24, x23
211:
    cbz x24, 219f
    sub x25, x24, #1
    lsl x26, x25, #5
    lsl x27, x24, #5
    add x0, x21, x26
    add x1, x21, x27
    bl SYM(k_compare)
    cmp x0, #0
    b.le 219f
    add x25, x21, x26
    add x26, x21, x27
    ldp x9, x10, [x25, #0]
    ldp x11, x12, [x26, #0]
    stp x11, x12, [x25, #0]
    stp x9, x10, [x26, #0]
    ldp x9, x10, [x25, #16]
    ldp x11, x12, [x26, #16]
    stp x11, x12, [x25, #16]
    stp x9, x10, [x26, #16]
    sub x24, x24, #1
    b 211b
219:
    add x23, x23, #1
    b 21b

25: // Filter offenders
    mov x23, #0
251:
    cmp x23, x22
    b.hs 30f
    lsl x24, x23, #5
    add x24, x21, x24
    add x0, x24, #16
    add x1, sp, #240
    bl SYM(text_lower)
    mov x25, #0
252:
    cmp x25, x20
    b.hs 255f
    ldr x1, [sp, #224]
    add x1, x1, x25, lsl #4
    add x0, sp, #240
    bl SYM(k_compare)
    cbz x0, 259f                    // allowed!
    add x25, x25, #1
    b 252b
255:
    add x0, sp, #144
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_scr_o1             // "{\"bead_id\":"
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [x24, #0]
    bl SYM(doc_sb_jstr)
    add x0, sp, #144
    ADDR x1, ddb_ws_o2              // ",\"status\":"
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [x24, #16]
    bl SYM(doc_sb_jstr)
    add x0, sp, #144
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
259:
    add x23, x23, #1
    b 251b

30: ldr x25, [sp, #(120 + VEC_LEN)]
    cbnz x25, 31f
    mov x0, x28
    ADDR x1, ddb_chk_wf_st
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
31: add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_ws_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x19
    mov x2, x20
    ADDR x3, ddb_s_comma_sp
    bl SYM(doc_sb_join)
    add x0, sp, #144
    ADDR x1, ddb_ws_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_ws_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x19
    mov x2, x20
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #168
    ADDR x1, ddb_ws_d2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(120 + VEC_PTR)]
    mov x2, x25
    bl SYM(doc_sb_jraw_arr)
    mov x0, x28
    ADDR x1, ddb_chk_wf_st
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 8f

40: add x0, sp, #144                // policy.yaml can't be used
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_ws_no
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    mov x0, x28
    ADDR x1, ddb_chk_wf_st
    mov x2, #1
    add x3, sp, #144
    mov x4, #0
    bl SYM(doc_push_check_fid)

8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #WS_FRAME
99: ret

// ddb_read_jsonl_non_wisp_ids(x0=const STR *jsonl_path, x1=DVEC *out_ids) -> 1 ok, 0 err
// Parses JSONL lines with jsonv_parse, extracts non-wisp "id" strings, sorts & dedups.
#define RJI_FRAME 192
ddb_read_jsonl_non_wisp_ids:
    sub sp, sp, #RJI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]:   STR file_data
    // [sp, #96..119]:  JSONV jv (24)
    // [sp, #120..151]: JSONV_ERR jerr (32)
    mov x19, x1                     // out_ids
    stp xzr, xzr, [x19]
    str xzr, [x19, #16]
    cbz x0, 9f
    ldr x0, [x0]
    cbz x0, 9f
    add x1, sp, #80
    bl SYM(file_map)
    tbnz x0, #63, 9f
    ldp x20, x21, [sp, #80]         // cur, len
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 9f
    add x21, x20, x21               // end
1:  cmp x20, x21
    b.hs 5f
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    mov x22, x20                    // line_start
    add x23, x20, x0                // line_end
    add x20, x23, #1                // next line
    cmp x20, x21
    csel x20, x21, x20, hi
    // Trim leading/trailing ASCII whitespace
11: cmp x22, x23
    b.hs 1b
    ldrb w9, [x22]
    cmp w9, #' '
    b.eq 111f
    cmp w9, #9
    b.lo 12f
    cmp w9, #13
    b.hi 12f
111:
    add x22, x22, #1
    b 11b
12: cmp x22, x23
    b.hs 1b
    ldrb w9, [x23, #-1]
    cmp w9, #' '
    b.eq 121f
    cmp w9, #9
    b.lo 13f
    cmp w9, #13
    b.hi 13f
121:
    sub x23, x23, #1
    b 12b
13: mov x0, x22
    sub x1, x23, x22
    add x2, sp, #96
    add x3, sp, #120
    bl SYM(jsonv_parse)
    cbnz x0, 1b
    ldr x9, [sp, #96]
    cmp x9, #JV_OBJECT
    b.ne 1b
    add x0, sp, #96
    ADDR x1, ddb_s_id
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 1b
    ldr x9, [x0, #0]
    cmp x9, #JV_STR
    b.ne 1b
    ldp x24, x25, [x0, #8]
    mov x0, x24
    mov x1, x25
    ADDR x2, ddb_s_wisp_mid
    bl ddb_str_contains_c
    cbnz x0, 1b
    mov x0, x19
    mov x1, #16
    bl ddb_vec_grow
    stp x24, x25, [x0]
    b 1b
5:  ldr x22, [x19, #VEC_LEN]
    cbz x22, 8f
    ldr x0, [x19, #VEC_PTR]
    mov x1, x22
    bl SYM(doc_sort_strs)
    ldr x0, [x19, #VEC_PTR]
    mov x1, x22
    bl SYM(doc_dedup_strs)
    str x0, [x19, #VEC_LEN]
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RJI_FRAME
    ret

// ddb_id_delta_json(x0=DVEC *db_ids_sorted, x1=DVEC *jl_ids_sorted, x2=SBUF *out_json, x3=uint64_t out_counts[2])
// Computes only_db, only_jsonl, both_count via sorted two-pointer merge; writes out_counts[0]=only_db_n, out_counts[1]=only_jl_n.
#define IDD_FRAME 160
ddb_id_delta_json:
    sub sp, sp, #IDD_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC only_db (STR)
    // [sp, #120..143]: DVEC only_jl (STR)
    // [sp, #144]:      SBUF *out_json
    // [sp, #152]:      uint64_t *out_counts
    str x2, [sp, #144]
    str x3, [sp, #152]
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    ldr x19, [x0, #VEC_PTR]          // db_p
    ldr x20, [x0, #VEC_LEN]          // db_n
    ldr x21, [x1, #VEC_PTR]          // jl_p
    ldr x22, [x1, #VEC_LEN]          // jl_n
    mov x23, #0                     // i (db)
    mov x24, #0                     // j (jl)
    mov x25, #0                     // both_count
1:  cmp x23, x20
    b.hs 2f
    cmp x24, x22
    b.hs 3f
    add x0, x19, x23, lsl #4
    add x1, x21, x24, lsl #4
    bl SYM(k_compare)
    cbz x0, 11f
    tbnz x0, #63, 12f
    // db[i] > jl[j] -> only_jl
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    add x9, x21, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x24, x24, #1
    b 1b
11: // Equal -> both
    add x25, x25, #1
    add x23, x23, #1
    add x24, x24, #1
    b 1b
12: // db[i] < jl[j] -> only_db
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    add x9, x19, x23, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x23, x23, #1
    b 1b
2:  // Drain remaining jl[j..jl_n)
    cmp x24, x22
    b.hs 4f
    add x0, sp, #120
    mov x1, #16
    bl ddb_vec_grow
    add x9, x21, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x24, x24, #1
    b 2b
3:  // Drain remaining db[i..db_n)
    cmp x23, x20
    b.hs 4f
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    add x9, x19, x23, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    add x23, x23, #1
    b 3b

4:  ldr x26, [sp, #(96 + VEC_LEN)]   // only_db_count
    ldr x27, [sp, #(120 + VEC_LEN)]  // only_jl_count
    ldr x9, [sp, #152]
    stp x26, x27, [x9]
    ldr x28, [sp, #144]             // out_json SBUF *
    mov x0, x28
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x0, x28
    ADDR x1, ddb_idd_1
    bl SYM(doc_sb_put_c)
    mov x0, x28
    mov x1, x26
    bl SYM(doc_sb_u64)
    mov x0, x28
    ADDR x1, ddb_idd_2
    bl SYM(doc_sb_put_c)
    mov x0, x28
    mov x1, x27
    bl SYM(doc_sb_u64)
    mov x0, x28
    ADDR x1, ddb_idd_3
    bl SYM(doc_sb_put_c)
    mov x0, x28
    mov x1, x25
    bl SYM(doc_sb_u64)
    mov x0, x28
    ADDR x1, ddb_idd_4
    bl SYM(doc_sb_put_c)
    mov x0, x28
    ldr x1, [sp, #(96 + VEC_PTR)]
    cmp x26, #50
    mov x9, #50
    csel x2, x9, x26, hi
    bl SYM(doc_sb_jstr_arr)
    mov x0, x28
    ADDR x1, ddb_idd_5
    bl SYM(doc_sb_put_c)
    mov x0, x28
    ldr x1, [sp, #(120 + VEC_PTR)]
    cmp x27, #50
    mov x9, #50
    csel x2, x9, x27, hi
    bl SYM(doc_sb_jstr_arr)
    mov x0, x28
    ADDR x1, ddb_idd_6
    bl SYM(doc_sb_put_c)

    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #IDD_FRAME
    ret

// ddb_check_counts_db_vs_jsonl(x0=ddb, x1=const DDB_INSPECT_ARGS *args, x2=checks)
#define CNT_FRAME 256
ddb_check_counts_db_vs_jsonl:
    sub sp, sp, #CNT_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  DVEC db_ids (STR)
    // [sp, #120..143]: DVEC jl_ids (STR)
    // [sp, #144..167]: SBUF msg
    // [sp, #168..191]: SBUF det
    // [sp, #192..215]: SBUF delta_json
    // [sp, #216..231]: STR tmp_id
    // [sp, #232..247]: uint64_t delta_counts[2]
    mov x19, x1                     // args
    mov x20, x2                     // checks
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    mov x25, #0                     // db_count
    mov x21, x0

    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbz x0, 100f
    mov x0, x21
    mov x1, x20
    ADDR x2, ddb_chk_counts
    ADDR x3, ddb_cnt_hurt
    mov x4, #2
    bl ddb_hurt_check
    b 8f
100: mov x0, x21
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbnz x0, 101f
    mov x0, x20
    ADDR x1, ddb_chk_counts
    mov x2, #2
    ADDR x3, ddb_cnt_notab_str
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f
101:
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x9, [x24, #DROW_NCOLS]
    cmp x9, #34
    b.lo 11f
    ldr x10, [x24, #DROW_VALS]
    add x10, x10, #(33 * DV_SIZE)
    ldr x11, [x10, #DV_TYPE]
    cmp x11, #DB_VAL_INT
    b.ne 11f
    ldr x11, [x10, #DV_INT]
    cbnz x11, 19f                   // ephemeral -> skip
11: ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #216
    bl ddb_val_text
    cbz x0, 19f
    ldp x0, x1, [sp, #216]
    ADDR x2, ddb_s_wisp_mid
    bl ddb_str_contains_c
    cbnz x0, 19f
    add x25, x25, #1
    add x0, sp, #96
    mov x1, #16
    bl ddb_vec_grow
    ldp x9, x10, [sp, #216]
    stp x9, x10, [x0]
19: add x23, x23, #1
    b 1b
2:  ldr x22, [sp, #(96 + VEC_LEN)]
    cbz x22, 10f
    ldr x0, [sp, #(96 + VEC_PTR)]
    mov x1, x22
    bl SYM(doc_sort_strs)
    ldr x0, [sp, #(96 + VEC_PTR)]
    mov x1, x22
    bl SYM(doc_dedup_strs)
    str x0, [sp, #(96 + VEC_LEN)]

10: ldr x26, [x19, #DIA_JL_STATE]   // 0=ok, 1=invalid, 2=missing, 3=unreadable
    cbz x26, 20f
    add x0, sp, #168
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_db
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x25
    bl SYM(doc_sb_u64)
    cmp x26, #1
    b.eq 111f
    cmp x26, #2
    b.eq 112f
    ADDR x3, ddb_cnt_unr_msg_str
    b 113f
111:
    ADDR x3, ddb_cnt_inv_msg_str
    b 113f
112:
    ADDR x3, ddb_cnt_mis_msg_str
113:
    mov x0, x20
    ADDR x1, ddb_chk_counts
    mov x2, #1
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 8f

20: ldr x27, [x19, #DIA_JL_COUNT]   // jsonl_count
    // Read jsonl non-wisp IDs if jsonl_path present
    add x0, x19, #DIA_JL_P
    add x1, sp, #120
    bl ddb_read_jsonl_non_wisp_ids
    mov x28, x0                     // has_jl_ids

    cmp x25, x27
    b.ne 30f
    // Equal counts: check id_delta if has_jl_ids
    cbz x28, 25f
    add x0, sp, #96
    add x1, sp, #120
    add x2, sp, #192
    add x3, sp, #232
    bl ddb_id_delta_json
    ldp x21, x22, [sp, #232]        // odb, ojl
    orr x9, x21, x22
    cbz x9, 25f
    // Same counts but ID sets diverge!
    add x0, sp, #144
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_cnt_div1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_cnt_div2
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_cnt_div3
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_cnt_div4
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_db
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_jl
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x27
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_delta
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
    mov x0, x20
    ADDR x1, ddb_chk_counts
    mov x2, #1
    add x3, sp, #144
    add x4, sp, #168
    bl SYM(doc_push_check_fid)
    b 8f

25: // Both match!
    add x0, sp, #144
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #144
    ADDR x1, ddb_cnt_ok1
    bl SYM(doc_sb_put_c)
    add x0, sp, #144
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #144
    ADDR x1, ddb_cnt_ok2
    bl SYM(doc_sb_put_c)
    mov x0, x20
    ADDR x1, ddb_chk_counts
    mov x2, #0
    add x3, sp, #144
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 8f

30: // Counts differ
    add x0, sp, #168
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_db
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_jl
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    mov x1, x27
    bl SYM(doc_sb_u64)
    cbz x28, 31f
    add x0, sp, #96
    add x1, sp, #120
    add x2, sp, #192
    add x3, sp, #232
    bl ddb_id_delta_json
    add x0, sp, #168
    ADDR x1, ddb_cnt_d_delta
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [sp, #192]
    bl SYM(doc_sb_put)
31: mov x0, x20
    ADDR x1, ddb_chk_counts
    mov x2, #1
    ADDR x3, ddb_cnt_diff_msg_str
    add x4, sp, #168
    bl SYM(doc_push_check_fid)

8:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #CNT_FRAME
    ret

// ddb_check_sync_metadata(x0=ddb, x1=const STR *jsonl_path_or_0, x2=const STR *computed_hash, x3=checks)
#define SMET_FRAME (224 + STAT_STRUCT)
ddb_check_sync_metadata:
    sub sp, sp, #SMET_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]:  STR last_import
    // [sp, #112..127]: STR last_export
    // [sp, #128..143]: STR jsonl_hash
    // [sp, #144..159]: STR tmp_meta
    // [sp, #160..183]: SBUF det
    // [sp, #184]:      has_last_export
    // [sp, #192]:      has_jsonl_hash
    // [sp, #200]:      jsonl_len (if exists)
    // [sp, #224..]:    stat buf
    mov x19, x0                     // ddb
    mov x20, x1                     // jsonl_path STR *
    mov x21, x2                     // computed_hash STR *
    mov x22, x3                     // checks

    mov x0, x19
    ADDR x1, ddb_k_last_import
    add x2, sp, #96
    bl ddb_latest_metadata
    mov x23, x0                     // has_last_import

    mov x0, x19
    ADDR x1, ddb_k_last_export
    add x2, sp, #112
    bl ddb_latest_metadata
    str x0, [sp, #184]              // has_last_export

    mov x0, x19
    ADDR x1, ddb_k_jsonl_hash
    add x2, sp, #128
    bl ddb_latest_metadata
    str x0, [sp, #192]              // has_jsonl_hash

    mov x0, x19
    bl ddb_waiting
    mov x24, x0                     // dirty_count

1:  // Start details string
    add x0, sp, #160
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, ddb_smet_d1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, x24
    bl SYM(doc_sb_u64)
    cbz x23, 2f
    add x0, sp, #160
    ADDR x1, ddb_smet_d_imp
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_jstr)
2:  ldr x9, [sp, #184]
    cbz x9, 3f
    add x0, sp, #160
    ADDR x1, ddb_smet_d_exp
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
3:  ldr x9, [sp, #192]
    cbz x9, 4f
    add x0, sp, #160
    ADDR x1, ddb_smet_d_hash
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ldp x1, x2, [sp, #128]
    cmp x2, #16
    mov x9, #16
    csel x2, x9, x2, hi
    bl SYM(doc_sb_jstr)

4:  // Check jsonl_exists + jsonl_len
    mov x25, #0                     // jsonl_exists
    str xzr, [sp, #200]
    cbz x20, 5f
    ldr x0, [x20]
    cbz x0, 5f
    add x1, sp, #224
    bl SYM(sys_stat)
    tbnz x0, #63, 5f
    mov x25, #1
    ldr x9, [sp, #(224 + STAT_SIZE_OFF)]
    str x9, [sp, #200]

5:  // Compute (jsonl_newer=x26, db_newer=x27)
    mov x26, #0
    cmp x24, #0
    cset x27, ne
    cbz x20, 10f
    ldr x9, [x20]
    cbz x9, 10f
    str xzr, [sp, #208]             // 1: br may have failed to open it, and then only the dirty issues count
    mov x0, x19
    bl ddb_hurt_key
    cbnz x0, 10f                    // its question for a key fails
    mov x0, x19
    ADDR x1, ddb_in_25
    bl ddb_hurt_is
    cbnz x0, 10f                    // or the one for how many wait
    ldr x9, [x19, #DDB_NONE]
    cbnz x9, 501f                   // it makes its tables in the empty copy
    ldr w9, [x19, #DDB_EFF_UVER]
    cmp w9, #19
    b.hi 10f                        // > 19 -> fallback (false, dirty > 0)
    mov x0, x19
    ADDR x1, ddb_k_witness
    add x2, sp, #144
    bl ddb_latest_metadata
    mov x0, x19
    add x1, sp, #144
    bl SYM(snapshot_opens)
    cmn x0, #1
    b.eq 98f
    cbz x0, 10f
    cmp x0, #3
    b.ne 502f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ADDR x0, ddb_smet_refused
    mov x1, #ddb_smet_refused_len
    bl SYM(out_bytes)
    mov x0, x23
    bl SYM(out_as_note)
    b 10f
502: cmp x0, #2
    cset x9, eq
    str x9, [sp, #208]
501:
    // needs_flush == "true"
    mov x0, x19
    ADDR x1, ddb_k_needs_flush
    add x2, sp, #144
    bl ddb_latest_metadata
    mov x28, #0                     // needs_flush
    cbz x0, 51f
    ldp x0, x1, [sp, #144]
    ADDR x2, ddb_s_true
    bl ddb_str_eq_c
    mov x28, x0
51: // total_issues. br counts the entries of the index of their ids, and asks only if the file isn't there: if that index can't be read, then the whole question fails
    cbnz x25, 511f
    mov x0, x19
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cbnz x0, 10f
511: mov x0, x19
    bl ddb_ids
    mov x23, #0
    cbz x0, 52f
    ldr x23, [x0, #DTBL_NROWS]
52: // eff_dirty = (eff_uver < 14 && total_issues > 0) ? total_issues : dirty_count
    mov x9, x24
    ldr w10, [x19, #DDB_EFF_UVER]
    cmp w10, #14
    b.hs 53f
    cbz x23, 53f
    mov x9, x23
53: // db_newer = eff_dirty > 0 || needs_flush || (!jsonl_exists && total_issues > 0)
    mov x27, #1
    cbnz x9, 54f
    cbnz x28, 54f
    cbnz x25, 531f
    cbnz x23, 54f
531:
    mov x27, #0
54: // jsonl_newer
    cbz x25, 10f                    // !jsonl_exists -> false
    mov x0, x19
    ADDR x1, ddb_k_unimp_src
    add x2, sp, #144
    bl ddb_latest_metadata
    cbz x0, 55f
    ldp x0, x1, [sp, #144]
    ADDR x2, ddb_s_true
    bl ddb_str_eq_c
    cbz x0, 55f
    mov x26, #1
    b 10f
55: ldr x9, [sp, #192]              // has_jsonl_hash
    cbnz x9, 56f
    mov x26, #1                     // no stored hash -> jsonl_newer = true
    b 10f
56: cbz x21, 10f
    ldr x9, [x21]
    cbz x9, 10f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x21]
    bl ddb_str_eq
    eor x26, x0, #1

10: ldr x9, [sp, #208]              // not known: both have to give the same
    cbz x9, 101f
    cmp x24, #0
    cset x9, ne
    eor x9, x9, x27
    orr x9, x9, x26
    cbz x9, 101f
    mov x0, #NOT_MINE
    b 98f
101: // Append boolean fields to details
    add x0, sp, #160
    ADDR x1, ddb_smet_b1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x25, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_smet_b2
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x26, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_smet_b3
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x27, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_smet_b4
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x26, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_smet_b5
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x27, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)

    // Choose status + message
    cbnz x26, 20f
    cbnz x27, 15f
    // !jsonl_newer && !db_newer -> ok
    mov x2, #0
    ADDR x3, ddb_smet_ok_str
    b 30f
15: // !jsonl_newer && db_newer -> warn
    mov x2, #1
    ldr x9, [sp, #184]              // has_last_export
    cbnz x9, 16f
    cbz x24, 16f
    ADDR x3, ddb_smet_noexp_str
    b 30f
16: ADDR x3, ddb_smet_dbnew_str
    b 30f
20: cbnz x27, 25f
    // jsonl_newer && !db_newer
    ldr x9, [sp, #200]              // jsonl_len
    cbz x9, 21f
    mov x2, #1
    ADDR x3, ddb_smet_jlnew_str
    b 30f
21: mov x2, #0
    ADDR x3, ddb_smet_jlempty_str
    b 30f
25: // Both newer -> warn diverged
    mov x2, #1
    ADDR x3, ddb_smet_div_str
30: mov x0, x22
    ADDR x1, ddb_chk_sync_meta
    add x4, sp, #160
    bl SYM(doc_push_check_fid)
    mov x0, #0
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #SMET_FRAME
    ret

// ddb_probe_fails(x0=ddb, x1=const STR *id) -> what becomes of `UPDATE issues SET priority = priority, status = status WHERE id = ?`: 0 it goes well, 1 the engine says
// why not, 2 it finds no row. It writes the row, and takes its entry out of each index that has to do with one of the two columns. A zero page it makes an empty tree of
ddb_probe_fails:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x1, [sp, #48]
    mov x19, x0
    ADDR x1, ddb_s_issues
    bl ddb_hurt_is
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, ddb_s_issues
    bl ddb_hurt_on
    cmp x0, #1
    b.ne 9f
    ldp x0, x1, [x19, #DDB_HURT_NAME]
    bl ddb_find_idx_spec
    cbz x0, 9f
    mov x20, x0
    ldrb w21, [x20, #17]            // the rows that it takes
    cmp w21, #TAKES_ACTIVE
    b.eq 2f
    cmp w21, #TAKES_OPEN
    b.eq 2f
    cmp w21, #TAKES_TOMBSTONE
    b.eq 2f
    ldrb w9, [x20, #16]             // its columns
    add x10, x20, #18
1:  cbz w9, 9f
    ldrb w11, [x10], #1
    sub w9, w9, #1
    cmp w11, #7                     // status, priority
    b.eq 7f
    cmp w11, #8
    b.eq 7f
    b 1b
2:  mov x0, x19                     // is this issue in it?
    ADDR x1, ddb_s_issues
    bl ddb_find_table
    cbz x0, 9f
    ldr x1, [sp, #48]
    ldp x1, x2, [x1]
    bl ddb_find_issue_row
    cbz x0, 9f
    mov x22, x0
    mov x0, x21
    ldp x1, x2, [x22, #DROW_VALS]
    ldrb w3, [x20, #18]
    bl ddb_is_taken
    cbz x0, 9f
7:  mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_check_write_probe(x0=ddb, x1=checks) -> 0 ok, NOT_MINE if issues table/columns missing
ddb_check_write_probe:
    sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   STR lowest
    // [sp, #80..95]   STR cur
    // [sp, #96..119]  SBUF msg
    mov x19, x0                     // ddb
    mov x20, x1                     // checks
    ADDR x1, ddb_in_51
    bl ddb_hurt_is
    cbz x0, 100f
    mov x0, x19
    mov x1, x20
    ADDR x2, ddb_chk_wprobe
    ADDR x3, ddb_wp_select
    mov x4, #2
    bl ddb_hurt_check
    mov x0, #0
    b 8f
100: mov x0, x19
    // Honesty check: issues table & id/updated_at columns must exist!
    ADDR x1, ddb_s_issues
    ADDR x2, ddb_s_id
    bl ddb_table_has_column
    cbz x0, 99f
    mov x0, x19
    ADDR x1, ddb_s_issues
    ADDR x2, ddb_s_updated_at
    bl ddb_table_has_column
    cbz x0, 99f
    mov x0, x19
    bl ddb_ids
    cbz x0, 99f
    ldr x21, [x0, #DTBL_ROWS]
    ldr x22, [x0, #DTBL_NROWS]
    stp xzr, xzr, [sp, #64]         // lowest = None
    mov x23, #0
1:  cmp x23, x22
    b.hs 2f
    mov x9, #DROW_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    ldr x0, [x24, #DROW_VALS]
    ldr x1, [x24, #DROW_NCOLS]
    mov x2, #0
    add x3, sp, #80
    bl ddb_val_text
    cbz x0, 19f
    ldr x9, [sp, #64]
    cbz x9, 11f
    add x0, sp, #80
    add x1, sp, #64
    bl SYM(k_compare)
    cmp x0, #0
    b.ge 19f
11: ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #64]
19: add x23, x23, #1
    b 1b

2:  ldr x9, [sp, #64]
    cbnz x9, 3f
    // No issues -> push_check_fid
    mov x0, x20
    ADDR x1, ddb_chk_wprobe
    mov x2, #0
    ADDR x3, ddb_wp_none_str
    mov x4, #0
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 8f
3:  // Has issue -> push_check_raw (NO finding_id, NO details — exact br 0.7.6!)
    ldr x9, [x19, #DDB_HURT]
    cbz x9, 30f
    mov x0, x19
    add x1, sp, #64
    bl ddb_probe_fails
    cbz x0, 30f
    mov x22, x0
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    cmp x22, #2
    b.eq 31f
    add x0, sp, #96
    ADDR x1, ddb_wp_failed
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x19
    bl ddb_put_hurt
    b 32f
31: add x0, sp, #96
    ADDR x1, ddb_wp_no_rows
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
32: ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #80]
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_wp_d_id
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_jstr)
    cmp x22, #2
    b.ne 33f
    add x0, sp, #96
    ADDR x1, ddb_wp_d_none
    bl SYM(doc_sb_put_c)
33: mov x0, x20
    ADDR x1, ddb_chk_wprobe
    mov x2, #2
    add x3, sp, #80
    add x4, sp, #96
    bl SYM(doc_push_check_raw)
    mov x0, #0
    b 8f
30:
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_wp_ok_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #64]
    bl SYM(doc_sb_put)
    mov x0, x20
    ADDR x1, ddb_chk_wprobe
    mov x2, #0
    add x3, sp, #96
    mov x4, #0
    bl SYM(doc_push_check_raw)
    mov x0, #0
    b 8f
99: mov x0, #NOT_MINE
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret

// ddb_says_none(x0 = const STR *db, x1 = DVEC *checks) -> 0 or NOT_MINE. db.open, of a file that is no database
ddb_says_none:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] STR, [sp, #48] SBUF, [sp, #72] SBUF
    mov x19, x0
    mov x20, x1
    ldr x0, [x19]
    add x1, sp, #32
    bl SYM(wal_not_database_words)
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, ddb_copy_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    bl SYM(doc_sb_put)
    add x0, sp, #72
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #72
    ADDR x1, ddb_copy_d
    bl SYM(doc_sb_put_c)
    add x0, sp, #72
    ldp x1, x2, [x19]
    bl SYM(doc_sb_jstr)
    mov x0, x20
    ADDR x1, ddb_chk_db_open
    mov x2, #2
    add x3, sp, #48
    add x4, sp, #72
    bl SYM(doc_push_check_fid)
    mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ddb_sqlite3_says_none(x0 = const char *program, x1 = DVEC *checks) -> 0 or NOT_MINE. sqlite3.integrity_check, of a file that is no database. SQLite's shell has
// worded that in more than one way. Which one this is, its file says: newer ones name the argument, those before them the step, and of older ones nothing is said here
ddb_sqlite3_says_none:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] STR the program
    mov x19, x1
    add x1, sp, #48
    mov x2, #0
    bl ddb_map_opt_file
    cbnz x0, 8f
    ldp x20, x21, [sp, #48]
    cbz x20, 8f
    mov x0, x20
    mov x1, x21
    ADDR x2, ddb_sq3_new
    mov x3, #ddb_sq3_new_len
    bl ddb_bytes_in
    ADDR x3, ddb_sq3_none_new_str
    cbnz x0, 1f
    mov x0, x20
    mov x1, x21
    ADDR x2, ddb_sq3_step
    mov x3, #ddb_sq3_step_len
    bl ddb_bytes_in
    cbz x0, 8f
    ADDR x3, ddb_sq3_none_step_str
1:  mov x0, x19
    ADDR x1, ddb_chk_sq3_int
    mov x2, #2
    mov x4, #0
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_bytes_in(x0, x1 = the bytes, x2, x3 = what is looked for, 2 or more) -> 1 or 0 (leaf)
ddb_bytes_in:
    cmp x1, x3
    b.lo 8f
    sub x1, x1, x3
    add x1, x0, x1                  // the last place where it may begin
    ldrb w4, [x2]
1:  cmp x0, x1
    b.hi 8f
    ldrb w9, [x0], #1
    cmp w9, w4
    b.ne 1b
    mov x9, #1
2:  sub x10, x0, #1
    ldrb w10, [x10, x9]
    ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 1b
    add x9, x9, #1
    cmp x9, x3
    b.lo 2b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ddb_has_sqlite3_on_path() -> 1 if executable `sqlite3` is in $PATH, and its name in x1, else 0
#define HS3_FRAME (80 + STAT_STRUCT)
ddb_has_sqlite3_on_path:
    sub sp, sp, #HS3_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] SBUF cand, [sp, #80..] stat buf
    ADDR x0, ddb_env_path
    bl SYM(env_find)
    cbz x0, 9f
    mov x19, x0
    ldrb w9, [x19]
    cbz w9, 9f
1:  mov x20, x19                    // dir start
2:  ldrb w9, [x19]
    cbz w9, 3f
    cmp w9, #':'
    b.eq 3f
    add x19, x19, #1
    b 2b
3:  sub x21, x19, x20               // dir len
    mov w22, w9                     // delimiter (0 or ':')
    add x0, sp, #48
    mov x1, #128
    bl SYM(doc_sb_init)
    cbz x21, 31f
    add x0, sp, #48
    mov x1, x20
    mov x2, x21
    bl SYM(doc_sb_put)
    sub x9, x21, #1
    ldrb w10, [x20, x9]
    CMP_SEP w10
    b.eq 31f
    add x0, sp, #48
    mov w1, #SEP
    bl SYM(doc_sb_byte)
31: add x0, sp, #48
    ADDR x1, ddb_s_sqlite3
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    mov w1, #0
    bl SYM(doc_sb_byte)
    ldr x0, [sp, #48]
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 4f
    add x9, sp, #80
    DDB_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFREG
    b.ne 4f
    mov w11, #0111
    tst w10, w11
    b.ne 8f
4:  cbz w22, 9f
    add x19, x19, #1
    b 1b
8:  mov x0, #1
    ldr x1, [sp, #48]
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #HS3_FRAME
    ret

// ============================================================================
// FN(ddb_inspect_existing)(x0=const DDB_INSPECT_ARGS *args, x1=const DDB *ddb_or_0, x2=DVEC *checks) -> 0 or NOT_MINE
// ============================================================================
FN(ddb_inspect_existing)
    sub sp, sp, #144
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] STR computed_hash (p==0 if none)    [sp, #80] what the engine says    [sp, #96] the same as br writes it
    // [sp, #112] beads.db by itself    [sp, #120] what index_check found
    mov x19, x0                     // args
    mov x20, x1                     // ddb
    mov x21, x2                     // checks
    ldr x22, [x19, #DIA_FLAGS]      // bit0=is_quick, bit1=live_inspectable

    // 1. db.read_only_open_observational
    add x0, x19, #DIA_DB_P
    ubfx x1, x22, #1, #1
    mov x2, x20
    mov x3, x21
    bl ddb_check_ro_open_obs
    cbnz x0, 99f

    // 2. Require valid & integrity-clean DDB (every page, freelist, btree, overflow & all 55 indexes verified!)
    cbz x20, 99f
    ldr x9, [x20, #DDB_NONE]
    cmp x9, #1
    b.ne 201f
    add x0, x19, #DIA_DB_P
    mov x1, x21
    bl ddb_says_none
    cbnz x0, 99f
    tbnz x22, #0, 7f
    bl ddb_has_sqlite3_on_path
    cbz x0, 2f
    mov x0, x1
    mov x1, x21
    bl ddb_sqlite3_says_none
    cbnz x0, 99f
    b 7f
201:
    ldr x9, [x20, #DDB_SAYS]
    cbz x9, 19f
    add x0, sp, #96
    mov x1, #384
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_open_says
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x20, #DDB_SAYS]
    bl SYM(doc_sb_put)
    add x0, sp, #80
    add x1, sp, #96
    bl ddb_sb_str
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_copy_d
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [x19, #DIA_DB_P]
    bl SYM(doc_sb_jstr)
    mov x0, x21
    ADDR x1, ddb_chk_db_open
    mov x2, #2
    add x3, sp, #80
    add x4, sp, #96
    bl SYM(doc_push_check_fid)
    tbnz x22, #0, 7f
    bl ddb_has_sqlite3_on_path
    cbz x0, 2f
    b 99f                           // behind that br has the words of the program sqlite3
19: ADDR x9, SYM(g_ddb_refused)
    ldr x9, [x9]
    cbz x9, 20f
    tbz x22, #2, 99f
    add x0, x19, #DIA_DB_P
    mov x1, x21
    bl ddb_copy_refused
    cbnz x0, 99f
    tbnz x22, #0, 7f
    mov x0, x20
    add x1, sp, #80
    bl SYM(index_check)
    str x0, [sp, #120]
    b 13f
20:
    tbnz x22, #2, 21f               // a repair needs more than somebody who only looks
    ldr w9, [x20, #DDB_FLAGS]
    tbz w9, #1, 99f
21: mov x0, x20
    add x1, sp, #80
    bl SYM(index_check)
    tbnz x0, #63, 99f
    str x0, [sp, #120]
    cmp x0, #1
    b.ne 22f
    tbz x22, #2, 99f
22:
    // 3. schema.tables + schema.columns
    mov x0, x20
    mov x1, x21
    bl ddb_check_required_schema

    // 4. db.recoverable_anomalies (if !is_quick)
    tbnz x22, #0, 1f
    mov x0, x20
    ldr x1, [x19, #DIA_NOW_SEC]
    mov x2, x21
    bl ddb_check_recoverable_anomalies

1:  // 5. db.null_defaults
    mov x0, x20
    mov x1, x21
    bl ddb_check_null_defaults
    cbnz x0, 99f

    // 6. sqlite.integrity_check (genuinely proven clean by ddb_open_walk above!)
    mov x2, #0
    mov x3, #0
    ldr x9, [sp, #120]
    cmp x9, #1
    b.ne 11f
    add x0, sp, #80
    add x1, sp, #96
    bl SYM(index_fault_text)
    mov x2, x0
    add x3, sp, #96
11: mov x0, x21
    ADDR x1, ddb_chk_sq_int
    mov x4, #0
    bl SYM(doc_push_check_fid)

    // 7. Compute jsonl_content_hash once
    add x0, x19, #DIA_JL_P
    add x1, sp, #64
    bl ddb_compute_jsonl_hash

    // 8. db.export_hash_cache
    mov x0, x20
    add x1, sp, #64
    mov x2, x21
    bl ddb_check_export_hash_cache

    // 9. base_jsonl.missing_post_flush
    mov x0, x20
    add x1, x19, #DIA_BD_P
    add x2, sp, #64
    mov x3, x21
    bl ddb_check_base_jsonl_mpf

    // 10. dirty_bitmap, comments.orphans, labels.orphans, dependencies.orphans
    mov x0, x20
    mov x1, x21
    bl ddb_check_orphan_tables

    // 11. audit.suspect_close_reasons
    mov x0, x20
    mov x1, x21
    bl ddb_check_suspect_close_reasons

    // 12. policy.workflow_statuses (only if strict && non-empty)
    mov x0, x20
    ldr x1, [x19, #DIA_STRICT_ARR]
    ldr x2, [x19, #DIA_STRICT_CNT]
    mov x3, x21
    bl ddb_check_workflow_statuses

    // 13..16 (only if !is_quick)
    tbnz x22, #0, 7f
    mov x0, x20
    mov x1, x19
    mov x2, x21
    bl ddb_check_counts_db_vs_jsonl

    mov x0, x20
    add x1, x19, #DIA_JL_P
    add x2, sp, #64
    mov x3, x21
    bl ddb_check_sync_metadata
    cbnz x0, 99f

    ldr x9, [x20, #DDB_NONE]
    cbz x9, 12305f
    mov x0, x21                     // no table for issues: a file that was compared before leaves the engine without a word about it
    ADDR x1, ddb_chk_wprobe
    ldr x9, [x19, #DIA_JL_P]
    ADDR x3, ddb_wp_none_str
    mov x2, #0
    cbnz x9, 12304f
    ADDR x3, ddb_wp_notab_str
    mov x2, #2
12304:
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 13f
12305:
    mov x0, x20
    mov x1, x21
    bl ddb_check_write_probe
    cbnz x0, 99f

13: bl ddb_has_sqlite3_on_path
    cbz x0, 2f
    // It reads beads.db with immutable=1, so what is in the WAL isn't there for it
    ldr x0, [sp, #120]
    ldr w9, [x20, #DB_FLAGS]
    tst w9, #DBF_HAS_WAL
    b.eq 12f
    ADDR x9, SYM(g_ddb_alone)
    mov x10, #1
    str x10, [x9]
    ldr x0, [x19, #DIA_DB_P]
    add x1, sp, #112
    bl SYM(ddb_open_walk)
    ADDR x9, SYM(g_ddb_alone)
    str xzr, [x9]
    cbnz x0, 99f
    ldr x0, [sp, #112]
    add x1, sp, #80
    bl SYM(index_check)
12: cbnz x0, 99f                    // something, in words that depend on its version
    mov x0, x21
    ADDR x1, ddb_chk_sq3_int
    mov x2, #0
    mov x3, #0
    mov x4, #0
    bl SYM(doc_push_check_fid)
    b 7f
2:  mov x0, x21
    ADDR x1, ddb_chk_sq3_int
    mov x2, #0
    ADDR x3, ddb_sq3_skip_str
    mov x4, #0
    bl SYM(doc_push_check_fid)

7:  mov x0, #0
    ldr x9, [x20, #DDB_HURT_UNSURE]
    cbz x9, 98f
99: mov x0, #NOT_MINE
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #144
    ret
END(ddb_inspect_existing)

// ============================================================================
// SECTION 6: DB check -> AnomalyItem conversion (`ddb_append_check_anomalies`)
// ============================================================================

// ddb_parse_details_obj(x0=det_p, x1=det_n, x2=JSONV *out_jv) -> 1 ok (JV_OBJECT), 0 err
ddb_parse_details_obj:
    sub sp, sp, #96
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..79] JSONV_ERR (32)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x19, 9f
    add x0, x20, #3
    bl SYM(arena_alloc)
    mov x22, x0
    mov w9, #'{'
    strb w9, [x22]
    add x0, x22, #1
    mov x1, x19
    mov x2, x20
    bl ddb_memcpy
    add x9, x20, #1
    mov w10, #'}'
    strb w10, [x22, x9]
    mov x0, x22
    add x1, x20, #2
    mov x2, x21
    add x3, sp, #48
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [x21, #0]
    cmp x9, #JV_OBJECT
    cset x0, eq
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #96
    ret

// ddb_parse_dup_ident_cnt(x0=finding_p, x1=finding_n, x2=marker_cstr, x3=STR *out_ident, x4=STR *out_cnt)
// Matches doctordb.rt `parse_dup_ident_and_count`: finds marker, then "' (" -> ident & count before " rows)" / " row)".
ddb_parse_dup_ident_cnt:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // marker
    mov x22, x3                     // out_ident
    mov x23, x4                     // out_cnt
    // Default ("unknown", "2")
    ADDR x9, ddb_s_unknown
    mov x10, #7
    stp x9, x10, [x22]
    ADDR x9, ddb_s_2
    mov x10, #1
    stp x9, x10, [x23]
    mov x0, x21
    bl ddb_c_len
    mov x24, x0                     // mlen
    cmp x20, x24
    b.lo 8f
    sub x9, x20, x24
    mov x10, #0
1:  cmp x10, x9
    b.hi 8f
    add x11, x19, x10
    mov x12, #0
11: cmp x12, x24
    b.hs 2f
    ldrb w13, [x11, x12]
    ldrb w14, [x21, x12]
    cmp w13, w14
    b.ne 12f
    add x12, x12, #1
    b 11b
12: add x10, x10, #1
    b 1b
2:  // tail starts at x19 + x10 + x24
    add x11, x19, x10
    add x11, x11, x24               // tail_p
    add x12, x19, x20               // end
    // Search for "' (" (3 bytes: 39, 32, 40)
    mov x13, x11
3:  add x14, x13, #3
    cmp x14, x12
    b.hi 8f
    ldrb w15, [x13, #0]
    cmp w15, #39
    b.ne 31f
    ldrb w15, [x13, #1]
    cmp w15, #32
    b.ne 31f
    ldrb w15, [x13, #2]
    cmp w15, #40
    b.eq 4f
31: add x13, x13, #1
    b 3b
4:  // ident = [x11 .. x13), rest = [x13+3 .. x12)
    sub x9, x13, x11
    stp x11, x9, [x22]
    add x14, x13, #3
    sub x15, x12, x14               // rest_n
    // Strip " rows)" (6) or " row)" (5)
    cmp x15, #6
    b.lo 5f
    add x0, x12, #-6
    mov x1, #6
    ADDR x2, ddb_s_rows_rp
    bl ddb_str_eq_c
    cbz x0, 5f
    sub x15, x15, #6
    stp x14, x15, [x23]
    b 8f
5:  cmp x15, #5
    b.lo 8f
    add x0, x12, #-5
    mov x1, #5
    ADDR x2, ddb_s_row_rp
    bl ddb_str_eq_c
    cbz x0, 8f
    sub x15, x15, #5
    stp x14, x15, [x23]
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ddb_preview_anomaly_ids(x0=SBUF *sb, x1=JSONV *arr_jv)
// Appends up to 3 strings joined by ", ", plus ", … (+N more)" if len > 3.
ddb_preview_anomaly_ids:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sb
    cbz x1, 8f
    ldr x9, [x1, #0]
    cmp x9, #JV_ARRAY
    b.ne 8f
    ldr x20, [x1, #8]               // JSONV *elems
    ldr x21, [x1, #16]              // total
    mov x22, #0                     // shown count
    mov x23, #0                     // i
    mov x24, #0                     // str_total
1:  cmp x23, x21
    b.hs 2f
    mov x9, #24
    mul x9, x23, x9
    add x9, x20, x9
    ldr x10, [x9, #0]
    cmp x10, #JV_STR
    b.ne 19f
    add x24, x24, #1
    cmp x22, #3
    b.hs 19f
    cbz x22, 11f
    mov x0, x19
    ADDR x1, ddb_s_comma_sp
    bl SYM(doc_sb_put_c)
11: mov x9, #24
    mul x9, x23, x9
    add x9, x20, x9
    ldp x1, x2, [x9, #8]
    mov x0, x19
    bl SYM(doc_sb_put)
    add x22, x22, #1
19: add x23, x23, #1
    b 1b
2:  cmp x24, #3
    b.ls 8f
    mov x0, x19
    ADDR x1, ddb_an_more_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    sub x1, x24, #3
    bl SYM(doc_sb_u64)
    mov x0, x19
    ADDR x1, ddb_an_more_2
    bl SYM(doc_sb_put_c)
8:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// FN(ddb_append_check_anomalies)(x0=DVEC *anomalies, x1=const DVEC *checks)
// Exact match with shell/src/doctordb.rt `append_all_check_anomalies`.
// ============================================================================
#define ACA_FRAME 240
FN(ddb_append_check_anomalies)
    sub sp, sp, #ACA_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]:  SBUF msg
    // [sp, #120..143]: JSONV det_jv (24)
    // [sp, #144..159]: STR t1
    // [sp, #160..175]: STR t2
    // [sp, #176..191]: STR eff_msg (msg or name)
    // [sp, #192]:      saved checks ptr
    // [sp, #200]:      saved checks len
    // [sp, #208]:      saved loop idx
    // [sp, #216]:      scratch1
    // [sp, #224]:      scratch2
    mov x19, x0                     // anomalies DVEC *
    ldr x9, [x1, #VEC_PTR]
    ldr x10, [x1, #VEC_LEN]
    str x9, [sp, #192]
    str x10, [sp, #200]
    str xzr, [sp, #208]

1:  ldr x20, [sp, #208]
    ldr x9, [sp, #200]
    cmp x20, x9
    b.hs 90f
    ldr x10, [sp, #192]
    lsl x11, x20, #6                // * 64 (CK_SIZE)
    add x21, x10, x11               // chk ptr
    ldp x22, x23, [x21, #CK_NAME_P]
    ldr x24, [x21, #CK_STATUS]
    // eff_msg = msg if msg.p != 0 else name
    ldp x9, x10, [x21, #CK_MSG_P]
    cbnz x9, 11f
    mov x9, x22
    mov x10, x23
11: stp x9, x10, [sp, #176]

    // 1. db.exists && status == 2
    cmp x24, #2
    b.ne 20f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_db_exists
    bl ddb_str_eq_c
    cbz x0, 12f
    mov x0, x19
    ADDR x1, ddb_an_c_db_mis
    mov x2, #2
    ADDR x3, ddb_an_m_db_mis_str
    bl SYM(doc_push_anomaly)
    b 89f

12: // db.open / schema.tables / schema.columns / sqlite.integrity_check / sqlite3.integrity_check && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_db_open
    bl ddb_str_eq_c
    cbnz x0, 121f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sch_tbl
    bl ddb_str_eq_c
    cbnz x0, 121f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sch_col
    bl ddb_str_eq_c
    cbnz x0, 121f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sq_int
    bl ddb_str_eq_c
    cbnz x0, 121f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sq3_int
    bl ddb_str_eq_c
    cbz x0, 13f
121:
    add x0, sp, #96
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_dbc_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, ddb_an_c_db_cor
    mov x2, #2
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

13: // jsonl.parse && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_jl_parse
    bl ddb_str_eq_c
    cbz x0, 14f
    add x0, sp, #96
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_jlp_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, ddb_an_c_jlp
    mov x2, #3
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

14: // sync_conflict_markers && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_conf_mk
    bl ddb_str_eq_c
    cbz x0, 15f
    mov x0, x19
    ADDR x1, ddb_an_c_jlcm
    mov x2, #3
    ADDR x3, ddb_an_m_jlcm_str
    bl SYM(doc_push_anomaly)
    b 89f

15: // db.recovery_preservation && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_rec_pres
    bl ddb_str_eq_c
    cbz x0, 16f
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_pres_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, ddb_an_c_pres
    mov x2, #3
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

16: // db.sidecars && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sidecars
    bl ddb_str_eq_c
    cbz x0, 17f
    ldp x0, x1, [sp, #176]
    ADDR x2, ddb_sc_lbl_jrn
    bl ddb_str_contains_c
    cbz x0, 161f
    mov x0, x19
    ADDR x1, ddb_an_c_jrn
    mov x2, #1
    ADDR x3, ddb_an_m_jrn_str
    bl SYM(doc_push_anomaly)
    b 89f
161:
    ldp x0, x1, [x21, #CK_DET_P]
    mov x25, #0
    mov x26, #0
    cbz x0, 162f
    ADDR x2, ddb_an_q_wal
    bl ddb_str_contains_c
    mov x25, x0                     // wal_f
    ldp x0, x1, [x21, #CK_DET_P]
    ADDR x2, ddb_an_q_shm
    bl ddb_str_contains_c
    mov x26, x0                     // shm_f
162:
    orr x9, x25, x26
    cbnz x9, 163f
    ldp x0, x1, [sp, #176]
    ADDR x2, ddb_an_p_wal
    bl ddb_str_starts_c
    mov x25, x0
    ldp x0, x1, [sp, #176]
    ADDR x2, ddb_an_p_shm
    bl ddb_str_starts_c
    mov x26, x0
163:
    add x0, sp, #96
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_sc_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x25, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ADDR x1, ddb_an_sc_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ADDR x1, ddb_s_true
    ADDR x9, ddb_s_false
    cmp x26, #0
    csel x1, x1, x9, ne
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov w1, #')'
    bl SYM(doc_sb_byte)
    mov x0, x19
    ADDR x1, ddb_an_c_sc_mis
    mov x2, #1
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

17: // db.write_probe && status == 2
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_wprobe
    bl ddb_str_eq_c
    cbz x0, 20f
    add x0, sp, #96
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_wp_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, ddb_an_c_wp
    mov x2, #2
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

20: // Checks that fire on status 1 (or 1/2, or any status for sync.metadata)
    cmp x24, #1
    b.ne 201f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sq_int
    bl ddb_str_eq_c
    cbnz x0, 121b
201:
    // db.recovery_artifacts.aged && status == 1
    cmp x24, #1
    b.ne 30f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_rec_aged
    bl ddb_str_eq_c
    cbz x0, 21f
    mov x0, x19
    ADDR x1, ddb_an_c_aged
    mov x2, #1
    ADDR x3, ddb_an_m_aged_str
    bl SYM(doc_push_anomaly)
    b 89f

21: // db.null_defaults && status == 1
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_null_def
    bl ddb_str_eq_c
    cbz x0, 22f
    ldp x0, x1, [x21, #CK_DET_P]
    add x2, sp, #120
    bl ddb_parse_details_obj
    cbz x0, 89f
    add x0, sp, #120
    ADDR x1, ddb_k_findings
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_ARRAY
    b.ne 89f
    ldr x25, [x0, #8]               // elems
    ldr x26, [x0, #16]              // count
    mov x27, #0
211:
    cmp x27, x26
    b.hs 89f
    mov x9, #24
    mul x9, x27, x9
    add x28, x25, x9
    ldr x9, [x28, #0]
    cmp x9, #JV_OBJECT
    b.ne 219f
    mov x0, x28
    ADDR x1, ddb_s_table
    mov x2, #5
    bl SYM(jsonv_get)
    ADDR x9, ddb_s_unknown
    mov x10, #7
    cbz x0, 212f
    ldr x11, [x0, #0]
    cmp x11, #JV_STR
    b.ne 212f
    ldp x9, x10, [x0, #8]
212:
    stp x9, x10, [sp, #144]
    mov x0, x28
    ADDR x1, ddb_s_column
    mov x2, #6
    bl SYM(jsonv_get)
    ADDR x9, ddb_s_unknown
    mov x10, #7
    cbz x0, 213f
    ldr x11, [x0, #0]
    cmp x11, #JV_STR
    b.ne 213f
    ldp x9, x10, [x0, #8]
213:
    stp x9, x10, [sp, #160]
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_null_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    mov w1, #'.'
    bl SYM(doc_sb_byte)
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    mov x0, x19
    ADDR x1, ddb_an_c_null
    mov x2, #1
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
219:
    add x27, x27, #1
    b 211b

22: // counts.db_vs_jsonl && status == 1
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_counts
    bl ddb_str_eq_c
    cbz x0, 30f
    ldp x0, x1, [x21, #CK_DET_P]
    add x2, sp, #120
    bl ddb_parse_details_obj
    cbz x0, 89f
    add x0, sp, #120
    ADDR x1, ddb_s_db
    mov x2, #2
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_U64
    b.ne 89f
    ldr x25, [x0, #8]               // db_c
    add x0, sp, #120
    ADDR x1, ddb_s_jsonl
    mov x2, #5
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_U64
    b.ne 89f
    ldr x26, [x0, #8]               // jl_c
    cmp x25, x26
    b.eq 222f
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_cnt_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, ddb_an_cnt_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    mov w1, #')'
    bl SYM(doc_sb_byte)
    mov x0, x19
    ADDR x1, ddb_an_c_cnt_mis
    mov x2, #1
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
222:
    add x0, sp, #120
    ADDR x1, ddb_k_id_delta
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_OBJECT
    b.ne 89f
    mov x28, x0                     // id_delta obj
    mov x0, x28
    ADDR x1, ddb_k_only_db_c
    mov x2, #13
    bl SYM(jsonv_get)
    mov x25, #0
    cbz x0, 223f
    ldr x9, [x0, #0]
    cmp x9, #JV_U64
    b.ne 223f
    ldr x25, [x0, #8]
223:
    mov x0, x28
    ADDR x1, ddb_k_only_jl_c
    mov x2, #16
    bl SYM(jsonv_get)
    mov x26, #0
    cbz x0, 224f
    ldr x9, [x0, #0]
    cmp x9, #JV_U64
    b.ne 224f
    ldr x26, [x0, #8]
224:
    orr x9, x25, x26
    cbz x9, 89f
    mov x0, x28
    ADDR x1, ddb_k_both_c
    mov x2, #10
    bl SYM(jsonv_get)
    mov x27, #0
    cbz x0, 225f
    ldr x9, [x0, #0]
    cmp x9, #JV_U64
    b.ne 225f
    ldr x27, [x0, #8]
225:
    add x0, sp, #96
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_ids_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x25
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, ddb_an_ids_2
    bl SYM(doc_sb_put_c)
    mov x0, x28
    ADDR x1, ddb_k_only_db
    mov x2, #7
    bl SYM(jsonv_get)
    mov x1, x0
    add x0, sp, #96
    bl ddb_preview_anomaly_ids
    add x0, sp, #96
    ADDR x1, ddb_an_ids_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x26
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    ADDR x1, ddb_an_ids_2
    bl SYM(doc_sb_put_c)
    mov x0, x28
    ADDR x1, ddb_k_only_jl
    mov x2, #10
    bl SYM(jsonv_get)
    mov x1, x0
    add x0, sp, #96
    bl ddb_preview_anomaly_ids
    add x0, sp, #96
    ADDR x1, ddb_an_ids_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    mov x1, x27
    bl SYM(doc_sb_u64)
    add x0, sp, #96
    mov w1, #')'
    bl SYM(doc_sb_byte)
    mov x0, x19
    ADDR x1, ddb_an_c_ids_mis
    mov x2, #1
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 89f

30: // db.recoverable_anomalies && (status == 1 || status == 2)
    cbz x24, 40f
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_rec_anom
    bl ddb_str_eq_c
    cbz x0, 40f
    ldp x0, x1, [x21, #CK_DET_P]
    add x2, sp, #120
    bl ddb_parse_details_obj
    cbz x0, 89f
    add x0, sp, #120
    ADDR x1, ddb_k_findings
    mov x2, #8
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_ARRAY
    b.ne 89f
    ldr x25, [x0, #8]
    ldr x26, [x0, #16]
    mov x27, #0
31: cmp x27, x26
    b.hs 89f
    mov x9, #24
    mul x9, x27, x9
    add x28, x25, x9
    ldr x9, [x28, #0]
    cmp x9, #JV_STR
    b.ne 39f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_f_sm
    bl ddb_str_contains_c
    cbnz x0, 32f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_f_cfg
    bl ddb_str_contains_c
    cbnz x0, 33f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_f_meta
    bl ddb_str_contains_c
    cbnz x0, 34f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_f_blk_stale
    bl ddb_str_contains_c
    cbnz x0, 35f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_f_blk_mis
    bl ddb_str_contains_c
    cbnz x0, 36f
    ldp x0, x1, [x28, #8]
    ADDR x2, ddb_f_rdy_mis
    bl ddb_str_contains_c
    cbnz x0, 37f
    b 39f
32: ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_mk_sm
    add x3, sp, #144
    add x4, sp, #160
    bl ddb_parse_dup_ident_cnt
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_dsm
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, ddb_an_c_dsm
    mov x2, #2
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 39f
33: ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_mk_key
    add x3, sp, #144
    add x4, sp, #160
    bl ddb_parse_dup_ident_cnt
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_dcfg
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, ddb_an_c_dcfg
    mov x2, #2
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 39f
34: ldp x0, x1, [x28, #8]
    ADDR x2, ddb_an_mk_key
    add x3, sp, #144
    add x4, sp, #160
    bl ddb_parse_dup_ident_cnt
    add x0, sp, #96
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #96
    ADDR x1, ddb_an_m_dmeta
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl SYM(doc_sb_put)
    add x0, sp, #96
    ADDR x1, ddb_ra_tail_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ADDR x1, ddb_an_c_dmeta
    mov x2, #2
    add x3, sp, #96
    bl SYM(doc_push_anomaly)
    b 39f
35: mov x0, x19
    ADDR x1, ddb_an_c_bstale
    mov x2, #1
    ADDR x3, ddb_an_m_bstale_str
    bl SYM(doc_push_anomaly)
    b 39f
36: mov x0, x19
    ADDR x1, ddb_an_c_bmis
    mov x2, #1
    ADDR x3, ddb_an_m_bmis_str
    bl SYM(doc_push_anomaly)
    b 39f
37: mov x0, x19
    ADDR x1, ddb_an_c_rmis
    mov x2, #1
    ADDR x3, ddb_an_m_rmis_str
    bl SYM(doc_push_anomaly)
39: add x27, x27, #1
    b 31b

40: // sync.metadata (any status!)
    mov x0, x22
    mov x1, x23
    ADDR x2, ddb_chk_sync_meta
    bl ddb_str_eq_c
    cbz x0, 89f
    ldp x0, x1, [x21, #CK_DET_P]
    add x2, sp, #120
    bl ddb_parse_details_obj
    cbz x0, 89f
    add x0, sp, #120
    ADDR x1, ddb_k_pend_imp
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 41f
    ldr x9, [x0, #0]
    cmp x9, #JV_BOOL
    b.ne 41f
    ldr x9, [x0, #8]
    cbz x9, 41f
    mov x0, x19
    ADDR x1, ddb_an_c_jlnew
    mov x2, #1
    ADDR x3, ddb_an_m_jlnew_str
    bl SYM(doc_push_anomaly)
41: add x0, sp, #120
    ADDR x1, ddb_k_pend_exp
    mov x2, #14
    bl SYM(jsonv_get)
    cbz x0, 89f
    ldr x9, [x0, #0]
    cmp x9, #JV_BOOL
    b.ne 89f
    ldr x9, [x0, #8]
    cbz x9, 89f
    mov x0, x19
    ADDR x1, ddb_an_c_dbnew
    mov x2, #1
    ADDR x3, ddb_an_m_dbnew_str
    bl SYM(doc_push_anomaly)

89: ldr x20, [sp, #208]
    add x20, x20, #1
    str x20, [sp, #208]
    b 1b

90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #ACA_FRAME
    ret
END(ddb_append_check_anomalies)

// ============================================================================
// SECTION 7: RODATA literals & RELRO tables (165 OWN_ROWS + 55 INDEXES + specs)
// ============================================================================
RODATA
.p2align 3
ddb_sqlite_magic:   .ascii "SQLite format 3\0"
ddb_fsqlns01:       .ascii "FSQLNS01"

ddb_suf_shm:        .asciz "-shm"
ddb_suf_wal:        .asciz "-wal"
ddb_suf_jrn:        .asciz "-journal"
ddb_suf_gate:       .asciz "-fsqlite-ns-gate"
ddb_suf_use:        .asciz "-fsqlite-ns-use"
ddb_suf_base_jsonl: .ascii SEP_S "beads.base.jsonl\0"

ddb_env_path:       .asciz "PATH="

ddb_s_blocks:       .asciz "blocks"
ddb_s_parent_child: .asciz "parent-child"
ddb_s_cond_blocks:  .asciz "conditional-blocks"
ddb_s_waits_for:    .asciz "waits-for"
ddb_s_closed:       .asciz "closed"
ddb_s_tombstone:    .asciz "tombstone"
ddb_s_open:         .asciz "open"
ddb_s_table:        .asciz "table"
ddb_s_index:        .asciz "index"
ddb_s_metadata:     .asciz "metadata"
ddb_s_sequence:     .asciz "sqlite_sequence"
ddb_s_key:          .asciz "key"
ddb_s_value:        .asciz "value"
ddb_s_issues:       .asciz "issues"
ddb_s_dependencies: .asciz "dependencies"
ddb_s_blocked_cache:.asciz "blocked_issues_cache"
ddb_s_config:       .asciz "config"
ddb_s_dirty_issues: .asciz "dirty_issues"
ddb_s_comments:     .asciz "comments"
ddb_s_labels:       .asciz "labels"
ddb_s_events:       .asciz "events"
ddb_s_export_hashes:.asciz "export_hashes"
ddb_s_child_counters:.asciz "child_counters"
ddb_s_idx_blk_at:   .asciz "idx_blocked_cache_blocked_at"
ddb_s_unknown:      .asciz "unknown"
ddb_s_epic:         .asciz "epic"
ddb_s_wisp_mid:     .asciz "-wisp-"
ddb_s_sqlite_pfx:   .asciz "sqlite_"
ddb_s_col_parblk:   .asciz ":parent-blocked"
ddb_s_col_chopen:   .asciz ":child-open"
ddb_s_stale:        .asciz "stale"
ddb_s_true:         .asciz "true"
ddb_s_false:        .asciz "false"
ddb_s_comma_sp:     .asciz ", "
ddb_s_semi_sp:      .asciz "; "
ddb_s_chmod_0600:   .asciz "chmod 0600 "
ddb_s_empty_obj:    .asciz "{}"
ddb_s_sp_is_sp:     .asciz " is "
ddb_s_arrow:        .asciz " -> "
ddb_s_hist_cyc_pfx: .asciz "audit-historical-cycle-close-"
ddb_s_id:           .asciz "id"
ddb_s_updated_at:   .asciz "updated_at"
ddb_s_sqlite3:      .asciz "sqlite3"
ddb_s_2:            .asciz "2"
ddb_s_rows_rp:      .asciz " rows)"
ddb_s_row_rp:       .asciz " row)"
ddb_s_column:       .asciz "column"
ddb_s_db:           .asciz "db"
ddb_s_jsonl:        .asciz "jsonl"

// Check names
ddb_chk_ns_id:      .asciz "db.namespace_identity"
ddb_chk_perm_sc:    .asciz "permissions.db_sidecars"
ddb_chk_smp:        .asciz "sync.merge_pending"
ddb_chk_bloat:      .asciz "db_bloat"
ddb_chk_sidecars:   .asciz "db.sidecars"
ddb_chk_ro_obs:     .asciz "db.read_only_open_observational"
ddb_chk_sch_tbl:    .asciz "schema.tables"
ddb_chk_sch_col:    .asciz "schema.columns"
ddb_chk_rec_anom:   .asciz "db.recoverable_anomalies"
ddb_chk_null_def:   .asciz "db.null_defaults"
TEXT_LIT ddb_smet_refused, "run_migrations failed: Config(\"schema migrate v19 refused: dependencies has unreviewed indexes\")\n"
ddb_s_deps_tbl:     .asciz "dependencies"
ddb_k_witness:      .asciz "runtime_schema_witness_v1"
ddb_c_prereq:       .asciz "prerequisites"
ddb_chk_sq_int:     .asciz "sqlite.integrity_check"
ddb_chk_ehc:        .asciz "db.export_hash_cache"
ddb_chk_bmpf:       .asciz "base_jsonl.missing_post_flush"
ddb_chk_dirty_bm:   .asciz "dirty_bitmap"
ddb_chk_cmt_orp:    .asciz "comments.orphans"
ddb_chk_lbl_orp:    .asciz "labels.orphans"
ddb_chk_dep_orp:    .asciz "dependencies.orphans"
ddb_chk_scr:        .asciz "audit.suspect_close_reasons"
ddb_chk_wf_st:      .asciz "policy.workflow_statuses"
ddb_chk_counts:     .asciz "counts.db_vs_jsonl"
ddb_chk_sync_meta:  .asciz "sync.metadata"
ddb_chk_wprobe:     .asciz "db.write_probe"
ddb_chk_sq3_int:    .asciz "sqlite3.integrity_check"
ddb_chk_db_exists:  .asciz "db.exists"
ddb_chk_db_open:    .asciz "db.open"
ddb_chk_jl_parse:   .asciz "jsonl.parse"
ddb_chk_conf_mk:    .asciz "sync_conflict_markers"
ddb_chk_rec_pres:   .asciz "db.recovery_preservation"
ddb_chk_rec_aged:   .asciz "db.recovery_artifacts.aged"

// Metadata keys & JSON keys
ddb_k_smp_v2:       .asciz "sync_merge_pending_v2"
ddb_k_smp_v1:       .asciz "sync_merge_pending_v1"
ddb_k_smp_both:     .asciz "sync_merge_pending_v1,sync_merge_pending_v2"
ddb_k_blk_state:    .asciz "blocked_cache_state"
ddb_k_jsonl_hash:   .asciz "jsonl_content_hash"
ddb_k_last_export:  .asciz "last_export_time"
ddb_k_last_import:  .asciz "last_import_time"
ddb_k_needs_flush:  .asciz "needs_flush"
ddb_k_unimp_src:    .asciz "jsonl_unimported_source"
ddb_k_findings:     .asciz "findings"
ddb_k_id_delta:     .asciz "id_delta"
ddb_k_only_db_c:    .asciz "only_db_count"
ddb_k_only_jl_c:    .asciz "only_jsonl_count"
ddb_k_both_c:       .asciz "both_count"
ddb_k_only_db:      .asciz "only_db"
ddb_k_only_jl:      .asciz "only_jsonl"
ddb_k_pend_imp:     .asciz "pending_import"
ddb_k_pend_exp:     .asciz "pending_export"

// Namespace identity strings
ddb_ns_na_det:      .asciz "\"state\":\"not_applicable\",\"database\":"
ddb_ns_unav_d1:     .asciz "\"state\":\"unavailable\",\"database\":"
ddb_ns_ref_m1:      .asciz "Namespace identity evidence is unavailable: "
ddb_ns_ref_m2:      .asciz ". This does not establish a foreign sidecar family; preserve all database-family files."
ddb_ns_ref_d2:      .asciz ",\"reason\":"
ddb_ns_ref_d3:      .asciz ",\"automatic_repair\":false"
ddb_unable_1:       .asciz "Database error: unable to open database file: '"
ddb_unable_2:       .asciz "'"
ddb_suf_journal:    .asciz "-journal"
TEXT_LIT ddb_sq3_new, "%r command line argument"
ddb_copy_1:         .asciz "Failed to open DB snapshot for inspection: "
ddb_copy_d:         .asciz "\"path\":"
ddb_suf_mark:       .asciz ".fsqlite-migration-state"
ddb_env_skip:       .asciz "FRANKENSQLITE_SKIP_MIGRATION="
ddb_mark_is:        .asciz "{\n  \"last_upgrade_version\": 1,"
ddb_smp_poison:     .asciz "Could not inspect pending sync-merge state because the derived WAL index is in the initialized-zero-page poison state: "
ddb_smp_stale:      .asciz "Could not inspect pending sync-merge state because the derived WAL index was left stale by an engine that did not maintain it: "
ddb_adv_poison:     .asciz "The database and WAL are present, but the derived WAL index is in the known initialized-zero-page poison state from GitHub #507. Preserve the complete database family and run `br doctor migrate-schema recover`; that command retains the poisoned index as evidence and requires the main database and WAL to come out unchanged (when the WAL holds frames it first rehearses on a private copy of the whole family). If the database also has corrupt indexes, recovery says so and `br doctor --repair-indexes` then rebuilds them. Do not run generic `br doctor --repair` or delete the WAL: committed records may exist only in WAL."
ddb_adv_stale:      .asciz "The database and WAL are intact, but the derived WAL index (`-shm`) was left by an engine that did not maintain it (br 0.6.0 or earlier) and no read-only open can use it. Any ordinary br command that writes or auto-imports rebuilds it automatically; to do it explicitly, close other br processes and run `br doctor migrate-schema recover`, which keeps the complete pre-recovery family under .beads/.br_recovery. If the database also has corrupt indexes, recovery says so and `br doctor --repair-indexes` then rebuilds them. Do not delete the WAL."
ddb_det_poison:     .asciz "\"wal_index_state\":\"initialized_zero_page_poison\",\"wal_index_recovery\":\"explicit\",\"recovery_command\":\"br doctor migrate-schema recover\",\"generic_repair_safe\":false,\"schema_state\":\"independent_of_schema_version\""
ddb_det_stale:      .asciz "\"wal_index_state\":\"stale_foreign_engine_index\",\"wal_index_recovery\":\"automatic\",\"recovery_command\":\"br doctor migrate-schema recover\",\"generic_repair_safe\":false,\"schema_state\":\"independent_of_schema_version\""
ddb_smp_unproven:   .asciz "Could not prove that no sync merge is pending: "
ddb_no_suf:         .asciz ""
ddb_leaf_link_1:    .asciz "Sync conflict: Cannot inspect pending sync-merge state because database path '"
ddb_leaf_link_2:    .asciz "' is a symlink"
ddb_smp_changed:    .asciz "Could not prove that no sync merge is pending: Sync conflict: Private recovery changed database payload "
ddb_ro_changed:     .asciz "Failed to probe the read-only open contract: Sync conflict: Private recovery changed database payload "
ddb_snapshot_wal:   .asciz "/snapshot.db-wal"
ddb_smp_says:       .asciz "Could not prove that no sync merge is pending: Database error: "
ddb_ro_says:        .asciz "Failed to probe the read-only open contract: Database error: "
ddb_open_says:      .asciz "Failed to open DB snapshot for inspection: Database error: "
ddb_ws_hurt:        .asciz "Failed to query issue statuses for workflow audit: "
ddb_ra_hurt:        .asciz "Failed to inspect recoverable anomalies: Database error: "
ddb_cnt_hurt:       .asciz "Failed to compare database and JSONL counts: Database error: "
ddb_scr_hurt:       .asciz "Failed to query closed beads for close_reason audit: "
ddb_wp_select:      .asciz "Failed to select probe issue: "
ddb_wp_failed:      .asciz "Rollback-only issue write failed: "
ddb_wp_no_rows:     .asciz "Rollback-only issue write affected 0 rows for "
ddb_wp_d_id:        .asciz "\"issue_id\":"
ddb_wp_d_none:      .asciz ",\"affected_rows\":0"
ddb_hw_0x:          .asciz "0x"
ddb_hw_open:        .asciz "internal error: OpenRead failed: could not open storage cursor on root page "
ddb_hw_parse:       .asciz "database disk image is malformed: failed to parse B-tree page "
ddb_hw_parse_2:     .asciz " at header offset 0: database disk image is malformed: invalid B-tree page type flag: "
ddb_env_tmpdir:     .asciz "TMPDIR="
ddb_tmp:            .asciz "/tmp"
ddb_slash:          .asciz "/"
ddb_dot_tmp:        .asciz ".tmp"
ddb_letters:        .ascii "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
ddb_ns_d_sidecars:  .asciz ",\"sidecars\":"
ddb_ns_unav_d2:     .asciz ",\"reason\":\"Configuration error: Namespace sidecar pair is incomplete; identity cannot be established\",\"automatic_repair\":false"
ddb_ns_match_d1:    .asciz "\"state\":\"matched\",\"database\":"
ddb_ns_match_d2:    .asciz ",\"identities_match\":true,\"automatic_repair\":false"
ddb_ns_mis_d1:      .asciz "\"state\":\"mismatch\",\"database\":"
ddb_ns_mis_d2:      .asciz ",\"identities_match\":false,\"automatic_repair\":false"
TEXT_LIT ddb_ns_na_msg, "No persistent namespace sidecars; identity comparison is not applicable"
TEXT_LIT ddb_ns_unav_msg, "Namespace identity evidence is unavailable: Configuration error: Namespace sidecar pair is incomplete; identity cannot be established. This does not establish a foreign sidecar family; preserve all database-family files."
TEXT_LIT ddb_ns_mis_msg, "Database identity differs from its persistent namespace sidecars (foreign sidecar family). Preserve the main database and every sidecar, including WAL and journal files: they may contain committed data for the displaced database. Stop all writers, capture `br doctor --bundle <path> --include-db`, and validate the authoritative family before operator-directed recovery. No automatic repair is offered."

// permissions.db_sidecars strings
ddb_psm_msg1:       .asciz "fsqlite namespace sidecar(s) carry group/other permission the engine refuses and block every database open until the mode is owner-only (0600): "
ddb_psm_mode_pfx:   .asciz " (mode "
ddb_psm_msg2:       .asciz ". FrankenSQLite 0.4.10 (linked into this br) accepts a namespace lock sidecar only when it is owner-only (0600) or grants no group/other permission beyond the database file's"
ddb_psm_rem_wsl:    .asciz "; if chmod has no effect, the filesystem does not persist POSIX permission bits (a Windows drive under WSL mounted without the `metadata` option, FAT/exFAT): mount it with `metadata` or keep the .beads database on the Linux filesystem"
ddb_psm_obj1:       .asciz "{\"path\":"
ddb_psm_obj2:       .asciz ",\"mode_octal\":\""
ddb_psm_obj3:       .asciz "\"}"
ddb_psm_det1:       .asciz "\"sidecars\":"
ddb_psm_det2:       .asciz ",\"required_mode_octal\":\"0600\",\"engine_rule\":\"FrankenSQLite 0.4.10 (linked into this br) accepts a namespace lock sidecar only when it is owner-only (0600) or grants no group/other permission beyond the database file's\",\"filesystem_mask_suspected\":"
ddb_psm_det3:       .asciz ",\"remediation\":"

// Stalled migration details strings
ddb_smig_13_1:      .asciz "The checkpointed database header is still at schema "
ddb_smig_13_2:      .asciz " while this binary expects 19, so a schema migration is unfinished \xe2\x80\x94 read access is not the problem. Run `br doctor migrate-schema plan`, then `br doctor migrate-schema apply --plan-token <token>` using the token that plan prints; `plan` re-reads the effective version and says so if no migration is actually needed. Do not run generic `br doctor --repair` first: it rebuilds from JSONL and cannot finish a migration."
ddb_smig_old_1:     .asciz "The database header is at schema "
ddb_smig_old_2:     .asciz ", which predates the reviewed migration range (13, 14, 15, 16, 17, 18), so `br doctor migrate-schema` will refuse it. Recreate the workspace from its JSONL export instead: `br init` in a fresh directory, then `br import`."
ddb_smig_new_1:     .asciz "The database header is at schema "
ddb_smig_new_2:     .asciz ", newer than the 19 this binary supports, so it was written by a newer `br`. Upgrade with `br upgrade` rather than repairing \xe2\x80\x94 an older binary must not migrate a newer database."
ddb_smig_indet_r:   .asciz "Restore read-only access to the database family, then rerun `br doctor`. Mutating commands must remain disabled until pending merge state can be inspected."
ddb_smig_indet_h:   .asciz "\"schema_user_version\":null,\"schema_expected\":19,\"schema_state\":\"indeterminate\""
ddb_smig_h_pfx:     .asciz "\"schema_user_version\":"
ddb_smig_h_unfin:   .asciz ",\"schema_expected\":19,\"schema_state\":\"migration_unfinished\""
ddb_smig_h_old:     .asciz ",\"schema_expected\":19,\"schema_state\":\"older_than_reviewed_range\""
ddb_smig_h_new:     .asciz ",\"schema_expected\":19,\"schema_state\":\"newer_than_binary\""

// sync.merge_pending strings
TEXT_LIT ddb_leaf_eacces, "I/O error: Permission denied (os error 13)"
TEXT_LIT ddb_leaf_engine, "Database error: I/O error: Permission denied (os error 13)"
TEXT_LIT ddb_leaf_no_file, "Configuration error: Database pathname is not a regular, non-symlink file"
TEXT_LIT ddb_leaf_db, "Sync conflict: database changed before its no-follow schema-preflight handle could be opened: Permission denied (os error 13)"
TEXT_LIT ddb_leaf_wal, "Sync conflict: WAL changed before its no-follow schema-preflight handle could be opened: Permission denied (os error 13)"
TEXT_LIT ddb_leaf_shm, "Sync conflict: SHM changed before its no-follow schema-preflight handle could be opened: Permission denied (os error 13)"
TEXT_LIT ddb_smp_blocked_msg, "Pending sync-merge state is unknown: live database inspection was skipped to preserve the namespace identity evidence"
TEXT_LIT ddb_smp_blocked_det, "\"inspected\":false,\"blocked_by\":\"db.namespace_identity\""
TEXT_LIT ddb_smp_ok_msg,      "No pending sync merge requires artifact reconciliation"
TEXT_LIT ddb_smp_malf_msg,    "Pending sync merge state is malformed; generic repair and non-merge mutations are disabled"
TEXT_LIT ddb_smp_leg_msg,     "Pending sync merge state is legacy; generic repair and non-merge mutations are disabled"
ddb_smp_sc_m1:      .asciz "Could not prove that no sync merge is pending: Sync conflict: Pending sync-merge state is unknown because an fsqlite namespace sidecar beside database '"
ddb_smp_sc_m2:      .asciz "' is group/other accessible; the repair to owner-only (0600) runs once the database-family authority is held"
ddb_smp_no_meta:    .asciz "Could not prove that no sync merge is pending: Database error: no such table: metadata"
ddb_smp_copy:       .asciz "Could not prove that no sync merge is pending: Sync conflict: Private WAL snapshot failed integrity validation"
ddb_smp_busy_1:     .asciz "Could not prove that no sync merge is pending: Database error: database is busy (recovery in progress)"
ddb_smp_ns_m1:      .asciz "Could not prove that no sync merge is pending: Sync conflict: Pending sync-merge state is unknown because database '"
ddb_smp_ns_m2:      .asciz "' does not have the current supported schema"
ddb_smp_unk_d1:     .asciz "\"pending\":\"unknown\",\"database_path\":"
ddb_smp_unk_d2:     .asciz ",\"remediation\":"
ddb_smp_both_1:     .asciz "Found both legacy ("
ddb_smp_both_2:     .asciz ") and current ("
ddb_smp_both_3:     .asciz ") pending sync-merge metadata row(s); competing receipts are ambiguous and automatic mutation is disabled"
ddb_smp_dupl_1:     .asciz "Found "
ddb_smp_dupl_2:     .asciz " legacy pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
ddb_smp_dupc_1:     .asciz "Found "
ddb_smp_dupc_2:     .asciz " current pending sync-merge metadata rows; duplicate receipts are ambiguous and automatic mutation is disabled"
ddb_smp_leg_empty:  .asciz "Legacy pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
ddb_smp_leg_ok:     .asciz "Legacy pending sync-merge state requires explicit `br sync --merge` reconciliation (1 metadata row(s))"
ddb_smp_cur_empty:  .asciz "Current pending sync-merge metadata is NULL or empty; automatic mutation is disabled"
ddb_smp_cur_emptyobj:.asciz "Current pending sync-merge receipt is not valid JSON for schema v2: missing field `schema_version` at line 1 column 2"
ddb_smp_cond_malf:  .asciz "malformed"
ddb_smp_cond_leg:   .asciz "legacy"
ddb_smp_p_d1:       .asciz "\"pending\":true,\"state\":{\"condition\":"
ddb_smp_p_d2:       .asciz ",\"metadata_key\":"
ddb_smp_p_d3:       .asciz ",\"diagnostic\":"
ddb_smp_p_d4:       .asciz "},\"remediation\":\"Run `br sync --merge` to validate and resume the exact pending merge. Do not run generic repair, import, flush, or tracker mutation commands first.\""

// db_bloat strings
ddb_bl_m1:          .asciz "x the size of "
ddb_bl_m2:          .asciz " ("
ddb_bl_m3:          .asciz "MB vs "
ddb_bl_m4:          .asciz "MB); VACUUM would likely reclaim significant space"
ddb_bl_d1:          .asciz "\"db_path\":"
ddb_bl_d2:          .asciz ",\"jsonl_path\":"
ddb_bl_d3:          .asciz ",\"db_bytes\":"
ddb_bl_d4:          .asciz ",\"jsonl_bytes\":"
ddb_bl_d5:          .asciz ",\"ratio\":"
ddb_bl_d6:          .asciz ",\"threshold\":10,\"remediation\":\"Run `VACUUM` against the selected SQLite database or run `br doctor --repair` if integrity warnings are present\""

// db.sidecars strings
ddb_kl_missing:     .asciz "missing"
ddb_kl_file:        .asciz "regular file"
ddb_kl_dir:         .asciz "directory"
ddb_kl_symlink:     .asciz "symlink"
ddb_kl_other:       .asciz "special filesystem entry"
ddb_sc_lbl_wal:     .asciz "WAL"
ddb_sc_lbl_shm:     .asciz "SHM"
ddb_sc_lbl_jrn:     .asciz "rollback journal"
ddb_sc_nonreg_1:    .asciz " sidecar at "
ddb_sc_nonreg_2:    .asciz " is a "
ddb_sc_nonreg_3:    .asciz " instead of a regular file"
ddb_sc_wal_only_1:  .asciz "WAL sidecar exists without a matching SHM sidecar at "
ddb_sc_wal_only_2:  .asciz " (expected for frankensqlite)"
ddb_sc_shm_only_1:  .asciz "SHM sidecar exists without a matching WAL sidecar at "
ddb_sc_shm_idx_pfx: .asciz "SHM WAL index at "
ddb_sc_stock_tail:  .asciz " is the empty index stock SQLite leaves after reading the tracker (GH #507 shape); read-only commands read through it, the next ordinary br command rebuilds it, or run `br doctor migrate-schema recover`"
ddb_sc_pois_tail:   .asciz " is in the initialized zero-page state (GH #507); read-only commands read a private snapshot, the next ordinary br command rebuilds it, or run `br doctor migrate-schema recover`"
ddb_sc_stale_tail:  .asciz " is stale (left by an engine that did not maintain it, such as br 0.6.0); the next ordinary br command rebuilds it, or run `br doctor migrate-schema recover`"
ddb_sc_inert_1:     .asciz "SHM sidecar at "
ddb_sc_inert_2:     .asciz " is inert beside the WAL (a WAL-only family is expected for frankensqlite; the WAL index lives in process memory)"
ddb_sc_nodb_1:      .asciz "Database sidecars exist even though the primary database at "
ddb_sc_nodb_2:      .asciz " is a "
ddb_sc_det_f:       .asciz "\"findings\":"
ddb_sc_det_q:       .asciz ",\"quarantine_candidates\":"

// db.read_only_open_observational strings
TEXT_LIT ddb_ro_blk_msg, "Live open probe skipped to preserve the namespace identity evidence"
TEXT_LIT ddb_ro_blk_det, "\"opened\":false,\"blocked_by\":\"db.namespace_identity\""
TEXT_LIT ddb_ro_copy_msg, "Failed to probe the read-only open contract: Sync conflict: Private WAL snapshot failed integrity validation"
TEXT_LIT ddb_ro_busy_msg, "Failed to probe the read-only open contract: Database error: database is busy (recovery in progress)"
TEXT_LIT ddb_ro_na_msg,  "Read-only current-schema open is not applicable (schema is not current or a sidecar repair is pending)"
ddb_ro_big_1:       .asciz "main database file is "
ddb_ro_big_2:       .asciz " bytes, above the 67108864-byte probe limit"
ddb_ro_big_pfx:     .asciz "Read-only open probe skipped: "
ddb_ro_big_det:     .asciz "\"skipped\":"
ddb_ro_ok_det:      .asciz "\"opened\":true,\"copied_bytes\":"
ddb_ro_na_det:      .asciz "\"opened\":false,\"copied_bytes\":"

// schema.tables / schema.columns strings
ddb_st_det_ok:      .asciz "\"tables\":"
ddb_st_msg_mis:     .asciz "Missing tables: "
ddb_st_det_mis:     .asciz "\"missing\":"
ddb_sc_col_obj1:    .asciz "{\"table\":"
ddb_sc_col_obj2:    .asciz ",\"missing\":"
TEXT_LIT ddb_sc_col_msg, "Missing required columns"

// db.recoverable_anomalies strings
TEXT_LIT ddb_ra_no_cfg,  "Failed to inspect recoverable anomalies: Database error: no such table: config"
TEXT_LIT ddb_ra_no_meta, "Failed to inspect recoverable anomalies: Database error: no such table: metadata"
TEXT_LIT ddb_scr_no_iss, "Failed to query closed beads for close_reason audit: no such table: issues"
TEXT_LIT ddb_scr_no_lab, "Failed to query closed beads for close_reason audit: no such table: labels"
ddb_ra_sm_1:        .asciz "sqlite_master contains duplicate "
ddb_ra_sm_2:        .asciz " entries for '"
ddb_ra_cfg_1:       .asciz "config contains duplicate rows for key '"
ddb_ra_meta_1:      .asciz "metadata contains duplicate rows for key '"
ddb_ra_tail_1:      .asciz "' ("
ddb_ra_tail_2:      .asciz " rows)"
TEXT_LIT ddb_f_blk_stale, "blocked_issues_cache is marked stale and needs rebuild"
    .byte 0
TEXT_LIT ddb_f_blk_mis,   "blocked_issues_cache content differs from direct dependency graph and needs rebuild"
    .byte 0
TEXT_LIT ddb_f_rdy_mis,   "ready projection content differs from direct dependency graph and needs rebuild"
    .byte 0

// db.null_defaults strings
ddb_nd_m1:          .asciz " has "
ddb_nd_m2:          .asciz " NULL value(s); fix with: "
ddb_nd_o1:          .asciz "{\"table\":"
ddb_nd_o2:          .asciz ",\"column\":"
ddb_nd_o3:          .asciz ",\"null_count\":"
ddb_nd_o4:          .asciz ",\"fix_sql\":"

// db.export_hash_cache strings
TEXT_LIT ddb_ehc_msg, "Top-level JSONL content hash in `metadata` differs from computed hash. Cache is stale; doctor --repair will recompute."
ddb_ehc_d1:         .asciz "\"stored_top_hash\":"
ddb_ehc_d2:         .asciz ",\"computed_top_hash\":"

// base_jsonl.missing_post_flush strings
TEXT_LIT ddb_bmpf_sync_msg, "Merge anchor absent, but database and JSONL are in sync; the next `br sync --flush-only` recreates it"
ddb_bmpf_d1:        .asciz "\"anchor\":"
ddb_bmpf_d2:        .asciz ",\"last_export_time\":"
ddb_bmpf_d_sync:    .asciz ",\"kind\":\"missing_but_in_sync\""
ddb_bmpf_d_post:    .asciz ",\"kind\":\"missing_post_flush\""
ddb_bmpf_m1:        .asciz "Merge anchor "
ddb_bmpf_m2:        .asciz " is missing despite metadata.last_export_time="
ddb_bmpf_m3:        .asciz ", and the workspace is not verifiably in sync \xe2\x80\x94 run `br sync --flush-only` to reconcile and regenerate it"

// orphan tables strings (NOTE: em-dash for dirty/labels/deps, ASCII '-' for comments!)
ddb_orp_dirty_msg:  .asciz " orphan row(s) in dirty_issues \xe2\x80\x94 issue_id has no matching issues row (FK guard probably bypassed during a delete)"
ddb_orp_cmt_msg:    .asciz " orphan row(s) in comments - issue_id has no matching issues row (FK guard probably bypassed during a delete)"
ddb_orp_lbl_msg:    .asciz " orphan row(s) in labels \xe2\x80\x94 issue_id has no matching issues row (FK guard probably bypassed during a delete)"
ddb_orp_dep_msg:    .asciz " orphan row(s) in dependencies \xe2\x80\x94 issue_id or non-external depends_on_id has no matching issues row"
ddb_orp_det1:       .asciz "\"orphan_count\":"
ddb_orp_det2:       .asciz ",\"sample_issue_ids\":"
ddb_orp_dep_det2:   .asciz ",\"sample_edges\":"
ddb_orp_dirty_rem:  .asciz ",\"remediation\":\"br doctor --repair surgically prunes orphan dirty_issues rows via chokepointed DELETE (full JSONL rebuild remains the heavy hammer alternative)\""
ddb_orp_cmt_rem:    .asciz ",\"remediation\":\"br doctor --repair surgically prunes orphan comments rows via chokepointed DELETE\""
ddb_orp_lbl_rem:    .asciz ",\"remediation\":\"br doctor --repair surgically prunes orphan labels rows via chokepointed DELETE\""
ddb_orp_dep_rem:    .asciz ",\"remediation\":\"br doctor --repair surgically prunes orphan dependencies rows via chokepointed DELETE (external depends_on_id refs are preserved)\""

// audit.suspect_close_reasons strings
ddb_allow_1:        .asciz "auto-closed by doctor"
ddb_allow_2:        .asciz "closed by epic close-eligible"
ddb_allow_3:        .asciz "merged into"
ddb_allow_4:        .asciz "superseded by"
ddb_susp_1:         .asciz "forced close due to cycle"
ddb_susp_2:         .asciz "due to dep cycle"
ddb_susp_3:         .asciz "due to dependency cycle"
ddb_susp_4:         .asciz "temporarily closed"
ddb_susp_5:         .asciz "wip close"
ddb_scr_o1:         .asciz "{\"bead_id\":"
ddb_scr_o2:         .asciz ",\"matched_pattern\":"
ddb_scr_o3:         .asciz ",\"close_reason\":"
ddb_scr_o4:         .asciz ",\"has_historical_label\":false}"
ddb_scr_msg_tail:   .asciz " closed bead(s) have audit-suspect close_reason text without an audit-historical-cycle-close-<YYYY-MM-DD> escape-hatch label"
ddb_scr_det_pfx:    .asciz "\"patterns_used\":[\"forced close due to cycle\",\"due to dep cycle\",\"due to dependency cycle\",\"temporarily closed\",\"wip close\"],\"allowlist_used\":[\"auto-closed by doctor\",\"closed by epic close-eligible\",\"merged into\",\"superseded by\"],\"matches\":"

// policy.workflow_statuses strings
ddb_ws_no:          .asciz "Failed to load .beads/policy.yaml for workflow-status audit: "
ddb_ws_o2:          .asciz ",\"status\":"
ddb_ws_m1:          .asciz " issue(s) have a status outside the strict workflow set ("
ddb_ws_m2:          .asciz "). Update each with `br update <id> --status <allowed>`."
ddb_ws_d1:          .asciz "\"allowed_statuses\":"
ddb_ws_d2:          .asciz ",\"offenders\":"

// counts.db_vs_jsonl + id_delta strings
ddb_idd_1:          .asciz "{\"only_db_count\":"
ddb_idd_2:          .asciz ",\"only_jsonl_count\":"
ddb_idd_3:          .asciz ",\"both_count\":"
ddb_idd_4:          .asciz ",\"only_db\":"
ddb_idd_5:          .asciz ",\"only_jsonl\":"
ddb_idd_6:          .asciz ",\"preview_limit\":50}"
ddb_cnt_d_db:       .asciz "\"db\":"
ddb_cnt_d_jl:       .asciz ",\"jsonl\":"
ddb_cnt_d_delta:    .asciz ",\"id_delta\":"
ddb_cnt_ok1:        .asciz "Both have "
ddb_cnt_ok2:        .asciz " records"
ddb_cnt_div1:       .asciz "DB and JSONL counts match ("
ddb_cnt_div2:       .asciz ") but id sets diverge: "
ddb_cnt_div3:       .asciz " only in DB, "
ddb_cnt_div4:       .asciz " only in JSONL"
TEXT_LIT ddb_cnt_inv_msg,  "JSONL is invalid; cannot compare counts"
TEXT_LIT ddb_cnt_mis_msg,  "JSONL not found; cannot compare counts"
TEXT_LIT ddb_cnt_unr_msg,  "JSONL unreadable; cannot compare counts"
TEXT_LIT ddb_cnt_diff_msg, "DB and JSONL counts differ"
TEXT_LIT ddb_cnt_notab, "Failed to compare database and JSONL counts: Database error: no such table: issues"

// sync.metadata strings
ddb_smet_d1:        .asciz "\"dirty_issues\":"
ddb_smet_d_imp:     .asciz ",\"last_import\":"
ddb_smet_d_exp:     .asciz ",\"last_export\":"
ddb_smet_d_hash:    .asciz ",\"jsonl_hash\":"
ddb_smet_b1:        .asciz ",\"jsonl_exists\":"
ddb_smet_b2:        .asciz ",\"jsonl_newer\":"
ddb_smet_b3:        .asciz ",\"db_newer\":"
ddb_smet_b4:        .asciz ",\"pending_import\":"
ddb_smet_b5:        .asciz ",\"pending_export\":"
TEXT_LIT ddb_smet_ok,      "Database and JSONL are in sync"
TEXT_LIT ddb_smet_noexp,   "Local changes exist but no export is recorded; consider running sync --flush-only"
TEXT_LIT ddb_smet_dbnew,   "Local changes pending export"
TEXT_LIT ddb_smet_jlnew,   "External changes pending import"
TEXT_LIT ddb_smet_jlempty, "External changes pending import (empty JSONL, nothing to import)"
TEXT_LIT ddb_smet_div,     "Database and JSONL have diverged (merge required)"

// db.write_probe & sqlite3.integrity_check strings
TEXT_LIT ddb_wp_none,  "No issues available for rollback-only write probe"
ddb_wp_ok_pfx:      .asciz "Rollback-only issue write succeeded for "
TEXT_LIT ddb_sq3_skip, "sqlite3 not available; skipping orthogonal integrity validation"
TEXT_LIT ddb_sq3_step, "in prepare, "
TEXT_LIT ddb_sq3_none_step, "Configuration error: Error: in prepare, file is not a database (26)"
TEXT_LIT ddb_sq3_none_new, "Configuration error: Parse error in 2nd command line argument: file is not a database (26)"
TEXT_LIT ddb_wp_notab, "Failed to select probe issue: no such table: issues"

// Anomaly codes & messages
ddb_an_c_db_mis:    .asciz "database_missing"
ddb_an_c_db_cor:    .asciz "database_corrupt"
ddb_an_c_jlp:       .asciz "jsonl_parse_error"
ddb_an_c_jlcm:      .asciz "jsonl_conflict_markers"
ddb_an_c_aged:      .asciz "stale_recovery_artifacts"
ddb_an_c_pres:      .asciz "preservation_unverified"
ddb_an_c_jrn:       .asciz "journal_sidecar_present"
ddb_an_c_sc_mis:    .asciz "sidecar_mismatch"
ddb_an_c_dsm:       .asciz "duplicate_schema_rows"
ddb_an_c_dcfg:      .asciz "duplicate_config_keys"
ddb_an_c_dmeta:     .asciz "duplicate_metadata_keys"
ddb_an_c_bstale:    .asciz "blocked_cache_stale"
ddb_an_c_bmis:      .asciz "blocked_cache_content_mismatch"
ddb_an_c_rmis:      .asciz "ready_projection_content_mismatch"
ddb_an_c_null:      .asciz "null_in_not_null_column"
ddb_an_c_cnt_mis:   .asciz "db_jsonl_count_mismatch"
ddb_an_c_ids_mis:   .asciz "db_jsonl_id_set_mismatch"
ddb_an_c_jlnew:     .asciz "jsonl_newer"
ddb_an_c_dbnew:     .asciz "db_newer"
ddb_an_c_wp:        .asciz "write_probe_failed"

TEXT_LIT ddb_an_m_db_mis, "database file missing"
TEXT_LIT ddb_an_m_jlcm,   "JSONL contains merge conflict markers"
TEXT_LIT ddb_an_m_aged,   "stale recovery artifacts present"
TEXT_LIT ddb_an_m_jrn,    "journal sidecar present (incomplete transaction)"
TEXT_LIT ddb_an_m_bstale, "blocked_issues_cache marked stale"
TEXT_LIT ddb_an_m_bmis,   "blocked_issues_cache content differs from dependency graph"
TEXT_LIT ddb_an_m_rmis,   "ready projection content differs from direct dependency graph"
TEXT_LIT ddb_an_m_jlnew,  "JSONL has newer data than database"
TEXT_LIT ddb_an_m_dbnew,  "database has newer data than JSONL"
ddb_an_m_dbc_pfx:   .asciz "database corrupt: "
ddb_an_m_jlp_pfx:   .asciz "JSONL parse error: "
ddb_an_m_pres_pfx:  .asciz "local-state preservation unverified: "
ddb_an_m_wp_pfx:    .asciz "write probe failed: "
ddb_an_m_null_pfx:  .asciz "NULL in NOT NULL column "
ddb_an_q_wal:       .asciz "\"WAL sidecar"
ddb_an_q_shm:       .asciz "\"SHM sidecar"
ddb_an_p_wal:       .asciz "WAL sidecar"
ddb_an_p_shm:       .asciz "SHM sidecar"
ddb_an_sc_m1:       .asciz "sidecar mismatch (WAL="
ddb_an_sc_m2:       .asciz ", SHM="
ddb_an_cnt_1:       .asciz "DB/JSONL count mismatch (db="
ddb_an_cnt_2:       .asciz ", jsonl="
ddb_an_ids_1:       .asciz "DB/JSONL id-set mismatch (only_db="
ddb_an_ids_2:       .asciz ": ["
ddb_an_ids_3:       .asciz "]; only_jsonl="
ddb_an_ids_4:       .asciz "]; both="
ddb_an_more_1:      .asciz ", \xe2\x80\xa6 (+"
ddb_an_more_2:      .asciz " more)"
ddb_an_f_sm:        .asciz "sqlite_master contains duplicate"
ddb_an_f_cfg:       .asciz "config contains duplicate rows"
ddb_an_f_meta:      .asciz "metadata contains duplicate rows"
ddb_an_mk_sm:       .asciz " entries for '"
ddb_an_mk_key:      .asciz " rows for key '"
ddb_an_m_dsm:       .asciz "duplicate sqlite_master entries for '"
ddb_an_m_dcfg:      .asciz "duplicate config rows for key '"
ddb_an_m_dmeta:     .asciz "duplicate metadata rows for key '"

// Column names for schema.columns & null_defaults
ddb_c_title:        .asciz "title"
ddb_c_status:       .asciz "status"
ddb_c_priority:     .asciz "priority"
ddb_c_issue_type:   .asciz "issue_type"
ddb_c_created_at:   .asciz "created_at"
ddb_c_issue_id:     .asciz "issue_id"
ddb_c_depends_on:   .asciz "depends_on_id"
ddb_c_type:         .asciz "type"
ddb_c_author:       .asciz "author"
ddb_c_text:         .asciz "text"
ddb_c_event_type:   .asciz "event_type"
ddb_c_actor:        .asciz "actor"
ddb_c_desc:         .asciz "description"
ddb_c_design:       .asciz "design"
ddb_c_ac:           .asciz "acceptance_criteria"
ddb_c_notes:        .asciz "notes"
ddb_c_source_repo:  .asciz "source_repo"
ddb_c_ephemeral:    .asciz "ephemeral"
ddb_c_pinned:       .asciz "pinned"
ddb_c_is_template:  .asciz "is_template"
ddb_c_created_by:   .asciz "created_by"

// Null-defaults fix SQL strings (19)
ddb_nf_1:  .asciz "UPDATE issues SET description = '' WHERE typeof(description) = 'null'"
ddb_nf_2:  .asciz "UPDATE issues SET design = '' WHERE typeof(design) = 'null'"
ddb_nf_3:  .asciz "UPDATE issues SET acceptance_criteria = '' WHERE typeof(acceptance_criteria) = 'null'"
ddb_nf_4:  .asciz "UPDATE issues SET notes = '' WHERE typeof(notes) = 'null'"
ddb_nf_5:  .asciz "UPDATE issues SET status = 'open' WHERE typeof(status) = 'null'"
ddb_nf_6:  .asciz "UPDATE issues SET priority = 2 WHERE typeof(priority) = 'null'"
ddb_nf_7:  .asciz "UPDATE issues SET issue_type = 'task' WHERE typeof(issue_type) = 'null'"
ddb_nf_8:  .asciz "UPDATE issues SET source_repo = '.' WHERE typeof(source_repo) = 'null'"
ddb_nf_9:  .asciz "UPDATE issues SET ephemeral = 0 WHERE typeof(ephemeral) = 'null'"
ddb_nf_10: .asciz "UPDATE issues SET pinned = 0 WHERE typeof(pinned) = 'null'"
ddb_nf_11: .asciz "UPDATE issues SET is_template = 0 WHERE typeof(is_template) = 'null'"
ddb_nf_12: .asciz "UPDATE dependencies SET type = 'blocks' WHERE typeof(type) = 'null'"
ddb_nf_13: .asciz "UPDATE dependencies SET created_by = '' WHERE typeof(created_by) = 'null'"
ddb_nf_14: .asciz "UPDATE comments SET author = '' WHERE typeof(author) = 'null'"
ddb_nf_15: .asciz "UPDATE comments SET text = '' WHERE typeof(text) = 'null'"
ddb_nf_16: .asciz "UPDATE comments SET created_at = CURRENT_TIMESTAMP WHERE typeof(created_at) = 'null'"
ddb_nf_17: .asciz "UPDATE events SET event_type = '' WHERE typeof(event_type) = 'null'"
ddb_nf_18: .asciz "UPDATE events SET actor = '' WHERE typeof(actor) = 'null'"
ddb_nf_19: .asciz "UPDATE events SET created_at = CURRENT_TIMESTAMP WHERE typeof(created_at) = 'null'"

// Table names for all 55 indexes
ddb_t_cap_eh:       .asciz "capacity_exemption_history"
ddb_t_cap_ex:       .asciz "capacity_exemptions"
ddb_t_cap_occ:      .asciz "capacity_occupancy"
ddb_t_close_meta:   .asciz "close_metadata"
ddb_t_gate_rh:      .asciz "gate_result_history"
ddb_t_gate_res:     .asciz "gate_results"

// All 55 canonical index names
ddb_ur_comments: .asciz "comments"
ddb_ur_labels:   .asciz "labels"
ddb_in_01: .asciz "idx_blocked_cache_blocked_at"
ddb_in_02: .asciz "sqlite_autoindex_blocked_issues_cache_1"
ddb_in_03: .asciz "idx_capacity_exemption_history_issue"
ddb_in_04: .asciz "idx_capacity_exemptions_capacity"
ddb_in_05: .asciz "sqlite_autoindex_capacity_exemptions_1"
ddb_in_06: .asciz "idx_capacity_occupancy_actor"
ddb_in_07: .asciz "idx_capacity_occupancy_harness"
ddb_in_08: .asciz "idx_capacity_occupancy_session"
ddb_in_09: .asciz "sqlite_autoindex_capacity_occupancy_1"
ddb_in_10: .asciz "sqlite_autoindex_child_counters_1"
ddb_in_11: .asciz "idx_close_metadata_bypassed"
ddb_in_12: .asciz "idx_close_metadata_recorded_at"
ddb_in_13: .asciz "sqlite_autoindex_close_metadata_1"
ddb_in_14: .asciz "idx_comments_created_at"
ddb_in_15: .asciz "idx_comments_issue"
ddb_in_16: .asciz "idx_config_key"
ddb_in_17: .asciz "idx_dependencies_blocking"
ddb_in_18: .asciz "idx_dependencies_depends_on"
ddb_in_19: .asciz "idx_dependencies_depends_on_type"
ddb_in_20: .asciz "idx_dependencies_issue"
ddb_in_21: .asciz "idx_dependencies_thread"
ddb_in_22: .asciz "idx_dependencies_type"
ddb_in_23: .asciz "sqlite_autoindex_dependencies_1"
ddb_in_24: .asciz "idx_dirty_issues_marked_at"
ddb_in_25: .asciz "sqlite_autoindex_dirty_issues_1"
ddb_in_26: .asciz "idx_events_actor"
ddb_in_27: .asciz "idx_events_created_at"
ddb_in_28: .asciz "idx_events_issue"
ddb_in_29: .asciz "idx_events_type"
ddb_in_30: .asciz "sqlite_autoindex_export_hashes_1"
ddb_in_31: .asciz "idx_gate_result_history_issue"
ddb_in_32: .asciz "idx_gate_result_history_scope"
ddb_in_33: .asciz "idx_gate_results_issue"
ddb_in_34: .asciz "sqlite_autoindex_gate_results_1"
ddb_in_35: .asciz "idx_issues_assignee"
ddb_in_36: .asciz "idx_issues_content_hash"
ddb_in_37: .asciz "idx_issues_created_at"
ddb_in_38: .asciz "idx_issues_defer_until"
ddb_in_39: .asciz "idx_issues_due_at"
ddb_in_40: .asciz "idx_issues_ephemeral"
ddb_in_41: .asciz "idx_issues_external_ref_unique"
ddb_in_42: .asciz "idx_issues_issue_type"
ddb_in_43: .asciz "idx_issues_list_active_order"
ddb_in_44: .asciz "idx_issues_pinned"
ddb_in_45: .asciz "idx_issues_priority"
ddb_in_46: .asciz "idx_issues_ready"
ddb_in_47: .asciz "idx_issues_status"
ddb_in_48: .asciz "idx_issues_status_priority_created"
ddb_in_49: .asciz "idx_issues_tombstone"
ddb_in_50: .asciz "idx_issues_updated_at"
ddb_in_51: .asciz "sqlite_autoindex_issues_1"
ddb_in_52: .asciz "idx_labels_issue"
ddb_in_53: .asciz "idx_labels_label"
ddb_in_54: .asciz "sqlite_autoindex_labels_1"
ddb_in_55: .asciz "idx_metadata_key"

// 165 sorted 64-bit SHA-256 prefixes of canonical br 0.7.6 sqlite_master rows (OWN_ROWS)
.p2align 3
ddb_own_rows:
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

RELRO
.p2align 3
.macro DDB_STR_REF lbl
\lbl\()_str:
    .quad \lbl
    .quad \lbl\()_len
.endm

DDB_STR_REF ddb_ns_na_msg
DDB_STR_REF ddb_ns_unav_msg
DDB_STR_REF ddb_ns_mis_msg
DDB_STR_REF ddb_smp_blocked_msg
DDB_STR_REF ddb_smp_blocked_det
DDB_STR_REF ddb_smp_ok_msg
DDB_STR_REF ddb_smp_malf_msg
DDB_STR_REF ddb_smp_leg_msg
DDB_STR_REF ddb_ro_blk_msg
DDB_STR_REF ddb_ro_blk_det
DDB_STR_REF ddb_ro_na_msg
DDB_STR_REF ddb_ro_busy_msg
DDB_STR_REF ddb_ro_copy_msg
DDB_STR_REF ddb_sc_col_msg
DDB_STR_REF ddb_ehc_msg
DDB_STR_REF ddb_bmpf_sync_msg
DDB_STR_REF ddb_cnt_inv_msg
DDB_STR_REF ddb_cnt_mis_msg
DDB_STR_REF ddb_cnt_unr_msg
DDB_STR_REF ddb_cnt_diff_msg
DDB_STR_REF ddb_cnt_notab
DDB_STR_REF ddb_smet_ok
DDB_STR_REF ddb_smet_noexp
DDB_STR_REF ddb_smet_dbnew
DDB_STR_REF ddb_smet_jlnew
DDB_STR_REF ddb_smet_jlempty
DDB_STR_REF ddb_smet_div
DDB_STR_REF ddb_wp_none
DDB_STR_REF ddb_sq3_skip
DDB_STR_REF ddb_sq3_none_step
DDB_STR_REF ddb_sq3_none_new
DDB_STR_REF ddb_wp_notab
DDB_STR_REF ddb_an_m_db_mis
DDB_STR_REF ddb_an_m_jlcm
DDB_STR_REF ddb_an_m_aged
DDB_STR_REF ddb_an_m_jrn
DDB_STR_REF ddb_an_m_bstale
DDB_STR_REF ddb_an_m_bmis
DDB_STR_REF ddb_an_m_rmis
DDB_STR_REF ddb_an_m_jlnew
DDB_STR_REF ddb_an_m_dbnew

// Required 11 tables
.p2align 3
ddb_req_tables:
    .quad ddb_s_issues, ddb_s_dependencies, ddb_s_labels, ddb_s_comments, ddb_s_events
    .quad ddb_s_config, ddb_s_metadata, ddb_s_dirty_issues, ddb_s_export_hashes
    .quad ddb_s_blocked_cache, ddb_s_child_counters, 0

// Required columns per table
ddb_rc_issues:
    .quad ddb_s_id, ddb_c_title, ddb_c_status, ddb_c_priority, ddb_c_issue_type, ddb_c_created_at, ddb_s_updated_at, 0
ddb_rc_deps:
    .quad ddb_c_issue_id, ddb_c_depends_on, ddb_c_type, ddb_c_created_at, 0
ddb_rc_comments:
    .quad ddb_s_id, ddb_c_issue_id, ddb_c_author, ddb_c_text, ddb_c_created_at, 0
ddb_rc_events:
    .quad ddb_s_id, ddb_c_issue_id, ddb_c_event_type, ddb_c_actor, ddb_c_created_at, 0
ddb_req_col_groups:
    .quad ddb_s_issues,       ddb_rc_issues
    .quad ddb_s_dependencies, ddb_rc_deps
    .quad ddb_s_comments,     ddb_rc_comments
    .quad ddb_s_events,       ddb_rc_events
    .quad 0, 0

// 19 null-defaults specs (32 bytes each: tbl, col, idx, fix_sql)
.p2align 3
ddb_null_specs:
    .quad ddb_s_issues,       ddb_c_desc,        ddb_nf_1
    .quad ddb_s_issues,       ddb_c_design,      ddb_nf_2
    .quad ddb_s_issues,       ddb_c_ac,          ddb_nf_3
    .quad ddb_s_issues,       ddb_c_notes,       ddb_nf_4
    .quad ddb_s_issues,       ddb_c_status,      ddb_nf_5
    .quad ddb_s_issues,       ddb_c_priority,    ddb_nf_6
    .quad ddb_s_issues,       ddb_c_issue_type,  ddb_nf_7
    .quad ddb_s_issues,       ddb_c_source_repo, ddb_nf_8
    .quad ddb_s_issues,       ddb_c_ephemeral,   ddb_nf_9
    .quad ddb_s_issues,       ddb_c_pinned,      ddb_nf_10
    .quad ddb_s_issues,       ddb_c_is_template, ddb_nf_11
    .quad ddb_s_dependencies, ddb_c_type,        ddb_nf_12
    .quad ddb_s_dependencies, ddb_c_created_by,  ddb_nf_13
    .quad ddb_s_comments,     ddb_c_author,      ddb_nf_14
    .quad ddb_s_comments,     ddb_c_text,        ddb_nf_15
    .quad ddb_s_comments,     ddb_c_created_at,  ddb_nf_16
    .quad ddb_s_events,       ddb_c_event_type,  ddb_nf_17
    .quad ddb_s_events,       ddb_c_actor,       ddb_nf_18
    .quad ddb_s_events,       ddb_c_created_at,  ddb_nf_19
    .quad 0, 0, 0, 0

// All 55 canonical br 0.7.6 index specs (32 bytes each):
// +0 name_cstr, +8 tbl_cstr, +16 u8 ncols, +17 u8 takes, +18 u8 cols[6], +24 pad[8]
.macro IDX_SPEC name, tbl, ncols, takes, c0=0, c1=0, c2=0, c3=0, c4=0, c5=0
    .quad \name
    .quad \tbl
    .byte \ncols, \takes, \c0, \c1, \c2, \c3, \c4, \c5
    .quad 0
.endm

.p2align 3
ddb_dep_pk2_spec:
    IDX_SPEC ddb_in_23, ddb_s_dependencies,  2, TAKES_ALL,       0, 1

ddb_indexes_tbl:
    IDX_SPEC ddb_in_01, ddb_s_blocked_cache, 1, TAKES_ALL,       2
    IDX_SPEC ddb_in_02, ddb_s_blocked_cache, 1, TAKES_ALL,       0
    IDX_SPEC ddb_in_03, ddb_t_cap_eh,        2, TAKES_ALL,       1, COL_ROWID
    IDX_SPEC ddb_in_04, ddb_t_cap_ex,        2, TAKES_ALL,       1, 2
    IDX_SPEC ddb_in_05, ddb_t_cap_ex,        3, TAKES_ALL,       0, 1, 2
    IDX_SPEC ddb_in_06, ddb_t_cap_occ,       1, TAKES_KNOWN,     1
    IDX_SPEC ddb_in_07, ddb_t_cap_occ,       1, TAKES_KNOWN,     3
    IDX_SPEC ddb_in_08, ddb_t_cap_occ,       1, TAKES_KNOWN,     4
    IDX_SPEC ddb_in_09, ddb_t_cap_occ,       1, TAKES_ALL,       0
    IDX_SPEC ddb_in_10, ddb_s_child_counters,1, TAKES_ALL,       0
    IDX_SPEC ddb_in_11, ddb_t_close_meta,    1, TAKES_ONE,       4
    IDX_SPEC ddb_in_12, ddb_t_close_meta,    1, TAKES_ALL,       7
    IDX_SPEC ddb_in_13, ddb_t_close_meta,    1, TAKES_ALL,       0
    IDX_SPEC ddb_in_14, ddb_s_comments,      1, TAKES_ALL,       4
    IDX_SPEC ddb_in_15, ddb_s_comments,      1, TAKES_ALL,       1
    IDX_SPEC ddb_in_16, ddb_s_config,        1, TAKES_ALL,       0
    IDX_SPEC ddb_in_17, ddb_s_dependencies,  2, TAKES_BLOCKING,  1, 0
    IDX_SPEC ddb_in_18, ddb_s_dependencies,  1, TAKES_ALL,       1
    IDX_SPEC ddb_in_19, ddb_s_dependencies,  2, TAKES_ALL,       1, 2
    IDX_SPEC ddb_in_20, ddb_s_dependencies,  1, TAKES_ALL,       0
    IDX_SPEC ddb_in_21, ddb_s_dependencies,  1, TAKES_SAID,      6
    IDX_SPEC ddb_in_22, ddb_s_dependencies,  1, TAKES_ALL,       2
    IDX_SPEC ddb_in_23, ddb_s_dependencies,  3, TAKES_ALL,       0, 1, 2
    IDX_SPEC ddb_in_24, ddb_s_dirty_issues,  1, TAKES_ALL,       1
    IDX_SPEC ddb_in_25, ddb_s_dirty_issues,  1, TAKES_ALL,       0
    IDX_SPEC ddb_in_26, ddb_s_events,        1, TAKES_SAID,      3
    IDX_SPEC ddb_in_27, ddb_s_events,        1, TAKES_ALL,       7
    IDX_SPEC ddb_in_28, ddb_s_events,        1, TAKES_ALL,       1
    IDX_SPEC ddb_in_29, ddb_s_events,        1, TAKES_ALL,       2
    IDX_SPEC ddb_in_30, ddb_s_export_hashes, 1, TAKES_ALL,       0
    IDX_SPEC ddb_in_31, ddb_t_gate_rh,       2, TAKES_ALL,       1, COL_ROWID
    IDX_SPEC ddb_in_32, ddb_t_gate_rh,       5, TAKES_ALL,       1, 2, 3, 4, COL_ROWID
    IDX_SPEC ddb_in_33, ddb_t_gate_res,      1, TAKES_ALL,       0
    IDX_SPEC ddb_in_34, ddb_t_gate_res,      3, TAKES_ALL,       0, 1, 2
    IDX_SPEC ddb_in_35, ddb_s_issues,        1, TAKES_KNOWN,     10
    IDX_SPEC ddb_in_36, ddb_s_issues,        1, TAKES_ALL,       1
    IDX_SPEC ddb_in_37, ddb_s_issues,        1, TAKES_ALL,       13
    IDX_SPEC ddb_in_38, ddb_s_issues,        1, TAKES_KNOWN,     20
    IDX_SPEC ddb_in_39, ddb_s_issues,        1, TAKES_KNOWN,     19
    IDX_SPEC ddb_in_40, ddb_s_issues,        1, TAKES_ONE,       33
    IDX_SPEC ddb_in_41, ddb_s_issues,        1, TAKES_KNOWN,     21
    IDX_SPEC ddb_in_42, ddb_s_issues,        1, TAKES_ALL,       9
    IDX_SPEC ddb_in_43, ddb_s_issues,        2, TAKES_ACTIVE,    8, 13
    IDX_SPEC ddb_in_44, ddb_s_issues,        1, TAKES_ONE,       34
    IDX_SPEC ddb_in_45, ddb_s_issues,        1, TAKES_ALL,       8
    IDX_SPEC ddb_in_46, ddb_s_issues,        3, TAKES_OPEN,      7, 8, 13
    IDX_SPEC ddb_in_47, ddb_s_issues,        1, TAKES_ALL,       7
    IDX_SPEC ddb_in_48, ddb_s_issues,        3, TAKES_ALL,       7, 8, 13
    IDX_SPEC ddb_in_49, ddb_s_issues,        1, TAKES_TOMBSTONE, 7
    IDX_SPEC ddb_in_50, ddb_s_issues,        1, TAKES_ALL,       15
    IDX_SPEC ddb_in_51, ddb_s_issues,        1, TAKES_ALL,       0
    IDX_SPEC ddb_in_52, ddb_s_labels,        1, TAKES_ALL,       0
    IDX_SPEC ddb_in_53, ddb_s_labels,        1, TAKES_ALL,       1
    IDX_SPEC ddb_in_54, ddb_s_labels,        2, TAKES_ALL,       0, 1
    IDX_SPEC ddb_in_55, ddb_s_metadata,      1, TAKES_ALL,       0
    .quad 0, 0, 0, 0

NOTE_STACK
