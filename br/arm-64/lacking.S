// lacking.S (arm64): a database of this schema that lacks a table or an index. Whatever command opens it, `br` makes what is missing (storage/schema.rs, apply_schema): a table without
// rows, an index of the rows that its table has, and the schema's number goes up by one for each of them. Then it goes on.
// `issues` is made anew if a column is missing there, or stands in another place: each row gets all of them, in br's order, and keeps its number.
// Not here: another table that lacks a column, and the tables `issues` and `metadata` and the indexes of the two key tables, where `br` does more than that.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "page.h"
#include "line.h"

#define LK_OWN      73                  // rows of the schema that `br` makes (newdb_master_table)
#define LK_ISSUES   39                  // columns of `issues`
#define LR_MOST     40                  // room for so many

// a line of newdb_master_table
#define ME_KIND     0                   // 0 a table, 1 an index
#define ME_NAME     8
#define ME_TBL      16
#define ME_SQL      24
#define ME_SIZE     40

// CHANGE, as api.h has it
#define CHG_PAGER   0
#define CHG_DB      8
#define CHG_SETUP   16
#define CHG_NOW     40
#define CHG_SIZE    64

// a line of doc_index_spec
#define SPEC_NCOLS  16                  // u8
#define SPEC_TAKES  17                  // u8
#define SPEC_COLS   18                  // u8 each
#define SPEC_ROWID  255                 // in the place of a column

#define LK_SETUP    0
#define LK_VIEW     8                   // DB *: the database as it will be
#define LK_MADE     16                  // how many tables and indexes were made
#define LK_PAGER    24
#define LK_CHANGE   (LK_PAGER + PG_SIZE)
#define LK_DB       (LK_CHANGE + CHG_SIZE)      // the database as it is
#define LK_ROOTS    (LK_DB + DB_SIZE)   // uint32_t each, 0 where it is missing
#define LK_TEXT     (LK_ROOTS + 4 * (LK_OWN + 1))       // STR: the words that define `issues`
#define LK_TEXT_ROW (LK_TEXT + 16)      // the number of that row in the schema
#define LK_ALIEN    (LK_TEXT + 24)      // 1: the schema has a row that isn't one of br's own
#define LK_ANEW     (LK_TEXT + 32)      // 1: `issues` is made anew
#define LK_HAS      (LK_TEXT + 40)      // how many columns it had
#define LK_PLACE    (LK_TEXT + 48)      // u8 each: where the column was, 255: nowhere
#define LK_SIZE     (LK_PLACE + 48)

#define LU_NEVER    0                   // what lk_usual says of a column that is missing: not possible here
#define LU_NULL     1
#define LU_EMPTY    2
#define LU_DOT      3
#define LU_TASK     4
#define LU_ZERO     5
#define LU_TWO      6
#define LU_FULL     0x80                // it can't be NULL
#define LK_LEVEL    28                  // compaction_level: `br` makes 0 of NULL

#define LF_PAGER    0                   // what lk_fill_row gets
#define LF_ROOT     8
#define LF_SPEC     16
#define LF_LEAST    24                  // columns that each row has to have
#define LF_UNIQUE   32                  // 1: no two rows may be the same there, which nobody checks here
#define LF_LK       40                  // LK *, if the table's rows are arranged anew, else 0
#define LF_SIZE     48

RODATA
lk_never:                               // names, each with its length in front
    .byte 6
    .ascii "issues"
    .byte 8
    .ascii "metadata"
    .byte 15
    .ascii "sqlite_sequence"
    .byte 14
    .ascii "idx_config_key"
    .byte 16
    .ascii "idx_metadata_key"
    .byte 0
lk_usual:                               // for each column of `issues`
    .byte (LU_NEVER | LU_FULL), LU_NULL, (LU_NEVER | LU_FULL), (LU_EMPTY | LU_FULL), (LU_EMPTY | LU_FULL), (LU_EMPTY | LU_FULL), (LU_EMPTY | LU_FULL), (LU_NEVER | LU_FULL)
    .byte (LU_TWO | LU_FULL), (LU_TASK | LU_FULL), LU_NULL, LU_EMPTY, LU_NULL, (LU_NEVER | LU_FULL), LU_EMPTY, (LU_NEVER | LU_FULL)
    .byte LU_NEVER, LU_EMPTY, LU_EMPTY, LU_NULL, LU_NULL, LU_NULL, LU_EMPTY, (LU_DOT | LU_FULL)
    .byte LU_NULL, LU_EMPTY, LU_EMPTY, LU_EMPTY, LU_ZERO, LU_NULL, LU_NULL, LU_NULL
    .byte LU_EMPTY, (LU_ZERO | LU_FULL), (LU_ZERO | LU_FULL), (LU_ZERO | LU_FULL), LU_NULL, LU_NULL, (LU_EMPTY | LU_FULL)
