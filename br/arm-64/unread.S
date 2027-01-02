// unread.S (arm64): dates in the database that `br` can't read either: a text that is none, a day that no month has, a BLOB. `br` ends with an error where it reads one, and most
// commands don't read all. Here every row is read as a whole, so such a date gets a stand-in: a moment that no tracker has, with what stands there behind it. The command runs, and before
// anything is written or said this module looks through the database for these dates, and tells from the command's line whether `br` would have read one of them (S117.5).
// What it can't tell isn't answered. A stand-in never leaves the program: whatever is said or written is looked through for it.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "page.h"
#include "line.h"

#define UR_MODE     0                   // 1: such dates get a stand-in. It outlasts the next run (run_keep)
#define UR_SEEN     8                   // 1: there was one in a run without that
#define UR_GIVEN    16                  // stand-ins in this run
#define UR_STATE    24                  // 0 not looked at, 1 `br` reads none of them, 2 it reads one, 3 this can't tell
#define UR_SAID     32                  // STR: what `br` says of that one
#define UR_SET      48                  // SET *
#define UR_BAD      56                  // the dates: address, count, room
#define UR_NOTES    80                  // the comments: address, count, room
#define UR_ODD_DAY  104                 // 1: there is a defer_until of which this doesn't know what SQL makes of it
#define UR_SETUP    112
#define UR_CMD      120
#define UR_LINE     128
#define UR_WHOSE    160
#define UR_COLS     168
#define UR_BITS     176
#define UR_STATES   184                 // of W_STATE: the statuses, a bit each
#define UR_MARKS    192                 // uint32_t for each issue: 0, or how far it is from those that the command names, from 1. 1 << 31: the first word names it
#define UR_LIMIT    200                 // so many rows `br` asks for, 0: all
#define UR_WAITS    208                 // WAIT *, count
#define UR_WHO      224                 // the options that `br` puts into its query, or 0
#define UR_LEVEL    232
#define UR_LABEL    240
#define UR_QUERY    248                 // STR
#define UR_NOBODY   264                 // 1: --unassigned
#define UR_MANY     272                 // 1: the command changes more than one issue, one after the other
#define UR_NARROW   280                 // 1: with these options it reads some of what is said here, and nothing else
#define UR_TYPE     288                 // --type, or 0
#define UR_WORD     296                 // the word that is looked up, from 0
#define UR_TITLE    304                 // STR
#define UR_TAKEN    320                 // 1: the file was newer, and its import has read none of them
#define UR_ROWS     328                 // those that an import reads: address, count, room
#define UR_OVER     352                 // 1: the command has its answer. What goes to the disk now is what the import before it has made
#define UR_STOPPED  360                 // 1: the import before the command has met one, in a run without stand-ins
#define UR_SIZE     368
BSS_SYM(g_unread, UR_SIZE, 4)

// a date
#define UB_KIND     0                   // 0 of an issue, 1 of a link, 2 of a comment
#define UB_COLUMN   8                   // of an issue: its place in ur_dates
#define UB_ISSUE    16                  // its number in the SET, or -1
#define UB_STORED   24                  // DB_VAL *
#define UB_NUMBER   32                  // a comment's
#define UB_ID       40                  // const STR *: its issue
#define UB_TARGET   48                  // const STR *: what a link leads to
#define UB_ROW      56                  // of an issue that is asked for by its id: 1 and which row it is, or 0
#define UB_SIZE     64

// a comment
#define UN_ISSUE    0                   // STR
#define UN_TEXT     16                  // STR
#define UN_NUMBER   32
#define UN_SIZE     48

#define MOMENT_LEN  30
#define STORED      32                  // where the DB_VAL stands behind the stand-in
#define SAID_FIRST  21                  // "Configuration error: "
#define SIX_DAYS    5373484             // the last Julian day that SQLite knows
#define NEVER       0x7fffffffffffffff

// whose dates a command reads
#define W_NONE      0
#define W_EVERY     1
#define W_LIVING    2                   // all but the deleted ones
#define W_OPEN      3                   // neither closed nor deleted
#define W_EPICS     4                   // such epics
#define W_READY     5
#define W_HELD      6                   // open ones in blocked_issues_cache
#define W_STATE     7                   // those with one of UR_STATES
#define W_NAMED     8
#define W_BELOW     9                   // those, and what they depend on, however far
#define W_ABOVE     10
#define W_BOTH      11
#define W_NEXT      12                  // those, and the open ones in blocked_issues_cache

#define C_BOTH      3                   // created_at, updated_at
#define C_COUNT     21                  // created_at, closed_at, defer_until
#define C_LOG       5                   // created_at, closed_at
#define C_ALL       127

#define B_NAMED     1                   // the command needs a word
#define B_ALONE     2                   // or has to have none
#define B_TEMPLATES 4                   // templates are among them
#define B_NOTES     8                   // the comments of what it reads, too
#define B_CLAIMED   16                  // those only of what somebody works on
#define B_LINKS     32                  // all links, if it reads any issue
#define B_WRITES    64
#define B_LAST      128                 // the last word is no issue
#define B_FIRST     256                 // only the first one is
#define B_KIN       512                 // --parent and --deps name some
#define B_STATUS    1024                // --status says which
#define B_ASKS      2048                // --assignee, --priority, --label and --unassigned are asked of the database
#define B_LIST      4096                // of a short list as text it reads two dates
#define B_LIMIT     8192                // --limit is asked of the database
#define B_QUERY     16384               // only those that the word is in
#define B_UNLINKS   32768               // the links of the first issue

RODATA
.p2align 5
ur_moment:                              // 32 bytes
    .ascii "1937-03-29T05:41:23.918273645Z"
    .byte 0x5a, 0xa5                    // and a mark, as somebody's own date might be the same
#define MOMENT_MARK 0xa55a
#define MOMENT_NSEC 918273645
#define MOMENT_SHORT 10                 // so much of it as a day alone
ur_dates:
    .hword I_CREATED_AT, I_UPDATED_AT, I_CLOSED_AT, I_DUE_AT, I_DEFER_UNTIL, I_DELETED_AT, I_COMPACTED_AT
#define DATES 7
ur_common:                              // these change nothing about what is read
    .byte OPT_DB, OPT_ACTOR, OPT_JSON, OPT_NO_DAEMON, OPT_NO_AUTO_FLUSH, OPT_NO_AUTO_IMPORT, OPT_ALLOW_STALE, OPT_LOCK_TIMEOUT, OPT_VERBOSE, OPT_QUIET, OPT_NO_COLOR
    .byte OPT_NOW, OPT_FORMAT, OPT_ROBOT, 0
// A command, whose dates it reads, which of them, bits, and the options with which that is so; behind LESS those with which it reads less. The first line that fits counts.
#define LESS 255
.macro READS cmd, whose, columns, bits, options:vararg
    .byte \cmd, \whose, \columns, (\bits) & 255, (\bits) >> 8, \options
.endm
ur_reads:
    READS CMD_SHOW, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_NOTES), 0
    READS CMD_COMMENTS, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_NOTES), 0
    READS CMD_COMMENTS_LIST, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_NOTES), 0
    READS CMD_LIST, W_OPEN, C_ALL, (B_ALONE | B_STATUS | B_ASKS | B_LIST | B_LIMIT), OPT_ALL, OPT_STATUS, OPT_ASSIGNEE, OPT_PRIORITY, OPT_LABEL, OPT_UNASSIGNED, OPT_LIMIT, OPT_SORT, OPT_REVERSE, OPT_LONG, OPT_DEFERRED, OPT_OVERDUE, OPT_TYPE, OPT_ID, OPT_PRIORITY_MIN, OPT_PRIORITY_MAX, OPT_DESC_CONTAINS, OPT_NOTES_CONTAINS, OPT_PRETTY, OPT_TITLE_CONTAINS, LESS, OPT_LABEL_ANY, OPT_EXCLUDE_LABEL, OPT_OFFSET, OPT_FIELDS, 0
    READS CMD_SEARCH, W_OPEN, C_ALL, (B_NAMED | B_STATUS | B_LIST | B_LIMIT | B_QUERY), OPT_ALL, OPT_STATUS, OPT_LIMIT, LESS, OPT_TYPE, OPT_PRIORITY, OPT_ASSIGNEE, OPT_UNASSIGNED, OPT_LABEL, OPT_LABEL_ANY, OPT_EXCLUDE_LABEL, OPT_PRIORITY_MIN, OPT_PRIORITY_MAX, 0
    READS CMD_READY, W_READY, C_BOTH, (B_ALONE | B_ASKS | B_LIMIT), OPT_ASSIGNEE, OPT_PRIORITY, OPT_LABEL, OPT_UNASSIGNED, OPT_INCLUDE_DEFERRED, OPT_LIMIT, OPT_SORT, OPT_TYPE, LESS, OPT_PARENT, OPT_RECURSIVE, OPT_EPIC, OPT_EXCLUDE_LABEL, OPT_LABEL_ANY, 0
    READS CMD_SCHEDULER, W_READY, C_BOTH, (B_ALONE | B_LIMIT), 0
    READS CMD_BLOCKED, W_HELD, C_BOTH, (B_ALONE | B_TEMPLATES), OPT_LIMIT, 0
    READS CMD_COORDINATION, W_OPEN, C_ALL, (B_ALONE | B_CLAIMED), 0
    READS CMD_COORDINATION_STATUS, W_OPEN, C_ALL, (B_ALONE | B_CLAIMED), 0
    READS CMD_COUNT, W_NONE, C_ALL, (B_ALONE), OPT_STATUS, OPT_TYPE, OPT_PRIORITY, OPT_ASSIGNEE, OPT_UNASSIGNED, OPT_INCLUDE_CLOSED, OPT_INCLUDE_TEMPLATES, 0
    READS CMD_COUNT, W_EVERY, C_COUNT, (B_ALONE | B_TEMPLATES), OPT_BY, OPT_BY_STATUS, OPT_BY_PRIORITY, OPT_BY_TYPE, OPT_BY_ASSIGNEE, OPT_BY_LABEL, OPT_INCLUDE_CLOSED, OPT_INCLUDE_TEMPLATES, 0
    READS CMD_STATS, W_EVERY, C_COUNT, (B_ALONE | B_TEMPLATES), OPT_NO_ACTIVITY, OPT_BY_TYPE, OPT_BY_PRIORITY, OPT_BY_ASSIGNEE, OPT_BY_LABEL, 0
    READS CMD_STATUS, W_EVERY, C_COUNT, (B_ALONE | B_TEMPLATES), OPT_NO_ACTIVITY, OPT_BY_TYPE, OPT_BY_PRIORITY, OPT_BY_ASSIGNEE, OPT_BY_LABEL, 0
    READS CMD_STALE, W_NONE, C_ALL, (B_ALONE), OPT_DAYS, LESS, OPT_STATUS, 0
    READS CMD_LINT, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES), 0
    READS CMD_LINT, W_STATE, C_BOTH, (B_ALONE | B_STATUS), OPT_STATUS, LESS, OPT_TYPE, 0
    READS CMD_ORPHANS, W_STATE, C_BOTH, (B_ALONE), 0
    READS CMD_CHANGELOG, W_STATE, C_LOG, (B_ALONE), OPT_SINCE, 0
    READS CMD_GRAPH, W_OPEN, C_BOTH, (B_ALONE | B_LINKS), OPT_ALL, OPT_COMPACT, 0
    READS CMD_GRAPH, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES), OPT_COMPACT, 0
    READS CMD_DEP_TREE, W_BELOW, C_ALL, (B_NAMED | B_TEMPLATES), OPT_DIRECTION, LESS, OPT_MAX_DEPTH, 0
    READS CMD_DEP_LIST, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES), OPT_DIRECTION, OPT_TYPE, 0
    READS CMD_DEP_CYCLES, W_NONE, C_ALL, (B_ALONE), 0
    READS CMD_LABEL_LIST, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES), 0
    READS CMD_LABEL_LIST, W_NONE, C_ALL, (B_ALONE), 0
    READS CMD_LABEL_LIST_ALL, W_NONE, C_ALL, (B_ALONE), 0
    READS CMD_AUDIT_LOG, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES), 0
    READS CMD_AUDIT_SUMMARY, W_NONE, C_ALL, (B_ALONE), 0
    READS CMD_EPIC_STATUS, W_EPICS, C_ALL, (B_ALONE), OPT_ELIGIBLE_ONLY, 0
    READS CMD_EPIC_CLOSE_ELIGIBLE, W_EPICS, C_ALL, (B_ALONE | B_WRITES), OPT_DRY_RUN, 0
    READS CMD_COMMENTS_ADD, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES | B_FIRST), 0
    READS CMD_UPDATE, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES | B_KIN), OPT_TITLE, OPT_DESCRIPTION, OPT_PRIORITY, OPT_STATUS, OPT_ASSIGNEE, OPT_OWNER, OPT_TYPE, OPT_DUE, OPT_DEFER, OPT_NOTES, OPT_DESIGN, OPT_ESTIMATE, OPT_ACCEPTANCE_CRITERIA, OPT_ADD_LABEL, OPT_REMOVE_LABEL, OPT_SET_LABELS, OPT_CLAIM, OPT_PARENT, 0
    READS CMD_CLOSE, W_NEXT, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), OPT_SUGGEST_NEXT, OPT_REASON, OPT_FORCE, 0
    READS CMD_REOPEN, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), OPT_REASON, 0
    READS CMD_DEFER, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), OPT_UNTIL, 0
    READS CMD_UNDEFER, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), 0
    READS CMD_DELETE, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), OPT_FORCE, OPT_REASON, OPT_HARD, OPT_DRY_RUN, 0
    READS CMD_CREATE, W_NAMED, C_ALL, (B_TEMPLATES | B_WRITES | B_KIN), OPT_TITLE, OPT_DESCRIPTION, OPT_PRIORITY, OPT_ASSIGNEE, OPT_OWNER, OPT_TYPE, OPT_DUE, OPT_DEFER, OPT_LABELS, OPT_PARENT, OPT_DEPS, OPT_SILENT, OPT_ESTIMATE, OPT_DRY_RUN, 0
    READS CMD_Q, W_NAMED, C_ALL, (B_TEMPLATES | B_WRITES | B_KIN), OPT_PRIORITY, OPT_TYPE, OPT_LABELS, OPT_PARENT, OPT_DEPS, 0
    READS CMD_DEP_ADD, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES), OPT_TYPE, 0
    READS CMD_DEP_REMOVE, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES | B_UNLINKS), OPT_TYPE, 0
    READS CMD_LABEL_ADD, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES | B_LAST), 0
    READS CMD_LABEL_REMOVE, W_NAMED, C_ALL, (B_NAMED | B_TEMPLATES | B_WRITES | B_LAST), 0
    READS CMD_LABEL_RENAME, W_NONE, C_ALL, (B_NAMED | B_WRITES), 0
    READS CMD_SYNC, W_NONE, C_ALL, (B_ALONE), OPT_IMPORT_ONLY, OPT_FORCE, OPT_FLUSH_ONLY, OPT_RENAME_PREFIX, OPT_RECONCILE, OPT_DRY_RUN, OPT_REBUILD, 0        // what a flush writes is looked at where the lines are made
    .byte 0
