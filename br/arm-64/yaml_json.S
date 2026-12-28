// yaml_json.S (arm64): YAML 1.2 -> canonical JSON converter and YAML parse-error diagnoser
// for `--agent-context @file.{yaml,yml}` (S31.6 / DISC-057), matching beads_rust v0.7.6
// (`serde_yml::from_str::<serde_yml::Value>` + `serde_json::to_string`) and
// beads_rattle `shell/src/changing.rt::{yaml_to_json, diagnose_agent_ctx_yaml_err}`.
#include "asm.h"
#include "layout.h"

#define YJ_MAX_DEPTH 64

// Growable vector (24 bytes, same layout as YVEC)
#define YJV_PTR   0
#define YJV_LEN   8
#define YJV_CAP   16
#define YJV_SIZE  24

// Parsed YAML line (48 bytes)
#define YJL_IDX   0     // uint64_t line_idx into raw_lines
#define YJL_IND   8     // uint64_t indent (spaces)
#define YJL_CNT_P 16    // const uint8_t *content
#define YJL_CNT_N 24    // uint64_t content_len
#define YJL_FLAGS 32    // bit 0 = had_comment, bit 1 = unclosed
#define YJL_SIZE  48

// Anchor entry (32 bytes)
#define YJA_NAME_P 0
#define YJA_NAME_N 8
#define YJA_VAL_P  16
#define YJA_VAL_N  24
#define YJA_SIZE   32

// Parser context (80 bytes)
#define YJC_RAW    0    // YJV of STR (16B each)
#define YJC_LINES  24   // YJV of YJL (48B each)
#define YJC_POS    48   // uint64_t pos
#define YJC_ANCH   56   // YJV of YJ_ANCHOR (32B each)
#define YJC_SIZE   80

// Value header descriptor (48 bytes, avoids >5 register args)
#define YJH_LINE       0
#define YJH_PARENT_IND 8
#define YJH_MIN_CONT   16
#define YJH_FLAGS      24   // bit 0=had_cmt, bit 1=unclosed, bit 2=allow_same_seq
#define YJH_RAW_P      32
#define YJH_RAW_N      40
#define YJH_SIZE       48

// jsonv_canonical error struct (32 bytes)
#define YJ_JERR_SIZE   32

TEXT

// ============================================================================
// SECTION 1: Memory, string, and growable buffer helpers
// ============================================================================

// yj_memcpy(x0 = dst, x1 = src, x2 = n). Leaf.
.p2align 2
yj_memcpy:
    cbz x2, 2f
    mov x3, #0
1:  ldrb w4, [x1, x3]
    strb w4, [x0, x3]
    add x3, x3, #1
    cmp x3, x2
    b.lo 1b
2:  ret

// yj_c_len(x0 = const char *s) -> len. Leaf.
.p2align 2
yj_c_len:
    mov x1, x0
