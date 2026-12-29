// limits.S (arm64): how full each limit of `workflow.capacity` in policy.yaml is (capacity_snapshot in storage/sqlite.rs, CapacityStat in
// format/output.rs), as stats tells it: as JSON, as a table and in its panel. policy.S counts; here is what stands in the database, which are
// the exemptions and who works on what.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "db.h"
#include "panel.h"

// POLICY_CAP_CTX in api.h
#define LC_SET 0
#define LC_OCC 24
#define LC_NOCC 32
#define LC_EXEMPTS 40
#define LC_NEXEMPTS 48
#define LC_NOW 104
#define LC_SIZE 112

// POLICY_CAP_OCC and POLICY_CAP_EXEMPT. Here each stands behind the address of the one before it, until all of them are there
#define LO_ISSUE 0
#define LO_ACTOR 16
#define LO_HARNESS 32
#define LO_SESSION 48
#define LO_SIZE 64
#define LE_ISSUE 0
#define LE_KIND 16
#define LE_NAME 32
#define LE_PROVIDER 48
#define LE_EXPIRES 64
#define LE_SIZE 80

// POLICY_CAP_WARN, what a row of it has
#define LR_KIND 48
#define LR_NAME 64
#define LR_SCOPE 80
#define LR_KEY 96          // STR, or 0
#define LR_MODE 112
#define LR_LEFT_OUT 128    // these are -1 where there is none
#define LR_EXEMPT 136
#define LR_COUNTED 144
#define LR_SOFT 160
#define LR_HARD 168
#define LR_PATH 176
#define LR_SIZE 224

RODATA
TEXT_LIT lm_table, "table"
TEXT_LIT lm_exemptions, "capacity_exemptions"
TEXT_LIT lm_occupancy, "capacity_occupancy"
TEXT_LIT lm_empty, "\n"
TEXT_LIT lm_repository, "repository"

TEXT_LIT lm_healthy, "healthy"
TEXT_LIT lm_soft, "soft-limit"
TEXT_LIT lm_at, "at-hard"
TEXT_LIT lm_over, "over-hard"

TEXT_LIT lm_j_open, "["
TEXT_LIT lm_j_comma, ","
TEXT_LIT lm_j_close, "]"
TEXT_LIT lm_j_name, "{\"name\":"
TEXT_LIT lm_j_kind, ",\"kind\":"
TEXT_LIT lm_j_scope, ",\"scope\":"
TEXT_LIT lm_j_key, ",\"scope_key\":"
TEXT_LIT lm_j_counted, ",\"counted\":"
TEXT_LIT lm_j_left_out, ",\"aggregate_parents_excluded\":"
TEXT_LIT lm_j_exempt, ",\"exempt\":"
TEXT_LIT lm_j_soft, ",\"soft_limit\":"
TEXT_LIT lm_j_hard, ",\"hard_limit\":"
TEXT_LIT lm_j_remaining, ",\"remaining\":"
TEXT_LIT lm_j_state, ",\"state\":"
TEXT_LIT lm_j_mode, ",\"counting_mode\":"
TEXT_LIT lm_j_path, ",\"policy_path\":"
TEXT_LIT lm_j_end, "}"

TEXT_LIT lm_t_head, "\nCapacity:\n  CAPACITY                 COUNTED AGGREGATES EXEMPT  SOFT  HARD REMAINING  STATE\n"
TEXT_LIT lm_t_in, "  "
TEXT_LIT lm_t_bracket, " ["
TEXT_LIT lm_t_colon, ":"
TEXT_LIT lm_t_close, "]"
TEXT_LIT lm_t_none, "-"
TEXT_LIT lm_t_nl, "\n"
#define LABEL_CELLS 24

lm_p_head:
    T_STYLE ST_SECTION
    .ascii "\360\237\232\246 Capacity\n"           // a traffic light
    T_END
lm_p_row:                  // STR label, how many
    T_STYLE ST_DIM
    .ascii "   "
    T_PLAIN
    T_ARG 0
    T_STYLE ST_DIM
    .ascii ": "
    T_PLAIN
    T_NUMBER 2
    T_END
lm_p_hard:
    T_PLAIN
    .ascii "/"
    T_NUMBER 0
    T_END
lm_p_exempt:
    T_STYLE ST_DIM
    .ascii " (+"
    T_NUMBER 0
    .ascii " exempt)"
    T_END
