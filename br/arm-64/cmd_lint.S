// cmd_lint.S (arm64): `br lint` (cli/commands/lint.rs): bugs, tasks, features and epics without the sections that belong into their description.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "asked.h"

// What is asked for, and the tracker
#define LN_LINE 0
#define LN_SETUP L_SIZE
#define LN_SET (LN_SETUP + SU_SIZE)
#define LN_KIND (LN_SET + SET_SIZE)        // STR: --type, or 0
#define LN_STATE (LN_KIND + 16)            // STR: --status, or 0
#define LN_ALL (LN_STATE + 16)             // u64: 1 for --status all
#define LN_COUNTS (LN_ALL + 8)             // u64[4]: how many results there are of each of ln_kinds
#define LN_SIZE (LN_COUNTS + 40)

// A section that an issue should have
#define SE_HEAD 0          // STR: with "## " before its name
#define SE_HINT 16         // STR
#define SE_FIELD 32        // u64: 1 if the issue's acceptance criteria do as well
#define SE_SIZE 40

// A type that should have some
#define KI_NAME 0          // STR
#define KI_FIRST 16        // its sections
#define KI_COUNT 24        // u64: 1 or 2
#define KI_SIZE 32
#define KINDS 4

// An issue that lacks some
#define LR_ISSUE 0
#define LR_KIND 8          // u32: which of ln_kinds
#define LR_LACKS 12        // u32: a bit for each of its sections
#define LR_SIZE 16

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm
.macro PUT style, label                    // into the text x26
    mov x0, x26
    mov x1, #\style
    ADDR x2, \label
    mov x3, #\label\()_len
    bl SYM(txt_add)
.endm

RODATA
TEXT_LIT ln_bug, "bug"
TEXT_LIT ln_epic, "epic"
TEXT_LIT ln_feature, "feature"
TEXT_LIT ln_task, "task"
TEXT_LIT ln_chore, "chore"
TEXT_LIT ln_docs, "docs"
TEXT_LIT ln_question, "question"
TEXT_LIT ln_steps, "## Steps to Reproduce"
TEXT_LIT ln_steps_hint, "Describe how to reproduce the bug"
TEXT_LIT ln_criteria, "## Acceptance Criteria"
TEXT_LIT ln_criteria_bug, "Define criteria to verify the fix"
TEXT_LIT ln_criteria_task, "Define criteria to verify completion"
TEXT_LIT ln_success, "## Success Criteria"
TEXT_LIT ln_success_hint, "Define high-level success criteria"
TEXT_LIT ln_open, "open"
ln_all: .ascii "all"
TEXT_LIT ln_tombstone, "tombstone"
TEXT_LIT ln_deferred, "deferred"

TEXT_LIT ln_js_total, "{\"total\":"
TEXT_LIT ln_js_issues, ",\"issues\":"
TEXT_LIT ln_js_results, ",\"results\":["
TEXT_LIT ln_js_id, "{\"id\":"
TEXT_LIT ln_js_title, ",\"title\":"
TEXT_LIT ln_js_type, ",\"type\":"
TEXT_LIT ln_js_missing, ",\"missing\":["
TEXT_LIT ln_js_warnings, "],\"warnings\":"
TEXT_LIT ln_js_suggestions, ",\"suggestions\":["
TEXT_LIT ln_js_section, "{\"section\":"
TEXT_LIT ln_js_hint, ",\"hint\":"
TEXT_LIT ln_js_close, "}"
TEXT_LIT ln_js_close_both, "]}"
TEXT_LIT ln_js_end, "]}\n"
TEXT_LIT ln_comma, ","

TEXT_LIT ln_clean, "\342\234\223 No template warnings found ("              // ✓
TEXT_LIT ln_clean_end, " issues checked)"
TEXT_LIT ln_new_line, "\n"
TEXT_LIT ln_head, "Template warnings ("
TEXT_LIT ln_head_issues, " issues, "
TEXT_LIT ln_head_end, " warnings):\n\n"
TEXT_LIT ln_bracket, " ["
TEXT_LIT ln_bracket_end, "]: "
TEXT_LIT ln_lacks, "  \342\232\240 Missing: "                               // ⚠
TEXT_LIT ln_dash, " - "