1:  ldrb w2, [x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:  sub x0, x1, x0
    ret

// yj_memeq(x0 = p1, x1 = n1, x2 = p2, x3 = n2) -> 1 if equal, else 0. Leaf.
.p2align 2
yj_memeq:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_memeq_ci(x0 = p1, x1 = n1, x2 = lower_lit, x3 = n2) -> 1 if ASCII ci equal, else 0. Leaf.
.p2align 2
yj_memeq_ci:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    sub w6, w5, #'A'
    cmp w6, #26
    b.hs 2f
    add w5, w5, #32
2:  ldrb w6, [x2, x4]
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_vec_push(x0 = YJV *v, x1 = elem_size) -> x0 = slot ptr
.p2align 2
yj_vec_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #YJV_PTR]
    ldr x9, [x19, #YJV_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #8
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #YJV_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #YJV_PTR]
    mul x2, x22, x20
    mov x1, x21
    mov x21, x0
    bl yj_memcpy
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #YJV_LEN]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// yj_buf_push(x0 = YJV *b, x1 = src, x2 = len)
.p2align 2
yj_buf_push:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x2, 9f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x9, x22, [x19, #YJV_PTR]
    ldr x10, [x19, #YJV_CAP]
    add x11, x22, x21
    cmp x11, x10
    b.ls 2f
    mov x12, #64
    cmp x10, x12
    csel x10, x10, x12, hs
1:  cmp x10, x11
    b.hs 11f
    lsl x10, x10, #1
    b 1b
11: str x10, [x19, #YJV_CAP]
    mov x0, x10
    bl SYM(arena_alloc)
    ldr x1, [x19, #YJV_PTR]
    str x0, [x19, #YJV_PTR]
    mov x2, x22
    bl yj_memcpy
2:  ldr x9, [x19, #YJV_PTR]
    add x0, x9, x22
    mov x1, x20
    mov x2, x21
    bl yj_memcpy
    add x22, x22, x21
    str x22, [x19, #YJV_LEN]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// yj_buf_push_b(x0 = YJV *b, w1 = byte)
.p2align 2
yj_buf_push_b:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    strb w1, [sp, #16]
    add x1, sp, #16
    mov x2, #1
    bl yj_buf_push
    ldp x29, x30, [sp], #32
    ret

// yj_buf_push_c(x0 = YJV *b, x1 = const char *cstr)
.p2align 2
yj_buf_push_c:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl yj_c_len
    mov x2, x0
    mov x0, x19
    mov x1, x20
    bl yj_buf_push
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// yj_buf_push_u64(x0 = YJV *b, x1 = uint64_t val)
.p2align 2
yj_buf_push_u64:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x9, sp, #64
    mov x10, #10
    cbnz x1, 1f
    mov w11, #'0'
    sub x9, x9, #1
    strb w11, [x9]
    b 2f
1:  cbz x1, 2f
    udiv x11, x1, x10
    msub x12, x11, x10, x1
    add w12, w12, #'0'
    sub x9, x9, #1
    strb w12, [x9]
    mov x1, x11
    b 1b
2:  add x10, sp, #64
    sub x2, x10, x9
    mov x0, x19
    mov x1, x9
    bl yj_buf_push
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// yj_buf_push_quoted(x0 = YJV *b, x1 = src, x2 = len): pushes RFC 8259 JSON string literal.
.p2align 2
yj_buf_push_quoted:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // buf
    mov x20, x1                     // src
    mov x21, x2                     // len
    mov x22, #0                     // i
    mov w1, #'"'
    bl yj_buf_push_b
1:  cmp x22, x21
    b.hs 8f
    ldrb w9, [x20, x22]
    cmp w9, #'"'
    b.eq 21f
    cmp w9, #'\\'
    b.eq 22f
    cmp w9, #0x08
    b.eq 23f
    cmp w9, #0x0c
    b.eq 24f
    cmp w9, #0x0a
    b.eq 25f
    cmp w9, #0x0d
    b.eq 26f
    cmp w9, #0x09
    b.eq 27f
    cmp w9, #0x20
    b.lo 28f
    mov x0, x19
    mov w1, w9
    bl yj_buf_push_b
    b 3f
21: mov w10, #'"'
    b 29f
22: mov w10, #'\\'
    b 29f
23: mov w10, #'b'
    b 29f
24: mov w10, #'f'
    b 29f
25: mov w10, #'n'
    b 29f
26: mov w10, #'r'
    b 29f
27: mov w10, #'t'
29: mov w11, #'\\'
    strb w11, [sp, #48]
    strb w10, [sp, #49]
    mov x0, x19
    add x1, sp, #48
    mov x2, #2
    bl yj_buf_push
    b 3f
28: // Control char < 0x20 -> \u00XX (lowercase hex)
    mov w11, #'\\'
    strb w11, [sp, #48]
    mov w11, #'u'
    strb w11, [sp, #49]
    mov w11, #'0'
    strb w11, [sp, #50]
    strb w11, [sp, #51]
    ADDR x12, yj_hex_digits
    lsr w13, w9, #4
    ldrb w14, [x12, x13]
    strb w14, [sp, #52]
    and w13, w9, #15
    ldrb w14, [x12, x13]
    strb w14, [sp, #53]
    mov x0, x19
    add x1, sp, #48
    mov x2, #6
    bl yj_buf_push
3:  add x22, x22, #1
    b 1b
8:  mov x0, x19
    mov w1, #'"'
    bl yj_buf_push_b
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// yj_buf_push_utf8(x0 = YJV *b, w1 = uint32_t cp) -> 1 ok, 0 invalid.
.p2align 2
yj_buf_push_utf8:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    movz w9, #0xffff
    movk w9, #0x0010, lsl #16       // 0x10FFFF
    cmp w1, w9
    b.hi 9f
    mov w9, #0xd800
    cmp w1, w9
    b.lo 1f
    mov w9, #0xdfff
    cmp w1, w9
    b.ls 9f
1:  cmp w1, #0x80
    b.hs 2f
    strb w1, [sp, #16]
    mov x2, #1
    b 5f
2:  cmp w1, #0x800
    b.hs 3f
    lsr w9, w1, #6
    orr w9, w9, #0xc0
    strb w9, [sp, #16]
    and w9, w1, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #17]
    mov x2, #2
    b 5f
3:  mov w9, #0x10000
    cmp w1, w9
    b.hs 4f
    lsr w9, w1, #12
    orr w9, w9, #0xe0
    strb w9, [sp, #16]
    lsr w9, w1, #6
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #17]
    and w9, w1, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #18]
    mov x2, #3
    b 5f
4:  lsr w9, w1, #18
    orr w9, w9, #0xf0
    strb w9, [sp, #16]
    lsr w9, w1, #12
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #17]
    lsr w9, w1, #6
    and w9, w9, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #18]
    and w9, w1, #0x3f
    orr w9, w9, #0x80
    strb w9, [sp, #19]
    mov x2, #4
5:  add x1, sp, #16
    bl yj_buf_push
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp], #32
    ret

// yj_anchor_set(x0 = YJ_CTX *c, x1 = name_p, x2 = name_n, x3 = val_p, x4 = val_n)
.p2align 2
yj_anchor_set:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x1
    mov x20, x2
    mov x21, x3
    mov x22, x4
    add x0, x0, #YJC_ANCH
    mov x1, #YJA_SIZE
    bl yj_vec_push
    stp x19, x20, [x0, #YJA_NAME_P]
    stp x21, x22, [x0, #YJA_VAL_P]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// yj_anchor_get(x0 = YJ_CTX *c, x1 = name_p, x2 = name_n, x3 = STR *out) -> 1 found, 0 not found
.p2align 2
yj_anchor_get:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldp x19, x20, [x0, #YJC_ANCH]   // ptr, len
    mov x21, x1
    mov x22, x2
    mov x23, x3
    mov x24, x20
1:  cbz x24, 9f
    sub x24, x24, #1
    add x9, x19, x24, lsl #5        // YJA_SIZE = 32
    ldp x0, x1, [x9, #YJA_NAME_P]
    mov x2, x21
    mov x3, x22
    bl yj_memeq
    cbz x0, 1b
    add x9, x19, x24, lsl #5
    ldp x10, x11, [x9, #YJA_VAL_P]
    stp x10, x11, [x23]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 2: Lexical & scalar helpers (exact port of changing.rt)
// ============================================================================

// yj_trim_sp(x0 = p, x1 = n) -> x0 = p, x1 = n (trims leading & trailing ' ' and '\t'). Leaf.
.p2align 2
yj_trim_sp:
1:  cbz x1, 3f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.ne 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #' '
    b.eq 21f
    cmp w2, #'\t'
    b.ne 3f
21: sub x1, x1, #1
    b 2b
3:  ret

// yj_trim_lead_sp(x0 = p, x1 = n) -> x0 = p, x1 = n. Leaf.
.p2align 2
yj_trim_lead_sp:
1:  cbz x1, 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.ne 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  ret

// yj_line_spaces(x0 = p, x1 = n) -> count of leading ' '. Leaf.
.p2align 2
yj_line_spaces:
    mov x2, #0
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    cmp w3, #' '
    b.ne 2f
    add x2, x2, #1
    b 1b
2:  mov x0, x2
    ret

// yj_is_blank_raw(x0 = p, x1 = n) -> 1 if all ' ' or '\t', else 0. Leaf.
.p2align 2
yj_is_blank_raw:
    mov x2, #0
1:  cmp x2, x1
    b.hs 8f
    ldrb w3, [x0, x2]
    cmp w3, #' '
    b.eq 2f
    cmp w3, #'\t'
    b.ne 9f
2:  add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_is_seq_item(x0 = p, x1 = n) -> 1 if "-" or "- ...", else 0. Leaf.
.p2align 2
yj_is_seq_item:
    cbz x1, 9f
    ldrb w2, [x0]
    cmp w2, #'-'
    b.ne 9f
    cmp x1, #1
    b.eq 8f
    ldrb w2, [x0, #1]
    cmp w2, #' '
    b.ne 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_hex_val(w0 = byte) -> x0 = 0..15 or -1. Leaf.
.p2align 2
yj_hex_val:
    sub w1, w0, #'0'
    cmp w1, #10
    b.lo 1f
    orr w1, w0, #0x20
    sub w1, w1, #'a'
    cmp w1, #6
    b.hs 9f
    add w1, w1, #10
1:  uxtw x0, w1
    ret
9:  mov x0, #-1
    ret

// yj_is_indicator(w0 = byte) -> 1 if YAML indicator char (-?:,[]{}#&*!|>'"%@`), else 0. Leaf.
.p2align 2
yj_is_indicator:
    ADDR x1, yj_ind_chars
    mov x2, #0
1:  ldrb w3, [x1, x2]
    cbz w3, 9f
    cmp w3, w0
    b.eq 8f
    add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_is_anchor_char(w0 = byte) -> 1 if valid anchor/alias name byte, else 0. Leaf.
.p2align 2
yj_is_anchor_char:
    cbz w0, 9f
    cmp w0, #' '
    b.eq 9f
    cmp w0, #'\t'
    b.eq 9f
    cmp w0, #','
    b.eq 9f
    cmp w0, #'['
    b.eq 9f
    cmp w0, #']'
    b.eq 9f
    cmp w0, #'{'
    b.eq 9f
    cmp w0, #'}'
    b.eq 9f
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_has_flow_punct(x0 = p, x1 = n) -> 1 if contains , [ ] { }, else 0. Leaf.
.p2align 2
yj_has_flow_punct:
    mov x2, #0
1:  cmp x2, x1
    b.hs 9f
    ldrb w3, [x0, x2]
    cmp w3, #','
    b.eq 8f
    cmp w3, #'['
    b.eq 8f
    cmp w3, #']'
    b.eq 8f
    cmp w3, #'{'
    b.eq 8f
    cmp w3, #'}'
    b.eq 8f
    add x2, x2, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_has_plain_colon(x0 = p, x1 = n, x2 = in_flow) -> 1 if plain scalar contains forbidden ':', else 0. Leaf.
// Linear scan (no quote/bracket skipping): ':' at EOF or followed by space/tab is always forbidden;
// in flow context (in_flow != 0), ':' followed by , [ ] { } is also forbidden.
.p2align 2
yj_has_plain_colon:
    mov x3, #0
1:  cmp x3, x1
    b.hs 9f
    ldrb w4, [x0, x3]
    cmp w4, #':'
    b.ne 4f
    add x5, x3, #1
    cmp x5, x1
    b.hs 8f
    ldrb w6, [x0, x5]
    cmp w6, #' '
    b.eq 8f
    cmp w6, #'\t'
    b.eq 8f
    cbz x2, 4f
    cmp w6, #','
    b.eq 8f
    cmp w6, #'['
    b.eq 8f
    cmp w6, #']'
    b.eq 8f
    cmp w6, #'{'
    b.eq 8f
    cmp w6, #'}'
    b.eq 8f
4:  add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_plain_first_ok(x0 = p, x1 = n, x2 = in_flow) -> 1 if valid YAML 1.2 ns-plain-first, else 0. Leaf.
.p2align 2
yj_plain_first_ok:
    cbz x1, 9f
    ldrb w3, [x0]
    cmp w3, #'-'
    b.eq 1f
    cmp w3, #'?'
    b.eq 1f
    cmp w3, #':'
    b.eq 1f
    // Non (-/?/:) indicator chars (,[]{}#&*!|>'"%@`) are never valid at index 0
    ADDR x4, yj_ind_chars
    mov x5, #0
0:  ldrb w6, [x4, x5]
    cbz w6, 8f
    cmp w6, w3
    b.eq 9f
    add x5, x5, #1
    b 0b
1:  // '-', '?', ':' are valid at index 0 iff followed by a non-space (and in flow, non-flow-punct) char
    cmp x1, #2
    b.lo 9f
    ldrb w4, [x0, #1]
    cmp w4, #' '
    b.eq 9f
    cmp w4, #'\t'
    b.eq 9f
    cbz x2, 8f
    cmp w4, #','
    b.eq 9f
    cmp w4, #'['
    b.eq 9f
    cmp w4, #']'
    b.eq 9f
    cmp w4, #'{'
    b.eq 9f
    cmp w4, #'}'
    b.eq 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// yj_is_printable(x0 = p, x1 = n) -> 1 if printable UTF-8 YAML, else 0.
.p2align 2
yj_is_printable:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x20, 8f
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x2, #0
1:  cmp x2, x20
    b.hs 8f
    ldrb w3, [x19, x2]
    cmp w3, #0x7f
    b.eq 9f
    cmp w3, #32
    b.hs 2f
    cmp w3, #9
    b.eq 3f
    cmp w3, #10
    b.eq 3f
    cmp w3, #13
    b.ne 9f
    add x4, x2, #1
    cmp x4, x20
    b.hs 9f
    ldrb w5, [x19, x4]
    cmp w5, #10
    b.ne 9f
    b 3f
2:  cmp w3, #0xc2
    b.ne 21f
    add x4, x2, #1
    cmp x4, x20
    b.hs 3f
    ldrb w5, [x19, x4]
    sub w6, w5, #0x80
    cmp w6, #32
    b.lo 9f                         // C1 control U+0080..U+009F
    b 3f
21: cmp w3, #0xe2
    b.ne 22f
    add x4, x2, #2
    cmp x4, x20
    b.hs 3f
    ldrb w5, [x19, x2, lsl #0]
    add x5, x2, #1
    ldrb w6, [x19, x5]
    cmp w6, #0x80
    b.ne 3f
    ldrb w6, [x19, x4]
    cmp w6, #0xa8
    b.eq 9f
    cmp w6, #0xa9
    b.eq 9f
    b 3f
22: cmp w3, #0xef
    b.ne 3f
    add x4, x2, #2
    cmp x4, x20
    b.hs 3f
    add x5, x2, #1
    ldrb w6, [x19, x5]
    ldrb w7, [x19, x4]
    cmp w6, #0xbb
    b.ne 23f
    cmp w7, #0xbf
    b.eq 9f                         // BOM
    b 3f
23: cmp w6, #0xbf
    b.ne 3f
    cmp w7, #0xbe
    b.eq 9f
    cmp w7, #0xbf
    b.eq 9f
3:  add x2, x2, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// yj_strip_comment_info(x0 = p, x1 = n, x2 = STR *out_clean) -> x0 = flags (bit 0=had_cmt, bit 1=unclosed).
.p2align 2
yj_strip_comment_info:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov w9, #0                      // in_single
    mov w10, #0                     // in_double
    mov x11, #0                     // i
1:  cmp x11, x20
    b.hs 5f
    ldrb w12, [x19, x11]
    cbz w9, 2f
    cmp w12, #'\''
    b.ne 4f
    add x13, x11, #1
    cmp x13, x20
    b.hs 11f
    ldrb w14, [x19, x13]
    cmp w14, #'\''
    b.ne 11f
    add x11, x11, #2
    b 1b
11: mov w9, #0
    b 4f
2:  cbz w10, 3f
    cmp w12, #'\\'
    b.ne 21f
    add x13, x11, #1
    cmp x13, x20
    b.hs 7f                         // trailing backslash inside "..." -> unclosed
    add x11, x11, #2
    b 1b
21: cmp w12, #'"'
    b.ne 4f
    mov w10, #0
    b 4f
3:  cmp w12, #'\''
    b.ne 31f
    mov w9, #1
    b 4f
31: cmp w12, #'"'
    b.ne 32f
    mov w10, #1
    b 4f
32: cmp w12, #'#'
    b.ne 4f
    cbz x11, 6f
    sub x13, x11, #1
    ldrb w14, [x19, x13]
    cmp w14, #' '
    b.eq 6f
    cmp w14, #'\t'
    b.eq 6f
4:  add x11, x11, #1
    b 1b
5:  orr w13, w9, w10
    cbnz w13, 7f
    mov x0, x19
    mov x1, x20
    bl yj_trim_sp
    stp x0, x1, [x21]
    mov x0, #0
    b 10f
6:  mov x0, x19
    mov x1, x11
    bl yj_trim_sp
    stp x0, x1, [x21]
    mov x0, #1                      // had_comment
    b 10f
7:  stp x19, x20, [x21]
    mov x0, #2                      // unclosed
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// yj_find_colon(x0 = p, x1 = n) -> index of block mapping ':' outside quotes/brackets, or -1. Leaf.
.p2align 2
yj_find_colon:
    cbz x1, 9f
    ldrb w7, [x0]
    cmp w7, #'"'
    b.eq 0f
    cmp w7, #'\''
    b.eq 0f
    cmp w7, #'['
    b.eq 0f
    cmp w7, #'{'
    b.eq 0f
    // Plain block key: brackets/braces/quotes are ordinary characters (YAML 1.2 ns-plain-char in block-key)
    mov x6, #0
01: cmp x6, x1
    b.hs 9f
    ldrb w7, [x0, x6]
    cmp w7, #':'
    b.ne 02f
    add x8, x6, #1
    cmp x8, x1
    b.hs 8f
    ldrb w9, [x0, x8]
    cmp w9, #' '
    b.eq 8f
    cmp w9, #'\t'
    b.eq 8f
02: add x6, x6, #1
    b 01b
0:  mov w2, #0                      // in_single
    mov w3, #0                      // in_double
    mov x4, #0                      // bracket
    mov x5, #0                      // brace
    mov x6, #0                      // i
1:  cmp x6, x1
    b.hs 9f
    ldrb w7, [x0, x6]
    cbz w2, 2f
    cmp w7, #'\''
    b.ne 5f
    add x8, x6, #1
    cmp x8, x1
    b.hs 11f
    ldrb w9, [x0, x8]
    cmp w9, #'\''
    b.ne 11f
    add x6, x6, #2
    b 1b
11: mov w2, #0
    b 5f
2:  cbz w3, 3f
    cmp w7, #'\\'
    b.ne 21f
    add x6, x6, #2
    b 1b
21: cmp w7, #'"'
    b.ne 5f
    mov w3, #0
    b 5f
3:  cmp w7, #'\''
    b.ne 31f
    mov w2, #1
    b 5f
31: cmp w7, #'"'
    b.ne 32f
    mov w3, #1
    b 5f
32: cmp w7, #'['
    b.ne 33f
    add x4, x4, #1
    b 5f
33: cmp w7, #']'
    b.ne 34f
    cbz x4, 9f
    sub x4, x4, #1
    b 5f
34: cmp w7, #'{'
    b.ne 35f
    add x5, x5, #1
    b 5f
35: cmp w7, #'}'
    b.ne 36f
    cbz x5, 9f
    sub x5, x5, #1
    b 5f
36: cmp w7, #':'
    b.ne 5f
    orr x8, x4, x5
    cbnz x8, 5f
    add x8, x6, #1
    cmp x8, x1
    b.hs 8f
    ldrb w9, [x0, x8]
    cmp w9, #' '
    b.eq 8f
    cmp w9, #'\t'
    b.eq 8f
5:  add x6, x6, #1
    b 1b
8:  mov x0, x6
    ret
9:  mov x0, #-1
    ret

// yj_take_dquote(x0 = p, x1 = n, x2 = start, x3 = STR *out_quoted) -> end_idx or -1.
.p2align 2
yj_take_dquote:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'"'
    b.ne 9f
    add x10, x21, #1                // i
1:  cmp x10, x20
    b.hs 9f
    ldrb w9, [x19, x10]
    cmp w9, #32
    b.lo 9f
    cmp w9, #'"'
    b.eq 8f
    cmp w9, #'\\'
    b.ne 4f
    add x11, x10, #1
    cmp x11, x20
    b.hs 9f
    ldrb w12, [x19, x11]
    cmp w12, #'"'
    b.eq 2f
    cmp w12, #'\\'
    b.eq 2f
    cmp w12, #'/'
    b.eq 2f
    cmp w12, #'b'
    b.eq 2f
    cmp w12, #'f'
    b.eq 2f
    cmp w12, #'n'
    b.eq 2f
    cmp w12, #'r'
    b.eq 2f
    cmp w12, #'t'
    b.eq 2f
    cmp w12, #'u'
    b.ne 9f
    add x13, x10, #5
    cmp x13, x20
    b.hs 9f
    mov x14, #2
3:  add x15, x10, x14
    ldrb w0, [x19, x15]
    bl yj_hex_val
    tbnz x0, #63, 9f
    add x14, x14, #1
    cmp x14, #6
    b.lo 3b
    add x10, x10, #6
    b 1b
2:  add x10, x10, #2
    b 1b
4:  add x10, x10, #1
    b 1b
8:  add x10, x10, #1                // end
    add x9, x19, x21
    sub x11, x10, x21
    stp x9, x11, [x22]
    mov x0, x10
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// yj_take_squote(x0 = p, x1 = n, x2 = start, x3 = STR *out_raw) -> end_idx or -1.
.p2align 2
yj_take_squote:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56..79] = YJV buf (24B)
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    add x9, sp, #56
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    cmp x21, x20
    b.hs 9f
    ldrb w9, [x19, x21]
    cmp w9, #'\''
    b.ne 9f
    add x23, x21, #1
1:  cmp x23, x20
    b.hs 9f
    ldrb w9, [x19, x23]
    cmp w9, #'\''
    b.ne 2f
    add x10, x23, #1
    cmp x10, x20
    b.hs 8f
    ldrb w11, [x19, x10]
    cmp w11, #'\''
    b.ne 8f
    add x0, sp, #56
    mov w1, #'\''
    bl yj_buf_push_b
    add x23, x23, #2
    b 1b
2:  add x0, sp, #56
    mov w1, w9
    bl yj_buf_push_b
    add x23, x23, #1
    b 1b
8:  add x23, x23, #1
    ldp x9, x10, [sp, #56]
    stp x9, x10, [x22]
    mov x0, x23
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// yj_norm_number(x0 = p, x1 = n, x2 = STR *out) -> 1 valid YAML 1.2 number, 0 not.
.p2align 2
yj_norm_number:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] = YJV outbuf (24B)
    // [sp, #104] = frac_len, [sp, #112] = exp_start, [sp, #120] = exp_len
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0                     // neg
    mov x9, #0                      // i
    cbz x20, 9f
    ldrb w10, [x19]
    cmp w10, #'-'
    b.ne 1f
    mov x22, #1
    mov x9, #1
    b 2f
1:  cmp w10, #'+'
    b.ne 2f
    mov x9, #1
2:  cmp x9, x20
    b.hs 9f
    mov x23, x9                     // int_start
21: cmp x9, x20
    b.hs 22f
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.hs 22f
    add x9, x9, #1
    b 21b
22: sub x24, x9, x23                // int_len
    mov x25, #0                     // bit 0=has_dot, bit 1=has_exp, bit 2=exp_neg
    mov x26, #0                     // frac_start
    str xzr, [sp, #104]             // frac_len
    stp xzr, xzr, [sp, #112]        // exp_start, exp_len
    cmp x9, x20
    b.hs 3f
    ldrb w10, [x19, x9]
    cmp w10, #'.'
    b.ne 3f
    orr x25, x25, #1
    add x9, x9, #1
    mov x26, x9
23: cmp x9, x20
    b.hs 24f
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.hs 24f
    add x9, x9, #1
    b 23b
24: sub x10, x9, x26
    str x10, [sp, #104]
3:  ldr x10, [sp, #104]
    orr x11, x24, x10
    cbz x11, 9f
    cmp x9, x20
    b.hs 4f
    ldrb w10, [x19, x9]
    orr w10, w10, #0x20
    cmp w10, #'e'
    b.ne 4f
    orr x25, x25, #2
    add x9, x9, #1
    cmp x9, x20
    b.hs 9f
    ldrb w10, [x19, x9]
    cmp w10, #'-'
    b.ne 31f
    orr x25, x25, #4
    add x9, x9, #1
    b 32f
31: cmp w10, #'+'
    b.ne 32f
    add x9, x9, #1
32: mov x12, x9
33: cmp x9, x20
    b.hs 34f
    ldrb w10, [x19, x9]
    sub w11, w10, #'0'
    cmp w11, #10
    b.hs 34f
    add x9, x9, #1
    b 33b
34: sub x13, x9, x12
    cbz x13, 9f
    stp x12, x13, [sp, #112]
4:  cmp x9, x20
    b.ne 9f
    add x9, sp, #80
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    tst x25, #3
    b.ne 5f
    // Pure integer: YAML 1.2 rejects multi-digit leading zero as integer
    cmp x24, #1
    b.ls 41f
    ldrb w10, [x19, x23]
    cmp w10, #'0'
    b.eq 9f
41: cbz x22, 42f
    add x0, sp, #80
    mov w1, #'-'
    bl yj_buf_push_b
42: add x0, sp, #80
    add x1, x19, x23
    mov x2, x24
    bl yj_buf_push
    b 8f
5:  // Float / scientific -> valid RFC 8259 JSON number (canonicalized later by jsonv_canonical)
    cbz x22, 51f
    add x0, sp, #80
    mov w1, #'-'
    bl yj_buf_push_b
51: cbnz x24, 52f
    add x0, sp, #80
    mov w1, #'0'
    bl yj_buf_push_b
    b 54f
52: // Skip redundant leading zeros in int_part (keep at least 1 digit)
    mov x9, #0
    sub x10, x24, #1
53: cmp x9, x10
    b.hs 535f
    add x11, x23, x9
    ldrb w12, [x19, x11]
    cmp w12, #'0'
    b.ne 535f
    add x9, x9, #1
    b 53b
535: add x0, sp, #80
    add x1, x19, x23
    add x1, x1, x9
    sub x2, x24, x9
    bl yj_buf_push
54: tbz x25, #0, 56f                // has_dot
    add x0, sp, #80
    mov w1, #'.'
    bl yj_buf_push_b
    ldr x2, [sp, #104]              // frac_len
    cbnz x2, 55f
    add x0, sp, #80
    mov w1, #'0'
    bl yj_buf_push_b
    b 56f
55: add x0, sp, #80
    add x1, x19, x26
    bl yj_buf_push
56: tbz x25, #1, 8f                 // has_exp
    add x0, sp, #80
    mov w1, #'e'
    bl yj_buf_push_b
    tbz x25, #2, 57f                // exp_neg
    add x0, sp, #80
    mov w1, #'-'
    bl yj_buf_push_b
57: add x0, sp, #80
    ldp x9, x2, [sp, #112]
    add x1, x19, x9
    bl yj_buf_push
8:  ldp x9, x10, [sp, #80]
    stp x9, x10, [x21]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// yj_plain_scalar(x0 = p, x1 = n, x2 = STR *out, x3 = in_flow) -> 0 ok, -1 err.
.p2align 2
yj_plain_scalar:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87] = YJV buf (24B)
    mov x21, x2                     // out
    mov x23, x3                     // in_flow
    bl yj_trim_sp
    mov x19, x0
    mov x20, x1
    cbnz x20, 1f
    ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x21]
    b .yps_ok
1:  // Reject 65..128-bit integer rejected by serde_norway
    mov x0, x19
    mov x1, x20
    bl SYM(yaml_is_int128_rejected)
    cbnz x0, .yps_err
    // First-byte indicator check (YAML 1.2 ns-plain-first)
    ldrb w22, [x19]                 // first
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl yj_plain_first_ok
    cbz x0, .yps_err
    // Flow punctuation (, [ ] { }) forbidden only inside flow containers (in_flow != 0)
    cbz x23, 2f
    mov x0, x19
    mov x1, x20
    bl yj_has_flow_punct
    cbnz x0, .yps_err
2:  mov x0, x19
    mov x1, x20
    mov x2, x23
    bl yj_has_plain_colon
    cbnz x0, .yps_err

    // null / Null / NULL / ~
    cmp x20, #1
    b.ne 21f
    cmp w22, #'~'
    b.eq .yps_null
21: mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_null
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_null
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_Null
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_null
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_NULL
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_null

    // true / True / TRUE
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_true
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_true
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_True
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_true
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_TRUE
    mov x3, #4
    bl yj_memeq
    cbnz x0, .yps_true

    // false / False / FALSE
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_false
    mov x3, #5
    bl yj_memeq
    cbnz x0, .yps_false
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_False
    mov x3, #5
    bl yj_memeq
    cbnz x0, .yps_false
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_FALSE
    mov x3, #5
    bl yj_memeq
    cbnz x0, .yps_false

    // .inf / +.inf / -.inf / .nan (ASCII ci) -> null (serde_json::to_string on non-finite f64)
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_inf
    mov x3, #4
    bl yj_memeq_ci
    cbnz x0, .yps_null
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_pinf
    mov x3, #5
    bl yj_memeq_ci
    cbnz x0, .yps_null
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_ninf
    mov x3, #5
    bl yj_memeq_ci
    cbnz x0, .yps_null
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_nan
    mov x3, #4
    bl yj_memeq_ci
    cbnz x0, .yps_null

    // YAML 1.2 unsigned hex (0x...) and octal (0o...)
    cmp x20, #3
    b.lo 4f
    cmp w22, #'0'
    b.ne 4f
    ldrb w9, [x19, #1]
    cmp w9, #'x'
    b.ne 35f
    mov x10, #0                     // val
    mov x11, #2                     // i
    mov x13, #0                     // overflowed
31: cmp x11, x20
    b.hs 32f
    ldrb w0, [x19, x11]
    bl yj_hex_val
    tbnz x0, #63, 5f                // non-hex char (e.g. 0x[0], 0xZZ) -> plain string
    lsr x12, x10, #60
    cbz x12, 315f
    mov x13, #1
315: lsl x10, x10, #4
    orr x10, x10, x0
    add x11, x11, #1
    b 31b
32: cbnz x13, .yps_err              // pure hex literal exceeding u64 -> err
    b 33f
35: cmp w9, #'o'
    b.ne 4f
    mov x10, #0
    mov x11, #2
    mov x13, #0
36: cmp x11, x20
    b.hs 37f
    ldrb w9, [x19, x11]
    sub w9, w9, #'0'
    cmp w9, #8
    b.hs 5f                         // non-octal char (e.g. 0o88) -> plain string
    lsr x12, x10, #61
    cbz x12, 365f
    mov x13, #1
365: lsl x10, x10, #3
    uxtw x9, w9
    orr x10, x10, x9
    add x11, x11, #1
    b 36b
37: cbnz x13, .yps_err
33: add x9, sp, #64
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #64
    mov x1, x10
    bl yj_buf_push_u64
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x21]
    b .yps_ok

4:  // Number-like start (+, -, ., 0..9): valid YAML 1.2 number or fall through to plain string
    cmp w22, #'+'
    b.eq 41f
    cmp w22, #'-'
    b.eq 41f
    cmp w22, #'.'
    b.eq 41f
    sub w9, w22, #'0'
    cmp w9, #10
    b.hs 5f
41: mov x0, x19
    mov x1, x20
    mov x2, x21
    bl yj_norm_number
    cbnz x0, .yps_ok

5:  // Plain string -> JSON quoted
    add x9, sp, #64
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #64
    mov x1, x19
    mov x2, x20
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x21]
    b .yps_ok

.yps_null:
    ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x21]
    b .yps_ok
.yps_true:
    ADDR x9, yj_lit_true
    mov x10, #4
    stp x9, x10, [x21]
    b .yps_ok
.yps_false:
    ADDR x9, yj_lit_false
    mov x10, #5
    stp x9, x10, [x21]
.yps_ok:
    mov x0, #0
    b .yps_ret
.yps_err:
    mov x0, #-1
.yps_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// yj_key_to_json(x0 = p, x1 = n, x2 = STR *out, x3 = in_flow) -> 0 ok, -1 err.
.p2align 2
yj_key_to_json:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..87] = YJV buf (24B)
    // [sp, #88..103] = STR raw
    mov x21, x2
    mov x23, x3
    bl yj_trim_sp
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    ldrb w22, [x19]
    cmp w22, #'"'
    b.ne 1f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    mov x3, x21
    bl yj_take_dquote
    cmp x0, x20
    b.ne 9f
    b 8f
1:  cmp w22, #'\''
    b.ne 2f
    mov x0, x19
    mov x1, x20
    mov x2, #0
    add x3, sp, #88
    bl yj_take_squote
    cmp x0, x20
    b.ne 9f
    add x9, sp, #64
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #64
    ldp x1, x2, [sp, #88]
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x21]
    b 8f
2:  // Literal "<<" merge key -> "\"<<\"" (matches serde_yml::Value)
    cmp x20, #2
    b.ne 3f
    ldrb w9, [x19]
    cmp w9, #'<'
    b.ne 3f
    ldrb w9, [x19, #1]
    cmp w9, #'<'
    b.eq 7f
3:  mov x0, x19
    mov x1, x20
    mov x2, x23
    bl yj_plain_first_ok
    cbz x0, 9f
    cbz x23, 31f
    mov x0, x19
    mov x1, x20
    bl yj_has_flow_punct
    cbnz x0, 9f
31: mov x0, x19
    mov x1, x20
    mov x2, x23
    bl yj_has_plain_colon
    cbnz x0, 9f
    // Refuse typed keys (numbers / null / true / false)
    cmp w22, #'+'
    b.eq 9f
    cmp w22, #'-'
    b.eq 9f
    cmp w22, #'.'
    b.eq 9f
    cmp w22, #'~'
    b.eq 9f
    sub w9, w22, #'0'
    cmp w9, #10
    b.lo 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_null
    mov x3, #4
    bl yj_memeq_ci
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_true
    mov x3, #4
    bl yj_memeq_ci
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    ADDR x2, yj_lit_false
    mov x3, #5
    bl yj_memeq_ci
    cbnz x0, 9f
7:  add x9, sp, #64
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #64
    mov x1, x19
    mov x2, x20
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #64]
    stp x9, x10, [x21]
8:  mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// yj_split_anchor(x0 = p, x1 = n, w2 = unclosed, x3 = STR *out_name, x4 = STR *out_rest) -> 0 ok, -1 err.
.p2align 2
yj_split_anchor:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov w21, w2
    mov x22, x3
    mov x23, x4
    stp xzr, xzr, [x22]
    cbz w21, 1f
    bl yj_trim_lead_sp
    b 2f
1:  bl yj_trim_sp
2:  mov x19, x0
    mov x20, x1
    cbz x20, 7f
    ldrb w9, [x19]
    cmp w9, #'&'
    b.ne 7f
    mov x9, #1
3:  cmp x9, x20
    b.hs 4f
    ldrb w0, [x19, x9]
    bl yj_is_anchor_char
    cbz x0, 4f
    add x9, x9, #1
    b 3b
4:  cmp x9, #1
    b.eq 9f
    add x10, x19, #1
    sub x11, x9, #1
    stp x10, x11, [x22]
    add x0, x19, x9
    sub x1, x20, x9
    cbz x1, 6f
    ldrb w12, [x0]
    cmp w12, #' '
    b.eq 5f
    cmp w12, #'\t'
    b.ne 9f
5:  cbz w21, 51f
    bl yj_trim_lead_sp
    b 6f
51: bl yj_trim_sp
6:  stp x0, x1, [x23]
    mov x0, #0
    b 10f
7:  stp x19, x20, [x23]
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 3: Flow values & inline values
// ============================================================================

// yj_skip_ws_idx(x0 = p, x1 = n, x2 = i) -> x0 = new_i. Leaf.
.p2align 2
yj_skip_ws_idx:
1:  cmp x2, x1
    b.hs 2f
    ldrb w3, [x0, x2]
    cmp w3, #' '
    b.eq 11f
    cmp w3, #'\t'
    b.ne 2f
11: add x2, x2, #1
    b 1b
2:  mov x0, x2
    ret

// yj_parse_flow_val(x0 = YJ_CTX *c, x1 = p, x2 = n, x3 = start, x4 = depth, x5 = STR *out) -> end_idx or -1.
.p2align 2
yj_parse_flow_val:
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV outbuf (24B)
    // [sp, #120..143] = YJV seen keys (24B, 16B STR each)
    // [sp, #144..159] = STR tmp1 (key / raw)
    // [sp, #160..175] = STR tmp2 (val)
    // [sp, #176..183] = out* (x5)
    // [sp, #184..191] = is_quoted_key / first_item
    // [sp, #192..199] = scratch
    mov x19, x0                     // ctx
    mov x20, x1                     // p
    mov x21, x2                     // n
    mov x22, x4                     // depth (low 32) | (in_flow << 32)
    str x5, [sp, #176]              // out*
    cmp w22, #YJ_MAX_DEPTH
    b.hi .yfv_err
    mov x0, x20
    mov x1, x21
    mov x2, x3
    bl yj_skip_ws_idx
    mov x23, x0                     // i
    cmp x23, x21
    b.hs .yfv_err
    ldrb w24, [x20, x23]

    // Alias *name
    cmp w24, #'*'
    b.ne 1f
    add x25, x23, #1
101: cmp x25, x21
    b.hs 102f
    ldrb w0, [x20, x25]
    bl yj_is_anchor_char
    cbz x0, 102f
    add x25, x25, #1
    b 101b
102: add x9, x23, #1
    cmp x25, x9
    b.eq .yfv_err
    mov x0, x19
    add x1, x20, x9
    sub x2, x25, x9
    ldr x3, [sp, #176]
    bl yj_anchor_get
    cbz x0, .yfv_err
    mov x0, x25
    b .yfv_ret

1:  // Anchor &name val
    cmp w24, #'&'
    b.ne 2f
    add x25, x23, #1
11: cmp x25, x21
    b.hs 12f
    ldrb w0, [x20, x25]
    bl yj_is_anchor_char
    cbz x0, 12f
    add x25, x25, #1
    b 11b
12: add x9, x23, #1
    cmp x25, x9
    b.eq .yfv_err
    add x26, x20, x9                // name_p
    sub x27, x25, x9                // name_n
    mov x0, x20
    mov x1, x21
    mov x2, x25
    bl yj_skip_ws_idx
    mov x3, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x4, x22, #1
    ldr x5, [sp, #176]
    bl yj_parse_flow_val
    tbnz x0, #63, .yfv_err
    mov x28, x0                     // after
    ldr x9, [sp, #176]
    mov x0, x19
    mov x1, x26
    mov x2, x27
    ldp x3, x4, [x9]
    bl yj_anchor_set
    mov x0, x28
    b .yfv_ret

2:  // Double-quoted
    cmp w24, #'"'
    b.ne 3f
    mov x0, x20
    mov x1, x21
    mov x2, x23
    ldr x3, [sp, #176]
    bl yj_take_dquote
    b .yfv_ret

3:  // Single-quoted
    cmp w24, #'\''
    b.ne 4f
    mov x0, x20
    mov x1, x21
    mov x2, x23
    add x3, sp, #144
    bl yj_take_squote
    tbnz x0, #63, .yfv_err
    mov x25, x0
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl yj_buf_push_quoted
    ldr x9, [sp, #176]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    mov x0, x25
    b .yfv_ret

4:  // Flow sequence [...]
    cmp w24, #'['
    b.ne 5f
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #96
    mov w1, #'['
    bl yj_buf_push_b
    mov x0, x20
    mov x1, x21
    add x2, x23, #1
    bl yj_skip_ws_idx
    mov x25, x0                     // cur
    cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    cmp w9, #']'
    b.ne 41f
    add x0, sp, #96
    mov w1, #']'
    bl yj_buf_push_b
    add x25, x25, #1
    b 48f
41: mov x26, #1                     // first_item
42: cbnz x26, 43f
    add x0, sp, #96
    mov w1, #','
    bl yj_buf_push_b
43: mov x26, #0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x25
    add x4, x22, #1
    mov x9, #1
    lsl x9, x9, #32
    orr x4, x4, x9                  // in_flow = 1 inside [...]
    add x5, sp, #160
    bl yj_parse_flow_val
    tbnz x0, #63, .yfv_err
    mov x25, x0
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl yj_buf_push
    mov x0, x20
    mov x1, x21
    mov x2, x25
    bl yj_skip_ws_idx
    mov x25, x0
    cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    cmp w9, #']'
    b.ne 44f
    add x0, sp, #96
    mov w1, #']'
    bl yj_buf_push_b
    add x25, x25, #1
    b 48f
44: cmp w9, #','
    b.ne .yfv_err
    mov x0, x20
    mov x1, x21
    add x2, x25, #1
    bl yj_skip_ws_idx
    mov x25, x0
    b 42b
48: ldr x9, [sp, #176]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    mov x0, x25
    b .yfv_ret

5:  // Flow mapping {...}
    cmp w24, #'{'
    b.ne 6f
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #96
    mov w1, #'{'
    bl yj_buf_push_b
    mov x0, x20
    mov x1, x21
    add x2, x23, #1
    bl yj_skip_ws_idx
    mov x25, x0                     // cur
    cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    cmp w9, #'}'
    b.ne 51f
    add x0, sp, #96
    mov w1, #'}'
    bl yj_buf_push_b
    add x25, x25, #1
    b 58f
51: mov x26, #1                     // first_item
52: cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    mov x10, #0                     // is_quoted_key
    cmp w9, #'"'
    b.ne 521f
    mov x10, #1
    str x10, [sp, #184]
    mov x0, x20
    mov x1, x21
    mov x2, x25
    add x3, sp, #144
    bl yj_take_dquote
    tbnz x0, #63, .yfv_err
    mov x25, x0
    b 525f
521: cmp w9, #'\''
    b.ne 522f
    mov x10, #1
    str x10, [sp, #184]
    mov x0, x20
    mov x1, x21
    mov x2, x25
    add x3, sp, #160
    bl yj_take_squote
    tbnz x0, #63, .yfv_err
    mov x25, x0
    // Quote single-quoted key into sp+144 using small temp YJV at sp+192? No, use arena? Wait: allocate 24B YJV in arena!
    mov x0, #YJV_SIZE
    bl SYM(arena_alloc)
    mov x27, x0
    stp xzr, xzr, [x27]
    str xzr, [x27, #16]
    mov x0, x27
    ldp x1, x2, [sp, #160]
    bl yj_buf_push_quoted
    ldp x9, x10, [x27]
    stp x9, x10, [sp, #144]
    b 525f
522: str xzr, [sp, #184]
    mov x27, x25
523: cmp x27, x21
    b.hs 524f
    ldrb w9, [x20, x27]
    cmp w9, #':'
    b.eq 524f
    cmp w9, #','
    b.eq 524f
    cmp w9, #'}'
    b.eq 524f
    add x27, x27, #1
    b 523b
524: add x0, x20, x25
    sub x1, x27, x25
    add x2, sp, #144
    mov x3, #1                      // in_flow = 1 inside {...}
    bl yj_key_to_json
    cbnz x0, .yfv_err
    mov x25, x27
525: // Duplicate key check
    ldp x27, x28, [sp, #120]
    mov x9, #0
526: cmp x9, x28
    b.hs 527f
    str x9, [sp, #192]
    add x10, x27, x9, lsl #4
    ldp x0, x1, [x10]
    ldp x2, x3, [sp, #144]
    bl yj_memeq
    ldr x9, [sp, #192]
    cbnz x0, .yfv_err
    add x9, x9, #1
    b 526b
527: add x0, sp, #120
    mov x1, #16
    bl yj_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
    // Expect ':'
    mov x0, x20
    mov x1, x21
    mov x2, x25
    bl yj_skip_ws_idx
    mov x25, x0
    cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    cmp w9, #':'
    b.ne .yfv_err
    ldr x10, [sp, #184]
    cbnz x10, 528f
    add x11, x25, #1
    cmp x11, x21
    b.hs .yfv_err
    ldrb w12, [x20, x11]
    cmp w12, #' '
    b.eq 528f
    cmp w12, #'\t'
    b.ne .yfv_err
528: mov x0, x20
    mov x1, x21
    add x2, x25, #1
    bl yj_skip_ws_idx
    mov x3, x0
    mov x0, x19
    mov x1, x20
    mov x2, x21
    add x4, x22, #1
    mov x9, #1
    lsl x9, x9, #32
    orr x4, x4, x9                  // in_flow = 1 inside {...}
    add x5, sp, #160
    bl yj_parse_flow_val
    tbnz x0, #63, .yfv_err
    mov x25, x0
    cbnz x26, 529f
    add x0, sp, #96
    mov w1, #','
    bl yj_buf_push_b
529: mov x26, #0
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl yj_buf_push
    add x0, sp, #96
    mov w1, #':'
    bl yj_buf_push_b
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl yj_buf_push
    mov x0, x20
    mov x1, x21
    mov x2, x25
    bl yj_skip_ws_idx
    mov x25, x0
    cmp x25, x21
    b.hs .yfv_err
    ldrb w9, [x20, x25]
    cmp w9, #'}'
    b.ne 530f
    add x0, sp, #96
    mov w1, #'}'
    bl yj_buf_push_b
    add x25, x25, #1
    b 58f
530: cmp w9, #','
    b.ne .yfv_err
    mov x0, x20
    mov x1, x21
    add x2, x25, #1
    bl yj_skip_ws_idx
    mov x25, x0
    b 52b
58: ldr x9, [sp, #176]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    mov x0, x25
    b .yfv_ret

6:  // Plain scalar: in block context runs to end of line; in flow context stops at ',', ']', '}'
    tbz x22, #32, 615f
    mov x25, x23
61: cmp x25, x21
    b.hs 62f
    ldrb w9, [x20, x25]
    cmp w9, #','
    b.eq 62f
    cmp w9, #']'
    b.eq 62f
    cmp w9, #'}'
    b.eq 62f
    add x25, x25, #1
    b 61b
615: mov x25, x21
62: add x0, x20, x23
    sub x1, x25, x23
    bl yj_trim_sp
    cbz x1, .yfv_err
    ldr x2, [sp, #176]
    lsr x3, x22, #32
    bl yj_plain_scalar
    cbnz x0, .yfv_err
    mov x0, x25
    b .yfv_ret

.yfv_err:
    mov x0, #-1
.yfv_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret

// yj_parse_inline_val(x0 = YJ_CTX *c, x1 = p, x2 = n, x3 = depth, x4 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_inline_val:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ctx
    mov x22, x3                     // depth
    mov x23, x4                     // out
    mov x0, x1
    mov x1, x2
    bl yj_trim_sp
    mov x20, x0
    mov x21, x1
    cbnz x21, 1f
    ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x23]
    mov x0, #0
    b 10f
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #0
    mov x4, x22
    mov x5, x23
    bl yj_parse_flow_val
    tbnz x0, #63, 9f
    mov x2, x0
    mov x0, x20
    mov x1, x21
    bl yj_skip_ws_idx
    cmp x0, x21
    b.ne 9f
    mov x0, #0
    b 10f
9:  mov x0, #-1
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ============================================================================
// SECTION 4: Multiline quoted scalars, block scalars, block map/seq/doc
// ============================================================================

// yj_read_hex_u32(x0 = p, x1 = n, x2 = start, x3 = count) -> x0 = cp (0..0xffffffff) or -1.
.p2align 2
yj_read_hex_u32:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    add x9, x2, x3
    cmp x9, x1
    b.hi 9f
    mov x19, x0
    mov x20, x2
    mov x21, x3
    mov x22, #0                     // acc
1:  cbz x21, 8f
    ldrb w0, [x19, x20]
    bl yj_hex_val
    tbnz x0, #63, 9f
    lsl x22, x22, #4
    orr x22, x22, x0
    add x20, x20, #1
    sub x21, x21, #1
    b 1b
8:  mov x0, x22
    b 10f
9:  mov x0, #-1
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// yj_is_doc_marker_line(x0 = p, x1 = n) -> 1 if exact "---" or "...", else 0. Leaf.
.p2align 2
yj_is_doc_marker_line:
    cmp x1, #3
    b.ne 9f
    ldrb w2, [x0]
    ldrb w3, [x0, #1]
    ldrb w4, [x0, #2]
    cmp w2, #'-'
    b.ne 1f
    cmp w3, #'-'
    b.ne 9f
    cmp w4, #'-'
    b.eq 8f
    b 9f
1:  cmp w2, #'.'
    b.ne 9f
    cmp w3, #'.'
    b.ne 9f
    cmp w4, #'.'
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// yj_parse_ml_dquote(x0 = YJ_CTX *c, x1 = const YJ_HDR *h, x2 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_ml_dquote:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV buf (raw unescaped bytes)
    // [sp, #120..143] = YJV out_q (quoted JSON)
    // [sp, #144..159] = STR tail_clean
    // [sp, #160] = trailing_ws, [sp, #168] = escaped_break
    mov x19, x0                     // ctx
    mov x20, x1                     // hdr
    mov x21, x2                     // out
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    ldp x23, x24, [x20, #YJH_RAW_P] // first_rest
    cbz x24, .ymd_err
    ldrb w9, [x23]
    cmp w9, #'"'
    b.ne .ymd_err
    ldr x22, [x20, #YJH_LINE]       // cur_r_idx
    add x23, x23, #1                // cur_slice_p
    sub x24, x24, #1                // cur_slice_n

.ymd_loop:
    mov x25, #0                     // i
    stp xzr, xzr, [sp, #160]        // trailing_ws=0, escaped_break=0
.ymd_ch:
    cmp x25, x24
    b.hs .ymd_eol
    ldrb w26, [x23, x25]
    cmp w26, #32
    b.hs 1f
    cmp w26, #9
    b.ne .ymd_err
1:  cmp w26, #'"'
    b.ne 2f
    // Closing quote: tail must have no non-comment tokens
    add x0, x23, x25
    add x0, x0, #1
    sub x1, x24, x25
    sub x1, x1, #1
    add x2, sp, #144
    bl yj_strip_comment_info
    tbnz x0, #1, .ymd_err           // unclosed
    ldr x9, [sp, #152]
    cbnz x9, .ymd_err               // trailing token
    // Advance ctx->pos past all YJL with line_idx <= cur_r_idx
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
11: cmp x11, x10
    b.hs 12f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IDX]
    cmp x14, x22
    b.hi 12f
    add x11, x11, #1
    b 11b
12: str x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 13f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    ldr x15, [x20, #YJH_PARENT_IND]
    cmp x15, x14
    b.lo .ymd_err
13: add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #120
    ldp x1, x2, [sp, #96]
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x21]
    mov x0, #0
    b .ymd_ret

2:  cmp w26, #'\\'
    b.ne 3f
    add x9, x25, #1
    cmp x9, x24
    b.lo 21f
    mov x10, #1
    str x10, [sp, #168]             // escaped_break = 1
    b .ymd_eol
21: ldrb w27, [x23, x9]
    str xzr, [sp, #160]             // trailing_ws = 0
    cmp w27, #'"'
    b.eq 22f
    cmp w27, #'\\'
    b.eq 22f
    cmp w27, #'/'
    b.eq 22f
    cmp w27, #' '
    b.eq 22f
    cmp w27, #'b'
    mov w28, #8
    b.eq 23f
    cmp w27, #'f'
    mov w28, #12
    b.eq 23f
    cmp w27, #'n'
    mov w28, #10
    b.eq 23f
    cmp w27, #'r'
    mov w28, #13
    b.eq 23f
    cmp w27, #'t'
    mov w28, #9
    b.eq 23f
    cmp w27, #9
    mov w28, #9
    b.eq 23f
    cmp w27, #'0'
    mov w28, #0
    b.eq 23f
    cmp w27, #'a'
    mov w28, #7
    b.eq 23f
    cmp w27, #'v'
    mov w28, #11
    b.eq 23f
    cmp w27, #'e'
    mov w28, #27
    b.eq 23f
    cmp w27, #'N'
    mov w28, #0x85
    b.eq 24f
    cmp w27, #'_'
    mov w28, #0xa0
    b.eq 24f
    cmp w27, #'L'
    mov w28, #0x2028
    b.eq 24f
    cmp w27, #'P'
    mov w28, #0x2029
    b.eq 24f
    cmp w27, #'x'
    mov x28, #2
    b.eq 25f
    cmp w27, #'u'
    mov x28, #4
    b.eq 25f
    cmp w27, #'U'
    mov x28, #8
    b.eq 25f
    b .ymd_err
22: mov w28, w27
23: add x0, sp, #96
    mov w1, w28
    bl yj_buf_push_b
    add x25, x25, #2
    b .ymd_ch
24: add x0, sp, #96
    mov w1, w28
    bl yj_buf_push_utf8
    cbz x0, .ymd_err
    add x25, x25, #2
    b .ymd_ch
25: mov x0, x23
    mov x1, x24
    add x2, x25, #2
    mov x3, x28
    bl yj_read_hex_u32
    tbnz x0, #63, .ymd_err
    mov w1, w0
    add x0, sp, #96
    bl yj_buf_push_utf8
    cbz x0, .ymd_err
    add x25, x25, #2
    add x25, x25, x28
    b .ymd_ch

3:  add x0, sp, #96
    mov w1, w26
    bl yj_buf_push_b
    cmp w26, #' '
    b.eq 31f
    cmp w26, #'\t'
    b.ne 32f
31: ldr x9, [sp, #160]
    add x9, x9, #1
    str x9, [sp, #160]
    b 33f
32: str xzr, [sp, #160]
33: add x25, x25, #1
    b .ymd_ch

.ymd_eol:
    ldr x9, [sp, #168]
    cbz x9, 5f
    // Escaped line break: skip leading spaces/tabs on next raw line
    add x22, x22, #1
    ldp x9, x10, [x19, #YJC_RAW]
    cmp x22, x10
    b.hs .ymd_err
    add x11, x9, x22, lsl #4
    ldp x26, x27, [x11]             // next_raw
    mov x0, x26
    mov x1, x27
    bl yj_line_spaces
    mov x28, x0                     // sp
    mov x9, x28                     // k
41: cmp x9, x27
    b.hs 42f
    ldrb w10, [x26, x9]
    cmp w10, #' '
    b.eq 411f
    cmp w10, #'\t'
    b.ne 42f
411: add x9, x9, #1
    b 41b
42: cmp x9, x27
    b.hs 43f
    cbnz x28, 421f
    mov x0, x26
    mov x1, x27
    bl yj_is_doc_marker_line
    cbnz x0, .ymd_err
421: ldr x10, [x20, #YJH_MIN_CONT]
    cmp x28, x10
    b.lo .ymd_err
43: add x23, x26, x9
    sub x24, x27, x9
    b .ymd_loop

5:  // Normal line break: strip trailing_ws from buf, count blank lines, fold break
    ldr x9, [sp, #(96 + YJV_LEN)]
    ldr x10, [sp, #160]
    sub x9, x9, x10
    str x9, [sp, #(96 + YJV_LEN)]
    mov x25, #0                     // blanks
    add x22, x22, #1
51: ldp x9, x10, [x19, #YJC_RAW]
    cmp x22, x10
    b.hs .ymd_err
    add x11, x9, x22, lsl #4
    ldp x26, x27, [x11]
    mov x0, x26
    mov x1, x27
    bl yj_line_spaces
    mov x28, x0                     // sp
    mov x9, x28                     // k
52: cmp x9, x27
    b.hs 53f
    ldrb w10, [x26, x9]
    cmp w10, #' '
    b.eq 521f
    cmp w10, #'\t'
    b.ne 53f
521: add x9, x9, #1
    b 52b
53: cmp x9, x27
    b.ne 54f
    add x25, x25, #1
    add x22, x22, #1
    b 51b
54: str x9, [sp, #160]              // save k
    cbnz x28, 541f
    mov x0, x26
    mov x1, x27
    bl yj_is_doc_marker_line
    cbnz x0, .ymd_err
541: ldr x10, [x20, #YJH_MIN_CONT]
    cmp x28, x10
    b.lo .ymd_err
    cbnz x25, 55f
    add x0, sp, #96
    mov w1, #' '
    bl yj_buf_push_b
    b 57f
55: cbz x25, 57f
    add x0, sp, #96
    mov w1, #10
    bl yj_buf_push_b
    sub x25, x25, #1
    b 55b
57: ldr x9, [sp, #160]
    add x23, x26, x9
    sub x24, x27, x9
    b .ymd_loop

.ymd_err:
    mov x0, #-1
.ymd_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// yj_parse_ml_squote(x0 = YJ_CTX *c, x1 = const YJ_HDR *h, x2 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_ml_squote:
    sub sp, sp, #176
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV buf
    // [sp, #120..143] = YJV out_q
    // [sp, #144..159] = STR tail_clean
    // [sp, #160] = trailing_ws / k
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    ldp x23, x24, [x20, #YJH_RAW_P]
    cbz x24, .yms_err
    ldrb w9, [x23]
    cmp w9, #'\''
    b.ne .yms_err
    ldr x22, [x20, #YJH_LINE]
    add x23, x23, #1
    sub x24, x24, #1

.yms_loop:
    mov x25, #0
    str xzr, [sp, #160]
.yms_ch:
    cmp x25, x24
    b.hs .yms_eol
    ldrb w26, [x23, x25]
    cmp w26, #'\''
    b.ne 3f
    add x9, x25, #1
    cmp x9, x24
    b.hs 1f
    ldrb w10, [x23, x9]
    cmp w10, #'\''
    b.ne 1f
    add x0, sp, #96
    mov w1, #'\''
    bl yj_buf_push_b
    str xzr, [sp, #160]
    add x25, x25, #2
    b .yms_ch
1:  add x0, x23, x25
    add x0, x0, #1
    sub x1, x24, x25
    sub x1, x1, #1
    add x2, sp, #144
    bl yj_strip_comment_info
    tbnz x0, #1, .yms_err
    ldr x9, [sp, #152]
    cbnz x9, .yms_err
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
11: cmp x11, x10
    b.hs 12f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IDX]
    cmp x14, x22
    b.hi 12f
    add x11, x11, #1
    b 11b
12: str x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 13f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    ldr x15, [x20, #YJH_PARENT_IND]
    cmp x15, x14
    b.lo .yms_err
13: add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #120
    ldp x1, x2, [sp, #96]
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #120]
    stp x9, x10, [x21]
    mov x0, #0
    b .yms_ret

3:  add x0, sp, #96
    mov w1, w26
    bl yj_buf_push_b
    cmp w26, #' '
    b.eq 31f
    cmp w26, #'\t'
    b.ne 32f
31: ldr x9, [sp, #160]
    add x9, x9, #1
    str x9, [sp, #160]
    b 33f
32: str xzr, [sp, #160]
33: add x25, x25, #1
    b .yms_ch

.yms_eol:
    ldr x9, [sp, #(96 + YJV_LEN)]
    ldr x10, [sp, #160]
    sub x9, x9, x10
    str x9, [sp, #(96 + YJV_LEN)]
    mov x25, #0
    add x22, x22, #1
51: ldp x9, x10, [x19, #YJC_RAW]
    cmp x22, x10
    b.hs .yms_err
    add x11, x9, x22, lsl #4
    ldp x26, x27, [x11]
    mov x0, x26
    mov x1, x27
    bl yj_line_spaces
    mov x28, x0
    mov x9, x28
52: cmp x9, x27
    b.hs 53f
    ldrb w10, [x26, x9]
    cmp w10, #' '
    b.eq 521f
    cmp w10, #'\t'
    b.ne 53f
521: add x9, x9, #1
    b 52b
53: cmp x9, x27
    b.ne 54f
    add x25, x25, #1
    add x22, x22, #1
    b 51b
54: str x9, [sp, #160]
    cbnz x28, 541f
    mov x0, x26
    mov x1, x27
    bl yj_is_doc_marker_line
    cbnz x0, .yms_err
541: ldr x10, [x20, #YJH_MIN_CONT]
    cmp x28, x10
    b.lo .yms_err
    cbnz x25, 55f
    add x0, sp, #96
    mov w1, #' '
    bl yj_buf_push_b
    b 57f
55: cbz x25, 57f
    add x0, sp, #96
    mov w1, #10
    bl yj_buf_push_b
    sub x25, x25, #1
    b 55b
57: ldr x9, [sp, #160]
    add x23, x26, x9
    sub x24, x27, x9
    b .yms_loop

.yms_err:
    mov x0, #-1
.yms_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #176
    ret

// yj_only_blanks_between(x0 = YJ_CTX *c, x1 = prev_idx, x2 = next_idx) -> 1 if all strictly between are blank, else 0.
.p2align 2
yj_only_blanks_between:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #YJC_RAW]
    add x21, x1, #1                 // k
    mov x22, x2                     // next_idx
1:  cmp x21, x22
    b.hs 8f
    cmp x21, x20
    b.hs 9f
    add x9, x19, x21, lsl #4
    ldp x0, x1, [x9]
    bl yj_is_blank_raw
    cbz x0, 9f
    add x21, x21, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// yj_parse_block_hdr(x0 = p, x1 = n) -> -1 if not block scalar header, else packed:
// bit 0 = is_folded, bits 1..2 = chomp (0 clip, 1 strip, 2 keep), bits 8..15 = explicit (0 none, 1..9). Leaf.
.p2align 2
yj_parse_block_hdr:
    cbz x1, 9f
    cmp x1, #3
    b.hi 9f
    ldrb w2, [x0]
    mov x3, #0
    cmp w2, #'|'
    b.eq 1f
    cmp w2, #'>'
    b.ne 9f
    mov x3, #1                      // is_folded
1:  mov x4, #-1                     // chomp (-1 unset)
    mov x5, #0                      // explicit
    mov x6, #1                      // i
2:  cmp x6, x1
    b.hs 5f
    ldrb w7, [x0, x6]
    cmp w7, #'-'
    b.ne 21f
    cmn x4, #1
    b.ne 9f
    mov x4, #1
    b 25f
21: cmp w7, #'+'
    b.ne 22f
    cmn x4, #1
    b.ne 9f
    mov x4, #2
    b 25f
22: sub w8, w7, #'1'
    cmp w8, #9
    b.hs 9f
    cbnz x5, 9f
    add w5, w8, #1
25: add x6, x6, #1
    b 2b
5:  cmn x4, #1
    csel x4, xzr, x4, eq            // default clip = 0
    orr x0, x3, x4, lsl #1
    orr x0, x0, x5, lsl #8
    ret
9:  mov x0, #-1
    ret

// yj_parse_block_scalar(x0 = YJ_CTX *c, x1 = hdr_line, x2 = parent_ind, x3 = packed, x4 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_block_scalar:
    sub sp, sp, #192
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV collected (16B STR each)
    // [sp, #120..143] = YJV body (bytes)
    // [sp, #144..167] = YJV out_q (quoted JSON)
    // [sp, #168] = out*, [sp, #176] = packed, [sp, #184] = parent_ind
    mov x19, x0                     // ctx
    add x20, x1, #1                 // r_idx = hdr_line + 1
    str x2, [sp, #184]              // parent_ind
    str x3, [sp, #176]              // packed
    str x4, [sp, #168]              // out*
    lsr x21, x3, #8                 // explicit (0..9)
    cbz x21, 1f
    add x21, x2, x21                // ci = parent_ind + explicit
    b 2f
1:  // Infer content_indent from first non-empty line
    mov x21, #-1                    // ci = unset
    mov x22, #0                     // max_empty_spaces
    mov x23, x20                    // scan
11: ldp x9, x10, [x19, #YJC_RAW]
    cmp x23, x10
    b.hs 2f
    add x11, x9, x23, lsl #4
    ldp x24, x25, [x11]
    mov x0, x24
    mov x1, x25
    bl yj_line_spaces
    cmp x0, x25
    b.ne 12f
    cmp x0, x22
    csel x22, x0, x22, hi
    add x23, x23, #1
    b 11b
12: ldr x9, [sp, #184]              // parent_ind
    cmp x0, x9
    b.ls 2f
    cmp x0, x22
    b.lo .ybs_err
    mov x21, x0

2:  tbnz x21, #63, 25f
    // Non-empty block scalar: collect lines with indent >= ci
    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
21: ldp x9, x10, [x19, #YJC_RAW]
    cmp x20, x10
    b.hs 3f
    add x11, x9, x20, lsl #4
    ldp x24, x25, [x11]
    mov x0, x24
    mov x1, x25
    bl yj_line_spaces
    cmp x0, x25
    b.ne 22f
    // All spaces
    add x0, sp, #96
    mov x1, #16
    bl yj_vec_push
    cmp x25, x21
    b.ls 211f
    add x9, x24, x21
    sub x10, x25, x21
    stp x9, x10, [x0]
    b 212f
211: stp xzr, xzr, [x0]
212: add x20, x20, #1
    b 21b
22: cmp x0, x21
    b.lo 3f
    add x0, sp, #96
    mov x1, #16
    bl yj_vec_push
    add x9, x24, x21
    sub x10, x25, x21
    stp x9, x10, [x0]
    add x20, x20, #1
    b 21b

25: // Empty block scalar (only blank lines)
    mov x22, #0                     // trail
251: ldp x9, x10, [x19, #YJC_RAW]
    cmp x20, x10
    b.hs 252f
    add x11, x9, x20, lsl #4
    ldp x24, x25, [x11]
    mov x0, x24
    mov x1, x25
    bl yj_line_spaces
    cmp x0, x25
    b.ne 252f
    add x22, x22, #1
    add x20, x20, #1
    b 251b
252: // Advance pos
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
253: cmp x11, x10
    b.hs 254f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IDX]
    cmp x14, x20
    b.hs 254f
    add x11, x11, #1
    b 253b
254: str x11, [x19, #YJC_POS]
    add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    ldr x9, [sp, #176]
    ubfx x9, x9, #1, #2             // chomp
    cmp x9, #2
    b.ne 7f
255: cbz x22, 7f
    add x0, sp, #120
    mov w1, #10
    bl yj_buf_push_b
    sub x22, x22, #1
    b 255b

3:  // Advance ctx->pos past all YJL with line_idx < r_idx
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
31: cmp x11, x10
    b.hs 32f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IDX]
    cmp x14, x20
    b.hs 32f
    add x11, x11, #1
    b 31b
32: str x11, [x19, #YJC_POS]
    // Trim trailing empty lines from collected
    ldp x22, x23, [sp, #96]         // ptr, len
    mov x24, #0                     // trail_empty
33: cbz x23, 34f
    sub x9, x23, #1
    add x10, x22, x9, lsl #4
    ldr x11, [x10, #8]
    cbnz x11, 34f
    mov x23, x9
    add x24, x24, #1
    b 33b
34: add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    cbz x23, 6f
    ldr x9, [sp, #176]
    tbnz x9, #0, 5f                 // is_folded
    // Literal '|'
    mov x25, #0
41: cmp x25, x23
    b.hs 59f
    cbz x25, 42f
    add x0, sp, #120
    mov w1, #10
    bl yj_buf_push_b
42: add x9, x22, x25, lsl #4
    add x0, sp, #120
    ldp x1, x2, [x9]
    bl yj_buf_push
    add x25, x25, #1
    b 41b

5:  // Folded '>'
    mov x25, #0
51: cmp x25, x23
    b.hs 59f
    add x9, x22, x25, lsl #4
    ldp x26, x27, [x9]              // cur
    add x0, sp, #120
    mov x1, x26
    mov x2, x27
    bl yj_buf_push
    add x28, x25, #1
    cmp x28, x23
    b.hs 58f
    // cur_more = cur.len != 0 && (cur[0] == ' ' || cur[0] == '\t')
    mov w9, #0
    cbz x27, 52f
    ldrb w10, [x26]
    cmp w10, #' '
    b.eq 511f
    cmp w10, #'\t'
    b.ne 52f
511: mov w9, #1
52: add x11, x22, x28, lsl #4
    ldp x12, x13, [x11]             // next
    mov w14, #0                     // next_more
    cbz x13, 53f
    ldrb w15, [x12]
    cmp w15, #' '
    b.eq 521f
    cmp w15, #'\t'
    b.ne 53f
521: mov w14, #1
53: // if cur.len==0 || cur_more || next_more -> '\n'
    cbz x27, 54f
    orr w10, w9, w14
    cbnz w10, 54f
    // else if next.len == 0 -> fold break away
    cbz x13, 58f
    // else -> ' '
    add x0, sp, #120
    mov w1, #' '
    bl yj_buf_push_b
    b 58f
54: add x0, sp, #120
    mov w1, #10
    bl yj_buf_push_b
58: add x25, x25, #1
    b 51b

59: // Trailing chomp for non-empty collected
    ldr x9, [sp, #176]
    ubfx x9, x9, #1, #2             // chomp
    cmp x9, #1
    b.eq 6f                         // strip
    add x0, sp, #120
    mov w1, #10
    bl yj_buf_push_b
6:  ldr x9, [sp, #176]
    ubfx x9, x9, #1, #2
    cmp x9, #2
    b.ne 7f                         // keep: emit trail_empty newlines
61: cbz x24, 7f
    add x0, sp, #120
    mov w1, #10
    bl yj_buf_push_b
    sub x24, x24, #1
    b 61b

7:  add x9, sp, #144
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #144
    ldp x1, x2, [sp, #120]
    bl yj_buf_push_quoted
    ldr x9, [sp, #168]
    ldp x10, x11, [sp, #144]
    stp x10, x11, [x9]
    mov x0, #0
    b .ybs_ret

.ybs_err:
    mov x0, #-1
.ybs_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #192
    ret

// yj_parse_val_after_hdr(x0 = YJ_CTX *c, x1 = const YJ_HDR *h, x2 = depth, x3 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_val_after_hdr:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111]  = STR anchor_name
    // [sp, #112..127] = STR rest
    // [sp, #128..175] = YJ_HDR sub_hdr (48B, for ml_dquote/ml_squote with rest)
    // [sp, #176..199] = YJV combined (24B)
    // [sp, #200..223] = YJV out_q (24B)
    // [sp, #224] = prev_line, [sp, #232] = continued, [sp, #240] = stop_after
    mov x19, x0                     // ctx
    mov x20, x1                     // hdr
    mov x21, x2                     // depth
    mov x22, x3                     // out
    cmp x21, #YJ_MAX_DEPTH
    b.hi .yvah_err

    ldr x23, [x20, #YJH_FLAGS]      // bit 0=had_cmt, bit 1=unclosed, bit 2=allow_same_seq
    ldp x0, x1, [x20, #YJH_RAW_P]
    ubfx w2, w23, #1, #1            // unclosed
    add x3, sp, #96                 // anchor_name
    add x4, sp, #112                // rest
    bl yj_split_anchor
    cbnz x0, .yvah_err
    ldp x24, x25, [sp, #112]        // rest.p, rest.n

    tbnz x23, #1, 4f                // header_unclosed
    cbnz x25, 2f
    // Empty rest -> nested block / same-indent seq / null
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 15f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    ldr x15, [x20, #YJH_PARENT_IND]
    cmp x15, x14
    b.hs 12f
    mov x0, x19
    add x1, x15, #1
    add x2, x21, #1
    mov x3, x22
    bl yj_parse_block
    cbnz x0, .yvah_err
    b .yvah_anch
12: tbz x23, #2, 15f                // allow_same_indent_seq
    cmp x14, x15
    b.ne 15f
    ldp x0, x1, [x13, #YJL_CNT_P]
    bl yj_is_seq_item
    cbz x0, 15f
    mov x0, x19
    ldr x1, [x20, #YJH_PARENT_IND]
    add x2, x21, #1
    mov x3, x22
    bl yj_parse_block_seq
    cbnz x0, .yvah_err
    b .yvah_anch
15: ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x22]
    b .yvah_anch

2:  // Block scalar header?
    mov x0, x24
    mov x1, x25
    bl yj_parse_block_hdr
    tbnz x0, #63, 3f
    mov x3, x0
    mov x0, x19
    ldr x1, [x20, #YJH_LINE]
    ldr x2, [x20, #YJH_PARENT_IND]
    mov x4, x22
    bl yj_parse_block_scalar
    cbnz x0, .yvah_err
    b .yvah_anch

3:  // Plain or inline value (not unclosed)
    ldrb w26, [x24]                 // first
    tbnz x23, #0, 39f               // header_had_comment -> cannot continue plain
    cmp w26, #'"'
    b.eq 39f
    cmp w26, #'\''
    b.eq 39f
    cmp w26, #'['
    b.eq 39f
    cmp w26, #'{'
    b.eq 39f
    cmp w26, #'*'
    b.eq 39f
    // Check multiline plain continuation
    add x9, sp, #176
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    mov x0, x24
    mov x1, x25
    bl yj_trim_sp
    mov x2, x1
    mov x1, x0
    add x0, sp, #176
    bl yj_buf_push
    ldr x9, [x20, #YJH_LINE]
    str x9, [sp, #224]              // prev_line
    str xzr, [sp, #232]             // continued = 0
31: ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 35f
    mov x12, #YJL_SIZE
    madd x27, x11, x12, x9          // next YJL*
    ldr x13, [x27, #YJL_IND]
    ldr x14, [x20, #YJH_MIN_CONT]
    cmp x13, x14
    b.lo 35f
    ldr x13, [x27, #YJL_FLAGS]
    tbnz x13, #1, 35f               // next.unclosed
    ldp x0, x1, [x27, #YJL_CNT_P]
    bl yj_is_seq_item
    cbnz x0, 35f
    ldp x0, x1, [x27, #YJL_CNT_P]
    bl yj_find_colon
    tbz x0, #63, 35f
    mov x0, x19
    ldr x1, [sp, #224]
    ldr x2, [x27, #YJL_IDX]
    bl yj_only_blanks_between
    cbz x0, 35f
    // Append break: 0 blanks -> ' ', k blanks -> k * '\n'
    ldr x9, [x27, #YJL_IDX]
    ldr x10, [sp, #224]
    add x10, x10, #1
    sub x28, x9, x10                // blanks
    cbnz x28, 32f
    add x0, sp, #176
    mov w1, #' '
    bl yj_buf_push_b
    b 33f
32: cbz x28, 33f
    add x0, sp, #176
    mov w1, #10
    bl yj_buf_push_b
    sub x28, x28, #1
    b 32b
33: ldp x0, x1, [x27, #YJL_CNT_P]
    bl yj_trim_sp
    mov x2, x1
    mov x1, x0
    add x0, sp, #176
    bl yj_buf_push
    ldr x9, [x27, #YJL_FLAGS]
    and x9, x9, #1
    str x9, [sp, #240]              // stop_after = next.had_comment
    ldr x9, [x27, #YJL_IDX]
    str x9, [sp, #224]
    ldr x11, [x19, #YJC_POS]
    add x11, x11, #1
    str x11, [x19, #YJC_POS]
    mov x9, #1
    str x9, [sp, #232]              // continued = 1
    ldr x9, [sp, #240]
    cbz x9, 31b
35: // Ensure no over-indented trailing line remains
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 36f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    ldr x15, [x20, #YJH_PARENT_IND]
    cmp x15, x14
    b.lo .yvah_err
36: ldr x9, [sp, #232]
    cbz x9, 38f
    // Continued block plain scalar -> validate first byte & colon rule (brackets allowed in block context)
    ldp x0, x1, [sp, #176]
    mov x2, #0
    bl yj_plain_first_ok
    cbz x0, .yvah_err
    ldp x0, x1, [sp, #176]
    mov x2, #0
    bl yj_has_plain_colon
    cbnz x0, .yvah_err
    add x9, sp, #200
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #200
    ldp x1, x2, [sp, #176]
    bl yj_buf_push_quoted
    ldp x9, x10, [sp, #200]
    stp x9, x10, [x22]
    b .yvah_anch

38: mov x0, x19
    mov x1, x24
    mov x2, x25
    add x3, x21, #1
    mov x4, x22
    bl yj_parse_inline_val
    cbnz x0, .yvah_err
    b .yvah_anch

39: // Non-continuable inline value: verify next line isn't indented deeper than parent_indent
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 38b
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    ldr x15, [x20, #YJH_PARENT_IND]
    cmp x15, x14
    b.lo .yvah_err
    b 38b

4:  // header_unclosed -> multiline double or single quoted
    cbz x25, .yvah_err
    // Build sub_hdr with rest
    ldr x9, [x20, #YJH_LINE]
    str x9, [sp, #(128 + YJH_LINE)]
    ldr x9, [x20, #YJH_PARENT_IND]
    str x9, [sp, #(128 + YJH_PARENT_IND)]
    ldr x9, [x20, #YJH_MIN_CONT]
    str x9, [sp, #(128 + YJH_MIN_CONT)]
    str x23, [sp, #(128 + YJH_FLAGS)]
    stp x24, x25, [sp, #(128 + YJH_RAW_P)]
    ldrb w9, [x24]
    cmp w9, #'"'
    b.ne 41f
    mov x0, x19
    add x1, sp, #128
    mov x2, x22
    bl yj_parse_ml_dquote
    cbnz x0, .yvah_err
    b .yvah_anch
41: cmp w9, #'\''
    b.ne .yvah_err
    mov x0, x19
    add x1, sp, #128
    mov x2, x22
    bl yj_parse_ml_squote
    cbnz x0, .yvah_err

.yvah_anch:
    ldp x1, x2, [sp, #96]           // anchor_name
    cbz x2, .yvah_ok
    mov x0, x19
    ldp x3, x4, [x22]
    bl yj_anchor_set
.yvah_ok:
    mov x0, #0
    b .yvah_ret
.yvah_err:
    mov x0, #-1
.yvah_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// yj_parse_block_map(x0 = YJ_CTX *c, x1 = base, x2 = depth, x3 = const YJ_HDR *first_opt, x4 = STR *out) -> 0 ok, -1 err.
// When first_opt != 0, first_opt holds (YJH_LINE, YJH_FLAGS, YJH_RAW_P/N = content) for compact seq-of-map entry.
.p2align 2
yj_parse_block_map:
    sub sp, sp, #256
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV outbuf (24B)
    // [sp, #120..143] = YJV seen (24B, 16B STR each)
    // [sp, #144..159] = STR key_json
    // [sp, #160..175] = STR val_json
    // [sp, #176..223] = YJ_HDR vh (48B)
    // [sp, #224] = first (1/0), [sp, #232] = out*, [sp, #240] = scratch
    mov x19, x0                     // ctx
    mov x20, x1                     // base
    mov x21, x2                     // depth
    mov x22, x3                     // first_opt
    str x4, [sp, #232]              // out*
    cmp x21, #YJ_MAX_DEPTH
    b.hi .ybm_err

    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #96
    mov w1, #'{'
    bl yj_buf_push_b
    mov x9, #1
    str x9, [sp, #224]              // first = 1

    cbz x22, .ybm_loop
    // Handle first_opt (from compact seq-of-mappings)
    ldp x23, x24, [x22, #YJH_RAW_P] // content
    ldr x25, [x22, #YJH_LINE]
    ldr x26, [x22, #YJH_FLAGS]
    b .ybm_entry

.ybm_loop:
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs .ybm_done
    mov x12, #YJL_SIZE
    madd x27, x11, x12, x9
    ldr x13, [x27, #YJL_IND]
    cmp x13, x20
    b.ne .ybm_done
    ldp x23, x24, [x27, #YJL_CNT_P]
    mov x0, x23
    mov x1, x24
    bl yj_is_seq_item
    cbnz x0, .ybm_done
    ldr x25, [x27, #YJL_IDX]
    ldr x26, [x27, #YJL_FLAGS]
    ldr x11, [x19, #YJC_POS]
    add x11, x11, #1
    str x11, [x19, #YJC_POS]

.ybm_entry:
    mov x0, x23
    mov x1, x24
    bl yj_find_colon
    tbnz x0, #63, .ybm_err
    mov x28, x0                     // colon_at
    mov x0, x23
    mov x1, x28
    add x2, sp, #144                // key_json
    mov x3, #0                      // in_flow = 0 (block mapping key)
    bl yj_key_to_json
    cbnz x0, .ybm_err
    // Duplicate key check
    ldp x9, x10, [sp, #120]
    mov x11, #0
1:  cmp x11, x10
    b.hs 2f
    str x11, [sp, #240]
    add x12, x9, x11, lsl #4
    ldp x0, x1, [x12]
    ldp x2, x3, [sp, #144]
    bl yj_memeq
    ldr x11, [sp, #240]
    cbnz x0, .ybm_err
    ldp x9, x10, [sp, #120]
    add x11, x11, #1
    b 1b
2:  add x0, sp, #120
    mov x1, #16
    bl yj_vec_push
    ldp x9, x10, [sp, #144]
    stp x9, x10, [x0]
    // After colon: reject leading tab
    add x9, x28, #1
    add x0, x23, x9
    sub x1, x24, x9
    cbz x1, 3f
    ldrb w10, [x0]
    cmp w10, #'\t'
    b.eq .ybm_err
3:  tbz x26, #1, 31f
    bl yj_trim_lead_sp
    b 32f
31: bl yj_trim_sp
32: // Build YJ_HDR at sp+176
    str x25, [sp, #(176 + YJH_LINE)]
    str x20, [sp, #(176 + YJH_PARENT_IND)]
    add x9, x20, #1
    str x9, [sp, #(176 + YJH_MIN_CONT)]
    orr x9, x26, #4                 // allow_same_indent_seq = 1
    str x9, [sp, #(176 + YJH_FLAGS)]
    stp x0, x1, [sp, #(176 + YJH_RAW_P)]
    mov x0, x19
    add x1, sp, #176
    mov x2, x21
    add x3, sp, #160                // val_json
    bl yj_parse_val_after_hdr
    cbnz x0, .ybm_err
    ldr x9, [sp, #224]
    cbnz x9, 4f
    add x0, sp, #96
    mov w1, #','
    bl yj_buf_push_b
4:  str xzr, [sp, #224]
    add x0, sp, #96
    ldp x1, x2, [sp, #144]
    bl yj_buf_push
    add x0, sp, #96
    mov w1, #':'
    bl yj_buf_push_b
    add x0, sp, #96
    ldp x1, x2, [sp, #160]
    bl yj_buf_push
    b .ybm_loop

.ybm_done:
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 8f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    cmp x20, x14
    b.lo .ybm_err
8:  add x0, sp, #96
    mov w1, #'}'
    bl yj_buf_push_b
    ldr x9, [sp, #232]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    mov x0, #0
    b .ybm_ret

.ybm_err:
    mov x0, #-1
.ybm_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #256
    ret

// yj_parse_block_seq(x0 = YJ_CTX *c, x1 = base, x2 = depth, x3 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_block_seq:
    sub sp, sp, #224
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV outbuf (24B)
    // [sp, #120..135] = STR val_json
    // [sp, #136..183] = YJ_HDR vh (48B)
    // [sp, #184] = first, [sp, #192] = out*, [sp, #200] = lead_sp
    mov x19, x0
    mov x20, x1                     // base
    mov x21, x2                     // depth
    str x3, [sp, #192]
    cmp x21, #YJ_MAX_DEPTH
    b.hi .ybq_err

    add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x0, sp, #96
    mov w1, #'['
    bl yj_buf_push_b
    mov x9, #1
    str x9, [sp, #184]

.ybq_loop:
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs .ybq_done
    mov x12, #YJL_SIZE
    madd x22, x11, x12, x9
    ldr x13, [x22, #YJL_IND]
    cmp x13, x20
    b.ne .ybq_done
    ldp x23, x24, [x22, #YJL_CNT_P]
    mov x0, x23
    mov x1, x24
    bl yj_is_seq_item
    cbz x0, .ybq_done
    ldr x25, [x22, #YJL_IDX]
    ldr x26, [x22, #YJL_FLAGS]
    ldr x11, [x19, #YJC_POS]
    add x11, x11, #1
    str x11, [x19, #YJC_POS]

    ldr x9, [sp, #184]
    cbnz x9, 1f
    add x0, sp, #96
    mov w1, #','
    bl yj_buf_push_b
1:  str xzr, [sp, #184]

    // after = content[1..]
    add x27, x23, #1
    sub x28, x24, #1
    cbz x28, 2f
    ldrb w9, [x27]
    cmp w9, #'\t'
    b.eq .ybq_err
2:  mov x0, x27
    mov x1, x28
    bl yj_line_spaces
    str x0, [sp, #200]              // lead_sp
    mov x0, x27
    mov x1, x28
    tbz x26, #1, 21f
    bl yj_trim_lead_sp
    b 22f
21: bl yj_trim_sp
22: mov x27, x0                     // rest_p
    mov x28, x1                     // rest_n

    tbnz x26, #1, 4f
    cbnz x28, 3f
    // Empty item -> nested block or null
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 25f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    cmp x20, x14
    b.hs 25f
    mov x0, x19
    add x1, x20, #1
    add x2, x21, #1
    add x3, sp, #120
    bl yj_parse_block
    cbnz x0, .ybq_err
    add x0, sp, #96
    ldp x1, x2, [sp, #120]
    bl yj_buf_push
    b .ybq_loop
25: add x0, sp, #96
    ADDR x1, yj_lit_null
    mov x2, #4
    bl yj_buf_push
    b .ybq_loop

3:  mov x0, x27
    mov x1, x28
    bl yj_is_seq_item
    cbnz x0, .ybq_err
    // Compact sequence-of-mappings (`- a: 1\n  b: 2`)
    ldrb w9, [x27]
    cmp w9, #'{'
    b.eq 4f
    cmp w9, #'['
    b.eq 4f
    mov x0, x27
    mov x1, x28
    bl yj_find_colon
    tbnz x0, #63, 4f
    // Build first_opt YJ_HDR at sp+136
    str x25, [sp, #(136 + YJH_LINE)]
    str x26, [sp, #(136 + YJH_FLAGS)]
    stp x27, x28, [sp, #(136 + YJH_RAW_P)]
    ldr x9, [sp, #200]              // lead_sp
    add x1, x20, #1
    add x1, x1, x9                  // entry_indent = base + 1 + lead_sp
    mov x0, x19
    add x2, x21, #1
    add x3, sp, #136
    add x4, sp, #120
    bl yj_parse_block_map
    cbnz x0, .ybq_err
    add x0, sp, #96
    ldp x1, x2, [sp, #120]
    bl yj_buf_push
    b .ybq_loop

4:  str x25, [sp, #(136 + YJH_LINE)]
    str x20, [sp, #(136 + YJH_PARENT_IND)]
    add x9, x20, #1
    str x9, [sp, #(136 + YJH_MIN_CONT)]
    str x26, [sp, #(136 + YJH_FLAGS)] // allow_same_seq = 0
    stp x27, x28, [sp, #(136 + YJH_RAW_P)]
    mov x0, x19
    add x1, sp, #136
    mov x2, x21
    add x3, sp, #120
    bl yj_parse_val_after_hdr
    cbnz x0, .ybq_err
    add x0, sp, #96
    ldp x1, x2, [sp, #120]
    bl yj_buf_push
    b .ybq_loop

.ybq_done:
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs 8f
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    cmp x20, x14
    b.lo .ybq_err
8:  add x0, sp, #96
    mov w1, #']'
    bl yj_buf_push_b
    ldr x9, [sp, #192]
    ldp x10, x11, [sp, #96]
    stp x10, x11, [x9]
    mov x0, #0
    b .ybq_ret

.ybq_err:
    mov x0, #-1
.ybq_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #224
    ret

// yj_parse_block(x0 = YJ_CTX *c, x1 = min_indent, x2 = depth, x3 = STR *out) -> 0 ok, -1 err.
.p2align 2
yj_parse_block:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..111] = YJ_HDR vh (48B)
    mov x19, x0                     // ctx
    mov x20, x1                     // min_indent
    mov x21, x2                     // depth
    mov x22, x3                     // out
    cmp x21, #YJ_MAX_DEPTH
    b.hi .yb_err
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs .yb_null
    mov x12, #YJL_SIZE
    madd x23, x11, x12, x9          // line*
    ldr x24, [x23, #YJL_IND]        // base
    cmp x24, x20
    b.lo .yb_null
    ldp x0, x1, [x23, #YJL_CNT_P]
    bl yj_is_seq_item
    cbz x0, 1f
    mov x0, x19
    mov x1, x24
    mov x2, x21
    mov x3, x22
    bl yj_parse_block_seq
    b .yb_ret
1:  ldp x0, x1, [x23, #YJL_CNT_P]
    bl yj_find_colon
    tbnz x0, #63, 2f
    mov x0, x19
    mov x1, x24
    mov x2, x21
    mov x3, #0
    mov x4, x22
    bl yj_parse_block_map
    b .yb_ret
2:  // Scalar at block level
    ldr x9, [x23, #YJL_IDX]
    str x9, [sp, #(64 + YJH_LINE)]
    cbz x20, 21f
    sub x9, x20, #1
    b 22f
21: mov x9, #0
22: str x9, [sp, #(64 + YJH_PARENT_IND)]
    str x24, [sp, #(64 + YJH_MIN_CONT)]
    ldr x9, [x23, #YJL_FLAGS]
    str x9, [sp, #(64 + YJH_FLAGS)]
    ldp x9, x10, [x23, #YJL_CNT_P]
    stp x9, x10, [sp, #(64 + YJH_RAW_P)]
    ldr x11, [x19, #YJC_POS]
    add x11, x11, #1
    str x11, [x19, #YJC_POS]
    mov x0, x19
    add x1, sp, #64
    mov x2, x21
    mov x3, x22
    bl yj_parse_val_after_hdr
    cbnz x0, .yb_err
    ldp x9, x10, [x19, #YJC_LINES]
    ldr x11, [x19, #YJC_POS]
    cmp x11, x10
    b.hs .yb_ok
    mov x12, #YJL_SIZE
    madd x13, x11, x12, x9
    ldr x14, [x13, #YJL_IND]
    cmp x24, x14
    b.ls .yb_err
.yb_ok:
    mov x0, #0
    b .yb_ret
.yb_null:
    ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x22]
    mov x0, #0
    b .yb_ret
.yb_err:
    mov x0, #-1
.yb_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// int64_t yaml_to_json(const uint8_t *p, uint64_t n, STR *out):
// Parses YAML 1.2 document to canonical JSON (via jsonv_canonical). Returns 0 ok, -1 err.
FN(yaml_to_json)
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..175]  = YJ_CTX ctx (80B)
    // [sp, #176..191] = STR clean
    // [sp, #192..207] = STR raw_json
    // [sp, #208..239] = JSONV_ERR (32B)
    // [sp, #240] = seen_doc, [sp, #248] = ended_doc, [sp, #256] = line_idx
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    bl yj_is_printable
    cbz x0, .ytj_err

    // Zero YJ_CTX
    add x9, sp, #96
    mov x10, #0
0:  str xzr, [x9, x10]
    add x10, x10, #8
    cmp x10, #YJC_SIZE
    b.lo 0b
    stp xzr, xzr, [sp, #240]        // seen_doc=0, ended_doc=0

    add x22, x19, x20               // end
.ytj_split:
    cmp x19, x22
    b.hs .ytj_parse
    mov x0, x19
    sub x1, x22, x19
    bl SYM(k_line)
    mov x23, x19                    // line_p
    mov x24, x0                     // line_n
    add x19, x19, x0
    cmp x19, x22
    b.hs 1f
    add x19, x19, #1
1:  cbz x24, 11f
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #'\r'
    b.ne 11f
    sub x24, x24, #1
11: ldr x9, [sp, #(96 + YJC_RAW + YJV_LEN)]
    str x9, [sp, #256]              // line_idx
    add x0, sp, #(96 + YJC_RAW)
    mov x1, #16
    bl yj_vec_push
    stp x23, x24, [x0]

    mov x0, x23
    mov x1, x24
    bl yj_line_spaces
    mov x25, x0                     // indent
    add x26, x23, x25               // after_p
    sub x27, x24, x25               // after_n
    cbz x27, .ytj_split
    ldrb w9, [x26]
    cmp w9, #'\t'
    b.eq .ytj_err
    mov x0, x26
    mov x1, x27
    add x2, sp, #176
    bl yj_strip_comment_info
    mov x28, x0                     // flags
    tbnz x28, #1, 2f
    ldr x9, [sp, #184]
    cbz x9, .ytj_split              // blank/comment line
2:  ldr x9, [sp, #248]              // ended_doc
    cbnz x9, .ytj_err
    tbnz x28, #1, 3f
    cbnz x25, 3f
    // Check "---" and "..." at indent 0
    ldp x0, x1, [sp, #176]
    ADDR x2, yj_lit_docstart
    mov x3, #3
    bl yj_memeq
    cbz x0, 21f
    ldr x9, [sp, #(96 + YJC_LINES + YJV_LEN)]
    cbnz x9, .ytj_err
    ldr x9, [sp, #240]              // seen_doc
    cbnz x9, .ytj_err
    mov x9, #1
    str x9, [sp, #240]
    b .ytj_split
21: ldp x0, x1, [sp, #176]
    ADDR x2, yj_lit_docend
    mov x3, #3
    bl yj_memeq
    cbz x0, 22f
    // Bare "..." before any content and without "---" -> reject (serde_norway YAML_ERROR)
    ldr x9, [sp, #(96 + YJC_LINES + YJV_LEN)]
    ldr x10, [sp, #240]
    orr x9, x9, x10
    cbz x9, .ytj_err
    mov x9, #1
    str x9, [sp, #248]              // ended_doc = 1
    // Pop "..." from raw_lines so preceding block scalar stops before it
    ldr x9, [sp, #(96 + YJC_RAW + YJV_LEN)]
    sub x9, x9, #1
    str x9, [sp, #(96 + YJC_RAW + YJV_LEN)]
    b .ytj_split
22: // Reject "--- ..." or "... ..." at indent 0
    ldp x9, x10, [sp, #176]
    cmp x10, #4
    b.lo 3f
    ldrb w11, [x9, #3]
    cmp w11, #' '
    b.eq 23f
    cmp w11, #'\t'
    b.ne 3f
23: mov x0, x9
    mov x1, #3
    bl yj_is_doc_marker_line
    cbnz x0, .ytj_err

3:  add x0, sp, #(96 + YJC_LINES)
    mov x1, #YJL_SIZE
    bl yj_vec_push
    ldr x9, [sp, #256]
    str x9, [x0, #YJL_IDX]
    str x25, [x0, #YJL_IND]
    ldp x9, x10, [sp, #176]
    stp x9, x10, [x0, #YJL_CNT_P]
    str x28, [x0, #YJL_FLAGS]
    b .ytj_split

.ytj_parse:
    ldr x9, [sp, #(96 + YJC_LINES + YJV_LEN)]
    cbnz x9, 5f
    ADDR x9, yj_lit_null
    mov x10, #4
    stp x9, x10, [x21]
    mov x0, #0
    b .ytj_ret
5:  add x0, sp, #96
    mov x1, #0
    mov x2, #0
    add x3, sp, #192                // raw_json
    bl yj_parse_block
    cbnz x0, .ytj_err
    ldr x9, [sp, #(96 + YJC_POS)]
    ldr x10, [sp, #(96 + YJC_LINES + YJV_LEN)]
    cmp x9, x10
    b.ne .ytj_err
    // Canonicalize numbers & verify strict JSON via jsonv_canonical
    ldp x0, x1, [sp, #192]
    mov x2, x21
    add x3, sp, #208
    bl SYM(jsonv_canonical)
    cbnz x0, .ytj_err
    mov x0, #0
    b .ytj_ret

.ytj_err:
    mov x0, #-1
.ytj_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret
END(yaml_to_json)

// ============================================================================
// SECTION 5: agent-context YAML error diagnoser (changing.rt::diagnose_agent_ctx_yaml_err)
// ============================================================================

// int64_t yaml_diagnose_agent_ctx_err(const uint8_t *p, uint64_t n, STR *out_msg):
// Returns 1 if an exact serde_yml error detail was diagnosed (stored in *out_msg), else 0.
FN(yaml_diagnose_agent_ctx_err)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..119]  = YJV msg (24B)
    // [sp, #120..143] = YJV flow_stack (24B, elements are 24B: open_ch, line, col)
    // [sp, #144..159] = STR clean (from yj_strip_comment_info)
    // [sp, #160] = open_quote_ch (0 if none)
    // [sp, #168] = open_quote_line
    // [sp, #176] = open_quote_col
    // [sp, #184] = after_cmt_map_indent (-1 if none)
    // [sp, #192] = eof_line, [sp, #200] = eof_col
    // [sp, #208] = end_ptr, [sp, #216] = had_trailing_nl
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out_msg

    // 1. Try shared YAML error diagnoser first (u128/i128, tab, mapping values, dup key)
    bl SYM(yaml_diagnose_error)
    cbnz x0, .ydae_ret1

    // Skip UTF-8 BOM
    cmp x20, #3
    b.lo 0f
    ldrb w9, [x19]
    cmp w9, #0xEF
    b.ne 0f
    ldrb w9, [x19, #1]
    cmp w9, #0xBB
    b.ne 0f
    ldrb w9, [x19, #2]
    cmp w9, #0xBF
    b.ne 0f
    add x19, x19, #3
    sub x20, x20, #3
0:  add x9, sp, #96
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    add x9, sp, #120
    stp xzr, xzr, [x9]
    str xzr, [x9, #16]
    stp xzr, xzr, [sp, #160]        // open_quote_ch=0, line=0
    str xzr, [sp, #176]             // open_quote_col=0
    mov x9, #-1
    str x9, [sp, #184]              // after_cmt_map_indent = -1
    mov x9, #1
    stp x9, x9, [sp, #192]          // eof_line=1, eof_col=1
    add x9, x19, x20
    str x9, [sp, #208]              // end_ptr
    // Record whether body ends with '\n' so we match Rust body.split(b'\n') final empty line
    mov x10, #0
    cbz x20, 101f
    sub x11, x20, #1
    ldrb w12, [x19, x11]
    cmp w12, #10
    cset x10, eq
101: str x10, [sp, #216]
    mov x22, #0                     // line_no

.ydae_line:
    ldr x9, [sp, #208]
    cmp x19, x9
    b.hs .ydae_eof
    add x22, x22, #1
    mov x0, x19
    sub x1, x9, x19
    bl SYM(k_line)
    mov x23, x19                    // line_p
    mov x24, x0                     // line_n
    add x19, x19, x0
    ldr x9, [sp, #208]
    cmp x19, x9
    b.hs 1f
    add x19, x19, #1
1:  cbz x24, 11f
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #'\r'
    b.ne 11f
    sub x24, x24, #1
11: str x22, [sp, #192]             // eof_line = line_no
    add x9, x24, #1
    str x9, [sp, #200]              // eof_col = line_n + 1

    // Continuing an open multiline quoted scalar?
    ldr x25, [sp, #160]             // open_quote_ch
    cbz x25, 2f
    mov x9, #0
12: cmp x9, x24
    b.hs .ydae_line
    ldrb w10, [x23, x9]
    cmp x25, #'"'
    b.ne 13f
    cmp w10, #'\\'
    b.ne 13f
    add x9, x9, #2
    b 12b
13: cmp x25, #'\''
    b.ne 14f
    cmp w10, #'\''
    b.ne 14f
    add x11, x9, #1
    cmp x11, x24
    b.hs 14f
    ldrb w12, [x23, x11]
    cmp w12, #'\''
    b.ne 14f
    add x9, x9, #2
    b 12b
14: cmp w10, w25
    b.ne 15f
    str xzr, [sp, #160]             // closed quote
    b .ydae_line
15: add x9, x9, #1
    b 12b

2:  // Count leading spaces -> x25 = indent
    mov x0, x23
    mov x1, x24
    bl yj_line_spaces
    mov x25, x0
    add x26, x23, x25               // content_p
    sub x27, x24, x25               // content_n
    cbz x27, .ydae_line
    ldrb w9, [x26]
    cmp w9, #'#'
    b.eq .ydae_line

    // If flow_stack empty & after_cmt_map_indent >= 0: check unexpected indented non-key line
    ldr x9, [sp, #(120 + YJV_LEN)]
    cbnz x9, 3f
    ldr x10, [sp, #184]             // map_ind
    tbnz x10, #63, 3f
    cmp x10, x25
    b.hs 25f
    // Not seq ("-" or "- " or "-\t") and no mapping colon -> did not find expected key!
    ldrb w11, [x26]
    cmp w11, #'-'
    b.ne 22f
    cmp x27, #1
    b.eq 25f
    ldrb w12, [x26, #1]
    cmp w12, #' '
    b.eq 25f
    cmp w12, #'\t'
    b.eq 25f
22: mov x0, x26
    mov x1, x27
    bl yj_find_colon
    tbz x0, #63, 25f
    // Emit "did not find expected key at line L column C, while parsing a block mapping"
    add x0, sp, #96
    ADDR x1, yj_e_exp_key1
    bl yj_buf_push_c
    add x0, sp, #96
    mov x1, x22
    bl yj_buf_push_u64
    add x0, sp, #96
    ADDR x1, yj_e_col
    bl yj_buf_push_c
    add x0, sp, #96
    add x1, x25, #1
    bl yj_buf_push_u64
    add x0, sp, #96
    ADDR x1, yj_e_exp_key2
    bl yj_buf_push_c
    b .ydae_found
25: mov x9, #-1
    str x9, [sp, #184]

3:  // Compute scan_start (if flow_stack empty and mapping colon found, check after_cmt_map_indent)
    mov x28, #0                     // scan_start
    ldr x9, [sp, #(120 + YJV_LEN)]
    cbnz x9, 4f
    mov x0, x26
    mov x1, x27
    bl yj_find_colon
    tbnz x0, #63, 4f
    mov x28, x0                     // c
    add x9, x28, #1
    add x0, x26, x9
    sub x1, x27, x9
    add x2, sp, #144
    bl yj_strip_comment_info
    tbnz x0, #1, 32f                // unclosed
    tbz x0, #0, 32f                 // !had_cmt
    ldp x9, x10, [sp, #144]         // clean
    cbz x10, 32f
    ldrb w11, [x9]
    cmp w11, #'['
    b.eq 32f
    cmp w11, #'{'
    b.eq 32f
    cmp w11, #'|'
    b.eq 32f
    cmp w11, #'>'
    b.eq 32f
    str x25, [sp, #184]             // after_cmt_map_indent = indent
32: add x28, x28, #1
33: cmp x28, x27
    b.hs 4f
    ldrb w9, [x26, x28]
    cmp w9, #' '
    b.ne 4f
    add x28, x28, #1
    b 33b

4:  // Scan quotes and flow brackets from scan_start
    cmp x28, x27
    b.hs .ydae_line
    ldrb w9, [x26, x28]
    cmp w9, #'#'
    b.ne 41f
    cbz x28, .ydae_line
    sub x10, x28, #1
    ldrb w11, [x26, x10]
    cmp w11, #' '
    b.eq .ydae_line
    cmp w11, #'\t'
    b.eq .ydae_line
41: cmp w9, #'"'
    b.eq 42f
    cmp w9, #'\''
    b.ne 45f
42: // Scan quote starting at x28
    add x10, x28, #1                // j
421: cmp x10, x27
    b.hs 425f
    ldrb w11, [x26, x10]
    cmp w9, #'"'
    b.ne 422f
    cmp w11, #'\\'
    b.ne 422f
    add x10, x10, #2
    b 421b
422: cmp w9, #'\''
    b.ne 423f
    cmp w11, #'\''
    b.ne 423f
    add x12, x10, #1
    cmp x12, x27
    b.hs 423f
    ldrb w13, [x26, x12]
    cmp w13, #'\''
    b.ne 423f
    add x10, x10, #2
    b 421b
423: cmp w11, w9
    b.ne 424f
    add x28, x10, #1
    b 4b
424: add x10, x10, #1
    b 421b
425: // Unclosed quote on this line
    uxtw x9, w9
    str x9, [sp, #160]
    str x22, [sp, #168]
    add x10, x25, x28
    add x10, x10, #1
    str x10, [sp, #176]
    b .ydae_line

45: cmp w9, #'['
    b.eq 451f
    cmp w9, #'{'
    b.ne 46f
451: str x9, [sp, #144]             // save open_ch across yj_vec_push
    add x0, sp, #120
    mov x1, #24
    bl yj_vec_push
    ldr x9, [sp, #144]
    str x9, [x0]
    str x22, [x0, #8]
    add x10, x25, x28
    add x10, x10, #1
    str x10, [x0, #16]
    b 49f
46: cmp w9, #']'
    b.ne 47f
    ldp x10, x11, [sp, #120]
    cbz x11, 49f
    sub x12, x11, #1
    mov x13, #24
    madd x14, x12, x13, x10
    ldr x15, [x14]
    cmp x15, #'['
    b.ne 49f
    str x12, [sp, #(120 + YJV_LEN)]
    b 49f
47: cmp w9, #'}'
    b.ne 49f
    ldp x10, x11, [sp, #120]
    cbz x11, 49f
    sub x12, x11, #1
    mov x13, #24
    madd x14, x12, x13, x10
    ldr x15, [x14]
    cmp x15, #'{'
    b.ne 49f
    str x12, [sp, #(120 + YJV_LEN)]
49: add x28, x28, #1
    b 4b

.ydae_eof:                          // what isn't closed, yaml_diagnose_error has said, or it wasn't sure
    b .ydae_none

.ydae_found:
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x21]
.ydae_ret1:
    mov x0, #1
    b .ydae_ret
.ydae_none:
    mov x0, #0
.ydae_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(yaml_diagnose_agent_ctx_err)

RODATA
yj_hex_digits:  .ascii "0123456789abcdef"
yj_ind_chars:   .asciz "-?:,[]{}#&*!|>'\"%@`"
yj_lit_null:    .ascii "null"
yj_lit_Null:    .ascii "Null"
yj_lit_NULL:    .ascii "NULL"
yj_lit_true:    .ascii "true"
yj_lit_True:    .ascii "True"
yj_lit_TRUE:    .ascii "TRUE"
yj_lit_false:   .ascii "false"
yj_lit_False:   .ascii "False"
yj_lit_FALSE:   .ascii "FALSE"
yj_lit_inf:     .ascii ".inf"
yj_lit_pinf:    .ascii "+.inf"
yj_lit_ninf:    .ascii "-.inf"
yj_lit_nan:     .ascii ".nan"
yj_lit_docstart: .ascii "---"
yj_lit_docend:  .ascii "..."
yj_e_col:       .asciz " column "
yj_e_exp_key1:  .asciz "did not find expected key at line "
yj_e_exp_key2:  .asciz ", while parsing a block mapping"

NOTE_STACK
