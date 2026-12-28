// text.S (arm64): JSON string quoting/unescaping, integer printing, and RFC 3339 / chrono date parsing and printing.
// Contracts match beads_rattle/src/{answer,json,dates}.rt and specs/Dates.antt.
#include "asm.h"
#include "layout.h"

RODATA
lit_quote: .byte '"'
lit_esc_q: .ascii "\\\""
lit_esc_bs: .ascii "\\\\"
lit_esc_b: .ascii "\\b"
lit_esc_t: .ascii "\\t"
lit_esc_n: .ascii "\\n"
lit_esc_f: .ascii "\\f"
lit_esc_r: .ascii "\\r"
hex_lower: .ascii "0123456789abcdef"
month_days: .byte 0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31
.p2align 3
sec_to_1970: .quad 74784816000      // 865565 * 86400 (1 March -400 to 1 Jan 1970)
const_86400: .quad 86400
const_146097: .quad 146097
const_1000000000: .quad 1000000000
const_100000000: .quad 100000000
const_1000000: .quad 1000000

TEXT

// void out_quoted(const uint8_t *p, uint64_t n)
// Appends a JSON string with surrounding quotes, escaped as serde_json writes it.
FN(out_quoted)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..39] holds 6-byte \u00XX buffer
    mov x19, x0                     // p
    mov x20, x1                     // n
    ADDR x0, lit_quote
    mov x1, #1
    bl SYM(out_bytes)
.Lq_loop:
    cbz x20, .Lq_end
    mov x0, x19
    mov x1, x20
    bl SYM(k_plain)
    cbz x0, .Lq_esc
    mov x1, x0
    mov x0, x19
    add x19, x19, x1
    sub x20, x20, x1
    bl SYM(out_bytes)
    cbz x20, .Lq_end
