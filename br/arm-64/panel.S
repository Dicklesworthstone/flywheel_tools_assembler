// panel.S (arm64): what br draws at a terminal: text in colors, panels and tables. The library that br uses for it is rich_rust 0.2.3, and
// each function here says which of its functions it follows. All of it goes to the out buffer. A width counts columns.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "panel.h"

BSS_SYM(pn_colored, 8, 3)          // 1: styles are printed (rich_mode sets it)
BSS_SYM(pn_width, 8, 3)            // the terminal's columns + 1, or 0 while nobody asked
BSS_SYM(pn_links, 8, 3)            // STR[] of registered OSC-8 hyperlink URLs
BSS_SYM(pn_nlinks, 8, 3)           // count of registered links
BSS_SYM(pn_lcap, 8, 3)             // capacity of pn_links

#define BORDER ST_MUTED            /* of every table of br */

RODATA
.p2align 2
pn_dashes:
.rept 64
    .ascii "\342\224\200"          // ─
.endr
pn_spaces:
.rept 64
    .ascii " "
.endr
// The rows of a box: left, a crossing, right, 3 bytes each
pn_top:    .ascii "\342\225\255\342\224\254\342\225\256"     // ╭┬╮
pn_middle: .ascii "\342\224\234\342\224\274\342\224\244"     // ├┼┤
pn_bottom: .ascii "\342\225\260\342\224\264\342\225\257"     // ╰┴╯
pn_side:   .ascii "\342\224\202"                            // │
pn_dots:   .ascii "..."
pn_newline: .ascii "\n"
pn_off:    .ascii "\033[0m"
pn_osc_open:  .ascii "\033]8;;"
pn_osc_st:    .ascii "\033\\"
pn_osc_close: .ascii "\033]8;;\033\\"
pn_env_no_color:  .asciz "NO_COLOR="
pn_env_term:      .asciz "TERM="
pn_env_colorterm: .asciz "COLORTERM="
pn_dumb:      .asciz "dumb"
pn_unknown:   .asciz "unknown"
pn_truecolor: .asciz "truecolor"
pn_24bit:     .asciz "24bit"
pn_tput_name: .asciz "tput"
pn_cols: .asciz "cols"
pn_lines: .asciz "lines"
pn_tty:       .asciz "/dev/tty"

TEXT

// ---------------------------------------------------------------- the terminal

// pn_is(text, word in small letters, trimmed) -> 1 if they are the same but for ASCII case. trimmed: white space around the text doesn't count
pn_is:
    cbz x2, 2f
1:  ldrb w3, [x0]
    cmp w3, #' '
    b.eq 11f
    sub w4, w3, #9
    cmp w4, #4
    b.hi 2f
11: add x0, x0, #1
    b 1b
2:  ldrb w4, [x1], #1
    ldrb w3, [x0], #1
    cbz w4, 4f
    sub w9, w3, #'A'
    add w10, w3, #32
    cmp w9, #25
    csel w3, w10, w3, ls
    cmp w3, w4
    b.eq 2b
3:  mov x0, #0
    ret
4:  cbz w3, 5f                      // the word is over: what may follow?
    cbz x2, 3b
    cmp w3, #' '
    b.eq 41f
    sub w4, w3, #9
    cmp w4, #4
    b.hi 3b
41: ldrb w3, [x0], #1
    b 4b
5:  mov x0, #1
    ret

// int64_t rich_mode(void): how br draws on standard output, if neither JSON nor silence is asked for: 0 plain text, 1 panels without
// colors, 2 panels with colors (context.rs plain_output_forced_by_environment, terminal.rs detect_color_system). NOT_MINE for a TERM
// beyond ASCII. Whoever prints styles calls it first.
FN(rich_mode)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(pn_colored)
    str xzr, [x9]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_COLOR
    b.ne 7f
    mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 7f
    ADDR x0, pn_env_no_color
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, 7f
1:  ADDR x0, pn_env_term
    bl SYM(env_find)
    mov x19, x0
    cbz x19, 2f
    ADDR x1, pn_dumb
    mov x2, #0
    bl pn_is
    cbnz x0, 7f
2:  ADDR x0, pn_env_colorterm
    bl SYM(env_find)
    mov x20, x0
    cbz x20, 3f
    ADDR x1, pn_truecolor
    mov x2, #1
    bl pn_is
    cbnz x0, 5f
    mov x0, x20
    ADDR x1, pn_24bit
    mov x2, #1
    bl pn_is
    cbnz x0, 5f
3:  cbz x19, 5f
    mov x9, x19
4:  ldrb w10, [x9], #1
    tbnz w10, #7, 8f
    cbnz w10, 4b
    mov x0, x19
    ADDR x1, pn_dumb
    mov x2, #1
    bl pn_is
    cbnz x0, 6f
    mov x0, x19
    ADDR x1, pn_unknown
    mov x2, #1
    bl pn_is
    cbnz x0, 6f
5:  ADDR x9, SYM(pn_colored)
    mov x10, #1
    str x10, [x9]
    mov x0, #2
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(rich_mode)

