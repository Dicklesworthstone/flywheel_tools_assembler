// cmd_orphans.S (arm64): `br orphans` (cli/commands/orphans.rs): the issues that are open or in progress though a commit names them.
// `br` looks for them with a regex: (?i)\b((?:PREFIX|..)-[a-z0-9]+(?:\.[0-9]+)*)\b, the longest prefix first. or_match is that regex.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"
#include "db.h"
#include "git.h"
#include "hold.h"
#include "asked.h"

#define OR_LINE 0
#define OR_SETUP L_SIZE
#define OR_SET (OR_SETUP + SU_SIZE)
#define OR_DETAILS (OR_SET + SET_SIZE)     // u64: --details
#define OR_FIX (OR_DETAILS + 8)            // u64: --fix
#define OR_PREFIXES (OR_FIX + 8)           // STR[], the longest first, and by their bytes where they are as long
#define OR_NPREFIXES (OR_PREFIXES + 8)
#define OR_MARKS (OR_NPREFIXES + 8)        // u8[]: OM_* for each issue
#define OR_COMMITS (OR_MARKS + 8)          // OC[]: for each issue the latest commit that names it
#define OR_ROWS (OR_COMMITS + 8)           // u32[]: the issues that a commit names, by their ids
#define OR_NROWS (OR_ROWS + 8)
#define OR_LOG (OR_NROWS + 8)              // STR: what git log says
#define OR_RICH (OR_LOG + 16)              // u64: what rich_mode said
#define OR_STARTS (OR_RICH + 8)            // u8[256]: 1 for a byte that a prefix may begin with in a commit
#define OR_ALONE (OR_STARTS + 256 + 8)     // u64: 1 if --fix can't be
#define OR_WHOLE (OR_ALONE + 8)

#define OM_OPEN 1          // open or in progress, and no template
#define OM_NAMED 2         // a commit names it

#define OC_HASH 0          // STR
#define OC_SAID 16         // STR
#define OC_SIZE 32

#define PREFIXES_MOST 1000 // more than any tracker has: br's regex would grow too large some day, and that has an error of its own
#define TYPED_MOST 65536
#define TYPED_WAIT 2000    // milliseconds
#define POLLIN 1

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
TEXT_LIT or_open, "open"
TEXT_LIT or_in_progress, "in_progress"
TEXT_LIT or_none_json, "[]\n"
TEXT_LIT or_none_plain, "\342\234\223 No orphaned issues found\n"         // ✓
TEXT_LIT or_none_panel, "No orphaned issues found."
TEXT_LIT or_none_title, "Orphans"
TEXT_LIT or_js_open, "["
TEXT_LIT or_js_id, "{\"issue_id\":"
TEXT_LIT or_js_title, ",\"title\":"
TEXT_LIT or_js_status, ",\"status\":"
TEXT_LIT or_js_commit, ",\"latest_commit\":"
TEXT_LIT or_js_said, ",\"latest_commit_message\":"
TEXT_LIT or_js_close, "}"
TEXT_LIT or_js_end, "]\n"
TEXT_LIT or_comma, ","
TEXT_LIT or_head, "Orphan issues ("
TEXT_LIT or_head_end, " open/in_progress referenced in commits):\n\n"
TEXT_LIT or_state, ". ["
TEXT_LIT or_state_end, "] "
TEXT_LIT or_space, " "
TEXT_LIT or_new_line, "\n"
TEXT_LIT or_commit, "   Commit: "
TEXT_LIT or_tip, "\nSuggestion: Assign these to an epic or set a parent with br update <ID> --parent <EPIC_ID>\n"
TEXT_LIT or_fix_head, "\nInteractive close mode:\n"
TEXT_LIT or_fix_close, "Close "
TEXT_LIT or_fix_title, " ("
TEXT_LIT or_fix_ask, ")? [y/N] "
TEXT_LIT or_fix_skipped, "  Skipped "
or_yes: .asciz "yes"
or_y: .asciz "y"
or_field: .asciz "fix"
TEXT_LIT or_fix_text, "--fix is interactive and requires human text output; omit --json/--robot/TOON/--quiet"
TEXT_LIT or_no_such, " not found or not a .beads directory: "
or_io: .asciz "IO_ERROR"
TEXT_LIT or_not_utf8, "stream did not contain valid UTF-8"
TEXT_LIT or_git_quoted, "\"git\""
TEXT_LIT or_external, "External command failed: git: "
TEXT_LIT or_log_failed, "git log failed"
TEXT_LIT or_log_failed_as, "git log failed: "
or_key_command: .asciz "command"
or_key_reason: .asciz "reason"
or_rev_parse: .asciz "rev-parse"
or_toplevel: .asciz "--show-toplevel"
or_log: .asciz "log"
or_oneline: .asciz "--oneline"
or_every: .asciz "--all"
TEXT_LIT or_needs_flush, "needs_flush"
TEXT_LIT or_true, "true"

RELRO
.p2align 3
or_words_root: .quad or_rev_parse, or_toplevel, 0
or_words_log: .quad or_log, or_oneline, or_every, 0
or_error_keys: .quad or_key_command, or_key_reason

BSS_SYM(or_typed, 24, 3)           // STR: what was read of the standard input, and 1 if it was. It outlasts another run (run_keep)

TEXT

