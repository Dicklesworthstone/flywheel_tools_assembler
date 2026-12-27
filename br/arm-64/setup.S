// setup.S (arm64): finds .beads upwards from cwd, validates environment and tracker files,
// and fills SETUP (paths NUL-terminated in the arena). Any env var, config key, metadata override,
// redirect, policy, route, town, symlink, or worktree .git file that could change br's answer -> NOT_MINE.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"

#define S_IFMT  0xF000
#define S_IFDIR 0x4000
#define S_IFREG 0x8000
#define S_IWUSR 0x0080
#define E_NOTDIR 20
#define MAX_DEPTH 64

TEXT

// Load st_mode from stat buffer in `reg` into w0
.macro LOAD_MODE dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_MODE_OFF]
#else
    ldr \dst, [\base, #STAT_MODE_OFF]
#endif
.endm

// and its number of names
.macro LOAD_LINKS dst, base
#ifdef OS_MAC
    ldrh \dst, [\base, #STAT_LINKS_OFF]
#else
    ldr \dst, [\base, #STAT_LINKS_OFF]
#endif
.endm

// s_utf8_len(x0 = C string): byte length if valid UTF-8 (RFC 3629), or -1
s_utf8_len:
    mov x1, x0
1:  ldrb w2, [x0]
    cbz w2, 9f
    tbz w2, #7, 2f
    cmp w2, #0xC2
    b.lo 8f
    cmp w2, #0xDF
    b.hi 3f
    ldrb w3, [x0, #1]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #2
    b 1b
2:  add x0, x0, #1
    b 1b
3:  cmp w2, #0xEF
    b.hi 5f
    ldrb w3, [x0, #1]
    cmp w2, #0xE0
    b.ne 31f
    cmp w3, #0xA0
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 33f
31: cmp w2, #0xED
    b.ne 32f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x9F
    b.hi 8f
    b 33f
32: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
33: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #3
    b 1b
5:  cmp w2, #0xF4
    b.hi 8f
    ldrb w3, [x0, #1]
    cmp w2, #0xF0
    b.ne 51f
    cmp w3, #0x90
    b.lo 8f
    cmp w3, #0xBF
    b.hi 8f
    b 53f
51: cmp w2, #0xF4
    b.ne 52f
    cmp w3, #0x80
    b.lo 8f
    cmp w3, #0x8F
    b.hi 8f
    b 53f
52: and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
53: ldrb w3, [x0, #2]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    ldrb w3, [x0, #3]
    and w4, w3, #0xC0
    cmp w4, #0x80
    b.ne 8f
    add x0, x0, #4
    b 1b
8:  mov x0, #-1
    ret
9:  sub x0, x0, x1
    ret

// s_starts(x0 = str, x1 = prefix C string): 1 if str starts with prefix, else 0
s_starts:
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq 1b
    mov x0, #0
    ret
2:  mov x0, #1
    ret

// s_memeq_c(x0 = ptr, x1 = len, x2 = C string): 1 if equal, else 0
s_memeq_c:
1:  ldrb w3, [x2], #1
    cbz x1, 2f
    ldrb w4, [x0], #1
    sub x1, x1, #1
    cbz w3, 3f
    cmp w3, w4
    b.eq 1b
3:  mov x0, #0
    ret
2:  cmp w3, #0
    cset x0, eq
    ret

// s_copy_c(x0 = dst, x1 = src C string): copies including NUL, returns dst pointer at NUL
s_copy_c:
1:  ldrb w2, [x1], #1
    strb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, #1
    ret

// s_copy_n(x0 = dst, x1 = src, x2 = len): copies len bytes, returns dst + len
s_copy_n:
    cbz x2, 2f
1:  ldrb w3, [x1], #1
    strb w3, [x0], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret

// s_map_reg(x0 = path, w1 = open_flags, x2 = STR *out):
// Opens `path`, verifies S_IFREG, mmaps if non-empty, closes fd.
// Returns 0 = mapped, 1 = ENOENT, -1 = error / non-regular / symlink.
s_map_reg:
    stp x29, x30, [sp, #-(48 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x2
    stp xzr, xzr, [x19]
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq 6f
    tbnz x0, #63, 8f
    mov x20, x0                     // fd
    add x1, sp, #48
    bl SYM(sys_fstat)
    tbnz x0, #63, 7f
    add x9, sp, #48
    LOAD_MODE w2, x9
    and w2, w2, #S_IFMT
    cmp w2, #S_IFREG
    b.ne 7f
    ldr x21, [sp, #(48 + STAT_SIZE_OFF)]
    cbz x21, 5f
    mov x0, x21
    mov x1, #PROT_READ
    mov x2, #MAP_PRIVATE
    mov x3, x20
    bl SYM(sys_mmap)
    tbnz x0, #63, 7f
    stp x0, x21, [x19]
5:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 9f
6:  mov x0, #1
    b 9f
7:  mov x0, x20
    bl SYM(sys_close)
8:  mov x0, #-1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + STAT_STRUCT)
    ret

// s_skip_ws(x0 = cur, x1 = end): skips JSON ASCII whitespace (' ', '\t', '\n', '\r'), returns new cur
s_skip_ws:
1:  cmp x0, x1
    b.hs 2f
    ldrb w2, [x0]
    cmp w2, #' '
    b.eq 11f
    cmp w2, #'\t'
    b.eq 11f
    cmp w2, #'\n'
    b.eq 11f
    cmp w2, #'\r'
    b.ne 2f
11: add x0, x0, #1
    b 1b
2:  ret

// s_read_plain_jstr(x0 = cur, x1 = end): reads a plain ASCII JSON string (no escapes, no controls, < 128).
// Returns x0 = new cur (past closing '"'), x1 = str ptr, x2 = str len; or x0 = 0 on failure.
s_read_plain_jstr:
    cmp x0, x1
    b.hs 8f
    ldrb w3, [x0]
    cmp w3, #'"'
    b.ne 8f
    add x0, x0, #1
    mov x4, x0                      // start
1:  cmp x0, x1
    b.hs 8f
    ldrb w3, [x0]
    cmp w3, #'"'
    b.eq 2f
    cmp w3, #'\\'
    b.eq 8f
    cmp w3, #0x20
    b.lo 8f
    cmp w3, #0x7F
    b.hs 8f
    add x0, x0, #1
    b 1b
2:  sub x2, x0, x4                  // len
    add x0, x0, #1                  // past '"'
    mov x1, x4                      // ptr
    ret
8:  mov x0, #0
    ret

// s_check_metadata(x0 = ptr, x1 = len): 0 if metadata.json uses only default database/jsonl_export/backend/retention,
// else NOT_MINE. Never reads past ptr + len.
s_check_metadata:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]

    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, #0                     // seen keys mask (0=database, 1=jsonl_export, 2=backend, 3=deletions_retention_days)

    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .cm_fail
    ldrb w0, [x19]
    cmp w0, #'{'
    b.ne .cm_fail
    add x19, x19, #1

    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .cm_fail
    ldrb w0, [x19]
    cmp w0, #'}'
    b.eq .cm_end_obj

.cm_pair:
    // Read key string
    mov x0, x19
    mov x1, x20
    bl s_read_plain_jstr
    cbz x0, .cm_fail
    mov x19, x0
    mov x22, x1                     // key ptr
    mov x23, x2                     // key len

    // Expect ':'
    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .cm_fail
    ldrb w0, [x19]
    cmp w0, #':'
    b.ne .cm_fail
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0

    // Match key
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_database
    bl s_memeq_c
    cbz x0, .cm_k_jsonl
    tbnz x21, #0, .cm_fail
    orr x21, x21, #1
    mov x0, x19
    mov x1, x20
    bl s_read_plain_jstr
    cbz x0, .cm_fail
    mov x19, x0
    cbz x2, .cm_after_val           // "" -> default beads.db
    mov x0, x1
    mov x1, x2
    ADDR x2, mval_beads_db
    bl s_memeq_c
    cbz x0, .cm_fail
    b .cm_after_val

.cm_k_jsonl:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_jsonl
    bl s_memeq_c
    cbz x0, .cm_k_backend
    tbnz x21, #1, .cm_fail
    orr x21, x21, #2
    mov x0, x19
    mov x1, x20
    bl s_read_plain_jstr
    cbz x0, .cm_fail
    mov x19, x0
    cbz x2, .cm_after_val           // "" -> default issues.jsonl
    mov x0, x1
    mov x1, x2
    ADDR x2, mval_issues_jsonl
    bl s_memeq_c
    cbz x0, .cm_fail
    b .cm_after_val

.cm_k_backend:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_backend
    bl s_memeq_c
    cbz x0, .cm_k_ret
    tbnz x21, #2, .cm_fail
    orr x21, x21, #4
    // Accept null or "sqlite"
    sub x3, x20, x19
    cmp x3, #4
    b.lo 1f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 1f
    add x19, x19, #4
    b .cm_after_val
1:  mov x0, x19
    mov x1, x20
    bl s_read_plain_jstr
    cbz x0, .cm_fail
    mov x19, x0
    mov x0, x1
    mov x1, x2
    ADDR x2, mval_sqlite
    bl s_memeq_c
    cbz x0, .cm_fail
    b .cm_after_val

.cm_k_ret:
    mov x0, x22
    mov x1, x23
    ADDR x2, mkey_retention
    bl s_memeq_c
    cbz x0, .cm_fail
    tbnz x21, #3, .cm_fail
    orr x21, x21, #8
    // Accept null or 0
    sub x3, x20, x19
    cmp x3, #4
    b.lo 2f
    mov x0, x19
    mov x1, #4
    ADDR x2, lit_null
    bl s_memeq_c
    cbz x0, 2f
    add x19, x19, #4
    b .cm_after_val
2:  cmp x19, x20
    b.hs .cm_fail
    ldrb w0, [x19]
    cmp w0, #'0'
    b.ne .cm_fail
    add x19, x19, #1
    // Ensure next byte isn't a digit, '.', 'e', 'E'
    cmp x19, x20
    b.hs .cm_after_val
    ldrb w0, [x19]
    sub w1, w0, #'0'
    cmp w1, #9
    b.ls .cm_fail
    cmp w0, #'.'
    b.eq .cm_fail
    orr w1, w0, #0x20
    cmp w1, #'e'
    b.eq .cm_fail

.cm_after_val:
    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0
    cmp x19, x20
    b.hs .cm_fail
    ldrb w0, [x19]
    cmp w0, #','
    b.eq 3f
    cmp w0, #'}'
    b.eq .cm_end_obj
    b .cm_fail
3:  add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    mov x19, x0
    b .cm_pair

.cm_end_obj:
    add x19, x19, #1
    mov x0, x19
    mov x1, x20
    bl s_skip_ws
    cmp x0, x20
    b.ne .cm_fail
    mov x0, #0
    b .cm_ret
.cm_fail:
    mov x0, #NOT_MINE
.cm_ret:
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// s_key_is_prefix(x0 = key ptr, x1 = key len): 1 if lowercased (with '-'->'_') is "issue_prefix" or "prefix", else 0
s_key_is_prefix:
    cmp x1, #12
    b.eq 1f
    cmp x1, #6
    b.eq 2f
    mov x0, #0
    ret
1:  ADDR x2, ckey_issue_prefix
    b 3f
2:  ADDR x2, ckey_prefix
3:  cbz x1, 5f
    ldrb w3, [x0], #1
    ldrb w4, [x2], #1
    cmp w3, #'A'
    b.lo 31f
    cmp w3, #'Z'
    b.hi 31f
    add w3, w3, #32
31: cmp w3, #'-'
    b.ne 32f
    mov w3, #'_'
32: cmp w3, w4
    b.ne 4f
    sub x1, x1, #1
    b 3b
4:  mov x0, #0
    ret
5:  mov x0, #1
    ret

// s_is_yaml_special(x0 = ptr, x1 = len): 1 if YAML null/bool word (case-insensitive) or ~, else 0
s_is_yaml_special:
    cmp x1, #1
    b.ne 1f
    ldrb w2, [x0]
    cmp w2, #'~'
    cset x0, eq
    ret
1:  // Check lowercase match against null, true, false, yes, no, on, off
    cmp x1, #5
    b.hi 9f
    // Pack up to 5 lowercased bytes into x3
    mov x3, #0
    mov x4, #0
2:  cmp x4, x1
    b.hs 3f
    ldrb w2, [x0, x4]
    cmp w2, #'A'
    b.lo 21f
    cmp w2, #'Z'
    b.hi 21f
    add w2, w2, #32
21: lsl x5, x4, #3
    lsl x2, x2, x5
    orr x3, x3, x2
    add x4, x4, #1
    b 2b
3:  cmp x1, #2
    b.ne 4f
    mov w4, #0x6F6E                 // "no"
    cmp x3, x4
    b.eq 8f
    mov w4, #0x6E6F                 // "on"
    cmp x3, x4
    b.eq 8f
    b 9f
4:  cmp x1, #3
    b.ne 5f
    mov w4, #0x6579                 // "yes" = 0x736579
    movk w4, #0x73, lsl #16
    cmp x3, x4
    b.eq 8f
    mov w4, #0x666F                 // "off" = 0x66666F
    movk w4, #0x66, lsl #16
    cmp x3, x4
    b.eq 8f
    b 9f
5:  cmp x1, #4
    b.ne 6f
    mov w4, #0x756E                 // "null" = 0x6C6C756E
    movk w4, #0x6C6C, lsl #16
    cmp x3, x4
    b.eq 8f
    mov w4, #0x7274                 // "true" = 0x65757274
    movk w4, #0x6575, lsl #16
    cmp x3, x4
    b.eq 8f
    b 9f
6:  // len == 5: "false" = 0x65736C6166
    mov x4, #0x6166
    movk x4, #0x736C, lsl #16
    movk x4, #0x65, lsl #32
    cmp x3, x4
    b.eq 8f
9:  mov x0, #0
    ret
8:  mov x0, #1
    ret

// s_is_yaml_null(x0 = ptr, x1 = len): leaf; 1 if "~", "null", "Null", "NULL", else 0
s_is_yaml_null:
    cmp x1, #1
    b.ne 1f
    ldrb w2, [x0]
    cmp w2, #'~'
    cset x0, eq
    ret
1:  cmp x1, #4
    b.ne 2f
    ldr w2, [x0]
    mov w3, #0x756E                 // "null" = 0x6C6C756E
    movk w3, #0x6C6C, lsl #16
    cmp w2, w3
    b.eq 3f
    mov w3, #0x754E                 // "Null" = 0x6C6C754E
    movk w3, #0x6C6C, lsl #16
    cmp w2, w3
    b.eq 3f
    mov w3, #0x554E                 // "NULL" = 0x4C4C554E
    movk w3, #0x4C4C, lsl #16
    cmp w2, w3
    b.eq 3f
2:  mov x0, #0
    ret
3:  mov x0, #1
    ret

// s_parse_config(x0 = ptr, x1 = len, x2 = STR *out_prefix):
// Accepts blank/comment lines and at most one top-level issue_prefix / issue-prefix / prefix key.
// Rejects non-ASCII, non-printable controls, lone CR, leading tabs, duplicate keys, any other key,
// complex YAML syntax, or unusable prefixes -> NOT_MINE.
s_parse_config:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]

    mov x19, x0                     // cur
    add x20, x0, x1                 // end
    mov x21, x2                     // out_prefix
    mov x22, #0                     // seen_prefix_key

    // First verify every byte is printable ASCII (0x20..0x7E, '\t', '\n', or '\r' immediately before '\n')
    mov x3, x19
.pc_scan:
    cmp x3, x20
    b.hs .pc_line
    ldrb w4, [x3]
    cmp w4, #0x7F
    b.hs .pc_fail
    cmp w4, #0x20
    b.hs .pc_scan_next
    cmp w4, #'\t'
    b.eq .pc_scan_next
    cmp w4, #'\n'
    b.eq .pc_scan_next
    cmp w4, #'\r'
    b.ne .pc_fail
    add x5, x3, #1
    cmp x5, x20
    b.hs .pc_fail                   // lone '\r' at EOF
    ldrb w5, [x5]
    cmp w5, #'\n'
    b.ne .pc_fail                   // lone '\r' not followed by '\n'
.pc_scan_next:
    add x3, x3, #1
    b .pc_scan

.pc_line:
    cmp x19, x20
    b.hs .pc_ok
    mov x23, x19                    // line_start
    // Find '\n' or end
1:  cmp x19, x20
    b.hs 2f
    ldrb w4, [x19]
    cmp w4, #'\n'
    b.eq 21f
    add x19, x19, #1
    b 1b
21: mov x24, x19                    // line_end (before '\n')
    add x19, x19, #1                // advance cur past '\n'
    b 22f
2:  mov x24, x19                    // line_end = end
22: // Strip trailing '\r' if present
    cmp x24, x23
    b.ls 23f
    ldrb w4, [x24, #-1]
    cmp w4, #'\r'
    b.ne 23f
    sub x24, x24, #1

23: // Skip leading spaces; tab after leading spaces is invalid YAML
    mov x3, x23
3:  cmp x3, x24
    b.hs .pc_line                   // blank line
    ldrb w4, [x3]
    cmp w4, #' '
    b.ne 31f
    add x3, x3, #1
    b 3b
31: cmp w4, #'\t'
    b.eq .pc_fail                   // leading tab
    cmp w4, #'#'
    b.eq .pc_line                   // comment line

    // Non-blank, non-comment line: must start at indent 0
    cmp x3, x23
    b.ne .pc_fail
    // Reject YAML indicators / document markers at start of key
    cmp w4, #'A'
    b.lo .pc_fail
    cmp w4, #'Z'
    b.ls 4f
    cmp w4, #'a'
    b.lo .pc_fail
    cmp w4, #'z'
    b.hi .pc_fail

4:  // Find ':' followed by ' ' or EOL (reject ':\t')
    mov x5, x23
41: cmp x5, x24
    b.hs .pc_fail
    ldrb w4, [x5]
    cmp w4, #':'
    b.eq 42f
    cmp w4, #'\t'
    b.eq .pc_fail
    cmp w4, #'#'
    b.eq .pc_fail
    add x5, x5, #1
    b 41b
42: add x6, x5, #1
    cmp x6, x24
    b.hs 43f                        // ':' at EOL
    ldrb w4, [x6]
    cmp w4, #' '
    b.eq 43f
    cmp w4, #'\t'
    b.eq .pc_fail                   // colon-tab rejected by YAML parser
    add x5, x5, #1
    b 41b

43: // Key is [x23 .. x5), trim trailing spaces
    mov x25, x5                     // key_end
44: cmp x25, x23
    b.ls .pc_fail
    ldrb w4, [x25, #-1]
    cmp w4, #' '
    b.ne 45f
    sub x25, x25, #1
    b 44b
45: // Check if key is issue_prefix / issue-prefix / prefix
    mov x0, x23
    sub x1, x25, x23
    bl s_key_is_prefix
    cbz x0, .pc_fail                // any other key -> NOT_MINE
    cbnz x22, .pc_fail              // duplicate prefix key -> NOT_MINE
    mov x22, #1

    // Parse value in [x5 + 1 .. x24)
    add x25, x5, #1                 // val_start
    // Trim leading spaces/tabs
5:  cmp x25, x24
    b.hs .pc_line                   // empty after colon -> null (no prefix)
    ldrb w4, [x25]
    cmp w4, #' '
    b.eq 51f
    cmp w4, #'\t'
    b.ne 52f
51: add x25, x25, #1
    b 5b
52: cmp w4, #'#'
    b.eq .pc_line                   // inline comment right after colon -> null

    // Check quoted value: "..." or '...'
    cmp w4, #'"'
    b.eq .pc_quoted
    cmp w4, #'\''
    b.eq .pc_quoted

    // Plain scalar: strip inline comment (" #" or "\t#") and trailing spaces/tabs
    mov x6, x25
    mov x26, x24                    // val_end
53: cmp x6, x24
    b.hs 55f
    ldrb w4, [x6]
    cmp w4, #'#'
    b.ne 54f
    cmp x6, x25
    b.ls 54f
    ldrb w7, [x6, #-1]
    cmp w7, #' '
    b.eq 531f
    cmp w7, #'\t'
    b.ne 54f
531: mov x26, x6
    b 55f
54: cmp w4, #':'
    b.ne 541f
    add x7, x6, #1
    cmp x7, x24
    b.hs .pc_fail                   // trailing ':' in plain scalar
    ldrb w7, [x7]
    cmp w7, #' '
    b.eq .pc_fail                   // ": " in plain scalar
    cmp w7, #'\t'
    b.eq .pc_fail
541: add x6, x6, #1
    b 53b
55: // Trim trailing spaces/tabs
    cmp x26, x25
    b.ls .pc_line
    ldrb w4, [x26, #-1]
    cmp w4, #' '
    b.eq 551f
    cmp w4, #'\t'
    b.ne 56f
551: sub x26, x26, #1
    b 55b

56: sub x6, x26, x25                // val_len
    cbz x6, .pc_line
    // Check null ("~", "null", "Null", "NULL") -> no value
    mov x0, x25
    mov x1, x6
    bl s_is_yaml_null
    cbnz x0, .pc_line
    // Plain value must not start with YAML indicator or digit (avoid YAML int/float/0x/0o/0b edge cases)
    ldrb w4, [x25]
    cmp w4, #'A'
    b.lo .pc_fail
    cmp w4, #'Z'
    b.ls 57f
    cmp w4, #'_'
    b.eq 57f
    cmp w4, #'a'
    b.lo .pc_fail
    cmp w4, #'z'
    b.hi .pc_fail

57: // Reject YAML bool/special words (true/false/yes/no/on/off/null)
    mov x0, x25
    mov x1, x6
    bl s_is_yaml_special
    cbnz x0, .pc_fail
    b .pc_store_prefix

.pc_quoted:
    // w4 is '"' or '\''
    mov w7, w4                      // quote char
    add x25, x25, #1                // inside start
    mov x6, x25
6:  cmp x6, x24
    b.hs .pc_fail                   // unclosed quote
    ldrb w4, [x6]
    cmp w4, w7
    b.eq 61f
    cmp w7, #'"'
    b.ne 60f
    cmp w4, #'\\'
    b.eq .pc_fail                   // escape in double-quoted -> NOT_MINE
60: add x6, x6, #1
    b 6b
61: mov x26, x6                     // inside end
    add x6, x6, #1                  // past closing quote
    // Check for doubled single quote '' -> NOT_MINE
    cmp w7, #'\''
    b.ne 62f
    cmp x6, x24
    b.hs 62f
    ldrb w4, [x6]
    cmp w4, #'\''
    b.eq .pc_fail
62: // After closing quote: only spaces/tabs and optional # comment (requires space/tab before #)
    mov w8, #0                      // saw_ws
621: cmp x6, x24
    b.hs .pc_store_prefix
    ldrb w4, [x6]
    cmp w4, #' '
    b.eq 63f
    cmp w4, #'\t'
    b.eq 63f
    cmp w4, #'#'
    b.ne .pc_fail
    cbz w8, .pc_fail                // '#' directly after closing quote is invalid YAML
    b .pc_store_prefix
63: mov w8, #1
    add x6, x6, #1
    b 621b

.pc_store_prefix:
    // Validate & normalize [x25 .. x26) into arena (trim spaces, strip trailing '-', lowercase, allowed chars, len 1..64, >=1 alnum)
7:  cmp x25, x26
    b.hs .pc_fail                   // empty quoted prefix is unusable (S13.1.1)
    ldrb w4, [x25]
    cmp w4, #' '
    b.ne 71f
    add x25, x25, #1
    b 7b
71: cmp x26, x25
    b.ls .pc_fail
    ldrb w4, [x26, #-1]
    cmp w4, #' '
    b.ne 715f
    sub x26, x26, #1
    b 71b
715: cmp x26, x25
    b.ls .pc_fail
    ldrb w4, [x26, #-1]
    cmp w4, #'-'
    b.ne 72f
    sub x26, x26, #1
    b 715b
72: sub x6, x26, x25                // len
    cbz x6, .pc_fail
    cmp x6, #64
    b.hi .pc_fail
    // Verify all bytes are in [a-z A-Z 0-9 _ - . : #] and at least one alphanumeric
    mov x7, #0                      // has_alnum
    mov x8, #0
73: cmp x8, x6
    b.hs 75f
    ldrb w4, [x25, x8]
    sub w5, w4, #'0'
    cmp w5, #9
    b.ls 731f
    orr w5, w4, #0x20
    sub w5, w5, #'a'
    cmp w5, #25
    b.ls 731f
    cmp w4, #'_'
    b.eq 74f
    cmp w4, #'-'
    b.eq 74f
    cmp w4, #'.'
    b.eq 74f
    cmp w4, #':'
    b.eq 74f
    cmp w4, #'#'
    b.ne .pc_fail
    b 74f
731: mov x7, #1
74: add x8, x8, #1
    b 73b
75: cbz x7, .pc_fail
    // Allocate len + 1 in arena and copy lowercased
    add x0, x6, #1
    bl SYM(arena_alloc)
    mov x8, #0
    sub x6, x26, x25                // again: the call may have changed it
76: cmp x8, x6
    b.hs 77f
    ldrb w4, [x25, x8]
    cmp w4, #'A'
    b.lo 761f
    cmp w4, #'Z'
    b.hi 761f
    add w4, w4, #32
761: strb w4, [x0, x8]
    add x8, x8, #1
    b 76b
77: strb wzr, [x0, x6]
    stp x0, x6, [x21]               // out_prefix = {ptr, len}
    b .pc_line

.pc_ok:
    mov x0, #0
    b .pc_ret
.pc_fail:
    mov x0, #NOT_MINE
.pc_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

#define SB_BUF 4096

// s_is_ours(x0 = folder, x1 = name, x2 = STAT *): 1 if it is a plain file of this user (x24) with one name, which can be read and written.
// Else 0. It changes x0 to x18 only, and leaves the file's mode in w9 and its size in x10.
s_is_ours:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x2, [sp, #16]
    bl SYM(sys_statat)
    ldr x2, [sp, #16]
    ldp x29, x30, [sp], #32
    tbnz x0, #63, 1f
    LOAD_MODE w9, x2
    LOAD_LINKS w11, x2
    ldr w12, [x2, #STAT_UID_OFF]
    ldr x10, [x2, #STAT_SIZE_OFF]
    and w13, w9, #S_IFMT
    cmp w13, #S_IFREG
    b.ne 1f
    cmp w11, #1
    b.ne 1f
    cmp w12, w24
    b.ne 1f
    and w13, w9, #0600
    cmp w13, #0600
    b.ne 1f
    mov x0, #1
    ret
1:  mov x0, #0
    ret

// s_beside(x0 = SETUP *, w1 = mode of the database, or 0 if there is none, w2 = its group): 0 if nothing in .beads stops `br`: locks that
// it can open, and a database's other files as it left them (S13.7.2, S13.7.3), or none of these where there is no database, since it is
// about to make one (S13.7.7). Else NOT_MINE. It wants more of the locks than `br` does.
//   x19 SETUP  x20 folder  x21 entries  x22 the entry  x23 behind the last  x24 this user  x25 its name  x26, x27 the database's mode, group
s_beside:
    stp x29, x30, [sp, #-(96 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    str x27, [sp, #80]
    mov x19, x0
    mov w26, w1
    mov w27, w2
    ldr x0, [x19, #SU_DIR]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
    mov x0, #SB_BUF
    bl SYM(arena_alloc)
    mov x21, x0
    bl SYM(sys_geteuid)
    mov x24, x0
1:  mov x0, x20
    mov x1, x21
    mov x2, #SB_BUF
    bl SYM(sys_entries)
    tbnz x0, #63, 8f
    cbz x0, 7f
    mov x22, x21
    add x23, x21, x0
2:  cmp x22, x23
    b.hs 1b
    add x25, x22, #DE_NAME
    mov x0, x25
    ADDR x1, suf_beads_db_name
    bl s_starts
    cbz x0, 3f
    cbz w26, 8f                     // what an old database left
    mov x0, x20
    mov x1, x25
    add x2, sp, #96
    bl s_is_ours
    cbz x0, 8f
    str w9, [sp, #88]
    str w10, [sp, #92]
    lsr x10, x10, #32
    cbz x10, 21f
    mov w10, #-1                    // large enough
    str w10, [sp, #92]
21: add x0, x25, #8
    ADDR x1, name_journal
    bl s_starts
    cbz x0, 22f
    ldr w9, [sp, #92]
    cbnz w9, 8f
    b 5f
22: add x0, x25, #8
    ADDR x1, name_ns
    bl s_starts
    cbz x0, 5f
    add x9, sp, #96                 // these two let others do no more than the database does, or `br` mends them
    ldr w10, [x9, #STAT_GID_OFF]
    and w11, w26, #077
    cmp w10, w27
    b.eq 23f
    lsr w12, w26, #3                // what both the group and the others may
    and w12, w12, w26
    and w12, w12, #7
    orr w11, w12, w12, lsl #3
23: ldr w9, [sp, #88]
    and w9, w9, #077
    bics wzr, w9, w11
    b.ne 8f
    ldr w9, [sp, #92]               // one record, or nothing
    cmp w9, #40
    b.hi 8f
    b 5f
3:  mov x0, x25
    ADDR x1, name_recovery
    bl s_starts
    cbz x0, 31f
    ldrb w9, [x22, #DE_TYPE]
    cmp w9, #DT_DIR
    b.ne 8f
    b 5f
31: mov x0, x25
    ADDR x1, name_br
    bl s_starts
    cbnz x0, 4f
    mov x0, x25
    ADDR x1, name_write_lock
    bl s_starts
    cbnz x0, 4f
    mov x0, x25
    ADDR x1, name_sync_lock
    bl s_starts
    cbz x0, 5f
4:  mov x0, x20
    mov x1, x25
    add x2, sp, #96
    bl s_is_ours
    cbz x0, 8f
5:  ldrh w9, [x22, #DE_LENGTH]
    cbz w9, 8f
    add x22, x22, x9
    b 2b
7:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
    b 10f
8:  mov x0, x20
    bl SYM(sys_close)
9:  mov x0, #NOT_MINE
10: ldr x27, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(96 + STAT_STRUCT)
    ret
    .ltorg

// setup_open(x0 = SETUP *out): discovers .beads upwards from cwd and fills SETUP.
// Returns 0 on success, NOT_MINE whenever any env/config/metadata/symlink/worktree/town/policy/route/error applies.
FN(setup_open)
    // Stack layout:
    //   [sp, #0..15]    saved x29, x30
    //   [sp, #16..95]   saved x19..x28
    //   [sp, #96..111]  prev_stat[16] (first 16 bytes of struct stat for root detection)
    //   [sp, #112..127] tmp STR (16 bytes for file mapping)
    //   [sp, #128..271] st (STAT_STRUCT = 144 bytes)
    //   [sp, #272..527] pathbuf (256 bytes)
    sub sp, sp, #528
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]

    mov x19, x0                     // x19 = SETUP *out
    // 1. Zero SETUP (128 bytes)
    stp xzr, xzr, [x19, #0]
    stp xzr, xzr, [x19, #16]
    stp xzr, xzr, [x19, #32]
    stp xzr, xzr, [x19, #48]
    stp xzr, xzr, [x19, #64]
    stp xzr, xzr, [x19, #80]
    stp xzr, xzr, [x19, #96]
    stp xzr, xzr, [x19, #112]

    // --db and --jsonl name other files: not read yet
    mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, .su_fail
    mov w0, #OPT_JSONL
    bl SYM(line_global)
    cbnz x0, .su_fail

    // 2. Scan envp: UTF-8 check, reject BEADS_*/BD_*/FSQLITE_*/TOON_*/BR_*, capture HOME=
    ADDR x20, SYM(g_ctx)
    ldr x21, [x20, #CTX_ENVP]
    mov x22, #0                     // home_ptr
    mov x23, #0                     // home_len
    cbz x21, .su_walk
.su_env_loop:
    ldr x24, [x21], #8
    cbz x24, .su_home
    mov x0, x24
    bl s_utf8_len
    tbnz x0, #63, .su_fail
    mov x25, x0                     // entry_len

    mov x0, x24
    ADDR x1, env_beads
    bl s_starts
    cbnz x0, .su_fail

    mov x0, x24
    ADDR x1, env_bd
    bl s_starts
    cbnz x0, .su_fail

    mov x0, x24
    ADDR x1, env_fsqlite
    bl s_starts
    cbnz x0, .su_fail

    mov x0, x24
    ADDR x1, env_br_fmt
    bl s_starts
    cbnz x0, .su_env_home
    mov x0, x24
    ADDR x1, env_toon_fmt
    bl s_starts
    cbnz x0, .su_env_home
    mov x0, x24
    ADDR x1, env_toon_stats
    bl s_starts
    cbnz x0, .su_env_home
    mov x0, x24
    ADDR x1, env_toon
    bl s_starts
    cbnz x0, .su_fail

    mov x0, x24
    ADDR x1, env_br
    bl s_starts
    cbnz x0, .su_fail

.su_env_home:
    cbnz x22, .su_env_loop
    mov x0, x24
    ADDR x1, env_home
    bl s_starts
    cbz x0, .su_env_loop
    add x22, x24, #5
    sub x23, x25, #5
    b .su_env_loop

    // 3. Check $HOME config files (any existing file -> NOT_MINE)
.su_home:
    cbz x22, .su_walk
    cbz x23, .su_walk
    cmp x23, #3900
    b.hi .su_fail
    add x0, x23, #64
    bl SYM(arena_alloc)
    mov x24, x0                     // home_buf

    // Probe $HOME/.beads/config.yaml, $HOME/.config/beads/config.yaml, $HOME/.config/bd/config.yaml
    ADDR x25, home_suffixes
.su_home_loop:
    ldr x26, [x25], #8
    cbz x26, .su_walk
    mov x0, x24
    mov x1, x22
    mov x2, x23
    bl s_copy_n
    mov x1, x26
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_home_loop
    cmn x0, #E_NOTDIR
    b.eq .su_home_loop
    tbnz x0, #63, .su_fail
    bl SYM(sys_close)
    b .su_fail

    // 4. Walk upwards from "." to "/": find .beads, reject _beads, worktree .git file, and town mayor/town.json
.su_walk:
    ADDR x0, str_dot
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .su_fail
    mov x21, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    tbnz x22, #63, .su_fail
    ldp x0, x1, [sp, #128]
    stp x0, x1, [sp, #96]           // prev_stat[0..15]

    mov x21, #0                     // depth = 0
    mov x22, #-1                    // found_depth = -1
    mov x23, #0                     // found_mode = 0
    add x24, sp, #272               // pathbuf

.su_wloop:
    // Build prefix "../" * depth at pathbuf[0..plen)
    mov x25, #0                     // plen = 0
    mov x3, #0
1:  cmp x3, x21
    b.hs 2f
    add x5, x24, x25
    mov w4, #'.'
    strb w4, [x5, #0]
    strb w4, [x5, #1]
    mov w4, #'/'
    strb w4, [x5, #2]
    add x25, x25, #3
    add x3, x3, #1
    b 1b

2:  tbz x22, #63, .su_check_town    // if found_depth >= 0, skip .beads/_beads

    // a) Probe prefix + ".beads" (with O_NOFOLLOW)
    add x0, x24, x25
    ADDR x1, str_beads
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_try_under
    tbnz x0, #63, .su_fail          // ELOOP (symlink) or EACCES -> NOT_MINE
    mov x26, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_close)
    tbnz x27, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w26, x9
    and w0, w26, #S_IFMT
    cmp w0, #S_IFDIR
    b.ne .su_try_under              // file named .beads is not a tracker (S13.4)

    // Found .beads directory!
    mov x22, x21                    // found_depth = depth
    mov w23, w26                    // found_mode = mode

    // Check prefix + ".git": if it exists and is NOT a directory (e.g. linked worktree file), NOT_MINE
    add x0, x24, x25
    ADDR x1, str_git
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_check_town
    tbnz x0, #63, .su_fail
    mov x26, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_close)
    tbnz x27, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w0, x9
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.ne .su_fail                   // .git is a file (linked worktree) -> NOT_MINE
    b .su_check_town

.su_try_under:
    // b) Probe prefix + "_beads" (with O_NOFOLLOW): if directory or symlink/error, NOT_MINE
    add x0, x24, x25
    ADDR x1, str_under_beads
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_step_up
    tbnz x0, #63, .su_fail
    mov x26, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_close)
    tbnz x27, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w0, x9
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.eq .su_fail
    b .su_step_up

.su_check_town:
    // c) Probe prefix + "mayor/town.json": if regular file (or anything non-dir/non-ENOENT/ENOTDIR), NOT_MINE
    add x0, x24, x25
    ADDR x1, str_town
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_step_up
    cmn x0, #E_NOTDIR
    b.eq .su_step_up
    tbnz x0, #63, .su_fail
    mov x26, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_close)
    tbnz x27, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w0, x9
    and w0, w0, #S_IFMT
    cmp w0, #S_IFDIR
    b.ne .su_fail                   // town.json exists (and is not a dir) -> NOT_MINE

.su_step_up:
    cmp x21, #MAX_DEPTH
    b.hs .su_fail
    // Build parent path = prefix + ".."
    add x0, x24, x25
    ADDR x1, str_dotdot
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_DIRECTORY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .su_fail
    mov x26, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x27, x0
    mov x0, x26
    bl SYM(sys_close)
    tbnz x27, #63, .su_fail
    // Compare first 16 bytes of stat with prev_stat: equal -> reached "/"
    ldp x0, x1, [sp, #128]
    ldp x2, x3, [sp, #96]
    cmp x0, x2
    b.ne 3f
    cmp x1, x3
    b.eq .su_walk_done
3:  stp x0, x1, [sp, #96]
    add x21, x21, #1
    b .su_wloop

.su_walk_done:
    tbnz x22, #63, .su_fail         // no .beads found up to "/"

    // S13.7.1: without --no-db, .beads must be writable (check owner write bit 0200)
    ldr x0, [x20, #CTX_FLAGS]
    tbnz x0, #1, 4f                 // F_NO_DB == 2 (bit 1)
    tst w23, #S_IWUSR
    b.eq .su_fail

4:  // 5. Construct SU_DIR, SU_JSONL, SU_DB in the arena
    // dir_len = found_depth * 3 + 6
    add x25, x22, x22, lsl #1       // found_depth * 3
    add x26, x25, #6                // x26 = dir_len

    // Allocate SU_DIR (dir_len + 1)
    add x0, x26, #1
    bl SYM(arena_alloc)
    mov x27, x0                     // x27 = dir_ptr
    mov x3, #0
    mov x4, #0
5:  cmp x3, x22
    b.hs 6f
    add x5, x27, x4
    mov w6, #'.'
    strb w6, [x5, #0]
    strb w6, [x5, #1]
    mov w6, #'/'
    strb w6, [x5, #2]
    add x4, x4, #3
    add x3, x3, #1
    b 5b
6:  add x0, x27, x4
    ADDR x1, str_beads
    bl s_copy_c
    stp x27, x26, [x19, #SU_DIR]

    // Allocate SU_JSONL (dir_len + 13 + 1)
    add x0, x26, #14
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x27
    mov x2, x26
    bl s_copy_n
    ADDR x1, suf_issues_jsonl
    bl s_copy_c
    add x1, x26, #13
    stp x28, x1, [x19, #SU_JSONL]

    // Allocate SU_DB (dir_len + 9 + 1)
    add x0, x26, #10
    bl SYM(arena_alloc)
    mov x28, x0
    mov x1, x27
    mov x2, x26
    bl s_copy_n
    ADDR x1, suf_beads_db
    bl s_copy_c
    add x1, x26, #9
    stp x28, x1, [x19, #SU_DB]

    // Copy dir_ptr into pathbuf[0..dir_len) for probing files inside .beads
    mov x0, x24
    mov x1, x27
    mov x2, x26
    bl s_copy_n

    // 6a. Reject if redirect, policy.yaml, or routes.jsonl exists
    ADDR x21, forbid_files
.su_forbid_loop:
    ldr x22, [x21], #8
    cbz x22, .su_meta
    add x0, x24, x26
    mov x1, x22
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_forbid_loop
    tbnz x0, #63, .su_fail
    bl SYM(sys_close)
    b .su_fail

    // 6b. Check metadata.json (O_NOFOLLOW)
.su_meta:
    add x0, x24, x26
    ADDR x1, suf_metadata
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    add x2, sp, #112
    bl s_map_reg
    tbnz x0, #63, .su_fail
    cbnz x0, .su_config             // 1 == ENOENT -> default metadata
    ldp x0, x1, [sp, #112]
    bl s_check_metadata
    tbnz x0, #63, .su_fail

    // 6c. Check config.yaml (follows symlinks per S13.6)
.su_config:
    add x0, x24, x26
    ADDR x1, suf_config
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    add x2, sp, #112
    bl s_map_reg
    tbnz x0, #63, .su_fail
    cbnz x0, .su_jsonl              // 1 == ENOENT -> no config.yaml
    ldp x0, x1, [sp, #112]
    add x2, x19, #SU_PREFIX
    bl s_parse_config
    tbnz x0, #63, .su_fail

    // 6d. Probe issues.jsonl (O_NOFOLLOW, must be S_IFREG) and fallback beads.jsonl
.su_jsonl:
    ldr x0, [x19, #SU_JSONL]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_no_jsonl
    tbnz x0, #63, .su_fail          // symlink / EACCES -> NOT_MINE
    mov x21, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    tbnz x22, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w0, x9
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.ne .su_fail                   // dir / FIFO / etc. -> NOT_MINE
    mov w0, #1
    str w0, [x19, #SU_HAS_JSONL]
    b .su_db

.su_no_jsonl:
    // If issues.jsonl is absent, check beads.jsonl (S13.1 fallback -> NOT_MINE if present)
    add x0, x24, x26
    ADDR x1, suf_beads_jsonl
    bl s_copy_c
    mov x0, x24
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_db
    tbnz x0, #63, .su_fail
    bl SYM(sys_close)
    b .su_fail

    // 6e. Probe beads.db (O_NOFOLLOW, must be S_IFREG if present)
.su_db:
    ldr x0, [x19, #SU_DB]
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
    mov x2, #0
    bl SYM(sys_open)
    cmn x0, #AT_ENOENT
    b.eq .su_beside
    tbnz x0, #63, .su_fail          // symlink / EACCES -> NOT_MINE
    mov x21, x0
    add x1, sp, #128
    bl SYM(sys_fstat)
    mov x22, x0
    mov x0, x21
    bl SYM(sys_close)
    tbnz x22, #63, .su_fail
    add x9, sp, #128
    LOAD_MODE w0, x9
    and w0, w0, #S_IFMT
    cmp w0, #S_IFREG
    b.ne .su_fail
    mov w0, #1
    str w0, [x19, #SU_HAS_DB]
    LOAD_MODE w1, x9
    ldr w2, [x9, #STAT_GID_OFF]
    b .su_family

.su_beside:
    mov w1, #0
    mov w2, #0
.su_family:
    ADDR x0, SYM(g_ctx)
    ldr x0, [x0, #CTX_FLAGS]
    tst x0, #F_NO_DB
    b.ne .su_ok
    mov x0, x19
    bl s_beside
    cbnz x0, .su_fail

.su_ok:
    mov x0, #0
    b .su_ret
.su_fail:
    mov x0, #NOT_MINE
.su_ret:
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #528
    ret
END(setup_open)

RODATA
env_beads:        .asciz "BEADS_"
env_bd:           .asciz "BD_"
env_fsqlite:      .asciz "FSQLITE_"
env_toon:         .asciz "TOON_"
env_br_fmt:       .asciz "BR_OUTPUT_FORMAT="       // toon.S reads these three
env_toon_fmt:     .asciz "TOON_DEFAULT_FORMAT="
env_toon_stats:   .asciz "TOON_STATS="
env_br:           .asciz "BR_"
env_home:         .asciz "HOME="

hsuf_beads:       .asciz "/.beads/config.yaml"
hsuf_cfg_beads:   .asciz "/.config/beads/config.yaml"
hsuf_cfg_bd:      .asciz "/.config/bd/config.yaml"

str_dot:          .asciz "."
str_dotdot:       .asciz ".."
str_beads:        .asciz ".beads"
str_under_beads:  .asciz "_beads"
str_git:          .asciz ".git"
str_town:         .asciz "mayor/town.json"

suf_issues_jsonl: .asciz "/issues.jsonl"
suf_beads_jsonl:  .asciz "/beads.jsonl"
suf_beads_db:     .ascii "/"
suf_beads_db_name: .asciz "beads.db"
name_recovery:    .asciz ".br_recovery"
name_br:          .asciz ".br-"
name_write_lock:  .asciz ".write.lock"
name_sync_lock:   .asciz ".sync.lock"
name_journal:     .asciz "-journal"
name_ns:          .asciz "-fsqlite-ns-"
suf_redirect:     .asciz "/redirect"
suf_policy:       .asciz "/policy.yaml"
suf_routes:       .asciz "/routes.jsonl"
suf_metadata:     .asciz "/metadata.json"
suf_config:       .asciz "/config.yaml"

mkey_database:    .asciz "database"
mkey_jsonl:       .asciz "jsonl_export"
mkey_backend:     .asciz "backend"
mkey_retention:   .asciz "deletions_retention_days"
mval_beads_db:    .asciz "beads.db"
mval_issues_jsonl:.asciz "issues.jsonl"
mval_sqlite:      .asciz "sqlite"
lit_null:         .asciz "null"

ckey_issue_prefix:.asciz "issue_prefix"
ckey_prefix:      .asciz "prefix"

RELRO
.p2align 3
home_suffixes:
    .quad hsuf_beads
    .quad hsuf_cfg_beads
    .quad hsuf_cfg_bd
    .quad 0
forbid_files:
    .quad suf_redirect
    .quad suf_policy
    .quad suf_routes
    .quad 0

NOTE_STACK
