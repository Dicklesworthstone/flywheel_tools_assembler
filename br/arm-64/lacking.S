// lacking.S (arm64): a database of this schema that lacks a table or an index. Whatever command opens it, `br` makes what is missing (storage/schema.rs, apply_schema): a table without
// rows, an index of the rows that its table has, and the schema's number goes up by one for each of them. Then it goes on.
// If the columns of `issues` aren't br's, in br's order, it makes that table again with its indexes: the rows keep their numbers and what they have in br's columns, and other columns go.
// Not here: another table that lacks a column, and the table `metadata` and the indexes of the two key tables, where `br` does more than that.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "page.h"
#include "line.h"

#define LK_OWN      73                  // rows of the schema that `br` makes (newdb_master_table)
#define LK_ISSUES   39                  // columns of `issues`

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
#define LK_RESTROWS (LK_ROOTS + 4 * (LK_OWN + 1))       // int64_t each: its row in the schema
#define LK_TEXT     (LK_RESTROWS + 8 * LK_OWN)  // STR: the text of `issues`
#define LK_OTHERS   (LK_TEXT + 16)      // how many rows of the schema aren't of br's own objects
#define LK_ODD      (LK_OTHERS + 8)     // 1: `issues` has other columns
#define LK_OLD      (LK_ODD + 8)        // the root of that table as it is
#define LK_MAP      (LK_OLD + 8)        // u8 each: the place of each of br's columns in it, or LK_NOWHERE
#define LK_SIZE     (LK_MAP + 48)
#define LK_NOWHERE  255

// a line of lk_columns
#define LKK_TEXT    0
#define LKK_INT     1
#define LKK_DATE    2
#define LKD_NULL    0
#define LKD_EMPTY   1
#define LKD_ZERO    2
#define LKD_NONE    3                   // no row can do without it

#define LF_PAGER    0                   // what lk_fill_row gets
#define LF_ROOT     8
#define LF_SPEC     16
#define LF_LEAST    24                  // columns that each row has to have
#define LF_UNIQUE   32                  // 1: no two rows may be the same there, which nobody checks here
#define LF_ODD      40                  // LK * if the rows are those of an `issues` with other columns, else 0
#define LF_SIZE     48

#define LR_KEY   88
#define LR_VALS  280
#define LR_MOST  40

// columns of `issues`
#define LC_TITLE     2
#define LC_STATUS    7
#define LC_PRIORITY  8
#define LC_CLOSED_AT 16
#define LC_LEVEL     28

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
lk_again:                               // the text of `issues` as br makes that table again (storage/schema.rs, rebuild_issues_table)
    .ascii "CREATE TABLE issues ("
    .ascii "id TEXT PRIMARY KEY, "
    .ascii "content_hash TEXT, "
    .ascii "title TEXT NOT NULL CHECK(length(title) <= 500), "
    .ascii "description TEXT NOT NULL DEFAULT '', "
    .ascii "design TEXT NOT NULL DEFAULT '', "
    .ascii "acceptance_criteria TEXT NOT NULL DEFAULT '', "
    .ascii "notes TEXT NOT NULL DEFAULT '', "
    .ascii "status TEXT NOT NULL DEFAULT 'open', "
    .ascii "priority INTEGER NOT NULL DEFAULT 2 CHECK(priority >= 0 AND priority <= 4), "
    .ascii "issue_type TEXT NOT NULL DEFAULT 'task', "
    .ascii "assignee TEXT, "
    .ascii "owner TEXT DEFAULT '', "
    .ascii "estimated_minutes INTEGER, "
    .ascii "created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, "
    .ascii "created_by TEXT DEFAULT '', "
    .ascii "updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, "
    .ascii "closed_at DATETIME, "
    .ascii "close_reason TEXT DEFAULT '', "
    .ascii "closed_by_session TEXT DEFAULT '', "
    .ascii "due_at DATETIME, "
    .ascii "defer_until DATETIME, "
    .ascii "external_ref TEXT, "
    .ascii "source_system TEXT DEFAULT '', "
    .ascii "source_repo TEXT NOT NULL DEFAULT '.', "
    .ascii "deleted_at DATETIME, "
    .ascii "deleted_by TEXT DEFAULT '', "
    .ascii "delete_reason TEXT DEFAULT '', "
    .ascii "original_type TEXT DEFAULT '', "
    .ascii "compaction_level INTEGER DEFAULT 0, "
    .ascii "compacted_at DATETIME, "
    .ascii "compacted_at_commit TEXT, "
    .ascii "original_size INTEGER, "
    .ascii "sender TEXT DEFAULT '', "
    .ascii "ephemeral INTEGER NOT NULL DEFAULT 0, "
    .ascii "pinned INTEGER NOT NULL DEFAULT 0, "
    .ascii "is_template INTEGER NOT NULL DEFAULT 0, "
    .ascii "source_repo_path TEXT, "
    .ascii "agent_context TEXT, "
    .ascii "prerequisites TEXT NOT NULL DEFAULT '', "
    .ascii "CHECK ((status = 'closed' AND closed_at IS NOT NULL) OR (status = 'tombstone') OR (status NOT IN ('closed', 'tombstone') AND closed_at IS NULL)))"