// or_word(p) -> 1 if the character there belongs to a word, as the crate regex sees it (Unicode's \w)
.p2align 2
or_word:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ldrb w9, [x0]
    tbnz w9, #7, 2f
    orr w10, w9, #32
    sub w10, w10, #'a'
    cmp w10, #26
    b.lo 7f
    sub w10, w9, #'0'
    cmp w10, #10
    b.lo 7f
    cmp w9, #'_'
    cset x0, eq
    b 9f
2:  bl SYM(uni_char)
    mov w0, w0
    bl SYM(uni_kind)
    ubfx x0, x0, #11, #1            // UN_WORD
    b 9f
7:  mov x0, #1
9:  ldp x29, x30, [sp], #16
    ret

// or_edge(p, start, end) -> 1 if a word begins or ends there (\b)
//   x19 p  x20 start  x21 end  x22 is there a word before it?
.p2align 2
or_edge:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, #0
    cmp x19, x20
    b.ls 2f
    mov x0, x19
1:  ldrb w9, [x0, #-1]!
    and w9, w9, #0xc0
    cmp w9, #0x80
    b.eq 1b                         // the text is UTF-8, so there is a first byte
    bl or_word
    mov x22, x0
2:  mov x0, #0
    cmp x19, x21
    b.hs 3f
    mov x0, x19
    bl or_word
3:  eor x0, x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// or_same(const STR *prefix, p, end) -> x0 where the text goes on behind the prefix, whose letters may be small or capital there, or 0
//   x19 the prefix from here on  x20 its end  x21 the text from here on  x22 its end  x23 the prefix's character
.p2align 2
or_same:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    ldp x19, x20, [x0]
    add x20, x19, x20
    mov x21, x1
    mov x22, x2
1:  cmp x19, x20
    b.hs 7f
    cmp x21, x22
    b.hs 8f
    ldrb w9, [x19]
    ldrb w10, [x21]
    cmp w9, w10
    b.ne 2f
    tbnz w9, #7, 3f
    add x19, x19, #1
    add x21, x21, #1
    b 1b
2:  orr w11, w9, w10
    tbnz w11, #7, 3f
    orr w9, w9, #32
    orr w10, w10, #32
    cmp w9, w10
    b.ne 8f
    sub w9, w9, #'a'
    cmp w9, #26
    b.hs 8f
    add x19, x19, #1
    add x21, x21, #1
    b 1b
3:  mov x0, x19
    bl SYM(uni_char)
    lsr x9, x0, #32
    add x19, x19, x9
    mov w0, w0
    bl SYM(uni_fold)
    mov w23, w0
    mov x0, x21
    bl SYM(uni_char)
    lsr x9, x0, #32
    add x21, x21, x9
    mov w0, w0
    bl SYM(uni_fold)
    cmp w0, w23
    b.eq 1b
8:  mov x0, #0
    b 9f
7:  mov x0, x21
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_letter(p, end) -> x0 how many bytes a character of [a-z0-9] has there, with (?i): the long s and the sign for Kelvin are among them. Or 0.
// Changes x9 and x10 (leaf)
.p2align 2
or_letter:
    cmp x0, x1
    b.hs 8f
    ldrb w9, [x0]
    orr w10, w9, #32
    sub w10, w10, #'a'
    cmp w10, #26
    b.lo 1f
    sub w10, w9, #'0'
    cmp w10, #10
    b.lo 1f
    cmp w9, #0xc5
    b.eq 2f
    cmp w9, #0xe2
    b.eq 3f
8:  mov x0, #0
    ret
1:  mov x0, #1
    ret
2:  ldrb w9, [x0, #1]               // U+017F
    cmp w9, #0xbf
    b.ne 8b
    mov x0, #2
    ret
3:  ldrb w9, [x0, #1]               // U+212A
    cmp w9, #0x84
    b.ne 8b
    ldrb w9, [x0, #2]
    cmp w9, #0xaa
    b.ne 8b
    mov x0, #3
    ret

// or_match(OR *, p, end) -> x0 the end of the id that begins there, or 0. That a word begins or ends at p is up to who calls
//   x19 the next prefix  x20 p  x21 end  x22 prefixes left  x23 here  x24 where the last .1 begins, or 0
.p2align 2
or_match:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ldr x19, [x0, #OR_PREFIXES]
    ldr x22, [x0, #OR_NPREFIXES]
    mov x20, x1
    mov x21, x2
1:  cbz x22, 8f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    bl or_same
    add x19, x19, #16
    sub x22, x22, #1
    cbz x0, 1b
    cmp x0, x21
    b.hs 1b
    ldrb w9, [x0], #1
    cmp w9, #'-'
    b.ne 1b
    mov x23, x0
    mov x24, #0
    mov x1, x21
    bl or_letter
    cbz x0, 1b
2:  add x23, x23, x0
    mov x0, x23
    mov x1, x21
    bl or_letter
    cbnz x0, 2b
3:  sub x9, x21, x23                // .1, any number of them
    cmp x9, #2
    b.lo 5f
    ldrb w9, [x23]
    cmp w9, #'.'
    b.ne 5f
    ldrb w9, [x23, #1]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 5f
    mov x24, x23
    add x23, x23, #2
4:  cmp x23, x21
    b.hs 7f
    ldrb w9, [x23]
    sub w9, w9, #'0'
    cmp w9, #10
    b.hs 3b
    add x23, x23, #1
    b 4b
5:  cmp x23, x21
    b.hs 7f
    mov x0, x23
    bl or_word
    cbz x0, 7f
    cbz x24, 1b                     // a word goes on behind it: with one letter less it would, too. Another prefix may fit
    mov x23, x24                    // but in front of a dot there is always an end
7:  mov x0, x23
    b 9f
8:  mov x0, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_found(OR *, p, n, const OC *commit): a commit names this id. Of an open issue the first one is kept, which is the latest
//   x19 OR  x20 the commit
.p2align 2
or_found:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] what the commit says, [sp, #48] the same in small letters
    mov x19, x0
    mov x20, x3
    stp x1, x2, [sp, #32]
    add x0, sp, #32
    add x1, sp, #48
    bl SYM(text_lower)
    add x0, x19, #OR_SET
    ldp x1, x2, [sp, #48]
    bl SYM(set_find)
    tbnz x0, #63, 9f
    ldr x9, [x19, #OR_MARKS]
    ldrb w10, [x9, x0]
    cmp w10, #OM_OPEN
    b.ne 9f
    mov w10, #(OM_OPEN | OM_NAMED)
    strb w10, [x9, x0]
    ldr x9, [x19, #OR_COMMITS]
    add x9, x9, x0, lsl #5          // OC_SIZE
    ldp x10, x11, [x20, #OC_HASH]
    stp x10, x11, [x9, #OC_HASH]
    ldp x10, x11, [x20, #OC_SAID]
    stp x10, x11, [x9, #OC_SAID]
    ldr x9, [x19, #OR_NROWS]
    add x9, x9, #1
    str x9, [x19, #OR_NROWS]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_scan(OR *): what the commits of OR_LOG name goes into OR_MARKS, OR_COMMITS and OR_NROWS
//   x19 OR  x20 the rest of the log  x21 its end  x22 here in what the commit says  x23 where that begins  x24 its end
.p2align 2
or_scan:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64] OC
    mov x19, x0
    ldp x20, x21, [x19, #OR_LOG]
    add x21, x20, x21
1:  cmp x20, x21
    b.hs 9f
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    mov x22, x20
    add x24, x20, x0
    mov x20, x24
    cmp x24, x21
    b.hs 2f
    add x20, x20, #1
    cmp x24, x22                    // \r\n ends a line as well
    b.ls 1b
    ldrb w9, [x24, #-1]
    cmp w9, #'\r'
    b.ne 2f
    sub x24, x24, #1
2:  mov x23, x22                    // the hash, up to the first space
3:  cmp x23, x24
    b.hs 1b
    ldrb w9, [x23], #1
    cmp w9, #' '
    b.ne 3b
    sub x9, x23, x22
    sub x9, x9, #1
    stp x22, x9, [sp, #(64 + OC_HASH)]
    sub x9, x24, x23
    stp x23, x9, [sp, #(64 + OC_SAID)]
    mov x22, x23
4:  cmp x22, x24
    b.hs 1b
    ldrb w9, [x22]
    add x10, x19, #OR_STARTS
    ldrb w9, [x10, x9]
    cbnz w9, 5f
    add x22, x22, #1
    b 4b
5:  mov x0, x22
    mov x1, x23
    mov x2, x24
    bl or_edge
    cbz x0, 6f
    mov x0, x19
    mov x1, x22
    mov x2, x24
    bl or_match
    cbz x0, 6f
    sub x2, x0, x22
    mov x1, x22
    mov x22, x0
    mov x0, x19
    add x3, sp, #64
    bl or_found
    b 4b
6:  add x22, x22, #1
    b 4b
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// or_candidates(OR *) -> x0 how many issues are open or in progress. Marks them in OR_MARKS, and OR_PREFIXES gets the prefixes of their ids and
// the tracker's own; or NOT_MINE
//   x19 OR  x20 the issue  x21 issues left  x22 its mark  x23 the prefixes  x24 how many  x25 how many are open  x26 a TALLY
.p2align 2
or_candidates:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80] STR, or where the TALLYs are
    mov x19, x0
    ldp x20, x21, [x19, #(OR_SET + S_ISSUES)]
    add x0, x21, #8
    bl SYM(arena_alloc)
    str x0, [x19, #OR_MARKS]
    mov x22, x0
    lsl x0, x21, #4
    add x0, x0, #32
    bl SYM(arena_alloc)
    mov x23, x0
    mov x24, #0
    mov x25, #0
1:  cbz x21, 4f
    ldr w9, [x20, #I_BITS]
    tst w9, #IB_TEMPLATE
    b.ne 3f
    ldp x0, x1, [x20, #I_STATUS]
    ADDR x2, or_open
    mov x9, #or_open_len
    cmp x1, x9
    b.eq 2f
    ADDR x2, or_in_progress
    mov x9, #or_in_progress_len
    cmp x1, x9
    b.ne 3f
2:  mov x9, x1
    mov x1, x2
    mov x2, x9
    bl SYM(k_equal)
    cbz x0, 3f
    mov w9, #OM_OPEN
    strb w9, [x22]
    add x25, x25, #1
    ldp x0, x1, [x20, #I_ID]
    bl SYM(id_prefix)
    cbz x0, 3f
    add x9, x23, x24, lsl #4
    ldr x10, [x20, #I_ID]
    stp x10, x0, [x9]
    add x24, x24, #1
3:  add x20, x20, #ISSUE_SIZE
    add x22, x22, #1
    sub x21, x21, #1
    b 1b
4:  cbz x25, 7f
    add x0, x19, #(OR_SETUP + SU_PREFIX)
    add x1, x19, #OR_SET
    add x2, sp, #80
    bl SYM(id_prefix_here)
    cbnz x0, 8f
    ldp x9, x10, [sp, #80]
    cbz x10, 5f
    add x11, x23, x24, lsl #4
    stp x9, x10, [x11]
    add x24, x24, #1
5:  mov x0, x23
    mov x1, x24
    add x2, sp, #80
    bl SYM(strs_tally)
    cmp x0, #PREFIXES_MOST
    b.hi 8f
    mov x24, x0
    ldr x26, [sp, #80]
    lsl x0, x0, #4
    add x0, x0, #16
    bl SYM(arena_alloc)
    stp x0, x24, [x19, #OR_PREFIXES]
    add x9, x19, #OR_STARTS         // what isn't ASCII may be a letter of a prefix: that is seen there
    mov w10, #1
    mov x11, #0xc2
51: strb w10, [x9, x11]
    add x11, x11, #1
    cmp x11, #256
    b.lo 51b
    mov x9, #0                      // each goes behind those that are as long or longer
6:  cmp x9, x24
    b.hs 7f
    ldp x10, x11, [x26, #TL_NAME]
    add x26, x26, #TL_SIZE
    add x12, x0, x9, lsl #4
61: cmp x12, x0
    b.ls 62f
    ldp x13, x14, [x12, #-16]
    cmp x14, x11
    b.hs 62f
    stp x13, x14, [x12]
    sub x12, x12, #16
    b 61b
62: stp x10, x11, [x12]
    ldrb w10, [x10]
    add x11, x19, #OR_STARTS
    mov w12, #1
    strb w12, [x11, x10]
    eor w13, w10, #32
    orr w14, w10, #32
    sub w14, w14, #'a'
    cmp w14, #26
    b.hs 63f
    strb w12, [x11, x13]
63: add x9, x9, #1
    b 6b
7:  mov x0, x25
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// or_root(C string) -> x0 the working tree around this folder, a C string, 0 if git finds none, or -1 for NOT_MINE
.p2align 2
or_root:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    // [sp, #16] STR
    ADDR x1, or_words_root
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
    ldr x1, [sp, #24]
    cbz x1, 8f
    add x0, x1, #1
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #16]
    mov x11, x0
1:  ldrb w12, [x9], #1
    cbz w12, 7f
    strb w12, [x11], #1
    subs x10, x10, #1
    b.ne 1b
    b 9f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret

// or_folder(const SETUP *) -> x0 the folder of issues.jsonl, a C string
.p2align 2
or_folder:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ldp x19, x20, [x0, #SU_JSONL]
    add x0, x20, #2
    bl SYM(arena_alloc)
1:  cbz x20, 3f                     // up to the last slash
    sub x20, x20, #1
    ldrb w9, [x19, x20]
    cmp w9, #'/'
    b.ne 1b
    cbnz x20, 2f
    mov x20, #1
2:  cmp x20, #0
    b.eq 9f
    sub x20, x20, #1
    ldrb w9, [x19, x20]
    strb w9, [x0, x20]
    b 2b
3:  mov w9, #'.'
    strb w9, [x0]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// or_git_said() -> x0 br's error for a git log that failed: its status, or NOT_MINE
//   x19 what was put out before
.p2align 2
or_git_said:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] the reason  [sp, #48] the object  [sp, #64] its two values, or the message's two parts
    add x0, sp, #32
    bl SYM(git_complained)
    cbz x0, 8f
    ldp x0, x1, [sp, #32]
    bl SYM(k_utf8)
    cbz x0, 8f
    add x0, sp, #32
    bl SYM(text_trim)
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_OUT_LEN]
    ldr x9, [sp, #40]
    cbnz x9, 1f
    SAY or_log_failed
    b 2f
1:  SAY or_log_failed_as
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
2:  mov x0, x19
    add x1, sp, #32
    bl SYM(out_taken)
    ADDR x9, or_git_quoted
    mov x10, #or_git_quoted_len
    stp x9, x10, [sp, #64]
    ldp x0, x1, [sp, #32]
    add x2, sp, #80
    bl SYM(err_jtext)
    ADDR x0, or_error_keys
    add x1, sp, #64
    mov x2, #2
    add x3, sp, #48
    bl SYM(err_ctx_object)
    ADDR x9, or_external
    mov x10, #or_external_len
    stp x9, x10, [sp, #64]
    ldp x9, x10, [sp, #32]
    stp x9, x10, [sp, #80]
    ADDR x0, or_io
    add x1, sp, #64
    mov x2, #2
    mov x3, #0
    add x4, sp, #48
    bl SYM(error_put)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// or_last_line(p, n) -> x0 1 if everything in front of the last line is UTF-8
.p2align 2
or_last_line:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    cbz x1, 2f
    sub x1, x1, #1                  // the \n at its end
1:  cbz x1, 2f
    add x9, x0, x1
    ldrb w9, [x9, #-1]
    cmp w9, #'\n'
    b.eq 2f
    sub x1, x1, #1
    b 1b
2:  bl SYM(k_utf8)
    ldp x29, x30, [sp], #16
    ret

// or_look(OR *) -> x0 0, and OR_ROWS and OR_COMMITS have what the commits name; a status behind br's error; or NOT_MINE
//   x19 OR  x20 ids  x21 how many, or issues left  x22 where the next one goes  x23 the issue  x24 its mark
.p2align 2
or_look:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    bl or_candidates
    tbnz x0, #63, 9f
    cbz x0, 9f
    add x0, x19, #OR_LINE
    bl SYM(git_clock)
    add x0, x19, #OR_SETUP
    bl or_folder
    bl or_root
    tbnz x0, #63, 9f
    cbnz x0, 1f
    ldr x0, [x19, #(OR_SETUP + SU_DIR)]
    bl or_root
    tbnz x0, #63, 9f
    cbz x0, 9f
1:  ADDR x1, or_words_log
    mov x2, #GIT_SPAWN
    add x3, x19, #OR_LOG
    bl SYM(git_run)
    tbnz x0, #63, 9f
    cbnz x0, 2f
    bl or_git_said
    b 9f
2:  ldp x0, x1, [x19, #OR_LOG]
    bl SYM(k_utf8)
    cbnz x0, 3f
    ldp x0, x1, [x19, #OR_LOG]      // br stops reading there. If git has more to say, it is chance whether that is an error to git
    bl or_last_line
    cbz x0, 8f
    ADDR x0, or_not_utf8
    mov x1, #or_not_utf8_len
    bl SYM(error_io)
    b 9f
3:  ldr x0, [x19, #(OR_SET + S_COUNT)]
    lsl x0, x0, #5                  // OC_SIZE
    bl SYM(arena_alloc)
    str x0, [x19, #OR_COMMITS]
    mov x0, x19
    bl or_scan
    ldr x21, [x19, #OR_NROWS]
    cbz x21, 7f
    lsl x0, x21, #4
    bl SYM(arena_alloc)
    mov x20, x0
    mov x22, x0
    ldp x23, x21, [x19, #(OR_SET + S_ISSUES)]
    ldr x24, [x19, #OR_MARKS]
4:  cbz x21, 5f
    ldrb w9, [x24], #1
    tbz w9, #1, 41f                 // OM_NAMED
    ldp x10, x11, [x23, #I_ID]
    stp x10, x11, [x22], #16
41: add x23, x23, #ISSUE_SIZE
    sub x21, x21, #1
    b 4b
5:  mov x0, x20
    ldr x1, [x19, #OR_NROWS]
    bl SYM(strs_sort)
    ldr x21, [x19, #OR_NROWS]
    lsl x0, x21, #2
    add x0, x0, #4
    bl SYM(arena_alloc)
    str x0, [x19, #OR_ROWS]
    mov x22, x0
6:  cbz x21, 7f
    add x0, x19, #OR_SET
    ldp x1, x2, [x20], #16
    bl SYM(set_find)
    tbnz x0, #63, 8f
    str w0, [x22], #4
    sub x21, x21, #1
    b 6b
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_none(OR *) -> x0 0 or NOT_MINE: the answer without any
.p2align 2
or_none:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 1f
    tst x9, #F_QUIET
    b.ne 8f
    ldr x9, [x0, #OR_RICH]
    cbnz x9, 2f
    SAY or_none_plain
    b 8f
1:  SAY or_none_json
    b 8f
2:  mov x0, #ST_NONE
    ADDR x1, or_none_panel
    mov x2, #or_none_panel_len
    bl SYM(txt_styled)
    mov x19, x0
    mov x0, #ST_BOLD
    ADDR x1, or_none_title
    mov x2, #or_none_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// or_row(OR *, i) -> x0 the issue in that row, x1 its commit, an OC (leaf)
.p2align 2
or_row:
    ldr x9, [x0, #OR_ROWS]
    ldr w9, [x9, x1, lsl #2]
    ldr x1, [x0, #OR_COMMITS]
    add x1, x1, x9, lsl #5
    ldr x0, [x0, #(OR_SET + S_ISSUES)]
    mov x10, #ISSUE_SIZE
    madd x0, x9, x10, x0
    ret

// or_clean(const STR *): it goes out with escapes for its control characters
.p2align 2
or_clean:
    ldp x0, x1, [x0]
    mov x2, #0
    b SYM(out_clean)

// or_json(OR *) -> x0 0 or NOT_MINE
//   x19 OR  x20 the row  x21 the issue  x22 its commit
.p2align 2
or_json:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] STR
    mov x19, x0
    mov x20, #0
    SAY or_js_open
1:  ldr x9, [x19, #OR_NROWS]
    cmp x20, x9
    b.hs 3f
    cbz x20, 2f
    SAY or_comma
2:  mov x0, x19
    mov x1, x20
    bl or_row
    mov x21, x0
    mov x22, x1
    SAY or_js_id
    ldp x0, x1, [x21, #I_ID]
    bl SYM(out_quoted)
    SAY or_js_title
    mov x0, x21
    mov x1, #I_TITLE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    bl SYM(out_quoted)
    SAY or_js_status
    ldp x0, x1, [x21, #I_STATUS]
    bl SYM(out_quoted)
    SAY or_js_commit
    ldp x0, x1, [x22, #OC_HASH]
    bl SYM(out_quoted)
    SAY or_js_said
    ldp x0, x1, [x22, #OC_SAID]
    bl SYM(out_quoted)
    SAY or_js_close
    add x20, x20, #1
    b 1b
3:  SAY or_js_end
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_plain(OR *) -> x0 0 or NOT_MINE
//   x19 OR  x20 the row  x21 the issue  x22 its commit
.p2align 2
or_plain:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] STR
    mov x19, x0
    mov x20, #0
    SAY or_head
    ldr x0, [x19, #OR_NROWS]
    bl SYM(out_u64)
    SAY or_head_end
1:  ldr x9, [x19, #OR_NROWS]
    cmp x20, x9
    b.hs 8f
    mov x0, x19
    mov x1, x20
    bl or_row
    mov x21, x0
    mov x22, x1
    add x20, x20, #1
    mov x0, x20
    bl SYM(out_u64)
    SAY or_state
    ldp x0, x1, [x21, #I_STATUS]
    bl SYM(out_bytes)
    SAY or_state_end
    add x0, x21, #I_ID
    bl or_clean
    SAY or_space
    mov x0, x21
    mov x1, #I_TITLE
    add x2, sp, #48
    bl SYM(issue_text)
    cbnz x0, 9f
    add x0, sp, #48
    bl or_clean
    SAY or_new_line
    ldr x9, [x19, #OR_DETAILS]
    cbz x9, 1b
    SAY or_commit
    add x0, x22, #OC_HASH
    bl or_clean
    SAY or_space
    add x0, x22, #OC_SAID
    bl or_clean
    SAY or_new_line
    b 1b
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_table(OR *) -> x0 0 or NOT_MINE: at a terminal
//   x19 OR  x20 the row  x21 the contexts, or 0  x22 the commit  x23 what was put out before
.p2align 2
or_table:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x21, #0
    ldr x9, [x19, #OR_DETAILS]
    cbz x9, 5f
    ldr x0, [x19, #OR_NROWS]
    lsl x0, x0, #4
    bl SYM(arena_alloc)
    mov x21, x0
    mov x20, #0
1:  ldr x9, [x19, #OR_NROWS]
    cmp x20, x9
    b.hs 5f
    mov x0, x19
    mov x1, x20
    bl or_row
    mov x22, x1
    ldp x0, x1, [x22, #OC_SAID]     // rich makes columns of tabs, and the table here doesn't
2:  cbz x1, 3f
    ldrb w9, [x0], #1
    sub x1, x1, #1
    cmp w9, #'\t'
    b.ne 2b
    mov x0, #NOT_MINE
    b 9f
3:  ADDR x9, SYM(g_ctx)
    ldr x23, [x9, #CTX_OUT_LEN]
    ldp x0, x1, [x22, #OC_HASH]
    bl SYM(out_bytes)
    SAY or_space
    ldp x0, x1, [x22, #OC_SAID]
    bl SYM(out_bytes)
    mov x0, x23
    add x1, x21, x20, lsl #4
    bl SYM(out_taken)
    add x20, x20, #1
    b 1b
5:  add x0, x19, #OR_SET
    ldr x1, [x19, #OR_ROWS]
    ldr x2, [x19, #OR_NROWS]
    mov x3, x21
    bl SYM(orphans_view)
    cbnz x0, 9f
    SAY or_tip
    mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_flag_row(const DB_ROW *, 0) -> 1 for a row of `metadata` that says needs_flush = true, else 0 (tree_walk)
//   x19 the row
.p2align 2
or_flag_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #24] a DB_VAL
    mov x19, x0
    mov x1, #0
    add x2, sp, #24
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(24 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x2, [sp, #(24 + DV_PTR)]
    mov x9, #or_needs_flush_len
    cmp x2, x9
    b.ne 8f
    ADDR x1, or_needs_flush
    bl SYM(k_equal)
    cbz x0, 8f
    mov x0, x19
    mov x1, #1
    add x2, sp, #24
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #(24 + DV_TYPE)]
    cmp x9, #DB_VAL_TEXT
    b.ne 8f
    ldp x0, x2, [sp, #(24 + DV_PTR)]
    mov x9, #or_true_len
    cmp x2, x9
    b.ne 8f
    ADDR x1, or_true
    bl SYM(k_equal)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_any_row(const DB_ROW *, 0) -> 1 (tree_walk)
.p2align 2
or_any_row:
    mov x0, #1
    ret

// or_unflushed(SETUP *) -> x0 0 if br has nothing to export behind --fix, which counts as a write, or NOT_MINE
//   x19 SETUP  x20 DB
.p2align 2
or_unflushed:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    bl SYM(setup_no_db)
    cbnz x0, 7f
    bl SYM(setup_no_auto_flush)
    cbnz x0, 7f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 8f
    ldr x20, [x19, #SU_OPENED]
    cbz x20, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_DIRTY]
    ADDR x2, or_any_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 8f
    mov x0, x20
    ldr w1, [x20, #DB_ROOT_METADATA]
    ADDR x2, or_flag_row
    mov x3, #0
    bl SYM(tree_walk)
    cbnz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// or_type(uint64_t lines) -> x0 0 and or_typed, or NOT_MINE: so many lines of the standard input, or all of it. br reads a line at a time and
// closes the issue then. Closing isn't here yet, so this has to know all answers before anything is put out, and it doesn't wait long for them.
//   x19 lines  x20 where they are  x21 how many bytes
.p2align 2
or_type:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] struct pollfd
    mov x19, x0
    ADDR x9, SYM(or_typed)
    ldr x9, [x9, #16]
    cbnz x9, 7f                     // by the run before this one
    mov x0, #0
    bl SYM(sys_isatty)
    cmp x0, #1
    b.eq 8f
    mov x0, #TYPED_MOST
    bl SYM(arena_alloc)
    mov x20, x0
    mov x21, #0
1:  mov w9, #0
    mov w10, #POLLIN                // events, and nothing in revents
    stp w9, w10, [sp, #48]
    add x0, sp, #48
    mov x1, #1
    mov x2, #TYPED_WAIT
    bl SYM(sys_poll)
    cmp x0, #0
    b.le 8f
    mov x2, #TYPED_MOST
    subs x2, x2, x21
    b.eq 8f
    mov x0, #0
    add x1, x20, x21
    bl SYM(sys_read)
    tbnz x0, #63, 8f
    cbz x0, 6f
    add x9, x20, x21
    add x21, x21, x0
2:  ldrb w10, [x9], #1
    cmp w10, #'\n'
    b.ne 3f
    subs x19, x19, #1
    b.eq 6f
3:  subs x0, x0, #1
    b.ne 2b
    b 1b
6:  ADDR x0, SYM(or_typed)
    mov x9, #1
    stp x20, x21, [x0]
    str x9, [x0, #16]
    mov x1, #24
    bl SYM(run_keep)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// or_fix(OR *, uint64_t says) -> x0 0 or NOT_MINE: the questions of --fix, and the answers. says 0: only looks whether each of them means no
//   x19 OR  x20 the row  x21 the rest of what was typed  x22 its end  x23 says  x24 the issue  x25 is this answer a text?
.p2align 2
or_fix:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    // [sp, #80] STR
    mov x19, x0
    mov x23, x1
    mov x20, #0
    ADDR x9, SYM(or_typed)
    ldp x21, x22, [x9]
    add x22, x21, x22
    cbz x23, 1f
    SAY or_fix_head
1:  ldr x9, [x19, #OR_NROWS]
    cmp x20, x9
    b.hs 7f
    mov x0, x19
    mov x1, x20
    bl or_row
    mov x24, x0
    add x20, x20, #1
    mov x0, x21
    sub x1, x22, x21
    str x21, [sp, #80]
    mov x9, #0
    cbz x1, 2f
    bl SYM(k_line)
    add x21, x21, x0
    mov x9, x0
    cmp x21, x22
    cinc x21, x21, lo               // behind the \n
2:  str x9, [sp, #88]
    ldp x0, x1, [sp, #80]
    bl SYM(k_utf8)
    mov x25, x0
    cbnz x23, 4f
    cbz x25, 1b
    add x0, sp, #80
    bl SYM(text_trim)
    add x0, sp, #80
    add x1, sp, #80
    bl SYM(text_lower)
    ldp x0, x1, [sp, #80]
    ADDR x2, or_y
    bl SYM(text_is)
    cbnz x0, 8f
    ldp x0, x1, [sp, #80]
    ADDR x2, or_yes
    bl SYM(text_is)
    cbnz x0, 8f
    b 1b
4:  SAY or_fix_close
    add x0, x24, #I_ID
    bl or_clean
    SAY or_fix_title
    mov x0, x24
    mov x1, #I_TITLE
    add x2, sp, #80
    bl SYM(issue_text)
    cbnz x0, 9f
    add x0, sp, #80
    bl or_clean
    SAY or_fix_ask
    cbz x25, 1b                     // an answer that isn't UTF-8 is an error to read_line, and br says nothing then
    SAY or_fix_skipped
    add x0, x24, #I_ID
    bl or_clean
    SAY or_new_line
    b 1b
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// or_no_tracker() -> x0 1 if setup_open failed since there is no tracker here at all, which is no error for br orphans. Then its error is gone
//   x19 the error that setup_open left  x20 g_ctx
.p2align 2
or_no_tracker:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x20, SYM(g_ctx)
    ldr x19, [x20, #CTX_FAULT]
    cbz x19, 8f
    ldr x21, [x20, #CTX_OUT_LEN]
    bl SYM(error_not_initialized)
    mov x1, x21
    bl SYM(fault_keep)
    ldr x9, [x20, #CTX_FAULT]
    str x19, [x20, #CTX_FAULT]
    ldr x10, [x9, #FT_STATUS]
    ldr x11, [x19, #FT_STATUS]
    cmp x10, x11
    b.ne 8f
    ldp x0, x2, [x9, #FT_NOTE]
    ldp x1, x3, [x19, #FT_NOTE]
    cmp x2, x3
    b.ne 8f
    cbz x2, 1f
    str x9, [sp, #40]
    bl SYM(k_equal)
    cbz x0, 8f
    ldr x9, [sp, #40]
1:  ldp x0, x2, [x9, #FT_OUT]
    ldp x1, x3, [x19, #FT_OUT]
    cmp x2, x3
    b.ne 8f
    cbz x2, 2f
    bl SYM(k_equal)
    cbz x0, 8f
2:  str xzr, [x20, #CTX_FAULT]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// or_fix_refused() -> x0 0, or br's error for --fix without anybody who could be asked: its status
.p2align 2
or_fix_refused:
    ADDR x0, or_field
    ADDR x1, or_fix_text
    mov x2, #or_fix_text_len
    b SYM(error_validation)

// or_locks(OR *) -> x0 0, or a status: with --fix br has the locks of a write from its beginning, and makes their files, without a database, too
// (with one, read_begin has made them)
.p2align 2
or_locks:
    ldr x9, [x0, #OR_FIX]
    cbz x9, 8f
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    str x20, [sp, #24]
    mov x20, #HOLD_NO_DB
    bl SYM(setup_no_db)
    cbz x0, 5f
    add x0, x19, #OR_SETUP
    bl SYM(nodb_merge_waits)
    cbnz x0, 9f
    b 1f
5:
    ldr w9, [x19, #(OR_SETUP + SU_HAS_DB)]
    cbnz w9, 7f
    bl SYM(setup_config_stops)      // no database has been made, then
    cbnz x0, 6f
    bl SYM(setup_no_auto_flush)     // or none is made for the one who wanted an answer that --fix doesn't have
    cbz x0, 7f
    ldr x9, [x19, #OR_ALONE]
    cbz x9, 7f
6:  mov x20, #HOLD_TWO
1:  mov x0, #H_SIZE
    bl SYM(arena_alloc)
    mov x2, x0
    add x0, x19, #OR_SETUP
    mov x1, x20
    bl SYM(hold_take)               // the end of the program gives them back
    b 9f
7:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
8:  mov x0, #0
    ret

// int64_t cmd_orphans(void)
//   x19 OR  x20 1 if --fix can't be: the answer is for a program, or for nobody
FN(cmd_orphans)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x0, #OR_WHOLE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_ORPHANS
    add x1, x19, #OR_LINE
    bl SYM(asked_line)
    cbnz x0, 99f
    add x0, x19, #OR_LINE
    mov w1, #OPT_DETAILS
    bl SYM(line_flag)
    str x0, [x19, #OR_DETAILS]
    add x0, x19, #OR_LINE
    mov w1, #OPT_FIX
    bl SYM(line_flag)
    str x0, [x19, #OR_FIX]
    mov x20, #0
    cbnz x0, 12f
    ADDR x9, SYM(g_sync)            // only --fix takes .sync.lock at its end
    mov x10, #1
    str x10, [x9, #16]
12:
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    mov x10, #(F_JSON | F_QUIET)
    tst x9, x10
    b.eq 1f
    ldr x9, [x19, #OR_FIX]
    cmp x9, #0
    cset x20, ne
    b 2f
1:  bl SYM(rich_mode)
    tbnz x0, #63, 99f
    str x0, [x19, #OR_RICH]
2:  str x20, [x19, #OR_ALONE]
    cbz x20, 25f
    ADDR x0, or_fix_refused
    mov x1, x19
    bl SYM(setup_words)
25: add x0, x19, #OR_SETUP
    bl SYM(setup_open)
    cbz x0, 3f
    cmp x0, #NOT_MINE
    b.ne 99f
    cbnz x20, 23f                   // --fix
    bl SYM(setup_no_auto_import)    // with both of these it takes the lease alone
    cbz x0, 21f
    bl SYM(setup_no_auto_flush)
    cbnz x0, 23f
21:
    add x0, x19, #OR_SETUP
    bl SYM(file_look_refused)
    cmp x0, #NOT_MINE
    b.ne 99f
23: bl or_no_tracker
    cbz x0, 22f
    cbnz x20, 20f
    b 10f
22: cbz x20, 98f                    // a --db that names no tracker is an error of the search, and br looks at --fix before it searches
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FAULT]
    cbz x9, 98f
    ldp x0, x1, [x9, #FT_NOTE]
    cbnz x1, 23f
    ldp x0, x1, [x9, #FT_OUT]
    cbz x1, 98f
23: ADDR x2, or_no_such
    mov x3, #or_no_such_len
    bl SYM(k_has)
    cbz x0, 98f
    ADDR x9, SYM(g_ctx)
    str xzr, [x9, #CTX_FAULT]
    b 20f

3:  cbnz x20, 21f                   // br looks at its options before it opens a database
    add x0, x19, #OR_SETUP
    add x1, x19, #OR_SET
    bl SYM(issue_all)
    cbz x0, 5f
    add x0, x19, #OR_SETUP
    bl SYM(read_failed)
    b 99f
5:  ldr x9, [x19, #OR_FIX]
    cbz x9, 6f
    add x0, x19, #OR_SETUP
    bl or_unflushed
    cbnz x0, 99f
6:  add x0, x19, #OR_SETUP
    bl SYM(config_refused)
    cbnz x0, 99f
    mov x0, x19
    bl or_look
    cbnz x0, 99f
    ldr x0, [x19, #OR_NROWS]
    cbz x0, 11f
    ldr x9, [x19, #OR_FIX]
    cbz x9, 7f
    bl or_type
    cbnz x0, 99f
    mov x0, x19
    mov x1, #0
    bl or_fix
    cbnz x0, 99f
    mov x0, x19
    bl or_locks
    cbnz x0, 99f
7:  ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 30f
    tst x9, #F_QUIET
    b.ne 96f
    ldr x9, [x19, #OR_RICH]
    mov x0, x19
    cbnz x9, 40f
    bl or_plain
    b 42f
40: bl or_table
42: cbnz x0, 99f
    ldr x9, [x19, #OR_FIX]
    cbz x9, 96f
    mov x0, x19
    mov x1, #1
    bl or_fix
    b 99f

11: mov x0, x19
    bl or_locks
    cbnz x0, 99f
10: mov x0, x19
    bl or_none
    b 99f
21: mov x0, x19
    bl or_locks
    cbnz x0, 99f
20: bl or_fix_refused
    b 99f
30: mov x0, x19
    bl or_json
    b 99f

96: mov x0, #0
    b 99f
98: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(cmd_orphans)

NOTE_STACK
