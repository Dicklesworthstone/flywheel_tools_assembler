// capacity.S (arm64): workflow.capacity for the commands that move several issues to one status in one step: `close`, `reopen`, `defer`,
// `undefer` and `epic close-eligible`. policy.S counts and finds the words. br looks at all moves together, after the rules for each move and
// before the comments, and a soft limit that is reached stops nothing: the warnings stand behind the answer.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "panel.h"
#include "capacity.h"

// WRITE_CTX (write.S)
#define WC_SET          0
#define WC_CH_DB        16
#define WC_IS_NO_DB     72

RODATA
TEXT_LIT ca_task,       "task"
TEXT_LIT ca_warning,    "Warning: "
TEXT_LIT ca_nl,         "\n"
TEXT_LIT ca_icon,       "\xe2\x9a\xa0"
TEXT_LIT ca_space,      " "
TEXT_LIT ca_info,       "\xe2\x84\xb9"
TEXT_LIT ca_done,       "\xe2\x9c\x93"
TEXT_LIT ca_error,      "Error"
ca_ahead:               .byte 0, 4, 9, 7         // of "", the sign and a blank, "Warning: ", "Error: "
TEXT_LIT ca_j_open,     ",\"warnings\":["
TEXT_LIT ca_j_comma,    ","
TEXT_LIT ca_j_close,    "]"

TEXT

