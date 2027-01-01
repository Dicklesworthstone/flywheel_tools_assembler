// ixcheck.S (arm64): every row of a database, and every entry of its indexes, against the statements in sqlite_master. `br doctor` asks two
// integrity checks: the engine's (fsqlite-core, validate_schema_btrees_in_txn), of which only the first fault counts, with the engine's
// words, and that of sqlite3, which also looks at the types, at NOT NULL, at CHECK and at UNIQUE. A statement that isn't understood here
// to the last word is NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "db.h"
#include "ddb.h"

// A statement, token by token
#define TK_AT 0
#define TK_END 8
#define TK_PTR 16
#define TK_LEN 24                   /* of a sign: its byte, with a second one above it */
#define TK_KIND 32
#define TK_TABLE 40                 /* the IT whose columns the names mean */
#define TK_DEPTH 48
#define TK_SIZE 64
#define T_END 0
#define T_WORD 1
#define T_NAME 2                    /* quoted */
#define T_TEXT 3
#define T_INT 4
#define T_SIGN 5
#define T_BAD 6

// A column
#define IC_NAME 0
#define IC_FLAGS 16                 /* u32 */
#define IC_AFF 20                   /* u32 */
#define IC_DEF 24                   /* DB_VAL: what a row without it has */
#define IC_SIZE 48
#define ICF_NOT_NULL 1
#define ICF_ODD_DEFAULT 2
#define ICF_INTEGER 4               /* its type is that one word */
#define AFF_NONE 0
#define AFF_TEXT 1
#define AFF_NUMBER 2
#define AFF_REAL 3

// An index
#define II_NAME 0
#define II_UNIQUE 16
#define II_NKEYS 24
#define II_KEYS 32                  /* u16[16]: its columns */
#define II_DESC 64                  /* u8[16] */
#define II_ONLY 80                  /* the condition of a partial one, or 0 */
#define II_ROWS 88
#define II_NROWS 96
#define II_SIZE 112
#define KEYS_MOST 16

// A table
#define IT_NAME 0
#define IT_COLS 16
#define IT_NCOLS 24
#define IT_IPK 32                   /* the column that is the row's number, or -1 */
#define IT_CHECKS 40                /* const uint8_t *[]: first where they begin in the statement, then the conditions */
#define IT_NCHECKS 48
#define IT_SLOTS 56                 /* II[]: the indexes that it has of its own */
#define IT_NSLOTS 64
#define IT_ROWS 72
#define IT_NROWS 80
#define IT_INDEXES 88               /* II[] */
#define IT_NINDEXES 96
#define IT_SEEN 104                 /* u8[]: for each row, if this index has it */
#define IT_SIZE 112
#define SLOTS_MOST 16

// A condition
#define N_OP 0
#define N_COL 8
#define N_A 16
#define N_B 24
#define N_VAL 32
#define N_SIZE 64
#define OP_OR 1
#define OP_AND 2
#define OP_NOT 3
#define OP_NULL 4
#define OP_KNOWN 5
#define OP_EQ 6
#define OP_NE 7
#define OP_LT 8
#define OP_LE 9
#define OP_GT 10
#define OP_GE 11
#define OP_IN 12
#define OP_NOT_IN 13
#define OP_COL 14
#define OP_VAL 15
#define OP_LENGTH 16

#define LV_OR 0
#define LV_AND 1
#define LV_NOT 2
#define LV_EQ 3
#define LV_LESS 4
#define LV_ATOM 5
#define DEPTH_MOST 200

#define IS_FALSE 0
#define IS_TRUE 1
#define IS_NULL 2
#define IS_ODD 3                    /* can't be told here */

#define CMP_LESS 0
#define CMP_SAME 1
#define CMP_MORE 2
#define CMP_ODD 3

RODATA
ix_k_create:        .asciz "create"
ix_k_table:         .asciz "table"
ix_k_index:         .asciz "index"
ix_k_unique:        .asciz "unique"
ix_k_if:            .asciz "if"
ix_k_not:           .asciz "not"
ix_k_exists:        .asciz "exists"
ix_k_on:            .asciz "on"
ix_k_where:         .asciz "where"
ix_k_or:            .asciz "or"
ix_k_and:           .asciz "and"
ix_k_is:            .asciz "is"
ix_k_in:            .asciz "in"
ix_k_null:          .asciz "null"
ix_k_isnull:        .asciz "isnull"
ix_k_notnull:       .asciz "notnull"
ix_k_length:        .asciz "length"
ix_k_asc:           .asciz "asc"
ix_k_desc:          .asciz "desc"
ix_k_collate:       .asciz "collate"
ix_k_binary:        .asciz "binary"
ix_k_constraint:    .asciz "constraint"
ix_k_primary:       .asciz "primary"
ix_k_key:           .asciz "key"
ix_k_foreign:       .asciz "foreign"
ix_k_check:         .asciz "check"
ix_k_default:       .asciz "default"
ix_k_references:    .asciz "references"
ix_k_generated:     .asciz "generated"
ix_k_as:            .asciz "as"
ix_k_autoincrement: .asciz "autoincrement"
ix_k_integer:       .asciz "integer"
ix_k_delete:        .asciz "delete"
ix_k_update:        .asciz "update"
ix_k_set:           .asciz "set"
ix_k_cascade:       .asciz "cascade"
ix_k_restrict:      .asciz "restrict"
ix_k_no:            .asciz "no"
ix_k_action:        .asciz "action"
ix_k_match:         .asciz "match"
ix_k_deferrable:    .asciz "deferrable"
ix_k_initially:     .asciz "initially"
ix_t_int:           .asciz "int"
ix_t_char:          .asciz "char"
ix_t_clob:          .asciz "clob"
ix_t_text:          .asciz "text"
ix_t_blob:          .asciz "blob"
ix_t_real:          .asciz "real"
ix_t_floa:          .asciz "floa"
ix_t_doub:          .asciz "doub"
ix_t_comments:      .ascii "comments"
ix_t_events:        .ascii "events"
ix_t_issues:        .ascii "issues"
ix_t_columns:                       // of `issues`, in their order
    .ascii "id content_hash title description design acceptance_criteria notes status priority issue_type assignee owner estimated_minutes "
    .ascii "created_at created_by updated_at closed_at close_reason closed_by_session due_at defer_until external_ref source_system source_repo "
    .ascii "deleted_at deleted_by delete_reason original_type compaction_level compacted_at compacted_at_commit original_size sender ephemeral "
    .asciz "pinned is_template source_repo_path agent_context prerequisites"
ix_s_table:         .asciz "table"
ix_s_index:         .asciz "index"
ix_s_auto:          .asciz "sqlite_autoindex_"
ix_w_table:         .asciz "table `"
ix_w_index:         .asciz "index `"
ix_w_row:           .asciz "` rowid "
ix_w_stores:        .asciz " stores "
ix_w_most:          .asciz " payload columns but schema allows at most "
ix_w_order:         .asciz "` entries are out of order for their declared key directions"
ix_w_has:           .asciz "` contains rowid "
ix_w_unfit:         .asciz " for a table row that does not satisfy the partial index predicate"
ix_w_stale:         .asciz "` contains stale rowid "
ix_w_norow:         .asciz " with no matching table row"
ix_w_entry:         .asciz "` entry for rowid "
ix_w_other:         .asciz " does not match the table row payload"
ix_w_twice:         .asciz "` contains duplicate entries for rowid "
ix_w_missing:       .asciz " is missing from index `"
ix_w_page:          .asciz "page "
ix_w_root:          .asciz "` root: page "
ix_w_kind:          .asciz " header invalid: invalid B-tree page type: "
ix_w_unused:        .asciz " is never used"

TEXT
.p2align 2
// ------------------------------------------------------------------ texts

// ix_same(a, na, b, nb) -> 1 if they are the same, whatever the case of their ASCII letters
ix_same:
    cmp x1, x3
    b.ne 9f
    mov x4, #0
1:  cmp x4, x1
    b.hs 8f
    ldrb w5, [x0, x4]
    ldrb w6, [x2, x4]
    sub w7, w5, #65
    orr w8, w5, #0x20
    cmp w7, #26
    csel w5, w8, w5, lo
    sub w7, w6, #65
    orr w8, w6, #0x20
    cmp w7, #26
    csel w6, w8, w6, lo
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ix_clen(text with a NUL) -> x0 the same, x1 its length
ix_clen:
    mov x1, #0
1:  ldrb w2, [x0, x1]
    cbz w2, 2f
    add x1, x1, #1
    b 1b
2:  ret

// ix_has(text, n, small word with a NUL) -> 1 if the word is somewhere in it, whatever its case
ix_has:
    mov x3, #0                      // where it could begin
1:  mov x4, #0
2:  ldrb w5, [x2, x4]
    cbz w5, 8f
    add x6, x3, x4
    cmp x6, x1
    b.hs 9f
    ldrb w7, [x0, x6]
    orr w7, w7, #0x20
    cmp w7, w5
    b.ne 3f
    add x4, x4, #1
    b 2b
3:  add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ix_bytes(a, na, b, nb) -> CMP_LESS, CMP_SAME, CMP_MORE: as memcmp, and the shorter one is less
ix_bytes:
    cmp x1, x3
    csel x4, x1, x3, lo
    mov x5, #0
1:  sub x6, x4, x5
    cmp x6, #8
    b.lo 3f
    ldr x7, [x0, x5]
    ldr x8, [x2, x5]
    cmp x7, x8
    b.ne 2f
    add x5, x5, #8
    b 1b
2:  rev x7, x7
    rev x8, x8
    cmp x7, x8
    b.lo 7f
    b 8f
3:  cmp x5, x4
    b.hs 4f
    ldrb w7, [x0, x5]
    ldrb w8, [x2, x5]
    cmp w7, w8
    b.lo 7f
    b.hi 8f
    add x5, x5, #1
    b 3b
4:  cmp x1, x3
    b.lo 7f
    b.hi 8f
    mov x0, #CMP_SAME
    ret
7:  mov x0, #CMP_LESS
    ret
8:  mov x0, #CMP_MORE
    ret

// ------------------------------------------------------------------ tokens

