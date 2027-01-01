// saidset.S (arm64): `br search` finds the issues with the word in a comment by `id IN (SELECT issue_id FROM comments WHERE ...)`. Its engine builds that set as an index tree with an
// entry for each such comment, equal ones among them, and has a mistake there: an entry that equals a divider, and whose page is full, is put at the start of the page left of the
// divider. The order is broken from then on, and searches in that page can miss others. So with some hundred such comments `br` doesn't find every issue, and this has to miss the same
// ones: here the tree grows as it does there, page by page (fsqlite-btree: index_insert, balance_nonroot, apply_child_replacement), without the pages themselves.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

#define SD_USABLE  0                    // bytes of a page
#define SD_ROOT    8                    // ND *
#define SD_ROOM    16                   // for so many keys a page has room
#define SD_MOST    24                   // the longest record that needs no overflow page
#define SD_CELLS   32                   // where balancing gathers keys
#define SD_PATH    48                   // {ND *, u64 which child} for each level
#define SD_LEVELS  16
#define SD_SIZE    (SD_PATH + SD_LEVELS * 16)

#define ND_KEYS    0                    // addresses of KY
#define ND_KIDS    8                    // addresses of ND, one more than keys. 0: a leaf
#define ND_COUNT   16
#define ND_USED    24                   // bytes, with the page's header and the cells' pointers
#define ND_SIZE    32

#define KY_TEXT    0                    // STR
#define KY_COST    16                   // bytes of its cell in a leaf, and of the pointer to it
#define KY_SIZE    32

#define SD_PAGES   16                   // more than balancing three pages can make

TEXT
.p2align 2

