// cmd_list.S (arm64): `br list`, as JSON and as plain text (specs/Listing.antt, Sifting.antt, SaidList.antt: S4.8, S4.9, S5.8, S22.1, S23),
// and `br search` with --all and --limit (specs/Search.antt: S1.8, S4.11, S5.11)
#include "asm.h"
#include "layout.h"

// What `list` keeps, zeroed in the arena
#define LS_SETUP 0
#define LS_LINE 128
#define LS_SET 160
#define LS_LISTS 224         // for each slot below LO_LISTS: address of STRs, and how many
#define LS_STATES LS_LISTS
#define LS_KINDS (LS_LISTS + 16)
#define LS_LABELS (LS_LISTS + 32)
#define LS_ANY (LS_LISTS + 48)
#define LS_NOT (LS_LISTS + 64)
#define LS_IDS (LS_LISTS + 80)
#define LS_ASSIGNEE 320      // STR, address 0 if nobody asked
#define LS_LIMIT 336         // u64
#define LS_OFFSET 344
#define LS_FLAGS 352         // u32, LF_*
#define LS_PRIOS 356         // u32: a bit for each priority that is asked for
#define LS_KEYS 360          // KEY *, and how many
#define LS_TIES_OUT 376      // u32 for each issue: how many it waits for or belongs to
#define LS_TIES_IN 384       // and how many others say so of it
#define LS_MARKS 392         // `search`: a byte for each issue, 1 if the text is in it. 0 for `list`
#define LS_ASKED 400         // STR: the text without white space at its ends
#define LS_PART 416          // STR: that in small letters
#define LS_SIZE 432

#define LF_ALL 1
#define LF_UNASSIGNED 2
#define LF_REVERSE 4
#define LF_ASKS_ALL 8        // --status all
#define LF_CLIENT 16         // a filter that `br` applies itself, which hides what is deferred
#define LF_DEFERRED 32       // --status deferred
#define LF_CREATED 64        // --sort
#define LF_UPDATED 128

#define LO_STATUS 0
#define LO_TYPE 1
#define LO_LABEL 2
#define LO_LABEL_ANY 3
#define LO_NOT_LABEL 4
#define LO_ID 5
#define LO_LISTS 6           // from here on, one value each
#define LO_PRIORITY 6
#define LO_ASSIGNEE 7
#define LO_UNASSIGNED 8
#define LO_ALL 9
#define LO_LIMIT 10
#define LO_OFFSET 11
#define LO_SORT 12
#define LO_REVERSE 13
#define LO_MIN 14
#define LO_MAX 15
#define LO_FORMAT 16

.macro NAMES
    TAKES "--status", LO_STATUS, 1
    TAKES "-s", LO_STATUS, 1
    TAKES "--type", LO_TYPE, 1
    TAKES "-t", LO_TYPE, 1
    TAKES "--label", LO_LABEL, 1
    TAKES "-l", LO_LABEL, 1
    TAKES "--label-any", LO_LABEL_ANY, 1
    TAKES "--exclude-label", LO_NOT_LABEL, 1
    TAKES "--id", LO_ID, 1
    TAKES "--priority", LO_PRIORITY, 1
    TAKES "-p", LO_PRIORITY, 1
    TAKES "--assignee", LO_ASSIGNEE, 1
    TAKES "--unassigned", LO_UNASSIGNED, 0
    TAKES "--all", LO_ALL, 0
    TAKES "-a", LO_ALL, 0
    TAKES "--limit", LO_LIMIT, 1
    TAKES "--offset", LO_OFFSET, 1
    TAKES "--sort", LO_SORT, 1
    TAKES "--reverse", LO_REVERSE, 0
    TAKES "-r", LO_REVERSE, 0
    TAKES "--priority-min", LO_MIN, 1
    TAKES "--priority-max", LO_MAX, 1
    TAKES "--format", LO_FORMAT, 1
.endm

RODATA
.macro TAKES name, slot, value
    .p2align 4
    .asciz "\name"
.endm
.p2align 4
ls_names: NAMES                     // each in 16 bytes
.p2align 4
ls_states:                          // what `br` knows as a status, each in 16 bytes
.irp word, open, in_progress, blocked, deferred, draft, closed, tombstone, pinned
    .p2align 4
    .asciz "\word"
