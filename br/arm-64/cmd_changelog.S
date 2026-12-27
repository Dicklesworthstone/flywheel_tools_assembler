// cmd_changelog.S (arm64): `br changelog` (cli/commands/changelog.rs): the closed issues by type, all of them or since a date, a tag or a commit.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "asked.h"
#include "git.h"

#define DATE_SIZE 16               // DATE: i64 seconds since 1970, u32 nanoseconds
#define DATE_ERR_YEAR 5            // api.h: the date is there, but outside the years 0 to 9999

// What is asked for, and the tracker
#define CL_LINE 0
#define CL_SETUP L_SIZE
#define CL_SET (CL_SETUP + SU_SIZE)
#define CL_SINCE (CL_SET + SET_SIZE)       // DATE
#define CL_LABEL (CL_SINCE + DATE_SIZE)    // STR: what stands for it, `all` without one
#define CL_UNTIL (CL_LABEL + 16)           // STR: now
#define CL_HAS_SINCE (CL_UNTIL + 16)       // u64
#define CL_ROWS (CL_HAS_SINCE + 8)         // CW[], in br's order
#define CL_NROWS (CL_ROWS + 8)
#define CL_KINDS (CL_NROWS + 8)            // TALLY[]: the types that there are, in the order of their bytes
#define CL_NKINDS (CL_KINDS + 8)
#define CL_SIZE (CL_NKINDS + 8)

// A closed issue
#define CW_ISSUE 0
#define CW_TYPE 16         // STR
#define CW_CLOSED 32       // DATE
#define CW_HAS_CLOSED 48   // u64
#define CW_SIZE 64

// A type with a name of its own
#define CK_NAME 0          // STR
#define CK_LABEL 16        // STR
#define CK_ICON 32         // STR
#define CK_SIZE 48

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
TEXT_LIT cl_bug, "bug"
TEXT_LIT cl_bug_is, "Bug Fixes"
TEXT_LIT cl_bug_icon, "\360\237\220\233"
TEXT_LIT cl_feature, "feature"
TEXT_LIT cl_feature_is, "Features"
TEXT_LIT cl_feature_icon, "\342\234\250"
TEXT_LIT cl_task, "task"
TEXT_LIT cl_task_is, "Tasks"
TEXT_LIT cl_task_icon, "\342\234\205"
TEXT_LIT cl_epic, "epic"
TEXT_LIT cl_epic_is, "Epics"
TEXT_LIT cl_epic_icon, "\360\237\217\206"
TEXT_LIT cl_chore, "chore"
TEXT_LIT cl_chore_is, "Maintenance"
TEXT_LIT cl_chore_icon, "\360\237\247\271"
TEXT_LIT cl_docs, "docs"
TEXT_LIT cl_docs_is, "Documentation"
TEXT_LIT cl_docs_icon, "\360\237\223\232"
TEXT_LIT cl_question, "question"
TEXT_LIT cl_question_is, "Questions Resolved"
TEXT_LIT cl_question_icon, "\342\235\223"
TEXT_LIT cl_other_icon, "\360\237\223\213"

TEXT_LIT cl_closed, "closed"
TEXT_LIT cl_all, "all"
TEXT_LIT cl_all_time, "all time"

TEXT_LIT cl_js_since, "{\"since\":"
TEXT_LIT cl_js_until, ",\"until\":"
TEXT_LIT cl_js_total, ",\"total_closed\":"
TEXT_LIT cl_js_groups, ",\"groups\":["
TEXT_LIT cl_js_type, "{\"issue_type\":"
TEXT_LIT cl_js_label, ",\"label\":"
TEXT_LIT cl_js_issues, ",\"issues\":["
TEXT_LIT cl_js_id, "{\"id\":"
TEXT_LIT cl_js_title, ",\"title\":"
TEXT_LIT cl_js_priority, ",\"priority\":\"P"
TEXT_LIT cl_js_closed, "\",\"closed_at\":"
TEXT_LIT cl_js_quote, "\""
TEXT_LIT cl_js_close, "}"
TEXT_LIT cl_js_close_both, "]}"
TEXT_LIT cl_js_end, "]}\n"
TEXT_LIT cl_comma, ","

TEXT_LIT cl_head, "Changelog since "
TEXT_LIT cl_head_count, " ("
TEXT_LIT cl_head_end, " closed issues):\n"
TEXT_LIT cl_new_line, "\n"
TEXT_LIT cl_colon, ":\n"
TEXT_LIT cl_entry, "- [P"
TEXT_LIT cl_entry_end, "] "
TEXT_LIT cl_space, " "

