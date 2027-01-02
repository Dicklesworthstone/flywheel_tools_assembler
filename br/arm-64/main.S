// main.S (arm64): which command this is, and its handler.
// A handler returns its status (0..255), or NOT_MINE for what this port doesn't do yet: then the line ends with 97 and a plain
// error, and nothing was printed, written, created or locked before that.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"

RODATA
rust_log:  .asciz "RUST_LOG="
TEXT_LIT not_ported, "br: this port doesn't do that yet\n"

BSS_SYM(note_first, 8, 3)         // 1 if the note goes out before the answer
BSS_SYM(g_log, 16, 3)             // the place of RUST_LOG in the environment, and what stood there
BSS_SYM(g_notice, 16, 3)          // STR: what `br` says on standard error before it begins with the command

TEXT

// text_is(address, length, C string): 1 if they are the same
FN(text_is)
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
END(text_is)

// c_length(C string)
FN(c_length)
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret
END(c_length)

// env_find(C string "NAME="): the value, a C string, or 0
FN(env_find)
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_ENVP]
1:  ldr x10, [x9], #8
    cbz x10, 4f
    mov x11, x0
2:  ldrb w12, [x11], #1
    cbz w12, 3f
    ldrb w13, [x10], #1
    cmp w12, w13
    b.eq 2b
    b 1b
3:  mov x0, x10
    ret
4:  mov x0, #0
    ret
END(env_find)

