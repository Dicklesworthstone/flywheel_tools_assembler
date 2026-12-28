// record.S (arm64): an issue as `br show --json` and `br list --json` print it (specs/Record.antt, S5.5).
#include "asm.h"
#include "layout.h"

// What a field is, in the first byte of its line in the table
#define FD_ALWAYS 0      // a text, also if it is empty
#define FD_TEXT 1        // a text, if it isn't empty
#define FD_GIVEN 2       // a text, if there is one, also if it is empty
#define FD_PRIORITY 3
#define FD_MINUTES 4
#define FD_NUMBER 5      // i64, 0 if there is none
#define FD_CLOSED 6      // only of what is closed: its date, or else the last change (S2.6.5)
#define FD_REPO 7        // "." if there is none
#define FD_FLAG 8        // the offset is the bit
#define FD_END 9

RODATA
.macro FIELD kind, offset, name
    .p2align 5
    .byte \kind, 882f - 881f
    .hword \offset
881: .ascii "\name"
882:
.endm
fields:
    FIELD FD_ALWAYS,   I_ID,                 "{\"id\":"
    FIELD FD_ALWAYS,   I_TITLE,              ",\"title\":"
    FIELD FD_TEXT,     I_DESCRIPTION,        ",\"description\":"
    FIELD FD_TEXT,     I_DESIGN,             ",\"design\":"
    FIELD FD_TEXT,     I_ACCEPTANCE,         ",\"acceptance_criteria\":"
    FIELD FD_TEXT,     I_PREREQUISITES,      ",\"prerequisites\":"
    FIELD FD_TEXT,     I_NOTES,              ",\"notes\":"
    FIELD FD_ALWAYS,   I_STATUS,             ",\"status\":"
    FIELD FD_PRIORITY, 0,                    ",\"priority\":"
    FIELD FD_ALWAYS,   I_TYPE,               ",\"issue_type\":"
    FIELD FD_TEXT,     I_ASSIGNEE,           ",\"assignee\":"
    FIELD FD_TEXT,     I_OWNER,              ",\"owner\":"
    FIELD FD_MINUTES,  I_MINUTES,            ",\"estimated_minutes\":"
    FIELD FD_ALWAYS,   I_CREATED_AT,         ",\"created_at\":"
    FIELD FD_TEXT,     I_CREATED_BY,         ",\"created_by\":"
    FIELD FD_ALWAYS,   I_UPDATED_AT,         ",\"updated_at\":"
    FIELD FD_CLOSED,   I_CLOSED_AT,          ",\"closed_at\":"
    FIELD FD_TEXT,     I_CLOSE_REASON,       ",\"close_reason\":"
    FIELD FD_TEXT,     I_CLOSED_BY_SESSION,  ",\"closed_by_session\":"
    FIELD FD_TEXT,     I_DUE_AT,             ",\"due_at\":"
    FIELD FD_TEXT,     I_DEFER_UNTIL,        ",\"defer_until\":"
    FIELD FD_GIVEN,    I_EXTERNAL_REF,       ",\"external_ref\":"
    FIELD FD_TEXT,     I_SOURCE_SYSTEM,      ",\"source_system\":"
    FIELD FD_REPO,     I_SOURCE_REPO,        ",\"source_repo\":"
    FIELD FD_TEXT,     I_SOURCE_REPO_PATH,   ",\"source_repo_path\":"
    FIELD FD_TEXT,     I_AGENT_CONTEXT,      ",\"agent_context\":"
    FIELD FD_TEXT,     I_DELETED_AT,         ",\"deleted_at\":"
    FIELD FD_TEXT,     I_DELETED_BY,         ",\"deleted_by\":"
    FIELD FD_TEXT,     I_DELETE_REASON,      ",\"delete_reason\":"
    FIELD FD_TEXT,     I_ORIGINAL_TYPE,      ",\"original_type\":"
    FIELD FD_NUMBER,   I_COMPACTION,         ",\"compaction_level\":"
    FIELD FD_TEXT,     I_COMPACTED_AT,       ",\"compacted_at\":"
    FIELD FD_GIVEN,    I_COMPACTED_AT_COMMIT, ",\"compacted_at_commit\":"
    FIELD FD_NUMBER,   I_ORIGINAL_SIZE,      ",\"original_size\":"
    FIELD FD_TEXT,     I_SENDER,             ",\"sender\":"
    FIELD FD_FLAG,     IB_WISP,              ",\"ephemeral\":"
    FIELD FD_FLAG,     IB_PINNED,            ",\"pinned\":"
    FIELD FD_FLAG,     IB_TEMPLATE,          ",\"is_template\":"
    FIELD FD_END,      0,                    ""
