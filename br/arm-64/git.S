// git.S (arm64): the git repository around a tracker, and git itself, as `br` starts it (cli/commands/stats.rs, git_repo_context and what is
// below it). `br` reads .git by itself where it can, and asks git where it can't.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "git.h"

#define G_IFMT  0xF000
#define G_IFDIR 0x4000
#define G_IFREG 0x8000

// st_mode of the struct stat at `base`
.macro G_MODE to, base
#ifdef OS_MAC
    ldrh \to, [\base, #STAT_MODE_OFF]
#else
    ldr \to, [\base, #STAT_MODE_OFF]
#endif
    and \to, \to, #G_IFMT
.endm

BSS_SYM(gt_vars, 8, 3)             // git's variables if they aren't ours, C strings and a 0 (git_clock)
BSS_SYM(gt_failed, 8, 3)           // RUN *: the last git that ran and said that something is wrong, or 0

RODATA
gt_env_path: .asciz "PATH="
gt_git: .asciz "git"
TEXT_LIT gt_env_now, "GIT_TEST_DATE_NOW="
gt_rev_parse: .asciz "rev-parse"
gt_toplevel: .asciz "--show-toplevel"
gt_rev_head: .asciz "HEAD"
TEXT_LIT gt_slash_git, "git"
TEXT_LIT gt_dot_git, ".git"
TEXT_LIT gt_head, "HEAD"
TEXT_LIT gt_commondir, "commondir"
TEXT_LIT gt_packed, "packed-refs"
TEXT_LIT gt_gitdir, "gitdir:"
TEXT_LIT gt_ref, "ref:"

RELRO
.p2align 3
gt_ask: .quad gt_rev_parse, gt_toplevel, gt_rev_head, 0

TEXT

// path_join(const uint8_t *p, uint64_t n, const uint8_t *q, uint64_t m, STR *out) -> 1: "p/q", or q if that is a whole path, with a NUL
// behind it. 0 if there is a NUL inside: no file has such a name
FN(path_join)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    cbz x22, 1f
    ldrb w9, [x21]
    cmp w9, #'/'
    csel x20, xzr, x20, eq
#ifdef OS_WIN
    cmp w9, #'\\'
    csel x20, xzr, x20, eq
    cmp x22, #2
    b.lo 1f
    ldrb w9, [x21, #1]
    cmp w9, #':'
    csel x20, xzr, x20, eq
#endif
1:  add x0, x20, x22
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x9, x0
    cbz x20, 3f
2:  ldrb w10, [x19], #1
    cbz w10, 8f
    strb w10, [x9], #1
    subs x20, x20, #1
    b.ne 2b
    cmp w10, #'/'
    b.eq 3f
#ifdef OS_WIN
    cmp w10, #'\\'
    b.eq 3f
    mov w10, #'\\'
#else
    mov w10, #SEP
#endif
    strb w10, [x9], #1
3:  cbz x22, 5f
4:  ldrb w10, [x21], #1
    cbz w10, 8f
    strb w10, [x9], #1
    subs x22, x22, #1
    b.ne 4b
5:  sub x9, x9, x0
    stp x0, x9, [x23]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(path_join)

// gt_begins(const STR *text, const uint8_t *with, uint64_t n) -> 1 if it does
gt_begins:
    ldp x9, x10, [x0]
    cmp x10, x2
    b.lo 8f
1:  ldrb w11, [x9], #1
    ldrb w12, [x1], #1
    cmp w11, w12
    b.ne 8f
    subs x2, x2, #1
    b.ne 1b
    mov x0, #1
    ret
8:  mov x0, #0
    ret

// gt_text(const STR *folder, const uint8_t *name, uint64_t n, STR *out) -> 1: what stands in that file, without white space at both ends.
// 0 if it can't be read, or isn't UTF-8
gt_text:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..47] = STR path
    mov x19, x3
    mov x3, x2
    mov x2, x1
    ldp x0, x1, [x0]
    add x4, sp, #32
    bl SYM(path_join)
    cbz x0, 9f
    ldr x0, [sp, #32]
    mov x1, x19
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x0, x1, [x19]
    cbz x1, 7f
    bl SYM(k_utf8)
    cbz x0, 9f
    mov x0, x19
    bl SYM(text_trim)
7:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gt_is_safe(const STR *ref) -> 1 if it may be the name of a file below .git: no step up, and it doesn't begin at the root or with a dot alone
gt_is_safe:
    ldp x9, x10, [x0]
    add x10, x9, x10                // the end
    ldrb w11, [x9]
    cmp w11, #'/'
    b.eq 8f
    mov x12, #0                     // how many parts were there
1:  mov x13, x9                     // where the part begins
2:  cmp x9, x10
    b.hs 3f
    ldrb w11, [x9]
    cmp w11, #'/'
    b.eq 3f
    add x9, x9, #1
    b 2b
3:  sub x14, x9, x13
    cmp x14, #1
    b.ne 4f
    ldrb w11, [x13]
    cmp w11, #'.'
    b.ne 5f
    cbz x12, 8f                     // "./x": a part of its own only at the start
    b 5f
4:  cmp x14, #2
    b.ne 5f
    ldrb w11, [x13]
    cmp w11, #'.'
    b.ne 5f
    ldrb w11, [x13, #1]
    cmp w11, #'.'
    b.eq 8f
5:  add x12, x12, #1
    cmp x9, x10
    b.hs 7f
    add x9, x9, #1
    b 1b
7:  mov x0, #1
    ret
8:  mov x0, #0
    ret

// gt_packed_ref(const STR *folder, const STR *ref, STR *out) -> 1: the name of the commit from packed-refs, 0 if there is none
//   x19 ref  x20 the line, and the next one  x21 the end of the file  x22 the line's end  x23 out
gt_packed_ref:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR
    mov x19, x1
    mov x23, x2
    ADDR x1, gt_packed
    mov x2, #gt_packed_len
    add x3, sp, #64
    bl gt_text
    cbz x0, 9f
    ldp x20, x21, [sp, #64]
    add x21, x20, x21
1:  cmp x20, x21
    b.hs 8f
    mov x0, x20
    sub x1, x21, x20
    bl SYM(k_line)
    add x22, x20, x0
    mov x0, x20
    add x20, x22, #1
    mov x1, x22
    bl SYM(skip_white)
    cmp x0, x22
    b.hs 1b
    ldrb w9, [x0]
    cmp w9, #'#'
    b.eq 1b
    cmp w9, #'^'
    b.eq 1b
    mov x1, x22
    add x2, sp, #64
    bl gt_word
    mov x1, x22
    bl SYM(skip_white)
    mov x1, x22
    ldp x9, x10, [sp, #64]          // the commit
    stp x9, x10, [x23]
    add x2, sp, #64
    bl gt_word
    ldp x0, x9, [sp, #64]
    ldp x1, x2, [x19]
    cmp x9, x2
    b.ne 1b
    bl SYM(k_equal)
    cbz x0, 1b
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// gt_word(p, end, STR *out) -> behind it: what stands before the next white character
gt_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x0
1:  cmp x22, x20
    b.hs 2f
    mov x0, x22
    mov x1, x20
    bl SYM(white)
    cbnz x0, 2f
    add x22, x22, #1
    b 1b
2:  sub x9, x22, x19
    stp x19, x9, [x21]
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// gt_read_head(const STR *folder, STR *out) -> 1: the commit that HEAD of this .git means, 0 if there is none, or git has to say it
//   x19 .git  x20 out
gt_read_head:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR ref, [sp, #48..63] = STR the folder that all worktrees share, [sp, #64..79] = STR
    mov x19, x0
    mov x20, x1
    ADDR x1, gt_head
    mov x2, #gt_head_len
    add x3, sp, #32
    bl gt_text
    cbz x0, 9f
    add x0, sp, #32
    ADDR x1, gt_ref
    mov x2, #gt_ref_len
    bl gt_begins
    cbnz x0, 1f
    ldp x9, x10, [sp, #32]
    stp x9, x10, [x20]
    cmp x10, #0
    cset x0, ne
    b 9f
1:  ldp x9, x10, [sp, #32]
    mov x11, #gt_ref_len
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [sp, #32]
    cbz x10, 8f
    add x0, sp, #32
    bl SYM(text_trim)
    ldr x9, [sp, #40]
    cbz x9, 8f

    ldp x9, x10, [x19]
    stp x9, x10, [sp, #48]
    mov x0, x19
    ADDR x1, gt_commondir
    mov x2, #gt_commondir_len
    add x3, sp, #64
    bl gt_text
    cbz x0, 2f
    ldp x2, x3, [sp, #64]
    cbz x3, 2f
    ldp x0, x1, [x19]
    add x4, sp, #48
    bl SYM(path_join)
    cbz x0, 8f

2:  add x0, sp, #32
    bl gt_is_safe
    cbz x0, 3f
    mov x0, x19
    ldp x1, x2, [sp, #32]
    mov x3, x20
    bl gt_text
    ldr x9, [x20, #8]
    cmp x9, #0
    csel x0, x0, xzr, ne
    cbnz x0, 9f
    add x0, sp, #48
    ldp x1, x2, [sp, #32]
    mov x3, x20
    bl gt_text
    ldr x9, [x20, #8]
    cmp x9, #0
    csel x0, x0, xzr, ne
    cbnz x0, 9f
3:  add x0, sp, #48
    add x1, sp, #32
    mov x2, x20
    bl gt_packed_ref
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// gt_from_git(const char *folder, STR *root, STR *head) -> 1, 0 if git finds nothing, or NOT_MINE
gt_from_git:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..63] = STR
    mov x20, x1
    mov x21, x2
    ADDR x1, gt_ask
    mov x2, #GIT_OUTPUT
    add x3, sp, #48
    bl SYM(git_run)
    cmp x0, #1
    b.ne 9f
    ldp x0, x1, [sp, #48]
    add x2, sp, #48
    bl SYM(text_lossy)
    ldp x19, x22, [sp, #48]
    add x22, x19, x22
    mov x0, x20
    bl gt_line
    ldr x9, [x20, #8]
    cbz x9, 8f
    mov x0, x21
    bl gt_line
    ldr x9, [x21, #8]
    cbz x9, 8f
    ldp x0, x1, [x20]               // with a NUL behind it
    mov x2, x20
    bl gt_named
    b 9f
8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// gt_line(STR *out): the next line at x19, trimmed, up to x22. Empty if there is none
gt_line:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x20, [sp, #16]
    mov x20, x0
    stp x19, xzr, [x20]
    cmp x19, x22
    b.hs 6f
    mov x0, x19
    sub x1, x22, x19
    bl SYM(k_line)
    str x0, [x20, #8]
    add x19, x19, x0
    add x19, x19, #1
    cbz x0, 6f
    mov x0, x20
    bl SYM(text_trim)
6:  ldr x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// gt_named(const uint8_t *p, uint64_t n, STR *out) -> 1: a copy with a NUL behind it, 0 if there is one inside
gt_named:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    stp x0, x20, [x21]
1:  cbz x20, 2f
    ldrb w9, [x19], #1
    cbz w9, 8f
    strb w9, [x0], #1
    sub x20, x20, #1
    b 1b
2:  mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// int64_t git_root(const char *folder, STR *root, STR *head): the working tree around this folder and the commit that it stands on. 1, 0 if
// there is none, or NOT_MINE. Both texts have a NUL behind them if they come from here
//   x19 the folder  x20 root  x21 head  x22, x23 the folder that is looked at
#define GR_STAT 96
FN(git_root)
    sub sp, sp, #(GR_STAT + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    // [sp, #64..79] = STR .git, [sp, #80..95] = STR what a file .git says
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 7f
    ldp x22, x23, [sp, #64]
1:  mov x0, x22
    mov x1, x23
    ADDR x2, gt_dot_git
    mov x3, #gt_dot_git_len
    add x4, sp, #64
    bl SYM(path_join)
    ldr x0, [sp, #64]
    add x1, sp, #GR_STAT
    bl SYM(sys_stat)
    cbnz x0, 3f
    add x9, sp, #GR_STAT
    G_MODE w10, x9
    cmp w10, #G_IFDIR
    b.eq 5f
    cmp w10, #G_IFREG
    b.eq 4f
3:  cmp x23, #1                     // one folder up. The root has none above it
    b.ls 7f
#ifdef OS_WIN
    cmp x23, #3
    b.hi 31f
    ldrb w9, [x22, #1]
    cmp w9, #':'
    b.eq 7f
#endif
31: cbz x23, 7f
    sub x23, x23, #1
    ldrb w9, [x22, x23]
    cmp w9, #'/'
    b.eq 32f
#ifdef OS_WIN
    cmp w9, #'\\'
    b.eq 32f
#endif
    b 31b
32: cmp x23, #0
    cinc x23, x23, eq
#ifdef OS_WIN
    cmp x23, #2
    b.ne 1b
    ldrb w9, [x22, #1]
    cmp w9, #':'
    cinc x23, x23, eq
#endif
    b 1b

4:  stp xzr, xzr, [sp, #80]         // a linked working tree: the file says where its .git is
    add x0, sp, #64                 // path_join takes a whole path as it is
    ldp x1, x2, [sp, #64]
    add x3, sp, #80
    bl gt_text
    cbz x0, 7f
    add x0, sp, #80
    ADDR x1, gt_gitdir
    mov x2, #gt_gitdir_len
    bl gt_begins
    cbz x0, 7f
    ldp x9, x10, [sp, #80]
    mov x11, #gt_gitdir_len
    add x9, x9, x11
    sub x10, x10, x11
    stp x9, x10, [sp, #80]
    cbz x10, 7f
    add x0, sp, #80
    bl SYM(text_trim)
    ldp x2, x3, [sp, #80]
    cbz x3, 7f
    mov x0, x22
    mov x1, x23
    add x4, sp, #64
    bl SYM(path_join)
    cbz x0, 7f
    ldr x0, [sp, #64]
    add x1, sp, #64
    bl SYM(file_canon_dir)
    cbnz x0, 7f
5:  add x0, sp, #64
    mov x1, x21
    bl gt_read_head
    cbz x0, 7f
    mov x0, x22
    mov x1, x23
    mov x2, x20
    bl gt_named
    b 9f
7:  mov x0, x19
    mov x1, x20
    mov x2, x21
    bl gt_from_git
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(GR_STAT + STAT_STRUCT)
    ret
END(git_root)

// const char *git_path(void): the first git in a folder of PATH that is a whole path, or "git", for which the system then looks
//   x19 where the next folder begins  x20 the file's name
#define GP_STAT 48
FN(git_path)
#ifdef OS_WIN
    ADDR x0, gt_git
    ret
#else
    sub sp, sp, #(GP_STAT + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR
    ADDR x0, gt_env_path
    bl SYM(env_find)
    mov x19, x0
    cbz x19, 8f
1:  mov x0, x19
    mov x1, #0
2:  ldrb w9, [x0, x1]
    cbz w9, 3f
    cmp w9, #':'
    b.eq 3f
    add x1, x1, #1
    b 2b
3:  add x19, x19, x1
    cbz x1, 5f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.ne 5f
    ADDR x2, gt_slash_git
    mov x3, #gt_slash_git_len
    add x4, sp, #32
    bl SYM(path_join)
    ldr x20, [sp, #32]
    mov x0, x20
    add x1, sp, #GP_STAT
    bl SYM(sys_stat)
    cbnz x0, 5f
    add x9, sp, #GP_STAT
    G_MODE w10, x9
    cmp w10, #G_IFREG
    b.ne 5f
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    tst w10, #1                     // may anybody run it?
    b.ne 7f
    tst w10, #8
    b.ne 7f
    tst w10, #64
    b.ne 7f
5:  ldrb w9, [x19]
    cbz w9, 8f
    add x19, x19, #1
    b 1b
7:  mov x0, x20
    b 9f
8:  ADDR x0, gt_git
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(GP_STAT + STAT_STRUCT)
    ret
#endif
END(git_path)

// void git_clock(const LINE *line): with --now, which only this port has, git is to have that clock as well: it reads one from its variables.
// Without --now it gets ours as they are. Call it before the first git_run
//   x19 the clock's text  x20 ours  x21 how many
FN(git_clock)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov w1, #OPT_NOW
    bl SYM(line_value)
    cbz x0, 9f
    mov x19, x0
    bl SYM(c_length)
    mov x21, x0
    add x0, x0, #(gt_env_now_len + 1)
    bl SYM(arena_alloc)
    ADDR x9, gt_env_now
    mov x10, #gt_env_now_len
    mov x11, x0
1:  ldrb w12, [x9], #1
    strb w12, [x11], #1
    subs x10, x10, #1
    b.ne 1b
2:  cbz x21, 3f
    ldrb w12, [x19], #1             // whole seconds are all it takes
    cmp w12, #'.'
    b.eq 3f
    strb w12, [x11], #1
    sub x21, x21, #1
    b 2b
3:  mov x19, x0
    bl SYM(log_given)
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_ENVP]
    mov x21, #0
4:  ldr x9, [x20, x21, lsl #3]
    add x21, x21, #1
    cbnz x9, 4b
    lsl x0, x21, #3
    add x0, x0, #8
    bl SYM(arena_alloc)
    ADDR x9, SYM(gt_vars)
    str x0, [x9]
    str x19, [x0], #8
5:  ldr x9, [x20], #8
    str x9, [x0], #8
    subs x21, x21, #1
    b.ne 5b
    bl SYM(log_hidden)
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(git_clock)

// int64_t git_run(const char *folder, const char *const *words, uint64_t how, STR *said): git with these words, up to a 0, in that folder.
// how: GIT_*, git.h. 1 if it says that all is well, and then `said` is what it wrote; 0 if not, or if there is no git; or NOT_MINE
//   x19 folder  x20 words  x21 how  x22 said  x23 RUN
FN(git_run)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x0, #(RUN_SIZE + 32 * 8)
    bl SYM(arena_alloc)
    mov x23, x0
    bl SYM(git_path)
    str x0, [x23, #RUN_NAME]
    add x9, x23, #RUN_SIZE
    str x9, [x23, #RUN_ARGV]
    ADDR x10, SYM(gt_vars)
    ldr x10, [x10]
    str x10, [x23, #RUN_ENVP]
    ADDR x10, gt_git
    str x10, [x9], #8
    mov x11, #30                    // more than any of them has
1:  ldr x10, [x20], #8
    str x10, [x9], #8
    cbz x10, 2f
    subs x11, x11, #1
    b.ne 1b
    mov x0, #NOT_MINE
    b 9f
2:  str x19, [x23, #RUN_FOLDER]
    mov w9, #RUN_SAME
    mov w10, #RUN_READ
    cmp x21, #GIT_OUTPUT
    b.ne 3f
    mov w9, #RUN_NOTHING
3:  cmp x21, #GIT_STATUS
    b.ne 4f
    mov w10, #RUN_NOTHING
4:  str w9, [x23, #RUN_IN]
    str w10, [x23, #RUN_OUT]
    str w10, [x23, #RUN_ERR]
    mov x0, x23
    ADDR x9, SYM(gt_failed)
    str xzr, [x9]
    bl SYM(run_program)
    tbnz x0, #63, 9f
    cbnz x0, 8f
    ldr x9, [x23, #RUN_STATUS]
    cbnz x9, 7f
    cbz x22, 5f
    ldp x9, x10, [x23, #RUN_SAID]
    stp x9, x10, [x22]
5:  mov x0, #1
    b 9f
7:  ADDR x9, SYM(gt_failed)
    str x23, [x9]
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(git_run)

// uint64_t git_complained(STR *text): behind a git_run that gave 0: 1 and git's standard error, or 0 if it couldn't be started (leaf)
FN(git_complained)
    ADDR x9, SYM(gt_failed)
    ldr x9, [x9]
    cbz x9, 8f
    ldp x10, x11, [x9, #RUN_COMPLAINED]
    stp x10, x11, [x0]
    mov x0, #1
    ret
8:  mov x0, #0
    ret
END(git_complained)

NOTE_STACK
