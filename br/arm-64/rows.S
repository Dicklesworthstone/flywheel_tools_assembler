// rows.S (arm64): the issues as br's database has them, and whether `br` answers from its rows as they are.
// Rules: beads_rattle's docs/SPEC.md S13.3, and br's own src/sync/mod.rs for the witness of the file. db.S reads the pages.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "page.h"
#include "sysdef.h"
#include "db.h"

// A list that grows: address, how many, room for how many
#define V_P 0
#define V_N 8
#define V_CAP 16

// What `metadata` says, each a STR
#define M_HASH 0
#define M_FLUSH 16
#define M_UNIMPORTED 32
#define M_RECEIPT 48
#define M_WAITS 64
#define M_FAST 80
#define M_SIZE 96

// The headers of beads.db (100 bytes), its -wal (32) and its -shm (136), before the first read and at the end
#define SN_SETUP 0
#define SN_BYTES 16
#define SN_HALF LOOK_SIZE
#define SN_SIZE (16 + 2 * SN_HALF)

// What a column of `issues` has to be. NULL is right where the number is odd
#define IS_SKIPPED 0
#define IS_TEXT 1
#define IS_ALWAYS 2
#define IS_DATE 3
#define IS_MOMENT 4
#define IS_NUMBER 5
#define IS_COUNT 6
#define IS_FLAG 7        // 0 or 1. The offset is the bit
#define COLUMNS 39

BSS_SYM(rw_stop, 8, 3)              // 1: an import found settings that end the command, also if it asks again

// What the walks of rows_set share
#define W_DB 0
#define W_SET 8
#define W_LIST 16        // V_*
#define W_ORDER 48       // u32[]: the labels as the index has them, and how many
#define W_SIZE 64

TEXT

