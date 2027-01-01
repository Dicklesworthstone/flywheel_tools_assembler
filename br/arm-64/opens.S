// opens.S (arm64): can `br` open its own copy of a database? `doctor` lets it, to compare the tracker with issues.jsonl (cli/commands/doctor.rs, check_sync_metadata), and when it
// can't, only the changed issues count. On the way it brings the copy to today's schema (storage/schema.rs, apply_schema), and then every table and index of its own has to be as it
// makes them, and none of its tables may have an index that it doesn't know (runtime_schema_compatible). It says nothing where only this last test fails.
#include "asm.h"
#include "layout.h"
#include "db.h"
#include "ddb.h"

// a line of newdb_master_table
#define ME_TBL      16
#define ME_SQL      24

// what was seen
#define OP_SPOILS   1                   // something that no step takes away, so br can't open it, without a word
#define OP_UNKNOWN  2                   // something of which it isn't known
#define OP_LOUD     4                   // br may stop at an earlier step, with words that aren't ported
#define OP_DEPS     8                   // `dependencies` has an index that isn't br's
#define OP_REBUILT  16                  // `issues` lacks one of today's columns, so that br makes it anew, with its indexes
#define OP_ALIKE    32                  // `issues` has the last of them, all are br's own, and yet it isn't as br makes it
#define OP_SHAPE    64                  // `dependencies` has a form that br may not take
#define OP_PAIRS    128                 // it is as before 19, so br makes it anew

RODATA
op_mended:                              // tables that came later. Each with its length in front, and the schema whose step tests their indexes, too (0: none does)
    .byte 14, 0
    .ascii "close_metadata"
    .byte 12, 0
    .ascii "gate_results"
    .byte 19, 15
    .ascii "gate_result_history"
    .byte 19, 16
    .ascii "capacity_exemptions"
    .byte 26, 16
    .ascii "capacity_exemption_history"
    .byte 18, 17
    .ascii "capacity_occupancy"
    .byte 0
op_not_null:                            // what a new `issues` takes no NULL for
    .asciz "id"
    .asciz "title"
    .asciz "description"
    .asciz "design"
    .asciz "acceptance_criteria"
    .asciz "notes"
    .asciz "status"
    .asciz "priority"
    .asciz "issue_type"
    .asciz "created_at"
    .asciz "updated_at"
    .asciz "source_repo"
    .asciz "ephemeral"
    .asciz "pinned"
    .asciz "is_template"
    .byte 0
op_sql_words:                           // words of an index that aren't columns
    .asciz " create unique index on where and or not is null in if exists asc desc binary collate "
