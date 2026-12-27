// cmd_dep.S (arm64): `br dep cycles` where there is no ring (specs/Cycles.antt: S4.10, S5.9, S21.6). With a ring br-full answers.
#include "asm.h"
#include "layout.h"

// What it keeps, zeroed in the arena
#define DC_SETUP 0
#define DC_LINE 128
#define DC_SET 160
#define DC_SIZE 224

#define DO_CLOSED 0
#define DO_BLOCKING 1

RODATA
dc_cycles:   .asciz "cycles"
dc_closed:   .asciz "--include-closed"
dc_blocking: .asciz "--blocking-only"
TEXT_LIT dj_none,     "{\"cycles\":[],\"count\":0,\"active_count\":0,\"archived_closed_count\":0,\"total_count\":0,\"blocking_only\":"
TEXT_LIT dj_true,     "true"
TEXT_LIT dj_false,    "false"
TEXT_LIT dj_include,  ",\"include_closed\":"
TEXT_LIT dj_active,   ",\"scope\":\"active\"}\n"
TEXT_LIT dj_archived, ",\"scope\":\"active_and_archived\"}\n"
TEXT_LIT dt_no,       "\xe2\x9c\x93 No "
TEXT_LIT dt_blocking, "blocking "
TEXT_LIT dt_none,     "dependency cycles detected.\n"

DATA
.p2align 3
dc_options:
    .quad dc_closed
    .long 0, DO_CLOSED
    .quad dc_blocking
    .long 0, DO_BLOCKING
    .quad 0, 0

TEXT

.macro TELL label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// dc_truth(x0): true or false
dc_truth:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x0, 1f
    TELL dj_true
    b 2f
1:  TELL dj_false
2:  ldp x29, x30, [sp], #16
    ret

