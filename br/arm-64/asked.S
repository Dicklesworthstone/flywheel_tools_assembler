// asked.S (arm64): how the commands begin that only read, the values of their options, and names in order with how often each is there.
#include "asm.h"
#include "layout.h"
#include "asked.h"

RODATA
as_rust_log: .asciz "RUST_LOG="

TEXT

// int64_t asked_line(uint64_t cmd, LINE *line): the words and options of this command. 0, or NOT_MINE, also if `br` would write its log
FN(asked_line)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x0, as_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  mov x0, x19
    mov x1, x20
    bl SYM(line_command)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(asked_line)

// int64_t asked_set(SETUP *setup, SET *set): finds the tracker and reads every issue. 0, a status after `br`'s message, or NOT_MINE
FN(asked_set)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl SYM(setup_open)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl SYM(issue_all)
    cbz x0, 9f
    mov x0, x19
    bl SYM(read_failed)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(asked_set)

// uint64_t asked_list(const LINE *line, uint32_t slot, uint64_t how, STR **out): the values of an option that may be there more than once.
// how: ASKED_PARTS divides them at commas, ASKED_TRIM takes the white space off, ASKED_LOWER and ASKED_ASCII make small letters of all of
// Unicode or of A to Z. Returns how many there are
//   x19 the values that are left  x20 how many  x21 how  x22 where the texts go  x23 how many there are  x24 where this one begins  x25 its end
FN(asked_list)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x21, x2
    str x3, [sp, #72]
    add x2, sp, #80
    bl SYM(line_values)
    mov x20, x0
    ldr x19, [sp, #80]
    mov x0, #1                      // room: one for each, and for each comma
    mov x9, #0
1:  cmp x9, x20
    b.hs 3f
    ldr x10, [x19, x9, lsl #3]
    add x9, x9, #1
    add x0, x0, #1
2:  ldrb w11, [x10], #1
    cbz w11, 1b
    cmp w11, #','
    cinc x0, x0, eq
    b 2b
3:  lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x22, x0
    ldr x9, [sp, #72]
    str x0, [x9]
    mov x23, #0
4:  cbz x20, 9f
    ldr x24, [x19], #8
    sub x20, x20, #1
5:  mov x25, x24
6:  ldrb w9, [x25]
    cbz w9, 7f
    cmp w9, #','
    b.ne 61f
    tst x21, #ASKED_PARTS
    b.ne 7f
61: add x25, x25, #1
    b 6b
7:  add x9, x22, x23, lsl #4
    sub x10, x25, x24
    stp x24, x10, [x9]
    tst x21, #ASKED_TRIM
    b.eq 71f
    mov x0, x9
    bl SYM(text_trim)
71: tst x21, #ASKED_LOWER
    b.eq 72f
    add x0, x22, x23, lsl #4
    mov x1, x0
    bl SYM(text_lower)
72: tst x21, #ASKED_ASCII
    b.eq 73f
    add x0, x22, x23, lsl #4
    bl as_small
73: add x23, x23, #1
    ldrb w9, [x25]
    cbz w9, 4b
    add x24, x25, #1
    b 5b
9:  mov x0, x23
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(asked_list)

// as_small(STR *): a copy, with small letters for A to Z
.p2align 2
as_small:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x0, #8]
    add x0, x9, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    str x0, [x19]
1:  cbz x10, 2f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w12, w11, #'A'
    add w13, w11, #32
    cmp w12, #26
    csel w11, w13, w11, lo
    strb w11, [x0], #1
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// uint64_t strs_has(const STR *list, uint64_t count, const uint8_t *p, uint64_t n): 1 if this text is one of them
FN(strs_has)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x20, 8f
    ldp x0, x9, [x19], #16
    sub x20, x20, #1
    cmp x9, x22
    b.ne 1b
    cbz x9, 7f
    mov x1, x21
    mov x2, x22
    bl SYM(k_equal)
    cbz x0, 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(strs_has)

// void strs_sort(STR *list, uint64_t count): by their bytes. A merge sort with runs of 1, 2, 4 and so on
//   x19 where they are  x20 where they go  x21 how many  x22 the length of a run  x23 the next place  x24, x26 the first run's next, and its end
//   x25, x27 the second one's
FN(strs_sort)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    str x0, [sp, #96]
    mov x19, x0
    mov x21, x1
    cmp x21, #2
    b.lo 9f
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x20, x0
    mov x22, #1
1:  cmp x22, x21
    b.hs 7f
    mov x23, #0
2:  cmp x23, x21
    b.hs 6f
    mov x24, x23
    add x25, x23, x22
    cmp x25, x21
    csel x25, x25, x21, lo
    mov x26, x25
    add x27, x25, x22
    cmp x27, x21
    csel x27, x27, x21, lo
3:  cmp x24, x26
    b.hs 4f
    add x0, x19, x24, lsl #4
    cmp x25, x27
    b.hs 31f
    add x1, x19, x25, lsl #4
    bl SYM(k_compare)
    cmp x0, #0
    b.gt 4f
    add x0, x19, x24, lsl #4
31: ldp x9, x10, [x0]
    add x24, x24, #1
    b 5f
4:  cmp x25, x27                    // the first run is through, or its next comes later
    b.hs 2b
    add x0, x19, x25, lsl #4
    ldp x9, x10, [x0]
    add x25, x25, #1
5:  add x11, x20, x23, lsl #4
    stp x9, x10, [x11]
    add x23, x23, #1
    b 3b
6:  mov x9, x19
    mov x19, x20
    mov x20, x9
    lsl x22, x22, #1
    b 1b
7:  ldr x9, [sp, #96]
    cmp x19, x9
    b.eq 9f
8:  ldp x10, x11, [x19], #16
    stp x10, x11, [x9], #16
    subs x21, x21, #1
    b.ne 8b
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(strs_sort)

// uint64_t strs_tally(STR *list, uint64_t count, TALLY **out): each text once, in the order of its bytes, and how often it is there.
// Returns how many there are
FN(strs_tally)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x23, x2
    bl SYM(strs_sort)
    lsl x0, x20, #5                 // TL_SIZE
    add x0, x0, #TL_SIZE
    bl SYM(arena_alloc)
    str x0, [x23]
    sub x21, x0, #TL_SIZE           // the last one
    mov x22, #0
1:  cbz x20, 9f
    cbz x22, 2f
    add x0, x21, #TL_NAME
    mov x1, x19
    bl SYM(k_compare)
    cbz x0, 3f
2:  add x21, x21, #TL_SIZE
    add x22, x22, #1
    ldp x9, x10, [x19]
    stp x9, x10, [x21, #TL_NAME]
3:  ldr x9, [x21, #TL_COUNT]
    add x9, x9, #1
    str x9, [x21, #TL_COUNT]
    add x19, x19, #16
    sub x20, x20, #1
    b 1b
9:  mov x0, x22
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(strs_tally)

NOTE_STACK
