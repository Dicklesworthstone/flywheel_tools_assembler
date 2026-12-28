// help.S (arm64): `br .. --help`, `-h` and `br help ..` (S37). line.S finds the command, and the pages are packed in help_data.h.
#include "asm.h"
#include "layout.h"

RODATA
#include "help_data.h"
hp_on_head: .ascii "\033[1m\033[4m"                 // clap's styles: bold and underlined for a heading,
hp_on_word: .ascii "\033[1m"                        // bold for what is typed as it stands
hp_off: .ascii "\033[0m"
hp_sub_1: .asciz "Print this message or the help of the given subcommand(s)\n\nUsage: "
hp_sub_2: .asciz "\n\nArguments:\n  [COMMAND]...  Print help for the subcommand(s)\n"
hp_usage_word: .asciz "Usage: "
hp_commands: .asciz "Commands:\n"
hp_arguments: .asciz "Arguments:\n"
hp_options: .asciz "Options:\n"
hp_possible: .asciz "          Possible values:\n"
hp_value: .asciz "          - "
hp_short: .asciz "  -"
hp_long_behind: .asciz ", --"
hp_long: .asciz "      --"
hp_two: .asciz "  "
hp_env_1: .asciz "[env: BR_AGENT_NAME=]"
hp_env_2: .asciz "[env: BR_HARNESS=]"
hp_env_3: .asciz "[env: BR_MODEL=]"
hp_no_color: .asciz "NO_COLOR="
hp_force: .asciz "CLICOLOR_FORCE="
hp_clicolor: .asciz "CLICOLOR="
hp_term: .asciz "TERM="
hp_ci: .asciz "CI="
hp_zero: .asciz "0"
hp_dumb: .asciz "dumb"
hp_spaces: .ascii "                                                "

