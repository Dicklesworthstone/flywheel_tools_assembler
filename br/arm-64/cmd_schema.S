// cmd_schema.S (arm64): `br schema [TARGET]` (cli/commands/schema.rs): the JSON Schemas of what br says, and the shape of each command's answer.
// Each schema is there once, packed in schema_data.h (tools/pack.py, from text/schema.txt). A page of that file is one member of `schemas` in
// what `br schema all --json` of br 0.7.6 prints, in its order, and the last page is the value of `commands`.
#include "asm.h"
#include "layout.h"
#include "line.h"

#define SM_COMMANDS 19             // the page of `commands`: the schemas are before it

// A target
#define ST_NAME 0                  // C string
#define ST_FIRST 8                 // u32: its first page
#define ST_PAGES 12                // u32: how many
#define ST_COMMANDS 16             // u64: 1 if the commands belong to it
#define ST_SIZE 24

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
#include "schema_data.h"
TEXT_LIT sm_head, "{\"tool\":\"br\",\"generated_at\":\""
TEXT_LIT sm_quote, "\""
TEXT_LIT sm_schemas, ",\"schemas\":{"
TEXT_LIT sm_comma, ","
TEXT_LIT sm_close, "}"
TEXT_LIT sm_shapes, ",\"commands\":"
TEXT_LIT sm_end, "}\n"
TEXT_LIT sm_new_line, "\n"
TEXT_LIT sm_space, " "
sm_t_all: .asciz "all"
sm_t_issue: .asciz "issue"
sm_t_counts: .asciz "issue-with-counts"
sm_t_details: .asciz "issue-details"
sm_t_ready: .asciz "ready-issue"
sm_t_stale: .asciz "stale-issue"
sm_t_blocked: .asciz "blocked-issue"
sm_t_tree: .asciz "tree-node"
sm_t_statistics: .asciz "statistics"
sm_t_coordination: .asciz "coordination-status"
sm_t_additive: .asciz "additive-reconciliation"
sm_t_vcs: .asciz "vcs-status"
sm_t_error: .asciz "error"
sm_t_commands: .asciz "commands"

.macro TARGET name, first, pages, commands
    .quad \name
    .word \first, \pages
    .quad \commands
.endm
RELRO
.p2align 3
sm_targets:
    TARGET sm_t_all, 0, SM_COMMANDS, 1
    TARGET sm_t_additive, 0, 1, 0
    TARGET sm_t_blocked, 1, 2, 0
    TARGET sm_t_coordination, 3, 2, 0
    TARGET sm_t_error, 6, 1, 0
    TARGET sm_t_issue, 8, 1, 0
    TARGET sm_t_details, 9, 1, 0
    TARGET sm_t_counts, 10, 1, 0
    TARGET sm_t_ready, 11, 1, 0
    TARGET sm_t_stale, 13, 1, 0
    TARGET sm_t_statistics, 14, 1, 0
    TARGET sm_t_tree, 16, 1, 0
    TARGET sm_t_vcs, 17, 2, 0
    TARGET sm_t_commands, 0, 0, 1
sm_targets_end:

TEXT

// sm_page(the unpacked pages, number): puts a page out without the newline at its end
.p2align 2
sm_page:
    ADDR x9, schema_off
    add x9, x9, x1, lsl #2
    ldp w10, w11, [x9]
    add x0, x0, x10
    sub x1, x11, x10
    sub x1, x1, #1
    b SYM(out_bytes)

// sm_line(depth): a new line, and two blanks for each step
.p2align 2
sm_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    lsl x19, x0, #1
    SAY sm_new_line
    mov x0, x19
    bl SYM(out_spaces)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sm_pretty(p, n): puts compact JSON out as serde_json's to_string_pretty writes it. It is sound: this program wrote it
//   x19 the next byte  x20 the end  x21 depth  x22 what isn't put out yet begins here
.p2align 2
FN(json_pretty)
sm_pretty:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    add x20, x0, x1
    mov x21, #0
    mov x22, x0