op_c_issues:    .asciz "issues"
op_c_config:    .asciz "config"
op_c_metadata:  .asciz "metadata"
op_c_key:       .asciz "key"
op_c_value:     .asciz "value"
TEXT_LIT op_table,     "table"
TEXT_LIT op_index,     "index"
TEXT_LIT op_trigger,   "trigger"
TEXT_LIT op_issues,    "issues"
TEXT_LIT op_deps,      "dependencies"
TEXT_LIT op_config,    "config"
TEXT_LIT op_metadata,  "metadata"
TEXT_LIT op_cache,     "blocked_issues_cache"
TEXT_LIT op_events,    "events"
TEXT_LIT op_labels,    "labels"
TEXT_LIT op_sqlite,    "sqlite_"
TEXT_LIT op_old_label, "idx_labels_issue_id"
TEXT_LIT op_old_dep1,  "idx_dependencies_issue_id"
TEXT_LIT op_old_dep2,  "idx_dependencies_depends_on_id"
TEXT_LIT op_old_dep3,  "idx_dependencies_composite"
TEXT_LIT op_key_c,     "idx_config_key"
TEXT_LIT op_key_m,     "idx_metadata_key"
TEXT_LIT op_tmp,       "_rebuild_tmp"
TEXT_LIT op_stage,     "dependencies_v19_stage"
TEXT_LIT op_exists,    "ifnotexists"
TEXT_LIT op_wit_a,     "schema-19.contract-"
TEXT_LIT op_wit_b,     ".cookie-"
// in small letters, without spaces, quotes and parentheses
TEXT_LIT op_p_last,    "prerequisites"
TEXT_LIT op_p_title,   "checklengthtitle<=500"
TEXT_LIT op_p_prio,    "checkpriority>=0andpriority<=4"
TEXT_LIT op_p_closed,  "checkstatus=closedandclosed_atisnotnullorstatus=tombstoneorstatusnotinclosed,tombstoneandclosed_atisnull"
TEXT_LIT op_p_json,    "blocked_by_json"
TEXT_LIT op_p_rowid,   "withoutrowid"
TEXT_LIT op_p_refs,    "referencesdependencies"
TEXT_LIT op_p_agent,   "agent_nametext,harnesstext,modeltext,"
TEXT_LIT op_p_pair,    "createtabledependenciesissue_idtextnotnull,depends_on_idtextnotnull,typetextnotnulldefaultblocks,created_atdatetimenotnulldefaultcurrent_timestamp,created_bytextnotnulldefault,metadatatextdefault{},thread_idtextdefault,primarykeyissue_id,depends_on_id,foreignkeyissue_idreferencesissuesidondeletecascade"
TEXT_LIT op_p_kvc,     "createtableconfigkeytextprimarykey,valuetextnotnull"
TEXT_LIT op_p_kvm,     "createtablemetadatakeytextprimarykey,valuetextnotnull"
TEXT
.p2align 2

