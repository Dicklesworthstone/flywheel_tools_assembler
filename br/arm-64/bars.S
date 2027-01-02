// bars.S (arm64): the progress bars of br at a terminal (util/progress.rs; the library that draws them is indicatif 0.18.6). br draws one while it
// works, again and again in the same place, and leaves the finished one there. Here the work is over before anybody could look: each bar is
// drawn once, as it stays. They go to standard error, before the answer. An import has three: the lines are read, looked through and written.
// One that ends with an error leaves those that were finished by then, and an export that fails leaves none.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"

BSS_SYM(ba_opened, 16, 3)          // the import behind each command with --no-db: how many of its bars are finished, and how many records it has
BSS_SYM(ba_imported, 16, 3)        // that of `sync` and `doctor --repair`
BSS_SYM(ba_twice, 8, 3)             // 1 if br has opened it twice
BSS_SYM(ba_exported, 16, 3)        // 1 if issues.jsonl was written by `sync`, and how many issues it looked at

RODATA
ba_env_term:     .asciz "TERM="
ba_format:       .asciz "BR_OUTPUT_FORMAT="
ba_env_no_color: .asciz "NO_COLOR="
ba_env_color:    .asciz "CLICOLOR="
ba_env_force:    .asciz "CLICOLOR_FORCE="
TEXT_LIT ba_parsed,   "Parsed and validated issues"
TEXT_LIT ba_scanned,  "Scan complete"
TEXT_LIT ba_written,  "Import complete"
TEXT_LIT ba_out_done, "Export complete"
TEXT_LIT ba_tick,     "\033[32m \033[0m "
TEXT_LIT ba_full,     "========================================"
TEXT_LIT ba_begin,    "\033[36m"
TEXT_LIT ba_end,      "\033[34m\033[0m\033[0m"
TEXT_LIT ba_blanks,   "  "
TEXT_LIT ba_mid,      "] [] "
ba_dumb: .asciz "dumb"
ba_zero: .asciz "0"
// these open no storage, or read issues.jsonl themselves
.p2align 2
ba_no_storage: .word CMD_SHOW, CMD_INFO, CMD_WHERE, CMD_DOCTOR, CMD_INIT, CMD_SCHEMA, CMD_VCS_STATUS, CMD_AGENTS, CMD_AUDIT_RECORD, CMD_UPGRADE
    .word CMD_CONFIG, CMD_CONFIG_LIST, CMD_CONFIG_GET, CMD_CONFIG_SCHEMA, CMD_CONFIG_SET, CMD_CONFIG_DELETE, CMD_CONFIG_EDIT, CMD_CONFIG_PATH
    .word CMD_HISTORY, CMD_HISTORY_LIST, CMD_HISTORY_DIFF, CMD_HISTORY_RESTORE, CMD_HISTORY_PRUNE, -1

TEXT

// void bars_opened(uint64_t finished, uint64_t records): issues.jsonl was read, for a command without a database if this is one. The first time counts
FN(bars_opened)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.eq 9f
    tst x9, #F_QUIET
    b.ne 9f
    ADDR x9, SYM(ba_opened)
    ldr x9, [x9]
    cbnz x9, 9f
    bl SYM(line_cmd_id)
    ADDR x9, ba_no_storage
1:  ldr w10, [x9], #4
    cmp w10, w0
    b.eq 9f
    cmn w10, #1
    b.ne 1b
    ADDR x9, SYM(ba_opened)
    stp x19, x20, [x9]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(bars_opened)

// void bars_again(void): br has opened that storage once more
FN(bars_again)
    ADDR x9, SYM(ba_twice)
    mov x10, #1
    str x10, [x9]
    ret
END(bars_again)

// void bars_read(const STR *file): the same with all its bars, for a handler that reads issues.jsonl itself. A record is a line that isn't blank
FN(bars_read)
    ldp x9, x10, [x0]
    add x10, x9, x10                // the end
    mov x1, #0
    mov x11, #0                     // 1 if something stands in this line
1:  cmp x9, x10
    b.hs 3f
    ldrb w12, [x9], #1
    cmp w12, #10
    b.eq 2f
    cmp w12, #32
    b.ls 1b
    mov x11, #1
    b 1b
2:  add x1, x1, x11
    mov x11, #0
    b 1b
3:  add x1, x1, x11
    mov x0, #3
    b SYM(bars_opened)
END(bars_read)

// ba_sync(x0 = its bars, x1, x2 = what they say): `sync` has them if its answer is for people, and goes to a terminal (sync.rs should_show_progress)
ba_sync:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_QUIET
    b.ne 9f
    bl SYM(error_is_json)
    cbz x0, 1f
    mov w0, #OPT_JSON
    bl SYM(line_global)
    cbnz x0, 9f
    mov w0, #OPT_ROBOT
    bl SYM(line_global)
    cbnz x0, 9f
    ADDR x0, ba_format              // a variable asks for JSON, or for TOON: then `sync` answers in words
    bl SYM(env_find)
    cbz x0, 1f