.endr
    .p2align 4
ls_states_end:
ls_all:         .asciz "all"
ls_inprogress:  .asciz "inprogress"
ls_in_progress: .ascii "in_progress"
ls_deferred:    .asciz "deferred"
ls_tombstone:   .asciz "tombstone"
ls_priority:    .asciz "priority"
ls_created:     .asciz "created"
ls_created_at:  .asciz "created_at"
ls_updated:     .asciz "updated"
ls_updated_at:  .asciz "updated_at"
ls_external:    .ascii "external:"
TEXT_LIT lj_open,      "{\"issues\":["
TEXT_LIT lj_comma,     ","
TEXT_LIT lj_out,       ",\"dependency_count\":"
TEXT_LIT lj_in,        ",\"dependent_count\":"
TEXT_LIT lj_brace,     "}"
TEXT_LIT lj_total,     "],\"total\":"
TEXT_LIT lj_limit,     ",\"limit\":"
TEXT_LIT lj_offset,    ",\"offset\":"
TEXT_LIT lj_more,      ",\"has_more\":true}\n"
TEXT_LIT lj_no_more,   ",\"has_more\":false}\n"
TEXT_LIT lt_space,     " "
TEXT_LIT lt_priority,  " [\xe2\x97\x8f P"
TEXT_LIT lt_type,      "] ["
TEXT_LIT lt_title,     "] - "
TEXT_LIT lt_line,      "\n"
TEXT_LIT lt_cut_1,     "[note] Output truncated to "
TEXT_LIT lt_cut_2,     " issues. Use --limit 0 for all results.\n"
TEXT_LIT lt_left_1,    "[note] Showing "
TEXT_LIT lt_left_2,    " of "
TEXT_LIT lj_hidden,    "],\"hidden_closed_count\":"
TEXT_LIT lf_found,     "Found "
TEXT_LIT lf_showing,   "Showing "
TEXT_LIT lf_matching,  " issue(s) matching '"
TEXT_LIT lf_quote,     "'\n"
TEXT_LIT lf_note,      "note: "
TEXT_LIT lf_closed,    " closed match(es) hidden; rerun with --all to include them\n"
TEXT_LIT lf_more_1,    "note: showing "
TEXT_LIT lf_more_2,    " search result(s) from offset 0; more matches exist. Use --limit 0 for all results (current limit: "
TEXT_LIT lf_more_3,    ")\n"
ls_n_all:       .asciz "--all"
ls_n_a:         .asciz "-a"
ls_n_limit:     .asciz "--limit"
ls_n_format:    .asciz "--format"
ls_closed:      .asciz "closed"

DATA
.purgem TAKES
.set ls_at, 0
.macro TAKES name, slot, value
    .quad ls_names + ls_at
    .long \value, \slot
    .set ls_at, ls_at + 16
.endm
.p2align 3
ls_options:
    NAMES
    .quad 0, 0
ls_search_options:
    .quad ls_n_all
    .long 0, LO_ALL
    .quad ls_n_a
    .long 0, LO_ALL
    .quad ls_n_limit
    .long 1, LO_LIMIT
    .quad ls_n_format
    .long 1, LO_FORMAT
    .quad 0, 0

TEXT

.macro TELL label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// ls_length(x0 = C string) -> x0. Changes x9 and x10.
ls_length:
    mov x9, x0
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x0, x9, x0
    sub x0, x0, #1
    ret

// ls_is(x0, x1 = a text, x2 = C string) -> x0 = 1 if they are the same. Changes x2, x9 and x10.
ls_is:
1:  ldrb w9, [x2], #1
    cbz x1, 2f
    ldrb w10, [x0], #1
    sub x1, x1, #1
    cmp w9, w10
    b.ne 3f
    cbnz w9, 1b
3:  mov x0, #0
    ret
2:  cmp w9, #0
    cset x0, eq
    ret

// ls_is_one_of(x0, x1 = a text, x2 = STRs, x3 = how many) -> x0 = 1 if it is among them
ls_is_one_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x22, 3f
    ldp x1, x9, [x21], #16
    sub x22, x22, #1
    cmp x9, x20
    b.ne 1b
    mov x0, x19
    mov x2, x20
    bl SYM(k_equal)
    cbz x0, 1b
    mov x0, #1
    b 4f