// int64_t capacity_check(CAPQ *q): 0, with the soft limits that were reached in the record; the status of an error that is said; or NOT_MINE
FN(capacity_check)
    sub sp, sp, #320
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..191]  = POLICY_CAP_CTX
    // [sp, #192..255] = STR attribution[4]
    // [sp, #256..287] = occupancy, its count, exemptions, their count
    mov x19, x0
    stp xzr, xzr, [x19, #CQ_WARNS]
    ldr x0, [x19, #CQ_POLICY]
    cbz x0, 8f
    bl SYM(policy_has_capacity)
    cbz x0, 8f
    ldr x20, [x19, #CQ_WC]
    ldp x21, x22, [x19, #CQ_ISSUES]
    cbz x22, 8f
    mov x9, #PCM_SIZE
    mul x0, x22, x9
    bl SYM(arena_alloc)
    mov x23, x0                     // the moves
    mov x24, #0                     // how many
    mov x25, #0
1:  cmp x25, x22
    b.hs 4f
    ldr x26, [x21, x25, lsl #3]
    add x25, x25, #1
    ldp x0, x1, [x26, #I_STATUS]
    ldr x9, [x19, #CQ_TO]
    ldp x2, x3, [x9]
    bl ca_same_status
    cbnz x0, 1b                     // it's there already
    mov x9, #PCM_SIZE
    madd x9, x24, x9, x23
    ldp x10, x11, [x26, #I_ID]
    stp x10, x11, [x9, #PCM_ID]
    ldp x10, x11, [x26, #I_STATUS]
    stp x10, x11, [x9, #PCM_FROM]
    ldr x10, [x19, #CQ_TO]
    ldp x10, x11, [x10]
    stp x10, x11, [x9, #PCM_TO]
    mov x0, x26
    mov x1, #I_TYPE
    add x2, x9, #PCM_TYPE
    bl SYM(issue_text)
    cbnz x0, 9f
    mov x9, #PCM_SIZE
    madd x9, x24, x9, x23
    ldr x10, [x9, #(PCM_TYPE + 8)]
    cbnz x10, 2f
    ADDR x10, ca_task
    mov x11, #ca_task_len
    stp x10, x11, [x9, #PCM_TYPE]
2:  mov x0, x26
    mov x1, #I_ASSIGNEE
    add x2, x9, #PCM_CUR_ASGN
    bl SYM(issue_text)
    cbnz x0, 9f
    mov x9, #PCM_SIZE
    madd x9, x24, x9, x23
    ldp x10, x11, [x9, #PCM_CUR_ASGN]
    stp x10, x11, [x9, #PCM_PRO_ASGN]
    add x24, x24, #1
    b 1b

4:  cbz x24, 8f
    ldp x0, x1, [x19, #CQ_LINE]
    add x2, sp, #192
    bl SYM(change_resolve_attr)
    mov x0, #0
    ldr x9, [x20, #WC_IS_NO_DB]
    cbnz x9, 5f
    ldr x0, [x20, #WC_CH_DB]
5:  add x1, sp, #256
    add x2, sp, #264
    add x3, sp, #272
    add x4, sp, #280
    bl SYM(change_read_cap_state)
    cbnz x0, 9f
    ldp x0, x1, [sp, #272]
    mov x2, x23
    mov x3, x24
    bl SYM(change_has_leaving_exemption)
    cbnz x0, 9f
    ldr x10, [x20, #WC_SET]
    stp x10, x23, [sp, #(80 + PCC_SET)]
    ldp x10, x11, [sp, #256]
    stp x24, x10, [sp, #(80 + PCC_NMOVES)]
    ldp x12, x13, [sp, #272]
    stp x11, x12, [sp, #(80 + PCC_NOCC)]
    str x13, [sp, #(80 + PCC_NEXEMPTS)]
    ldr x9, [x19, #CQ_ACTOR]
    ldp x10, x11, [x9]
    stp x10, x11, [sp, #(80 + PCC_ACTOR)]
    ldp x10, x11, [sp, #208]        // the harness
    stp x10, x11, [sp, #(80 + PCC_HARNESS)]
    ldp x10, x11, [sp, #240]        // the session
    stp x10, x11, [sp, #(80 + PCC_SESSION)]
    ldr x10, [x19, #CQ_NOW]
    str x10, [sp, #(80 + PCC_NOW_SEC)]
    ldr x0, [x19, #CQ_POLICY]
    add x1, sp, #80
    add x2, x19, #CQ_WARNS
    add x3, x19, #CQ_NWARNS
    bl SYM(policy_check_capacity)
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #320
    ret
END(capacity_check)

// ca_same_status(x0, x1, x2, x3: two texts) -> 1 if they're equal, where A to Z count as small letters. Uses x9 to x12
.p2align 2
ca_same_status:
    cmp x1, x3
    b.ne 3f
    mov x9, #0
1:  cmp x9, x1
    b.hs 2f
    ldrb w10, [x0, x9]
    ldrb w11, [x2, x9]
    add x9, x9, #1
    sub w12, w10, #65
    cmp w12, #26
    b.hs 11f
    add w10, w10, #32
11: sub w12, w11, #65
    cmp w12, #26
    b.hs 12f
    add w11, w11, #32
12: cmp w10, w11
    b.eq 1b
3:  mov x0, #0
    ret
2:  mov x0, #1
    ret

// void warning_rich(const STR *text): what br's ctx.warning puts out on a terminal: the sign, and the text in one line, both in the color of a warning
FN(warning_rich)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #32]
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    mov x1, #ST_WARNING
    ADDR x2, ca_icon
    mov x3, #ca_icon_len
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ca_space
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #ST_WARNING
    bl SYM(txt_open)
    add x0, sp, #32
    bl SYM(text_clean)
    mov x0, x19
    ldp x1, x2, [sp, #32]
    bl SYM(txt_put)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ca_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x19
    bl SYM(txt_print)
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(warning_rich)

// void said_rich(uint64_t out_len, uint64_t kind): the line that was put out since CTX_OUT_LEN was out_len, as br's ctx.info (kind 0), success (1), warning
// (2) or error (3) puts it out on a terminal. It has the sign, or the word, that it has without one
FN(said_rich)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR
    mov x19, x1
    add x1, sp, #32
    bl SYM(out_taken)
    ldp x9, x10, [sp, #32]
    ADDR x11, ca_ahead
    ldrb w11, [x11, x19]
    cmp x10, x11
    b.ls 9f
    add x9, x9, x11
    sub x10, x10, x11
    sub x10, x10, #1                // the \n
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    cmp x19, #2
    b.eq 2f
    b.hi 3f
    bl SYM(text_clean)
    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x20, x0
    mov x1, #ST_INFO
    ADDR x2, ca_info
    mov x3, #ca_info_len
    cbz x19, 1f
    mov x1, #ST_SUCCESS
    ADDR x2, ca_done
    mov x3, #ca_done_len
1:  bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, ca_space
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ldp x2, x3, [sp, #32]
    bl SYM(txt_add)
    mov x0, x20
    mov x1, #PC_PLAIN
    ADDR x2, ca_nl
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x20
    bl SYM(txt_print)
    b 9f
2:  bl SYM(warning_rich)
    b 9f
3:  bl SYM(text_clean_lines)
    mov x0, #ST_NONE
    ADDR x1, ca_error
    mov x2, #ca_error_len
    bl SYM(txt_of)
    mov x20, x0
    mov x0, #ST_NONE
    ldp x1, x2, [sp, #32]
    bl SYM(txt_of)
    mov x1, x20
    mov x2, #ST_ERROR
    bl SYM(panel_out)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(said_rich)

// void capacity_say(const POLICY_CAP_WARN *warns, uint64_t count, uint64_t rich): each as a line of standard error, or on a terminal behind the answer
FN(capacity_say)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    cbz x1, 4f
    mov x9, #PCW_SIZE
    madd x20, x1, x9, x0            // the end
    mov x19, x0
    mov x21, x2
    ADDR x22, SYM(g_ctx)
    ldr x23, [x22, #CTX_OUT_LEN]
1:  cmp x19, x20
    b.hs 3f
    add x0, x19, #PCW_TEXT
    cbz x21, 2f
    bl SYM(warning_rich)
    add x19, x19, #PCW_SIZE
    b 1b
2:  ADDR x0, ca_warning
    mov x1, #ca_warning_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #PCW_TEXT]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ca_nl
    mov x1, #1
    bl SYM(out_bytes)
    add x19, x19, #PCW_SIZE
    b 1b
3:  cbnz x21, 4f
    mov x0, x23
    bl SYM(out_as_note)
4:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(capacity_say)

// void capacity_json(const POLICY_CAP_WARN *warns, uint64_t count): the last member of an object, with the comma before it. Nothing if there are none
FN(capacity_json)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x1, 3f
    mov x9, #PCW_SIZE
    madd x20, x1, x9, x0
    mov x19, x0
    ADDR x0, ca_j_open
    mov x1, #ca_j_open_len
    bl SYM(out_bytes)
1:  ldp x0, x1, [x19, #PCW_JSON]
    bl SYM(out_bytes)
    add x19, x19, #PCW_SIZE
    cmp x19, x20
    b.hs 2f
    ADDR x0, ca_j_comma
    mov x1, #1
    bl SYM(out_bytes)
    b 1b
2:  ADDR x0, ca_j_close
    mov x1, #1
    bl SYM(out_bytes)
3:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(capacity_json)

NOTE_STACK