rec_labels: .ascii ",\"labels\":["
rec_comma:  .ascii ","
rec_close:  .ascii "]"
rec_repo:   .ascii "."
rec_true:   .ascii "true"

TEXT

// int64_t out_fields(const ISSUE *issue): {"id":.. up to the labels, without the bracket at the end, since more follows. 0 or NOT_MINE
FN(out_fields)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ADDR x20, fields
1:  ldrb w21, [x20]                 // the kind
    ldrh w22, [x20, #2]             // where
    cmp w21, #FD_END
    b.eq 7f
    cmp w21, #FD_PRIORITY
    b.lo 3f
    b.eq 21f
    cmp w21, #FD_NUMBER
    b.eq 22f
    cmp w21, #FD_FLAG
    b.eq 23f
    cmp w21, #FD_MINUTES
    b.eq 24f
    cmp w21, #FD_CLOSED
    b.eq 25f
    // The repository
    add x9, x19, x22
    ldr x10, [x9, #8]
    cbnz x10, 4f
    bl rec_name
    ADDR x0, rec_repo
    mov x1, #1
    bl SYM(out_quoted)
    b 6f
21: bl rec_name
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    b 6f
22: ldr x0, [x19, x22]
    mov x9, #(1 << 63)
    cmp x0, x9
    b.eq 6f
    bl rec_name
    ldr x0, [x19, x22]
    bl SYM(out_i64)
    b 6f
23: ldr w9, [x19, #I_BITS]
    tst w9, w22
    b.eq 6f
    bl rec_name
    ADDR x0, rec_true
    mov x1, #4
    bl SYM(out_bytes)
    b 6f
24: ldr w9, [x19, #I_BITS]
    tst w9, #IB_MINUTES
    b.ne 22b
    b 6f
25: ldr w9, [x19, #I_BITS]
    add x11, x19, x22
    ldr x10, [x11, #8]
    tbnz w9, #6, 26f                // IB_ODD: such a row says itself whether it has the date
    tbz w9, #4, 6f                  // !IB_TERMINAL
    cbnz x10, 4f
    mov x22, #I_UPDATED_AT
    b 4f
26: cbnz x10, 4f
    b 6f
3:  add x9, x19, x22
    ldp x9, x10, [x9]
    cmp w21, #FD_ALWAYS
    b.eq 4f
    cbz x9, 6f
    cbnz x10, 4f
    cmp w21, #FD_GIVEN
    b.ne 6f
4:  bl rec_name                     // a text
    add x9, x19, x22
    ldp x0, x1, [x9]
    ldr x10, [x19, #I_RAW]          // one that still has its escapes is read, and written anew
    lsr x11, x22, #4
    lsr x10, x10, x11
    tbz x10, #0, 5f
    add x2, sp, #64
    bl SYM(json_unescape)
    cbnz x0, 9f
    ldp x0, x1, [sp, #64]
5:  bl SYM(out_quoted)
6:  add x20, x20, #32
    b 1b
7:  ldr w21, [x19, #I_NLABELS]
    cbz w21, 8f
    ldr x20, [x19, #I_LABELS]
    ADDR x0, rec_labels
    mov x1, #11
71: bl SYM(out_bytes)
    ldp x0, x1, [x20], #16
    bl SYM(out_quoted)
    ADDR x0, rec_comma
    mov x1, #1
    subs w21, w21, #1
    b.ne 71b
    ADDR x0, rec_close
    bl SYM(out_bytes)
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(out_fields)

// The name of the field at x20
rec_name:
    add x0, x20, #4
    ldrb w1, [x20, #1]
    b SYM(out_bytes)

NOTE_STACK