lm_p_state:                // STR state, its style
    T_STYLE_ARG 2
    .ascii "  "
    T_ARG 0
    T_PLAIN
    .ascii "\n"
    T_END

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

TEXT

// ---- What stands in the database

// table_row(DB_ROW *, {STR name, u64 page} *): is this row of sqlite_master the table with that name?
//   x19 row  x20 what is looked for
.p2align 2
lm_table_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, [sp, #48] = DB_VAL
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x9, [sp, #32]
    ADDR x1, lm_table
    mov x2, #lm_table_len
    cmp x9, x2
    b.ne 7f
    bl SYM(k_equal)
    cbz x0, 9f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x9, [sp, #32]
    ldp x1, x2, [x20]
    cmp x9, x2
    b.ne 7f
    bl SYM(k_equal)
    cbz x0, 9f
    mov x0, x19
    mov x1, #3
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(48 + DV_TYPE)]
    cmp x9, #DB_VAL_INT
    b.ne 8f
    ldr x9, [sp, #(48 + DV_INT)]
    str x9, [x20, #16]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t table_rows(SETUP *setup, const uint8_t *name, uint64_t n, int64_t (*row)(DB_ROW *, void *), void *context) -> 0, or what a row gave
// that isn't 0: each row of a table by its rowid. A table that isn't there has no rows. For a command that has asked for the issues before
//   x19 SETUP  x20 row  x21 context
FN(table_rows)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR name
    mov x20, x3
    mov x21, x4
    stp x1, x2, [sp, #48]
    mov x19, x0
    bl SYM(rows_open)
    cbnz x0, 9f
    ldr x0, [x19, #SU_OPENED]
    ldp x1, x2, [sp, #48]
    mov x3, x20
    mov x4, x21
    bl SYM(db_rows)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(table_rows)

// int64_t db_rows(DB *db, const uint8_t *name, uint64_t n, int64_t (*row)(DB_ROW *, void *), void *context): the same of a database that is open
//   x19 DB  x20 row  x21 context
FN(db_rows)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR name, u64 the table's first page
    mov x20, x3
    mov x21, x4
    stp x1, x2, [sp, #48]
    str xzr, [sp, #64]
    mov x19, x0
    mov w1, #1                      // sqlite_master
    ADDR x2, lm_table_row
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w1, [sp, #64]
    cbz w1, 9f
    mov x0, x19
    mov x2, x20
    mov x3, x21
    bl SYM(tree_walk)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(db_rows)

// lm_as_written(p, n) -> 1 if there is no A to Z in it, and neither end is white space: as br writes these. 1 for no text at all (leaf)
.p2align 2
lm_as_written:
    cbz x0, 7f
    cbz x1, 8f
    ldrb w9, [x0]
    cmp w9, #' '
    b.ls 8f
    add x10, x0, x1
    ldrb w9, [x10, #-1]
    cmp w9, #' '
    b.ls 8f
1:  ldrb w9, [x0], #1
    sub w9, w9, #'A'
    cmp w9, #25
    b.ls 8f
    cmp x0, x10
    b.lo 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// lm_exempt_row(DB_ROW *, {last, how many} *): an exemption that holds now: it hasn't ended, and hasn't expired. br takes a text that is no
// date for one that has. Who gave it is asked later, by the policy
//   x19 row  x20 list  x21 POLICY_CAP_EXEMPT
.p2align 2
lm_exempt_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR, or DATE, [sp, #64] = STR
    mov x19, x0
    mov x20, x1
    mov x0, x19
    mov x1, #8                      // ended_at
    add x2, sp, #48
    bl SYM(row_text)
    tbnz x0, #63, 9f
    cbnz x0, 7f
    mov x0, x19
    mov x1, #7                      // expires_at
    add x2, sp, #64
    bl SYM(row_text)
    tbnz x0, #63, 9f
    cbz x0, 1f
    ldp x0, x1, [sp, #64]
    add x2, sp, #48
    bl SYM(date_parse_rfc3339)
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    ldr x12, [sp, #48]
    ldr w13, [sp, #56]
    cmp x12, x10
    b.lt 7f
    b.gt 1f
    cmp x13, x11
    b.ls 7f
1:  mov x0, #(LE_SIZE + 16)
    bl SYM(arena_alloc)
    add x21, x0, #16
    mov x0, x19
    mov x1, #0
    add x2, x21, #LE_ISSUE
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    mov x0, x19
    mov x1, #1
    add x2, x21, #LE_KIND
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x1, [x21, #LE_KIND]
    bl lm_as_written                // `br` looks for a kind and a name by their bytes, and policy.S doesn't
    cbz x0, 7f
    mov x0, x19
    mov x1, #2
    add x2, x21, #LE_NAME
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x1, [x21, #LE_NAME]
    bl lm_as_written
    cbz x0, 7f
    mov x0, x19
    mov x1, #3
    add x2, x21, #LE_PROVIDER
    bl SYM(row_text)
    tbnz x0, #63, 9f
    cbz x0, 7f                      // nobody gave it
    mov x9, #1
    lsl x9, x9, #63                 // it doesn't expire while we count
    str x9, [x21, #LE_EXPIRES]
    ldp x9, x10, [x20]
    str x9, [x21, #-16]
    add x10, x10, #1
    stp x21, x10, [x20]
7:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// lm_occupancy_row(DB_ROW *, {last, how many} *): who brought an issue to its status
//   x19 row  x20 list  x21 POLICY_CAP_OCC  x22 the column
.p2align 2
lm_occupancy_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #(LO_SIZE + 16)
    bl SYM(arena_alloc)
    add x21, x0, #16
    mov x0, x19
    mov x1, #0
    add x2, x21, #LO_ISSUE
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    mov x0, x19
    mov x1, #1
    add x2, x21, #LO_ACTOR
    bl SYM(row_text)
    tbnz x0, #63, 9f
    mov x0, x19
    mov x1, #3
    add x2, x21, #LO_HARNESS
    bl SYM(row_text)
    tbnz x0, #63, 9f
    mov x0, x19
    mov x1, #4
    add x2, x21, #LO_SESSION
    bl SYM(row_text)
    tbnz x0, #63, 9f
    add x22, x21, #LO_ACTOR
1:  ldp x9, x10, [x22]              // policy.S takes the white space off, and `br` compares the bytes
    cbz x9, 2f
    cbz x10, 8f
    ldrb w11, [x9]
    cmp w11, #' '
    b.ls 8f
    cmp w11, #0x80
    b.hs 8f
    add x9, x9, x10
    ldrb w11, [x9, #-1]
    cmp w11, #' '
    b.ls 8f
    cmp w11, #0x80
    b.hs 8f
2:  add x22, x22, #16
    add x9, x21, #LO_SIZE
    cmp x22, x9
    b.lo 1b
    ldp x9, x10, [x20]
    str x9, [x21, #-16]
    add x10, x10, #1
    stp x21, x10, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// lm_together({last, how many} *, size of one) -> the first of them side by side
//   x19 the one that is copied  x20 where it goes  x21 how many are left  x22 size
.p2align 2
lm_together:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x21, [x0]
    mov x22, x1
    mul x0, x21, x22
    bl SYM(arena_alloc)
    madd x20, x21, x22, x0          // from the last to the first
1:  cbz x21, 9f
    sub x20, x20, x22
    mov x9, #0
2:  ldr x10, [x19, x9]
    str x10, [x20, x9]
    add x9, x9, #8
    cmp x9, x22
    b.lo 2b
    ldr x19, [x19, #-16]
    sub x21, x21, #1
    b 1b
9:  mov x0, x20
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t limits_read(SETUP *setup, const SET *set, STR rows[1]) -> 0 or NOT_MINE: one row for each limit, or for each occupied part of a scoped
// one, and how many. None without a policy
//   x19 setup  x20 set  x21 rows  x22 POLICY *
FN(limits_read)
    sub sp, sp, #(64 + LC_SIZE)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = POLICY *, then {last, how many}, [sp, #64] = POLICY_CAP_CTX
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    add x1, sp, #48
    bl SYM(policy_load_quiet)       // setup_open has read it once and said what was to be said
    cbnz x0, 8f
    ldr x22, [sp, #48]
    mov x0, x22
    bl SYM(policy_has_capacity)
    cbz x0, 9f
    add x9, sp, #64
    add x10, x9, #LC_SIZE
1:  stp xzr, xzr, [x9], #16
    cmp x9, x10
    b.lo 1b
    str x20, [sp, #(64 + LC_SET)]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_NOW_SEC]
    str x10, [sp, #(64 + LC_NOW)]
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB                // that one is made of the file, which has neither
    b.ne 2f
    stp xzr, xzr, [sp, #48]
    mov x0, x19
    ADDR x1, lm_exemptions
    mov x2, #lm_exemptions_len
    ADDR x3, lm_exempt_row
    add x4, sp, #48
    bl SYM(table_rows)
    cbnz x0, 8f
    add x0, sp, #48
    mov x1, #LE_SIZE
    bl lm_together
    ldr x9, [sp, #56]
    stp x0, x9, [sp, #(64 + LC_EXEMPTS)]
    stp xzr, xzr, [sp, #48]
    mov x0, x19
    ADDR x1, lm_occupancy
    mov x2, #lm_occupancy_len
    ADDR x3, lm_occupancy_row
    add x4, sp, #48
    bl SYM(table_rows)
    cbnz x0, 8f
    add x0, sp, #48
    mov x1, #LO_SIZE
    bl lm_together
    ldr x9, [sp, #56]
    stp x0, x9, [sp, #(64 + LC_OCC)]
2:  mov x0, x22
    add x1, sp, #64
    mov x2, x21
    bl SYM(policy_capacity_rows)
    str x0, [x21, #8]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + LC_SIZE)
    ret
END(limits_read)

// ---- What is told

// lm_state(const ROW *, STR *out) -> 1 if it isn't healthy (leaf)
.p2align 2
lm_state:
    ldr x9, [x0, #LR_COUNTED]
    ldp x10, x11, [x0, #LR_SOFT]
    mov x0, #1
    tbnz x11, #63, 1f
    ADDR x12, lm_over
    mov x13, #lm_over_len
    cmp x9, x11
    b.hi 9f
    ADDR x12, lm_at
    mov x13, #lm_at_len
    b.eq 9f
1:  tbnz x10, #63, 2f
    ADDR x12, lm_soft
    mov x13, #lm_soft_len
    cmp x9, x10
    b.hs 9f
2:  ADDR x12, lm_healthy
    mov x13, #lm_healthy_len
    mov x0, #0
9:  stp x12, x13, [x1]
    ret

// lm_field(name, n, int64_t number): both, unless the number is -1
.p2align 2
lm_field:
    tbnz x2, #63, 9f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    bl SYM(out_bytes)
    ldr x0, [sp, #16]
    bl SYM(out_u64)
    ldp x29, x30, [sp], #32
9:  ret

.macro FIELD name, at
    ADDR x0, \name
    mov x1, #\name\()_len
    ldr x2, [x19, #\at]
    bl lm_field
.endm

.macro QUOTED name, at
    SAY \name
    ldp x0, x1, [x19, #\at]
    bl SYM(out_quoted)
.endm

// void limits_json(const ROW *rows, uint64_t n): [..]
//   x19 the row  x20 how many are left
FN(limits_json)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR
    mov x19, x0
    mov x20, x1
    SAY lm_j_open
    b 2f
1:  SAY lm_j_comma
2:  cbz x20, 9f
    QUOTED lm_j_name, LR_NAME
    QUOTED lm_j_kind, LR_KIND
    QUOTED lm_j_scope, LR_SCOPE
    ldr x9, [x19, #LR_KEY]
    cbz x9, 3f
    QUOTED lm_j_key, LR_KEY
3:  FIELD lm_j_counted, LR_COUNTED
    FIELD lm_j_left_out, LR_LEFT_OUT
    FIELD lm_j_exempt, LR_EXEMPT
    FIELD lm_j_soft, LR_SOFT
    FIELD lm_j_hard, LR_HARD
    ldr x9, [x19, #LR_HARD]
    tbnz x9, #63, 4f
    ldr x10, [x19, #LR_COUNTED]
    subs x9, x9, x10
    csel x2, x9, xzr, hs
    ADDR x0, lm_j_remaining
    mov x1, #lm_j_remaining_len
    bl lm_field
4:  SAY lm_j_state
    mov x0, x19
    add x1, sp, #32
    bl lm_state
    ldp x0, x1, [sp, #32]
    bl SYM(out_quoted)
    QUOTED lm_j_mode, LR_MODE
    QUOTED lm_j_path, LR_PATH
    SAY lm_j_end
    add x19, x19, #LR_SIZE
    subs x20, x20, #1
    b.ne 1b
9:  SAY lm_j_close
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(limits_json)

// lm_label(const ROW *): what a row is called at a terminal, into what goes out
//   x19 row
.p2align 2
lm_label:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #LR_NAME]
    mov x2, #0
    bl SYM(out_clean)
    ldr x9, [x19, #LR_KEY]
    cbnz x9, 1f
    ldp x0, x9, [x19, #LR_SCOPE]
    ADDR x1, lm_repository
    mov x2, #lm_repository_len
    cmp x9, x2
    b.ne 1f
    bl SYM(k_equal)
    cbnz x0, 9f
1:  SAY lm_t_bracket
    ldp x0, x1, [x19, #LR_SCOPE]
    bl SYM(out_bytes)
    ldr x9, [x19, #LR_KEY]
    cbz x9, 2f
    SAY lm_t_colon
    ldp x0, x1, [x19, #LR_KEY]
    mov x2, #0
    bl SYM(out_clean)
2:  SAY lm_t_close
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// lm_cell(int64_t number, width): a blank, and the number at the right, or - for -1
.p2align 2
lm_cell:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    mov x9, #10                     // how long it is
    mov x10, x19
1:  sub x1, x1, #1
    tbnz x19, #63, 2f
    udiv x10, x10, x9
    cbnz x10, 1b
2:  mov x0, #0
    cmp x1, #0
    csel x0, x1, x0, gt
    bl SYM(out_spaces)
    tbnz x19, #63, 3f
    mov x0, x19
    bl SYM(out_u64)
    b 9f
3:  SAY lm_t_none
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// void limits_text(const ROW *rows, uint64_t n): the table for a pipe. Nothing if there are none
//   x19 the row  x20 how many are left  x21 where the label begins
FN(limits_text)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    mov x20, x1
    cbz x20, 9f
    SAY lm_t_head
1:  SAY lm_t_in
    ADDR x21, SYM(g_ctx)
    ldr x21, [x21, #CTX_OUT_LEN]
    mov x0, x19
    bl lm_label
    mov x0, x21
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    ldp x9, x10, [sp, #48]          // to 24 characters
    mov x0, #LABEL_CELLS
2:  cbz x10, 3f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    and w11, w11, #0xc0
    cmp w11, #0x80
    b.eq 2b
    cbz x0, 2b
    sub x0, x0, #1
    b 2b
3:  bl SYM(out_spaces)
    ldr x0, [x19, #LR_COUNTED]
    mov x1, #8
    bl lm_cell
    ldr x0, [x19, #LR_LEFT_OUT]
    mov x1, #11
    bl lm_cell
    ldr x0, [x19, #LR_EXEMPT]
    mov x1, #7
    bl lm_cell
    ldr x0, [x19, #LR_SOFT]
    mov x1, #6
    bl lm_cell
    ldr x0, [x19, #LR_HARD]
    mov x1, #6
    bl lm_cell
    mov x0, #-1
    ldr x9, [x19, #LR_HARD]
    tbnz x9, #63, 4f
    ldr x10, [x19, #LR_COUNTED]
    subs x9, x9, x10
    csel x0, x9, xzr, hs
4:  mov x1, #10
    bl lm_cell
    SAY lm_t_in
    mov x0, x19
    add x1, sp, #48
    bl lm_state
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    SAY lm_t_nl
    add x19, x19, #LR_SIZE
    subs x20, x20, #1
    b.ne 1b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(limits_text)

// void limits_panel(TXT *into, const ROW *rows, uint64_t n): the same in a panel. Nothing if there are none
//   x19 the row  x20 how many are left  x21 TXT  x22 where the label begins
FN(limits_panel)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = what txt_fmt puts in: STR and a number
    mov x21, x0
    mov x19, x1
    mov x20, x2
    cbz x20, 9f
    ADDR x1, lm_p_head
    mov x2, #0
    bl SYM(txt_fmt)
1:  ADDR x22, SYM(g_ctx)
    ldr x22, [x22, #CTX_OUT_LEN]
    mov x0, x19
    bl lm_label
    mov x0, x22
    add x1, sp, #48
    bl SYM(out_taken)
    ldr x9, [x19, #LR_COUNTED]
    str x9, [sp, #64]
    mov x0, x21
    ADDR x1, lm_p_row
    add x2, sp, #48
    bl SYM(txt_fmt)
    ldr x9, [x19, #LR_HARD]
    tbnz x9, #63, 2f
    str x9, [sp, #48]
    mov x0, x21
    ADDR x1, lm_p_hard
    add x2, sp, #48
    bl SYM(txt_fmt)
2:  ldr x9, [x19, #LR_EXEMPT]
    tbnz x9, #63, 3f
    str x9, [sp, #48]
    mov x0, x21
    ADDR x1, lm_p_exempt
    add x2, sp, #48
    bl SYM(txt_fmt)
3:  mov x0, x19
    add x1, sp, #48
    bl lm_state
    mov x9, #ST_SUCCESS
    mov x10, #ST_WARNING
    cmp x0, #0
    csel x9, x9, x10, eq
    str x9, [sp, #64]
    mov x0, x21
    ADDR x1, lm_p_state
    add x2, sp, #48
    bl SYM(txt_fmt)
    add x19, x19, #LR_SIZE
    subs x20, x20, #1
    b.ne 1b
    mov x0, x21
    mov x1, #PC_PLAIN
    ADDR x2, lm_t_nl
    mov x3, #1
    bl SYM(txt_add)
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(limits_panel)

// ---- Rows that belong to an issue

// each table that `br` looks at (find_post_import_fk_violation): the length of its name, the column with the id, the name
RODATA
lm_owned:
    .byte 12, 0
    .ascii "dependencies"
    .byte 6, 0
    .ascii "labels"
    .byte 8, 1
    .ascii "comments"
    .byte 6, 1
    .ascii "events"
    .byte 12, 0
    .ascii "dirty_issues"
    .byte 13, 0
    .ascii "export_hashes"
    .byte 20, 0
    .ascii "blocked_issues_cache"
    .byte 14, 0
    .ascii "child_counters"
    .byte 14, 0
    .ascii "close_metadata"
    .byte 19, 1
    .ascii "gate_result_history"
    .byte 12, 0
    .ascii "gate_results"
    .byte 0, 0
TEXT

// lm_owned_found(DB_ROW *, u64 *): the index has it
.p2align 2
lm_owned_found:
    mov x9, #1
    str x9, [x1]
    mov x0, #0
    ret

// lm_owned_row(DB_ROW *, OW *): 0 if there is the issue that this row belongs to, else NOT_MINE
#define OW_DB 0
#define OW_COLUMN 8
#define OW_LAST 16          // STR: the id of the row before, which was found
.p2align 2
lm_owned_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR id, [sp, #48] = found
    mov x20, x1
    ldr x1, [x20, #OW_COLUMN]
    add x2, sp, #32
    bl SYM(row_text)
    cmp x0, #0
    b.le 9f
    ldp x0, x2, [sp, #32]
    ldp x1, x9, [x20, #OW_LAST]
    cmp x2, x9
    b.ne 1f
    cbz x2, 1f
    bl SYM(k_equal)
    cbnz x0, 8f
1:  str xzr, [sp, #48]
    ldr x0, [x20, #OW_DB]
    ldr w1, [x0, #DB_ROOT_IDX_ISSUES_ID]
    ldp x2, x3, [sp, #32]
    ADDR x4, lm_owned_found
    add x5, sp, #48
    bl SYM(index_seek)
    cbnz x0, 9f
    ldr x9, [sp, #48]
    cbz x9, 9f
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20, #OW_LAST]
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t rows_owned(const DB *db): 0 if each row that belongs to an issue has one, or NOT_MINE
//   x19 DB  x20 the next table's name
FN(rows_owned)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR name, u64 the table's first page. [sp, #56] = OW
    mov x19, x0
    ADDR x20, lm_owned
1:  ldrb w9, [x20]
    cbz w9, 8f
    ldrb w10, [x20, #1]
    add x11, x20, #2
    add x20, x11, x9
    stp x11, x9, [sp, #32]
    str xzr, [sp, #48]
    stp x19, x10, [sp, #56]
    stp xzr, xzr, [sp, #72]
    mov x0, x19
    mov w1, #1                      // sqlite_master
    ADDR x2, lm_table_row
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 9f
    ldr w1, [sp, #48]
    cbz w1, 1b
    mov x0, x19
    ADDR x2, lm_owned_row
    add x3, sp, #56
    bl SYM(tree_walk)
    cbz x0, 1b
9:  mov x0, #NOT_MINE
    b 10f
8:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(rows_owned)

NOTE_STACK