2:  ldrb w9, [x0], #1
    cbz w9, 1f
    cmp w9, #32
    b.ls 2b
    orr w9, w9, #32
    cmp w9, #'j'
    b.eq 9f
1:  mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 9f
    stp x20, x21, [x19]
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// void bars_imported(uint64_t finished, uint64_t records): so far came the import that `sync` was asked for
FN(bars_imported)
    mov x2, x1
    mov x1, x0
    ADDR x0, SYM(ba_imported)
    b ba_sync
END(bars_imported)

// void bars_exported(uint64_t issues): `sync` has written issues.jsonl. The count holds the tombstones that were left out as too old, and no wisps
FN(bars_exported)
    mov x2, x0
    mov x1, #1
    ADDR x0, SYM(ba_exported)
    b ba_sync
END(bars_exported)

// void bars_repaired(uint64_t records): `doctor --repair` has made the database from issues.jsonl. It asks only for --json, and not for -q
FN(bars_repaired)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(error_is_json)
    cbnz x0, 9f
    ADDR x9, SYM(ba_imported)
    mov x10, #3
    stp x10, x19, [x9]
    bl SYM(one_terminal)
    cbz x0, 9f                      // else between what was said before and what comes
    bl ba_draw
    ADDR x9, SYM(ba_imported)
    str xzr, [x9]
    cbz x1, 9f
    bl SYM(out_bytes)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(bars_repaired)

// ba_put(x0 = p, x1 = n): goes to x20, which moves on
ba_put:
    cbz x1, 2f
1:  ldrb w9, [x0], #1
    strb w9, [x20], #1
    sub x1, x1, #1
    cbnz x1, 1b
2:  ret

// ba_number(x0 = a number, x1 = its digits at least): goes to x20. -> x0 how many digits
ba_number:
    sub sp, sp, #32
    add x9, sp, #32
    mov x10, #10
    mov x11, #0