TEXT
// void help_text(uint64_t command, uint64_t is_short, STR *out): the page as clap has it, without a value in `[env: ..=]`.
FN(help_text)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x2
    ADDR x9, help_at
    ldrh w9, [x9, x0, lsl #1]
    and x10, x9, #0x7fff
    lsr w9, w9, #15                 // has it a short page of its own?
    cmp x1, #0
    csel x9, x9, xzr, ne
    add x10, x10, x9
    ADDR x9, help_off
    add x9, x9, x10, lsl #2
    ldp w20, w21, [x9]
    add x0, x21, #32
    bl SYM(arena_alloc)
    mov x22, x0
    mov x1, x0
    ADDR x0, help_packed
    mov x2, x21
    bl SYM(unpack)
    add x9, x22, x20
    sub x10, x21, x20
    stp x9, x10, [x19]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(help_text)

// int64_t help_note(uint64_t command): the short page as the message of a wrong line, on standard error: 2, or NOT_MINE as below.
FN(help_note)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x1, #1
    add x2, sp, #32
    bl SYM(help_text)
    ldp x0, x1, [sp, #32]
    mov x2, x19
    mov x3, #2
    bl hp_show
    cmn x0, #1
    b.eq 1f
    mov x0, #0
    bl SYM(out_as_note)
    mov x0, #2
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(help_note)

// int64_t help_page(uint64_t command, uint64_t is_short): the page as the answer: 1, or NOT_MINE for a value in it that isn't UTF-8.
FN(help_page)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x2, sp, #32
    bl SYM(help_text)
    ldp x0, x1, [sp, #32]
    mov x2, x19
    mov x3, #1
    bl hp_show
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(help_page)

// int64_t help_sub_page(const char *usage): what `br help help`, `br dep help help` .. say. usage is `br dep help [COMMAND]...`. It returns 1.
FN(help_sub_page)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x0
    mov x0, #1024
    bl SYM(arena_alloc)
    str x0, [sp, #32]
    mov x19, x0
    ADDR x0, hp_sub_1
    bl hp_put_c
    mov x0, x20
    bl hp_put_c
    ADDR x0, hp_sub_2
    bl hp_put_c
    ldr x0, [sp, #32]
    sub x1, x19, x0
    mov x2, #0
    mov x3, #1
    bl hp_show
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(help_sub_page)

// ---------------------------------------------------------------- the answer
// hp_show(x0 page, x1 its length, x2 command, x3 = 1 or 2, where it goes): to the answer, in colors if clap would, and with the values of the
// environment. 1 or NOT_MINE. [sp, #72]: is something to be taken out at the end?
// x19 where the next copy begins, x20 where we are, x21 the end, x22 the indent of a value's further lines, x23 which variable
hp_show:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x20, x0
    add x21, x0, x1
    mov x22, #0
    cmp x2, #13
    b.eq 1f
    cmp x2, #42
    b.ne 2f
1:  mov x22, #10
    b 5f
2:  cmp x2, #31
    b.ne 3f
    mov x22, #37
    b 5f
3:  cmp x2, #7
    b.eq 4f
    cmp x2, #14
    b.eq 4f
    cmp x2, #41
    b.ne 5f
4:  mov x22, #38
5:  str xzr, [sp, #72]
    mov x0, x3
    bl SYM(clap_colored)
    cbnz x0, 50f
    bl hp_odd_values
    cbz x0, 6f
    str x0, [sp, #72]
50: mov x0, x20
    mov x1, x21
    add x2, sp, #56
    bl hp_style
    ldp x20, x21, [sp, #56]
6:  mov x19, x20
7:  cmp x20, x21
    b.hs 30f
    ldrb w9, [x20]
    cmp w9, #'['
    b.eq 8f
    add x20, x20, #1
    b 7b
8:  ADDR x23, hp_env_1
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl hp_begins
    cbnz x0, 9f
    ADDR x23, hp_env_2
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl hp_begins
    cbnz x0, 9f
    ADDR x23, hp_env_3
    mov x0, x20
    mov x1, x21
    mov x2, x23
    bl hp_begins
    cbnz x0, 9f
    add x20, x20, #1
    b 7b
9:  add x0, x23, #6                 // the name and "=", and then "]", which env_find must not see
    bl hp_value_of
    mov x23, x0
10: ldrb w9, [x20], #1              // the page up to its "]", which comes behind the value
    cmp w9, #']'
    b.ne 10b
    sub x20, x20, #1
    mov x0, x19
    sub x1, x20, x19
    bl SYM(out_bytes)
    mov x19, x20
    cbz x23, 7b
    mov x0, x23
    bl hp_length
    mov x20, x0
    mov x0, x23
    mov x1, x20
    bl SYM(k_utf8)
    cbnz x0, 11f
    mov x0, x23
    mov x1, x20
    bl hp_lossy_cstr
    mov x23, x0
11: mov x20, x23                    // the value, line by line
12: ldrb w9, [x20]
    cbz w9, 13f
    add x20, x20, #1
    cmp w9, #'\n'
    b.ne 12b
    mov x0, x23
    sub x1, x20, x23
    bl SYM(out_bytes)
    mov x23, x20
    ADDR x0, hp_spaces
    mov x1, x22
    bl SYM(out_bytes)
    b 12b
13: mov x0, x23
    sub x1, x20, x23
    bl SYM(out_bytes)
    mov x20, x19
    b 7b
30: mov x0, x19
    sub x1, x21, x19
    bl SYM(out_bytes)
    ldr x9, [sp, #72]
    cbz x9, 31f
    ADDR x19, SYM(g_ctx)
    ldp x0, x1, [x19, #CTX_OUT_PTR]
    bl SYM(ansi_strip)
    str x0, [x19, #CTX_OUT_LEN]
31: mov x0, #1
    b 41f
40: mov x0, #NOT_MINE
41: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// hp_lossy_cstr(x0 = const char *src, x1 = len) -> x0 = NUL-terminated arena UTF-8 string (Rust/WHATWG from_utf8_lossy).
.p2align 2
hp_lossy_cstr:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    add x9, x1, x1, lsl #1          // len * 3
    add x0, x9, #1
    bl SYM(arena_alloc)
    mov x21, x0                     // base
    mov x22, x0                     // out
1:  cmp x19, x20
    b.hs 9f
    ldrb w9, [x19]
    tbnz w9, #7, 2f
    strb w9, [x22], #1
    add x19, x19, #1
    b 1b
2:  cmp w9, #0xC2
    b.lo 81f
    cmp w9, #0xDF
    b.hi 3f
    // 2-byte sequence
    add x13, x19, #1
    cmp x13, x20
    b.hs 81f
    ldrb w10, [x19, #1]
    and w14, w10, #0xC0
    cmp w14, #0x80
    b.ne 81f
    strb w9, [x22], #1
    strb w10, [x22], #1
    add x19, x19, #2
    b 1b
3:  cmp w9, #0xEF
    b.hi 4f
    // 3-byte sequence
    add x13, x19, #1
    cmp x13, x20
    b.hs 81f
    ldrb w10, [x19, #1]
    mov w14, #0x80
    mov w15, #0xBF
    cmp w9, #0xE0
    b.ne 31f
    mov w14, #0xA0
    b 32f
31: cmp w9, #0xED
    b.ne 32f
    mov w15, #0x9F
32: cmp w10, w14
    b.lo 81f
    cmp w10, w15
    b.hi 81f
    add x13, x19, #2
    cmp x13, x20
    b.hs 82f
    ldrb w11, [x19, #2]
    and w14, w11, #0xC0
    cmp w14, #0x80
    b.ne 82f
    strb w9, [x22], #1
    strb w10, [x22], #1
    strb w11, [x22], #1
    add x19, x19, #3
    b 1b
4:  cmp w9, #0xF4
    b.hi 81f
    // 4-byte sequence
    add x13, x19, #1
    cmp x13, x20
    b.hs 81f
    ldrb w10, [x19, #1]
    mov w14, #0x80
    mov w15, #0xBF
    cmp w9, #0xF0
    b.ne 41f
    mov w14, #0x90
    b 42f
41: cmp w9, #0xF4
    b.ne 42f
    mov w15, #0x8F
42: cmp w10, w14
    b.lo 81f
    cmp w10, w15
    b.hi 81f
    add x13, x19, #2
    cmp x13, x20
    b.hs 82f
    ldrb w11, [x19, #2]
    and w14, w11, #0xC0
    cmp w14, #0x80
    b.ne 82f
    add x13, x19, #3
    cmp x13, x20
    b.hs 83f
    ldrb w12, [x19, #3]
    and w14, w12, #0xC0
    cmp w14, #0x80
    b.ne 83f
    strb w9, [x22], #1
    strb w10, [x22], #1
    strb w11, [x22], #1
    strb w12, [x22], #1
    add x19, x19, #4
    b 1b
81: add x19, x19, #1
    b 85f
82: add x19, x19, #2
    b 85f
83: add x19, x19, #3
85: mov w9, #0xEF
    strb w9, [x22], #1
    mov w9, #0xBF
    strb w9, [x22], #1
    mov w9, #0xBD
    strb w9, [x22], #1
    b 1b
9:  strb wzr, [x22]
    mov x0, x21
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// hp_value_of(x0 "NAME=]"): the variable's value, or 0 without one
hp_value_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x9, sp, #16
1:  ldrb w10, [x0], #1
    cmp w10, #']'
    b.eq 2f
    strb w10, [x9], #1
    b 1b
2:  strb wzr, [x9]
    add x0, sp, #16
    bl SYM(env_find)
    ldp x29, x30, [sp], #48
    ret

// hp_length(x0 C string)
hp_length:
    mov x9, x0
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x0, x9, x0
    sub x0, x0, #1
    ret

// hp_odd_values(): 1 if a value of the environment has a control character, which anstream takes out of a page without colors
hp_odd_values:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, hp_env_1
    add x0, x0, #6                  // the name and "=]"
    bl hp_value_of
    bl hp_odd
    cbnz x0, 9f
    ADDR x0, hp_env_2
    add x0, x0, #6                  // the name and "=]"
    bl hp_value_of
    bl hp_odd
    cbnz x0, 9f
    ADDR x0, hp_env_3
    add x0, x0, #6                  // the name and "=]"
    bl hp_value_of
    bl hp_odd
9:  ldp x29, x30, [sp], #16
    ret

// hp_odd(x0 C string or 0)
hp_odd:
    cbz x0, 2f
1:  ldrb w9, [x0], #1
    cbz w9, 2f
    cmp w9, #0x7f
    b.eq 3f
    cmp w9, #' '
    b.hs 1b
3:  mov x0, #1
    ret
2:  mov x0, #0
    ret

// ---------------------------------------------------------------- colors, as anstream decides and clap writes them
// uint64_t clap_colored(uint64_t fd): 1 if clap would write colors to standard output (1) or standard error (2)
FN(clap_colored)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x0
    ADDR x0, hp_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 8f
1:  ADDR x0, hp_force
    bl SYM(env_find)
    cbz x0, 2f
    ldrb w9, [x0]
    cbnz w9, 7f
2:  ADDR x0, hp_clicolor
    bl SYM(env_find)
    mov x19, x0                     // it is there, and isn't "0": then a TERM that is missing or dumb doesn't matter
    cbz x0, 3f
    ADDR x1, hp_zero
    bl SYM(c_equal)
    cbnz x0, 8f
3:  mov x0, x20
    bl SYM(sys_isatty)
    cbz x0, 8f
    cbnz x19, 7f
    ADDR x0, hp_ci
    bl SYM(env_find)
    cbnz x0, 7f
    ADDR x0, hp_term
    bl SYM(env_find)
    cbz x0, 8f
    ADDR x1, hp_dumb
    bl SYM(c_equal)
    eor x0, x0, #1
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(clap_colored)

// uint64_t ansi_strip(uint8_t *text, uint64_t n): takes the escape sequences and control characters out of a text in UTF-8, in its place, as
// anstream 1.0.0 does (adapter/strip.rs, next_bytes): the new length. White space is kept, also inside of a sequence, which then goes on
// behind the text that follows, up to the next control character.
// x0 from, x1 the end, x2 to, x3 its begin, w4 the state, w5 the byte
#define AS_GROUND 0
#define AS_ESCAPE 1
#define AS_ESCAPE_MORE 2
#define AS_CSI 3
#define AS_DCS 4
#define AS_DCS_PARAM 5
#define AS_DCS_MORE 6
#define AS_DCS_IGNORE 7
#define AS_STRING 8     // to 0x9c: what a DCS passes through, SOS, PM, APC
#define AS_OSC 9
FN(ansi_strip)
    add x1, x0, x1
    mov x2, x0
    mov x3, x0
    mov w4, #AS_GROUND
// what isn't printed
1:  cmp x0, x1
    b.hs 90f
    ldrb w5, [x0]
    cmp w5, #0x1b
    b.eq 20f
    cmp w5, #0x18
    b.eq 21f
    cmp w5, #0x1a
    b.eq 21f
    cmp w4, #AS_ESCAPE_MORE
    b.hi 4f
    b.eq 5f
    cbnz w4, 7f
    cmp w5, #0x7f                   // on the ground
    b.eq 22f
    b.hi 3f
    cmp w5, #' '
    b.hs 50f
2:  cmp w5, #13                     // \t \n \f \r, but not \v
    b.hi 22f
    cmp w5, #9
    b.lo 22f
    cmp w5, #11
    b.eq 22f
    b 50f
3:  cmp w5, #0xc2
    b.lo 22f
    cmp w5, #0xf4
    b.ls 50f
    b 22f
4:  cmp w4, #AS_CSI
    b.ne 10f
    cmp w5, #' '
    b.lo 2b
    cmp w5, #0x40
    b.lo 22f
    b 6f
5:  cmp w5, #' '                    // ESC and intermediates
    b.lo 2b
    cmp w5, #0x30
    b.lo 22f
6:  cmp w5, #0x7e
    b.hi 22f
    b 21f
7:  cmp w5, #' '                    // behind ESC
    b.lo 2b
    cmp w5, #0x7e
    b.hi 22f
    mov w4, #AS_ESCAPE_MORE
    cmp w5, #0x30
    b.lo 22f
    mov w4, #AS_CSI
    cmp w5, #'['
    b.eq 22f
    mov w4, #AS_OSC
    cmp w5, #']'
    b.eq 22f
    mov w4, #AS_DCS
    cmp w5, #'P'
    b.eq 22f
    mov w4, #AS_STRING
    cmp w5, #'X'
    b.eq 22f
    cmp w5, #'^'
    b.eq 22f
    cmp w5, #'_'
    b.eq 22f
    b 21f
10: cmp w4, #AS_OSC
    b.ne 11f
    cmp w5, #7
    b.eq 21f
    b 22f
11: cmp w4, #AS_DCS_IGNORE
    b.lo 12f
    cmp w5, #0x9c
    b.eq 21f
    b 22f
12: cmp w5, #' '                    // the head of a DCS
    b.lo 22f
    cmp w5, #0x7e
    b.hi 22f
    cmp w5, #0x40
    b.hs 15f
    cmp w5, #0x30
    b.hs 13f
    mov w4, #AS_DCS_MORE
    b 22f
13: cmp w4, #AS_DCS_MORE
    b.eq 14f
    cmp w4, #AS_DCS
    mov w4, #AS_DCS_PARAM
    b.eq 22f
    cmp w5, #0x3c
    b.lo 22f
14: mov w4, #AS_DCS_IGNORE
    b 22f
15: mov w4, #AS_STRING
    b 22f
20: mov w4, #AS_ESCAPE
    b 22f
21: mov w4, #AS_GROUND
22: add x0, x0, #1
    b 1b
// what is: the state stays as it was, unless a character of more than one byte ends it
50: cmp x0, x1
    b.hs 90f
    ldrb w5, [x0]
    cmp w5, #0x7f
    b.eq 1b
    b.hi 53f
    cmp w5, #' '
    b.hs 52f
    cmp w5, #0x18
    b.eq 21b
    cmp w5, #0x1a
    b.eq 21b
    cmp w5, #13
    b.hi 1b
    cmp w5, #9
    b.lo 1b
    cmp w5, #11
    b.eq 1b
52: strb w5, [x2], #1
    add x0, x0, #1
    b 50b
53: cmp w5, #0xc2
    b.lo 1b
    cmp w5, #0xf4
    b.hi 1b
    mov w4, #AS_GROUND
    mov x6, #2
    cmp w5, #0xe0
    cinc x6, x6, hs
    cmp w5, #0xf0
    cinc x6, x6, hs
54: ldrb w5, [x0], #1
    strb w5, [x2], #1
    sub x6, x6, #1
    cmp x0, x1
    b.hs 90f
    cbnz x6, 54b
    b 50b
90: sub x0, x2, x3
    ret
END(ansi_strip)

// The functions from here on write at x19, and move it.
// hp_put(x0 text, x1 its end): 16 bytes at a time, so there is room behind both
hp_put:
    cmp x0, x1
    b.hs 2f
    mov x9, x19
    sub x1, x1, x0
    add x19, x19, x1
1:  ldr q0, [x0], #16
    str q0, [x9], #16
    cmp x9, x19
    b.lo 1b
2:  ret

hp_put_c:
    ldrb w9, [x0], #1
    cbz w9, 1f
    strb w9, [x19], #1
    b hp_put_c
1:  ret

// hp_word(x0 text, x1 its end): bold. hp_head: as a heading
hp_head:
    ADDR x9, hp_on_head
    ldr x10, [x9]
    str x10, [x19], #8
    b hp_word_rest
hp_word:
    ADDR x9, hp_on_word
    ldr w10, [x9]
    str w10, [x19], #4
hp_word_rest:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl hp_put
    ADDR x9, hp_off
    ldr w10, [x9]
    str w10, [x19], #4
    ldp x29, x30, [sp], #16
    ret

// hp_begins(x0 text, x1 its end, x2 C string): does the text begin with it?
hp_begins:
    ldrb w9, [x2], #1
    cbz w9, 1f
    cmp x0, x1
    b.hs 2f
    ldrb w10, [x0], #1
    cmp w10, w9
    b.eq hp_begins
2:  mov x0, #0
    ret
1:  mov x0, #1
    ret

// hp_flag_end(x0 in an option's name): behind the name
hp_flag_end:
1:  ldrb w9, [x0]
    cmp w9, #'-'
    b.eq 2f
    cmp w9, #'_'
    b.eq 2f
    sub w10, w9, #'0'
    cmp w10, #10
    b.lo 2f
    orr w10, w9, #0x20
    sub w10, w10, #'a'
    cmp w10, #26
    b.hs 3f
2:  add x0, x0, #1
    b 1b
3:  ret

// hp_style(x0 page, x1 its end, x2 out): the page with clap's escapes, its begin and its end to out. Each line of a page ends with \n.
// x20 the line, x21 the page's end, x22 the line's end, at its \n. x23 the section: 0 above "Usage:", 1 behind it, 2 commands,
// 3 arguments, 4 options. x24: are we in a list of possible values?
hp_style:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x2, [sp, #64]
    mov x20, x0
    mov x21, x1
    sub x0, x1, x0
    lsl x0, x0, #3
    add x0, x0, #64
    bl SYM(arena_alloc)
    str x0, [sp, #80]
    mov x19, x0
    mov x23, #0
    mov x24, #0
1:  cmp x20, x21
    b.hs 90f
    mov x22, x20
2:  ldrb w9, [x22]
    cmp w9, #'\n'
    b.eq 3f
    add x22, x22, #1
    b 2b
3:  add x25, x22, #1                // the headings below end with their \n
    cbnz x23, 4f
    mov x0, x20
    mov x1, x25
    ADDR x2, hp_usage_word
    bl hp_begins
    cbz x0, 80f
    mov x23, #1
    bl hp_usage
    b 81f
4:  mov x0, x20
    mov x1, x25
    ADDR x2, hp_commands
    bl hp_begins
    mov x9, #2
    cbnz x0, 5f
    mov x0, x20
    mov x1, x25
    ADDR x2, hp_arguments
    bl hp_begins
    mov x9, #3
    cbnz x0, 5f
    mov x0, x20
    mov x1, x25
    ADDR x2, hp_options
    bl hp_begins
    mov x9, #4
    cbz x0, 6f
5:  mov x23, x9
    mov x24, #0
    mov x0, x20
    mov x1, x22
    bl hp_head
    b 81f
6:  cmp x23, #2
    b.lo 80f
    b.hi 10f
    mov x0, x20                     // a command: "  name  what it does"
    mov x1, x22
    ADDR x2, hp_two
    bl hp_begins
    cbz x0, 80f
    add x25, x20, #2
    cmp x25, x22
    b.eq 80f
    ldrb w9, [x25]
    cmp w9, #' '
    b.eq 80f
7:  ldrb w9, [x25]
    cmp w9, #' '
    b.eq 8f
    cmp x25, x22
    b.eq 8f
    add x25, x25, #1
    b 7b
8:  mov x0, x20
    add x1, x20, #2
    bl hp_put
    add x0, x20, #2
    b 70f
10: mov x0, x20
    mov x1, x25
    ADDR x2, hp_possible
    bl hp_begins
    cbz x0, 11f
    mov x24, #1
    b 80f
11: cbz x24, 14f
    mov x0, x20
    mov x1, x22
    ADDR x2, hp_value
    bl hp_begins
    cbz x0, 14f
    add x25, x20, #12               // "          - name: what it means"
12: cmp x25, x22
    b.eq 13f
    ldrb w9, [x25]
    cmp w9, #':'
    b.eq 13f
    add x25, x25, #1
    b 12b
13: mov x0, x20
    add x1, x20, #12
    bl hp_put
    add x0, x20, #12
    b 70f
14: cmp x23, #4
    b.ne 18f
    mov x0, x20
    mov x1, x22
    ADDR x2, hp_short
    bl hp_begins
    cbz x0, 16f
    add x0, x20, #4
    mov x1, x22
    ADDR x2, hp_long_behind
    bl hp_begins
    cbz x0, 16f
    mov x24, #0                     // "  -s, --long"
    mov x0, x20
    add x1, x20, #2
    bl hp_put
    add x0, x20, #2
    add x1, x20, #4
    bl hp_word
    add x0, x20, #4
    add x1, x20, #6
    bl hp_put
    b 17f
16: mov x0, x20
    mov x1, x22
    ADDR x2, hp_long
    bl hp_begins
    cbz x0, 18f
    mov x24, #0                     // "      --long"
    mov x0, x20
    add x1, x20, #6
    bl hp_put
17: add x0, x20, #6
    bl hp_flag_end
    mov x25, x0
    add x0, x20, #6
    b 70f
18: cmp x20, x22                    // an empty line ends the possible values
    csel x24, xzr, x24, eq
    b 80f
70: mov x1, x25                     // from x0 to x25 a word, and the rest as it is
    bl hp_word
    mov x0, x25
    mov x1, x22
    bl hp_put
    b 81f
80: mov x0, x20
    mov x1, x22
    bl hp_put
81: mov w9, #'\n'
    strb w9, [x19], #1
    add x20, x22, #1
    b 1b
90: ldp x25, x2, [sp, #64]
    ldr x9, [sp, #80]
    stp x9, x19, [x2]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// void clap_usage(const uint8_t *usage, uint64_t n, STR *out): `br dep add [OPTIONS] <ISSUE> ..` as the styled line behind "Usage: ", with it
FN(clap_usage)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x20, x0
    mov x21, x1
    mov x23, x2
    add x0, x1, #32
    bl SYM(arena_alloc)
    mov x19, x0
    mov x22, x0
    ADDR x0, hp_usage_word
    bl hp_put_c
    mov x0, x20
    add x1, x20, x21
1:  cmp x0, x1
    b.hs 2f
    ldrb w9, [x0], #1
    strb w9, [x19], #1
    b 1b
2:  mov x20, x22
    mov x22, x19
    lsl x0, x21, #3
    add x0, x0, #96
    bl SYM(arena_alloc)
    mov x19, x0
    mov x24, x0
    bl hp_usage
    sub x9, x19, x24
    stp x24, x9, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(clap_usage)

// hp_usage(): the line "Usage: br dep add [OPTIONS] <ISSUE> .." from x20 to x22. The program and its command are bold, and so is each --word
hp_usage:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x25, x26, [sp, #16]
    mov x0, x20
    add x1, x20, #6
    bl hp_head
    mov w9, #' '
    strb w9, [x19], #1
    add x25, x20, #7
    mov x26, x25
1:  cmp x26, x22                    // the command ends before " [", " <" or " --"
    b.eq 3f
    ldrb w9, [x26]
    cmp w9, #' '
    b.ne 2f
    ldrb w9, [x26, #1]
    cmp w9, #'['
    b.eq 3f
    cmp w9, #'<'
    b.eq 3f
    cmp w9, #'-'
    b.ne 2f
    ldrb w9, [x26, #2]
    cmp w9, #'-'
    b.eq 3f
2:  add x26, x26, #1
    b 1b
3:  cmp x25, x26
    b.eq 4f
    mov x0, x25
    mov x1, x26
    bl hp_word
4:  cmp x26, x22
    b.eq 9f
    ldrb w9, [x26]
    cmp w9, #' '
    b.ne 5f
    strb w9, [x19], #1
    add x26, x26, #1
    b 4b
5:  mov x25, x26
6:  add x26, x26, #1
    cmp x26, x22
    b.eq 7f
    ldrb w9, [x26]
    cmp w9, #' '
    b.ne 6b
7:  mov x0, x25
    mov x1, x26
    ldrb w9, [x25]
    cmp w9, #'-'
    b.ne 8f
    ldrb w9, [x25, #1]
    cmp w9, #'-'
    b.ne 8f
    ldrb w9, [x1, #-1]              // the "..." behind an option isn't bold
    cmp w9, #'.'
    b.ne 71f
    sub x1, x1, #3
71: mov x25, x1
    bl hp_word
    mov x0, x25
    mov x1, x26
    bl hp_put
    b 4b
8:  bl hp_put
    b 4b
9:  ldp x25, x26, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
NOTE_STACK