// pn_tput(what) -> x0 the number that `tput cols` or `tput lines` prints: all the digits in it. 0 if there is no tput. NOT_MINE
pn_tput:
    stp x29, x30, [sp, #-(48 + RUN_SIZE)]!
    mov x29, sp
    ADDR x9, pn_tput_name
    stp x9, x0, [sp, #16]
    str xzr, [sp, #32]
    add x0, sp, #48
    str x9, [x0, #RUN_NAME]
    add x9, sp, #16
    str x9, [x0, #RUN_ARGV]
    str xzr, [x0, #RUN_ENVP]
    str xzr, [x0, #RUN_FOLDER]
    str xzr, [x0, #RUN_LIMIT]
    mov w9, #RUN_NOTHING
    str w9, [x0, #RUN_IN]
    mov w9, #RUN_READ
    str w9, [x0, #RUN_OUT]
    str w9, [x0, #RUN_ERR]
    bl SYM(run_program)
    tbnz x0, #63, 9f
    cbnz x0, 8f
    ldp x9, x10, [sp, #(48 + RUN_SAID)]
    mov x0, #0
    mov x12, #10
1:  cbz x10, 9f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    sub w11, w11, #'0'
    cmp w11, #9
    b.hi 1b
    madd x0, x0, x12, x11
    lsr x11, x0, #16                // more than br's 16 bits hold
    cbz x11, 1b
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #(48 + RUN_SIZE)
    ret

// int64_t rich_width(void): the columns of the terminal, asked once, as crossterm's size() does: of /dev/tty if it opens, else of standard
// output, and where that one doesn't know, of the program tput. 80 if nobody knows. 0 from a terminal is a width like others
FN(rich_width)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x9, SYM(pn_width)
    ldr x0, [x9]
    cbnz x0, 3f
    ADDR x0, pn_tty
    NUMBER w1, (O_RDONLY | O_CLOEXEC)
    mov x2, #0
    bl SYM(sys_open)
    mov x19, x0
    tbnz x0, #63, 1f
    bl SYM(sys_columns)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    b 2f
1:  mov x0, #1
    bl SYM(sys_columns)
    mov x20, x0
2:  tbz x20, #63, 21f
    ADDR x0, pn_cols
    bl pn_tput
    tbnz x0, #63, 4f
    mov x20, x0
    ADDR x0, pn_lines               // both, or none
    bl pn_tput
    tbnz x0, #63, 4f
    cmp x0, #0
    ccmp x20, #0, #4, ne
    mov x9, #80
    csel x20, x20, x9, ne
21: add x0, x20, #1
    ADDR x9, SYM(pn_width)
    str x0, [x9]
3:  sub x0, x0, #1
    b 5f
4:  mov x0, #NOT_MINE
5:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(rich_width)


// ---------------------------------------------------------------- output

// uint64_t style_link(const uint8_t *url, uint64_t n): where a link leads (it may be empty), as a style: its number << 24, or 0 if there are too many.
FN(style_link)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // url
    mov x20, x1                     // n
    ADDR x9, SYM(pn_nlinks)
    ldr x21, [x9]
    mov x10, #0xffff
    cmp x21, x10
    b.hs 7f
    ADDR x9, SYM(pn_lcap)
    ldr x10, [x9]
    cmp x21, x10
    b.lo 2f
    lsl x22, x10, #1
    mov x11, #16
    cmp x22, x11
    csel x22, x11, x22, lo          // new cap
    lsl x0, x22, #4
    bl SYM(arena_alloc)
    mov x12, x0                     // new table
    ADDR x9, SYM(pn_links)
    ldr x13, [x9]
    cbz x13, 1f
    mov x14, #0
0:  cmp x14, x21
    b.hs 1f
    add x15, x13, x14, lsl #4
    ldp x0, x1, [x15]
    add x15, x12, x14, lsl #4
    stp x0, x1, [x15]
    add x14, x14, #1
    b 0b
1:  ADDR x9, SYM(pn_links)
    str x12, [x9]
    ADDR x9, SYM(pn_lcap)
    str x22, [x9]
2:  // Copy url into arena
    mov x0, x20
    bl SYM(arena_alloc)
    mov x12, x0
    mov x13, #0
3:  cmp x13, x20
    b.hs 4f
    ldrb w14, [x19, x13]
    strb w14, [x12, x13]
    add x13, x13, #1
    b 3b
4:  ADDR x9, SYM(pn_links)
    ldr x13, [x9]
    add x13, x13, x21, lsl #4
    stp x12, x20, [x13]
    add x21, x21, #1
    ADDR x9, SYM(pn_nlinks)
    str x21, [x9]
    lsl x0, x21, #24
    b 9f
7:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(style_link)

// pn_begin(style): the escape that begins a style, where colors are printed (style.rs render_ansi)
pn_begin:
    ADDR x9, SYM(pn_colored)
    ldr x9, [x9]
    cbz x9, 8f
    cbz x0, 8f
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ubfx x20, x19, #24, #16         // optional OSC-8 link index (1-based)
    cbz x20, 10f
    ADDR x0, pn_osc_open
    mov x1, #5
    bl SYM(out_bytes)
    ADDR x9, SYM(pn_links)
    ldr x9, [x9]
    sub x20, x20, #1
    add x9, x9, x20, lsl #4
    ldp x0, x1, [x9]
    bl SYM(out_bytes)
    ADDR x0, pn_osc_st
    mov x1, #2
    bl SYM(out_bytes)
10: and x0, x19, #0xffffff
    cbz x0, 9f
    add x9, sp, #32
    mov w10, #27
    strb w10, [x9], #1
    mov w10, #'['
    strb w10, [x9], #1
    mov w1, #'1'
    mov w2, #';'
1:  tbz x0, #0, 2f                  // 1 bold, 2 dim, 3 italic, 4 underlined
    strb w1, [x9], #1
    strb w2, [x9], #1
2:  lsr x0, x0, #1
    add w1, w1, #1
    cmp w1, #'5'
    b.ne 1b
    tbz x0, #0, 25f                 // bit 4: 9 strikethrough
    mov w10, #'9'
    strb w10, [x9], #1
    strb w2, [x9], #1
25: ubfx x3, x19, #8, #8            // fg SGR (0..255)
    cbz x3, 3f
    mov x4, #100
    udiv x5, x3, x4
    cbz x5, 26f
    msub x3, x5, x4, x3
    add w5, w5, #'0'
    strb w5, [x9], #1
    mov x4, #10
    udiv x5, x3, x4
    msub x6, x5, x4, x3
    add w5, w5, #'0'
    add w6, w6, #'0'
    strb w5, [x9], #1
    strb w6, [x9], #1
    strb w2, [x9], #1
    b 3f
26: mov x4, #10
    udiv x5, x3, x4
    msub x6, x5, x4, x3
    cbz x5, 27f
    add w5, w5, #'0'
    strb w5, [x9], #1
27: add w6, w6, #'0'
    strb w6, [x9], #1
    strb w2, [x9], #1
3:  ubfx x3, x19, #16, #8           // bg SGR (0..255)
    cbz x3, 4f
    mov x4, #100
    udiv x5, x3, x4
    cbz x5, 36f
    msub x3, x5, x4, x3
    add w5, w5, #'0'
    strb w5, [x9], #1
    mov x4, #10
    udiv x5, x3, x4
    msub x6, x5, x4, x3
    add w5, w5, #'0'
    add w6, w6, #'0'
    strb w5, [x9], #1
    strb w6, [x9], #1
    strb w2, [x9], #1
    b 4f
36: mov x4, #10
    udiv x5, x3, x4
    msub x6, x5, x4, x3
    cbz x5, 37f
    add w5, w5, #'0'
    strb w5, [x9], #1
37: add w6, w6, #'0'
    strb w6, [x9], #1
    strb w2, [x9], #1
4:  mov w10, #'m'
    sturb w10, [x9, #-1]
    add x0, sp, #32
    sub x1, x9, x0
    bl SYM(out_bytes)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
8:  ret

// pn_end(style): the escape that ends it
pn_end:
    ADDR x9, SYM(pn_colored)
    ldr x9, [x9]
    cbz x9, 8f
    cbz x0, 8f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    and x9, x19, #0xffffff
    cbz x9, 1f
    ADDR x0, pn_off
    mov x1, #4
    bl SYM(out_bytes)
1:  ubfx x9, x19, #24, #16
    cbz x9, 2f
    ADDR x0, pn_osc_close
    mov x1, #7
    bl SYM(out_bytes)
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
8:  ret

// void out_styled(uint64_t style, const uint8_t *p, uint64_t n): one segment. An empty one has its escapes too
FN(out_styled)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl pn_begin
    mov x0, x20
    mov x1, x21
    bl SYM(out_bytes)
    mov x0, x19
    bl pn_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(out_styled)

// pn_repeat(64 of them, bytes of one, how many)
pn_repeat:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  cbz x21, 2f
    mov x9, #64
    cmp x21, x9
    csel x22, x21, x9, lo
    sub x21, x21, x22
    mov x0, x19
    mul x1, x22, x20
    bl SYM(out_bytes)
    b 1b
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pn_rule(n): so many dashes
pn_rule:
    mov x2, x0
    ADDR x0, pn_dashes
    mov x1, #3
    b pn_repeat

// void out_spaces(uint64_t n)
FN(out_spaces)
    mov x2, x0
    ADDR x0, pn_spaces
    mov x1, #1
    b pn_repeat
END(out_spaces)

// pn_styled_rule(style, n), pn_styled_spaces(style, n): one segment of dashes or spaces
pn_styled_rule:
    mov x2, #1
    b pn_styled_repeat
pn_styled_spaces:
    mov x2, #0
pn_styled_repeat:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl pn_begin
    mov x0, x20
    cbz x21, 1f
    bl pn_rule
    b 2f
1:  bl SYM(out_spaces)
2:  mov x0, x19
    bl pn_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

pn_line_end:
    ADDR x0, pn_newline
    mov x1, #1
    b SYM(out_bytes)

// ---------------------------------------------------------------- texts with styles

// pn_copy(to, from, n)
pn_copy:
1:  cmp x2, #8
    b.lo 2f
    ldr x3, [x1], #8
    str x3, [x0], #8
    sub x2, x2, #8
    b 1b
2:  cbz x2, 3f
    ldrb w3, [x1], #1
    strb w3, [x0], #1
    sub x2, x2, #1
    b 2b
3:  ret

// TXT *txt_new(uint64_t base): an empty text. base is the style under all of its pieces
FN(txt_new)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x0, #TX_SIZE
    bl SYM(arena_alloc)
    str x19, [x0, #TX_BASE]
    add x9, x0, #TX_FIRST
    str x9, [x0, #TX_PIECES]
    mov x9, #1
    str x9, [x0, #TX_PCAP]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(txt_new)

// TXT *txt_of(uint64_t base, const uint8_t *p, uint64_t n): a text without styles of its own (Text::new). It isn't copied
FN(txt_of)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    bl SYM(txt_new)
    cbz x20, 1f
    stp x19, x20, [x0, #TX_P]
    mov x9, #1
    str x9, [x0, #TX_NPIECES]
    mov x9, #PC_PLAIN
    str x9, [x0, #(TX_FIRST + PC_STYLE)]
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(txt_of)

// TXT *txt_styled(uint64_t style, const uint8_t *p, uint64_t n): a text in one style, which is its base too (Text::styled)
FN(txt_styled)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(txt_of)
    str x19, [x0, #(TX_FIRST + PC_STYLE)]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(txt_styled)

// void txt_open(TXT *t, int64_t style): what comes from here on has this style, or none for PC_PLAIN (append_styled, append)
FN(txt_open)
    ldr x2, [x0, #TX_NPIECES]
    ldr x3, [x0, #TX_PIECES]
    ldr x4, [x0, #TX_N]
    cbz x2, 2f
    add x9, x3, x2, lsl #4
    ldur x10, [x9, #-16]            // where the last one begins
    cmp x10, x4
    b.ne 1f
    sub x2, x2, #1                  // nothing came: it is no piece
    sub x9, x9, #16
    str x2, [x0, #TX_NPIECES]
    cbz x2, 2f
1:  cmn x1, #1                      // plain behind plain is one piece
    b.ne 2f
    ldur x10, [x9, #-8]
    cmn x10, #1
    b.eq 9f
2:  ldr x9, [x0, #TX_PCAP]
    cmp x2, x9
    b.lo 5f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x3
    lsl x9, x9, #2
    str x9, [x0, #TX_PCAP]
    lsl x0, x9, #4
    bl SYM(arena_alloc)
    str x0, [x19, #TX_PIECES]
    ldr x2, [x19, #TX_NPIECES]
    lsl x2, x2, #4
    mov x1, x21
    bl pn_copy
    mov x0, x19
    mov x1, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ldr x2, [x0, #TX_NPIECES]
    ldr x3, [x0, #TX_PIECES]
    ldr x4, [x0, #TX_N]
5:  add x9, x3, x2, lsl #4
    stp x4, x1, [x9]
    add x2, x2, #1
    str x2, [x0, #TX_NPIECES]
9:  ret
END(txt_open)

// void txt_put(TXT *t, const uint8_t *p, uint64_t n): more of the piece that is open
FN(txt_put)
    cbz x2, 9f
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x0, #TX_NPIECES]
    cbnz x9, 1f
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
1:  ldr x9, [x19, #TX_N]
    add x22, x9, x21                // with it
    ldr x10, [x19, #TX_CAP]
    cmp x22, x10
    b.ls 2f
    add x0, x22, x22
    add x0, x0, #64
    str x0, [x19, #TX_CAP]
    bl SYM(arena_alloc)
    ldp x1, x2, [x19, #TX_P]
    str x0, [x19, #TX_P]
    bl pn_copy
2:  ldp x0, x9, [x19, #TX_P]
    add x0, x0, x9
    mov x1, x20
    mov x2, x21
    bl pn_copy
    str x22, [x19, #TX_N]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
9:  ret
END(txt_put)

// void txt_add(TXT *t, int64_t style, const uint8_t *p, uint64_t n): a piece of its own
FN(txt_add)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x2
    mov x21, x3
    bl SYM(txt_open)
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl SYM(txt_put)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(txt_add)

// void txt_spaces(TXT *t, uint64_t n): more spaces in the piece that is open
FN(txt_spaces)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    mov x9, #64
    cmp x20, x9
    csel x2, x20, x9, lo
    sub x20, x20, x2
    mov x0, x19
    ADDR x1, pn_spaces
    bl SYM(txt_put)
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(txt_spaces)

// void txt_number(TXT *t, uint64_t value): more of the piece that is open, a number
FN(txt_number)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    add x9, sp, #48
    mov x10, #10
1:  udiv x2, x1, x10
    msub x3, x2, x10, x1
    add w3, w3, #'0'
    sub x9, x9, #1
    strb w3, [x9]
    mov x1, x2
    cbnz x1, 1b
    mov x1, x9
    add x2, sp, #48
    sub x2, x2, x9
    bl SYM(txt_put)
    ldp x29, x30, [sp], #48
    ret
END(txt_number)

// void txt_fmt(TXT *t, const uint8_t *format, const uint64_t *args): adds a text of panel.h's T_ macros
FN(txt_fmt)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  mov x22, x20
2:  ldrb w9, [x20], #1              // text as it stands
    cmp w9, #8
    b.hs 2b
    sub x2, x20, x22
    sub x2, x2, #1
    mov x0, x19
    mov x1, x22
    mov x22, x9
    bl SYM(txt_put)
    cbz x22, 9f
    cmp x22, #2
    b.lo 3f
    b.eq 4f
    ldrb w9, [x20], #1
    sub x9, x9, #8
    add x9, x21, x9, lsl #3
    cmp x22, #4
    b.eq 5f
    b.hi 6f
    ldp x1, x2, [x9]                // an argument
    mov x0, x19
    bl SYM(txt_put)
    b 1b
3:  ldrb w1, [x20]                  // a style
    ldrb w9, [x20, #1]
    add x20, x20, #2
    orr x1, x1, x9, lsl #8
    b 41f
4:  mov x1, #PC_PLAIN
41: mov x0, x19
    bl SYM(txt_open)
    b 1b
5:  ldr x1, [x9]                    // a number
    mov x0, x19
    bl SYM(txt_number)
    b 1b
6:  ldr x1, [x9]                    // a style that is an argument
    b 41b
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(txt_fmt)

// pn_piece(t, at) -> x0 the index of the piece that byte `at` is in. The text has one
pn_piece:
    ldr x2, [x0, #TX_PIECES]
    ldr x3, [x0, #TX_NPIECES]
    ldr x4, [x0, #TX_AT]
    cmp x4, x3
    b.hs 1f
    add x9, x2, x4, lsl #4
    ldr x9, [x9]
    cmp x9, x1
    b.ls 2f
1:  mov x4, #0
2:  add x9, x4, #1
    cmp x9, x3
    b.hs 3f
    add x10, x2, x9, lsl #4
    ldr x10, [x10]
    cmp x10, x1
    b.hi 3f
    mov x4, x9
    b 2b
3:  str x4, [x0, #TX_AT]
    mov x0, x4
    ret

// pn_piece_end(t, piece, end) -> x0 where the piece ends, at most `end`, x1 its style with the text's own under it (style.rs combine)
pn_piece_end:
    ldr x3, [x0, #TX_PIECES]
    ldr x4, [x0, #TX_NPIECES]
    ldr x9, [x0, #TX_BASE]
    mov x0, x2
    add x3, x3, x1, lsl #4
    add x1, x1, #1
    cmp x1, x4
    b.hs 1f
    ldr x10, [x3, #PC_SIZE]
    cmp x10, x0
    csel x0, x10, x0, lo
1:  ldr x10, [x3, #PC_STYLE]
    cmn x10, #1
    csel x10, xzr, x10, eq
    and x1, x9, #31                 // attributes (bits 0..4) of both; fg/bg/link of upper if set
    orr x1, x1, x10
    tst x10, #0xff00
    and x11, x9, #0xff00
    csel x11, x11, xzr, eq
    orr x1, x1, x11
    tst x10, #0xff0000
    and x11, x9, #0xff0000
    csel x11, x11, xzr, eq
    orr x1, x1, x11
    ubfx x12, x10, #24, #16
    ubfx x11, x9, #24, #16
    cmp x12, #0
    csel x11, x11, xzr, eq
    orr x1, x1, x11, lsl #24
    ret

// void txt_append(TXT *t, TXT *from, uint64_t start, uint64_t end): a part of another text, with its styles (append_text, slice)
FN(txt_append)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    cmp x21, x22
    b.hs 2f
    mov x0, x20
    mov x1, x21
    bl pn_piece
    mov x23, x0
1:  ldr x9, [x20, #TX_PIECES]
    add x9, x9, x23, lsl #4
    ldr x1, [x9, #PC_STYLE]
    mov x0, x19
    bl SYM(txt_open)
    mov x0, x20
    mov x1, x23
    mov x2, x22
    bl pn_piece_end
    mov x24, x0
    ldr x1, [x20, #TX_P]
    add x1, x1, x21
    sub x2, x24, x21
    mov x0, x19
    bl SYM(txt_put)
    add x23, x23, #1
    mov x21, x24
    cmp x21, x22
    b.lo 1b
2:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(txt_append)

// uint64_t txt_out(TXT *t, uint64_t start, uint64_t end, uint64_t width): prints a part of a text, a segment for each piece, and no more than
// so many columns of it (segment.rs truncate_line). Returns the columns that it took. For this module x1 is 1 if it was cut
FN(txt_out)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldr x0, [x19, #TX_P]
    add x0, x0, x20
    sub x1, x21, x20
    bl SYM(text_cells)
    mov x24, x0                     // the columns that it takes
    mov x25, #0                     // is it cut?
    cmp x20, x21
    b.hs 9f
    cmp x24, x22
    b.ls 1f
    mov x25, #1
    mov x24, #0
1:  mov x0, x19
    mov x1, x20
    bl pn_piece
    mov x23, x0
2:  cbz x25, 3f
    cmp x24, x22
    b.hs 9f
3:  mov x0, x19
    mov x1, x23
    mov x2, x21
    bl pn_piece_end
    mov x26, x0
    mov x27, x1
    cbz x25, 5f
    ldr x0, [x19, #TX_P]
    add x0, x0, x20
    sub x1, x26, x20
    bl SYM(text_cells)
    sub x9, x22, x24                // what is left of the width
    cmp x0, x9
    b.hi 4f
    add x24, x24, x0
    b 5f
4:  ldr x0, [x19, #TX_P]
    add x0, x0, x20
    sub x1, x26, x20
    mov x2, x9
    bl SYM(text_fits)
    mov x21, x0
    ldr x0, [x19, #TX_P]
    add x0, x0, x20
    mov x1, x21
    bl SYM(text_cells)
    add x24, x24, x0
    mov x0, x27
    ldr x1, [x19, #TX_P]
    add x1, x1, x20
    mov x2, x21
    bl SYM(out_styled)
    b 9f
5:  mov x0, x27
    ldr x1, [x19, #TX_P]
    add x1, x1, x20
    sub x2, x26, x20
    bl SYM(out_styled)
    mov x20, x26
    add x23, x23, #1
    cmp x20, x21
    b.lo 2b
9:  mov x0, x24
    mov x1, x25
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(txt_out)

// void txt_print(TXT *t): all of it (console.rs print_renderable)
FN(txt_print)
    ldr x2, [x0, #TX_N]
    mov x1, #0
    mov x3, #-1
    b SYM(txt_out)
END(txt_print)

// pn_next_line(t, start) -> x0 where the line that begins there ends: before a \n, or at the end
pn_next_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldp x9, x10, [x0, #TX_P]
    add x0, x9, x1
    subs x1, x10, x1
    b.eq 1f
    bl SYM(k_line)
    b 2f
1:  mov x0, #0
2:  add x0, x0, x19
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// pn_widest(t) -> x0 the columns of its widest line
pn_widest:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, #0
    mov x22, #0
1:  mov x0, x19
    mov x1, x20
    bl pn_next_line
    mov x21, x0
    ldr x0, [x19, #TX_P]
    add x0, x0, x20
    sub x1, x21, x20
    bl SYM(text_cells)
    cmp x0, x22
    csel x22, x0, x22, hi
    add x20, x21, #1
    ldr x9, [x19, #TX_N]
    cmp x21, x9
    b.lo 1b
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---------------------------------------------------------------- lines that are too long

// pn_white(character) -> 1 if it is white space (Rust's char::is_whitespace)
pn_white:
    cmp w0, #' '
    b.eq 8f
    b.lo 1f
    cmp w0, #0x85
    b.eq 8f
    cmp w0, #0xa0
    b.eq 8f
    mov w9, #0x1680
    cmp w0, w9
    b.eq 8f
    mov w9, #0x3000
    cmp w0, w9
    b.eq 8f
    mov w9, #0x2000
    sub w9, w0, w9
    cmp w9, #0x0a
    b.ls 8f
    cmp w9, #0x28
    b.eq 8f
    cmp w9, #0x29
    b.eq 8f
    cmp w9, #0x2f
    b.eq 8f
    cmp w9, #0x5f
    b.eq 8f
    b 9f
1:  sub w9, w0, #9
    cmp w9, #4
    b.ls 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// pn_no_tabs(t) -> x0 the text with spaces for its tabs, to the next multiple of 8 characters (text.rs expand_tabs)
pn_no_tabs:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldp x9, x10, [x0, #TX_P]
    add x10, x9, x10
1:  cmp x9, x10
    b.hs 9f
    ldrb w0, [x9], #1
    cmp w0, #9
    b.ne 1b
    ldr x0, [x19, #TX_BASE]
    bl SYM(txt_new)
    mov x20, x0
    mov x21, #0                     // where we are
    mov x22, #0                     // the piece
    mov x23, #0                     // characters since the line's start
2:  ldr x9, [x19, #TX_NPIECES]
    cmp x22, x9
    b.hs 8f
    ldr x9, [x19, #TX_PIECES]
    add x9, x9, x22, lsl #4
    ldr x1, [x9, #PC_STYLE]
    mov x0, x20
    bl SYM(txt_open)
    mov x0, x19
    mov x1, x22
    ldr x2, [x19, #TX_N]
    bl pn_piece_end
    mov x24, x0
3:  mov x25, x21                    // up to the next tab
4:  cmp x21, x24
    b.hs 5f
    ldr x9, [x19, #TX_P]
    ldrb w9, [x9, x21]
    cmp w9, #9
    b.eq 5f
    add x21, x21, #1
    and w10, w9, #0xc0
    cmp w10, #0x80
    cinc x23, x23, ne
    cmp w9, #10
    csel x23, xzr, x23, eq
    b 4b
5:  ldr x1, [x19, #TX_P]
    add x1, x1, x25
    sub x2, x21, x25
    mov x0, x20
    bl SYM(txt_put)
    cmp x21, x24
    b.hs 6f
    add x21, x21, #1
    and x9, x23, #7
    mov x1, #8
    sub x1, x1, x9
    add x23, x23, x1
    mov x0, x20
    bl SYM(txt_spaces)
    b 3b
6:  add x22, x22, #1
    b 2b
8:  mov x19, x20
9:  mov x0, x19
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// The lines of a text: WR_TEXT the text (without tabs), WR_AT pairs of start and end, WR_COUNT of them
#define WR_TEXT 0
#define WR_AT 8
#define WR_COUNT 16
#define WR_CAP 24
#define WR_SIZE 32

// pn_push_line(wr, start, end)
pn_push_line:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x9, [x0, #WR_COUNT]
    ldr x10, [x0, #WR_CAP]
    cmp x9, x10
    b.lo 1f
    add x10, x10, x10
    add x10, x10, #4
    str x10, [x0, #WR_CAP]
    lsl x0, x10, #4
    bl SYM(arena_alloc)
    ldr x1, [x19, #WR_AT]
    str x0, [x19, #WR_AT]
    ldr x2, [x19, #WR_COUNT]
    lsl x2, x2, #4
    bl pn_copy
1:  ldr x9, [x19, #WR_COUNT]
    ldr x10, [x19, #WR_AT]
    add x10, x10, x9, lsl #4
    stp x20, x21, [x10]
    add x9, x9, #1
    str x9, [x19, #WR_COUNT]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pn_wrap(t, width, wr): fills in wr (text.rs wrap, and wrap_line with Fold)
pn_wrap:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x2
    mov x20, x1
    stp xzr, xzr, [x19]
    stp xzr, xzr, [x19, #WR_COUNT]
    cbnz x20, 1f
    mov x0, #0                      // no room at all: one empty line
    bl SYM(txt_new)
    str x0, [x19, #WR_TEXT]
    b 11f
1:  bl pn_no_tabs
    str x0, [x19, #WR_TEXT]
    ldp x0, x1, [x0, #TX_P]
    bl SYM(text_cells)
    cmp x0, x20
    b.hi 2f
11: mov x0, x19                     // all of it fits, whatever lines it has
    mov x1, #0
    ldr x2, [x19, #WR_TEXT]
    ldr x2, [x2, #TX_N]
    bl pn_push_line
    b 9f
2:  mov x21, #0                     // the line that we are at begins here
3:  ldr x0, [x19, #WR_TEXT]
    mov x1, x21
    bl pn_next_line
    mov x22, x0                     // and ends here
    ldr x9, [x19, #WR_TEXT]
    ldr x9, [x9, #TX_P]
    add x0, x9, x21
    sub x1, x22, x21
    bl SYM(text_cells)
    cmp x0, x20
    b.hi 4f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl pn_push_line
    b 8f
4:  mov x23, x21                    // where we are
    mov x24, #0                     // the columns since the piece's start (x21)
    mov x25, #-1                    // the last white space, and x26 what is behind it
5:  cmp x23, x22
    b.hs 7f
    ldr x9, [x19, #WR_TEXT]
    ldr x9, [x9, #TX_P]
    add x0, x9, x23
    bl SYM(uni_step)
    lsr x27, x0, #40                // its columns
    lsr x9, x0, #32
    and x9, x9, #7
    add x28, x23, x9                // what is behind it
    mov w0, w0
    bl pn_white
    cbz x0, 51f
    mov x25, x23
    mov x26, x28
51: add x24, x24, x27
    cmp x24, x20
    b.ls 6f
    // It doesn't fit. Behind the last white space, if there is one inside, else here
    mov x2, x23
    cmn x25, #1
    b.eq 52f
    cmp x25, x21
    b.ls 52f
    cmp x25, x23
    b.hs 52f
    mov x2, x26
52: str x2, [sp, #96]
    cmp x2, x21
    b.ls 53f
    mov x0, x19
    mov x1, x21
    bl pn_push_line
53: ldr x21, [sp, #96]
54: cmp x21, x22                    // the next one doesn't begin with white space
    b.hs 55f
    ldr x9, [x19, #WR_TEXT]
    ldr x9, [x9, #TX_P]
    add x0, x9, x21
    bl SYM(uni_char)
    lsr x24, x0, #32
    mov w0, w0
    bl pn_white
    cbz x0, 55f
    add x21, x21, x24
    b 54b
55: mov x24, #0
    mov x25, #-1
    cmp x21, x28
    b.hs 6f
    ldr x9, [x19, #WR_TEXT]
    ldr x9, [x9, #TX_P]
    add x0, x9, x21
    sub x1, x28, x21
    bl SYM(text_cells)
    mov x24, x0
6:  mov x23, x28
    b 5b
7:  cmp x21, x22
    b.hs 8f
    mov x0, x19
    mov x1, x21
    mov x2, x22
    bl pn_push_line
8:  add x21, x22, #1
    ldr x9, [x19, #WR_TEXT]
    ldr x9, [x9, #TX_N]
    cmp x22, x9
    b.lo 3b
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// TXT *txt_wrap(TXT *t, uint64_t width): the text broken into lines of at most so many columns, with \n between them
FN(txt_wrap)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x2, sp, #32                 // WR
    bl pn_wrap
    mov x0, #0
    bl SYM(txt_new)
    mov x19, x0
    mov x20, #0
1:  ldr x9, [sp, #(32 + WR_COUNT)]
    cmp x20, x9
    b.hs 3f
    cbz x20, 2f
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, pn_newline
    mov x3, #1
    bl SYM(txt_add)
2:  ldr x9, [sp, #(32 + WR_AT)]
    add x9, x9, x20, lsl #4
    ldp x2, x3, [x9]
    ldr x1, [sp, #(32 + WR_TEXT)]
    mov x0, x19
    bl SYM(txt_append)
    add x20, x20, #1
    b 1b
3:  mov x0, x19
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(txt_wrap)

// ---------------------------------------------------------------- a panel

// pn_side_out(style)
pn_side_out:
    ADDR x1, pn_side
    mov x2, #3
    b SYM(out_styled)

// pn_corner(row of a box, 0 left, 1 the crossing, 2 right): the character, without a style of its own
pn_corner:
    add x1, x1, x1, lsl #1
    add x0, x0, x1
    mov x1, #3
    b SYM(out_bytes)

// pn_plain_line(row of a box, style, n): one segment, from corner to corner
pn_plain_line:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x20
    bl pn_begin
    mov x0, x19
    mov x1, #0
    bl pn_corner
    mov x0, x21
    bl pn_rule
    mov x0, x19
    mov x1, #2
    bl pn_corner
    mov x0, x20
    bl pn_end
    bl pn_line_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pn_title_line(title, border, inner): the upper border with the title in its middle (panel.rs render_top_border)
pn_title_line:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x9, #4                      // how wide may the title be?
    mov x10, #2
    cmp x21, x9
    csel x9, x9, x10, hs
    subs x22, x21, x9
    csel x22, x22, xzr, hs
    cmp x21, #2
    csel x22, x22, x21, hs
    ldp x0, x1, [x19, #TX_P]
    bl SYM(text_cells)
    cmp x0, x22
    b.ls 3f
    // Too long: cut, with three dots if there is room for them (text.rs truncate with Ellipsis)
    ldr x0, [x19, #TX_BASE]
    bl SYM(txt_new)
    mov x23, x0
    subs x9, x22, #3
    csel x2, x9, x22, hs
    ldp x0, x1, [x19, #TX_P]
    bl SYM(text_fits)
    mov x3, x0
    cbnz x0, 1f
    str xzr, [x23, #TX_BASE]        // none of it is left, and then its style is gone too (text.rs slice). ST_NONE
1:  mov x0, x23
    mov x1, x19
    mov x2, #0
    bl SYM(txt_append)
    mov x19, x23
    cmp x22, #3
    b.lo 2f
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, pn_dots
    mov x3, #3
    bl SYM(txt_add)
2:  ldp x0, x1, [x19, #TX_P]
    bl SYM(text_cells)
3:  mov x22, x0                     // the title's columns
    cmp x21, #2
    b.hs 5f
    mov x0, x20                     // no room for spaces around it
    ADDR x1, pn_top
    mov x2, #3
    bl SYM(out_styled)
    mov x0, x19
    bl SYM(txt_print)
    subs x1, x21, x22
    b.ls 4f
    mov x0, x20
    bl pn_styled_rule
4:  mov x23, #0
    b 7f
5:  add x9, x22, #2
    subs x23, x21, x9
    csel x23, x23, xzr, hs
    lsr x24, x23, #1                // dashes before it
    sub x23, x23, x24               // and behind it
    mov x0, x20
    bl pn_begin
    ADDR x0, pn_top
    mov x1, #0
    bl pn_corner
    cmp x24, #0
    cset x0, ne
    bl pn_rule
    mov x0, x20
    bl pn_end
    cmp x24, #1
    b.ls 6f
    sub x1, x24, #1
    mov x0, x20
    bl pn_styled_rule
6:  mov x0, x20
    mov x1, #1
    bl pn_styled_spaces
    mov x0, x19
    bl SYM(txt_print)
    mov x0, x20
    mov x1, #1
    bl pn_styled_spaces
    cmp x23, #1
    b.ls 7f
    sub x1, x23, #1
    mov x0, x20
    bl pn_styled_rule
7:  mov x0, x20
    bl pn_begin
    cmp x23, #0
    cset x0, ne
    bl pn_rule
    ADDR x0, pn_top
    mov x1, #2
    bl pn_corner
    mov x0, x20
    bl pn_end
    bl pn_line_end
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t panel_out(TXT *body, TXT *title, uint64_t border): a panel as wide as the terminal (rich_panel.rs rich_text_panel, panel.rs
// render): a row for each line of the body, cut where the panel ends. title may be 0. Returns 0, or NOT_MINE if the terminal has no size
FN(panel_out)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl SYM(rich_width)
    tbnz x0, #63, 9f
    subs x22, x0, #2
    csel x22, x22, xzr, hs          // inside the borders
    mov x0, x19
    bl pn_widest
    mov x23, #1                     // a space on both sides, unless the widest line needs them
    mov x24, #1
    subs x9, x22, x0
    b.lo 1f
    cmp x9, #1
    csel x23, x9, x23, lo
    sub x9, x9, x23
    cmp x9, #1
    csel x24, x9, x24, lo
1:  add x9, x23, x24
    subs x25, x22, x9
    csel x25, x25, xzr, hs          // the columns for the text
    cbz x20, 11f
    mov x0, x20
    mov x1, x21
    mov x2, x22
    bl pn_title_line
    b 12f
11: ADDR x0, pn_top
    mov x1, x21
    mov x2, x22
    bl pn_plain_line
12: mov x26, #0
2:  mov x0, x19
    mov x1, x26
    bl pn_next_line
    mov x27, x0
    mov x0, x21
    bl pn_side_out
    mov x0, x23
    bl SYM(out_spaces)
    mov x0, x19
    mov x1, x26
    mov x2, x27
    mov x3, x25
    bl SYM(txt_out)
    cbnz x1, 3f                     // no spaces behind a line that was cut, even if a wide character left one free
    sub x0, x25, x0
    bl SYM(out_spaces)
3:  mov x0, x24
    bl SYM(out_spaces)
    mov x0, x21
    bl pn_side_out
    bl pn_line_end
    add x26, x27, #1
    ldr x9, [x19, #TX_N]
    cmp x27, x9
    b.lo 2b
    ADDR x0, pn_bottom
    mov x1, x21
    mov x2, x22
    bl pn_plain_line
    mov x0, #0
9:  ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(panel_out)

// ---------------------------------------------------------------- a table

// TABLE *table_new(TXT *title, const COL *cols, uint64_t ncols): title may be 0
FN(table_new)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, #TB_SIZE
    bl SYM(arena_alloc)
    stp x19, x20, [x0, #TB_TITLE]
    str x21, [x0, #TB_NCOLS]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(table_new)

// void table_cell(TABLE *tb, TXT *cell): the next cell, row by row
FN(table_cell)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr x9, [x0, #TB_NCELLS]
    ldr x10, [x0, #TB_CAP]
    cmp x9, x10
    b.lo 1f
    add x10, x10, x10
    add x10, x10, #64
    str x10, [x0, #TB_CAP]
    lsl x0, x10, #3
    bl SYM(arena_alloc)
    ldr x1, [x19, #TB_CELLS]
    str x0, [x19, #TB_CELLS]
    ldr x2, [x19, #TB_NCELLS]
    lsl x2, x2, #3
    bl pn_copy
1:  ldp x10, x9, [x19, #TB_CELLS]
    str x20, [x10, x9, lsl #3]
    add x9, x9, #1
    str x9, [x19, #TB_NCELLS]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(table_cell)

// pn_least(col) -> x0 the least width that the table leaves this column (table.rs collapse_widths)
pn_least:
    ldp w1, w2, [x0, #COL_WIDTH]
    cmp w2, #1
    csinc w2, w2, wzr, hs
    cmp w1, w2
    csel w0, w1, w2, hi
    ret

// pn_widths(tb, max) -> x0 u64[]: the columns' widths (table.rs calculate_widths)
pn_widths:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    ldr x21, [x19, #TB_NCOLS]
    add x9, x21, x21, lsl #1        // a border and two spaces for each, and the last border
    add x9, x9, #1
    subs x27, x1, x9
    csel x27, x27, xzr, hs          // the columns for the cells
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x20, x0
    mov x28, #0                     // all widths together
    mov x22, #0
1:  cmp x22, x21
    b.hs 5f
    ldr x26, [x19, #TB_COLS]
    add x26, x26, x22, lsl #5
    ldr w25, [x26, #COL_WIDTH]
    cbnz w25, 4f
    ldp x0, x1, [x26, #COL_HEAD]
    bl SYM(text_cells)
    mov x25, x0
    mov x23, x22
2:  ldp x9, x10, [x19, #TB_CELLS]
    cmp x23, x10
    b.hs 3f
    ldr x0, [x9, x23, lsl #3]
    bl pn_widest
    cmp x0, x25
    csel x25, x0, x25, hi
    add x23, x23, x21
    b 2b
3:  ldp w9, w10, [x26, #COL_MIN]
    cmp x9, #1
    csinc x9, x9, xzr, hs
    cmp x25, x9
    csel x25, x25, x9, hi
    cbz x10, 4f
    cmp x25, x10
    csel x25, x25, x10, lo
4:  str x25, [x20, x22, lsl #3]
    add x28, x28, x25
    add x22, x22, #1
    b 1b
5:  subs x28, x28, x27              // too much by so many
    b.ls 9f
    mov x23, #0                     // how much the columns can give
    mov x22, #0
6:  ldr x0, [x19, #TB_COLS]
    add x0, x0, x22, lsl #5
    bl pn_least
    ldr x9, [x20, x22, lsl #3]
    subs x9, x9, x0
    csel x9, x9, xzr, hs
    add x23, x23, x9
    add x22, x22, #1
    cmp x22, x21
    b.lo 6b
    cbz x23, 9f
    mov x24, #0                     // the new sum
    mov x22, #0
7:  ldr x0, [x19, #TB_COLS]
    add x0, x0, x22, lsl #5
    bl pn_least
    ldr x9, [x20, x22, lsl #3]
    subs x10, x9, x0
    csel x10, x10, xzr, hs
    mul x10, x10, x28
    udiv x10, x10, x23
    subs x9, x9, x10
    csel x9, x9, xzr, hs
    str x9, [x20, x22, lsl #3]
    add x24, x24, x9
    add x22, x22, #1
    cmp x22, x21
    b.lo 7b
    subs x24, x24, x27              // what the divisions left, from the last column on
    b.ls 9f
8:  sub x22, x22, #1
    ldr x0, [x19, #TB_COLS]
    add x0, x0, x22, lsl #5
    bl pn_least
    ldr x9, [x20, x22, lsl #3]
    subs x10, x9, x0
    b.ls 81f
    cmp x10, x24
    csel x10, x10, x24, lo
    sub x9, x9, x10
    str x9, [x20, x22, lsl #3]
    sub x24, x24, x10
81: cbz x24, 9f
    cbnz x22, 8b
9:  mov x0, x20
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// pn_table_line(row of a box, widths, n): a line between rows (table.rs build_separator)
pn_table_line:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, #BORDER
    bl pn_begin
    mov x0, x19
    mov x1, #0
    bl pn_corner
1:  ldr x0, [x20], #8
    add x0, x0, #2
    bl pn_rule
    sub x21, x21, #1
    mov x0, x19
    mov x9, #1
    mov x10, #2
    cmp x21, #0
    csel x1, x9, x10, ne
    bl pn_corner
    cbnz x21, 1b
    mov x0, #BORDER
    bl pn_end
    bl pn_line_end
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// pn_filled(t, start, end, base, width, center) -> x0 a text of this width and base: that part of t, with spaces around it if it is narrower
// (text.rs pad)
pn_filled:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x25, x5
    mov x24, x4
    mov x0, x3
    bl SYM(txt_new)
    mov x19, x0
    ldr x0, [x20, #TX_P]
    add x0, x0, x21
    sub x1, x22, x21
    bl SYM(text_cells)
    subs x24, x24, x0               // so many are missing
    csel x24, x24, xzr, hs
    cbz x25, 1f
    lsr x23, x24, #1
    sub x24, x24, x23
    mov x0, x19
    mov x1, x23
    bl SYM(txt_spaces)
1:  mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl SYM(txt_append)
    cbz x24, 2f
    mov x0, x19
    mov x1, #PC_PLAIN
    bl SYM(txt_open)
    mov x0, x19
    mov x1, x24
    bl SYM(txt_spaces)
2:  mov x0, x19
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// pn_row(tb, widths, cells): one row, of as many lines as its highest cell has (table.rs render_row_content)
pn_row:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #TB_NCOLS]
    lsl x0, x22, #5
    bl SYM(arena_alloc)
    mov x23, x0                     // WR[]
    mov x24, #0                     // the most lines
    mov x25, #0
1:  ldr x0, [x21, x25, lsl #3]
    ldr x1, [x20, x25, lsl #3]
    add x2, x23, x25, lsl #5
    mov x26, x2
    bl pn_wrap
    ldr x9, [x26, #WR_COUNT]
    cmp x9, x24
    csel x24, x9, x24, hi
    add x25, x25, #1
    cmp x25, x22
    b.lo 1b
    mov x28, #0                     // the line
2:  mov x0, #BORDER
    bl pn_side_out
    mov x25, #0
3:  add x26, x23, x25, lsl #5
    ldr x9, [x21, x25, lsl #3]
    ldr x27, [x9, #TX_BASE]
    mov x0, x27
    mov x1, #1
    bl pn_styled_spaces
    ldr x9, [x26, #WR_COUNT]
    cmp x28, x9
    b.lo 4f
    mov x0, x27                     // this cell is over
    ldr x1, [x20, x25, lsl #3]
    bl pn_styled_spaces
    b 5f
4:  ldr x9, [x26, #WR_AT]
    add x9, x9, x28, lsl #4
    ldp x1, x2, [x9]
    ldr x0, [x26, #WR_TEXT]
    mov x3, x27
    ldr x4, [x20, x25, lsl #3]
    ldr x9, [x19, #TB_COLS]
    add x9, x9, x25, lsl #5
    ldr w5, [x9, #COL_CENTER]
    bl pn_filled
    ldr x2, [x0, #TX_N]
    mov x1, #0
    ldr x3, [x20, x25, lsl #3]
    bl SYM(txt_out)
    ldr x9, [x20, x25, lsl #3]
    subs x1, x9, x0
    b.ls 5f
    mov x0, x27                     // a wide character didn't fit
    bl pn_styled_spaces
5:  mov x0, x27
    mov x1, #1
    bl pn_styled_spaces
    mov x0, #BORDER
    bl pn_side_out
    add x25, x25, #1
    cmp x25, x22
    b.lo 3b
    bl pn_line_end
    add x28, x28, #1
    cmp x28, x24
    b.lo 2b
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// int64_t table_out(TABLE *tb): at most as wide as the terminal (table.rs render). Returns 0, or NOT_MINE if the terminal has no size
FN(table_out)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    bl SYM(rich_width)
    tbnz x0, #63, 9f
    mov x1, x0
    mov x0, x19
    bl pn_widths
    mov x20, x0
    ldr x21, [x19, #TB_NCOLS]
    // The title, in the middle of the whole width
    ldr x22, [x19, #TB_TITLE]
    cbz x22, 2f
    add x23, x21, x21, lsl #1
    add x23, x23, #1
    mov x9, #0
1:  ldr x10, [x20, x9, lsl #3]
    add x23, x23, x10
    add x9, x9, #1
    cmp x9, x21
    b.lo 1b
    ldp x0, x1, [x22, #TX_P]
    mov x2, x23
    bl SYM(text_fits)
    mov x2, x0
    mov x0, x22
    mov x1, #0
    mov x3, #ST_ITALIC
    mov x4, x23
    mov x5, #1
    bl pn_filled
    bl SYM(txt_print)
    bl pn_line_end
2:  ADDR x0, pn_top
    mov x1, x20
    mov x2, x21
    bl pn_table_line
    lsl x0, x21, #3                 // the heads
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
3:  ldr x9, [x19, #TB_COLS]
    add x9, x9, x23, lsl #5
    ldp x1, x2, [x9, #COL_HEAD]
    mov x0, #ST_BOLD
    bl SYM(txt_of)
    str x0, [x22, x23, lsl #3]
    add x23, x23, #1
    cmp x23, x21
    b.lo 3b
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl pn_row
    ADDR x0, pn_middle
    mov x1, x20
    mov x2, x21
    bl pn_table_line
    mov x23, #0
4:  ldp x9, x10, [x19, #TB_CELLS]
    cmp x23, x10
    b.hs 5f
    add x2, x9, x23, lsl #3
    mov x0, x19
    mov x1, x20
    bl pn_row
    add x23, x23, x21
    b 4b
5:  ADDR x0, pn_bottom
    mov x1, x20
    mov x2, x21
    bl pn_table_line
    mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(table_out)

NOTE_STACK