.equ lk_again_len, . - lk_again
lk_columns:                             // of each of them: what its values are, what stands where the table had no such column, and whether it has to have one
    .byte LKK_TEXT, LKD_NONE, 1                 // id
    .byte LKK_TEXT, LKD_NULL, 0                 // content_hash
    .byte LKK_TEXT, LKD_NONE, 1                 // title
    .byte LKK_TEXT, LKD_EMPTY, 1                // description
    .byte LKK_TEXT, LKD_EMPTY, 1                // design
    .byte LKK_TEXT, LKD_EMPTY, 1                // acceptance_criteria
    .byte LKK_TEXT, LKD_EMPTY, 1                // notes
    .byte LKK_TEXT, LKD_NONE, 1                 // status
    .byte LKK_INT, LKD_NONE, 1                  // priority
    .byte LKK_TEXT, LKD_NONE, 1                 // issue_type
    .byte LKK_TEXT, LKD_NULL, 0                 // assignee
    .byte LKK_TEXT, LKD_EMPTY, 0                // owner
    .byte LKK_INT, LKD_NULL, 0                  // estimated_minutes
    .byte LKK_DATE, LKD_NONE, 1                 // created_at
    .byte LKK_TEXT, LKD_EMPTY, 0                // created_by
    .byte LKK_DATE, LKD_NONE, 1                 // updated_at
    .byte LKK_DATE, LKD_NULL, 0                 // closed_at
    .byte LKK_TEXT, LKD_EMPTY, 0                // close_reason
    .byte LKK_TEXT, LKD_EMPTY, 0                // closed_by_session
    .byte LKK_DATE, LKD_NULL, 0                 // due_at
    .byte LKK_DATE, LKD_NULL, 0                 // defer_until
    .byte LKK_TEXT, LKD_NULL, 0                 // external_ref
    .byte LKK_TEXT, LKD_EMPTY, 0                // source_system
    .byte LKK_TEXT, LKD_NONE, 1                 // source_repo
    .byte LKK_DATE, LKD_NULL, 0                 // deleted_at
    .byte LKK_TEXT, LKD_EMPTY, 0                // deleted_by
    .byte LKK_TEXT, LKD_EMPTY, 0                // delete_reason
    .byte LKK_TEXT, LKD_EMPTY, 0                // original_type
    .byte LKK_INT, LKD_ZERO, 0                  // compaction_level
    .byte LKK_DATE, LKD_NULL, 0                 // compacted_at
    .byte LKK_TEXT, LKD_NULL, 0                 // compacted_at_commit
    .byte LKK_INT, LKD_NULL, 0                  // original_size
    .byte LKK_TEXT, LKD_EMPTY, 0                // sender
    .byte LKK_INT, LKD_ZERO, 1                  // ephemeral
    .byte LKK_INT, LKD_ZERO, 1                  // pinned
    .byte LKK_INT, LKD_ZERO, 1                  // is_template
    .byte LKK_TEXT, LKD_NULL, 0                 // source_repo_path
    .byte LKK_TEXT, LKD_NULL, 0                 // agent_context
    .byte LKK_TEXT, LKD_EMPTY, 1                // prerequisites
