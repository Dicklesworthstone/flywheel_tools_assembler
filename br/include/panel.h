/* panel.h: styles of colored text, and the texts with styles inside that txt_fmt reads. For panel.S and who draws with it.
 *
 * A style is a number: the attributes in bits 0 to 3, and SGR's number of the color in bits 8 to 15. 0 is no style, and is printed bare.
 * The names are those of br's theme (output/theme.rs). */
#ifndef BR_PANEL_H
#define BR_PANEL_H

#define ST_BOLD 1
#define ST_DIM 2
#define ST_ITALIC 4
#define ST_UNDERLINE 8
#define ST_STRIKE 16
#define ST_COLOR(code, attributes) ((code) << 8 | (attributes))
#define ST_BG(code) ((code) << 16)

#define ST_NONE 0
#define ST_SUCCESS ST_COLOR(32, ST_BOLD)
#define ST_ERROR ST_COLOR(31, ST_BOLD)
#define ST_WARNING ST_COLOR(33, ST_BOLD)
#define ST_INFO ST_COLOR(34, 0)
#define ST_ACCENT ST_COLOR(36, 0)
#define ST_HIGHLIGHT ST_COLOR(35, 0)
#define ST_MUTED ST_COLOR(90, 0)      /* also borders, times, closed, chore, P4 */
#define ST_GREEN ST_COLOR(32, 0)      /* user names, open, feature, P3 */
#define ST_RED ST_COLOR(31, 0)        /* blocked, bug, P1 */
#define ST_YELLOW ST_COLOR(33, 0)     /* question, P2 */
#define ST_SECTION ST_COLOR(36, ST_BOLD)   /* also an issue's id */
#define ST_LABEL ST_COLOR(36, ST_DIM)
#define ST_DEFERRED ST_COLOR(34, ST_DIM)
#define ST_EPIC ST_COLOR(35, ST_BOLD)

/* TXT: a text with styles, in the arena */
#define TX_P 0
#define TX_N 8
#define TX_CAP 16          /* 0: TX_P isn't ours */
#define TX_PIECES 24       /* PC[]: where a piece begins, and its style. It ends where the next one begins */
#define TX_NPIECES 32
#define TX_PCAP 40
#define TX_BASE 48         /* the style under all of them */
#define TX_AT 56           /* the piece that was asked for last */
#define TX_FIRST 64        /* room for one piece */
#define TX_SIZE 80
#define PC_START 0
#define PC_STYLE 8         /* PC_PLAIN: no style of its own */
#define PC_SIZE 16
#define PC_PLAIN (-1)

/* A column of a table, and a table. A cell is a TXT, whose base is the cell's style */
#define COL_HEAD 0         /* STR */
#define COL_WIDTH 16       /* u32, 0 for as wide as it needs */
#define COL_MIN 20         /* u32, 1 without a limit */
#define COL_MAX 24         /* u32, 0 without a limit */
#define COL_CENTER 28      /* u32 */
#define COL_SIZE 32
#define TB_TITLE 0         /* TXT *, or 0 */
#define TB_COLS 8          /* COL[] */
#define TB_NCOLS 16
#define TB_CELLS 24        /* TXT *[], row by row */
#define TB_NCELLS 32
#define TB_CAP 40
#define TB_SIZE 48

/* What txt_fmt reads: bytes from 8 on are text as it stands, up to T_END. args is an array of 8-byte words. */
.macro T_STYLE style:vararg               /* from here on in this style */
    .byte 1, (\style) & 255, (\style) >> 8
.endm
.macro T_PLAIN                       /* from here on without a style of its own */
    .byte 2
.endm
.macro T_ARG index                   /* the STR in args[index] and args[index + 1] */
    .byte 3, (\index) + 8
.endm
.macro T_NUMBER index                /* the number in args[index] */
    .byte 4, (\index) + 8
.endm
.macro T_STYLE_ARG index             /* from here on in the style in args[index] */
    .byte 5, (\index) + 8
.endm
.macro T_END
    .byte 0
.endm

#endif