.Lq_esc:
    ldrb w2, [x19], #1
    sub x20, x20, #1
    cmp w2, #'"'
    b.eq .Lq_quote
    cmp w2, #'\\'
    b.eq .Lq_bs
    cmp w2, #8
    b.eq .Lq_b
    cmp w2, #9
    b.eq .Lq_t
    cmp w2, #10
    b.eq .Lq_n
    cmp w2, #12
    b.eq .Lq_f
    cmp w2, #13
    b.eq .Lq_r
    // Control byte < 32: \u00XY (lowercase hex)
    mov w3, #'\\'
    strb w3, [sp, #32]
    mov w3, #'u'
    strb w3, [sp, #33]
    mov w3, #'0'
    strb w3, [sp, #34]
    strb w3, [sp, #35]
    lsr w3, w2, #4
    add w3, w3, #'0'
    strb w3, [sp, #36]
    and w3, w2, #0xf
    ADDR x4, hex_lower
    ldrb w3, [x4, x3]
    strb w3, [sp, #37]
    add x0, sp, #32
    mov x1, #6
    bl SYM(out_bytes)
    b .Lq_loop
.Lq_quote:
    ADDR x0, lit_esc_q
    b .Lq_emit2
.Lq_bs:
    ADDR x0, lit_esc_bs
    b .Lq_emit2
.Lq_b:
    ADDR x0, lit_esc_b
    b .Lq_emit2
.Lq_t:
    ADDR x0, lit_esc_t
    b .Lq_emit2
.Lq_n:
    ADDR x0, lit_esc_n
    b .Lq_emit2
.Lq_f:
    ADDR x0, lit_esc_f
    b .Lq_emit2
.Lq_r:
    ADDR x0, lit_esc_r
.Lq_emit2:
    mov x1, #2
    bl SYM(out_bytes)
    b .Lq_loop
.Lq_end:
    ADDR x0, lit_quote
    mov x1, #1
    bl SYM(out_bytes)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(out_quoted)

// void out_u64(uint64_t value)
// Appends unsigned decimal representation of value.
FN(out_u64)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x1, sp, #48                 // end of buffer
    mov x2, x1                      // cursor
    mov x3, #10
.Lu64_loop:
    udiv x4, x0, x3
    msub x5, x4, x3, x0
    add w5, w5, #'0'
    strb w5, [x2, #-1]!
    mov x0, x4
    cbnz x0, .Lu64_loop
    mov x0, x2
    sub x1, x1, x2
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #48
    ret
END(out_u64)

// void out_i64(int64_t value)
// Appends signed decimal representation of value (handles INT64_MIN cleanly).
FN(out_i64)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x1, sp, #48
    mov x2, x1
    mov x3, #10
    cmp x0, #0
    cset w6, lt                     // w6 = 1 if negative
    cneg x0, x0, lt                 // uint64_t magnitude (INT64_MIN -> 0x8000000000000000)
.Li64_loop:
    udiv x4, x0, x3
    msub x5, x4, x3, x0
    add w5, w5, #'0'
    strb w5, [x2, #-1]!
    mov x0, x4
    cbnz x0, .Li64_loop
    cbz w6, .Li64_emit
    mov w5, #'-'
    strb w5, [x2, #-1]!
.Li64_emit:
    mov x0, x2
    sub x1, x1, x2
    bl SYM(out_bytes)
    ldp x29, x30, [sp], #48
    ret
END(out_i64)

// Local helper: parse 4 hex digits at x0 -> w0 (0..0xffff), or -1 in w0 if invalid.
// Clobbers: x1, x2, x3.
.Lhex4:
    mov w1, #0
    mov x2, #0
.Lhex4_loop:
    ldrb w3, [x0, x2]
    sub w4, w3, #'0'
    cmp w4, #9
    b.ls .Lhex4_ok
    orr w3, w3, #0x20
    sub w4, w3, #'a'
    cmp w4, #5
    b.hi .Lhex4_bad
    add w4, w4, #10
.Lhex4_ok:
    lsl w1, w1, #4
    orr w1, w1, w4
    add x2, x2, #1
    cmp x2, #4
    b.lo .Lhex4_loop
    mov w0, w1
    ret
.Lhex4_bad:
    mov w0, #-1
    ret

// int64_t json_unescape(const uint8_t *p, uint64_t n, STR *out)
// Decodes the inside of a JSON string (short escapes, \uXXXX, surrogate pairs).
// Returns 0 on success, NOT_MINE on malformed escape, control byte, unescaped quote, or lone surrogate.
FN(json_unescape)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    bl SYM(k_plain)
    cmp x0, x20
    b.ne .Lju_has_special
    // Pure plain string: zero-copy
    stp x19, x20, [x21]
    mov x0, #0
    b .Lju_ret
.Lju_has_special:
    mov x22, x0                     // first special offset
    ldrb w2, [x19, x22]
    cmp w2, #'\\'
    b.ne .Lju_bad                   // unescaped control or '"'
    mov x0, x20
    bl SYM(arena_alloc)
    mov x23, x0                     // buf start
    mov x24, x0                     // dst cursor
    // Copy initial plain run [0..x22)
    mov x1, #0
    cbz x22, .Lju_at_bs
.Lju_copy0:
    ldrb w2, [x19, x1]
    strb w2, [x24], #1
    add x1, x1, #1
    cmp x1, x22
    b.lo .Lju_copy0
    b .Lju_at_bs
.Lju_loop:
    cmp x22, x20
    b.hs .Lju_done
    add x0, x19, x22
    sub x1, x20, x22
    bl SYM(k_plain)
    cbz x0, .Lju_check_bs
    add x1, x19, x22
    add x22, x22, x0
.Lju_copy_run:
    ldrb w2, [x1], #1
    strb w2, [x24], #1
    subs x0, x0, #1
    b.ne .Lju_copy_run
    cmp x22, x20
    b.hs .Lju_done
.Lju_check_bs:
    ldrb w2, [x19, x22]
    cmp w2, #'\\'
    b.ne .Lju_bad
.Lju_at_bs:
    add x22, x22, #1
    cmp x22, x20
    b.hs .Lju_bad
    ldrb w2, [x19, x22]
    add x22, x22, #1
    cmp w2, #'"'
    b.eq .Lju_put1
    cmp w2, #'\\'
    b.eq .Lju_put1
    cmp w2, #'/'
    b.eq .Lju_put1
    cmp w2, #'b'
    b.eq .Lju_esc_b
    cmp w2, #'f'
    b.eq .Lju_esc_f
    cmp w2, #'n'
    b.eq .Lju_esc_n
    cmp w2, #'r'
    b.eq .Lju_esc_r
    cmp w2, #'t'
    b.eq .Lju_esc_t
    cmp w2, #'u'
    b.eq .Lju_esc_u
    b .Lju_bad
.Lju_esc_b:
    mov w2, #8
    b .Lju_put1
.Lju_esc_f:
    mov w2, #12
    b .Lju_put1
.Lju_esc_n:
    mov w2, #10
    b .Lju_put1
.Lju_esc_r:
    mov w2, #13
    b .Lju_put1
.Lju_esc_t:
    mov w2, #9
.Lju_put1:
    strb w2, [x24], #1
    b .Lju_loop
.Lju_esc_u:
    sub x1, x20, x22
    cmp x1, #4
    b.lo .Lju_bad
    add x0, x19, x22
    bl .Lhex4
    tbnz w0, #31, .Lju_bad
    add x22, x22, #4
    // Check surrogate range 0xD800..0xDFFF
    mov w1, #0xD800
    sub w1, w0, w1
    cmp w1, #0x800
    b.lo .Lju_surrogate
    // BMP code point in w0
    cmp w0, #0x80
    b.lo .Lju_utf8_1
    cmp w0, #0x800
    b.lo .Lju_utf8_2
    // 3-byte UTF-8
    lsr w1, w0, #12
    orr w1, w1, #0xE0
    strb w1, [x24], #1
    ubfx w1, w0, #6, #6
    orr w1, w1, #0x80
    strb w1, [x24], #1
    and w1, w0, #0x3F
    orr w1, w1, #0x80
    strb w1, [x24], #1
    b .Lju_loop
.Lju_utf8_1:
    strb w0, [x24], #1
    b .Lju_loop
.Lju_utf8_2:
    lsr w1, w0, #6
    orr w1, w1, #0xC0
    strb w1, [x24], #1
    and w1, w0, #0x3F
    orr w1, w1, #0x80
    strb w1, [x24], #1
    b .Lju_loop
.Lju_surrogate:
    // High surrogate is w1 in 0..0x3FF; low surrogate (>= 0x400) alone is invalid
    cmp w1, #0x400
    b.hs .Lju_bad
    mov w5, w1                      // save (high - 0xD800) in w5
    sub x1, x20, x22
    cmp x1, #6
    b.lo .Lju_bad
    ldrb w2, [x19, x22]
    cmp w2, #'\\'
    b.ne .Lju_bad
    add x1, x22, #1
    ldrb w2, [x19, x1]
    cmp w2, #'u'
    b.ne .Lju_bad
    add x0, x19, x22
    add x0, x0, #2
    bl .Lhex4
    tbnz w0, #31, .Lju_bad
    mov w1, #0xDC00
    sub w1, w0, w1
    cmp w1, #0x400
    b.hs .Lju_bad
    add x22, x22, #6
    // cp = 0x10000 + (high_off << 10) + low_off
    mov w0, #0x10000
    add w0, w0, w5, lsl #10
    add w0, w0, w1
    // 4-byte UTF-8
    lsr w1, w0, #18
    orr w1, w1, #0xF0
    strb w1, [x24], #1
    ubfx w1, w0, #12, #6
    orr w1, w1, #0x80
    strb w1, [x24], #1
    ubfx w1, w0, #6, #6
    orr w1, w1, #0x80
    strb w1, [x24], #1
    and w1, w0, #0x3F
    orr w1, w1, #0x80
    strb w1, [x24], #1
    b .Lju_loop
.Lju_done:
    sub x1, x24, x23
    stp x23, x1, [x21]
    mov x0, #0
    b .Lju_ret
.Lju_bad:
    mov x0, #NOT_MINE
.Lju_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(json_unescape)

// Local helper: skip Unicode whitespace as defined in specs/Text.antt `white_at`.
// In/Out: x0 = ptr, x1 = rem. Clobbers: w2, w3, w4.
.Lskip_ws:
    cbz x1, .Lws_done
    ldrb w2, [x0]
    cmp w2, #32
    b.eq .Lws_1
    sub w3, w2, #9
    cmp w3, #4                      // 9..13
    b.ls .Lws_1
    cmp w2, #194                    // 0xC2
    b.eq .Lws_c2
    cmp w2, #225                    // 0xE1
    b.eq .Lws_e1
    cmp w2, #226                    // 0xE2
    b.eq .Lws_e2
    cmp w2, #227                    // 0xE3
    b.eq .Lws_e3
    ret
.Lws_1:
    add x0, x0, #1
    sub x1, x1, #1
    b .Lskip_ws
.Lws_c2:
    cmp x1, #2
    b.lo .Lws_done
    ldrb w3, [x0, #1]
    cmp w3, #133                    // 0x85
    b.eq .Lws_2
    cmp w3, #160                    // 0xA0
    b.ne .Lws_done
.Lws_2:
    add x0, x0, #2
    sub x1, x1, #2
    b .Lskip_ws
.Lws_e1:
    cmp x1, #3
    b.lo .Lws_done
    ldrb w3, [x0, #1]
    cmp w3, #154                    // 0x9A
    b.ne .Lws_done
    ldrb w4, [x0, #2]
    cmp w4, #128                    // 0x80
    b.ne .Lws_done
    b .Lws_3
.Lws_e2:
    cmp x1, #3
    b.lo .Lws_done
    ldrb w3, [x0, #1]
    ldrb w4, [x0, #2]
    cmp w3, #128                    // 0x80
    b.eq .Lws_e2_80
    cmp w3, #129                    // 0x81
    b.ne .Lws_done
    cmp w4, #159                    // 0x9F
    b.ne .Lws_done
    b .Lws_3
.Lws_e2_80:
    sub w3, w4, #128                // 128..138
    cmp w3, #10
    b.ls .Lws_3
    sub w3, w4, #168                // 168..169
    cmp w3, #1
    b.ls .Lws_3
    cmp w4, #175                    // 175
    b.ne .Lws_done
    b .Lws_3
.Lws_e3:
    cmp x1, #3
    b.lo .Lws_done
    ldrb w3, [x0, #1]
    cmp w3, #128
    b.ne .Lws_done
    ldrb w4, [x0, #2]
    cmp w4, #128
    b.ne .Lws_done
.Lws_3:
    add x0, x0, #3
    sub x1, x1, #3
    b .Lskip_ws
.Lws_done:
    ret

// Local helper: parse 1..2 ASCII digits at (x0, x1) into w2 (value), w3 (count).
// Advances (x0, x1) past all consecutive ASCII digits; count caps saturation if >2 so caller detects len>2.
// Clobbers: w2, w3, w4, w5.
.Lread_u2:
    mov w2, #0
    mov w3, #0
    mov w5, #10
.Lru2_loop:
    cbz x1, .Lru2_done
    ldrb w4, [x0]
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi .Lru2_done
    add x0, x0, #1
    sub x1, x1, #1
    add w3, w3, #1
    cmp w3, #2
    b.hi .Lru2_loop
    madd w2, w2, w5, w4
    b .Lru2_loop
.Lru2_done:
    ret

// int64_t date_read(const uint8_t *p, uint64_t n, DATE *out)
// Parses chrono::DateTime<Utc>::from_str dates as defined in specs/Dates.antt `date`.
// Writes sec (since 1970-01-01T00:00:00Z), ns (1e9 + frac for leap second :60), zero=0.
// Returns 0 on success, NOT_MINE on invalid input.
FN(date_read)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x2                     // DATE *out
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    // Optional year sign ('+' or '-')
    ldrb w20, [x0]                  // w20 = first byte (sign if '+'/'-')
    cmp w20, #'+'
    b.eq .Ldr_signed
    cmp w20, #'-'
    b.ne .Ldr_year_digits
.Ldr_signed:
    add x0, x0, #1
    sub x1, x1, #1
.Ldr_year_digits:
    mov x2, #0                      // year value (clamped at 10000)
    mov x3, #0                      // digit count
    mov x5, #10
    mov x6, #9999
.Ldr_yloop:
    cbz x1, .Ldr_yend
    ldrb w4, [x0]
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi .Ldr_yend
    add x0, x0, #1
    sub x1, x1, #1
    add x3, x3, #1
    cmp x2, x6
    b.hi .Ldr_yloop
    madd x2, x2, x5, x4
    cmp x2, x6
    b.ls .Ldr_yloop
    mov x2, #10000
    b .Ldr_yloop
.Ldr_yend:
    cbz x3, .Ldr_bad
    cmp w20, #'+'
    b.eq .Ldr_y_plus
    cmp w20, #'-'
    b.eq .Ldr_y_minus
    // Unsigned: 1..4 digits, <= 9999
    cmp x3, #4
    b.hi .Ldr_bad
    cmp x2, x6
    b.hi .Ldr_bad
    b .Ldr_y_ok
.Ldr_y_plus:
    cmp x2, x6
    b.hi .Ldr_bad
    b .Ldr_y_ok
.Ldr_y_minus:
    cbnz x2, .Ldr_bad               // -0..0 only
.Ldr_y_ok:
    mov w20, w2                     // w20 = year (0..9999)
    // Expect '-' (chrono allows whitespace before and after '-')
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #'-'
    b.ne .Ldr_bad
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    // Month: 1..2 digits, 1..12
    bl .Lread_u2
    cmp w3, #1
    b.lo .Ldr_bad
    cmp w3, #2
    b.hi .Ldr_bad
    cmp w2, #1
    b.lo .Ldr_bad
    cmp w2, #12
    b.hi .Ldr_bad
    mov w21, w2                     // w21 = month (1..12)
    // Expect '-'
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #'-'
    b.ne .Ldr_bad
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    // Day: 1..2 digits, 1..days_in(year, month)
    bl .Lread_u2
    cmp w3, #1
    b.lo .Ldr_bad
    cmp w3, #2
    b.hi .Ldr_bad
    cmp w2, #1
    b.lo .Ldr_bad
    // Compute days_in(w20, w21) -> w6
    ADDR x4, month_days
    ldrb w6, [x4, x21]
    cmp w21, #2
    b.ne .Ldr_chk_day
    tst w20, #3
    b.ne .Ldr_chk_day
    mov w5, #100
    udiv w7, w20, w5
    msub w8, w7, w5, w20
    cbnz w8, .Ldr_leap
    tst w7, #3                      // (year / 100) % 4 == 0 <-> year % 400 == 0
    b.ne .Ldr_chk_day
.Ldr_leap:
    mov w6, #29
.Ldr_chk_day:
    cmp w2, w6
    b.hi .Ldr_bad
    mov w22, w2                     // w22 = day (1..days_in)
    // Separator: 'T', 't', or ' '
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #'T'
    b.eq .Ldr_sep_ok
    cmp w4, #'t'
    b.eq .Ldr_sep_ok
    cmp w4, #' '
    b.ne .Ldr_bad
.Ldr_sep_ok:
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    // Hour: 1..2 digits, 0..23
    bl .Lread_u2
    cmp w3, #1
    b.lo .Ldr_bad
    cmp w3, #2
    b.hi .Ldr_bad
    cmp w2, #23
    b.hi .Ldr_bad
    mov w23, w2                     // w23 = hour
    // Expect ':' (chrono allows whitespace before and after ':')
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #':'
    b.ne .Ldr_bad
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    // Minute: 1..2 digits, 0..59
    bl .Lread_u2
    cmp w3, #1
    b.lo .Ldr_bad
    cmp w3, #2
    b.hi .Ldr_bad
    cmp w2, #59
    b.hi .Ldr_bad
    mov w5, #60
    madd w23, w23, w5, w2           // w23 = local_minutes (0..1439)
    // Expect ':'
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #':'
    b.ne .Ldr_bad
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    // Second: 1..2 digits, 0..60
    bl .Lread_u2
    cmp w3, #1
    b.lo .Ldr_bad
    cmp w3, #2
    b.hi .Ldr_bad
    cmp w2, #60
    b.hi .Ldr_bad
    mov w24, w2                     // w24 = second (0..60)
    // Optional fractional seconds: '.' followed by at least one digit
    mov x9, #0                      // x9 = frac_nanos (0..999999999)
    cmp x1, #2
    b.lo .Ldr_zone
    ldrb w4, [x0]
    cmp w4, #'.'
    b.ne .Ldr_zone
    ldrb w4, [x0, #1]
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi .Ldr_zone
    add x0, x0, #1
    sub x1, x1, #1
    ADDR x4, const_100000000
    ldr x10, [x4]                   // unit = 100000000
    mov x5, #10
.Ldr_frac_loop:
    cbz x1, .Ldr_zone
    ldrb w4, [x0]
    sub w4, w4, #'0'
    cmp w4, #9
    b.hi .Ldr_zone
    add x0, x0, #1
    sub x1, x1, #1
    madd x9, x4, x10, x9
    udiv x10, x10, x5
    b .Ldr_frac_loop
.Ldr_zone:
    // Save frac_nanos in x11 across .Lskip_ws (which only clobbers w2, w3, w4)
    mov x11, x9
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    // 'Z' or 'z'
    orr w5, w4, #0x20
    cmp w5, #'z'
    b.ne .Ldr_chk_utc
    add x0, x0, #1
    sub x1, x1, #1
    bl .Lskip_ws
    cbnz x1, .Ldr_bad
    add w23, w23, #1440             // utc_minutes = 1440 + local
    b .Ldr_compute
.Ldr_chk_utc:
    cmp x1, #3
    b.lo .Ldr_chk_off
    cmp w5, #'u'
    b.ne .Ldr_chk_off
    ldrb w6, [x0, #1]
    orr w6, w6, #0x20
    cmp w6, #'t'
    b.ne .Ldr_chk_off
    ldrb w6, [x0, #2]
    orr w6, w6, #0x20
    cmp w6, #'c'
    b.ne .Ldr_chk_off
    add x0, x0, #3
    sub x1, x1, #3
    bl .Lskip_ws
    cbnz x1, .Ldr_bad
    add w23, w23, #1440
    b .Ldr_compute
.Ldr_chk_off:
    // '+', '-', or Unicode minus 0xE2 0x88 0x92
    mov w12, #0                     // w12 = is_plus (1 for '+', 0 for minus)
    cmp w4, #'+'
    b.eq .Ldr_off_plus
    cmp w4, #'-'
    b.eq .Ldr_off_minus
    cmp x1, #3
    b.lo .Ldr_bad
    cmp w4, #0xE2
    b.ne .Ldr_bad
    ldrb w6, [x0, #1]
    cmp w6, #0x88
    b.ne .Ldr_bad
    ldrb w6, [x0, #2]
    cmp w6, #0x92
    b.ne .Ldr_bad
    add x0, x0, #3
    sub x1, x1, #3
    b .Ldr_off_hm
.Ldr_off_plus:
    mov w12, #1
.Ldr_off_minus:
    add x0, x0, #1
    sub x1, x1, #1
.Ldr_off_hm:
    cmp x1, #2
    b.lo .Ldr_bad
    ldrb w4, [x0]
    ldrb w5, [x0, #1]
    sub w4, w4, #'0'
    sub w5, w5, #'0'
    cmp w4, #9
    b.hi .Ldr_bad
    cmp w5, #9
    b.hi .Ldr_bad
    mov w6, #10
    madd w7, w4, w6, w5             // oh
    cmp w7, #23
    b.hi .Ldr_bad
    add x0, x0, #2
    sub x1, x1, #2
    // Optional colons and Unicode whitespace between offset hours and minutes (dates.rt skip_gap)
.Ldr_off_gap:
    bl .Lskip_ws
    cbz x1, .Ldr_bad
    ldrb w4, [x0]
    cmp w4, #':'
    b.ne .Ldr_off_min
    add x0, x0, #1
    sub x1, x1, #1
    b .Ldr_off_gap
.Ldr_off_min:
    cmp x1, #2
    b.lo .Ldr_bad
    ldrb w4, [x0]
    ldrb w5, [x0, #1]
    sub w4, w4, #'0'
    sub w5, w5, #'0'
    cmp w4, #9
    b.hi .Ldr_bad
    cmp w5, #9
    b.hi .Ldr_bad
    mov w6, #10
    madd w8, w4, w6, w5             // om
    cmp w8, #59
    b.hi .Ldr_bad
    add x0, x0, #2
    sub x1, x1, #2
    bl .Lskip_ws
    cbnz x1, .Ldr_bad
    mov w6, #60
    madd w7, w7, w6, w8             // off = oh * 60 + om
    add w23, w23, #1440
    cbz w12, .Ldr_off_add
    sub w23, w23, w7                // '+' -> 1440 + local - off
    b .Ldr_compute
.Ldr_off_add:
    add w23, w23, w7                // '-' -> 1440 + local + off
.Ldr_compute:
    // Check leaves(shift, year, month, day) where shift = w23 / 1440 (0, 1, or 2)
    mov w6, #1440
    udiv w7, w23, w6                // shift
    cbnz w7, .Ldr_chk_hi
    // shift == 0: fails iff y==0 && m==1 && d==1
    cbnz w20, .Ldr_in_range
    cmp w21, #1
    b.ne .Ldr_in_range
    cmp w22, #1
    b.eq .Ldr_bad
    b .Ldr_in_range
.Ldr_chk_hi:
    cmp w7, #2
    b.ne .Ldr_in_range
    // shift == 2: fails iff y==9999 && m==12 && d==31
    mov w8, #9999
    cmp w20, w8
    b.ne .Ldr_in_range
    cmp w21, #12
    b.ne .Ldr_in_range
    cmp w22, #31
    b.eq .Ldr_bad
.Ldr_in_range:
    // days_to(y, m, d):
    // my = (m < 3) ? (y + 399) : (y + 400)
    // days = my*365 + my/4 - my/100 + my/400 + (153*((m+9)%12)+2)/5 + (d-1)
    mov w2, w20
    cmp w21, #3
    b.lo .Ldr_m_lt3
    add x2, x2, #400
    sub x3, x21, #3                 // (m + 9) % 12 when m >= 3
    b .Ldr_days
.Ldr_m_lt3:
    add x2, x2, #399
    add x3, x21, #9                 // (m + 9) % 12 when m < 3
.Ldr_days:
    mov x4, #365
    mul x5, x2, x4
    add x5, x5, x2, lsr #2          // + my/4
    mov x4, #100
    udiv x6, x2, x4                 // my/100
    sub x5, x5, x6
    add x5, x5, x6, lsr #2          // + my/400
    mov x4, #153
    mul x3, x3, x4
    add x3, x3, #2
    mov x4, #5
    udiv x3, x3, x4
    add x5, x5, x3
    sub w22, w22, #1
    add x5, x5, x22                 // x5 = days_to(y, m, d)
    // Total seconds since 1 March -400 = (days - 1) * 86400 + utc_minutes * 60 + sec_at
    sub x5, x5, #1
    ADDR x4, const_86400
    ldr x6, [x4]
    mul x5, x5, x6
    mov x6, #60
    madd x5, x23, x6, x5
    // Leap second :60 -> sec_at = 59, ns = 1000000000 + frac
    cmp w24, #60
    b.ne .Ldr_no_leap_sec
    add x5, x5, #59
    ADDR x4, const_1000000000
    ldr x6, [x4]
    add x11, x11, x6
    b .Ldr_store
.Ldr_no_leap_sec:
    add x5, x5, x24
.Ldr_store:
    ADDR x4, sec_to_1970
    ldr x6, [x4]
    sub x5, x5, x6                  // signed seconds since 1970-01-01T00:00:00Z
    str x5, [x19]                   // out->sec
    str w11, [x19, #8]              // out->ns
    str wzr, [x19, #12]             // out->zero = 0
    mov x0, #0
    b .Ldr_ret
.Ldr_bad:
    mov x0, #NOT_MINE
.Ldr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(date_read)

// Local helper: write 2 decimal digits of w0 (0..99) to [x8], advancing x8 by 2.
// Clobbers: w1, w2, w3.
.Lput2:
    mov w1, #10
    udiv w2, w0, w1
    msub w3, w2, w1, w0
    add w2, w2, #'0'
    add w3, w3, #'0'
    strb w2, [x8], #1
    strb w3, [x8], #1
    ret

// Local helper: write 3 decimal digits of w0 (0..999) to [x8], advancing x8 by 3.
// Clobbers: w0, w1, w2, w3.
.Lput3:
    mov w1, #100
    udiv w2, w0, w1
    msub w0, w2, w1, w0
    add w2, w2, #'0'
    strb w2, [x8], #1
    b .Lput2

// void out_date(const DATE *date)
// Appends RFC 3339 UTC timestamp without quotes as specs/Dates.antt `shown`.
FN(out_date)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..63] is 32-byte output buffer (max 30 bytes)
    ldr x1, [x0]                    // sec (since 1970)
    ldr w19, [x0, #8]               // ns
    ADDR x2, sec_to_1970
    ldr x3, [x2]
    add x1, x1, x3                  // t = seconds since 1 March -400
    ADDR x2, const_86400
    ldr x3, [x2]
    udiv x4, x1, x3                 // x4 = days
    msub x5, x4, x3, x1             // x5 = tod (0..86399)
    // Civil date from days since 1 March -400 (Hinnant)
    ADDR x2, const_146097
    ldr x3, [x2]
    udiv x6, x4, x3                 // era
    msub x7, x6, x3, x4             // doe (0..146096)
    mov x3, #1460
    udiv x8, x7, x3                 // doe / 1460
    mov x3, #36524
    udiv x9, x7, x3                 // doe / 36524
    ADDR x2, const_146097
    ldr x3, [x2]
    sub x3, x3, #1                  // 146096
    cmp x7, x3
    cset x10, eq                    // doe / 146096 (0 or 1 since doe <= 146096)
    sub x11, x7, x8
    add x11, x11, x9
    sub x11, x11, x10
    mov x3, #365
    udiv x11, x11, x3               // yoe (0..399)
    mov x3, #400
    madd x12, x6, x3, x11           // y = yoe + era * 400 (march_year)
    mov x3, #365
    mul x8, x11, x3
    add x8, x8, x11, lsr #2         // + yoe / 4
    mov x3, #100
    udiv x9, x11, x3                // yoe / 100
    sub x8, x8, x9
    sub x8, x7, x8                  // doy (0..365)
    mov x3, #5
    mul x9, x8, x3
    add x9, x9, #2
    mov x3, #153
    udiv x9, x9, x3                 // mp (0..11)
    mul x10, x9, x3
    add x10, x10, #2
    mov x3, #5
    udiv x10, x10, x3
    sub x10, x8, x10
    add x10, x10, #1                // day (1..31)
    cmp x9, #10
    b.lo .Lod_m_ge3
    sub x11, x9, #9                 // month = 1 or 2
    sub x12, x12, #399              // year = y - 400 + 1
    b .Lod_tod
.Lod_m_ge3:
    add x11, x9, #3                 // month = 3..12
    sub x12, x12, #400              // year = y - 400
.Lod_tod:
    // Time of day from x5 (0..86399)
    mov x3, #3600
    udiv x13, x5, x3                // hour (0..23)
    msub x5, x13, x3, x5
    mov x3, #60
    udiv x14, x5, x3                // minute (0..59)
    msub x15, x14, x3, x5           // second (0..59)
    // Check leap second: ns >= 1000000000
    ADDR x2, const_1000000000
    ldr x3, [x2]
    cmp x19, x3
    b.lo .Lod_fmt
    sub w19, w19, w3                // frac = ns - 1e9
    add w15, w15, #1                // second = 60
.Lod_fmt:
    // Save month(x11), day(x10), hour(x13), minute(x14), second(x15)
    // .Lput2 only clobbers w0, w1, w2, w3 and advances x8.
    add x8, sp, #32
    mov x20, x8                     // save buf start
    // YYYY
    mov w1, #100
    udiv w0, w12, w1                // year / 100
    msub w12, w0, w1, w12           // year % 100
    bl .Lput2
    mov w0, w12
    bl .Lput2
    mov w1, #'-'
    strb w1, [x8], #1
    mov w0, w11                     // month
    bl .Lput2
    mov w1, #'-'
    strb w1, [x8], #1
    mov w0, w10                     // day
    bl .Lput2
    mov w1, #'T'
    strb w1, [x8], #1
    mov w0, w13                     // hour
    bl .Lput2
    mov w1, #':'
    strb w1, [x8], #1
    mov w0, w14                     // minute
    bl .Lput2
    mov w1, #':'
    strb w1, [x8], #1
    mov w0, w15                     // second
    bl .Lput2
    // Fractional seconds: 0, 3, 6, or 9 digits
    cbz w19, .Lod_z
    mov w1, #'.'
    strb w1, [x8], #1
    ADDR x2, const_1000000
    ldr w4, [x2]
    udiv w0, w19, w4                // ms (0..999)
    msub w19, w0, w4, w19           // rem_us_ns (0..999999)
    bl .Lput3
    cbz w19, .Lod_z
    mov w4, #1000
    udiv w0, w19, w4                // us (0..999)
    msub w19, w0, w4, w19           // ns_rem (0..999)
    bl .Lput3
    cbz w19, .Lod_z
    mov w0, w19
    bl .Lput3
.Lod_z:
    mov w1, #'Z'
    strb w1, [x8], #1
    mov x0, x20
    sub x1, x8, x20
    bl SYM(out_bytes)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(out_date)

NOTE_STACK
