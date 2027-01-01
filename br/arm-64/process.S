// process.S (arm64): what surrounds a run: the files 0 to 2, a working folder that is gone, an answer that can't be written, and the program's name.
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"

#define SIG_ABRT 6
#ifndef E_BADF
#define E_BADF 9
#endif
#ifndef E_PIPE
#define E_PIPE 32
#endif
#define CWD_CAP 4096
BSS_SYM(g_panic, 16, 3)             // STR: br panics instead of an answer

RODATA
pr_null: .asciz "/dev/null"
pr_dot: .asciz "."
pr_error: .asciz "\"error\":"
pr_beads: .asciz "beads"
.p2align 2
TEXT_LIT pr_failed, "Error: failed to serialize "
TEXT_LIT pr_json, "JSON"
TEXT_LIT pr_toon, "TOON"
TEXT_LIT pr_output, " output: "
TEXT_LIT pr_io, "Error: I/O error: "
TEXT_LIT pr_thread, "\nthread 'main' ("
TEXT_LIT pr_panicked, ") panicked at "
TEXT_LIT pr_stdout, "/rustc/90850177249efe0321573c569aec5d12b257f8d6/library/std/src/io/stdio.rs:1168:9:\nfailed printing to stdout: "
pr_trace: .asciz "RUST_BACKTRACE="
.p2align 2
TEXT_LIT pr_panic_end, "\nnote: run with `RUST_BACKTRACE=1` environment variable to display a backtrace\n"
.p2align 2
pr_names:                               // the variables that name a tracker
    .asciz "BEADS_DIR="
    .asciz "BD_DB="
    .asciz "BD_DATABASE="
    .asciz "BEADS_DB="
    .byte 0
pr_blind:                               // the commands that never ask where they are
    .byte CMD_VERSION, CMD_COMPLETIONS, CMD_CAPABILITIES, CMD_SCHEMA, CMD_ROBOT_DOCS, CMD_ROBOT_DOCS_GUIDE, CMD_UPGRADE, CMD_CONFIG_SCHEMA, 0

TEXT

