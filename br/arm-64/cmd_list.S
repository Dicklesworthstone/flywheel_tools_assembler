// cmd_list.S (arm64): `br list`, as JSON and as plain text (specs/Listing.antt, Sifting.antt, SaidList.antt: S4.8, S4.9, S5.8, S22.1, S23),
// and `br search` with --all and --limit (specs/Search.antt: S1.8, S4.11, S5.11)
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "page.h"

// What `list` keeps, zeroed in the arena
#define LS_SETUP 0
#define LS_LINE 128
#define LS_SET 160
#define LS_LISTS 224         // for each slot below LO_LISTS: address of STRs, and how many
#define LS_STATES LS_LISTS
#define LS_KINDS (LS_LISTS + 16)
#define LS_LABELS (LS_LISTS + 32)
#define LS_ANY (LS_LISTS + 48)
#define LS_NOT (LS_LISTS + 64)
#define LS_IDS (LS_LISTS + 80)
#define LS_ASSIGNEE 320      // STR, address 0 if nobody asked
#define LS_LIMIT 336         // u64
#define LS_OFFSET 344
#define LS_FLAGS 352         // u32, LF_*
#define LS_PRIOS 356         // u32: a bit for each priority that is asked for
#define LS_KEYS 360          // KEY *, and how many
#define LS_TIES_OUT 376      // u32 for each issue: how many it waits for or belongs to
#define LS_TIES_IN 384       // and how many others say so of it
#define LS_MARKS 392         // `search`: a byte for each issue, 1 if the text is in it. 0 for `list`
#define LS_ASKED 400         // STR: the text without white space at its ends
#define LS_RAW_STATES 432    // const char **, u64 count (deferred until after setup_open & issue_all)
#define LS_RAW_PRIOS 448     // const char **, u64 count
#define LS_RAW_SORT 464      // const char *
#define LS_PMIN_VAL 472      // u32 (0xffffffff if unset)
#define LS_PMAX_VAL 476      // u32 (0xffffffff if unset)
#define LS_TITLE_CONTAINS 480 // STR (lowercased ASCII, p=0 if unset)
#define LS_DESC_CONTAINS 496  // STR (lowercased ASCII, p=0 if unset)
#define LS_NOTES_CONTAINS 512 // STR (lowercased ASCII, p=0 if unset)
#define LS_FIELDS 528         // STR (raw --fields, p=0 if unset)
#define LS_FIELD_CODES 544    // uint8_t *codes, u64 count (JSON --fields or CSV cols)
#define LS_IS_SEARCH 560      // u32 (0 = list, 1 = search)
#define LS_MODE 568           // u64: what view_mode says, 0 for plain lines
#define LS_PART 576          // ASKED: what of it counts
#define LS_SIZE 608

#define LF_ALL 1
#define LF_UNASSIGNED 2
#define LF_REVERSE 4
#define LF_ASKS_ALL 8        // --status all
#define LF_CLIENT 16         // a filter that `br` applies itself, which hides what is deferred
#define LF_DEFERRED 32       // --status deferred
#define LF_CREATED 64        // --sort created/created_at
#define LF_UPDATED 128       // --sort updated/updated_at
#define LF_TITLE 256         // --sort title
#define LF_INC_DEFERRED 512  // --deferred
#define LF_OVERDUE 1024      // --overdue
#define LF_LONG 2048         // --long
#define LF_PRETTY 4096       // --pretty
#define LF_TREE 8192         // --tree
#define LF_WRAP 16384        // --wrap
#define LF_ANY_TERMINAL 32768 // any --status is closed or tombstone
#define LF_FOLDED 65536      // `search`: the text isn't ASCII, and `br` looks for it with a regex, behind the database

#define LO_STATUS 0
#define LO_TYPE 1
#define LO_LABEL 2
#define LO_LABEL_ANY 3
#define LO_NOT_LABEL 4
#define LO_ID 5
#define LO_LISTS 6           // from here on, one value each (except LO_PRIORITY)
#define LO_PRIORITY 6
#define LO_ASSIGNEE 7
#define LO_UNASSIGNED 8
#define LO_ALL 9
#define LO_LIMIT 10
#define LO_OFFSET 11
#define LO_SORT 12
#define LO_REVERSE 13
#define LO_MIN 14
#define LO_MAX 15
#define LO_FORMAT 16
#define LO_STATS 17
#define LO_TITLE_CONTAINS 18
#define LO_DESC_CONTAINS 19
#define LO_NOTES_CONTAINS 20
#define LO_DEFERRED 21
#define LO_OVERDUE 22
#define LO_LONG 23
#define LO_PRETTY 24
#define LO_TREE 25
#define LO_WRAP 26
#define LO_FIELDS 27

.macro NAMES
    TAKES "--status", LO_STATUS, 1
    TAKES "-s", LO_STATUS, 1
    TAKES "--type", LO_TYPE, 1
    TAKES "-t", LO_TYPE, 1
    TAKES "--label", LO_LABEL, 1
    TAKES "-l", LO_LABEL, 1
    TAKES "--label-any", LO_LABEL_ANY, 1
    TAKES "--exclude-label", LO_NOT_LABEL, 1
    TAKES "--id", LO_ID, 1
    TAKES "--priority", LO_PRIORITY, 1
    TAKES "-p", LO_PRIORITY, 1
    TAKES "--assignee", LO_ASSIGNEE, 1
    TAKES "--unassigned", LO_UNASSIGNED, 0
    TAKES "--all", LO_ALL, 0
    TAKES "-a", LO_ALL, 0
    TAKES "--limit", LO_LIMIT, 1
    TAKES "--offset", LO_OFFSET, 1
    TAKES "--sort", LO_SORT, 1
    TAKES "--reverse", LO_REVERSE, 0
    TAKES "-r", LO_REVERSE, 0
    TAKES "--priority-min", LO_MIN, 1
    TAKES "--priority-max", LO_MAX, 1
    TAKES "--format", LO_FORMAT, 1
    TAKES "--stats", LO_STATS, 0
    TAKES "--title-contains", LO_TITLE_CONTAINS, 1
    TAKES "--desc-contains", LO_DESC_CONTAINS, 1
    TAKES "--notes-contains", LO_NOTES_CONTAINS, 1
    TAKES "--deferred", LO_DEFERRED, 0
    TAKES "--overdue", LO_OVERDUE, 0
    TAKES "--long", LO_LONG, 0
    TAKES "--pretty", LO_PRETTY, 0
    TAKES "--tree", LO_TREE, 0
    TAKES "--wrap", LO_WRAP, 0
    TAKES "--fields", LO_FIELDS, 1
.endm

RODATA
ls_word_deferred: .asciz "deferred"
.macro TAKES name, slot, value
    .p2align 5
    .asciz "\name"
.endm
.p2align 5
ls_names: NAMES                     // each in 32 bytes
.p2align 4
ls_states:                          // what `br` knows as a status, each in 16 bytes
.irp word, open, in_progress, blocked, deferred, draft, closed, tombstone, pinned
    .p2align 4
    .asciz "\word"
.endr
    .p2align 4
ls_states_end:
.p2align 5
ls_field_names:                     // codes 1..26 (S23.6), each in 32 bytes
.irp fld, id, title, status, priority, issue_type, assignee, owner, created_at, updated_at, created_by, description, design, acceptance_criteria, prerequisites, notes, closed_at, close_reason, due_at, defer_until, estimated_minutes, external_ref, source_repo, source_repo_path, labels, dependency_count, dependent_count
    .p2align 5
    .asciz "\fld"
.endr
ls_csv_defaults: .byte 1, 2, 3, 4, 5, 6, 8, 9
.p2align 3
ls_max_div10:   .quad 0x1999999999999999
ls_all:         .asciz "all"
ls_inprogress:  .asciz "inprogress"
ls_in_progress: .ascii "in_progress"
ls_deferred:    .asciz "deferred"
ls_tombstone:   .asciz "tombstone"
ls_priority:    .asciz "priority"
ls_created:     .asciz "created"
ls_created_at:  .asciz "created_at"
ls_updated:     .asciz "updated"
ls_updated_at:  .asciz "updated_at"
ls_external:    .ascii "external:"
TEXT_LIT lj_open,      "{\"issues\":["
TEXT_LIT lj_comma,     ","
TEXT_LIT lj_out,       ",\"dependency_count\":"
TEXT_LIT lj_in,        ",\"dependent_count\":"
TEXT_LIT lj_brace,     "}"
TEXT_LIT lj_lbrace,    "{"
TEXT_LIT lj_quote,     "\""
TEXT_LIT lj_qcolon,    "\":"
TEXT_LIT lj_null,      "null"
TEXT_LIT lj_lbrack,    "["
TEXT_LIT lj_rbrack,    "]"
TEXT_LIT lj_dot,       "."
TEXT_LIT lj_plus00,    "+00:00"
TEXT_LIT lj_csv_form,  "\"'"
TEXT_LIT lj_dquote,    "\"\""
TEXT_LIT lj_total,     "],\"total\":"
TEXT_LIT lj_limit,     ",\"limit\":"
TEXT_LIT lj_offset,    ",\"offset\":"
TEXT_LIT lj_more,      ",\"has_more\":true}\n"
TEXT_LIT lj_no_more,   ",\"has_more\":false}\n"
TEXT_LIT lt_space,     " "
TEXT_LIT lt_priority,  " [\xe2\x97\x8f P"
TEXT_LIT lt_type,      "] ["
TEXT_LIT lt_title,     "] - "
TEXT_LIT lt_dots,      "..."
TEXT_LIT lt_line,      "\n"
TEXT_LIT lt_sp2,       "  "
TEXT_LIT lt_br_mid,    "\xe2\x94\x9c\xe2\x94\x80\xe2\x94\x80 "
TEXT_LIT lt_br_end,    "\xe2\x94\x94\xe2\x94\x80\xe2\x94\x80 "
TEXT_LIT lt_tr_pipe,   "\xe2\x94\x82   "
TEXT_LIT lt_tr_sp4,    "    "
TEXT_LIT lt_d_status,  "Status: "
TEXT_LIT lt_d_prio,    "Priority: P"
TEXT_LIT lt_d_type,    "Type: "
TEXT_LIT lt_d_assign,  "Assignee: "
TEXT_LIT lt_d_owner,   "Owner: "
TEXT_LIT lt_d_due,     "Due: "
TEXT_LIT lt_d_defer,   "Deferred Until: "
TEXT_LIT lt_d_created, "Created: "
TEXT_LIT lt_d_updated, "Updated: "
TEXT_LIT lt_cut_1,     "[note] Output truncated to "
TEXT_LIT lt_cut_2,     " issues. Use --limit 0 for all results.\n"
TEXT_LIT lt_left_1,    "[note] Showing "
TEXT_LIT lt_left_2,    " of "
TEXT_LIT lj_hidden,    "],\"hidden_closed_count\":"
TEXT_LIT lf_found,     "Found "
TEXT_LIT lf_showing,   "Showing "
TEXT_LIT lf_matching,  " issue(s) matching '"
TEXT_LIT lf_quote,     "'\n"
TEXT_LIT lf_note,      "note: "
TEXT_LIT lf_closed,    " closed match(es) hidden; rerun with --all to include them\n"
TEXT_LIT lf_more_1,    "note: showing "
TEXT_LIT lf_more_2a,   " search result(s) from offset "
TEXT_LIT lf_more_2b,   "; more matches exist. Use --limit 0 for all results (current limit: "
TEXT_LIT lf_more_3,    ")\n"
ls_closed:      .asciz "closed"
ls_pinned:      .asciz "pinned"
ls_title:       .asciz "title"
ls_env_rustlog: .asciz "RUST_LOG="
ls_env_nocolor: .asciz "NO_COLOR="
ls_env_term:    .asciz "TERM="
ls_env_cols:    .asciz "COLUMNS="
ls_str_dumb:    .asciz "dumb"
ls_tmpdir:      .asciz "TMPDIR="
ls_tmp:         .asciz "/tmp"
ls_leftovers:
    .ascii SEP_S "beads.db-wal\0"
    .ascii SEP_S "beads.db-journal\0"
    .ascii SEP_S "beads.db-shm\0"
    .ascii SEP_S "beads.db-wal-cert\0"
    .ascii SEP_S "beads.db-wal-cert-head\0"
    .ascii SEP_S "beads.db-fsqlite-ns-gate\0"
    .ascii SEP_S "beads.db-fsqlite-ns-use\0"
    .ascii SEP_S ".br_recovery\0"
    .ascii SEP_S ".fsqlite-migration-state\0"
    .byte 0
ls_fld_status:  .asciz "status"
ls_fld_sort:    .asciz "sort"
ls_fld_query:   .asciz "query"
ls_fld_fields:  .asciz "fields"
TEXT_LIT ls_err_st1,   "unknown status '"
TEXT_LIT ls_err_st2,   "'. Built-in statuses: open, in_progress, blocked, deferred, draft, closed, tombstone, pinned. Custom statuses must be declared in .beads/policy.yaml (workflow.statuses) or exist on at least one issue. Use --status all to include every status"
TEXT_LIT ls_err_sort1, "invalid sort field '"
TEXT_LIT ls_err_sq,    "'"
TEXT_LIT ls_err_qemp,  "search query cannot be empty"
TEXT_LIT ls_err_dt,    "datatype mismatch"
TEXT_LIT ls_err_fld1,  "unknown or empty issue field '"
TEXT_LIT ls_err_fld2,  "'; choose from: id,title,status,priority,issue_type,assignee,owner,created_at,updated_at,created_by,description,design,acceptance_criteria,prerequisites,notes,closed_at,close_reason,due_at,defer_until,estimated_minutes,external_ref,source_repo,source_repo_path,labels,dependency_count,dependent_count"

DATA
.purgem TAKES
.set ls_at, 0
.macro TAKES name, slot, value
    .quad ls_names + ls_at
    .long \value, \slot
    .set ls_at, ls_at + 32
.endm
.p2align 3
ls_options:
    NAMES
    .quad 0, 0

TEXT

.macro TELL label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

// ls_length(x0 = C string) -> x0. Changes x9 and x10.
ls_length:
    mov x9, x0
1:  ldrb w10, [x9], #1
    cbnz w10, 1b
    sub x0, x9, x0
    sub x0, x0, #1
    ret

// ls_is(x0, x1 = a text, x2 = C string) -> x0 = 1 if they are the same. Changes x2, x9 and x10.
ls_is:
1:  ldrb w9, [x2], #1
    cbz x1, 2f
    ldrb w10, [x0], #1
    sub x1, x1, #1
    cmp w9, w10
    b.ne 3f
    cbnz w9, 1b
3:  mov x0, #0
    ret
2:  cmp w9, #0
    cset x0, eq
    ret

// ls_is_one_of(x0, x1 = a text, x2 = STRs, x3 = how many) -> x0 = 1 if it is among them
ls_is_one_of:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x22, 3f
    ldp x1, x9, [x21], #16
    sub x22, x22, #1
    cmp x9, x20
    b.ne 1b
    mov x0, x19
    mov x2, x20
    bl SYM(k_equal)
    cbz x0, 1b
    mov x0, #1
    b 4f
3:  mov x0, #0
4:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_word(x0 = C string, x1 = STR *): the word in small letters. 0
ls_word:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    bl ls_length
    stp x19, x0, [x20]
    mov x0, x20
    mov x1, x20
    bl SYM(text_lower)
    mov x0, #0
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ls_has_rust_log(): 1 if RUST_LOG is set and non-empty
ls_has_rust_log:
    ENTER 16
    ADDR x0, ls_env_rustlog
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cmp w9, #0
    cset x0, ne
    LEAVE 16
1:  mov x0, #0
    LEAVE 16