TEXT_LIT ln_title, "Lint Results"
TEXT_LIT ln_dot, "- "
TEXT_LIT ln_space, " "
TEXT_LIT ln_kind_open, "["
TEXT_LIT ln_kind_end, "] "
TEXT_LIT ln_missing, "    missing: "
TEXT_LIT ln_tip_field, "Tip: Set --acceptance-criteria or add the missing sections to issue descriptions.\n"
TEXT_LIT ln_tip_both, "Tip: Set --acceptance-criteria for missing Acceptance Criteria; add the other missing sections as headings in issue descriptions.\n"
TEXT_LIT ln_tip_text, "Tip: Add the missing sections as headings in issue descriptions (--acceptance-criteria does not satisfy them).\n"
ln_panel_head:             // words: how many issues, the style of the warnings, how many
    T_STYLE ST_BOLD
    .ascii "Template Lint\n"
    T_PLAIN
    .ascii "\n"
    T_STYLE ST_DIM
    .ascii "Checked: "
    T_STYLE ST_BOLD
    T_NUMBER 0
    T_STYLE ST_DIM
    .ascii "    Warnings: "
    T_STYLE_ARG 1
    T_NUMBER 2
    T_PLAIN
    .ascii "\n\n"
    T_END
ln_panel_clean:            // words: how many issues
    T_STYLE ST_SUCCESS
    .ascii "\342\234\223 No template warnings found ("
    T_NUMBER 0
    .ascii " issues checked)"
    T_END
ln_panel_kind:             // words: STR, and how many
    T_STYLE ST_SECTION
    T_ARG 0
    .ascii " ("
    T_NUMBER 2
    .ascii ")\n"
    T_END

RELRO
.p2align 3
ln_sections:
    .quad ln_steps, ln_steps_len, ln_steps_hint, ln_steps_hint_len, 0
    .quad ln_criteria, ln_criteria_len, ln_criteria_bug, ln_criteria_bug_len, 1
ln_of_tasks:
    .quad ln_criteria, ln_criteria_len, ln_criteria_task, ln_criteria_task_len, 1
ln_of_epics:
    .quad ln_success, ln_success_len, ln_success_hint, ln_success_hint_len, 0
ln_kinds:                  // in the order of their names: so the panel shows them
    .quad ln_bug, ln_bug_len, ln_sections, 2
    .quad ln_epic, ln_epic_len, ln_of_epics, 1
    .quad ln_feature, ln_feature_len, ln_of_tasks, 1
    .quad ln_task, ln_task_len, ln_of_tasks, 1
ln_others:                 // types without sections: --type takes them, too
    .quad ln_chore, ln_chore_len, ln_docs, ln_docs_len, ln_question, ln_question_len
ln_others_end:

TEXT

// ln_is(p, n, q, m) -> 1 if they are the same text
ln_is:
    cmp x1, x3
    b.eq 1f
    mov x0, #0
    ret
1:  mov x9, x1
    mov x1, x2
    mov x2, x9
    b SYM(k_equal)

// ln_kind(p, n) -> which of ln_kinds this type is, KINDS for one without sections, or -1 if `br` doesn't know it
//   x19, x20 the type  x21 the next name  x22 the number
.p2align 2
ln_kind:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, ln_kinds
    mov x22, #0
1:  mov x0, x19
    mov x1, x20
    ldp x2, x3, [x21], #KI_SIZE
    bl ln_is
    cbnz x0, 8f
    add x22, x22, #1
    cmp x22, #KINDS
    b.lo 1b
    ADDR x21, ln_others
2:  mov x0, x19
    mov x1, x20
    ldp x2, x3, [x21], #16
    bl ln_is
    cbnz x0, 8f
    ADDR x9, ln_others_end
    cmp x21, x9
    b.lo 2b
    mov x22, #-1
8:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ln_blank(p, end) -> 1 if there is only white space
.p2align 2
ln_blank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    sub x1, x1, x0
    stp x0, x1, [sp, #16]
    add x0, sp, #16
    bl SYM(text_trim)
    ldr x9, [sp, #24]
    cmp x9, #0
    cset x0, eq
    ldp x29, x30, [sp], #32
    ret

// ln_run(p, end, c) -> how many of this character stand at p (leaf, keeps x9 to x15)
.p2align 2
ln_run:
    mov x3, x0
1:  cmp x3, x1
    b.hs 2f
    ldrb w4, [x3]
    cmp w4, w2
    b.ne 2f
    add x3, x3, #1
    b 1b
2:  sub x0, x3, x0
    ret

// ln_heading(p, end, STR *title) -> 1 to 6 if this line, whose spaces before it are off, is a heading of Markdown, else 0
//   x19 the title  x20 the level
.p2align 2
ln_heading:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x2
    mov x9, x0
    mov x2, #'#'
    bl ln_run
    mov x20, x0
    sub x10, x20, #1
    cmp x10, #6
    b.hs 8f
    add x9, x9, x20
    cmp x9, x1
    b.hs 8f
    ldrb w10, [x9]
    cmp w10, #' '
    ccmp w10, #'\t', #4, ne
    b.ne 8f
    sub x1, x1, x9
    stp x9, x1, [x19]
    mov x0, x19
    bl SYM(text_trim)
    ldp x9, x10, [x19]
    mov x11, x10
1:  cbz x11, 3f                     // closing hashes go only if there is a space before them
    sub x12, x11, #1
    ldrb w13, [x9, x12]
    cmp w13, #'#'
    b.ne 2f
    mov x11, x12
    b 1b
2:  cmp w13, #' '
    ccmp w13, #'\t', #4, ne
    b.ne 3f
    str x11, [x19, #8]
    mov x0, x19
    bl SYM(text_trim)               // nothing is before it any more, so this is trim_end
3:  ldp x9, x10, [x19]
    cbz x10, 7f
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #':'
    b.ne 7f
    str x11, [x19, #8]
    mov x0, x19
    bl SYM(text_trim)
7:  mov x0, x20
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ln_same_words(p, q, n) -> 1 if these are the same but for the case of A to Z (leaf)
.p2align 2
ln_same_words:
1:  cbz x2, 8f
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    sub x2, x2, #1
    sub w5, w3, #'A'
    add w6, w3, #32
    cmp w5, #26
    csel w3, w6, w3, lo
    sub w5, w4, #'A'
    add w6, w4, #32
    cmp w5, #26
    csel w4, w6, w4, lo
    cmp w3, w4
    b.eq 1b
    mov x0, #0
    ret
8:  mov x0, #1
    ret

// ln_has(p, n, q, m) -> 1 if this description has a heading q with something under it, before the next heading of its level or above.
// What stands between fences, or behind four spaces, is no heading
//   x19 the next line  x20 the end  x21, x22 the name  x23 the level of the section that we are in, or 0  x24 the fence's character, or 0
//   x25 how many it has  x26 this line without its spaces  x27 its end  x28 1 if there were more than three
.p2align 2
ln_has:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    add x20, x0, x1
    mov x21, x2
    mov x22, x3
    mov x23, #0
    mov x24, #0
1:  cmp x19, x20
    b.hs 8f
    mov x26, x19
    sub x1, x20, x19
    mov x0, x19
    bl SYM(k_line)
    add x27, x26, x0
    add x19, x27, #1
    mov x0, x26
    mov x1, x27
    mov x2, #' '
    bl ln_run
    cmp x0, #3
    cset x28, hi
    add x26, x26, x0
    cbz x24, 3f

    cbnz x28, 2f                    // between fences: is this the closing one?
    mov x0, x26
    mov x1, x27
    mov x2, x24
    bl ln_run
    cmp x0, x25
    b.lo 2f
    add x0, x26, x0
    mov x1, x27
    bl ln_blank
    cbz x0, 2f
    mov x24, #0
    b 1b
2:  cbz x23, 1b
    b 6f

3:  cbnz x28, 5f
    cmp x26, x27
    b.hs 1b
    ldrb w9, [x26]
    cmp w9, #'`'
    b.eq 31f
    cmp w9, #'~'
    b.ne 4f
31: str x9, [sp, #96]
    mov x0, x26
    mov x1, x27
    mov x2, x9
    bl ln_run
    cmp x0, #3
    b.lo 4f
    mov x25, x0
    ldr x24, [sp, #96]
    b 1b
4:  mov x0, x26
    mov x1, x27
    add x2, sp, #96
    bl ln_heading
    cbz x0, 5f
    mov x25, x0
    ldp x0, x2, [sp, #96]
    cmp x2, x22
    b.ne 41f
    mov x1, x21
    bl ln_same_words
    cbz x0, 41f
    mov x23, x25
    b 1b
41: cmp x25, x23
    csel x23, xzr, x23, ls
    b 1b
5:  cbz x23, 1b
6:  mov x0, x26
    mov x1, x27
    bl ln_blank
    cbnz x0, 1b
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ln_lacks_of(const ISSUE *, kind) -> a bit for each section of its kind that it hasn't, or NOT_MINE
//   x19 the issue  x20 the section  x21 the bit of the one behind the last  x22 the bit  x23 the answer
.p2align 2
ln_lacks_of:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ADDR x9, ln_kinds
    add x9, x9, x1, lsl #5          // KI_SIZE
    ldp x20, x10, [x9, #KI_FIRST]
    mov x21, #1
    lsl x21, x21, x10
    mov x22, #1
    mov x23, #0
    mov x0, x19
    mov x1, #I_DESCRIPTION
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 8f
    mov x0, x19
    mov x1, #I_ACCEPTANCE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 8f
    add x0, sp, #80
    bl SYM(text_trim)
1:  ldr x9, [x20, #SE_FIELD]
    ldr x10, [sp, #88]
    cmp x9, #0
    ccmp x10, #0, #4, ne
    b.ne 2f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x20, #SE_HEAD]
    add x2, x2, #3                  // without "## "
    sub x3, x3, #3
    bl ln_has
    cbnz x0, 2f
    orr x23, x23, x22
2:  add x20, x20, #SE_SIZE
    lsl x22, x22, #1
    cmp x22, x21
    b.lo 1b
    mov x0, x23
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ln_filters(LN *): --type and --status. 0, or the status after br's message, or NOT_MINE
//   x19 LN  x20 the option
.p2align 2
ln_filters:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    add x0, x19, #LN_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    cbz x0, 2f
    mov x20, x0
    bl SYM(c_length)
    stp x20, x0, [sp, #32]
    add x0, sp, #32
    add x1, x19, #LN_KIND
    bl SYM(text_lower)
    ldp x0, x1, [x19, #LN_KIND]
    bl ln_kind
    tbz x0, #63, 2f
    ldp x0, x1, [sp, #32]
    bl SYM(error_invalid_type)
    b 9f
2:  add x0, x19, #LN_LINE
    mov w1, #OPT_STATUS
    bl SYM(line_value)
    ADDR x9, ln_open
    mov x10, #ln_open_len
    stp x9, x10, [x19, #LN_STATE]
    cbz x0, 8f
    mov x20, x0
    bl SYM(c_length)
    stp x20, x0, [sp, #32]
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x0, x2, [sp, #32]
    stp xzr, xzr, [x19, #LN_STATE]
    cbz x2, 8f
    cmp x2, #3
    b.ne 3f
    ADDR x1, ln_all
    bl ln_same_words
    cbz x0, 3f
    mov x9, #1
    str x9, [x19, #LN_ALL]
    b 8f
3:  ldp x0, x1, [sp, #32]
    add x2, x19, #LN_STATE
    bl SYM(policy_norm_status)
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ln_shown(const LN *, const ISSUE *) -> 1 if this issue is asked for
.p2align 2
ln_shown:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 8f
    ldp x2, x3, [x19, #LN_KIND]
    cbz x2, 1f
    ldp x0, x1, [x20, #I_TYPE]
    bl ln_is
    cbz x0, 9f
1:  ldp x0, x1, [x20, #I_STATUS]
    ldp x2, x3, [x19, #LN_STATE]
    cbz x2, 2f
    bl ln_is
    b 9f
2:  ldr x9, [x19, #LN_ALL]
    cbz x9, 3f
    ADDR x2, ln_tombstone
    mov x3, #ln_tombstone_len
    b 4f
3:  ldr w9, [x20, #I_BITS]
    tst w9, #IB_TERMINAL
    b.ne 8f
    ADDR x2, ln_deferred
    mov x3, #ln_deferred_len
4:  bl ln_is
    eor x0, x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ln_list(LN *, const ISSUE ***out) -> how many issues are asked for, by priority, the newest first, or NOT_MINE; and where they are
//   x19 LN  x20 the issue  x21 how many are left  x22 keys  x23 how many  x24 where the answer goes
.p2align 2
ln_list:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x24, x1
    ldp x20, x21, [x19, #(LN_SET + S_ISSUES)]
    lsl x0, x21, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
1:  cbz x21, 3f
    mov x0, x19
    mov x1, x20
    bl ln_shown
    cbz x0, 2f
    ISSUE_ORDER x9, x20, I_CREATED_SEC, I_CREATED_ORDER, x11
    ldr w10, [x20, #I_CREATED_NS]
    mov x11, #0x8000000000          // 2^39: no date is before it, or 2^40 behind it
    add x9, x9, x11
    mov x11, #0xffffffffff
    eor x9, x9, x11                 // the newest first
    mvn w10, w10
    ldr w12, [x20, #I_PRIORITY]
    orr x9, x9, x12, lsl #40
    add x11, x22, x23, lsl #4
    str x9, [x11, #K_HIGH]
    str w10, [x11, #K_LOW]
    ldr x12, [x19, #(LN_SET + S_COUNT)]
    sub x12, x12, x21
    str w12, [x11, #K_INDEX]
    add x23, x23, #1
2:  add x20, x20, #ISSUE_SIZE
    sub x21, x21, #1
    b 1b
3:  mov x0, x22
    mov x1, x23
    ldr x2, [x19, #(LN_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    mov x22, x0
    lsl x0, x23, #3
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x24]
    ldr x11, [x19, #(LN_SET + S_ISSUES)]
    mov x12, #ISSUE_SIZE
    mov x9, #0
4:  cmp x9, x23
    b.hs 5f
    add x10, x22, x9, lsl #4
    ldr w10, [x10, #K_INDEX]
    madd x10, x10, x12, x11
    str x10, [x0, x9, lsl #3]
    add x9, x9, #1
    b 4b
5:  mov x0, x23
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t cmd_lint(void): `br lint [ID..]`
//   x19 LN  x20 the issues (ISSUE *[])  x21 how many  x22 LR[]  x23 how many  x24 all warnings  x25 the next result  x26 how many are left, or the text
//   x27 the section  x28 the bits of those that are left
FN(cmd_lint)
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96] words for txt_fmt, or a STR
    mov x0, #LN_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_LINT
    add x1, x19, #LN_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    ldr w21, [x19, #(LN_LINE + L_NWORDS)]
    cbz w21, 2f
    ldr x0, [x19, #(LN_LINE + L_WORDS)]     // issues by name: --type and --status say nothing then
    mov x1, x21
    add x2, sp, #96
    add x3, sp, #104
    bl SYM(issues_asked)
    cbnz x0, 99f
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x20, x0
    ldr x9, [sp, #104]
    mov x10, #0
1:  str x9, [x20, x10, lsl #3]
    add x9, x9, #ISSUE_SIZE
    add x10, x10, #1
    cmp x10, x21
    b.lo 1b
    b 3f
2:  add x0, x19, #LN_SETUP
    add x1, x19, #LN_SET
    bl SYM(asked_set)
    cbnz x0, 99f
    mov x0, x19
    bl ln_filters
    cbnz x0, 99f
    mov x0, x19
    add x1, sp, #96
    bl ln_list
    mov x21, x0
    ldr x20, [sp, #96]

3:  lsl x0, x21, #4                 // LR_SIZE
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    mov x24, #0
    mov x25, #0
4:  cmp x25, x21
    b.hs 6f
    ldr x26, [x20, x25, lsl #3]
    add x25, x25, #1
    ldp x0, x1, [x26, #I_TYPE]
    bl ln_kind
    cmp x0, #KINDS                  // -1, too
    b.hs 4b
    mov x27, x0
    mov x1, x0
    mov x0, x26
    bl ln_lacks_of
    tbnz x0, #63, 98f
    cbz x0, 4b
    add x9, x22, x23, lsl #4
    str x26, [x9, #LR_ISSUE]
    stp w27, w0, [x9, #LR_KIND]
    add x23, x23, #1
    and x10, x0, #1
    add x24, x24, x10
    add x24, x24, x0, lsr #1        // there are two at most
    add x9, x19, #LN_COUNTS
    ldr x10, [x9, x27, lsl #3]
    add x10, x10, #1
    str x10, [x9, x27, lsl #3]
    b 4b

6:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x25, x22
    mov x26, x23
    tst x9, #F_JSON
    b.ne 20f
    tst x9, #F_QUIET
    b.ne 96f
    bl SYM(rich_mode)
    tbnz x0, #63, 99f
    cbnz x0, 40f

    cbnz x23, 10f                   // plain text
    SAY ln_clean
    mov x0, x21
    bl SYM(out_u64)
    SAY ln_clean_end
    SAY ln_new_line
    b 96f
10: SAY ln_head
    mov x0, x23
    bl SYM(out_u64)
    SAY ln_head_issues
    mov x0, x24
    bl SYM(out_u64)
    SAY ln_head_end
11: cbz x26, 96f
    ldr x20, [x25, #LR_ISSUE]
    ldp x0, x1, [x20, #I_ID]
    bl SYM(out_bytes)
    SAY ln_bracket
    ldp x0, x1, [x20, #I_TYPE]
    bl SYM(out_bytes)
    SAY ln_bracket_end
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    SAY ln_new_line
    bl ln_first
12: cbz x28, 14f
    tbz x28, #0, 13f
    SAY ln_lacks
    ldp x0, x1, [x27, #SE_HEAD]
    bl SYM(out_bytes)
    SAY ln_dash
    ldp x0, x1, [x27, #SE_HINT]
    bl SYM(out_bytes)
    SAY ln_new_line
13: add x27, x27, #SE_SIZE
    lsr x28, x28, #1
    b 12b
14: SAY ln_new_line
    add x25, x25, #LR_SIZE
    sub x26, x26, #1
    b 11b

20: SAY ln_js_total
    mov x0, x24
    bl SYM(out_u64)
    SAY ln_js_issues
    mov x0, x23
    bl SYM(out_u64)
    SAY ln_js_results
21: cbz x26, 29f
    cmp x25, x22
    b.eq 22f
    SAY ln_comma
22: ldr x20, [x25, #LR_ISSUE]
    SAY ln_js_id
    ldp x0, x1, [x20, #I_ID]
    bl SYM(out_quoted)
    SAY ln_js_title
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    ldp x0, x1, [sp, #96]
    bl SYM(out_quoted)
    SAY ln_js_type
    ldp x0, x1, [x20, #I_TYPE]
    bl SYM(out_quoted)
    SAY ln_js_missing
    bl ln_first
    mov x20, #0                     // how many
23: tbz x28, #0, 25f
    cbz x20, 24f
    SAY ln_comma
24: ldp x0, x1, [x27, #SE_HEAD]
    bl SYM(out_quoted)
    add x20, x20, #1
25: add x27, x27, #SE_SIZE
    lsr x28, x28, #1
    cbnz x28, 23b
    SAY ln_js_warnings
    mov x0, x20
    bl SYM(out_u64)
    SAY ln_js_suggestions
    bl ln_first
    mov x20, #0
26: tbz x28, #0, 28f
    cbz x20, 27f
    SAY ln_comma
27: SAY ln_js_section
    ldp x0, x1, [x27, #SE_HEAD]
    bl SYM(out_quoted)
    SAY ln_js_hint
    ldp x0, x1, [x27, #SE_HINT]
    bl SYM(out_quoted)
    SAY ln_js_close
    add x20, x20, #1
28: add x27, x27, #SE_SIZE
    lsr x28, x28, #1
    cbnz x28, 26b
    SAY ln_js_close_both
    add x25, x25, #LR_SIZE
    sub x26, x26, #1
    b 21b
29: SAY ln_js_end
    mov x0, #0
    b 99f

40: mov x0, #ST_NONE                // a rich terminal
    bl SYM(txt_new)
    mov x26, x0
    mov x9, #ST_WARNING
    mov x10, #ST_SUCCESS
    cmp x24, #0
    csel x9, x10, x9, eq
    stp x21, x9, [sp, #96]
    str x24, [sp, #112]
    ADDR x1, ln_panel_head
    add x2, sp, #96
    bl SYM(txt_fmt)
    cbnz x23, 41f
    mov x0, x26
    ADDR x1, ln_panel_clean
    add x2, sp, #96
    bl SYM(txt_fmt)
    b 49f
41: mov x20, #0                     // the kind
    str xzr, [sp, #136]             // bit 0: --acceptance-criteria would do for one, bit 1: not for one
42: add x9, x19, #LN_COUNTS
    ldr x11, [x9, x20, lsl #3]
    cbz x11, 47f
    ADDR x9, ln_kinds
    add x9, x9, x20, lsl #5         // KI_SIZE
    ldp x9, x10, [x9, #KI_NAME]
    stp x9, x10, [sp, #96]
    str x11, [sp, #112]
    mov x0, x26
    ADDR x1, ln_panel_kind
    add x2, sp, #96
    bl SYM(txt_fmt)
    mov x25, #0
43: cmp x25, x23
    b.hs 46f
    add x9, x22, x25, lsl #4
    ldr w10, [x9, #LR_KIND]
    cmp x10, x20
    b.ne 45f
    ldr x9, [x9, #LR_ISSUE]
    str x9, [sp, #128]
    PUT ST_WARNING, ln_dot
    ldr x9, [sp, #128]
    ldp x9, x10, [x9, #I_ID]
    stp x9, x10, [sp, #96]
    str x10, [sp, #112]
    add x0, sp, #96
    bl SYM(text_clean)
    ldp x2, x3, [sp, #96]           // `br` puts it there as it is. With control characters in it that isn't here yet
    ldr x9, [sp, #112]
    cmp x9, x3
    b.ne 98f
    mov x0, x26
    mov x1, #ST_SECTION
    bl SYM(txt_add)
    PUT PC_PLAIN, ln_space
    ldr x9, [sp, #128]
    add x0, x9, #I_TYPE
    bl SYM(style_type)
    mov x1, x0
    mov x0, x26
    bl SYM(txt_open)
    mov x0, x26
    ADDR x1, ln_kind_open
    mov x2, #ln_kind_open_len
    bl SYM(txt_put)
    ldr x9, [sp, #128]
    ldp x1, x2, [x9, #I_TYPE]
    mov x0, x26
    bl SYM(txt_put)
    mov x0, x26
    ADDR x1, ln_kind_end
    mov x2, #ln_kind_end_len
    bl SYM(txt_put)
    ldr x0, [sp, #128]
    mov x1, #I_TITLE
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 98f
    add x0, sp, #96
    bl SYM(text_clean)
    ldp x2, x3, [sp, #96]
    mov x0, x26
    mov x1, #ST_BOLD
    bl SYM(txt_add)
    PUT PC_PLAIN, ln_new_line
    add x9, x22, x25, lsl #4
    bl ln_first_of
44: cbz x28, 45f
    tbz x28, #0, 441f
    ldr x9, [x27, #SE_FIELD]
    mov x10, #2
    cmp x9, #0
    csinc x10, x10, xzr, eq
    ldr x9, [sp, #136]
    orr x9, x9, x10
    str x9, [sp, #136]
    PUT ST_DIM, ln_missing
    ldp x2, x3, [x27, #SE_HEAD]
    mov x0, x26
    mov x1, #ST_WARNING
    bl SYM(txt_add)
    PUT ST_DIM, ln_dash
    ldp x2, x3, [x27, #SE_HINT]
    mov x0, x26
    mov x1, #ST_DIM
    bl SYM(txt_add)
    PUT PC_PLAIN, ln_new_line
441:
    add x27, x27, #SE_SIZE
    lsr x28, x28, #1
    b 44b
45: add x25, x25, #1
    b 43b
46: PUT PC_PLAIN, ln_new_line
47: add x20, x20, #1
    cmp x20, #KINDS
    b.lo 42b
    ldr x9, [sp, #136]
    ADDR x2, ln_tip_text
    mov x3, #ln_tip_text_len
    tbz x9, #0, 48f
    ADDR x2, ln_tip_field
    mov x3, #ln_tip_field_len
    tbz x9, #1, 48f
    ADDR x2, ln_tip_both
    mov x3, #ln_tip_both_len
48: mov x0, x26
    mov x1, #ST_DIM
    bl SYM(txt_add)
49: mov x0, #ST_BOLD
    ADDR x1, ln_title
    mov x2, #ln_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x26
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    cbnz x0, 98f
96: cmp x24, #0                     // warnings are status 1, but not beside JSON
    cset x0, ne
    b 99f
98: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret
END(cmd_lint)

// ln_first(), and ln_first_of(LR * in x9): x27 the first section of its kind, x28 the bits of those that it hasn't (leaf)
ln_first:
    mov x9, x25
ln_first_of:
    ldp w10, w28, [x9, #LR_KIND]
    ADDR x11, ln_kinds
    add x11, x11, x10, lsl #5       // KI_SIZE
    ldr x27, [x11, #KI_FIRST]
    ret

NOTE_STACK