lk_compact:                             // as br's engine has it behind that
    .ascii "CREATE TABLE issues (id TEXT PRIMARY KEY, content_hash TEXT, title TEXT NOT NULL CHECK(length(title) <= 500), description TEXT NOT NULL DEFAULT '', design TEXT NOT NULL DEFAULT '', "
    .ascii "acceptance_criteria TEXT NOT NULL DEFAULT '', notes TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'open', priority INTEGER NOT NULL DEFAULT 2 CHECK(priority >= 0 AND priority <= 4), "
    .ascii "issue_type TEXT NOT NULL DEFAULT 'task', assignee TEXT, owner TEXT DEFAULT '', estimated_minutes INTEGER, created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, created_by TEXT DEFAULT '', "
    .ascii "updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, closed_at DATETIME, close_reason TEXT DEFAULT '', closed_by_session TEXT DEFAULT '', due_at DATETIME, defer_until DATETIME, external_ref TEXT, "
    .ascii "source_system TEXT DEFAULT '', source_repo TEXT NOT NULL DEFAULT '.', deleted_at DATETIME, deleted_by TEXT DEFAULT '', delete_reason TEXT DEFAULT '', original_type TEXT DEFAULT '', "
    .ascii "compaction_level INTEGER DEFAULT 0, compacted_at DATETIME, compacted_at_commit TEXT, original_size INTEGER, sender TEXT DEFAULT '', ephemeral INTEGER NOT NULL DEFAULT 0, "
    .ascii "pinned INTEGER NOT NULL DEFAULT 0, is_template INTEGER NOT NULL DEFAULT 0, source_repo_path TEXT, agent_context TEXT, prerequisites TEXT NOT NULL DEFAULT '', "
    .ascii "CHECK ((status = 'closed' AND closed_at IS NOT NULL) OR (status = 'tombstone') OR (status NOT IN ('closed', 'tombstone') AND closed_at IS NULL)))"
lk_compact_end:
TEXT_LIT lk_issues_name, "issues"
TEXT_LIT lk_task, "task"
TEXT_LIT lk_dot, "."
TEXT_LIT lk_check, "CHECK"
TEXT_LIT lk_unique, "idx_issues_external_ref_unique"
TEXT_LIT lk_table,  "table"
TEXT_LIT lk_index,  "index"
.p2align 3
TEXT