// ls_parse_u8(x0 = C string) -> 0..255, or -1 (matches clap u8: optional '+' or "-0", digits)
ls_parse_u8:
    ldrb w9, [x0]
    cbz w9, 9f
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.ne 2f
    ldrb w10, [x0, #1]
    cmp w10, #'0'
    b.ne 9f
    ldrb w10, [x0, #2]
    cbnz w10, 9f
    mov x0, #0
    ret
1:  add x0, x0, #1
    ldrb w9, [x0]
    cbz w9, 9f
2:  mov x1, #0
    mov x2, #10
3:  ldrb w9, [x0], #1
    cbz w9, 4f
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    madd x1, x1, x2, x9
    cmp x1, #255
    b.hi 9f
    b 3b
4:  mov x0, x1
    ret
9:  mov x0, #-1
    ret

// ls_lower_copy(x0 = C string, x1 = STR *out, x2): the text in small letters. x2 = 0: only those of ASCII, as LIKE compares. 1: as Rust's
// to_lowercase does it, for `list`. 2: as the crate regex compares, for `search`
ls_lower_copy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl ls_length
    mov x22, x0
    stp x19, x22, [x20]
    cbz x21, 1f
    mov x0, x20
    mov x1, x20
    cmp x21, #1
    b.ne 3f
    bl SYM(text_lower)
    b 8f
3:  bl SYM(text_fold)
    b 8f
1:  add x0, x22, #1
    bl SYM(arena_alloc)
    stp x0, x22, [x20]
    mov x9, #0
2:  cmp x9, x22
    b.hs 8f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #26
    add w12, w10, #32
    csel w10, w12, w10, lo
    strb w10, [x0, x9]
    add x9, x9, #1
    b 2b
8:  mov x0, #0
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

BSS_SYM(g_list_way, 8, 3)

#define LO_BIT(n) (1 << n)
#define LS_FILTERS (LO_BIT(LO_STATUS) | LO_BIT(LO_TYPE) | LO_BIT(LO_LABEL) | LO_BIT(LO_LABEL_ANY) | LO_BIT(LO_NOT_LABEL) | LO_BIT(LO_ID) | LO_BIT(LO_PRIORITY) | LO_BIT(LO_ASSIGNEE) | LO_BIT(LO_UNASSIGNED) | LO_BIT(LO_MIN) | LO_BIT(LO_MAX) | LO_BIT(LO_TITLE_CONTAINS) | LO_BIT(LO_DESC_CONTAINS) | LO_BIT(LO_NOTES_CONTAINS) | LO_BIT(LO_DEFERRED) | LO_BIT(LO_OVERDUE))

// ls_way(LS *, x22 = a bit for each option that is there): g_list_way. br's should_use_full_relation_scan and should_use_full_default_visible_structured_scan
ls_way:
    mov x10, #LW_KNOWN
    NUMBER w11, (LO_BIT(LO_LABEL) | LO_BIT(LO_LABEL_ANY))
    tst x22, x11
    b.eq 1f
    orr x10, x10, #LW_NAMES
    ldr x11, [x0, #(LS_LABELS + 8)]
    cmp x11, #1
    b.hi 11f
    tst x22, #LO_BIT(LO_LABEL_ANY)
    b.eq 1f
11:
    orr x10, x10, #LW_ANY
1:  NUMBER w11, (LO_BIT(LO_NOT_LABEL) | LO_BIT(LO_FIELDS))
    tst x22, x11
    b.eq 2f
    orr x10, x10, #LW_PART
2:  NUMBER w11, (LO_BIT(LO_LABEL) | LO_BIT(LO_LABEL_ANY) | LO_BIT(LO_ASSIGNEE))
    tst x22, x11
    b.eq 21f
    orr x10, x10, #LW_KEYED
21: tst x22, #LO_BIT(LO_ASSIGNEE)
    b.eq 211f
    orr x10, x10, #LW_OF
211: tst x22, #LO_BIT(LO_LIMIT)
    b.eq 22f
    orr x10, x10, #LW_LIMIT
22: NUMBER w11, LS_FILTERS
    tst x22, x11
    b.ne 4f
    ldp x9, x11, [x0, #LS_LIMIT]    // and LS_OFFSET
    cbnz x11, 4f
    cbz x9, 3f
    cmp x9, #96
    b.lo 4f
    NUMBER w11, (LO_BIT(LO_ALL) | LO_BIT(LO_SORT) | LO_BIT(LO_REVERSE))
    tst x22, x11
    b.ne 4f
3:  orr x10, x10, #LW_FULL
4:  ADDR x9, SYM(g_list_way)
    str x10, [x9]
    ret

// ls_read_options(LS *): 0 or NOT_MINE
// Defers validation of --status, --priority, --fields, --sort, --priority-min/max (>4), and --limit/--offset
// until after setup_open & issue_all so br's exact error precedence holds.
//   x19 LS  x20 options left  x21 the next  x22 which were there  x23 the slot  x24 its value  x25 flags
ls_read_options:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    mov w9, #0x1f
    str w9, [x19, #LS_PRIOS]
    mov w9, #-1
    str w9, [x19, #LS_PMIN_VAL]
    str w9, [x19, #LS_PMAX_VAL]
    mov x25, #0
    mov x22, #0
    ldr w20, [x19, #(LS_LINE + L_NOPTIONS)]
    cbz w20, 90f
    ldr x21, [x19, #(LS_LINE + L_OPTIONS)]
    mov x22, #0
    mov w0, #LO_LISTS               // room for all of them in each list
    mul w0, w0, w20
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    add x9, x19, #LS_LISTS
    mov x10, #LO_LISTS
1:  str x0, [x9], #16
    add x0, x0, x20, lsl #4
    subs x10, x10, #1
    b.ne 1b
    // Allocate raw pointer arrays for --status and --priority (each up to w20 entries)
    lsl x0, x20, #4
    bl SYM(arena_alloc)
    str x0, [x19, #LS_RAW_STATES]
    add x0, x0, x20, lsl #3
    str x0, [x19, #LS_RAW_PRIOS]
2:  ldp x23, x24, [x21], #16
    mov x9, #1
    lsl x9, x9, x23
    tst x22, x9
    orr x22, x22, x9
    cset w10, ne                    // it was there before
    cmp x23, #LO_PRIORITY
    b.hi 10f
    b.eq 20f
    cbz x23, 55f                    // LO_STATUS: store raw pointer for post-setup validation
    // One more for a list (LO_TYPE, LO_LABEL, LO_LABEL_ANY, LO_NOT_LABEL, LO_ID)
    add x9, x19, #LS_LISTS
    add x9, x9, x23, lsl #4
    ldp x10, x11, [x9]
    add x12, x11, #1
    str x12, [x9, #8]
    add x1, x10, x11, lsl #4
    cmp x23, #LO_TYPE
    b.ls 5f
    cmp x23, #LO_ID
    b.ne 4f
    orr x25, x25, #LF_CLIENT
4:  str x24, [x1]
    mov x0, x24
    mov x23, x1
    bl ls_length
    str x0, [x23, #8]
    b 80f
5:  mov x0, x24
    mov x24, x1
    bl ls_word
    cbnz x0, 99f
    b 80f
55: ldp x9, x10, [x19, #LS_RAW_STATES]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x19, #(LS_RAW_STATES + 8)]
    b 80f
10: cbnz w10, 99f                   // twice is an error
    cmp x23, #LO_ASSIGNEE
    b.eq 11f
    cmp x23, #LO_UNASSIGNED
    b.eq 12f
    cmp x23, #LO_ALL
    b.eq 13f
    cmp x23, #LO_LIMIT
    b.eq 14f
    cmp x23, #LO_OFFSET
    b.eq 15f
    cmp x23, #LO_SORT
    b.eq 16f
    cmp x23, #LO_REVERSE
    b.eq 17f
    cmp x23, #LO_MIN
    b.eq 18f
    cmp x23, #LO_MAX
    b.eq 19f
    cmp x23, #LO_FORMAT
    b.eq 80f                        // settled by line_read/format_flags
    cmp x23, #LO_STATS
    b.eq 80f                        // settled by toon_finish
    cmp x23, #LO_TITLE_CONTAINS
    b.eq 21f
    cmp x23, #LO_DESC_CONTAINS
    b.eq 22f
    cmp x23, #LO_NOTES_CONTAINS
    b.eq 23f
    cmp x23, #LO_DEFERRED
    b.eq 24f
    cmp x23, #LO_OVERDUE
    b.eq 25f
    cmp x23, #LO_LONG
    b.eq 26f
    cmp x23, #LO_PRETTY
    b.eq 27f
    cmp x23, #LO_TREE
    b.eq 28f
    cmp x23, #LO_WRAP
    b.eq 29f
    cmp x23, #LO_FIELDS
    b.eq 30f
    b 99f
11: mov x0, x24                     // LO_ASSIGNEE (empty "" allowed: p != 0, n == 0)
    bl ls_length
    stp x24, x0, [x19, #LS_ASSIGNEE]
    b 80f
12: orr x25, x25, #LF_UNASSIGNED
    b 80f
13: orr x25, x25, #LF_ALL
    b 80f
14: add x1, x19, #LS_LIMIT
    b 151f
15: add x1, x19, #LS_OFFSET
151:
    mov x0, x24
    bl SYM(natural_read)
    cbnz x0, 99f                    // non-u64 -> clap exit 2 (NOT_MINE)
    b 80f
16: str x24, [x19, #LS_RAW_SORT]    // validated post-setup
    b 80f
17: orr x25, x25, #LF_REVERSE
    b 80f
18: mov x0, x24
    bl ls_parse_u8
    tbnz x0, #63, 99f
    str w0, [x19, #LS_PMIN_VAL]
    orr x25, x25, #LF_CLIENT
    b 80f
19: mov x0, x24
    bl ls_parse_u8
    tbnz x0, #63, 99f
    str w0, [x19, #LS_PMAX_VAL]
    orr x25, x25, #LF_CLIENT
    b 80f
20: ldp x9, x10, [x19, #LS_RAW_PRIOS]
    str x24, [x9, x10, lsl #3]
    add x10, x10, #1
    str x10, [x19, #(LS_RAW_PRIOS + 8)]
    b 80f
21: mov x0, x24                     // LO_TITLE_CONTAINS (ASCII lowercase, does NOT set LF_CLIENT)
    add x1, x19, #LS_TITLE_CONTAINS
    mov x2, #0
    bl ls_lower_copy
    cbnz x0, 99f
    b 80f
22: mov x0, x24                     // LO_DESC_CONTAINS (sets LF_CLIENT)
    add x1, x19, #LS_DESC_CONTAINS
    ldr w2, [x19, #LS_IS_SEARCH]
    add x2, x2, #1
    bl ls_lower_copy
    cbnz x0, 99f
    orr x25, x25, #LF_CLIENT
    b 80f
23: mov x0, x24                     // LO_NOTES_CONTAINS (sets LF_CLIENT)
    add x1, x19, #LS_NOTES_CONTAINS
    ldr w2, [x19, #LS_IS_SEARCH]
    add x2, x2, #1
    bl ls_lower_copy
    cbnz x0, 99f
    orr x25, x25, #LF_CLIENT
    b 80f
24: orr x25, x25, #LF_CLIENT
    orr x25, x25, #LF_INC_DEFERRED
    b 80f
25: orr x25, x25, #LF_CLIENT
    orr x25, x25, #LF_OVERDUE
    b 80f
26: orr x25, x25, #LF_LONG
    b 80f
27: orr x25, x25, #LF_PRETTY
    b 80f
28: orr x25, x25, #LF_TREE
    b 80f
29: orr x25, x25, #LF_WRAP
    b 80f
30: mov x0, x24                     // LO_FIELDS: raw STR, validated post-setup
    bl ls_length
    add x9, x19, #LS_FIELDS
    stp x24, x0, [x9]
80: subs w20, w20, #1
    b.ne 2b
90: str w25, [x19, #LS_FLAGS]
    mov x0, x19
    bl ls_way
    mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ---- Post-setup filter validators matching br's exact check order (sifting.rt)

// ls_trim_ascii(x0 = p, x1 = n, x2 = STR *out) -> 0 ok, NOT_MINE if invalid UTF-8
// Trims ASCII and Unicode whitespace from both ends (beads_rattle::tasks::trimmed).
ls_trim_ascii:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // out
    cbz x20, 5f
    bl SYM(k_utf8)
    cbz x0, 9f
    add x20, x19, x20               // end
    mov x0, x19
    mov x1, x20
    bl SYM(skip_white)
    mov x19, x0
1:  sub x9, x20, x19
    cbz x9, 4f
    mov x22, #1
2:  sub x9, x20, x19
    cmp x22, x9
    b.hi 4f
    sub x0, x20, x22
    mov x1, x20
    bl SYM(white)
    cmp x0, x22
    b.eq 3f
    add x22, x22, #1
    cmp x22, #3
    b.ls 2b
    b 4f
3:  sub x20, x20, x22
    b 1b
4:  sub x20, x20, x19
5:  stp x19, x20, [x21]
    mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_parse_i32(x0 = p, x1 = n, x2 = int64_t *out) -> 1 if valid Rust i32, else 0
ls_parse_i32:
    cbz x1, 9f
    mov x3, #0                      // neg
    ldrb w9, [x0]
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.ne 2f
    mov x3, #1
1:  add x0, x0, #1
    sub x1, x1, #1
    cbz x1, 9f
2:  mov x4, #0                      // acc (u64)
    mov x5, #10
    mov x6, #0x80000000             // 2^31
3:  cbz x1, 4f
    ldrb w9, [x0], #1
    sub x1, x1, #1
    sub w9, w9, #'0'
    cmp w9, #9
    b.hi 9f
    madd x4, x4, x5, x9
    cmp x4, x6
    b.hi 9f
    b 3b
4:  cbz x3, 5f
    neg x4, x4
    str x4, [x2]
    mov x0, #1
    ret
5:  cmp x4, x6
    b.hs 9f                         // positive must be <= 0x7fffffff
    str x4, [x2]
    mov x0, #1
    ret
9:  mov x0, #0
    ret

// ls_i64_dec(x0 = val, x1 = STR *out): formats signed i64 into arena
ls_i64_dec:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov x0, #32
    bl SYM(arena_alloc)
    add x9, sp, #63
    mov x10, x9
    mov x11, #0
    cmp x19, #0
    b.ge 1f
    mov x11, #1
    neg x19, x19
1:  mov x12, #10
2:  udiv x13, x19, x12
    msub x14, x13, x12, x19
    add w14, w14, #'0'
    sub x10, x10, #1
    strb w14, [x10]
    mov x19, x13
    cbnz x19, 2b
    cbz x11, 3f
    mov w14, #'-'
    sub x10, x10, #1
    strb w14, [x10]
3:  sub x12, x9, x10
    stp x0, x12, [x20]
    mov x13, #0
4:  cmp x13, x12
    b.hs 5f
    ldrb w14, [x10, x13]
    strb w14, [x0, x13]
    add x13, x13, #1
    b 4b
5:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_parse_prio_one(x0 = p, x1 = n, x2 = uint32_t *prio_out):
// Exact lib.rt::parse_priority_str_or_err. Returns 0 = ok, NOT_MINE, or exit status (4) after emitting INVALID_PRIORITY.
ls_parse_prio_one:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x2                     // prio_out
    add x2, sp, #48                 // trimmed STR
    bl ls_trim_ascii
    cbnz x0, 95f
    add x0, sp, #48
    add x1, sp, #48
    bl SYM(text_upper)
    ldp x19, x20, [sp, #48]
    cbz x20, 3f
    ldrb w9, [x19]
    cmp w9, #'P'
    b.ne 3f
    add x19, x19, #1
    sub x20, x20, #1
3:  mov x0, x19
    mov x1, x20
    add x2, sp, #64                 // int64_t val
    bl ls_parse_i32
    cbz x0, 6f
    ldr x9, [sp, #64]
    cmp x9, #0
    b.lt 5f
    cmp x9, #4
    b.gt 5f
    str w9, [x21]
    mov x0, #0
    b 99f
5:  mov x0, x9
    add x1, sp, #48
    bl ls_i64_dec
    ldp x0, x1, [sp, #48]
    bl SYM(error_invalid_priority)
    b 99f
6:  mov x0, x19
    mov x1, x20
    bl SYM(error_invalid_priority)
    b 99f
95: mov x0, #NOT_MINE
99: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_validate_prios(LS *): returns 0 ok, NOT_MINE, or exit status (>0) after emitting INVALID_PRIORITY.
ls_validate_prios:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #LS_RAW_PRIOS]
    add x2, sp, #24
    bl SYM(priority_filter)
    cbnz x0, 1f
    ldr w9, [sp, #24]
    cbz w9, 1f                      // nothing asked for: they stay as they are, all of them
    str w9, [x19, #LS_PRIOS]
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t priority_filter(const char *const *values, uint64_t count, uint32_t *bits): what --priority asks for, as "1", "P2", "0-2" or "1,3", a
// bit for each. No bit if nothing is asked for. 0, a status after the message, or NOT_MINE
FN(priority_filter)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x20, x0
    mov x21, x1
    mov x19, x2
    mov w22, #0                     // bits
1:  cbz x21, 80f
    ldr x24, [x20], #8              // raw C string
    sub x21, x21, #1
    mov x0, x24
    bl ls_length
    add x25, x24, x0                // raw_end
2:  // Split by ','
    mov x26, x24
3:  cmp x26, x25
    b.hs 4f
    ldrb w9, [x26]
    cmp w9, #','
    b.eq 4f
    add x26, x26, #1
    b 3b
4:  // part = [x24 .. x26)
    mov x0, x24
    sub x1, x26, x24
    add x2, sp, #80                 // STR tok
    bl ls_trim_ascii
    cbnz x0, 95f
    ldp x9, x10, [sp, #80]
    cbz x10, 70f                    // empty token -> skip
    // Check for '-' with non-empty trimmed left and right
    mov x11, #0
5:  cmp x11, x10
    b.hs 20f
    ldrb w12, [x9, x11]
    cmp w12, #'-'
    b.eq 6f
    add x11, x11, #1
    b 5b
6:  // Found '-' at x11: check left [0..x11) and right [x11+1..x10)
    mov x0, x9
    mov x1, x11
    add x2, sp, #96                 // lo_trim
    str x11, [sp, #120]
    bl ls_trim_ascii
    cbnz x0, 95f
    ldr x11, [sp, #120]
    ldp x9, x10, [sp, #80]
    add x0, x9, x11
    add x0, x0, #1
    sub x1, x10, x11
    sub x1, x1, #1
    add x2, sp, #112                // hi_trim (wait: 112..127 overlaps 120! Don't need 120 anymore!)
    bl ls_trim_ascii
    cbnz x0, 95f
    ldr x9, [sp, #104]              // lo_trim.n
    cbz x9, 20f
    ldr x9, [sp, #120]              // hi_trim.n
    cbz x9, 20f
    // Range lo-hi
    ldp x0, x1, [sp, #96]
    add x2, sp, #96                 // reuse sp+96 for u32 lo
    bl ls_parse_prio_one
    cbnz x0, 99f
    ldp x0, x1, [sp, #112]
    add x2, sp, #100                // u32 hi
    bl ls_parse_prio_one
    cbnz x0, 99f
    ldr w9, [sp, #96]               // lo
    ldr w10, [sp, #100]             // hi
    cmp w10, w9
    b.ge 10f
    ldp x0, x1, [sp, #80]           // tok
    bl SYM(error_invalid_priority)
    b 99f
10: mov w11, #1
    lsl w11, w11, w9
    orr w22, w22, w11
    add w9, w9, #1
    cmp w9, w10
    b.le 10b
    b 70f
20: // Single priority
    ldp x0, x1, [sp, #80]
    add x2, sp, #96
    bl ls_parse_prio_one
    cbnz x0, 99f
    ldr w9, [sp, #96]
    mov w10, #1
    lsl w10, w10, w9
    orr w22, w22, w10
70: cmp x26, x25
    b.hs 1b
    add x24, x26, #1
    b 2b
80: str w22, [x19]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(priority_filter)

// ls_validate_states(LS *): exact asking.rt::validate_status_filter_err + builds LS_STATES.
// Returns 0 ok, NOT_MINE, or exit status (4) after emitting VALIDATION_FAILED.
ls_validate_states:
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldp x20, x21, [x19, #LS_RAW_STATES]
    cbz x21, 90f
    // Pass 1: check if any raw status (trimmed, ASCII-lowercased) == "all"
    mov x22, #0
1:  cmp x22, x21
    b.hs 10f
    ldr x23, [x20, x22, lsl #3]
    mov x0, x23
    bl ls_length
    mov x1, x0
    mov x0, x23
    add x2, sp, #80
    bl ls_trim_ascii
    cbnz x0, 95f
    ldp x9, x10, [sp, #80]
    cmp x10, #3
    b.ne 2f
    ldrb w11, [x9]
    orr w11, w11, #32
    cmp w11, #'a'
    b.ne 2f
    ldrb w11, [x9, #1]
    orr w11, w11, #32
    cmp w11, #'l'
    b.ne 2f
    ldrb w11, [x9, #2]
    orr w11, w11, #32
    cmp w11, #'l'
    b.ne 2f
    // Found "all"!
    ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_ASKS_ALL
    str w9, [x19, #LS_FLAGS]
    mov x9, #1
    str x9, [x19, #(LS_STATES + 8)]
    bl ls_asks_deferred
    b 90f
2:  add x22, x22, #1
    b 1b

10: // Pass 2: validate each status (ASCII-lowercased, NOT trimmed!) against built-ins & issue set
    mov x22, #0
11: cmp x22, x21
    b.hs 90f
    ldr x23, [x20, x22, lsl #3]     // raw C string
    mov x0, x23
    bl ls_length
    stp x23, x0, [sp, #80]
    add x0, sp, #80
    add x1, sp, #80
    bl SYM(text_lower)
    ldp x25, x24, [sp, #80]
    // Check built-in statuses (ls_states..ls_states_end + "inprogress")
    ADDR x26, ls_states
14: ADDR x9, ls_states_end
    cmp x26, x9
    b.hs 15f
    mov x0, x25
    mov x1, x24
    mov x2, x26
    bl ls_is
    cbnz x0, 30f
    add x26, x26, #16
    b 14b
15: mov x0, x25
    mov x1, x24
    ADDR x2, ls_inprogress
    bl ls_is
    cbz x0, 16f
    ADDR x25, ls_in_progress
    mov x24, #11
    b 30f
16: // Check against every non-wisp issue's status in LS_SET (case-insensitive ASCII)
    ldp x26, x9, [x19, #(LS_SET + S_ISSUES)]
    str x9, [sp, #80]
17: ldr x9, [sp, #80]
    cbz x9, 20f
    sub x9, x9, #1
    str x9, [sp, #80]
    ldp x0, x1, [x26, #I_STATUS]
    stp x0, x1, [sp, #96]
    bl SYM(k_ascii)
    ldr x11, [sp, #104]
    cmp x0, x11
    b.eq 171f
    add x0, sp, #96
    add x1, sp, #96
    bl SYM(text_lower)
171: ldp x10, x11, [sp, #96]
    cmp x11, x24
    b.ne 19f
    mov x12, #0
18: cmp x12, x11
    b.hs 30f                        // matched!
    ldrb w13, [x10, x12]
    sub w14, w13, #'A'
    cmp w14, #25
    b.hi 185f
    add w13, w13, #32
185:
    ldrb w14, [x25, x12]
    cmp w13, w14
    b.ne 19f
    add x12, x12, #1
    b 18b
19: add x26, x26, #ISSUE_SIZE
    b 17b

20: // No issue has it. The policy may
    add x0, x19, #LS_SETUP
    add x1, sp, #112
    bl SYM(policy_load_quiet)       // setup_open has read it once and said what was to be said
    cbnz x0, 95f
    ldr x0, [sp, #112]
    mov x1, x25
    mov x2, x24
    bl SYM(policy_status_declared)
    cbz x0, 50f                     // unknown status!

30: // Valid status (x25, x24): check if "deferred", append to LS_STATES
    mov x0, x25
    mov x1, x24
    ADDR x2, ls_deferred
    bl ls_is
    cbz x0, 31f
    ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_DEFERRED
    str w9, [x19, #LS_FLAGS]
31: ldp x9, x10, [x19, #LS_STATES]
    add x11, x9, x10, lsl #4
    stp x25, x24, [x11]
    add x10, x10, #1
    str x10, [x19, #(LS_STATES + 8)]
    add x22, x22, #1
    b 11b

50: // Unknown status: build reason in arena and call error_validation("status", reason)
    mov x9, #ls_err_st1_len
    mov x10, #ls_err_st2_len
    add x9, x9, x10
    add x26, x24, x9
    mov x0, x26
    bl SYM(arena_alloc)
    mov x23, x0
    ADDR x9, ls_err_st1
    mov x16, #ls_err_st1_len
    mov x10, #0
51: cmp x10, x16
    b.hs 52f
    ldrb w11, [x9, x10]
    strb w11, [x23, x10]
    add x10, x10, #1
    b 51b
52: add x12, x23, x16
    mov x10, #0
53: cmp x10, x24
    b.hs 54f
    ldrb w11, [x25, x10]
    strb w11, [x12, x10]
    add x10, x10, #1
    b 53b
54: add x12, x12, x24
    ADDR x9, ls_err_st2
    mov x16, #ls_err_st2_len
    mov x10, #0
55: cmp x10, x16
    b.hs 56f
    ldrb w11, [x9, x10]
    strb w11, [x12, x10]
    add x10, x10, #1
    b 55b
56: ADDR x0, ls_fld_status
    mov x1, x23
    mov x2, x26
    bl SYM(error_validation)
    b 99f

90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret

// ls_field_code(x0 = p, x1 = n) -> x0 = 1..26 (S23.6), or 0 if unknown
ls_field_code:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    cbz x20, 8f
    ADDR x21, ls_field_names
    mov x22, #1
1:  cmp x22, #26
    b.hi 8f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl ls_is
    cbnz x0, 7f
    add x21, x21, #32
    add x22, x22, #1
    b 1b
7:  mov x0, x22
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_validate_fields_json(LS *): validates LS_FIELDS for JSON/TOON (asking.rt::validate_fields_err)
// and populates LS_FIELD_CODES (deduped). Returns 0, NOT_MINE, or exit status (4).
ls_validate_fields_json:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0
    add x9, x19, #LS_FIELDS
    ldp x20, x21, [x9]
    cbz x20, 90f
    mov x0, #32
    bl SYM(arena_alloc)
    mov x22, x0                     // codes buf
    mov x23, #0                     // count
    mov w24, #0                     // seen bitmask
    mov x25, x20                    // cur
    add x26, x20, x21               // end
1:  mov x27, x25
2:  cmp x27, x26
    b.hs 3f
    ldrb w9, [x27]
    cmp w9, #','
    b.eq 3f
    add x27, x27, #1
    b 2b
3:  mov x0, x25
    sub x1, x27, x25
    add x2, sp, #96                 // trimmed STR
    bl ls_trim_ascii
    cbnz x0, 95f
    ldp x0, x1, [sp, #96]
    bl ls_field_code
    cbz x0, 50f
    mov w28, w0
    mov w9, #1
    lsl w9, w9, w28
    tst w24, w9
    b.ne 4f
    orr w24, w24, w9
    strb w28, [x22, x23]
    add x23, x23, #1
4:  cmp x27, x26
    b.hs 80f
    add x25, x27, #1
    b 1b
50: // Unknown or empty field -> VALIDATION_FAILED("fields", ls_err_fld1 + tok + ls_err_fld2)
    ldp x25, x26, [sp, #96]         // tok.p, tok.n
    mov x9, #ls_err_fld1_len
    mov x10, #ls_err_fld2_len
    add x9, x9, x10
    add x27, x26, x9                // total reason len
    mov x0, x27
    bl SYM(arena_alloc)
    mov x28, x0
    ADDR x9, ls_err_fld1
    mov x16, #ls_err_fld1_len
    mov x10, #0
51: cmp x10, x16
    b.hs 52f
    ldrb w11, [x9, x10]
    strb w11, [x28, x10]
    add x10, x10, #1
    b 51b
52: add x12, x28, x16
    mov x10, #0
53: cmp x10, x26
    b.hs 54f
    ldrb w11, [x25, x10]
    strb w11, [x12, x10]
    add x10, x10, #1
    b 53b
54: add x12, x12, x26
    ADDR x9, ls_err_fld2
    mov x16, #ls_err_fld2_len
    mov x10, #0
55: cmp x10, x16
    b.hs 56f
    ldrb w11, [x9, x10]
    strb w11, [x12, x10]
    add x10, x10, #1
    b 55b
56: ADDR x0, ls_fld_fields
    mov x1, x28
    mov x2, x27
    bl SYM(error_validation)
    b 99f
80: add x9, x19, #LS_FIELD_CODES
    stp x22, x23, [x9]
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ls_parse_fields_csv(LS *): builds LS_FIELD_CODES for CSV (saidlist.rt::csv_fields). Returns 0 or NOT_MINE.
ls_parse_fields_csv:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    add x9, x19, #LS_FIELDS
    ldp x20, x21, [x9]
    cbz x20, 85f
    cbz x21, 85f
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0
    mov x23, #0
    mov x25, x20
    add x26, x20, x21
1:  mov x27, x25
2:  cmp x27, x26
    b.hs 3f
    ldrb w9, [x27]
    cmp w9, #','
    b.eq 3f
    add x27, x27, #1
    b 2b
3:  mov x0, x25
    sub x1, x27, x25
    add x2, sp, #96
    bl ls_trim_ascii
    cbnz x0, 95f
    ldp x0, x1, [sp, #96]
    bl ls_field_code
    cbz x0, 4f
    // 15 valid CSV fields mask: 0x002d8bfe
    mov w10, #0x2d
    lsl w10, w10, #16
    mov w11, #0x8bfe
    orr w10, w10, w11
    lsr w10, w10, w0
    tbz w10, #0, 4f
    strb w0, [x22, x23]
    add x23, x23, #1
4:  cmp x27, x26
    b.hs 80f
    add x25, x27, #1
    b 1b
80: add x9, x19, #LS_FIELD_CODES
    stp x22, x23, [x9]
    mov x0, #0
    b 99f
85: ADDR x9, ls_csv_defaults
    mov x10, #8
    add x11, x19, #LS_FIELD_CODES
    stp x9, x10, [x11]
    mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ls_asks_deferred(x19 = LS *): LF_DEFERRED if one --status is `deferred`, beside `all`
ls_asks_deferred:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x20, x21, [sp, #16]
    str x22, [sp, #32]
    ldp x20, x21, [x19, #LS_RAW_STATES]
1:  cbz x21, 3f
    ldr x22, [x20], #8
    sub x21, x21, #1
    ADDR x9, ls_word_deferred
2:  ldrb w10, [x22], #1
    ldrb w11, [x9], #1
    sub w12, w10, #'A'
    add w13, w10, #32
    cmp w12, #26
    csel w10, w13, w10, lo
    cmp w10, w11
    b.ne 1b
    cbnz w10, 2b
    ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_DEFERRED
    str w9, [x19, #LS_FLAGS]
3:  ldr x22, [sp, #32]
    ldp x20, x21, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_parse_states_search(LS *): parses --status for `search` (no unknown-status rejection; sets LF_ASKS_ALL, LF_DEFERRED, LF_ANY_TERMINAL).
// Returns 0 or NOT_MINE.
ls_parse_states_search:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    ldp x20, x21, [x19, #LS_RAW_STATES]
    cbz x21, 90f
    // Pass 1: check trimmed ASCII-lowercased == "all"
    mov x22, #0
1:  cmp x22, x21
    b.hs 10f
    ldr x23, [x20, x22, lsl #3]
    mov x0, x23
    bl ls_length
    mov x1, x0
    mov x0, x23
    add x2, sp, #80
    bl ls_trim_ascii
    cbnz x0, 95f
    ldp x9, x10, [sp, #80]
    cmp x10, #3
    b.ne 2f
    ldrb w11, [x9]
    orr w11, w11, #32
    cmp w11, #'a'
    b.ne 2f
    ldrb w11, [x9, #1]
    orr w11, w11, #32
    cmp w11, #'l'
    b.ne 2f
    ldrb w11, [x9, #2]
    orr w11, w11, #32
    cmp w11, #'l'
    b.ne 2f
    ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_ASKS_ALL
    str w9, [x19, #LS_FLAGS]
    mov x9, #1
    str x9, [x19, #(LS_STATES + 8)]
    bl ls_asks_deferred
    b 90f
2:  add x22, x22, #1
    b 1b
10: // Pass 2: each status in small letters, normalize "inprogress", record deferred/terminal flags
    mov x22, #0
11: cmp x22, x21
    b.hs 90f
    ldr x23, [x20, x22, lsl #3]
    mov x0, x23
    bl ls_length
    stp x23, x0, [sp, #80]
    add x0, sp, #80
    add x1, sp, #80
    bl SYM(text_lower)
    ldp x25, x24, [sp, #80]
    mov x0, x25
    mov x1, x24
    ADDR x2, ls_inprogress
    bl ls_is
    cbz x0, 14f
    ADDR x25, ls_in_progress
    mov x24, #11
14: mov x0, x25
    mov x1, x24
    ADDR x2, ls_deferred
    bl ls_is
    cbz x0, 15f
    ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_DEFERRED
    str w9, [x19, #LS_FLAGS]
15: mov x0, x25
    mov x1, x24
    ADDR x2, ls_closed
    bl ls_is
    cbnz x0, 16f
    mov x0, x25
    mov x1, x24
    ADDR x2, ls_tombstone
    bl ls_is
    cbz x0, 17f
16: ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_ANY_TERMINAL
    str w9, [x19, #LS_FLAGS]
17: ldp x9, x10, [x19, #LS_STATES]
    add x11, x9, x10, lsl #4
    stp x25, x24, [x11]
    add x10, x10, #1
    str x10, [x19, #(LS_STATES + 8)]
    add x22, x22, #1
    b 11b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ls_validate_sort(LS *): validates LS_RAW_SORT and sets LF_CREATED/LF_UPDATED/LF_TITLE. Returns 0 or exit status (4).
ls_validate_sort:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ldr x20, [x19, #LS_RAW_SORT]
    cbz x20, 90f
    mov x0, x20
    bl ls_length
    mov x21, x0
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_priority
    bl ls_is
    cbnz x0, 90f
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_created
    bl ls_is
    cbnz x0, 21f
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_created_at
    bl ls_is
    cbnz x0, 21f
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_updated
    bl ls_is
    cbnz x0, 22f
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_updated_at
    bl ls_is
    cbnz x0, 22f
    mov x0, x20
    mov x1, x21
    ADDR x2, ls_title
    bl ls_is
    cbnz x0, 23f
    // Invalid sort field -> VALIDATION_FAILED: sort: invalid sort field '<sk>'
    mov x16, #ls_err_sort1_len
    add x22, x21, x16
    add x22, x22, #1
    mov x0, x22
    bl SYM(arena_alloc)
    mov x9, x0
    ADDR x10, ls_err_sort1
    mov x16, #ls_err_sort1_len
    mov x11, #0
24: cmp x11, x16
    b.hs 25f
    ldrb w12, [x10, x11]
    strb w12, [x9, x11]
    add x11, x11, #1
    b 24b
25: add x13, x9, x16
    mov x11, #0
26: cmp x11, x21
    b.hs 27f
    ldrb w12, [x20, x11]
    strb w12, [x13, x11]
    add x11, x11, #1
    b 26b
27: mov w12, #'\''
    strb w12, [x13, x21]
    ADDR x0, ls_fld_sort
    mov x1, x9
    mov x2, x22
    bl SYM(error_validation)
    b 99f
21: ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_CREATED
    str w9, [x19, #LS_FLAGS]
    b 90f
22: ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_UPDATED
    str w9, [x19, #LS_FLAGS]
    b 90f
23: ldr w9, [x19, #LS_FLAGS]
    orr w9, w9, #LF_TITLE
    str w9, [x19, #LS_FLAGS]
90: mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_validate_prio_bounds(LS *): priority-min/max bounds (> 4 -> INVALID_PRIORITY; else intersect LS_PRIOS).
ls_validate_prio_bounds:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w20, [x19, #LS_PMIN_VAL]
    cmn w20, #1
    b.eq 40f
    cmp w20, #4
    b.ls 36f
    mov w0, w20
    add x1, sp, #32
    bl ls_i64_dec
    ldp x0, x1, [sp, #32]
    bl SYM(error_invalid_priority)
    b 99f
36: mov w9, #1
    lsl w9, w9, w20
    sub w9, w9, #1
    mvn w9, w9
    ldr w10, [x19, #LS_PRIOS]
    and w10, w10, w9
    str w10, [x19, #LS_PRIOS]
40: ldr w20, [x19, #LS_PMAX_VAL]
    cmn w20, #1
    b.eq 90f
    cmp w20, #4
    b.ls 41f
    mov w0, w20
    add x1, sp, #32
    bl ls_i64_dec
    ldp x0, x1, [sp, #32]
    bl SYM(error_invalid_priority)
    b 99f
41: mov w9, #1
    lsl w9, w9, w20
    sub w10, w9, #1
    orr w9, w9, w10
    ldr w10, [x19, #LS_PRIOS]
    and w10, w10, w9
    str w10, [x19, #LS_PRIOS]
90: mov x0, #0
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_validate_filters(LS *): runs exact br error check order for `list` (LS_IS_SEARCH==0) or `search` (LS_IS_SEARCH==1).
// Returns 0 ok, NOT_MINE, or exit status (>0) after emitting the error.
ls_validate_filters:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]       // x20 = CTX_FLAGS
    ldr w9, [x19, #LS_IS_SEARCH]
    cbnz w9, 50f
    // ---- LIST validation order: prios -> states -> fields(if json) -> sort -> limit/offset -> prio bounds
    mov x0, x19
    bl ls_validate_prios
    cbnz x0, 99f
    mov x0, x19
    bl ls_validate_states
    cbnz x0, 99f
    tst x20, #F_JSON
    b.eq 10f
    mov x0, x19
    bl ls_validate_fields_json
    cbnz x0, 99f
10: mov x0, x19
    bl ls_validate_sort
    cbnz x0, 99f
    // Limit / Offset SQLite i64 overflow check (matches sifting.rt & filters.rt)
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_CLIENT
    b.ne 35f
    tst x20, #F_JSON
    b.eq 31f
    // Structured (JSON/TOON): is_default_visible_structured_scan allows any limit >= 96 with offset == 0
    mov x0, x19
    bl ls_only_shown
    cbz x0, 305f                    // a filter
    ldr x9, [x19, #LS_FIELDS]
    cbnz x9, 304f
    cmp x0, #1
    b.ne 304f                       // one label
    ldr x10, [x19, #LS_OFFSET]
    cbnz x10, 305f
    ldr x11, [x19, #LS_LIMIT]
    cmp x11, #96
    b.hs 35f
    b 305f
304: mov x0, x19
    bl ls_too_much_room
    cbnz x0, 99f
305: // Non-default structured: fails iff limit >= 2^63 || offset >= 2^63
    ldr x10, [x19, #LS_LIMIT]
    tbnz x10, #63, 32f
    ldr x10, [x19, #LS_OFFSET]
    tbnz x10, #63, 32f
    b 35f
31: // Text / CSV: `list` asks for one more than the limit, and the largest one of all becomes 0, no limit
    ldr w9, [x19, #LS_IS_SEARCH]
    cbnz w9, 312f
    ldr x10, [x19, #LS_LIMIT]
    cmn x10, #1
    b.ne 311f
    str xzr, [x19, #LS_LIMIT]
    b 312f
311: mov x0, x19
    bl ls_only_shown
    cbz x0, 312f
    mov x0, x19
    bl ls_too_much_room
    cbnz x0, 99f
312: // fails iff limit >= 2^63 - 1 || offset >= 2^63
    ldr x10, [x19, #LS_LIMIT]
    mov x11, #0x7fffffffffffffff
    cmp x10, x11
    b.hs 32f
    ldr x10, [x19, #LS_OFFSET]
    tbnz x10, #63, 32f
    b 35f
32: ADDR x0, ls_err_dt
    mov x1, #ls_err_dt_len
    bl SYM(error_database)
    b 99f
35: mov x0, x19
    bl ls_validate_prio_bounds
    b 99f

50: // ---- SEARCH validation order: states(no err) -> fields(if json) -> sort -> prios -> limit/offset -> prio bounds
    mov x0, x19
    bl ls_parse_states_search
    cbnz x0, 99f
    tst x20, #F_JSON
    b.eq 51f
    mov x0, x19
    bl ls_validate_fields_json
    cbnz x0, 99f
51: mov x0, x19
    bl ls_validate_sort
    cbnz x0, 99f
    mov x0, x19
    bl ls_validate_prios
    cbnz x0, 99f
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_CLIENT
    b.ne 35b
    tst w9, #LF_FOLDED
    b.ne 35b
    b 31b
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_folded_has(x0 = hay.p, x1 = hay.n, x2 = needle.p, x3 = needle.n, x4 = for_search) -> x0 = 1 or 0
// S23.3: x0, x1 the text, x2, x3 the part from ls_lower_copy, x4 = 1 for `search`. 1 if it is in there, else 0
ls_folded_has:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    bl SYM(k_ascii)
    cmp x0, x20
    b.eq 2f
    stp x19, x20, [sp, #64]
    add x0, sp, #64
    add x1, sp, #64
    cbnz x23, 1f
    bl SYM(text_lower)
    b 3f
1:  bl SYM(text_fold)
3:  ldp x19, x20, [sp, #64]
2:  mov x0, #1
    cbz x22, 4f                     // nothing is in everything
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl SYM(k_has)
4:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_matches_common(x0 = LS *, x1 = ISSUE *) -> x0 = 1 if matches common filters (sifting.rt::matches_common), 0 no, NOT_MINE
ls_matches_common:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    ldr w21, [x19, #LS_FLAGS]
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 9f
    ldr w9, [x20, #I_PRIORITY]
    ldr w10, [x19, #LS_PRIOS]
    lsr w10, w10, w9
    tbz w10, #0, 9f
    ldp x2, x3, [x19, #LS_KINDS]
    cbz x3, 5f
    ldp x0, x1, [x20, #I_TYPE]
    bl ls_is_one_of
    cbz x0, 9f
5:  tst w21, #LF_UNASSIGNED
    b.eq 51f
    ldr x9, [x20, #(I_ASSIGNEE + 8)]
    cbnz x9, 9f
51: ldp x9, x10, [x19, #LS_ASSIGNEE]
    cbz x9, 52f
    cbnz x10, 515f
    // --assignee "" matches only explicit Some("") (p != 0 && n == 0)
    ldp x11, x12, [x20, #I_ASSIGNEE]
    cbz x11, 9f
    cbnz x12, 9f
    b 52f
515:
    mov x0, x20
    mov x1, #I_ASSIGNEE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    add x2, x19, #LS_ASSIGNEE
    mov x3, #1
    bl ls_is_one_of
    cbz x0, 9f
52: ldp x2, x3, [x19, #LS_IDS]
    cbz x3, 6f
    ldp x0, x1, [x20, #I_ID]
    bl ls_is_one_of
    cbz x0, 9f
6:  ldp x22, x23, [x19, #LS_LABELS] // all of these
61: cbz x23, 62f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 9f
    b 61b
62: ldp x22, x23, [x19, #LS_ANY]    // one of these
    cbz x23, 64f
63: cbz x23, 9f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 63b
64: ldp x22, x23, [x19, #LS_NOT]    // and none of these
65: cbz x23, 66f
    ldp x0, x1, [x22], #16
    sub x23, x23, #1
    ldr x2, [x20, #I_LABELS]
    ldr w3, [x20, #I_NLABELS]
    bl ls_is_one_of
    cbz x0, 65b
    b 9f
66: // --title-contains (ASCII case-insensitive substring)
    ldp x9, x10, [x19, #LS_TITLE_CONTAINS]
    cbz x9, 67f
    cbz x10, 67f
    mov x0, x20
    mov x1, #I_TITLE
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x19, #LS_TITLE_CONTAINS]
    bl SYM(k_has)
    cbz x0, 9f
67: // --desc-contains (S23.3 folded substring)
    ldp x9, x10, [x19, #LS_DESC_CONTAINS]
    cbz x9, 68f
    cbz x10, 68f
    mov x0, x20
    mov x1, #I_DESCRIPTION
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    ldp x2, x3, [x19, #LS_DESC_CONTAINS]
    ldr w4, [x19, #LS_IS_SEARCH]
    bl ls_folded_has
    cbz x0, 9f
68: // --notes-contains (S23.3 folded substring)
    add x11, x19, #LS_NOTES_CONTAINS
    ldp x9, x10, [x11]
    cbz x9, 7f
    cbz x10, 7f
    mov x0, x20
    mov x1, #I_NOTES
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 8f
    ldp x0, x1, [sp, #64]
    add x11, x19, #LS_NOTES_CONTAINS
    ldp x2, x3, [x11]
    ldr w4, [x19, #LS_IS_SEARCH]
    bl ls_folded_has
    cbz x0, 9f
7:  mov x0, #1
    b 10f
8:  mov x0, #NOT_MINE
    b 10f
9:  mov x0, #0
10: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_is_shown(x0 = LS *, x1 = ISSUE *) -> x0 = 1 if it is asked for, 0 no, NOT_MINE
ls_is_shown:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldr w21, [x19, #LS_FLAGS]
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 9f
    // The status (S23.1 has_sift_state)
    ldr x10, [x19, #(LS_STATES + 8)]
    cbz x10, 1f
    tst w21, #LF_ASKS_ALL
    b.ne 2f
    ldp x0, x1, [x20, #I_STATUS]
    ldp x2, x3, [x19, #LS_STATES]
    bl ls_is_one_of
    cbz x0, 9f
    b 3f
1:  tst w21, #LF_ALL
    b.ne 2f
    tst w9, #IB_TERMINAL
    b.ne 9f
    b 3f
2:  tst w9, #IB_TERMINAL
    b.eq 3f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_tombstone
    bl ls_is
    cbnz x0, 9f
3:  // Client-filter deferred hiding: skip if !LF_CLIENT || LF_INC_DEFERRED || LF_ALL || LF_DEFERRED || (!LF_OVERDUE && states.len == 0)
    tst w21, #LF_CLIENT
    b.eq 4f
    mov w9, #(LF_ALL | LF_DEFERRED | LF_INC_DEFERRED)
    tst w21, w9
    b.ne 4f
    tst w21, #LF_OVERDUE
    b.ne 35f
    ldr x10, [x19, #(LS_RAW_STATES + 8)]
    cbz x10, 4f
35: ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_deferred
    bl ls_is
    cbnz x0, 9f
4:  mov x0, x19
    mov x1, x20
    bl ls_matches_common
    tbnz x0, #63, 8f
    cbz x0, 9f
    // --overdue: !is_terminal && due_at < now
    tst w21, #LF_OVERDUE
    b.eq 7f
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TERMINAL
    b.ne 9f
    ldp x0, x1, [x20, #I_DUE_AT]
    cbz x1, 9f
    add x2, sp, #48                 // DATE
    bl SYM(date_read)
    cbnz x0, 8f
    ADDR x9, SYM(g_ctx)
    ldr x10, [sp, #48]              // due.sec
    ldr x11, [x9, #CTX_NOW_SEC]
    cmp x10, x11
    b.lt 7f
    b.gt 9f
    ldr w10, [sp, #56]              // due.ns
    ldr x11, [x9, #CTX_NOW_NSEC]
    cmp w10, w11
    b.hs 9f
7:  mov x0, #1
    b 10f
8:  mov x0, #NOT_MINE
    b 10f
9:  mov x0, #0
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_title_less(x0 = KEY *a, x1 = KEY *b, x2 = STR *titles, x3 = ISSUE *issues, x4 = reverse) -> x0 = 1 if a < b else 0
// Compares sifting.rt title key: (lower(title) ++ [0] ++ id) or if reverse: (opposite(lower(title)) ++ [255] ++ id).
ls_title_less:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldr w19, [x0, #K_LOW]           // title slot A
    ldr w20, [x1, #K_LOW]           // title slot B
    ldr w21, [x0, #K_INDEX]         // issue idx A
    ldr w22, [x1, #K_INDEX]         // issue idx B
    add x9, x2, x19, lsl #4
    ldp x19, x23, [x9]              // titleA.p, titleA.n
    add x9, x2, x20, lsl #4
    ldp x20, x24, [x9]              // titleB.p, titleB.n
    mov x10, #ISSUE_SIZE
    madd x9, x21, x10, x3
    ldp x21, x25, [x9, #I_ID]       // idA.p, idA.n
    madd x9, x22, x10, x3
    ldp x22, x26, [x9, #I_ID]       // idB.p, idB.n
    // Stream lengths: lenA = titleA.n + 1 + idA.n, lenB = titleB.n + 1 + idB.n
    add x11, x23, x25
    add x11, x11, #1                // totalA
    add x12, x24, x26
    add x12, x12, #1                // totalB
    mov x13, #0                     // pos
1:  cmp x13, x11
    b.hs 6f
    cmp x13, x12
    b.hs 7f
    // Byte A at pos x13 -> w14
    cmp x13, x23
    b.hs 2f
    ldrb w14, [x19, x13]
    sub w15, w14, #'A'
    cmp w15, #26
    add w16, w14, #32
    csel w14, w16, w14, lo
    cbz x4, 3f
    mov w16, #255
    sub w14, w16, w14
    b 3f
2:  b.hi 25f
    mov w16, #255
    cmp x4, #0
    csel w14, w16, wzr, ne          // sentinel: 255 if rev else 0
    b 3f
25: sub x15, x13, x23
    sub x15, x15, #1
    ldrb w14, [x21, x15]            // idA byte (NOT inverted!)
3:  // Byte B at pos x13 -> w15
    cmp x13, x24
    b.hs 4f
    ldrb w15, [x20, x13]
    sub w16, w15, #'A'
    cmp w16, #26
    add w17, w15, #32
    csel w15, w17, w15, lo
    cbz x4, 5f
    mov w16, #255
    sub w15, w16, w15
    b 5f
4:  b.hi 45f
    mov w16, #255
    cmp x4, #0
    csel w15, w16, wzr, ne
    b 5f
45: sub x16, x13, x24
    sub x16, x16, #1
    ldrb w15, [x22, x16]
5:  cmp w14, w15
    b.lo 8f
    b.hi 7f
    add x13, x13, #1
    b 1b
6:  // pos == totalA: A < B iff pos < totalB
    cmp x13, x12
    cset x0, lo
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_merge_title_pass(x0 = src, x1 = dst, x2 = count, x3 = width, x4 = ctx[titles, issues, rev]):
// One bottom-up merge pass of KEY[0..count).
ls_merge_title_pass:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x19, x0                     // src
    mov x20, x1                     // dst
    mov x21, x2                     // count
    mov x22, x3                     // width
    mov x23, x4                     // ctx
    mov x24, #0                     // start
1:  cmp x24, x21
    b.hs 9f
    add x25, x24, x22               // mid = min(start + width, count)
    cmp x25, x21
    csel x25, x25, x21, lo
    add x26, x25, x22               // end = min(mid + width, count)
    cmp x26, x21
    csel x26, x26, x21, lo
    mov x27, x24                    // i
    mov x28, x25                    // j
2:  cmp x27, x25
    b.hs 5f
    cmp x28, x26
    b.hs 6f
    // Test if src[j] < src[i] (if so take j, else take i for stability)
    add x0, x19, x28, lsl #4
    add x1, x19, x27, lsl #4
    ldp x2, x3, [x23]               // titles, issues
    ldr x4, [x23, #16]              // rev
    bl ls_title_less
    add x11, x27, x28
    sub x11, x11, x25               // out idx k = i + j - mid
    cbnz x0, 3f
    add x12, x19, x27, lsl #4
    ldp x9, x10, [x12]
    add x13, x20, x11, lsl #4
    stp x9, x10, [x13]
    add x27, x27, #1
    b 2b
3:  add x12, x19, x28, lsl #4
    ldp x9, x10, [x12]
    add x13, x20, x11, lsl #4
    stp x9, x10, [x13]
    add x28, x28, #1
    b 2b
5:  cmp x28, x26
    b.hs 7f
    add x11, x27, x28
    sub x11, x11, x25
    add x12, x19, x28, lsl #4
    ldp x9, x10, [x12]
    add x13, x20, x11, lsl #4
    stp x9, x10, [x13]
    add x28, x28, #1
    b 5b
6:  cmp x27, x25
    b.hs 7f
    add x11, x27, x28
    sub x11, x11, x25
    add x12, x19, x27, lsl #4
    ldp x9, x10, [x12]
    add x13, x20, x11, lsl #4
    stp x9, x10, [x13]
    add x27, x27, #1
    b 6b
7:  mov x24, x26
    b 1b
9:  ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ls_sort_by_title(x0 = LS *): sorts LS_KEYS by title (LF_TITLE). Returns 0 or NOT_MINE.
ls_sort_by_title:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldp x20, x21, [x19, #LS_KEYS]   // src keys, count
    cmp x21, #2
    b.lo 90f
    // Pre-unescape every matched issue's title into titles[0..count)
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x22, x0                     // titles STR *
    // `search` with LF_CLIENT or LF_FOLDED puts them in order itself, and there every letter counts as a small one
    ldr w9, [x19, #LS_IS_SEARCH]
    ldr w10, [x19, #LS_FLAGS]
    mov w11, #LF_FOLDED
    orr w11, w11, #LF_CLIENT
    and w10, w10, w11
    mov w23, #0
    cbz w9, 1f
    cbz w10, 1f
    mov w23, #1
1:  mov x24, #0
    ldr x25, [x19, #(LS_SET + S_ISSUES)]
2:  cmp x24, x21
    b.hs 5f
    add x9, x20, x24, lsl #4
    str w24, [x9, #K_LOW]           // title slot index in K_LOW
    ldr w10, [x9, #K_INDEX]
    mov x11, #ISSUE_SIZE
    madd x0, x10, x11, x25
    mov x1, #I_TITLE
    add x2, x22, x24, lsl #4
    bl SYM(issue_text)
    cbnz x0, 95f
    cbz w23, 3f
    add x9, x22, x24, lsl #4
    mov x0, x9
    mov x1, x9
    bl SYM(text_lower)
3:  add x24, x24, #1
    b 2b
5:  lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // dst keys
    ldr w9, [x19, #LS_FLAGS]
    and w9, w9, #LF_REVERSE
    cmp w9, #0
    cset x9, ne
    // Store ctx [titles, issues, rev] at sp+80..103
    stp x22, x25, [sp, #80]
    str x9, [sp, #96]
    mov x26, #1                     // width
10: cmp x26, x21
    b.hs 80f
    mov x0, x20
    mov x1, x23
    mov x2, x21
    mov x3, x26
    add x4, sp, #80
    bl ls_merge_title_pass
    mov x9, x20                     // swap src and dst
    mov x20, x23
    mov x23, x9
    lsl x26, x26, #1
    b 10b
80: stp x20, x21, [x19, #LS_KEYS]
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ls_by_time(LS *) -> 1 where `br` puts the issues in order itself, by the times that their dates name, and 0 where SQL does it, by the texts in the
// rows. That is the same as long as `br` alone writes them (g_dates_raw).
ls_by_time:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #LS_FLAGS]
    ldr w10, [x19, #LS_IS_SEARCH]
    cbz w10, 1f
    tst w9, #LF_CLIENT
    b.ne 7f
    tst w9, #LF_FOLDED
    b.eq 8f
    tst w9, #(LF_CREATED | LF_UPDATED)
    b.ne 7f
    tst w9, #LF_TITLE
    b.ne 7f
    tst w9, #LF_REVERSE
    b.ne 7f
    b 8f
1:  tst w9, #LF_REVERSE
    b.ne 8f
    ldr x10, [x19, #LS_RAW_SORT]
    cbnz x10, 8f
    tst w9, #LF_CLIENT
    b.ne 7f                         // without the limit and the offset
    ldr x10, [x19, #LS_OFFSET]
    cbnz x10, 8f
    bl ls_only_shown                // 1: there is a query that reads the short columns alone, and SQL sorts for it
    ldr x9, [x19, #LS_LIMIT]
    ADDR x10, SYM(g_ctx)
    ldr x10, [x10, #CTX_FLAGS]
    tst x10, #F_JSON
    b.eq 4f
    ldr x10, [x19, #LS_FIELDS]
    cbnz x10, 2f
    cbz x9, 7f
    cmp x9, #96                     // from there on it reads all
    b.lo 8f
    cmp x0, #1
    b.eq 7f
    b 8f
2:  cbnz x9, 8f
    cmp x0, #1
    b.ne 7f
    ldr x10, [x19, #LS_FIELD_CODES]
    ldr x11, [x19, #(LS_FIELD_CODES + 8)]
3:  cbz x11, 8f
    ldrb w12, [x10], #1
    sub x11, x11, #1
    cmp w12, #5                     // id, title, status, priority, issue_type
    b.ls 3b
    cmp w12, #24                    // labels and the two counts
    b.hs 3b
    b 7f
4:  cbnz x9, 8f
    cmp x0, #1
    b.ne 7f
#ifdef F_CSV
    tst x10, #F_CSV
    b.ne 7f
#endif
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #(LF_LONG | LF_PRETTY)
    b.ne 7f
    b 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ls_choose(LS *): the keys of the issues that are asked for, in order. 0 or NOT_MINE
ls_choose:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0
    bl ls_by_time
    mov x25, x0
    ldr x20, [x19, #(LS_SET + S_ISSUES)]
    ldr x21, [x19, #(LS_SET + S_COUNT)]
    lsl x0, x21, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    str x0, [x19, #LS_KEYS]
    mov x22, x0                     // the next key
    mov x23, #0                     // the issue's index
    ldr w24, [x19, #LS_FLAGS]
1:  cmp x23, x21
    b.hs 5f
    ldr x9, [x19, #LS_MARKS]
    cbz x9, 11f
    ldrb w9, [x9, x23]
    cbz w9, 4f
11: mov x0, x19
    mov x1, x20
    bl ls_is_shown
    tbnz x0, #63, 9f
    cbz x0, 4f
    tst w24, #LF_UPDATED
    b.ne 12f
    ldr w10, [x20, #I_CREATED_NS]
    ldr x9, [x20, #I_CREATED_SEC]
    cbnz x25, 2f
    ISSUE_ORDER x9, x20, I_CREATED_SEC, I_CREATED_ORDER, x11
    b 2f
12: ldr w10, [x20, #I_UPDATED_NS]
    ldr x9, [x20, #I_UPDATED_SEC]
    cbnz x25, 2f
    ISSUE_ORDER x9, x20, I_UPDATED_SEC, I_UPDATED_ORDER, x11
2:  mov x11, #0x8000000000          // 2^39: no date is before it, or 2^40 behind it
    add x9, x9, x11
    ldr w12, [x20, #I_PRIORITY]
    mov x13, #0xffffffffff
    tst w24, #LF_REVERSE
    b.ne 3f
    eor x9, x9, x13                 // the newest first
    mvn w10, w10
    b 31f
3:  mov w14, #255
    sub w12, w14, w12
31: tst w24, #(LF_CREATED | LF_UPDATED)
    csel w12, wzr, w12, ne
    orr x9, x9, x12, lsl #40
    str x9, [x22]
    stp w10, w23, [x22, #K_LOW]
    add x22, x22, #16
4:  add x23, x23, #1
    add x20, x20, #ISSUE_SIZE
    b 1b
5:  ldr x0, [x19, #LS_KEYS]
    sub x1, x22, x0
    lsr x1, x1, #4
    str x1, [x19, #(LS_KEYS + 8)]
    tst w24, #LF_TITLE
    b.ne 6f
    ldr x2, [x19, #(LS_SET + S_ISSUES)]
    bl SYM(keys_sorted)
    str x0, [x19, #LS_KEYS]
    mov x0, #0
    b 10f
6:  mov x0, x19
    bl ls_sort_by_title
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_count_ties(LS *): for each issue, its links to issues that there are or that lead outside (in a database, all), and the links of others
// to it (S4.9)
ls_count_ties:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldr x20, [x19, #(LS_SET + S_ISSUES)]
    ldr x21, [x19, #(LS_SET + S_COUNT)]
    lsl x0, x21, #3
    bl SYM(arena_alloc)
    mov x22, x0
    add x23, x0, x21, lsl #2
    stp x22, x23, [x19, #LS_TIES_OUT]
    mov x26, x22                    // this issue's count
1:  cbz x21, 9f
    ldr x24, [x20, #I_DEPS]
    ldr w25, [x20, #I_NDEPS]
2:  cbz w25, 5f
    add x0, x19, #LS_SET
    ldp x1, x2, [x24, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 3f
    ldr w9, [x23, x0, lsl #2]
    add w9, w9, #1
    str w9, [x23, x0, lsl #2]
    b 4f
3:  ldr x9, [x19, #(LS_SET + S_FROM_DB)]
    cbnz x9, 4f                     // `br` counts the rows
    ldp x0, x9, [x24, #D_TARGET]
    cmp x9, #9
    b.lo 41f
    ADDR x1, ls_external
    mov x2, #9
    bl SYM(k_equal)
    cbz x0, 41f
4:  ldr w9, [x26]
    add w9, w9, #1
    str w9, [x26]
41: add x24, x24, #DEP_SIZE
    sub w25, w25, #1
    b 2b
5:  add x20, x20, #ISSUE_SIZE
    add x26, x26, #4
    sub x21, x21, #1
    b 1b
9:  ldr x9, [x19, #(LS_SET + S_LOST)]
    cbz x9, 95f
    ldp x20, x21, [x9, #LO_DEPS]    // links whose own issue is gone count, too
91: cbz x21, 95f
    add x0, x19, #LS_SET
    ldp x1, x2, [x20, #D_TARGET]
    bl SYM(set_find)
    tbnz x0, #63, 92f
    ldr w9, [x23, x0, lsl #2]
    add w9, w9, #1
    str w9, [x23, x0, lsl #2]
92: add x20, x20, #DEP_SIZE
    sub x21, x21, #1
    b 91b
95: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_text_row(x0 = ISSUE *, x1 = STR * of what stands before it at a terminal, or 0, x2 = LS *): an issue in a line. 0 or NOT_MINE.
// (Where LS_MODE is 0, whoever calls puts out what stands before it.)
ls_text_row:
    ldr x9, [x2, #LS_MODE]
    cbz x9, 1f
    ldr w9, [x2, #LS_FLAGS]
    lsr w9, w9, #14                 // LF_WRAP
    and x2, x9, #1
    b SYM(line_view)
1:  stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldp x0, x1, [x19, #I_STATUS]
    bl SYM(out_status_icon)
    TELL lt_space
    ldp x0, x1, [x19, #I_ID]
    bl SYM(out_bytes)
    TELL lt_priority
    ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    TELL lt_type
    ldp x0, x1, [x19, #I_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_title
    mov x0, x19
    mov x1, #I_TITLE
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #32]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_json_field_entry(x0 = LS *, x1 = ISSUE *, x2 = issue_idx, x3 = code 1..26): writes "name":val. 0 or NOT_MINE.
ls_json_field_entry:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // LS
    mov x20, x1                     // ISSUE
    mov x21, x2                     // issue_idx
    mov x22, x3                     // code (1..26)
    // Emit "\"<name>\":"
    TELL lj_quote
    sub x9, x22, #1
    ADDR x10, ls_field_names
    add x23, x10, x9, lsl #5        // C string name
    mov x0, x23
    bl ls_length
    mov x1, x0
    mov x0, x23
    bl SYM(out_bytes)
    TELL lj_qcolon
    // Dispatch on code 1..26
    cmp x22, #1
    b.eq 101f                       // id
    cmp x22, #2
    b.eq 102f                       // title
    cmp x22, #3
    b.eq 103f                       // status
    cmp x22, #4
    b.eq 104f                       // priority
    cmp x22, #5
    b.eq 105f                       // issue_type
    cmp x22, #6
    b.eq 106f                       // assignee
    cmp x22, #7
    b.eq 107f                       // owner
    cmp x22, #8
    b.eq 108f                       // created_at
    cmp x22, #9
    b.eq 109f                       // updated_at
    cmp x22, #10
    b.eq 110f                       // created_by
    cmp x22, #11
    b.eq 111f                       // description
    cmp x22, #12
    b.eq 112f                       // design
    cmp x22, #13
    b.eq 113f                       // acceptance_criteria
    cmp x22, #14
    b.eq 114f                       // prerequisites
    cmp x22, #15
    b.eq 115f                       // notes
    cmp x22, #16
    b.eq 116f                       // closed_at
    cmp x22, #17
    b.eq 117f                       // close_reason
    cmp x22, #18
    b.eq 118f                       // due_at
    cmp x22, #19
    b.eq 119f                       // defer_until
    cmp x22, #20
    b.eq 120f                       // estimated_minutes
    cmp x22, #21
    b.eq 121f                       // external_ref
    cmp x22, #22
    b.eq 122f                       // source_repo
    cmp x22, #23
    b.eq 123f                       // source_repo_path
    cmp x22, #24
    b.eq 124f                       // labels
    cmp x22, #25
    b.eq 125f                       // dependency_count
    // 26: dependent_count
    ldr x9, [x19, #LS_TIES_IN]
    ldr w0, [x9, x21, lsl #2]
    bl SYM(out_u64)
    b 90f
125:
    ldr x9, [x19, #LS_TIES_OUT]
    ldr w0, [x9, x21, lsl #2]
    bl SYM(out_u64)
    b 90f
104:
    ldr w0, [x20, #I_PRIORITY]
    bl SYM(out_u64)
    b 90f
101: mov x1, #I_ID
    b 50f
102: mov x1, #I_TITLE
    b 50f
103: mov x1, #I_STATUS
    b 50f
105: mov x1, #I_TYPE
    b 50f
108: mov x1, #I_CREATED_AT
    b 50f
109: mov x1, #I_UPDATED_AT
    b 50f
106: mov x1, #I_ASSIGNEE
    b 60f
107: mov x1, #I_OWNER
    b 60f
110: mov x1, #I_CREATED_BY
    b 60f
111: mov x1, #I_DESCRIPTION
    b 60f
112: mov x1, #I_DESIGN
    b 60f
113: mov x1, #I_ACCEPTANCE
    b 60f
114: mov x1, #I_PREREQUISITES
    b 60f
115: mov x1, #I_NOTES
    b 60f
117: mov x1, #I_CLOSE_REASON
    b 60f
118: mov x1, #I_DUE_AT
    b 60f
119: mov x1, #I_DEFER_UNTIL
    b 60f
121: mov x1, #I_EXTERNAL_REF
    b 60f
123: mov x1, #I_SOURCE_REPO_PATH
    b 60f
116: // closed_at
    ldr w9, [x20, #I_BITS]
    ldr x10, [x20, #(I_CLOSED_AT + 8)]
    mov x1, #I_CLOSED_AT
    tbnz w9, #6, .Lls_odd_json      // IB_ODD: such a row says itself whether it has the date
    tbz w9, #4, 65f                 // !IB_TERMINAL
    cbnz x10, 50f
    mov x1, #I_UPDATED_AT
    b 50f
.Lls_odd_json:
    cbnz x10, 50f
    b 65f
120: // estimated_minutes
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_MINUTES
    b.eq 65f
    ldr x0, [x20, #I_MINUTES]
    bl SYM(out_i64)
    b 90f
122: // source_repo ("." if empty)
    mov x0, x20
    mov x1, #I_SOURCE_REPO
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #64]
    cbnz x1, 55f
    ADDR x0, lj_dot
    mov x1, #1
    b 55f
124: // labels
    TELL lj_lbrack
    ldr x22, [x20, #I_LABELS]
    ldr w23, [x20, #I_NLABELS]
1241:
    cbz w23, 1242f
    ldp x0, x1, [x22], #16
    bl SYM(out_quoted)
    subs w23, w23, #1
    b.eq 1242f
    TELL lj_comma
    b 1241b
1242:
    TELL lj_rbrack
    b 90f
50: // Required text at offset x1
    mov x0, x20
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #64]
55: bl SYM(out_quoted)
    b 90f
60: // Optional text at offset x1 (null if len == 0)
    mov x0, x20
    add x2, sp, #64
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #64]
    cbnz x1, 55b
65: TELL lj_null
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_json_selected_rows(x0 = LS *, x1 = KEY *, x2 = count): JSON objects with LS_FIELD_CODES. 0 or NOT_MINE.
ls_json_selected_rows:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 90f
1:  TELL lj_lbrace
    ldr w22, [x20, #K_INDEX]        // issue_idx
    ldr x9, [x19, #(LS_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x23, x22, x10, x9          // ISSUE *
    add x9, x19, #LS_FIELD_CODES
    ldp x24, x25, [x9]
    mov x26, #0
2:  cmp x26, x25
    b.hs 3f
    cbz x26, 21f
    TELL lj_comma
21: mov x0, x19
    mov x1, x23
    mov x2, x22
    ldrb w3, [x24, x26]
    bl ls_json_field_entry
    cbnz x0, 95f
    add x26, x26, #1
    b 2b
3:  TELL lj_brace
    add x20, x20, #16
    subs x21, x21, #1
    b.eq 90f
    TELL lj_comma
    b 1b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_out_csv_escape(x0 = p, x1 = n): S22.4 CSV cell escaping with formula-injection protection.
ls_out_csv_escape:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x1, 9f
    mov x19, x0
    mov x20, x1
    // Check formula start: = + - @ \t \r \n
    ldrb w9, [x19]
    cmp w9, #'='
    b.eq 1f
    cmp w9, #'+'
    b.eq 1f
    cmp w9, #'-'
    b.eq 1f
    cmp w9, #'@'
    b.eq 1f
    cmp w9, #9
    b.eq 1f
    cmp w9, #10
    b.eq 1f
    cmp w9, #13
    b.eq 1f
    // Scan for , " \n \r
    mov x9, #0
0:  cmp x9, x20
    b.hs 6f
    ldrb w10, [x19, x9]
    cmp w10, #','
    b.eq 2f
    cmp w10, #'"'
    b.eq 2f
    cmp w10, #10
    b.eq 2f
    cmp w10, #13
    b.eq 2f
    add x9, x9, #1
    b 0b
1:  TELL lj_csv_form
    b 3f
2:  TELL lj_quote
3:  // Emit x19[0..x20), doubling '"'
    mov x21, #0
4:  cmp x21, x20
    b.hs 5f
    // Find run without '"'
    mov x9, x21
41: cmp x9, x20
    b.hs 42f
    ldrb w10, [x19, x9]
    cmp w10, #'"'
    b.eq 42f
    add x9, x9, #1
    b 41b
42: sub x1, x9, x21
    cbz x1, 43f
    add x0, x19, x21
    mov x21, x9
    bl SYM(out_bytes)
43: cmp x21, x20
    b.hs 5f
    TELL lj_dquote
    add x21, x21, #1
    b 4b
5:  TELL lj_quote
    b 9f
6:  mov x0, x19
    mov x1, x20
    bl SYM(out_bytes)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_out_csv_date(x0 = p, x1 = n): S22.4 rfc3339_plus (trailing 'Z' -> "+00:00")
ls_out_csv_date:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x1, 9f
    mov x19, x0
    mov x20, x1
    sub x1, x20, #1
    bl SYM(out_bytes)
    TELL lj_plus00
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ls_csv_cell(x0 = ISSUE *, x1 = code): writes one CSV cell. 0 or NOT_MINE.
ls_csv_cell:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    cmp x20, #4
    b.eq 40f                        // priority
    cmp x20, #8
    b.eq 80f                        // created_at
    cmp x20, #9
    b.eq 81f                        // updated_at
    cmp x20, #16
    b.eq 82f                        // closed_at
    cmp x20, #18
    b.eq 83f                        // due_at
    cmp x20, #19
    b.eq 84f                        // defer_until
    // Text columns
    cmp x20, #1
    b.eq 10f
    cmp x20, #2
    b.eq 11f
    cmp x20, #3
    b.eq 12f
    cmp x20, #5
    b.eq 13f
    cmp x20, #6
    b.eq 14f
    cmp x20, #7
    b.eq 15f
    cmp x20, #11
    b.eq 16f
    cmp x20, #15
    b.eq 17f
    mov x1, #I_EXTERNAL_REF         // 21
    b 20f
10: mov x1, #I_ID
    b 20f
11: mov x1, #I_TITLE
    b 20f
12: mov x1, #I_STATUS
    b 20f
13: mov x1, #I_TYPE
    b 20f
14: mov x1, #I_ASSIGNEE
    b 20f
15: mov x1, #I_OWNER
    b 20f
16: mov x1, #I_DESCRIPTION
    b 20f
17: mov x1, #I_NOTES
20: mov x0, x19
    add x2, sp, #32
    bl SYM(issue_text)
    cbnz x0, 95f
    ldp x0, x1, [sp, #32]
    bl ls_out_csv_escape
    b 90f
40: ldr w0, [x19, #I_PRIORITY]
    bl SYM(out_u64)
    b 90f
80: ldp x0, x1, [x19, #I_CREATED_AT]
    b 85f
81: ldp x0, x1, [x19, #I_UPDATED_AT]
    b 85f
82: ldr w9, [x19, #I_BITS]
    ldp x0, x1, [x19, #I_CLOSED_AT]
    tbnz w9, #6, .Lls_odd_csv       // IB_ODD
    tbz w9, #4, 90f                 // !IB_TERMINAL
    cbnz x1, 85f
    ldp x0, x1, [x19, #I_UPDATED_AT]
    b 85f
.Lls_odd_csv:
    cbnz x1, 85f
    b 90f
83: ldp x0, x1, [x19, #I_DUE_AT]
    b 85f
84: ldp x0, x1, [x19, #I_DEFER_UNTIL]
85: bl ls_out_csv_date
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_csv_page(x0 = LS *, x1 = KEY *, x2 = count): S22.4 CSV header + rows. 0 or NOT_MINE.
ls_csv_page:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl ls_parse_fields_csv
    cbnz x0, 95f
    add x9, x19, #LS_FIELD_CODES
    ldp x22, x23, [x9]
    // Header line
    mov x24, #0
1:  cmp x24, x23
    b.hs 2f
    cbz x24, 11f
    TELL lj_comma
11: ldrb w9, [x22, x24]
    sub x9, x9, #1
    ADDR x10, ls_field_names
    add x25, x10, x9, lsl #5
    mov x0, x25
    bl ls_length
    mov x1, x0
    mov x0, x25
    bl SYM(out_bytes)
    add x24, x24, #1
    b 1b
2:  TELL lt_line
    // Data rows
3:  cbz x21, 90f
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x25, x9, x11, x10          // ISSUE *
    mov x24, #0
4:  cmp x24, x23
    b.hs 5f
    cbz x24, 41f
    TELL lj_comma
41: mov x0, x25
    ldrb w1, [x22, x24]
    bl ls_csv_cell
    cbnz x0, 95f
    add x24, x24, #1
    b 4b
5:  TELL lt_line
    add x20, x20, #16
    sub x21, x21, #1
    b 3b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ls_block_prefix(w0 = is_pretty, w1 = mask, w2 = bit_idx): emits "  ", "├── ", or "└── "
ls_block_prefix:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbnz w0, 1f
    TELL lt_sp2
    b 9f
1:  add w9, w2, #1
    lsr w10, w1, w9
    cbz w10, 2f
    TELL lt_br_mid
    b 9f
2:  TELL lt_br_end
9:  ldp x29, x30, [sp], #16
    ret

// ls_text_blocks(x0 = LS *, x1 = KEY *, x2 = count): S22.2 --long / --pretty output. 0 or NOT_MINE.
ls_text_blocks:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0                     // LS
    mov x20, x1                     // KEY *
    mov x21, x2                     // count
    ldr w9, [x19, #LS_FLAGS]
    and w10, w9, #LF_PRETTY
    cmp w10, #0
    cset w22, ne                    // is_pretty
    // extended = LF_LONG || !is_pretty
    tst w9, #LF_LONG
    cset w23, ne
    cbnz w22, 0f
    mov w23, #1
0:  mov x26, #0                     // printed_any
1:  cbz x21, 90f
    cbz x26, 2f
    TELL lt_line
2:  mov x26, #1
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x24, x9, x11, x10          // ISSUE *
    mov x0, x24
    ldr x9, [x19, #LS_MODE]
    cbz x9, 21f
    mov x1, #0
    ldr w9, [x19, #LS_FLAGS]
    lsr w2, w9, #14                 // LF_WRAP
    and x2, x2, #1
    orr x2, x2, x23, lsl #1
    orr x2, x2, x22, lsl #2
    bl SYM(line_view)
    cbnz x0, 95f
    b 49f
21: mov x2, x19
    bl ls_text_row
    cbnz x0, 95f
    // Unescape assignee (sp+80) and owner (sp+96) and compute 9-bit detail mask in w25
    mov x0, x24
    mov x1, #I_ASSIGNEE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 95f
    mov x0, x24
    mov x1, #I_OWNER
    add x2, sp, #96
    bl SYM(issue_text)
    cbnz x0, 95f
    mov w25, #7                     // bits 0..2 (Status, Priority, Type) always on
    ldr x9, [sp, #88]               // assignee.n
    cbz x9, 31f
    orr w25, w25, #8                // bit 3: Assignee
31: ldr x9, [sp, #104]              // owner.n
    cbz x9, 32f
    orr w25, w25, #16               // bit 4: Owner
32: ldr x9, [x24, #(I_DUE_AT + 8)]
    cmp x9, #10
    b.lo 33f
    orr w25, w25, #32               // bit 5: Due
33: ldr x9, [x24, #(I_DEFER_UNTIL + 8)]
    cmp x9, #10
    b.lo 34f
    orr w25, w25, #64               // bit 6: Deferred Until
34: cbz w23, 35f
    orr w25, w25, #384              // bits 7,8: Created, Updated
35: // Emit active detail lines 0..8
    // 0: Status
    mov w0, w22
    mov w1, w25
    mov w2, #0
    bl ls_block_prefix
    TELL lt_d_status
    ldp x0, x1, [x24, #I_STATUS]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
    // 1: Priority
    mov w0, w22
    mov w1, w25
    mov w2, #1
    bl ls_block_prefix
    TELL lt_d_prio
    ldr w0, [x24, #I_PRIORITY]
    bl SYM(out_u64)
    TELL lt_line
    // 2: Type
    mov w0, w22
    mov w1, w25
    mov w2, #2
    bl ls_block_prefix
    TELL lt_d_type
    ldp x0, x1, [x24, #I_TYPE]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
    // 3: Assignee
    tbz w25, #3, 44f
    mov w0, w22
    mov w1, w25
    mov w2, #3
    bl ls_block_prefix
    TELL lt_d_assign
    ldp x0, x1, [sp, #80]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
44: // 4: Owner
    tbz w25, #4, 45f
    mov w0, w22
    mov w1, w25
    mov w2, #4
    bl ls_block_prefix
    TELL lt_d_owner
    ldp x0, x1, [sp, #96]
    mov x2, #0
    bl SYM(out_clean)
    TELL lt_line
45: // 5: Due
    tbz w25, #5, 46f
    mov w0, w22
    mov w1, w25
    mov w2, #5
    bl ls_block_prefix
    TELL lt_d_due
    ldr x0, [x24, #I_DUE_AT]
    mov x1, #10
    bl SYM(out_bytes)
    TELL lt_line
46: // 6: Deferred Until
    tbz w25, #6, 47f
    mov w0, w22
    mov w1, w25
    mov w2, #6
    bl ls_block_prefix
    TELL lt_d_defer
    ldr x0, [x24, #I_DEFER_UNTIL]
    mov x1, #10
    bl SYM(out_bytes)
    TELL lt_line
47: // 7, 8: Created, Updated
    tbz w25, #7, 49f
    mov w0, w22
    mov w1, w25
    mov w2, #7
    bl ls_block_prefix
    TELL lt_d_created
    ldr x0, [x24, #I_CREATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    TELL lt_line
    mov w0, w22
    mov w1, w25
    mov w2, #8
    bl ls_block_prefix
    TELL lt_d_updated
    ldr x0, [x24, #I_UPDATED_AT]
    mov x1, #10
    bl SYM(out_bytes)
    TELL lt_line
49: add x20, x20, #16
    sub x21, x21, #1
    b 1b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ---- S22.3: `list --tree`

// ls_last_dot(x0 = p, x1 = n) -> x0 = 1-based byte index after last '.', or 0 if no '.'.
ls_last_dot:
    mov x9, #0                      // at
    mov x10, #0                     // found
1:  cmp x9, x1
    b.hs 2f
    ldrb w11, [x0, x9]
    add x9, x9, #1
    cmp w11, #'.'
    csel x10, x9, x10, eq
    b 1b
2:  mov x0, x10
    ret

// ls_nat_sat(x0 = p, x1 = n) -> x0 = beads_rattle::text::natural (u64::MAX on empty/non-digit, saturating on overflow).
ls_nat_sat:
    cbz x1, 9f
    mov x9, #0                      // acc
    ADDR x14, ls_max_div10
    ldr x14, [x14]                  // u64::MAX / 10
    mov x15, #10
1:  cbz x1, 8f
    ldrb w10, [x0], #1
    sub x1, x1, #1
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 9f
    cmp x9, x14
    b.hi 7f
    b.ne 2f
    cmp w10, #5
    b.hi 7f
2:  madd x9, x9, x15, x10
    b 1b
7:  mvn x9, xzr
    // Still verify remaining bytes are digits (Wait: if saturated, non-digit also yields u64::MAX!)
8:  mov x0, x9
    ret
9:  mvn x0, xzr
    ret

// ls_seg_less(x0 = ISSUE *a, x1 = ISSUE *b, x2 = orig_a, x3 = orig_b) -> x0 = 1 if segment_key(a) < segment_key(b) (stable).
ls_seg_less:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    ldp x19, x20, [x0, #I_ID]       // idA
    ldp x21, x22, [x1, #I_ID]       // idB
    mov x23, x2                     // orig_a
    mov x24, x3                     // orig_b
    mov x0, x19
    mov x1, x20
    bl ls_last_dot
    mov x25, x0                     // dotA
    mov x0, x21
    mov x1, x22
    bl ls_last_dot
    mov x26, x0                     // dotB
    // Prefix A at sp+80, Prefix B at sp+96
    sub x9, x25, #1
    cmp x25, #0
    csel x9, x20, x9, eq
    stp x19, x9, [sp, #80]
    sub x10, x26, #1
    cmp x26, #0
    csel x10, x22, x10, eq
    stp x21, x10, [sp, #96]
    add x0, sp, #80
    add x1, sp, #96
    bl SYM(k_compare)
    cmp x0, #0
    b.lt 8f
    b.gt 7f
    // Equal prefixes: compare numeric suffix (0 if dot == 0)
    mov x0, #0
    cbz x25, 2f
    add x0, x19, x25
    sub x1, x20, x25
    bl ls_nat_sat
2:  mov x19, x0                     // numA
    mov x0, #0
    cbz x26, 3f
    add x0, x21, x26
    sub x1, x22, x26
    bl ls_nat_sat
3:  cmp x19, x0
    b.lo 8f
    b.hi 7f
    cmp x23, x24
    cset x0, lo
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// TREE_CTX on ls_text_tree stack: [LS *, KEY *, count, parents(u32*), issues]
#define TC_LS 0
#define TC_KEYS 8
#define TC_COUNT 16
#define TC_PARENTS 24
#define TC_BEFORE 40         // STR: what stands before the next row at a terminal
#define TC_ISSUES 32

// ls_tree_node(x0 = TREE_CTX *, x1 = at, x2 = prefix_p, x3 = prefix_n, x4 = fuel) -> 0 or NOT_MINE
ls_tree_node:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    cbz x4, 90f
    mov x19, x0                     // TREE_CTX *
    mov x20, x1                     // at
    mov x21, x2                     // prefix_p
    mov x22, x3                     // prefix_n
    str x4, [sp, #96]               // fuel
    // Print this issue's row
    ldr x9, [x19, #TC_KEYS]
    add x9, x9, x20, lsl #4
    ldr w9, [x9, #K_INDEX]
    ldr x10, [x19, #TC_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    add x1, x19, #TC_BEFORE
    ldr x2, [x19, #TC_LS]
    bl ls_text_row
    cbnz x0, 95f
    // Count direct children
    ldr x23, [x19, #TC_COUNT]
    ldr x24, [x19, #TC_PARENTS]
    mov x25, #0                     // nkids
    mov x9, #0
1:  cmp x9, x23
    b.hs 2f
    ldr w10, [x24, x9, lsl #2]
    cmp x10, x20
    b.ne 11f
    add x25, x25, #1
11: add x9, x9, #1
    b 1b
2:  cbz x25, 90f
    // Collect direct children into arena array kids[nkids] (u32)
    lsl x0, x25, #2
    bl SYM(arena_alloc)
    mov x26, x0                     // kids (u32 *)
    mov x9, #0
    mov x10, #0
3:  cmp x9, x23
    b.hs 4f
    ldr w11, [x24, x9, lsl #2]
    cmp x11, x20
    b.ne 31f
    str w9, [x26, x10, lsl #2]
    add x10, x10, #1
31: add x9, x9, #1
    b 3b
4:  // Insertion sort kids[0..nkids) by ls_seg_less (stable!)
    mov x27, #1
41: cmp x27, x25
    b.hs 5f
    ldr w28, [x26, x27, lsl #2]     // key child idx
    mov x24, x27                    // hole pos
42: cbz x24, 43f
    sub x9, x24, #1
    ldr w23, [x26, x9, lsl #2]      // prev child idx
    // Compare key (x28) < prev (x23)
    ldr x10, [x19, #TC_KEYS]
    ldr x11, [x19, #TC_ISSUES]
    mov x12, #ISSUE_SIZE
    add x13, x10, x28, lsl #4
    ldr w13, [x13, #K_INDEX]
    madd x0, x13, x12, x11
    add x14, x10, x23, lsl #4
    ldr w14, [x14, #K_INDEX]
    madd x1, x14, x12, x11
    mov x2, x28
    mov x3, x23
    bl ls_seg_less
    cbz x0, 43f
    str w23, [x26, x24, lsl #2]
    sub x24, x24, #1
    b 42b
43: str w28, [x26, x24, lsl #2]
    add x27, x27, #1
    b 41b
5:  // Allocate next_prefix buffer (prefix_n + 8 bytes) once for this node's children
    add x0, x22, #8
    bl SYM(arena_alloc)
    mov x28, x0                     // next_prefix
    mov x9, #0
51: cmp x9, x22
    b.hs 52f
    ldrb w10, [x21, x9]
    strb w10, [x28, x9]
    add x9, x9, #1
    b 51b
52: mov x27, #0                     // child cursor
6:  cmp x27, x25
    b.hs 90f
    ldr x9, [x19, #TC_LS]
    ldr x23, [x9, #LS_MODE]
    cbz x23, 60f
    add x0, x22, #16                // at a terminal: the prefix and the connector (10 bytes) in one text
    bl SYM(arena_alloc)
    add x9, x22, #10
    stp x0, x9, [x19, #TC_BEFORE]
    mov x9, #0
601: cmp x9, x22
    b.hs 602f
    ldrb w10, [x21, x9]
    strb w10, [x0, x9]
    add x9, x9, #1
    b 601b
602: add x0, x0, x22
    ADDR x10, lt_br_mid
    ADDR x11, lt_br_end
    add x9, x27, #1
    cmp x9, x25
    csel x10, x11, x10, eq
    mov x9, #0
603: ldrb w11, [x10, x9]
    strb w11, [x0, x9]
    add x9, x9, #1
    cmp x9, #10
    b.lo 603b
    b 61f
60: cbz x22, 61f
    mov x0, x21
    mov x1, x22
    bl SYM(out_bytes)
61: add x9, x27, #1
    cmp x9, x25
    b.eq 62f
    // Not last child: connector "├── ", child_prefix "│   " (6 bytes)
    cbnz x23, 610f
    TELL lt_br_mid
610:
    ADDR x9, lt_tr_pipe
    mov x16, #lt_tr_pipe_len
    mov x10, #0
611:
    cmp x10, x16
    b.hs 612f
    ldrb w11, [x9, x10]
    add x12, x22, x10
    strb w11, [x28, x12]
    add x10, x10, #1
    b 611b
612:
    add x3, x22, x16
    b 63f
62: // Last child: connector "└── ", child_prefix "    " (4 bytes)
    cbnz x23, 620f
    TELL lt_br_end
620:
    ADDR x9, lt_tr_sp4
    mov x16, #lt_tr_sp4_len
    mov x10, #0
621:
    cmp x10, x16
    b.hs 622f
    ldrb w11, [x9, x10]
    add x12, x22, x10
    strb w11, [x28, x12]
    add x10, x10, #1
    b 621b
622:
    add x3, x22, x16
63: mov x0, x19
    ldr w1, [x26, x27, lsl #2]
    mov x2, x28
    ldr x4, [sp, #96]
    sub x4, x4, #1
    bl ls_tree_node
    cbnz x0, 95f
    add x27, x27, #1
    b 6b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ls_text_tree(x0 = LS *, x1 = KEY *, x2 = count): S22.3 --tree output. 0 or NOT_MINE.
ls_text_tree:
    stp x29, x30, [sp, #-160]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    cbz x2, 90f
    mov x19, x0                     // LS
    mov x20, x1                     // KEY *
    mov x21, x2                     // count
    // Build shown_pos[S_COUNT] = -1, then shown_pos[keys[i].K_INDEX] = i
    ldr x22, [x19, #(LS_SET + S_COUNT)]
    lsl x0, x22, #2
    add x0, x0, #4
    bl SYM(arena_alloc)
    mov x23, x0                     // shown_pos (u32 *)
    mov w9, #-1
    mov x10, #0
1:  cmp x10, x22
    b.hs 2f
    str w9, [x23, x10, lsl #2]
    add x10, x10, #1
    b 1b
2:  mov x10, #0
3:  cmp x10, x21
    b.hs 4f
    add x11, x20, x10, lsl #4
    ldr w12, [x11, #K_INDEX]
    str w10, [x23, x12, lsl #2]
    add x10, x10, #1
    b 3b
4:  // Allocate parents[count] (u32 *)
    lsl x0, x21, #2
    bl SYM(arena_alloc)
    mov x24, x0                     // parents
    ldr x25, [x19, #(LS_SET + S_ISSUES)]
    mov x26, #0                     // i = 0..count
5:  cmp x26, x21
    b.hs 7f
    add x9, x20, x26, lsl #4
    ldr w9, [x9, #K_INDEX]
    mov x10, #ISSUE_SIZE
    madd x9, x9, x10, x25
    ldp x27, x28, [x9, #I_ID]       // candidate = id.p, id.n
51: mov x0, x27
    mov x1, x28
    bl ls_last_dot
    cbz x0, 55f
    sub x28, x0, #1                 // next = front(candidate, dot - 1)
    add x0, x19, #LS_SET
    mov x1, x27
    mov x2, x28
    bl SYM(set_find)
    tbnz x0, #63, 51b
    ldr w9, [x23, x0, lsl #2]
    cmn w9, #1
    b.eq 51b
    cmp x9, x26
    b.eq 55f
    str w9, [x24, x26, lsl #2]
    b 56f
55: str w21, [x24, x26, lsl #2]     // count means root
56: add x26, x26, #1
    b 5b
7:  // Populate TREE_CTX at sp+96..135
    str x19, [sp, #(96 + TC_LS)]
    str x20, [sp, #(96 + TC_KEYS)]
    str x21, [sp, #(96 + TC_COUNT)]
    str x24, [sp, #(96 + TC_PARENTS)]
    str x25, [sp, #(96 + TC_ISSUES)]
    stp xzr, xzr, [sp, #(96 + TC_BEFORE)]
    // Emit each root in shown order
    mov x26, #0
8:  cmp x26, x21
    b.hs 90f
    ldr w9, [x24, x26, lsl #2]
    cmp x9, x21
    b.ne 81f
    stp xzr, xzr, [sp, #(96 + TC_BEFORE)]   // the last one's child left its branch there
    add x0, sp, #96
    mov x1, x26
    mov x2, #0
    mov x3, #0
    mov x4, x21
    bl ls_tree_node
    cbnz x0, 95f
81: add x26, x26, #1
    b 8b
90: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #160
    ret

// ls_own(x0 = SETUP *, x1 = 1 if there is nothing to look for) -> 0, or br's error about that (setup_words)
.p2align 2
ls_own:
    mov x0, #0
    cbz x1, 1f
    ADDR x0, ls_fld_query
    ADDR x1, ls_err_qemp
    mov x2, #ls_err_qemp_len
    b SYM(error_validation)
1:  ret

// int64_t cmd_list(void)
//   x19 LS  x20 the next key  x21 how many are printed  x22 how many are left behind the offset  x23 is JSON  x24 is quiet  x26 is CSV
FN(cmd_list)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    bl ls_has_rust_log
    cbnz x0, 99f
    mov x0, #LS_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    ADDR x0, ls_options
    mov x1, #0
    add x2, x19, #LS_LINE
    bl SYM(line_options)
    cbnz x0, 99f
    ldr w9, [x19, #(LS_LINE + L_NWORDS)]
    cbnz w9, 99f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x23, x9, #F_JSON
    and x24, x9, #F_QUIET
    mov x26, #0
#ifdef F_CSV
    and x26, x9, #F_CSV
#endif
1:  mov x0, x19
    bl ls_read_options
    cbnz x0, 99f
    add x0, x19, #LS_SETUP
    bl SYM(setup_open)
    cbnz x0, 99f
12: add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    bl SYM(issue_all)
    cbz x0, 15f
    add x0, x19, #LS_SETUP
    bl SYM(read_failed)
    b 100f
15: mov x0, x19
    bl ls_validate_filters
    cbnz x0, 100f                   // 0 = ok, NOT_MINE = -1, >0 = emitted error status!
3:  mov x0, x19
    bl ls_choose
    cbnz x0, 99f
    ldp x20, x22, [x19, #LS_KEYS]
    cbz x22, 305f
    bl SYM(rows_check_labels_corrupt)
    cbnz x0, 99f
305: ldr x9, [x19, #LS_OFFSET]
    cmp x9, x22
    csel x9, x9, x22, lo
    add x20, x20, x9, lsl #4
    sub x22, x22, x9
    ldr x9, [x19, #LS_LIMIT]
    cmp x9, #0
    csel x21, x9, x22, ne
    cmp x21, x22
    csel x21, x21, x22, lo
    mov x25, x21
    cbnz x23, 20f
    // Text or CSV
    cbnz x24, 90f
    cbnz x26, 150f
    bl SYM(setup_config_stops)      // the text asks for the whole configuration, behind the note
    cbnz x0, 154f
    ldr x9, [x19, #(LS_SETUP + SU_BAD_PREFIX)]
    cbz x9, 16f
    add x0, x19, #LS_SETUP
    sub sp, sp, #16
    mov x1, sp
    bl SYM(config_is_refused)
    add sp, sp, #16
    cbz x0, 16f
    tbnz x0, #63, 99f
154: cmp x21, x22
    b.eq 155f
    mov x0, x19
    mov x1, x22
    bl ls_note
155:
    add x0, x19, #LS_SETUP
    bl SYM(config_refused)
    b 100f
16: bl SYM(view_mode)
    tbnz x0, #63, 99f
    str x0, [x19, #LS_MODE]
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_TREE
    b.ne 130f
    tst w9, #LF_PRETTY
    b.ne 140f
    sub x0, x0, #1
    cmp x0, #1
    b.ls 10f
    tst w9, #LF_LONG
    b.ne 140f
11: cbz x25, 125f
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    mov x1, #0
    mov x2, x19
    bl ls_text_row
    cbnz x0, 99f
    add x20, x20, #16
    sub x25, x25, #1
    b 11b
10: add x0, x19, #LS_SET            // a rich terminal: a table
    mov x1, x20
    mov x2, x25
    and x3, x9, #LF_LONG
    and x4, x9, #LF_WRAP
    bl SYM(list_view)
    cbnz x0, 99f
    b 125f
130:
    mov x0, x19
    mov x1, x20
    mov x2, x25
    bl ls_text_tree
    cbnz x0, 99f
    b 125f
140:
    mov x0, x19
    mov x1, x20
    mov x2, x25
    bl ls_text_blocks
    cbnz x0, 99f
    b 125f
150:
    mov x0, x19
    mov x1, x20
    mov x2, x25
    bl ls_csv_page
    cbnz x0, 99f
125: cmp x21, x22
    b.eq 90f
    mov x0, x19                     // the limit cut it
    mov x1, x22
    bl ls_note
    b 90f
    // JSON / TOON
20: cbz x25, 201f
    bl SYM(hurt_found)
    cbnz x0, 99f
201: mov x0, x19
    bl ls_count_ties
    TELL lj_open
    ldr x9, [x19, #LS_FIELDS]
    mov x0, x19
    mov x1, x20
    mov x2, x25
    cbnz x9, 21f
    bl ls_json_rows
    b 22f
21: bl ls_json_selected_rows
22: cbnz x0, 99f
    TELL lj_total
    ldr x0, [x19, #(LS_KEYS + 8)]
    bl SYM(out_u64)
    TELL lj_limit
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lj_offset
    ldr x0, [x19, #LS_OFFSET]
    bl SYM(out_u64)
    cmp x21, x22
    b.eq 26f
    TELL lj_more
    b 90f
26: TELL lj_no_more
90: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(cmd_list)

// ls_json_rows(x0 = LS *, x1 = KEY *, x2 = how many): the issues with their two counts, and commas between them. 0 or NOT_MINE
ls_json_rows:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    cbz x21, 8f
1:  ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    bl SYM(out_fields)
    cbnz x0, 9f
    TELL lj_out
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #LS_TIES_OUT]
    ldr w0, [x10, x9, lsl #2]
    bl SYM(out_u64)
    TELL lj_in
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #LS_TIES_IN]
    ldr w0, [x10, x9, lsl #2]
    bl SYM(out_u64)
    TELL lj_brace
    add x20, x20, #16
    subs x21, x21, #1
    b.eq 8f
    TELL lj_comma
    b 1b
8:  mov x0, #0
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_is_white(w9 = a byte): w10 = 0 if it is white space of ASCII, 9 to 13 or 32, else 1.
ls_is_white:
    sub w10, w9, #9
    cmp w10, #4
    b.ls 1f
    cmp w9, #32
    cset w10, ne
    ret
1:  mov w10, #0
    ret

// ls_ask(LS *, const char *text): LS_ASKED and LS_PART.
// Trims ASCII and Unicode whitespace via ls_trim_ascii.
// Returns 0 = ok, 1 = empty/blank query (VALIDATION_FAILED), NOT_MINE = invalid UTF-8. LF_FOLDED if it isn't ASCII.
ls_ask:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, x1
    bl ls_length
    mov x1, x0
    mov x0, x20
    add x2, sp, #48
    bl ls_trim_ascii
    cbnz x0, 9f
    ldp x20, x21, [sp, #48]
    cbz x21, 8f
    stp x20, x21, [x19, #LS_ASKED]
    add x0, x19, #LS_ASKED
    add x1, x19, #LS_PART
    bl SYM(text_ask)
    ldr w9, [x19, #LS_FLAGS]
    mov w10, #LF_FOLDED
    orr w10, w9, w10
    cmp x0, #0
    csel w9, w10, w9, ne
    str w9, [x19, #LS_FLAGS]
    mov x0, #0
    b 10f
8:  mov x0, #1
    b 10f
9:  mov x0, #NOT_MINE
10: ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_mark(LS *) -> x0 = 0 or NOT_MINE, x1 = hidden_closed_count (S23.9 count_sift_hidden): populates LS_MARKS (S4.11).
// Evaluates id/title/description first so SQL OR short-circuits before opening `comments` when every candidate matches.
//   x20 the issue  x21 how many are left  x22 its mark  x23 the field  x24 hidden closed count  x25 skip_hidden  x26 need_comments
ls_mark:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    ldr w9, [x19, #LS_FLAGS]
    mov w10, #(LF_ALL | LF_ASKS_ALL | LF_ANY_TERMINAL | LF_OVERDUE)
    tst w9, w10
    cset w25, ne                    // 1 if hidden_closed_count must be 0
    bl SYM(hurt_hides_none)
    orr w25, w25, w0
    ldp x20, x21, [x19, #(LS_SET + S_ISSUES)]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x22, x0
    str x22, [x19, #LS_MARKS]
    mov x24, #0
    mov x26, #0                     // 1 if any candidate issue missed id/title/description and needs comments
1:  cbz x21, 7f
    ldp x0, x1, [x20, #I_ID]
    add x2, x19, #LS_PART
    bl SYM(text_has)
    cbnz x0, 4f
    mov x23, #I_TITLE
2:  mov x0, x20
    mov x1, x23
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #80]
    add x2, x19, #LS_PART
    bl SYM(text_has)
    cbnz x0, 4f
    cmp x23, #I_DESCRIPTION
    b.eq 3f
    mov x23, #I_DESCRIPTION
    b 2b
3:  // Missed id/title/description: check if SQL would evaluate comments for this issue
    cbnz x26, 6f
    mov x0, x19
    mov x1, x20
    bl ls_is_shown
    tbnz x0, #63, 9f
    cbnz x0, 35f
    cbnz w25, 6f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_closed
    bl ls_is
    cbz x0, 6f
    mov x0, x19
    mov x1, x20
    bl ls_matches_common
    tbnz x0, #63, 9f
    cbz x0, 6f
35: mov x26, #1
    b 6f
4:  strb w0, [x22]
5:  cbnz w25, 6f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_closed
    bl ls_is
    cbz x0, 6f
    mov x0, x19
    mov x1, x20
    bl ls_matches_common
    tbnz x0, #63, 9f
    add x24, x24, x0
6:  add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    sub x21, x21, #1
    b 1b
7:  cbz x26, 8f
    // At least one candidate missed id/title/description: scan comments via issue_said
    ldp x20, x21, [x19, #(LS_SET + S_ISSUES)]
    add x0, x21, #1
    bl SYM(arena_alloc)
    mov x23, x0                     // comment marks
    add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    add x2, x19, #LS_PART
    mov x3, x23
    bl SYM(issue_said)
    cbnz x0, 9f
    ldr x22, [x19, #LS_MARKS]
71: cbz x21, 8f
    ldrb w9, [x23]
    cbz w9, 75f
    ldrb w10, [x22]
    cbnz w10, 75f
    strb w9, [x22]
    cbnz w25, 75f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, ls_closed
    bl ls_is
    cbz x0, 75f
    mov x0, x19
    mov x1, x20
    bl ls_matches_common
    tbnz x0, #63, 9f
    add x24, x24, x0
75: add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    add x23, x23, #1
    sub x21, x21, #1
    b 71b
8:  mov x0, #0
    mov x1, x24
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// int64_t cmd_search(void)
//   x19 LS  x20 the next key  x21 how many are printed  x22 hidden closed count  x23 is JSON  x24 is quiet  x25 scratch/count
//   x26 has_more (w26)  x27 is CSV
FN(cmd_search)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    bl ls_has_rust_log
    cbnz x0, 99f
    mov x0, #LS_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov w9, #1
    str w9, [x19, #LS_IS_SEARCH]
    ADDR x0, ls_options
    mov x1, #0
    add x2, x19, #LS_LINE
    bl SYM(line_options)
    cbnz x0, 99f
    ldr w9, [x19, #(LS_LINE + L_NWORDS)]
    cmp w9, #1
    b.ne 99f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    and x23, x9, #F_JSON
    and x24, x9, #F_QUIET
    mov x27, #0
#ifdef F_CSV
    and x27, x9, #F_CSV
#endif
1:  mov x9, #50
    str x9, [x19, #LS_LIMIT]
    mov x0, x19
    bl ls_read_options
    cbnz x0, 99f
    mov x0, x19
    ldr x1, [x19, #(LS_LINE + L_WORDS)]
    ldr x1, [x1]
    bl ls_ask
    tbnz x0, #63, 99f
    mov x25, x0                     // 1 if empty query, 0 if ok
    ADDR x0, ls_own
    mov x1, x25
    bl SYM(setup_words)
    add x0, x19, #LS_SETUP
    bl SYM(setup_open)
    cbnz x0, 99f
12: cbz x25, 13f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 16f                        // `br` looks at the words first
13: add x0, x19, #LS_SETUP
    add x1, x19, #LS_SET
    bl SYM(issue_all)
    cbz x0, 15f
    add x0, x19, #LS_SETUP
    bl SYM(read_failed)
    b 100f
15: cbz x25, 21f
16: ADDR x0, ls_fld_query
    ADDR x1, ls_err_qemp
    mov x2, #ls_err_qemp_len
    bl SYM(error_validation)
    b 100f
21: mov x0, x19
    bl ls_validate_filters
    cbnz x0, 100f                   // 0 = ok, NOT_MINE = -1, >0 = emitted error status!
22: mov x0, x19
    bl ls_mark
    cbnz x0, 99f
    mov x22, x1                     // hidden_closed_count
    mov x0, x19
    bl ls_choose
    cbnz x0, 99f
    // Offset + limit slicing (full u64)
    ldp x20, x25, [x19, #LS_KEYS]   // keys, total
    cbz x25, 225f
    bl SYM(rows_check_labels_corrupt)
    cbnz x0, 99f
225: ldr x9, [x19, #LS_OFFSET]
    cmp x9, x25
    csel x9, x9, x25, lo
    add x20, x20, x9, lsl #4
    sub x25, x25, x9                // remaining after offset
    ldr x9, [x19, #LS_LIMIT]
    cmp x9, #0
    csel x21, x9, x25, ne
    cmp x21, x25
    csel x21, x21, x25, lo          // shown count
    cmp x21, x25
    cset w26, ne                    // has_more
    cbnz x23, 20f
    cbnz x24, 90f
    cbnz x27, 150f
    add x0, x19, #LS_SETUP          // the text asks for the whole configuration
    bl SYM(config_refused)
    cbnz x0, 100f
    bl SYM(view_mode)
    tbnz x0, #63, 99f
    str x0, [x19, #LS_MODE]
    sub x0, x0, #1
    cmp x0, #1
    b.hi 9f
    ldr w9, [x19, #LS_FLAGS]        // a rich terminal: a table
    tst w9, #LF_WRAP
    cset x4, ne
    orr x4, x4, x26, lsl #1
    add x0, x19, #LS_SET
    mov x1, x20
    mov x2, x21
    add x3, x19, #LS_ASKED
    bl SYM(search_view)
    cbnz x0, 99f
    cbz x22, 14f
    bl SYM(out_info)
    b 13f
9:  // Text
    cbnz w26, 10f
    TELL lf_found
    b 11f
10: TELL lf_showing
11: mov x0, x21
    bl SYM(out_u64)
    TELL lf_matching
    ldp x0, x1, [x19, #LS_ASKED]
    mov x2, #0
    bl SYM(out_clean)
    TELL lf_quote
    mov x25, x21
125: cbz x25, 13f
    ldr w9, [x20, #K_INDEX]
    ldr x10, [x19, #(LS_SET + S_ISSUES)]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    mov x1, #0
    mov x2, x19
    bl ls_text_row
    cbnz x0, 99f
    add x20, x20, #16
    sub x25, x25, #1
    b 125b
13: cbz x22, 14f
    TELL lf_note
    mov x0, x22
    bl SYM(out_u64)
    TELL lf_closed
14: cbz w26, 90f
    TELL lf_more_1
    mov x0, x21
    bl SYM(out_u64)
    TELL lf_more_2a
    ldr x0, [x19, #LS_OFFSET]
    bl SYM(out_u64)
    TELL lf_more_2b
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lf_more_3
    b 90f
150: // CSV
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl ls_csv_page
    cbnz x0, 99f
    cbz w26, 90f
    // Search CSV truncation note goes to stderr (saidlist.rt::note_search_more)
    ADDR x9, SYM(g_ctx)
    ldr x25, [x9, #CTX_OUT_LEN]
    TELL lf_more_1
    mov x0, x21
    bl SYM(out_u64)
    TELL lf_more_2a
    ldr x0, [x19, #LS_OFFSET]
    bl SYM(out_u64)
    TELL lf_more_2b
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lf_more_3
    mov x0, x25
    bl SYM(out_as_note)
    b 90f
    // JSON / TOON
20: cbz x21, 201f
    bl SYM(hurt_found)
    cbnz x0, 99f
201: mov x0, x19
    bl ls_count_ties
    TELL lj_open
    ldr x9, [x19, #LS_FIELDS]
    mov x0, x19
    mov x1, x20
    mov x2, x21
    cbnz x9, 205f
    bl ls_json_rows
    b 206f
205:
    bl ls_json_selected_rows
206:
    cbnz x0, 99f
    TELL lj_hidden
    mov x0, x22
    bl SYM(out_u64)
    TELL lj_limit
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lj_offset
    ldr x0, [x19, #LS_OFFSET]
    bl SYM(out_u64)
    cbz w26, 26f
    TELL lj_more
    b 90f
26: TELL lj_no_more
90: mov x0, #0
    b 100f
99: mov x0, #NOT_MINE
100:
    ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret
END(cmd_search)

// ls_note(LS *, uint64_t left): what `br` says on standard error where the limit cut the text
ls_note:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ADDR x21, SYM(g_ctx)
    ldr x9, [x21, #CTX_OUT_LEN]     // it is written behind the answer, and then taken off, for br says it first
    str x9, [sp, #40]
    ldr w9, [x19, #LS_FLAGS]
    tst w9, #LF_CLIENT
    b.ne 1f
    TELL lt_cut_1
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    b 2f
1:  TELL lt_left_1
    ldr x0, [x19, #LS_LIMIT]
    bl SYM(out_u64)
    TELL lt_left_2
    mov x0, x20
    bl SYM(out_u64)
2:  TELL lt_cut_2
    ldr x0, [sp, #40]
    bl SYM(out_as_note_first)
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ls_has_leftovers(x0 = SETUP *): 1 if DB leftovers exist alongside missing beads.db (matches store.S)
ls_has_leftovers:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ldp x20, x21, [x0, #SU_DIR]
    add x0, x21, #64
    bl SYM(arena_alloc)
    mov x19, x0
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x19, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x22, ls_leftovers
3:  ldrb w10, [x22]
    cbz w10, 7f
    add x11, x19, x21
4:  ldrb w10, [x22], #1
    strb w10, [x11], #1
    cbnz w10, 4b
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 3b
    tbnz x0, #63, 6f
    bl SYM(sys_close)
6:  mov x0, #1
    b 8f
7:  mov x0, #0
8:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ls_has_temp(): 1 if writable temp dir exists for --no-db (matches store.S)
ls_has_temp:
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x0, ls_tmpdir
    bl SYM(env_find)
#ifndef OS_MAC
    cbnz x0, 1f
    ADDR x0, ls_tmp
#endif
1:  cbz x0, 8f
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 8f
    mov x19, x0
    add x1, sp, #32
    bl SYM(sys_fstat)
    mov x20, x0
    mov x0, x19
    bl SYM(sys_close)
    cbnz x20, 8f
    ldrh w9, [sp, #(32 + STAT_MODE_OFF)]
    and w10, w9, #0300
    cmp w10, #0300
    b.eq 2f
    and w10, w9, #3
    cmp w10, #3
    b.ne 8f
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret

// int64_t read_failed(SETUP *): behind an issue_all that failed: `br`'s message about the line of issues.jsonl that it can't read. Its status, or
// NOT_MINE
FN(read_failed)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbnz x9, 9f
    ldr x9, [x19, #SU_CACHE]
    cbnz x9, 9f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 9f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 1f
    ldr w9, [x19, #SU_HAS_DB]
    cbnz w9, 9f
    mov x0, x19
    bl ls_has_leftovers
    cbnz x0, 9f
    mov x20, #1                     // use_preflight = 1
    b 2f
1:  bl ls_has_temp
    cbz x0, 9f
    mov x20, #0                     // use_preflight = 0
2:  ldr x0, [x19, #SU_JSONL]
    add x1, sp, #32
    bl SYM(file_map)
    cbnz x0, 9f
    mov x0, x19
    add x1, sp, #48
    bl SYM(jsonl_full_path)
    cbnz x0, 9f
    add x0, sp, #32
    add x1, sp, #48
    mov x2, x20
    bl SYM(error_jsonl)
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(read_failed)

TEXT
// What `br` calls the default view: 1 if no filter and no order is asked for, 2 if one --label is all that is, else 0
ls_only_shown:
    ldr w9, [x0, #LS_FLAGS]
    tst w9, #(LF_ALL | LF_UNASSIGNED | LF_REVERSE)
    b.ne 8f
    ldr x9, [x0, #(LS_RAW_STATES + 8)]
    ldr x10, [x0, #(LS_KINDS + 8)]
    orr x9, x9, x10
    ldr x10, [x0, #(LS_RAW_PRIOS + 8)]
    orr x9, x9, x10
    ldr x10, [x0, #LS_ASSIGNEE]
    orr x9, x9, x10
    ldr x10, [x0, #LS_TITLE_CONTAINS]
    orr x9, x9, x10
    ldr x10, [x0, #(LS_ANY + 8)]
    orr x9, x9, x10
    ldr x10, [x0, #(LS_NOT + 8)]
    orr x9, x9, x10
    ldr x10, [x0, #LS_RAW_SORT]
    orr x9, x9, x10
    cbnz x9, 8f
    ldr x9, [x0, #(LS_LABELS + 8)]
    cmp x9, #1
    b.hi 8f
    add x0, x9, #1
    ret
8:  mov x0, #0
    ret

// `br` makes room for as many issues as the limit says, 840 bytes each, before it reads one, and dies if it can't have it.
// 0, or NOT_MINE where no process has that much. Below that it depends on the machine.
ls_too_much_room:
    ldr x9, [x0, #LS_LIMIT]
    mov x10, #0x20000000
    lsl x10, x10, #8                // 2^37 rows are 2^46.7 bytes
    cmp x9, x10
    mov x0, #0
    b.lo 1f
    mov x0, #NOT_MINE
1:  ret

NOTE_STACK