// SAID *said_new(uint64_t usable): an empty set whose pages have so many bytes
FN(said_new)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x0
    mov x0, #SD_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    str x20, [x19, #SD_USABLE]
    lsr x9, x20, #3
    add x9, x9, #24
    str x9, [x19, #SD_ROOM]         // a cell takes at least 8 bytes with its pointer
    sub x10, x20, #12               // (usable - 12) * 64 / 255 - 23
    lsl x10, x10, #6
    mov x11, #255
    udiv x10, x10, x11
    sub x10, x10, #23
    str x10, [x19, #SD_MOST]
    add x0, x9, x9, lsl #1
    lsl x0, x0, #3
    add x0, x0, #64
    bl SYM(arena_alloc)
    str x0, [x19, #SD_CELLS]
    mov x0, x19
    mov x1, #0
    bl sd_page
    str x0, [x19, #SD_ROOT]
    mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(said_new)

// sd_page(SAID *, is_inner) -> ND *, empty
sd_page:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #ND_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x9, [x19, #SD_ROOM]
    lsl x0, x9, #3
    bl SYM(arena_alloc)
    str x0, [x21, #ND_KEYS]
    mov x9, #8
    str x9, [x21, #ND_USED]
    cbz x20, 1f
    mov x9, #12
    str x9, [x21, #ND_USED]
    ldr x9, [x19, #SD_ROOM]
    lsl x0, x9, #3
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x21, #ND_KIDS]
1:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sd_find(ND *, const STR *key) -> x0 = the place of the key that a search meets first, x1 = 1. Or x1 = 0 and where it belongs
sd_find:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldr x19, [x0, #ND_KEYS]
    mov x20, x1
    mov x21, #0
    ldr x22, [x0, #ND_COUNT]
1:  cmp x21, x22
    b.hs 3f
    sub x23, x22, x21
    add x23, x21, x23, lsr #1
    ldr x0, [x19, x23, lsl #3]
    mov x1, x20
    bl SYM(k_compare)
    cbz x0, 4f
    tbz x0, #63, 2f
    add x21, x23, #1
    b 1b
2:  mov x22, x23
    b 1b
3:  mov x0, x21
    mov x1, #0
    b 5f
4:  mov x0, x23
    mov x1, #1
5:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// sd_shift(uint64_t *first, how many are behind it, by how many places): makes room, from the last one on
sd_shift:
    lsl x2, x2, #3
1:  cbz x1, 2f
    sub x1, x1, #1
    ldr x9, [x0, x1, lsl #3]
    add x10, x0, x1, lsl #3
    str x9, [x10, x2]
    b 1b
2:  ret

// sd_copy(uint64_t *to, const uint64_t *from, how many): from the first one on, so `to` may stand before `from`
sd_copy:
    cbz x2, 2f
1:  ldr x9, [x1], #8
    str x9, [x0], #8
    subs x2, x2, #1
    b.ne 1b
2:  ret

// sd_weigh(ND *): ND_USED of an inner page
sd_weigh:
    ldr x9, [x0, #ND_KEYS]
    ldr x10, [x0, #ND_COUNT]
    mov x11, #12
1:  cbz x10, 2f
    ldr x12, [x9], #8
    ldr x12, [x12, #KY_COST]
    add x11, x11, x12
    add x11, x11, #4                // the child's number
    sub x10, x10, #1
    b 1b
2:  str x11, [x0, #ND_USED]
    ret

// int64_t said_add(SAID *, const STR *id): one more comment of that issue. 0, or NOT_MINE for what this doesn't know
//   x19 SAID  x20 the key  x21 the page  x22 where in it  x23 the level
FN(said_add)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x0, #KY_SIZE
    bl SYM(arena_alloc)
    ldp x9, x10, [x20]
    mov x20, x0
    stp x9, x10, [x20, #KY_TEXT]
    cmp x10, #3
    b.lo 9f
    add x11, x10, #2                // a record of one text: the header's length, the text's kind, the text
    cmp x10, #57
    b.ls 1f
    add x11, x11, #1
1:  ldr x12, [x19, #SD_MOST]
    cmp x11, x12
    b.hi 9f
    add x12, x11, #3                // its length, and the pointer
    cmp x11, #127
    b.ls 2f
    add x12, x12, #1
2:  str x12, [x20, #KY_COST]
    ldr x21, [x19, #SD_ROOT]
    mov x23, #0
3:  ldr x9, [x21, #ND_KIDS]
    cbz x9, 6f
    cmp x23, #SD_LEVELS
    b.hs 9f
    mov x0, x21
    mov x1, x20
    bl sd_find
    add x9, x19, #SD_PATH
    add x9, x9, x23, lsl #4
    stp x21, x0, [x9]
    add x23, x23, #1
    ldr x9, [x21, #ND_KIDS]
    add x9, x9, x0, lsl #3
    cbnz x1, 4f
    ldr x21, [x9]
    b 3b
4:  ldr x21, [x9, #8]               // it equals a divider: to the start of what is right of it. The path says left all the same, as in `br`
5:  ldr x9, [x21, #ND_KIDS]
    mov x22, #0
    cbz x9, 7f
    cmp x23, #SD_LEVELS
    b.hs 9f
    add x10, x19, #SD_PATH
    add x10, x10, x23, lsl #4
    stp x21, xzr, [x10]
    add x23, x23, #1
    ldr x21, [x9]
    b 5b
6:  mov x0, x21
    mov x1, x20
    bl sd_find
    add x22, x0, x1                 // behind the one that is there
7:  ldr x9, [x21, #ND_USED]
    ldr x10, [x20, #KY_COST]
    add x9, x9, x10
    ldr x10, [x19, #SD_USABLE]
    cmp x9, x10
    b.hi 8f
    str x9, [x21, #ND_USED]
    ldr x9, [x21, #ND_KEYS]
    ldr x10, [x21, #ND_COUNT]
    add x0, x9, x22, lsl #3
    sub x1, x10, x22
    add x10, x10, #1
    str x10, [x21, #ND_COUNT]
    mov x2, #1
    mov x21, x0
    bl sd_shift
    str x20, [x21]
    mov x0, #0
    b 10f
8:  mov x0, x19
    mov x1, x20
    mov x2, x22
    mov x3, x23
    bl sd_balance
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(said_add)

// sd_balance(SAID *, KY *, where in its page, how many levels are above) -> 0 or NOT_MINE: the page is full. It, one on each side of it and the new key are laid out anew
//   x19 SAID  x20 the key  x21 its place  x22 the page above  x23 the first of the pages  x24 how many  x25 the level of the page above  x26 the pages that come out
//   x27 the gathered keys, how many they are x28
sd_balance:
    stp x29, x30, [sp, #-(96 + SD_PAGES * 16)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: the new pages. Behind them the dividers
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x25, x3
    cbnz x25, 1f
    mov x0, x19                     // the root is a leaf: it goes one down
    mov x1, #1
    bl sd_page
    ldr x9, [x0, #ND_KIDS]
    ldr x10, [x19, #SD_ROOT]
    str x10, [x9]
    str x0, [x19, #SD_ROOT]
    stp x0, xzr, [x19, #SD_PATH]
    mov x25, #1
1:  sub x25, x25, #1
    add x9, x19, #SD_PATH
    add x9, x9, x25, lsl #4
    ldp x22, x10, [x9]              // the page above, and which of its children `br` holds for the full one
    ldr x11, [x22, #ND_COUNT]
    add x11, x11, #1
    mov x23, #0
    mov x24, x11
    cmp x11, #3
    b.ls 2f
    mov x24, #3
    cmp x10, #1
    b.ls 2f
    sub x23, x10, #1
    add x12, x10, #1
    cmp x12, x11
    b.lo 2f
    sub x23, x11, #3
2:  ldr x27, [x19, #SD_CELLS]
    mov x28, #0
    sub x10, x10, x23               // which of the three it is
    mov x11, #0
3:  ldr x12, [x22, #ND_KIDS]
    add x13, x23, x11
    ldr x12, [x12, x13, lsl #3]
    ldr x14, [x12, #ND_KEYS]
    ldr x15, [x12, #ND_COUNT]
    mov x12, #0
4:  cmp x11, x10
    b.ne 5f
    cmp x12, x21
    b.ne 5f
    str x20, [x27, x28, lsl #3]
    add x28, x28, #1
5:  cmp x12, x15
    b.hs 6f
    ldr x9, [x14, x12, lsl #3]
    str x9, [x27, x28, lsl #3]
    add x28, x28, #1
    add x12, x12, #1
    b 4b
6:  cmp x11, x10
    b.ne 7f
    cmp x21, x15
    b.ls 7f                         // it is among them
    str x20, [x27, x28, lsl #3]
    add x28, x28, #1
7:  add x11, x11, #1
    cmp x11, x24
    b.hs 8f
    ldr x12, [x22, #ND_KEYS]        // the divider comes down
    ldr x9, [x12, x13, lsl #3]
    str x9, [x27, x28, lsl #3]
    add x28, x28, #1
    b 3b
8:  mov x26, #0
    mov x21, #0                     // the next key
    // As many as fit on a page, one for a divider, and so on
11: cmp x26, #SD_PAGES
    b.hs 90f
    cmp x26, x24
    b.hs 12f
    ldr x9, [x22, #ND_KIDS]
    add x10, x23, x26
    ldr x20, [x9, x10, lsl #3]
    b 13f
12: mov x0, x19
    mov x1, #0
    bl sd_page
    mov x20, x0
13: add x9, sp, #96
    str x20, [x9, x26, lsl #3]
    ldr x10, [x19, #SD_USABLE]
    mov x11, #8                     // used
    mov x12, #0                     // how many
14: add x13, x21, x12
    cmp x13, x28
    b.hs 15f
    ldr x14, [x27, x13, lsl #3]
    ldr x14, [x14, #KY_COST]
    add x14, x14, x11
    cmp x14, x10
    b.hi 15f
    mov x11, x14
    add x12, x12, #1
    b 14b
15: sub x14, x28, x13
    cmp x14, #1
    b.ne 16f
    cmp x12, #1                     // a divider needs a key behind it
    b.ls 90f
    sub x12, x12, #1
    sub x13, x13, #1
    ldr x14, [x27, x13, lsl #3]
    ldr x14, [x14, #KY_COST]
    sub x11, x11, x14
16: cbz x12, 90f
    str x11, [x20, #ND_USED]
    str x12, [x20, #ND_COUNT]
    ldr x0, [x20, #ND_KEYS]
    add x1, x27, x21, lsl #3
    mov x2, x12
    mov x21, x13
    bl sd_copy
    cmp x21, x28
    b.hs 17f
    ldr x9, [x27, x21, lsl #3]
    add x10, sp, #(96 + SD_PAGES * 8)
    str x9, [x10, x26, lsl #3]
    add x21, x21, #1
    add x26, x26, #1
    b 11b
17: add x26, x26, #1
    // The page above: x24 children go, x26 come
    ldr x10, [x22, #ND_COUNT]
    cmp x26, x24
    b.hs 171f
    sub x20, x26, x24               // fewer: what is behind them moves up
    ldr x9, [x22, #ND_KEYS]
    add x11, x23, x26
    sub x11, x11, #1
    add x0, x9, x11, lsl #3
    add x11, x23, x24
    sub x11, x11, #1
    add x1, x9, x11, lsl #3
    sub x2, x10, x11
    bl sd_copy
    ldr x9, [x22, #ND_KIDS]
    ldr x10, [x22, #ND_COUNT]
    add x11, x23, x26
    add x0, x9, x11, lsl #3
    add x11, x23, x24
    add x1, x9, x11, lsl #3
    add x10, x10, #1
    sub x2, x10, x11
    bl sd_copy
    b 172f
171:
    sub x20, x26, x24               // so many more
    ldr x9, [x19, #SD_ROOM]
    add x11, x10, x20
    cmp x11, x9
    b.hs 90f
    ldr x0, [x22, #ND_KEYS]
    add x11, x23, x24
    sub x11, x11, #1                // the first divider that stays behind them
    add x0, x0, x11, lsl #3
    sub x1, x10, x11
    mov x2, x20
    bl sd_shift
    ldr x0, [x22, #ND_KIDS]
    ldr x10, [x22, #ND_COUNT]
    add x11, x23, x24
    add x0, x0, x11, lsl #3
    add x10, x10, #1
    sub x1, x10, x11
    mov x2, x20
    bl sd_shift
172:
    ldr x0, [x22, #ND_KEYS]
    add x0, x0, x23, lsl #3
    add x1, sp, #(96 + SD_PAGES * 8)
    sub x2, x26, #1
    bl sd_copy
    ldr x0, [x22, #ND_KIDS]
    add x0, x0, x23, lsl #3
    add x1, sp, #96
    mov x2, x26
    bl sd_copy
    ldr x10, [x22, #ND_COUNT]
    add x10, x10, x20
    str x10, [x22, #ND_COUNT]
    // Is it too full now? Then it is halved, and the page above it gets one more
18: mov x0, x22
    bl sd_weigh
    ldr x9, [x22, #ND_USED]
    ldr x10, [x19, #SD_USABLE]
    cmp x9, x10
    b.ls 80f
    ldr x20, [x22, #ND_COUNT]
    cmp x20, #3
    b.lo 90f
    mov x0, x19
    mov x1, #1
    bl sd_page
    mov x21, x0                     // the right half
    lsr x23, x20, #1
    ldr x9, [x22, #ND_KEYS]
    ldr x24, [x9, x23, lsl #3]      // the key between them
    add x10, x23, #1
    sub x2, x20, x10
    str x2, [x21, #ND_COUNT]
    str x23, [x22, #ND_COUNT]
    ldr x0, [x21, #ND_KEYS]
    add x1, x9, x10, lsl #3
    bl sd_copy
    ldr x0, [x21, #ND_KIDS]
    ldr x1, [x22, #ND_KIDS]
    add x10, x23, #1
    add x1, x1, x10, lsl #3
    sub x2, x20, x23
    bl sd_copy
    mov x0, x21
    bl sd_weigh
    mov x0, x22
    bl sd_weigh
    ldr x9, [x21, #ND_USED]
    ldr x10, [x22, #ND_USED]
    ldr x11, [x19, #SD_USABLE]
    cmp x9, x11
    b.hi 90f
    cmp x10, x11
    b.hi 90f
    cbnz x25, 19f
    mov x0, x19                     // it was the root
    mov x1, #1
    bl sd_page
    str x0, [x19, #SD_ROOT]
    mov x9, #1
    str x9, [x0, #ND_COUNT]
    ldr x9, [x0, #ND_KIDS]
    stp x22, x21, [x9]
    ldr x9, [x0, #ND_KEYS]
    str x24, [x9]
    bl sd_weigh
    b 80f
19: sub x25, x25, #1
    add x9, x19, #SD_PATH
    add x9, x9, x25, lsl #4
    ldr x20, [x9]
    ldr x9, [x20, #ND_KIDS]
    ldr x10, [x20, #ND_COUNT]
    mov x23, #0
20: ldr x11, [x9, x23, lsl #3]
    cmp x11, x22
    b.eq 21f
    add x23, x23, #1
    cmp x23, x10
    b.ls 20b
    b 90f
21: ldr x0, [x20, #ND_KEYS]
    add x0, x0, x23, lsl #3
    sub x1, x10, x23
    mov x2, #1
    bl sd_shift
    ldr x0, [x20, #ND_KIDS]
    add x0, x0, x23, lsl #3
    add x0, x0, #8
    ldr x10, [x20, #ND_COUNT]
    sub x1, x10, x23
    mov x2, #1
    bl sd_shift
    ldr x9, [x20, #ND_KEYS]
    str x24, [x9, x23, lsl #3]
    ldr x9, [x20, #ND_KIDS]
    add x9, x9, x23, lsl #3
    str x21, [x9, #8]
    ldr x10, [x20, #ND_COUNT]
    add x10, x10, #1
    str x10, [x20, #ND_COUNT]
    mov x22, x20
    b 18b
80: mov x0, #0
    b 91f
90: mov x0, #NOT_MINE
91: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + SD_PAGES * 16)
    ret

// void said_prune(const SAID *, const SET *, uint8_t *marks): takes the mark off each issue that the search in the tree doesn't find
//   x19 SAID  x20 the issue  x21 how many are left  x22 its mark  x23 the page
FN(said_prune)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x1, #S_ISSUES]
    mov x22, x2
    ldr x9, [x19, #SD_ROOT]
    ldr x9, [x9, #ND_KIDS]
    cbz x9, 8f                      // one page: nothing is out of order
1:  cbz x21, 8f
    ldrb w9, [x22]
    cbz w9, 4f
    ldr x23, [x19, #SD_ROOT]
2:  mov x0, x23
    add x1, x20, #I_ID
    bl sd_find
    cbnz x1, 4f
    ldr x9, [x23, #ND_KIDS]
    cbz x9, 3f
    ldr x23, [x9, x0, lsl #3]
    b 2b
3:  strb wzr, [x22]
4:  add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    sub x21, x21, #1
    b 1b
8:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(said_prune)

// said_sort(uint64_t *pairs, count, uint64_t *room for as many) -> where they are: pairs of a number and an address, by the number. Eight times by a byte of it, from the last one on
//   x19 the pairs  x20 how many  x21 the other room  x22 the byte's place
FN(said_sort)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, #2048
    bl SYM(arena_alloc)
    mov x22, #0
1:  mov x9, #0                      // how many have each byte
2:  str xzr, [x0, x9]
    add x9, x9, #8
    cmp x9, #2048
    b.lo 2b
    mov x9, #0
3:  cmp x9, x20
    b.hs 4f
    add x10, x19, x9, lsl #4
    ldr x10, [x10]
    lsr x10, x10, x22
    and x10, x10, #255
    ldr x11, [x0, x10, lsl #3]
    add x11, x11, #1
    str x11, [x0, x10, lsl #3]
    add x9, x9, #1
    b 3b
4:  mov x9, #0                      // where the first of each goes
    mov x10, #0
5:  ldr x11, [x0, x9]
    str x10, [x0, x9]
    add x10, x10, x11
    add x9, x9, #8
    cmp x9, #2048
    b.lo 5b
    mov x9, #0
6:  cmp x9, x20
    b.hs 7f
    add x10, x19, x9, lsl #4
    ldp x11, x12, [x10]
    lsr x10, x11, x22
    and x10, x10, #255
    ldr x13, [x0, x10, lsl #3]
    add x14, x13, #1
    str x14, [x0, x10, lsl #3]
    add x13, x21, x13, lsl #4
    stp x11, x12, [x13]
    add x9, x9, #1
    b 6b
7:  mov x9, x19
    mov x19, x21
    mov x21, x9
    add x22, x22, #8
    cmp x22, #64
    b.lo 1b
    mov x0, x19
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(said_sort)

NOTE_STACK