// dc_has_ring(const SET *) -> x0 = 1 if some issue waits for itself, over others or not (S4.10.1), else 0. Issues that nobody waits for
// are taken away, then those that nobody waits for any more, and so on: what stays is a ring, or hangs on one.
// An arc is a u64: who waits in its low half, for whom in the other. Tombstones are in it, too: without a ring among more there is none.
//   x19 the issues  x20 how many  x21 the arcs  x22 the arc's end  x23 SET  x24 how many wait for each  x25 where each one's arcs begin
dc_has_ring:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x23, x0
    ldp x19, x20, [x23, #S_ISSUES]
    mov x9, x19
    mov x10, x20
    mov x11, #0
1:  cbz x10, 2f                     // room for all of the links
    ldr w12, [x9, #I_NDEPS]
    add x11, x11, x12
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  cbz x11, 80f
    lsl x0, x11, #3
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, x0
    add x0, x20, #2
    lsl x0, x0, #3                  // two lists of u32
    bl SYM(arena_alloc)
    mov x24, x0
    add x25, x0, x20, lsl #2
    // The arcs
    mov x26, #0
3:  cmp x26, x20
    b.hs 6f
    ldr x27, [x19, #I_DEPS]
    ldr w28, [x19, #I_NDEPS]
4:  cbz w28, 5f
    ldp x0, x1, [x27, #D_TYPE]
    bl SYM(link_kind)
    cbz x0, 41f
    str x0, [x22]                   // for as long as this takes; the next line overwrites it
    mov x0, x23
    ldp x1, x2, [x27, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 41f
    ldr x9, [x22]
    cmp x9, #2                      // a parent waits for its children
    csel x10, x0, x26, eq
    csel x11, x26, x0, eq
    orr x12, x10, x11, lsl #32
    str x12, [x22], #8
    ldr w9, [x24, x11, lsl #2]      // one more waits for that one
    add w9, w9, #1
    str w9, [x24, x11, lsl #2]
    add x10, x25, x10, lsl #2       // and has one more arc: counted one place further on
    ldr w9, [x10, #4]
    add w9, w9, #1
    str w9, [x10, #4]
41: add x27, x27, #DEP_SIZE
    sub w28, w28, #1
    b 4b
5:  add x19, x19, #ISSUE_SIZE
    add x26, x26, #1
    b 3b
6:  sub x26, x22, x21               // the arcs by who waits
    cbz x26, 80f
    mov w10, #0
    mov x9, #0
7:  ldr w11, [x25, x9, lsl #2]
    add w10, w10, w11
    str w10, [x25, x9, lsl #2]
    add x9, x9, #1
    cmp x9, x20
    b.ls 7b
    lsr x0, x26, #1
    lsl x1, x20, #2
    add x0, x0, x1, lsl #1          // for whom, then where each one's next goes, then who is to be taken away
    bl SYM(arena_alloc)
    mov x27, x0
    add x28, x0, x26, lsr #1
    mov x9, #0
8:  ldr w10, [x25, x9, lsl #2]
    str w10, [x28, x9, lsl #2]
    add x9, x9, #1
    cmp x9, x20
    b.lo 8b
9:  ldp w9, w10, [x21], #8
    ldr w11, [x28, x9, lsl #2]
    str w10, [x27, x11, lsl #2]
    add w11, w11, #1
    str w11, [x28, x9, lsl #2]
    cmp x21, x22
    b.lo 9b
    add x28, x28, x20, lsl #2
    mov x9, #0                      // who is taken away: x10 of them are known, and x11 done
    mov x10, #0
    mov x11, #0
10: ldr w12, [x24, x9, lsl #2]
    cbnz w12, 11f
    str w9, [x28, x10, lsl #2]
    add x10, x10, #1
11: add x9, x9, #1
    cmp x9, x20
    b.lo 10b
12: cmp x11, x10
    b.hs 15f
    ldr w9, [x28, x11, lsl #2]
    add x11, x11, #1
    add x13, x25, x9, lsl #2
    ldp w12, w13, [x13]             // its arcs
13: cmp w12, w13
    b.hs 12b
    ldr w14, [x27, x12, lsl #2]
    add w12, w12, #1
    ldr w15, [x24, x14, lsl #2]
    sub w15, w15, #1
    str w15, [x24, x14, lsl #2]
    cbnz w15, 13b
    str w14, [x28, x10, lsl #2]
    add x10, x10, #1
    b 13b
15: cmp x10, x20
    cset x0, ne
    b 90f
80: mov x0, #0
90: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t cmd_dep(void)
//   x19 DC  x20 is JSON  x21 --blocking-only  x22 --include-closed
FN(cmd_dep)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_ARGV]
    ldr x11, [x9, #CTX_CMD]
    add x10, x10, x11, lsl #3
    ldr x0, [x10, #8]
    cbz x0, 9f
    ADDR x2, dc_cycles
1:  ldrb w9, [x0], #1
    ldrb w10, [x2], #1
    cmp w9, w10
    b.ne 9f
    cbnz w9, 1b
    mov x0, #DC_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x0, dc_options
    mov x1, #1
    add x2, x19, #DC_LINE
    bl SYM(line_options)
    cbnz x0, 9f
    ldr w9, [x19, #(DC_LINE + L_NWORDS)]
    cbnz w9, 9f
    add x0, x19, #DC_LINE
    mov w1, #DO_BLOCKING
    bl SYM(line_value)
    mov x21, x0
    add x0, x19, #DC_LINE
    mov w1, #DO_CLOSED
    bl SYM(line_value)
    mov x22, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x20, x9, #F_JSON
    cbnz x20, 2f
    tst x9, #F_QUIET
    b.ne 9f
    mov x0, #1
    bl SYM(sys_isatty)
    cbnz x0, 9f
2:  add x0, x19, #DC_SETUP
    bl SYM(setup_open)
    cbnz x0, 9f
    add x0, x19, #DC_SETUP
    add x1, x19, #DC_SET
    bl SYM(issue_all)
    cbnz x0, 9f
    ldr x9, [x19, #(DC_SETUP + SU_BAD_PREFIX)]
    cbnz x9, 9f
    add x0, x19, #DC_SET
    bl dc_has_ring
    cbnz x0, 9f
    cbz x20, 4f
    TELL dj_none
    mov x0, x21
    bl dc_truth
    TELL dj_include
    mov x0, x22
    bl dc_truth
    cbnz x22, 3f
    TELL dj_active
    b 8f
3:  TELL dj_archived
    b 8f
4:  TELL dt_no
    cbz x21, 5f
    TELL dt_blocking
5:  TELL dt_none
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_dep)

NOTE_STACK