// uint64_t schema_short(const DB *db): 1 if this database's schema has fewer rows than `br` makes, or `issues` other columns, else 0. db needs no more than its pages
FN(schema_short)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    // [sp, #16]: how many rows  [sp, #24]: db  [sp, #32]: STR  [sp, #48]: u8[48]  [sp, #96]: how many columns
    stp xzr, x0, [sp, #16]
    stp xzr, xzr, [sp, #32]
    ldr x9, [x0, #DB_PAGE_COUNT]
    cbz x9, 8f
    mov w1, #1
    ADDR x2, lk_count
    add x3, sp, #16
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x9, [sp, #16]
    cmp x9, #LK_OWN
    b.lo 7f
    ldr x0, [sp, #24]
    mov w1, #1
    ADDR x2, lk_words
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x9, [sp, #40]
    cbz x9, 8f
    add x0, sp, #32
    add x1, sp, #48
    add x2, sp, #96
    bl lk_order
    cmp x0, #1
    b.ne 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #112
    ret
END(schema_short)

// lk_words(row, STR *): the words that define `issues`. 0 or NOT_MINE
.p2align 2
lk_words:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #40
    mov x2, #5
    add x3, sp, #32
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #5
    b.ne 9f
    ldr x9, [sp, #(40 + 1 * DV_SIZE + DV_LEN)]
    cmp x9, #6
    b.ne 8f
    ldr x9, [sp, #(40 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x0, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    ADDR x1, lk_issues_name
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 8f
    ldp x0, x1, [sp, #(40 + 4 * DV_SIZE + DV_PTR)]
    mov x2, x19
    bl lk_keep
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// lk_keep(text, n, STR *out): a copy, with a NUL behind it
.p2align 2
lk_keep:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    str x2, [sp, #32]
    add x0, x1, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #16]
    ldr x2, [sp, #32]
    stp x0, x10, [x2]
    mov x11, #0
1:  cmp x11, x10
    b.hs 2f
    ldrb w12, [x9, x11]
    strb w12, [x0, x11]
    add x11, x11, #1
    b 1b
2:  ldp x29, x30, [sp], #48
    ret

// lk_columns(text, n, STR out[LR_MOST]) -> how many columns a table has by the words that define it, and their names; NOT_MINE: nothing that this can read
//   x9 at  x10 end  x12 how many  x13 brackets  w14 a letter  x15 where the name begins
.p2align 2
lk_columns:
    mov x9, x0
    add x10, x0, x1
    mov x12, #0
    mov x13, #0
1:  cmp x9, x10
    b.hs 9f
    ldrb w14, [x9], #1
    cmp w14, #40                    // (
    b.ne 1b
2:  cmp x9, x10                     // in front of a name
    b.hs 9f
    ldrb w14, [x9]
    cmp w14, #32
    b.eq 21f
    cmp w14, #10
    b.eq 21f
    cmp w14, #9
    b.eq 21f
    cmp w14, #45                    // --: a comment
    b.ne 3f
    ldrb w14, [x9, #1]
    cmp w14, #45
    b.ne 9f
22: cmp x9, x10
    b.hs 9f
    ldrb w14, [x9], #1
    cmp w14, #10
    b.ne 22b
    b 2b
21: add x9, x9, #1
    b 2b
3:  mov x15, x9
4:  ldrb w14, [x9]
    cmp w14, #95                    // _
    b.eq 41f
    orr w11, w14, #0x20
    sub w11, w11, #97
    cmp w11, #26
    b.hs 5f
41: add x9, x9, #1
    b 4b
5:  sub x11, x9, x15
    cbz x11, 9f
    ldrb w14, [x15]
    cmp w14, #67                    // CHECK, for the table
    b.eq 6f
    sub w14, w14, #97
    cmp w14, #26
    b.hs 9f
    cmp x12, #LR_MOST
    b.hs 9f
    add x3, x2, x12, lsl #4
    stp x15, x11, [x3]
    add x12, x12, #1
6:  cmp x9, x10                     // to the next comma
    b.hs 9f
    ldrb w14, [x9], #1
    cmp w14, #40
    b.eq 61f
    cmp w14, #41
    b.eq 62f
    cmp w14, #39                    // a text
    b.eq 63f
    cmp w14, #34
    b.eq 9f
    cmp w14, #45
    b.eq 64f
    cmp w14, #44
    b.ne 6b
    cbnz x13, 6b
    b 2b
61: add x13, x13, #1
    b 6b
62: cbz x13, 8f
    sub x13, x13, #1
    b 6b
63: cmp x9, x10
    b.hs 9f
    ldrb w14, [x9], #1
    cmp w14, #39
    b.ne 63b
    b 6b
64: ldrb w14, [x9]
    cmp w14, #45
    b.ne 6b
65: cmp x9, x10
    b.hs 9f
    ldrb w14, [x9], #1
    cmp w14, #10
    b.ne 65b
    b 6b
8:  mov x0, x12
    ret
9:  mov x0, #NOT_MINE
    ret

// lk_checks(text, n) -> how often it says CHECK
.p2align 2
lk_checks:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, #0
1:  add x9, x19, #5
    cmp x9, x20
    b.hi 2f
    mov x0, x19
    ADDR x1, lk_check
    mov x2, #5
    bl SYM(k_equal)
    add x21, x21, x0
    add x19, x19, #1
    b 1b
2:  mov x0, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lk_order(x0 = const STR *the words that define `issues`, x1 = u8 place[], x2 = uint64_t *has) -> 0: its columns are br's own in br's order; 1: one is missing or stands elsewhere, and
// place says for each of br's own where it is there; NOT_MINE: a column that `br` doesn't know, or one is missing that has no usual value, or the words lack a condition
//   x19 text  x20 place  x21 has  x22 br's own names  x23 its names  x24 how many it has  x25 one of them  x26 one of br's own  [sp, #80] whether anything differs
.p2align 2
lk_order:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    str xzr, [sp, #80]
    mov x0, #(2 * 16 * (LR_MOST + 1))
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x0, #(16 * (LR_MOST + 1))
    bl SYM(newdb_master_table)
    ldr x25, [x0, #ME_SQL]          // the first line is `issues`
    mov x0, x25
    bl SYM(c_length)
    mov x26, x0
    mov x1, x0
    mov x0, x25
    mov x2, x22
    bl lk_columns
    cmp x0, #LK_ISSUES
    b.ne 9f
    mov x0, x25
    mov x1, x26
    bl lk_checks
    mov x24, x0
    ldp x0, x1, [x19]
    bl lk_checks
    cmp x0, x24
    b.ne 9f
    ldp x0, x1, [x19]
    mov x2, x23
    bl lk_columns
    mov x24, x0
    cmp x24, #LK_ISSUES
    b.hi 9f
    str x24, [x21]
    mov x9, #0
    mov w10, #255
1:  strb w10, [x20, x9]
    add x9, x9, #1
    cmp x9, #LK_ISSUES
    b.lo 1b
    mov x25, #0
2:  cmp x25, x24
    b.hs 5f
    mov x26, #0
3:  cmp x26, #LK_ISSUES
    b.hs 9f                         // nobody knows it
    add x9, x23, x25, lsl #4
    ldp x0, x2, [x9]
    add x9, x22, x26, lsl #4
    ldp x1, x10, [x9]
    cmp x2, x10
    b.ne 31f
    bl SYM(k_equal)
    cbnz x0, 4f
31: add x26, x26, #1
    b 3b
4:  ldrb w9, [x20, x26]
    cmp w9, #255
    b.ne 9f                         // twice
    strb w25, [x20, x26]
    cmp x25, x26
    b.eq 41f
    mov x9, #1
    str x9, [sp, #80]
41: add x25, x25, #1
    b 2b
5:  mov x26, #0
    ADDR x10, lk_usual
6:  ldrb w9, [x20, x26]
    cmp w9, #255
    b.ne 7f
    mov x9, #1
    str x9, [sp, #80]
    ldrb w9, [x10, x26]
    and w9, w9, #0x7f
    cbz w9, 9f
7:  add x26, x26, #1
    cmp x26, #LK_ISSUES
    b.lo 6b
    ldr x0, [sp, #80]
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// lk_arrange(x0 = const LK *, x1 = const DB_VAL in[], x2 = how many, x3 = DB_VAL out[LK_ISSUES]) -> 0: a row of `issues` in br's order; NOT_MINE: `br` couldn't store it
//   x4 place  x5 lk_usual  x6 the column  x7 DV_SIZE  x10, x11, x12 the value  w14 what is usual
.p2align 2
lk_arrange:
    ldr x9, [x0, #LK_HAS]
    cmp x2, x9
    b.ne 9f                         // SQLite puts the column's usual value there
    add x4, x0, #LK_PLACE
    ADDR x5, lk_usual
    mov x6, #0
    mov x7, #DV_SIZE
1:  ldrb w9, [x4, x6]
    ldrb w14, [x5, x6]
    mov x10, #DB_VAL_NULL
    mov x11, #0
    mov x12, #0
    cmp w9, #255
    b.eq 2f
    madd x13, x9, x7, x1
    ldp x10, x11, [x13]
    ldr x12, [x13, #DV_LEN]
    cmp x10, #DB_VAL_NULL
    b.ne 7f
    tbnz w14, #7, 9f
    cmp x6, #LK_LEVEL
    b.ne 7f
    b 5f
2:  and w14, w14, #0x7f
    cmp w14, #LU_NULL
    b.eq 7f
    cmp w14, #LU_ZERO
    b.eq 5f
    cmp w14, #LU_TWO
    b.eq 6f
    mov x10, #DB_VAL_TEXT
    ADDR x11, lk_task
    cmp w14, #LU_EMPTY
    b.eq 7f
    mov x12, #4
    cmp w14, #LU_TASK
    b.eq 7f
    ADDR x11, lk_dot
    mov x12, #1
    b 7f
5:  mov x10, #DB_VAL_INT
    b 7f
6:  mov x10, #DB_VAL_INT
    mov x11, #2
7:  madd x13, x6, x7, x3
    stp x10, x11, [x13]
    str x12, [x13, #DV_LEN]
    add x6, x6, #1
    cmp x6, #LK_ISSUES
    b.lo 1b
    mov x0, #0
    ret
9:  mov x0, #NOT_MINE
    ret

// lk_issue_row(const DB_ROW *, LK *): writes the row anew, under its number. 0 or NOT_MINE
//   x19 LK  x20 its number  [sp, #32] how many  [sp, #40] STR  [sp, #LI_OLD] DB_VAL[LR_MOST] as it was  [sp, #LI_NEW] DB_VAL[LR_MOST]
#define LI_OLD   64
#define LI_NEW   (LI_OLD + LR_MOST * DV_SIZE)
#define LI_FRAME ((LI_NEW + LR_MOST * DV_SIZE + 15) & ~15)
.p2align 2
lk_issue_row:
    sub sp, sp, #LI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    ldr x20, [x0, #DR_ROWID]
    add x1, sp, #LI_OLD
    mov x2, #LR_MOST
    add x3, sp, #32
    bl SYM(record_decode)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #LI_OLD
    ldr x2, [sp, #32]
    add x3, sp, #LI_NEW
    bl lk_arrange
    cbnz x0, 9f
    add x0, sp, #LI_NEW
    mov x1, #LK_ISSUES
    add x2, sp, #40
    bl SYM(record_make)
    add x0, x19, #LK_PAGER
    ldr w1, [x19, #LK_ROOTS]
    mov x2, x20
    add x3, sp, #40
    bl SYM(table_put)
    tbnz x0, #63, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #LI_FRAME
    ret

// lk_issues(x0 = LK *) -> 0 or NOT_MINE: `issues` with all of br's columns in br's order. `br` drops the indexes of that table, makes it twice under two names, and then the indexes again,
// and each of these steps counts in the schema's number
//   x19 LK  x20 a line of the master table  x21 its place in LK_ROOTS  x22 how many indexes of the table are there  [sp, #48] DB_VAL[5]  [sp, #168] STR
.p2align 2
lk_issues:
    stp x29, x30, [sp, #-192]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #(LK_TEXT + 8)]
    cbz x9, 8f                      // the table itself isn't there
    add x0, x19, #LK_TEXT
    add x1, x19, #LK_PLACE
    add x2, x19, #LK_HAS
    bl lk_order
    cbz x0, 10f
    tbnz x0, #63, 9f
    ldr x9, [x19, #LK_ALIEN]
    cbnz x9, 9f
    str x0, [x19, #LK_ANEW]
    add x0, x19, #LK_DB
    ldr w1, [x19, #LK_ROOTS]
    ADDR x2, lk_issue_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
    mov x9, #DB_VAL_TEXT
    ADDR x10, lk_table
    mov x11, #5
    stp x9, x10, [sp, #(48 + 0 * DV_SIZE)]
    str x11, [sp, #(48 + 0 * DV_SIZE + DV_LEN)]
    ADDR x10, lk_issues_name
    mov x11, #6
    stp x9, x10, [sp, #(48 + 1 * DV_SIZE)]
    str x11, [sp, #(48 + 1 * DV_SIZE + DV_LEN)]
    stp x9, x10, [sp, #(48 + 2 * DV_SIZE)]
    str x11, [sp, #(48 + 2 * DV_SIZE + DV_LEN)]
    ADDR x10, lk_compact
    ADDR x11, lk_compact_end
    sub x11, x11, x10
    stp x9, x10, [sp, #(48 + 4 * DV_SIZE)]
    str x11, [sp, #(48 + 4 * DV_SIZE + DV_LEN)]
    mov x9, #DB_VAL_INT
    ldr w10, [x19, #LK_ROOTS]
    stp x9, x10, [sp, #(48 + 3 * DV_SIZE)]
    str xzr, [sp, #(48 + 3 * DV_SIZE + DV_LEN)]
    add x0, sp, #48
    mov x1, #5
    add x2, sp, #168
    bl SYM(record_make)
    add x0, x19, #LK_PAGER
    mov w1, #1
    ldr x2, [x19, #LK_TEXT_ROW]
    add x3, sp, #168
    bl SYM(table_put)
    tbnz x0, #63, 9f
    bl SYM(newdb_master_table)
    mov x20, x0
    add x21, x19, #LK_ROOTS
    mov x22, #0
1:  ldr w9, [x21]
    cbz w9, 2f
    ldr x9, [x20, #ME_KIND]
    cbz x9, 2f
    ldr x9, [x20, #ME_SQL]
    cbz x9, 2f
    ldr x0, [x20, #ME_TBL]
    bl SYM(c_length)
    cmp x0, #6
    b.ne 2f
    ldr x0, [x20, #ME_TBL]
    ADDR x1, lk_issues_name
    mov x2, #6
    bl SYM(k_equal)
    add x22, x22, x0
2:  add x20, x20, #ME_SIZE
    add x21, x21, #4
    add x9, x19, #(LK_ROOTS + 4 * LK_OWN)
    cmp x21, x9
    b.lo 1b
    ldr x9, [x19, #LK_MADE]
    add x9, x9, x22, lsl #1
    add x9, x9, #4
    str x9, [x19, #LK_MADE]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #192
    ret

// lk_count(row, uint64_t *n) -> 0
.p2align 2
lk_count:
    ldr x9, [x1]
    add x9, x9, #1
    str x9, [x1]
    mov x0, #0
    ret

// int64_t schema_complete(SETUP *setup): makes what is missing. 0: nothing is, or it is more than this does, and nothing was written; 1: it is done, or somebody else has done it, and the
// command begins again; NOT_MINE: the locks can't be had, or the writing failed, perhaps with br's error
//   x19 setup  x20 LK  x21 the answer  [sp, #48] HOLD
#define LC_FRAME (48 + H_SIZE)
FN(schema_complete)
    sub sp, sp, #LC_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x9, #48
1:  add x10, sp, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #LC_FRAME
    b.lo 1b
    bl SYM(setup_no_auto_import)
    cbz x0, 2f
    bl SYM(elsewhere_looks)
    cbnz x0, 8f
    bl SYM(elsewhere_first)         // the issue is another tracker's: `br` doesn't open this one
    cbnz x0, 8f
2:  mov x0, x19                     // once without a lock: whether it can be done at all
    bl lk_build
    cmp x0, #1
    b.ls 8f                         // 0 or 1: LK is an address
    mov x0, x19
    mov x1, #(HOLD_TWO | HOLD_OPENERS_SH)
    add x2, sp, #48
    bl SYM(hold_take)
    cbnz x0, 7f
    mov x9, #HF_NO_TRANSITION
    str x9, [sp, #(48 + H_FLAGS)]
    mov x0, x19                     // and once more, on what is there now
    bl lk_build
    mov x20, x0
    mov x21, x20
    cmp x20, #1
    b.eq 6f                         // somebody else has made it
    mov x21, #NOT_MINE
    b.lo 6f
    ADDR x9, SYM(g_mend_alone)
    mov x10, #1
    str x10, [x9]
    add x0, x20, #LK_PAGER
    mov x1, x19
    add x2, sp, #48
    bl SYM(pager_commit)
    ADDR x9, SYM(g_mend_alone)
    str xzr, [x9]
    cbnz x0, 6f
    mov x21, #1
6:  add x0, sp, #48
    bl SYM(hold_drop)
    cmp x21, #1
    b.ne 7f
    bl SYM(changes_done)            // the database is whole: the command may begin again on it
    mov x0, #1
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #LC_FRAME
    ret
END(schema_complete)

// lk_build(x0 = SETUP *) -> LK *, whose pager holds the database with all that was missing, checked; 1 if nothing is missing; 0 if this can't make it. Writes nothing
//   x19 setup  x20 LK  x21 a line of the master table  x22 its number  x23 the pager  x24 its place in LK_ROOTS  [sp, #64] STR
.p2align 2
lk_build:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x0, #LK_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    str x19, [x20, #LK_SETUP]
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    str x0, [x20, #LK_VIEW]
    ldr x0, [x19, #SU_DB]
    add x1, x20, #LK_DB
    bl SYM(db_open)
    cbnz x0, 1f
    mov x0, #1
    b 10f
1:  ldr w9, [x20, #(LK_DB + DB_USER_VERSION)]   // it was read as far as its schema, and nothing before that was wrong
    cmp w9, #19
    b.ne 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 9f
    add x0, x20, #LK_DB
    mov w1, #1
    ADDR x2, lk_row
    mov x3, x20
    bl SYM(tree_walk)
    cbnz x0, 9f
    add x0, x20, #LK_DB
    add x23, x20, #LK_PAGER
    mov x1, x23
    bl SYM(pager_open)
    cbnz x0, 9f
    mov x0, x20
    bl lk_issues
    cbnz x0, 9f
    bl SYM(newdb_master_table)
    mov x21, x0
    mov x22, #0
2:  add x24, x20, #LK_ROOTS
    add x24, x24, x22, lsl #2
    ldr w9, [x24]
    cbnz w9, 3f
    ldr x0, [x21, #ME_NAME]
    bl lk_is_never
    cbnz x0, 9f
    mov x0, x20
    mov x1, x21
    mov x2, x24
    bl lk_make
    cbnz x0, 9f
3:  add x21, x21, #ME_SIZE
    add x22, x22, #1
    cmp x22, #LK_OWN
    b.lo 2b
    ldr x9, [x20, #LK_MADE]
    cbz x9, 9f
    mov x0, x23
    mov w1, #1
    bl SYM(pager_write)
    cbz x0, 9f
    ldr x10, [x20, #LK_MADE]
    ldr w9, [x0, #40]               // big-endian
    rev w9, w9
    add w9, w9, w10
    rev w9, w9
    str w9, [x0, #40]
    mov x0, x23
    add x1, sp, #64
    bl SYM(newdb_serialize)
    cbnz x0, 9f
    ldr x0, [x19, #SU_DB]           // with all its rows, or another reason why it can't be opened
    ldr x1, [x20, #LK_VIEW]
    add x2, sp, #64
    bl SYM(db_open_image)
    cbnz x0, 9f
    add x9, x20, #LK_CHANGE
    ldr x10, [x20, #LK_VIEW]
    stp x23, x10, [x9, #CHG_PAGER]
    str x19, [x9, #CHG_SETUP]
    ADDR x10, SYM(g_ctx)
    ldp x11, x12, [x10, #CTX_NOW_SEC]
    stp x11, x12, [x9, #CHG_NOW]
    ADDR x10, SYM(g_mend_alone)     // nothing but rows of `metadata`
    mov x11, #1
    str x11, [x10]
    mov x0, x9
    ldr x1, [x20, #LK_VIEW]
    bl SYM(mend_rows)
    ADDR x10, SYM(g_mend_alone)
    str xzr, [x10]
    cbnz x0, 9f
    mov x0, x20
    b 10f
9:  mov x0, #0
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lk_row(const DB_ROW *, LK *): a row of the schema: where the tree of one of br's own begins. 0 or NOT_MINE
//   x19 LK  [sp, #32] how many columns  [sp, #40] DB_VAL[5]
.p2align 2
lk_row:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    ldr x9, [x0, #DR_ROWID]
    str x9, [sp, #160]
    add x1, sp, #40
    mov x2, #5
    add x3, sp, #32
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x9, [sp, #32]
    cmp x9, #5
    b.ne 9f
    ldr x9, [sp, #(40 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x0, x1, [sp, #(40 + 1 * DV_SIZE + DV_PTR)]
    mov x2, #-1
    bl SYM(newdb_own_row)
    cbz x0, 7f                      // somebody else's
    str x0, [sp, #24]
    bl SYM(newdb_master_table)
    ldr x9, [sp, #24]
    sub x9, x9, x0
    mov x10, #ME_SIZE
    udiv x9, x9, x10
    ldr x10, [sp, #(40 + 3 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #(40 + 3 * DV_SIZE + DV_INT)]
    cbz w10, 9f
    add x11, x19, #LK_ROOTS
    add x11, x11, x9, lsl #2
    ldr w12, [x11]
    cbnz w12, 9f                    // twice
    str w10, [x11]
    cbnz x9, 8f                     // the first one is `issues`
    ldr x9, [sp, #(40 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x9, [sp, #160]
    str x9, [x19, #LK_TEXT_ROW]
    ldp x0, x1, [sp, #(40 + 4 * DV_SIZE + DV_PTR)]
    add x2, x19, #LK_TEXT
    bl lk_keep
    b 8f
7:  mov x9, #1
    str x9, [x19, #LK_ALIEN]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// lk_is_never(x0 = a name) -> 1 if it is one of lk_never
.p2align 2
lk_is_never:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    bl SYM(c_length)
    mov x20, x0
    ADDR x21, lk_never
1:  ldrb w9, [x21], #1
    mov x0, #0
    cbz w9, 9f
    cmp x9, x20
    b.ne 2f
    str x9, [sp, #40]
    mov x0, x21
    mov x1, x19
    mov x2, x20
    bl SYM(k_equal)
    ldr x9, [sp, #40]
    cbnz x0, 9f
2:  add x21, x21, x9
    b 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lk_make(x0 = LK *, x1 = a line of the master table, x2 = its place in LK_ROOTS) -> 0 or NOT_MINE: the tree, its rows if it is an index of a table that is there, and its row in the schema
//   x19 LK  x20 the line  x21 its place  x22 the pager  x23 the new root  x24 the root of its table, 0 if that is new, too
//   [sp, #64] LF_*  [sp, #112] DB_VAL[5]  [sp, #232] STR  [sp, #248] a row number
.p2align 2
lk_make:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x22, x19, #LK_PAGER
    mov x0, x22
    bl SYM(pager_new)
    cbz w0, 9f
    mov w23, w0
    mov x0, x22
    mov w1, w23
    bl SYM(pager_write)
    cbz x0, 9f
    ldr x9, [x22, #PG_PAGE_SIZE]
1:  sub x9, x9, #16                 // it may have been another tree's
    add x10, x0, x9
    stp xzr, xzr, [x10]
    cbnz x9, 1b
    ldr x9, [x20, #ME_KIND]
    mov w10, #0x0d
    mov w11, #0x0a
    cmp x9, #0
    csel w10, w10, w11, eq
    strb w10, [x0]
    ldr x9, [x22, #PG_USABLE]       // 65536 is written as 0
    lsr w10, w9, #8
    strb w10, [x0, #5]
    strb w9, [x0, #6]
    ldr x9, [x20, #ME_SQL]
    cbz x9, 2f                      // one that comes with its table
    ldr x9, [x19, #LK_MADE]
    add x9, x9, #1
    str x9, [x19, #LK_MADE]
2:  ldr x9, [x20, #ME_KIND]
    cbz x9, 5f
    ldr x0, [x20, #ME_TBL]
    bl SYM(c_length)
    mov x1, x0
    ldr x0, [x20, #ME_TBL]
    mov x2, #0
    bl SYM(newdb_own_row)
    cbz x0, 9f
    str x0, [sp, #248]
    bl SYM(newdb_master_table)
    ldr x9, [sp, #248]
    sub x9, x9, x0
    mov x10, #ME_SIZE
    udiv x9, x9, x10
    add x10, x19, #LK_ROOTS
    ldr w24, [x10, x9, lsl #2]
    tbnz w24, #31, 5f               // new, and without rows
    cbz w24, 9f
    ldr x10, [x20, #ME_SQL]
    cbz x10, 9f                     // the table is there and its own index isn't
    mov x11, #LK_ISSUES
    cmp x9, #0                      // the first line is `issues`
    csel x11, x11, xzr, eq
    str x11, [sp, #(64 + LF_LEAST)]
    str xzr, [sp, #(64 + LF_LK)]
    cbz x11, 21f
    ldr x12, [x19, #LK_ANEW]
    cbz x12, 21f
    str x19, [sp, #(64 + LF_LK)]
21:
    ldr x0, [x20, #ME_NAME]
    bl SYM(doc_index_spec)
    cbz x0, 9f
    str x0, [sp, #(64 + LF_SPEC)]
    str x22, [sp, #(64 + LF_PAGER)]
    str x23, [sp, #(64 + LF_ROOT)]
    ldr x0, [x20, #ME_NAME]
    bl SYM(c_length)
    mov x9, #lk_unique_len
    cmp x0, x9
    mov x0, #0
    b.ne 3f
    ldr x0, [x20, #ME_NAME]
    ADDR x1, lk_unique
    mov x2, #lk_unique_len
    bl SYM(k_equal)
3:  str x0, [sp, #(64 + LF_UNIQUE)]
    add x0, x19, #LK_DB
    mov w1, w24
    ADDR x2, lk_fill_row
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
5:  add x9, sp, #112                // its row: type, name, table, root, text
    mov x10, #0
6:  add x11, x9, x10
    str xzr, [x11]
    add x10, x10, #8
    cmp x10, #(5 * DV_SIZE)
    b.lo 6b
    mov x10, #DB_VAL_TEXT
    str x10, [sp, #(112 + 0 * DV_SIZE + DV_TYPE)]
    str x10, [sp, #(112 + 1 * DV_SIZE + DV_TYPE)]
    str x10, [sp, #(112 + 2 * DV_SIZE + DV_TYPE)]
    ADDR x11, lk_table
    ADDR x12, lk_index
    ldr x9, [x20, #ME_KIND]
    cmp x9, #0
    csel x11, x11, x12, eq
    mov x12, #5                     // both have five letters
    stp x11, x12, [sp, #(112 + 0 * DV_SIZE + DV_PTR)]
    ldr x0, [x20, #ME_NAME]
    bl SYM(c_length)
    mov x1, x0
    ldr x0, [x20, #ME_NAME]
    stp x0, x1, [sp, #(112 + 1 * DV_SIZE + DV_PTR)]
    ldr x0, [x20, #ME_TBL]
    bl SYM(c_length)
    mov x1, x0
    ldr x0, [x20, #ME_TBL]
    stp x0, x1, [sp, #(112 + 2 * DV_SIZE + DV_PTR)]
    mov x10, #DB_VAL_INT
    str x10, [sp, #(112 + 3 * DV_SIZE + DV_TYPE)]
    str x23, [sp, #(112 + 3 * DV_SIZE + DV_INT)]
    ldr x0, [x20, #ME_SQL]
    cbz x0, 7f
    bl SYM(c_length)
    mov x1, x0
    ldr x0, [x20, #ME_SQL]
    stp x0, x1, [sp, #(112 + 4 * DV_SIZE + DV_PTR)]
    mov x10, #DB_VAL_TEXT
    str x10, [sp, #(112 + 4 * DV_SIZE + DV_TYPE)]
7:  add x0, sp, #112
    mov x1, #5
    add x2, sp, #232
    bl SYM(record_make)
    mov x0, x22
    mov w1, #1
    add x2, sp, #248
    bl SYM(table_last)
    cbnz x0, 9f
    mov x0, x22
    mov w1, #1
    ldr x2, [sp, #248]
    add x2, x2, #1
    add x3, sp, #232
    bl SYM(table_put)
    tbnz x0, #63, 9f
    mov w9, #1                      // a new one: whoever is an index of it has no rows to take
    orr w9, w23, w9, lsl #31
    str w9, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// lk_fill_row(const DB_ROW *, LF_*): a row of the table of a new index. 0 or NOT_MINE
//   x19 LF_*  x20 row  x21 spec  x22 the columns that it has  x23 which of the key  x24 how many the key has
//   [sp, #64] how many  [sp, #72] STR  [sp, #88] DB_VAL[8] the key  [sp, #280] DB_VAL[40]
#define LR_KEY   88
#define LR_VALS  280
#define LR_NEW   (LR_VALS + LR_MOST * DV_SIZE)
#define LR_FRAME (((LR_NEW + LR_MOST * DV_SIZE) + 15) & ~15)
.p2align 2
lk_fill_row:
    sub sp, sp, #LR_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x1
    mov x20, x0
    ldr x21, [x19, #LF_SPEC]
    add x1, sp, #LR_VALS
    mov x2, #LR_MOST
    add x3, sp, #64
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x22, [sp, #64]
    cmp x22, #LR_MOST
    b.hi 9f
    ldr x0, [x19, #LF_LK]
    cbz x0, 5f
    add x1, sp, #LR_VALS            // as the row will be
    mov x2, x22
    add x3, sp, #LR_NEW
    bl lk_arrange
    cbnz x0, 9f
    mov x22, #LK_ISSUES
    mov x9, #0
    add x10, sp, #LR_VALS
    add x11, sp, #LR_NEW
4:  ldr x12, [x11, x9]
    str x12, [x10, x9]
    add x9, x9, #8
    cmp x9, #(LK_ISSUES * DV_SIZE)
    b.lo 4b
5:  ldr x9, [x19, #LF_LEAST]
    cmp x22, x9
    b.lo 9f                         // SQLite puts the column's usual value there
    ldrb w0, [x21, #SPEC_TAKES]
    add x1, sp, #LR_VALS
    mov x2, x22
    ldrb w3, [x21, #SPEC_COLS]
    bl SYM(doc_index_takes)
    cbz x0, 8f
    ldr x9, [x19, #LF_UNIQUE]
    cbnz x9, 9f
    ldrb w24, [x21, #SPEC_NCOLS]
    mov x23, #0
1:  mov x9, #DV_SIZE
    add x10, sp, #LR_KEY
    madd x10, x23, x9, x10
    cmp x23, x24
    b.hs 3f
    add x11, x21, #SPEC_COLS
    ldrb w11, [x11, x23]
    cmp w11, #SPEC_ROWID
    b.eq 3f
    cmp x11, x22
    b.hs 9f
    add x12, sp, #LR_VALS
    madd x12, x11, x9, x12
    ldp x13, x14, [x12]
    stp x13, x14, [x10]
    ldr x13, [x12, #DV_LEN]
    str x13, [x10, #DV_LEN]
2:  add x23, x23, #1
    b 1b
3:  mov x11, #DB_VAL_INT            // the row's number, in the place of such a column, and behind them all
    ldr x12, [x20, #DR_ROWID]
    stp x11, x12, [x10]
    str xzr, [x10, #DV_LEN]
    cmp x23, x24
    b.lo 2b
    add x0, sp, #LR_KEY
    add x1, x24, #1
    add x2, sp, #72
    bl SYM(record_make)
    ldr x0, [x19, #LF_PAGER]
    ldr w1, [x19, #LF_ROOT]
    add x2, sp, #72
    bl SYM(index_put)
    tbnz x0, #63, 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #LR_FRAME
    ret
