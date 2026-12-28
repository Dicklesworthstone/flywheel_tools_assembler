// yaml_json.S (arm64): a YAML text as JSON, for `--agent-context @FILE.yaml`: serde_json::to_string of what serde_norway reads (yaml.S).
#include "asm.h"
#include "layout.h"
#include "yaml.h"

RODATA
WORDS yj_null, "null"
WORDS yj_true, "true"
WORDS yj_false, "false"
WORDS yj_key_string, "key must be a string"
WORDS yj_key_finite, "float key must be finite (got NaN or +/-inf)"

TEXT
// yj_text(x0 = YAML_NODE *, a scalar) -> x0 = p, x1 = n
yj_text:
    ldp x9, x1, [x0, #YN_KIND]
    cmp x9, #YAML_BOOL
    b.ne 1f
    ADDR x0, yj_true
    mov x9, x1
    mov x1, #4
    cbnz x9, 2f
    ADDR x0, yj_false
    mov x1, #5
    ret
1:  ldp x0, x1, [x0, #YN_DATA]
2:  ret


// yj_float(x0 = p, x1 = n: a number) -> x0, x1 as the JSON crate writes it: 1e+16, and not 1e16
yj_float:
    mov x9, #0
1:  cmp x9, x1
    b.hs 9f
    ldrb w10, [x0, x9]
    add x9, x9, #1
    cmp w10, #'e'
    b.ne 1b
    ldrb w10, [x0, x9]
    cmp w10, #'-'
    b.eq 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    str x9, [sp, #32]
    add x0, x1, #1
    bl SYM(arena_alloc)
    ldp x11, x1, [sp, #16]
    ldr x9, [sp, #32]
    mov x10, #0
2:  ldrb w12, [x11, x10]
    add x13, x0, x10
    strb w12, [x13]
    add x10, x10, #1
    cmp x10, x9
    b.lo 2b
    mov w12, #'+'
    strb w12, [x13, #1]
3:  ldrb w12, [x11, x10]
    add x13, x0, x10
    strb w12, [x13, #1]
    add x10, x10, #1
    cmp x10, x1
    b.lo 3b
    add x1, x1, #1
    ldp x29, x30, [sp], #48
9:  ret

// yj_byte(w0): behind the answer
yj_byte:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w0, [sp, #16]
    add x0, sp, #16
    mov x1, #1
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #32
    ret

// yj_value(x0 = YAML_NODE *) -> 0, or the words of an error (a key that JSON doesn't have)
yj_value:
    YIN 80
    mov x23, x0
    ldr x9, [x23, #YN_KIND]
    ldp x24, x25, [x23, #YN_DATA]
    cmp x9, #YAML_SCALAR
    b.eq 2f
    b.hi 4f
    ADDR x0, yj_null
    mov x1, #4
    cbz x9, 1f
    mov x0, x23
    bl yj_text
1:  bl SYM(out_bytes)
    b 8f
2:  ldr x9, [x23, #YN_FLAGS]
    mov x0, x24
    mov x1, x25
    cbz x9, 3f
    bl SYM(out_quoted)
    b 8f
3:  bl yj_finite
    cbnz x0, 31f
    ADDR x0, yj_null
    mov x1, #4
    b 1b
31: mov x0, x24
    mov x1, x25
    bl yj_float
    b 1b
4:  cmp x9, #YAML_MAP
    b.eq 6f
    b.hi 7f
    mov w0, #'['
    mov x26, #0
5:  cbz x25, 55f
    bl yj_byte
    mov x0, x24
    bl yj_value
    cbnz x0, 9f
    add x24, x24, #YN_SIZE
    sub x25, x25, #1
    mov x26, #1
    mov w0, #','
    b 5b
55: cbnz x26, 56f
    bl yj_byte
56: mov w0, #']'
57: bl yj_byte
    b 8f
6:  mov w0, #'{'
    mov x26, #0
61: cbz x25, 65f
    bl yj_byte
    ldr x0, [x24, #YE_KEY]
    bl yj_key
    cbnz x0, 9f
    mov w0, #':'
    bl yj_byte
    add x0, x24, #YE_VAL
    bl yj_value
    cbnz x0, 9f
    add x24, x24, #YE_SIZE
    sub x25, x25, #1
    mov x26, #1
    mov w0, #','
    b 61b
65: cbnz x26, 66f
    bl yj_byte
66: mov w0, #'}'
    b 57b
7:  mov w0, #'{'                    // !tag value: {"!tag": value}
    bl yj_byte
    ldp x26, x27, [x25]
    add x0, x27, #1
    bl SYM(arena_alloc)
    mov w9, #'!'
    strb w9, [x0]
    mov x9, #0
71: cmp x9, x27
    b.hs 72f
    ldrb w10, [x26, x9]
    add x9, x9, #1
    strb w10, [x0, x9]
    b 71b
72: add x1, x27, #1
    bl SYM(out_quoted)
    mov w0, #':'
    bl yj_byte
    mov x0, x24
    bl yj_value
    cbnz x0, 9f
    mov w0, #'}'
    b 57b
8:  mov x0, #0
9:  YOUT 80

// yj_finite(x0 = p, x1 = n) -> 0 if this number is .nan, .inf or -.inf
yj_finite:
    ldrb w9, [x0]
    cmp w9, #'-'
    b.ne 1f
    ldrb w9, [x0, #1]
1:  cmp w9, #'.'
    cset x0, ne
    ret

// yj_key(x0 = YAML_NODE *) -> as yj_value
yj_key:
    YIN 80
    mov x23, x0
    ldr x9, [x23, #YN_KIND]
    cmp x9, #YAML_BOOL
    b.eq 2f
    cmp x9, #YAML_SCALAR
    ADDR x0, yj_key_string
    b.ne 9f
    ldr x9, [x23, #YN_FLAGS]
    cbnz x9, 2f
    ldp x0, x1, [x23, #YN_DATA]
    bl yj_finite
    mov x9, x0
    ADDR x0, yj_key_finite
    cbz x9, 9f
    ldp x0, x1, [x23, #YN_DATA]
    bl yj_float
    b 3f
2:  mov x0, x23
    bl yj_text
3:  bl SYM(out_quoted)
    mov x0, #0
9:  YOUT 80

// int64_t yaml_json(const uint8_t *p, uint64_t n, STR *out): a text that is UTF-8, read as YAML and written as JSON. 0; or 1 and in out what the YAML crate
// says, or 2 and what the JSON crate says; or -1 if this module isn't sure
FN(yaml_json)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] the value
    mov x19, x2
    mov x4, x2
    mov x2, #1
    add x3, sp, #32
    bl SYM(yaml_value)
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    add x0, sp, #32
    bl yj_value
    str x0, [sp, #64]
    mov x0, x20
    mov x1, x19
    bl SYM(out_taken)
    ldr x9, [sp, #64]
    mov x0, #0
    cbz x9, 9f
    mov x10, #0
1:  ldrb w11, [x9, x10]
    cbz w11, 2f
    add x10, x10, #1
    b 1b
2:  stp x9, x10, [x19]
    mov x0, #2
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(yaml_json)

NOTE_STACK
