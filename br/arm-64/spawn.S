// spawn.S (arm64): starts a program that br starts for the same command, and reads what it says. Never anything else, and never a br.
// As Rust's std::process::Command does: the name is looked for in our PATH, SIGPIPE ends it, and it gets none of our files.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

#define PIECE 65536        /* bytes to read at a time */

RODATA
#ifdef OS_WIN
sp_null: .asciz "NUL"
#else
sp_null: .asciz "/dev/null"
#endif
sp_path: .asciz "PATH="
sp_paths: .asciz "/bin:/usr/bin"   // where there is no PATH: glibc's

TEXT

#if !defined(OS_MAC) && !defined(OS_WIN)
// sp_places(const char *name) -> x0 what sys_spawn looks at: C strings, one behind the other, and an empty one (glibc's execvpe)
//   x19 the name  x20 its bytes with the NUL  x21 PATH  x22 the next place
sp_places:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, #0
    mov x9, #0                      // a slash in it?
1:  ldrb w10, [x19, x20]
    add x20, x20, #1
    cmp w10, #'/'
    csinc x9, x9, xzr, ne
    cbnz w10, 1b
    ADDR x21, sp_paths
    cbnz x9, 2f
    ADDR x0, sp_path
    bl SYM(env_find)
    cmp x0, #0
    csel x21, x0, x21, ne
    b 3f
