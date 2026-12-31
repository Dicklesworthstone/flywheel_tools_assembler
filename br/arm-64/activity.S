// activity.S (arm64): what git says of issues.jsonl in the last hours, for `br stats` and `br status` (cli/commands/stats.rs,
// compute_recent_activity and what is below it). `br` keeps the answer in a row of `metadata`, and asks git again only if HEAD has moved
// or a commit has left the window. So does this.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "page.h"
#include "git.h"
#include "asked.h"

// An entry of `metadata`
#define AE_ROOT 0          // STR, all three
#define AE_HEAD 16
#define AE_PATH 32
#define AE_HOURS 48        // u64
#define AE_ENDS 56         // u64: 1 if it is good up to AE_END, 0 for as long as HEAD doesn't move
#define AE_END 64          // i64, seconds since 1970
#define AE_ACT 72          // ACTIVITY
#define AE_SIZE (AE_ACT + AC_SIZE + 8)

// CHANGE, as api.h has it
#define CHG_PAGER 0
#define CHG_DB 8
#define CHG_SETUP 16
#define CHG_NOW 40
#define CHG_SIZE 64

#define HOUR 3600

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
TEXT_LIT ac_js_hours, "{\"hours_tracked\":"
TEXT_LIT ac_js_commits, ",\"commit_count\":"
TEXT_LIT ac_js_created, ",\"issues_created\":"
TEXT_LIT ac_js_closed, ",\"issues_closed\":"
TEXT_LIT ac_js_updated, ",\"issues_updated\":"
TEXT_LIT ac_js_reopened, ",\"issues_reopened\":"
TEXT_LIT ac_js_total, ",\"total_changes\":"
TEXT_LIT ac_js_end, "}"

TEXT_LIT ac_root, "{\"repo_root\":"
TEXT_LIT ac_head, ",\"repo_head\":"
TEXT_LIT ac_path, ",\"pathspec\":"
TEXT_LIT ac_hours, ",\"hours\":"
TEXT_LIT ac_until, ",\"valid_until_epoch\":"
TEXT_LIT ac_null, "null"
TEXT_LIT ac_activity, ",\"activity\":"

TEXT_LIT ac_key, "stats_recent_activity:"
TEXT_LIT ac_colon, ":"
TEXT_LIT ac_ago, " hours ago"
TEXT_LIT ac_dots, ".."

ac_log: .asciz "log"
ac_diff: .asciz "diff"
ac_quiet: .asciz "--quiet"
ac_format: .asciz "--format=__BR_ACTIVITY_COMMIT__:%H\t%ct"
ac_patch: .asciz "--patch"
ac_unified: .asciz "--unified=0"
ac_no_color: .asciz "--no-color"
ac_no_ext: .asciz "--no-ext-diff"
ac_since: .asciz "--since"
ac_dashes: .asciz "--"
TEXT_LIT ac_marker, "__BR_ACTIVITY_COMMIT__:"

TEXT_LIT ac_closed, "closed"
TEXT_LIT ac_tombstone, "tombstone"

RELRO
.p2align 3
ac_names:                  // of ACTIVITY's numbers
    .quad ac_js_hours, ac_js_hours_len
    .quad ac_js_commits, ac_js_commits_len
    .quad ac_js_created, ac_js_created_len
    .quad ac_js_closed, ac_js_closed_len
    .quad ac_js_updated, ac_js_updated_len
    .quad ac_js_reopened, ac_js_reopened_len
    .quad ac_js_total, ac_js_total_len
ac_log_words:              // the 0 is the time, the last one the file
    .quad ac_log, ac_format, ac_patch, ac_unified, ac_no_color, ac_no_ext, ac_since
#define AW_SINCE 56
    .quad 0, ac_dashes
#define AW_PATH 72
    .quad 0, 0
#define AW_SIZE 88
ac_diff_words:
    .quad ac_diff, ac_quiet
#define AD_RANGE 16
    .quad 0, ac_dashes
#define AD_PATH 32
    .quad 0, 0
#define AD_SIZE 48

TEXT

// void activity_json(const ACTIVITY *): {"hours_tracked":.. as `br` prints it
FN(activity_json)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ADDR x20, ac_names
    mov x21, #7
1:  ldp x0, x1, [x20], #16
    bl SYM(out_bytes)
    ldr x0, [x19], #8
    bl SYM(out_u64)
    subs x21, x21, #1
    b.ne 1b
    SAY ac_js_end
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(activity_json)

