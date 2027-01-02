// toon.S (arm64): a finished JSON answer as TOON (S36: tru 0.2.5 with an indent of 2, ",", and safe key folding), and the line of --stats.
// The answer is read into a tree of nodes once, and written behind itself. The names in quotes are those of specs/Toon.antt.
#include "asm.h"
#include "layout.h"
#include "line.h"

// A value. In an object it has a key
#define N_KEY 0                     // STR, without escapes
#define N_VALUE 16                  // a text or number: its address. An array or object: its first child, or 0
#define N_LENGTH 24                 // a text or number: its length. An array or object: how many children
#define N_NEXT 32
#define N_KIND 40                   // u32
#define N_SIZE 48
#define IS_NULL 0
#define IS_TRUE 1
#define IS_FALSE 2
#define IS_NUMBER 3
#define IS_TEXT 4                   // up to here: "is_prim"
#define IS_ARRAY 5
#define IS_OBJECT 6

// How tn_array writes
#define AS_ITEM 1                   // with "- "
#define NO_TABLE 2                  // no table, even where one would fit

RODATA
TEXT_LIT tn_null, "null"
TEXT_LIT tn_true, "true"
TEXT_LIT tn_false, "false"
TEXT_LIT tn_dash, "- "
TEXT_LIT tn_dash_only, "-\n"
TEXT_LIT tn_colon, ": "
TEXT_LIT tn_colon_line, ":\n"
TEXT_LIT tn_point, "0."
TEXT_LIT tn_2_to_64, "18446744073709552000"
TEXT_LIT tn_issues, "issues"
TEXT_LIT tn_labels, "labels"
TEXT_LIT tn_issues_head, "issues["
TEXT_LIT tn_labels_head, "    labels["
TEXT_LIT tn_head_line, "]:\n"
TEXT_LIT tn_head_space, "]: "
TEXT_LIT tn_first_field, "  - "
TEXT_LIT tn_field, "    "
TEXT_LIT tn_stats_1, "[stats] JSON: "
TEXT_LIT tn_stats_2, " chars, TOON: "
TEXT_LIT tn_stats_3, " chars ("
TEXT_LIT tn_stats_4, "% savings)\n"
tn_spaces: .ascii "                                                                "
tn_zeros: .ascii "0000000000000000000000000000000000000000000000000000000000000000"
tn_hex: .ascii "0123456789abcdef"
// "is_skipped_list_field", each ends with 0
tn_skipped: .asciz "prerequisites"
    .asciz "agent_context"
    .asciz "bypassed_policy"
    .asciz "bypass_reason"
    .asciz "policy_gates_fired"
    .asciz "content_hash"
    .byte 0

TEXT

.macro PUT name
    ADDR x0, \name
    mov x1, #\name\()_len
    bl SYM(out_bytes)
.endm

// tn_char(w0): one byte
tn_char:
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_OUT_PTR]
    ldr x12, [x9, #CTX_OUT_CAP]
    cmp x11, x12
    b.hs 1f
    strb w0, [x10, x11]
    add x11, x11, #1
    str x11, [x9, #CTX_OUT_LEN]
    ret
1:  mov x0, #70                     // as out_bytes does
    b SYM(sys_exit)

// tn_many(x0 = a text of 64 equal bytes, x1 = how many of them)
tn_many:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    cmp x20, #64
    mov x9, #64
    csel x1, x20, x9, lo
    sub x20, x20, x1
    mov x0, x19
    bl SYM(out_bytes)
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_indent(x0 = depth)
tn_indent:
    lsl x1, x0, #1
    ADDR x0, tn_spaces
    b tn_many

// ---- Reading the JSON

// tn_space(x0 = p, x1 = end): the next byte that is no white space, or 0 at the end
tn_space:
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0]
    cmp w9, #32
    b.hi 3f
    add x0, x0, #1
    b 1b
2:  mov x0, #0
3:  ret

// tn_text_end(x0 = behind the first quote, x1 = end): the closing quote, or 0
tn_text_end:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cmp x19, x20
    b.hs 3f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_plain)
    add x19, x19, x0
    cmp x19, x20
    b.hs 3f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #'\\'
    cset x10, eq
    add x19, x19, x10
    add x19, x19, #1
    b 1b
2:  mov x0, x19
    b 4f
3:  mov x0, #0
4:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_clean(x0 = STR *): "sanitized", in place of the text: control characters but \t and \n as Rust's escapes
tn_clean:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x9, x10, [x0]
    add x10, x9, x10                // end
    mov w12, #0                     // the byte before
1:  cmp x9, x10
    b.hs 9f                         // nothing to change
    ldrb w11, [x9], #1
    cmp w11, #127
    b.eq 3f
    cmp w11, #32
    b.lo 2f
    cmp w12, #194
    mov w12, w11
    b.ne 1b
    cmp w11, #159
    b.hi 1b
    b 3f                            // 128 to 159 behind 194: a control character too
2:  mov w12, w11
    cmp w11, #9
    b.eq 1b
    cmp w11, #10
    b.eq 1b
