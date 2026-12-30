// cmd_version.S (arm64): `br --version` and `br -V`, which clap prints, whatever follows, and `br version` (cli/commands/version.rs).
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "panel.h"

// What br's own build put into it. This port is of that commit
#define VR_VERSION "0.7.6"
#define VR_COMMIT "ad4212f562ca59864946b8620c1361f0933ee4a8"
#define VR_SHORT "ad4212f"
#define VR_BRANCH "HEAD"
#define VR_RUST "1.100.0-nightly"
#ifdef BR_FOR_X64
#ifdef OS_MAC
#define VR_TARGET "x86_64-apple-darwin"
#elif defined(OS_WIN)
#define VR_TARGET "x86_64-pc-windows-msvc"
#else
#define VR_TARGET "x86_64-unknown-linux-gnu"
#endif
#else
#ifdef OS_MAC
#define VR_TARGET "aarch64-apple-darwin"
#elif defined(OS_WIN)
#define VR_TARGET "aarch64-pc-windows-msvc"
#else
#define VR_TARGET "aarch64-unknown-linux-gnu"
#endif
#endif

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
TEXT_LIT version, "br 0.7.6\n"
TEXT_LIT vr_short, "0.7.6\n"
#ifdef OS_WIN                   // that release was built where no git was
TEXT_LIT vr_text, "br version 0.7.6 (release)\n"
#else
TEXT_LIT vr_text, "br version 0.7.6 (release) (HEAD@ad4212f)\n"
#endif
vr_json:
    .ascii "{\"version\":\"" VR_VERSION "\",\"build\":\"release\","
#ifndef OS_WIN
    .ascii "\"commit\":\"" VR_COMMIT "\",\"branch\":\"" VR_BRANCH "\","
#endif
    .ascii "\"rust_version\":\"" VR_RUST "\",\"target\":\"" VR_TARGET "\",\"features\":[\"self_update\"]}\n"
.equ vr_json_len, . - vr_json
TEXT_LIT vr_title, "br version"
vr_panel:
    T_STYLE ST_BOLD
    .ascii "br " VR_VERSION
    T_STYLE ST_DIM
    .ascii " (release)"
    T_PLAIN
    .ascii "\n\n"
    T_STYLE ST_SECTION
    .ascii "Build Info:\n"
#ifndef OS_WIN
    T_STYLE ST_DIM
    .ascii "\342\224\234\342\224\200\342\224\200 "          // ├──
    T_STYLE ST_ACCENT
    .ascii "Commit  "
    T_PLAIN
    .ascii VR_SHORT "\n"
    T_STYLE ST_DIM
    .ascii "\342\224\234\342\224\200\342\224\200 "
    T_STYLE ST_ACCENT
    .ascii "Branch  "
    T_PLAIN
    .ascii VR_BRANCH "\n"
#endif
    T_STYLE ST_DIM
    .ascii "\342\224\234\342\224\200\342\224\200 "
    T_STYLE ST_ACCENT
    .ascii "Rust    "
    T_PLAIN
    .ascii VR_RUST "\n"
    T_STYLE ST_DIM
    .ascii "\342\224\224\342\224\200\342\224\200 "          // └──
    T_STYLE ST_ACCENT
    .ascii "Target  "
    T_PLAIN
    .ascii VR_TARGET "\n\n"
    T_STYLE ST_SECTION
    .ascii "Features: "
    T_STYLE ST_SUCCESS
    .ascii "self_update"
    T_PLAIN
    .ascii "\n"
    T_END

vr_curl: .asciz "curl"
vr_quiet: .asciz "-sS"
vr_header: .asciz "-H"
vr_agent: .asciz "User-Agent: br-cli"
vr_url: .asciz "https://api.github.com/repos/Dicklesworthstone/beads_rust/releases/latest"
TEXT_LIT vr_tag, "tag_name"
TEXT_LIT vr_e_spawn, "External command failed: curl: Failed to spawn curl: "
TEXT_LIT vr_e_status, "External command failed: curl: curl failed with status exit status: "
TEXT_LIT vr_e_utf8, "I/O error: stream did not contain valid UTF-8"
TEXT_LIT vr_e_json, "JSON error: "
TEXT_LIT vr_e_tag, "Validation failed: GitHub response: missing tag_name"
TEXT_LIT vr_js_bad, "{\"current\":\"0.7.6\",\"latest\":null,\"update_available\":null,\"error\":"
TEXT_LIT vr_js_current, "{\"current\":\"0.7.6\",\"latest\":"
TEXT_LIT vr_js_yes, ",\"update_available\":true}\n"
TEXT_LIT vr_js_no, ",\"update_available\":false}\n"
TEXT_LIT vr_js_end, "}\n"
TEXT_LIT vr_bad, "Error checking for updates: "
TEXT_LIT vr_newer, "Update available: 0.7.6 \342\206\222 "
TEXT_LIT vr_newer_end, "\nRun `br upgrade` to update.\n"
TEXT_LIT vr_same, "br 0.7.6 is up to date (latest: "
TEXT_LIT vr_same_end, ")\n"
TEXT_LIT vr_new_line, "\n"