TEXT_LIT cl_title, "Changelog"
TEXT_LIT cl_arrow, " \342\206\222 "
TEXT_LIT cl_two_lines, "\n\n"
TEXT_LIT cl_nothing, "No closed issues in this period.\n"
TEXT_LIT cl_dot, "  \342\200\242 "
cl_panel_id:               // words: STR
    T_STYLE ST_SECTION
    .ascii " ("
    T_ARG 0
    .ascii ")"
    T_PLAIN
    .ascii "\n"
    T_END
cl_panel_kind:             // words: STR icon, STR label
    T_STYLE ST_BOLD
    T_ARG 0
    .ascii " "
    T_ARG 2
    .ascii "\n"
    T_END
cl_panel_one:
    T_STYLE ST_SUCCESS
    .ascii "Closed: 1 issue"
    T_END
cl_panel_many:             // words: how many
    T_STYLE ST_SUCCESS
    .ascii "Closed: "
    T_NUMBER 0
    .ascii " issues"
    T_END

cl_f_commit: .asciz "git reference"
cl_f_tag: .asciz "git tag reference"
cl_f_since: .asciz "since"
TEXT_LIT cl_dash, "cannot start with '-'"
cl_io: .asciz "IO_ERROR"
TEXT_LIT cl_external, "External command failed: git: "
TEXT_LIT cl_git_quoted, "\"git\""
cl_k_command: .asciz "command"
cl_k_reason: .asciz "reason"
TEXT_LIT cl_no_commit_root, "Cannot resolve git reference '"
TEXT_LIT cl_no_tag_root, "Cannot resolve git tag '"
TEXT_LIT cl_no_root, "' without a git repository for the targeted project"
TEXT_LIT cl_no_commit, "Failed to resolve git reference: "
TEXT_LIT cl_no_tag, "Failed to resolve git tag: "
TEXT_LIT cl_bad_date, "Invalid git date: "
TEXT_LIT cl_bad_tag_date, "Invalid git tag date: "
TEXT_LIT cl_chrono_invalid, "input contains invalid characters"
TEXT_LIT cl_chrono_short, "premature end of input"
TEXT_LIT cl_chrono_long, "trailing input"
TEXT_LIT cl_tags, "refs/tags/"
TEXT_LIT cl_peeled, "^{commit}"

cl_w_rev_parse: .asciz "rev-parse"
cl_w_toplevel: .asciz "--show-toplevel"
cl_w_verify: .asciz "--verify"
cl_w_quiet: .asciz "--quiet"
cl_w_show: .asciz "show"
cl_w_s: .asciz "-s"
cl_w_format: .asciz "--format=%cI"
cl_w_each_ref: .asciz "for-each-ref"
cl_w_tagger: .asciz "--format=%(taggerdate:iso-strict)"

RELRO
.p2align 3
cl_kinds:
    .quad cl_bug, cl_bug_len, cl_bug_is, cl_bug_is_len, cl_bug_icon, cl_bug_icon_len
    .quad cl_feature, cl_feature_len, cl_feature_is, cl_feature_is_len, cl_feature_icon, cl_feature_icon_len
    .quad cl_task, cl_task_len, cl_task_is, cl_task_is_len, cl_task_icon, cl_task_icon_len
    .quad cl_epic, cl_epic_len, cl_epic_is, cl_epic_is_len, cl_epic_icon, cl_epic_icon_len
    .quad cl_chore, cl_chore_len, cl_chore_is, cl_chore_is_len, cl_chore_icon, cl_chore_icon_len
    .quad cl_docs, cl_docs_len, cl_docs_is, cl_docs_is_len, cl_docs_icon, cl_docs_icon_len
    .quad cl_question, cl_question_len, cl_question_is, cl_question_is_len, cl_question_icon, cl_question_icon_len
cl_kinds_end:
cl_words_root:
    .quad cl_w_rev_parse, cl_w_toplevel, 0
cl_error_keys:
    .quad cl_k_command, cl_k_reason

TEXT

// cl_is(p, n, q, m) -> 1 if they are the same text
.p2align 2
cl_is:
    cmp x1, x3
    b.eq 1f
    mov x0, #0
    ret
1:  mov x9, x1
    mov x1, x2
    mov x2, x9
    cbz x2, 2f
    b SYM(k_equal)
2:  mov x0, #1
    ret

// cl_length(C string) -> its length (leaf)
.p2align 2
cl_length:
    mov x9, x0
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x9, x9, #1
    sub x0, x9, x0
    ret

