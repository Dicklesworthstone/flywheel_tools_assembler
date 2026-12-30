// canon.S (arm64): the path of a file without links, `.` and `..`, as std::fs::canonicalize gives it.
// On macOS that is the system's own realpath(3), as Rust links it: with that one the last name may be missing, and names get the case that the
// disk has. On Linux it is what glibc's realpath(3) does, here by hand.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"

TEXT

#if defined(OS_MAC) || defined(OS_WIN)

#define CA_CAP 1024        // PATH_MAX

// int64_t path_real(const char *path, STR *out): 0 and the path, with a NUL behind it; or 1 if `br` would get an error
FN(path_real)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #(CA_CAP + 16)
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x0
    mov x0, x19
    bl SYM(sys_realpath)
    tbnz x0, #63, 8f
    mov x9, #0
1:  ldrb w10, [x21, x9]
    cbz w10, 2f
    add x9, x9, #1
    b 1b
2:  stp x21, x9, [x20]
    mov x0, #0
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(path_real)

#else

#define CA_LINK 4096       // no path that the system takes is longer
#define CA_CAP (2 * CA_LINK)
#define CA_MAX_LINKS 40
#define S_IFMT 0xF000
#define S_IFDIR 0x4000

// int64_t path_real(const char *path, STR *out): 0 and the path, with a NUL behind it; 1 if `br` would get an error; or NOT_MINE
//   x19 what is left of the path  x20 the answer so far, without a slash at its end  x21 its length  x22 links so far
//   x23 room for a link  x24 out  x25 the name's length  x26 the length before it
FN(path_real)
    stp x29, x30, [sp, #-(80 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    mov x19, x0
    mov x24, x1
    mov x22, #0
    ldrb w9, [x19]
    cbz w9, 7f
    mov x0, #(CA_CAP + CA_LINK + 16)
    bl SYM(arena_alloc)
    mov x20, x0
    add x23, x0, #CA_CAP
    mov x21, #0
    ldrb w9, [x19]
    cmp w9, #'/'
    b.eq 1f
    mov x0, x20
    mov x1, #CA_LINK
    bl SYM(sys_getcwd)
    cmp x0, #2
    b.lt 8f
    ldrb w9, [x20]                  // "(unreachable)/.."
    cmp w9, #'/'
    b.ne 8f
    sub x21, x0, #1
    cmp x21, #1
    csel x21, x21, xzr, ne

1:  ldrb w9, [x19]                  // the next name
    cmp w9, #'/'
    b.ne 2f
    add x19, x19, #1
    b 1b
2:  cbz w9, 6f
    mov x25, #0
21: ldrb w9, [x19, x25]
    cbz w9, 22f
    cmp w9, #'/'
    b.eq 22f
    add x25, x25, #1
    b 21b
22: ldrb w9, [x19]
    cmp w9, #'.'
    b.ne 3f
    cmp x25, #1
    b.eq 28f
    cmp x25, #2
    b.ne 3f
    ldrb w9, [x19, #1]
    cmp w9, #'.'
    b.ne 3f
23: cbz x21, 28f                    // ..
    sub x21, x21, #1
    ldrb w9, [x20, x21]
    cmp w9, #'/'
    b.ne 23b
28: add x19, x19, x25
    b 1b

3:  mov x26, x21
    add x9, x21, x25
    mov x10, #(CA_CAP - 2)
    cmp x9, x10
    b.hs 8f
    mov w10, #'/'
    strb w10, [x20, x21]
    add x21, x21, #1
31: ldrb w10, [x19], #1
    strb w10, [x20, x21]
    add x21, x21, #1
    subs x25, x25, #1
    b.ne 31b
    strb wzr, [x20, x21]
    mov x0, x20
    mov x1, x23
    mov x2, #CA_LINK
    bl SYM(sys_readlink)
    tbz x0, #63, 4f
    cmn x0, #E_INVAL
    b.ne 7f
    ldrb w9, [x19]                  // no link. If anything follows, even one slash, it has to be a folder
    cbz w9, 6f
    mov x0, x20
    add x1, sp, #80
    bl SYM(sys_stat)
    tbnz x0, #63, 7f
    ldr w10, [sp, #(80 + STAT_MODE_OFF)]
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 1b
    b 7f

4:  cmp x0, #CA_LINK                // a link: its target takes the name's place
    b.hs 8f
    add x22, x22, #1
    cmp x22, #CA_MAX_LINKS
    b.hi 7f
    mov x25, x0
    mov x21, x26
    mov x9, #0
41: ldrb w10, [x19, x9]
    add x9, x9, #1
    cbnz w10, 41b
    add x0, x9, x25
    bl SYM(arena_alloc)
    mov x9, x0
    mov x10, x23
42: cbz x25, 43f
    ldrb w11, [x10], #1
    strb w11, [x9], #1
    sub x25, x25, #1
    b 42b
43: ldrb w11, [x19], #1
    strb w11, [x9], #1
    cbnz w11, 43b
    mov x19, x0
    ldrb w9, [x19]
    cmp w9, #'/'
    b.ne 1b
    mov x21, #0
    b 1b

6:  cbnz x21, 61f
    mov w9, #'/'
    strb w9, [x20]
    mov x21, #1
61: strb wzr, [x20, x21]
    stp x20, x21, [x24]
    mov x0, #0
    b 9f
7:  mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(80 + STAT_STRUCT)
    ret
END(path_real)

#endif

NOTE_STACK