3:  ldr x9, [x19, #8]
    add x0, x9, x9, lsl #1
    lsl x0, x0, #1
    add x0, x0, #16                 // a byte becomes 6 at most
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    add x10, x9, x10
    mov x1, x0                      // where to write
    ADDR x14, tn_hex
    str x0, [x19]
4:  cmp x9, x10
    b.hs 8f
    ldrb w11, [x9], #1
    cmp w11, #127
    b.eq 6f
    cmp w11, #32
    b.lo 5f
    cmp w11, #194
    b.ne 7f
    cmp x9, x10
    b.hs 7f
    ldrb w12, [x9]
    cmp w12, #159
    b.hi 7f
    mov w11, w12
    add x9, x9, #1
    b 6f
5:  cmp w11, #9
    b.eq 7f
    cmp w11, #10
    b.eq 7f
    cmp w11, #13
    b.ne 6f
    mov w12, #'\\'
    strb w12, [x1], #1
    mov w11, #'r'
    b 7f
6:  mov w12, #'\\'
    strb w12, [x1], #1
    mov w12, #'u'
    strb w12, [x1], #1
    mov w12, #'{'
    strb w12, [x1], #1
    lsr w12, w11, #4
    cbz w12, 61f
    ldrb w12, [x14, x12]
    strb w12, [x1], #1
61: and w12, w11, #15
    ldrb w12, [x14, x12]
    strb w12, [x1], #1
    mov w11, #'}'
7:  strb w11, [x1], #1
    b 4b
8:  ldr x9, [x19]
    sub x1, x1, x9
    str x1, [x19, #8]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_value(x0 = p, x1 = end, x2 = the node to fill): what follows it, or 0 if it is no JSON
tn_value:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x20, x1
    mov x21, x2
    bl tn_space
    cbz x0, 90f
    mov x19, x0
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq 20f
    cmp w9, #'{'
    b.eq 30f
    cmp w9, #'['
    b.eq 31f
    mov w10, #IS_TRUE
    mov x11, #4
    cmp w9, #'t'
    b.eq 10f
    mov w10, #IS_FALSE
    mov x11, #5
    cmp w9, #'f'
    b.eq 10f
    mov w10, #IS_NULL
    mov x11, #4
    cmp w9, #'n'
    b.eq 10f
    // a number: up to what can't be in one
    mov x11, x19
1:  cmp x11, x20
    b.hs 2f
    ldrb w9, [x11]
    cmp w9, #','
    b.eq 2f
    cmp w9, #'+'
    b.lo 2f                         // white space, and what is no number
    cmp w9, #']'
    b.eq 2f
    cmp w9, #'}'
    b.eq 2f
    add x11, x11, #1
    b 1b
2:  subs x10, x11, x19
    b.eq 90f
    stp x19, x10, [x21, #N_VALUE]
    mov w9, #IS_NUMBER
    str w9, [x21, #N_KIND]
    mov x0, x11
    b 99f
10: str w10, [x21, #N_KIND]
    add x0, x19, x11
    cmp x0, x20
    b.hi 90f
    b 99f
20: add x0, x19, #1
    mov x1, x20
    bl tn_text_end
    cbz x0, 90f
    mov x22, x0
    add x0, x19, #1
    sub x1, x22, x0
    add x2, x21, #N_VALUE
    bl SYM(json_unescape)
    cbnz x0, 90f
    mov w9, #IS_TEXT
    str w9, [x21, #N_KIND]
    add x0, x21, #N_VALUE
    bl tn_clean
    add x0, x22, #1
    b 99f
30: mov w10, #IS_OBJECT
    b 32f
31: mov w10, #IS_ARRAY
32: str w10, [x21, #N_KIND]
    add x19, x19, #1
    add x23, x21, #N_VALUE          // where the next child's address goes
    mov x24, #0                     // how many
33: mov x0, x19
    mov x1, x20
    bl tn_space
    cbz x0, 90f
    mov x19, x0
    ldrb w9, [x19]
    cmp w9, #']'
    b.eq 40f
    cmp w9, #'}'
    b.eq 40f
    cmp w9, #','
    b.ne 34f
    add x19, x19, #1
    b 33b
34: mov x0, #N_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    ldr w9, [x21, #N_KIND]
    cmp w9, #IS_OBJECT
    b.ne 35f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.ne 90f
    add x0, x19, #1
    mov x1, x20
    bl tn_text_end
    cbz x0, 90f
    str x0, [sp, #64]
    add x9, x19, #1
    sub x1, x0, x9
    mov x0, x9
    add x2, x22, #N_KEY
    bl SYM(json_unescape)
    cbnz x0, 90f
    add x0, x22, #N_KEY
    bl tn_clean
    ldr x0, [sp, #64]
    add x0, x0, #1
    mov x1, x20
    bl tn_space
    cbz x0, 90f
    ldrb w9, [x0]
    cmp w9, #':'
    b.ne 90f
    add x19, x0, #1
35: mov x0, x19
    mov x1, x20
    mov x2, x22
    bl tn_value
    cbz x0, 99f
    mov x19, x0
    str x22, [x23]
    add x23, x22, #N_NEXT
    add x24, x24, #1
    b 33b
40: str x24, [x21, #N_LENGTH]
    add x0, x19, #1
    b 99f
90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- Texts and keys

// tn_quoted(x0 = p, x1 = n, x2 = STR * for it): in quotes, "toon_escaped"
tn_quoted:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    lsl x0, x1, #1
    add x0, x0, #2
    bl SYM(arena_alloc)
    str x0, [x21]
    mov w9, #'"'
    strb w9, [x0], #1
1:  cmp x19, x20
    b.hs 4f
    ldrb w9, [x19], #1
    cmp w9, #'\\'
    b.eq 2f
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #13
    b.hi 3f
    mov w10, #'n'
    cmp w9, #10
    b.eq 11f
    mov w10, #'r'
    cmp w9, #13
    b.eq 11f
    mov w10, #'t'
    cmp w9, #9
    b.ne 3f
11: mov w9, w10
2:  mov w10, #'\\'
    strb w10, [x0], #1
3:  strb w9, [x0], #1
    b 1b
4:  mov w9, #'"'
    strb w9, [x0], #1
    ldr x9, [x21]
    sub x0, x0, x9
    str x0, [x21, #8]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tn_number_like(x0 = p, x1 = n, x2 = short zero): 1 if it looks like a number. With x2 anything that begins with 0 and a digit does.
// The caller knows that it doesn't begin with "-"
tn_number_like:
    add x1, x0, x1
    cbz x2, 1f
    sub x9, x1, x0
    cmp x9, #2
    b.lo 1f
    ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 1f
    ldrb w9, [x0, #1]
    sub w9, w9, #'0'
    cmp w9, #9
    b.ls 8f
1:  mov x10, #0                     // digits in this part
2:  cmp x0, x1
    b.hs 7f
    ldrb w9, [x0], #1
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi 3f
    mov x10, #1
    b 2b
3:  cbz x10, 9f                     // each part needs a digit
    cmp w9, #'.'
    b.ne 5f
    mov x10, #0
4:  cmp x0, x1
    b.hs 7f
    ldrb w9, [x0], #1
    sub w11, w9, #'0'
    cmp w11, #9
    b.hi 41f
    mov x10, #1
    b 4b
41: cbz x10, 9f
5:  orr w9, w9, #0x20
    cmp w9, #'e'
    b.ne 9f
    mov x10, #0
    cmp x0, x1
    b.hs 9f
    ldrb w9, [x0]
    cmp w9, #'+'
    b.eq 51f
    cmp w9, #'-'
    b.ne 6f
51: add x0, x0, #1
6:  cmp x0, x1
    b.hs 7f
    ldrb w9, [x0], #1
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    mov x10, #1
    b 6b
7:  mov x0, x10
    ret
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// tn_is_safe(x0 = p, x1 = n, x2 = short zero): "is_safe_unquoted"
tn_is_safe:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'-'
    b.eq 9f
    add x10, x0, x1
1:  ldrb w9, [x0], #1               // "is_special_byte"
    cmp w9, #':'
    b.eq 9f
    cmp w9, #','
    b.eq 9f
    cmp w9, #'"'
    b.eq 9f
    cmp w9, #13
    b.hi 2f
    cmp w9, #9
    b.eq 9f
    cmp w9, #10
    b.eq 9f
    cmp w9, #13
    b.eq 9f
2:  cmp w9, #'['
    b.lo 3f
    cmp w9, #']'                    // [ \ ]
    b.ls 9f
    cmp w9, #'{'
    b.eq 9f
    cmp w9, #'}'
    b.eq 9f
3:  cmp x0, x10
    b.lo 1b
    mov x0, x19                     // no white character at either end
    add x1, x19, x20
    bl SYM(white)
    cbnz x0, 9f
    mov x22, #1
4:  cmp x22, x20
    b.hi 5f
    add x1, x19, x20
    sub x0, x1, x22
    bl SYM(white)
    cmp x0, x22
    b.eq 9f
    add x22, x22, #1
    cmp x22, #3
    b.ls 4b
5:  mov x0, x19
    mov x1, x20
    ADDR x2, tn_true_z
    bl SYM(text_is)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, tn_false_z
    bl SYM(text_is)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, tn_null_z
    bl SYM(text_is)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl tn_number_like
    eor x0, x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
RODATA
tn_true_z: .asciz "true"
tn_false_z: .asciz "false"
tn_null_z: .asciz "null"
TEXT

// tn_text(x0 = p, x1 = n, x2 = short zero): "encode_string"
tn_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl tn_is_safe
    cbnz x0, 1f
    mov x0, x19
    mov x1, x20
    add x2, sp, #32
    bl tn_quoted
    ldp x19, x20, [sp, #32]
1:  mov x0, x19
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    b SYM(out_bytes)

// tn_is_name(x0 = p, x1 = n, x2 = a byte that may stand behind the first too): 1 if it is a letter or _, and then letters, digits, _ and that
tn_is_name:
    cbz x1, 9f
    add x1, x0, x1
    ldrb w9, [x0], #1
    cmp w9, #'_'
    b.eq 1f
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #25
    b.hi 9f
1:  cmp x0, x1
    b.hs 8f
    ldrb w9, [x0], #1
    cmp w9, #'_'
    b.eq 1b
    cmp w9, w2
    b.eq 1b
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 1b
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #25
    b.ls 1b
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// tn_key(x0 = STR *, x1 = STR * for the key as it is written): "encode_key"
tn_key:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    mov x2, #'.'
    bl tn_is_name
    cbz x0, 1f
    ldp x9, x10, [x19]
    stp x9, x10, [x20]
    b 2f
1:  ldp x0, x1, [x19]
    mov x2, x20
    bl tn_quoted
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- Numbers

// tn_shortest(x0 = a number): the shortest decimal number that is the same f64, "f64_int_shortest". 0 for 2^64, which has no place in x0
tn_shortest:
    mov x9, #0x20000000000000       // 2^53
    cmp x0, x9
    b.ls 9f
    clz x10, x0
    mov x11, #11
    sub x10, x11, x10               // the f64 has steps of 2^x10 here
    mov x11, #1
    lsl x11, x11, x10
    sub x12, x11, #1
    and x12, x0, x12                // what is behind the step
    lsr x13, x0, x10
    lsr x14, x11, #1
    cmp x12, x14
    b.lo 2f
    b.hi 1f
    tbz x13, #0, 2f                 // half: to the even one
1:  add x13, x13, #1
2:  cmp x13, x9
    b.ne 3f
    lsr x13, x13, #1
    lsl x11, x11, #1
    add x10, x10, #1
3:  lsl x1, x13, x10                // v
    cbz x1, 8f
    // how far from v another number may be: 4 times that is x12, and it may be just as far (x14) if x13 is even
    lsl x12, x11, #1                // above
    mov x15, #0x10000000000000      // 2^52: below it the steps are half as long
    cmp x13, x15
    csel x15, x11, x12, eq          // below
    and x14, x13, #1
    eor x14, x14, #1
    mov x0, x1                      // the best
    mov x2, #10                     // p
    mov x3, #19
4:  cmp x1, x2
    b.lo 9f
    udiv x4, x1, x2
    msub x5, x4, x2, x1             // from the multiple of p below
    sub x6, x2, x5                  // to the one above
    mov x7, #0                      // 1 below may be taken, 2 above
    cmp x5, x11
    b.hi 5f
    lsl x8, x5, #2
    cmp x8, x15
    b.lo 41f
    b.hi 5f
    cbz x14, 5f
41: orr x7, x7, #1
5:  cmp x6, x11
    b.hi 6f
    lsl x8, x6, #2
    cmp x8, x12
    b.lo 51f
    b.hi 6f
    cbz x14, 6f
51: orr x7, x7, #2
6:  cbz x7, 7f
    cmp x7, #2
    b.lo 61f
    b.eq 62f
    cmp x5, x6                      // both: the nearer one, and of two the one with an even digit
    b.lo 61f
    b.hi 62f
    tbnz x4, #0, 62f
61: sub x0, x1, x5
    b 7f
62: add x0, x1, x6
7:  add x2, x2, x2, lsl #2
    lsl x2, x2, #1
    subs x3, x3, #1
    b.ne 4b
9:  ret
8:  mov x0, #0
    ret

// tn_whole(x0 = p, x1 = n): the digits as a number, and x1 = 1; x1 = 0 if they are none or above 2^64 - 1
tn_whole:
    cbz x1, 9f
    add x1, x0, x1
    mov x9, #0
    mov x12, #10
1:  ldrb w10, [x0], #1
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 9f
    umulh x11, x9, x12
    cbnz x11, 9f
    mul x9, x9, x12
    adds x9, x9, x10
    b.hs 9f
    cmp x0, x1
    b.lo 1b
    mov x0, x9
    mov x1, #1
    ret
9:  mov x1, #0
    ret

// tn_is_float(x0 = p, x1 = n): 1 if it has a point or an exponent
tn_is_float:
    add x1, x0, x1
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0], #1
    cmp w9, #'.'
    b.eq 3f
    orr w9, w9, #0x20
    cmp w9, #'e'
    b.ne 1b
3:  mov x0, #1
    ret
2:  mov x0, #0
    ret

// tn_number(x0 = p, x1 = n): "format_number"
tn_number:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl tn_is_float
    cbnz x0, 8f
    ldrb w9, [x19]
    cmp w9, #'-'
    cset x21, eq
    add x0, x19, x21
    sub x1, x20, x21
    bl tn_whole
    cbz x1, 8f
    cbz x0, 2f
    mov x19, x0
    cbz x21, 1f
    mov w0, #'-'
    bl tn_char
1:  mov x0, x19
    bl tn_shortest
    cbz x0, 3f
2:  bl SYM(out_u64)
    b 9f
3:  PUT tn_2_to_64
    b 9f
8:  mov x0, x19
    mov x1, x20
    bl tn_float
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tn_float(x0 = p, x1 = n): "format_float": no exponent, and no zeros that say nothing
tn_float:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    add x20, x0, x1                 // end
    ldrb w9, [x0]
    cmp w9, #'-'
    cset x24, eq                    // negative
    add x19, x0, x24
    sub x0, x20, x19
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x21, x0                     // all digits, without the point
    mov x10, x0
    mov x22, #0                     // where the point is behind them
    mov x11, #0                     // the point was there
1:  cmp x19, x20
    b.hs 5f
    ldrb w9, [x19], #1
    cmp w9, #'.'
    b.ne 2f
    mov x11, #1
    b 1b
2:  orr w12, w9, #0x20
    cmp w12, #'e'
    b.eq 3f
    strb w9, [x10], #1
    cbnz x11, 1b
    add x22, x22, #1
    b 1b
3:  mov x13, #0                     // the exponent, up to 1000 and a little
    mov x14, #0
    cmp x19, x20
    b.hs 5f
    ldrb w9, [x19]
    cmp w9, #'-'
    cset x14, eq
    b.eq 31f
    cmp w9, #'+'
    b.ne 32f
31: add x19, x19, #1
32: cmp x19, x20
    b.hs 34f
    ldrb w9, [x19], #1
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 34f
    add x13, x13, x13, lsl #2
    add x13, x9, x13, lsl #1
    mov x12, #1000
    cmp x13, x12
    csel x13, x13, x12, ls
    b 32b
34: cbz x14, 35f
    neg x13, x13
35: add x22, x22, x13
5:  mov x23, x10                    // the end of the digits
6:  cmp x21, x23                    // zeros in front, and behind
    b.hs 80f
    ldrb w9, [x21]
    cmp w9, #'0'
    b.ne 7f
    add x21, x21, #1
    sub x22, x22, #1
    b 6b
7:  ldrb w9, [x23, #-1]
    cmp w9, #'0'
    b.ne 71f
    sub x23, x23, #1
    b 7b
71: sub x23, x23, x21               // how many digits are left
    cmp x22, #310
    b.gt 81f
    cmn x22, #325
    b.lt 80f
    cbz x24, 72f
    mov w0, #'-'
    bl tn_char
72: cmp x22, #0
    b.le 74f
    cmp x22, x23
    b.lt 73f
    mov x0, x21                     // a whole number
    mov x1, x23
    bl SYM(out_bytes)
    ADDR x0, tn_zeros
    sub x1, x22, x23
    bl tn_many
    b 90f
73: mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    mov w0, #'.'
    bl tn_char
    add x0, x21, x22
    sub x1, x23, x22
    bl SYM(out_bytes)
    b 90f
74: PUT tn_point
    ADDR x0, tn_zeros
    neg x1, x22
    bl tn_many
    mov x0, x21
    mov x1, x23
    bl SYM(out_bytes)
    b 90f
80: mov w0, #'0'
    bl tn_char
    b 90f
81: PUT tn_null
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tn_prim(x0 = node, x1 = short zero): "encode_prim". Nothing for an array or an object
tn_prim:
    ldr w9, [x0, #N_KIND]
    mov x2, x1
    ldp x0, x1, [x0, #N_VALUE]
    cmp w9, #IS_TEXT
    b.eq tn_text
    b.hi 4f
    cmp w9, #IS_NUMBER
    b.ne 1f
    cbz x2, tn_number
    b SYM(out_bytes)
1:  cbz w9, 3f
    cmp w9, #IS_TRUE
    b.ne 2f
    ADDR x0, tn_true
    mov x1, #tn_true_len
    b SYM(out_bytes)
2:  ADDR x0, tn_false
    mov x1, #tn_false_len
    b SYM(out_bytes)
3:  ADDR x0, tn_null
    mov x1, #tn_null_len
    b SYM(out_bytes)
4:  ret

// ---- Arrays

// tn_find(x0 = the first of a list of entries, x1 = STR *, a key): the first entry with it, or 0
tn_find:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x19, 3f
    ldp x0, x9, [x19, #N_KEY]
    ldp x1, x2, [x20]
    cmp x9, x2
    b.ne 2f
    bl SYM(k_equal)
    cbnz x0, 3f
2:  ldr x19, [x19, #N_NEXT]
    b 1b
3:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_all_prims(x0 = an array): 1 if no child is an array or object. Also for an empty one
tn_all_prims:
    ldr x0, [x0, #N_VALUE]
1:  cbz x0, 2f
    ldr w9, [x0, #N_KIND]
    cmp w9, #IS_TEXT
    b.hi 3f
    ldr x0, [x0, #N_NEXT]
    b 1b
2:  mov x0, #1
    ret
3:  mov x0, #0
    ret

// tn_table(x0 = an array): the first entry of its first row if all rows are objects with the same keys and plain values, else 0
tn_table:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldr x19, [x0, #N_VALUE]         // the row
    mov x20, #0
    cbz x19, 9f
    ldr w9, [x19, #N_KIND]
    cmp w9, #IS_OBJECT
    b.ne 9f
    ldp x20, x21, [x19, #N_VALUE]   // the head, and how many
    cbz x20, 9f
1:  ldr w9, [x19, #N_KIND]
    cmp w9, #IS_OBJECT
    b.ne 8f
    ldr x9, [x19, #N_LENGTH]
    cmp x9, x21
    b.ne 8f
    mov x22, x20
2:  ldr x0, [x19, #N_VALUE]
    mov x1, x22
    bl tn_find
    cbz x0, 8f
    ldr w9, [x0, #N_KIND]
    cmp w9, #IS_TEXT
    b.hi 8f
    ldr x22, [x22, #N_NEXT]
    cbnz x22, 2b
    ldr x19, [x19, #N_NEXT]
    cbnz x19, 1b
    b 9f
8:  mov x20, #0
9:  mov x0, x20
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tn_array(x0 = depth, x1 = STR *, the written key, or 0, x2 = the array, x3 = AS_ITEM, NO_TABLE, x4 = the depth of what is in it)
tn_array:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x4
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl tn_indent
    tbz x22, #0, 1f
    PUT tn_dash
1:  cbz x20, 2f
    ldp x0, x1, [x20]
    bl SYM(out_bytes)
2:  mov w0, #'['
    bl tn_char
    ldr x0, [x21, #N_LENGTH]
    bl SYM(out_u64)
    mov w0, #']'
    bl tn_char
    mov x0, x21
    bl tn_all_prims
    cbnz x0, 10f
    tbnz x22, #1, 20f
    mov x0, x21
    bl tn_table
    cbz x0, 20f
    // a table: the head's keys, and a line of cells for each row
    mov x23, x0
    mov w0, #'{'
    bl tn_char
    mov x24, x23
3:  mov x0, x24
    add x1, sp, #64
    bl tn_key
    ldp x0, x1, [sp, #64]
    bl SYM(out_bytes)
    ldr x24, [x24, #N_NEXT]
    cbz x24, 4f
    mov w0, #','
    bl tn_char
    b 3b
4:  mov w0, #'}'
    bl tn_char
    PUT tn_colon_line
    ldr x20, [x21, #N_VALUE]
5:  mov x0, x19
    bl tn_indent
    mov x24, x23
6:  ldr x0, [x20, #N_VALUE]
    mov x1, x24
    bl tn_find
    mov x1, #0
    bl tn_prim
    ldr x24, [x24, #N_NEXT]
    cbz x24, 7f
    mov w0, #','
    bl tn_char
    b 6b
7:  mov w0, #'\n'
    bl tn_char
    ldr x20, [x20, #N_NEXT]
    cbnz x20, 5b
    b 30f
10: mov w0, #':'                    // plain values, in one line
    bl tn_char
    ldr x23, [x21, #N_VALUE]
    cbz x23, 12f
    mov w0, #' '
    bl tn_char
11: mov x0, x23
    mov x1, #0
    bl tn_prim
    ldr x23, [x23, #N_NEXT]
    cbz x23, 12f
    mov w0, #','
    bl tn_char
    b 11b
12: mov w0, #'\n'
    bl tn_char
    b 30f
20: PUT tn_colon_line
    mov x0, x19
    ldr x1, [x21, #N_VALUE]
    bl tn_items
30: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// tn_items(x0 = depth, x1 = the first item): "encode_list_items_with"
tn_items:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 9f
    ldr w9, [x20, #N_KIND]
    cmp w9, #IS_ARRAY
    b.eq 3f
    b.hi 4f
    mov x0, x19
    bl tn_indent
    PUT tn_dash
    mov x0, x20
    mov x1, #0
    bl tn_prim
2:  mov w0, #'\n'
    bl tn_char
    b 8f
3:  mov x0, x19
    mov x1, #0
    mov x2, x20
    mov x3, #(AS_ITEM | NO_TABLE)
    add x4, x19, #1
    bl tn_array
    b 8f
4:  ldr x21, [x20, #N_VALUE]        // an object: its first field stands behind the dash
    cbnz x21, 5f
    mov x0, x19
    bl tn_indent
    PUT tn_dash_only
    b 8f
5:  mov x0, x21
    add x1, sp, #48
    bl tn_key
    ldr w9, [x21, #N_KIND]
    cmp w9, #IS_ARRAY
    b.eq 6f
    mov x0, x19
    bl tn_indent
    PUT tn_dash
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ldr w9, [x21, #N_KIND]
    cmp w9, #IS_OBJECT
    b.eq 51f
    PUT tn_colon
    mov x0, x21
    mov x1, #0
    bl tn_prim
    mov w0, #'\n'
    bl tn_char
    b 7f
51: PUT tn_colon_line
    add x0, x19, #2
    ldr x1, [x21, #N_VALUE]
    mov x2, x1
    mov x3, #0
    mov x4, #0
    bl tn_fields
    b 7f
6:  mov x0, x19
    add x1, sp, #48
    mov x2, x21
    mov x3, #AS_ITEM
    add x4, x19, #2
    bl tn_array
7:  add x0, x19, #1
    ldr x1, [x21, #N_NEXT]
    mov x2, x21
    mov x3, #0
    mov x4, #0
    bl tn_fields
8:  ldr x20, [x20, #N_NEXT]
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ---- Objects

// tn_joined(x0 = STR * or 0, x1 = STR *, x2 = STR * for "first.second", or only the second): "join_path"
tn_joined:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbnz x0, 1f
    ldp x9, x10, [x1]
    stp x9, x10, [x2]
    b 4f
1:  ldr x9, [x0, #8]
    ldr x10, [x1, #8]
    add x0, x9, x10
    add x0, x0, #1
    str x0, [x2, #8]
    bl SYM(arena_alloc)
    str x0, [x21]
    ldp x9, x10, [x19]
2:  cbz x10, 21f
    ldrb w11, [x9], #1
    strb w11, [x0], #1
    sub x10, x10, #1
    b 2b
21: mov w11, #'.'
    strb w11, [x0], #1
    ldp x9, x10, [x20]
3:  cbz x10, 4f
    ldrb w11, [x9], #1
    strb w11, [x0], #1
    sub x10, x10, #1
    b 3b
4:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// tn_fold(x0 = an entry that is an object, x1 = its siblings, x2 = the keys at the root, or 0, x3 = STR * or 0, the path to it, x4 = STR * for the key):
// "try_fold": the value behind a chain of objects with one key each, and its key "a.b.c". 0 if the key doesn't become longer
tn_fold:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    ldr x9, [x0, #N_LENGTH]
    cmp x9, #1
    b.ne 8f
    ldp x0, x1, [x19, #N_KEY]
    stp x0, x1, [x23]
    mov x2, #'_'
    bl tn_is_name
    cbz x0, 8f
1:  ldr w9, [x19, #N_KIND]
    cmp w9, #IS_OBJECT
    b.ne 2f
    ldr x9, [x19, #N_LENGTH]
    cmp x9, #1
    b.ne 2f
    ldr x19, [x19, #N_VALUE]
    ldp x0, x1, [x19, #N_KEY]
    mov x2, #'_'
    bl tn_is_name
    cbz x0, 8f
    mov x0, x23
    add x1, x19, #N_KEY
    add x2, sp, #64
    bl tn_joined
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x23]
    b 1b
2:  mov x0, x20                     // not a key that is there already
    mov x1, x23
    bl tn_find
    cbnz x0, 8f
    cbz x21, 7f
    mov x0, x22
    mov x1, x23
    add x2, sp, #64
    bl tn_joined
    mov x0, x21
    add x1, sp, #64
    bl tn_find
    cbnz x0, 8f
7:  mov x0, x19
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// tn_fields(x0 = depth, x1 = the first entry, or 0, x2 = the first of its siblings, x3 = the keys at the root if one has a point, else 0,
// x4 = STR * or 0, the path to them): "encode_fields_with"
tn_fields:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
1:  cbz x20, 9f
    mov x24, x20                    // the value
    ldp x9, x10, [x20, #N_KEY]
    stp x9, x10, [sp, #64]          // the key
    ldr w9, [x20, #N_KIND]
    cmp w9, #IS_OBJECT
    b.ne 2f
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x23
    add x4, sp, #80
    bl tn_fold
    cbz x0, 2f
    mov x24, x0
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #64]
2:  add x0, sp, #64
    add x1, sp, #80                 // the key as it is written
    bl tn_key
    ldr w9, [x24, #N_KIND]
    cmp w9, #IS_ARRAY
    b.eq 4f
    mov x0, x19
    bl tn_indent
    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    ldr w9, [x24, #N_KIND]
    cmp w9, #IS_OBJECT
    b.eq 3f
    PUT tn_colon
    mov x0, x24
    mov x1, #0
    bl tn_prim
    mov w0, #'\n'
    bl tn_char
    b 8f
3:  PUT tn_colon_line
    ldr x1, [x24, #N_VALUE]
    cbz x1, 8f
    mov x4, #0
    cbz x22, 31f                    // only the keys at the root need the path
    mov x0, x23
    add x1, sp, #64
    add x2, sp, #96
    bl tn_joined
    add x4, sp, #96
31: add x0, x19, #1
    ldr x1, [x24, #N_VALUE]
    mov x2, x1
    mov x3, x22
    bl tn_fields
    b 8f
4:  mov x0, x19
    add x1, sp, #80
    mov x2, x24
    mov x3, #0
    add x4, x19, #1
    bl tn_array
8:  ldr x20, [x20, #N_NEXT]
    b 1b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// tn_root(x0 = the answer): "encode_root"
tn_root:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x0, #N_KIND]
    cmp w9, #IS_ARRAY
    b.eq 5f
    b.hi 1f
    mov x1, #0
    bl tn_prim
    b 4f
1:  ldr x1, [x0, #N_VALUE]
    cbz x1, 4f
    mov x3, #0
    mov x9, x1
2:  ldp x10, x11, [x9, #N_KEY]      // a key with a point
3:  cbz x11, 31f
    ldrb w12, [x10], #1
    sub x11, x11, #1
    cmp w12, #'.'
    b.ne 3b
    mov x3, x1
31: ldr x9, [x9, #N_NEXT]
    cbnz x9, 2b
    mov x0, #0
    mov x2, x1
    mov x4, #0
    bl tn_fields
    b 6f
4:  mov w0, #'\n'
    bl tn_char
    b 6f
5:  mov x2, x0
    mov x0, #0
    mov x1, #0
    mov x3, #0
    mov x4, #1
    bl tn_array
6:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- The page of `list`, which br writes with a writer of its own: "toon_list"

// tn_is_skipped(x0 = STR *, a key): 1 if that writer leaves the field out
tn_is_skipped:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, tn_skipped
1:  ldp x0, x1, [x19]
    mov x2, x20
    bl SYM(text_is)
    cbnz x0, 3f
2:  ldrb w9, [x20], #1
    cbnz w9, 2b
    ldrb w9, [x20]
    cbnz w9, 1b
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_row(x0 = an issue)
tn_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x19, [x0, #N_VALUE]
    mov x20, #1                     // no field yet
1:  cbz x19, 9f
    mov x0, x19
    bl tn_is_skipped
    cbnz x0, 8f
    ldp x0, x1, [x19, #N_KEY]
    ADDR x2, tn_labels_z
    bl SYM(text_is)
    cbz x0, 3f
    mov x20, #0
    ldr x9, [x19, #N_LENGTH]
    cbz x9, 8f
    PUT tn_labels_head
    ldr x0, [x19, #N_LENGTH]
    bl SYM(out_u64)
    PUT tn_head_space
    mov x0, x19
    bl tn_joined_prims
    b 7f
3:  cbz x20, 4f
    PUT tn_first_field
    b 5f
4:  PUT tn_field
5:  mov x20, #0
    ldp x0, x1, [x19, #N_KEY]
    bl SYM(out_bytes)
    PUT tn_colon
    mov x0, x19
    mov x1, #1
    bl tn_prim
7:  mov w0, #'\n'
    bl tn_char
8:  ldr x19, [x19, #N_NEXT]
    b 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
RODATA
tn_labels_z: .asciz "labels"
tn_issues_z: .asciz "issues"
TEXT

// tn_joined_prims(x0 = an array): its values with commas, as that writer has them
tn_joined_prims:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x19, [x0, #N_VALUE]
1:  cbz x19, 2f
    mov x0, x19
    mov x1, #1
    bl tn_prim
    ldr x19, [x19, #N_NEXT]
    cbz x19, 2f
    mov w0, #','
    bl tn_char
    b 1b
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_page(x0 = the answer of `list`)
tn_page:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldr x19, [x0, #N_VALUE]
1:  cbz x19, 9f
    ldp x0, x1, [x19, #N_KEY]
    ADDR x2, tn_issues_z
    bl SYM(text_is)
    cbz x0, 3f
    PUT tn_issues_head
    ldr x0, [x19, #N_LENGTH]
    bl SYM(out_u64)
    PUT tn_head_line
    ldr x20, [x19, #N_VALUE]
2:  cbz x20, 8f
    mov x0, x20
    bl tn_row
    ldr x20, [x20, #N_NEXT]
    b 2b
3:  ldp x0, x1, [x19, #N_KEY]
    bl SYM(out_bytes)
    PUT tn_colon
    mov x0, x19
    mov x1, #1
    bl tn_prim
    mov w0, #'\n'
    bl tn_char
8:  ldr x19, [x19, #N_NEXT]
    b 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ---- --stats: how long the answer would be as pretty JSON

// tn_digits(x0): how many decimal digits
tn_digits:
    mov x9, #10
    mov x1, #0
1:  add x1, x1, #1
    udiv x0, x0, x9
    cbnz x0, 1b
    mov x0, x1
    ret

// tn_json_text(x0 = p, x1 = n): the length of the text as JSON
tn_json_text:
    add x1, x0, x1
    mov x9, #2
1:  cmp x0, x1
    b.hs 5f
    ldrb w10, [x0], #1
    add x9, x9, #1
    cmp w10, #'"'
    b.eq 3f
    cmp w10, #'\\'
    b.eq 3f
    cmp w10, #32
    b.hs 1b
    cmp w10, #8                     // \b \t \n \f \r
    b.lo 4f
    cmp w10, #11
    b.eq 4f
    cmp w10, #13
    b.hi 4f
3:  add x9, x9, #1
    b 1b
4:  add x9, x9, #5
    b 1b
5:  mov x0, x9
    ret

// tn_json_number(x0 = p, x1 = n): "pretty_num_len"
tn_json_number:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl tn_is_float
    cbz x0, 1f
    mov x0, x19
    mov x1, x20
    ADDR x2, tn_minus_zero
    bl SYM(text_is)
    cbnz x0, 4f
    mov x0, x20
    b 9f
1:  ldrb w9, [x19]
    cmp w9, #'-'
    cset x21, eq
    add x0, x19, x21
    sub x1, x20, x21
    bl tn_whole
    cbnz x1, 2f
    mov x0, x20
    b 9f
2:  cbz x0, 4f
    bl tn_shortest
    cbz x0, 3f
    bl tn_digits
    add x0, x0, x21
    add x0, x0, #2
    b 9f
3:  add x0, x21, #22                // 2^64
    b 9f
4:  mov x0, #3
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
RODATA
tn_minus_zero: .asciz "-0.0"
TEXT

// tn_pretty(x0 = depth, x1 = node): "pretty_len"
tn_pretty:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldr w9, [x1, #N_KIND]
    cmp w9, #IS_TEXT
    b.hi 4f
    b.eq 3f
    cmp w9, #IS_NUMBER
    b.eq 2f
    cmp w9, #IS_FALSE
    cset x0, eq
    add x0, x0, #4
    b 9f
2:  ldp x0, x1, [x1, #N_VALUE]
    bl tn_json_number
    b 9f
3:  ldp x0, x1, [x1, #N_VALUE]
    bl tn_json_text
    b 9f
4:  mov x19, x0
    mov w23, w9
    mov x21, #2
    ldr x20, [x1, #N_VALUE]
    cbz x20, 8f
5:  add x21, x21, x19, lsl #1
    add x21, x21, #4                // two spaces more, and ",\n"
    cmp w23, #IS_OBJECT
    b.ne 6f
    ldp x0, x1, [x20, #N_KEY]
    bl tn_json_text
    add x21, x21, x0
    add x21, x21, #2
6:  add x0, x19, #1
    mov x1, x20
    bl tn_pretty
    add x21, x21, x0
    ldr x20, [x20, #N_NEXT]
    cbnz x20, 5b
    add x21, x21, x19, lsl #1       // the last has no comma, and the bracket behind it is as long as one
8:  mov x0, x21
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// toon_answer(x0 = 1 for the page of `list` as its own writer has it, else 0, x1 = 1 with --stats or TOON_STATS):
// the JSON that was put out becomes TOON, and the line of --stats goes to standard error. 0, or NOT_MINE if it is no JSON
FN(toon_answer)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x21, x0
    mov x22, x1
    ADDR x19, SYM(g_ctx)
    add x2, sp, #64
    stp xzr, xzr, [x2]
    stp xzr, xzr, [x2, #16]
    stp xzr, xzr, [x2, #32]
    ldp x0, x1, [x19, #CTX_OUT_PTR]
    add x1, x0, x1
    bl tn_value
    cbz x0, 8f
    ldp x9, x10, [x19, #CTX_OUT_PTR]   // the answer's place begins behind the JSON now
    ldr x11, [x19, #CTX_OUT_CAP]
    add x10, x10, #15
    and x10, x10, #~15
    cmp x10, x11
    b.hs 8f
    add x9, x9, x10
    sub x11, x11, x10
    stp x9, xzr, [x19, #CTX_OUT_PTR]
    str x11, [x19, #CTX_OUT_CAP]
    add x0, sp, #64
    cbz x21, 1f
    bl tn_page
    b 2f
1:  bl tn_root
2:  cbz x22, 7f
    ldr x20, [x19, #CTX_OUT_LEN]
    mov x0, #0
    add x1, sp, #64
    bl tn_pretty
    mov x21, x0
    PUT tn_stats_1
    mov x0, x21
    bl SYM(out_u64)
    PUT tn_stats_2
    cmp x20, #0
    sub x9, x20, #1
    csel x22, x9, xzr, ne           // without the newline at the end
    mov x0, x22
    bl SYM(out_u64)
    PUT tn_stats_3
    mov x0, #0
    cbz x21, 3f
    subs x9, x21, x22
    csel x9, x9, xzr, hs
    mov x10, #100
    mul x9, x9, x10
    udiv x0, x9, x21
3:  bl SYM(out_u64)
    PUT tn_stats_4
    mov x0, x20
    bl SYM(out_as_note)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(toon_answer)

// ---- Which format it is

RODATA
tn_env_format: .asciz "BR_OUTPUT_FORMAT="
tn_env_default: .asciz "TOON_DEFAULT_FORMAT="
tn_env_stats: .asciz "TOON_STATS="
tn_toon_z: .asciz "toon"
tn_csv_z: .asciz "csv"
// "parse_env": a number, and the word with its 0, in 8 bytes
    .p2align 3
tn_words: .ascii "\001text\000\000\000"
    .ascii "\001plain\000\000"
    .ascii "\002json\000\000\000"
    .ascii "\003csv\000\000\000\000"
    .ascii "\004toon\000\000\000"
#define WORDS 5
#define SAYS_JSON 2
#define SAYS_CSV 3
#define SAYS_TOON 4
// The commands with --stats. TOON_STATS counts for them alone
tn_with_stats: .byte CMD_BLOCKED, CMD_CAPABILITIES, CMD_LIST, CMD_READY, CMD_SCHEDULER, CMD_SCHEMA, CMD_SEARCH, CMD_SHOW, CMD_STATS, CMD_STATUS
    .byte CMD_COORDINATION_STATUS, CMD_DEP_LIST, CMD_QUERY_RUN, CMD_ROBOT_DOCS_GUIDE, 0
TEXT

// tn_env(x0 = "NAME="): the value as STR in x0, x1 if it is there and UTF-8, else 0
tn_env:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl SYM(env_find)
    mov x19, x0
    cbz x0, 2f
    mov x20, x0
1:  ldrb w9, [x20], #1
    cbnz w9, 1b
    sub x20, x20, x19
    sub x20, x20, #1
    mov x0, x19
    mov x1, x20
    bl SYM(k_utf8)
    cmp x0, #0
    csel x19, x19, xzr, ne
2:  mov x0, x19
    mov x1, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// tn_env_word(x0 = "NAME="): 0 if it isn't there or no format, else a number of tn_words
tn_env_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl tn_env
    cbz x0, 9f
    add x20, x0, x1                 // end
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  sub x9, x20, x19                // without the white space at the end, which is up to 3 bytes a character
    cbz x9, 9f
    mov x10, #1
2:  cmp x10, x9
    b.hi 3f
    str x10, [sp, #32]
    sub x0, x20, x10
    mov x1, x20
    bl SYM(white)
    ldr x10, [sp, #32]
    sub x9, x20, x19
    cmp x0, x10
    b.eq 21f
    add x10, x10, #1
    cmp x10, #3
    b.ls 2b
    b 3f
21: sub x20, x20, x10
    b 1b
3:  cmp x9, #5
    b.hi 9f
    ADDR x11, tn_words
    mov x12, #WORDS
4:  mov x13, #0                     // small letters
5:  add x14, x11, x13
    ldrb w14, [x14, #1]
    cmp x13, x9
    b.hs 6f
    ldrb w15, [x19, x13]
    sub w16, w15, #'A'
    cmp w16, #25
    add w16, w15, #32
    csel w15, w16, w15, ls
    cmp w14, w15
    b.ne 7f
    add x13, x13, #1
    b 5b
6:  cbnz w14, 7f
    ldrb w0, [x11]
    b 10f
7:  add x11, x11, #8
    subs x12, x12, #1
    b.ne 4b
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// format_env(): what BR_OUTPUT_FORMAT and TOON_DEFAULT_FORMAT ask for, whatever the line says: F_JSON, F_JSON | F_TOON, F_CSV, or 0
FN(format_env)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, tn_env_format
    bl tn_env_word
    cbnz x0, 1f                     // "text" there is an answer, too
    ADDR x0, tn_env_default
    bl tn_env_word
1:  mov x9, x0
    mov x0, #F_JSON
    cmp x9, #SAYS_JSON
    b.eq 2f
    mov x0, #(F_JSON | F_TOON)
    cmp x9, #SAYS_TOON
    b.eq 2f
    mov x0, #F_CSV
    cmp x9, #SAYS_CSV
    b.eq 2f
    mov x0, #0
2:  ldp x29, x30, [sp], #16
    ret
END(format_env)

// format_flags(x0 = the flags of the line): what --format, BR_OUTPUT_FORMAT and TOON_DEFAULT_FORMAT add to them: F_JSON, F_CSV, or for TOON
// F_JSON and F_TOON (S1.9, S36.5): the command answers in JSON then, and toon_finish makes TOON of it. A command that br answers
// in plain text all the same takes the two flags away again (sync --status and --flush-only, S36.6).
FN(format_flags)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    and x20, x0, #F_JSON            // --json, --robot, and --format json: line_read knows them
    cbnz x20, 9f
    mov x19, #0
    tst x0, #F_QUIET                // the environment doesn't count then
    b.ne 1f
    ADDR x0, tn_env_format
    bl tn_env_word
    mov x19, x0
    cbnz x0, 1f
    ADDR x0, tn_env_default
    bl tn_env_word
    mov x19, x0
1:  mov x20, #F_JSON
    cmp x19, #SAYS_JSON             // even before --format text
    b.eq 9f
    mov w0, #OPT_FORMAT
    bl SYM(line_global)
    mov x20, #0
    cbz x0, 2f
    mov x19, x0
    ADDR x1, tn_toon_z
    bl SYM(c_equal)
    cbnz x0, 3f
    mov x0, x19
    ADDR x1, tn_csv_z
    bl SYM(c_equal)
    cbz x0, 9f
    b 4f
2:  cmp x19, #SAYS_TOON
    b.eq 3f
    cmp x19, #SAYS_CSV
    b.ne 9f
4:  mov x20, #F_CSV
    b 9f
3:  mov x20, #(F_JSON | F_TOON)
9:  mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(format_flags)

// toon_finish(): main.S asks it behind each command: with F_TOON the answer becomes TOON. 0 or NOT_MINE
FN(toon_finish)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    ldr x11, [x9, #CTX_OUT_LEN]
    mov x0, #0
    tst x10, #F_TOON
    b.eq 9f
    cbz x11, 9f
    bl SYM(line_cmd_id)
    mov x19, x0
    mov x20, #0                     // --stats
    ADDR x9, tn_with_stats
1:  ldrb w10, [x9], #1
    cbz w10, 3f
    cmp x10, x19
    b.ne 1b
    mov x20, #1
    mov w0, #OPT_STATS
    bl SYM(line_global)
    cbnz x0, 3f
    ADDR x0, tn_env_stats
    bl tn_env
    cmp x0, #0
    cset x20, ne
3:  mov x21, #0                     // the page's own writer, for whole issues and without --stats
    cbnz x20, 4f
    cmp x19, #CMD_LIST
    b.eq 31f
    cmp x19, #CMD_QUERY_RUN
    b.ne 4f
31: mov w0, #OPT_FIELDS
    bl SYM(line_global)
    cmp x0, #0
    cset x21, eq
4:  mov x0, x21
    mov x1, x20
    bl SYM(toon_answer)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(toon_finish)
NOTE_STACK