2:  add x0, x20, #1                 // a path is the one place
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
21: ldrb w10, [x19, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    cmp x9, x20
    b.lo 21b
    b 9f
3:  mov x9, x21
    mov x11, #1                     // folders
    mov x12, #2                     // bytes
31: ldrb w10, [x9], #1
    add x12, x12, #1
    cmp w10, #':'
    cinc x11, x11, eq
    cbnz w10, 31b
    add x13, x20, #1
    madd x0, x11, x13, x12
    bl SYM(arena_alloc)
    mov x22, x0
    ldrb w10, [x19]
    cbz w10, 9f                     // no name is nowhere
    mov x9, x22
4:  mov x11, x9                     // a folder, a slash, and the name. Without a folder it is the name alone
5:  ldrb w10, [x21], #1
    cbz w10, 6f
    cmp w10, #':'
    b.eq 6f
    strb w10, [x9], #1
    b 5b
6:  cmp x9, x11
    b.eq 7f
    mov w12, #'/'
    strb w12, [x9], #1
7:  mov x12, #0
71: ldrb w13, [x19, x12]
    strb w13, [x9], #1
    add x12, x12, #1
    cmp x12, x20
    b.lo 71b
    cbnz w10, 4b
9:  mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
#endif

// sp_file(kind, flags, i32 *ours) -> x0 the file that the program gets for RUN_SAME (-1), RUN_NOTHING or RUN_READ, or -errno below -1.
// ours: the end that we read, or -1
sp_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x2
    mov w9, #-1
    str w9, [x19]
    cmp x0, #RUN_NOTHING
    b.lo 8f
    b.hi 1f
    ADDR x0, sp_null
    mov x2, #0
    bl SYM(sys_open)
    b 9f
1:  add x0, sp, #32
    bl SYM(sys_pipe)
    tbnz x0, #63, 9f
    ldr w9, [sp, #32]
    str w9, [x19]
    ldrsw x0, [sp, #36]
    b 9f
8:  mov x0, #-1
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sp_give(x0 = const STR *) -> x0 the file from which the program reads these bytes and then the end, or -errno below -1
sp_give:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32]: i32[2], the pipe
    mov x19, x0
    ldr x9, [x19, #8]
    cmp x9, #RUN_GIVE_MOST
    b.hi 8f
    add x0, sp, #32
    bl SYM(sys_pipe)
    tbnz x0, #63, 9f
    ldp x1, x2, [x19]
    ldrsw x0, [sp, #36]
    bl SYM(write_all)
    mov x20, x0
    ldrsw x0, [sp, #36]
    bl SYM(sys_close)
    ldrsw x0, [sp, #32]
    tbz x20, #63, 9f
    bl SYM(sys_close)
8:  mov x0, #-E_INVAL
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// sp_now() -> x0 milliseconds since 1970
sp_now:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    add x0, sp, #16
    bl SYM(sys_clock)
    ldp x9, x10, [sp, #16]
    mov x11, #1000
    mul x9, x9, x11
    movz x12, #0x4240               // 1,000,000
    movk x12, #0xf, lsl #16
    udiv x10, x10, x12
    add x0, x9, x10
    ldp x29, x30, [sp], #32
    ret

// sp_left(i64 *end) -> x0 the milliseconds until then, 0 if that is over, -1 if there is no end
sp_left:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    ldr x19, [x0]
    mov x0, #-1
    cbz x19, 1f
    bl sp_now
    subs x0, x19, x0
    csel x0, x0, xzr, gt
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// sp_take(i32 *fd, said) -> what is there now goes behind said (STR, room). At its end the file is closed, and fd is -1
//   x19 fd  x20 said
sp_take:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x20]
    ldr x11, [x20, #16]
    sub x12, x11, x10
    cmp x12, #PIECE
    b.hs 3f
    add x11, x11, #PIECE            // more room: twice as much, and moved there
    lsl x11, x11, #1
    str x11, [x20, #16]
    mov x0, x11
    bl SYM(arena_alloc)
    ldp x9, x10, [x20]
    str x0, [x20]
    mov x12, #0
1:  cmp x12, x10
    b.hs 3f
    ldr q0, [x9, x12]               // rooms are multiples of 16
    str q0, [x0, x12]
    add x12, x12, #16
    b 1b
3:  ldp x9, x10, [x20]
    ldr w0, [x19]
    add x1, x9, x10
    mov x2, #PIECE
    bl SYM(sys_read)
    cmn x0, #E_INTR
    b.eq 9f
    cmp x0, #0
    b.le 8f
    ldr x10, [x20, #8]
    add x10, x10, x0
    str x10, [x20, #8]
    b 9f
8:  ldr w0, [x19]
    bl SYM(sys_close)
    mov w9, #-1
    str w9, [x19]
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t run_program(RUN *run): 0 it ran, and RUN_STATUS says how it ended; 1 it couldn't be started, and RUN_WHY has the errno; 2 it was
// killed at the limit; or NOT_MINE. RUN_SAID and RUN_COMPLAINED are whole after 0, and RUN_WHY is 1 then if it left a core dump
//   x19 run  x20 the pid
#define RP_FDS 32          /* i32[3]: its first three files */
#define RP_STATUS 44       /* i32 */
#define RP_POLL 48         /* struct pollfd[2]: i32 file, i16 what for, i16 what is */
#define RP_END 64          /* i64: when it has to be done, in milliseconds since 1970, or 0 */
.macro CLOSE_ITS at             // ours of a file that it has now
    ldr w0, [sp, #(RP_FDS + \at)]
    tbnz w0, #31, 10f
    bl SYM(sys_close)
10:
.endm
FN(run_program)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    stp xzr, xzr, [x19, #RUN_SAID]
    str xzr, [x19, #(RUN_SAID + 16)]
    stp xzr, xzr, [x19, #RUN_COMPLAINED]
    str xzr, [x19, #(RUN_COMPLAINED + 16)]
    // Its files
    mov w9, #-1
    str w9, [sp, #RP_FDS]
    str w9, [sp, #(RP_FDS + 4)]
    str w9, [sp, #(RP_FDS + 8)]
    str w9, [sp, #RP_POLL]
    str w9, [sp, #(RP_POLL + 8)]
    ldr w0, [x19, #RUN_IN]
    cmp w0, #RUN_GIVE
    b.ne 05f
    ldr x0, [x19, #RUN_GIVEN]
    bl sp_give
    b 06f
05: mov x1, #O_RDONLY
    add x2, sp, #RP_POLL
    bl sp_file
06: str w0, [sp, #RP_FDS]
    cmn x0, #1
    b.lt 90f
    ldr w0, [x19, #RUN_OUT]
    mov x1, #O_WRONLY
    add x2, sp, #RP_POLL
    bl sp_file
    str w0, [sp, #(RP_FDS + 4)]
    cmn x0, #1
    b.lt 90f
    ldr w0, [x19, #RUN_ERR]
    mov x1, #O_WRONLY
    add x2, sp, #(RP_POLL + 8)
    bl sp_file
    str w0, [sp, #(RP_FDS + 8)]
    cmn x0, #1
    b.lt 90f
    mov x9, #0                      // where one of the first three was closed, ours would be there: that isn't done here
    add x10, sp, #RP_FDS
1:  ldr w11, [x10, x9, lsl #2]
    cmp w11, #3
    b.lo 98f
    add x9, x9, #1
    cmp x9, #3
    b.lo 1b
    str xzr, [sp, #RP_END]
    ldr x20, [x19, #RUN_LIMIT]
    cbz x20, 2f
    bl sp_now
    add x20, x20, x0
    str x20, [sp, #RP_END]
2:  bl SYM(log_given)
    ldr x0, [x19, #RUN_NAME]
#if !defined(OS_MAC) && !defined(OS_WIN)
    bl sp_places
#endif
    ldr x1, [x19, #RUN_ARGV]
    ldr x2, [x19, #RUN_ENVP]
    cbnz x2, 3f
    ADDR x2, SYM(g_ctx)
    ldr x2, [x2, #CTX_ENVP]
3:  ldr x3, [x19, #RUN_FOLDER]
    add x4, sp, #RP_FDS
    bl SYM(sys_spawn)
    mov x20, x0
    bl SYM(log_hidden)
    CLOSE_ITS 0
    CLOSE_ITS 4
    CLOSE_ITS 8
    tbnz x20, #63, 91f
    // What it says, both at once: neither may wait for us
    mov w9, #1                      // POLLIN
    strh w9, [sp, #(RP_POLL + 4)]
    strh w9, [sp, #(RP_POLL + 12)]
4:  ldr w9, [sp, #RP_POLL]
    ldr w10, [sp, #(RP_POLL + 8)]
    and w9, w9, w10
    tbnz w9, #31, 6f                // both are done
    strh wzr, [sp, #(RP_POLL + 6)]
    strh wzr, [sp, #(RP_POLL + 14)]
    add x0, sp, #RP_END
    bl sp_left
    cbz x0, 80f
    mov x2, x0
    add x0, sp, #RP_POLL
    mov x1, #2
    bl SYM(sys_poll)
    cmp x0, #0
    b.eq 4b
    b.gt 5f
    cmn x0, #E_INTR
    b.eq 4b
    b 80f
5:  ldrh w9, [sp, #(RP_POLL + 6)]
    cbz w9, 51f
    add x0, sp, #RP_POLL
    add x1, x19, #RUN_SAID
    bl sp_take
51: ldrh w9, [sp, #(RP_POLL + 14)]
    cbz w9, 4b
    add x0, sp, #(RP_POLL + 8)
    add x1, x19, #RUN_COMPLAINED
    bl sp_take
    b 4b
    // How it ends
6:  mov x0, x20
    add x1, sp, #RP_STATUS
    ldr x2, [sp, #RP_END]
    cmp x2, #0
    cset x2, ne                     // WAIT_NOHANG
    bl SYM(sys_wait)
    cmp x0, #0
    b.gt 7f
    b.lt 61f
    add x0, sp, #RP_END
    bl sp_left
    cbz x0, 80f
    mov x0, #1
    bl SYM(sys_sleep)
    b 6b
61: cmn x0, #E_INTR
    b.eq 6b
    b 98f
7:  ldr w9, [sp, #RP_STATUS]
    ubfx x10, x9, #8, #8
    ands w9, w9, #127
    neg x11, x9
    csel x10, x10, x11, eq
    str x10, [x19, #RUN_STATUS]
    ldr w9, [sp, #RP_STATUS]        // did it leave a core dump?
    ubfx x9, x9, #7, #1
    str x9, [x19, #RUN_WHY]
    mov x0, #0
    b 99f
80: mov x0, x20                     // too late. Only this one, and it is waited for
    mov x1, #SIG_KILL
    bl SYM(sys_kill)
81: mov x0, x20
    add x1, sp, #RP_STATUS
    mov x2, #0
    bl SYM(sys_wait)
    cmn x0, #E_INTR
    b.eq 81b
    mov x0, #2
    b 99f
90: mov x20, x0
    CLOSE_ITS 0
    CLOSE_ITS 4
    CLOSE_ITS 8
    ldr w0, [sp, #RP_POLL]
    tbnz w0, #31, 901f
    bl SYM(sys_close)
901: ldr w0, [sp, #(RP_POLL + 8)]
    tbnz w0, #31, 91f
    bl SYM(sys_close)
91: neg x20, x20
    str x20, [x19, #RUN_WHY]
    mov x0, #1
    b 99f
98: mov x0, #NOT_MINE
99: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(run_program)

NOTE_STACK