// rw_room(x0 = list, x1 = bytes of an item, a multiple of 16): the address of one more item, all zeros
rw_room:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19, #V_P]
    ldr x9, [x19, #V_CAP]
    cmp x22, x9
    b.lo 3f
    lsl x9, x9, #1
    mov x10, #64
    cmp x9, x10
    csel x9, x9, x10, hs
    str x9, [x19, #V_CAP]
    mul x0, x9, x20
    bl SYM(arena_alloc)
    str x0, [x19, #V_P]
    mul x9, x22, x20
    mov x10, #0
1:  cmp x10, x9
    b.hs 2f
    ldr q0, [x21, x10]
    str q0, [x0, x10]
    add x10, x10, #16
    b 1b
2:  mov x21, x0
3:  madd x0, x22, x20, x21
    add x22, x22, #1
    str x22, [x19, #V_N]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_text(x0 = DB_VAL, x1 = STR): 0 for a text of UTF-8, which is then in the STR, or NOT_MINE
rw_text:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [x0, #DV_PTR]
    stp x9, x10, [x1]
    mov x0, x9
    mov x1, x10
    bl SYM(k_utf8)
    cbz x0, 1f
    mov x0, #0
    b 2f
1:  mov x0, #NOT_MINE
2:  ldp x29, x30, [sp], #16
    ret

// rw_date(x0 = STR, x1 = DATE): the date of a row as `br` prints it, which writes +00:00 there and Z here, or SQLite's
// own form for one that a default made. NOT_MINE for any other. The text must hold a date.
rw_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x19]
    cmp x22, #19
    b.lo 9f
    cmp x22, #40
    b.hi 9f
    ldrb w9, [x21, #10]
    cmp x22, #19
    b.ne 1f
    cmp w9, #' '
    b.ne 9f
    b 2f
1:  cmp w9, #'T'
    b.ne 9f
    add x10, x21, x22
    ldrb w9, [x10, #-1]
    cmp w9, #'Z'
    b.eq 6f
    cmp x22, #25
    b.lo 9f
    cmp w9, #'0'
    b.ne 9f
    ldrb w9, [x10, #-6]
    cmp w9, #'+'
    b.ne 9f
    ldur w10, [x10, #-5]            // "00:0"
    movz w11, #0x3030
    movk w11, #0x303a, lsl #16
    cmp w10, w11
    b.ne 9f
    sub x22, x22, #6
2:  add x0, x22, #1
    bl SYM(arena_alloc)
    mov x9, #0
3:  ldrb w10, [x21, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    cmp x9, x22
    b.lo 3b
    mov w10, #'Z'
    strb w10, [x0, x22]
    mov w10, #'T'
    strb w10, [x0, #10]
    add x22, x22, #1
    mov x21, x0
    stp x21, x22, [x19]
6:  mov x0, x21
    mov x1, x22
    mov x2, x20
    bl SYM(date_read)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t row_issue(const DB *, const DB_ROW *, ISSUE *out): a row of `issues`, without its labels, links and comments.
// NOT_MINE for a value of a type that `br` doesn't write there, and for an ephemeral issue.
#define RI_VALS 96
#define RI_COLS (RI_VALS + COLUMNS * DV_SIZE + 8)
#define RI_DATE (RI_COLS + 16)
#define RI_CLOSED (RI_DATE + 16)
#define RI_FRAME (RI_CLOSED + 16)
FN(row_issue)
    sub sp, sp, #RI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x2
    mov x26, x1
    mov x9, #0
1:  add x10, x19, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #ISSUE_SIZE
    b.lo 1b
    add x10, sp, #RI_VALS
    mov x9, #0
2:  str xzr, [x10, x9]              // a row that is shorter than the table has NULL behind its end
    add x9, x9, #8
    cmp x9, #(COLUMNS * DV_SIZE)
    b.lo 2b
    mov x0, x26
    add x1, sp, #RI_VALS
    mov x2, #COLUMNS
    add x3, sp, #RI_COLS
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #RI_COLS]
    cmp x9, #COLUMNS
    b.hi 9f
    ldr x9, [x26, #DR_ROWID]
    str x9, [x19, #I_ROWID]
    mov x9, #(1 << 63)
    str x9, [x19, #I_DEFER_SEC]
    ADDR x20, rw_columns
    add x21, sp, #RI_VALS
    mov x22, #COLUMNS
3:  ldrh w23, [x20], #2             // where it goes
    ldrh w24, [x20], #2             // what it has to be
    cbz w24, 8f
    ldr x25, [x21, #DV_TYPE]
    cbnz x25, 4f
    tbnz w24, #0, 8f                // NULL
    b 9f
4:  cmp w24, #IS_FLAG
    b.eq 7f
    cmp w24, #IS_NUMBER
    b.hs 6f
    mov x0, x21
    add x1, x19, x23
    bl rw_text
    cbnz x0, 9f
    cmp w24, #IS_DATE
    b.lo 8f
    add x0, x19, x23
    add x1, sp, #RI_DATE
    bl rw_date
    cbnz x0, 9f
    ldr x9, [sp, #RI_DATE]
    ldr w10, [sp, #(RI_DATE + 8)]
    cmp x23, #I_CREATED_AT
    b.ne 5f
    str x9, [x19, #I_CREATED_SEC]
    str w10, [x19, #I_CREATED_NS]
    b 8f
5:  cmp x23, #I_UPDATED_AT
    b.ne 51f
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    b 8f
51: cmp x23, #I_DEFER_UNTIL
    b.ne 52f
    LATER_THAN_ALL w10, x9, x11
    str x9, [x19, #I_DEFER_SEC]
    b 8f
52: cmp x23, #I_CLOSED_AT
    b.ne 8f
    str x9, [sp, #RI_CLOSED]
    str x10, [sp, #(RI_CLOSED + 8)]
    b 8f
6:  cmp x25, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x21, #DV_INT]
    cmp x23, #I_PRIORITY
    b.ne 61f
    cmp x9, #4
    b.hi 9f
    str w9, [x19, #I_PRIORITY]
    b 8f
61: str x9, [x19, x23]
    cmp x23, #I_MINUTES
    b.ne 8f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, #IB_MINUTES
    str w10, [x19, #I_BITS]
    b 8f
7:  cmp x25, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x21, #DV_INT]
    cbz x9, 8f
    cmp x9, #1
    b.ne 9f
    cmp w23, #IB_WISP
    b.eq 9f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, w23
    str w10, [x19, #I_BITS]
8:  add x21, x21, #DV_SIZE
    subs x22, x22, #1
    b.ne 3b
    ldr x9, [x19, #(I_ID + 8)]
    cbz x9, 9f
    ldp x0, x2, [x19, #I_STATUS]
    ADDR x1, rw_closed
    cmp x2, #6
    b.eq 81f
    ADDR x1, rw_tombstone
    cmp x2, #9
    b.ne 82f
81: bl SYM(k_equal)
    cbz x0, 82f
    ldr w10, [x19, #I_BITS]
    orr w10, w10, #IB_TERMINAL
    str w10, [x19, #I_BITS]
82: mov x23, #0                     // 1: `br` reads this row, but it checks more in a file and at a change
    ldp x0, x1, [x19, #I_STATUS]
    cbz x1, 821f
    bl rw_is_word
    cbz x0, 9f
    b 822f
821: mov x23, #1
822: ldp x0, x1, [x19, #I_TYPE]
    cbz x1, 823f
    bl rw_is_word
    cbz x0, 9f
    b 824f
823: mov x23, #1
824:
    ldr x9, [x19, #(I_SOURCE_REPO + 8)]
    cbz x9, 9f
    ldp x9, x10, [x19, #I_EXTERNAL_REF]
    add x20, x9, x10
    mov x21, x9
83: cmp x21, x20                    // no white space: nothing to trim
    b.hs 84f
    mov x0, x21
    mov x1, x20
    bl SYM(white)
    cbnz x0, 9f
    add x21, x21, #1
    b 83b
84: ldr x9, [x19, #I_CREATED_SEC]   // no change before it was made
    ldr w10, [x19, #I_CREATED_NS]
    ldr x11, [x19, #I_UPDATED_SEC]
    ldr w12, [x19, #I_UPDATED_NS]
    cmp x11, x9
    b.lt 841f
    ccmp x12, x10, #2, eq
    b.lo 841f
    ldr w11, [x19, #I_BITS]         // closed, and since when: both or neither
    ldr x12, [x19, #I_CLOSED_AT]
    tst w11, #IB_TERMINAL
    cset w13, ne
    cmp x12, #0
    cset w14, ne
    cmp w13, w14
    b.ne 841f
    cbz w13, 85f
    ldr x11, [sp, #RI_CLOSED]
    ldr w12, [sp, #(RI_CLOSED + 8)]
    cmp x11, x9
    b.lt 841f
    ccmp w12, w10, #2, eq
    b.hs 85f
841: mov x23, #1
85: cbz x23, 86f
    bl SYM(setup_only_reads)
    cbz x0, 9f
    ldr w9, [x19, #I_BITS]
    orr w9, w9, #IB_ODD
    str w9, [x19, #I_BITS]
86: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #RI_FRAME
    ret
END(row_issue)

// rw_meta_row(x0 = DB_ROW, x1 = M_*): keeps the values that decide. NOT_MINE for a key that is there twice, and in a merge.
rw_meta_row:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    add x1, sp, #64
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #64]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x20, x21, [sp, #(64 + DV_PTR)]
    ADDR x22, rw_keys
1:  ldrb w23, [x22], #1             // the key's length; 0 ends them
    cbz w23, 8f
    ldrb w24, [x22], #1             // where its value goes, or 255
    cmp x23, x21
    b.ne 2f
    mov x0, x20
    mov x1, x22
    mov x2, x21
    bl SYM(k_equal)
    cbnz x0, 3f
2:  add x22, x22, x23
    b 1b
3:  cmp w24, #255
    b.eq 9f
    add x24, x19, x24
    ldr x9, [x24]
    cbnz x9, 9f
    ldr x9, [sp, #(64 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(64 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x24]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// rw_is(x0 = STR, x1 = text, x2 = its length): 1 or 0
rw_is:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.ne 1f
    mov x0, x9
    b SYM(k_equal)
1:  mov x0, #0
    ret

// rw_is_witnessed(x0 = M_*, x1 = SETUP *): 1 if jsonl_fast_witness is the line that `br` would write for the file as it is now
// (sync/mod.rs, encode_jsonl_fast_witness): then the stored hash is the file's, and nobody has to read it.
#define WI_STAT 48
#define WI_DATE (WI_STAT + STAT_STRUCT)
#define WI_FRAME (WI_DATE + 16)
rw_is_witnessed:
    stp x29, x30, [sp, #-WI_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #M_FAST]
    cbz x9, 8f
    ldr x0, [x1, #SU_JSONL]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x20, x0
    add x1, sp, #WI_STAT
    bl SYM(sys_fstat)
    mov x21, x0
    mov x0, x20
    bl SYM(sys_close)
    cbnz x21, 8f
    ADDR x20, SYM(g_ctx)
    ldr x22, [x20, #CTX_OUT_LEN]    // it is written behind the answer, and taken away again
    ADDR x0, rw_v1
    mov x1, #3
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #M_HASH]
    bl SYM(out_bytes)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_SIZE_OFF)]
    bl SYM(out_u64)
    bl rw_semicolon
    ldp x9, x10, [sp, #(WI_STAT + STAT_MTIME_OFF)]
    stp x9, x10, [sp, #WI_DATE]
    add x0, sp, #WI_DATE
    bl SYM(out_date)
    ldr x9, [x20, #CTX_OUT_LEN]
    sub x9, x9, #1                  // +00:00 for Z
    str x9, [x20, #CTX_OUT_LEN]
    ADDR x0, rw_utc
    mov x1, #6
    bl SYM(out_bytes)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_CTIME_OFF)]
    bl SYM(out_i64)
    ADDR x0, rw_dot
    mov x1, #1
    bl SYM(out_bytes)
    ldr x0, [sp, #(WI_STAT + STAT_CTIME_OFF + 8)]
    bl SYM(out_u64)
    bl rw_semicolon
#ifdef OS_MAC
    ldrsw x0, [sp, #WI_STAT]
#else
    ldr x0, [sp, #WI_STAT]
#endif
    bl SYM(out_u64)
    bl rw_semicolon
    ldr x0, [sp, #(WI_STAT + STAT_INO_OFF)]
    bl SYM(out_u64)
    ldr x9, [x20, #CTX_OUT_LEN]
    str x22, [x20, #CTX_OUT_LEN]
    sub x2, x9, x22
    ldr x1, [x20, #CTX_OUT_PTR]
    add x1, x1, x22
    add x0, x19, #M_FAST
    bl rw_is
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #WI_FRAME
    ret
rw_semicolon:
    ADDR x0, rw_v1
    add x0, x0, #2
    mov x1, #1
    b SYM(out_bytes)

// rw_has_row(row, ctx): one is enough
rw_has_row:
    mov x0, #1
    ret

// rw_settings(x0 = DB *, x1 = SETUP *): 0 if the rows of `config` are sound, with SU_BAD_PREFIX, else NOT_MINE
rw_settings:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    add x3, sp, #16                 // V_*, 32 bytes, and the SETUP behind them
    stp xzr, xzr, [x3]
    stp xzr, xzr, [x3, #16]
    str x1, [x3, #32]
    str xzr, [x1, #SU_BAD_PREFIX]
    ldr w1, [x0, #DB_ROOT_CONFIG]
    ADDR x2, rw_config_row
    bl SYM(tree_walk)
    ldp x29, x30, [sp], #64
    ret

// int64_t store_ready(DB *, SETUP *): 0 if `br` answers a read from the rows as they are (S13.3.1, S13.3.10.1), else NOT_MINE:
// it would import the file first, or it stops at a merge half done.
#define SR_META 48
#define SR_FILE (SR_META + M_SIZE)   // STR, 32 bytes, 64 bytes
#define SR_FRAME (SR_FILE + 112)
FN(store_ready)
    stp x29, x30, [sp, #-SR_FRAME]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x21, sp, #SR_META
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]
    stp xzr, xzr, [x21, #64]
    stp xzr, xzr, [x21, #80]
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, rw_meta_row
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x0, x19                     // `br` opens these two at its start
    ldr w1, [x19, #DB_ROOT_SEQUENCE]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_METADATA_KEY]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    mov x1, x20
    bl rw_settings
    cbnz x0, 9f
    // Who waits: the table, unless it is stale
    add x0, x21, #M_WAITS
    ADDR x1, rw_stale
    mov x2, #5
    bl rw_is
    eor x0, x0, #1
    str x0, [x20, #SU_ASKS_WAITS]
    // Changes of its own: then the file doesn't matter
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DIRTY]
    ADDR x2, rw_has_row
    mov x3, #0
    bl SYM(tree_walk)
    tbnz x0, #63, 9f
    cbnz x0, 8f
    add x0, x21, #M_FLUSH
    ADDR x1, rw_true
    mov x2, #4
    bl rw_is
    cbnz x0, 8f
    ldr w9, [x20, #SU_HAS_JSONL]
    cbz w9, 8f
    bl SYM(setup_no_auto_import)    // then br answers from the database as it is
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    add x0, x21, #M_UNIMPORTED
    ADDR x1, rw_true
    mov x2, #4
    bl rw_is
    cbnz x0, 9f
    add x0, x21, #M_RECEIPT
    ADDR x1, rw_one
    mov x2, #1
    bl rw_is
    cbz x0, 9f
    ldr x9, [x21, #(M_HASH + 8)]
    cmp x9, #64
    b.ne 9f
    mov x0, x21
    mov x1, x20
    bl rw_is_witnessed
    cbnz x0, 8f
    // The file's own hash
    ldr x0, [x20, #SU_JSONL]
    add x22, sp, #SR_FILE
    mov x1, x22
    bl SYM(file_map)
    cbnz x0, 9f
    ldp x0, x1, [x22]
    add x2, x22, #16
    bl SYM(jsonl_content_hash)
    add x0, x22, #16
    add x1, x22, #48
    bl SYM(hex32)
    add x0, x21, #M_HASH
    add x1, x22, #48
    mov x2, #64
    bl rw_is
    cbz x0, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #SR_FRAME
    ret
END(store_ready)

// void store_look(const SETUP *setup, uint8_t out[LOOK_SIZE]): the headers of the three files. What isn't there leaves zeros.
FN(store_look)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    ldp x20, x21, [x0, #SU_DB]
    mov x9, #0
1:  add x10, x19, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #SN_HALF
    b.lo 1b
    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
2:  ldrb w10, [x20, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    cmp x9, x21
    b.lo 2b
    ADDR x23, rw_three              // each: how many bytes, and what comes behind the name
3:  ldrb w24, [x23], #1
    cbz w24, 6f
    add x9, x22, x21
4:  ldrb w10, [x23], #1
    strb w10, [x9], #1
    cbnz w10, 4b
    mov x0, x22
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 5f
    mov x20, x0
    mov x1, x19
    mov x2, x24
    bl SYM(sys_read)
    strb w0, [x19, x24]             // how much it was: at most 136
    mov x0, x20
    bl SYM(sys_close)
5:  add x19, x19, x24
    add x19, x19, #4
    b 3b
6:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t store_unchanged(void): 0 if the three headers are what they were before the first read, else NOT_MINE. Each commit counts
// up in the -shm, and a checkpoint writes to beads.db only what a commit put into the WAL: so if these are the same, every page that
// was read is of one moment.
FN(store_unchanged)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_SNAP]
    cbz x19, 1f
    ldr x0, [x19, #SN_SETUP]
    add x1, x19, #(SN_BYTES + SN_HALF)
    bl SYM(store_look)
    add x0, x19, #SN_BYTES
    add x1, x19, #(SN_BYTES + SN_HALF)
    mov x2, #SN_HALF
    bl SYM(k_equal)
    cbnz x0, 1f
    mov x0, #NOT_MINE
    b 2f
1:  mov x0, #0
2:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(store_unchanged)

// rw_db(x0 = SETUP *): the DB, open and allowed to answer, or 0
rw_db:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #SU_OPENED]
    cbnz x20, 8f
    ADDR x9, SYM(rw_stop)
    ldr x9, [x9]
    cbnz x9, 8f
    mov x0, #SN_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    str x19, [x21, #SN_SETUP]
    mov x0, x19
    add x1, x21, #SN_BYTES
    bl SYM(store_look)
    ADDR x9, SYM(g_ctx)
    str x21, [x9, #CTX_SNAP]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    ldr x0, [x19, #SU_DB]
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, 1f                     // x20 is 0
    mov x0, x21
    mov x1, x19
    bl SYM(store_ready)
    cbz x0, 7f
    mov x0, x21                     // the import loads the whole configuration, and stops at a prefix that can't be used
    mov x1, x19
    bl rw_settings
    cbnz x0, 8f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbnz x9, 8f
1:  // An older schema, or a file that has changed since: br takes it over before it answers
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 8f                 // F_NO_DB
    bl SYM(setup_no_auto_import)
    cbnz x0, 8f
    mov w0, #OPT_ALLOW_STALE
    bl SYM(line_global)
    cbnz x0, 8f
    mov x0, x19
    mov x1, #0
    mov x2, #IMPF_IS_AUTO
    mov x3, #IMPO_DEFAULT
    mov x4, #0
    mov x5, #0
    bl SYM(import_jsonl_to_db)
    cbnz x0, 8f
    ldr x0, [x19, #SU_DB]           // what is in memory now
    mov x1, x21
    bl SYM(db_open)
    cbnz x0, 8f
    mov x0, x21                     // the import takes the settings over as they are
    mov x1, x19
    bl rw_settings
    cbnz x0, 6f
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbz x9, 7f
6:  ADDR x9, SYM(rw_stop)
    mov x10, #1
    str x10, [x9]
    b 8f
7:  mov x20, x21
    str x20, [x19, #SU_OPENED]
8:  mov x0, x20
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t rows_open(SETUP *): 0 if the database is open and its rows may answer, with the import that has to come before. Or NOT_MINE
FN(rows_open)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl rw_db
    cmp x0, #0
    csetm x0, eq
    ldp x29, x30, [sp], #16
    ret
END(rows_open)

// rw_issue_row(x0 = DB_ROW, x1 = W_*): one more ISSUE in the list
rw_issue_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x20, #W_LIST
    mov x1, #ISSUE_SIZE
    bl rw_room
    mov x2, x0
    ldr x0, [x20, #W_DB]
    mov x1, x19
    bl SYM(row_issue)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rw_label_row(x0 = DB_ROW, x1 = W_*): an item of 32 bytes: the label, the index of its issue (u32), whether the index has named it
// (u32), and the row's number
rw_label_row:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    ldr x9, [x0, #DR_ROWID]
    str x9, [sp, #80]
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    mov x19, x0
    ldr x9, [x20, #W_SET]           // and the issue has one more
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x19, x10, x9
    ldr w10, [x9, #I_NLABELS]
    add w10, w10, #1
    str w10, [x9, #I_NLABELS]
    add x0, x20, #W_LIST
    mov x1, #32
    bl rw_room
    str x19, [x0, #16]
    ldr x9, [sp, #80]
    str x9, [x0, #24]
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// rw_label_entry(x0 = DB_ROW, x1 = W_*): an entry of the index of `labels`: issue, label, rowid. `br` takes the labels in this order
// and the texts from the row. It has to be one that the table has, with the same texts, and that no entry before had.
rw_label_entry:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE + DV_INT)]
    ldp x10, x11, [x20, #W_LIST]    // the rows of the table by their numbers: a binary search
    mov x12, #0
1:  cmp x12, x11
    b.hs 9f
    add x13, x12, x11
    lsr x13, x13, #1
    add x14, x10, x13, lsl #5
    ldr x15, [x14, #24]
    cmp x15, x9
    b.eq 2f
    csel x11, x13, x11, gt
    csinc x12, x12, x13, gt
    b 1b
2:  ldr w9, [x14, #20]
    cbnz w9, 9f
    mov w9, #1
    str w9, [x14, #20]
    mov x19, x14
    ldp x9, x10, [x20, #W_ORDER]
    str w13, [x9, x10, lsl #2]
    add x10, x10, #1
    str x10, [x20, #(W_ORDER + 8)]
    ldr x9, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    add x0, sp, #(32 + DV_SIZE + DV_PTR)
    ldp x1, x2, [x19]
    bl rw_is
    cbz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr w9, [x19, #16]
    ldr x10, [x20, #W_SET]
    ldr x10, [x10, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x9, x9, x11, x10
    ldp x1, x2, [x9, #I_ID]
    add x0, sp, #(32 + DV_PTR)
    bl rw_is
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rw_link(x0 = DB_ROW, x1 = DEP): a row of `dependencies`: seven texts, of which the fourth is a date
rw_link:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    add x20, sp, #48
    mov x9, #0
1:  str xzr, [x20, x9]
    add x9, x9, #8
    cmp x9, #(7 * DV_SIZE)
    b.lo 1b
    mov x1, x20
    mov x2, #7
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x21, #0
2:  mov x0, x20
    add x1, x19, x21, lsl #4        // D_* has them in the order of the table
    bl rw_text
    cbnz x0, 9f
    add x20, x20, #DV_SIZE
    add x21, x21, #1
    cmp x21, #7
    b.lo 2b
    add x0, x19, #D_CREATED_AT
    add x1, sp, #48
    bl rw_date
    cbnz x0, 9f
    ldr x9, [sp, #48]
    str x9, [x19, #D_CREATED_SEC]
    ldr w9, [sp, #56]
    str w9, [x19, #D_CREATED_NS]
    ldp x0, x1, [x19, #D_TYPE]
    cbz x1, 3f
    bl rw_is_word
    cbz x0, 9f
    b 4f
3:  bl SYM(setup_only_reads)
    cbz x0, 9f
4:
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// rw_link_row(x0 = DB_ROW, x1 = W_*): an item of DEP_SIZE + 16 bytes: the link, and the index of its issue
rw_link_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x20, #W_LIST
    mov x1, #(DEP_SIZE + 16)
    bl rw_room
    mov x21, x0
    mov x1, x0
    mov x0, x19
    bl rw_link
    cbnz x0, 9f
    ldr x0, [x20, #W_SET]
    ldp x1, x2, [x21, #D_ISSUE_ID]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    str x0, [x21, #DEP_SIZE]
    ldr x9, [x20, #W_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x9, x0, x10, x9
    ldr w10, [x9, #I_NDEPS]
    add w10, w10, #1
    str w10, [x9, #I_NDEPS]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_index(x0 = SET *): its table of ids
rw_index:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldp x20, x21, [x19, #S_ISSUES]
    lsl x9, x21, #1
    mov x22, #16
1:  cmp x22, x9
    b.hs 2f
    lsl x22, x22, #1
    b 1b
2:  lsl x0, x22, #2
    bl SYM(arena_alloc)
    sub x22, x22, #1
    stp x0, x22, [x19, #S_HASH]
    mov x23, #0
3:  cmp x23, x21
    b.hs 6f
    ldp x0, x1, [x20, #I_ID]
    bl SYM(k_hash)
    ldr x9, [x19, #S_HASH]
    and x10, x0, x22
4:  ldr w11, [x9, x10, lsl #2]
    cbz w11, 5f
    add x10, x10, #1
    and x10, x10, x22
    b 4b
5:  add x23, x23, #1
    str w23, [x9, x10, lsl #2]
    add x20, x20, #ISSUE_SIZE
    b 3b
6:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rw_walk(x0 = W_*, w1 = root, x2 = what takes a row): the list is empty first
rw_walk:
    stp xzr, xzr, [x0, #W_LIST]
    str xzr, [x0, #(W_LIST + V_CAP)]
    mov x3, x0
    ldr x0, [x0, #W_DB]
    b SYM(tree_walk)

// SET *rows_set(SETUP *): the issues of the database in the order of their rows, with labels (in the order of their index, which sorts
// them) and links (in the order of theirs), or 0 for what isn't ported yet
FN(rows_set)
    stp x29, x30, [sp, #-(96 + W_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    mov x0, #SET_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    add x21, sp, #96
    stp x19, x20, [x21, #W_DB]
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_ISSUES]
    ADDR x2, rw_issue_row
    bl rw_walk
    cbnz x0, 9f
    ldp x9, x10, [x21, #W_LIST]
    stp x9, x10, [x20, #S_ISSUES]
    mov x0, x20
    bl rw_index

    // Labels: all of them, their order, and then a place for each issue's
    mov x0, x21
    ldr w1, [x19, #DB_ROOT_LABELS]
    ADDR x2, rw_label_row
    bl rw_walk
    cbnz x0, 9f
    ldp x22, x23, [x21, #W_LIST]
    lsl x0, x23, #2
    bl SYM(arena_alloc)
    stp x0, xzr, [x21, #W_ORDER]
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_label_entry
    mov x3, x21
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldp x27, x9, [x21, #W_ORDER]
    cmp x9, x23
    b.ne 9f
    cbz x23, 3f
    lsl x0, x23, #4
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]
1:  cbz x10, 2f
    str x0, [x9, #I_LABELS]
    ldr w11, [x9, #I_NLABELS]
    str wzr, [x9, #I_NLABELS]       // it counts up again below
    add x0, x0, x11, lsl #4
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 1b
2:  ldr w9, [x27], #4
    add x12, x22, x9, lsl #5
    ldr w9, [x12, #16]
    ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x13, x9, x11, x10          // the issue
    ldr x14, [x13, #I_LABELS]
    ldr w15, [x13, #I_NLABELS]
    add x14, x14, x15, lsl #4
    add w15, w15, #1
    str w15, [x13, #I_NLABELS]
    ldr q0, [x12]
    str q0, [x14]
    subs x23, x23, #1
    b.ne 2b

    // Links
3:  mov x0, x21
    ldr w1, [x19, #DB_ROOT_DEPS]
    ADDR x2, rw_link_row
    bl rw_walk
    cbnz x0, 9f
    ldp x22, x23, [x21, #W_LIST]
    cbz x23, 7f
    lsl x0, x23, #7
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #S_ISSUES]
4:  cbz x10, 5f
    str x0, [x9, #I_DEPS]
    ldr w11, [x9, #I_NDEPS]
    str wzr, [x9, #I_NDEPS]
    add x0, x0, x11, lsl #7
    add x9, x9, #ISSUE_SIZE
    sub x10, x10, #1
    b 4b
5:  ldr x9, [x22, #DEP_SIZE]
    ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x24, x9, x11, x10
    ldr x25, [x24, #I_DEPS]
    ldr w26, [x24, #I_NDEPS]
    add w9, w26, #1
    str w9, [x24, #I_NDEPS]
    add x25, x25, x26, lsl #7
    ldp q0, q1, [x22]
    ldp q2, q3, [x22, #32]
    ldp q4, q5, [x22, #64]
    ldp q6, q7, [x22, #96]
    stp q0, q1, [x25]
    stp q2, q3, [x25, #32]
    stp q4, q5, [x25, #64]
    stp q6, q7, [x25, #96]
    add x22, x22, #(DEP_SIZE + 16)
    subs x23, x23, #1
    b.ne 5b
7:  mov x0, x20
    b 10f
9:  mov x0, #0
10: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + W_SIZE)
    ret
END(rows_set)

// rw_wait_row(x0 = DB_ROW, x1 = V_*): one more WAIT
rw_wait_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x0, x20
    mov x1, #32
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #32
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(32 + DV_SIZE)
    add x1, x19, #16
    bl rw_text
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t store_waits(SETUP *, WAIT **out, uint64_t *count): the rows of blocked_issues_cache where `br` asks it (S13.3.5), 1 where
// it works out by itself who waits: with --no-db, without a database, and where the table is stale. issue_all comes first.
FN(store_waits)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x2
    ldr x9, [x0, #SU_OPENED]
    cbz x9, 1f
    ldr x10, [x0, #SU_ASKS_WAITS]
    cbz x10, 1f
    add x3, sp, #32
    stp xzr, xzr, [x3]
    str xzr, [x3, #V_CAP]
    mov x0, x9
    ldr w1, [x9, #DB_ROOT_BLOCKED]
    ADDR x2, rw_wait_row
    bl SYM(tree_walk)
    ldp x9, x10, [sp, #32]
    str x9, [x19]
    str x10, [x20]
    b 2f
1:  mov x0, #1
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(store_waits)

// ---- One issue, by the indexes

// What the callbacks of row_one share
#define RO_DB 0
#define RO_ID 8              // STR: the issue that is asked for
#define RO_LIST 24           // V_*
#define RO_WHICH 48          // where a DEP has to have the id: D_ISSUE_ID or D_TARGET
#define RO_SIZE 64

// rw_take_rowid(x0 = DB_ROW, x1 = two u64): an entry of an index of one text: counts, and keeps the row's number
rw_take_rowid:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    ldr x9, [x19]
    add x9, x9, #1
    ldr x10, [sp, #(32 + DV_SIZE + DV_INT)]
    stp x9, x10, [x19]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rw_one_label(x0 = DB_ROW, x1 = RO_*): an entry of the index of `labels`. The text is the row's, and has to be the entry's.
rw_one_label:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    stp xzr, xzr, [x1, #48]
    str xzr, [x1, #64]
    mov x2, #3
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #(32 + 2 * DV_SIZE)]
    cmp x9, #DB_VAL_INT
    b.ne 9f
    add x0, x20, #RO_LIST
    mov x1, #16
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #(32 + DV_SIZE)
    bl rw_text
    cbnz x0, 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_LABELS]
    ldr x2, [sp, #(32 + 2 * DV_SIZE + DV_INT)]
    add x3, sp, #112
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, sp, #112
    add x1, sp, #32
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    ldr x10, [sp, #(32 + DV_SIZE)]
    cmp x9, #DB_VAL_TEXT
    ccmp x10, #DB_VAL_TEXT, #0, eq
    b.ne 9f
    add x0, sp, #(32 + DV_PTR)
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 9f
    add x0, sp, #(32 + DV_SIZE + DV_PTR)
    ldp x1, x2, [x19]
    bl rw_is
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// rw_one_link(x0 = DB_ROW, x1 = RO_*): an entry of an index of `dependencies` by one id
rw_one_link:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    stp xzr, xzr, [sp, #32]
    add x1, sp, #32
    bl rw_take_rowid
    cbnz x0, 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_DEPS]
    ldr x2, [sp, #40]
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x0, x20, #RO_LIST
    mov x1, #DEP_SIZE
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #48
    bl rw_link
    cbnz x0, 9f
    ldr x9, [x20, #RO_WHICH]
    add x0, x19, x9
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// rw_one_comment(x0 = DB_ROW, x1 = RO_*): an entry of the index of `comments` by the issue. A comment's number is its row's.
rw_one_comment:
    stp x29, x30, [sp, #-224]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    stp xzr, xzr, [sp, #32]
    add x1, sp, #32
    bl rw_take_rowid
    cbnz x0, 9f
    ldr x0, [x20, #RO_DB]
    ldr w1, [x0, #DB_ROOT_COMMENTS]
    ldr x2, [sp, #40]
    add x3, sp, #48
    bl SYM(tree_seek)
    cbnz x0, 9f
    add x1, sp, #80
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    add x0, sp, #48
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x20, #RO_LIST
    mov x1, #COMMENT_SIZE
    bl rw_room
    mov x19, x0
    ldr x9, [sp, #40]
    str x9, [x19, #C_NUMBER]
    add x0, sp, #(80 + DV_SIZE)
    add x1, x19, #C_ISSUE_ID
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 2 * DV_SIZE)
    add x1, x19, #C_AUTHOR
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 3 * DV_SIZE)
    add x1, x19, #C_TEXT
    bl rw_text
    cbnz x0, 9f
    add x0, sp, #(80 + 4 * DV_SIZE)
    add x1, x19, #C_CREATED_AT
    bl rw_text
    cbnz x0, 9f
    ldp x9, x10, [x19, #C_CREATED_AT]
    stp x9, x10, [x19, #C_ORDER]    // `br` sorts by the text of the row
    add x0, x19, #C_CREATED_AT
    add x1, sp, #48
    bl rw_date
    cbnz x0, 9f
    add x0, x19, #C_ISSUE_ID
    ldp x1, x2, [x20, #RO_ID]
    bl rw_is
    cbz x0, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #224
    ret

// rw_seek(x0 = RO_*, w1 = root of the index, x2 = what takes an entry): the list is empty first
rw_seek:
    stp xzr, xzr, [x0, #RO_LIST]
    str xzr, [x0, #(RO_LIST + V_CAP)]
    mov x4, x2
    mov x5, x0
    ldp x2, x3, [x0, #RO_ID]
    ldr x0, [x0, #RO_DB]
    b SYM(index_seek)

// int64_t row_one(SETUP *, const uint8_t *id, uint64_t n, ISSUE *out, uint64_t is_brief): 0, 1 if there is none, or NOT_MINE.
// With is_brief it comes without labels, links and comments.
FN(row_one)
    stp x29, x30, [sp, #-(96 + RO_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x3
    mov x21, x4
    add x22, sp, #96
    stp x1, x2, [x22, #RO_ID]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    str x19, [x22, #RO_DB]
    stp xzr, xzr, [sp, #48]
    ldr w1, [x19, #DB_ROOT_IDX_ISSUES_ID]
    ldp x2, x3, [x22, #RO_ID]
    ADDR x4, rw_take_rowid
    add x5, sp, #48
    bl SYM(index_seek)
    cbnz x0, 9f
    ldp x9, x2, [sp, #48]
    cbz x9, 7f
    cmp x9, #1
    b.ne 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_ISSUES]
    add x3, sp, #64
    bl SYM(tree_seek)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #64
    mov x2, x20
    bl SYM(row_issue)
    cbnz x0, 9f
    add x0, x20, #I_ID
    ldp x1, x2, [x22, #RO_ID]
    bl rw_is
    cbz x0, 9f
    cbnz x21, 8f
    mov x0, x19                     // `br` opens these three, whether there is something in them or not
    ldr w1, [x19, #DB_ROOT_LABELS]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_DEPS]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_LABELS_AUTO]
    ADDR x2, rw_one_label
    bl rw_seek
    cbnz x0, 9f
    ldp x9, x10, [x22, #RO_LIST]
    str x9, [x20, #I_LABELS]
    str w10, [x20, #I_NLABELS]
    str xzr, [x22, #RO_WHICH]       // D_ISSUE_ID
    mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_DEPS_ISSUE]
    ADDR x2, rw_one_link
    bl rw_seek
    cbnz x0, 9f
    ldp x9, x10, [x22, #RO_LIST]
    str x9, [x20, #I_DEPS]
    str w10, [x20, #I_NDEPS]
    mov x0, x22
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    ADDR x2, rw_one_comment
    bl rw_seek
    cbnz x0, 9f
    ldp x0, x1, [x22, #RO_LIST]
    str x0, [x20, #I_COMMENTS]
    str w1, [x20, #I_NCOMMENTS]
    ADDR x2, rw_cmp_comment
    bl SYM(comments_sort)
    b 8f
7:  mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + RO_SIZE)
    ret
END(row_one)

// rw_said_row(x0 = DB_ROW, x1 = the DB, a SET, the ASKED of a part, and a byte for each issue): 1 in the issue's if the comment has the part
rw_said_row:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x20, x1
    add x1, sp, #48
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, sp, #(48 + DV_SIZE)     // whose it is
    add x1, sp, #32
    bl rw_text
    cbnz x0, 9f
    ldr x0, [x20, #8]
    ldp x1, x2, [sp, #32]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    mov x19, x0
    add x0, sp, #(48 + 3 * DV_SIZE)
    add x1, sp, #32
    bl rw_text
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    ldr x2, [x20, #16]
    bl SYM(text_has)
    cbz x0, 2f
    ldr x9, [x20, #24]
    strb w0, [x9, x19]
2:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// int64_t rows_said(SETUP *, const SET *, const STR *part, uint8_t *marks): issue_said, from the database
FN(rows_said)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    stp x1, x2, [sp, #40]           // behind the DB, what rw_said_row takes
    str x3, [sp, #56]
    bl rw_db
    cbz x0, 9f
    mov x19, x0
    str x19, [sp, #32]
    ldr w1, [x19, #DB_ROOT_IDX_COMMENTS_ISSUE]
    mov w2, #1
    bl SYM(root_check)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_COMMENTS]
    ADDR x2, rw_said_row
    add x3, sp, #32
    bl SYM(tree_walk)
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(rows_said)

// rw_cmp_comment(x0, x1 = COMMENT *): by the text of the date, then by the number
rw_cmp_comment:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x0, #C_ORDER
    add x1, x1, #C_ORDER
    bl SYM(k_compare)
    cbnz x0, 1f
    ldr x9, [x19, #C_NUMBER]
    ldr x10, [x20, #C_NUMBER]
    cmp x9, x10
    cset x0, gt
    csinv x0, x0, xzr, ge
1:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t row_dependents(SETUP *, const uint8_t *id, uint64_t n, DEP **out, uint64_t *count): 0 or NOT_MINE
FN(row_dependents)
    stp x29, x30, [sp, #-(48 + RO_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x3
    mov x20, x4
    add x21, sp, #48
    stp x1, x2, [x21, #RO_ID]
    bl rw_db
    cbz x0, 9f
    str x0, [x21, #RO_DB]
    ldr w1, [x0, #DB_ROOT_IDX_DEPS_TARGET]
    mov x9, #D_TARGET
    str x9, [x21, #RO_WHICH]
    mov x0, x21
    ADDR x2, rw_one_link
    bl rw_seek
    cbnz x0, 9f
    ldp x9, x10, [x21, #RO_LIST]
    str x9, [x19]
    str x10, [x20]
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + RO_SIZE)
    ret
END(row_dependents)

// rw_config_row(x0 = DB_ROW, x1 = V_*, 32 bytes, and behind them the SETUP): `config` has no key twice (S13.3.7), and a prefix there
// has to be one that `br` could use, or some commands fail: SU_BAD_PREFIX
rw_config_row:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x20, x1
    add x1, sp, #48
    stp xzr, xzr, [x1]
    stp xzr, xzr, [x1, #16]
    stp xzr, xzr, [x1, #32]
    mov x2, #2
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    ldp x21, x22, [x20, #V_P]       // those before
    mov x0, x20
    mov x1, #16
    bl rw_room
    mov x19, x0
    mov x1, x0
    add x0, sp, #48
    bl rw_text
    cbnz x0, 9f
1:  cbz x22, 2f
    mov x0, x21
    ldp x1, x2, [x19]
    bl rw_is
    cbnz x0, 11f
    add x21, x21, #16
    sub x22, x22, #1
    b 1b
2:  mov x0, x19
    ADDR x1, rw_prefix
    mov x2, #12
    bl rw_is
    cbnz x0, 3f
    mov x0, x19
    ADDR x1, rw_prefix_dash
    mov x2, #12
    bl rw_is
    cbnz x0, 3f
    mov x0, x19
    ADDR x1, rw_prefix_word
    mov x2, #6
    bl rw_is
    cbz x0, 8f
3:  ldr x9, [sp, #(48 + DV_SIZE)]   // small letters, digits, - and _, and the first a letter or a digit
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x9, x10, [sp, #(48 + DV_SIZE + DV_PTR)]
    cbz x10, 7f
    ldrb w11, [x9]
    cmp w11, #'-'
    b.eq 7f
    cmp w11, #'_'
    b.eq 7f
4:  ldrb w11, [x9], #1
    sub w12, w11, #'a'
    cmp w12, #26
    b.lo 5f
    sub w12, w11, #'0'
    cmp w12, #10
    b.lo 5f
    cmp w11, #'-'
    b.eq 5f
    cmp w11, #'_'
    b.ne 7f
5:  subs x10, x10, #1
    b.ne 4b
    b 8f
11: mov x0, x19                     // the prefix twice: the last one counts, and these three don't ask for it
    ADDR x1, rw_prefix
    mov x2, #12
    bl rw_is
    cbz x0, 9f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_LIST
    b.eq 7f
    cmp x0, #CMD_READY
    b.eq 7f
    cmp x0, #CMD_BLOCKED
    b.ne 9f
7:  ldr x9, [x20, #32]
    mov x10, #1
    str x10, [x9, #SU_BAD_PREFIX]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rw_is_word(x0, x1 = a text): 1 if it isn't empty and is written in small letters, as `br` writes a status, a type and the kind of a link.
// Of others the case may matter
rw_is_word:
    cbz x1, 2f
    mov x10, x0
    mov x11, x1
1:  ldrb w9, [x10], #1
    sub w12, w9, #'A'
    cmp w12, #26
    b.lo 2f
    tbnz w9, #7, 4f
    subs x11, x11, #1
    b.ne 1b
3:  cmp x1, #10                     // `br` reads this one as in_progress, but the database doesn't
    b.ne 5f
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x1, rw_inprogress
    mov x2, #10
    bl SYM(k_equal)
    eor x0, x0, #1
    ldp x29, x30, [sp], #16
    ret
5:  mov x0, #1
    ret
2:  mov x0, #0
    ret
4:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    add x1, sp, #32
    bl SYM(text_lower)
    ldp x0, x9, [sp, #16]
    ldp x1, x2, [sp, #32]
    cmp x2, x9
    mov x9, x0
    mov x0, #0
    b.ne 6f
    mov x0, x9
    bl SYM(k_equal)
6:  ldp x29, x30, [sp], #48
    ret

RODATA
.p2align 1
// The columns of `issues`: where each goes in an ISSUE, and what it has to be
rw_columns:
    .hword I_ID, IS_ALWAYS
    .hword 0, IS_SKIPPED            // content_hash: `br` reads it for no command, and trusts it in none
    .hword I_TITLE, IS_ALWAYS
    .hword I_DESCRIPTION, IS_TEXT
    .hword I_DESIGN, IS_TEXT
    .hword I_ACCEPTANCE, IS_TEXT
    .hword I_NOTES, IS_TEXT
    .hword I_STATUS, IS_ALWAYS
    .hword I_PRIORITY, IS_COUNT
    .hword I_TYPE, IS_ALWAYS
    .hword I_ASSIGNEE, IS_TEXT
    .hword I_OWNER, IS_TEXT
    .hword I_MINUTES, IS_NUMBER
    .hword I_CREATED_AT, IS_MOMENT
    .hword I_CREATED_BY, IS_TEXT
    .hword I_UPDATED_AT, IS_MOMENT
    .hword I_CLOSED_AT, IS_DATE
    .hword I_CLOSE_REASON, IS_TEXT
    .hword I_CLOSED_BY_SESSION, IS_TEXT
    .hword I_DUE_AT, IS_DATE
    .hword I_DEFER_UNTIL, IS_DATE
    .hword I_EXTERNAL_REF, IS_TEXT
    .hword I_SOURCE_SYSTEM, IS_TEXT
    .hword I_SOURCE_REPO, IS_ALWAYS
    .hword I_DELETED_AT, IS_DATE
    .hword I_DELETED_BY, IS_TEXT
    .hword I_DELETE_REASON, IS_TEXT
    .hword I_ORIGINAL_TYPE, IS_TEXT
    .hword I_COMPACTION, IS_COUNT
    .hword I_COMPACTED_AT, IS_DATE
    .hword I_COMPACTED_AT_COMMIT, IS_TEXT
    .hword I_ORIGINAL_SIZE, IS_NUMBER
    .hword I_SENDER, IS_TEXT
    .hword IB_WISP, IS_FLAG
    .hword IB_PINNED, IS_FLAG
    .hword IB_TEMPLATE, IS_FLAG
    .hword I_SOURCE_REPO_PATH, IS_TEXT
    .hword I_AGENT_CONTEXT, IS_TEXT
    .hword I_PREREQUISITES, IS_TEXT
// Keys of `metadata`: the length, where the value goes in M_*, or 255 for one that stops `br`
rw_keys:
    .byte 18, M_HASH
    .ascii "jsonl_content_hash"
    .byte 11, M_FLUSH
    .ascii "needs_flush"
    .byte 23, M_UNIMPORTED
    .ascii "jsonl_unimported_source"
    .byte 25, M_RECEIPT
    .ascii "jsonl_row_receipt_version"
    .byte 19, M_WAITS
    .ascii "blocked_cache_state"
    .byte 18, M_FAST
    .ascii "jsonl_fast_witness"
    .byte 21, 255
    .ascii "sync_merge_pending_v1"
    .byte 21, 255
    .ascii "sync_merge_pending_v2"
    .byte 0
rw_three:
    .byte 100, 0
    .byte 32
    .asciz "-wal"
    .byte 136
    .asciz "-shm"
    .byte 0
rw_prefix:    .ascii "issue_prefix"
rw_prefix_dash: .ascii "issue-prefix"
rw_prefix_word: .ascii "prefix"
rw_true:      .ascii "true"
rw_one:       .ascii "1"
rw_stale:     .ascii "stale"
rw_closed:    .ascii "closed"
rw_inprogress: .ascii "inprogress"
rw_tombstone: .ascii "tombstone"
rw_v1:        .ascii "v1;"
rw_utc:       .ascii "+00:00"
rw_dot:       .ascii "."

NOTE_STACK
