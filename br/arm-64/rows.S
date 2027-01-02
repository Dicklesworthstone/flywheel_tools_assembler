// rows.S (arm64): the issues as br's database has them, and whether `br` answers from its rows as they are.
// Rules: beads_rattle's docs/SPEC.md S13.3, and br's own src/sync/mod.rs for the witness of the file. db.S reads the pages.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "page.h"
#include "sysdef.h"
#include "db.h"

// A list that grows: address, how many, room for how many
#define V_P 0
#define V_N 8
#define V_CAP 16

// What `metadata` says, each a STR
#define M_HASH 0
#define M_FLUSH 16
#define M_UNIMPORTED 32
#define M_RECEIPT 48
#define M_WAITS 64
#define M_FAST 80
#define M_PENDING 96
#define M_SIZE 112

// The headers of beads.db (100 bytes), its -wal (32) and its -shm (136), before the first read and at the end
#define SN_SETUP 0
#define SN_BYTES 16
#define SN_HALF LOOK_SIZE
#define SN_SIZE (16 + 2 * SN_HALF)

// What a column of `issues` has to be. NULL is right where the number is odd
#define IS_SKIPPED 0
#define IS_TEXT 1
#define IS_ALWAYS 2
#define IS_DATE 3
#define IS_MOMENT 4
#define IS_NUMBER 5
#define IS_COUNT 6
#define IS_FLAG 7        // 0 or 1. The offset is the bit
#define COLUMNS 39

BSS_SYM(rw_stop, 8, 3)              // 1: an import found settings that end the command, also if it asks again
BSS_SYM(rw_policy_bad, 8, 3)        // 1: nothing was imported, since `br` refuses the policy before that

// What the walks of rows_set share
#define W_DB 0
#define W_SET 8
#define W_LIST 16        // V_*
#define W_ORDER 48       // u32[]: the labels as the index has them, and how many
#define W_SIZE 64
#define RW_LOST 0xFFFFFFFF          // in the place of an issue's index: there is none

BSS_SYM(rw_need_import, 8, 3)
BSS_SYM(rw_pfx_key, 16, 3)
BSS_SYM(rw_pfx_multi, 8, 3)
BSS_SYM(rw_lbl_corrupt_db, 8, 3)

TEXT