RELRO
.p2align 3
vr_argv: .quad vr_curl, vr_quiet, vr_header, vr_agent, vr_url, 0

TEXT

FN(cmd_version_flag)
    ENTER 16
    ADDR x0, version
    mov x1, #version_len
    bl SYM(out_bytes)
    mov x0, #0
    LEAVE 16
END(cmd_version_flag)

// int64_t cmd_version(void)
//   x19 CTX_FLAGS
FN(cmd_version)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32..63] = LINE
    mov x0, #CMD_VERSION
    add x1, sp, #32
    bl SYM(asked_line)
    cbnz x0, 9f
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_FLAGS]
    add x0, sp, #32
    mov w1, #OPT_SHORT
    bl SYM(line_flag)
    cbz x0, 2f
    tst x19, #F_JSON
    b.ne 1f
    tst x19, #F_QUIET
    b.ne 8f
1:
    and x19, x19, #F_TOON           // the number alone is no JSON for main.S to turn into TOON
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, x19
    str x10, [x9, #CTX_FLAGS]
    SAY vr_short
    b 8f
2:  add x0, sp, #32
    mov w1, #OPT_CHECK
    bl SYM(line_flag)
    cbz x0, 3f
    mov x0, x19
    bl vr_check
    b 9f
3:  tst x19, #F_JSON
    b.eq 4f
    SAY vr_json
    b 8f
4:  tst x19, #F_QUIET
    b.ne 8f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbnz x0, 5f
    SAY vr_text
    b 8f
5:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x19, x0
    ADDR x1, vr_panel
    mov x2, #0
    bl SYM(txt_fmt)
    mov x0, #ST_BOLD
    ADDR x1, vr_title
    mov x2, #vr_title_len
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x19
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_version)

// vr_check(CTX_FLAGS) -> 0 this is the newest one, 1 there is a newer one, 2 nobody knows; or NOT_MINE
//   x19 flags  x20 1 if there is a newer one
.p2align 2
vr_check:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = the version, or what went wrong
    mov x19, x0
    add x0, sp, #32
    bl vr_latest
    tbnz x0, #63, 9f
    cbz x0, 3f
    tst x19, #F_JSON
    b.eq 1f
    SAY vr_js_bad
    ldp x0, x1, [sp, #32]
    bl SYM(out_quoted)
    SAY vr_js_end
    b 2f
1:  tst x19, #F_QUIET
    b.ne 2f
    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_OUT_LEN]
    SAY vr_bad
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    SAY vr_new_line
    mov x0, x20
    bl SYM(out_as_note)
2:  mov x0, #2
    b 9f