1:  cmp x19, x20
    b.hs 8f
    ldrb w9, [x19]
    cmp w9, #'"'
    b.eq 2f
    cmp w9, #','
    b.eq 4f
    cmp w9, #':'
    b.eq 5f
    orr w10, w9, #0x20              // [ and { differ in this bit alone, and ] and }
    cmp w10, #'{'
    b.eq 6f
    cmp w10, #'}'
    b.eq 7f
    add x19, x19, #1
    b 1b
2:  add x19, x19, #1                // a string
3:  ldrb w9, [x19], #1
    cmp w9, #'"'
    b.eq 1b
    cmp w9, #'\\'
    b.ne 3b
    add x19, x19, #1
    b 3b
4:  add x19, x19, #1
    mov x0, x22
    sub x1, x19, x22
    bl SYM(out_bytes)
    mov x0, x21
    bl sm_line
    mov x22, x19
    b 1b
5:  add x19, x19, #1
    mov x0, x22
    sub x1, x19, x22
    bl SYM(out_bytes)
    SAY sm_space
    mov x22, x19
    b 1b
6:  ldrb w10, [x19, #1]
    add x19, x19, #1
    orr w10, w10, #0x20
    cmp w10, #'}'
    b.ne 61f
    add x19, x19, #1                // with nothing in it, it stays as it is
    b 1b
61: mov x0, x22
    sub x1, x19, x22
    bl SYM(out_bytes)
    add x21, x21, #1
    mov x0, x21
    bl sm_line
    mov x22, x19
    b 1b
7:  mov x0, x22
    sub x1, x19, x22
    bl SYM(out_bytes)
    sub x21, x21, #1
    mov x0, x21
    bl sm_line
    mov x22, x19
    add x19, x19, #1
    b 1b
8:  mov x0, x22
    sub x1, x20, x22
    bl SYM(out_bytes)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(json_pretty)

// int64_t cmd_schema(void)
//   x19 the target  x20 the word, later the unpacked pages  x21 the next page  x22 how many are left  x23 the flags  x24 what was put out before
FN(cmd_schema)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] LINE  [sp, #96] STR
    mov x0, #CMD_SCHEMA
    add x1, sp, #64
    bl SYM(asked_line)
    cbnz x0, 99f
    ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_FLAGS]
    ldr x24, [x9, #CTX_OUT_LEN]
    tst x23, #F_JSON
    b.ne 1f
    tst x23, #F_QUIET
    b.ne 96f
1:  ADDR x19, sm_targets
    ldr w9, [sp, #(64 + L_NWORDS)]
    cbz w9, 3f
    ldr x9, [sp, #(64 + L_WORDS)]
    ldr x20, [x9]
2:  mov x0, x20
    ldr x1, [x19, #ST_NAME]
    bl SYM(c_equal)
    cbnz x0, 3f
    add x19, x19, #ST_SIZE
    ADDR x9, sm_targets_end
    cmp x19, x9
    b.lo 2b
    mov x0, #NOT_MINE               // line.S takes no other word
    b 99f

3:  ADDR x9, schema_off
    ldr w21, [x9, #(4 * (SM_COMMANDS + 1))]
    add x0, x21, #32                // unpack writes up to that much behind the end
    bl SYM(arena_alloc)
    mov x20, x0
    ADDR x0, schema_packed
    mov x1, x20
    mov x2, x21
    bl SYM(unpack)
    SAY sm_head
    ADDR x0, SYM(g_ctx)
    add x0, x0, #CTX_NOW_SEC
    bl SYM(out_date)
    SAY sm_quote
    ldp w21, w22, [x19, #ST_FIRST]
    cbz x22, 6f
    SAY sm_schemas
4:  mov x0, x20
    mov x1, x21
    bl sm_page
    add x21, x21, #1
    subs x22, x22, #1
    b.eq 5f
    SAY sm_comma
    b 4b
5:  SAY sm_close
6:  ldr x9, [x19, #ST_COMMANDS]
    cbz x9, 7f
    SAY sm_shapes
    mov x0, x20
    mov x1, #SM_COMMANDS
    bl sm_page
7:  SAY sm_end
    tst x23, #F_JSON
    b.ne 96f
    mov x0, x24                     // without --json it is the same with a line for each thing
    add x1, sp, #96
    bl SYM(out_taken)
    ldp x0, x1, [sp, #96]
    bl sm_pretty
96: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(cmd_schema)

NOTE_STACK