// cl_joined(p, n, q, m, r, k) -> a C string of the three, in new memory
//   x19 where it goes on
.p2align 2
cl_joined:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    str x19, [sp, #16]
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    stp x4, x5, [sp, #64]
    add x0, x1, x3
    add x0, x0, x5
    add x0, x0, #1
    bl SYM(arena_alloc)
    mov x9, x0
    add x10, sp, #32
    mov x11, #3
1:  ldp x12, x13, [x10], #16
2:  cbz x13, 3f
    ldrb w14, [x12], #1
    strb w14, [x9], #1
    sub x13, x13, #1
    b 2b
3:  subs x11, x11, #1
    b.ne 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// cl_said(p, n, C string or 0, q, m) -> br's error for a git that failed, its status or NOT_MINE. The reason is p, the string made clean, and q
//   x19 what was put out before  x20 the string  x21, x22 q and m
.p2align 2
cl_said:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] the reason  [sp, #64] the object  [sp, #80] its two values, or the message's two parts
    mov x20, x2
    mov x21, x3
    mov x22, x4
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    bl SYM(out_bytes)
    cbz x20, 1f
    mov x0, x20
    bl cl_length
    mov x1, x0
    mov x0, x20
    mov x2, #0
    bl SYM(out_clean)
1:  mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
    mov x0, x19
    add x1, sp, #48
    bl SYM(out_taken)
    ADDR x9, cl_git_quoted
    mov x10, #cl_git_quoted_len
    stp x9, x10, [sp, #80]
    ldp x0, x1, [sp, #48]
    add x2, sp, #96
    bl SYM(err_jtext)
    ADDR x0, cl_error_keys
    add x1, sp, #80
    mov x2, #2
    add x3, sp, #64
    bl SYM(err_ctx_object)
    ADDR x9, cl_external
    mov x10, #cl_external_len
    stp x9, x10, [sp, #80]
    ldp x9, x10, [sp, #48]
    stp x9, x10, [sp, #96]
    ADDR x0, cl_io
    add x1, sp, #80
    mov x2, #2
    mov x3, #0
    add x4, sp, #64
    bl SYM(error_put)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// cl_top(C string) -> the working tree around this folder as git names it, a C string, 0 if there is none, or -1 for NOT_MINE
.p2align 2
cl_top:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ADDR x1, cl_words_root
    mov x2, #GIT_OUTPUT
    add x3, sp, #16
    bl SYM(git_run)
    cmp x0, #1
    b.ne 9f
    ldp x0, x1, [sp, #16]
    cbz x1, 8f
    bl SYM(k_utf8)
    cbz x0, 7f
    add x0, sp, #16
    bl SYM(text_trim)
    ldp x0, x1, [sp, #16]
    cbz x1, 8f
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    bl cl_joined
    b 9f
7:  mov x0, #-1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32         // NOT_MINE is -1
    ret

// cl_root(CL *) -> the repository of the project: around issues.jsonl, or else around .beads. As cl_top
//   x19 the CL
.p2align 2
cl_root:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #CL_LINE
    bl SYM(git_clock)
    ldp x0, x1, [x19, #(CL_SETUP + SU_JSONL)]
1:  cbz x1, 7f
    sub x1, x1, #1
    ldrb w9, [x0, x1]
    cmp w9, #'/'
    b.ne 1b
    cmp x1, #0
    cinc x1, x1, eq
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    bl cl_joined
    bl cl_top
    cbnz x0, 9f
    ldp x0, x1, [x19, #(CL_SETUP + SU_DIR)]
    mov x2, #0
    mov x3, #0
    mov x4, #0
    mov x5, #0
    bl cl_joined
    bl cl_top
    b 9f
7:  mov x0, #-1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// cl_date(STR *said, DATE *out, p, n) -> 0 if git said a date, or the status of br's error, which begins with p and ends as chrono says why, or
// NOT_MINE where that isn't known
//   x19 said  x20 out  x21, x22 p and n
.p2align 2
cl_date:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    ldp x0, x1, [x19]
    mov x2, x20
    bl SYM(date_parse_rfc3339)
    cbz x0, 9f
    ldp x9, x10, [x19]
    ADDR x3, cl_chrono_short
    mov x4, #cl_chrono_short_len
    cmp x10, #19                    // chrono's parse_rfc3339 asks for this many first
    b.lo 5f
    ADDR x3, cl_chrono_invalid
    mov x4, #cl_chrono_invalid_len
    mov x11, #0
1:  ldrb w12, [x9, x11]             // 0000-00-00
    cmp x11, #4
    b.eq 2f
    cmp x11, #7
    b.eq 2f
    sub w12, w12, #'0'
    cmp w12, #10
    b.hs 5f
    b 3f
2:  cmp w12, #'-'
    b.ne 5f
3:  add x11, x11, #1
    cmp x11, #10
    b.lo 1b
    mov x0, x9                      // a day. If a date is in the first line, the rest is too much
    mov x1, x10
    bl SYM(k_line)
    ldp x9, x10, [x19]
    cmp x0, x10
    b.hs 8f
    mov x1, x0
    mov x0, x9
    mov x2, x20
    bl SYM(date_parse_rfc3339)
    cbnz x0, 8f
    ADDR x3, cl_chrono_long
    mov x4, #cl_chrono_long_len
5:  mov x0, x21
    mov x1, x22
    mov x2, #0
    bl cl_said
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cl_commit(CL *, C string ref, root or 0) -> when this commit was made, into CL_SINCE: 0, or a status after br's message, or NOT_MINE
//   x19 the CL  x20 ref  x21 root
.p2align 2
cl_commit:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] what git says  [sp, #64] the words
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldrb w9, [x20]
    cmp w9, #'-'
    b.ne 1f
    ADDR x0, cl_f_commit
    ADDR x1, cl_dash
    mov x2, #cl_dash_len
    bl SYM(error_validation)
    b 9f
1:  cbnz x21, 2f
    ADDR x0, cl_no_commit_root
    mov x1, #cl_no_commit_root_len
    mov x2, x20
    ADDR x3, cl_no_root
    mov x4, #cl_no_root_len
    bl cl_said
    b 9f
2:  ADDR x9, cl_w_show
    ADDR x10, cl_w_s
    stp x9, x10, [sp, #64]
    ADDR x9, cl_w_format
    stp x9, x20, [sp, #80]
    str xzr, [sp, #96]
    mov x0, x21
    add x1, sp, #64
    mov x2, #GIT_OUTPUT
    add x3, sp, #48
    bl SYM(git_run)
    tbnz x0, #63, 9f
    cbnz x0, 3f
    ADDR x0, cl_no_commit
    mov x1, #cl_no_commit_len
    mov x2, x20
    mov x3, #0
    mov x4, #0
    bl cl_said
    b 9f
3:  add x0, sp, #48
    bl SYM(text_trim)
    add x0, sp, #48
    add x1, x19, #CL_SINCE
    ADDR x2, cl_bad_date
    mov x3, #cl_bad_date_len
    bl cl_date
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_tag(CL *, C string tag, root or 0) -> when this tag was made, or else its commit, into CL_SINCE. As cl_commit
//   x19 the CL  x20 the tag  x21 root  x22 refs/tags/TAG
.p2align 2
cl_tag:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] what git says  [sp, #64] the words
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldrb w9, [x20]
    cmp w9, #'-'
    b.ne 1f
    ADDR x0, cl_f_tag
    ADDR x1, cl_dash
    mov x2, #cl_dash_len
    bl SYM(error_validation)
    b 9f
1:  cbnz x21, 2f
    ADDR x0, cl_no_tag_root
    mov x1, #cl_no_tag_root_len
    mov x2, x20
    ADDR x3, cl_no_root
    mov x4, #cl_no_root_len
    bl cl_said
    b 9f
2:  mov x0, x20
    bl cl_length
    mov x3, x0
    ADDR x0, cl_tags
    mov x1, #cl_tags_len
    mov x2, x20
    mov x4, #0
    mov x5, #0
    bl cl_joined
    mov x22, x0
    ADDR x9, cl_w_rev_parse
    ADDR x10, cl_w_verify
    stp x9, x10, [sp, #64]
    ADDR x9, cl_w_quiet
    stp x9, x22, [sp, #80]
    str xzr, [sp, #96]
    mov x0, x21
    add x1, sp, #64
    mov x2, #GIT_OUTPUT
    add x3, sp, #48
    bl SYM(git_run)
    tbnz x0, #63, 9f
    cbz x0, 7f
    ADDR x9, cl_w_each_ref
    ADDR x10, cl_w_tagger
    stp x9, x10, [sp, #64]
    stp x22, xzr, [sp, #80]
    mov x0, x21
    add x1, sp, #64
    mov x2, #GIT_OUTPUT
    add x3, sp, #48
    bl SYM(git_run)
    tbnz x0, #63, 9f
    cbz x0, 7f
    add x0, sp, #48
    bl SYM(text_trim)
    ldr x9, [sp, #56]
    cbz x9, 3f
    add x0, sp, #48
    add x1, x19, #CL_SINCE
    ADDR x2, cl_bad_tag_date
    mov x3, #cl_bad_tag_date_len
    bl cl_date
    b 9f
3:  mov x0, x22                     // a light tag has no date
    bl cl_length
    mov x1, x0
    mov x0, x22
    ADDR x2, cl_peeled
    mov x3, #cl_peeled_len
    mov x4, #0
    mov x5, #0
    bl cl_joined
    mov x1, x0
    mov x0, x19
    mov x2, x21
    bl cl_commit
    b 9f
7:  ADDR x0, cl_no_tag
    mov x1, #cl_no_tag_len
    mov x2, x20
    mov x3, #0
    mov x4, #0
    bl cl_said
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// cl_asked(CL *) -> since when: CL_SINCE, CL_HAS_SINCE and CL_LABEL. 0, or a status after br's message, or NOT_MINE
//   x19 the CL  x20 the value  x21 1 for a tag, 0 for a commit
.p2align 2
cl_asked:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x9, cl_all
    mov x10, #cl_all_len
    stp x9, x10, [x19, #CL_LABEL]
    mov x21, #1
    add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE_TAG
    bl SYM(line_value)
    mov x20, x0
    cbnz x0, 1f
    mov x21, #0
    add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE_COMMIT
    bl SYM(line_value)
    mov x20, x0
    cbz x0, 5f

1:  mov x0, x20
    bl cl_length
    mov x1, x0
    mov x0, x20
    stp x0, x1, [x19, #CL_LABEL]
    cbz x1, 11f
    bl SYM(k_utf8)
    cbz x0, 8f
11: cbnz x21, 3f
    ldp x9, x10, [x19, #CL_LABEL]   // seven characters of a commit
    mov x11, #0                     // bytes
    mov x12, #0                     // characters
2:  cmp x11, x10
    b.hs 3f
    ldrb w13, [x9, x11]
    and w13, w13, #0xc0
    cmp w13, #0x80
    cinc x12, x12, ne
    cmp x12, #7
    b.hi 21f
    add x11, x11, #1
    b 2b
21: str x11, [x19, #(CL_LABEL + 8)]
3:  mov x0, x19
    bl cl_root
    tbnz x0, #63, 8f
    mov x2, x0
    mov x0, x19
    mov x1, x20
    cbz x21, 4f
    bl cl_tag
    b 6f
4:  bl cl_commit
    b 6f

5:  add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE
    bl SYM(line_value)
    cbz x0, 7f
    mov x20, x0
    bl cl_length
    stp x20, x0, [x19, #CL_LABEL]
    cbz x0, 51f
    mov x1, x0
    mov x0, x20
    bl SYM(k_utf8)
    cbz x0, 8f
51: ldp x0, x1, [x19, #CL_LABEL]
    mov x2, #0
    mov x3, #0
    add x4, x19, #CL_SINCE
    bl SYM(date_parse_flexible)
    cmp x0, #DATE_ERR_YEAR          // it only is compared, so any year will do
    b.eq 61f
    cbz x0, 61f
    ADDR x1, cl_f_since
    add x2, x19, #CL_SINCE
    bl SYM(date_emit_error)
    b 9f
6:  cbnz x0, 9f
61: mov x9, #1
    str x9, [x19, #CL_HAS_SINCE]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// cl_find(CL *) -> 0 or NOT_MINE: the closed issues since then, by priority, the newest first, and their types
//   x19 the CL  x20 the issue  x21 how many are left  x22 KEY[]  x23 how many  x24 CW[]  x25 the names of types, STR[]
.p2align 2
cl_find:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80] a STR
    mov x19, x0
    ldp x20, x21, [x19, #(CL_SET + S_ISSUES)]
    lsl x0, x21, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
1:  cbz x21, 3f
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 2f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, cl_closed
    mov x3, #cl_closed_len
    bl cl_is
    cbz x0, 2f
    ldr x9, [x20, #I_CREATED_SEC]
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
    ldr x12, [x19, #(CL_SET + S_COUNT)]
    sub x12, x12, x21
    str w12, [x11, #K_INDEX]
    add x23, x23, #1
2:  add x20, x20, #ISSUE_SIZE
    sub x21, x21, #1
    b 1b
3:  mov x0, x22
    mov x1, x23
    ldr x2, [x19, #(CL_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    mov x22, x0
    lsl x0, x23, #6                 // CW_SIZE
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x24, x0
    str x0, [x19, #CL_ROWS]
    lsl x0, x23, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    mov x25, x0
    mov x21, #0
4:  cbz x23, 7f
    ldr w9, [x22, #K_INDEX]
    add x22, x22, #16
    sub x23, x23, #1
    ldr x10, [x19, #(CL_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x20, x9, x11, x10
    str xzr, [x24, #CW_HAS_CLOSED]
    ldp x0, x1, [x20, #I_CLOSED_AT]
    cbnz x1, 41f
    ldr w9, [x20, #I_BITS]          // a line without it was closed when it was changed last (sync/mod.rs normalize_issue)
    tst w9, #IB_ODD                 // but a row says itself whether it has the date
    b.ne 5f
    ldp x0, x1, [x20, #I_UPDATED_AT]
41: add x2, x24, #CW_CLOSED
    bl SYM(date_read)
    cbnz x0, 8f
    mov x9, #1
    str x9, [x24, #CW_HAS_CLOSED]
5:  ldr x9, [x19, #CL_HAS_SINCE]
    cbz x9, 6f
    ldr x9, [x24, #CW_HAS_CLOSED]
    cbz x9, 4b
    ldr x9, [x24, #CW_CLOSED]
    ldr x10, [x19, #CL_SINCE]
    cmp x9, x10
    b.lt 4b
    b.gt 6f
    ldr w9, [x24, #(CW_CLOSED + 8)]
    ldr w10, [x19, #(CL_SINCE + 8)]
    cmp w9, w10
    b.lo 4b
6:  str x20, [x24, #CW_ISSUE]
    mov x0, x20
    mov x1, #I_TYPE
    add x2, x24, #CW_TYPE
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x9, x10, [x24, #CW_TYPE]
    add x11, x25, x21, lsl #4
    stp x9, x10, [x11]
    add x21, x21, #1
    add x24, x24, #CW_SIZE
    b 4b
7:  str x21, [x19, #CL_NROWS]
    mov x0, x25
    mov x1, x21
    add x2, x19, #CL_KINDS
    bl SYM(strs_tally)
    str x0, [x19, #CL_NKINDS]
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cl_named(const STR *type, STR *label, STR *icon): how the heading calls a type: one of br's, or itself with a capital
//   x19 the type  x20 label  x21 icon  x22 the next of cl_kinds
.p2align 2
cl_named:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] the clean type  [sp, #64] its first character  [sp, #80] that as a capital
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x22, cl_kinds
1:  ldp x0, x1, [x19]
    ldp x2, x3, [x22, #CK_NAME]
    bl cl_is
    cbz x0, 2f
    ldp x9, x10, [x22, #CK_LABEL]
    stp x9, x10, [x20]
    ldp x9, x10, [x22, #CK_ICON]
    stp x9, x10, [x21]
    b 9f
2:  add x22, x22, #CK_SIZE
    ADDR x9, cl_kinds_end
    cmp x22, x9
    b.lo 1b
    ADDR x9, cl_other_icon
    mov x10, #cl_other_icon_len
    stp x9, x10, [x21]
    ldp x9, x10, [x19]
    stp x9, x10, [sp, #48]
    stp x9, x10, [x20]
    cbz x10, 9f
    add x0, sp, #48
    bl SYM(text_clean)
    ldp x9, x10, [sp, #48]
    mov x11, #1
3:  cmp x11, x10
    b.hs 4f
    ldrb w12, [x9, x11]
    and w12, w12, #0xc0
    cmp w12, #0x80
    b.ne 4f
    add x11, x11, #1
    b 3b
4:  stp x9, x11, [sp, #64]
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [sp, #48]
    add x0, sp, #64
    add x1, sp, #80
    bl SYM(text_upper)
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [sp, #48]
    mov x4, #0
    mov x5, #0
    bl cl_joined
    ldr x9, [sp, #88]
    ldr x10, [sp, #56]
    add x9, x9, x10
    stp x0, x9, [x20]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// cl_brief(p, n, STR *out) -> 0 or NOT_MINE: the day of a date of RFC 3339 as it stands there, or the text itself, clean
//   x19 out
.p2align 2
cl_brief:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] DATE
    mov x19, x2
    stp x0, x1, [x19]
    cmp x1, #10
    b.ls 5f
    ldrb w9, [x0, #10]
    cmp w9, #' '                    // T, t or a space
    b.eq 1f
    orr w10, w9, #0x20
    cmp w10, #'t'
    b.ne 5f
1:  mov x9, #0                      // three colons at most: with seconds in the offset chrono takes no date
    mov x10, #0
2:  ldrb w11, [x0, x9]
    cmp w11, #':'
    cinc x10, x10, eq
    add x9, x9, #1
    cmp x9, x1
    b.lo 2b
    cmp x10, #3
    b.hi 5f
    add x2, sp, #32
    bl SYM(date_parse_rfc3339)
    cbnz x0, 5f
    mov x9, #10
    str x9, [x19, #8]
    b 9f
5:  ldr x9, [x19, #8]
    cbz x9, 9f
    mov x0, x19
    bl SYM(text_clean)
9:  mov x0, #0
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t cmd_changelog(void)
//   x19 the CL  x20 the TALLY  x21 how many types are left  x22 the next CW  x23 how many are left  x24 how many of this type were shown
//   x25 the issue  x26 the panel's text  x27 0 plain text, 1 or 2 a panel, 3 JSON
FN(cmd_changelog)
    stp x29, x30, [sp, #-176]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    // [sp, #96] words for txt_fmt: the icon, the label  [sp, #128] STR  [sp, #144] STR  [sp, #160] DATE
    mov x0, #CL_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_CHANGELOG
    add x1, x19, #CL_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    add x0, x19, #CL_SETUP
    bl SYM(setup_open)
    cbnz x0, 99f
    add x0, x19, #CL_SETUP
    add x1, x19, #CL_SET
    bl SYM(issue_all)
    cbz x0, 1f
    ldr w9, [x19, #(CL_SETUP + SU_HAS_DB)]      // br asks git before it reads the rows. Which of two errors it is then isn't here yet
    cbz w9, 2f
    add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE
    bl SYM(line_value)
    cbnz x0, 98f
    add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE_TAG
    bl SYM(line_value)
    cbnz x0, 98f
    add x0, x19, #CL_LINE
    mov w1, #OPT_SINCE_COMMIT
    bl SYM(line_value)
    cbnz x0, 98f
2:  add x0, x19, #CL_SETUP
    bl SYM(read_failed)
    b 99f
1:  mov x0, x19
    bl cl_asked
    cbnz x0, 99f
    mov x0, x19
    bl cl_find
    cbnz x0, 99f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_NOW_SEC]
    ldr x11, [x9, #CTX_NOW_NSEC]
    str x10, [sp, #160]
    str x11, [sp, #168]
    add x0, sp, #160
    add x1, x19, #CL_UNTIL
    bl SYM(date_format_chrono)

    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x27, #3
    tst x9, #F_JSON
    b.ne 10f
    tst x9, #F_QUIET
    b.ne 96f
    bl SYM(rich_mode)
    tbnz x0, #63, 99f
    mov x27, x0
    cbnz x0, 11f
    SAY cl_head                     // plain text
    ldp x0, x1, [x19, #CL_LABEL]
    mov x2, #0
    bl SYM(out_clean)
    SAY cl_head_count
    ldr x0, [x19, #CL_NROWS]
    bl SYM(out_u64)
    SAY cl_head_end
    b 20f

10: SAY cl_js_since
    ldp x0, x1, [x19, #CL_LABEL]
    bl SYM(out_quoted)
    SAY cl_js_until
    ldp x0, x1, [x19, #CL_UNTIL]
    bl SYM(out_quoted)
    SAY cl_js_total
    ldr x0, [x19, #CL_NROWS]
    bl SYM(out_u64)
    SAY cl_js_groups
    b 20f

11: mov x0, #ST_NONE                // a rich terminal
    bl SYM(txt_new)
    mov x26, x0
    ADDR x9, cl_all_time
    mov x10, #cl_all_time_len
    stp x9, x10, [sp, #128]
    ldp x0, x1, [x19, #CL_LABEL]
    ADDR x2, cl_all
    mov x3, #cl_all_len
    bl cl_is
    cbnz x0, 12f
    ldp x0, x1, [x19, #CL_LABEL]
    add x2, sp, #128
    bl cl_brief
12: ldp x0, x1, [x19, #CL_UNTIL]
    add x2, sp, #144
    bl cl_brief
    ldp x2, x3, [sp, #128]
    mov x0, x26
    mov x1, #ST_SECTION
    bl SYM(txt_add)
    mov x0, x26
    ADDR x1, cl_arrow
    mov x2, #cl_arrow_len
    bl SYM(txt_put)
    mov x0, x26
    ldp x1, x2, [sp, #144]
    bl SYM(txt_put)
    mov x0, x26
    ADDR x1, cl_two_lines
    mov x2, #cl_two_lines_len
    bl SYM(txt_put)
    ldr x9, [x19, #CL_NKINDS]
    cbnz x9, 20f
    PUT ST_DIM, cl_nothing

20: ldp x20, x21, [x19, #CL_KINDS]  // the types
21: cbz x21, 40f
    add x0, x20, #TL_NAME
    add x1, sp, #112
    add x2, sp, #96
    bl cl_named
    cbz x27, 22f
    cmp x27, #3
    b.eq 23f
    ldp x9, x10, [sp, #112]
    stp x9, x10, [sp, #128]
    cbz x10, 211f
    add x0, sp, #128
    bl SYM(text_clean)
    ldp x9, x10, [sp, #128]
    stp x9, x10, [sp, #112]
211:
    mov x0, x26
    ADDR x1, cl_panel_kind
    add x2, sp, #96
    bl SYM(txt_fmt)
    b 25f
22: SAY cl_new_line
    ldp x0, x1, [sp, #112]
    mov x2, #0
    bl SYM(out_clean)
    SAY cl_colon
    b 25f
23: ldr x9, [x19, #CL_KINDS]
    cmp x20, x9
    b.eq 24f
    SAY cl_comma
24: SAY cl_js_type
    ldp x0, x1, [x20, #TL_NAME]
    bl SYM(out_quoted)
    SAY cl_js_label
    ldp x0, x1, [sp, #112]
    bl SYM(out_quoted)
    SAY cl_js_issues

25: ldp x22, x23, [x19, #CL_ROWS]
    mov x24, #0
26: cbz x23, 36f
    ldp x0, x1, [x22, #CW_TYPE]
    ldp x2, x3, [x20, #TL_NAME]
    bl cl_is
    cbz x0, 35f
    ldr x25, [x22, #CW_ISSUE]
    mov x0, x25
    mov x1, #I_TITLE
    add x2, sp, #144
    bl SYM(issue_text)
    cbnz x0, 98f
    cbz x27, 31f
    cmp x27, #3
    b.eq 32f

    PUT ST_DIM, cl_dot
    ldr x9, [sp, #152]
    cbz x9, 27f
    add x0, sp, #144
    bl SYM(text_clean)
    ldp x2, x3, [sp, #144]
    mov x0, x26
    mov x1, #PC_PLAIN
    bl SYM(txt_add)
27: ldp x9, x10, [x25, #I_ID]
    stp x9, x10, [sp, #128]
    add x0, sp, #128
    bl SYM(text_clean)
    mov x0, x26
    ADDR x1, cl_panel_id
    add x2, sp, #128
    bl SYM(txt_fmt)
    b 34f

31: SAY cl_entry
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    SAY cl_entry_end
    ldp x0, x1, [x25, #I_ID]
    mov x2, #0
    bl SYM(out_clean)
    SAY cl_space
    ldp x0, x1, [sp, #144]
    mov x2, #0
    bl SYM(out_clean)
    SAY cl_new_line
    b 34f

32: cbz x24, 33f
    SAY cl_comma
33: SAY cl_js_id
    ldp x0, x1, [x25, #I_ID]
    bl SYM(out_quoted)
    SAY cl_js_title
    ldp x0, x1, [sp, #144]
    bl SYM(out_quoted)
    SAY cl_js_priority
    ldr w0, [x25, #I_PRIORITY]
    bl SYM(out_u64)
    ldr x9, [x22, #CW_HAS_CLOSED]
    cbz x9, 331f
    SAY cl_js_closed
    add x0, x22, #CW_CLOSED
    add x1, sp, #128
    bl SYM(date_format_chrono)
    ldp x0, x1, [sp, #128]
    bl SYM(out_quoted)
    b 332f
331:
    SAY cl_js_quote
332:
    SAY cl_js_close

34: add x24, x24, #1
35: add x22, x22, #CW_SIZE
    sub x23, x23, #1
    b 26b
36: cbz x27, 38f
    cmp x27, #3
    b.eq 37f
    PUT PC_PLAIN, cl_new_line
    b 38f
37: SAY cl_js_close_both
38: add x20, x20, #TL_SIZE
    sub x21, x21, #1
    b 21b

40: cbz x27, 96f
    cmp x27, #3
    b.ne 41f
    SAY cl_js_end
    b 96f
41: ldr x9, [x19, #CL_NROWS]
    str x9, [sp, #96]
    ADDR x1, cl_panel_one
    ADDR x10, cl_panel_many
    cmp x9, #1
    csel x1, x1, x10, eq
    mov x0, x26
    add x2, sp, #96
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, cl_title
    mov x2, #cl_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x26
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 99f
96: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #176
    ret
END(cmd_changelog)

NOTE_STACK