// op_plain(text, its length) -> x0 the same in small letters, without spaces, quotes, parentheses, remarks and "if not exists", x1 its length
//   x19 text  x20 what is left of it  x21 what comes out
op_plain:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x1, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x10, #0
1:  cbz x20, 9f
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne 3f
    cmp x20, #2
    b.lo 3f
    ldrb w11, [x19, #1]
    cmp w11, #'-'
    b.ne 3f
2:  add x19, x19, #1                    // a remark, to the end of the line
    sub x20, x20, #1
    cbz x20, 9f
    ldrb w9, [x19]
    cmp w9, #10
    b.ne 2b
    b 8f
3:  cmp w9, #' '
    b.ls 8f
    cmp w9, #'"'
    b.eq 8f
    cmp w9, #'`'
    b.eq 8f
    cmp w9, #'['
    b.eq 8f
    cmp w9, #']'
    b.eq 8f
    cmp w9, #'('
    b.eq 8f
    cmp w9, #')'
    b.eq 8f
    cmp w9, #';'
    b.eq 8f
    cmp w9, #39
    b.eq 8f
    sub w11, w9, #'A'
    cmp w11, #26
    b.hs 4f
    add w9, w9, #32
4:  strb w9, [x21, x10]
    add x10, x10, #1
    ADDR x11, op_exists
    mov x12, #op_exists_len
    cmp x10, x12
    b.lo 8f
    sub x14, x10, x12
    add x14, x21, x14
    mov x15, #0
5:  ldrb w13, [x14, x15]
    ldrb w9, [x11, x15]
    cmp w13, w9
    b.ne 8f
    add x15, x15, #1
    cmp x15, x12
    b.lo 5b
    sub x10, x10, x12
8:  add x19, x19, #1
    sub x20, x20, #1
    b 1b
9:  mov x0, x21
    mov x1, x10
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// op_has(text, its length, what is looked for, its length) -> the place behind it, or 0
//   no calls, and only x0 to x12
op_has:
    cbz x3, 8f
1:  cmp x1, x3
    b.lo 8f
    mov x9, #0
2:  ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    cmp w10, w11
    b.ne 3f
    add x9, x9, #1
    cmp x9, x3
    b.lo 2b
    add x0, x0, x3
    ret
3:  add x0, x0, #1
    sub x1, x1, #1
    b 1b
8:  mov x0, #0
    ret

// op_is(text, its length, another, its length) -> 1 if they are the same
//   no calls, and only x0 to x11
op_is:
    cmp x1, x3
    b.ne 8f
    mov x9, #0
1:  cmp x9, x1
    b.hs 7f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    cmp w10, w11
    b.eq 1b
8:  mov x0, #0
    ret
7:  mov x0, #1
    ret

// op_row(const DDB *, name, its length, 1 for an index or 0 for a table) -> its row of the schema, or 0
//   x19 row  x20 rows left  x21 name  x22 len  x23 kind
op_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0, #DDB_SCHEMAS]
    mov x21, x1
    mov x22, x2
    mov x23, x3
1:  cbz x20, 8f
    ldp x0, x1, [x19, #DS_NAME_P]
    mov x2, x21
    mov x3, x22
    bl op_is
    cbz x0, 2f
    ldp x0, x1, [x19, #DS_TYPE_P]
    ADDR x2, op_table
    ADDR x9, op_index
    cmp x23, #0
    csel x2, x9, x2, ne
    mov x3, #5
    bl op_is
    cbnz x0, 3f
2:  add x19, x19, #DS_SIZE
    sub x20, x20, #1
    b 1b
3:  mov x0, x19
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// op_own(row of the schema, 1 for an index or 0 for a table) -> 1 it says what br's own says, 0 it says something else, -1 br has none of this name
//   x19 row  x20 br's text  x21 its length
op_own:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x2, x1
    ldp x0, x1, [x19, #DS_NAME_P]
    bl SYM(newdb_own_row)
    cbz x0, 8f
    mov x22, x0
    ldr x0, [x22, #ME_TBL]              // an index of that name, on that table
    bl SYM(c_length)
    mov x3, x0
    ldr x2, [x22, #ME_TBL]
    ldp x0, x1, [x19, #DS_TBL_P]
    bl op_is
    cbz x0, 9f
    ldr x20, [x22, #ME_SQL]
    mov x0, #0
    cbz x20, 9f
    mov x0, x20
    bl SYM(c_length)
    mov x1, x0
    mov x0, x20
    bl op_plain
    mov x20, x0
    mov x21, x1
    ldp x0, x1, [x19, #DS_SQL_P]
    bl op_plain
    mov x2, x20
    mov x3, x21
    bl op_is
    b 9f
8:  mov x0, #-1
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// op_table_own(const DDB *, name of a table, its length) -> 1 if it is there, as br makes it
op_table_own:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x3, #0
    bl op_row
    cbz x0, 9f
    mov x1, #0
    bl op_own
    cmp x0, #1
    cset x0, eq
9:  ldp x29, x30, [sp], #16
    ret

// op_verdict(row, with br's name and other words) -> OP_SPOILS if it can't be the same in other words, OP_UNKNOWN otherwise
op_verdict:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(row_spoils)
    cmp x0, #1
    mov x9, #OP_SPOILS
    mov x0, #OP_UNKNOWN
    csel x0, x9, x0, eq
    ldp x29, x30, [sp], #16
    ret

// op_later(name of a table, its length) -> x0 1 if it is one of those that came later, x1 the schema whose step looks at its indexes
//   x19 name  x20 len  x21 the list
op_later:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, op_mended
1:  ldrb w3, [x21]
    cbz w3, 8f
    mov x0, x19
    mov x1, x20
    add x2, x21, #2
    bl op_is
    cbnz x0, 7f
    ldrb w9, [x21]
    add x21, x21, x9
    add x21, x21, #2
    b 1b
7:  ldrb w1, [x21, #1]
    b 9f
8:  mov x0, #0
    mov x1, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// op_words_fit(row of an index of `issues` that isn't br's) -> 1 if it can be made again on a new `issues`: each word in it is one of SQL's, its own name or a column of today's
//   x19 text  x20 bytes left  x21 a word  x22 its length  x23 row  x24 br's own `issues`  x25 its length
op_words_fit:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80]: a word, with a space on each side
    mov x23, x0
    ldp x0, x1, [x23, #DS_NAME_P]
    mov x3, #op_sqlite_len
    cmp x1, x3
    b.lo 1f
    mov x1, #op_sqlite_len
    ADDR x2, op_sqlite
    mov x3, #op_sqlite_len
    bl op_is
    cbnz x0, 8f                         // nobody but the engine may make one of that name
1:  ADDR x0, op_issues
    mov x1, #op_issues_len
    mov x2, #0
    bl SYM(newdb_own_row)
    cbz x0, 8f
    ldr x24, [x0, #ME_SQL]
    mov x0, x24
    bl SYM(c_length)
    mov x25, x0
    ldp x19, x20, [x23, #DS_SQL_P]
2:  cbz x20, 7f
    ldrb w9, [x19]
    cmp w9, #39
    b.ne 4f
3:  add x19, x19, #1                    // a text: to its end
    sub x20, x20, #1
    cbz x20, 8f
    ldrb w9, [x19]
    cmp w9, #39
    b.ne 3b
    b 6f
4:  mov x21, x19
    mov x22, #0
    add x12, sp, #80
    mov w9, #' '
    strb w9, [x12], #1
41: cbz x20, 5f
    ldrb w9, [x19]
    orr w10, w9, #32
    sub w11, w10, #'a'
    cmp w11, #26
    b.lo 42f
    cmp w9, #'_'
    b.eq 43f
    sub w11, w9, #'0'
    cmp w11, #10
    b.hs 5f
    cbz x22, 6f                         // a number
    b 43f
42: mov w9, w10
43: cmp x22, #60
    b.hs 8f
    strb w9, [x12], #1
    add x22, x22, #1
    add x19, x19, #1
    sub x20, x20, #1
    b 41b
5:  cbz x22, 6f
    mov w9, #' '
    strb w9, [x12]
    ADDR x0, op_sql_words
    mov x1, #86
    add x2, sp, #80
    add x3, x22, #2
    bl op_has
    cbnz x0, 2b
    mov x0, x21
    mov x1, x22
    ldp x2, x3, [x23, #DS_NAME_P]
    bl op_is
    cbnz x0, 2b
    mov x0, x24                         // br's own text has a space in front of each column and behind it
    mov x1, x25
    add x2, sp, #80
    add x3, x22, #2
    bl op_has
    cbnz x0, 2b
    add x2, sp, #81
    mov x0, x2
    mov x1, x22
    ADDR x2, op_issues
    mov x3, #op_issues_len
    bl op_is
    cbnz x0, 2b
    b 8f
6:  add x19, x19, #1
    sub x20, x20, #1
    b 2b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// op_rows_fit(const DDB *, row of `issues`) -> 1 if each of its rows can go into a new `issues`: it asks for the same already, and there is no NULL where none may be
//   x19 ddb  x20 its text  x21 its length  x22 column
op_rows_fit:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldp x0, x1, [x1, #DS_SQL_P]
    bl op_plain
    mov x20, x0
    mov x21, x1
    ADDR x2, op_p_title
    mov x3, #op_p_title_len
    bl op_has
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    ADDR x2, op_p_prio
    mov x3, #op_p_prio_len
    bl op_has
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    ADDR x2, op_p_closed
    mov x3, #op_p_closed_len
    bl op_has
    cbz x0, 9f
    mov x0, x20
    mov x1, x21
    ADDR x2, op_p_rowid
    mov x3, #op_p_rowid_len
    bl op_has
    cbnz x0, 8f
    ADDR x22, op_not_null
1:  ldrb w9, [x22]
    cbz w9, 7f
    mov x0, x19
    ADDR x1, op_c_issues
    mov x2, x22
    bl SYM(null_count)
    cbnz x0, 8f
2:  ldrb w9, [x22], #1
    cbnz w9, 2b
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// op_deps_fit(const DDB *) -> 1 if each row of `dependencies` belongs to an issue: a new one takes no other
//   x19 the ids  x20 how many  x21 row  x22 rows left  x23 table  x24 tables left. Then x23, x24 where to look for an id
op_deps_fit:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64]: ddb  [sp, #72]: const STR *: a dependency's issue  [sp, #80]: the place in the middle
    str x0, [sp, #64]
    mov x20, #0
    ldp x23, x24, [x0, #DDB_TABLES]
1:  cbz x24, 4f
    ldp x0, x1, [x23, #DTBL_NAME_P]
    ADDR x2, op_issues
    mov x3, #op_issues_len
    bl op_is
    cbnz x0, 2f
    add x23, x23, #DTBL_SIZE
    sub x24, x24, #1
    b 1b
2:  ldp x21, x22, [x23, #DTBL_ROWS]
    lsl x0, x22, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x19, x0
3:  cbz x22, 4f
    ldr x9, [x21, #DROW_NCOLS]
    cbz x9, 8f
    ldr x9, [x21, #DROW_VALS]
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    ldp x10, x11, [x9, #DV_PTR]
    add x9, x19, x20, lsl #4
    stp x10, x11, [x9]
    add x20, x20, #1
    add x21, x21, #DROW_SIZE
    sub x22, x22, #1
    b 3b
4:  cbz x20, 5f
    mov x0, x19
    mov x1, x20
    bl SYM(strs_sort)
5:  ldr x0, [sp, #64]
    ldp x23, x24, [x0, #DDB_TABLES]
51: cbz x24, 7f
    ldp x0, x1, [x23, #DTBL_NAME_P]
    ADDR x2, op_deps
    mov x3, #op_deps_len
    bl op_is
    cbnz x0, 6f
    add x23, x23, #DTBL_SIZE
    sub x24, x24, #1
    b 51b
6:  ldp x21, x22, [x23, #DTBL_ROWS]
61: cbz x22, 7f
    ldr x9, [x21, #DROW_NCOLS]
    cbz x9, 8f
    ldr x9, [x21, #DROW_VALS]
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_TEXT
    b.ne 8f
    add x9, x9, #DV_PTR
    str x9, [sp, #72]
    mov x23, #0
    mov x24, x20
62: cmp x23, x24
    b.hs 8f
    add x0, x23, x24
    lsr x0, x0, #1
    str x0, [sp, #80]
    add x0, x19, x0, lsl #4
    ldr x1, [sp, #72]
    bl SYM(k_compare)
    ldr x9, [sp, #80]
    cbz x0, 64f
    tbnz x0, #63, 63f
    mov x24, x9
    b 62b
63: add x23, x9, #1
    b 62b
64: add x21, x21, #DROW_SIZE
    sub x22, x22, #1
    b 61b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// op_attested(const DDB *, const STR *witness) -> 1 if br has already found this very schema right, and wrote so down
//   x19 witness, x20 its length  x21 cookie
op_attested:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ldr w21, [x0, #DDB_SCHEMA_COOKIE]
    ldp x19, x20, [x1]
    cmp x20, #(op_wit_a_len + op_wit_b_len)
    b.ls 8f
    mov x0, x19
    mov x1, #op_wit_a_len
    ADDR x2, op_wit_a
    mov x3, #op_wit_a_len
    bl op_is
    cbz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, op_wit_b
    mov x3, #op_wit_b_len
    bl op_has
    cbz x0, 8f
    sub x9, x0, x19                     // its number, to the end
    sub x9, x20, x9
    cbz x9, 8f
    cmp x9, #10
    b.hi 8f
    mov x10, #0
    mov w12, #10
1:  ldrb w11, [x0], #1
    sub w11, w11, #'0'
    cmp w11, #10
    b.hs 8f
    mul x10, x10, x12
    add x10, x10, x11
    sub x9, x9, #1
    cbnz x9, 1b
    cmp x10, x21
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t snapshot_opens(const DDB *ddb, const STR *witness): what becomes of a database when br opens its copy. witness: its word for its schema (metadata)
//   0 br can't open it, and says nothing. 1 it opens. 2 which of the two isn't known. 3 br can't, as the step to schema 19 doesn't take an index of `dependencies`, and says so.
//   NOT_MINE: it may stop somewhere else, and say so
//   x19 ddb  x20 row  x21 rows left  x22 version  x23 what was seen  x24 the row of `issues`  x25, x26 a table's name
FN(snapshot_opens)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80]: STR text
    mov x19, x0
    ldr w22, [x19, #DDB_EFF_UVER]
    mov x23, #0
    cmp w22, #19
    b.ne 1f
    bl op_attested
    cbnz x0, 91f
1:  ldp x20, x21, [x19, #DDB_SCHEMAS]
2:  cbz x21, 3f
    ldp x0, x1, [x20, #DS_TYPE_P]
    ADDR x2, op_trigger
    mov x3, #op_trigger_len
    bl op_is
    cbnz x0, 90f                        // that is the first thing it looks for
    add x20, x20, #DS_SIZE
    sub x21, x21, #1
    b 2b
3:  mov x0, x19
    ADDR x1, op_issues
    mov x2, #op_issues_len
    mov x3, #0
    bl op_row
    mov x24, x0
    cbz x0, 92f
    mov x1, #0
    bl op_own
    cmp x0, #1
    b.eq 4f
    ldp x0, x1, [x24, #DS_SQL_P]
    bl op_plain
    ADDR x2, op_p_last
    mov x3, #op_p_last_len
    bl op_has
    mov x23, #OP_REBUILT
    cbz x0, 4f
    mov x0, x19
    mov w1, #19
    bl SYM(issues_known)
    cbz x0, 4f                          // it has one that isn't br's, or in another place
    mov x23, #OP_ALIKE
4:  ldp x20, x21, [x19, #DDB_SCHEMAS]
5:  cbz x21, 70f
    ldp x0, x1, [x20, #DS_NAME_P]
    ADDR x2, op_tmp
    mov x3, #op_tmp_len
    bl op_has
    cbz x0, 51f
    ldp x9, x10, [x20, #DS_NAME_P]      // a table that it needs for a step is there. Their names end so
    add x9, x9, x10
    cmp x0, x9
    b.eq 60f
51: ldp x0, x1, [x20, #DS_NAME_P]
    ADDR x2, op_stage
    mov x3, #op_stage_len
    bl op_is
    cbnz x0, 60f
    ldr x9, [x20, #DS_SQL_P]
    cbz x9, 69f                         // the engine's own
    ldp x25, x26, [x20, #DS_TBL_P]
    ldp x0, x1, [x20, #DS_TYPE_P]
    ADDR x2, op_index
    mov x3, #op_index_len
    bl op_is
    cbnz x0, 30f
    ldp x0, x1, [x20, #DS_TYPE_P]
    ADDR x2, op_table
    mov x3, #op_table_len
    bl op_is
    cbz x0, 69f                         // a view

    // a table
    mov x0, x20
    mov x1, #0
    bl op_own
    cmp x0, #1
    b.eq 69f
    tbz x0, #63, 10f
    cmp w22, #19                        // not one of br's
    b.eq 69f
    ldp x0, x1, [x20, #DS_SQL_P]
    bl op_plain
    ADDR x2, op_p_refs
    mov x3, #op_p_refs_len
    bl op_has
    cbnz x0, 60f
    b 69f
10: mov x0, x25
    mov x1, x26
    ADDR x2, op_issues
    mov x3, #op_issues_len
    bl op_is
    cbnz x0, 69f                        // that was looked at
    mov x0, x25
    mov x1, x26
    bl op_later
    cbnz x0, 60f                        // br puts columns behind those, or doesn't, with words
    mov x0, x25
    mov x1, x26
    ADDR x2, op_deps
    mov x3, #op_deps_len
    bl op_is
    cbz x0, 12f
    cmp w22, #19
    b.eq 68f
    ldp x0, x1, [x20, #DS_SQL_P]
    bl op_plain
    ADDR x2, op_p_pair
    mov x3, #op_p_pair_len
    bl op_is
    mov x9, #OP_PAIRS                   // as it was before 19: made anew
    mov x10, #OP_SHAPE
    cmp x0, #0
    csel x9, x9, x10, ne
    orr x23, x23, x9
    b 69f
12: ldp x0, x1, [x20, #DS_SQL_P]        // the two tables of keys: made anew if the key is their primary key, or its index is missing
    bl op_plain
    stp x0, x1, [sp, #80]
    ADDR x2, op_p_kvc
    mov x3, #op_p_kvc_len
    bl op_is
    ADDR x10, op_c_config
    cbnz x0, 13f
    ldp x0, x1, [sp, #80]
    ADDR x2, op_p_kvm
    mov x3, #op_p_kvm_len
    bl op_is
    ADDR x10, op_c_metadata
    cbz x0, 14f
13: mov x25, x10
    mov x0, x19
    mov x1, x25
    ADDR x2, op_c_key
    bl SYM(null_count)
    cbnz x0, 60f
    mov x0, x19
    mov x1, x25
    ADDR x2, op_c_value
    bl SYM(null_count)
    cbnz x0, 60f
    b 69f
14: mov x0, x25
    mov x1, x26
    ADDR x2, op_events
    mov x3, #op_events_len
    bl op_is
    cbz x0, 15f
    mov x0, x20                         // before 13 it had no word for who had done it
    bl op_events_old
    cbnz x0, 69f
    b 68f
15: mov x0, x25
    mov x1, x26
    ADDR x2, op_cache
    mov x3, #op_cache_len
    bl op_is
    cbz x0, 68f
    ldp x0, x1, [x20, #DS_SQL_P]        // with that old column it is thrown away and made anew
    bl op_plain
    ADDR x2, op_p_json
    mov x3, #op_p_json_len
    bl op_has
    cbnz x0, 69f
    b 68f

    // an index
30: mov x0, x25
    mov x1, x26
    mov x2, #0
    bl SYM(newdb_own_row)
    cbz x0, 69f                         // of somebody else's table
    mov x0, x20
    mov x1, #1
    bl op_own
    cmp x0, #1
    b.eq 69f
    mov x26, x0                         // 0: br's name with other words. -1: not br's name
    mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    ADDR x2, op_issues
    mov x3, #op_issues_len
    bl op_is
    cbz x0, 40f
    tbnz x26, #63, 32f
    tbnz x23, #4, 69f                   // made anew
    tbnz x23, #5, 61f
    cmp w22, #5
    b.lo 61f
    b 68f
32: orr x23, x23, #OP_SPOILS
    tst x23, #(OP_REBUILT | OP_ALIKE)
    b.eq 69f
    mov x0, x20
    bl op_words_fit
    cbz x0, 60f
    b 69f
40: mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    ADDR x2, op_deps
    mov x3, #op_deps_len
    bl op_is
    cbz x0, 45f
    cmp w22, #19
    b.eq 42f
    tbz x26, #63, 41f
    orr x23, x23, #OP_DEPS
    b 69f
41: mov x0, x19                         // the table is made anew with them, if it is still as it was before 19
    ADDR x1, op_deps
    mov x2, #op_deps_len
    bl op_table_own
    cbnz x0, 61f
    b 69f
42: tbz x26, #63, 68f
    ldp x0, x1, [x20, #DS_NAME_P]       // three old ones are taken away
    ADDR x2, op_old_dep1
    mov x3, #op_old_dep1_len
    bl op_is
    cbnz x0, 69f
    ldp x0, x1, [x20, #DS_NAME_P]
    ADDR x2, op_old_dep2
    mov x3, #op_old_dep2_len
    bl op_is
    cbnz x0, 69f
    ldp x0, x1, [x20, #DS_NAME_P]
    ADDR x2, op_old_dep3
    mov x3, #op_old_dep3_len
    bl op_is
    cbnz x0, 69f
    b 62f
45: ldp x0, x1, [x20, #DS_NAME_P]
    ADDR x2, op_old_label
    mov x3, #op_old_label_len
    bl op_is
    cbnz x0, 69f
    mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    ADDR x2, op_config
    mov x3, #op_config_len
    bl op_is
    ADDR x1, op_key_c
    mov x2, #op_key_c_len
    cbnz x0, 46f
    mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    ADDR x2, op_metadata
    mov x3, #op_metadata_len
    bl op_is
    ADDR x1, op_key_m
    mov x2, #op_key_m_len
    cbz x0, 47f
46: mov x0, x19                         // it goes with the table, if that is made anew
    mov x3, #1
    bl op_row
    cbz x0, 61f
    b 48f
47: mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    ADDR x2, op_cache
    mov x3, #op_cache_len
    bl op_is
    cbz x0, 49f
48: mov x0, x19
    mov x1, x25
    ldr x2, [x20, #DS_TBL_N]
    bl op_table_own
    cbz x0, 61f
    b 62f
49: mov x0, x25
    ldr x1, [x20, #DS_TBL_N]
    bl op_later
    cbz x0, 62f
    cmp w22, w1
    b.lo 60f
    b 62f

60: orr x23, x23, #OP_LOUD
    b 69f
61: orr x23, x23, #OP_UNKNOWN
    b 69f
62: tbz x26, #63, 68f
    orr x23, x23, #OP_SPOILS
    b 69f
68: mov x0, x20
    bl op_verdict
    orr x23, x23, x0
69: add x20, x20, #DS_SIZE
    sub x21, x21, #1
    b 5b

70: tst x23, #(OP_REBUILT | OP_ALIKE)
    b.eq 71f
    mov x0, x19
    mov x1, x24
    bl op_rows_fit
    cbnz x0, 71f
    orr x23, x23, #OP_LOUD
71: tbz x23, #5, 72f                    // it has all columns, and yet not br's words
    orr x23, x23, #OP_UNKNOWN
    cmp w22, #18
    b.hs 72f
    orr x23, x23, #OP_LOUD
72: mov x0, #NOT_MINE
    tbnz x23, #2, 99f
    mov x0, #3
    tbnz x23, #3, 99f
    mov x0, #NOT_MINE
    tbnz x23, #6, 99f
    tbz x23, #7, 73f
    mov x0, x19
    bl op_deps_fit
    mov x9, x0
    mov x0, #NOT_MINE
    cbz x9, 99f
73:
    tbnz x23, #0, 90f
    tbnz x23, #1, 92f
91: mov x0, #1
    b 99f
92: mov x0, #2
    b 99f
90: mov x0, #0
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(snapshot_opens)

// op_events_old(row of `events`) -> 1 if it is br's own but for the three columns that schema 13 puts behind the others
//   x19 its text  x20 its length  x21 br's  x22 its length  x23 what stands in front of the three
op_events_old:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x0, x1, [x0, #DS_SQL_P]
    bl op_plain
    mov x19, x0
    mov x20, x1
    ADDR x0, op_events
    mov x1, #op_events_len
    mov x2, #0
    bl SYM(newdb_own_row)
    cbz x0, 9f
    ldr x21, [x0, #ME_SQL]
    mov x0, x21
    bl SYM(c_length)
    mov x1, x0
    mov x0, x21
    bl op_plain
    mov x21, x0
    mov x22, x1
    ADDR x2, op_p_agent
    mov x3, #op_p_agent_len
    bl op_has
    cbz x0, 9f
    mov x9, #op_p_agent_len
    sub x23, x0, x21                    // to their beginning
    sub x23, x23, x9
    sub x9, x22, x9
    cmp x9, x20
    b.ne 8f
    mov x2, x0
    add x0, x19, x23
    sub x1, x20, x23
    mov x3, x1
    bl op_is
    cbz x0, 9f
    mov x0, x19
    mov x1, x23
    mov x2, x21
    mov x3, x1
    bl op_is
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
NOTE_STACK