// rw_room(x0 = list, x1 = bytes of an item, a multiple of 16): the address of one more item, all zeros
rw_room:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #V_P]
    ldr x9, [x19, #V_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #64
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #V_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #V_P]
    mul x9, x22, x20
    mov x10, #0
1:  cmp x10, x9
    b.hs 2f
    ldr q0, [x21, x10]
    str q0, [x0, x10]
    add x10, x10, #16
    b 1b
2:  mov x21, x0
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #V_N]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_text(x0 = DB_VAL, x1 = STR): 0 for a text of UTF-8, which is then in the STR, or NOT_MINE
rw_text:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [x0, #DV_PTR]
    stp x9, x10, [x1]
    mov x0, x9
    mov x1, x10
    bl SYM(k_utf8)
    cbz x0, 1f
    mov x0, #0
    b 2f
1:  mov x0, #NOT_MINE
2:  ldp x29, x30, [sp], #16
    ret

#define SECOND 1000000000

// rw_shown(x0 = const DATE *, x1 = STR *): the date as `br` prints it
//   x19 STR  x20 g_ctx  x21 the text
rw_shown:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_OUT_LEN]    // behind the answer, and then taken off
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    str x21, [x20, #CTX_OUT_LEN]
    sub x9, x9, x21
    str x9, [x19, #8]
    ldr x10, [x20, #CTX_OUT_PTR]
    add x21, x10, x21
    mov x0, #32                     // it has at most 30
    bl SYM(arena_alloc)
    str x0, [x19]
    ldp q0, q1, [x21]
    stp q0, q1, [x0]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_date(x0 = STR, x1 = DATE): the date of a row, and its text as `br` prints it. `br` writes +00:00 there and shows Z, SQLite's own default is
// without a zone, and others write what they like. NOT_MINE for what is no date for `br`, and for a leap second.
//   x19 STR  x20 DATE  x21 the text  x22 its length
rw_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19]
    cmp x22, #19
    b.lo 9f
    cmp x22, #40
    b.hi 9f
    ldrb w9, [x21, #10]
    cmp x22, #19
    b.ne 1f
    cmp w9, #' '
    b.ne 9f
    b 2f
1:  cmp w9, #'T'
    b.ne 7f
    add x10, x21, x22
    ldrb w9, [x10, #-1]
    sub x11, x22, #1                // where the zone begins
    cmp w9, #'Z'
    b.eq 12f
    cmp x22, #25
    b.lo 9f
    sub x11, x22, #6
    cmp w9, #'0'
    b.ne 7f
    ldrb w9, [x10, #-6]
    cmp w9, #'+'
    b.ne 7f
    ldur w10, [x10, #-5]            // "00:0"
    movz w12, #0x3030
    movk w12, #0x303a, lsl #16
    cmp w10, w12
    b.ne 7f
12: subs x12, x11, #19              // the point and its digits: 3, 6 or 9 of them, and the last three say something
    b.eq 13f
    cmp x12, #4
    b.eq 121f
    cmp x12, #7
    b.eq 121f
    cmp x12, #10
    b.ne 7f
121: add x12, x21, x11
    ldrb w9, [x12, #-1]
    ldrb w10, [x12, #-2]
    ldrb w12, [x12, #-3]
    orr w9, w9, w10
    orr w9, w9, w12
    cmp w9, #'0'
    b.eq 7f
13: add x12, x11, #1
    cmp x12, x22
    b.eq 6f
    mov x22, x11
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, #0
3:  ldrb w10, [x21, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x22
    b.lo 3b
    mov w10, #'Z'
    strb w10, [x0, x22]
    mov w10, #'T'
    strb w10, [x0, #10]
    add x22, x22, #1
    mov x21, x0
    stp x21, x22, [x19]
6:  mov x0, x21
    mov x1, x22
    mov x2, x20
    bl SYM(date_read)
    b 10f
7:  mov x0, x21                     // another zone, a blank before the time, other digits
    mov x1, x22
    mov x2, x20
    bl SYM(date_parse_rfc3339)
    cbnz x0, 9f
    ldr w9, [x20, #8]
    NUMBER w10, SECOND
    cmp w9, w10
    b.hs 9f
    mov x0, x20
    mov x1, x19
    bl rw_shown
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

BSS_SYM(g_dates_raw, 8, 3)          // 1: a row that was read has created_at or updated_at in another form than `br` writes
BSS_SYM(g_dates_far, 8, 3)          // 1: one that was read lies far from now, where there is no place for it in the order
TEXT

#define DAY_SECONDS 86400
#define ORDER_DAYS 1000000          // so that no year before 0 is below zero
#define ORDER_YEAR_1900 2208988800  // seconds before 1970
#define ORDER_YEAR_2200 7258118400

.macro WIDE reg, value              // up to 48 bits
    movz \reg, #((\value) & 0xffff)
    movk \reg, #(((\value) >> 16) & 0xffff), lsl #16
    movk \reg, #(((\value) >> 32) & 0xffff), lsl #32
.endm

// rw_order(x0 = the row's text, x1 = its length, x2 = const DATE *) -> its place in SQL's order of texts, within 2^39 of zero; x1 = 0, or NOT_MINE.
// The local day, blank or T, the local time, and then: no fraction and +, none and -, a fraction, none and Z or z, as their bytes go. That two texts of
// the same local second with fractions differ in the zone or in the number of digits alone isn't seen: those go by the nanosecond. Leaf.
rw_order:
    ldr x9, [x2]                    // the second
    add x10, x0, x1
    ldrb w11, [x0, #10]
    mov x3, #0                      // 1: `br` doesn't write it so
    mov x4, #0                      // what comes behind the second
    mov x5, #1                      // 0 for a blank, 2 for a t
    cmp w11, #' '
    b.ne 1f
    mov x5, #0
    mov x3, #1
    b 2f
1:  cmp w11, #'T'
    b.eq 2f
    cmp w11, #'t'
    b.ne 9f
    mov x5, #2
    mov x3, #1
2:  cmp x1, #19
    b.eq 5f
    ldrb w11, [x0, #19]
    cmp w11, #'.'
    mov x12, #2
    csel x4, x12, x4, eq
    ldrb w12, [x10, #-1]
    mov x13, #3
    cmp w12, #'Z'
    b.eq 21f
    mov x13, #4
    cmp w12, #'z'
    b.ne 3f
21: mov x3, #1
    cmp w11, #'.'
    csel x4, x4, x13, eq
    b 5f
3:  ldrb w12, [x10, #-6]            // +hh:mm
    cmp w12, #'-'
    b.eq 31f
    cmp w12, #'+'
    b.ne 9f
31: ldrb w13, [x10, #-5]
    ldrb w14, [x10, #-4]
    ldrb w15, [x10, #-2]
    ldrb w16, [x10, #-1]
    sub w13, w13, #'0'
    sub w14, w14, #'0'
    sub w15, w15, #'0'
    sub w16, w16, #'0'
    mov w17, #10
    madd w13, w13, w17, w14
    madd w15, w15, w17, w16
    mov w17, #60
    madd w13, w13, w17, w15
    mul w13, w13, w17               // the zone in seconds
    cbz w13, 4f
    mov x3, #1
4:  cmp w12, #'-'
    b.eq 41f
    add x9, x9, w13, uxtw
    b 5f
41: sub x9, x9, w13, uxtw
    mov x3, #1
    cmp w11, #'.'
    mov x12, #1
    csel x4, x4, x12, eq
5:  ADDR x12, SYM(g_dates_raw)
    cbz x3, 51f
    str x3, [x12]
51: WIDE x13, ORDER_YEAR_1900
    add x14, x9, x13
    tbnz x14, #63, 6f
    WIDE x13, ORDER_YEAR_2200
    cmp x9, x13
    b.lt 7f
6:  mov x13, #1
    ADDR x14, SYM(g_dates_far)
    str x13, [x14]
7:  ldr x12, [x12]                  // the two don't go together
    ADDR x14, SYM(g_dates_far)
    ldr x14, [x14]
    tst x12, x14
    b.ne 9f
    mov x0, x9
    mov x1, x4
    mov x2, x5
    b SYM(row_date_place)
9:  mov x1, #NOT_MINE
    ret

// int64_t row_date_place(int64_t second, uint64_t behind, uint64_t t): where a text with this local second stands: behind it 0 nothing and +, 1 -, 2 a
// fraction, 3 Z, 4 z, and before it a blank (t = 0), T (1) or t (2). Leaf. x1 = 0 for rw_order
FN(row_date_place)
    WIDE x13, DAY_SECONDS
    WIDE x16, ORDER_DAYS
    mul x14, x16, x13
    add x9, x0, x14
    udiv x15, x9, x13               // whole days
    msub x9, x15, x13, x9           // and what is left of the last one
    sub x15, x15, x16
    add x15, x15, x15, lsl #1       // each day comes three times
    add x15, x15, x2
    madd x9, x15, x13, x9
    add x0, x1, x9, lsl #3
    mov x1, #0
    ret
END(row_date_place)

// int64_t row_date_of(const DB_VAL *, DATE *): what `br` reads from a column with a date. 0, or something else for nothing, for what it doesn't read, or
// what this one doesn't
FN(row_date_of)
    mov x2, #0
    b rw_moment
END(row_date_of)

// int64_t row_date_shown(const DB_VAL *, DATE *, STR *): the same, and as `br` prints it
FN(row_date_shown)
    b rw_moment
END(row_date_shown)

// rw_moment(x0 = DB_VAL, x1 = DATE, x2 = STR * or 0): a date of a row as `br` reads it (parse_datetime_value), and in STR as it prints it. x0 = 0, 1 if there is
// nothing (NULL, or a text without a letter: the caller knows whether that is 1970), 2 if `br` can't read it, 3 if it has a stand-in for that (unread.S), or NOT_MINE. x1 = the place of a number in SQL's
// order, where numbers come before all texts.
//   x19 DB_VAL  x20 DATE  x21 STR  x22 the place
rw_moment:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    ldr x9, [x19, #DV_TYPE]
    cbz x9, 6f
    cmp x9, #DB_VAL_INT
    b.eq 1f
    cmp x9, #DB_VAL_FLOAT
    b.eq 2f
    cmp x9, #DB_VAL_TEXT
    b.ne 7f                         // a BLOB
    mov x0, x19
    add x1, sp, #48
    bl rw_text
    cbnz x0, 9f
    ldr x9, [sp, #56]
    cbz x9, 6f
    add x0, sp, #48
    mov x1, x20
    bl rw_date
    cbz x0, 4f
    ldp x0, x1, [x19, #DV_PTR]
    mov x2, x20
    bl rw_unread
    cmp x0, #2
    b.ne 10f
    b 7f
1:  ldr x0, [x19, #DV_INT]
    mov x1, x20
    bl rw_number
    mov x22, x0
    b 3f
2:  ldr x0, [x19, #DV_INT]
    mov x1, x20
    bl rw_real
    mov x22, x0
    cbnz x1, 9f
3:  cbz x21, 5f
    mov x0, x20
    mov x1, x21
    bl rw_shown
    b 5f
4:  cbz x21, 5f
    ldp x9, x10, [sp, #48]
    stp x9, x10, [x21]
5:  mov x0, #0
    b 10f
6:  mov x0, #1
    b 10f
7:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(unread_give)
    b 10f
9:  mov x0, #NOT_MINE
10: mov x1, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t row_date_usual(DB_VAL *, uint64_t needed): (2 with `needed`: whatever text there is stays, as `br` carries it along without reading it) a date in another form than a text becomes the text that `br` prints for it, and a text without a letter NULL,
// or 1970 where there has to be a date. 0 also for a text, which stays, and for a stand-in (unread.S); not 0 for what `br` can't read, or what this one doesn't
FN(row_date_usual)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = DATE, [sp, #48] = STR
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #DV_TYPE]
    cbz x9, 4f
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldr x9, [x19, #DV_LEN]
    cbz x9, 1f
    mov x0, x19                     // a text stays, if `br` can read it
    add x1, sp, #32
    add x2, sp, #48
    bl rw_moment
    cmp x0, #3
    b.eq 3f
    cmp x0, #1
    b.ls 8f
    cmp x0, #2                      // without stand-ins it goes on with the text. If that leads nowhere, the next run has them
    b.ne 9f
    tbz x20, #1, 9f
    b 8f
1:  mov x0, x19
    add x1, sp, #32
    add x2, sp, #48
    bl rw_moment
    cbz x0, 3f
    cmp x0, #3
    b.eq 3f
    cmp x0, #1
    b.ne 9f
    tbz x20, #0, 5f
2:  add x0, sp, #32
    add x1, sp, #48
    bl rw_epoch
3:  mov x9, #DB_VAL_TEXT
    ldp x10, x11, [sp, #48]
    stp x9, x10, [x19]
    str x11, [x19, #DV_LEN]
    b 8f
4:  tbnz x20, #0, 2b
5:  stp xzr, xzr, [x19]
    str xzr, [x19, #DV_LEN]
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(row_date_usual)

// rw_epoch(x0 = DATE, x1 = STR): the first moment of 1970, which is what `br` reads where there has to be a date and nothing stands. Leaf.
rw_epoch:
    stp xzr, xzr, [x0]
    ADDR x9, rw_s_epoch
    mov x10, #20
    stp x9, x10, [x1]
    ret

// rw_unread(x0 = a text that isn't empty and that rw_date doesn't take, x1 = its length, x2 = DATE, which may change) -> 2 if none of the three ways in which
// `br` reads a date (parse_datetime) takes it, or NOT_MINE where that isn't sure. `br` lets chrono read a date with `%Y-%m-%d %H:%M:%S`, which takes single
// digits and blanks before them, too.
//   x19 text  x20 its length  x21 DATE  x22 the day
rw_unread:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x9, #0                      // each of the three has two colons, and only one that begins with a digit has a letter
    mov x11, #0
    mov x12, #0
0:  ldrb w10, [x19, x9]
    cmp w10, #':'
    cset w13, eq
    add x11, x11, x13
    orr w10, w10, #0x20
    sub w10, w10, #'a'
    cmp w10, #25
    cset w13, ls
    orr x12, x12, x13
    add x9, x9, #1
    cmp x9, x20
    b.lo 0b
    cmp x11, #2
    b.lo 8f
    ldrb w10, [x19]
    sub w10, w10, #'0'
    cmp w10, #9
    b.ls 01f
    cbnz x12, 8f
01: mov x9, #0
    mov x11, #0
1:  ldrb w10, [x19, x9]
    tbnz w10, #7, 9f                // chrono knows more signs for a minus, and more blanks
    cmp w10, #'-'
    cset w12, eq
    orr x11, x11, x12
    add x9, x9, #1
    cmp x9, x20
    b.lo 1b
    ldrb w10, [x19]
    cmp w10, #' '
    b.ls 9f
    cmp w10, #'+'
    b.eq 9f
    cmp w10, #'-'
    b.eq 9f
    sub w12, w10, #'0'
    cmp w12, #9
    b.hi 8f                         // it begins with something else
    cbz x11, 8f                     // no year ends here
    cmp x20, #10
    b.lo 9f
    mov x0, x19
    ADDR x1, rw_s_day
    mov x2, #10
    bl rw_like
    cbz x0, 9f
    ldrb w9, [x19, #5]              // is there such a day?
    ldrb w10, [x19, #6]
    sub w9, w9, #'0'
    sub w10, w10, #'0'
    mov w11, #10
    madd w10, w9, w11, w10
    sub w9, w10, #1
    cmp w9, #12
    b.hs 8f
    ldrb w9, [x19, #8]
    ldrb w12, [x19, #9]
    sub w9, w9, #'0'
    sub w12, w12, #'0'
    madd w22, w9, w11, w12
    cbz w22, 8f
    mov w9, #1
    lsl w9, w9, w10
    mov w12, #31
    mov w11, #0x0a50                // April, June, September, November
    tst w9, w11
    mov w11, #30
    csel w12, w11, w12, ne
    cmp w22, w12
    b.hi 8f
    cmp w10, #2
    b.ne 2f
    cmp w22, #29
    b.hi 8f
    b.lo 2f
    ldrb w9, [x19]                  // the 29th of February
    ldrb w10, [x19, #1]
    ldrb w11, [x19, #2]
    ldrb w12, [x19, #3]
    sub w9, w9, #'0'
    sub w10, w10, #'0'
    sub w11, w11, #'0'
    sub w12, w12, #'0'
    mov w13, #10
    madd w9, w9, w13, w10
    madd w11, w11, w13, w12
    tst w11, #3
    b.ne 8f
    cbnz w11, 2f
    tst w9, #3
    b.ne 8f
2:  cmp x20, #10
    b.eq 8f                         // a day without a time
    ldrb w9, [x19, #10]
    orr w10, w9, #0x20
    cmp w10, #'t'
    b.eq 3f
    cmp w9, #' '
    b.ne 9f
    cmp x20, #16
    b.lo 9f
    add x0, x19, #11
    ADDR x1, rw_s_time
    sub x2, x20, #11
    mov x9, #8
    cmp x2, x9
    csel x2, x2, x9, lo
    bl rw_like
    cbz x0, 9f
    cmp x20, #16
    b.eq 8f                         // no seconds
    cmp x20, #19
    b.ls 9f
3:  mov x0, x19                     // a zone is missing, or no hour is so late
    mov x1, x20
    mov x2, x21
    bl SYM(date_parse_rfc3339)
    cbz x0, 9f                      // it is one that rw_date refuses: a leap second, or too many digits
8:  mov x0, #2
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_like(x0 = text, x1 = its form, with a 0 for each digit, x2 = how long) -> 1 or 0. Leaf.
rw_like:
    mov x9, #0
1:  cmp x9, x2
    b.hs 3f
    ldrb w10, [x0, x9]
    ldrb w11, [x1, x9]
    add x9, x9, #1
    cmp w11, #'0'
    b.ne 2f
    sub w10, w10, #'0'
    cmp w10, #9
    b.ls 1b
    b 4f
2:  cmp w10, w11
    b.eq 1b
4:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// rw_number(x0 = seconds, milliseconds, microseconds or nanoseconds since 1970, or before it, x1 = DATE) -> its place in SQL's order. As
// datetime_from_epoch_auto: the size without the sign says which. Leaf.
rw_number:
    mov x15, #0
    tbz x0, #63, 1f
    mov x15, #1
    neg x0, x0
1:  mov x9, #1
    mov x10, #0                     // which of the four
    WIDE x11, 10000000000           // 10^10
    cmp x0, x11
    b.ls 2f
    mov x9, #1000
    mov x10, #1
    mul x11, x11, x9
    cmp x0, x11
    b.ls 2f
    mov x10, #2
    mov x12, #1000
    mul x9, x9, x12
    mul x11, x11, x12
    cmp x0, x11
    b.ls 2f
    mov x10, #3
    mul x9, x9, x12
2:  udiv x12, x0, x9
    msub x13, x12, x9, x0           // what is behind the second
    lsl x10, x10, #36
    cbz x15, 3f
    neg x10, x10
    neg x12, x12
    cbz x13, 3f
    sub x12, x12, #1                // the second that it lies in began earlier
    sub x13, x9, x13
3:  WIDE x14, SECOND
    udiv x14, x14, x9
    mul x13, x13, x14
    str x12, [x1]
    str x13, [x1, #8]
    add x0, x12, x10
    mov x9, #1
    sub x0, x0, x9, lsl #39
    ret

// rw_real(x0 = the eight bytes of a REAL, seconds since 1970, x1 = DATE) -> its place in SQL's order; x1 = 0, or NOT_MINE. As datetime_from_epoch_seconds_f64,
// which rounds what is behind the second twice: to 53 binary digits, and to the nanosecond. Left out: what lies more than 10^10 seconds from 1970, or so near to
// it that the parts of a second have more than 33 binary digits. Leaf.
rw_real:
    ubfx x9, x0, #52, #11
    ubfx x10, x0, #0, #52
    lsr x15, x0, #63
    mov x11, #1023
    cmp x9, x11
    b.lo 9f                         // less than a second
    mov x11, #(1023 + 34)
    cmp x9, x11
    b.hs 9f
    mov x11, #1
    orr x10, x10, x11, lsl #52
    mov x12, #(1023 + 52)
    sub x12, x12, x9                // so many digits are behind the point: 19 to 52
    lsr x13, x10, x12               // the whole seconds
    lsl x14, x13, x12
    sub x10, x10, x14               // and the rest
    cbz x10, 5f
    cbz x15, 1f
    add x13, x13, #1
    lsl x14, x11, x12
    sub x10, x14, x10
1:  tbnz x10, #0, 2f
    lsr x10, x10, #1
    sub x12, x12, #1
    b 1b
2:  cmp x12, #33
    b.hi 9f
    WIDE x14, SECOND
    mul x10, x10, x14
    clz x9, x10
    cmp x9, #11
    b.hs 4f
    mov x14, #11
    sub x9, x14, x9                 // the last digits, which such a number has no room for: to the nearer one, or to the even one
    lsr x14, x10, x9
    lsl x2, x14, x9
    sub x2, x10, x2
    sub x3, x9, #1
    lsl x3, x11, x3
    cmp x2, x3
    b.lo 3f
    b.hi 21f
    tbz x14, #0, 3f
21: add x14, x14, #1
3:  lsl x10, x14, x9
4:  sub x9, x12, #1
    lsl x9, x11, x9
    add x10, x10, x9
    lsr x10, x10, x12               // the nanoseconds
5:  cbz x15, 6f
    neg x13, x13
6:  WIDE x14, SECOND
    cmp x10, x14
    b.lo 7f
    add x13, x13, #1
    mov x10, #0
7:  str x13, [x1]
    str x10, [x1, #8]
    sub x0, x13, x11, lsl #39
    mov x1, #0
    ret
9:  mov x1, #NOT_MINE
    ret

// rw_raw(): a row has created_at or updated_at in another form than `br` writes, one that isn't a text. 0, or NOT_MINE beside a text that lies far from now. Leaf.
rw_raw:
    ADDR x9, SYM(g_dates_raw)
    mov x10, #1
    str x10, [x9]
    ADDR x9, SYM(g_dates_far)
    ldr x9, [x9]
    mov x0, #NOT_MINE
    cmp x9, #0
    csel x0, x0, xzr, ne
    ret

#define JULIAN_1970 210866760000    // the seconds from the first Julian day to 1970
#define JULIAN_DAYS 5373484         // the last one that SQLite knows

// rw_waits(x0 = DB_VAL of defer_until, x1 = the DATE that `br` reads there) -> the first second at which SQL's `datetime(defer_until) <= datetime('now')` holds, or
// the last one that there is: then it never does. A number is a Julian day there, whatever `br` reads in it. Leaf.
rw_waits:
    ldr x9, [x0, #DV_TYPE]
    ldr x10, [x0, #DV_INT]
    WIDE x11, JULIAN_DAYS
    cmp x9, #DB_VAL_INT
    b.eq 1f
    cmp x9, #DB_VAL_FLOAT
    b.eq 2f
    ldrb w9, [x10, #10]
    cmp w9, #'t'
    b.eq 9f
    ldr x9, [x1]
    ldr w10, [x1, #8]
    LATER_THAN_ALL w10, x9, x11
    mov x0, x9
    ret
1:  cmp x10, x11
    b.hi 9f                         // also one before the first day
    mov x12, #0
    b 3f
2:  tbnz x10, #63, 9f
    ubfx x12, x10, #52, #11
    mov x13, #(1023 + 6)
    cmp x12, x13
    b.lo 4f                         // before the 64th day
    mov x13, #(1023 + 23)
    cmp x12, x13
    b.hs 9f
    ubfx x9, x10, #0, #52
    mov x14, #1
    orr x9, x9, x14, lsl #52
    mov x13, #(1023 + 52)
    sub x13, x13, x12               // so many digits are behind the point: 30 to 46
    lsr x10, x9, x13
    lsl x12, x10, x13
    sub x12, x9, x12
    cmp x10, x11
    b.hs 9f
    WIDE x9, DAY_SECONDS
    mul x12, x12, x9
    lsl x9, x14, x13                // to the nearest millisecond, as SQLite keeps it
    mov x14, #2000
    udiv x9, x9, x14
    add x12, x12, x9
    lsr x12, x12, x13
3:  WIDE x9, DAY_SECONDS
    madd x0, x10, x9, x12
    WIDE x9, JULIAN_1970
    sub x0, x0, x9
    ret
4:  mov x0, #0
    WIDE x9, JULIAN_1970
    sub x0, x0, x9
    ret
9:  mov x0, #0x7fffffffffffffff
    ret

RODATA
rw_s_epoch:
    .ascii "1970-01-01T00:00:00Z"
rw_s_day:
    .ascii "0000-00-00"
rw_s_time:
    .ascii "00:00:00"
TEXT
.p2align 2

// int64_t row_issue(const DB *, const DB_ROW *, ISSUE *out): a row of `issues`, without its labels, links and comments.
// NOT_MINE for a value of a type that `br` doesn't write there, and for an ephemeral issue.
#define RI_VALS 96
#define RI_COLS (RI_VALS + COLUMNS * DV_SIZE + 8)
#define RI_DATE (RI_COLS + 16)
#define RI_CLOSED (RI_DATE + 16)
#define RI_ORDER (RI_CLOSED + 16)
#define RI_FRAME (RI_ORDER + 16)
FN(row_issue)
    sub sp, sp, #RI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x2
    mov x26, x1
    mov x9, #0
1:  add x10, x19, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ISSUE_SIZE
    b.lo 1b
    add x10, sp, #RI_VALS
    mov x9, #0
    str xzr, [sp, #RI_CLOSED]
2:  str xzr, [x10, x9]              // a row that is shorter than the table has NULL behind its end
    add x9, x9, #8
    cmp x9, #(COLUMNS * DV_SIZE)
    b.lo 2b
    mov x0, x26
    add x1, sp, #RI_VALS
    mov x2, #COLUMNS
    add x3, sp, #RI_COLS
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #RI_COLS]
    cmp x9, #COLUMNS
    b.hi 9f
    ldr x9, [x26, #DR_ROWID]
    str x9, [x19, #I_ROWID]
    mov x9, #(1 << 63)
    str x9, [x19, #I_DEFER_SEC]
    ADDR x20, rw_columns
    add x21, sp, #RI_VALS
    mov x22, #COLUMNS
3:  ldrh w23, [x20], #2             // where it goes
    ldrh w24, [x20], #2             // what it has to be
    cbz w24, 8f
    ldr x25, [x21, #DV_TYPE]
    cbnz x25, 4f
    tbz w24, #0, 9f                 // NULL
    cmp x23, #I_ORIGINAL_SIZE
    b.ne 8f
    mov x9, #(1 << 63)
    str x9, [x19, #I_ORIGINAL_SIZE]
    b 8f
4:  cmp w24, #IS_FLAG
    b.eq 7f
    cmp w24, #IS_NUMBER
    b.hs 6f
    cmp w24, #IS_DATE
    b.hs 45f
    mov x0, x21
    add x1, x19, x23
    bl rw_text
    cbnz x0, 9f
    b 8f
45: mov x0, x21
    add x1, sp, #RI_DATE
    add x2, x19, x23
    bl rw_moment
    cmp x0, #3
    b.eq 450f
    cmp x0, #1
    b.hi 9f
    b.eq 454f
    cmp w24, #IS_MOMENT
    b.ne 46f
    cmp x25, #DB_VAL_TEXT
    b.ne 453f
    ldp x0, x1, [x21, #DV_PTR]
    add x2, sp, #RI_DATE
    bl rw_order
    cbnz x1, 9f
    b 46f
450: mov x0, #0                      // `br` can't read it. Whether it has to is another question (unread.S)
    cmp x23, #I_UPDATED_AT
    b.ne 451f
    mov x9, #1                      // `stale` compares the texts: what isn't one, or begins with a letter, comes behind every date
    lsl x9, x9, #40
    str x9, [x19, #I_UPDATED_SEC]
    b 8f
451: cmp x23, #I_DEFER_UNTIL
    b.ne 46f
    mov x0, x21
    bl SYM(unread_waits)
    str x0, [x19, #I_DEFER_SEC]
    b 8f
453: str x1, [sp, #RI_ORDER]
    bl rw_raw
    cbnz x0, 9f
    ldr x0, [sp, #RI_ORDER]
    b 46f
454: cmp w24, #IS_MOMENT            // a text without a letter: no date, or 1970, and it stands before all other texts and behind the numbers
    b.eq 455f
    cmp x23, #I_DEFER_UNTIL
    b.ne 8f
    mov x9, #0x7fffffffffffffff     // SQL has nothing to compare there
    str x9, [x19, #I_DEFER_SEC]
    b 8f
455: add x0, sp, #RI_DATE
    add x1, x19, x23
    bl rw_epoch
    mov x1, #0
    mov x9, #1
    sub x1, x1, x9, lsl #38
    b 453b
46: ldr x9, [sp, #RI_DATE]
    ldr w10, [sp, #(RI_DATE + 8)]
    cmp x23, #I_CREATED_AT
    b.ne 5f
    str x0, [x19, #I_CREATED_ORDER]
    str x9, [x19, #I_CREATED_SEC]
    str w10, [x19, #I_CREATED_NS]
    b 8f
5:  cmp x23, #I_UPDATED_AT
    b.ne 51f
    str x0, [x19, #I_UPDATED_ORDER]
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    b 8f
51: cmp x23, #I_DEFER_UNTIL
    b.ne 52f
    mov x0, x21
    add x1, sp, #RI_DATE
    bl rw_waits
    str x0, [x19, #I_DEFER_SEC]
    b 8f
52: cmp x23, #I_CLOSED_AT
    b.ne 8f
    str x9, [sp, #RI_CLOSED]
    str x10, [sp, #(RI_CLOSED + 8)]
    b 8f
6:  cmp x25, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x21, #DV_INT]
    cmp x23, #I_PRIORITY
    b.ne 61f
    cmp x9, #4
    b.hi 9f
    str w9, [x19, #I_PRIORITY]
    b 8f
61: str x9, [x19, x23]
    cmp x23, #I_MINUTES
    b.ne 8f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, #IB_MINUTES
    str w10, [x19, #I_BITS]
    b 8f
7:  cmp x25, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x21, #DV_INT]
    cbz x9, 8f
    cmp x9, #1
    b.ne 9f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, w23
    str w10, [x19, #I_BITS]
8:  add x21, x21, #DV_SIZE
    subs x22, x22, #1
    b.ne 3b
    ldr x9, [x19, #(I_ID + 8)]
    cbz x9, 9f
    ldp x0, x2, [x19, #I_STATUS]
    ADDR x1, rw_closed
    cmp x2, #6
    b.eq 81f
    ADDR x1, rw_tombstone
    cmp x2, #9
    b.ne 82f
81: bl SYM(k_equal)
    cbz x0, 82f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, #IB_TERMINAL
    str w10, [x19, #I_BITS]
82: mov x23, #0                     // 1: `br` reads this row, but it checks more in a file and at a change
    ldp x0, x1, [x19, #I_STATUS]
    cbz x1, 821f
    bl rw_is_word
    cbz x0, 9f
    b 822f
821: mov x23, #1
822: ldp x0, x1, [x19, #I_TYPE]
    cbz x1, 823f
    bl rw_is_word
    cbz x0, 9f
    b 824f
823: mov x23, #1
824:
    ldr x9, [x19, #(I_SOURCE_REPO + 8)]
    cbz x9, 9f
    ldp x9, x10, [x19, #I_EXTERNAL_REF]
    add x20, x9, x10
    mov x21, x9
83: cmp x21, x20                    // no white space: nothing to trim
    b.hs 84f
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbnz x0, 9f
    add x21, x21, #1
    b 83b
84: ldr x9, [x19, #I_CREATED_SEC]   // no change before it was made
    ldr w10, [x19, #I_CREATED_NS]
    ldr x11, [x19, #I_UPDATED_SEC]
    ldr w12, [x19, #I_UPDATED_NS]
    cmp x11, x9
    b.lt 841f
    ccmp x12, x10, #2, eq
    b.lo 841f
    NUMBER w13, UNREAD_AGO          // a stand-in: `br` hasn't read this one, or it ends with an error
    ldr x11, [sp, #RI_CLOSED]
    add x13, x13, x11
    cbz x13, 85f
    ldr w11, [x19, #I_BITS]         // closed, and since when: both or neither
    ldr x12, [x19, #I_CLOSED_AT]
    tst w11, #IB_TERMINAL
    cset w13, ne
    cmp x12, #0
    cset w14, ne
    cmp w13, w14
    b.eq 842f
    cbz w13, 841f                   // the date, but not closed
    ldr x11, [x19, #(I_STATUS + 8)]
    cmp x11, #9
    b.ne 841f
    ldr w9, [x19, #I_BITS]          // `br delete` leaves a tombstone without the date. That row is sound, and says itself that it has none
    mov w10, #(IB_ODD | IB_OPEN_TOMB_NULL)
    orr w9, w9, w10
    str w9, [x19, #I_BITS]
    b 85f
842:
    cbz w13, 85f
    ldr x11, [sp, #RI_CLOSED]
    ldr w12, [sp, #(RI_CLOSED + 8)]
    cmp x11, x9
    b.lt 841f
    ccmp w12, w10, #2, eq
    b.hs 85f
841: mov x23, #1
85: cbz x23, 86f
    bl SYM(setup_only_reads)
    cbz x0, 9f
    ldr w9, [x19, #I_BITS]
    orr w9, w9, #IB_ODD
    bic w9, w9, #IB_OPEN_TOMB_NULL
    str w9, [x19, #I_BITS]
86: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RI_FRAME
    ret
END(row_issue)

// rw_meta_row(x0 = DB_ROW, x1 = M_*): keeps the values that decide, of a key that is there twice the last one. A command that writes makes such a database anew: NOT_MINE
rw_meta_row:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    add x1, sp, #64
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + DV_PTR)]
    ADDR x22, rw_keys
1:  ldrb w23, [x22], #1             // the key's length; 0 ends them
    cbz w23, 8f
    ldrb w24, [x22], #1             // where its value goes, or 255
    cmp x23, x21
    b.ne 2f
    mov x0, x20
    mov x1, x22
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 3f
2:  add x22, x22, x23
    b 1b
3:  cmp w24, #255
    b.ne 31f
    mov x9, #1
    str x9, [x19, #M_PENDING]
    b 8f
31: add x24, x19, x24
    ldr x9, [x24]
    cbz x9, 32f
    bl SYM(setup_only_reads)
    cbz x0, 9f
32:
    ldr x9, [sp, #(64 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(64 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// rw_is(x0 = STR, x1 = text, x2 = its length): 1 or 0
rw_is:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.ne 1f
    mov x0, x9
    b SYM(k_equal)
1:  mov x0, #0
    ret

// rw_is_witnessed(x0 = M_*, x1 = SETUP *): 1 if jsonl_fast_witness is the line that `br` would write for the file as it is now
// (sync/mod.rs, encode_jsonl_fast_witness): then the stored hash is the file's, and nobody has to read it.
#define WI_STAT 48
#define WI_DATE (WI_STAT + STAT_STRUCT)
#define WI_FRAME (WI_DATE + 16)
rw_is_witnessed:
    stp x29, x30, [sp, #-WI_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #M_FAST]
    cbz x9, 8f
    ldr x0, [x1, #SU_JSONL]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, sp, #WI_STAT
    bl SYM(sys_fstat)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    cbnz x21, 8f
    ADDR x20, SYM(g_ctx)
    ldr x22, [x20, #CTX_OUT_LEN]    // it is written behind the answer, and taken away again
    ADDR x0, rw_v1
    mov x1, #3
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #M_HASH]
    bl SYM(out_bytes)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_SIZE_OFF)]
    bl SYM(out_u64)
    bl rw_semicolon
    ldp x9, x10, [sp, #(WI_STAT + STAT_MTIME_OFF)]
    stp x9, x10, [sp, #WI_DATE]
    add x0, sp, #WI_DATE
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1                  // +00:00 for Z
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, rw_utc
    mov x1, #6
    bl SYM(out_bytes)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_CTIME_OFF)]
    bl SYM(out_i64)
    ADDR x0, rw_dot
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(WI_STAT + STAT_CTIME_OFF + 8)]
    bl SYM(out_u64)
    bl rw_semicolon
#ifdef OS_MAC
    ldrsw x0, [sp, #WI_STAT]
#else
    ldr x0, [sp, #WI_STAT]
#endif
    bl SYM(out_u64)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_INO_OFF)]
    bl SYM(out_u64)
    ldr x9, [x20, #CTX_OUT_LEN]
    str x22, [x20, #CTX_OUT_LEN]
    sub x2, x9, x22
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x22
    add x0, x19, #M_FAST
    bl rw_is
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #WI_FRAME
    ret
rw_semicolon:
    ADDR x0, rw_v1
    add x0, x0, #2
    mov x1, #1
    b SYM(out_bytes)

// rw_has_row(row, ctx): one is enough
rw_has_row:
    mov x0, #1
    ret

// rw_settings(x0 = DB *, x1 = SETUP *, x2 = uint64_t *has_dup_or_null):
// 0 if the rows of `config` are sound, with SU_BAD_PREFIX and *has_dup, else NOT_MINE
rw_settings:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    ADDR x9, SYM(rw_pfx_key)
    stp xzr, xzr, [x9]
    ADDR x9, SYM(rw_pfx_multi)
    str xzr, [x9]
    cbz x2, 1f
    str xzr, [x2]
1:  add x3, sp, #16                 // V_*, 32 bytes, [32]=SETUP*, [40]=has_dup*
    stp xzr, xzr, [x3]
    stp xzr, xzr, [x3, #16]
    str x1, [x3, #32]
    str x2, [x3, #40]
    str xzr, [x1, #SU_BAD_PREFIX]
    ldr w1, [x0, #DB_ROOT_CONFIG]
    ADDR x2, rw_config_row
    bl SYM(tree_walk)
    ldp x29, x30, [sp], #80
    ret

// rw_reads_config() -> 1 if the current read-only command reads the `config` table (show, comments, or plain text list/search/ready/blocked), else 0.
rw_reads_config:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW
    b.eq 8f
    cmp x0, #CMD_COMMENTS
    b.eq 8f
    cmp x0, #CMD_COMMENTS_LIST
    b.eq 8f
    cmp x0, #CMD_EPIC_STATUS
    b.eq 8f
    cmp x0, #CMD_LIST
    b.eq 1f
    cmp x0, #CMD_SEARCH
    b.eq 1f
    cmp x0, #CMD_READY
    b.eq 1f
    cmp x0, #CMD_BLOCKED
    b.ne 9f
1:  ADDR x19, SYM(g_ctx)
    ldr x9, [x19, #CTX_FLAGS]
    mov x10, #(F_JSON | F_TOON)
    tst x9, x10
    b.ne 9f
    mov w0, #OPT_JSON
    bl SYM(line_global)
    cbnz x0, 9f
    mov w0, #OPT_QUIET
    bl SYM(line_global)
    cbnz x0, 9f
    // Check argv for "--format", "--format=", or "--robot"
    ldr x20, [x19, #CTX_ARGC]
    ldr x19, [x19, #CTX_ARGV]
    mov x9, #1
2:  cmp x9, x20
    b.hs 8f
    ldr x10, [x19, x9, lsl #3]
    ldrb w11, [x10]
    cmp w11, #'-'
    b.ne 3f
    ldrb w11, [x10, #1]
    cmp w11, #'-'
    b.ne 3f
    ldrb w11, [x10, #2]
    cmp w11, #'r'
    b.ne 25f
    ldrb w11, [x10, #3]
    cmp w11, #'o'
    b.ne 3f
    ldrb w11, [x10, #4]
    cmp w11, #'b'
    b.ne 3f
    ldrb w11, [x10, #5]
    cmp w11, #'o'
    b.ne 3f
    ldrb w11, [x10, #6]
    cmp w11, #'t'
    b.ne 3f
    ldrb w11, [x10, #7]
    cbz w11, 9f
    b 3f
25: cmp w11, #'f'
    b.ne 3f
    ldrb w11, [x10, #3]
    cmp w11, #'o'
    b.ne 3f
    ldrb w11, [x10, #4]
    cmp w11, #'r'
    b.ne 3f
    ldrb w11, [x10, #5]
    cmp w11, #'m'
    b.ne 3f
    ldrb w11, [x10, #6]
    cmp w11, #'a'
    b.ne 3f
    ldrb w11, [x10, #7]
    cmp w11, #'t'
    b.ne 3f
    ldrb w11, [x10, #8]
    cbz w11, 9f
    cmp w11, #'='
    b.eq 9f
3:  add x9, x9, #1
    b 2b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t store_ready(DB *, SETUP *): 0 if `br` answers a read from the rows as they are (S13.3.1, S13.3.10.1), else NOT_MINE:
// it would import the file first, or it stops at a merge half done.
#define SR_META 48
#define SR_FILE (SR_META + M_SIZE)   // STR, 32 bytes, 64 bytes
#define SR_DUP  (SR_FILE + 112)      // u64: 1 if config table had duplicate keys
#define SR_BESIDE (SR_FILE + 120)    // u64: 1 if something is unsaved
#define SR_FRAME (SR_FILE + 128)
BSS_SYM(g_unsaved_same, 8, 3)       // 1: issues.jsonl says what was noted of it, and only the mark of a whole import is missing
BSS_SYM(g_unsaved, 8, 3)            // 0 nothing. 1 something is unsaved and issues.jsonl has changed. 2 rw_db did then what br does. 3 it couldn't
FN(store_ready)
    stp x29, x30, [sp, #-SR_FRAME]!
    mov x29, sp
    str xzr, [sp, #SR_BESIDE]
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(rw_need_import)
    str xzr, [x9]
    add x21, sp, #SR_META
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]
    stp xzr, xzr, [x21, #64]
    stp xzr, xzr, [x21, #80]
    stp xzr, xzr, [x21, #96]
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, rw_meta_row
    mov x3, x21
    bl SYM(tree_walk)
    cbz x0, 105f
    // Check pending-merge failure first (in case idx_metadata_key has a pending key), else direct page error
    mov x0, x20
    mov x1, #0
    bl SYM(damage_open_failed)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
105: ldr x9, [x21, #M_PENDING]
    cbz x9, 11f
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY proceeds with warning & no auto-import; writes stop!
    b.ne 9f
11: mov x0, x19                     // `br` opens these two at its start
    ldr w1, [x19, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbz x0, 12f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f
12: // The settings
    mov x0, x19
    mov x1, x20
    add x2, sp, #SR_DUP
    bl rw_settings
    cbz x0, 13f
    bl SYM(part_is_abroad)
    cbnz x0, 9f                     // br opens another tracker to write: it makes that one anew
    mov x0, x20
    bl SYM(hurt_not_here)
    cbnz x0, 9f                     // and what it reads of this one then isn't measured
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.eq 121f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 9f
    mov x0, x19                     // beside other damage br makes it anew without a look at the settings
    bl SYM(hurt_config_ends)
    cbz x0, 13f
    b 9f
121: bl rw_reads_config
    cbz x0, 13f                     // read-only command doesn't read config -> skip corrupt config page!
    mov x0, #LW_LIMIT               // its note that there are more comes first
    bl rw_list_way
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_CONFIG]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
13: // Who waits: the table, unless it is stale
    add x0, x21, #M_WAITS
    ADDR x1, rw_stale
    mov x2, #5
    bl rw_is
    eor x0, x0, #1
    str x0, [x20, #SU_ASKS_WAITS]
    // Pending sync merge on read-only command: emit warning once and proceed without auto-import!
    ldr x9, [x21, #M_PENDING]
    cbz x9, 132f
    mov x0, x19
    bl SYM(merge_warn_pending_ro)
    cbnz x0, 9f
    b 8f
132: mov x0, x19                    // the rows that br puts right for a command that writes
    mov x1, x20
    bl SYM(mend_look)
    // Changes of its own: then the file doesn't matter
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DIRTY]
    ADDR x2, rw_has_row
    mov x3, #0
    bl SYM(tree_walk)
    tbz x0, #63, 135f
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY: corrupt dirty_issues only matters if auto-import is needed
    b.ne 9f
    b 14f
135: cbnz x0, 136f
14: add x0, x21, #M_FLUSH
    ADDR x1, rw_true
    mov x2, #4
    bl rw_is
    cbz x0, 137f
136: mov x9, #1
    str x9, [sp, #SR_BESIDE]
137: ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, 8f
    bl SYM(setup_no_auto_import)    // then br answers from the database as it is
    cbnz x0, 8f
    bl SYM(open_refused_warned)     // pending-merge inspection warned: auto-import is disabled
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    add x0, x21, #M_UNIMPORTED
    ADDR x1, rw_true
    mov x2, #4
    bl rw_is
    cbnz x0, 94f
    add x0, x21, #M_RECEIPT
    ADDR x1, rw_one
    mov x2, #1
    bl rw_is
    cbnz x0, 139f
94: ldr x9, [sp, #SR_BESIDE]
    cbz x9, 95f
    mov x9, #2
    str x9, [sp, #SR_BESIDE]
139: ldr x9, [x21, #(M_HASH + 8)]
    cmp x9, #64
    b.ne 95f
    mov x0, x21
    mov x1, x20
    bl rw_is_witnessed
    cbnz x0, 93f
    // The file's own hash
    ldr x0, [x20, #SU_JSONL]
    add x22, sp, #SR_FILE
    mov x1, x22
    bl SYM(file_map)
    cbz x0, 138f
    ldr x9, [sp, #SR_BESIDE]
    cbnz x9, 8f
    b 9f
138: ldp x0, x1, [x22]
    add x2, x22, #16
    bl SYM(jsonl_content_hash)
    add x0, x22, #16
    add x1, x22, #48
    bl SYM(hex32)
    add x0, x21, #M_HASH
    add x1, x22, #48
    mov x2, #64
    bl rw_is
    cbz x0, 95f
93: ldr x9, [sp, #SR_BESIDE]
    cmp x9, #2
    b.ne 8f
    ADDR x9, SYM(g_unsaved_same)
    mov x10, #1
    str x10, [x9]
    b 95f
8:  bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.eq 81f
    ldr x9, [sp, #SR_DUP]           // writes rebuild DB when config has duplicate keys
    cbnz x9, 9f
    ldr x9, [x20, #SU_BAD_PREFIX]
    cbz x9, 85f
    b 83f
81: ldr x9, [sp, #SR_DUP]           // stats/other read commands rebuild DB on duplicate config keys
    cbz x9, 82f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_LIST
    b.eq 82f
    cmp x0, #CMD_READY
    b.eq 82f
    cmp x0, #CMD_BLOCKED
    b.eq 82f
    cmp x0, #CMD_SEARCH
    b.eq 82f
    cmp x0, #CMD_COUNT
    b.eq 82f
    cmp x0, #CMD_SHOW
    b.eq 82f
    cmp x0, #CMD_COMMENTS
    b.eq 82f
    cmp x0, #CMD_COMMENTS_LIST
    b.ne 9f
82: ldr x9, [x20, #SU_BAD_PREFIX]
    cbz x9, 85f
    bl rw_reads_config
    cbz x0, 85f
83: ADDR x9, SYM(rw_pfx_multi)
    ldr x9, [x9]
    cbnz x9, 9f                     // two keys for it, and which one `br` takes is chance. Else the command says it (config_refused)
85: mov x0, #0
    b 10f
95: ldr x9, [sp, #SR_BESIDE]
    cbz x9, 96f
    ADDR x9, SYM(g_unsaved)
    ldr x10, [x9]
    cmp x10, #3
    b.eq 9f
    cbnz x10, 8b
    mov x10, #1
    str x10, [x9]
    b 8b
96: bl SYM(file_is_shut)
    cbnz x0, 9f                     // br writes into the database's own file, and the port puts a new one in its place
    mov x0, x20
    bl SYM(autosync_skips)
    cbnz x0, 8b                     // somebody else has .sync.lock
    ADDR x9, SYM(rw_need_import)
    mov x10, #1
    str x10, [x9]
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #SR_FRAME
    ret
END(store_ready)

// void store_look(const SETUP *setup, uint8_t out[LOOK_SIZE]): the headers of the three files. What isn't there leaves zeros.
FN(store_look)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    ldp x20, x21, [x0, #SU_DB]
    mov x9, #0
1:  add x10, x19, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #SN_HALF
    b.lo 1b
    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
2:  ldrb w10, [x20, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    cmp x9, x21
    b.lo 2b
    ADDR x23, rw_three              // each: how many bytes, and what comes behind the name
3:  ldrb w24, [x23], #1
    cbz w24, 6f
    add x9, x22, x21
4:  ldrb w10, [x23], #1
    strb w10, [x9], #1
    cbnz w10, 4b
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 5f
    mov x20, x0
    mov x1, x19
    mov x2, x24
    bl SYM(sys_read)
    strb w0, [x19, x24]             // how much it was: at most 136
    mov x0, x20
    bl SYM(sys_close)
5:  add x19, x19, x24
    add x19, x19, #4
    b 3b
6:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t store_unchanged(void): 0 if the three headers are what they were before the first read, else NOT_MINE. Each commit counts
// up in the -shm, and a checkpoint writes to beads.db only what a commit put into the WAL: so if these are the same, every page that
// was read is of one moment.
FN(store_unchanged)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_SNAP]
    cbz x19, 1f
    ldr x0, [x19, #SN_SETUP]
    add x1, x19, #(SN_BYTES + SN_HALF)
    bl SYM(store_look)
    add x0, x19, #SN_BYTES
    add x1, x19, #(SN_BYTES + SN_HALF)
    mov x2, #SN_HALF
    bl SYM(k_equal)
    cbnz x0, 1f
    mov x0, #NOT_MINE
    b 2f
1:  mov x0, #0
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(store_unchanged)

// rw_db(x0 = SETUP *): the DB, open and allowed to answer, or 0
rw_db:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #SU_OPENED]
    cbnz x20, 8f
    ADDR x9, SYM(rw_stop)
    ldr x9, [x9]
    cbnz x9, 8f
    mov x0, #SN_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x19, [x21, #SN_SETUP]
    mov x0, x19
    add x1, x21, #SN_BYTES
    bl SYM(store_look)
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_SNAP]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str xzr, [sp, #48]
    ldr x0, [x19, #SU_DB]
    mov x1, x21
    bl SYM(db_open)
    mov x22, x0
    cbnz x22, 05f                   // x20 is 0
    mov x0, x19
    mov x1, x21
    mov x2, #2
    bl SYM(hurt_reads)
    cbnz x0, 8f
    mov x0, x21
    mov x1, x19
    bl SYM(store_ready)
    cbz x0, 70f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    mov x0, x21                     // the import loads the whole configuration, and stops at a prefix that can't be used
    mov x1, x19
    add x2, sp, #56                 // has_dup
    bl rw_settings
    cbz x0, 045f
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 042f
    bl rw_reads_config
    cbz x0, 044f
    b 043f
042: bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 044f
043: mov x0, #-1
    b 045f
044: mov x0, #0
045: ldr x9, [x19, #SU_BAD_PREFIX]
    ldr x10, [sp, #56]
    orr x0, x0, x9
    orr x0, x0, x10
    str x0, [sp, #48]
05: // Diagnose damaged database / malformed pending sync-merge before auto-import
    cbnz x22, 056f
    mov x0, x19
    mov x1, x21
    ADDR x9, SYM(rw_need_import)
    ldr x2, [x9]
    bl SYM(hurt_reads)
    cbnz x0, 8f
    b 051f
056: bl SYM(setup_jsonl_outside)     // nothing is put right from a file elsewhere
    cbnz x0, 8f
051: mov x0, x19
    mov x1, #0
    cbnz x22, 055f
    ADDR x9, SYM(rw_need_import)
    ldr x9, [x9]
    cbz x9, 055f
    mov x1, #4                      // DMG_NEED_IMPORT
055: bl SYM(damage_open_failed)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
    ldr x9, [sp, #48]
    cbnz x9, 8f
1:  // An older schema, or a file that has changed since: br takes it over before it answers
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 8f                 // F_NO_DB
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    cbnz x22, 11f
    ldr w9, [x21, #DB_FLAGS]
    tbz w9, #5, 11f                 // DBF_LABELS_ALIAS?
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW
    b.ne 11f
    mov x0, x19
    mov x1, x21
    mov x2, #0                      // mode 0: bare DATABASE_ERROR, zero locks!
    bl SYM(damage_schema_alias_err)
    b 8f
11: ADDR x9, SYM(rw_need_import)
    ldr x9, [x9]
    cbz x9, 06f
    mov x0, x19                     // the policy is read when the tracker is opened: one that `br` refuses ends the command before the import
    add x1, sp, #56
    bl SYM(policy_load_quiet)
    str xzr, [sp, #56]
    cmp x0, #1
    b.ne 056f
    ADDR x9, SYM(rw_policy_bad)
    str x0, [x9]
    b 8f
056: mov x0, #1                     // for that `br` loads the merged configuration, before it reads a line of the file
    bl SYM(setup_config_fault)
    cbnz x0, 8f
06: mov x0, x19
    mov x1, #0
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    cbz x0, 60f
    // Auto-import failed: if db_open had succeeded AND JSONL genuinely needed auto-import, diagnose corrupt B-tree pages
    cbnz x22, 8f
    ADDR x9, SYM(rw_need_import)
    ldr x9, [x9]
    cbz x9, 8f
    mov x0, x21
    bl SYM(damage_import_page_err)
    b 8f
60: ADDR x9, SYM(g_hurt)
    str xzr, [x9, #HU_DB]
    ldr x0, [x19, #SU_DB]           // what is in memory now
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, 8f
    mov x0, x21                     // the import takes the settings over as they are
    mov x1, x19
    add x2, sp, #56                 // has_dup
    bl rw_settings
    cbz x0, 62f
    bl SYM(open_refused_disposition)
    cmp x0, #2
    b.ne 61f
    bl rw_reads_config
    cbz x0, 62f
    b 65f
61: bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 65f
62: ldr x9, [x19, #SU_BAD_PREFIX]
    ldr x10, [sp, #56]
    orr x9, x9, x10
    cbz x9, 7f
70: ADDR x9, SYM(g_unsaved)          // unsaved changes beside a changed issues.jsonl
    ldr x9, [x9]
    cmp x9, #1
    b.ne 7f
    bl SYM(autosync_due)
    cbz x0, 7f
    mov x0, x19
    bl SYM(autosync_skips)
    cbnz x0, 7f                     // somebody else has .sync.lock
    mov x0, #1
    bl SYM(setup_config_fault)
    cbnz x0, 8f
    mov x0, x19
    mov x1, #0
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    ADDR x9, SYM(g_unsaved)
    cbnz x0, 71f
    ldr x10, [x9]
    cmp x10, #2
    b.eq 7f
    b 60b                           // somebody saved them in between, and it was an import
71: mov x10, #3
    str x10, [x9]
    b 8f
65: ADDR x9, SYM(rw_stop)
    mov x10, #1
    str x10, [x9]
    b 8f
7:  mov x0, x19
    mov x1, x21
    mov x2, #0
    bl SYM(hurt_reads)
    cbnz x0, 8f
    mov x20, x21
    str x20, [x19, #SU_OPENED]
8:  mov x0, x20
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t rows_open(SETUP *): 0 if the database is open and its rows may answer, with the import that has to come before. Or NOT_MINE
FN(rows_open)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl rw_db
    cmp x0, #0
    csetm x0, eq
    ldp x29, x30, [sp], #16
    ret
END(rows_open)

// rw_issue_row(x0 = DB_ROW, x1 = W_*): one more ISSUE in the list
rw_issue_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x20, #W_LIST
    mov x1, #ISSUE_SIZE
    bl rw_room
    mov x2, x0
    ldr x0, [x20, #W_DB]
    mov x1, x19
    bl SYM(row_issue)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rw_label_row(x0 = DB_ROW, x1 = W_*): an item of 32 bytes: the label, the index of its issue (u32), whether the index has named it
// (u32), and the row's number
rw_label_row:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    ldr x9, [x0, #DR_ROWID]
    str x9, [sp, #80]
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(set_find)
    mov x19, #RW_LOST               // its issue is gone, as behind a delete by another program: br reads past it
    tbnz x0, #63, 1f
    mov x19, x0
    ldr x9, [x20, #W_SET]           // and the issue has one more
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x19, x10, x9
    ldr w10, [x9, #I_NLABELS]
    add w10, w10, #1
    str w10, [x9, #I_NLABELS]
1:  add x0, x20, #W_LIST
    mov x1, #32
    bl rw_room
    str x19, [x0, #16]
    ldr x9, [sp, #80]
    str x9, [x0, #24]
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rw_label_entry(x0 = DB_ROW, x1 = W_*): an entry of the index of `labels`: issue, label, rowid. `br` takes the labels in this order
// and the texts from the row. It has to be one that the table has, with the same texts, and that no entry before had.
rw_label_entry:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_INT)]
    ldp x10, x11, [x20, #W_LIST]    // the rows of the table by their numbers: a binary search
    mov x12, #0
1:  cmp x12, x11
    b.hs 9f
    add x13, x12, x11
    lsr x13, x13, #1
    add x14, x10, x13, lsl #5
    ldr x15, [x14, #24]
    cmp x15, x9
    b.eq 2f
    csel x11, x13, x11, gt
    csinc x12, x12, x13, gt
    b 1b
2:  ldr w9, [x14, #20]
    cbnz w9, 9f
    mov w9, #1
    str w9, [x14, #20]
    mov x19, x14
    ldp x9, x10, [x20, #W_ORDER]
    str w13, [x9, x10, lsl #2]
    add x10, x10, #1
    str x10, [x20, #(W_ORDER + 8)]
    ldr x9, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(32 + DV_SIZE + DV_PTR)
    ldp x1, x2, [x19]
    bl rw_is
    cbz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr w9, [x19, #16]
    ldr x10, [x20, #W_SET]
    mov x11, #RW_LOST
    cmp x9, x11
    b.ne 3f
    mov x0, x10
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(set_find)
    tbz x0, #63, 9f
    b 4f
3:  ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x9, x9, x11, x10
    ldp x1, x2, [x9, #I_ID]
    add x0, sp, #(32 + DV_PTR)
    bl rw_is
    cbz x0, 9f
4:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rw_link(x0 = DB_ROW, x1 = DEP): a row of `dependencies`: seven texts, of which the fourth is a date
rw_link:
    stp x29, x30, [sp, #-240]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    add x20, sp, #48
    mov x9, #0
1:  str xzr, [x20, x9]
    add x9, x9, #8
    cmp x9, #(7 * DV_SIZE)
    b.lo 1b
    mov x1, x20
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x21, #0
2:  mov x0, x20
    add x1, x19, x21, lsl #4        // D_* has them in the order of the table
    cmp x21, #(D_CREATED_AT / 16)
    b.eq 21f
    bl rw_text
    cbnz x0, 9f
    b 22f
21: mov x2, x1
    add x1, sp, #216
    bl rw_moment
    cbz x0, 22f
    cmp x0, #3
    b.eq 22f
    cmp x0, #1
    b.ne 9f
    add x0, sp, #216
    add x1, x19, #D_CREATED_AT
    bl rw_epoch
22: add x20, x20, #DV_SIZE
    add x21, x21, #1
    cmp x21, #7
    b.lo 2b
    ldr x9, [sp, #216]
    str x9, [x19, #D_CREATED_SEC]
    ldr w9, [sp, #224]
    str w9, [x19, #D_CREATED_NS]
    ldp x0, x1, [x19, #D_TYPE]
    cbz x1, 4f
    bl rw_is_word
    cbz x0, 9f
4:
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #240
    ret

// rw_link_row(x0 = DB_ROW, x1 = W_*): an item of DEP_SIZE + 16 bytes: the link, and the index of its issue
rw_link_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x20, #W_LIST
    mov x1, #(DEP_SIZE + 16)
    bl rw_room
    mov x21, x0
    mov x1, x0
    mov x0, x19
    bl rw_link
    cbnz x0, 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [x21, #D_ISSUE_ID]
    bl SYM(set_find)
    tbz x0, #63, 1f
    mov x9, #RW_LOST
    str x9, [x21, #DEP_SIZE]
    b 2f
1:  str x0, [x21, #DEP_SIZE]
    ldr x9, [x20, #W_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_NDEPS]
    add w10, w10, #1
    str w10, [x9, #I_NDEPS]
2:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_index(x0 = SET *): its table of ids
rw_index:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #S_ISSUES]
    lsl x9, x21, #1
    mov x22, #16
1:  cmp x22, x9
    b.hs 2f
    lsl x22, x22, #1
    b 1b
2:  lsl x0, x22, #2
    bl SYM(arena_alloc)
    sub x22, x22, #1
    stp x0, x22, [x19, #S_HASH]
    mov x23, #0
3:  cmp x23, x21
    b.hs 6f
    ldp x0, x1, [x20, #I_ID]
    bl SYM(k_hash)
    ldr x9, [x19, #S_HASH]
    and x10, x0, x22
4:  ldr w11, [x9, x10, lsl #2]
    cbz w11, 5f
    add x10, x10, #1
    and x10, x10, x22
    b 4b
5:  add x23, x23, #1
    str w23, [x9, x10, lsl #2]
    add x20, x20, #ISSUE_SIZE
    b 3b
6:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rw_walk(x0 = W_*, w1 = root, x2 = what takes a row): the list is empty first
rw_walk:
    stp xzr, xzr, [x0, #W_LIST]
    str xzr, [x0, #(W_LIST + V_CAP)]
    mov x3, x0
    ldr x0, [x0, #W_DB]
    b SYM(tree_walk)

// rw_cstr_eq(x0 = cstr, x1 = lit, x2 = len) -> 1 if cstr == lit (exact NUL-terminated), else 0.
rw_cstr_eq:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
2:  ldrb w4, [x0, x3]
    cbnz w4, 9f
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// rw_cstr_pfx(x0 = cstr, x1 = lit, x2 = len) -> 1 if cstr starts with lit (exact prefix), else 0.
rw_cstr_pfx:
    mov x3, #0
1:  cmp x3, x2
    b.hs 2f
    ldrb w4, [x0, x3]
    ldrb w5, [x1, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
2:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// rw_list_way(x0 = LW_*) -> not 0 if this is `list`, and with that, or `search` with a label and it is LW_KEYED
.p2align 2
rw_list_way:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x0, [sp, #16]
    bl SYM(line_cmd_id)
    ADDR x9, SYM(g_list_way)
    ldr x9, [x9]
    ldr x10, [sp, #16]
    and x10, x10, x9
    cmp x0, #CMD_LIST
    b.eq 8f
    cmp x0, #CMD_SEARCH
    mov x0, #0
    b.ne 9f
    mov x10, #0
    tst x9, #LW_NAMES
    b.eq 8f
    ldr x10, [sp, #16]
    and x10, x10, #LW_KEYED
8:  mov x0, x10
9:  ldp x29, x30, [sp], #32
    ret

// rw_label_mode() -> read-only label strategy for rows_set:
//   0 = SKIP labels (CMD_DEP, or plain-text filtered list / ready / search without --label)
//   1 = COVERING scan of sqlite_autoindex_labels_1 (unfiltered CMD_LIST)
//   2 = INDEX SCAN + TABLE SEEK, deferring corrupt DB_ROOT_LABELS via rw_lbl_corrupt_db (JSON/CSV ready, search, filtered list)
//   3 = INDEX SCAN + TABLE SEEK, immediate error on corrupt DB_ROOT_LABELS (explicit --label/-l/--label-any)
//   4 = LEGACY strict walk (other commands)
rw_label_mode:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    bl SYM(line_cmd_id)
    mov x19, x0
    cmp x19, #CMD_DEP
    b.eq .rlm_skip
    cmp x19, #CMD_DEP_CYCLES
    b.eq .rlm_skip
    cmp x19, #CMD_LIST
    b.eq 1f
    cmp x19, #CMD_READY
    b.eq 1f
    cmp x19, #CMD_SEARCH
    b.ne .rlm_legacy

1:  // Track bits in x22: bit 0 = has_lbl_filter, bit 1 = is_structured, bit 2 = has_any_filter
    mov x22, #0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    mov x11, #(F_JSON | F_TOON)
    tst x10, x11
    b.eq 11f
    orr x22, x22, #2
11: mov w0, #OPT_JSON
    bl SYM(line_global)
    cbz x0, 12f
    orr x22, x22, #2
12: ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_ARGC]
    ldr x21, [x9, #CTX_ARGV]
    mov x23, #1                     // i = 1
2:  cmp x23, x20
    b.hs .rlm_decide
    ldr x24, [x21, x23, lsl #3]     // arg
    ldrb w9, [x24]
    cmp w9, #'-'
    b.ne .rlm_next
    ldrb w10, [x24, #1]
    cbz w10, .rlm_next
    // Check "--" end-of-options
    cmp w10, #'-'
    b.ne 20f
    ldrb w11, [x24, #2]
    cbz w11, .rlm_decide

20: // --exclude-label: which way br reads the labels then isn't known
    mov x0, x24
    ADDR x1, rwl_opt_exclude
    mov x2, #rwl_opt_exclude_len
    bl rw_cstr_pfx
    cbnz x0, .rlm_legacy

    // Label filters: -l, --label, --label=, --label-any, --label-any=, --label-or, --label-or=
    mov x0, x24
    ADDR x1, rwl_opt_l
    mov x2, #2
    bl rw_cstr_eq
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_label
    mov x2, #7
    bl rw_cstr_eq
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_label_eq
    mov x2, #8
    bl rw_cstr_pfx
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_lbl_any
    mov x2, #11
    bl rw_cstr_eq
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_lbl_any_eq
    mov x2, #12
    bl rw_cstr_pfx
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_lbl_or
    mov x2, #10
    bl rw_cstr_eq
    cbnz x0, .rlm_lbl
    mov x0, x24
    ADDR x1, rwl_opt_lbl_or_eq
    mov x2, #11
    bl rw_cstr_pfx
    cbnz x0, .rlm_lbl

    // Structured / label-printing output flags: --format, --format=, --robot, --long, --pretty, --tree, --json
    mov x0, x24
    ADDR x1, rwl_opt_json
    mov x2, #6
    bl rw_cstr_eq
    cbnz x0, .rlm_struct
    mov x0, x24
    ADDR x1, rwl_opt_robot
    mov x2, #7
    bl rw_cstr_eq
    cbnz x0, .rlm_struct
    mov x0, x24
    ADDR x1, rwl_opt_long
    mov x2, #6
    bl rw_cstr_eq
    cbnz x0, .rlm_struct
    mov x0, x24
    ADDR x1, rwl_opt_pretty
    mov x2, #8
    bl rw_cstr_eq
    cbnz x0, .rlm_struct
    mov x0, x24
    ADDR x1, rwl_opt_tree
    mov x2, #6
    bl rw_cstr_eq
    cbnz x0, .rlm_struct
    mov x0, x24
    ADDR x1, rwl_opt_format
    mov x2, #8
    bl rw_cstr_eq
    cbnz x0, .rlm_struct_val
    mov x0, x24
    ADDR x1, rwl_opt_format_eq
    mov x2, #9
    bl rw_cstr_pfx
    cbnz x0, .rlm_struct

    // Known non-filter flags (so CMD_LIST stays unfiltered):
    ADDR x25, rwl_nonfilt_0
21: ldrb w26, [x25], #1
    cbz w26, 22f
    mov x0, x24
    mov x1, x25
    uxtw x2, w26
    bl rw_cstr_eq
    cbnz x0, .rlm_next
    add x25, x25, x26
    b 21b

22: // 1-arg non-filter flags: --db, --actor, --lock-timeout, --limit, -n, --offset, --sort (or =val form)
    ADDR x25, rwl_nonfilt_1
23: ldrb w26, [x25], #1
    cbz w26, 24f
    mov x0, x24
    mov x1, x25
    uxtw x2, w26
    bl rw_cstr_eq
    cbnz x0, .rlm_next_val
    mov x0, x24
    mov x1, x25
    uxtw x2, w26
    bl rw_cstr_pfx
    cbz x0, 235f
    ldrb w11, [x24, x26]
    cmp w11, #'='
    b.eq .rlm_next
235: add x25, x25, x26
    b 23b

24: // Anything else starting with '-' is a filter flag!
    orr x22, x22, #4
    b .rlm_next

.rlm_lbl:
    orr x22, x22, #1                // has_lbl_filter
    orr x22, x22, #4                // has_any_filter
    b .rlm_next
.rlm_struct_val:
    orr x22, x22, #2
    add x23, x23, #1
    b .rlm_next
.rlm_struct:
    orr x22, x22, #2
    b .rlm_next
.rlm_next_val:
    add x23, x23, #1
.rlm_next:
    add x23, x23, #1
    b 2b

.rlm_decide:
    tbnz x22, #0, .rlm_imm          // explicit --label / --label-any -> mode 3
    cmp x19, #CMD_LIST
    b.ne 3f
    ADDR x9, SYM(g_list_way)
    ldr x9, [x9]
    tst x9, #LW_KNOWN
    b.eq 5f
    tst x9, #LW_PART
    b.ne 5f
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_FLAGS]
    mov x11, #(F_JSON | F_TOON)
    tst x10, x11
    b.eq .rlm_skip                  // the text shows none
    tst x9, #LW_FULL
    b.ne .rlm_cover
    mov x0, #2
    b .rlm_ret
5:
    tbz x22, #2, .rlm_cover         // unfiltered CMD_LIST -> mode 1 (covering index!)
3:  tbz x22, #1, .rlm_skip          // plain text (no --json/--format/--long/--pretty/--tree) & no --label -> mode 0 (skip!)
    mov x0, #2                      // structured filtered list / ready / search -> mode 2 (index+seek, defer corrupt)
    b .rlm_ret
.rlm_skip:
    mov x0, #0
    b .rlm_ret
.rlm_cover:
    mov x0, #1
    b .rlm_ret
.rlm_imm:
    mov x0, #3
    b .rlm_ret
.rlm_legacy:
    mov x0, #4
.rlm_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rw_label_covering_cb(x0 = DB_ROW, x1 = W_*): covering scan of sqlite_autoindex_labels_1 (col0=issue_id, col1=label).
rw_label_covering_cb:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(set_find)
    tbnz x0, #63, 8f                // orphan issue_id in index -> ignore
    mov x19, x0
    ldr x9, [x20, #W_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x19, x10, x9
    ldr w10, [x9, #I_NLABELS]
    add w10, w10, #1
    str w10, [x9, #I_NLABELS]
    add x0, x20, #W_LIST
    mov x1, #32
    bl rw_room
    str w19, [x0, #16]
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rw_label_idx_seek_cb(x0 = DB_ROW, x1 = W_*): scans sqlite_autoindex_labels_1, seeks labels table by rowid,
// pushes (tbl_label, issue_idx) to W_LIST. On corrupt labels table sets rw_lbl_corrupt_db and returns 1.
rw_label_idx_seek_cb:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x0, [x20, #W_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ldr x2, [sp, #(32 + 2 * DV_SIZE + DV_INT)]
    add x3, sp, #112
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 8f                         // TableSeek::NotFound -> ignore
    cbz x0, 1f
    // Corrupt labels table! Record DB and stop walk with rc = 1
    ldr x9, [x20, #W_DB]
    ADDR x10, SYM(rw_lbl_corrupt_db)
    str x9, [x10]
    mov x0, #1
    b 10f
1:  add x0, sp, #112
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(set_find)
    tbnz x0, #63, 8f
    mov x19, x0
    ldr x9, [x20, #W_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x19, x10, x9
    ldr w10, [x9, #I_NLABELS]
    add w10, w10, #1
    str w10, [x9, #I_NLABELS]
    add x0, x20, #W_LIST
    mov x1, #32
    bl rw_room
    str w19, [x0, #16]
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// int64_t rows_check_labels_corrupt(void): if rows_set deferred a corrupt DB_ROOT_LABELS error (mode 2),
// emit damage_page_tree_err(db, DB_ROOT_LABELS, 0) and return NOT_MINE; else return 0.
FN(rows_check_labels_corrupt)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(rw_lbl_corrupt_db)
    ldr x0, [x9]
    cbz x0, 8f
    str xzr, [x9]
    ldr w1, [x0, #DB_ROOT_LABELS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    mov x0, #NOT_MINE
    b 10f
8:  mov x0, #0
10: ldp x29, x30, [sp], #16
    ret
END(rows_check_labels_corrupt)

// rw_lose(SET *, LO_LABELS or LO_DEPS, the row as read, how many may come at most): one more row without its issue
//   x19 LOST *  x20 which list  x21 the row  x22 the most
rw_lose:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x19, [x0, #S_LOST]
    cbnz x19, 1f
    mov x19, x0
    mov x0, #LO_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #S_LOST]
    mov x19, x0
1:  add x19, x19, x20
    ldr x9, [x19]
    cbnz x9, 2f
    mov x0, #DEP_SIZE
    mul x0, x0, x22
    bl SYM(arena_alloc)
    str x0, [x19]
2:  ldp x9, x10, [x19]
    add x11, x10, #1
    str x11, [x19, #8]
    cmp x20, #LO_DEPS
    b.eq 3f
    ldr q0, [x21]
    add x9, x9, x10, lsl #4
    str q0, [x9]
    b 9f
3:  add x9, x9, x10, lsl #7
    ldp q0, q1, [x21]
    ldp q2, q3, [x21, #32]
    ldp q4, q5, [x21, #64]
    ldp q6, q7, [x21, #96]
    stp q0, q1, [x9]
    stp q2, q3, [x9, #32]
    stp q4, q5, [x9, #64]
    stp q6, q7, [x9, #96]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_sort_labels(x0 = SET *): each issue's labels
//   x19 the issue  x20 how many are left  x21 its labels  x22 how many  x23 the one that goes in  x24 its place
.p2align 2
rw_sort_labels:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #S_ISSUES]
1:  cbz x20, 9f
    ldr x21, [x19, #I_LABELS]
    ldr w22, [x19, #I_NLABELS]
    mov x23, #1
2:  cmp x23, x22
    b.hs 6f
    add x9, x21, x23, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #64]
    mov x24, x23
3:  cbz x24, 5f
    sub x1, x24, #1
    add x1, x21, x1, lsl #4
    add x0, sp, #64
    bl SYM(k_compare)
    tbz x0, #63, 5f
    sub x24, x24, #1
    add x9, x21, x24, lsl #4
    ldp x10, x11, [x9]
    stp x10, x11, [x9, #16]
    b 3b
5:  ldp x10, x11, [sp, #64]
    add x9, x21, x24, lsl #4
    stp x10, x11, [x9]
    add x23, x23, #1
    b 2b
6:  add x19, x19, #ISSUE_SIZE
    sub x20, x20, #1
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// SET *rows_set(SETUP *): the issues of the database in the order of their rows, with labels (in the order of their index, which sorts
// them) and links (in the order of theirs), or 0 for what isn't ported yet
FN(rows_set)
    stp x29, x30, [sp, #-(96 + W_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, xzr, [sp, #80]         // and 1 if the labels have to be sorted here
    ADDR x9, SYM(rw_lbl_corrupt_db)
    str xzr, [x9]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    mov x9, #1
    str x9, [x20, #S_FROM_DB]
    add x21, sp, #96
    stp x19, x20, [x21, #W_DB]
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, rw_issue_row
    bl rw_walk
    cbz x0, 11f
    mov x0, #LW_KEYED
    bl rw_list_way
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
11: ldp x9, x10, [x21, #W_LIST]
    stp x9, x10, [x20, #S_ISSUES]
    mov x0, x20
    bl rw_index

    // Labels: the table and its index. If they are sound and agree, each of br's ways to read them finds the same
    ldr w9, [x19, #DB_FLAGS]
    tst w9, #DBF_LABELS_ALIAS
    b.ne 3f                         // labels.rootpage aliases sqlite_master leaf & autoindex verified empty -> 0 labels
    ldr w0, [x19, #DB_ROOT_LABELS]
    bl SYM(hurt_spares)
    cbnz x0, 3f
    ldr w0, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    bl SYM(hurt_spares)
    cbnz x0, 3f
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_LABELS]
    ADDR x2, rw_label_row
    bl rw_walk
    cbnz x0, 111f
    ldp x22, x23, [x21, #W_LIST]
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    stp x0, xzr, [x21, #W_ORDER]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_label_entry
    mov x3, x21
    bl SYM(tree_walk)
    cbz x0, 110f
    ldr w20, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    mov x0, x19
    mov w1, w20
    bl SYM(hurt_index_table)
    mov x9, x20
    ldr x20, [x21, #W_SET]
    cbz x0, 111f
    ADDR x10, SYM(g_hurt)
    ldr x10, [x10, #HU_READ]
    cmp x9, x10
    b.ne 111f
    ldr x9, [x21, #W_ORDER]         // its first page is hurt: the rows as they come, and then sorted
    mov x10, #0
1101: cmp x10, x23
    b.hs 1102f
    str w10, [x9, x10, lsl #2]
    add x10, x10, #1
    b 1101b
1102: str x23, [x21, #(W_ORDER + 8)]
    mov x9, #1
    str x9, [sp, #88]
110:
    ldp x27, x9, [x21, #W_ORDER]
    cmp x9, x23
    b.eq 12f

111: // They don't: a read answers from what br's own way to it touches. A write has no answer
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.ne 9f
    ldp x9, x10, [x20, #S_ISSUES]   // the walk has counted some
1111: cbz x10, 1112f
    str wzr, [x9, #I_NLABELS]
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1111b
1112: bl rw_label_mode
    mov x24, x0                     // mode: 0=skip, 1=covering, 2=idx+seek defer, 3=idx+seek imm, 4=no answer
    cbz x24, 3f
    cmp x24, #4
    b.eq 9f
    cmp x24, #1
    b.ne 112f

    // Mode 1: unfiltered list -> covering scan of sqlite_autoindex_labels_1
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_label_covering_cb
    bl rw_walk
    cbz x0, 118f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f

112: // Mode 2 / 3: scan sqlite_autoindex_labels_1 and seek labels table by rowid
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_label_idx_seek_cb
    bl rw_walk
    cbz x0, 118f
    cmp x0, #1
    b.eq 113f                       // corrupt DB_ROOT_LABELS captured in rw_lbl_corrupt_db!
    // Corrupt index itself
    bl SYM(line_cmd_id)
    cmp x0, #CMD_LIST
    b.eq 1121f
    cmp x0, #CMD_SEARCH
    b.ne 9f
1121: mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f

113: // DB_ROOT_LABELS was corrupt while index was non-empty
    cmp x24, #3
    b.ne 114f
    // Mode 3 (explicit --label / --label-any): fail immediately
    ADDR x9, SYM(rw_lbl_corrupt_db)
    str xzr, [x9]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_LABELS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
114: // Mode 2: zero any partial I_NLABELS counts and defer error until after command filtering
    ldp x9, x10, [x20, #S_ISSUES]
1141: cbz x10, 3f
    str wzr, [x9, #I_NLABELS]
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1141b

118: // Scatter W_LIST directly (already in sqlite_autoindex_labels_1 leaf order!)
    ldp x22, x23, [x21, #W_LIST]
    cbz x23, 3f
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]
1181: cbz x10, 1182f
    str x0, [x9, #I_LABELS]
    ldr w11, [x9, #I_NLABELS]
    str wzr, [x9, #I_NLABELS]
    add x0, x0, x11, lsl #4
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1181b
1182: ldr w9, [x22, #16]
    ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x13, x9, x11, x10
    ldr x14, [x13, #I_LABELS]
    ldr w15, [x13, #I_NLABELS]
    add x14, x14, x15, lsl #4
    add w15, w15, #1
    str w15, [x13, #I_NLABELS]
    ldr q0, [x22]
    str q0, [x14]
    add x22, x22, #32
    subs x23, x23, #1
    b.ne 1182b
    b 3f

12: cbz x23, 3f                     // in the order of the index
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]
1:  cbz x10, 2f
    str x0, [x9, #I_LABELS]
    ldr w11, [x9, #I_NLABELS]
    str wzr, [x9, #I_NLABELS]       // it counts up again below
    add x0, x0, x11, lsl #4
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  ldr w9, [x27], #4
    add x12, x22, x9, lsl #5
    ldr w9, [x12, #16]
    mov x10, #RW_LOST
    cmp x9, x10
    b.ne 20f
    mov x0, x20
    mov x1, #LO_LABELS
    mov x2, x12
    mov x3, x23
    bl rw_lose
    b 21f
20:
    ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x13, x9, x11, x10          // the issue
    ldr x14, [x13, #I_LABELS]
    ldr w15, [x13, #I_NLABELS]
    add x14, x14, x15, lsl #4
    add w15, w15, #1
    str w15, [x13, #I_NLABELS]
    ldr q0, [x12]
    str q0, [x14]
21: subs x23, x23, #1
    b.ne 2b
    ldr x9, [sp, #88]
    cbz x9, 3f
    mov x0, x20
    bl rw_sort_labels

    // Links
3:  ldr w0, [x19, #DB_ROOT_DEPS]
    bl SYM(hurt_spares)
    cbnz x0, 7f
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_DEPS]
    ADDR x2, rw_link_row
    bl rw_walk
    cbz x0, 31f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS
    b.eq 9f
    cmp x0, #CMD_COMMENTS_LIST
    b.eq 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
31: ldp x22, x23, [x21, #W_LIST]
    cbz x23, 7f
    lsl x0, x23, #7
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]
4:  cbz x10, 5f
    str x0, [x9, #I_DEPS]
    ldr w11, [x9, #I_NDEPS]
    str wzr, [x9, #I_NDEPS]
    add x0, x0, x11, lsl #7
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 4b
5:  ldr x9, [x22, #DEP_SIZE]
    mov x10, #RW_LOST
    cmp x9, x10
    b.ne 51f
    mov x0, x20
    mov x1, #LO_DEPS
    mov x2, x22
    mov x3, x23
    bl rw_lose
    b 52f
51: ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x24, x9, x11, x10
    ldr x25, [x24, #I_DEPS]
    ldr w26, [x24, #I_NDEPS]
    add w9, w26, #1
    str w9, [x24, #I_NDEPS]
    add x25, x25, x26, lsl #7
    ldp q0, q1, [x22]
    ldp q2, q3, [x22, #32]
    ldp q4, q5, [x22, #64]
    ldp q6, q7, [x22, #96]
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    stp q4, q5, [x25, #64]
    stp q6, q7, [x25, #96]
52: add x22, x22, #(DEP_SIZE + 16)
    subs x23, x23, #1
    b.ne 5b
7:  mov x0, x20
    b 10f
9:  mov x0, #0
10: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + W_SIZE)
    ret
END(rows_set)

// rw_wait_row(x0 = DB_ROW, x1 = V_*): one more WAIT
rw_wait_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x0, x20
    mov x1, #32
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #32
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(32 + DV_SIZE)
    add x1, x19, #16
    bl rw_text
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t store_waits(SETUP *, WAIT **out, uint64_t *count): the rows of blocked_issues_cache where `br` asks it (S13.3.5), 1 where
// it works out by itself who waits: with --no-db, without a database, and where the table is stale. issue_all comes first.
FN(store_waits)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    ldr x9, [x0, #SU_OPENED]
    cbz x9, 1f
    ldr x10, [x0, #SU_ASKS_WAITS]
    cbz x10, 1f
    add x3, sp, #32
    stp xzr, xzr, [x3]
    str xzr, [x3, #V_CAP]
    mov x0, x9
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    str x1, [sp, #56]
    ADDR x2, rw_wait_row
    bl SYM(tree_walk)
    cbz x0, 3f
    ldr x0, [sp, #56]
    bl SYM(hurt_spares)
    cbnz x0, 1f
    mov x0, #NOT_MINE
3:  ldp x9, x10, [sp, #32]
    str x9, [x19]
    str x10, [x20]
    b 2f
1:  mov x0, #1
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(store_waits)

// ---- One issue, by the indexes

// What the callbacks of row_one share
#define RO_DB 0
#define RO_ID 8              // STR: the issue that is asked for
#define RO_LIST 24           // V_*
#define RO_WHICH 48          // where a DEP has to have the id: D_ISSUE_ID or D_TARGET
#define RO_SIZE 64

// rw_take_rowid(x0 = DB_ROW, x1 = two u64): an entry of an index of one text: counts, and keeps the row's number
rw_take_rowid:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x19]
    add x9, x9, #1
    ldr x10, [sp, #(32 + DV_SIZE + DV_INT)]
    stp x9, x10, [x19]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rw_one_label(x0 = DB_ROW, x1 = RO_*): an entry of sqlite_autoindex_labels_1. Seeks labels table by rowid,
// skips TableSeek::NotFound or mismatched tbl_issue_id, and appends tbl_label (does not require tbl_label == idx_label).
rw_one_label:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ldr x2, [sp, #(32 + 2 * DV_SIZE + DV_INT)]
    add x3, sp, #112
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 8f                         // TableSeek::NotFound -> skip
    cbnz x0, 9f
    add x0, sp, #112
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 9f
    add x0, sp, #(32 + DV_PTR)
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 8f                      // tbl_issue_id != requested id -> skip
    add x0, x20, #RO_LIST
    mov x1, #16
    bl rw_room
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// rw_one_link(x0 = DB_ROW, x1 = RO_*): an entry of an index of `dependencies` by one id
// On TableSeek::NotFound (e.g. odd_number): for writes skips missing row (matching get_dependencies_full_for_issues);
// for read-only (show) returns 1 so caller falls back to full scan of `dependencies` (matching SQL LEFT JOIN).
rw_one_link:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    stp xzr, xzr, [sp, #32]
    add x1, sp, #32
    bl rw_take_rowid
    cbnz x0, 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_DEPS]
    ldr x2, [sp, #40]
    add x3, sp, #48
    bl SYM(tree_seek)
    cmp x0, #1
    b.eq 7f                         // TableSeek::NotFound (e.g. odd_number)
    cbnz x0, 9f
    add x0, x20, #RO_LIST
    mov x1, #DEP_SIZE
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #48
    bl rw_link
    cbnz x0, 9f
    ldr x9, [x20, #RO_WHICH]
    add x0, x19, x9
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 9f
    b 8f
7:  bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY -> signal caller to scan DB_ROOT_DEPS
    b.ne 8f
    mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rw_scan_label(x0 = DB_ROW, x1 = RO_*): table scan of `labels` filtering by col0 == RO_ID (fallback when sqlite_autoindex_labels_1 is damaged on comments add).
rw_scan_label:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 9f
    add x0, sp, #(32 + DV_PTR)
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 8f
    add x0, x20, #RO_LIST
    mov x1, #16
    bl rw_room
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rw_scan_link(x0 = DB_ROW, x1 = RO_*): table scan of `dependencies` filtering by RO_WHICH == RO_ID.
rw_scan_link:
    stp x29, x30, [sp, #-(48 + DEP_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #48
    bl rw_link
    cbnz x0, 9f
    ldr x9, [x20, #RO_WHICH]
    add x0, sp, #48
    add x0, x0, x9
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 8f
    add x0, x20, #RO_LIST
    mov x1, #DEP_SIZE
    bl rw_room
    add x9, sp, #48
    ldp q0, q1, [x9, #0]
    ldp q2, q3, [x9, #32]
    stp q0, q1, [x0, #0]
    stp q2, q3, [x0, #32]
    ldp q0, q1, [x9, #64]
    ldp q2, q3, [x9, #96]
    stp q0, q1, [x0, #64]
    stp q2, q3, [x0, #96]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + DEP_SIZE)
    ret

// rw_comment_date(x0 = DB_VAL of created_at, x1 = COMMENT): the date, and a key by which rw_cmp_comment brings them in SQL's order: numbers, a text without a
// letter, and the other texts, which are their own. 0 or NOT_MINE
//   x19 COMMENT  x20 DB_VAL  x21 the place of a number
rw_comment_date:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = DATE
    mov x19, x1
    mov x20, x0
    add x1, sp, #48
    add x2, x19, #C_CREATED_AT
    bl rw_moment
    mov x21, x1
    cmp x0, #3
    b.eq 0f
    cmp x0, #1
    b.hi 9f
    b.eq 2f
    ldr x9, [x20, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
0:  ldp x9, x10, [x20, #DV_PTR]
    stp x9, x10, [x19, #C_ORDER]
    b 8f
1:  mov x0, #16                     // a byte before each digit, then what grows with the number
    bl SYM(arena_alloc)
    mov w9, #1
    strb w9, [x0]
    mov x9, #1
    add x9, x21, x9, lsl #63
    rev x9, x9
    stur x9, [x0, #1]
    ldr w9, [sp, #56]
    rev w9, w9
    stur w9, [x0, #9]
    mov x9, #13
    stp x0, x9, [x19, #C_ORDER]
    b 8f
2:  add x0, sp, #48
    add x1, x19, #C_CREATED_AT
    bl rw_epoch
    ADDR x9, rw_s_two
    mov x10, #1
    stp x9, x10, [x19, #C_ORDER]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

RODATA
rw_s_two:
    .byte 2
TEXT
.p2align 2

// rw_one_comment(x0 = DB_ROW, x1 = RO_*): an entry of the index of `comments` by the issue. A comment's number is its row's.
rw_one_comment:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    stp xzr, xzr, [sp, #32]
    add x1, sp, #32
    bl rw_take_rowid
    cbnz x0, 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_COMMENTS]
    ldr x2, [sp, #40]
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x1, sp, #80
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    add x0, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x20, #RO_LIST
    mov x1, #COMMENT_SIZE
    bl rw_room
    mov x19, x0
    ldr x9, [sp, #40]
    str x9, [x19, #C_NUMBER]
    add x0, sp, #(80 + DV_SIZE)
    add x1, x19, #C_ISSUE_ID
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 2 * DV_SIZE)
    add x1, x19, #C_AUTHOR
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 3 * DV_SIZE)
    add x1, x19, #C_TEXT
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 4 * DV_SIZE)
    mov x1, x19
    bl rw_comment_date
    cbnz x0, 9f
    add x0, x19, #C_ISSUE_ID
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// rw_scan_comment(x0 = DB_ROW, x1 = RO_*): table scan of `comments` filtering by RO_ID (used by read-only `comments <id>` when idx_comments_issue is damaged).
rw_scan_comment:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #40..55] = STR issue_id scratch, [sp, #64..183] = DB_VAL[5] (120B), [sp, #184..199] = DATE scratch
    mov x19, x1                     // RO *
    ldr x20, [x0, #DR_ROWID]        // comment rowid
    add x1, sp, #64
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, sp, #(64 + DV_SIZE)
    add x1, sp, #40
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #40
    ldp x1, x2, [x19, #RO_ID]
    bl rw_is
    cbz x0, 8f                      // different issue -> skip
    add x0, x19, #RO_LIST
    mov x1, #COMMENT_SIZE
    bl rw_room
    mov x21, x0
    str x20, [x21, #C_NUMBER]
    ldp x9, x10, [sp, #40]
    stp x9, x10, [x21, #C_ISSUE_ID]
    add x0, sp, #(64 + 2 * DV_SIZE)
    add x1, x21, #C_AUTHOR
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(64 + 3 * DV_SIZE)
    add x1, x21, #C_TEXT
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(64 + 4 * DV_SIZE)
    mov x1, x21
    bl rw_comment_date
    cbnz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// rw_seek(x0 = RO_*, w1 = root of the index, x2 = what takes an entry): the list is empty first
rw_seek:
    stp xzr, xzr, [x0, #RO_LIST]
    str xzr, [x0, #(RO_LIST + V_CAP)]
    mov x4, x2
    mov x5, x0
    ldp x2, x3, [x0, #RO_ID]
    ldr x0, [x0, #RO_DB]
    b SYM(index_seek)

// rw_looks_empty(x0 = the DB, w1 = an index's first page): 1 if br's `show` finds nothing in it, since the page is of no known kind. 0 if it is
// sound or damaged otherwise. -1 if it is of no known kind and this is a write, which would lose rows, or `comments`, which reads the table
rw_looks_empty:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    bl SYM(damage_is_phantom_empty)
    cbz x0, 9f
    ldp x0, x1, [sp, #16]
    bl SYM(hurt_index_table)
    cbnz x0, 7f                     // then its table says it
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.ne 8f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS
    b.eq 8f
    cmp x0, #CMD_COMMENTS_LIST
    b.eq 8f
    mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #-1
9:  ldp x29, x30, [sp], #32
    ret

// int64_t row_one(SETUP *, const uint8_t *id, uint64_t n, ISSUE *out, uint64_t is_brief): 0, 1 if there is none, or NOT_MINE.
// With is_brief it comes without labels, links and comments.
FN(row_one)
    stp x29, x30, [sp, #-(96 + RO_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x3
    mov x21, x4
    add x22, sp, #96
    stp x1, x2, [x22, #RO_ID]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    str x19, [x22, #RO_DB]
    stp xzr, xzr, [sp, #48]
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    ldp x2, x3, [x22, #RO_ID]
    ADDR x4, rw_take_rowid
    add x5, sp, #48
    bl SYM(index_seek)
    cbz x0, 11f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 105f
    // Fallback for comments add on damaged sqlite_autoindex_issues_1: scan DB_ROOT_ISSUES
    sub sp, sp, #48
    ldp x9, x10, [x22, #RO_ID]
    stp x9, x10, [sp, #0]
    str xzr, [sp, #16]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, rw_find_id_cb
    mov x3, sp
    bl SYM(tree_walk)
    ldr x9, [sp, #16]               // found
    ldp x10, x11, [sp, #24]         // DB_ROW.rowid, DB_ROW.ptr
    ldr x12, [sp, #40]              // DB_ROW.len
    add sp, sp, #48
    tbnz x0, #63, 105f
    cbz x9, 7f
    stp x10, x11, [sp, #64]
    str x12, [sp, #80]
    b 12f
105: mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f
11: ldp x9, x2, [sp, #48]
    cbz x9, 7f
    cmp x9, #1
    b.ne 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    add x3, sp, #64
    bl SYM(tree_seek)
    cbz x0, 12f
    cmp x0, #1
    b.eq 7f                         // TableSeek::NotFound -> issue not addressable via table_seek
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
12: mov x0, x19
    add x1, sp, #64
    mov x2, x20
    bl SYM(row_issue)
    cbnz x0, 9f
    add x0, x20, #I_ID
    ldp x1, x2, [x22, #RO_ID]
    bl rw_is
    cbz x0, 9f
    cbnz x21, 8f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl rw_load_rels
    b 10f
7:  mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + RO_SIZE)
    ret
END(row_one)

// rw_load_rels(x0 = DB *, x1 = ISSUE *, x2 = RO *) -> 0 or NOT_MINE.
// Loads labels, dependencies, and comments for *ISSUE using RO_ID.
rw_load_rels:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x22, [sp, #32]
    mov x19, x0                     // db
    mov x20, x1                     // out ISSUE
    mov x22, x2                     // RO *
    bl SYM(open_refused_disposition)
    cmp x0, #2                      // RF_DISP_READONLY
    b.ne 125f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS
    b.eq 135f
    cmp x0, #CMD_COMMENTS_LIST
    b.eq 135f
    // Read-only show: do NOT eagerly root_check(DB_ROOT_LABELS) — only touched if index matches RO_ID!
    b 126f
125: mov x0, x19                    // writes eagerly check all three roots
    ldr w1, [x19, #DB_ROOT_LABELS]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
126: mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    mov w2, #0
    bl SYM(root_check)
    cbz x0, 13f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS
    b.eq 9f
    cmp x0, #CMD_COMMENTS_LIST
    b.eq 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
13: mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov w2, #0
    bl SYM(root_check)
    cbz x0, 14f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SHOW
    b.ne 138f
    mov x0, x22                     // `show` comes to the table only for the rows that the index names
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    ADDR x2, rw_has_row
    bl rw_seek
    cbz x0, 14f
138: mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
14: // Labels via sqlite_autoindex_labels_1 (phantom-empty -> 0 labels; 0x00 -> OpenRead failed)
    ldr w0, [x19, #DB_ROOT_LABELS]
    bl SYM(hurt_spares)
    cbnz x0, 145f
    ldr w0, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    bl SYM(hurt_spares)
    cbnz x0, 145f
    // For CMD_COMMENTS_ADD: if sqlite_autoindex_labels_1 is damaged (0xff or 0x00), scan DB_ROOT_LABELS so write_one's auto-flush emits AUTO_FLUSH_FAILED!
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 140f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    mov w2, #1
    bl SYM(root_check)
    cbz x0, 141f
    stp xzr, xzr, [x22, #RO_LIST]
    str xzr, [x22, #(RO_LIST + V_CAP)]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_LABELS]
    ADDR x2, rw_scan_label
    mov x3, x22
    bl SYM(tree_walk)
    cbnz x0, 9f
    b 142f
140: mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    bl rw_looks_empty
    tbnz x0, #63, 9f
    cbnz x0, 145f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    bl SYM(damage_is_zero_page)
    cbz x0, 141f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    bl SYM(damage_openread_err)
    b 9f
141: mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_one_label
    bl rw_seek
    cbz x0, 142f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_LABELS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f
142: ldp x9, x10, [x22, #RO_LIST]
    str x9, [x20, #I_LABELS]
    str w10, [x20, #I_NLABELS]
145: str xzr, [x22, #RO_WHICH]      // D_ISSUE_ID
    mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_DEPS_ISSUE]
    ADDR x2, rw_one_link
    bl rw_seek
    cbz x0, 146f
    cmp x0, #1
    b.ne 1455f
    // Read-only TableSeek::NotFound on dependencies (e.g. odd_number): scan DB_ROOT_DEPS (matching SQL LEFT JOIN)
    stp xzr, xzr, [x22, #RO_LIST]
    str xzr, [x22, #(RO_LIST + V_CAP)]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    ADDR x2, rw_scan_link
    mov x3, x22
    bl SYM(tree_walk)
    cbz x0, 146f
    b 9f
1455:
    // For comments add (Use::Add): if idx_dependencies_issue is damaged and dependencies table is empty, tolerate it
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.ne 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    ADDR x2, rw_has_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 9f
    b 15f
146: ldp x9, x10, [x22, #RO_LIST]
    str x9, [x20, #I_DEPS]
    str w10, [x20, #I_NDEPS]
    b 15f
135: // Read-only `comments <id>`: reads `comments` table (does NOT drop comments on damaged idx_comments_issue)
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov w2, #0
    bl SYM(root_check)
    cbz x0, 136f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
    b 9f
136: mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    mov w2, #1
    bl SYM(root_check)
    cbz x0, 151f
137: stp xzr, xzr, [x22, #RO_LIST]
    str xzr, [x22, #(RO_LIST + V_CAP)]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    ADDR x2, rw_scan_comment
    mov x3, x22
    bl SYM(tree_walk)
    cbnz x0, 9f
    b 152f
15: mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    bl rw_looks_empty
    tbz x0, #63, 150f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_COMMENTS_ADD
    b.eq 8f                         // comments add handles corrupt idx_comments_issue under locks in write_one!
    b 9f
150: cbnz x0, 8f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    bl SYM(damage_is_zero_page)
    cbz x0, 151f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    bl SYM(damage_openread_err)
    b 9f
151: mov x0, x19
    mov x1, #DB_ROOT_COMMENTS
    mov x2, #DB_ROOT_IDX_COMMENTS_ISSUE
    bl SYM(index_gap)
    cbz x0, 1515f
    bl SYM(line_cmd_id)             // entries are missing. `br` reads the table, and only `show` first asks the index whether the issue has any
    cmp x0, #CMD_SHOW
    b.ne 137b
    mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    ADDR x2, rw_has_row
    bl rw_seek
    cbz x0, 8f
    tbz x0, #63, 137b
    b 9f
1515: mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    ADDR x2, rw_one_comment
    bl rw_seek
    cbnz x0, 9f
152: ldp x0, x1, [x22, #RO_LIST]
    str x0, [x20, #I_COMMENTS]
    str w1, [x20, #I_NCOMMENTS]
    ADDR x2, rw_cmp_comment
    bl SYM(comments_sort)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_find_id_cb(x0 = const DB_ROW *row, x1 = { STR id (16), uint64_t found (8), DB_ROW out (24) } *ctx)
rw_find_id_cb:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL col 0
    mov x19, x0                     // row
    mov x20, x1                     // ctx
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    add x0, sp, #(32 + DV_PTR)
    ldp x1, x2, [x20, #0]
    bl rw_is
    cbz x0, 8f
    mov x9, #1
    str x9, [x20, #16]
    ldp x9, x10, [x19, #0]
    ldr x11, [x19, #16]
    stp x9, x10, [x20, #24]
    str x11, [x20, #40]
    mov x0, #1                      // stop tree_walk
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t row_one_unindexed(SETUP *su, const uint8_t *id, uint64_t n, ISSUE *out, uint64_t is_brief):
// Table-scan fallback for when tree_seek(DB_ROOT_ISSUES, rowid) returns 1 (NotFound on out-of-order leaf).
// Returns 0 (found into *out), 1 (not found or no DB open), or NOT_MINE.
FN(row_one_unindexed)
    stp x29, x30, [sp, #-(96 + RO_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..95]: ctx = { STR id (16), found (8), DB_ROW (24) } = 48 bytes
    mov x20, x3                     // out
    mov x21, x4                     // is_brief
    add x22, sp, #96                // RO_*
    stp x1, x2, [x22, #RO_ID]
    ldr x19, [x0, #SU_OPENED]
    cbz x19, 70f                    // no DB open -> 1 (not found)
    str x19, [x22, #RO_DB]
    stp x1, x2, [sp, #48]
    str xzr, [sp, #64]              // found = 0
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, rw_find_id_cb
    add x3, sp, #48
    bl SYM(tree_walk)
    tbnz x0, #63, 90f
    ldr x9, [sp, #64]
    cbz x9, 70f
    mov x0, x19
    add x1, sp, #72                 // DB_ROW
    mov x2, x20
    bl SYM(row_issue)
    cbnz x0, 90f
    cbnz x21, 80f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl rw_load_rels
    b 100f
70: mov x0, #1
    b 100f
80: mov x0, #0
    b 100f
90: mov x0, #NOT_MINE
100: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + RO_SIZE)
    ret
END(row_one_unindexed)

// rw_said_row(x0 = DB_ROW, x1 = the DB, a SET, the ASKED of a part, a byte for each issue, and said_new's set or 0): 1 in the issue's if the comment has the part
rw_said_row:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #48
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, sp, #(48 + DV_SIZE)     // whose it is
    add x1, sp, #32
    bl rw_text
    cbnz x0, 9f
    ldr x0, [x20, #8]
    ldp x1, x2, [sp, #32]
    stp x1, x2, [sp, #176]
    bl SYM(set_find)
    mov x19, x0
    tbz x19, #63, 11f
    ldr x9, [x20, #32]              // nobody's, since its issue is gone. It is in the set all the same
    cbz x9, 2f
11:
    add x0, sp, #(48 + 3 * DV_SIZE)
    add x1, sp, #32
    bl rw_text
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    ldr x2, [x20, #16]
    bl SYM(text_has)
    cbz x0, 2f
    tbnz x19, #63, 12f
    ldr x9, [x20, #24]
    strb w0, [x9, x19]
12: ldr x0, [x20, #32]
    cbz x0, 10f
    add x1, sp, #176
    bl SYM(said_add)
    b 10f
2:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// int64_t rows_said(SETUP *, const SET *, const STR *part, uint8_t *marks): issue_said, from the database
FN(rows_said)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    stp x1, x2, [sp, #40]           // behind the DB, what rw_said_row takes
    str x3, [sp, #56]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    str x19, [sp, #32]
    str xzr, [sp, #64]
    ldr x9, [sp, #48]
    ldr x9, [x9, #16]               // letters outside ASCII: no SQL
    cbnz x9, 11f
    ldr x0, [x19, #DB_USABLE]
    bl SYM(said_new)
    str x0, [sp, #64]
11: mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    ADDR x2, rw_said_row
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 12f
    ldr x0, [sp, #64]
    cbz x0, 10f
    ldr x1, [sp, #40]
    ldr x2, [sp, #56]
    bl SYM(said_prune)
    mov x0, #0
    b 10f
12:
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    bl SYM(damage_is_zero_page)
    cbz x0, 1f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    bl SYM(damage_openread_err)
    b 9f
1:  mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov x2, #0
    bl SYM(damage_page_tree_err)
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(rows_said)

// rw_cmp_comment(x0, x1 = COMMENT *): by the text of the date, then by the number
rw_cmp_comment:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x0, #C_ORDER
    add x1, x1, #C_ORDER
    bl SYM(k_compare)
    cbnz x0, 1f
    ldr x9, [x19, #C_NUMBER]
    ldr x10, [x20, #C_NUMBER]
    cmp x9, x10
    cset x0, gt
    csinv x0, x0, xzr, ge
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t row_dependents(SETUP *, const uint8_t *id, uint64_t n, DEP **out, uint64_t *count): 0 or NOT_MINE
FN(row_dependents)
    stp x29, x30, [sp, #-(48 + RO_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x3
    mov x20, x4
    add x21, sp, #48
    stp x1, x2, [x21, #RO_ID]
    bl rw_db
    cbz x0, 9f
    str x0, [x21, #RO_DB]
    ldr w1, [x0, #DB_ROOT_IDX_DEPS_TARGET]
    mov x9, #D_TARGET
    str x9, [x21, #RO_WHICH]
    mov x0, x21
    ADDR x2, rw_one_link
    bl rw_seek
    cbz x0, 11f
    cmp x0, #1
    b.ne 105f
    stp xzr, xzr, [x21, #RO_LIST]
    str xzr, [x21, #(RO_LIST + V_CAP)]
    ldr x0, [x21, #RO_DB]
    ldr w1, [x0, #DB_ROOT_DEPS]
    ADDR x2, rw_scan_link
    mov x3, x21
    bl SYM(tree_walk)
    cbz x0, 11f
105: ldr x0, [x21, #RO_DB]
    ldr w1, [x0, #DB_ROOT_IDX_DEPS_TARGET]
    mov x2, #1
    bl SYM(damage_page_tree_err)
    b 9f
11: ldp x9, x10, [x21, #RO_LIST]
    str x9, [x19]
    str x10, [x20]
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + RO_SIZE)
    ret
END(row_dependents)

// rw_config_row(x0 = DB_ROW, x1 = V_* [0..23], [32]=SETUP*, [40]=uint64_t *has_dup):
// Records duplicate keys in *has_dup (keeps scanning so unusable issue_prefix is still caught),
// normalizes key (ASCII lowercase, '_' -> '-') to match issue-prefix / prefix, and validates via yaml_is_usable_prefix.
rw_config_row:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..111] = 2 * DV_SIZE (64B)
    // [sp, #112..127] = normalized key (up to 16 bytes)
    mov x20, x1
    add x1, sp, #48
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldp x21, x22, [x20, #V_P]       // those before
    mov x0, x20
    mov x1, #16
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #48
    bl rw_text
    cbnz x0, 9f
1:  cbz x22, 2f
    mov x0, x21
    ldp x1, x2, [x19]
    bl rw_is
    cbz x0, 15f
    ldr x9, [x20, #40]
    cbz x9, 2f
    mov x10, #1
    str x10, [x9]                   // record duplicate config key, keep scanning
    b 2f
15: add x21, x21, #16
    sub x22, x22, #1
    b 1b
2:  // Normalize key (ASCII lowercase, '_' -> '-') if length is 6 or 12
    ldp x9, x10, [x19]
    cmp x10, #6
    b.eq 21f
    cmp x10, #12
    b.ne 8f
21: add x11, sp, #112
    mov x12, #0
22: cmp x12, x10
    b.hs 24f
    ldrb w13, [x9, x12]
    sub w14, w13, #'A'
    cmp w14, #26
    b.hs 23f
    add w13, w13, #32
23: cmp w13, #'_'
    mov w14, #'-'
    csel w13, w14, w13, eq
    strb w13, [x11, x12]
    add x12, x12, #1
    b 22b
24: cmp x10, #12
    b.ne 25f
    mov x0, x11
    ADDR x1, rw_prefix_dash
    mov x2, #12
    bl SYM(k_equal)
    cbnz x0, 3f
    b 8f
25: mov x0, x11
    ADDR x1, rw_prefix_word
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 8f
3:  // Track whether multiple distinct raw prefix keys exist (br's HashMap iteration is non-deterministic across them)
    ADDR x9, SYM(rw_pfx_key)
    ldp x10, x11, [x9]
    cbnz x11, 31f
    ldp x10, x11, [x19]
    stp x10, x11, [x9]
    b 32f
31: mov x0, x19
    mov x1, x10
    mov x2, x11
    bl rw_is
    cbnz x0, 32f
    ADDR x9, SYM(rw_pfx_multi)
    mov x10, #1
    str x10, [x9]
32: ldr x9, [sp, #(48 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x1, [sp, #(48 + DV_SIZE + DV_PTR)]
    cbz x1, 7f
    bl SYM(yaml_is_usable_prefix)   // `br` takes what is left of it once it is normalized, if that is anything
    cbz x0, 7f
    // Usable prefix: if only one raw prefix key so far, HashMap::insert overwrote any earlier duplicate row of the same key
    ADDR x9, SYM(rw_pfx_multi)
    ldr x9, [x9]
    cbnz x9, 8f
    ldr x9, [x20, #32]
    str xzr, [x9, #SU_BAD_PREFIX]
    b 8f
7:  bl SYM(setup_has_configured_prefix)
    cbnz x0, 8f                     // config.yaml / env overrides DB prefix -> ignore unusable DB value
    ldr x9, [x20, #32]
    mov x10, #1
    str x10, [x9, #SU_BAD_PREFIX]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// rw_is_word(x0, x1 = a text): 1 if it isn't empty and is written in small letters, as `br` writes a status, a type and the kind of a link.
// Of others the case may matter
rw_is_word:
    cbz x1, 2f
    mov x10, x0
    mov x11, x1
1:  ldrb w9, [x10], #1
    sub w12, w9, #'A'
    cmp w12, #26
    b.lo 2f
    tbnz w9, #7, 4f
    subs x11, x11, #1
    b.ne 1b
3:  cmp x1, #10                     // `br` reads this one as in_progress, but the database doesn't
    b.ne 5f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x1, rw_inprogress
    mov x2, #10
    bl SYM(k_equal)
    eor x0, x0, #1
    ldp x29, x30, [sp], #16
    ret
5:  mov x0, #1
    ret
2:  mov x0, #0
    ret
4:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    add x1, sp, #32
    bl SYM(text_lower)
    ldp x0, x9, [sp, #16]
    ldp x1, x2, [sp, #32]
    cmp x2, x9
    mov x9, x0
    mov x0, #0
    b.ne 6f
    mov x0, x9
    bl SYM(k_equal)
6:  ldp x29, x30, [sp], #48
    ret

RODATA
.p2align 1
// The columns of `issues`: where each goes in an ISSUE, and what it has to be
rw_columns:
    .hword I_ID, IS_ALWAYS
    .hword 0, IS_SKIPPED            // content_hash: `br` reads it for no command, and trusts it in none
    .hword I_TITLE, IS_ALWAYS
    .hword I_DESCRIPTION, IS_TEXT
    .hword I_DESIGN, IS_TEXT
    .hword I_ACCEPTANCE, IS_TEXT
    .hword I_NOTES, IS_TEXT
    .hword I_STATUS, IS_ALWAYS
    .hword I_PRIORITY, IS_COUNT
    .hword I_TYPE, IS_ALWAYS
    .hword I_ASSIGNEE, IS_TEXT
    .hword I_OWNER, IS_TEXT
    .hword I_MINUTES, IS_NUMBER
    .hword I_CREATED_AT, IS_MOMENT
    .hword I_CREATED_BY, IS_TEXT
    .hword I_UPDATED_AT, IS_MOMENT
    .hword I_CLOSED_AT, IS_DATE
    .hword I_CLOSE_REASON, IS_TEXT
    .hword I_CLOSED_BY_SESSION, IS_TEXT
    .hword I_DUE_AT, IS_DATE
    .hword I_DEFER_UNTIL, IS_DATE
    .hword I_EXTERNAL_REF, IS_TEXT
    .hword I_SOURCE_SYSTEM, IS_TEXT
    .hword I_SOURCE_REPO, IS_ALWAYS
    .hword I_DELETED_AT, IS_DATE
    .hword I_DELETED_BY, IS_TEXT
    .hword I_DELETE_REASON, IS_TEXT
    .hword I_ORIGINAL_TYPE, IS_TEXT
    .hword I_COMPACTION, IS_COUNT
    .hword I_COMPACTED_AT, IS_DATE
    .hword I_COMPACTED_AT_COMMIT, IS_TEXT
    .hword I_ORIGINAL_SIZE, IS_NUMBER
    .hword I_SENDER, IS_TEXT
    .hword IB_WISP, IS_FLAG
    .hword IB_PINNED, IS_FLAG
    .hword IB_TEMPLATE, IS_FLAG
    .hword I_SOURCE_REPO_PATH, IS_TEXT
    .hword I_AGENT_CONTEXT, IS_TEXT
    .hword I_PREREQUISITES, IS_TEXT
// Keys of `metadata`: the length, where the value goes in M_*, or 255 for one that stops `br`
rw_keys:
    .byte 18, M_HASH
    .ascii "jsonl_content_hash"
    .byte 11, M_FLUSH
    .ascii "needs_flush"
    .byte 23, M_UNIMPORTED
    .ascii "jsonl_unimported_source"
    .byte 25, M_RECEIPT
    .ascii "jsonl_row_receipt_version"
    .byte 19, M_WAITS
    .ascii "blocked_cache_state"
    .byte 18, M_FAST
    .ascii "jsonl_fast_witness"
    .byte 21, 255
    .ascii "sync_merge_pending_v1"
    .byte 21, 255
    .ascii "sync_merge_pending_v2"
    .byte 0
rw_three:
    .byte 100, 0
    .byte 32
    .asciz "-wal"
    .byte 136
    .asciz "-shm"
    .byte 0
rw_prefix:    .ascii "issue_prefix"
rw_prefix_dash: .ascii "issue-prefix"
rw_prefix_word: .ascii "prefix"
rw_true:      .ascii "true"
rw_one:       .ascii "1"
rw_stale:     .ascii "stale"
rw_closed:    .ascii "closed"
rw_inprogress: .ascii "inprogress"
rw_tombstone: .ascii "tombstone"
rw_v1:        .ascii "v1;"
rw_utc:       .ascii "+00:00"
rw_dot:       .ascii "."

rwl_opt_l:          .ascii "-l"
rwl_opt_label:      .ascii "--label"
rwl_opt_label_eq:   .ascii "--label="
rwl_opt_lbl_any:    .ascii "--label-any"
rwl_opt_lbl_any_eq: .ascii "--label-any="
rwl_opt_lbl_or:     .ascii "--label-or"
rwl_opt_lbl_or_eq:  .ascii "--label-or="
TEXT_LIT rwl_opt_exclude, "--exclude-label"
rwl_opt_json:       .ascii "--json"
rwl_opt_robot:      .ascii "--robot"
rwl_opt_long:       .ascii "--long"
rwl_opt_pretty:     .ascii "--pretty"
rwl_opt_tree:       .ascii "--tree"
rwl_opt_format:     .ascii "--format"
rwl_opt_format_eq:  .ascii "--format="

rwl_nonfilt_0:
    .byte 5
    .ascii "--all"
    .byte 2
    .ascii "-a"
    .byte 7
    .ascii "--quiet"
    .byte 2
    .ascii "-q"
    .byte 10
    .ascii "--no-color"
    .byte 16
    .ascii "--no-auto-import"
    .byte 13
    .ascii "--allow-stale"
    .byte 7
    .ascii "--no-db"
    .byte 11
    .ascii "--no-daemon"
    .byte 15
    .ascii "--no-auto-flush"
    .byte 9
    .ascii "--reverse"
    .byte 6
    .ascii "--wrap"
    .byte 9
    .ascii "--verbose"
    .byte 2
    .ascii "-v"
    .byte 7
    .ascii "--stats"
    .byte 0

rwl_nonfilt_1:
    .byte 5
    .ascii "--now"
    .byte 4
    .ascii "--db"
    .byte 7
    .ascii "--actor"
    .byte 14
    .ascii "--lock-timeout"
    .byte 7
    .ascii "--limit"
    .byte 2
    .ascii "-n"
    .byte 8
    .ascii "--offset"
    .byte 6
    .ascii "--sort"
    .byte 0

TEXT
// config_sure(x0 = DB *, x1 = SETUP *) -> 0, or NOT_MINE where a key stands in `config` twice, or the prefix under two keys: a command
// that writes makes such a database again in `br`, or takes one of the two by chance. For those that open the database without store_ready.
FN(config_sure)
    mov x2, #1
    b rw_config_sure
END(config_sure)

// config_once(x0 = DB *, x1 = SETUP *) -> 0, or NOT_MINE where a key stands in `config` twice: for a command that has no use for the prefix
FN(config_once)
    mov x2, #0
    b rw_config_sure
END(config_once)

.p2align 2
rw_config_sure:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x2, [sp, #72]
    stp x19, x20, [sp, #16]
    // [sp, #32] = has_dup, [sp, #40] = SU_BAD_PREFIX, [sp, #48] = rw_pfx_key, [sp, #64] = rw_pfx_multi
    mov x19, x0
    mov x20, x1
    ldr w9, [x19, #DB_ROOT_CONFIG]
    cbz w9, 1f
    ldr x9, [x20, #SU_BAD_PREFIX]
    str x9, [sp, #40]
    ADDR x9, SYM(rw_pfx_key)
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #48]
    ADDR x9, SYM(rw_pfx_multi)
    ldr x9, [x9]
    str x9, [sp, #64]
    mov x0, x19
    mov x1, x20
    add x2, sp, #32
    bl rw_settings
    ADDR x9, SYM(rw_pfx_multi)
    ldr x10, [x9]
    ldr x11, [sp, #64]
    str x11, [x9]
    ADDR x9, SYM(rw_pfx_key)
    ldp x11, x12, [sp, #48]
    stp x11, x12, [x9]
    ldr x11, [sp, #40]
    str x11, [x20, #SU_BAD_PREFIX]
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x11, [sp, #72]
    cmp x11, #0
    csel x10, x10, xzr, ne
    orr x9, x9, x10
    cbnz x9, 9f
1:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// uint64_t set_lost_waits(const SET *set): links in the database whose own issue isn't there: 2 if one of them waits for another project,
// 1 if one of them lets somebody wait at all, or 0
FN(set_lost_waits)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, #0
    ldr x9, [x0, #S_LOST]
    cbz x9, 9f
    ldp x19, x20, [x9, #LO_DEPS]
1:  cbz x20, 9f
    ldp x0, x1, [x19, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 3f
    cbnz x21, 2f
    mov x21, #1
2:  cmp x0, #1
    b.ne 3f
    ldp x0, x1, [x19, #D_TARGET]
    bl SYM(id_is_external)
    cbz x0, 3f
    mov x21, #2
3:  add x19, x19, #DEP_SIZE
    sub x20, x20, #1
    b 1b
9:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(set_lost_waits)

// sg_add(x0 = STR *): an id for the list of set_ghosts, if no issue has it. It is set_ghosts' own: x19 the set, x21 which, x22 the list, x23 how many
sg_add:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x24, [sp, #16]
    mov x24, x0
    ldp x1, x2, [x24]
    mov x0, x19
    bl SYM(set_find)
    tbz x0, #63, 9f
    ldp x0, x1, [x24]
    bl SYM(id_is_external)
    mov x9, #GHOSTS_OUTSIDE
    mov x10, #GHOSTS_MISSING
    cmp x0, #0
    csel x9, x9, x10, ne
    and x9, x9, x21
    cbz x9, 9f
    ldp x9, x10, [x24]
    add x11, x22, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
9:  ldr x24, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void set_ghosts(SET *set, const STR *status, uint64_t which): `br` walks along links also where no issue is: the set gets a made-up issue behind
// all others for each such id (GHOSTS_*), with "[missing issue: ID]", this status, priority 2, no date, and the links that are left of it
//   x19 the set  x20 the status  x21 which  x22 the ids  x23 how many  x24 to x28 for loops
FN(set_ghosts)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] the new issues  [sp, #104] how many there were
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x24, x25, [x19, #S_ISSUES]
    mov x26, #1
1:  cbz x25, 2f
    ldr w9, [x24, #I_NDEPS]
    add x26, x26, x9
    add x24, x24, #ISSUE_SIZE
    sub x25, x25, #1
    b 1b
2:  ldr x9, [x19, #S_LOST]
    cbz x9, 3f
    ldr x9, [x9, #LO_NDEPS]
    add x26, x26, x9, lsl #1
3:  lsl x0, x26, #4
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    tbnz x21, #2, 6f                // GHOSTS_LINKED
    ldp x24, x25, [x19, #S_ISSUES]
4:  cbz x25, 6f
    ldr x27, [x24, #I_DEPS]
    ldr w28, [x24, #I_NDEPS]
5:  cbz w28, 55f
    add x0, x27, #D_TARGET
    bl sg_add
    add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 5b
55: add x24, x24, #ISSUE_SIZE
    sub x25, x25, #1
    b 4b
6:  ldr x9, [x19, #S_LOST]
    cbz x9, 8f
    ldp x27, x28, [x9, #LO_DEPS]
7:  cbz x28, 8f
    add x0, x27, #D_ISSUE_ID
    bl sg_add
    tbnz x21, #2, 75f
    add x0, x27, #D_TARGET
    bl sg_add
75: add x27, x27, #DEP_SIZE
    sub x28, x28, #1
    b 7b
8:  cbz x23, 90f
    mov x0, x22
    mov x1, x23
    bl SYM(strs_sort)
    mov x24, #1                     // each once
    mov x25, #1
9:  cmp x25, x23
    b.hs 11f
    add x0, x22, x25, lsl #4
    add x1, x22, x24, lsl #4
    sub x1, x1, #16
    bl SYM(k_compare)
    cbz x0, 10f
    add x9, x22, x25, lsl #4
    ldr q0, [x9]
    add x9, x22, x24, lsl #4
    str q0, [x9]
    add x24, x24, #1
10: add x25, x25, #1
    b 9b
11: mov x23, x24

    ldp x24, x25, [x19, #S_ISSUES]
    str x25, [sp, #104]
    add x26, x25, x23               // all of them
    mov x9, #ISSUE_SIZE
    mul x0, x26, x9
    bl SYM(arena_alloc)
    str x0, [sp, #96]
    mov x9, #ISSUE_SIZE
    mul x9, x25, x9
12: cbz x9, 13f
    ldp q0, q1, [x24]
    stp q0, q1, [x0]
    add x24, x24, #32
    add x0, x0, #32
    sub x9, x9, #32
    b 12b
13: mov x27, x0                     // the first new one
    mov x28, #0
14: cmp x28, x23
    b.hs 15f
    add x9, x22, x28, lsl #4
    ldp x0, x1, [x9]
    stp x0, x1, [x27, #I_ID]
    add x2, x27, #I_TITLE
    bl SYM(title_missing)
    ldp x9, x10, [x20]
    add x11, x27, #I_STATUS
    stp x9, x10, [x11]
    mov w9, #2
    str w9, [x27, #I_PRIORITY]
    mov x9, #0x8000000000000000     // behind all others
    str x9, [x27, #I_CREATED_SEC]
    add x27, x27, #ISSUE_SIZE
    add x28, x28, #1
    b 14b

15: lsl x9, x26, #1                 // their table
    mov x24, #16
16: cmp x24, x9
    b.hs 17f
    lsl x24, x24, #1
    b 16b
17: lsl x0, x24, #2
    bl SYM(arena_alloc)
    str x0, [x19, #S_HASH]
    sub x24, x24, #1
    str x24, [x19, #S_HASH_MASK]
    ldr x27, [sp, #96]
    stp x27, x26, [x19, #S_ISSUES]
    mov x28, #0
18: cmp x28, x26
    b.hs 20f
    ldp x0, x1, [x27, #I_ID]
    bl SYM(k_hash)
    and x9, x0, x24
    ldr x10, [x19, #S_HASH]
19: ldr w11, [x10, x9, lsl #2]
    cbz w11, 195f
    add x9, x9, #1
    and x9, x9, x24
    b 19b
195:
    add x28, x28, #1
    str w28, [x10, x9, lsl #2]
    add x27, x27, #ISSUE_SIZE
    b 18b

20: ldr x9, [x19, #S_LOST]          // what is left of them: how many links, room for them, and the links
    cbz x9, 90f
    ldp x27, x28, [x9, #LO_DEPS]
21: cbz x28, 23f
    mov x0, x19
    ldp x1, x2, [x27, #D_ISSUE_ID]
    bl SYM(set_find)
    tbnz x0, #63, 22f
    ldr x9, [sp, #96]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_NDEPS]
    add w10, w10, #1
    str w10, [x9, #I_NDEPS]
22: add x27, x27, #DEP_SIZE
    sub x28, x28, #1
    b 21b
23: ldr x9, [sp, #96]
    ldr x28, [sp, #104]
    mov x10, #ISSUE_SIZE
    madd x27, x28, x10, x9
24: cmp x28, x26
    b.hs 26f
    ldr w0, [x27, #I_NDEPS]
    cbz w0, 25f
    lsl x0, x0, #7                  // DEP_SIZE is 128
    bl SYM(arena_alloc)
    str x0, [x27, #I_DEPS]
    str wzr, [x27, #I_NDEPS]
25: add x27, x27, #ISSUE_SIZE
    add x28, x28, #1
    b 24b
26: ldr x9, [x19, #S_LOST]
    ldp x27, x28, [x9, #LO_DEPS]
27: cbz x28, 90f
    mov x0, x19
    ldp x1, x2, [x27, #D_ISSUE_ID]
    bl SYM(set_find)
    tbnz x0, #63, 28f
    ldr x9, [sp, #96]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_NDEPS]
    add w11, w10, #1
    str w11, [x9, #I_NDEPS]
    ldr x9, [x9, #I_DEPS]
    add x9, x9, x10, lsl #7
    ldp q0, q1, [x27]
    ldp q2, q3, [x27, #32]
    ldp q4, q5, [x27, #64]
    ldp q6, q7, [x27, #96]
    stp q0, q1, [x9]
    stp q2, q3, [x9, #32]
    stp q4, q5, [x9, #64]
    stp q6, q7, [x9, #96]
28: add x27, x27, #DEP_SIZE
    sub x28, x28, #1
    b 27b
90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(set_ghosts)

NOTE_STACK