// ix_next(TK *) -> the kind of the next one, which is the current one now
ix_next:
    ldp x9, x10, [x0, #TK_AT]
    stp xzr, xzr, [x0, #TK_PTR]
1:  cmp x9, x10
    b.hs 80f
    ldrb w11, [x9]
    cmp w11, #32
    b.eq 2f
    sub w12, w11, #9
    cmp w12, #5
    b.hs 3f
2:  add x9, x9, #1
    b 1b
3:  cmp w11, #45                    // -
    b.ne 5f
    add x12, x9, #1
    cmp x12, x10
    b.hs 5f
    ldrb w13, [x12]
    cmp w13, #45
    b.ne 5f
4:  add x9, x9, #1                  // a comment, to the end of its line
    cmp x9, x10
    b.hs 80f
    ldrb w11, [x9]
    cmp w11, #10
    b.ne 4b
    b 2b
5:  str x9, [x0, #TK_PTR]
    orr w12, w11, #0x20
    sub w12, w12, #97
    cmp w12, #26
    b.lo 20f
    cmp w11, #95                    // _
    b.eq 20f
    cmp w11, #0x80
    b.hs 20f
    sub w12, w11, #48
    cmp w12, #10
    b.lo 30f
    cmp w11, #39                    // '
    b.eq 40f
    cmp w11, #34                    // "
    b.eq 40f
    cmp w11, #96                    // `
    b.eq 40f
    mov w13, #93                    // [name]
    cmp w11, #91
    b.eq 41f
    b 50f
    // A word
20: add x9, x9, #1
    cmp x9, x10
    b.hs 25f
    ldrb w11, [x9]
    orr w12, w11, #0x20
    sub w12, w12, #97
    cmp w12, #26
    b.lo 20b
    sub w12, w11, #48
    cmp w12, #10
    b.lo 20b
    cmp w11, #95
    b.eq 20b
    cmp w11, #0x80
    b.hs 20b
    cmp w11, #36                    // a $ in it
    b.eq 90f
    cmp w11, #39                    // x'00'
    b.eq 90f
25: mov x1, #T_WORD
    b 70f
    // A number: whole ones only
30: add x9, x9, #1
    cmp x9, x10
    b.hs 35f
    ldrb w11, [x9]
    sub w12, w11, #48
    cmp w12, #10
    b.lo 30b
    cmp w11, #46                    // .
    b.eq 90f
    cmp w11, #95
    b.eq 90f
    orr w12, w11, #0x20
    sub w12, w12, #97
    cmp w12, #26
    b.lo 90f
35: mov x1, #T_INT
    b 70f
    // In quotes: none of them inside
40: mov w13, w11
41: add x9, x9, #1
    str x9, [x0, #TK_PTR]
42: cmp x9, x10
    b.hs 90f
    ldrb w12, [x9]
    cmp w12, w13
    b.eq 43f
    add x9, x9, #1
    b 42b
43: ldr x12, [x0, #TK_PTR]
    sub x12, x9, x12
    str x12, [x0, #TK_LEN]
    add x9, x9, #1
    str x9, [x0, #TK_AT]
    cmp x9, x10
    b.hs 44f
    ldrb w12, [x9]
    cmp w12, w13
    b.eq 90f
44: cmp w13, #39
    mov x1, #T_TEXT
    mov x12, #T_NAME
    csel x1, x1, x12, eq
    str x1, [x0, #TK_KIND]
    mov x0, x1
    ret
    // A sign, of one byte or two
50: mov w14, w11
    add x9, x9, #1
    cmp x9, x10
    b.hs 55f
    ldrb w12, [x9]
    cmp w12, #61                    // != <= >= ==
    b.ne 52f
    cmp w11, #33
    b.eq 53f
    sub w13, w11, #60
    cmp w13, #3
    b.lo 53f
    b 55f
52: cmp w12, #62                    // <>
    b.ne 55f
    cmp w11, #60
    b.ne 55f
53: orr w14, w11, w12, lsl #8
    add x9, x9, #1
55: str x9, [x0, #TK_AT]
    uxtw x14, w14
    str x14, [x0, #TK_LEN]
    mov x1, #T_SIGN
    str x1, [x0, #TK_KIND]
    mov x0, x1
    ret
70: ldr x12, [x0, #TK_PTR]
    sub x12, x9, x12
    str x12, [x0, #TK_LEN]
    str x9, [x0, #TK_AT]
    str x1, [x0, #TK_KIND]
    mov x0, x1
    ret
80: str x9, [x0, #TK_AT]
    mov x1, #T_END
    str x1, [x0, #TK_KIND]
    mov x0, x1
    ret
90: mov x1, #T_BAD
    str x1, [x0, #TK_KIND]
    mov x0, x1
    ret

// ix_word(const TK *, small word with a NUL) -> 1 if the current one is this word, without quotes
ix_word:
    ldr x9, [x0, #TK_KIND]
    cmp x9, #T_WORD
    b.ne 9f
    ldp x2, x3, [x0, #TK_PTR]
    mov x4, #0
1:  ldrb w5, [x1, x4]
    cmp x4, x3
    b.hs 2f
    ldrb w6, [x2, x4]
    orr w6, w6, #0x20
    cmp w5, w6
    b.ne 9f
    add x4, x4, #1
    b 1b
2:  cmp w5, #0
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// ix_take(TK *, word) -> 1 if it was the current one, and the one behind it is that now
ix_take:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl ix_word
    cbz x0, 1f
    mov x0, x19
    bl ix_next
    mov x0, #1
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_take_sign(TK *, sign) -> the same for a sign
ix_take_sign:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #TK_KIND]
    cmp x9, #T_SIGN
    b.ne 9f
    ldr x9, [x0, #TK_LEN]
    cmp x9, x1
    b.ne 9f
    bl ix_next
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x29, x30, [sp], #16
    ret

// ix_take_name(TK *, STR *out) -> 1 and the name if the current one is one, with or without quotes
ix_take_name:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldr x9, [x0, #TK_KIND]
    sub x9, x9, #T_WORD
    cmp x9, #1
    b.hi 9f
    ldp x9, x10, [x0, #TK_PTR]
    stp x9, x10, [x1]
    bl ix_next
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldp x29, x30, [sp], #16
    ret

// ix_skip(TK *) -> 1: the current one is a ( and all of it is passed, to the one behind its )
ix_skip:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, #0
1:  ldr x9, [x19, #TK_KIND]
    cbz x9, 9f                      // T_END
    cmp x9, #T_BAD
    b.eq 9f
    cmp x9, #T_SIGN
    b.ne 3f
    ldr x9, [x19, #TK_LEN]
    cmp x9, #40
    b.ne 2f
    add x20, x20, #1
    b 3f
2:  cmp x9, #41
    b.ne 3f
    cbz x20, 9f
    subs x20, x20, #1
    b.ne 3f
    mov x0, x19
    bl ix_next
    mov x0, #1
    b 8f
3:  cbz x20, 9f
    mov x0, x19
    bl ix_next
    b 1b
9:  mov x0, #0
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_begin(TK *, sql, n, const IT *): at the first token
ix_begin:
    add x2, x1, x2
    stp x1, x2, [x0, #TK_AT]
    stp x3, xzr, [x0, #TK_TABLE]
    b ix_next

// ------------------------------------------------------------------ conditions

// ix_node(op, a, b) -> a new one
ix_node:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, #N_SIZE
    bl SYM(arena_alloc)
    str x19, [x0, #N_OP]
    stp x20, x21, [x0, #N_A]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ix_column(const IT *, name, n) -> which one, or -1
ix_column:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #IT_COLS]
    mov x21, #0
    mov x22, x1
    mov x23, x2
1:  cmp x21, x20
    b.hs 9f
    ldp x0, x1, [x19, #IC_NAME]
    mov x2, x22
    mov x3, x23
    bl ix_same
    cbnz x0, 8f
    add x19, x19, #IC_SIZE
    add x21, x21, #1
    b 1b
9:  mov x21, #-1
8:  mov x0, x21
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ix_literal(TK *, DB_VAL *out) -> 1 if the current one is a text, a whole number or NULL, and it is passed
ix_literal:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    stp xzr, xzr, [x20]
    str xzr, [x20, #DV_LEN]
    ldr x9, [x19, #TK_KIND]
    cmp x9, #T_TEXT
    b.ne 1f
    ldp x10, x11, [x19, #TK_PTR]
    stp x10, x11, [x20, #DV_PTR]
    mov x9, #DB_VAL_TEXT
    str x9, [x20, #DV_TYPE]
    b 7f
1:  ADDR x1, ix_k_null
    mov x0, x19
    bl ix_word
    cbnz x0, 7f
    mov x21, #0                     // below 0
    mov x0, x19
    mov x1, #45
    bl ix_take_sign
    mov x21, x0
    ldr x9, [x19, #TK_KIND]
    cmp x9, #T_INT
    b.ne 9f
    ldp x10, x11, [x19, #TK_PTR]
    cmp x11, #18
    b.hi 9f
    mov x12, #0
    mov x13, #0
    mov x14, #10
2:  cmp x13, x11
    b.hs 3f
    ldrb w9, [x10, x13]
    sub w9, w9, #48
    uxtw x9, w9
    mul x12, x12, x14
    add x12, x12, x9
    add x13, x13, #1
    b 2b
3:  cmp x21, #0
    neg x9, x12
    csel x12, x9, x12, ne
    mov x9, #DB_VAL_INT
    stp x9, x12, [x20]
7:  mov x0, x19
    bl ix_next
    mov x0, #1
    b 8f
9:  mov x0, #0
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ix_expr(TK *, level) -> the condition that begins with the current token, or 0 if it isn't understood. The one behind it is current then
//   x19 TK  x20 level  x21 what is there so far  x22 the operator
ix_expr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48]: a name
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #TK_DEPTH]
    add x9, x9, #1
    str x9, [x19, #TK_DEPTH]
    cmp x9, #DEPTH_MOST
    b.hi 90f
    cmp x20, #LV_ATOM
    b.eq 50f
    cmp x20, #LV_NOT
    b.ne 12f
    ADDR x1, ix_k_not
    bl ix_take
    cbz x0, 11f
    mov x0, x19
    mov x1, #LV_NOT
    bl ix_expr
    cbz x0, 90f
    mov x1, x0
    mov x0, #OP_NOT
    mov x2, #0
    bl ix_node
    mov x21, x0
    b 80f
11: mov x0, x19
    mov x1, #LV_EQ
    bl ix_expr
    mov x21, x0
    b 80f
12: mov x0, x19
    add x1, x20, #1
    bl ix_expr
    cbz x0, 90f
    mov x21, x0
13: cmp x20, #LV_LESS
    b.eq 30f
    cmp x20, #LV_EQ
    b.eq 20f
    // OR, AND
    mov x0, x19
    ADDR x1, ix_k_or
    ADDR x9, ix_k_and
    cmp x20, #LV_OR
    csel x1, x1, x9, eq
    mov x22, #OP_OR
    mov x9, #OP_AND
    csel x22, x22, x9, eq
    bl ix_take
    cbz x0, 80f
14: mov x0, x19
    add x1, x20, #1
    bl ix_expr
    cbz x0, 90f
    mov x2, x0
    mov x1, x21
    mov x0, x22
    bl ix_node
    mov x21, x0
    b 13b
    // = == != <> IS [NOT] NULL, ISNULL, NOTNULL, NOT NULL, [NOT] IN (..)
20: mov x0, x19
    mov x1, #61
    bl ix_take_sign
    mov x22, #OP_EQ
    cbnz x0, 14b
    mov x0, x19
    mov x1, #0x3d3d
    bl ix_take_sign
    cbnz x0, 14b
    mov x22, #OP_NE
    mov x0, x19
    mov x1, #0x3d21
    bl ix_take_sign
    cbnz x0, 14b
    mov x0, x19
    mov x1, #0x3e3c
    bl ix_take_sign
    cbnz x0, 14b
    mov x0, x19
    ADDR x1, ix_k_is
    bl ix_take
    cbz x0, 22f
    mov x0, x19
    ADDR x1, ix_k_not
    bl ix_take
    cmp x0, #0
    mov x22, #OP_NULL
    mov x9, #OP_KNOWN
    csel x22, x22, x9, eq
    mov x0, x19
    ADDR x1, ix_k_null
    bl ix_take
    cbz x0, 90f
21: mov x0, x22
    mov x1, x21
    mov x2, #0
    bl ix_node
    mov x21, x0
    b 13b
22: mov x22, #OP_NULL
    mov x0, x19
    ADDR x1, ix_k_isnull
    bl ix_take
    cbnz x0, 21b
    mov x22, #OP_KNOWN
    mov x0, x19
    ADDR x1, ix_k_notnull
    bl ix_take
    cbnz x0, 21b
    mov x0, x19
    ADDR x1, ix_k_not
    bl ix_take
    mov x22, x0
    cbz x0, 23f
    mov x0, x19
    ADDR x1, ix_k_null
    bl ix_take
    mov x9, x0
    cbz x9, 23f
    mov x22, #OP_KNOWN
    b 21b
23: mov x0, x19
    ADDR x1, ix_k_in
    bl ix_take
    cbnz x0, 24f
    cbnz x22, 90f                   // NOT LIKE ..
    b 80f
24: cmp x22, #0
    mov x22, #OP_IN
    mov x9, #OP_NOT_IN
    csel x22, x22, x9, eq
    mov x0, x22
    mov x1, x21
    mov x2, #0
    bl ix_node
    mov x21, x0
    mov x0, x19
    mov x1, #40
    bl ix_take_sign
    cbz x0, 90f
    add x22, x21, #N_B              // where the next one goes
25: mov x0, #OP_VAL
    mov x1, #0
    mov x2, #0
    bl ix_node
    str x0, [x22]
    add x22, x0, #N_B
    add x1, x0, #N_VAL
    mov x0, x19
    bl ix_literal
    cbz x0, 90f
    mov x0, x19
    mov x1, #44
    bl ix_take_sign
    cbnz x0, 25b
    mov x0, x19
    mov x1, #41
    bl ix_take_sign
    cbz x0, 90f
    b 13b
    // < <= > >=
30: mov x0, x19
    mov x1, #60
    bl ix_take_sign
    mov x22, #OP_LT
    cbnz x0, 14b
    mov x0, x19
    mov x1, #0x3d3c
    bl ix_take_sign
    mov x22, #OP_LE
    cbnz x0, 14b
    mov x0, x19
    mov x1, #62
    bl ix_take_sign
    mov x22, #OP_GT
    cbnz x0, 14b
    mov x0, x19
    mov x1, #0x3d3e
    bl ix_take_sign
    mov x22, #OP_GE
    cbnz x0, 14b
    b 80f
    // ( .. ), a value, a column, length(..)
50: mov x0, x19
    mov x1, #40
    bl ix_take_sign
    cbz x0, 52f
    mov x0, x19
    mov x1, #LV_OR
    bl ix_expr
    cbz x0, 90f
    mov x21, x0
51: mov x0, x19
    mov x1, #41
    bl ix_take_sign
    cbz x0, 90f
    b 80f
52: mov x0, #OP_VAL
    mov x1, #0
    mov x2, #0
    bl ix_node
    mov x21, x0
    mov x0, x19
    add x1, x21, #N_VAL
    bl ix_literal
    cbnz x0, 80f
    mov x0, x19
    ADDR x1, ix_k_length
    bl ix_word
    mov x22, x0
    mov x0, x19
    add x1, sp, #48
    bl ix_take_name
    cbz x0, 90f
    cbz x22, 53f
    mov x0, x19
    mov x1, #40
    bl ix_take_sign
    cbz x0, 53f
    mov x0, x19
    mov x1, #LV_OR
    bl ix_expr
    cbz x0, 90f
    mov x1, x0
    mov x0, #OP_LENGTH
    mov x2, #0
    bl ix_node
    mov x21, x0
    b 51b
53: ldr x0, [x19, #TK_TABLE]
    ldp x1, x2, [sp, #48]
    bl ix_column
    tbnz x0, #63, 90f
    str x0, [x21, #N_COL]
    mov x9, #OP_COL
    str x9, [x21, #N_OP]
80: ldr x9, [x19, #TK_DEPTH]
    sub x9, x9, #1
    str x9, [x19, #TK_DEPTH]
    mov x0, x21
    b 98f
90: mov x0, #0
98: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ix_cell(const IT *, const DROW *, column, DB_VAL *out) -> 0, or -1 if the row is short and what belongs there isn't known here
ix_cell:
    ldr x9, [x0, #IT_IPK]
    cmp x9, x2
    b.ne 1f
    ldr x9, [x1, #DROW_ROWID]
    mov x10, #DB_VAL_INT
    stp x10, x9, [x3]
    str xzr, [x3, #DV_LEN]
    mov x0, #0
    ret
1:  ldr x9, [x1, #DROW_NCOLS]
    cmp x2, x9
    b.hs 2f
    ldr x9, [x1, #DROW_VALS]
    mov x10, #DV_SIZE
    b 3f
2:  ldr x9, [x0, #IT_COLS]
    mov x10, #IC_SIZE
    mul x11, x2, x10
    add x11, x9, x11
    ldr w11, [x11, #IC_FLAGS]
    tbnz w11, #1, 9f                // ICF_ODD_DEFAULT
    add x9, x9, #IC_DEF
3:  mul x10, x2, x10
    add x9, x9, x10
    ldp x10, x11, [x9]
    ldr x12, [x9, #DV_LEN]
    stp x10, x11, [x3]
    str x12, [x3, #DV_LEN]
    mov x0, #0
    ret
9:  mov x0, #-1
    ret

// ix_order(const DB_VAL *a, *b) -> CMP_*: as an index has them: NULL, numbers, texts, bytes
ix_order:
    ldr x9, [x0, #DV_TYPE]
    ldr x10, [x1, #DV_TYPE]
    cmp x9, #DB_VAL_FLOAT
    b.eq 7f
    cmp x10, #DB_VAL_FLOAT
    b.eq 7f
    cmp x9, x10
    b.lo 5f
    b.hi 6f
    cbz x9, 4f
    cmp x9, #DB_VAL_INT
    b.ne 3f
    ldr x9, [x0, #DV_INT]
    ldr x10, [x1, #DV_INT]
    cmp x9, x10
    b.lt 5f
    b.gt 6f
4:  mov x0, #CMP_SAME
    ret
3:  mov x4, x1
    ldp x0, x1, [x0, #DV_PTR]
    ldp x2, x3, [x4, #DV_PTR]
    b ix_bytes
5:  mov x0, #CMP_LESS
    ret
6:  mov x0, #CMP_MORE
    ret
7:  mov x0, #CMP_ODD
    ret

// ix_value(const N *, const IT *, const DROW *, DB_VAL *out) -> 0 or -1
ix_value:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x3
    ldr x9, [x19, #N_OP]
    cmp x9, #OP_COL
    b.eq 1f
    cmp x9, #OP_VAL
    b.eq 2f
    cmp x9, #OP_LENGTH
    b.eq 3f
    bl ix_true                      // a condition is 1, 0 or NULL
    cmp x0, #IS_ODD
    b.eq 9f
    cmp x0, #IS_NULL
    b.eq 21f
    mov x9, #DB_VAL_INT
    stp x9, x0, [x20]
    str xzr, [x20, #DV_LEN]
    b 7f
21: stp xzr, xzr, [x20]
    str xzr, [x20, #DV_LEN]
    b 7f
1:  mov x0, x1
    mov x1, x2
    ldr x2, [x19, #N_COL]
    bl ix_cell
    b 8f
2:  ldp x9, x10, [x19, #N_VAL]
    ldr x11, [x19, #(N_VAL + DV_LEN)]
    stp x9, x10, [x20]
    str x11, [x20, #DV_LEN]
    b 7f
3:  ldr x0, [x19, #N_A]
    bl ix_value
    cbnz x0, 9f
    ldr x9, [x20, #DV_TYPE]
    cbz x9, 7f                      // of NULL: NULL
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x10, x11, [x20, #DV_PTR]
    mov x12, #0                     // characters
    mov x13, #0
4:  cmp x13, x11
    b.hs 5f
    ldrb w9, [x10, x13]
    cbz w9, 9f                      // a NUL ends it for one of them, and not for the other
    and w9, w9, #0xc0
    cmp w9, #0x80
    cinc x12, x12, ne
    add x13, x13, #1
    b 4b
5:  mov x9, #DB_VAL_INT
    stp x9, x12, [x20]
    str xzr, [x20, #DV_LEN]
7:  mov x0, #0
    b 8f
9:  mov x0, #-1
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_true(const N *, const IT *, const DROW *) -> IS_FALSE, IS_TRUE, IS_NULL, IS_ODD
//   x19 the condition  x20 the table  x21 the row  x22 its operator  x23
ix_true:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64], [sp, #88]: DB_VAL
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x22, [x19, #N_OP]
    cmp x22, #OP_NOT
    b.hi 4f
    ldr x0, [x19, #N_A]
    bl ix_true
    mov x23, x0
    cmp x22, #OP_NOT
    b.eq 3f
    ldr x0, [x19, #N_B]
    mov x1, x20
    mov x2, x21
    bl ix_true
    cmp x22, #OP_OR                 // one of them settles it
    cset x9, eq
    cmp x0, x9
    b.eq 80f
    cmp x23, x9
    b.eq 1f
    cmp x0, x23                     // else the odder one: ODD, NULL, and then both are the same
    csel x0, x0, x23, hi
    cmp x0, #IS_NULL
    b.hs 80f
    eor x0, x9, #1
    b 80f
1:  mov x0, x23
    b 80f
3:  cmp x23, #IS_NULL
    eor x9, x23, #1
    csel x0, x23, x9, hs
    b 80f
    // The others have a value on their left
4:  cmp x22, #OP_COL
    b.lo 5f
    mov x0, x19                     // a value by itself
    add x3, sp, #64
    bl ix_value
    cbnz x0, 90f
    ldr x9, [sp, #64]
    cbz x9, 70f
    cmp x9, #DB_VAL_INT
    b.ne 90f
    ldr x9, [sp, #72]
    cmp x9, #0
    cset x0, ne
    b 80f
5:  ldr x0, [x19, #N_A]
    add x3, sp, #64
    bl ix_value
    cbnz x0, 90f
    ldr x9, [sp, #64]
    cmp x22, #OP_KNOWN
    b.hi 6f
    cmp x9, #DB_VAL_NULL
    cset x0, eq
    cmp x22, #OP_NULL
    b.eq 80f
    eor x0, x0, #1
    b 80f
6:  cbz x9, 70f
    cmp x22, #OP_IN
    b.hs 20f
    ldr x0, [x19, #N_B]
    mov x1, x20
    mov x2, x21
    add x3, sp, #88
    bl ix_value
    cbnz x0, 90f
    ldr x9, [sp, #64]
    ldr x10, [sp, #88]
    cbz x10, 70f
    cmp x9, x10                     // a number beside a text: the column's type decides, and that isn't done here
    b.ne 90f
    add x0, sp, #64
    add x1, sp, #88
    bl ix_order
    cmp x0, #CMP_ODD
    b.eq 90f
    // less, same, more: a bit for each that is true
    mov x9, #2                      // OP_EQ
    cmp x22, #OP_NE
    mov x10, #5
    csel x9, x10, x9, eq
    cmp x22, #OP_LT
    mov x10, #1
    csel x9, x10, x9, eq
    cmp x22, #OP_LE
    mov x10, #3
    csel x9, x10, x9, eq
    cmp x22, #OP_GT
    mov x10, #4
    csel x9, x10, x9, eq
    cmp x22, #OP_GE
    mov x10, #6
    csel x9, x10, x9, eq
    lsr x9, x9, x0
    and x0, x9, #1
    b 80f
    // IN
20: ldr x23, [x19, #N_B]
    str xzr, [sp, #56]              // 1: a NULL is in the list
21: cbz x23, 24f
    ldr x10, [x23, #N_VAL]
    cbnz x10, 22f
    mov x9, #1
    str x9, [sp, #56]
    b 23f
22: ldr x9, [sp, #64]
    cmp x9, x10
    b.ne 90f
    add x0, sp, #64
    add x1, x23, #N_VAL
    bl ix_order
    cmp x0, #CMP_ODD
    b.eq 90f
    cmp x0, #CMP_SAME
    b.eq 25f
23: ldr x23, [x23, #N_B]
    b 21b
24: ldr x9, [sp, #56]
    cbnz x9, 70f
    mov x0, #0
    b 26f
25: mov x0, #1
26: cmp x22, #OP_NOT_IN
    cset x9, eq
    eor x0, x0, x9
    b 80f
70: mov x0, #IS_NULL
    b 80f
90: mov x0, #IS_ODD
80: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ------------------------------------------------------------------ statements

// ix_head(TK *, STR *name) -> 1: [IF NOT EXISTS] name, and the one behind it is current
ix_head:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x1, ix_k_if
    bl ix_take
    cbz x0, 1f
    mov x0, x19
    ADDR x1, ix_k_not
    bl ix_take
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ix_k_exists
    bl ix_take
    cbz x0, 9f
1:  mov x0, x19
    mov x1, x20
    bl ix_take_name
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_keys(TK *, const IT *, II *, u64 may it be DESC) -> 1: (column [COLLATE binary] [ASC | DESC], ..) are its columns
//   x19 TK  x20 table  x21 II  x22 how many
ix_keys:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64]: a name
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    mov x23, x3
    mov x1, #40
    bl ix_take_sign
    cbz x0, 9f
1:  cmp x22, #KEYS_MOST
    b.hs 90f
    mov x0, x19
    add x1, sp, #64
    bl ix_take_name
    cbz x0, 9f
    mov x0, x20
    ldp x1, x2, [sp, #64]
    bl ix_column
    tbnz x0, #63, 90f
    add x9, x21, #II_KEYS
    strh w0, [x9, x22, lsl #1]
    mov x0, x19
    ADDR x1, ix_k_collate
    bl ix_take
    cbz x0, 2f
    mov x0, x19
    ADDR x1, ix_k_binary
    bl ix_take
    cbz x0, 9f
2:  mov x0, x19
    ADDR x1, ix_k_asc
    bl ix_take
    cbnz x0, 3f
    mov x0, x19
    ADDR x1, ix_k_desc
    bl ix_take
    cbz x0, 3f
    cbz x23, 90f
    add x9, x21, #II_DESC
    mov w10, #1
    strb w10, [x9, x22]
3:  add x22, x22, #1
    mov x0, x19
    mov x1, #44
    bl ix_take_sign
    cbnz x0, 1b
    str x22, [x21, #II_NKEYS]
    mov x0, x19
    mov x1, #41
    bl ix_take_sign
    b 9f
90: mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ix_slot(IT *) -> room for one more index of its own, or 0
ix_slot:
    ldr x9, [x0, #IT_NSLOTS]
    cmp x9, #SLOTS_MOST
    b.hs 9f
    add x10, x9, #1
    str x10, [x0, #IT_NSLOTS]
    ldr x10, [x0, #IT_SLOTS]
    mov x11, #II_SIZE
    mul x9, x9, x11
    add x0, x10, x9
    mov x9, #1
    str x9, [x0, #II_UNIQUE]
    ret
9:  mov x0, #0
    ret

// ix_affinity(type, n) -> AFF_*, by SQLite's rules
ix_affinity:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cbz x20, 7f
    ADDR x2, ix_t_int
    bl ix_has
    cbnz x0, 6f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_char
    bl ix_has
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_clob
    bl ix_has
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_text
    bl ix_has
    cbnz x0, 5f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_blob
    bl ix_has
    cbnz x0, 7f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_real
    bl ix_has
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_floa
    bl ix_has
    cbnz x0, 4f
    mov x0, x19
    mov x1, x20
    ADDR x2, ix_t_doub
    bl ix_has
    cbnz x0, 4f
6:  mov x0, #AFF_NUMBER
    b 8f
5:  mov x0, #AFF_TEXT
    b 8f
4:  mov x0, #AFF_REAL
    b 8f
7:  mov x0, #AFF_NONE
8:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_foreign(TK *) -> 1: behind REFERENCES, all of it is passed
ix_foreign:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32]: a name
    mov x19, x0
    add x1, sp, #32
    bl ix_take_name
    cbz x0, 9f
    ldr x9, [x19, #TK_KIND]
    cmp x9, #T_SIGN
    b.ne 1f
    ldr x9, [x19, #TK_LEN]
    cmp x9, #40
    b.ne 1f
    mov x0, x19
    bl ix_skip
    cbz x0, 9f
1:  mov x0, x19
    ADDR x1, ix_k_on
    bl ix_take
    cbz x0, 4f
    mov x0, x19
    ADDR x1, ix_k_delete
    bl ix_take
    cbnz x0, 2f
    mov x0, x19
    ADDR x1, ix_k_update
    bl ix_take
    cbz x0, 9f
2:  mov x0, x19
    ADDR x1, ix_k_set
    bl ix_take
    cbz x0, 3f
    mov x0, x19
    ADDR x1, ix_k_null
    bl ix_take
    cbnz x0, 1b
    mov x0, x19
    ADDR x1, ix_k_default
    bl ix_take
    cbnz x0, 1b
    b 9f
3:  mov x0, x19
    ADDR x1, ix_k_cascade
    bl ix_take
    cbnz x0, 1b
    mov x0, x19
    ADDR x1, ix_k_restrict
    bl ix_take
    cbnz x0, 1b
    mov x0, x19
    ADDR x1, ix_k_no
    bl ix_take
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ix_k_action
    bl ix_take
    cbnz x0, 1b
    b 9f
4:  mov x0, x19
    ADDR x1, ix_k_match
    bl ix_take
    cbnz x0, 90f
    mov x0, x19
    ADDR x1, ix_k_deferrable
    bl ix_take
    cbnz x0, 90f
    mov x0, x19
    ADDR x1, ix_k_initially
    bl ix_take
    cbnz x0, 90f
    mov x0, #1
    b 9f
90: mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ix_check_at(TK *, IT *) -> 1: the current one is the ( of a CHECK. Where it begins is kept, and it is passed
ix_check_at:
    ldr x9, [x0, #TK_KIND]
    cmp x9, #T_SIGN
    b.ne 9f
    ldr x9, [x0, #TK_LEN]
    cmp x9, #40
    b.ne 9f
    ldp x9, x10, [x1, #IT_CHECKS]
    ldr x11, [x0, #TK_PTR]
    str x11, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x1, #IT_NCHECKS]
    b ix_skip
9:  mov x0, #0
    ret

// ix_read_table(const DS *, IT *) -> 1: the statement of a table, understood
//   x19 TK  x20 IT  x21 the column  x22 DS  x23 where its type begins, and its flags  x24 where the type ends
ix_read_table:
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: TK    [sp, #128]: a name    [sp, #144]: DB_VAL
    add x19, sp, #64
    mov x20, x1
    mov x22, x0
    ldp x9, x10, [x22, #DS_NAME_P]
    stp x9, x10, [x20, #IT_NAME]
    mov x9, #-1
    str x9, [x20, #IT_IPK]
    ldp x1, x2, [x22, #DS_SQL_P]
    cbz x1, 90f
    mov x9, #0                      // at most so many columns and checks: a comma stands between them
    mov x10, #1
1:  cmp x9, x2
    b.hs 2f
    ldrb w11, [x1, x9]
    cmp w11, #44
    cinc x10, x10, eq
    cmp w11, #40
    cinc x10, x10, eq
    add x9, x9, #1
    b 1b
2:  mov x23, x10
    mov x9, #IC_SIZE
    mul x0, x23, x9
    bl SYM(arena_alloc)
    str x0, [x20, #IT_COLS]
    lsl x0, x23, #3
    bl SYM(arena_alloc)
    str x0, [x20, #IT_CHECKS]
    mov x0, #(SLOTS_MOST * II_SIZE)
    bl SYM(arena_alloc)
    str x0, [x20, #IT_SLOTS]
    mov x0, x19
    ldp x1, x2, [x22, #DS_SQL_P]
    mov x3, x20
    bl ix_begin
    mov x0, x19
    ADDR x1, ix_k_create
    bl ix_take
    cbz x0, 90f
    mov x0, x19
    ADDR x1, ix_k_table
    bl ix_take
    cbz x0, 90f
    mov x0, x19
    add x1, sp, #128
    bl ix_head
    cbz x0, 90f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x22, #DS_NAME_P]
    bl ix_same
    cbz x0, 90f
    mov x0, x19
    mov x1, #40
    bl ix_take_sign
    cbz x0, 90f

    // A column, or a rule of the table
10: mov x0, x19
    ADDR x1, ix_k_constraint
    bl ix_take
    cbz x0, 12f
    mov x0, x19
    add x1, sp, #128
    bl ix_take_name
    cbz x0, 90f
12: mov x0, x19
    ADDR x1, ix_k_primary
    bl ix_take
    cbz x0, 14f
    mov x0, x19
    ADDR x1, ix_k_key
    bl ix_take
    cbz x0, 90f
    mov x0, x20
    bl ix_slot
    cbz x0, 90f
    mov x23, x0
    mov x0, x19
    mov x1, x20
    mov x2, x23
    mov x3, #0
    bl ix_keys
    cbz x0, 90f
    ldr x9, [x23, #II_NKEYS]        // of one INTEGER: that is the row's number, and no index
    cmp x9, #1
    b.ne 60f
    ldrh w9, [x23, #II_KEYS]
    mov x10, #IC_SIZE
    mul x10, x9, x10
    ldr x11, [x20, #IT_COLS]
    add x10, x11, x10
    ldr w10, [x10, #IC_FLAGS]
    tst w10, #ICF_INTEGER
    b.eq 60f
    str x9, [x20, #IT_IPK]
    ldr x9, [x20, #IT_NSLOTS]
    sub x9, x9, #1
    str x9, [x20, #IT_NSLOTS]
    str xzr, [x23, #II_NKEYS]
    strh wzr, [x23, #II_KEYS]
    b 60f
14: mov x0, x19
    ADDR x1, ix_k_unique
    bl ix_take
    cbz x0, 16f
    mov x0, x20
    bl ix_slot
    cbz x0, 90f
    mov x2, x0
    mov x0, x19
    mov x1, x20
    mov x3, #0
    bl ix_keys
    cbz x0, 90f
    b 60f
16: mov x0, x19
    ADDR x1, ix_k_check
    bl ix_take
    cbz x0, 18f
    mov x0, x19
    mov x1, x20
    bl ix_check_at
    cbz x0, 90f
    b 60f
18: mov x0, x19
    ADDR x1, ix_k_foreign
    bl ix_take
    cbz x0, 30f
    mov x0, x19
    ADDR x1, ix_k_key
    bl ix_take
    cbz x0, 90f
    mov x0, x19
    bl ix_skip
    cbz x0, 90f
    mov x0, x19
    ADDR x1, ix_k_references
    bl ix_take
    cbz x0, 90f
    mov x0, x19
    bl ix_foreign
    cbz x0, 90f
    b 60f

30: // A column: its name and type
    ldp x9, x10, [x20, #IT_COLS]
    mov x11, #IC_SIZE
    mul x11, x10, x11
    add x21, x9, x11
    add x10, x10, #1
    str x10, [x20, #IT_NCOLS]
    mov x0, x19
    add x1, x21, #IC_NAME
    bl ix_take_name
    cbz x0, 90f
    ldr x23, [x19, #TK_PTR]
    mov x24, x23
31: ldr x9, [x19, #TK_KIND]
    cmp x9, #T_SIGN
    b.ne 32f
    ldr x9, [x19, #TK_LEN]
    cmp x9, #40                     // VARCHAR(20)
    b.ne 33f
    cmp x24, x23
    b.eq 90f
    mov x0, x19
    bl ix_skip
    cbz x0, 90f
    b 33f
32: cmp x9, #T_WORD
    b.ne 33f
    mov x0, x19
    bl ix_is_rule
    cbnz x0, 33f
    ldp x9, x10, [x19, #TK_PTR]
    add x24, x9, x10
    mov x0, x19
    bl ix_next
    b 31b
33: mov x0, x23
    sub x1, x24, x23
    bl ix_affinity
    str w0, [x21, #IC_AFF]
    ADDR x0, ix_k_integer
    bl ix_clen
    mov x2, x23
    sub x3, x24, x23
    bl ix_same
    cbz x0, 40f
    mov w9, #ICF_INTEGER
    str w9, [x21, #IC_FLAGS]

40: // What is said about it
    mov x0, x19
    ADDR x1, ix_k_constraint
    bl ix_take
    cbz x0, 41f
    mov x0, x19
    add x1, sp, #128
    bl ix_take_name
    cbz x0, 90f
41: mov x0, x19
    ADDR x1, ix_k_primary
    bl ix_take
    cbz x0, 43f
    mov x0, x19
    ADDR x1, ix_k_key
    bl ix_take
    cbz x0, 90f
    mov x0, x19
    ADDR x1, ix_k_asc
    bl ix_take
    ldr w9, [x21, #IC_FLAGS]
    tst w9, #ICF_INTEGER
    b.eq 42f
    ldr x9, [x20, #IT_NCOLS]
    sub x9, x9, #1
    str x9, [x20, #IT_IPK]
    mov x0, x19
    ADDR x1, ix_k_autoincrement
    bl ix_take
    b 40b
42: mov x0, x20
    bl ix_slot
    cbz x0, 90f
    mov x9, #1
    str x9, [x0, #II_NKEYS]
    ldr x9, [x20, #IT_NCOLS]
    sub x9, x9, #1
    strh w9, [x0, #II_KEYS]
    b 40b
43: mov x0, x19
    ADDR x1, ix_k_unique
    bl ix_take
    cbnz x0, 42b
    mov x0, x19
    ADDR x1, ix_k_not
    bl ix_take
    cbz x0, 44f
    mov x0, x19
    ADDR x1, ix_k_null
    bl ix_take
    cbz x0, 90f
    ldr w9, [x21, #IC_FLAGS]
    orr w9, w9, #ICF_NOT_NULL
    str w9, [x21, #IC_FLAGS]
    b 40b
44: mov x0, x19
    ADDR x1, ix_k_null
    bl ix_take
    cbnz x0, 40b
    mov x0, x19
    ADDR x1, ix_k_check
    bl ix_take
    cbz x0, 45f
    mov x0, x19
    mov x1, x20
    bl ix_check_at
    cbz x0, 90f
    b 40b
45: mov x0, x19
    ADDR x1, ix_k_default
    bl ix_take
    cbz x0, 49f
    mov x0, x19
    add x1, x21, #IC_DEF
    bl ix_literal
    cbz x0, 46f
    ldr x9, [x21, #IC_DEF]          // a value of another kind than the column has is changed first
    ldr w10, [x21, #IC_AFF]
    cbz x9, 40b
    cmp x9, #DB_VAL_TEXT
    mov w11, #AFF_TEXT
    mov w12, #AFF_NUMBER
    csel w11, w11, w12, eq
    cmp w10, w11
    b.eq 40b
    b 48f
46: ldr x9, [x19, #TK_KIND]
    cmp x9, #T_WORD
    b.ne 47f
    mov x0, x19
    bl ix_next
    b 48f
47: mov x0, x19
    bl ix_skip
    cbz x0, 90f
48: ldr w9, [x21, #IC_FLAGS]
    orr w9, w9, #ICF_ODD_DEFAULT
    str w9, [x21, #IC_FLAGS]
    b 40b
49: mov x0, x19
    ADDR x1, ix_k_collate
    bl ix_take
    cbz x0, 50f
    mov x0, x19
    ADDR x1, ix_k_binary
    bl ix_take
    cbnz x0, 40b
    b 90f
50: mov x0, x19
    ADDR x1, ix_k_references
    bl ix_take
    cbz x0, 60f
    mov x0, x19
    bl ix_foreign
    cbnz x0, 40b
    b 90f

60: // , or the end
    mov x0, x19
    mov x1, #44
    bl ix_take_sign
    cbnz x0, 10b
    mov x0, x19
    mov x1, #41
    bl ix_take_sign
    cbz x0, 90f
    ldr x9, [x19, #TK_KIND]         // WITHOUT ROWID, STRICT
    cbnz x9, 90f
    // Two of its own indexes with the same columns would be one
    ldp x21, x22, [x20, #IT_SLOTS]
    mov x23, #0
61: cmp x23, x22
    b.hs 65f
    add x24, x23, #1
62: cmp x24, x22
    b.hs 64f
    mov x9, #II_SIZE
    mul x10, x23, x9
    add x10, x21, x10
    mul x11, x24, x9
    add x11, x21, x11
    ldp x12, x13, [x10, #II_KEYS]
    ldp x14, x15, [x11, #II_KEYS]
    cmp x12, x14
    ccmp x13, x15, #0, eq
    b.ne 63f
    ldp x12, x13, [x10, #(II_KEYS + 16)]
    ldp x14, x15, [x11, #(II_KEYS + 16)]
    cmp x12, x14
    ccmp x13, x15, #0, eq
    b.ne 63f
    ldr x12, [x10, #II_NKEYS]
    ldr x13, [x11, #II_NKEYS]
    cmp x12, x13
    b.eq 90f
63: add x24, x24, #1
    b 62b
64: add x23, x23, #1
    b 61b
65: // The checks, now that all columns are known
    ldp x21, x22, [x20, #IT_CHECKS]
    mov x23, #0
    ldr x24, [sp, #(64 + TK_END)]
66: cmp x23, x22
    b.hs 69f
    mov x0, x19
    ldr x1, [x21, x23, lsl #3]
    sub x2, x24, x1
    mov x3, x20
    bl ix_begin
    mov x0, x19
    mov x1, #LV_ATOM                // its parentheses
    bl ix_expr
    cbz x0, 90f
    str x0, [x21, x23, lsl #3]
    add x23, x23, #1
    b 66b
69: mov x0, #1
    b 98f
90: mov x0, #0
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret

// ix_is_rule(const TK *) -> 1 if the word is what ends the type of a column
ix_is_rule:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x20, ix_rules
1:  ldrb w9, [x20]
    cbz w9, 9f
    mov x0, x19
    mov x1, x20
    bl ix_word
    cbnz x0, 8f
2:  ldrb w9, [x20], #1
    cbnz w9, 2b
    b 1b
8:  mov x0, #1
    b 7f
9:  mov x0, #0
7:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
RODATA
ix_rules:
    .asciz "constraint"
    .asciz "primary"
    .asciz "not"
    .asciz "null"
    .asciz "unique"
    .asciz "check"
    .asciz "default"
    .asciz "collate"
    .asciz "references"
    .asciz "generated"
    .asciz "as"
    .byte 0
TEXT
.p2align 2

// ix_read_index(const DS *, const IT *, II *) -> 1: the statement of an index, understood
ix_read_index:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #64]: TK    [sp, #128]: a name
    add x19, sp, #64
    mov x20, x1
    mov x21, x2
    mov x22, x0
    ldp x1, x2, [x22, #DS_SQL_P]
    mov x0, x19
    mov x3, x20
    bl ix_begin
    mov x0, x19
    ADDR x1, ix_k_create
    bl ix_take
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ix_k_unique
    bl ix_take
    str x0, [x21, #II_UNIQUE]
    mov x0, x19
    ADDR x1, ix_k_index
    bl ix_take
    cbz x0, 9f
    mov x0, x19
    add x1, sp, #128
    bl ix_head
    cbz x0, 9f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x22, #DS_NAME_P]
    bl ix_same
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ix_k_on
    bl ix_take
    cbz x0, 9f
    mov x0, x19
    add x1, sp, #128
    bl ix_take_name
    cbz x0, 9f
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [x22, #DS_TBL_P]
    bl ix_same
    cbz x0, 9f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, #1
    bl ix_keys
    cbz x0, 9f
    mov x0, x19
    ADDR x1, ix_k_where
    bl ix_take
    cbz x0, 1f
    mov x0, x19
    mov x1, #LV_OR
    bl ix_expr
    str x0, [x21, #II_ONLY]
    cbz x0, 9f
1:  ldr x9, [x19, #TK_KIND]
    cmp x9, #T_END
    cset x0, eq
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ------------------------------------------------------------------ rows

// ix_like_number(text, n) -> 1 if SQLite makes a number of all of it
ix_like_number:
    mov x2, #0                      // here
    mov x3, #0                      // digits so far
    mov x4, #0                      // 0 whole, 1 behind the point, 2 the exponent
1:  cmp x2, x1
    b.hs 9f
    ldrb w5, [x0, x2]
    cmp w5, #32
    b.eq 2f
    sub w6, w5, #9
    cmp w6, #5
    b.hs 3f
2:  add x2, x2, #1
    b 1b
3:  cmp w5, #43                     // +
    b.eq 4f
    cmp w5, #45
    b.ne 5f
4:  add x2, x2, #1
5:  cmp x2, x1
    b.hs 8f
    ldrb w5, [x0, x2]
    sub w6, w5, #48
    cmp w6, #10
    b.hs 6f
    mov x3, #1
    b 4b
6:  cmp w5, #46
    b.ne 7f
    cbnz x4, 9f
    mov x4, #1
    b 4b
7:  orr w6, w5, #0x20
    cmp w6, #101                    // e
    b.ne 75f
    cmp x4, #2
    b.eq 9f
    cbz x3, 9f
    mov x4, #2
    mov x3, #0
    add x2, x2, #1
    cmp x2, x1
    b.hs 9f
    ldrb w5, [x0, x2]
    cmp w5, #43
    b.eq 4b
    cmp w5, #45
    b.eq 4b
    b 5b
75: cmp w5, #32                     // only blanks behind it
    b.eq 76f
    sub w6, w5, #9
    cmp w6, #5
    b.hs 9f
76: add x2, x2, #1
    cmp x2, x1
    b.hs 8f
    ldrb w5, [x0, x2]
    b 75b
8:  mov x0, x3
    ret
9:  mov x0, #0
    ret

// ix_find_row(const IT *, rowid) -> which of its rows, or -1. They stand in order
ix_find_row:
    ldp x9, x10, [x0, #IT_ROWS]
    mov x11, #0
    mov x14, #DROW_SIZE
1:  cmp x11, x10
    b.hs 9f
    add x12, x11, x10
    lsr x12, x12, #1
    mul x13, x12, x14
    ldr x13, [x9, x13]
    cmp x13, x1
    b.eq 8f
    b.lt 2f
    mov x10, x12
    b 1b
2:  add x11, x12, #1
    b 1b
8:  mov x0, x12
    ret
9:  mov x0, #-1
    ret

// ix_say(SBUF *, before, name STR *, between): the beginning of a sentence: `before` with the name and `between`
ix_say:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x1, #256
    bl SYM(doc_sb_init)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x21]
    bl SYM(doc_sb_put)
    mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_put_c)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ix_say_row(SBUF *, rowid, behind): the number of a row, and more
ix_say_row:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x2
    bl SYM(doc_sb_u64)
    mov x0, x19
    mov x1, x20
    bl SYM(doc_sb_put_c)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ix_fill(const IT *, DROW *) -> 0: the columns that came after this row was written have their defaults now, as whoever reads it sees them. Or -1
ix_fill:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #IT_NCOLS]
    mov x9, #DV_SIZE
    mul x0, x21, x9
    bl SYM(arena_alloc)
    mov x22, x0
    ldp x9, x10, [x20, #DROW_VALS]
    mov x23, #0
1:  cmp x23, x10
    b.hs 2f
    ldp x11, x12, [x9], #16
    ldr x13, [x9], #8
    stp x11, x12, [x0], #16
    str x13, [x0], #8
    add x23, x23, #1
    b 1b
2:  cmp x23, x21
    b.hs 3f
    mov x9, #DV_SIZE
    mul x9, x23, x9
    add x3, x22, x9
    mov x0, x19
    mov x1, x20
    mov x2, x23
    bl ix_cell
    cbnz x0, 9f
    add x23, x23, #1
    b 2b
3:  stp x22, x21, [x20, #DROW_VALS]
    mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ix_rows(const IT *, SBUF *said) -> 0 nothing; 1 the engine's fault, said; NOT_MINE; else 2 sqlite3 would say something, or 6 the engine too
//   x19 table  x20 said  x21 row  x22 the end of them  x23 the column's number  x24 the column  x25 the answer
ix_rows:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80]: DB_VAL
    mov x19, x0
    mov x20, x1
    mov x25, #0
    ldp x21, x9, [x19, #IT_ROWS]
    mov x10, #DROW_SIZE
    mul x9, x9, x10
    add x22, x21, x9
1:  cmp x21, x22
    b.hs 80f
    ldr x9, [x21, #DROW_ROWID]
    tbnz x9, #63, 90f
    ldr x9, [x21, #DROW_NCOLS]
    ldr x10, [x19, #IT_NCOLS]
    cmp x9, x10
    b.hi 70f
    b.eq 5f
    // A short row, which the engine reads in two ways if its table's key is the row's number. It says which one is wrong
    ldr x9, [x19, #IT_IPK]
    tbnz x9, #63, 4f
    mov x10, #DV_SIZE
    mul x9, x9, x10
    ldr x10, [x21, #DROW_NCOLS]
    cbz x10, 90f
    ldr x10, [x21, #DROW_VALS]
    add x10, x10, x9
    ldp x9, x11, [x10]
    cbz x9, 3f
    cmp x9, #DB_VAL_INT
    b.ne 90f                        // one without its slot, and no table where that is known here
    ldr x9, [x21, #DROW_ROWID]
    cmp x9, x11
    b.ne 90f
3:  mov x0, x19
    mov x1, x21
    bl ix_fill
    cbnz x0, 90f
    mov x23, #0
    ldr x24, [x19, #IT_COLS]
31: ldr x9, [x19, #IT_NCOLS]
    cmp x23, x9
    b.hs 5f
    ldr x9, [x19, #IT_IPK]
    cmp x23, x9
    b.eq 32f
    ldr w9, [x24, #IC_FLAGS]
    tst w9, #ICF_NOT_NULL
    b.eq 32f
    mov x9, #DV_SIZE
    mul x9, x23, x9
    ldr x10, [x21, #DROW_VALS]
    ldr x9, [x10, x9]
    cbz x9, 90f
32: add x23, x23, #1
    add x24, x24, #IC_SIZE
    b 31b
4:  mov x0, x19
    mov x1, x21
    bl ix_fill
    cbnz x0, 90f
5:  tbnz x25, #2, 60f               // nothing can be worse
    mov x23, #0
    ldr x24, [x19, #IT_COLS]
10: ldr x9, [x19, #IT_NCOLS]
    cmp x23, x9
    b.hs 20f
    ldr x9, [x19, #IT_IPK]
    cmp x23, x9
    b.eq 19f
    ldr w9, [x24, #IC_FLAGS]
    ldr w10, [x24, #IC_AFF]
    tst w9, #ICF_NOT_NULL
    b.ne 11f
    cbz w10, 19f
11: mov x0, x19
    mov x1, x21
    mov x2, x23
    add x3, sp, #80
    bl ix_cell
    cbnz x0, 17f
    ldr x9, [sp, #80]
    ldr w10, [x24, #IC_AFF]
    cbnz x9, 12f
    ldr w9, [x24, #IC_FLAGS]
    tst w9, #ICF_NOT_NULL
    b.ne 17f
    b 19f
12: cmp w10, #AFF_TEXT
    b.lo 19f
    b.hi 14f
    cmp x9, #DB_VAL_FLOAT           // a number among texts
    b.ls 18f
    b 19f
14: cmp x9, #DB_VAL_TEXT            // a text that would be a number
    b.ne 19f
    ldp x0, x1, [sp, #(80 + DV_PTR)]
    bl ix_like_number
    cbz x0, 19f
17: mov x25, #6                     // what the table forbids
    b 60f
18: mov x25, #2
19: add x23, x23, #1
    add x24, x24, #IC_SIZE
    b 10b
20: mov x23, #0
21: ldp x9, x10, [x19, #IT_CHECKS]
    cmp x23, x10
    b.hs 60f
    ldr x0, [x9, x23, lsl #3]
    mov x1, x19
    mov x2, x21
    bl ix_true
    cmp x0, #IS_FALSE
    b.eq 17b
    cmp x0, #IS_ODD
    b.eq 17b
    add x23, x23, #1
    b 21b
60: add x21, x21, #DROW_SIZE
    b 1b
70: mov x0, x20
    ADDR x1, ix_w_table
    add x2, x19, #IT_NAME
    ADDR x3, ix_w_row
    bl ix_say
    mov x0, x20
    ldr x1, [x21, #DROW_ROWID]
    ADDR x2, ix_w_stores
    bl ix_say_row
    mov x0, x20
    ldr x1, [x21, #DROW_NCOLS]
    ADDR x2, ix_w_most
    bl ix_say_row
    mov x0, x20
    ldr x1, [x19, #IT_NCOLS]
    bl SYM(doc_sb_u64)
    mov x0, #1
    b 98f
80: mov x0, x25
    b 98f
90: mov x0, #NOT_MINE
98: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ix_entries(const IT *, const II *, SBUF *said) -> the same for one index
//   x19 table  x20 index  x21 said  x22 entry  x23 the end of them  x24 the rowid  x25 the row  x26 the answer  x27 a key  x28 the entry before
ix_entries:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96]: DB_VAL    [sp, #120]: 1: a NULL among the keys so far
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x26, #0
    mov x28, #0
    ldp x22, x9, [x20, #II_ROWS]
    mov x10, #DROW_SIZE
    mul x9, x9, x10
    add x23, x22, x9
    ldr x0, [x19, #IT_NROWS]
    add x0, x0, #1
    bl SYM(arena_alloc)
    str x0, [x19, #IT_SEEN]
1:  cmp x22, x23
    b.hs 50f
    ldr x9, [x22, #DROW_NCOLS]
    cbz x9, 90f
    cbz x28, 20f
    // Is it behind the one before?
    mov x27, #0
    str xzr, [sp, #120]
10: ldr x9, [x28, #DROW_NCOLS]
    ldr x10, [x22, #DROW_NCOLS]
    cmp x27, x9
    b.hs 14f
    cmp x27, x10
    b.hs 14f
    mov x11, #DV_SIZE
    mul x11, x27, x11
    ldr x0, [x28, #DROW_VALS]
    add x0, x0, x11
    ldr x1, [x22, #DROW_VALS]
    add x1, x1, x11
    ldr x12, [x0, #DV_TYPE]
    cbnz x12, 11f
    mov x12, #1
    str x12, [sp, #120]
11: bl ix_order
    cmp x0, #CMP_ODD
    b.eq 90f
    ldr x9, [x20, #II_NKEYS]
    cmp x27, x9
    b.hs 12f
    add x9, x20, #II_DESC
    ldrb w9, [x9, x27]
    cbz w9, 12f
    mov x9, #CMP_MORE               // the other way round
    sub x0, x9, x0
12: cmp x0, #CMP_LESS
    b.eq 20f
    cmp x0, #CMP_MORE
    b.eq 71f
    add x27, x27, #1
    ldr x9, [x20, #II_NKEYS]        // all its keys are the same
    cmp x27, x9
    b.ne 10b
    ldr x9, [x20, #II_UNIQUE]
    cbz x9, 10b
    ldr x9, [sp, #120]
    cbnz x9, 10b
    mov x26, #2
    b 10b
14: cmp x9, x10
    b.hs 71f                        // not fewer than this one
20: // Its row
    ldr x9, [x22, #DROW_NCOLS]
    sub x9, x9, #1
    mov x10, #DV_SIZE
    mul x9, x9, x10
    ldr x10, [x22, #DROW_VALS]
    add x10, x10, x9
    ldr x9, [x10, #DV_TYPE]
    cmp x9, #DB_VAL_INT
    b.ne 90f
    ldr x24, [x10, #DV_INT]
    tbnz x24, #63, 90f
    mov x0, x19
    mov x1, x24
    bl ix_find_row
    tbnz x0, #63, 72f
    mov x27, x0
    mov x9, #DROW_SIZE
    mul x9, x27, x9
    ldr x25, [x19, #IT_ROWS]
    add x25, x25, x9
    ldr x0, [x20, #II_ONLY]
    cbz x0, 30f
    mov x1, x19
    mov x2, x25
    bl ix_true
    cmp x0, #IS_ODD
    b.eq 90f
    cmp x0, #IS_TRUE
    b.ne 73f
30: // Its keys
    ldr x9, [x22, #DROW_NCOLS]
    ldr x10, [x20, #II_NKEYS]
    add x10, x10, #1
    cmp x9, x10
    b.ne 74f
    ldr x9, [x19, #IT_SEEN]
    add x9, x9, x27
    str x9, [sp, #128]
    mov x27, #0
31: ldr x9, [x20, #II_NKEYS]
    cmp x27, x9
    b.hs 35f
    add x9, x20, #II_KEYS
    ldrh w2, [x9, x27, lsl #1]
    mov x9, #IC_SIZE
    mul x9, x2, x9
    ldr x10, [x19, #IT_COLS]
    add x9, x10, x9
    ldr w9, [x9, #IC_AFF]
    cmp w9, #AFF_REAL               // a whole number stands there in another form
    b.eq 90f
    mov x0, x19
    mov x1, x25
    add x3, sp, #96
    bl ix_cell
    cbnz x0, 90f
    mov x9, #DV_SIZE
    mul x9, x27, x9
    ldr x1, [x22, #DROW_VALS]
    add x1, x1, x9
    add x0, sp, #96
    ldr x9, [x0, #DV_TYPE]
    ldr x10, [x1, #DV_TYPE]
    cmp x9, x10
    b.ne 74f
    bl ix_order
    cmp x0, #CMP_ODD
    b.eq 90f
    cmp x0, #CMP_SAME
    b.ne 74f
    add x27, x27, #1
    b 31b
35: ldr x9, [sp, #128]
    ldrb w10, [x9]
    cbnz w10, 75f
    mov w10, #1
    strb w10, [x9]
    mov x28, x22
    add x22, x22, #DROW_SIZE
    b 1b

50: // Which rows it hasn't. Of several, the engine names any
    mov x27, #0
    mov x24, #0                     // how many
    ldp x25, x23, [x19, #IT_ROWS]
51: cmp x27, x23
    b.hs 55f
    ldr x9, [x19, #IT_SEEN]
    ldrb w9, [x9, x27]
    cbnz w9, 53f
    ldr x0, [x20, #II_ONLY]
    cbz x0, 52f
    mov x1, x19
    mov x2, x25
    bl ix_true
    cmp x0, #IS_ODD
    b.eq 90f
    cmp x0, #IS_TRUE
    b.ne 53f
52: add x24, x24, #1
    mov x28, x25
53: add x27, x27, #1
    add x25, x25, #DROW_SIZE
    b 51b
55: cbz x24, 80f
    cmp x24, #1
    b.ne 90f
    mov x0, x21
    ADDR x1, ix_w_table
    add x2, x19, #IT_NAME
    ADDR x3, ix_w_row
    bl ix_say
    mov x0, x21
    ldr x1, [x28, #DROW_ROWID]
    ADDR x2, ix_w_missing
    bl ix_say_row
    mov x0, x21
    ldp x1, x2, [x20, #II_NAME]
    bl SYM(doc_sb_put)
    mov x0, x21
    mov w1, #96
    bl SYM(doc_sb_byte)
    b 79f
71: ADDR x3, ix_w_order
    mov x25, #0
    b 76f
72: ADDR x3, ix_w_stale
    ADDR x25, ix_w_norow
    b 76f
73: ADDR x3, ix_w_has
    ADDR x25, ix_w_unfit
    b 76f
74: ADDR x3, ix_w_entry
    ADDR x25, ix_w_other
    b 76f
75: ADDR x3, ix_w_twice
    ADDR x25, ix_rules_end
76: mov x0, x21
    ADDR x1, ix_w_index
    add x2, x20, #II_NAME
    bl ix_say
    cbz x25, 79f
    mov x0, x21
    mov x1, x24
    mov x2, x25
    bl ix_say_row
79: mov x0, #1
    b 98f
80: mov x0, x26
    b 98f
90: mov x0, #NOT_MINE
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
RODATA
ix_rules_end: .byte 0
TEXT
.p2align 2

// ix_slot_of(name, n, const IT *) -> 1..: which of the table's own indexes has this name, or 0
ix_slot_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x21, x22, [x2, #IT_NAME]
    add x9, x22, #18                // sqlite_autoindex_ and the _ behind the table
    cmp x20, x9
    b.ls 9f
    ADDR x0, ix_s_auto
    bl ix_clen
    mov x2, x19
    mov x3, #17
    bl ix_same
    cbz x0, 9f
    add x0, x19, #17
    mov x1, x22
    mov x2, x21
    mov x3, x22
    bl ix_same
    cbz x0, 9f
    add x9, x22, #17
    ldrb w10, [x19, x9]
    cmp w10, #95
    b.ne 9f
    add x9, x9, #1
    sub x10, x20, x9                // one or two digits, the first one not a 0
    cmp x10, #2
    b.hi 9f
    ldrb w11, [x19, x9]
    sub w0, w11, #48
    sub w12, w11, #49
    cmp w12, #9
    b.hs 9f
    uxtw x0, w0
    add x9, x9, #1
    cmp x9, x20
    b.hs 8f
    ldrb w11, [x19, x9]
    sub w11, w11, #48
    cmp w11, #10
    b.hs 9f
    mov x12, #10
    mul x0, x0, x12
    add x0, x0, w11, uxtw
    b 8f
9:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t index_check(const DDB *ddb, STR *said): 0 nothing, for the engine and for sqlite3; 1 the engine finds a fault, and `said` has its
// words behind "database disk image is malformed: "; 2 the engine finds nothing, and sqlite3 may; NOT_MINE if it can't be told here.
// The pages have been looked at before (ddb_open_walk), and what was wrong with them stands in the DDB
//   x19 ddb  x20 said  x21 its statement  x22 the end of them  x23 the table's rows  x24 how many indexes have a table  x25 the answer
//   x26 an index's statement  x27 its entries  x28 II
#define XC_TABLE 96
#define XC_SAID (XC_TABLE + IT_SIZE)        /* SBUF */
#define XC_OWN (XC_SAID + 32)
#define XC_PASS (XC_OWN + 8)                /* 0: only the statements */
#define XC_FRAME (XC_OWN + 16)
FN(index_check)
    sub sp, sp, #XC_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x24, #0
    ldr x9, [x19, #DDB_ODD]
    tst x9, #DDB_ODD_PAGES
    b.ne 90f
    and x25, x9, #DDB_ODD_SPACE     // sqlite3 counts each byte of a page
    str xzr, [sp, #XC_PASS]
1:  mov x24, #0
    ldp x21, x9, [x19, #DDB_SCHEMAS]
    mov x10, #DS_SIZE
    mul x9, x9, x10
    add x22, x21, x9
    ldr x23, [x19, #DDB_TABLES]
10: cmp x21, x22
    b.hs 60f
    ldp x0, x1, [x21, #DS_TYPE_P]
    ADDR x2, ix_s_table
    mov x3, #5
    bl ix_same
    cbz x0, 50f
    add x9, sp, #XC_TABLE           // a new one
    mov x10, #0
11: str xzr, [x9, x10]
    add x10, x10, #8
    cmp x10, #IT_SIZE
    b.lo 11b
    mov x0, x21
    add x1, sp, #XC_TABLE
    bl ix_read_table
    cbz x0, 90f
    ldp x9, x10, [x23, #DTBL_ROWS]
    stp x9, x10, [sp, #(XC_TABLE + IT_ROWS)]
    add x23, x23, #DTBL_SIZE
    // Its indexes: first those of its own, as its statement has them, then the others, as sqlite_master has them
    ldr x9, [x19, #DDB_NINDEXES]
    add x9, x9, #1
    mov x10, #II_SIZE
    mul x0, x9, x10
    bl SYM(arena_alloc)
    str x0, [sp, #(XC_TABLE + IT_INDEXES)]
    ldr x9, [sp, #(XC_TABLE + IT_NSLOTS)]
    str x9, [sp, #(XC_TABLE + IT_NINDEXES)]
    str xzr, [sp, #XC_OWN]
    ldr x26, [x19, #DDB_SCHEMAS]
    ldr x27, [x19, #DDB_INDEXES]
20: cmp x26, x22
    b.hs 30f
    ldp x0, x1, [x26, #DS_TYPE_P]
    ADDR x2, ix_s_index
    mov x3, #5
    bl ix_same
    cbz x0, 28f
    ldp x0, x1, [x26, #DS_TBL_P]
    ldp x2, x3, [sp, #(XC_TABLE + IT_NAME)]
    bl ix_same
    cbz x0, 27f
    add x24, x24, #1
    ldr x9, [x26, #DS_SQL_P]
    cbnz x9, 23f
    ldp x0, x1, [x26, #DS_NAME_P]
    add x2, sp, #XC_TABLE
    bl ix_slot_of
    cbz x0, 90f
    sub x0, x0, #1
    ldr x9, [sp, #(XC_TABLE + IT_NSLOTS)]
    cmp x0, x9
    b.hs 90f
    mov x9, #II_SIZE
    mul x9, x0, x9
    ldr x10, [sp, #(XC_TABLE + IT_SLOTS)]
    add x10, x10, x9
    ldr x28, [sp, #(XC_TABLE + IT_INDEXES)]
    add x28, x28, x9
    ldr x9, [x28, #II_NAME]
    cbnz x9, 90f                    // twice
    mov x9, #0
22: ldr x11, [x10, x9]
    str x11, [x28, x9]
    add x9, x9, #8
    cmp x9, #II_SIZE
    b.lo 22b
    ldr x9, [sp, #XC_OWN]
    add x9, x9, #1
    str x9, [sp, #XC_OWN]
    b 25f
23: ldr x9, [sp, #(XC_TABLE + IT_NINDEXES)]
    mov x10, #II_SIZE
    mul x10, x9, x10
    ldr x28, [sp, #(XC_TABLE + IT_INDEXES)]
    add x28, x28, x10
    add x9, x9, #1
    str x9, [sp, #(XC_TABLE + IT_NINDEXES)]
    mov x0, x26
    add x1, sp, #XC_TABLE
    mov x2, x28
    bl ix_read_index
    cbz x0, 90f
25: ldp x9, x10, [x26, #DS_NAME_P]
    stp x9, x10, [x28, #II_NAME]
    ldp x9, x10, [x27, #DIDX_ROWS]
    stp x9, x10, [x28, #II_ROWS]
27: add x27, x27, #DIDX_SIZE
28: add x26, x26, #DS_SIZE
    b 20b
30: ldr x9, [sp, #XC_OWN]
    ldr x10, [sp, #(XC_TABLE + IT_NSLOTS)]
    cmp x9, x10
    b.ne 90f
    ldr x9, [sp, #XC_PASS]
    cbz x9, 50f
    add x0, sp, #XC_TABLE
    add x1, sp, #XC_SAID
    bl ix_rows
    tbnz x0, #63, 90f
    cmp x0, #1
    b.eq 70f
    orr x25, x25, x0
    ldr x28, [sp, #(XC_TABLE + IT_INDEXES)]
    ldr x27, [sp, #(XC_TABLE + IT_NINDEXES)]
40: cbz x27, 50f
    add x0, sp, #XC_TABLE
    mov x1, x28
    add x2, sp, #XC_SAID
    bl ix_entries
    tbnz x0, #63, 90f
    cmp x0, #1
    b.eq 70f
    orr x25, x25, x0
    add x28, x28, #II_SIZE
    sub x27, x27, #1
    b 40b
50: add x21, x21, #DS_SIZE
    b 10b
60: ldr x9, [x19, #DDB_NINDEXES]
    cmp x24, x9
    b.ne 90f
    ldr x9, [sp, #XC_PASS]
    cbnz x9, 65f
    mov x9, #1                      // all of them are understood. Then the pages come, and then the rows
    str x9, [sp, #XC_PASS]
    ldr x9, [x19, #DDB_HURT]
    cbnz x9, 62f
    ldr x9, [x19, #DDB_UNUSED]
    cbz x9, 1b
    ldr x9, [x19, #DDB_ODD]
    tst x9, #DDB_ODD_FREED
    b.eq 61f
    orr x25, x25, #2                // not for the engine then, but sqlite3 reads the database itself
    b 1b
61:
    add x0, sp, #XC_SAID
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #XC_SAID
    ADDR x1, ix_w_page
    bl SYM(doc_sb_put_c)
    add x0, sp, #XC_SAID
    ldr x1, [x19, #DDB_UNUSED]
    ADDR x2, ix_w_unused
    bl ix_say_row
    b 70f
62: add x0, sp, #XC_SAID            // it goes from table to table, and says the first thing that it finds
    mov x1, #256
    bl SYM(doc_sb_init)
    ADDR x1, ix_w_table
    ldr x9, [x19, #DDB_HURT_INDEX]
    cbz x9, 63f
    ADDR x1, ix_w_index
63: add x0, sp, #XC_SAID
    bl SYM(doc_sb_put_c)
    add x0, sp, #XC_SAID
    ldp x1, x2, [x19, #DDB_HURT_NAME]
    bl SYM(doc_sb_put)
    add x0, sp, #XC_SAID
    ADDR x1, ix_w_root
    bl SYM(doc_sb_put_c)
    add x0, sp, #XC_SAID
    ldr x1, [x19, #DDB_HURT_ROOT]
    bl SYM(doc_sb_u64)
    add x0, sp, #XC_SAID
    ADDR x1, ix_w_kind
    bl SYM(doc_sb_put_c)
    add x0, sp, #XC_SAID
    mov x1, x19
    bl SYM(ddb_put_hurt_kind)
    b 70f
65: tbnz x25, #2, 90f               // the engine names each row, which isn't ported
    mov x0, x25
    b 98f
70: ldp x9, x10, [sp, #XC_SAID]
    stp x9, x10, [x20]
    mov x0, #1
    b 98f
90: mov x0, #NOT_MINE
98: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #XC_FRAME
    ret
END(index_check)

// uint64_t index_fault_text(const STR *said, STR *out): what doctor makes of a fault: 1 a warning, 2 an error, and br's whole message
FN(index_fault_text)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48]: SBUF
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    ADDR x2, ix_f_unused
    bl ix_has
    mov x21, x0
    ldp x0, x1, [x19]
    ADDR x2, ix_f_missing
    bl ix_has
    orr x21, x21, x0
    add x0, sp, #48
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #48
    ADDR x1, ix_f_malformed
    bl SYM(doc_sb_put_c)
    add x0, sp, #48
    ldp x1, x2, [x19]
    bl SYM(doc_sb_put)
    ldp x0, x1, [x19]
    ADDR x2, ix_f_order
    bl ix_has
    cbnz x0, 1f
    ldp x0, x1, [x19]
    ADDR x2, ix_s_index
    bl ix_has
    cbz x0, 2f
    add x0, sp, #48
    ADDR x1, ix_f_hint
    bl SYM(doc_sb_put_c)
    b 2f
1:  mov x21, #1
2:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x20]
    mov x9, #2
    sub x0, x9, x21
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(index_fault_text)
RODATA
ix_f_unused:    .asciz "never used"
ix_f_missing:   .asciz "missing from index"
ix_f_order:     .asciz "out of order"
ix_f_malformed: .asciz "database disk image is malformed: "
ix_f_hint:      .ascii " (if the damage is confined to indexes, `br doctor --repair-indexes` rebuilds them after taking a snapshot"
                .asciz " and restores it if the rebuild fails)"
TEXT
.p2align 2

// ------------------------------------------------------------------ pages

BSS_SYM(g_ix_map, 8, 3)               // u8[65536]: which bytes of the page are taken

// uint64_t page_is_counted(const uint8_t *page, uint64_t head, uint64_t usable): 1 if each byte behind the beginning of its cells is in one
// cell, in one free block, or among the lost bytes that its head counts: what sqlite3 asks of every page. The cell pointers are good
//   x19 page  x20 head  x21 usable  x22 the kind  x23 cells  x24 where the pointers begin  x25 lost so far  x26 this cell
FN(page_is_counted)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    ADDR x9, SYM(g_ix_map)
    ldr x9, [x9]
    cbnz x9, 11f
    mov x0, #65536
    bl SYM(arena_alloc)
    ADDR x9, SYM(g_ix_map)
    str x0, [x9]
    mov x9, x0
11: mov x10, #0
1:  str xzr, [x9, x10]
    add x10, x10, #8
    cmp x10, x21
    b.lo 1b
    ldrb w22, [x20]
    ldrb w23, [x20, #3]
    ldrb w9, [x20, #4]
    orr w23, w9, w23, lsl #8
    add x24, x20, #8
    tbnz w22, #3, 2f                // a leaf
    add x24, x24, #4
2:  ldrb w25, [x20, #5]
    ldrb w9, [x20, #6]
    orr w25, w9, w25, lsl #8
    cbnz w25, 3f
    mov w25, #65536
3:  uxtw x25, w25
    str x25, [sp, #80]              // where they begin
    cmp x25, x21
    b.hi 90f
    sub x25, x21, x25
4:  cbz w23, 20f
    sub w23, w23, #1
    ldrb w26, [x24], #1
    ldrb w9, [x24], #1
    orr w26, w9, w26, lsl #8
    uxtw x26, w26
    // How long it is
    add x10, x19, x26
    mov x9, #0
    tbnz w22, #3, 5f
    mov x9, #4                      // the page on its left
5:  mov x11, #0                     // a varint
    mov x12, #0
6:  add x13, x10, x9
    sub x14, x13, x19
    cmp x14, x21
    b.hs 90f
    ldrb w13, [x13]
    add x9, x9, #1
    add x12, x12, #1
    cmp x12, #9
    b.eq 90f                        // as long as that: nothing that fits
    and w14, w13, #0x7f
    lsl x11, x11, #7
    orr x11, x11, x14
    tbnz w13, #7, 6b
    and w13, w22, #0x0f
    cmp w13, #5                     // a table's inner page: that was the key
    b.eq 12f
    cmp w13, #13
    b.ne 8f
    mov x12, #0
7:  add x13, x10, x9                // the rowid behind it
    sub x14, x13, x19
    cmp x14, x21
    b.hs 90f
    ldrb w13, [x13]
    add x9, x9, #1
    add x12, x12, #1
    cmp x12, #9
    b.eq 71f
    tbnz w13, #7, 7b
71: sub x12, x21, #35
    b 9f
8:  sub x12, x21, #12
    lsl x12, x12, #6
    mov x13, #255
    udiv x12, x12, x13
    sub x12, x12, #23
9:  cmp x11, x12
    b.hi 10f
    add x9, x9, x11
    b 12f
10: sub x13, x21, #12
    lsl x13, x13, #5
    mov x14, #255
    udiv x13, x13, x14
    sub x13, x13, #23               // the least
    sub x14, x21, #4
    sub x15, x11, x13
    udiv x16, x15, x14
    msub x15, x16, x14, x15
    add x15, x15, x13
    cmp x15, x12
    csel x15, x15, x13, ls
    add x9, x9, x15
    add x9, x9, #4
12: cmp x9, #4
    mov x13, #4
    csel x9, x13, x9, lo
    mov x0, x26
    mov x1, x9
    sub x25, x25, x9
    ldr x2, [sp, #80]
    mov x3, x21
    bl ix_mark
    cbz x0, 90f
    b 4b
20: // The free blocks, each behind the other
    ldrb w26, [x20, #1]
    ldrb w9, [x20, #2]
    orr w26, w9, w26, lsl #8
    cbz w26, 30f
21: uxtw x26, w26
    sub x9, x21, #4
    cmp x26, x9
    b.hi 90f
    add x10, x19, x26
    ldrb w9, [x10, #2]
    ldrb w11, [x10, #3]
    orr w1, w11, w9, lsl #8
    ldrb w9, [x10]
    ldrb w11, [x10, #1]
    orr w22, w11, w9, lsl #8        // the next one
    uxtw x1, w1
    uxtw x22, w22
    cmp x1, #4
    b.lo 90f
    sub x25, x25, x1
    add x23, x26, x1
    mov x0, x26
    ldr x2, [sp, #80]
    mov x3, x21
    bl ix_mark
    cbz x0, 90f
    cbz x22, 30f
    add x23, x23, #3
    cmp x22, x23
    b.ls 90f
    mov x26, x22
    b 21b
30: ldrb w9, [x20, #7]
    cmp x25, x9
    cset x0, eq
    b 98f
90: mov x0, #0
98: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(page_is_counted)

// ix_mark(at, n, least, usable) -> 1 if none of these bytes was taken before, and they are now
ix_mark:
    cmp x0, x2
    b.lo 9f
    add x1, x0, x1
    cmp x1, x3
    b.hi 9f
    ADDR x9, SYM(g_ix_map)
    ldr x9, [x9]
    mov w10, #1
1:  cmp x0, x1
    b.hs 8f
    ldrb w11, [x9, x0]
    cbnz w11, 9f
    strb w10, [x9, x0]
    add x0, x0, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// rows_slot(DTBL *) -> 0 or NOT_MINE: what L_row_slot of db.S does, for rows that are values already. The NULL's own length is 1 then
FN(rows_slot)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x23, #5
    ldp x0, x1, [x19, #DTBL_NAME_P]
    ADDR x2, ix_t_comments
    mov x3, #8
    bl ix_same
    cbnz x0, 1f
    mov x23, #11
    ldp x0, x1, [x19, #DTBL_NAME_P]
    ADDR x2, ix_t_events
    mov x3, #6
    bl ix_same
    cbz x0, 7f
1:  ldp x20, x21, [x19, #DTBL_ROWS]
2:  cbz x21, 7f
    ldp x9, x10, [x20, #DROW_VALS]
    cbz x10, 6f
    cmp x10, x23
    b.hs 6f
    ldr x11, [x9]
    cmp x11, #DB_VAL_FLOAT
    b.ls 6f
    cmp x10, #8
    b.eq 9f
    add x0, x10, #1
    mov x9, #DV_SIZE
    mul x0, x0, x9
    bl SYM(arena_alloc)
    ldp x9, x10, [x20, #DROW_VALS]
    add x11, x10, #1
    stp x0, x11, [x20, #DROW_VALS]
    stp xzr, xzr, [x0], #16
    mov x11, #1
    str x11, [x0], #8
3:  cbz x10, 6f
    ldp x11, x12, [x9], #16
    ldr x13, [x9], #8
    stp x11, x12, [x0], #16
    str x13, [x0], #8
    sub x10, x10, #1
    b 3b
6:  add x20, x20, #DROW_SIZE
    sub x21, x21, #1
    b 2b
7:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(rows_slot)

// issues_known(const DDB *, version) -> 1 or 0
#define NC_FRAME (112 + IT_SIZE)
FN(issues_known)
    sub sp, sp, #NC_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #96]: IT
    mov w24, w1
    ldp x19, x20, [x0, #DDB_SCHEMAS]
1:  cbz x20, 90f
    ldp x0, x1, [x19, #DS_NAME_P]
    ADDR x2, ix_t_issues
    mov x3, #6
    bl ix_same
    cbnz x0, 2f
    add x19, x19, #DS_SIZE
    sub x20, x20, #1
    b 1b
2:  add x9, sp, #96
    mov x10, #0
3:  str xzr, [x9, x10]
    add x10, x10, #8
    cmp x10, #IT_SIZE
    b.lo 3b
    mov x0, x19
    add x1, sp, #96
    bl ix_read_table
    cbz x0, 90f
    ldp x19, x20, [sp, #(96 + IT_COLS)]
    ADDR x21, ix_t_columns
4:  cbz x20, 80f
    cmp w24, #13
    b.hs 5f
    ADDR x21, ix_t_columns          // such an old one is made anew if they stand otherwise
5:  mov x22, #0
6:  ldrb w9, [x21, x22]
    cmp w9, #32
    b.ls 7f
    add x22, x22, #1
    b 6b
7:  cbz x22, 90f                    // none is left
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [x19, #IC_NAME]
    add x21, x21, x22
    ldrb w9, [x21]
    cmp w9, #32
    cinc x21, x21, eq
    bl ix_same
    cbz x0, 5b
    add x19, x19, #IC_SIZE
    sub x20, x20, #1
    b 4b
80: mov x0, #1
    b 98f
90: mov x0, #0
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #NC_FRAME
    ret
END(issues_known)

// null_count(DDB *, table, column: texts with a NUL) -> how many of its rows have a NULL there, 0 if there is no such table or column. NOT_MINE
FN(null_count)
    sub sp, sp, #NC_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: the column    [sp, #72]: DB_VAL    [sp, #96]: IT
    str x2, [sp, #64]
    mov x24, #0
    ldp x19, x20, [x0, #DDB_SCHEMAS]
    ldr x23, [x0, #DDB_TABLES]
    mov x0, x1
    bl ix_clen
    mov x21, x0
    mov x22, x1
1:  cbz x20, 80f
    ldp x0, x1, [x19, #DS_TYPE_P]
    ADDR x2, ix_s_table
    mov x3, #5
    bl ix_same
    cbz x0, 2f
    ldp x0, x1, [x19, #DS_NAME_P]
    mov x2, x21
    mov x3, x22
    bl ix_same
    cbnz x0, 3f
    add x23, x23, #DTBL_SIZE
2:  add x19, x19, #DS_SIZE
    sub x20, x20, #1
    b 1b
3:  add x9, sp, #96
    mov x10, #0
31: str xzr, [x9, x10]
    add x10, x10, #8
    cmp x10, #IT_SIZE
    b.lo 31b
    mov x0, x19
    add x1, sp, #96
    bl ix_read_table
    cbz x0, 90f
    ldr x0, [sp, #64]
    bl ix_clen
    mov x2, x1
    mov x1, x0
    add x0, sp, #96
    bl ix_column
    tbnz x0, #63, 80f
    mov x22, x0
    ldp x19, x20, [x23, #DTBL_ROWS]
4:  cbz x20, 80f
    add x0, sp, #96
    mov x1, x19
    mov x2, x22
    add x3, sp, #72
    bl ix_cell
    cbnz x0, 90f
    ldr x9, [sp, #72]
    cmp x9, #0
    cinc x24, x24, eq
    add x19, x19, #DROW_SIZE
    sub x20, x20, #1
    b 4b
80: mov x0, x24
    b 98f
90: mov x0, #NOT_MINE
98: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #NC_FRAME
    ret
END(null_count)

NOTE_STACK
