// ids.S (arm64): ID resolution and generation as br 0.7.6 does them (lane 6, fta-fyk.3.7).
// Rules: SPEC.md S2.7, S2.14, S4.5, S13.5, S17.2-S17.7, S29.6, S45, S47, S50, S69, S89.
// Reference: beads_rattle core create.rt, quickly.rt, relations.rt, edge_misc.rt, setup_more.rt; shell changing.rt, store.rt, write.rt.
//
// C prototypes (every function takes <= 5 arguments, AAPCS64 / a2x.py clean):
//   typedef struct { STR prefix, slug, title, desc, actor; DATE now; uint32_t min_len, max_len; uint64_t flags; } ID_SPEC;
//   typedef struct { STR id; int64_t index; STR *matches; uint64_t nmatches; uint64_t flags; } ID_RES;
//   uint64_t id_is_external(const uint8_t *p, uint64_t n);
//   uint64_t id_is_wisp(const uint8_t *p, uint64_t n);
//   void     id_prefix_make(const uint8_t *p, uint64_t n, STR *out);
//   void     id_normalize_prefix(const uint8_t *p, uint64_t n, STR *out);
//   void     id_first_prefix(const SET *set, STR *out);
//   void     id_slug_format(const uint8_t *pfx_p, uint64_t pfx_n, const uint8_t *slug_p, uint64_t slug_n, STR *out);
//   uint64_t id_size_for(uint64_t count);
//   uint64_t id_hash_number(const STR *title, const STR *desc, const STR *actor, const DATE *now, uint64_t nonce);
//   void     id_base36_digits(uint64_t number, uint64_t size, uint8_t *dst);
//   int64_t  id_make_hash(const SET *set, const ID_SPEC *spec, STR *out);
//   int64_t  id_make_child(const SET *set, const DB *db, const uint8_t *parent_p, uint64_t parent_n, STR *out);
//   int64_t  id_resolve(const SET *set, const STR *prefix, const uint8_t *raw, uint64_t raw_n, ID_RES *res);
//   int64_t  id_resolve_target(const SET *set, const STR *prefix, const uint8_t *raw, uint64_t raw_n, ID_RES *res);
//   int64_t  id_emit_error(int64_t rc, const ID_RES *res);
//   int64_t  id_route_lookup(const uint8_t *routes_p, uint64_t routes_n, const uint8_t *id_p, uint64_t id_n, STR *path_out);
#include "asm.h"
#include "layout.h"
#include "db.h"

// ID_SPEC offsets (112 bytes)
#define IDS_PREFIX     0
#define IDS_SLUG       16
#define IDS_TITLE      32
#define IDS_DESC       48
#define IDS_ACTOR      64
#define IDS_NOW        80
#define IDS_MIN_LEN    96
#define IDS_MAX_LEN    100
#define IDS_FLAGS      104
#define IDS_SIZE       112

#define IDS_FLAG_RAW_PREFIX 1

// ID_RES offsets (48 bytes)
#define IDR_ID         0
#define IDR_INDEX      16
#define IDR_MATCHES    24
#define IDR_NMATCHES   32
#define IDR_FLAGS      40
#define IDR_SIZE       48

#define IDR_FLAG_EXTERNAL 1

RODATA
id_lit_ext:       .ascii "external:"
id_lit_wisp:      .ascii "-wisp-"
id_lit_br:        .asciz "br"
id_lit_tomb:      .ascii "tombstone"
id_lit_prefix:    .ascii "prefix"
id_lit_path:      .ascii "path"
id_b36_chars:     .ascii "0123456789abcdefghijklmnopqrstuvwxyz"

TEXT

// ============================================================================
// Local helpers
// ============================================================================

// id_is_sign(w0 = byte) -> x0 = 1 if byte in {'_', '-', '.', ':', '#'}, else 0. Leaf.
.p2align 2
id_is_sign:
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
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// id_is_alnum_lower(w0 = lowercase byte) -> x0 = 1 if 'a'..'z' or '0'..'9', else 0. Leaf.
.p2align 2
id_is_alnum_lower:
    sub w1, w0, #'a'
    cmp w1, #25
    b.ls 1f
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls 1f
    mov x0, #0
    ret
1:  mov x0, #1
    ret

// id_trim_utf8(x0 = p, x1 = n, x2 = STR *out): trims leading and trailing Unicode White_Space.
.p2align 2
id_trim_utf8:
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

// id_put_u64(x0 = dst, x1 = val) -> x0 = end ptr. Writes unsigned decimal digits. Leaf.
.p2align 2
id_put_u64:
    mov x2, x0
    cbnz x1, 1f
    mov w3, #'0'
    strb w3, [x0], #1
    ret
1:  mov x4, #10
    mov x3, x0
2:  cbz x1, 3f
    udiv x5, x1, x4
    msub x6, x5, x4, x1
    add w6, w6, #'0'
    strb w6, [x0], #1
    mov x1, x5
    b 2b
3:  sub x4, x0, #1
4:  cmp x3, x4
    b.hs 5f
    ldrb w5, [x3]
    ldrb w6, [x4]
    strb w6, [x3], #1
    strb w5, [x4], #-1
    b 4b
5:  ret

// id_put_measured(x0 = dst, x1 = p, x2 = n) -> x0 = end ptr. Appends "<n>:<bytes>". Leaf.
.p2align 2
id_put_measured:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    mov x1, x20
    bl id_put_u64
    mov w9, #':'
    strb w9, [x0], #1
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0], #1
    add x9, x9, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// id_contains_bytes(x0 = needle.p, x1 = needle.n, x2 = hay.p, x3 = hay.n) -> x0 = 1 if needle in hay, else 0. Leaf.
.p2align 2
id_contains_bytes:
    cbz x1, 8f
    cmp x1, x3
    b.hi 9f
    sub x4, x3, x1
    mov x5, #0
1:  cmp x5, x4
    b.hi 9f
    mov x6, #0