3:  mov x0, #0
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_word(x0 = C string, x1 = STR *): the word in small letters. It has to be ASCII, and to have no white space, which `br` cuts off in
// some places and not in others. 0 or NOT_MINE
ls_word:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl ls_length
    str x0, [x20, #8]
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [x20]
1:  ldrb w9, [x19], #1
    cbz w9, 2f
    sub w10, w9, #33
    cmp w10, #93
    b.hi 9f
    sub w10, w9, #'A'
    add w11, w9, #32
    cmp w10, #26
    csel w9, w11, w9, lo
    strb w9, [x0], #1
    b 1b
2:  mov x0, #0
    b 3f
9:  mov x0, #NOT_MINE
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ls_read_options(LS *): 0 or NOT_MINE
//   x19 LS  x20 options left  x21 the next  x22 which were there  x23 the slot  x24 its value  x25 flags
ls_read_options:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov w9, #0x1f
    str w9, [x19, #LS_PRIOS]
    mov x25, #0
    ldr w20, [x19, #(LS_LINE + L_NOPTIONS)]
    cbz w20, 90f
    ldr x21, [x19, #(LS_LINE + L_OPTIONS)]
    mov x22, #0
    mov w0, #LO_LISTS               // room for all of them in each list
    mul w0, w0, w20
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    add x9, x19, #LS_LISTS
    mov x10, #LO_LISTS
1:  str x0, [x9], #16
    add x0, x0, x20, lsl #4
    subs x10, x10, #1
    b.ne 1b
2:  ldp x23, x24, [x21], #16
    mov x9, #1
    lsl x9, x9, x23
    tst x22, x9
    orr x22, x22, x9
    cset w10, ne                    // it was there before
    cmp x23, #LO_PRIORITY
    b.hi 10f
    b.eq 20f
    // One more for a list
    add x9, x19, #LS_LISTS
    add x9, x9, x23, lsl #4
    ldp x10, x11, [x9]
    add x12, x11, #1
    str x12, [x9, #8]
    add x1, x10, x11, lsl #4
    cmp x23, #LO_TYPE
    b.ls 5f
    cmp x23, #LO_ID
    b.ne 4f
    orr x25, x25, #LF_CLIENT
4:  str x24, [x1]
    mov x0, x24
    mov x23, x1
    bl ls_length
    str x0, [x23, #8]
    b 80f
5:  mov x0, x24
    mov x24, x1
    bl ls_word
    cbnz x0, 99f
    cbnz x23, 80f                   // --type
    ldp x0, x1, [x24]
    ADDR x2, ls_all
    bl ls_is
    cbz x0, 6f
    orr x25, x25, #LF_ASKS_ALL
6:  ldp x0, x1, [x24]
    ADDR x2, ls_deferred
    bl ls_is
    cbz x0, 7f
    orr x25, x25, #LF_DEFERRED
7:  ldp x0, x1, [x24]
    ADDR x2, ls_inprogress
    bl ls_is
    cbz x0, 80f
    ADDR x9, ls_in_progress
    mov x10, #11
    stp x9, x10, [x24]
    b 80f
10: cbnz w10, 99f                   // twice is an error
    cmp x23, #LO_ASSIGNEE
    b.eq 11f
    cmp x23, #LO_UNASSIGNED
    b.eq 12f
    cmp x23, #LO_ALL
    b.eq 13f
    cmp x23, #LO_LIMIT
    b.eq 14f
    cmp x23, #LO_OFFSET
    b.eq 15f
    cmp x23, #LO_SORT
    b.eq 16f
    cmp x23, #LO_REVERSE
    b.eq 17f
    cmp x23, #LO_MIN
    b.eq 18f
    cmp x23, #LO_MAX
    b.eq 19f
    ldrb w9, [x24]                  // --format json, or text
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_FLAGS]
    cmp w9, #'t'
    b.ne 80f
    tst x10, #F_JSON
    b.eq 80f
    b 99f
11: ldrb w9, [x24]
    cbz w9, 99f
    mov x0, x24
    bl ls_length
    stp x24, x0, [x19, #LS_ASSIGNEE]
    b 80f
12: orr x25, x25, #LF_UNASSIGNED
    b 80f
13: orr x25, x25, #LF_ALL
    b 80f
14: add x1, x19, #LS_LIMIT
    b 151f
15: add x1, x19, #LS_OFFSET
151:
    mov x23, x1
    mov x0, x24
    bl SYM(natural_read)
    cbnz x0, 99f
    ldr x9, [x23]
    lsr x9, x9, #62                 // `br` hands it to SQLite as i64
    cbnz x9, 99f
    b 80f
16: mov x0, x24
    bl ls_length
    mov x23, x0
    mov x1, x23
    mov x0, x24
    ADDR x2, ls_priority
    bl ls_is
    cbnz x0, 80f
    mov x0, x24
    mov x1, x23
    ADDR x2, ls_created
    bl ls_is
    cbnz x0, 161f
    mov x0, x24
    mov x1, x23
    ADDR x2, ls_created_at
    bl ls_is
    cbnz x0, 161f
    mov x0, x24
    mov x1, x23
    ADDR x2, ls_updated
    bl ls_is
    cbnz x0, 162f
    mov x0, x24
    mov x1, x23
    ADDR x2, ls_updated_at
    bl ls_is
    cbz x0, 99f                     // by title: not here
162:
    orr x25, x25, #LF_UPDATED
    b 80f
161:
    orr x25, x25, #LF_CREATED
    b 80f
17: orr x25, x25, #LF_REVERSE
    b 80f
18: mov w10, #-1                    // from that priority on
    b 191f
19: mov w10, #0
191:
    ldrb w9, [x24]
    ldrb w11, [x24, #1]
    cbnz w11, 99f
    sub w9, w9, #'0'
    cmp w9, #4
    b.hi 99f
    mov w11, #1
    lsl w11, w11, w9
    sub w12, w11, #1                // the lower ones
    orr w13, w11, w12               // and with it
    mvn w12, w12
    cmp w10, #0
    csel w12, w12, w13, ne
    orr x25, x25, #LF_CLIENT
    // The two of these and --priority all have to agree
    ldr w9, [x19, #LS_PRIOS]
    tst x22, #(1 << LO_PRIORITY)
    b.ne 99f
    and w9, w9, w12
    str w9, [x19, #LS_PRIOS]
    b 80f
20: cbnz w10, 21f
    tst x22, #((1 << LO_MIN) | (1 << LO_MAX))
    b.ne 99f
    str wzr, [x19, #LS_PRIOS]
21: ldrb w9, [x24]
    cmp w9, #'-'
    b.eq 99f
    mov x0, x24
    add x1, x19, #LS_PRIOS
    bl SYM(priorities_read)
    cbnz x0, 99f
80: subs w20, w20, #1
    b.ne 2b
    and x9, x22, #((1 << LO_ASSIGNEE) | (1 << LO_UNASSIGNED))
    cmp x9, #((1 << LO_ASSIGNEE) | (1 << LO_UNASSIGNED))
    b.eq 99f
90: str w25, [x19, #LS_FLAGS]
    mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_are_states(LS *): 0 if every status that is asked for is one that `br` knows, or that some issue has (S4.8.3), else NOT_MINE
ls_are_states:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #LS_STATES]
1:  cbz x21, 8f
    ADDR x22, ls_states
    ADDR x23, ls_states_end
2:  ldp x0, x1, [x20]
    mov x2, x22
    bl ls_is
    cbnz x0, 7f
    add x22, x22, #16
    cmp x22, x23
    b.lo 2b
    ldr x22, [x19, #(LS_SET + S_ISSUES)]
    ldr x23, [x19, #(LS_SET + S_COUNT)]
3:  cbz x23, 9f
    add x0, x22, #I_STATUS
    ldp x0, x1, [x0]
    mov x2, x20
    mov x3, #1
    bl ls_is_one_of
    cbnz x0, 7f
    add x22, x22, #ISSUE_SIZE
    sub x23, x23, #1
    b 3b
7:  add x20, x20, #16
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_is_shown(x0 = LS *, x1 = ISSUE *) -> x0 = 1 if it is asked for
ls_is_shown:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr w21, [x19, #LS_FLAGS]
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 9f
    // The status (S23.1)
    ldr x10, [x19, #(LS_STATES + 8)]
    cbz x10, 1f
    tst w21, #LF_ASKS_ALL
    b.ne 2f
    ldp x0, x1, [x20, #I_STATUS]
    ldp x2, x3, [x19, #LS_STATES]
    bl ls_is_one_of
    cbz x0, 9f
    b 3f
1:  tst w21, #LF_ALL
    b.ne 2f
    tst w9, #IB_TERMINAL
    b.ne 9f
    b 3f
2:  tst w9, #IB_TERMINAL
    b.eq 3f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_tombstone
    bl ls_is
    cbnz x0, 9f
3:  tst w21, #LF_CLIENT
    b.eq 4f
    tst w21, #LF_ALL
    b.ne 4f
    tst w21, #LF_DEFERRED
    b.ne 4f
    ldr x10, [x19, #(LS_STATES + 8)]
    cbz x10, 4f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_deferred
    bl ls_is
    cbnz x0, 9f
4:  ldr w9, [x20, #I_PRIORITY]
    ldr w10, [x19, #LS_PRIOS]
    lsr w10, w10, w9
    tbz w10, #0, 9f
    ldp x2, x3, [x19, #LS_KINDS]
    cbz x3, 5f
    ldp x0, x1, [x20, #I_TYPE]
    bl ls_is_one_of
    cbz x0, 9f
5:  tst w21, #LF_UNASSIGNED
    b.eq 51f
    ldr x9, [x20, #(I_ASSIGNEE + 8)]
    cbnz x9, 9f
51: ldr x9, [x19, #LS_ASSIGNEE]
    cbz x9, 52f
    ldr x9, [x20, #I_RAW]
    tst x9, #(1 << (I_ASSIGNEE / 16))
    b.ne 8f                         // still with its escapes
    ldp x0, x1, [x20, #I_ASSIGNEE]
    add x2, x19, #LS_ASSIGNEE
    mov x3, #1
    bl ls_is_one_of
    cbz x0, 9f
52: ldp x2, x3, [x19, #LS_IDS]
    cbz x3, 6f
    ldp x0, x1, [x20, #I_ID]
    bl ls_is_one_of
    cbz x0, 9f
6:  ldp x22, x23, [x19, #LS_LABELS] // all of these
61: cbz x23, 62f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 9f
    b 61b
62: ldp x22, x23, [x19, #LS_ANY]    // one of these
    cbz x23, 64f
63: cbz x23, 9f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 63b
64: ldp x22, x23, [x19, #LS_NOT]    // and none of these
65: cbz x23, 7f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 65b
    b 9f
7:  mov x0, #1
    b 10f
8:  mov x0, #NOT_MINE
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_choose(LS *): the keys of the issues that are asked for, in order. 0 or NOT_MINE
ls_choose:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr x20, [x19, #(LS_SET + S_ISSUES)]
    ldr x21, [x19, #(LS_SET + S_COUNT)]
    lsl x0, x21, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x19, #LS_KEYS]
    mov x22, x0                     // the next key
    mov x23, #0                     // the issue's index
    ldr w24, [x19, #LS_FLAGS]
1:  cmp x23, x21
    b.hs 5f
    ldr x9, [x19, #LS_MARKS]
    cbz x9, 11f
    ldrb w9, [x9, x23]
    cbz w9, 4f
11: mov x0, x19
    mov x1, x20
    bl ls_is_shown
    tbnz x0, #63, 9f
    cbz x0, 4f
    ldr x9, [x20, #I_CREATED_SEC]
    ldr w10, [x20, #I_CREATED_NS]
    tst w24, #LF_UPDATED
    b.eq 2f
    ldr x9, [x20, #I_UPDATED_SEC]
    ldr w10, [x20, #I_UPDATED_NS]
2:  mov x11, #0x8000000000          // 2^39: no date is before it, or 2^40 behind it
    add x9, x9, x11
    ldr w12, [x20, #I_PRIORITY]
    mov x13, #0xffffffffff
    tst w24, #LF_REVERSE
    b.ne 3f
    eor x9, x9, x13                 // the newest first
    mvn w10, w10
    b 31f
3:  mov w14, #255
    sub w12, w14, w12
31: tst w24, #(LF_CREATED | LF_UPDATED)
    csel w12, wzr, w12, ne
    orr x9, x9, x12, lsl #40
    str x9, [x22]
    stp w10, w23, [x22, #K_LOW]
    add x22, x22, #16
4:  add x23, x23, #1
    add x20, x20, #ISSUE_SIZE
    b 1b
5:  ldr x0, [x19, #LS_KEYS]
    sub x1, x22, x0
    lsr x1, x1, #4
    str x1, [x19, #(LS_KEYS + 8)]
    ldr x2, [x19, #(LS_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    str x0, [x19, #LS_KEYS]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_count_ties(LS *): for each issue, its links to issues that there are or that lead outside, and the links of others to it (S4.9)
ls_count_ties:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldr x20, [x19, #(LS_SET + S_ISSUES)]
    ldr x21, [x19, #(LS_SET + S_COUNT)]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x0, x21, lsl #2
    stp x22, x23, [x19, #LS_TIES_OUT]
    mov x26, x22                    // this issue's count
1:  cbz x21, 9f
    ldr x24, [x20, #I_DEPS]
    ldr w25, [x20, #I_NDEPS]
2:  cbz w25, 5f
    add x0, x19, #LS_SET
    ldp x1, x2, [x24, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 3f
    ldr w9, [x23, x0, lsl #2]
    add w9, w9, #1
    str w9, [x23, x0, lsl #2]
    b 4f
3:  ldp x0, x9, [x24, #D_TARGET]
    cmp x9, #9
    b.lo 41f
    ADDR x1, ls_external
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 41f
4:  ldr w9, [x26]
    add w9, w9, #1
    str w9, [x26]
41: add x24, x24, #DEP_SIZE
    sub w25, w25, #1
    b 2b
5:  add x20, x20, #ISSUE_SIZE
    add x26, x26, #4
    sub x21, x21, #1
    b 1b
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_text_row(x0 = ISSUE *): "○ ID [● P2] [task] - TITLE". 0 or NOT_MINE
ls_text_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #I_STATUS]
    bl SYM(out_status_icon)
    TELL lt_space
    ldp x0, x1, [x19, #I_ID]
    bl SYM(out_bytes)
    TELL lt_priority
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    TELL lt_type
    ldp x0, x1, [x19, #I_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_title
    mov x0, x19
    mov x1, #I_TITLE
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t cmd_list(void)
//   x19 LS  x20 the next key  x21 how many are printed  x22 how many are left behind the offset  x23 is JSON  x24 is quiet
FN(cmd_list)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x0, #LS_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x0, ls_options
    mov x1, #0
    add x2, x19, #LS_LINE
    bl SYM(line_options)
    cbnz x0, 99f
    ldr w9, [x19, #(LS_LINE + L_NWORDS)]
    cbnz w9, 99f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x23, x9, #F_JSON
    and x24, x9, #F_QUIET
    orr x10, x23, x24
    cbnz x10, 1f
    mov x0, #1
    bl SYM(sys_isatty)
    cbnz x0, 99f
1:  mov x0, x19
    bl ls_read_options
    cbnz x0, 99f
    add x0, x19, #LS_SETUP
    bl SYM(setup_open)
    cbnz x0, 99f
    add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    bl SYM(issue_all)
    cbnz x0, 99f
    cbnz x23, 2f                    // the prefix is only looked at for text
    ldr x9, [x19, #(LS_SETUP + SU_BAD_PREFIX)]
    cbnz x9, 99f
2:  ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_ASKS_ALL
    b.ne 3f
    mov x0, x19
    bl ls_are_states
    cbnz x0, 99f
3:  mov x0, x19
    bl ls_choose
    cbnz x0, 99f
    ldp x20, x22, [x19, #LS_KEYS]
    ldr x9, [x19, #LS_OFFSET]
    cmp x9, x22
    csel x9, x9, x22, lo
    add x20, x20, x9, lsl #4
    sub x22, x22, x9
    ldr x9, [x19, #LS_LIMIT]
    cmp x9, #0
    csel x21, x9, x22, ne
    cmp x21, x22
    csel x21, x21, x22, lo
    mov x25, x21
    cbnz x23, 20f
    // Text
    cbnz x24, 90f
11: cbz x25, 12f
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    bl ls_text_row
    cbnz x0, 99f
    add x20, x20, #16
    sub x25, x25, #1
    b 11b
12: cmp x21, x22
    b.eq 90f
    mov x0, x19                     // the limit cut it
    mov x1, x22
    bl ls_note
    b 90f
    // JSON
20: mov x0, x19
    bl ls_count_ties
    TELL lj_open
    mov x0, x19
    mov x1, x20
    mov x2, x25
    bl ls_json_rows
    cbnz x0, 99f
    TELL lj_total
    ldr x0, [x19, #(LS_KEYS + 8)]
    bl SYM(out_u64)
    TELL lj_limit
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lj_offset
    ldr x0, [x19, #LS_OFFSET]
    bl SYM(out_u64)
    cmp x21, x22
    b.eq 26f
    TELL lj_more
    b 90f
26: TELL lj_no_more
90: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_list)

// ls_json_rows(x0 = LS *, x1 = KEY *, x2 = how many): the issues with their two counts, and commas between them. 0 or NOT_MINE
ls_json_rows:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 8f
1:  ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    bl SYM(out_fields)
    cbnz x0, 9f
    TELL lj_out
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #LS_TIES_OUT]
    ldr w0, [x10, x9, lsl #2]
    bl SYM(out_u64)
    TELL lj_in
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #LS_TIES_IN]
    ldr w0, [x10, x9, lsl #2]
    bl SYM(out_u64)
    TELL lj_brace
    add x20, x20, #16
    subs x21, x21, #1
    b.eq 8f
    TELL lj_comma
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_is_white(w9 = a byte): w10 = 0 if it is white space of ASCII, 9 to 13 or 32, else 1.
ls_is_white:
    sub w10, w9, #9
    cmp w10, #4
    b.ls 1f
    cmp w9, #32
    cset w10, ne
    ret
1:  mov w10, #0
    ret

// ls_ask(LS *, const char *text): LS_ASKED and LS_PART. 0, or NOT_MINE for a text that is empty or not all ASCII
ls_ask:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl ls_length
    mov x21, x0
1:  cbz x21, 9f
    ldrb w9, [x20]
    bl ls_is_white
    cbnz w10, 2f
    add x20, x20, #1
    sub x21, x21, #1
    b 1b
2:  add x9, x20, x21                // the first one isn't white, so this ends
    ldurb w9, [x9, #-1]
    bl ls_is_white
    cbnz w10, 3f
    sub x21, x21, #1
    b 2b
3:  stp x20, x21, [x19, #LS_ASKED]
    mov x0, x20
    mov x1, x21
    bl SYM(k_ascii)
    cmp x0, x21
    b.ne 9f
    mov x0, x21
    bl SYM(arena_alloc)
    stp x0, x21, [x19, #LS_PART]
4:  ldrb w9, [x20], #1
    sub w10, w9, #'A'
    add w11, w9, #32
    cmp w10, #26
    csel w9, w11, w9, lo
    strb w9, [x0], #1
    subs x21, x21, #1
    b.ne 4b
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_mark(LS *) -> x0 = 0 or NOT_MINE, x1 = how many closed issues have the text: LS_MARKS (S4.11)
//   x20 the issue  x21 how many are left  x22 its mark  x23 the field  x24 closed ones
ls_mark:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #(LS_SET + S_ISSUES)]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0
    str x22, [x19, #LS_MARKS]
    mov x24, #0
    add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    add x2, x19, #LS_PART
    mov x3, x22
    bl SYM(issue_said)
    cbnz x0, 9f
1:  cbz x21, 8f
    ldrb w9, [x22]
    cbnz w9, 5f
    ldp x0, x1, [x20, #I_ID]
    ldp x2, x3, [x19, #LS_PART]
    bl SYM(k_has)
    cbnz x0, 4f
    mov x23, #I_TITLE
2:  mov x0, x20
    mov x1, x23
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x19, #LS_PART]
    bl SYM(k_has)
    cbnz x0, 4f
    cmp x23, #I_DESCRIPTION
    b.eq 6f
    mov x23, #I_DESCRIPTION
    b 2b
4:  strb w0, [x22]
5:  ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 6f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_closed
    bl ls_is
    add x24, x24, x0
6:  add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
    mov x1, x24
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t cmd_search(void)
//   x19 LS  x20 the next key  x21 how many are printed  x22 closed ones that aren't shown  x23 is JSON  x24 is quiet  x25 how many are left
//   x26 the limit cuts some off
FN(cmd_search)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x0, #LS_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x0, ls_search_options
    mov x1, #0
    add x2, x19, #LS_LINE
    bl SYM(line_options)
    cbnz x0, 99f
    ldr w9, [x19, #(LS_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne 99f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x23, x9, #F_JSON
    and x24, x9, #F_QUIET
    orr x10, x23, x24
    cbnz x10, 1f
    mov x0, #1
    bl SYM(sys_isatty)
    cbnz x0, 99f
1:  mov x9, #50
    str x9, [x19, #LS_LIMIT]
    mov x0, x19
    bl ls_read_options
    cbnz x0, 99f
    mov x0, x19
    ldr x1, [x19, #(LS_LINE + L_WORDS)]
    ldr x1, [x1]
    bl ls_ask
    cbnz x0, 99f
    add x0, x19, #LS_SETUP
    bl SYM(setup_open)
    cbnz x0, 99f
    add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    bl SYM(issue_all)
    cbnz x0, 99f
    cbnz x23, 2f                    // the prefix is only looked at for text
    ldr x9, [x19, #(LS_SETUP + SU_BAD_PREFIX)]
    cbnz x9, 99f
2:  mov x0, x19
    bl ls_mark
    cbnz x0, 99f
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_ALL
    csel x22, x1, xzr, eq
    mov x0, x19
    bl ls_choose
    cbnz x0, 99f
    ldp x20, x21, [x19, #LS_KEYS]
    mov w26, #0
    ldr x9, [x19, #LS_LIMIT]
    cbz x9, 3f
    cmp x9, x21
    cset w26, lo
    csel x21, x9, x21, lo
3:  cbnz x23, 20f
    cbnz x24, 90f
    // Text
    cbnz w26, 10f
    TELL lf_found
    b 11f
10: TELL lf_showing
11: mov x0, x21
    bl SYM(out_u64)
    TELL lf_matching
    ldp x0, x1, [x19, #LS_ASKED]
    mov x2, #0
    bl SYM(out_clean)
    TELL lf_quote
    mov x25, x21
12: cbz x25, 13f
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    bl ls_text_row
    cbnz x0, 99f
    add x20, x20, #16
    sub x25, x25, #1
    b 12b
13: cbz x22, 14f
    TELL lf_note
    mov x0, x22
    bl SYM(out_u64)
    TELL lf_closed
14: cbz w26, 90f
    TELL lf_more_1
    mov x0, x21
    bl SYM(out_u64)
    TELL lf_more_2
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lf_more_3
    b 90f
    // JSON
20: mov x0, x19
    bl ls_count_ties
    TELL lj_open
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl ls_json_rows
    cbnz x0, 99f
    TELL lj_hidden
    mov x0, x22
    bl SYM(out_u64)
    TELL lj_limit
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lj_offset
    mov x0, #0
    bl SYM(out_u64)
    cbz w26, 26f
    TELL lj_more
    b 90f
26: TELL lj_no_more
90: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_search)

// ls_note(LS *, uint64_t left): what `br` says on standard error where the limit cut the text
ls_note:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldr x9, [x21, #CTX_OUT_LEN]     // it is written behind the answer, and then taken off
    str x9, [sp, #40]
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_CLIENT
    b.ne 1f
    TELL lt_cut_1
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    b 2f
1:  TELL lt_left_1
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lt_left_2
    mov x0, x20
    bl SYM(out_u64)
2:  TELL lt_cut_2
    ldr x0, [sp, #40]
    bl SYM(out_as_note)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

NOTE_STACK