ur_states:                              // the lengths in front. The bits, from the first: ..
    .byte 4
    .ascii "open"
    .byte 11
    .ascii "in_progress"
    .byte 7
    .ascii "blocked"
    .byte 8
    .ascii "deferred"
    .byte 5
    .ascii "draft"
    .byte 6
    .ascii "pinned"
    .byte 6
    .ascii "closed"
    .byte 9
    .ascii "tombstone"
    .byte 0
ur_types:                               // the lengths in front
    .byte 4
    .ascii "task"
    .byte 3
    .ascii "bug"
    .byte 7
    .ascii "feature"
    .byte 4
    .ascii "epic"
    .byte 5
    .ascii "chore"
    .byte 4
    .ascii "docs"
    .byte 8
    .ascii "question"
    .byte 0
ur_own:                                 // filters of `list` that `br` applies to the rows that it has read, all of them
    .byte OPT_DEFERRED, OPT_OVERDUE, OPT_ID, OPT_PRIORITY_MIN, OPT_PRIORITY_MAX, OPT_DESC_CONTAINS, OPT_NOTES_CONTAINS, 0
#define ST_OPEN     1
#define ST_WORKING  2
#define ST_DEFERRED 8
#define ST_PINNED   32
#define ST_CLOSED   64
#define ST_DELETED  128
#define ST_OTHER    256
#define ST_SHOWN    (ST_OPEN | ST_WORKING | 4 | 16 | ST_PINNED | ST_OTHER)      // what `count` counts without an option: not the deferred ones either
#define COUNT_FEW   64                  // COUNT_SMALL_RESULT_THRESHOLD
TEXT_LIT ur_wisp,    "-wisp-"
TEXT_LIT ur_epic,    "epic"
TEXT_LIT ur_policy,  SEP_S "policy.yaml"
ur_policy_end:
    .byte 0
TEXT_LIT ur_no_date, "unparseable datetime: "
TEXT_LIT ur_blob,    "unexpected BLOB storage class for datetime column"
TEXT_LIT ur_config,  "Configuration error: "
TEXT_LIT ur_note1,   "invalid comment timestamp for "
TEXT_LIT ur_note2,   ": "
TEXT_LIT ur_no_zone, "+00:00"
TEXT_LIT ur_exp_link, "Export error: Dependency export: "
TEXT_LIT ur_exp_note, "Export error: Comment export: "
TEXT_LIT ur_external, "external:"
ur_w_all:       .asciz "all"
ur_w_up:        .asciz "up"
ur_w_down:      .asciz "down"
ur_w_both:      .asciz "both"
ur_w_label:     .asciz "label"
TEXT
.p2align 2

// ---- The stand-in