// quiet_log(): RUST_LOG says how much `br` logs on standard error: its own steps and its database engine's, with times and numbers of regions, so
// no two runs print the same. This port has neither, and its answers don't depend on it: whatever RUST_LOG says, a command sees it empty, and
// there is no log (as in the Rattle port, DISC-305 there). A release of `br` logs only errors by default, and RUST_LOG=error or off is the
// same as none. `br doctor` reports what RUST_LOG says, and the programs that a command starts get it as it is: between log_given and log_hidden,
// and nowhere else, because whoever finds it set ends with 97
quiet_log:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ADDR x0, rust_log
    bl SYM(env_find)
    cbz x0, 9f
    sub x10, x0, #9                 // where "RUST_LOG=" begins
    ADDR x9, SYM(g_ctx)
    ldr x11, [x9, #CTX_ENVP]
2:  ldr x9, [x11], #8
    cmp x9, x10
    b.ne 2b
    sub x11, x11, #8
    ADDR x9, SYM(g_log)
    stp x11, x10, [x9]
    ADDR x9, rust_log
    str x9, [x11]
9:  ldp x29, x30, [sp], #16
    ret

// log_given(): RUST_LOG as it was given, for a program that this one starts. Changes x9 to x11 only
FN(log_given)
    ADDR x9, SYM(g_log)
    ldp x10, x11, [x9]
    cbz x10, 1f
    str x11, [x10]
1:  ret
END(log_given)

// log_hidden(): and away with it again. Changes x9 to x11 only
FN(log_hidden)
    ADDR x9, SYM(g_log)
    ldr x10, [x9]
    cbz x10, 1f
    ADDR x11, rust_log
    str x11, [x10]
1:  ret
END(log_hidden)

// br_main(): the exit status
FN(br_main)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    ADDR x19, SYM(g_ctx)
    bl SYM(files_begin)
    bl SYM(line_read)               // the global options and the command, into g_ctx
    cmn x0, #1
    b.eq 8f
    mov x20, x0
    cmp x0, #1
    b.lo 22f
    b.eq 21f
    add x0, x19, #CTX_NOTE          // wrong use: the message is in the note, and no command runs
    bl SYM(usage_name)
    mov x0, #1
    bl SYM(sys_pipe_signal)
    mov x21, #1
    b 2f
21: add x0, x19, #CTX_OUT_PTR       // help: the answer is there already
    bl SYM(usage_name)
    mov x20, #0
    mov x21, #1
    b 5f
22: mov x20, #0
    bl SYM(line_cmd_id)
    cmp x0, #CMD_VERSION_FLAG
    b.ne 10f
    bl SYM(cmd_version_flag)
    mov x21, #1
    b 5f
10: // each handler in the table: name, function
    ADDR x20, handlers
    ldr x21, [x19, #CTX_CMD]
    cbz x21, 8f
    ldr x0, [x19, #CTX_ARGV]
    ldr x21, [x0, x21, lsl #3]      // the command word
1:  ldr x1, [x20]
    cbz x1, 8f
    mov x0, x21
    bl SYM(c_equal)
    cbnz x0, 4f
    add x20, x20, #16
    b 1b
4:  mov x21, x20
    bl SYM(env_unread)
    bl quiet_log
    mov x0, #0
    bl SYM(folder_gone)
    cmn x0, #1
    b.eq 8f
    cbz x0, 44f
    mov x20, x0
    mov x21, #0
    b 45f
44: bl SYM(read_begin)
41: ldr x1, [x21, #8]
    blr x1
    bl SYM(read_again)              // a commit came between two pages
    cmn x0, #2                      // READ_AGAIN
    b.eq 41b
    bl SYM(unread_settle)           // dates that `br` can't read either
    cmn x0, #2
    b.eq 41b
    cmn x0, #1
    b.ne 42f
    bl SYM(elsewhere_try)           // its ids may be another tracker's
    cmn x0, #2
    b.eq 41b
    cmn x0, #1
    b.eq 8f
    mov x20, x0
    mov x21, #0
    b 45f
42: mov x20, x0
45: bl SYM(toon_finish)             // --format toon, for all commands
    cbnz x0, 8f
    cbz x21, 46f
    mov x0, x20
    bl SYM(read_settle)             // the locks that `br` reads with
    cmn x0, #2
    b.eq 41b
    cmn x0, #1
    b.eq 8f
    mov x20, x0
    bl SYM(wal_settle)              // mend loose namespace sidecars only once the command has its answer
    cbnz x0, 8f
46: mov x0, x20
    bl SYM(sync_settle)             // behind those: orphans --fix has both
    cbnz x0, 47f
    mov x0, x20
    bl SYM(mend_settle)             // rows of `metadata` that br puts right although the command changes nothing
    cbnz x0, 47f
    mov x0, x20
    bl SYM(autosync_settle)         // the lock that br had for that import
    cbnz x0, 8f
    bl SYM(pending_settle)          // the database that an import before the command made
    cbz x0, 5f
47: cbz x21, 8f                     // somebody else's commit was faster
    bl SYM(command_again)
    cmn x0, #2
    b.eq 41b
    cmn x0, #1
    b.eq 8f
    mov x20, x0
    mov x21, #0
    b 45b
5:  mov x0, x20
    bl SYM(elsewhere_settle)
    ADDR x9, SYM(g_notice)
    ldp x1, x2, [x9]
    cbz x2, 55f
    mov x0, #2
    bl SYM(write_all)
55: bl SYM(bars_out)
    ADDR x9, SYM(note_first)
    ldr x9, [x9]
    cbz x9, 6f
    ldp x1, x2, [x19, #CTX_NOTE]
    stp xzr, xzr, [x19, #CTX_NOTE]
    mov x0, #2
    bl SYM(write_all)
6:  bl SYM(panic_due)
    ldp x0, x1, [x19, #CTX_OUT_PTR]
    mov x2, x20
    cmp x21, #1
    cset x3, eq
    bl SYM(answer_out)
    mov x20, x0
2:  ldp x1, x2, [x19, #CTX_NOTE]
    cbz x2, 3f
    mov x0, #2
    bl SYM(write_all)
    cbz x0, 3f
    cbz x20, 3f
    cmp x21, #1
    b.eq 3f
    bl SYM(run_abort)               // an error goes through eprintln!, which panics where it can't write
3:  mov x0, x20
    b 9f
8:  ldr x9, [x19, #CTX_FAULT]       // the command didn't come to its work, and for br neither
    cbnz x9, 81f
    cbz x21, 85f
    bl SYM(refused_why)
    ldr x9, [x19, #CTX_FAULT]
    cbz x9, 85f
81:
    str xzr, [x19, #CTX_FAULT]
    str xzr, [x19, #CTX_OUT_LEN]
    ldp x10, x11, [x9, #FT_NOTE]
    stp x10, x11, [x19, #CTX_NOTE]
    ldr x20, [x9, #FT_STATUS]
    ldp x0, x1, [x9, #FT_OUT]
    bl SYM(out_bytes)
    mov x21, #0
    b 45b
85: mov x0, #2
    ADDR x1, not_ported
    mov x2, #not_ported_len
    bl SYM(write_all)
    mov x0, #97
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(br_main)

// command_ends(): br ends here, before the command has begun, and however deep we are: with the error that is kept (fault_keep), or as something
// that isn't ported. Nobody has read or written the tracker yet. Doesn't return
FN(command_ends)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    ADDR x19, SYM(g_ctx)
    ldr x20, [x19, #CTX_FAULT]
    cbz x20, 1f
    ldp x0, x1, [x20, #FT_NOTE]
    stp x0, x1, [x19, #CTX_NOTE]
    bl SYM(elsewhere_hush)
    ADDR x9, SYM(g_notice)
    ldp x1, x2, [x9]
    mov x0, #2
    bl SYM(write_all)
    bl SYM(bars_out)
    ldp x0, x1, [x20, #FT_OUT]
    ldr x2, [x20, #FT_STATUS]
    mov x3, #0
    bl SYM(answer_out)
    mov x20, x0
    ldp x1, x2, [x19, #CTX_NOTE]
    mov x0, #2
    bl SYM(write_all)
    mov x0, x20
    bl SYM(sys_exit)
1:  mov x0, #2
    ADDR x1, not_ported
    mov x2, #not_ported_len
    bl SYM(write_all)
    mov x0, #97
    bl SYM(sys_exit)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(command_ends)

// out_as_note(x0 = a length of the answer): what stands behind it goes to standard error, behind what is there already
FN(out_as_note)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    ADDR x19, SYM(g_ctx)
    ldp x20, x21, [x19, #CTX_OUT_PTR]
    str x0, [x19, #CTX_OUT_LEN]
    add x20, x20, x0
    sub x21, x21, x0
    ldr x22, [x19, #(CTX_NOTE + 8)]
    add x0, x21, x22
    bl SYM(arena_alloc)
    ldr x10, [x19, #CTX_NOTE]
    add x11, x21, x22
    stp x0, x11, [x19, #CTX_NOTE]
0:  cbz x22, 1f
    ldrb w9, [x10], #1
    strb w9, [x0], #1
    sub x22, x22, #1
    b 0b
1:  cbz x21, 2f
    ldrb w9, [x20], #1
    strb w9, [x0], #1
    sub x21, x21, #1
    b 1b
2:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(out_as_note)

// one_terminal() -> x0 1 if the answer and the notes go to one terminal: there it can be seen in which order they come
FN(one_terminal)
    sub sp, sp, #(16 + 2 * STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    mov x0, #1
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 8f
    mov x0, #2
    bl SYM(sys_isatty)
    cmp x0, #1
    b.ne 8f
    mov x0, #1
    add x1, sp, #16
    bl SYM(sys_fstat)
    cbnz x0, 8f
    mov x0, #2
    add x1, sp, #(16 + STAT_STRUCT)
    bl SYM(sys_fstat)
    cbnz x0, 8f
    ldr w9, [sp, #16]
    ldr w10, [sp, #(16 + STAT_STRUCT)]
    cmp w9, w10
    b.ne 8f
    ldr x9, [sp, #(16 + STAT_INO_OFF)]
    ldr x10, [sp, #(16 + STAT_STRUCT + STAT_INO_OFF)]
    cmp x9, x10
    cset x0, eq
    b 9f
8:  mov x0, #0
9:  ldp x29, x30, [sp]
    add sp, sp, #(16 + 2 * STAT_STRUCT)
    ret
END(one_terminal)

// note_here(x0 = a length of the answer): out_as_note, but where both go to one terminal it stays between the lines of the answer, as br writes it
FN(note_here)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl SYM(one_terminal)
    cbnz x0, 1f
    mov x0, x19
    bl SYM(out_as_note)
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(note_here)

// out_as_note_first(x0 = a length of the answer): the same, for what br writes before its answer: it matters where both go to one place
FN(out_as_note_first)
    ADDR x9, SYM(note_first)
    mov x10, #1
    str x10, [x9]
    b SYM(out_as_note)
END(out_as_note_first)

// int64_t c_equal(const char *a, const char *b): 1 if they are the same text
FN(c_equal)
1:  ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    cmp w3, w4
    b.ne 2f
    cbnz w3, 1b
    mov x0, #1
    ret
2:  mov x0, #0
    ret
END(c_equal)

RODATA
// The addresses of name and handler; a 0 ends it. include/handlers.h has the list for both machines.
.macro ENTRY text, function
    .quad \text
    .quad \function
.endm
.macro NAME label, text
\label: .asciz "\text"
.endm
#define HANDLER(id, text, function) NAME h_##id, text
#include "handlers.h"
#undef HANDLER
RELRO
.p2align 3
handlers:
#define HANDLER(id, text, function) ENTRY h_##id, SYM(function)
#include "handlers.h"
    .quad 0

NOTE_STACK