// ac_take(uint64_t from, STR *out): what was put out since that length becomes a text, with a NUL behind it
ac_take:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x0, [x9, #CTX_OUT_LEN]
    sub x0, x0, x19
    add x0, x0, #1
    bl SYM(arena_alloc)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_OUT_PTR]
    str x19, [x9, #CTX_OUT_LEN]
    add x10, x10, x19
    sub x11, x11, x19
    stp x0, x11, [x20]
1:  cbz x11, 2f
    ldrb w12, [x10], #1
    strb w12, [x0], #1
    sub x11, x11, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ac_from() -> where the answer ends now
ac_from:
    ADDR x9, SYM(g_ctx)
    ldr x0, [x9, #CTX_OUT_LEN]
    ret

// ac_entry(const AE *, STR *out): the row's value, as `br` writes it
ac_entry:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    bl ac_from
    mov x21, x0
    SAY ac_root
    ldp x0, x1, [x19, #AE_ROOT]
    bl SYM(out_quoted)
    SAY ac_head
    ldp x0, x1, [x19, #AE_HEAD]
    bl SYM(out_quoted)
    SAY ac_path
    ldp x0, x1, [x19, #AE_PATH]
    bl SYM(out_quoted)
    SAY ac_hours
    ldr x0, [x19, #AE_HOURS]
    bl SYM(out_u64)
    SAY ac_until
    ldr x9, [x19, #AE_ENDS]
    cbz x9, 1f
    ldr x0, [x19, #AE_END]
    bl SYM(out_i64)
    b 2f
1:  SAY ac_null
2:  SAY ac_activity
    add x0, x19, #AE_ACT
    bl SYM(activity_json)
    SAY ac_js_end
    mov x0, x21
    mov x1, x20
    bl ac_take
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ---------------------------------------------------------------- lines of issues.jsonl as they stand, without what an import makes of them

// RAW: an issue's line
#define RW_VALUE 0         // JSONV, an object
#define RW_ID 24           // STR
#define RW_LINE 40         // STR
#define RW_STATE 56        // u64: 1 closed, 2 tombstone, 0 anything else
#define RW_SIZE 64
// RAWS: the issues of one side of a patch
#define RS_LIST 0          // RAW[]
#define RS_COUNT 8
#define RS_HASH 16         // u32[], by id: the index + 1, or 0
#define RS_MASK 24
#define RAWS_SIZE 32

// JSONV, as api.h has it
#define JV_KIND 0
#define JV_A 8
#define JV_B 16
#define JV_SIZE 24
#define JV_NULL 0
#define JV_U64 2
#define JV_I64 3
#define JV_STR 5
#define JV_ARRAY 6
#define JV_OBJECT 7

// How a field is compared
#define FD_END 0
#define FD_TEXT 1          // "" isn't the same as nothing
#define FD_WORD 2          // in small letters, FD_ELSE if it isn't there
#define FD_META 3          // white space alone is nothing
#define FD_DATE 4
#define FD_NUMBER 5        // or a yes and no. FD_ELSE if it isn't there
#define FD_LABELS 6        // sorted, each once
#define FD_LIST 7          // of what FD_ELSE says, in any order
#define FD_NAME 0
#define FD_LEN 8           // u32
#define FD_KIND 12         // u32
#define FD_ELSE 16
#define FD_SIZE 24
.macro FIELD_OF name, kind, else=0
    .quad \name
    .long \name\()_len
    .long \kind
    .quad \else
.endm

RODATA
TEXT_LIT rw_id, "id"
TEXT_LIT rw_title, "title"
TEXT_LIT rw_description, "description"
TEXT_LIT rw_design, "design"
TEXT_LIT rw_acceptance, "acceptance_criteria"
TEXT_LIT rw_prerequisites, "prerequisites"
TEXT_LIT rw_notes, "notes"
TEXT_LIT rw_status, "status"
TEXT_LIT rw_priority, "priority"
TEXT_LIT rw_issue_type, "issue_type"
TEXT_LIT rw_assignee, "assignee"
TEXT_LIT rw_owner, "owner"
TEXT_LIT rw_minutes, "estimated_minutes"
TEXT_LIT rw_created_by, "created_by"
TEXT_LIT rw_closed_at, "closed_at"
TEXT_LIT rw_close_reason, "close_reason"
TEXT_LIT rw_session, "closed_by_session"
TEXT_LIT rw_due_at, "due_at"
TEXT_LIT rw_defer_until, "defer_until"
TEXT_LIT rw_external_ref, "external_ref"
TEXT_LIT rw_source_system, "source_system"
TEXT_LIT rw_source_repo, "source_repo"
TEXT_LIT rw_deleted_at, "deleted_at"
TEXT_LIT rw_deleted_by, "deleted_by"
TEXT_LIT rw_delete_reason, "delete_reason"
TEXT_LIT rw_original_type, "original_type"
TEXT_LIT rw_compacted_at, "compacted_at"
TEXT_LIT rw_commit, "compacted_at_commit"
TEXT_LIT rw_original_size, "original_size"
TEXT_LIT rw_sender, "sender"
TEXT_LIT rw_ephemeral, "ephemeral"
TEXT_LIT rw_pinned, "pinned"
TEXT_LIT rw_is_template, "is_template"
TEXT_LIT rw_context, "agent_context"
TEXT_LIT rw_compaction, "compaction_level"
TEXT_LIT rw_labels, "labels"
TEXT_LIT rw_dependencies, "dependencies"
TEXT_LIT rw_comments, "comments"
TEXT_LIT rw_issue_id, "issue_id"
TEXT_LIT rw_depends_on, "depends_on_id"
TEXT_LIT rw_type, "type"
TEXT_LIT rw_created_at, "created_at"
TEXT_LIT rw_updated_at, "updated_at"
TEXT_LIT rw_metadata, "metadata"
TEXT_LIT rw_thread, "thread_id"
TEXT_LIT rw_author, "author"
TEXT_LIT rw_text, "text"
TEXT_LIT rw_open, "open"
TEXT_LIT rw_task, "task"
TEXT_LIT rw_inprogress, "inprogress"
TEXT_LIT rw_in_progress, "in_progress"
#define RW_NEVER (1 << 62)     /* no i32 */

RELRO
.p2align 3
ac_dates:
    .quad rw_created_at, rw_created_at_len, rw_updated_at, rw_updated_at_len, rw_closed_at, rw_closed_at_len, rw_due_at, rw_due_at_len
    .quad rw_defer_until, rw_defer_until_len, rw_deleted_at, rw_deleted_at_len, rw_compacted_at, rw_compacted_at_len, 0, 0
rw_word_open: .quad rw_open, rw_open_len
rw_word_task: .quad rw_task, rw_task_len
rw_fields:                 // sync_equals, model/mod.rs. What changes most comes first
    FIELD_OF rw_status, FD_WORD, rw_word_open
    FIELD_OF rw_title, FD_TEXT
    FIELD_OF rw_description, FD_TEXT
    FIELD_OF rw_notes, FD_TEXT
    FIELD_OF rw_priority, FD_NUMBER, 2
    FIELD_OF rw_assignee, FD_TEXT
    FIELD_OF rw_close_reason, FD_TEXT
    FIELD_OF rw_closed_at, FD_DATE
    FIELD_OF rw_design, FD_TEXT
    FIELD_OF rw_acceptance, FD_TEXT
    FIELD_OF rw_prerequisites, FD_TEXT
    FIELD_OF rw_issue_type, FD_WORD, rw_word_task
    FIELD_OF rw_owner, FD_TEXT
    FIELD_OF rw_minutes, FD_NUMBER, RW_NEVER
    FIELD_OF rw_created_by, FD_TEXT
    FIELD_OF rw_session, FD_TEXT
    FIELD_OF rw_due_at, FD_DATE
    FIELD_OF rw_defer_until, FD_DATE
    FIELD_OF rw_external_ref, FD_TEXT
    FIELD_OF rw_source_system, FD_TEXT
    FIELD_OF rw_source_repo, FD_TEXT
    FIELD_OF rw_deleted_at, FD_DATE
    FIELD_OF rw_deleted_by, FD_TEXT
    FIELD_OF rw_delete_reason, FD_TEXT
    FIELD_OF rw_original_type, FD_TEXT
    FIELD_OF rw_compacted_at, FD_DATE
    FIELD_OF rw_commit, FD_TEXT
    FIELD_OF rw_original_size, FD_NUMBER, RW_NEVER
    FIELD_OF rw_sender, FD_TEXT
    FIELD_OF rw_ephemeral, FD_NUMBER
    FIELD_OF rw_pinned, FD_NUMBER
    FIELD_OF rw_is_template, FD_NUMBER
    FIELD_OF rw_context, FD_TEXT
    FIELD_OF rw_compaction, FD_NUMBER
    FIELD_OF rw_labels, FD_LABELS
    FIELD_OF rw_dependencies, FD_LIST, rw_links
    FIELD_OF rw_comments, FD_LIST, rw_texts
    .quad 0, 0, 0
rw_links:                  // struct Dependency
    FIELD_OF rw_depends_on, FD_TEXT
    FIELD_OF rw_type, FD_WORD, rw_word_open
    FIELD_OF rw_issue_id, FD_TEXT
    FIELD_OF rw_created_at, FD_DATE
    FIELD_OF rw_created_by, FD_TEXT
    FIELD_OF rw_metadata, FD_META
    FIELD_OF rw_thread, FD_TEXT
    .quad 0, 0, 0
rw_texts:                  // Comment::sync_key: not its number
    FIELD_OF rw_issue_id, FD_TEXT
    FIELD_OF rw_created_at, FD_DATE
    FIELD_OF rw_author, FD_TEXT
    FIELD_OF rw_text, FD_TEXT
    .quad 0, 0, 0

TEXT

// ac_is(const STR *, p, n) -> 1 if it is that text
.p2align 2
ac_is:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.eq 1f
    mov x0, #0
    ret
1:  cbz x2, 2f
    mov x0, x9
    b SYM(k_equal)
2:  mov x0, #1
    ret

// rw_get(const JSONV *object, p, n) -> the value, or 0 if it isn't there, or null
.p2align 2
rw_get:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_NULL
    csel x0, x0, xzr, ne
9:  ldp x29, x30, [sp], #16
    ret

// rw_word(const JSONV *, const STR *otherwise, STR *out): in small letters, and `inprogress` as br calls it
.p2align 2
rw_word:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    cbnz x0, 1f
    ldp x9, x10, [x1]
    stp x9, x10, [x19]
    b 9f
1:  add x0, x0, #JV_A
    mov x1, x19
    bl SYM(text_lower)
    mov x0, x19
    ADDR x1, rw_inprogress
    mov x2, #rw_inprogress_len
    bl ac_is
    cbz x0, 9f
    ADDR x9, rw_in_progress
    mov x10, #rw_in_progress_len
    stp x9, x10, [x19]
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// rw_same(const FIELD *, const JSONV *a, const JSONV *b) -> 1 if two objects are the same in all of these fields, 0, or NOT_MINE for a date
// that can't be read
//   x19 the field  x20 a  x21 b  x22 a's value, or 0  x23 b's  x24 how
.p2align 2
rw_same:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..95] = two STRs or DATEs
    mov x19, x0
    mov x20, x1
    mov x21, x2
1:  ldr x1, [x19, #FD_NAME]
    cbz x1, 7f
    ldp w2, w24, [x19, #FD_LEN]
    mov x0, x20
    bl rw_get
    mov x22, x0
    ldr x1, [x19, #FD_NAME]
    ldr w2, [x19, #FD_LEN]
    mov x0, x21
    bl rw_get
    mov x23, x0
    cmp x24, #FD_NUMBER
    b.eq 4f
    b.hi 5f
    cmp x24, #FD_WORD
    b.ne 2f
    mov x0, x22
    ldr x1, [x19, #FD_ELSE]
    add x2, sp, #64
    bl rw_word
    mov x0, x23
    ldr x1, [x19, #FD_ELSE]
    add x2, sp, #80
    bl rw_word
    b 3f
2:  stp xzr, xzr, [sp, #64]
    stp xzr, xzr, [sp, #80]
    cbz x22, 21f
    ldp x9, x10, [x22, #JV_A]
    stp x9, x10, [sp, #64]
21: cbz x23, 22f
    ldp x9, x10, [x23, #JV_A]
    stp x9, x10, [sp, #80]
22: cmp x24, #FD_META
    b.ne 23f
    add x0, sp, #64
    bl rw_blank
    cmp x0, #0
    csel x22, xzr, x22, ne
    add x0, sp, #80
    bl rw_blank
    cmp x0, #0
    csel x23, xzr, x23, ne
23: cmp x22, #0                     // is only one of them there?
    cset x9, eq
    cmp x23, #0
    cset x10, eq
    cmp x9, x10
    b.ne 8f
    cbz x22, 6f
3:  add x0, sp, #64
    ldp x1, x2, [sp, #80]
    bl ac_is
    cbnz x0, 6f
    cmp x24, #FD_DATE
    b.ne 8f
    ldp x0, x1, [sp, #64]           // written in another way, but perhaps the same moment
    add x2, sp, #64
    bl SYM(date_read)
    cbnz x0, 81f
    ldp x0, x1, [sp, #80]
    add x2, sp, #80
    bl SYM(date_read)
    cbnz x0, 81f
    ldr x9, [sp, #64]
    ldr x10, [sp, #80]
    cmp x9, x10
    b.ne 8f
    ldr w9, [sp, #72]
    ldr w10, [sp, #88]
    cmp w9, w10
    b.ne 8f
    b 6f
4:  ldr x9, [x19, #FD_ELSE]
    mov x10, x9
    cbz x22, 41f
    ldr x9, [x22, #JV_A]
41: cbz x23, 42f
    ldr x10, [x23, #JV_A]
42: cmp x9, x10
    b.ne 8f
    b 6f
5:  mov x0, x22
    mov x1, x23
    cmp x24, #FD_LABELS
    b.ne 51f
    bl rw_sets
    b 52f
51: ldr x2, [x19, #FD_ELSE]
    bl rw_list
52: cmp x0, #1
    b.ne 9f
6:  add x19, x19, #FD_SIZE
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
    b 9f
81: mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// rw_blank(const STR *) -> 1 if there is nothing but white space in it
.p2align 2
rw_blank:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    ldp x9, x10, [x0]
    stp x9, x10, [sp, #16]
    cbz x10, 1f
    add x0, sp, #16
    bl SYM(text_trim)
1:  ldr x9, [sp, #24]
    cmp x9, #0
    cset x0, eq
    ldp x29, x30, [sp], #32
    ret

// rw_sets(const JSONV *a, const JSONV *b) -> 1 if both have the same ones, 0
//   x19 b, then how many are left  x20 TALLY of a  x21 how many  x22 TALLY of b
.p2align 2
rw_sets:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = TALLY *
    mov x19, x1
    add x1, sp, #48
    bl rw_strs
    mov x21, x0
    ldr x20, [sp, #48]
    mov x0, x19
    add x1, sp, #48
    bl rw_strs
    ldr x22, [sp, #48]
    cmp x0, x21
    b.ne 8f
    mov x19, x21
1:  cbz x19, 7f
    mov x0, x20
    ldp x1, x2, [x22, #TL_NAME]
    bl ac_is
    cbz x0, 8f
    add x20, x20, #TL_SIZE
    add x22, x22, #TL_SIZE
    sub x19, x19, #1
    b 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// rw_strs(const JSONV *array, or 0, TALLY **out) -> how many texts there are in it, sorted and each once
.p2align 2
rw_strs:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x1
    str xzr, [x21]
    cbz x0, 8f
    ldp x19, x20, [x0, #JV_A]
    cbz x20, 8f
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, x20
1:  ldp x11, x12, [x19, #JV_A]
    add x19, x19, #JV_SIZE
    stp x11, x12, [x9], #16
    subs x10, x10, #1
    b.ne 1b
    mov x1, x20
    mov x2, x21
    bl SYM(strs_tally)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// rw_list(const JSONV *a, const JSONV *b, const FIELD *) -> 1 if two arrays, or 0 for an empty one, have the same objects in any order, 0, or
// NOT_MINE
//   x19 the one  x20 the others  x21 how many ones are left  x22 how many others  x23 which others are taken  x24 the next to look at
//   x25 FIELD
.p2align 2
rw_list:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x25, x2
    mov x19, #0
    mov x21, #0
    mov x20, #0
    mov x22, #0
    cbz x0, 1f
    ldp x19, x21, [x0, #JV_A]
1:  cbz x1, 2f
    ldp x20, x22, [x1, #JV_A]
2:  cmp x21, x22
    b.ne 8f
    cbz x21, 7f
    mov x0, x22
    bl SYM(arena_alloc)
    mov x23, x0
3:  mov x24, #0
4:  cmp x24, x22
    b.hs 8f                         // nobody is like this one
    ldrb w9, [x23, x24]
    cbnz w9, 5f
    mov x0, x25
    mov x1, x19
    mov x9, #JV_SIZE
    madd x2, x24, x9, x20
    bl rw_same
    tbnz x0, #63, 9f
    cbnz x0, 6f
5:  add x24, x24, #1
    b 4b
6:  mov w9, #1
    strb w9, [x23, x24]
    add x19, x19, #JV_SIZE
    subs x21, x21, #1
    b.ne 3b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---------------------------------------------------------------- the patches of git log

// rw_slot(const RAWS *, const STR *id) -> where in RS_HASH this id is, or would be
//   x19 RAWS  x20 id  x21 where
.p2align 2
rw_slot:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    movz x21, #0x2325               // FNV-1a
    movk x21, #0x8422, lsl #16
    movk x21, #0x9ce4, lsl #32
    movk x21, #0xcbf2, lsl #48
    movz x11, #0x1b3
    movk x11, #0x100, lsl #32
    ldp x9, x10, [x20]
1:  cbz x10, 2f
    ldrb w12, [x9], #1
    eor x21, x21, x12
    mul x21, x21, x11
    sub x10, x10, #1
    b 1b
2:  lsr x9, x21, #32
    eor x21, x21, x9
3:  ldp x9, x10, [x19, #RS_HASH]
    and x21, x21, x10
    ldr w9, [x9, x21, lsl #2]
    cbz w9, 9f
    sub w9, w9, #1
    ldr x0, [x19, #RS_LIST]
    add x0, x0, x9, lsl #6          // RW_SIZE
    add x0, x0, #RW_ID
    ldp x1, x2, [x20]
    bl ac_is
    cbnz x0, 9f
    add x21, x21, #1
    b 3b
9:  ldr x9, [x19, #RS_HASH]
    add x0, x9, x21, lsl #2
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ac_doubt(const JSONV *) -> 1 if this object, or one in its lists, has a date in another form than 2026-01-02T03:04:05, a fraction, and Z or
// +01:00. chrono takes many more, and issue_parses not all of them
//   x19 the object  x20 a name in ac_dates
.p2align 2
ac_doubt:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #JV_KIND]
    cmp x9, #JV_OBJECT
    b.ne 7f
    ADDR x20, ac_dates
1:  ldp x1, x2, [x20], #16
    cbz x1, 5f
    mov x0, x19
    bl rw_get
    cbz x0, 1b
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_STR
    b.ne 1b
    ldp x9, x10, [x0, #JV_A]
    cmp x10, #20                    // the shortest one
    b.lo 8f
    ldrb w11, [x9, #4]
    cmp w11, #'-'
    b.ne 8f
    ldrb w11, [x9, #7]
    cmp w11, #'-'
    b.ne 8f
    ldrb w11, [x9, #10]
    cmp w11, #'T'
    b.ne 8f
    ldrb w11, [x9, #13]
    cmp w11, #':'
    b.ne 8f
    ldrb w11, [x9, #16]
    cmp w11, #':'
    b.ne 8f
2:  ldrb w11, [x9], #1              // digits and + - . : T Z alone
    sub w12, w11, #'0'
    cmp w12, #10                    // the 11th is the colon
    b.ls 3f
    cmp w11, #'T'
    b.eq 3f
    cmp w11, #'Z'
    b.eq 3f
    cmp w11, #','
    b.eq 8f
    sub w12, w11, #'+'
    cmp w12, #3
    b.hi 8f
3:  subs x10, x10, #1
    b.ne 2b
    b 1b
5:  mov x0, x19
    ADDR x1, rw_dependencies
    mov x2, #rw_dependencies_len
    bl ac_doubts
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, rw_comments
    mov x2, #rw_comments_len
    bl ac_doubts
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ac_doubts(const JSONV *object, p, n) -> 1 if there is one in the list that has this name
.p2align 2
ac_doubts:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    bl rw_get
    cbz x0, 9f
    ldr x9, [x0, #JV_KIND]
    ldp x19, x20, [x0, #JV_A]
    mov x0, #0
    cmp x9, #JV_ARRAY
    b.ne 9f
1:  mov x0, #0
    cbz x20, 9f
    mov x0, x19
    bl ac_doubt
    cbnz x0, 9f
    add x19, x19, #JV_SIZE
    sub x20, x20, #1
    b 1b
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ac_read(const STR *lines, RAWS *) -> 0 or NOT_MINE: the issues of these lines, each of which ends with a new line. One that isn't an issue is
// no change, and of two with the same id the last one counts
//   x19 the line  x20 the end  x21 RAWS  x22 the line's bytes and its \n  x23 the new RAW
.p2align 2
ac_read:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #56] = the slot, [sp, #64..95] = JSONV_ERR, or STR
    mov x21, x1
    ldp x19, x20, [x0]
    add x20, x19, x20
    mov x22, #1                     // how many lines are there?
    mov x9, x19
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x9], #1
    cmp w10, #'\n'
    cinc x22, x22, eq
    b 1b
2:  lsl x0, x22, #6                 // RW_SIZE
    bl SYM(arena_alloc)
    stp x0, xzr, [x21, #RS_LIST]
    clz x9, x22                     // more than twice as many places
    mov x10, #64
    sub x9, x10, x9
    mov x10, #2
    lsl x22, x10, x9
    lsl x0, x22, #2
    bl SYM(arena_alloc)
    sub x9, x22, #1
    stp x0, x9, [x21, #RS_HASH]
3:  cmp x19, x20
    b.hs 7f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x22, x0, #1
    mov x0, x19
    sub x1, x22, #1
    bl SYM(issue_parses)
    tbnz x0, #63, 9f
    ldp x9, x10, [x21, #RS_LIST]    // behind the last one. If its id is there, it takes that place
    add x23, x9, x10, lsl #6
    cbnz x0, 31f
    mov x0, x19                     // br skips it too. But for a date?
    sub x1, x22, #1
    add x2, x23, #RW_VALUE
    add x3, sp, #64
    bl SYM(jsonv_parse)
    cbnz x0, 6f
    add x0, x23, #RW_VALUE
    bl ac_doubt
    cbz x0, 6f
    b 8f
31:
    mov x0, x19
    sub x1, x22, #1
    stp x0, x1, [x23, #RW_LINE]
    add x2, x23, #RW_VALUE
    add x3, sp, #64
    bl SYM(jsonv_parse)
    cbnz x0, 8f
    add x0, x23, #RW_VALUE
    ADDR x1, rw_id
    mov x2, #rw_id_len
    bl rw_get
    cbz x0, 8f
    ldp x9, x10, [x0, #JV_A]
    stp x9, x10, [x23, #RW_ID]
    add x0, x23, #RW_VALUE
    ADDR x1, rw_status
    mov x2, #rw_status_len
    bl rw_get
    ADDR x1, rw_word_open
    add x2, sp, #64
    bl rw_word
    add x0, sp, #64
    ADDR x1, ac_closed
    mov x2, #ac_closed_len
    bl ac_is
    str x0, [x23, #RW_STATE]
    cbnz x0, 4f
    add x0, sp, #64
    ADDR x1, ac_tombstone
    mov x2, #ac_tombstone_len
    bl ac_is
    lsl x0, x0, #1
    str x0, [x23, #RW_STATE]
4:  mov x0, x21
    add x1, x23, #RW_ID
    bl rw_slot
    ldr w9, [x0]
    cbnz w9, 5f
    ldr x10, [x21, #RS_COUNT]
    add x10, x10, #1
    str x10, [x21, #RS_COUNT]
    str w10, [x0]
    b 6f
5:  sub w9, w9, #1
    ldr x10, [x21, #RS_LIST]
    add x9, x10, x9, lsl #6
    mov x10, #RW_SIZE
51: ldr x11, [x23], #8
    str x11, [x9], #8
    subs x10, x10, #8
    b.ne 51b
6:  add x19, x19, x22
    b 3b
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ac_commit(const STR *removed, const STR *added, ACTIVITY *) -> 0 or NOT_MINE: what one commit did to the issues. Both texts are lines of
// issues.jsonl
//   x19 ACTIVITY  x20 the issue now  x21 how many are left  x22 what it was before  x23 the lines
.p2align 2
ac_commit:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64] = RAWS before, [sp, #96] = RAWS after
    mov x19, x2
    mov x23, x1
    add x1, sp, #64
    bl ac_read
    cbnz x0, 9f
    mov x0, x23
    add x1, sp, #96
    bl ac_read
    cbnz x0, 9f
    ldp x20, x21, [sp, #(96 + RS_LIST)]
1:  cbz x21, 8f
    add x0, sp, #64
    add x1, x20, #RW_ID
    bl rw_slot
    ldr w9, [x0]
    ldr x10, [x20, #RW_STATE]
    cbnz w9, 3f
    cmp x10, #2                     // a new one
    b.eq 7f
    mov x9, #AC_CREATED
    b 6f
3:  sub w9, w9, #1
    ldr x11, [sp, #(64 + RS_LIST)]
    add x22, x11, x9, lsl #6
    ldr x11, [x22, #RW_STATE]
    cmp x10, #1
    b.ne 4f
    mov x9, #AC_CLOSED              // it is closed, and wasn't closed or deleted
    cbz x11, 6f
    b 5f
4:  cbnz x10, 5f
    mov x9, #AC_REOPENED
    cmp x11, #1
    b.eq 6f
5:  add x0, x22, #RW_LINE           // byte for byte the same?
    ldp x1, x2, [x20, #RW_LINE]
    bl ac_is
    cbnz x0, 7f
    ADDR x0, rw_fields
    add x1, x22, #RW_VALUE
    add x2, x20, #RW_VALUE
    bl rw_same
    tbnz x0, #63, 9f
    cbnz x0, 7f
    mov x9, #AC_UPDATED
6:  ldr x10, [x19, x9]
    add x10, x10, #1
    str x10, [x19, x9]
    ldr x10, [x19, #AC_TOTAL]
    add x10, x10, #1
    str x10, [x19, #AC_TOTAL]
7:  add x20, x20, #RW_SIZE
    sub x21, x21, #1
    b 1b
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ac_seconds(p, n, int64_t *out) -> 1: the number behind the last tab, 0 if there is none
ac_seconds:
    add x1, x0, x1
    mov x9, x1
1:  cmp x9, x0
    b.ls 8f
    ldrb w10, [x9, #-1]!
    cmp w10, #'\t'
    b.ne 1b
    add x9, x9, #1
    mov x11, #0
    mov x13, #10
    mov x14, #0                     // how many digits
    mov x15, #0                     // is there a minus
    cmp x9, x1
    b.hs 8f
    ldrb w10, [x9]
    cmp w10, #'-'
    b.ne 2f
    mov x15, #1
    add x9, x9, #1
2:  cmp x9, x1
    b.hs 3f
    ldrb w10, [x9], #1
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 8f
    madd x11, x11, x13, x10
    add x14, x14, #1
    cmp x14, #18
    b.hi 8f
    b 2b
3:  cbz x14, 8f
    cmp x15, #0
    cneg x11, x11, ne
    str x11, [x2]
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ac_patches(const STR *log, ACTIVITY *, int64_t *first) -> 1 if the first commit's time is known, 0 if not, or NOT_MINE
//   x19 the line  x20 the end  x21 ACTIVITY  x22 the line's bytes  x23 is a commit open?  x24 is its time known?  x25 its time
//   x26 where the texts of removed and added lines begin: two STRs behind the frame, and the room behind each
ac_patches:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] = STR removed, [sp, #96..111] = STR added, [sp, #112] = first, [sp, #120] = i64
    ldp x19, x20, [x0]
    mov x21, x1
    str x2, [sp, #112]
    mov x23, #0
    mov x24, #0
    mov x25, #0
    add x0, x20, #1
    mov x22, x0
    lsl x0, x0, #1
    bl SYM(arena_alloc)
    add x9, x0, x22
    stp x0, xzr, [sp, #80]
    stp x9, xzr, [sp, #96]
    add x20, x19, x20
1:  cmp x19, x20
    b.hs 7f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    mov x22, x0
    cbz x22, 6f
    ldrb w9, [x19]
    cmp w9, #'_'
    b.eq 2f
    add x26, sp, #96
    cmp w9, #'+'
    b.eq 4f
    add x26, sp, #80
    cmp w9, #'-'
    b.eq 4f
    b 6f
2:  mov x9, #ac_marker_len
    cmp x22, x9
    b.lo 6f
    mov x0, x19
    ADDR x1, ac_marker
    mov x2, #ac_marker_len
    bl SYM(k_equal)
    cbz x0, 6f
    cbz x23, 3f
    add x0, sp, #80
    add x1, sp, #96
    mov x2, x21
    bl ac_commit
    cbnz x0, 9f
    str xzr, [sp, #88]
    str xzr, [sp, #104]
3:  mov x23, #1
    ldr x9, [x21, #AC_COMMITS]
    add x9, x9, #1
    str x9, [x21, #AC_COMMITS]
    mov x0, x19
    mov x1, x22
    add x2, sp, #120
    bl ac_seconds
    cbz x0, 6f
    ldr x9, [sp, #120]
    cmp x24, #0
    csel x25, x25, x9, ne
    cmp x9, x25
    csel x25, x9, x25, lt
    mov x24, #1
    b 6f
4:  cmp x22, #2                     // an issue's line begins with a brace
    b.lo 6f
    ldrb w9, [x19, #1]
    cmp w9, #'{'
    b.ne 6f
    add x0, x19, #1
    sub x1, x22, #1
    bl SYM(k_utf8)
    cbz x0, 6f
    ldp x9, x10, [x26]
    add x11, x9, x10
    add x12, x19, #1
    sub x13, x22, #1
5:  ldrb w14, [x12], #1
    strb w14, [x11], #1
    subs x13, x13, #1
    b.ne 5b
    mov w14, #'\n'
    strb w14, [x11]
    add x10, x10, x22
    str x10, [x26, #8]
6:  add x19, x19, x22
    add x19, x19, #1
    b 1b
7:  cbz x23, 8f
    add x0, sp, #80
    add x1, sp, #96
    mov x2, x21
    bl ac_commit
    cbnz x0, 9f
8:  ldr x9, [sp, #112]
    str x25, [x9]
    mov x0, x24
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ---------------------------------------------------------------- the row that `br` keeps

// ac_row_cb(const DB_ROW *, {STR key, STR value} *) -> 0: takes the value of the row with this key, the last one of them
ac_row_cb:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..55] = DB_VAL
    mov x19, x0
    mov x20, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    mov x0, x20
    ldp x1, x2, [sp, #(32 + DV_PTR)]
    bl ac_is
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(32 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    stp x9, x10, [x20, #16]
8:  mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ac_field(const JSONV *object, p, n, kind) -> its value of that kind, or 0
ac_field:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x3
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0]
    cmp x9, x19
    csel x0, x0, xzr, eq
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ac_parse(const STR *value, AE *) -> 0, or NOT_MINE: the row, if it is as `br` writes it
//   x19 the value  x20 AE  x21 the activity  x22 the names  x23 where the number goes  x24 how many are left
ac_parse:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] = JSONV, [sp, #96..127] = JSONV_ERR, [sp, #128..143] = STR
    mov x19, x0
    mov x20, x1
    ldp x0, x1, [x19]
    add x2, sp, #64
    add x3, sp, #96
    bl SYM(jsonv_parse)
    cbnz x0, 8f
    ldr x9, [sp, #64]
    cmp x9, #JV_OBJECT
    b.ne 8f
    add x0, sp, #64
    ADDR x1, ac_root                // ,"name": without the first two and the last two
    add x1, x1, #2
    mov x2, #(ac_root_len - 4)
    mov x3, #JV_STR
    bl ac_field
    cbz x0, 8f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #AE_ROOT]
    add x0, sp, #64
    ADDR x1, ac_head
    add x1, x1, #2
    mov x2, #(ac_head_len - 4)
    mov x3, #JV_STR
    bl ac_field
    cbz x0, 8f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #AE_HEAD]
    add x0, sp, #64
    ADDR x1, ac_path
    add x1, x1, #2
    mov x2, #(ac_path_len - 4)
    mov x3, #JV_STR
    bl ac_field
    cbz x0, 8f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x20, #AE_PATH]
    add x0, sp, #64
    ADDR x1, ac_hours
    add x1, x1, #2
    mov x2, #(ac_hours_len - 4)
    mov x3, #JV_U64
    bl ac_field
    cbz x0, 8f
    ldr x9, [x0, #8]
    str x9, [x20, #AE_HOURS]
    str xzr, [x20, #AE_ENDS]
    add x0, sp, #64
    ADDR x1, ac_until
    add x1, x1, #2
    mov x2, #(ac_until_len - 4)
    bl SYM(jsonv_get)
    cbz x0, 1f
    ldp x9, x10, [x0]
    cbz x9, 1f                      // null
    mov x11, #1
    stp x11, x10, [x20, #AE_ENDS]
    cmp x9, #JV_I64
    b.eq 1f
    cmp x9, #JV_U64
    b.ne 8f
    tbnz x10, #63, 8f
1:  add x0, sp, #64
    ADDR x1, ac_activity
    add x1, x1, #2
    mov x2, #(ac_activity_len - 4)
    mov x3, #JV_OBJECT
    bl ac_field
    cbz x0, 8f
    mov x21, x0
    ADDR x22, ac_names
    add x23, x20, #AE_ACT
    mov x24, #7
2:  ldp x1, x2, [x22], #16
    add x1, x1, #2
    sub x2, x2, #4
    mov x0, x21
    mov x3, #JV_U64
    bl ac_field
    cbz x0, 8f
    ldr x9, [x0, #8]
    str x9, [x23], #8
    subs x24, x24, #1
    b.ne 2b
    mov x0, x20                     // nothing else in it, and nothing twice
    add x1, sp, #128
    bl ac_entry
    add x0, sp, #128
    ldp x1, x2, [x19]
    bl ac_is
    cbz x0, 8f
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ac_is_oid(const STR *) -> 1 if it looks like the name of a commit
ac_is_oid:
    ldp x9, x10, [x0]
    sub x11, x10, #4
    cmp x11, #60
    b.hi 8f
1:  ldrb w11, [x9], #1
    sub w12, w11, #'0'
    cmp w12, #9
    b.ls 2f
    orr w11, w11, #32
    sub w12, w11, #'a'
    cmp w12, #5
    b.hi 8f
2:  subs x10, x10, #1
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ac_covers(const AE *kept, const AE *now) -> 1 if nothing was there then, and no commit since has touched the file; 0; or NOT_MINE
ac_covers:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95] = the words, [sp, #96..111] = STR
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #AE_ENDS]
    ldr x10, [x19, #(AE_ACT + AC_COMMITS)]
    orr x9, x9, x10
    ldr x10, [x19, #(AE_ACT + AC_TOTAL)]
    orr x9, x9, x10
    cbnz x9, 8f
    add x0, x19, #AE_HEAD
    bl ac_is_oid
    cbz x0, 9f
    add x0, x20, #AE_HEAD
    bl ac_is_oid
    cbz x0, 9f
    bl ac_from
    mov x21, x0
    ldp x0, x1, [x19, #AE_HEAD]
    bl SYM(out_bytes)
    SAY ac_dots
    ldp x0, x1, [x20, #AE_HEAD]
    bl SYM(out_bytes)
    mov x0, x21
    add x1, sp, #96
    bl ac_take
    ADDR x9, ac_diff_words
    mov x10, #0
1:  ldr x11, [x9, x10]
    add x12, sp, #48
    str x11, [x12, x10]
    add x10, x10, #8
    cmp x10, #AD_SIZE
    b.lo 1b
    ldr x9, [sp, #96]
    str x9, [sp, #(48 + AD_RANGE)]
    ldr x9, [x20, #AE_PATH]
    str x9, [sp, #(48 + AD_PATH)]
    ldr x0, [x20, #AE_ROOT]
    add x1, sp, #48
    mov x2, #GIT_STATUS
    mov x3, #0
    bl SYM(git_run)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ac_keep(SETUP *, const STR *key, const STR *value) -> 0, or NOT_MINE: the row, new or in place of the old one. It is written with
// everything else that is pending, behind the last thing that can go wrong (pending_settle)
//   x19 setup  x20 key  x21 value  x22 DB
#define AK_CHANGE 64
#define AK_HOLD (AK_CHANGE + CHG_SIZE)
#define AK_PAGER (AK_HOLD + H_SIZE)
#define AK_FRAME (AK_PAGER + PG_SIZE)
ac_keep:
    sub sp, sp, #AK_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x9, #AK_CHANGE
1:  add x10, sp, x9
    stp xzr, xzr, [x10]
    add x9, x9, #16
    cmp x9, #AK_FRAME
    b.lo 1b
    mov x0, #DB_SIZE
    bl SYM(arena_alloc)
    mov x22, x0
    mov x0, x19
    mov x1, #(HOLD_ALL_WRITE | HOLD_OPENERS_TRY)
    add x2, sp, #AK_HOLD
    bl SYM(hold_take)
    cbnz x0, 8f
    ldr x0, [x19, #SU_DB]
    mov x1, x22
    bl SYM(db_open)
    cbnz x0, 7f
    mov x0, x22
    mov x1, x19
    bl SYM(store_ready)
    cbnz x0, 7f
    mov x0, x19
    mov x1, x22
    bl SYM(write_ready)
    cbnz x0, 7f
    mov x0, x22
    add x1, sp, #AK_PAGER
    bl SYM(pager_open)
    cbnz x0, 7f
    add x9, sp, #AK_PAGER
    stp x9, x22, [sp, #(AK_CHANGE + CHG_PAGER)]
    str x19, [sp, #(AK_CHANGE + CHG_SETUP)]
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    stp x10, x11, [sp, #(AK_CHANGE + CHG_NOW)]
    add x0, sp, #AK_CHANGE
    mov x1, x20
    mov x2, x21
    bl SYM(change_metadata)
    cbnz x0, 7f
    mov x0, x19
    add x1, sp, #AK_PAGER
    bl SYM(pending_set)
7:  mov x23, x0
    add x0, sp, #AK_HOLD
    bl SYM(hold_drop)
    mov x0, x23
8:  cmp x0, #0
    csetm x0, ne
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #AK_FRAME
    ret

// ---------------------------------------------------------------- all of it

// int64_t activity_read(SETUP *setup, uint64_t hours, ACTIVITY *out): 1, 0 if `br` says nothing of it (no file, no repository, no git, or
// git has failed), or NOT_MINE. Behind issue_all
//   x19 setup  x20 hours  x21 ACTIVITY  x22 AE now  x23 AE of the row  x24 DB, or 0  x25 where the text begins
#define AR_KEY 96          /* STR key, STR value: what ac_row_cb takes */
#define AR_TEXT 128        /* STR */
#define AR_FIRST 144       /* i64 */
#define AR_WORDS 160
#define AR_FRAME (AR_WORDS + AW_SIZE + 8)
FN(activity_read)
    sub sp, sp, #AR_FRAME
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80..95] = STR the folder
    mov x19, x0
    mov x20, x1
    mov x21, x2
    stp xzr, xzr, [x21]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]
    str x20, [x21, #AC_HOURS]
    mov x0, #STAT_STRUCT
    bl SYM(arena_alloc)
    mov x1, x0
    ldr x0, [x19, #SU_JSONL]        // also one that nobody can read, or a folder
    cbz x0, 98f
    bl SYM(sys_stat)
    cbnz x0, 98f
    mov x0, #(2 * AE_SIZE)
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x0, #AE_SIZE

    ldp x9, x10, [x19, #SU_JSONL]   // its folder, and its name
1:  cbz x10, 97f
    sub x10, x10, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.ne 1b
    cmp x10, #0
    cinc x1, x10, eq
    add x25, x9, x10
    add x25, x25, #1
    mov x0, x9
    bl ac_named
    str x0, [sp, #80]
    add x1, x22, #AE_ROOT
    add x2, x22, #AE_HEAD
    bl SYM(git_root)
    cmp x0, #1
    b.ne 99f

    // What the file is called inside the repository
    ldr x0, [x22, #AE_ROOT]
    add x1, sp, #AR_TEXT
    bl SYM(file_canon_dir)
    cbnz x0, 98f
    ldr x0, [sp, #80]
    add x1, sp, #80
    bl SYM(file_canon_dir)
    cbnz x0, 98f
    ldp x9, x10, [sp, #AR_TEXT]     // the root
    ldp x11, x12, [sp, #80]         // the folder
    cmp x10, #1
    csel x10, x10, xzr, ne          // "/"
    cmp x12, x10
    b.lo 98f
    mov x13, #0
2:  cmp x13, x10
    b.hs 3f
    ldrb w14, [x9, x13]
    ldrb w15, [x11, x13]
    cmp w14, w15
    b.ne 98f
    add x13, x13, #1
    b 2b
3:  add x0, x11, x10                // "", or "/folder"
    sub x1, x12, x10
    cbz x1, 4f
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 98f
    add x0, x0, #1
    sub x1, x1, #1
4:  mov x2, x25
    mov x3, #0
5:  ldrb w9, [x25, x3]
    cbz w9, 6f
    add x3, x3, #1
    b 5b
6:  add x4, x22, #AE_PATH
    bl SYM(path_join)
    cbz x0, 97f
    ldp x0, x1, [x22, #AE_PATH]
    bl SYM(k_utf8)
    cbz x0, 97f
    ldp x0, x1, [x22, #AE_ROOT]
    bl SYM(k_utf8)
    cbz x0, 97f

    bl ac_from
    mov x25, x0
    SAY ac_key
    mov x0, x20
    bl SYM(out_u64)
    SAY ac_colon
    ldp x0, x1, [x22, #AE_PATH]
    bl SYM(out_bytes)
    mov x0, x25
    add x1, sp, #AR_KEY
    bl ac_take
    ldr x24, [x19, #SU_OPENED]      // 0 with --no-db: what `br` keeps then is gone with it
    cbz x24, 20f
    stp xzr, xzr, [sp, #(AR_KEY + 16)]
    mov x0, x24
    ldr w1, [x24, #DB_ROOT_METADATA]
    ADDR x2, ac_row_cb
    add x3, sp, #AR_KEY
    bl SYM(tree_walk)
    cbnz x0, 97f
    ldr x9, [sp, #(AR_KEY + 16)]
    cbz x9, 20f
    add x0, sp, #(AR_KEY + 16)
    mov x1, x23
    bl ac_parse
    cbnz x0, 99f
    add x0, x23, #AE_ROOT
    ldp x1, x2, [x22, #AE_ROOT]
    bl ac_is
    cbz x0, 20f
    add x0, x23, #AE_PATH
    ldp x1, x2, [x22, #AE_PATH]
    bl ac_is
    cbz x0, 20f
    ldr x9, [x23, #AE_HOURS]
    cmp x9, x20
    b.ne 20f
    ldp x9, x10, [x23, #AE_ENDS]
    cbz x9, 11f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_NOW_SEC]
    cmp x9, x10
    b.gt 20f
11: add x0, x23, #AE_HEAD
    ldp x1, x2, [x22, #AE_HEAD]
    bl ac_is
    cbnz x0, 12f
    mov x0, x23
    mov x1, x22
    bl ac_covers
    tbnz x0, #63, 99f
    cbz x0, 20f
12: add x9, x23, #AE_ACT
    mov x10, #0
13: ldr x11, [x9, x10]
    str x11, [x21, x10]
    add x10, x10, #8
    cmp x10, #(AC_TOTAL + 8)
    b.lo 13b
    b 96f

20: bl ac_from
    mov x25, x0
    mov x0, x20
    bl SYM(out_u64)
    SAY ac_ago
    mov x0, x25
    add x1, sp, #AR_TEXT
    bl ac_take
    ADDR x9, ac_log_words
    add x12, sp, #AR_WORDS
    mov x10, #0
21: ldr x11, [x9, x10]
    str x11, [x12, x10]
    add x10, x10, #8
    cmp x10, #AW_SIZE
    b.lo 21b
    ldr x9, [sp, #AR_TEXT]
    str x9, [x12, #AW_SINCE]
    ldr x9, [x22, #AE_PATH]
    str x9, [x12, #AW_PATH]
    ldr x0, [x22, #AE_ROOT]
    mov x1, x12
    mov x2, #GIT_SPAWN
    add x3, sp, #AR_TEXT
    bl SYM(git_run)
    cmp x0, #1
    b.ne 99f
    add x0, sp, #AR_TEXT
    mov x1, x21
    add x2, sp, #AR_FIRST
    bl ac_patches
    tbnz x0, #63, 99f
    cbz x24, 96f
    ldr x9, [x21, #AC_COMMITS]
    str xzr, [x22, #AE_ENDS]
    cbz x9, 22f
    cbz x0, 96f                     // `br` can't tell for how long this is good
    mov x9, #1
    ldr x10, [sp, #AR_FIRST]
    mov x11, #HOUR
    madd x10, x20, x11, x10
    stp x9, x10, [x22, #AE_ENDS]
22: str x20, [x22, #AE_HOURS]
    add x9, x22, #AE_ACT
    mov x10, #0
23: ldr x11, [x21, x10]
    str x11, [x9, x10]
    add x10, x10, #8
    cmp x10, #(AC_TOTAL + 8)
    b.lo 23b
    mov x0, x22
    add x1, sp, #AR_TEXT
    bl ac_entry
    bl SYM(mend_opens)              // opened only to read: br's attempt to keep the row fails, and it says nothing
    cbz x0, 96f
    mov x0, x19
    add x1, sp, #AR_KEY
    add x2, sp, #AR_TEXT
    bl ac_keep
    cbnz x0, 97f
96: mov x0, #1
    b 99f
97: mov x0, #NOT_MINE
    b 99f
98: mov x0, #0
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #AR_FRAME
    ret
END(activity_read)

// ac_named(p, n) -> a copy with a NUL behind it
ac_named:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    add x0, x1, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

NOTE_STACK