// int64_t unread_give(const DB_VAL *stored, DATE *out, STR *text or 0): 3 and there is a stand-in for this date, or 2 in a run without them
//   x19 stored  x20 DATE  x21 STR
FN(unread_give)
    ADDR x9, SYM(g_unread)
    ldr x10, [x9, #UR_MODE]
    cbnz x10, 1f
    mov x10, #1
    str x10, [x9, #UR_SEEN]
    mov x0, #2
    ret
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x10, [x9, #UR_GIVEN]
    add x10, x10, #1
    str x10, [x9, #UR_GIVEN]
    NUMBER w9, UNREAD_AGO
    mov x10, #0
    sub x9, x10, x9
    str x9, [x20]
    NUMBER w9, MOMENT_NSEC
    str w9, [x20, #8]
    cbz x21, 3f
    mov x0, #(STORED + DV_SIZE)
    bl SYM(arena_alloc)
    ADDR x9, ur_moment
    ldp x10, x11, [x9]
    stp x10, x11, [x0]
    ldp x10, x11, [x9, #16]
    stp x10, x11, [x0, #16]
    ldp x10, x11, [x19]
    stp x10, x11, [x0, #STORED]
    ldr x10, [x19, #16]
    str x10, [x0, #(STORED + 16)]
    mov x9, #MOMENT_LEN
    stp x0, x9, [x21]
3:  mov x0, #3
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(unread_give)

// ur_stored(x0 = const STR *) -> DB_VAL *: what stands in the database in the place of this text, or 0 if it is no stand-in
.p2align 2
ur_stored:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldp x19, x9, [x0]
    cbz x19, 8f
    cmp x9, #MOMENT_LEN
    b.ne 8f
    mov x0, x19
    ADDR x1, ur_moment
    mov x2, #MOMENT_LEN
    bl SYM(k_equal)
    cbz x0, 9f
    ldrh w9, [x19, #MOMENT_LEN]
    mov w10, #MOMENT_MARK
    cmp w9, w10
    b.ne 8f
    add x0, x19, #STORED
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// uint64_t ur_holds(x0 = bytes, x1 = how many) -> 1 if a stand-in is in there, with or without its time
//   x19 at  x20 the end  x21 the stand-in
.p2align 2
ur_holds:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cmp x1, #MOMENT_SHORT
    b.lo 8f
    mov x19, x0
    add x20, x0, x1
    sub x20, x20, #MOMENT_SHORT
    ADDR x21, ur_moment
    ldr w11, [x21]                  // "1937"
1:  cmp x19, x20
    b.hi 8f
    ldrb w9, [x19]
    add x19, x19, #1
    cmp w9, #'1'
    b.ne 1b
    ldur w9, [x19, #-1]
    cmp w9, w11
    b.ne 1b
    sub x0, x19, #1
    mov x1, x21
    mov x2, #MOMENT_SHORT
    bl SYM(k_equal)
    ldr w11, [x21]
    cbz x0, 1b
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t unread_waits(const DB_VAL *stored): the first second at which SQL's `datetime(defer_until) <= datetime('now')` holds for what `br` can't read, or the last one that there is: then
// it never does. SQL reads a day alone and a time without a zone, and takes the digits of a number for a Julian day.
//   x19 text  x20 its length  x21 a copy of 20 bytes, and then the days before the point  x22 the day  [sp, #48] DATE
FN(unread_waits)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0, #DV_PTR]
    cbz x20, 8f
    ldrb w9, [x19]
    sub w10, w9, #'0'
    cmp w10, #9
    b.ls 2f
    orr w10, w9, #0x20              // a word
    sub w11, w10, #'a'
    cmp w11, #25
    b.hi 7f                         // a sign, a point, a blank ..
    cmp w10, #'i'                   // inf
    b.eq 7f
    cmp w10, #'n'
    b.ne 1f
    cmp x20, #3
    b.ls 7f                         // now, nan
    b 8f
1:  cmp w10, #'s'
    b.ne 8f
    ldrb w9, [x19, #1]
    cmp x20, #6
    b.lo 8f
    orr w9, w9, #0x20
    cmp w9, #'u'                    // subsec
    b.eq 7f
    b 8f
2:  // only digits, and one point: days
    mov x9, #0
    mov x10, #0                     // the number without its point
    mov x11, #1                     // what it has to be divided by
    mov x12, #0                     // 1 behind the point
    cmp x20, #15
    b.hi 4f
3:  ldrb w13, [x19, x9]
    cmp w13, #'.'
    b.ne 31f
    cbnz x12, 4f
    mov x12, #1
    b 32f
31: sub w13, w13, #'0'
    cmp w13, #9
    b.hi 4f
    mov x14, #10
    madd x10, x10, x14, x13
    cbz x12, 32f
    mul x11, x11, x14
32: add x9, x9, #1
    cmp x9, x20
    b.lo 3b
    udiv x9, x10, x11
    NUMBER w13, SIX_DAYS
    cmp x9, x13
    b.hs 8f
    NUMBER w13, 86400
    mul x14, x10, x13               // below 2^64: 14 digits
    add x14, x14, x11
    sub x14, x14, #1
    udiv x0, x14, x11               // the second that isn't before it
    NUMBER w13, 2440587
    NUMBER w14, 86400
    mul x13, x13, x14
    NUMBER w14, 43200
    add x13, x13, x14
    sub x0, x0, x13
    b 9f
4:  // YYYY-MM-DD, perhaps with a blank or T and HH:MM, and :SS, and Z
    cmp x20, #10
    b.eq 41f
    cmp x20, #16
    b.eq 41f
    cmp x20, #19
    b.eq 41f
    cmp x20, #25
    b.ne 401f
    add x0, x19, #19
    ADDR x1, ur_no_zone
    mov x2, #6
    bl SYM(k_equal)
    cbz x0, 7f
    mov x20, #19
    b 41f
401: cmp x20, #20
    b.ne 7f
    ldrb w9, [x19, #19]
    cmp w9, #'Z'
    b.ne 7f
41: mov x0, #32
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x9, ur_moment              // its place holders: 1937-03-29T05:41:23
    ldp x10, x11, [x9]
    stp x10, x11, [x21]
    mov w10, #0x3030                // 00
    strh w10, [x21, #11]
    strh w10, [x21, #14]
    strh w10, [x21, #17]
    mov w10, #':'
    strb w10, [x21, #13]
    strb w10, [x21, #16]
    mov w10, #'Z'
    strb w10, [x21, #19]
    mov x9, #0
42: cmp x9, x20
    b.hs 43f
    ldrb w10, [x19, x9]
    strb w10, [x21, x9]
    add x9, x9, #1
    b 42b
43: cmp x20, #10
    b.eq 44f
    ldrb w9, [x21, #10]
    cmp w9, #'t'
    b.eq 8f
    cmp w9, #' '
    b.eq 44f
    cmp w9, #'T'
    b.ne 7f
44: mov w9, #'T'
    strb w9, [x21, #10]
    ldrb w9, [x21, #8]              // any day up to 31 counts on into the next month
    ldrb w10, [x21, #9]
    sub w9, w9, #'0'
    sub w10, w10, #'0'
    cmp w9, #3
    b.hi 7f
    cmp w10, #9
    b.hi 7f
    mov w11, #10
    madd w22, w9, w11, w10
    cmp w22, #31
    b.hi 8f
    cbz w22, 8f
    mov w9, #0x3130                 // 01
    strh w9, [x21, #8]
    mov x0, x21
    mov x1, #20
    add x2, sp, #48
    bl SYM(date_read)
    cbnz x0, 7f
    ldr x9, [sp, #48]
    sub w10, w22, #1
    NUMBER w11, 86400
    madd x0, x10, x11, x9
    b 9f
7:  ADDR x9, SYM(g_unread)
    mov x10, #1
    str x10, [x9, #UR_ODD_DAY]
8:  mov x0, #NEVER
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(unread_waits)

// ---- What `br` reads

// ur_state(x0 = STR *) -> the bit of this status, ST_OTHER for one that isn't br's own
//   x19 text  x20 its length  x21 at  x22 the bit
.p2align 2
ur_state:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x19, x20, [x0]
    ADDR x21, ur_states
    mov x22, #1
1:  ldrb w9, [x21], #1
    cbz w9, 9f
    cmp x9, x20
    b.ne 2f
    mov x0, x19
    mov x1, x21
    mov x2, x20
    bl SYM(k_equal)
    cbnz x0, 9f
2:  ldurb w9, [x21, #-1]
    add x21, x21, x9
    lsl x22, x22, #1
    b 1b
9:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_room(x0 = address, count, room; x1 = the size of an item) -> a new item at the end of this list, all of it 0
//   x19 the list  x20 the size  x21 the new address
.p2align 2
ur_room:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #8]
    cmp x9, x10
    b.lo 3f
    lsl x10, x10, #1
    cmp x10, #0
    mov x11, #16
    csel x10, x11, x10, eq
    str x10, [x19, #16]
    mul x0, x10, x20
    bl SYM(arena_alloc)
    mov x21, x0
    ldp x11, x9, [x19]
    mul x9, x9, x20
    mov x12, #0
1:  cmp x12, x9
    b.hs 2f
    ldr x13, [x11, x12]
    str x13, [x21, x12]
    add x12, x12, #8
    b 1b
2:  str x21, [x19]
3:  ldp x11, x9, [x19]
    madd x0, x9, x20, x11
    add x9, x9, #1
    str x9, [x19, #8]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_note_row(const DB_ROW *, UR *): a row of `comments`. 0 or NOT_MINE
//   x19 UR  x20 the row's number  x21 UN or UB  [sp, #48] DB_VAL[5]  [sp, #168] DATE  [sp, #184] STR
.p2align 2
ur_note_row:
    stp x29, x30, [sp, #-208]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x1
    ldr x20, [x0, #DR_ROWID]
    add x1, sp, #48
    mov x9, #0
1:  str xzr, [x1, x9]
    add x9, x9, #8
    cmp x9, #(5 * DV_SIZE)
    b.lo 1b
    mov x2, #5
    mov x3, #0
    bl SYM(record_decode)
    cbnz x0, 9f
    add x0, x19, #UR_NOTES
    mov x1, #UN_SIZE
    bl ur_room
    mov x21, x0
    str x20, [x21, #UN_NUMBER]
    ldr x9, [sp, #(48 + DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #UN_ISSUE]
    ldr x9, [sp, #(48 + 3 * DV_SIZE + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 9f
    ldp x9, x10, [sp, #(48 + 3 * DV_SIZE + DV_PTR)]
    stp x9, x10, [x21, #UN_TEXT]
    add x0, sp, #(48 + 4 * DV_SIZE)
    add x1, sp, #168
    add x2, sp, #184
    bl SYM(row_date_shown)
    cmp x0, #3
    b.eq 2f
    cmp x0, #1
    b.hi 9f
    b 8f
2:  ldr x0, [x19, #UR_SET]
    ldp x1, x2, [x21, #UN_ISSUE]
    bl SYM(set_find)
    str x0, [sp, #40]
    add x0, x19, #UR_BAD
    mov x1, #UB_SIZE
    bl ur_room
    mov x9, #2
    str x9, [x0, #UB_KIND]
    ldr x9, [sp, #40]
    str x9, [x0, #UB_ISSUE]
    ldr x9, [sp, #184]
    add x9, x9, #STORED
    str x9, [x0, #UB_STORED]
    str x20, [x0, #UB_NUMBER]
    str x21, [x0, #UB_ID]           // UN_ISSUE
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #208
    ret

// ur_collect(x0 = UR *) -> 0, and all the dates of the database that `br` can't read stand in UR_BAD; or NOT_MINE
//   x19 UR  x20 ISSUE  x21 its number  x22 a date's place, or the link's  x23 DEP
.p2align 2
ur_collect:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr x0, [x19, #UR_SETUP]
    bl SYM(rows_set)
    cbz x0, 9f
    str x0, [x19, #UR_SET]
    ldr x20, [x0, #S_ISSUES]
    mov x21, #0
1:  ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_COUNT]
    cmp x21, x9
    b.hs 6f
    mov x22, #0
2:  ADDR x9, ur_dates
    ldrh w9, [x9, x22, lsl #1]
    add x0, x20, x9
    bl ur_stored
    cbz x0, 3f
    mov x24, x0
    add x0, x19, #UR_BAD
    mov x1, #UB_SIZE
    bl ur_room
    str x22, [x0, #UB_COLUMN]
    str x21, [x0, #UB_ISSUE]
    str x24, [x0, #UB_STORED]
    add x9, x20, #I_ID
    str x9, [x0, #UB_ID]
3:  add x22, x22, #1
    cmp x22, #DATES
    b.lo 2b
    ldr x23, [x20, #I_DEPS]
    mov x22, #0
4:  ldr w9, [x20, #I_NDEPS]
    cmp x22, x9
    b.hs 5f
    add x0, x23, #D_CREATED_AT
    bl ur_stored
    cbz x0, 41f
    mov x24, x0
    add x0, x19, #UR_BAD
    mov x1, #UB_SIZE
    bl ur_room
    mov x9, #1
    str x9, [x0, #UB_KIND]
    str x21, [x0, #UB_ISSUE]
    str x24, [x0, #UB_STORED]
    add x9, x20, #I_ID
    str x9, [x0, #UB_ID]
    add x9, x23, #D_TARGET
    str x9, [x0, #UB_TARGET]
41: add x23, x23, #DEP_SIZE
    add x22, x22, #1
    b 4b
5:  add x20, x20, #ISSUE_SIZE
    add x21, x21, #1
    b 1b
6:  ldr x9, [x19, #UR_SETUP]
    ldr x0, [x9, #SU_OPENED]
    cbz x0, 9f
    ldr w1, [x0, #DB_ROOT_COMMENTS]
    ADDR x2, ur_note_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 9f
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ur_fits(x0 = UR *, x1 = options, a byte each, up to a 0) -> 1 if the line has only these, and the common ones, 2 if also some behind LESS, 0 if there are others. Leaf.
.p2align 2
ur_fits:
    ldr w9, [x0, #(UR_LINE + L_NOPTIONS)]
    ldr x10, [x0, #(UR_LINE + L_OPTIONS)]
    mov x0, #1
1:  cbz w9, 8f
    ldr x11, [x10], #16
    sub w9, w9, #1
    ADDR x12, ur_common
2:  ldrb w13, [x12], #1
    cbz w13, 3f
    cmp x13, x11
    b.eq 1b
    b 2b
3:  mov x12, x1
    mov x14, #1
4:  ldrb w13, [x12], #1
    cbz w13, 7f
    cmp w13, #LESS
    b.ne 5f
    mov x14, #2
    b 4b
5:  cmp x13, x11
    b.ne 4b
    orr x0, x0, x14
    b 1b
7:  mov x0, #0
    ret
8:  lsr x9, x0, #1                  // 1, or 3 with one of the others
    add x0, x9, #1
    ret

// ur_split(x0 = UR *, x1 = STR *: what is left, x2 = STR *) -> 1 and the next part up to a comma, without blanks around it, or 0 at the end. Leaf.
.p2align 2
ur_split:
    ldp x9, x10, [x1]
    cbz x9, 8f
    add x11, x9, x10                // the end
    mov x12, x9
1:  cmp x12, x11
    b.hs 2f
    ldrb w13, [x12]
    cmp w13, #','
    b.eq 3f
    add x12, x12, #1
    b 1b
2:  stp xzr, xzr, [x1]
    b 4f
3:  add x13, x12, #1
    sub x14, x11, x13
    stp x13, x14, [x1]
4:  cmp x9, x12                     // the part: x9 up to x12
    b.hs 7f
    ldrb w13, [x9]
    cmp w13, #' '
    b.hi 5f
    add x9, x9, #1
    b 4b
5:  ldurb w13, [x12, #-1]
    cmp w13, #' '
    b.hi 7f
    sub x12, x12, #1
    b 5b
7:  sub x12, x12, x9
    stp x9, x12, [x2]
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// ur_mark(x0 = UR *, x1 = const STR *: a word that names an issue) -> 0, and the issue is marked if there is one, or NOT_MINE if it may be one of several and that matters
//   x19 UR  x20 text  x21 its length  x22 an issue  x23 how many are left  x24 the one that was found, or 0
.p2align 2
ur_mark:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] = STR
    mov x19, x0
    ldp x20, x21, [x1]
    cbz x21, 8f
    mov x9, #0
1:  ldrb w10, [x20, x9]             // nothing but what an id has
    tbnz w10, #7, 9f
    cmp w10, #' '
    b.ls 9f
    add x9, x9, #1
    cmp x9, x21
    b.lo 1b
    stp x20, x21, [sp, #64]
    add x0, sp, #64
    mov x1, x0
    bl SYM(text_lower)
    ldp x20, x21, [sp, #64]
    ldr x0, [x19, #UR_SET]
    mov x1, x20
    mov x2, x21
    bl SYM(set_find)
    tbz x0, #63, 7f
    add x9, x20, x21                // no id: what is behind the last hyphen, up to a point
2:  cmp x9, x20
    b.ls 3f
    ldurb w10, [x9, #-1]
    cmp w10, #'-'
    b.eq 3f
    sub x9, x9, #1
    b 2b
3:  sub x10, x9, x20
    sub x21, x21, x10
    mov x20, x9
    mov x9, #0
4:  cmp x9, x21
    b.hs 5f
    ldrb w10, [x20, x9]
    cmp w10, #'.'
    b.eq 5f
    add x9, x9, #1
    b 4b
5:  mov x21, x9
    cbz x21, 9f
    ldr x9, [x19, #UR_SET]
    ldp x22, x23, [x9, #S_ISSUES]
    mov x24, #0
6:  cbz x23, 61f
    ldp x0, x1, [x22, #I_ID]
    mov x2, x20
    mov x3, x21
    bl SYM(k_has)
    cbz x0, 62f
    cbnz x24, 9f
    mov x24, x22
62: add x22, x22, #ISSUE_SIZE
    sub x23, x23, #1
    b 6b
61: cbz x24, 8f                     // `br` finds none either
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    sub x9, x24, x9
    mov x10, #ISSUE_SIZE
    udiv x0, x9, x10
7:  ldr x9, [x19, #UR_MARKS]
    mov w10, #1
    ldr x11, [x19, #UR_WORD]
    cbnz x11, 71f
    orr w10, w10, #(1 << 31)
71: ldr w11, [x9, x0, lsl #2]
    orr w10, w10, w11
    str w10, [x9, x0, lsl #2]
8:  ldr x9, [x19, #UR_WORD]
    add x9, x9, #1
    str x9, [x19, #UR_WORD]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ur_name(x0 = UR *) -> 0, and the issues that the line names are marked, or NOT_MINE
//   x19 UR  x20 the words that are left, or a number of an option  x21 where they are  [sp, #48] STR: what is left  [sp, #64] STR: a part
.p2align 2
ur_name:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x9, [x19, #UR_SET]
    ldr x0, [x9, #S_COUNT]
    lsl x0, x0, #2
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x19, #UR_MARKS]
    ldr w20, [x19, #(UR_LINE + L_NWORDS)]
    ldr x21, [x19, #(UR_LINE + L_WORDS)]
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_LAST
    b.eq 1f
    cbz x20, 1f
    sub x20, x20, #1
1:  tst x9, #B_NAMED                // or a title
    csel x20, x20, xzr, ne
    tst x9, #B_FIRST
    b.eq 2f
    mov x20, #1
2:  cbz x20, 4f
    ldr x0, [x21], #8
    str x0, [sp, #48]
    bl SYM(c_length)
    str x0, [sp, #56]
    ldr x9, [sp, #48]               // another tracker's
    mov x10, #ur_external_len
    cmp x0, x10
    b.lo 3f
    mov x0, x9
    ADDR x1, ur_external
    mov x2, #ur_external_len
    bl SYM(k_equal)
    cbnz x0, 31f
3:  mov x0, x19
    add x1, sp, #48
    bl ur_mark
    cbnz x0, 9f
31: sub x20, x20, #1
    b 2b
4:  ldr x9, [x19, #UR_BITS]
    tst x9, #B_KIN
    b.eq 8f
    ldr w20, [x19, #(UR_LINE + L_NOPTIONS)]
    ldr x21, [x19, #(UR_LINE + L_OPTIONS)]
5:  cbz x20, 8f
    sub x20, x20, #1
    ldp x9, x0, [x21], #16
    cmp x9, #OPT_PARENT
    b.eq 6f
    cmp x9, #OPT_DEPS
    b.ne 5b
6:  str x0, [sp, #48]
    bl SYM(c_length)
    str x0, [sp, #56]
7:  add x1, sp, #48
    add x2, sp, #64
    bl ur_split
    cbz x0, 5b
    ldp x9, x10, [sp, #64]          // behind the kind of a link
    add x11, x9, x10
    mov x12, x11
71: cmp x12, x9
    b.ls 72f
    ldurb w13, [x12, #-1]
    cmp w13, #':'
    b.eq 72f
    sub x12, x12, #1
    b 71b
72: sub x11, x11, x12
    stp x12, x11, [sp, #64]
    mov x0, x19
    add x1, sp, #64
    bl ur_mark
    cbz x0, 7b
    b 9f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ur_follow(x0 = UR *, x1 = 1 down, 2 up, 3 both; x2 = how far) -> 0, and what the marked issues have links to is marked as well, one more with each step; NOT_MINE if there is more
// than so far
//   x19 UR  x20 the ways  x21 how far  x22 the step  x23 ISSUE  x24 its number  x25 DEP  x26 how many are left  x27 the marks  x28 1 if this step found one
.p2align 2
ur_follow:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldr x27, [x19, #UR_MARKS]
    mov x22, #1
1:  ldr x9, [x19, #UR_SET]
    ldr x23, [x9, #S_ISSUES]
    mov x24, #0
    mov x28, #0
2:  ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_COUNT]
    cmp x24, x9
    b.hs 6f
    ldr x25, [x23, #I_DEPS]
    ldr w26, [x23, #I_NDEPS]
3:  cbz w26, 5f
    ldr x0, [x19, #UR_SET]
    ldp x1, x2, [x25, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 4f
    ldr w9, [x27, x24, lsl #2]
    ldr w10, [x27, x0, lsl #2]
    and w9, w9, #0x7fffffff
    and w10, w10, #0x7fffffff
    add w11, w22, #1
    tbz x20, #0, 31f
    cmp w9, w22
    b.ne 31f
    cbnz w10, 31f
    str w11, [x27, x0, lsl #2]
    mov x28, #1
31: tbz x20, #1, 4f
    cmp w10, w22
    b.ne 4f
    cbnz w9, 4f
    str w11, [x27, x24, lsl #2]
    mov x28, #1
4:  add x25, x25, #DEP_SIZE
    sub w26, w26, #1
    b 3b
5:  add x23, x23, #ISSUE_SIZE
    add x24, x24, #1
    b 2b
6:  cbz x28, 8f
    add x22, x22, #1
    cmp x22, x21
    b.ls 1b
    mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ur_policed(x0 = SETUP *) -> 1 if there is a policy.yaml, which may count others among the ready ones, and asks for more behind a change
.p2align 2
ur_policed:
    sub sp, sp, #(48 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #SU_DIR]
    add x0, x20, #32
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  add x11, x0, x20
    ADDR x12, ur_policy
3:  ldrb w10, [x12], #1
    strb w10, [x11], #1
    cbnz w10, 3b
    add x1, sp, #48
    bl SYM(sys_stat)
    cmn x0, #E_NOENT
    cset x0, ne
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(48 + STAT_STRUCT)
    ret

// ur_counts(x0 = UR *): `count` by groups. It reads what the statistics read, of all issues; or, with some options, whole issues, if not more than 64 are asked for. By labels it reads
// whole issues or none
//   x19 UR  x20 1 by labels  x21 --include-closed  x22 --include-templates, then how many
.p2align 2
ur_counts:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    add x0, x19, #UR_LINE
    mov w1, #OPT_BY_LABEL
    bl SYM(line_flag)
    mov x20, x0
    cbnz x0, 1f
    add x0, x19, #UR_LINE
    mov w1, #OPT_BY
    bl SYM(line_value)
    cbz x0, 1f
    ADDR x1, ur_w_label
    bl SYM(c_equal)
    mov x20, x0
1:  add x0, x19, #UR_LINE
    mov w1, #OPT_INCLUDE_CLOSED
    bl SYM(line_flag)
    mov x21, x0
    add x0, x19, #UR_LINE
    mov w1, #OPT_INCLUDE_TEMPLATES
    bl SYM(line_flag)
    mov x22, x0
    orr x9, x21, x22
    cbnz x9, 2f
    cbz x20, 9f
    b 7f
2:  cbnz x20, 3f
    cbnz x21, 9f
3:  mov x9, #W_LIVING
    cbnz x21, 4f
    mov x9, #ST_SHOWN
    str x9, [x19, #UR_STATES]
    mov x9, #W_STATE
4:  str x9, [x19, #UR_WHOSE]
    mov x9, #C_ALL
    str x9, [x19, #UR_COLS]
    cbnz x22, 5f
    mov x9, #B_ALONE
    str x9, [x19, #UR_BITS]
5:  mov x22, #0
    mov x23, #0
6:  ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_COUNT]
    cmp x23, x9
    b.hs 61f
    mov x0, x19
    mov x1, x23
    bl ur_is_of
    add x22, x22, x0
    add x23, x23, #1
    b 6b
61: cmp x22, #COUNT_FEW
    b.ls 9f
    cbnz x20, 7f
    mov x9, #W_EVERY
    str x9, [x19, #UR_WHOSE]
    mov x9, #C_COUNT
    str x9, [x19, #UR_COLS]
    mov x9, #(B_ALONE | B_TEMPLATES)
    str x9, [x19, #UR_BITS]
    b 9f
7:  mov x9, #W_NONE
    str x9, [x19, #UR_WHOSE]
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ur_reading(x0 = UR *) -> 0, and UR_WHOSE and what follows says what `br` reads for this line; or NOT_MINE
//   x19 UR  x20 the line of ur_reads  x21 a value  [sp, #48] STR: what is left  [sp, #64] STR: a part
.p2align 2
ur_reading:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    bl SYM(line_cmd_id)
    str x0, [x19, #UR_CMD]
    add x1, x19, #UR_LINE
    bl SYM(line_command)
    cbnz x0, 9f
    ADDR x20, ur_reads
1:  ldrb w9, [x20]
    cbz w9, 9f
    ldr x10, [x19, #UR_CMD]
    cmp x9, x10
    b.ne 2f
    ldrb w9, [x20, #3]
    ldrb w10, [x20, #4]
    orr w9, w9, w10, lsl #8
    str x9, [x19, #UR_BITS]
    ldr w10, [x19, #(UR_LINE + L_NWORDS)]
    cbz w10, 11f
    tst w9, #B_ALONE
    b.ne 2f
    b 12f
11: tst w9, #B_NAMED
    b.ne 2f
12: mov x0, x19
    add x1, x20, #5
    bl ur_fits
    cbnz x0, 3f
2:  add x20, x20, #5
21: ldrb w9, [x20], #1
    cbnz w9, 21b
    b 1b
3:  sub x0, x0, #1
    str x0, [x19, #UR_NARROW]
    ldrb w9, [x20, #1]
    str x9, [x19, #UR_WHOSE]
    ldrb w9, [x20, #2]
    mov w10, #C_ALL                 // it may read them otherwise with such an option
    cmp x0, #0
    csel w9, w9, w10, eq
    str x9, [x19, #UR_COLS]
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_WRITES
    b.ne 31f
    ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_READY
    b.ne 32f
31: ldr x0, [x19, #UR_SETUP]
    bl ur_policed
    cbnz x0, 9f

32: // what the options change, by the command
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_LIMIT
    b.eq 33f
    ldr x9, [x19, #UR_CMD]
    mov x10, #0
    cmp x9, #CMD_SEARCH
    mov x11, #50
    csel x10, x11, x10, eq
    cmp x9, #CMD_SCHEDULER
    mov x11, #512
    csel x10, x11, x10, eq
    str x10, [x19, #UR_LIMIT]
    add x0, x19, #UR_LINE
    mov w1, #OPT_LIMIT
    bl SYM(line_value)
    cbz x0, 33f
    mov x10, #0
321: ldrb w9, [x0], #1
    cbz w9, 322f
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    mov x11, #10
    madd x10, x10, x11, x9
    b 321b
322: str x10, [x19, #UR_LIMIT]
33: ldr x9, [x19, #UR_BITS]
    tst x9, #B_ASKS
    b.eq 34f
    add x0, x19, #UR_LINE
    mov w1, #OPT_ASSIGNEE
    bl SYM(line_value)
    str x0, [x19, #UR_WHO]
    add x0, x19, #UR_LINE
    mov w1, #OPT_LABEL
    bl SYM(line_flag)
    cmp x0, #1
    b.hi 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_LABEL
    bl SYM(line_value)
    str x0, [x19, #UR_LABEL]
    cbz x0, 331f
330: ldrb w9, [x0], #1              // one label
    cbz w9, 331f
    cmp w9, #','
    b.eq 9f
    b 330b
331: add x0, x19, #UR_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_flag)
    cbz x0, 334f
    cmp x0, #1
    b.hi 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_TYPE
    bl SYM(line_value)
    str x0, [x19, #UR_TYPE]
    str x0, [sp, #48]
    bl SYM(c_length)
    str x0, [sp, #56]
    ADDR x21, ur_types              // `br` knows other words for some of them
332: ldrb w2, [x21], #1
    cbz w2, 9f
    ldp x0, x9, [sp, #48]
    cmp x9, x2
    b.ne 333f
    mov x1, x21
    bl SYM(k_equal)
    cbnz x0, 334f
333: ldurb w2, [x21, #-1]
    add x21, x21, x2
    b 332b
334: add x0, x19, #UR_LINE
    mov w1, #OPT_TITLE_CONTAINS
    bl SYM(line_flag)
    cbz x0, 336f
    cmp x0, #1
    b.hi 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_TITLE_CONTAINS
    bl SYM(line_value)
    str x0, [sp, #48]
    bl SYM(c_length)
    cbz x0, 9f
    str x0, [sp, #56]
    add x0, sp, #48
    add x1, x19, #UR_TITLE
    bl SYM(text_lower)
    ldp x9, x10, [x19, #UR_TITLE]   // LIKE folds only ASCII
335: ldrb w11, [x9], #1
    tbnz w11, #7, 9f
    subs x10, x10, #1
    b.ne 335b
336: add x0, x19, #UR_LINE
    mov w1, #OPT_UNASSIGNED
    bl SYM(line_flag)
    str x0, [x19, #UR_NOBODY]
    add x0, x19, #UR_LINE
    mov w1, #OPT_PRIORITY
    bl SYM(line_flag)
    cbz x0, 34f
    cmp x0, #1
    b.hi 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_PRIORITY
    bl SYM(line_value)
    ldrb w9, [x0]
    ldrb w10, [x0, #1]
    cbnz w10, 9f
    sub w9, w9, #'0'
    cmp w9, #4
    b.hi 9f
    str x0, [x19, #UR_LEVEL]
34: ldr x9, [x19, #UR_BITS]
    tst x9, #B_STATUS
    b.eq 40f
    // --status: some of br's own, or all
    mov x22, #0
    ldr w20, [x19, #(UR_LINE + L_NOPTIONS)]
    ldr x21, [x19, #(UR_LINE + L_OPTIONS)]
35: cbz x20, 37f
    sub x20, x20, #1
    ldp x9, x0, [x21], #16
    cmp x9, #OPT_STATUS
    b.ne 35b
    str x0, [sp, #48]
    bl SYM(c_length)
    str x0, [sp, #56]
36: add x1, sp, #48
    add x2, sp, #64
    bl ur_split
    cbz x0, 35b
    add x0, sp, #64
    bl ur_state
    cmp x0, #ST_OTHER
    b.eq 361f
    orr x22, x22, x0
    b 36b
361: ldp x0, x9, [sp, #64]
    cmp x9, #3
    b.ne 9f
    ADDR x1, ur_w_all
    mov x2, #3
    bl SYM(k_equal)
    cbz x0, 9f
    cbnz x22, 9f
    ldp x9, x10, [sp, #48]
    cbnz x9, 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_STATUS
    bl SYM(line_flag)
    cmp x0, #1
    b.ne 9f
    mov x9, #W_LIVING
    str x9, [x19, #UR_WHOSE]
    b 39f
37: cbz x22, 38f
    str x22, [x19, #UR_STATES]
    mov x9, #W_STATE
    str x9, [x19, #UR_WHOSE]
    b 39f
38: ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_LINT
    b.ne 39f
    mov x9, #ST_OPEN
    str x9, [x19, #UR_STATES]
39: add x0, x19, #UR_LINE
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    cbz x0, 40f
    ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_OPEN
    b.ne 40f
    mov x9, #W_LIVING
    str x9, [x19, #UR_WHOSE]
40: ldr x9, [x19, #UR_BITS]
    tst x9, #B_LIST
    b.eq 50f
    // A list with some filters looks at all rows by itself. As text without a filter, or any search as text, it reads two dates
    ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_LIST
    b.ne 43f
    ADDR x21, ur_own
401: ldrb w1, [x21], #1
    cbz w1, 41f
    add x0, x19, #UR_LINE
    bl SYM(line_flag)
    cbz x0, 401b
    str xzr, [x19, #UR_LIMIT]
    b 50f
41: ldr w20, [x19, #(UR_LINE + L_NOPTIONS)]
    ldr x21, [x19, #(UR_LINE + L_OPTIONS)]
42: cbz x20, 43f
    sub x20, x20, #1
    ldr x9, [x21], #16
    cmp x9, #OPT_LIMIT
    b.eq 42b
    cmp x9, #OPT_FORMAT
    b.eq 42b
    ADDR x10, ur_common
421: ldrb w11, [x10], #1
    cbz w11, 50f                    // a filter, or an order
    cmp x11, x9
    b.eq 42b
    b 421b
43: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 50f
    tst x9, #F_CSV
    b.ne 50f
    mov x9, #C_BOTH
    str x9, [x19, #UR_COLS]

50: ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_ORPHANS
    b.ne 51f
    mov x9, #(ST_OPEN | ST_WORKING)
    str x9, [x19, #UR_STATES]
51: cmp x9, #CMD_CHANGELOG
    b.ne 52f
    mov x9, #ST_CLOSED
    str x9, [x19, #UR_STATES]
52: ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_COUNT
    b.ne 53f
    ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_NONE
    b.eq 80f                        // one number
    mov x0, x19
    bl ur_counts
    b 80f
53: cmp x9, #CMD_SYNC
    b.ne 54f
    add x0, x19, #UR_LINE
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    ldr x9, [x19, #UR_TAKEN]        // the import has looked at what it reads
    tst x0, x9
    b.ne 80f
    add x0, x19, #UR_LINE
    mov w1, #OPT_RECONCILE
    bl SYM(line_flag)
    cbz x0, 530f
    ldr x9, [x19, #UR_TAKEN]
    cbnz x9, 80f
    b 9f
530: add x0, x19, #UR_LINE
    mov w1, #OPT_DRY_RUN
    bl SYM(line_flag)
    cbnz x0, 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_RENAME_PREFIX
    bl SYM(line_flag)
    cbnz x0, 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_FORCE
    bl SYM(line_flag)
    mov x21, x0
    add x0, x19, #UR_LINE
    mov w1, #OPT_FLUSH_ONLY
    bl SYM(line_flag)
    cbnz x0, 531f
    cbz x21, 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_IMPORT_ONLY
    bl SYM(line_flag)
    cbz x0, 9f
    b 80f
531: cbz x21, 80f
    ldr x9, [x19, #UR_TAKEN]        // all is written, whatever changed: it has looked at all
    cbnz x9, 80f
    b 9f
54: cmp x9, #CMD_CLOSE
    b.ne 55f
    add x0, x19, #UR_LINE
    mov w1, #OPT_SUGGEST_NEXT
    bl SYM(line_flag)
    cbnz x0, 80f
    mov x9, #W_NAMED
    str x9, [x19, #UR_WHOSE]
    b 80f
55: cmp x9, #CMD_DEP_TREE
    b.ne 56f
    ldr w9, [x19, #(UR_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne 9f
    add x0, x19, #UR_LINE
    mov w1, #OPT_DIRECTION
    bl SYM(line_value)
    cbz x0, 80f
    mov x20, x0
    ADDR x1, ur_w_down
    bl SYM(c_equal)
    cbnz x0, 80f
    mov x0, x20
    ADDR x1, ur_w_up
    bl SYM(c_equal)
    mov x21, #W_ABOVE
    cbnz x0, 551f
    mov x0, x20
    ADDR x1, ur_w_both
    bl SYM(c_equal)
    cbz x0, 9f
    mov x21, #W_BOTH
551: str x21, [x19, #UR_WHOSE]
    b 80f
56: cmp x9, #CMD_SEARCH
    b.ne 57f
    ldr w9, [x19, #(UR_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne 9f
    ldr x9, [x19, #(UR_LINE + L_WORDS)]
    ldr x0, [x9]
    str x0, [sp, #48]
    bl SYM(c_length)
    str x0, [sp, #56]
    add x0, sp, #48
    add x1, x19, #UR_QUERY
    bl SYM(text_lower)
    ldp x9, x10, [x19, #UR_QUERY]
    cbz x10, 9f
    ldrb w11, [x9]                  // `br` takes the blanks around it away
    cmp w11, #' '
    b.ls 9f
    add x11, x9, x10
    ldurb w12, [x11, #-1]
    cmp w12, #' '
    b.ls 9f
561: ldrb w12, [x9], #1             // and folds only ASCII
    tbnz w12, #7, 9f
    cmp x9, x11
    b.lo 561b
    b 80f
57: cmp x9, #CMD_GRAPH
    b.ne 80f
    ldr w9, [x19, #(UR_LINE + L_NWORDS)]
    cbnz w9, 80f
    add x0, x19, #UR_LINE
    mov w1, #OPT_ALL
    bl SYM(line_flag)
    cbnz x0, 80f
    str xzr, [x19, #UR_WHOSE]       // W_NONE: it only says that it wants an id

80: ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_READY
    b.eq 81f
    cmp x9, #W_HELD
    b.eq 81f
    cmp x9, #W_NAMED
    b.lo 8f
    mov x0, x19
    bl ur_name
    cbnz x0, 9f
    ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_NEXT
    b.eq 81f
    mov x1, #3
    mov x2, #9
    cmp x9, #W_BOTH
    b.eq 82f
    mov x1, #1
    cmp x9, #W_BELOW
    b.eq 82f
    mov x1, #2
    cmp x9, #W_ABOVE
    b.ne 8f
82: mov x0, x19
    bl ur_follow
    b 10f
81: ldr x0, [x19, #UR_SETUP]
    add x1, x19, #UR_WAITS
    add x2, x19, #(UR_WAITS + 8)
    bl SYM(store_waits)
    cbnz x0, 9f                     // `br` works it out by itself
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ur_c_is(x0 = STR *, x1 = a C string) -> 1 if they are the same
.p2align 2
ur_c_is:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl SYM(c_length)
    ldp x9, x2, [x19]
    cmp x0, x2
    b.ne 8f
    mov x0, x9
    mov x1, x20
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ur_waits_for(x0 = UR *, x1 = ISSUE *) -> 1 if it stands in blocked_issues_cache
//   x19 the id  x20 its length  x21 WAIT  x22 how many
.p2align 2
ur_waits_for:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x21, x22, [x0, #UR_WAITS]
    ldp x19, x20, [x1, #I_ID]
1:  cbz x22, 8f
    ldp x0, x9, [x21], #32
    sub x22, x22, #1
    cmp x9, x20
    b.ne 1b
    mov x1, x19
    mov x2, x20
    bl SYM(k_equal)
    cbz x0, 1b
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_is_of(x0 = UR *, x1 = the number of an issue) -> 1 if the command reads it, or 0
//   x19 UR  x20 ISSUE  x21 the bit of its status  x22 its number, then something to count
.p2align 2
ur_is_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x22, x1
    tbnz x22, #63, 8f
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x20, x22, x10, x9
    add x0, x20, #I_STATUS
    bl ur_state
    mov x21, x0
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.eq 1f
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_TEMPLATES
    b.eq 8f
1:  ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_NONE
    b.eq 8f
    cmp x9, #W_EVERY
    b.eq 5f
    cmp x9, #W_LIVING
    b.ne 11f
    cmp x21, #ST_DELETED
    b.eq 8f
    b 5f
11: cmp x9, #W_NAMED
    b.lo 12f
    ldr x10, [x19, #UR_MARKS]
    ldr w10, [x10, x22, lsl #2]
    cbnz w10, 5f
    cmp x9, #W_NEXT
    b.ne 8f
    mov x9, #W_HELD
    b 13f
12: cmp x9, #W_STATE
    b.ne 13f
    ldr x9, [x19, #UR_STATES]
    tst x9, x21
    b.eq 8f
    b 5f
13: tst x21, #(ST_CLOSED | ST_DELETED)
    b.ne 8f
    cmp x9, #W_OPEN
    b.eq 5f
    cmp x9, #W_EPICS
    b.ne 14f
    ldp x0, x9, [x20, #I_TYPE]
    mov x10, #ur_epic_len
    cmp x9, x10
    b.ne 8f
    ADDR x1, ur_epic
    mov x2, #ur_epic_len
    bl SYM(k_equal)
    cbz x0, 8f
    b 5f
14: cmp x9, #W_HELD
    b.ne 2f
    mov x0, x19
    mov x1, x20
    bl ur_waits_for
    cbz x0, 8f
    b 5f
2:  // ready
    add x0, x19, #UR_LINE
    mov w1, #OPT_INCLUDE_DEFERRED
    bl SYM(line_flag)
    cbnz x0, 21f
    cmp x21, #ST_OPEN
    b.ne 8f
    ldr x9, [x20, #I_DEFER_SEC]
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_NOW_SEC]
    cmp x9, x10
    b.gt 8f
    b 22f
21: cmp x21, #ST_OPEN
    b.eq 22f
    cmp x21, #ST_DEFERRED
    b.ne 8f
22: ldr w9, [x20, #I_BITS]
    tst w9, #IB_PINNED
    b.ne 8f
    tst w9, #IB_WISP
    b.ne 8f
    ldp x0, x1, [x20, #I_ID]
    ADDR x2, ur_wisp
    mov x3, #ur_wisp_len
    bl SYM(k_has)
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    bl ur_waits_for
    cbnz x0, 8f

5:  // what its query asks besides
    ldr x1, [x19, #UR_WHO]
    cbz x1, 51f
    add x0, x20, #I_ASSIGNEE
    bl ur_c_is
    cbz x0, 8f
51: ldr x9, [x19, #UR_NOBODY]
    cbz x9, 52f
    ldr x9, [x20, #(I_ASSIGNEE + 8)]
    cbnz x9, 8f
52: ldr x9, [x19, #UR_LEVEL]
    cbz x9, 53f
    ldrb w9, [x9]
    sub w9, w9, #'0'
    ldr w10, [x20, #I_PRIORITY]
    cmp w9, w10
    b.ne 8f
53: ldr x1, [x19, #UR_TYPE]
    cbz x1, 531f
    add x0, x20, #I_TYPE
    bl ur_c_is
    cbz x0, 8f
531: ldr x1, [x19, #UR_LABEL]
    cbz x1, 55f
    ldr w22, [x20, #I_NLABELS]
    ldr x21, [x20, #I_LABELS]
54: cbz w22, 8f
    mov x0, x21
    ldr x1, [x19, #UR_LABEL]
    bl ur_c_is
    cbnz x0, 55f
    add x21, x21, #16
    sub w22, w22, #1
    b 54b
55: ldp x2, x3, [x19, #UR_TITLE]
    cbz x3, 551f
    ldp x0, x1, [x20, #I_TITLE]
    bl SYM(k_has)
    cbz x0, 8f
551: ldr x9, [x19, #(UR_QUERY + 8)]
    cbz x9, 7f
    ldp x0, x1, [x20, #I_ID]
    ldp x2, x3, [x19, #UR_QUERY]
    bl SYM(k_has)
    cbnz x0, 7f
    ldp x0, x1, [x20, #I_TITLE]
    ldp x2, x3, [x19, #UR_QUERY]
    bl SYM(k_has)
    cbnz x0, 7f
    ldp x0, x1, [x20, #I_DESCRIPTION]
    cbz x1, 56f
    ldp x2, x3, [x19, #UR_QUERY]
    bl SYM(k_has)
    cbnz x0, 7f
56: ldp x21, x22, [x19, #UR_NOTES]
57: cbz x22, 8f
    ldp x0, x1, [x21, #UN_TEXT]
    ldp x2, x3, [x19, #UR_QUERY]
    bl SYM(k_has)
    cbz x0, 58f
    ldp x9, x2, [x21, #UN_ISSUE]
    ldp x1, x10, [x20, #I_ID]
    cmp x2, x10
    b.ne 58f
    mov x0, x9
    bl SYM(k_equal)
    cbnz x0, 7f
58: add x21, x21, #UN_SIZE
    sub x22, x22, #1
    b 57b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_claimed(x0 = ISSUE *) -> 1 if somebody works on it, as `coordination status` sees it
.p2align 2
ur_claimed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    add x0, x19, #I_STATUS
    bl ur_state
    cmp x0, #ST_WORKING
    b.eq 7f
    mov x9, #(ST_CLOSED | ST_DELETED | ST_DEFERRED | ST_PINNED)
    tst x0, x9
    b.ne 8f
    ldp x9, x10, [x19, #I_ASSIGNEE]
1:  cbz x10, 8f
    ldrb w11, [x9], #1
    sub x10, x10, #1
    cmp w11, #' '
    b.ls 1b
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ur_is_read(x0 = UR *, x1 = UB *) -> 1 if the command reads this date, 0 if not, or NOT_MINE
//   x19 UR  x20 UB  x21 the bits, then something to count  x22 a number
.p2align 2
ur_is_read:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr x21, [x19, #UR_BITS]
    ldr x9, [x20, #UB_KIND]
    cbz x9, 1f
    cmp x9, #1
    b.eq 3f
    // a comment
    tst x21, #B_NOTES
    b.ne 5f
    tst x21, #B_CLAIMED
    b.eq 8f
    ldr x22, [x20, #UB_ISSUE]
    tbnz x22, #63, 8f
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x22, x10, x9
    bl ur_claimed
    cbz x0, 8f
    ldr x9, [x19, #(UR_NOTES + 8)]  // it reads the last ones alone
    cmp x9, #1
    b.hi 9f
    b 5f
1:  ldr x9, [x20, #UB_COLUMN]
    ldr x10, [x19, #UR_COLS]
    lsr x10, x10, x9
    ldr x11, [x19, #UR_CMD]
    cmp x11, #CMD_STALE
    b.eq 2f
    tbz x10, #0, 8f
    b 5f
2:  // `stale` takes the open ones whose last change, as it stands there, comes before the text of that time
    cmp x9, #1
    b.hi 8f
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    ldr x10, [x20, #UB_ISSUE]
    mov x11, #ISSUE_SIZE
    madd x22, x10, x11, x9
    ldr w9, [x22, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 8f
    ldr x9, [x19, #UR_NARROW]
    cbnz x9, 201f                   // --status may ask for these
    add x0, x22, #I_STATUS
    bl ur_state
    tst x0, #(ST_CLOSED | ST_DELETED)
    b.ne 8f
201: add x0, x22, #I_UPDATED_AT
    bl ur_stored
    cbz x0, 21f
    ldr x9, [x0, #DV_TYPE]          // BLOBs come behind all texts, and words behind all digits
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldr x9, [x0, #DV_PTR]
    ldrb w9, [x9]
    cmp w9, #'9'
    b.hi 8f
    b 9f
21: add x0, x19, #UR_LINE
    mov w1, #OPT_DAYS
    bl SYM(line_value)
    mov x10, #30
    cbz x0, 23f
    mov x10, #0
22: ldrb w9, [x0], #1
    cbz w9, 23f
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    mov x11, #10
    madd x10, x10, x11, x9
    b 22b
23: NUMBER w11, 86400
    mul x10, x10, x11
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_NOW_SEC]
    sub x9, x9, x10
    ldr x10, [x22, #I_UPDATED_SEC]
    cmp x10, x9
    b.lt 7f
    b.gt 8f
    b 9f
3:  tst x21, #B_UNLINKS
    b.eq 4f
    // the links of the first issue
    ldr x9, [x19, #(UR_LINE + L_WORDS)]
    ldr x1, [x9]
    ldr x22, [x20, #UB_ISSUE]
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x22, x10, x9
    bl ur_c_is
    cbnz x0, 7f
    ldr x9, [x19, #UR_MARKS]
    ldr w9, [x9, x22, lsl #2]
    cbz w9, 8f
    ldr x0, [x19, #UR_SET]          // the second one's, or the first one's by a short name
    ldr x9, [x19, #(UR_LINE + L_WORDS)]
    ldr x9, [x9]
    str x9, [sp, #40]
    mov x21, x0
    mov x0, x9
    bl SYM(c_length)
    mov x2, x0
    mov x0, x21
    ldr x1, [sp, #40]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    b 8f
4:  tst x21, #B_LINKS
    b.eq 8f
    mov x22, #0                     // all links, if there is an issue
41: ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_COUNT]
    cmp x22, x9
    b.hs 8f
    mov x0, x19
    mov x1, x22
    bl ur_is_of
    cbnz x0, 7f
    add x22, x22, #1
    b 41b
5:  mov x0, x19
    ldr x1, [x20, #UB_ISSUE]
    bl ur_is_of
    b 10f
7:  mov x0, #1
    b 10f
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_newer(x0 = const ISSUE *, x1 = const ISSUE *) -> 1 if the first one comes before the other by `created_at DESC`, as SQL compares what stands there, 0 if they are equal, 2 if behind it;
// or NOT_MINE
//   x19 ISSUE  x20 ISSUE  x21 what stands there instead of a date  x22 of the other
.p2align 2
ur_newer:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, x19, #I_CREATED_AT
    bl ur_stored
    mov x21, x0
    add x0, x20, #I_CREATED_AT
    bl ur_stored
    mov x22, x0
    cbz x21, 2f
    cbz x22, 1f
    ldr x9, [x21, #DV_TYPE]         // a BLOB is above all texts
    ldr x10, [x22, #DV_TYPE]
    cmp x9, x10
    b.hi 6f
    b.lo 7f
    add x0, x21, #DV_PTR
    add x1, x22, #DV_PTR
    bl SYM(k_compare)
    cmp x0, #0
    b.gt 6f
    b.lt 7f
    b 5f
1:  mov x0, x21
    bl ur_above_dates
    cbnz x0, 6f
    b 8f
2:  cbz x22, 3f
    mov x0, x22
    bl ur_above_dates
    cbnz x0, 7f
    b 8f
3:  ISSUE_ORDER x9, x19, I_CREATED_SEC, I_CREATED_ORDER, x11
    ISSUE_ORDER x10, x20, I_CREATED_SEC, I_CREATED_ORDER, x11
    cmp x9, x10
    b.gt 6f
    b.lt 7f
    ldr w9, [x19, #I_CREATED_NS]
    ldr w10, [x20, #I_CREATED_NS]
    cmp w9, w10
    b.hi 6f
    b.lo 7f
5:  mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, #2
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_above_dates(x0 = const DB_VAL *) -> 1 if SQL has it above every date: a BLOB, or a text whose first byte is behind the digits
.p2align 2
ur_above_dates:
    mov x9, x0
    mov x0, #1
    ldr x10, [x9, #DV_TYPE]
    cmp x10, #DB_VAL_BLOB
    b.eq 1f
    cmp x10, #DB_VAL_TEXT
    b.ne 2f
    ldr x10, [x9, #DV_LEN]
    cbz x10, 2f
    ldr x10, [x9, #DV_PTR]
    ldrb w10, [x10]
    cmp w10, #'9'
    b.hi 1f
2:  mov x0, #0
1:  ret

// ur_asked(x0 = UR *, x1 = const UB *: a date of an issue that the search finds) -> 1 if it is among the rows that `br` asks for: one more than the limit, by priority, the newest first, and
// by id; 0 if not, or NOT_MINE
//   x19 UR  x20 its ISSUE  x21 how many come before it  x22 another one's number  x23 that ISSUE
.p2align 2
ur_asked:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    ldr x10, [x1, #UB_ISSUE]
    tbnz x10, #63, 8f
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x20, x10, x11, x9
    mov x21, #0
    mov x22, #0
1:  ldr x9, [x19, #UR_SET]
    ldr x10, [x9, #S_COUNT]
    cmp x22, x10
    b.hs 5f
    ldr x9, [x9, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x23, x22, x11, x9
    mov x1, x22
    add x22, x22, #1
    cmp x23, x20
    b.eq 1b
    mov x0, x19
    bl ur_is_of
    cbz x0, 1b
    ldr w9, [x23, #I_PRIORITY]
    ldr w10, [x20, #I_PRIORITY]
    cmp w9, w10
    b.hi 1b
    b.lo 2f
    mov x0, x23
    mov x1, x20
    bl ur_newer
    tbnz x0, #63, 8f
    cmp x0, #1
    b.eq 2f
    b.hi 1b
    add x0, x23, #I_ID
    add x1, x20, #I_ID
    bl SYM(k_compare)
    tbz x0, #63, 1b
2:  add x21, x21, #1
    b 1b
5:  ldr x9, [x19, #UR_LIMIT]
    cmp x21, x9
    cset x0, ls
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ur_say(x0 = const DB_VAL *: what stands there, x1 = 1 of a comment, x2 = its number, x3 = STR *, x4 = 1 with the kind of error in front): what `br` says of it
//   x19 DB_VAL  x20 STR  x21 where it begins  x22 the number
.p2align 2
ur_say:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x3
    mov x22, x2
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    str x1, [sp, #48]
    cbz x4, 0f
    ADDR x0, ur_config
    mov x1, #ur_config_len
    bl SYM(out_bytes)
0:  ldr x1, [sp, #48]
    cbz x1, 1f
    ADDR x0, ur_note1
    mov x1, #ur_note1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, ur_note2
    mov x1, #ur_note2_len
    bl SYM(out_bytes)
1:  ldr x9, [x19, #DV_TYPE]
    cmp x9, #DB_VAL_TEXT
    b.eq 2f
    ADDR x0, ur_blob
    mov x1, #ur_blob_len
    bl SYM(out_bytes)
    b 3f
2:  ADDR x0, ur_no_date
    mov x1, #ur_no_date_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #DV_PTR]
    bl SYM(out_bytes)
3:  mov x0, x21
    mov x1, x20
    bl SYM(out_taken)
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ur_first(x0 = UB *, x1 = UB *, x2 = 1 in an export: the dates of all issues, then those of all links, then those of all comments. 2: so, and it asks for the issues by their ids. 3: it reads the whole tables. 4: all links behind the issues, whose order isn't known. 5: it asks for all by the numbers of the rows) -> 1 if `br` comes to the first one before the other,
// 0 if after it, NOT_MINE if that isn't known here
//   x19 UB  x20 UB  x21 how the ids compare  x22 the kind
.p2align 2
ur_first:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x22, x2
    ldr x0, [x19, #UB_ID]
    ldr x1, [x20, #UB_ID]
    bl SYM(k_compare)
    mov x21, x0
    ldr x9, [x19, #UB_KIND]
    ldr x10, [x20, #UB_KIND]
    cmp x9, x10
    b.eq 1f
    cbnz x22, 11f
    cbnz x21, 9f
11: cmp x9, x10
    cset x0, lo
    b 10f
1:  cmp x9, #1
    b.hi 3f
    b.eq 2f
    cbz x21, 12f                    // two dates of issues
    mov x0, x21                     // ORDER BY id
    cmp x22, #3
    b.eq 8f
    ldr x9, [x19, #UB_ROW]          // `WHERE id IN (..)` gives them as they stand in the table
    ldr x10, [x20, #UB_ROW]
    cbz x9, 9f
    cbz x10, 9f
    cmp x9, x10
    cset x0, lo
    b 10f
12: ldr x9, [x19, #UB_COLUMN]       // the columns stand in this order
    ldr x10, [x20, #UB_COLUMN]
    cmp x9, x10
    cset x0, lo
    b 10f
2:  cmp x22, #2                     // links: ORDER BY depends_on_id, also those of several issues
    b.eq 21f
    cmp x22, #5
    b.eq 25f
    cmp x22, #3                     // ORDER BY issue_id, depends_on_id
    b.hs 22f
    cbnz x21, 9f
    b 21f
22: cbz x21, 21f
    mov x0, x21
    b 8f
21: ldr x0, [x19, #UB_TARGET]
    ldr x1, [x20, #UB_TARGET]
    bl SYM(k_compare)
    cbz x0, 9f
    b 8f
25: ldr x9, [x19, #UB_NUMBER]
    ldr x10, [x20, #UB_NUMBER]
    cmp x9, x10
    cset x0, lt
    b 10f
3:  cmp x22, #5
    b.eq 25b
    mov x0, x21                     // comments: ORDER BY issue_id, created_at, id
    cbnz x22, 31f
    cbnz x21, 9f
31: cbnz x0, 8f
    ldr x21, [x19, #UB_STORED]
    ldr x22, [x20, #UB_STORED]
    ldr x9, [x21, #DV_TYPE]         // a text comes before a BLOB
    ldr x10, [x22, #DV_TYPE]
    cmp x9, x10
    b.eq 32f
    cmp x9, #DB_VAL_TEXT
    cset x0, eq
    b 10f
32: add x0, x21, #DV_PTR
    add x1, x22, #DV_PTR
    bl SYM(k_compare)
    cbnz x0, 8f
    ldr x9, [x19, #UB_NUMBER]
    ldr x10, [x20, #UB_NUMBER]
    cmp x9, x10
    cset x0, lt
    b 10f
8:  lsr x0, x0, #63
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ur_choose(x0 = UB *: the first one so far, or 0, x1 = UB *: another, x2 = 1 or 2 in an export (ur_first), x3 = STR *: what `br` says of the first one) -> UB *: the first one now, or NOT_MINE
//   x19 UB  x20 UB  x21 STR  x22 1 in an export  [sp, #48] STR
.p2align 2
ur_choose:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x22, x2
    mov x21, x3
    ldr x9, [x20, #UB_KIND]
    ldr x0, [x20, #UB_STORED]
    ldr x2, [x20, #UB_NUMBER]
    cmp x9, #2
    cset x1, eq
    add x3, sp, #48
    cmp x22, #4
    csel x4, xzr, x22, eq
    bl ur_say
    cbz x19, 1f
    mov x0, x20
    mov x1, x19
    mov x2, x22
    bl ur_first
    tbnz x0, #63, 2f
    cbz x0, 3f
1:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x21]
    mov x19, x20
    b 3f
2:  add x0, sp, #48                 // it doesn't matter if `br` says the same
    mov x1, x21
    bl SYM(k_compare)
    cbz x0, 3f
    mov x0, #NOT_MINE
    b 4f
3:  mov x0, x19
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ur_judge(x0 = UR *) -> UR_STATE, once it is known
//   x19 UR  x20 UB  x21 how many are left  x22 how many are read  x23 the first that is read
.p2align 2
ur_judge:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    ldr x0, [x19, #UR_STATE]
    cbnz x0, 10f
    ldr x9, [x19, #UR_GIVEN]
    mov x0, #1
    cbz x9, 10f                     // not yet: others may come
    ldr x9, [x19, #UR_TAKEN]
    cbnz x9, 12f
    ADDR x9, SYM(g_autosync)        // the file is newer: `br` reads it first
    ldr x9, [x9, #16]
    cbz x9, 13f
    ADDR x9, SYM(g_unsaved)         // but not while a change waits for its export
    ldr x9, [x9]
    cmp x9, #2
    b.ne 9f
13: ADDR x9, SYM(g_pending)
    ldr x9, [x9, #PN_IMAGE]
    cbnz x9, 9f
12:
    bl SYM(elsewhere_dir)
    cbnz x0, 9f
    bl SYM(line_cmd_id)
    cmp x0, #CMD_SYNC
    b.ne 11f
    mov x0, x19                     // the line alone decides
    bl ur_reading
    cbnz x0, 9f
    mov x0, #1
    b 8f
11: bl SYM(open_tracker)
    cbz x0, 9f
    str x0, [x19, #UR_SETUP]
    mov x0, x19
    bl ur_collect
    cbnz x0, 9f
    mov x0, x19
    bl ur_reading
    cbnz x0, 9f
    ldr x9, [x19, #UR_ODD_DAY]
    cbz x9, 1f
    ldr x9, [x19, #UR_WHOSE]
    cmp x9, #W_READY
    b.eq 9f
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_CLAIMED
    b.ne 9f
1:  ldp x20, x21, [x19, #UR_BAD]
    mov x22, #0
    mov x23, #0
2:  cbz x21, 5f
    mov x0, x19
    mov x1, x20
    bl ur_is_read
    tbnz x0, #63, 9f
    cbz x0, 4f
    ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_SEARCH
    b.ne 3f
    ldr x9, [x19, #UR_LIMIT]
    cbz x9, 3f
    mov x0, x19
    mov x1, x20
    bl ur_asked
    tbnz x0, #63, 9f
    cbz x0, 4f
3:  add x22, x22, #1
    mov x0, x23
    mov x1, x20
    ldr x9, [x19, #UR_BITS]
    tst x9, #B_LINKS
    mov x9, #4
    csel x2, x9, xzr, ne
    add x3, x19, #UR_SAID
    bl ur_choose
    tbnz x0, #63, 9f
    mov x23, x0
4:  add x20, x20, #UB_SIZE
    sub x21, x21, #1
    b 2b
5:  mov x0, #1
    cbz x22, 8f
    ldr x9, [x19, #UR_NARROW]
    cbnz x9, 9f
    ldr x9, [x19, #UR_LIMIT]
    cbz x9, 7f
    ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_SEARCH
    b.eq 7f
    mov x20, #0                     // are there more than it asks for?
    mov x21, #0
6:  ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_COUNT]
    cmp x20, x9
    b.hs 61f
    mov x0, x19
    mov x1, x20
    bl ur_is_of
    add x21, x21, x0
    add x20, x20, #1
    b 6b
61: ldr x9, [x19, #UR_LIMIT]
    cmp x21, x9
    b.hi 9f
7:  ldr x9, [x19, #UR_BITS]         // what it has done before it came to that one isn't known here
    tst x9, #B_WRITES
    b.eq 71f
    ldr x9, [x19, #UR_CMD]
    cmp x9, #CMD_DEP_ADD
    b.eq 71f
    cmp x9, #CMD_DEP_REMOVE
    b.eq 71f
    ldr w9, [x19, #(UR_LINE + L_NWORDS)]
    ldr x10, [x19, #UR_BITS]
    tst x10, #B_FIRST
    b.ne 71f
    tst x10, #B_LAST
    cset w10, ne
    sub w9, w9, w10
    cmp w9, #1
    b.le 71f
    ldr x9, [x23, #UB_ISSUE]        // it has done nothing before the first one
    tbnz x9, #63, 9f
    ldr x10, [x19, #UR_MARKS]
    cbz x10, 9f
    ldr w9, [x10, x9, lsl #2]
    tbz w9, #31, 9f
71: mov x0, #2
8:  str x0, [x19, #UR_STATE]
    b 10f
9:  mov x0, #3
    str x0, [x19, #UR_STATE]
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ur_fails(x0 = UR *): br's error for the date that it reads is what the command ends with, once it returns NOT_MINE
.p2align 2
ur_fails:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    ldp x0, x1, [x0, #UR_SAID]
    bl SYM(error_config)
    mov x1, #0
    bl SYM(fault_keep)
    ldp x29, x30, [sp], #16
    ret

// ---- Where the others ask

// int64_t unread_write(void): before a change goes on to the export and to the database. 0, or NOT_MINE, with br's error if it has read such a date
FN(unread_write)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x19, SYM(g_unread)
    ldr x0, [x19, #UR_MODE]
    cbz x0, 9f
    mov x0, x19
    bl ur_judge
    cmp x0, #1
    b.eq 8f
    cmp x0, #2
    b.ne 7f
    mov x0, x19
    bl ur_fails
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(unread_write)

// void unread_commit(const PAGER *): before anything of this goes to the disk. The program ends here if there is a reason why it can't
//   x19 PAGER  x20 a place in its list
FN(unread_commit)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_unread)
    ldr x10, [x9, #UR_MODE]
    cbz x10, 9f
    ldr x10, [x9, #UR_OVER]
    cbnz x10, 11f
    bl SYM(unread_write)
    cbnz x0, 8f
11: mov x20, #0
1:  ldr w9, [x19, #PG_NDIRTY]
    cmp x20, x9
    b.hs 9f
    ldr x9, [x19, #PG_DIRTY]
    ldr w9, [x9, x20, lsl #2]
    ldr x10, [x19, #PG_PAGES]
    ldr x0, [x10, x9, lsl #3]
    ldr x1, [x19, #PG_PAGE_SIZE]
    add x20, x20, #1
    cbz x0, 1b
    bl ur_holds
    cbz x0, 1b
8:  bl SYM(command_ends)
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(unread_commit)

// ur_issue(x0 = const ISSUE *, x1 = address, count, room) -> how many stand-ins it has in its dates, links and comments. They stand in that list, if there is one
//   x19 ISSUE  x20 the list  x21 how many  x22 a place  x23 DEP or COMMENT  x24 DB_VAL *  x25 how many are left
.p2align 2
ur_issue:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, #0
    mov x22, #0
1:  ADDR x9, ur_dates
    ldrh w9, [x9, x22, lsl #1]
    add x0, x19, x9
    bl ur_stored
    cbz x0, 2f
    add x21, x21, #1
    cbz x20, 2f
    mov x24, x0
    mov x0, x20
    mov x1, #UB_SIZE
    bl ur_room
    str x22, [x0, #UB_COLUMN]
    str x24, [x0, #UB_STORED]
    add x9, x19, #I_ID
    str x9, [x0, #UB_ID]
2:  add x22, x22, #1
    cmp x22, #DATES
    b.lo 1b
    ldr x23, [x19, #I_DEPS]
    ldr w25, [x19, #I_NDEPS]
3:  cbz w25, 5f
    add x0, x23, #D_CREATED_AT
    bl ur_stored
    cbz x0, 4f
    add x21, x21, #1
    cbz x20, 4f
    mov x24, x0
    mov x0, x20
    mov x1, #UB_SIZE
    bl ur_room
    mov x9, #1
    str x9, [x0, #UB_KIND]
    str x24, [x0, #UB_STORED]
    add x9, x19, #I_ID
    str x9, [x0, #UB_ID]
    add x9, x23, #D_TARGET
    str x9, [x0, #UB_TARGET]
4:  add x23, x23, #DEP_SIZE
    sub w25, w25, #1
    b 3b
5:  ldr x23, [x19, #I_COMMENTS]
    ldr w25, [x19, #I_NCOMMENTS]
6:  cbz w25, 8f
    add x0, x23, #C_CREATED_AT
    bl ur_stored
    cbz x0, 7f
    add x21, x21, #1
    cbz x20, 7f
    mov x24, x0
    mov x0, x20
    mov x1, #UB_SIZE
    bl ur_room
    mov x9, #2
    str x9, [x0, #UB_KIND]
    str x24, [x0, #UB_STORED]
    add x9, x19, #I_ID
    str x9, [x0, #UB_ID]
    ldr x9, [x23, #C_NUMBER]
    str x9, [x0, #UB_NUMBER]
7:  add x23, x23, #COMMENT_SIZE
    sub w25, w25, #1
    b 6b
8:  mov x0, x21
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// uint64_t unread_is(const STR *text): 1 if this is a stand-in
FN(unread_is)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl ur_stored
    cmp x0, #0
    cset x0, ne
    ldp x29, x30, [sp], #16
    ret
END(unread_is)

// uint64_t unread_given(void): how many stand-ins there are in this run
FN(unread_given)
    ADDR x9, SYM(g_unread)
    ldr x0, [x9, #UR_GIVEN]
    ret
END(unread_given)

// uint64_t unread_met(void): not 0 if there is one in what was read so far, with or without a stand-in
FN(unread_met)
    ADDR x9, SYM(g_unread)
    ldr x0, [x9, #UR_GIVEN]
    ldr x10, [x9, #UR_SEEN]
    orr x0, x0, x10
    ret
END(unread_met)

// void unread_stopped(void): the import before the command comes no further, perhaps for such a date
FN(unread_stopped)
    ADDR x9, SYM(g_unread)
    ldr x10, [x9, #UR_SEEN]
    str x10, [x9, #UR_STOPPED]
    ret
END(unread_stopped)

// void unread_over(void): the command has its answer, perhaps br's error for such a date. What is still pending is the import before it
FN(unread_over)
    ADDR x9, SYM(g_unread)
    mov x10, #1
    str x10, [x9, #UR_OVER]
    ret
END(unread_over)

// int64_t unread_line(const ISSUE *): 0, or NOT_MINE for an issue with a stand-in: no line can be made of it
FN(unread_line)
    ADDR x9, SYM(g_unread)
    ldr x9, [x9, #UR_MODE]
    cbnz x9, 1f
    mov x0, #0
    ret
1:  stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x1, #0
    bl ur_issue
    mov x9, #NOT_MINE
    cmp x0, #0
    csel x0, xzr, x9, eq
    ldp x29, x30, [sp], #16
    ret
END(unread_line)

// int64_t unread_export(const ISSUES *changed, STR *err): the lines of these issues are about to be made. 0, 1 and what `br` says of the date that stops it there, or NOT_MINE
//   x19 at in the list  x20 how many are left  x21 STR  x22 the first one  [sp, #48] address, count, room
FN(unread_export)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x9, SYM(g_unread)
    ldr x9, [x9, #UR_MODE]
    cbz x9, 8f
    mov x21, x1
    ldp x19, x20, [x0]
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
1:  cbz x20, 2f
    ldr x0, [x19], #8
    sub x20, x20, #1
    add x1, sp, #48
    bl ur_issue
    b 1b
2:  ldp x19, x20, [sp, #48]
    mov x22, #0
3:  cbz x20, 4f
    mov x0, x22
    mov x1, x19
    mov x2, #1
    mov x3, x21
    bl ur_choose
    tbnz x0, #63, 9f
    mov x22, x0
    add x19, x19, #UB_SIZE
    sub x20, x20, #1
    b 3b
4:  cmp x22, #0
    cset x0, ne
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(unread_export)

// int64_t unread_marked(SETUP *setup, const ISSUES *some, const STR_LIST *ids, uint64_t links, STR *err): an export begins with these issues, and with those that have one of the
// ids: `br` leaves out the ephemeral ones of them, but only once it has read them. links: with their links and comments. 0, 1 and what it says of a date that stops it, or NOT_MINE
//   x19 SETUP  x20 what is left of a list  x21 how many  x22 links  x23 STR *  x24 the first one  [sp, #64] a list, [sp, #96] ids  [sp, #112] SET *
FN(unread_marked)
    ADDR x9, SYM(g_unread)
    ldr x9, [x9, #UR_MODE]
    cbnz x9, 1f
    mov x0, #0
    ret
1:  sub sp, sp, #128
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x22, x3
    mov x23, x4
    stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    stp xzr, xzr, [sp, #96]
    cbz x2, 11f
    ldp x9, x10, [x2]
    stp x9, x10, [sp, #96]
11: mov x20, x1
    mov x0, x19
    bl SYM(rows_set)
    cbz x0, 8f
    str x0, [sp, #112]
    cbz x20, 3f
    ldp x20, x21, [x20]
2:  cbz x21, 3f
    ldr x0, [x20], #8
    sub x21, x21, #1
    add x1, sp, #64
    mov x2, x22
    ldr x3, [sp, #112]
    bl ur_marked
    b 2b
3:  ldp x20, x21, [sp, #96]
4:  cbz x21, 5f
    ldp x1, x2, [x20], #16
    sub x21, x21, #1
    ldr x0, [sp, #112]
    bl SYM(set_find)
    tbnz x0, #63, 4b                // only its mark is left
    ldr x9, [sp, #112]
    ldr x9, [x9, #S_ISSUES]
    mov x10, #ISSUE_SIZE
    madd x0, x0, x10, x9
    add x1, sp, #64
    mov x2, x22
    ldr x3, [sp, #112]
    bl ur_marked
    b 4b
5:  ldp x20, x21, [sp, #64]
    mov x24, #0
6:  cbz x21, 7f
    mov x0, x24
    mov x1, x20
    mov x2, #2
    mov x3, x23
    bl ur_choose
    tbnz x0, #63, 9f
    mov x24, x0
    add x20, x20, #UB_SIZE
    sub x21, x21, #1
    b 6b
7:  cmp x24, #0
    cset x0, ne
    b.eq 9f
    cbnz x22, 9f
    ADDR x9, SYM(g_unread)          // a whole export reads nothing before these
    mov x10, #1
    str x10, [x9, #UR_STATE]
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #128
    ret
END(unread_marked)

// ur_marked(x0 = const ISSUE *, x1 = the list, x2 = 0 without its links and comments, x3 = SET *)
//   x19 ISSUE  x20 the list  x21 how many it had  x22 1 and the number of its row, or 0
.p2align 2
ur_marked:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x2, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr x21, [x20, #8]
    mov x0, x3
    ldp x1, x2, [x19, #I_ID]
    bl SYM(set_find)
    add x22, x0, #1
    ldr x2, [sp, #48]
    cbnz x2, 2f
    mov x0, #ISSUE_SIZE             // the list says by the place of an issue which one it is
    bl SYM(arena_alloc)
    mov x9, #0
1:  ldr x10, [x19, x9]
    str x10, [x0, x9]
    add x9, x9, #8
    cmp x9, #ISSUE_SIZE
    b.lo 1b
    str wzr, [x0, #I_NDEPS]
    str wzr, [x0, #I_NCOMMENTS]
    mov x19, x0
2:  mov x0, x19
    mov x1, x20
    bl ur_issue
    ldp x9, x10, [x20]
    add x9, x9, x21, lsl #6         // UB_SIZE
3:  cmp x21, x10
    b.hs 4f
    str x22, [x9, #UB_ROW]
    add x9, x9, #UB_SIZE
    add x21, x21, #1
    b 3b
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// int64_t unread_all(SETUP *setup, STR *err, uint64_t lines): with its database open: all issues are read, as a merge reads them, or an export that makes lines of them: the ephemeral ones
// have none. 0, 1 and what `br` says of the date that stops it there, for error_config, or NOT_MINE
//   x19 UR  x20 UB, before that the SETUP  x21 how many are left  x22 the first one  x23 STR  x24 lines
FN(unread_all)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x20, x0
    mov x23, x1
    mov x24, x2
    ADDR x19, SYM(g_unread)
    ldr x9, [x19, #UR_MODE]
    cbz x9, 9f
    ldr x9, [x19, #UR_SETUP]
    cbnz x9, 9f
    bl SYM(elsewhere_dir)
    cbnz x0, 9f
    str x20, [x19, #UR_SETUP]
    mov x0, x19
    bl ur_collect
    cbnz x0, 9f
    ldp x20, x21, [x19, #UR_BAD]
    mov x22, #0
1:  cbz x21, 4f
    ldr x9, [x20, #UB_KIND]
    cbz x9, 11f
    cbz x24, 2f                     // a merge reads the links and comments of all of them
11: ldr x10, [x20, #UB_ISSUE]
    tbnz x10, #63, 3f               // a comment whose issue is gone
    ldr x9, [x19, #UR_SET]
    ldr x9, [x9, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x9, x10, x11, x9
    ldr w10, [x9, #I_BITS]
    tst w10, #IB_WISP
    b.ne 3f
    ldp x0, x1, [x9, #I_ID]
    bl SYM(id_is_wisp)
    cbnz x0, 3f
2:  mov x0, x22
    mov x1, x20
    mov x2, #3
    mov x3, x23
    bl ur_choose
    tbnz x0, #63, 9f
    mov x22, x0
3:  add x20, x20, #UB_SIZE
    sub x21, x21, #1
    b 1b
4:  mov x9, #1                      // that is all that it reads
    str x9, [x19, #UR_STATE]
    cbz x22, 41f
    cbz x24, 40f
    ldr x21, [x22, #UB_KIND]
    cbz x21, 40f
    ADDR x9, SYM(g_ctx)             // the exporter's words for a link or a comment
    ldr x20, [x9, #CTX_OUT_LEN]
    ADDR x0, ur_exp_link
    mov x1, #ur_exp_link_len
    cmp x21, #1
    b.eq 401f
    ADDR x0, ur_exp_note
    mov x1, #ur_exp_note_len
401: bl SYM(out_bytes)
    ldp x0, x1, [x23]
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x23
    bl SYM(out_taken)
    b 41f
40: ldp x10, x11, [x23]             // error_config says that
    add x10, x10, #SAID_FIRST
    sub x11, x11, #SAID_FIRST
    stp x10, x11, [x23]
41: cmp x22, #0
    cset x0, ne
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(unread_all)

// ---- An import: which of the old rows it reads is known where that is done (import.S)

// uint64_t unread_note(const STR *text, const STR *id, uint64_t kind, uint64_t place, const STR *target): `br` reads this date of the issue `id` now: 1 if it can't. kind: 0 of an issue,
// place is the column then; 1 of a link to target; 2 of a comment, place is its number
//   x19 id  x20 kind  x21 place  x22 target  x23 DB_VAL *
FN(unread_note)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1
    mov x20, x2
    mov x21, x3
    mov x22, x4
    bl ur_stored
    cbz x0, 9f
    mov x23, x0
    ADDR x0, SYM(g_unread)
    add x0, x0, #UR_ROWS
    mov x1, #UB_SIZE
    bl ur_room
    str x20, [x0, #UB_KIND]
    str x23, [x0, #UB_STORED]
    str x19, [x0, #UB_ID]
    str x22, [x0, #UB_TARGET]
    cmp x20, #0
    csel x9, x21, xzr, eq
    str x9, [x0, #UB_COLUMN]
    csel x9, xzr, x21, eq
    str x9, [x0, #UB_NUMBER]
    mov x0, #1
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(unread_note)

// uint64_t unread_dates(const ISSUE *): `br` reads the dates of this issue now. How many it can't
FN(unread_dates)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x1, SYM(g_unread)
    add x1, x1, #UR_ROWS
    bl ur_issue
    ldp x29, x30, [sp], #16
    ret
END(unread_dates)

// int64_t unread_noted(uint64_t how): 0 if it could read all of those, or NOT_MINE, with br's error if it is known which one comes first. how: 0 links and comments come in an order that
// isn't known here, 1 all are comments, of several issues, 2 links and comments of one issue come by their ends and dates. 3: that was all, the import reads no others. 4: it asks for these
// issues by their ids. 5: and for their links and comments, too, by the numbers of the rows
//   x19 UR  x20 UB  x21 how many are left  x22 the first one  x23 how
FN(unread_noted)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x23, x0
    ADDR x19, SYM(g_unread)
    ldp x20, x21, [x19, #UR_ROWS]
    mov x22, #0
    cmp x23, #4
    b.lo 1f
    mov x9, x20
    mov x10, x21
0:  cbz x10, 1f
    ldr x11, [x9, #UB_ID]           // they stand in the list as in the table
    str x11, [x9, #UB_ROW]
    add x9, x9, #UB_SIZE
    sub x10, x10, #1
    b 0b
1:  cbz x21, 4f
    cbz x22, 2f
    cbnz x23, 2f
    ldr x9, [x22, #UB_KIND]
    ldr x10, [x20, #UB_KIND]
    cmp x9, x10
    b.ne 2f
    cbnz x9, 8f
2:  mov x0, x22
    mov x1, x20
    cmp x23, #1
    cset x2, eq
    mov x9, #2
    cmp x23, #4
    csel x2, x9, x2, eq
    cmp x23, #5
    csel x2, x23, x2, eq
    add x3, x19, #UR_SAID
    bl ur_choose
    tbnz x0, #63, 8f
    mov x22, x0
    add x20, x20, #UB_SIZE
    sub x21, x21, #1
    b 1b
4:  cbz x22, 6f
    cmp x23, #4
    b.hs 41f
    cmp x23, #1
    b.ne 5f
41: ldp x9, x10, [x19, #UR_SAID]    // error_config says that
    add x9, x9, #SAID_FIRST
    sub x10, x10, #SAID_FIRST
    stp x9, x10, [x19, #UR_SAID]
5:  mov x9, #2
    str x9, [x19, #UR_STATE]
    mov x0, x19
    bl ur_fails
    b 8f
6:  cmp x23, #3
    b.ne 7f
    mov x9, #1
    str x9, [x19, #UR_TAKEN]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(unread_noted)

// void unread_forget(void): what was noted so far ends nothing
FN(unread_forget)
    ADDR x9, SYM(g_unread)
    add x9, x9, #UR_ROWS
    stp xzr, xzr, [x9]              // with its room: a new place in it has to be empty
    str xzr, [x9, #16]
    ret
END(unread_forget)

// int64_t unread_first(STR *err): of the dates noted so far, all of one kind and one issue, the one that `br` comes to first. None is noted then. 0 if there was none, 1 and what `br` says of it,
// with the kind of error in front; or NOT_MINE
//   x19 UR  x20 UB  x21 how many are left  x22 the first one  x23 STR
FN(unread_first)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x23, x0
    ADDR x19, SYM(g_unread)
    ldp x20, x21, [x19, #UR_ROWS]
    mov x22, #0
1:  cbz x21, 2f
    mov x0, x22
    mov x1, x20
    mov x2, #0
    mov x3, x23
    bl ur_choose
    tbnz x0, #63, 9f
    mov x22, x0
    add x20, x20, #UB_SIZE
    sub x21, x21, #1
    b 1b
2:  mov x0, #0
    cbz x22, 9f
    ldr x0, [x22, #UB_STORED]
    ldr x9, [x22, #UB_KIND]
    cmp x9, #2
    cset x1, eq
    ldr x2, [x22, #UB_NUMBER]
    mov x3, x23
    mov x4, #1
    bl ur_say
    mov x0, #1
9:  add x9, x19, #UR_ROWS
    stp xzr, xzr, [x9]              // with its room: a new place in it has to be empty
    str xzr, [x9, #16]
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(unread_first)

// int64_t unread_unkept(const SETUP *setup, const STR *what): `br` doesn't make the database anew, as it can't read what would have to come along: what it says of that, with these lines,
// is what the command ends with. NOT_MINE
FN(unread_unkept)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_OUT_LEN]
    stp xzr, xzr, [x9, #CTX_NOTE]
    bl SYM(damage_unkept)
    cmp x0, #0
    b.lt 1f
    mov x1, #0
    bl SYM(fault_keep)
    ADDR x9, SYM(g_unread)
    mov x10, #2
    str x10, [x9, #UR_STATE]
1:  mov x0, #NOT_MINE
    ldp x29, x30, [sp], #16
    ret
END(unread_unkept)

// int64_t unread_settle(int64_t status): main.S, behind the command. What it returned, or READ_AGAIN: the command runs once more with stand-ins, as there is a date that `br` can't read;
// or NOT_MINE, perhaps with br's error
//   x19 the status  x20 UR
FN(unread_settle)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    str x9, [sp, #32]               // ur_judge reads the line again, which sets them: an error would become TOON then
    ADDR x20, SYM(g_unread)
    ldr x9, [x20, #UR_MODE]
    cbnz x9, 2f
    ldr x9, [x20, #UR_SEEN]
    cbz x9, 8f
    cmn x19, #1
    b.ne 8f
    ldr x9, [x20, #UR_STOPPED]      // then also with another error: does `br` come to that?
    cbnz x9, 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 8f
1:  mov x9, #1
    str x9, [x20, #UR_MODE]
    add x0, x20, #UR_MODE
    mov x1, #8
    bl SYM(run_keep)
    bl SYM(run_anew)
    b 9f
2:  ldr x9, [x20, #UR_GIVEN]
    cbz x9, 8f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 21f
    ldr x9, [x20, #UR_STATE]        // the error of this module, or another one, with which `br` ends if it hasn't read such a date before
    cmp x9, #2
    b.eq 8f
    mov x0, x20
    bl ur_judge
    cmp x0, #1
    b.eq 8f
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    b 7f
21: cmn x19, #1
    b.eq 8f
    ldr x9, [x20, #UR_STATE]
    cbnz x9, 3f
    mov x0, x20
    bl ur_judge
    cmp x0, #1
    b.eq 3f
    cmp x0, #2
    b.ne 7f
    cbz x19, 22f                    // it ends with another error, and which of them comes first isn't known here
    ldr x9, [x20, #UR_CMD]
    cmp x9, #CMD_LINT
    b.ne 211f
    cmp x19, #1                     // `lint` has warnings, once it has read all
    b.eq 22f
211: cmp x19, #3                     // but for this one: the issue is there, and `br` has read it before it asks what it waits for
    b.ne 7f
    ldr x9, [x20, #UR_CMD]
    cmp x9, #CMD_CLOSE
    b.ne 7f
22:
    mov x0, x20
    bl ur_fails
    b 7f
3:  ADDR x9, SYM(g_ctx)
    ldp x0, x1, [x9, #CTX_OUT_PTR]
    bl ur_holds
    cbnz x0, 7f
    ADDR x9, SYM(g_ctx)
    ldp x0, x1, [x9, #CTX_NOTE]
    bl ur_holds
    cbnz x0, 7f
8:  ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #32]
    str x10, [x9, #CTX_FLAGS]
    mov x0, x19
    b 9f
7:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(unread_settle)

NOTE_STACK