3:  ldp x0, x1, [sp, #32]
    bl vr_is_newer
    mov x20, x0
    tst x19, #F_JSON
    b.eq 5f
    SAY vr_js_current
    ldp x0, x1, [sp, #32]
    bl SYM(out_quoted)
    cbz x20, 4f
    SAY vr_js_yes
    b 8f
4:  SAY vr_js_no
    b 8f
5:  tst x19, #F_QUIET
    b.ne 8f
    cbz x20, 6f
    SAY vr_newer
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    SAY vr_newer_end
    b 8f
6:  SAY vr_same
    ldp x0, x1, [sp, #32]
    bl SYM(out_bytes)
    SAY vr_same_end
8:  mov x0, x20
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// vr_latest(STR *out) -> 0: the newest release as GitHub names it, without its v; 1: what went wrong; or NOT_MINE
//   x19 out  x20 RUN  x21 where the answer ended
.p2align 2
vr_latest:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..71] = JSONV, [sp, #80..111] = JSONV_ERR
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x21, [x9, #CTX_OUT_LEN]
    mov x0, #RUN_SIZE
    bl SYM(arena_alloc)
    mov x20, x0
    ADDR x9, vr_curl
    str x9, [x20, #RUN_NAME]
    ADDR x9, vr_argv
    str x9, [x20, #RUN_ARGV]
    mov w9, #RUN_READ
    str w9, [x20, #RUN_OUT]
    mov w9, #RUN_NOTHING
    str w9, [x20, #RUN_ERR]
    bl SYM(run_program)
    tbnz x0, #63, 9f
    cbz x0, 1f
    ldr x0, [x20, #RUN_WHY]
    add x1, sp, #48
    bl SYM(error_os)
    cbnz x0, 8f
    SAY vr_e_spawn
    ldp x0, x1, [sp, #48]
    bl SYM(out_bytes)
    b 7f
1:  ldp x0, x1, [x20, #RUN_SAID]
    cbz x1, 2f
    bl SYM(k_utf8)
    cbnz x0, 2f
    SAY vr_e_utf8
    b 7f
2:  ldr x9, [x20, #RUN_STATUS]
    cbz x9, 3f
    tbnz x9, #63, 8f                // by a signal
    SAY vr_e_status
    ldr x0, [x20, #RUN_STATUS]
    bl SYM(out_u64)
    b 7f
3:  ldp x0, x1, [x20, #RUN_SAID]
    add x2, sp, #48
    add x3, sp, #80
    bl SYM(jsonv_parse)
    cbz x0, 4f
    SAY vr_e_json
    ldp x0, x1, [sp, #80]           // with the line and the column in it
    bl SYM(out_bytes)
    b 7f
4:  ldr x9, [sp, #48]
    cmp x9, #7                      // JV_OBJECT
    b.ne 5f
    add x0, sp, #48
    ADDR x1, vr_tag
    mov x2, #vr_tag_len
    bl SYM(jsonv_get)
    cbz x0, 5f
    ldr x9, [x0]
    cmp x9, #5                      // JV_STR
    b.ne 5f
    ldp x9, x10, [x0, #8]
    cbz x10, 41f
    ldrb w11, [x9]
    cmp w11, #'v'
    b.ne 41f
    add x9, x9, #1
    sub x10, x10, #1
41: stp x9, x10, [x19]
    mov x0, #0
    b 9f
5:  SAY vr_e_tag
7:  ADDR x9, SYM(g_ctx)             // what was put out since then is the text
    ldr x0, [x9, #CTX_OUT_LEN]
    sub x20, x0, x21
    mov x0, x20
    bl SYM(arena_alloc)
    stp x0, x20, [x19]
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_OUT_PTR]
    str x21, [x9, #CTX_OUT_LEN]
    add x10, x10, x21
71: ldrb w11, [x10], #1
    strb w11, [x0], #1
    subs x20, x20, #1
    b.ne 71b
    mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// vr_is_newer(p, n) -> 1 if this version comes behind 0.7.6 (semver 1.0.28), 0 if not, or if it is none
//   x3 where  x4 the end  x5 1 newer, 0 the same so far, -1 older  x6 which of the three  x7 what ours has there
.p2align 2
vr_is_newer:
    mov x3, x0
    add x4, x0, x1
    mov x5, #0
    mov x6, #0
1:  mov x7, #0                      // major
    cmp x6, #1
    b.lo 11f
    mov x7, #7
    b.eq 11f
    mov x7, #6
11: mov x8, #0                      // a number: no zero before it, and less than 2^64
    mov x9, #0                      // its digits
2:  cmp x3, x4
    b.hs 3f
    ldrb w10, [x3]
    sub w10, w10, #'0'
    cmp w10, #9
    b.hi 3f
    cbz x9, 21f
    cbz x8, 8f
21: mov x11, #10
    umulh x12, x8, x11
    cbnz x12, 8f
    mul x8, x8, x11
    adds x8, x8, x10
    b.cs 8f
    add x9, x9, #1
    add x3, x3, #1
    b 2b
3:  cbz x9, 8f
    cbnz x5, 4f                     // the first that differs decides
    cmp x8, x7
    b.eq 4f
    mov x5, #1
    b.hi 4f
    mov x5, #-1
4:  add x6, x6, #1
    cmp x6, #3
    b.eq 5f
    cmp x3, x4
    b.hs 8f
    ldrb w10, [x3], #1
    cmp w10, #'.'
    b.ne 8f
    b 1b
5:  cmp x3, x4
    b.hs 7f
    ldrb w10, [x3], #1
    cmp w10, #'+'
    b.eq 6f
    cmp w10, #'-'
    b.ne 8f
    cbnz x5, 6f                     // a version before that one
    mov x5, #-1
6:  mov x8, #0                      // words with dots between them: w8 letters in this one
    mov x11, #0                     // a 0 that begins one with more digits than that is wrong before the +
    mov x12, #0                     // 1: something else than digits in it
61: cmp x3, x4
    b.hs 65f
    ldrb w13, [x3]
    cmp w13, #'.'
    b.eq 65f
    cmp w13, #'+'
    b.eq 65f
    sub w14, w13, #'0'
    cmp w14, #9
    b.ls 63f
    mov x12, #1
    cmp w13, #'-'
    b.eq 64f
    orr w14, w13, #0x20
    sub w14, w14, #'a'
    cmp w14, #25
    b.hi 8f
    b 64f
63: cbnz x8, 64f
    cmp w13, #'0'
    cset x11, eq
64: add x8, x8, #1
    add x3, x3, #1
    b 61b
65: cbz x8, 8f                      // an empty one
    cmp w10, #'-'
    b.ne 66f
    cbnz x12, 66f
    cbz x11, 66f
    cmp x8, #1
    b.hi 8f
66: cmp x3, x4
    b.hs 68f
    ldrb w13, [x3], #1
    cmp w13, #'.'
    b.eq 6b
    cmp w10, #'+'                   // a second +
    b.eq 8f
    mov w10, #'+'
    b 6b
68: cmp w10, #'+'                   // 0.7.6+x comes behind 0.7.6
    b.ne 7f
    cbnz x5, 7f
    mov x5, #1
7:  cmp x5, #1
    cset x0, eq
    ret
8:  mov x0, #0
    ret

NOTE_STACK