2:  cmp x6, x1
    b.hs 8f
    ldrb w7, [x0, x6]
    add x9, x5, x6
    ldrb w10, [x2, x9]
    cmp w7, w10
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// id_set_has(x0 = const SET *set, x1 = p, x2 = n) -> x0 = index >= 0 if exact ID in set, else -1.
// Uses O(1) set_find if S_HASH is populated, else linear scan over S_ISSUES.
.p2align 2
id_set_has:
    cbz x0, 9f
    ldr x9, [x0, #S_COUNT]
    cbz x9, 9f
    ldr x10, [x0, #S_HASH]
    cbz x10, 1f
    b SYM(set_find)
1:  stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #S_ISSUES]   // issues, count
    mov x21, x1                     // p
    mov x22, x2                     // n
    mov x23, #0
2:  cmp x23, x20
    b.hs 8f
    mov x9, #ISSUE_SIZE
    madd x24, x23, x9, x19
    ldp x0, x1, [x24, #I_ID]
    cmp x1, x22
    b.ne 3f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbnz x0, 7f
3:  add x23, x23, #1
    b 2b
7:  mov x0, x23
    b 10f
8:  mov x0, #-1
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
9:  mov x0, #-1
    ret

// id_natural_sat(x0 = p, x1 = n) -> x0 = parsed u64 (saturating) or UINT64_MAX if empty or non-digit (text.rt::natural). Leaf.
.p2align 2
id_natural_sat:
    cbz x1, 9f
    mov x2, #0                      // acc
    mov x3, #0                      // i
    movz x4, #0x9999
    movk x4, #0x9999, lsl #16
    movk x4, #0x9999, lsl #32
    movk x4, #0x1999, lsl #48       // UINT64_MAX / 10 = 1844674407370955161
    mov x5, #10
1:  cmp x3, x1
    b.hs 8f
    ldrb w6, [x0, x3]
    sub w6, w6, #'0'
    cmp w6, #9
    b.hi 9f
    // Saturating mul by 10 + digit
    cmp x2, x4
    b.hi 5f
    mul x7, x2, x5
    uxtw x6, w6
    adds x2, x7, x6
    b.cs 5f
    b 6f
5:  mov x2, #-1                     // saturate to UINT64_MAX
6:  add x3, x3, #1
    b 1b
8:  mov x0, x2
    ret
9:  mov x0, #-1
    ret

// id_eq_ascii_ci(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> x0 = 1 if ASCII case-insensitive equal, else 0. Leaf.
.p2align 2
id_eq_ascii_ci:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w6, w5, #'A'
    cmp w6, #25
    b.hi 2f
    add w5, w5, #32
2:  ldrb w6, [x2, x4]
    sub w7, w6, #'A'
    cmp w7, #25
    b.hi 3f
    add w6, w6, #32
3:  cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ============================================================================
// Public classification & prefix/slug helpers
// ============================================================================

// uint64_t id_is_external(const uint8_t *p, uint64_t n): 1 iff starts with exact "external:" (S47).
FN(id_is_external)
    cmp x1, #9
    b.lo 9f
    cbz x0, 9f
    ADDR x1, id_lit_ext
    mov x2, #9
    b SYM(k_equal)
9:  mov x0, #0
    ret
END(id_is_external)

// uint64_t id_like_external(const uint8_t *p, uint64_t n): 1 iff SQL says so: LIKE 'external:%', where capitals are the same. br asks that way before it
// deletes links that lead to nothing
FN(id_like_external)
    cmp x1, #9
    b.lo 9f
    cbz x0, 9f
    ADDR x1, id_lit_ext
    mov x2, #0
1:  ldrb w3, [x0, x2]
    ldrb w4, [x1, x2]
    cmp x2, #8
    b.hs 2f
    orr w3, w3, #0x20
2:  cmp w3, w4
    b.ne 9f
    add x2, x2, #1
    cmp x2, #9
    b.lo 1b
    mov x0, #1
    ret
9:  mov x0, #0
    ret
END(id_like_external)

// uint64_t id_is_wisp(const uint8_t *p, uint64_t n): 1 iff contains exact "-wisp-" (S2.14).
FN(id_is_wisp)
    cmp x1, #6
    b.lo 9f
    cbz x0, 9f
    mov x2, x0
    mov x3, x1
    ADDR x0, id_lit_wisp
    mov x1, #6
    b id_contains_bytes
9:  mov x0, #0
    ret
END(id_is_wisp)

// void id_prefix_make(const uint8_t *p, uint64_t n, STR *out):
// Exact create.rt::prefix_made (S17.2): keep lowercased [a-z0-9_\-.:#], cap 64 bytes, strip trailing signs.
// Result is NUL-terminated in arena (or {0, 0} if empty).
FN(id_prefix_make)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    stp xzr, xzr, [x21]
    cbz x19, 9f
    cbz x20, 9f

    mov x0, #65
    bl SYM(arena_alloc)
    mov x22, x0                     // buf
    mov x23, #0                     // out_n
    mov x9, #0                      // i
1:  cmp x9, x20
    b.hs 4f
    cmp x23, #64
    b.hs 4f
    ldrb w0, [x19, x9]
    sub w10, w0, #'A'
    cmp w10, #25
    b.hi 2f
    add w0, w0, #32
2:  mov w10, w0
    bl id_is_alnum_lower
    cbnz x0, 3f
    mov w0, w10
    bl id_is_sign
    cbz x0, 35f
3:  strb w10, [x22, x23]
    add x23, x23, #1
35: add x9, x9, #1
    b 1b

4:  // Strip trailing signs (without_signs)
    cbz x23, 9f
    sub x9, x23, #1
    ldrb w0, [x22, x9]
    bl id_is_sign
    cbz x0, 5f
    sub x23, x23, #1
    b 4b
5:  strb wzr, [x22, x23]
    stp x22, x23, [x21]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(id_prefix_make)

// void id_normalize_prefix(const uint8_t *p, uint64_t n, STR *out):
// Exact write.rt::normalize_prefix / create.rt::or_br(prefix_made(raw)): defaults to "br" if empty.
FN(id_normalize_prefix)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    bl SYM(id_prefix_make)
    ldr x9, [x19, #8]
    cbnz x9, 9f
    ADDR x9, id_lit_br
    mov x10, #2
    stp x9, x10, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(id_normalize_prefix)

// void id_first_prefix(const SET *set, STR *out):
// Exact create.rt::first_prefix (S17.2): first issue whose status != "tombstone" -> or_br(prefix_made(id[..last('-')]));
// else {0, 0} if no non-tombstone issue exists.
FN(id_first_prefix)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1                     // out
    stp xzr, xzr, [x19]
    cbz x0, 9f
    ldp x20, x21, [x0, #S_ISSUES]   // issues, count
    mov x22, #0
1:  cmp x22, x21
    b.hs 9f
    mov x9, #ISSUE_SIZE
    madd x23, x22, x9, x20
    ldr w9, [x23, #I_BITS]
    tst w9, #IB_NO_VALUE            // `br` reads the line as JSON of any kind here, and passes over what is none
    b.ne 5f
    // Skip tombstone issues
    ldp x0, x1, [x23, #I_STATUS]
    cmp x1, #9
    b.ne 2f
    ADDR x1, id_lit_tomb
    mov x2, #9
    bl SYM(k_equal)
    cbnz x0, 5f
2:  // Found first non-tombstone issue! Find last '-' in I_ID (if none, len = id.n matching issues.rt::last)
    ldp x0, x1, [x23, #I_ID]
    mov x9, x1
    mov x10, x1                     // default = id.n if no '-'
3:  cbz x9, 4f
    sub x9, x9, #1
    ldrb w11, [x0, x9]
    cmp w11, #'-'
    b.ne 3b
    mov x10, x9
4:  mov x1, x10
    mov x2, x19
    bl SYM(id_normalize_prefix)
    b 9f
5:  add x22, x22, #1
    b 1b
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(id_first_prefix)

// void id_slug_format(const uint8_t *pfx_p, uint64_t pfx_n, const uint8_t *slug_p, uint64_t slug_n, STR *out):
// Exact create.rt::slug_of (S17.5): lowercase ASCII alnum, collapse non-alnum runs to single '-',
// truncate to min(48, saturating_sub(63, pfx_n)), drop trailing '-'.
FN(id_slug_format)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // slug_p
    mov x20, x3                     // slug_n
    mov x21, x4                     // out
    stp xzr, xzr, [x21]
    cbz x19, 9f
    cbz x20, 9f

    // room = min(48, saturating_sub(63, pfx_n))
    mov x9, #63
    subs x22, x9, x1
    csel x22, xzr, x22, lo
    cmp x22, #48
    mov x9, #48
    csel x22, x9, x22, hi
    cbz x22, 9f

    add x0, x22, #2                 // up to 50 bytes (+ NUL)
    bl SYM(arena_alloc)
    mov x23, x0                     // buf
    mov x24, #0                     // out_n
    mov x11, #0                     // is_begun
    mov x12, #0                     // is_apart
    mov x13, #0                     // i
1:  cmp x13, x20
    b.hs 6f
    cmp x24, x22
    b.hs 6f
    ldrb w0, [x19, x13]
    sub w14, w0, #'A'
    cmp w14, #25
    b.hi 2f
    add w0, w0, #32
2:  mov w14, w0
    bl id_is_alnum_lower
    cbz x0, 4f
    cbz x11, 3f
    cbz x12, 3f
    mov w15, #'-'
    strb w15, [x23, x24]
    add x24, x24, #1
    cmp x24, x22
    b.hs 6f
3:  strb w14, [x23, x24]
    add x24, x24, #1
    mov x11, #1
    mov x12, #0
    b 5f
4:  mov x12, #1
5:  add x13, x13, #1
    b 1b

6:  // undashed: strip single trailing '-' if present
    cbz x24, 9f
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #'-'
    b.ne 7f
    sub x24, x24, #1
    cbz x24, 9f
7:  strb wzr, [x23, x24]
    stp x23, x24, [x21]
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(id_slug_format)

// ============================================================================
// ID generation: adaptive length, SHA-256 seed, base-36 digits, hash ID, child ID
// ============================================================================

// uint64_t id_size_for(uint64_t count): adaptive hash length (3..8, S17.4).
FN(id_size_for)
    cmp x0, #163
    b.hi 1f
    mov x0, #3
    ret
1:  cmp x0, #983
    b.hi 2f
    mov x0, #4
    ret
2:  movz x9, #5898
    cmp x0, x9
    b.hi 3f
    mov x0, #5
    ret
3:  movz x9, #35389
    cmp x0, x9
    b.hi 4f
    mov x0, #6
    ret
4:  movz x9, #0x3d73
    movk x9, #0x0003, lsl #16       // 212339 = 0x33d73
    cmp x0, x9
    b.hi 5f
    mov x0, #7
    ret
5:  mov x0, #8
    ret
END(id_size_for)

// void id_base36_digits(uint64_t number, uint64_t size, uint8_t *dst):
// Writes `size` lowercase base-36 digits representing the least significant `size` digits of `number`, MSB first (S17.4).
FN(id_base36_digits)
    cbz x1, 9f
    ADDR x3, id_b36_chars
    mov x4, #36
    mov x5, x1
1:  sub x5, x5, #1
    udiv x6, x0, x4
    msub x7, x6, x4, x0
    ldrb w9, [x3, x7]
    strb w9, [x2, x5]
    mov x0, x6
    cbnz x5, 1b
9:  ret
END(id_base36_digits)

// uint64_t id_hash_number(const STR *title, const STR *desc, const STR *actor, const DATE *now, uint64_t nonce):
// Computes big-endian first 8 bytes of SHA-256 of S17.3 length-prefixed seed.
FN(id_hash_number)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95]   = uint8_t stamp_buf[32]
    // [sp, #96..127]  = uint8_t digest[32]
    // [sp, #128..143] = uint8_t nonce_buf[16]
    mov x19, x0                     // title STR*
    mov x20, x1                     // desc STR*
    mov x21, x2                     // actor STR*
    mov x22, x3                     // now DATE*
    mov x23, x4                     // nonce

    // Format stamp: nanos since 1970 (or "0" if > i64::MAX, matching create.rt::stamp)
    ldr x9, [x22]                   // sec (i64)
    ldr w10, [x22, #8]              // ns (u32)
    cmp x9, #0
    csel x9, xzr, x9, lt            // negative sec saturates to 0
    movz x11, #0xbef4
    movk x11, #0x25c1, lsl #16
    movk x11, #0x0002, lsl #32      // 9223372036 = 0x225c1bef4
    cmp x9, x11
    b.hi 1f
    movz x12, #0xca00
    movk x12, #0x3b9a, lsl #16      // 1000000000
    mul x13, x9, x12
    uxtw x10, w10
    add x13, x13, x10
    tbnz x13, #63, 1f               // > 9223372036854775807 (i64::MAX) -> "0"
    add x0, sp, #64
    mov x1, x13
    bl id_put_u64
    add x9, sp, #64
    sub x24, x0, x9                 // stamp_len
    b 2f
1:  mov w9, #'0'
    strb w9, [sp, #64]
    mov x24, #1

2:  // Format nonce decimal into [sp, #128]
    add x0, sp, #128
    mov x1, x23
    bl id_put_u64
    add x9, sp, #128
    sub x23, x0, x9                 // nonce_len

    // Total upper-bound size for seed buffer: title.n + desc.n + actor.n + stamp_len + nonce_len + 128
    mov x9, #128
    cbz x19, 21f
    ldr x10, [x19, #8]
    add x9, x9, x10
21: cbz x20, 22f
    ldr x10, [x20, #8]
    add x9, x9, x10
22: cbz x21, 23f
    ldr x10, [x21, #8]
    add x9, x9, x10
23: add x9, x9, x24
    add x0, x9, x23
    bl SYM(arena_alloc)
    mov x22, x0                     // seed_start

    // Append 5 measured fields: title, desc, actor, stamp, nonce
    mov x1, #0
    mov x2, #0
    cbz x19, 31f
    ldp x1, x2, [x19]
31: bl id_put_measured
    mov x1, #0
    mov x2, #0
    cbz x20, 32f
    ldp x1, x2, [x20]
32: bl id_put_measured
    mov x1, #0
    mov x2, #0
    cbz x21, 33f
    ldp x1, x2, [x21]
33: bl id_put_measured
    add x1, sp, #64
    mov x2, x24
    bl id_put_measured
    add x1, sp, #128
    mov x2, x23
    bl id_put_measured

    // SHA-256(seed_start, len, digest)
    sub x1, x0, x22
    mov x0, x22
    add x2, sp, #96
    bl SYM(sha256)

    // Big-endian first 8 bytes of digest[0..8]
    add x9, sp, #96
    mov x0, #0
    mov x10, #0
4:  ldrb w11, [x9, x10]
    lsl x0, x0, #8
    orr x0, x0, x11
    add x10, x10, #1
    cmp x10, #8
    b.lo 4b

    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(id_hash_number)

// id_try(x0 = number, x1 = address of { u64, STR *out, buffer, length of its front }; id_make_hash's registers)
//   -> 0 if that id is free (*out has it), 1 if it's taken
.p2align 2
id_try:
    stp x29, x30, [sp, #-16]!
    mov x23, x1
    mov x1, x27                     // cur_len
    ldp x21, x22, [x23, #16]
    add x2, x21, x22
    bl SYM(id_base36_digits)
    add x9, x22, x27
    strb wzr, [x21, x9]
    mov x0, x19
    mov x1, x21
    add x2, x22, x27
    bl id_set_has
    tbz x0, #63, 1f
    ldr x9, [x23, #8]
    add x10, x22, x27
    stp x21, x10, [x9]
    mov x0, #0
    b 2f
1:  mov x0, #1
2:  ldp x29, x30, [sp], #16
    ret

// int64_t id_make_hash(const SET *set, const ID_SPEC *spec, STR *out):
// Generates a collision-free hash ID per S17.2-S17.6 (create.rt::hashed_id_sized).
// IDS_MIN_LEN is the length to begin with, IDS_MAX_LEN the longest one: both count as they are, 0 too.
// Where all of them are taken, br leaves the slug out, and at last it takes twelve digits.
// Lazily computes SHA-256 for nonces 0..9 as needed so uncollided creates run only 1 hash.
// Returns 0 on success (*out set, NUL-terminated), 1 if everything collides, NOT_MINE if prefix empty/invalid.
FN(id_make_hash)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR pfx
    // [sp, #112..127] = STR slug
    // [sp, #128..207] = uint64_t nums[10] (80 bytes)
    // [sp, #208..215] = uint64_t computed_mask (bit i = nums[i] valid)
    // [sp, #216..223] = STR *out
    // [sp, #224..231] = front_buf ptr
    // [sp, #232..239] = front_len
    mov x19, x0                     // set (may be 0 for empty set)
    mov x20, x1                     // spec
    str x2, [sp, #216]
    stp xzr, xzr, [x2]
    cbz x20, .imh_fail

    // 1. Resolve prefix
    ldp x0, x1, [x20, #IDS_PREFIX]
    cbz x0, 1f
    ldr x9, [x20, #IDS_FLAGS]
    tbnz x9, #0, 2f                 // IDS_FLAG_RAW_PREFIX -> already normalized
    add x2, sp, #96
    bl SYM(id_prefix_make)
    b 3f
1:  mov x0, x19
    add x1, sp, #96
    bl SYM(id_first_prefix)
    b 3f
2:  stp x0, x1, [sp, #96]
3:  ldp x21, x22, [sp, #96]         // pfx.p, pfx.n
    cbz x22, .imh_fail

    // 2. Format optional slug
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [x20, #IDS_SLUG]
    add x4, sp, #112
    bl SYM(id_slug_format)
    ldp x23, x24, [sp, #112]        // slug.p, slug.n

    // 3. [start_len, end_len]
.imh_front:
    ldr w25, [x20, #IDS_MIN_LEN]
    ldr w26, [x20, #IDS_MAX_LEN]

    // 4. Build front = prefix + "-" + (slug ? slug + "-" : "") inside reusable candidate buffer
    add x9, x22, #1                 // pfx + '-'
    cbz x24, 6f
    add x9, x9, x24
    add x9, x9, #1                  // slug + '-'
6:  str x9, [sp, #232]              // front_len
    add x0, x9, x26
    add x0, x0, #14                 // front + max_len (12 at least) + NUL
    bl SYM(arena_alloc)
    str x0, [sp, #224]              // cand_buf
    mov x10, #0
61: cmp x10, x22
    b.hs 62f
    ldrb w11, [x21, x10]
    strb w11, [x0, x10]
    add x10, x10, #1
    b 61b
62: mov w11, #'-'
    strb w11, [x0, x10]
    add x10, x10, #1
    cbz x24, 65f
    mov x12, #0
63: cmp x12, x24
    b.hs 64f
    ldrb w11, [x23, x12]
    strb w11, [x0, x10]
    add x10, x10, #1
    add x12, x12, #1
    b 63b
64: mov w11, #'-'
    strb w11, [x0, x10]
65: str xzr, [sp, #208]             // computed_mask = 0

    // 5. Probe size in [x25..x26], nonce in [0..9]
    mov x27, x25                    // cur_len
.imh_len_loop:
    mov x28, #0                     // nonce = 0..9
.imh_nonce_loop:
    cmp x28, #10
    b.hs .imh_next_len
    ldr x9, [sp, #208]
    mov x10, #1
    lsl x10, x10, x28
    tst x9, x10
    b.ne 7f
    // Compute nums[nonce] lazily
    add x0, x20, #IDS_TITLE
    add x1, x20, #IDS_DESC
    add x2, x20, #IDS_ACTOR
    add x3, x20, #IDS_NOW
    mov x4, x28
    bl SYM(id_hash_number)
    add x9, sp, #128
    str x0, [x9, x28, lsl #3]
    ldr x9, [sp, #208]
    mov x10, #1
    lsl x10, x10, x28
    orr x9, x9, x10
    str x9, [sp, #208]
7:  add x9, sp, #128
    ldr x0, [x9, x28, lsl #3]       // hash number
    add x1, sp, #208
    bl id_try
    cbz x0, .imh_ret
    add x28, x28, #1
    b .imh_nonce_loop

.imh_next_len:
    cmp x27, x26
    b.hs .imh_exhausted
    add x27, x27, #1
    b .imh_len_loop

.imh_exhausted:
    ldr x9, [sp, #120]
    cbz x9, 81f
    stp xzr, xzr, [sp, #112]        // the same again without the slug
    mov x23, #0
    mov x24, #0
    ldp x21, x22, [sp, #96]
    b .imh_front
81: mov x27, #12                    // a longer one than all others
    mov x28, #0
82: add x0, x20, #IDS_TITLE
    add x1, x20, #IDS_DESC
    add x2, x20, #IDS_ACTOR
    add x3, x20, #IDS_NOW
    mov x4, x28
    bl SYM(id_hash_number)
    add x1, sp, #208
    bl id_try
    cbz x0, .imh_ret
    add x28, x28, #1
    cmp x28, #2000
    b.ls 82b
    mov x0, #1
    b .imh_ret
.imh_fail:
    mov x0, #NOT_MINE
.imh_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(id_make_hash)

// id_cc_walk_cb(x0 = const DB_ROW *row, x1 = ctx { STR parent; uint64_t most; }) -> 0.
// Reads child_counters(parent_id, last_child) and updates ctx->most if lower(parent_id) == lower(parent).
.p2align 2
id_cc_walk_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL (24B)
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    mov x1, #0                      // col 0 = parent_id
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x1, [sp, #(32 + DV_PTR)]
    ldp x2, x3, [x20]               // ctx->parent
    bl id_eq_ascii_ci
    cbz x0, 8f
    mov x0, x19
    mov x1, #1                      // col 1 = last_child
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x10, [sp, #(32 + DV_INT)]
    tbnz x10, #63, 8f               // ignore negative
    movz x11, #0xffff
    movk x11, #0xffff, lsl #16      // 4294967295 (u32::MAX)
    cmp x10, x11
    b.hi 8f
    ldr x12, [x20, #16]             // ctx->most
    cmp x10, x12
    b.ls 8f
    str x10, [x20, #16]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t id_make_child(const SET *set, const DB *db, const uint8_t *parent_p, uint64_t parent_n, STR *out):
// Exact create.rt::child_id (S17.7) + DB child_counters (S50/S69).
// Returns 0 on success (*out NUL-terminated), 1 if exhausted, NOT_MINE if parent empty.
FN(id_make_child)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = cc_ctx { STR parent (16B); uint64_t most (8B) }
    // [sp, #120..127] = STR *out
    // [sp, #128..135] = before_buf
    // [sp, #136..143] = before_len
    mov x19, x0                     // set (may be 0)
    mov x20, x1                     // db (may be 0)
    mov x21, x2                     // parent_p
    mov x22, x3                     // parent_n
    str x4, [sp, #120]
    stp xzr, xzr, [x4]
    cbz x21, .imc_fail
    cbz x22, .imc_fail

    // Build before = parent + "." (+ room for 10 digits + NUL)
    add x23, x22, #1                // before_len
    str x23, [sp, #136]
    add x0, x23, #24
    bl SYM(arena_alloc)
    mov x24, x0                     // buf
    str x24, [sp, #128]
    mov x9, #0
1:  cmp x9, x22
    b.hs 2f
    ldrb w10, [x21, x9]
    strb w10, [x24, x9]
    add x9, x9, #1
    b 1b
2:  mov w10, #'.'
    strb w10, [x24, x22]

    // Pass 1: detect has_direct_child (issue starting with before whose rem has no '.' and no '-')
    mov x25, #0                     // has_direct = 0
    mov x26, #0                     // most = 0
    cbz x19, .imc_db_cc
    ldp x27, x28, [x19, #S_ISSUES]  // issues, count
    mov x9, #0
10: cmp x9, x28
    b.hs 20f
    mov x10, #ISSUE_SIZE
    madd x11, x9, x10, x27
    ldp x12, x13, [x11, #I_ID]
    cmp x13, x23
    b.lo 15f
    // Check prefix match with before
    mov x14, #0
11: cmp x14, x23
    b.hs 12f
    ldrb w15, [x12, x14]
    ldrb w0, [x24, x14]
    cmp w15, w0
    b.ne 15f
    add x14, x14, #1
    b 11b
12: // Check remainder [x12+x23 .. x12+x13) for '.' or '-'
    mov x14, x23
13: cmp x14, x13
    b.hs 14f
    ldrb w15, [x12, x14]
    cmp w15, #'.'
    b.eq 15f
    cmp w15, #'-'
    b.eq 15f
    add x14, x14, #1
    b 13b
14: mov x25, #1                     // found a direct child!
    b 20f
15: add x9, x9, #1
    b 10b

20: // Pass 2: greatest_child(has_direct, before, issues)
    mov x9, #0
21: cmp x9, x28
    b.hs .imc_db_cc
    mov x10, #ISSUE_SIZE
    madd x11, x9, x10, x27
    ldp x12, x13, [x11, #I_ID]
    cmp x13, x23
    b.lo 29f
    mov x14, #0
22: cmp x14, x23
    b.hs 23f
    ldrb w15, [x12, x14]
    ldrb w0, [x24, x14]
    cmp w15, w0
    b.ne 29f
    add x14, x14, #1
    b 22b
23: add x0, x12, x23                // rem.p
    sub x1, x13, x23                // rem.n
    cbz x25, 25f
    // is_direct: reject if rem has '.' or '-'
    mov x14, #0
24: cmp x14, x1
    b.hs 25f
    ldrb w15, [x0, x14]
    cmp w15, #'.'
    b.eq 29f
    cmp w15, #'-'
    b.eq 29f
    add x14, x14, #1
    b 24b
25: // to_dot(rem)
    mov x14, #0
26: cmp x14, x1
    b.hs 27f
    ldrb w15, [x0, x14]
    cmp w15, #'.'
    b.eq 27f
    add x14, x14, #1
    b 26b
27: mov x1, x14
    // Save x9 before calling leaf id_natural_sat (clobbers x0..x7)
    bl id_natural_sat
    movz x10, #0xffff
    movk x10, #0xffff, lsl #16      // 4294967295
    cmp x0, x10
    b.hi 29f                        // counted: > u32::MAX counts as 0
    cmp x0, x26
    csel x26, x0, x26, hi
29: add x9, x9, #1
    b 21b

.imc_db_cc:
    // Optional DB child_counters check (S50/S69)
    cbz x20, 30f
    ldr w1, [x20, #DB_ROOT_CHILD_COUNTERS]
    cbz w1, 30f
    stp x21, x22, [sp, #96]
    str x26, [sp, #112]
    mov x0, x20
    ADDR x2, id_cc_walk_cb
    add x3, sp, #96
    bl SYM(tree_walk)
    tbnz x0, #63, .imc_fail
    ldr x26, [sp, #112]

30: // start = (most >= 4294967295) ? 4294967295 : most + 1
    movz x9, #0xffff
    movk x9, #0xffff, lsl #16       // 4294967295
    cmp x26, x9
    add x27, x26, #1
    csel x27, x9, x27, hs           // num = start

    // Probe up to (set ? set->count : 0) + 1 values wrapping mod 2^32
    mov x28, #1
    cbz x19, 31f
    ldr x9, [x19, #S_COUNT]
    add x28, x9, #1
31: cbz x28, .imc_exhausted
    add x0, x24, x23
    mov x1, x27
    bl id_put_u64
    strb wzr, [x0]
    sub x25, x0, x24                // total cand len
    mov x0, x19
    mov x1, x24
    mov x2, x25
    bl id_set_has
    tbz x0, #63, 32f
    ldr x9, [sp, #120]
    stp x24, x25, [x9]
    mov x0, #0
    b .imc_ret
32: add x27, x27, #1
    and x27, x27, #0xffffffff       // mod 2^32
    sub x28, x28, #1
    b 31b

.imc_exhausted:
    mov x0, #1
    b .imc_ret
.imc_fail:
    mov x0, #NOT_MINE
.imc_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(id_make_child)

// ============================================================================
// ID Resolution (S4.5, S47, relations.rt, changing.rt::resolve_one_id_err)
// ============================================================================

// id_sort_dedup_matches(x0 = STR *arr, x1 = uint64_t count) -> x0 = unique count.
// Insertion-sorts STR array by k_compare (lexicographic byte order) and deduplicates adjacent equal STRs.
.p2align 2
id_sort_dedup_matches:
    cmp x1, #2
    b.lo 9f
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // arr
    mov x20, x1                     // count
    mov x21, #1                     // i = 1
1:  cmp x21, x20
    b.hs 4f
    mov x22, x21                    // j = i
2:  cbz x22, 3f
    sub x23, x22, #1
    add x0, x19, x23, lsl #4        // &arr[j-1]
    add x1, x19, x22, lsl #4        // &arr[j]
    bl SYM(k_compare)
    cmp x0, #0
    b.le 3f
    // Swap arr[j-1] and arr[j]
    add x9, x19, x23, lsl #4
    add x10, x19, x22, lsl #4
    ldp x11, x12, [x9]
    ldp x13, x14, [x10]
    stp x13, x14, [x9]
    stp x11, x12, [x10]
    sub x22, x22, #1
    b 2b
3:  add x21, x21, #1
    b 1b

4:  // Deduplicate in place
    mov x21, #1                     // out_n = 1
    mov x22, #1                     // i = 1
5:  cmp x22, x20
    b.hs 8f
    sub x9, x21, #1
    add x0, x19, x9, lsl #4
    add x1, x19, x22, lsl #4
    bl SYM(k_compare)
    cbz x0, 6f
    add x9, x19, x22, lsl #4
    add x10, x19, x21, lsl #4
    ldp x11, x12, [x9]
    stp x11, x12, [x10]
    add x21, x21, #1
6:  add x22, x22, #1
    b 5b
8:  mov x0, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
9:  mov x0, x1
    ret

// int64_t id_resolve(const SET *set, const STR *prefix, const uint8_t *raw, uint64_t raw_n, ID_RES *res):
// Resolves raw ID against `set` per S4.5/S47 (relations.rt + changing.rt::resolve_one_id_err):
//   0 = unique match (res->id = canonical ID, res->index = index in set)
//   1 = not found (res->id = trimmed raw input)
//   2 = ambiguous (res->id = trimmed raw input, res->matches[0..res->nmatches) sorted unique STRs)
//   3 = empty/blank after trimming (res->id = {p, 0})
//   NOT_MINE (-1) = invalid UTF-8 input/prefix, or wisp match
FN(id_resolve)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR trimmed_raw
    // [sp, #112..127] = STR norm (Unicode lowercased via uni.S text_lower)
    // [sp, #128..143] = STR eff_pfx
    // [sp, #144]      = pfx_with_dash_len
    // [sp, #152]      = search_base.p
    // [sp, #160]      = search_base.n
    // [sp, #168]      = search_child.p
    // [sp, #176]      = search_child.n
    // [sp, #184]      = has_child (0 or 1)
    // [sp, #192]      = match_arr (STR *)
    // [sp, #200]      = match_cnt
    // [sp, #208]      = match_cap
    // [sp, #216]      = last_match_idx
    mov x19, x0                     // set
    mov x20, x1                     // prefix STR* (may be 0)
    mov x21, x4                     // res ID_RES*
    // Zero ID_RES
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    mov x9, #-1
    str x9, [x21, #IDR_INDEX]
    cbz x19, .ir_not_mine

    // 1. Trim Unicode White_Space (handles padded IDs: " a-1", "a-2 ", "\u3000a-1\t")
    mov x0, x2
    mov x1, x3
    add x2, sp, #96
    bl id_trim_utf8
    ldp x22, x23, [sp, #96]         // trim.p, trim.n
    stp x22, x23, [x21, #IDR_ID]
    cbnz x23, 1f
    mov x0, #3                      // INVALID_ID (empty)
    b .ir_ret

1:  // Verify valid UTF-8 before Unicode lowercase (text_lower requires UTF-8)
    mov x0, x22
    mov x1, x23
    bl SYM(k_utf8)
    cbz x0, .ir_not_mine

    // Lowercase via uni.S text_lower (exact Rust str::to_lowercase)
    add x0, sp, #96
    add x1, sp, #112
    bl SYM(text_lower)
    ldp x24, x23, [sp, #112]        // norm.p, norm.n (length may differ from trim.n)

    // 2. Exact match against set (O(1) via S_HASH when populated, else linear k_equal)
    mov x0, x19
    mov x1, x24
    mov x2, x23
    bl id_set_has
    tbnz x0, #63, 10f
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x11, x0, x10, x9
    ldp x12, x13, [x11, #I_ID]
    stp x12, x13, [x21, #IDR_ID]
    str x0, [x21, #IDR_INDEX]
    mov x0, #0
    b .ir_ret

10: // 3. If norm has NO '-', try effective_prefix + '-' + norm
    mov x9, #0
11: cmp x9, x23
    b.hs 12f
    ldrb w10, [x24, x9]
    cmp w10, #'-'
    b.eq 20f
    add x9, x9, #1
    b 11b

12: // Determine effective prefix: caller's prefix if non-empty, else the database's, the file's, or "br"
    mov x0, x20
    mov x1, x19
    add x2, sp, #128
    bl SYM(id_prefix_here)
    cbnz x0, .ir_not_mine
    ldp x25, x26, [sp, #128]        // eff_pfx.p, eff_pfx.n (already lowercase)
    cbz x26, 20f
    add x27, x26, #1
    add x27, x27, x23               // cand_len
    add x0, x27, #1
    bl SYM(arena_alloc)
    mov x28, x0                     // with_pfx buf
    mov x9, #0
15: cmp x9, x26
    b.hs 16f
    ldrb w10, [x25, x9]
    strb w10, [x28, x9]
    add x9, x9, #1
    b 15b
16: mov w10, #'-'
    strb w10, [x28, x26]
    add x11, x26, #1
    mov x9, #0
17: cmp x9, x23
    b.hs 18f
    ldrb w10, [x24, x9]
    strb w10, [x28, x11]
    add x11, x11, #1
    add x9, x9, #1
    b 17b
18: strb wzr, [x28, x27]
    mov x0, x19
    mov x1, x28
    mov x2, x27
    bl id_set_has
    tbnz x0, #63, 20f
    ldr x9, [x19, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x11, x0, x10, x9
    ldp x12, x13, [x11, #I_ID]
    stp x12, x13, [x21, #IDR_ID]
    str x0, [x21, #IDR_INDEX]
    mov x0, #0
    b .ir_ret

20: // 4. Partial match (Relations.antt::resolve_partial / changing.rt:2829-2864)
    // Find last '-' in norm
    mov x9, x23
    mov x25, #-1
21: cbz x9, 22f
    sub x9, x9, #1
    ldrb w10, [x24, x9]
    cmp w10, #'-'
    b.ne 21b
    mov x25, x9
22: cmp x25, #0
    b.le 23f
    add x9, x25, #1                 // pfx_with_dash_len
    add x10, x24, x9                // pat.p
    sub x11, x23, x9                // pat.n
    b 24f
23: mov x9, #0
    mov x10, x24
    mov x11, x23
24: cbz x11, .ir_not_found
    // Find first '.' in pat
    mov x12, #0
25: cmp x12, x11
    b.hs 26f
    ldrb w13, [x10, x12]
    cmp w13, #'.'
    b.eq 26f
    add x12, x12, #1
    b 25b
26: str x9, [sp, #144]              // pfx_with_dash_len
    str x10, [sp, #152]             // search_base.p
    str x12, [sp, #160]             // search_base.n
    cmp x12, x11
    b.hs 27f
    add x13, x10, x12
    add x13, x13, #1
    sub x14, x11, x12
    sub x14, x14, #1
    mov x15, #1
    b 28f
27: mov x13, #0
    mov x14, #0
    mov x15, #0
28: str x13, [sp, #168]             // search_child.p
    str x14, [sp, #176]             // search_child.n
    str x15, [sp, #184]             // has_child
    str xzr, [sp, #192]
    str xzr, [sp, #200]
    str xzr, [sp, #208]
    mov x9, #-1
    str x9, [sp, #216]

    ldp x25, x26, [x19, #S_ISSUES]  // issues, count
    mov x27, #0                     // i
30: cmp x27, x26
    b.hs 50f
    mov x9, #ISSUE_SIZE
    madd x28, x27, x9, x25
    ldp x10, x11, [x28, #I_ID]      // cand.p, cand.n (exact stored bytes, as br compares them)
    // Find last '-' in cand: require 0 < dash && dash + 1 < cand.n
    mov x12, x11
34: cbz x12, 49f
    sub x12, x12, #1
    ldrb w13, [x10, x12]
    cmp w13, #'-'
    b.ne 34b
    cbz x12, 49f
    add x13, x12, #1
    cmp x13, x11
    b.hs 49f
    // Check prefix if pfx_with_dash_len > 0
    ldr x14, [sp, #144]
    cbz x14, 37f
    cmp x11, x14
    b.lo 49f
    mov x15, #0
36: cmp x15, x14
    b.hs 37f
    ldrb w0, [x10, x15]
    ldrb w1, [x24, x15]
    cmp w0, w1
    b.ne 49f
    add x15, x15, #1
    b 36b
37: add x14, x10, x12
    add x14, x14, #1                // cand_rem.p
    sub x15, x11, x12
    sub x15, x15, #1                // cand_rem.n
    // Find first '.' in cand_rem
    mov x9, #0
38: cmp x9, x15
    b.hs 39f
    ldrb w0, [x14, x9]
    cmp w0, #'.'
    b.eq 39f
    add x9, x9, #1
    b 38b
39: mov x13, x9                     // cand_base.n
    ldr x0, [sp, #184]              // has_child
    cbz x0, 42f
    cmp x13, x15
    b.hs 49f
    add x0, x14, x13
    add x0, x0, #1                  // cand_child.p
    sub x1, x15, x13
    sub x1, x1, #1                  // cand_child.n
    ldr x2, [sp, #168]              // search_child.p
    ldr x3, [sp, #176]              // search_child.n
    cmp x1, x3
    b.ne 49f
    mov x4, #0
41: cmp x4, x1
    b.hs 42f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 49f
    add x4, x4, #1
    b 41b
42: // Check search_base is substring of cand_base
    ldr x0, [sp, #152]
    ldr x1, [sp, #160]
    mov x2, x14
    mov x3, x13
    bl id_contains_bytes
    cbz x0, 49f
    // Append I_ID to match_arr (growable arena array)
    ldr x9, [sp, #200]              // cnt
    ldr x10, [sp, #208]             // cap
    cmp x9, x10
    b.lo 45f
    mov x11, #8
    lsl x12, x10, #1
    cmp x10, #0
    csel x10, x11, x12, eq
    str x10, [sp, #208]
    lsl x0, x10, #4
    bl SYM(arena_alloc)
    ldr x11, [sp, #192]             // old arr
    ldr x9, [sp, #200]              // cnt
    mov x12, #0
44: cmp x12, x9
    b.hs 445f
    add x13, x11, x12, lsl #4
    add x14, x0, x12, lsl #4
    ldp x15, x1, [x13]
    stp x15, x1, [x14]
    add x12, x12, #1
    b 44b
445:
    str x0, [sp, #192]
45: ldr x11, [sp, #192]
    ldr x9, [sp, #200]
    add x12, x11, x9, lsl #4
    ldp x13, x14, [x28, #I_ID]
    stp x13, x14, [x12]
    add x9, x9, #1
    str x9, [sp, #200]
    str x27, [sp, #216]             // save index (used if unique)
49: add x27, x27, #1
    b 30b

50: ldr x0, [sp, #192]
    ldr x1, [sp, #200]
    cbz x1, .ir_not_found
    bl id_sort_dedup_matches
    cmp x0, #1
    b.ne 55f
    // Unique match!
    ldr x9, [sp, #192]
    ldp x10, x11, [x9]
    stp x10, x11, [x21, #IDR_ID]
    ldr x12, [sp, #216]
    str x12, [x21, #IDR_INDEX]
    mov x0, #0
    b .ir_ret

55: // Ambiguous (>= 2 unique matches)
    ldr x9, [sp, #192]
    str x9, [x21, #IDR_MATCHES]
    str x0, [x21, #IDR_NMATCHES]
    ldp x10, x11, [sp, #96]         // trimmed raw input
    stp x10, x11, [x21, #IDR_ID]
    mov x0, #2
    b .ir_ret

.ir_not_found:
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x21, #IDR_ID]
    mov x0, #1
    b .ir_ret

.ir_not_mine:
    mov x0, #NOT_MINE
.ir_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(id_resolve)

// int64_t id_resolve_target(const SET *set, const STR *prefix, const uint8_t *raw, uint64_t raw_n, ID_RES *res):
// Accepts trimmed "external:..." verbatim (index = -1, flags = IDR_FLAG_EXTERNAL, rc = 0); else delegates to id_resolve.
FN(id_resolve_target)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR trimmed
    mov x19, x0                     // set
    mov x20, x1                     // prefix
    mov x21, x2                     // raw
    mov x22, x3                     // raw_n
    mov x23, x4                     // res
    mov x0, x21
    mov x1, x22
    add x2, sp, #64
    bl id_trim_utf8
    ldp x0, x1, [sp, #64]
    bl SYM(id_is_external)
    cbz x0, 1f
    stp xzr, xzr, [x23]
    stp xzr, xzr, [x23, #16]
    stp xzr, xzr, [x23, #32]
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x23, #IDR_ID]
    mov x9, #-1
    str x9, [x23, #IDR_INDEX]
    mov x9, #IDR_FLAG_EXTERNAL
    str x9, [x23, #IDR_FLAGS]
    mov x0, #0
    b 9f
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    mov x4, x23
    bl SYM(id_resolve)
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(id_resolve_target)

// int64_t id_emit_error(int64_t rc, const ID_RES *res):
// Emits br's structured error via errors.S for non-zero id_resolve result (1=not found, 2=ambiguous, 3=invalid).
FN(id_emit_error)
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    mov x0, #NOT_MINE
    ret
1:  ldp x0, x1, [x1, #IDR_ID]
    mov x2, #0
    mov x3, #0
    b SYM(error_not_found)
2:  ldp x2, x3, [x1, #IDR_MATCHES]
    ldp x0, x1, [x1, #IDR_ID]
    b SYM(error_ambiguous)
3:  ldp x0, x1, [x1, #IDR_ID]
    b SYM(error_invalid_id)
END(id_emit_error)

// ============================================================================
// Routes parsing & prefix routing (S13.5, setup_more.rt::parse_routes & match_route)
// ============================================================================

// id_json_skip_ws(x0 = p, x1 = end) -> x0 = next non-JSON-ws ptr. Leaf.
.p2align 2
id_json_skip_ws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 15f
    cmp w2, #'\t'
    b.eq 15f
    cmp w2, #'\r'
    b.eq 15f
    cmp w2, #'\n'
    b.ne 2f
15: add x0, x0, #1
    b 1b
2:  ret

// id_json_scan_str(x0 = p (at '"'), x1 = end, x2 = STR *unesc_out) -> x0 = next ptr after closing '"', or 0 on malformed.
.p2align 2
id_json_scan_str:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'"'
    b.ne 9f
    add x19, x0, #1                 // inside start
    mov x20, x19                    // cur
    mov x11, #0                     // has_escape
1:  cmp x20, x1
    b.hs 9f
    ldrb w9, [x20]
    cmp w9, #0x20
    b.lo 9f                         // unescaped control char invalid in JSON string
    cmp w9, #'"'
    b.eq 3f
    cmp w9, #'\\'
    b.ne 2f
    mov x11, #1
    add x20, x20, #2
    cmp x20, x1
    b.hi 9f
    b 1b
2:  add x20, x20, #1
    b 1b
3:  sub x12, x20, x19               // raw len
    add x20, x20, #1                // ptr after closing '"'
    cbz x11, 4f
    mov x0, x19
    mov x1, x12
    mov x2, x21
    bl SYM(json_unescape)
    cbnz x0, 9f
    mov x0, x20
    b 10f
4:  stp x19, x12, [x21]
    mov x0, x20
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// id_parse_route_line(x0 = p, x1 = n, x2 = STR *pfx_out, x3 = STR *path_out) -> 0 on valid {"prefix":..,"path":..}, NOT_MINE if malformed.
// Mirrors setup_more.rt::parse_route_parts (exact keys "prefix" and "path", string values, no duplicate or extra keys).
.p2align 2
id_parse_route_line:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] = STR key
    // [sp, #80..95] = STR val
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // pfx_out
    mov x22, x3                     // path_out
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x22]
    mov x23, #0                     // seen bits: bit0=prefix, bit1=path

    mov x0, x19
    mov x1, x20
    bl id_json_skip_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'{'
    b.ne 9f
    add x19, x0, #1

1:  mov x0, x19
    mov x1, x20
    bl id_json_skip_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'}'
    b.eq 7f
    // Scan key string
    mov x1, x20
    add x2, sp, #64
    bl id_json_scan_str
    cbz x0, 9f
    mov x1, x20
    bl id_json_skip_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne 9f
    add x0, x0, #1
    mov x1, x20
    bl id_json_skip_ws
    // Scan value string
    mov x1, x20
    add x2, sp, #80
    bl id_json_scan_str
    cbz x0, 9f
    mov x19, x0

    // Match key against "prefix" (6) or "path" (4)
    ldp x0, x1, [sp, #64]
    cmp x1, #6
    b.ne 2f
    ADDR x1, id_lit_prefix
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 9f
    tbnz x23, #0, 9f                // duplicate prefix
    orr x23, x23, #1
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x21]
    b 4f
2:  cmp x1, #4
    b.ne 9f
    ADDR x1, id_lit_path
    mov x2, #4
    bl SYM(k_equal)
    cbz x0, 9f
    tbnz x23, #1, 9f                // duplicate path
    orr x23, x23, #2
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x22]

4:  mov x0, x19
    mov x1, x20
    bl id_json_skip_ws
    cmp x0, x20
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #','
    b.eq 5f
    cmp w9, #'}'
    b.eq 7f
    b 9f
5:  add x19, x0, #1
    b 1b

7:  add x0, x0, #1
    mov x1, x20
    bl id_json_skip_ws
    cmp x0, x20
    b.ne 9f                         // trailing garbage after '}'
    cmp x23, #3                     // must have both prefix and path
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t id_route_lookup(const uint8_t *routes_p, uint64_t routes_n, const uint8_t *id_p, uint64_t id_n, STR *path_out):
// Validates all lines of routes.jsonl (setup_more.rt::parse_routes) and matches extract_route_prefix(id) (up to last '-' incl.).
// Returns: 0 = matched (*path_out set), 1 = valid routes & no match, NOT_MINE = invalid UTF-8 or malformed route line.
FN(id_route_lookup)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = STR trimmed_line
    // [sp, #96..111]  = STR r_pfx
    // [sp, #112..127] = STR r_path
    // [sp, #128..135] = STR *path_out
    // [sp, #136..143] = matched_flag (0 or 1)
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // id_p
    mov x22, x3                     // id_n
    str x4, [sp, #128]
    stp xzr, xzr, [x4]
    str xzr, [sp, #136]

    // Validate UTF-8 of entire routes file
    cbz x1, 1f
    bl SYM(k_utf8)
    cbz x0, .irl_fail

1:  // Extract route prefix of id: id[0 .. last('-') + 1], or 0 if no '-'
    mov x23, #0                     // want_pfx_len = 0 (no dash)
    mov x9, x22
2:  cbz x9, 3f
    sub x9, x9, #1
    ldrb w10, [x21, x9]
    cmp w10, #'-'
    b.ne 2b
    add x23, x9, #1

3:  // Scan every line of routes.jsonl (validating all lines even after first match)
    cmp x19, x20
    b.hs 8f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x24, x0                     // line_len
    add x25, x19, x24               // next_cur
    cmp x25, x20
    b.hs 4f
    add x25, x25, #1                // skip '\n'
4:  // Strip trailing '\r'
    cbz x24, 6f
    sub x9, x24, #1
    ldrb w10, [x19, x9]
    cmp w10, #'\r'
    b.ne 45f
    sub x24, x24, #1
45: mov x0, x19
    mov x1, x24
    add x2, sp, #80
    bl id_trim_utf8
    ldp x0, x1, [sp, #80]
    cbz x1, 6f                      // blank line
    ldrb w9, [x0]
    cmp w9, #'#'
    b.eq 6f                         // comment line
    add x2, sp, #96
    add x3, sp, #112
    bl id_parse_route_line
    cbnz x0, .irl_fail
    // Record first matching route
    ldr x9, [sp, #136]
    cbnz x9, 6f
    cbz x23, 6f
    ldp x0, x1, [sp, #96]
    cmp x1, x23
    b.ne 6f
    mov x1, x21
    mov x2, x23
    bl SYM(k_equal)
    cbz x0, 6f
    mov x9, #1
    str x9, [sp, #136]
    ldp x10, x11, [sp, #112]
    ldr x12, [sp, #128]
    stp x10, x11, [x12]
6:  mov x19, x25
    b 3b

8:  ldr x9, [sp, #136]
    cmp x9, #0
    cset x0, eq                     // 0 if matched, 1 if valid & no match
    b .irl_ret
.irl_fail:
    mov x0, #NOT_MINE
.irl_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(id_route_lookup)

// id_parent(x0 = p, x1 = n, x2 = STR *parent, x3 = uint64_t *number) -> 1 and both of them, if br's parse_id reads a child in it, else 0:
// a prefix of 1..64 signs before the last '-', a name of 1..40 signs in base 36, and numbers of 32 bits. The parent is put together from what
// was read, so that of `a-1.02.3` is `a-1.2`.
FN(id_parent)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x9, x1
1:  cbz x9, 9f
    sub x9, x9, #1
    ldrb w10, [x19, x9]
    cmp w10, #'-'
    b.ne 1b
    cbz x9, 9f
    cmp x9, #64
    b.hi 9f
    mov x10, #0
2:  ldrb w11, [x19, x10]
    sub w12, w11, #'a'
    cmp w12, #25
    b.ls 3f
    sub w12, w11, #'0'
    cmp w12, #10                    // the digits, and ':' behind them
    b.ls 3f
    cmp w11, #'_'
    b.eq 3f
    cmp w11, #'-'
    b.eq 3f
    cmp w11, #'.'
    b.eq 3f
    cmp w11, #'#'
    b.ne 9f
3:  add x10, x10, #1
    cmp x10, x9
    b.lo 2b
    add x10, x9, #1                 // the name
    mov x13, x10
4:  cmp x10, x20
    b.hs 9f                         // no dot behind it: no child
    ldrb w11, [x19, x10]
    cmp w11, #'.'
    b.eq 6f
    sub w12, w11, #'a'
    cmp w12, #25
    b.ls 5f
    sub w12, w11, #'0'
    cmp w12, #9
    b.hi 9f
5:  add x10, x10, #1
    b 4b
6:  sub x12, x10, x13
    cbz x12, 9f
    cmp x12, #40
    b.hi 9f
    mov x23, x10                    // the first dot
    mov x24, #0                     // has a number of the parent a zero in front?
    mov x14, #0                     // has the one that was read last?
    mov x9, #10
7:  orr x24, x24, x14               // at a dot
    mov x13, x10                    // the last dot
    mov x12, #0
    mov x14, #0
    add x10, x10, #1
    cmp x10, x20
    b.hs 9f
    ldrb w11, [x19, x10]
    cmp w11, #'0'
    cset x14, eq
71: cmp x10, x20
    b.hs 72f
    ldrb w11, [x19, x10]
    cmp w11, #'.'
    b.eq 72f
    sub w11, w11, #'0'
    cmp w11, #9
    b.hi 9f
    madd x12, x12, x9, x11
    lsr x11, x12, #32
    cbnz x11, 9f
    add x10, x10, #1
    b 71b
72: sub x11, x10, x13               // the dot and the digits
    cmp x11, #1
    b.eq 9f
    cmp x11, #2
    csel x14, x14, xzr, hi          // 0 alone is as it should be
    cmp x10, x20
    b.lo 7b
    str x12, [x22]
    stp x19, x13, [x21]
    mov x0, #1
    cbz x24, 10f
    mov x24, x13                    // where the parent ends
    mov x0, x20
    bl SYM(arena_alloc)
    mov x9, #0
    mov x10, #0
81: ldrb w11, [x19, x9]
    strb w11, [x0, x10]
    add x9, x9, #1
    add x10, x10, #1
    cmp x9, x23
    b.lo 81b
82: cmp x9, x24                     // at a dot, or at the end
    b.hs 86f
    mov w11, #'.'
    strb w11, [x0, x10]
    add x9, x9, #1
    add x10, x10, #1
83: ldrb w11, [x19, x9]             // no zero in front of another digit
    cmp w11, #'0'
    b.ne 84f
    add x12, x9, #1
    cmp x12, x24
    b.hs 84f
    ldrb w13, [x19, x12]
    cmp w13, #'.'
    b.eq 84f
    mov x9, x12
    b 83b
84: cmp x9, x24
    b.hs 86f
    ldrb w11, [x19, x9]
    cmp w11, #'.'
    b.eq 82b
    strb w11, [x0, x10]
    add x9, x9, #1
    add x10, x10, #1
    b 84b
86: stp x0, x10, [x21]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(id_parent)

NOTE_STACK