1:  udiv x12, x0, x10
    msub x13, x12, x10, x0
    add w13, w13, #'0'
    strb w13, [x9, #-1]!
    add x11, x11, #1
    mov x0, x12
    cbnz x0, 1b
    cmp x11, x1
    b.lo 1b
    mov x0, x11
2:  ldrb w13, [x9], #1
    strb w13, [x20], #1
    subs x11, x11, #1
    b.ne 2b
    add sp, sp, #32
    ret

// ba_line(x0, x1 = its words, x2 = how many records, or -1 for a line without a bar, x3 = seconds). x20 = where to, x21 = the terminal's columns,
// x22 = its rows, x23 = 1 with colors. What needs more rows than there are isn't drawn, and the row is filled up: so the next text begins below
ba_line:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x24, [sp, #16]
    stp x0, x1, [sp, #32]
    stp x2, x3, [sp, #48]
    str x20, [sp, #64]
    add x24, x1, #2                 // the columns that it takes
    ADDR x0, ba_tick
    mov x1, #ba_tick_len
    cbnz x23, 1f
    ADDR x0, ba_blanks
    mov x1, #2
1:  bl ba_put
    ldr x19, [sp, #48]
    tbnz x19, #63, 5f
    mov w9, #'['
    strb w9, [x20], #1
    ldr x0, [sp, #56]
    mov x9, #3600
    udiv x19, x0, x9
    msub x0, x19, x9, x0
    str x0, [sp, #56]
    mov x0, x19
    mov x1, #2
    bl ba_number
    add x24, x24, x0
    mov w9, #':'
    strb w9, [x20], #1
    ldr x0, [sp, #56]
    mov x9, #60
    udiv x0, x0, x9
    mov x1, #2
    bl ba_number
    mov w9, #':'
    strb w9, [x20], #1
    ldr x0, [sp, #56]
    mov x9, #60
    udiv x10, x0, x9
    msub x0, x10, x9, x0
    mov x1, #2
    bl ba_number
    ADDR x0, ba_mid
    mov x1, #3                      // "] ["
    bl ba_put
    cbz x23, 2f
    ADDR x0, ba_begin
    mov x1, #ba_begin_len
    bl ba_put
2:  ADDR x0, ba_full
    mov x1, #ba_full_len
    bl ba_put
    cbz x23, 3f
    ADDR x0, ba_end
    mov x1, #ba_end_len
    bl ba_put
3:  ADDR x0, ba_mid
    add x0, x0, #3                  // "] "
    mov x1, #2
    bl ba_put
    ldr x0, [sp, #48]
    mov x1, #1
    bl ba_number
    add x24, x24, x0
    mov w9, #'/'
    strb w9, [x20], #1
    ldr x0, [sp, #48]
    mov x1, #1
    bl ba_number
    add x24, x24, x0
    mov w9, #' '
    strb w9, [x20], #1
    add x24, x24, #(1 + 6 + 3 + 40 + 2 + 2)       // "[", ":00:00", "] [", the bar, "] ", and "/" and " "
5:  ldp x0, x1, [sp, #32]
    bl ba_put
    add x9, x24, x21                // its rows: columns / width, rounded up
    sub x9, x9, #1
    udiv x9, x9, x21
    cmp x9, x22
    b.ls 6f
    ldr x20, [sp, #64]
    b 9f
6:  mul x9, x9, x21
    sub x9, x9, x24
    cbz x9, 9f
    mov w10, #' '
7:  strb w10, [x20], #1
    sub x9, x9, #1
    cbnz x9, 7b
9:  ldp x19, x24, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ba_import(x0 = the bars of an import, x1 = seconds)
ba_import:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x24, [sp, #16]
    str x1, [sp, #32]
    ldp x19, x24, [x0]
    cbz x19, 9f
    ADDR x0, ba_parsed
    mov x1, #ba_parsed_len
    mov x2, #-1
    mov x3, #0
    bl ba_line
    cmp x19, #1
    b.ls 9f
    ADDR x0, ba_scanned
    mov x1, #ba_scanned_len
    mov x2, x24
    mov x3, #0
    bl ba_line
    cmp x19, #2
    b.ls 9f
    ADDR x0, ba_written
    mov x1, #ba_written_len
    mov x2, x24
    ldr x3, [sp, #32]
    bl ba_line
9:  ldp x19, x24, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// void bars_out(void): main.S, before the answer
FN(bars_out)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl ba_draw
    cbz x1, 9f
    mov x2, x1
    mov x1, x0
    mov x0, #2
    bl SYM(write_all)
9:  ldp x29, x30, [sp], #16
    ret
END(bars_out)

// ba_draw() -> x0, x1 what there is to show, if standard error is a terminal that can (console's is_dumb and colors). x1 0: nothing
.p2align 2
ba_draw:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    ADDR x9, SYM(ba_opened)
    ldr x9, [x9]
    ADDR x10, SYM(ba_imported)
    ldr x10, [x10]
    orr x9, x9, x10
    ADDR x10, SYM(ba_exported)
    ldr x10, [x10]
    orr x9, x9, x10
    cbz x9, 8f
    mov x0, #2
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 8f
    ADDR x0, ba_env_term
    bl SYM(env_find)
#ifdef OS_WIN
    cbz x0, 1f                      // a console has no TERM
#else
    cbz x0, 8f
#endif
    ADDR x1, ba_dumb
    bl SYM(c_equal)
    cbnz x0, 8f
1:  mov x23, #0
    ADDR x0, ba_env_no_color
    bl SYM(env_find)
    cbnz x0, 2f
    mov x23, #1
    ADDR x0, ba_env_color
    bl SYM(env_find)
    cbz x0, 2f
    ADDR x1, ba_zero
    bl SYM(c_equal)
    eor x23, x0, #1
2:  ADDR x0, ba_env_force
    bl SYM(env_find)
    cbz x0, 3f
    ADDR x1, ba_zero
    bl SYM(c_equal)
    eor x0, x0, #1
    orr x23, x23, x0
3:  mov x0, #2
    bl SYM(sys_rows)
    mov x22, x0
    mov x0, #2
    bl SYM(sys_columns)
    mov x21, x0
    cmp x22, #0
    ccmp x21, #0, #4, gt
    b.gt 4f
    mov x22, #24
#ifdef OS_WIN
    mov x21, #79
#else
    mov x21, #80
#endif
4:  mov x24, #0                     // how long it worked, behind the locks
    ADDR x9, SYM(clock_given)
    ldr x9, [x9]
    cbnz x9, 5f
    add x0, sp, #64
    bl SYM(sys_clock)
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    ldp x12, x13, [sp, #64]
    subs x24, x12, x10
    csel x24, x24, xzr, hi
    cbz x24, 5f
    cmp x13, x11
    b.hs 5f
    sub x24, x24, #1
5:  add x0, x21, #256               // at most seven of them
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x19, x0
    mov x20, x0
    ADDR x0, SYM(ba_opened)
    mov x1, x24
    bl ba_import
    ADDR x9, SYM(ba_twice)
    ldr x9, [x9]
    cbz x9, 55f
    ADDR x0, SYM(ba_opened)
    mov x1, x24
    bl ba_import
55:
    ADDR x0, SYM(ba_imported)
    mov x1, x24
    bl ba_import
    ADDR x9, SYM(ba_exported)
    ldp x9, x2, [x9]
    cbz x9, 6f
    ADDR x0, ba_out_done
    mov x1, #ba_out_done_len
    mov x3, x24
    bl ba_line
6:  mov x0, x19
    sub x1, x20, x19
    b 9f
8:  mov x1, #0
9:  ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

NOTE_STACK