TEXT_LIT lk_unique, "idx_issues_external_ref_unique"
TEXT_LIT lk_issues, "issues"
TEXT_LIT lk_generated, "generated"
TEXT_LIT lk_closed, "closed"
TEXT_LIT lk_tombstone, "tombstone"
TEXT_LIT lk_table,  "table"
TEXT_LIT lk_index,  "index"
.p2align 3
TEXT

// uint64_t schema_short(const DB *db): 1 if this database's schema has fewer rows than `br` makes, or an `issues` whose columns aren't br's, else 0. db needs no more than its pages
//   x19 LK  [sp, #32] how many rows, and STR: the text of `issues` if it isn't the one that br begins with
FN(schema_short)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    stp xzr, xzr, [sp, #32]
    str xzr, [sp, #48]
    ldr x9, [x0, #DB_PAGE_COUNT]
    cbz x9, 8f
    mov w1, #1
    ADDR x2, lk_count
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #LK_OWN
    b.lo 7f
    ldr x9, [sp, #48]
    cbz x9, 8f
    mov x0, #LK_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ldp x9, x10, [sp, #40]
    add x11, x19, #LK_TEXT
    stp x9, x10, [x11]
    bl lk_odd
    cmp x0, #1
    cset x0, eq
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(schema_short)

// lk_count(const DB_ROW *, {how many, STR} *) -> 0
//   x19 the numbers  [sp, #24] how many columns  [sp, #32] DB_VAL[5]
.p2align 2
lk_count:
    ldr x9, [x1]
    add x9, x9, #1
    str x9, [x1]
    cmp x9, #1                      // `issues` is the first one, but where it was made again
    b.eq 1f
    ldr x10, [x1, #16]
    cbnz x10, 8f
    ldr x10, [x0, #DR_LEN]
    cmp x10, #1000                  // and its text is longer than any other
    b.hi 1f
8:  mov x0, #0
    ret
1:  stp x29, x30, [sp, #-160]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    add x1, sp, #32
    mov x2, #5
    add x3, sp, #24
    bl SYM(record_decode)
    cbnz x0, 7f
    ldr x9, [sp, #24]
    cmp x9, #5
    b.ne 7f
    ldr x9, [sp, #(32 + 1 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x0, x1, [sp, #(32 + 1 * DV_SIZE + DV_PTR)]
    ADDR x2, lk_issues
    mov x3, #lk_issues_len
    bl lk_same_name
    cmp x0, #1
    b.ne 7f
    ldr x9, [sp, #(32 + 4 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    bl SYM(newdb_issues_text)
    ldp x1, x10, [x0]
    ldp x0, x2, [sp, #(32 + 4 * DV_SIZE + DV_PTR)]
    cmp x10, x2
    b.ne 2f
    bl SYM(k_equal)
    cbnz x0, 7f
2:  ldp x0, x2, [sp, #(32 + 4 * DV_SIZE + DV_PTR)]
    mov x9, #lk_again_len           // or one that was made again
    cmp x2, x9
    b.ne 21f
    ADDR x1, lk_again
    bl SYM(k_equal)
    cbnz x0, 7f
21: ldr x0, [sp, #(32 + 4 * DV_SIZE + DV_LEN)]
    add x0, x0, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #(32 + 4 * DV_SIZE + DV_PTR)]
    stp x0, x10, [x19, #8]
3:  cbz x10, 7f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    b 3b
7:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// lk_odd(x0 = LK *, which has seen the schema) -> 0: the columns of `issues` are br's, or there is no such table; 1: they aren't, and LK_MAP says where each of br's is;
// NOT_MINE: this can't tell, or `br` couldn't make the table again
//   x19 LK  x20 the table's columns  x21 how many  x22 br's columns  x23 which of them  x24 which of the table's  [sp, #64] uint64_t[3]  [sp, #88] are all in their places
.p2align 2
lk_odd:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x9, x19, #LK_TEXT
    ldp x0, x1, [x9]
    cbz x1, 7f
1:  sub x1, x1, #1                  // behind its last bracket there may be more, WITHOUT ROWID for one
    cbz x1, 9f
    ldrb w9, [x0, x1]
    cmp w9, #' '
    b.ls 1b
    cmp w9, #')'
    b.ne 9f
    add x1, x1, #1
    add x2, sp, #64
    bl SYM(ddl_columns)
    cbnz x0, 9f
    ldp x20, x21, [sp, #64]
    ADDR x0, lk_again
    mov x1, #lk_again_len
    add x2, sp, #64
    bl SYM(ddl_columns)
    cbnz x0, 9f
    ldp x22, x9, [sp, #64]
    cmp x9, #LK_ISSUES
    b.ne 9f
    cmp x21, #LR_MOST
    b.hi 9f
    cmp x21, #LK_ISSUES
    cset x9, eq
    str x9, [sp, #88]
    mov x23, #0
2:  mov x24, #0                     // where is this one
3:  cmp x24, x21
    b.hs 5f
    mov x9, #24
    madd x10, x24, x9, x20
    madd x11, x23, x9, x22
    ldp x0, x1, [x10]
    ldp x2, x3, [x11]
    bl lk_same_name
    cmp x0, #1
    b.hi 9f                         // but for its capitals: for SQLite it is the same one, and for br's list it isn't
    b.eq 6f
    add x24, x24, #1
    b 3b
5:  mov x24, #LK_NOWHERE
    ADDR x9, lk_columns
    add x10, x23, x23, lsl #1
    add x9, x9, x10
    ldrb w9, [x9, #1]
    cmp w9, #LKD_NONE
    b.eq 9f                         // `br` ends with an error then, if there is a row
6:  add x9, x19, #LK_MAP
    strb w24, [x9, x23]
    cmp x24, x23
    b.eq 61f
    str xzr, [sp, #88]
61: add x23, x23, #1
    cmp x23, #LK_ISSUES
    b.lo 2b
    ldr x9, [sp, #88]
    cbnz x9, 7f
    mov x0, x19
    bl lk_plain_text
    cbz x0, 9f
    ldr x9, [x19, #LK_OTHERS]       // an index of somebody's would have to be made again, and a view may want a column that goes
    cbnz x9, 9f
    mov x9, #1
    str x9, [x19, #LK_ODD]
    mov x0, #1
    b 10f
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// lk_same_name(p, n, q, m) -> 1 the same bytes, 2 the same but for capitals, 0 another
.p2align 2
lk_same_name:
    cmp x1, x3
    b.ne 8f
    mov x4, #1
1:  cbz x1, 9f
    sub x1, x1, #1
    ldrb w9, [x0, x1]
    ldrb w10, [x2, x1]
    cmp w9, w10
    b.eq 1b
    mov x4, #2
    orr w9, w9, #0x20
    orr w10, w10, #0x20
    cmp w9, w10
    b.ne 8f
    sub w9, w9, #'a'
    cmp w9, #26
    b.lo 1b
8:  mov x4, #0
9:  mov x0, x4
    ret

// lk_plain_text(x0 = LK *) -> 1 if no column of `issues` is a computed one, as far as its text tells, else 0
//   x19 the text  x20 what is left of it
.p2align 2
lk_plain_text:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    add x9, x0, #LK_TEXT
    ldp x19, x20, [x9]
1:  mov x9, #lk_generated_len
    cmp x20, x9
    b.lo 7f
    mov x0, x19
    mov x1, #lk_generated_len
    ADDR x2, lk_generated
    mov x3, #lk_generated_len
    bl lk_same_name
    cbnz x0, 8f
    ldrb w9, [x19]                  // AS (..)
    ldrb w10, [x19, #1]
    orr w9, w9, #0x20
    orr w10, w10, #0x20
    cmp w9, #'a'
    b.ne 3f
    cmp w10, #'s'
    b.ne 3f
    mov x9, #2
2:  cmp x9, x20
    b.hs 3f
    ldrb w10, [x19, x9]
    add x9, x9, #1
    cmp w10, #' '
    b.ls 2b
    cmp w10, #'('
    b.eq 8f
3:  add x19, x19, #1
    sub x20, x20, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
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

// PAGER *schema_completed(const SETUP *setup, DB **view): the same in memory, for a command that goes on changing the database and writes it itself. 0: nothing is missing, or this can't make it
FN(schema_completed)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    bl lk_build
    cmp x0, #1
    b.ls 8f                         // 0 or 1: LK is an address
    ldr x9, [x0, #LK_VIEW]
    str x9, [x19]
    add x0, x0, #LK_PAGER
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(schema_completed)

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
    ldr w1, [x20, #LK_ROOTS]        // `issues` is the first line
    cbz w1, 13f
    add x0, x20, #LK_DB
    ADDR x2, lk_level
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 9f
13:
    add x0, x20, #LK_DB
    add x23, x20, #LK_PAGER
    mov x1, x23
    bl SYM(pager_open)
    cbnz x0, 9f
    mov x0, x20
    bl lk_odd
    cmp x0, #1
    b.hi 9f
    b.lo 11f
    mov x0, x20
    bl lk_clear
    cbnz x0, 9f
11: bl SYM(newdb_master_table)
    mov x21, x0
    mov x22, #0
2:  add x24, x20, #LK_ROOTS
    add x24, x24, x22, lsl #2
    ldr w9, [x24]
    cbnz w9, 3f
    ldr x9, [x20, #LK_ODD]
    cmp x9, #0
    ccmp x22, #0, #0, ne
    b.eq 12f                        // it is the first line
    ldr x0, [x21, #ME_NAME]
    bl lk_is_never
    cbnz x0, 9f
12: mov x0, x20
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

// lk_level(const DB_ROW *): a row of `issues`. Where compaction_level is NULL, br makes it 0 here, and this doesn't. 0 or NOT_MINE
//   [sp, #16] DB_VAL
.p2align 2
lk_level:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    mov x1, #28
    add x2, sp, #16
    bl SYM(record_column)
    cbnz x0, 1f
    ldr x9, [sp, #(16 + DV_TYPE)]
    cbnz x9, 2f
1:  mov x0, #NOT_MINE
2:  ldp x29, x30, [sp], #48
    ret

// lk_row(const DB_ROW *, LK *): a row of the schema: where the tree of one of br's own begins, and its number. 0 or NOT_MINE
//   x19 LK  x20 which of br's own  [sp, #32] how many columns  [sp, #40] DB_VAL[5]  [sp, #160] its number
.p2align 2
lk_row:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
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
    mov x20, x0
    bl SYM(newdb_master_table)
    sub x9, x20, x0
    mov x10, #ME_SIZE
    udiv x20, x9, x10
    ldr x10, [sp, #(40 + 3 * DV_SIZE + DV_TYPE)]
    cmp x10, #DB_VAL_INT
    b.ne 9f
    ldr x10, [sp, #(40 + 3 * DV_SIZE + DV_INT)]
    cbz w10, 9f
    add x11, x19, #LK_ROOTS
    add x11, x11, x20, lsl #2
    ldr w12, [x11]
    cbnz w12, 9f                    // twice
    str w10, [x11]
    add x11, x19, #LK_RESTROWS
    ldr x10, [sp, #160]
    str x10, [x11, x20, lsl #3]
    cbnz x20, 8f
    ldr x9, [sp, #(40 + 4 * DV_SIZE + DV_TYPE)]     // `issues`: its text
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldr x0, [sp, #(40 + 4 * DV_SIZE + DV_LEN)]
    add x0, x0, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #(40 + 4 * DV_SIZE + DV_PTR)]
    add x11, x19, #LK_TEXT
    stp x0, x10, [x11]
1:  cbz x10, 8f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    strb w11, [x0, x10]
    b 1b
7:  ldr x9, [x19, #LK_OTHERS]
    add x9, x9, #1
    str x9, [x19, #LK_OTHERS]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// lk_clear(x0 = LK *) -> 0 or NOT_MINE: takes `issues` and its indexes away: their pages are free then, and their rows in the schema gone
//   x19 LK  x20 a line of the master table  x21 its number  x22 a bit for each of its pages  x23 page  x24 how many there are
.p2align 2
lk_clear:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    add x9, x19, #LK_ROOTS
    ldr w9, [x9]
    str x9, [x19, #LK_OLD]
    bl SYM(newdb_master_table)
    mov x20, x0
    mov x21, #0
    add x9, x19, #LK_DB
    ldr x24, [x9, #DB_PAGE_COUNT]
1:  ldr x0, [x20, #ME_TBL]
    bl SYM(c_length)
    mov x1, x0
    ldr x0, [x20, #ME_TBL]
    ADDR x2, lk_issues
    mov x3, #lk_issues_len
    bl lk_same_name
    cmp x0, #1
    b.ne 5f
    add x9, x19, #LK_ROOTS
    ldr w1, [x9, x21, lsl #2]
    cbz w1, 4f
    add x0, x19, #LK_DB
    bl SYM(pages_of_tree)
    cbz x0, 9f
    mov x22, x0
    mov x23, #2
2:  cmp x23, x24
    b.hi 3f
    lsr x9, x23, #3
    ldrb w9, [x22, x9]
    and w10, w23, #7
    lsr w9, w9, w10
    tbz w9, #0, 21f
    add x0, x19, #LK_PAGER
    mov w1, w23
    bl SYM(pager_free)
21: add x23, x23, #1
    b 2b
3:  add x0, x19, #LK_PAGER
    mov w1, #1
    add x9, x19, #LK_RESTROWS
    ldr x2, [x9, x21, lsl #3]
    bl SYM(table_drop)
    cbnz x0, 9f
    add x9, x19, #LK_ROOTS
    str wzr, [x9, x21, lsl #2]
    ldr x9, [x20, #ME_KIND]
    ldr x10, [x20, #ME_SQL]
    cmp x9, #0
    ccmp x10, #0, #4, ne
    b.eq 5f                         // it goes with its table
    ldr x9, [x19, #LK_MADE]         // a DROP INDEX
    add x9, x9, #1
    str x9, [x19, #LK_MADE]
    b 5f
4:  ldr x9, [x20, #ME_SQL]          // nobody knows then whether an id is there twice
    cbz x9, 9f
5:  add x20, x20, #ME_SIZE
    add x21, x21, #1
    cmp x21, #LK_OWN
    b.lo 1b
    ldr x9, [x19, #LK_MADE]         // and a table for the time between that comes and goes, and the old one
    add x9, x9, #3
    str x9, [x19, #LK_MADE]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// lk_issue(x0 = LK *, x1 = const DB_ROW *, x2 = DB_VAL[LK_ISSUES] *) -> 0 and the values of a row of the old `issues` in br's columns; NOT_MINE: br's table doesn't take it, or SQLite would
// store it in another form there
//   x19 LK  x20 the values  x21 which  x22 how many the row has  x23 a line of lk_columns  x24 one of the values
//   [sp, #64] how many  [sp, #80] DB_VAL[LR_MOST]
#define LI_FRAME (80 + LR_MOST * DV_SIZE)
.p2align 2
lk_issue:
    sub sp, sp, #LI_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x2
    mov x0, x1
    add x1, sp, #80
    mov x2, #LR_MOST
    add x3, sp, #64
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x22, [sp, #64]
    cmp x22, #LR_MOST
    b.hi 9f
    ADDR x23, lk_columns
    mov x24, x20
    mov x21, #0
1:  add x9, x19, #LK_MAP
    ldrb w9, [x9, x21]
    cmp w9, #LK_NOWHERE
    b.eq 2f
    cmp x9, x22
    b.hs 9f                         // SQLite puts the column's usual value there, which the old text says
    mov x10, #DV_SIZE
    add x11, sp, #80
    madd x10, x9, x10, x11
    ldp x11, x12, [x10]
    stp x11, x12, [x24]
    ldr x11, [x10, #DV_LEN]
    str x11, [x24, #DV_LEN]
    b 4f
2:  stp xzr, xzr, [x24]
    str xzr, [x24, #DV_LEN]
    ldrb w9, [x23, #1]
    cmp w9, #LKD_NULL
    b.eq 4f
    cmp w9, #LKD_ZERO
    b.eq 3f
    mov x9, #DB_VAL_TEXT
    ADDR x10, lk_issues             // none of its bytes counts
    stp x9, x10, [x24]
    b 4f
3:  mov x9, #DB_VAL_INT
    str x9, [x24]
4:  ldr x9, [x24, #DV_TYPE]
    cbnz x9, 5f
    cmp x21, #LC_LEVEL              // `br` puts a 0 there behind it
    b.eq 41f
    ldrb w9, [x23, #2]
    cbnz w9, 9f
    b 8f
41: mov x9, #DB_VAL_INT
    stp x9, xzr, [x24]
    b 8f
5:  ldrb w10, [x23]
    cmp w10, #LKK_INT
    b.eq 7f
    cmp x9, #DB_VAL_TEXT
    b.eq 6f
    cmp w10, #LKK_DATE
    b.ne 9f
7:  cmp x9, #DB_VAL_INT
    b.ne 9f
    b 8f
6:  cmp w10, #LKK_DATE              // a number in a text would be stored as the number
    b.ne 8f
    ldp x10, x11, [x24, #DV_PTR]
    cbz x11, 8f
    cmp x11, #10
    b.lo 9f
    ldrb w9, [x10, #4]
    cmp w9, #'-'
    b.ne 9f
    ldrb w9, [x10, #7]
    cmp w9, #'-'
    b.ne 9f
8:  add x24, x24, #DV_SIZE
    add x23, x23, #3
    add x21, x21, #1
    cmp x21, #LK_ISSUES
    b.lo 1b
    ldr x9, [x20, #(LC_PRIORITY * DV_SIZE + DV_INT)]        // the table's CHECKs
    cmp x9, #4
    b.hi 9f
    ldp x0, x1, [x20, #(LC_TITLE * DV_SIZE + DV_PTR)]
    mov x2, #0
12: cbz x1, 13f
    sub x1, x1, #1
    ldrb w9, [x0, x1]
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 12b
    add x2, x2, #1
    b 12b
13: cmp x2, #500
    b.hi 9f
    ldp x0, x1, [x20, #(LC_STATUS * DV_SIZE + DV_PTR)]
    ADDR x2, lk_tombstone
    mov x3, #lk_tombstone_len
    bl lk_same_name
    cmp x0, #1
    b.eq 14f
    ldp x0, x1, [x20, #(LC_STATUS * DV_SIZE + DV_PTR)]
    ADDR x2, lk_closed
    mov x3, #lk_closed_len
    bl lk_same_name
    cmp x0, #1
    cset x10, eq
    add x9, x20, #(LC_CLOSED_AT * DV_SIZE)
    ldr x9, [x9]
    cmp x9, #0
    cset x9, ne
    cmp x9, x10
    b.ne 9f
14: mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #LI_FRAME
    ret

// lk_copy_row(const DB_ROW *, LF_*): a row of the old `issues` goes into the new one, with its number. 0 or NOT_MINE
//   x19 LF_*  x20 row  [sp, #32] STR  [sp, #48] DB_VAL[LK_ISSUES]
#define LP_FRAME ((48 + LK_ISSUES * DV_SIZE + 15) & ~15)
.p2align 2
lk_copy_row:
    sub sp, sp, #LP_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x1
    mov x20, x0
    ldr x0, [x19, #LF_ODD]
    mov x1, x20
    add x2, sp, #48
    bl lk_issue
    cbnz x0, 9f
    add x0, sp, #48
    mov x1, #LK_ISSUES
    add x2, sp, #32
    bl SYM(record_make)
    ldr x0, [x19, #LF_PAGER]
    ldr w1, [x19, #LF_ROOT]
    ldr x2, [x20, #DR_ROWID]
    add x3, sp, #32
    bl SYM(table_put)
    tbnz x0, #63, 9f
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #LP_FRAME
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
2:  str xzr, [sp, #(64 + LF_ODD)]
    ldr x9, [x20, #ME_KIND]
    cbnz x9, 21f
    ldr x9, [x19, #LK_ODD]
    cbz x9, 5f
    add x10, x19, #LK_ROOTS
    cmp x10, x21
    b.ne 5f
    str x22, [sp, #(64 + LF_PAGER)] // `issues`, with its rows
    str x23, [sp, #(64 + LF_ROOT)]
    str x19, [sp, #(64 + LF_ODD)]
    add x0, x19, #LK_DB
    ldr x1, [x19, #LK_OLD]
    ADDR x2, lk_copy_row
    add x3, sp, #64
    bl SYM(tree_walk)
    cbnz x0, 9f
    b 5f
21: ldr x0, [x20, #ME_TBL]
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
    cbnz x9, 22f                    // the first line is `issues`
    ldr x10, [x19, #LK_ODD]
    cbz x10, 22f
    str x19, [sp, #(64 + LF_ODD)]
    ldr x24, [x19, #LK_OLD]
    b 23f
22: ldr x10, [x20, #ME_SQL]
    cbz x10, 9f                     // the table is there and its own index isn't
23: mov x11, #LK_ISSUES
    cmp x9, #0
    csel x11, x11, xzr, eq
    str x11, [sp, #(64 + LF_LEAST)]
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
3:  ldr x9, [sp, #(64 + LF_ODD)]    // the old index had them, and no two the same
    cmp x9, #0
    csel x0, x0, xzr, eq
    str x0, [sp, #(64 + LF_UNIQUE)]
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
    ldr x9, [x19, #LK_ODD]
    cbz x9, 71f
    add x10, x19, #LK_ROOTS
    cmp x10, x21
    b.ne 71f
    ADDR x0, lk_again
    mov x1, #lk_again_len
71: stp x0, x1, [sp, #(112 + 4 * DV_SIZE + DV_PTR)]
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
    ldr x10, [x20, #ME_KIND]
    ldr x11, [sp, #(64 + LF_ODD)]
    cmp x10, #0
    ccmp x11, #0, #4, eq
    csel w9, w9, w23, eq            // but that of `issues`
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
#define LR_FRAME (((LR_VALS + LR_MOST * DV_SIZE) + 15) & ~15)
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
    ldr x9, [x19, #LF_ODD]
    cbz x9, 11f
    mov x1, x0
    mov x0, x9
    add x2, sp, #LR_VALS
    bl lk_issue
    cbnz x0, 9f
    mov x22, #LK_ISSUES
    b 12f
11: add x1, sp, #LR_VALS
    mov x2, #LR_MOST
    add x3, sp, #64
    bl SYM(record_decode)
    cbnz x0, 9f
    ldr x22, [sp, #64]
12:
    cmp x22, #LR_MOST
    b.hi 9f
    ldr x9, [x19, #LF_LEAST]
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