// void files_begin(void): a file of 0 to 2 that is closed becomes /dev/null, as Rust's start does it. So no database is ever opened as one of them
FN(files_begin)
    stp x29, x30, [sp, #-(32 + STAT_STRUCT)]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, #0
1:  mov x0, x19
    add x1, sp, #32
    bl SYM(sys_fstat)
    cmn x0, #E_BADF
    b.ne 2f
    ADDR x0, pr_null
    mov x1, #O_RDWR
    mov x2, #0
    bl SYM(sys_open)                // the lowest number that is free: this one
2:  add x19, x19, #1
    cmp x19, #3
    b.lo 1b
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #(32 + STAT_STRUCT)
    ret
END(files_begin)

// pr_there(x0 C string): 1 if it is a whole path with a tracker's folder in it
pr_there:
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 9f
1:  ldrb w9, [x0], #1
    cbz w9, 9f
    CMP_SEP w9
    b.ne 1b
    ldrb w9, [x0]
    cmp w9, #'.'
    b.eq 2f
    cmp w9, #'_'
    b.ne 1b
2:  mov x10, x0
    ADDR x11, pr_beads
3:  add x10, x10, #1
    ldrb w9, [x10]
    ldrb w12, [x11], #1
    cbz w12, 4f
    cmp w9, w12
    b.eq 3b
    b 1b
4:  cbz w9, 5f
    CMP_SEP w9
    b.ne 1b
5:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// int64_t folder_gone(uint64_t is_sync): 0, or the status with br's error if the working folder was deleted and br would have asked for it; or NOT_MINE.
// Without this we would find a tracker through "..", which the system still knows. `sync` asks by itself, behind the checks of its line
FN(folder_gone)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x21, x0
#ifdef OS_MAC
    mov x0, #CWD_CAP
    bl SYM(arena_alloc)
    mov x1, x0
    ADDR x0, pr_dot
    bl SYM(sys_realpath)
#else
    mov x0, #CWD_CAP
    bl SYM(arena_alloc)
    mov x1, #CWD_CAP
    bl SYM(sys_getcwd)
#endif
    cmn x0, #E_NOENT
    b.ne 8f
    mov x19, x0
    bl SYM(line_cmd_id)
    mov x20, x0
    cbnz x21, 11f
    cmp x0, #CMD_SYNC
    b.eq 8f
11: cmp x0, #CMD_AGENTS
    b.eq 5f
    cmp x0, #CMD_CONFIG_EDIT        // it may be about the settings at home
    b.ne 12f
    mov x0, #NOT_MINE
    b 9f
12:
    ADDR x9, pr_blind
1:  ldrb w10, [x9], #1
    cbz w10, 2f
    cmp x10, x20
    b.eq 8f
    b 1b
2:  mov w0, #OPT_DB
    bl SYM(line_global)
    cbnz x0, 4f
    ADDR x21, pr_names
3:  ldrb w9, [x21]
    cbz w9, 5f
    mov x0, x21
    bl SYM(env_find)
    cbnz x0, 4f
31: ldrb w9, [x21], #1
    cbnz w9, 31b
    b 3b
4:  bl pr_there                     // it is named: a path from here can't be followed
    cbnz x0, 8f
    mov x0, #NOT_MINE
    b 9f
5:  mov x0, x19
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    bl SYM(error_io)
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(folder_gone)

// pr_say(x0 text, x1 length): to standard error
pr_say:
    mov x2, x1
    mov x1, x0
    mov x0, #2
    b SYM(write_all)

// void run_abort(void): as Rust ends with panic = "abort"
FN(run_abort)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    bl SYM(sys_getpid)
    mov x1, #SIG_ABRT
    bl SYM(sys_kill)
    mov x0, #134
    bl SYM(sys_exit)
    ldp x29, x30, [sp], #16
    ret
END(run_abort)

// int64_t answer_out(const uint8_t *text, uint64_t n, int64_t status, uint64_t is_page): the answer to standard output, and the status to end with.
// A page of clap's goes out as far as it can. JSON and TOON go through a writer that says what went wrong and ends with 8; that nobody reads
// is no fault for it. Everything else is println!'s: without a reader the signal ends it, and with another error it panics.
// x19 text, x20 length, x21 status, x22 1 for JSON and TOON, x23 -errno
FN(answer_out)
    stp x29, x30, [sp, #-128]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x24, x3
    cbz x1, 8f
    cbnz x3, 1f
    bl SYM(error_is_json)
    mov x22, x0
1:  mov x0, x22
    bl SYM(sys_pipe_signal)
    mov x0, #1
    mov x1, x19
    mov x2, x20
    bl SYM(write_all)
    cbz x0, 8f
    cbnz x24, 8f
    cmn x0, #E_BADF                 // only open for reading: Rust takes that for a file that isn't there
    b.eq 8f
    mov x23, x0
    ADDR x9, SYM(g_ctx)
    ldp x1, x0, [x9, #CTX_NOTE]
    stp xzr, xzr, [x9, #CTX_NOTE]
    cbz x0, 2f
    mov x2, x0
    mov x0, #2
    bl SYM(write_all)
2:  mov x0, x23
    add x1, sp, #64
    bl SYM(error_os)
    cbz x0, 3f
    stp xzr, xzr, [sp, #64]
3:  bl SYM(line_cmd_id)
    mov x24, x0
    cbz x22, 5f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_TOON
    b.ne 4f
    ldrb w9, [x19]
    cmp w9, #'['
    b.eq 4f
    cmp w9, #'{'
    b.ne 6f
    cbz x21, 32f                    // an error is println!'s, too
    cmp x20, #12
    b.lo 4f
    ldp w9, w10, [x19, #4]          // {\n  "error"
    ADDR x11, pr_error
    ldp w11, w12, [x11]
    cmp w9, w11
    b.ne 4f
    cmp w10, w12
    b.eq 6f
32: cmp x24, #CMD_SYNC              // and so is this one
    b.ne 4f
    mov w0, #OPT_STATUS
    bl SYM(line_global)
    cbnz x0, 6f
4:  cmn x23, #E_PIPE
    b.eq 8f
    ADDR x0, pr_failed
    mov x1, #pr_failed_len
    bl pr_say
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_TOON
    ADDR x0, pr_json
    ADDR x1, pr_toon
    csel x0, x0, x1, eq
    mov x1, #pr_json_len
    bl pr_say
    ADDR x0, pr_output
    mov x1, #pr_output_len
    bl pr_say
41: ldp x0, x1, [sp, #64]
    bl pr_say
    ADDR x0, pr_panic_end           // its first byte ends the line
    mov x1, #1
    bl pr_say
    cmp x24, #CMD_DOCTOR            // ends by itself
    b.ne 42f
    cbnz x21, 8f
42: mov x21, #8
    b 8f
5:  cmp x24, #CMD_COMPLETIONS
    b.ne 6f
    ADDR x0, pr_io
    mov x1, #pr_io_len
    bl pr_say
    b 41b
6:  bl pr_thread_says
    ADDR x0, pr_stdout
    mov x1, #pr_stdout_len
    bl pr_say
    ldp x0, x1, [sp, #64]
    bl pr_say
    ADDR x0, pr_panic_end
    mov x1, #pr_panic_end_len
    bl pr_say
    bl SYM(run_abort)
8:  mov x0, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #128
    ret
END(answer_out)

// pr_thread_says(): how each panic begins
.p2align 2
pr_thread_says:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    ADDR x0, pr_thread
    mov x1, #pr_thread_len
    bl pr_say
    bl SYM(sys_getpid)
    add x9, sp, #48                 // the number, from its end
    mov x12, #10
7:  udiv x10, x0, x12
    msub x11, x10, x12, x0
    add w11, w11, #'0'
    sub x9, x9, #1
    strb w11, [x9]
    mov x0, x10
    cbnz x0, 7b
    add x1, sp, #48
    sub x1, x1, x9
    mov x0, x9
    bl pr_say
    ADDR x0, pr_panicked
    mov x1, #pr_panicked_len
    bl pr_say
    ldp x29, x30, [sp], #48
    ret

// int64_t panic_worded(void): 1 if the words of a panic are known: with RUST_BACKTRACE br adds where each of its functions was
FN(panic_worded)
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, pr_trace
    bl SYM(env_find)
    cbz x0, 7f
    ldrb w9, [x0]
    cmp w9, #'0'
    b.ne 8f
    ldrb w9, [x0, #1]
    cbnz w9, 8f
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp], #16
    ret
END(panic_worded)

// void panic_out(const uint8_t *p, uint64_t n): br panics here, and ends. The text: the place in its source, a colon, and what it says
FN(panic_out)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    bl pr_thread_says
    ldp x0, x1, [sp, #16]
    bl pr_say
    ADDR x0, pr_panic_end
    mov x1, #pr_panic_end_len
    bl pr_say
    bl SYM(run_abort)
    ldp x29, x30, [sp], #32
    ret
END(panic_out)

// int64_t panic_later(const uint8_t *p, uint64_t n): the same when everything is done that the command does before its answer. 0, or NOT_MINE
FN(panic_later)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x0, x1, [sp, #16]
    bl SYM(panic_worded)
    mov x9, x0
    mov x0, #NOT_MINE
    cbz x9, 9f
    ldp x10, x11, [sp, #16]
    ADDR x9, SYM(g_panic)
    stp x10, x11, [x9]
    mov x0, #0
9:  ldp x29, x30, [sp], #32
    ret
END(panic_later)

// void panic_due(void)
FN(panic_due)
    ADDR x9, SYM(g_panic)
    ldp x0, x1, [x9]
    cbz x1, 1f
    b SYM(panic_out)
1:  ret
END(panic_due)

// void usage_name(STR *text): clap's line "Usage: br .." has the name that the program was called by. It isn't always br: people link it as bd.
// Without a name, or with one that isn't UTF-8, "Usage: br list" is "Usage: list", and "Usage: br [OPTIONS]" stays
// x19 the STR, x20 the name, x21 its length, x22 where "br" stands
FN(usage_name)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ARGV]
    cbz x9, 9f
    ldr x9, [x9]
    cbz x9, 9f
    mov x20, x9                     // behind the last /
1:  ldrb w10, [x9], #1
    cbz w10, 2f
    CMP_SEP w10
    csel x20, x9, x20, eq
    b 1b
2:  sub x21, x9, x20
    sub x21, x21, #1
    cmp x21, #2
    b.ne 3f
    ldrb w9, [x20]
    ldrb w10, [x20, #1]
    cmp w9, #'b'
    b.ne 3f
    cmp w10, #'r'
    b.eq 9f
3:  mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cmp x0, #0
    csel x21, x21, xzr, ne
    ldp x9, x10, [x19]
    add x10, x9, x10
    mov w12, #'\n'                  // the byte before
4:  sub x11, x10, x9                // "Usage:" at the begin of a line, behind an escape or not
    cmp x11, #10
    b.lo 9f
    ldrb w11, [x9]
    cmp w11, #0x1b
    b.eq 5f
    cmp w11, #'U'
    ccmp w12, #'\n', #0, eq
    b.eq 6f
    mov w12, w11
    add x9, x9, #1
    b 4b
5:  ldrb w11, [x9], #1              // \e[1m
    cmp x9, x10
    b.hs 9f
    cmp w11, #'m'
    b.ne 5b
    b 4b
6:  ldr w11, [x9, #1]
    movz w13, #0x6173               // sage
    movk w13, #0x6567, lsl #16
    cmp w11, w13
    b.eq 7f
    mov w12, #'U'
    add x9, x9, #1
    b 4b
7:  add x9, x9, #6                  // to the b of br
71: cmp x9, x10
    b.hs 9f
    ldrb w11, [x9]
    cmp w11, #'b'
    b.eq 73f
    cmp w11, #0x1b
    b.eq 72f
    cmp w11, #' '
    b.ne 9f
    add x9, x9, #1
    b 71b
72: ldrb w11, [x9], #1
    cmp x9, x10
    b.hs 9f
    cmp w11, #'m'
    b.ne 72b
    b 71b
73: mov x22, x9
    cbnz x21, 74f
    add x11, x9, #4
    cmp x11, x10
    b.hi 9f
    ldrb w11, [x9, #2]
    cmp w11, #' '
    b.ne 9f
    ldrb w11, [x9, #3]
    cmp w11, #'a'
    b.lo 9f
74: ldp x9, x10, [x19]
    add x0, x10, x21
    bl SYM(arena_alloc)
    ldp x9, x10, [x19]
    add x10, x9, x10
    str x0, [x19]
    mov x12, x0
81: cmp x9, x22
    b.eq 82f
    ldrb w11, [x9], #1
    strb w11, [x12], #1
    b 81b
82: add x9, x9, #2
    cbnz x21, 83f
    add x9, x9, #1
    b 84f
83: ldrb w11, [x20], #1
    strb w11, [x12], #1
    subs x21, x21, #1
    b.ne 83b
84: cmp x9, x10
    b.hs 85f
    ldrb w11, [x9], #1
    strb w11, [x12], #1
    b 84b
85: ldr x0, [x19]
    sub x12, x12, x0
    str x12, [x19, #8]
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(usage_name)

NOTE_STACK
