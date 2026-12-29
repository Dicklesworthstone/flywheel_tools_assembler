// cmd_comments.S (arm64): `br comments add` (SPEC.md S12, S21, S46, S66, S89; Write.antt; fta-bh9).
// Calls write_one / write_actor / write_layer_actor / write_date_str / write_is_blank (write.S),
// change_comment (tables.S), line_command (line.S), setup_open (setup.S), issue_one / issue_all (store.S).
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "line.h"
#include "panel.h"
#include "db.h"

#define CA_MOST_TEXT 10485760

// CHANGE struct offsets (matching api.h & write.S)
#define CH_PAGER 0
#define CH_DB    8
#define CH_SETUP 16
#define CH_ACTOR 24
#define CH_NOW   40

// ID_RES struct offsets (matching ids.S)
#define IDR_ID       0
#define IDR_INDEX    16
#define IDR_MATCHES  24
#define IDR_NMATCHES 32
#define IDR_FLAGS    40
#define IDR_SIZE     48

// CA_CTX: state passed to ca_apply callback and used to format Step 5 output (zeroed in arena).
// Keep small fields (< 504 bytes) ahead of CA_ISSUE (640 bytes) so every ldp/stp fits immediate range.
#define CA_TEXT      0      // STR (16)
#define CA_AUTHOR    16     // STR (16)
#define CA_NEW_ID    32     // u64
#define CA_CMT_DATE  40     // STR (16)
#define CA_OUT_ID    56     // STR (16)
#define CA_IS_JSON   72     // u32
#define CA_IS_QUIET  76     // u32
#define CA_LINE      80     // LINE (32)
#define CA_ALL       112    // SET (64)
#define CA_SETUP     176    // SETUP (128)
#define CA_ISSUE     304    // ISSUE (640)
#define CA_FAULT     944    // u64: what is wrong with the question, or 0. br tells it after it has looked for the issue
#define CA_ERR_MSG   952    // STR (16) (use ldr/str, >= 504)
#define CA_IO_ERR    968    // i64 (neg errno for CF_IO)
#define CA_ERR_IS_F  976    // u64 (1 if --file disk, 0 if stdin "-")
#define CA_RICH      984    // u64 (0 plain, 1 rich no color, 2 rich color)
#define CA_SIZE      1008

#define CF_NO_TEXT   1
#define CF_BLANK     2
#define CF_AUTHOR    3
#define CF_ISSUE     4      // the issue: it isn't there, several are meant, or it is a tombstone
#define CF_IO        5      // file/stdin open or read OS error
#define CF_BAD_UTF8  6      // file/stdin invalid UTF-8
#define CF_TOO_BIG   7      // file/stdin > 10 MiB
#define CF_NUL       8      // comment text contains NUL byte

#define S_IFMT       0170000
#define S_IFDIR      0040000
#define S_IFREG      0100000

RODATA
ca_env_rust_log: .asciz "RUST_LOG="

ca_env_bd_act:   .asciz "BD_ACTOR="
ca_env_bds_act:  .asciz "BEADS_ACTOR="
ca_env_user:     .asciz "USER="
ca_env_logname:  .asciz "LOGNAME="
ca_env_username: .asciz "USERNAME="

ca_str_tomb:     .ascii "tombstone"

TEXT_LIT ca_e_db_full, "database is full"
TEXT_LIT ca_j_id,       "{\"id\":"
TEXT_LIT ca_j_iid,      ",\"issue_id\":"
TEXT_LIT ca_j_author,   ",\"author\":"
TEXT_LIT ca_j_text,     ",\"text\":"
TEXT_LIT ca_j_cat,      ",\"created_at\":"
TEXT_LIT ca_j_end,      "}\n"
TEXT_LIT ca_t_added,    "Comment added to "
TEXT_LIT ca_t_nl,       "\n"
TEXT_LIT ca_r_chk,      "\xe2\x9c\x93 "
TEXT_LIT ca_r_added,    "Added comment to "
TEXT_LIT ca_r_just_now, " \xe2\x80\xa2 just now"
TEXT_LIT ca_unknown,    "unknown"
ca_f_text:       .asciz "text"
ca_f_file:       .asciz "file"
ca_f_content:    .asciz "content"
ca_f_author:     .asciz "author"
ca_f_issue:      .asciz "issue_id"
TEXT_LIT ca_e_no_text,  "comment text required"
TEXT_LIT ca_e_blank,    "comment text cannot be empty"
TEXT_LIT ca_e_author,   "exceeds 200 characters"
TEXT_LIT ca_e_nul,      "cannot contain NUL bytes"
TEXT_LIT ca_e_tomb,     "cannot add comment to tombstone issue: "
TEXT_LIT ca_e_big_t,    "text input exceeds maximum size of 10485760 bytes"
TEXT_LIT ca_e_big_f,    "file input exceeds maximum size of 10485760 bytes"
TEXT_LIT ca_e_u8_t,     "text input must be valid UTF-8: "
TEXT_LIT ca_e_u8_f,     "file input must be valid UTF-8: "
TEXT_LIT ca_e_u8_inv1,  "invalid utf-8 sequence of "
TEXT_LIT ca_e_u8_inv2,  " bytes from index "
TEXT_LIT ca_e_u8_inc,   "incomplete utf-8 byte sequence from index "

RELRO
.p2align 3
ca_author_envs:
    .quad ca_env_bd_act
    .quad ca_env_bds_act
    .quad ca_env_user
    .quad ca_env_logname
    .quad ca_env_username
    .quad 0

TEXT

// ca_c_len(x0 = C string) -> x0 = length. Clobbers x1, w2.
.p2align 2
ca_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// ca_is_tombstone(x0 = const ISSUE *) -> x0 = 1 if status == "tombstone", else 0.
.p2align 2
ca_is_tombstone:
    ldp x1, x2, [x0, #I_STATUS]
    cmp x2, #9
    b.ne 9f
    mov x0, x1
    ADDR x1, ca_str_tomb
    mov x2, #9
    b SYM(k_equal)
9:  mov x0, #0
    ret

// ca_resolve_id(x0 = SETUP *su, x1 = const char *raw, x2 = ISSUE *out, x3 = SET *all_scratch) -> 0 if unique non-wisp found, 1 if br has an error for this id, else NOT_MINE.
// Fast path: exact ASCII lowercase lookup via issue_one; fallback: issue_all + id_resolve (ids.S).
.p2align 2
ca_resolve_id:
    stp x29, x30, [sp, #-144]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79]   = STR norm (fast path)
    // [sp, #80..127]  = ID_RES (48 bytes)
    mov x19, x0                     // su
    mov x20, x1                     // raw
    mov x21, x2                     // out (ISSUE *)
    mov x22, x3                     // all_scratch (SET *)

    // Fast path: if raw is plain non-empty ASCII without whitespace or uppercase, try O(log N) exact issue_one
    mov x0, x20
    bl ca_c_len
    mov x24, x0
    cbz x24, 20f
    mov x9, #0
1:  cmp x9, x24
    b.hs 2f
    ldrb w10, [x20, x9]
    cmp w10, #0x21
    b.lo 20f                        // whitespace/control -> full id_resolve
    cmp w10, #0x7f
    b.hs 20f                        // non-ASCII -> full id_resolve
    sub w11, w10, #'A'
    cmp w11, #25
    b.ls 20f                        // uppercase -> full id_resolve
    add x9, x9, #1
    b 1b
2:  mov x0, x19
    mov x1, x20
    mov x2, x24
    mov x3, x21
    bl SYM(issue_one)
    cbz x0, 3f
    cmn x0, #1
    b.ne 20f
    // If tree_seek hit successor-page miss on DB_ROOT_ISSUES, fall through to issue_all (write_one handles under locks)
    ldr x0, [x19, #SU_OPENED]
    cbz x0, .cr_fail
    ldr w1, [x0, #DB_ROOT_ISSUES]
    mov x2, #0
    mov x3, #0
    bl SYM(db_get_seek_miss)
    cbz x0, .cr_fail
    b 20f
3:  mov x0, #0
    b .cr_ret

20: // Full resolution via issue_all + id_resolve (ids.S: padded, prefixless, case-insensitive, unique partial)
    mov x0, x19
    mov x1, x22
    bl SYM(issue_all)
    cbnz x0, .cr_fail
    mov x0, x22                     // set
    add x1, x19, #SU_PREFIX         // prefix STR*
    mov x2, x20                     // raw
    mov x3, x24                     // raw_n
    add x4, sp, #80                 // ID_RES *
    bl SYM(id_resolve)
    cmp x0, #0
    b.gt .cr_none
    b.lt .cr_fail
    mov x0, x19
    ldp x1, x2, [sp, #(80 + IDR_ID)]
    mov x3, x21
    bl SYM(issue_one)
    cbz x0, 25f
    cmp x0, #1
    b.eq 22f                        // unaddressable in table_seek (e.g. wide_low/rows_turned): br's R/W pre-txn id_exists succeeds!
    ldr x0, [x19, #SU_OPENED]
    cbz x0, .cr_fail
    ldr w1, [x0, #DB_ROOT_ISSUES]
    mov x2, #0
    mov x3, #0
    bl SYM(db_get_seek_miss)
    cbz x0, .cr_fail
22: // Copy matched issue from all_set[IDR_INDEX] into *out (write_one re-checks via tree_seek under locks)
    ldr x9, [sp, #(80 + IDR_INDEX)]
    ldr x10, [x22, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x9, x9, x11, x10
    mov x10, #0
23: add x11, x9, x10
    ldp q0, q1, [x11]
    add x11, x21, x10
    stp q0, q1, [x11]
    add x10, x10, #32
    cmp x10, #ISSUE_SIZE
    b.lo 23b
25: ldr w9, [x21, #I_BITS]
    tbnz w9, #2, .cr_fail
    ldp x0, x1, [x21, #I_ID]
    bl SYM(id_is_wisp)
    cbnz x0, .cr_fail
    mov x0, #0
    b .cr_ret

.cr_none:
    mov x0, #1
    b .cr_ret
.cr_fail:
    mov x0, #NOT_MINE
.cr_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #144
    ret

// ca_put_u64(x0 = dst, x1 = val) -> x0 = end ptr. Writes unsigned decimal digits. Leaf.
.p2align 2
ca_put_u64:
    cbnz x1, 1f
    mov w2, #'0'
    strb w2, [x0], #1
    ret
1:  mov x2, x0
    mov x3, #10
2:  cbz x1, 3f
    udiv x4, x1, x3
    msub x5, x4, x3, x1
    add w5, w5, #'0'
    strb w5, [x0], #1
    mov x1, x4
    b 2b
3:  sub x4, x0, #1
4:  cmp x2, x4
    b.hs 5f
    ldrb w5, [x2]
    ldrb w6, [x4]
    strb w6, [x2], #1
    strb w5, [x4], #-1
    b 4b
5:  ret

// ca_build_utf8_err(x0 = p, x1 = n, x2 = is_file, x3 = STR *out):
// Exact Rust String::from_utf8 error: "<field> input must be valid UTF-8: <Utf8Error>".
.p2align 2
ca_build_utf8_err:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // p
    mov x20, x1                     // n
    mov x21, x2                     // is_file
    mov x22, x3                     // out
    mov x23, #0                     // idx
    mov x24, #0                     // err_len (0 = incomplete, 1..3 = invalid length)
1:  cmp x23, x20
    b.hs 90f                        // valid (caller shouldn't hit)
    ldrb w9, [x19, x23]
    cmp w9, #0x80
    b.hs 2f
    add x23, x23, #1
    b 1b
2:  cmp w9, #0xc2
    b.lo 51f
    cmp w9, #0xe0
    b.hs 3f
    // 2-byte: C2..DF
    add x10, x23, #1
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 51f
    add x23, x23, #2
    b 1b
3:  cmp w9, #0xf0
    b.hs 4f
    // 3-byte: E0..EF
    add x10, x23, #1
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    cmp w9, #0xe0
    b.ne 31f
    cmp w11, #0xa0
    b.lo 51f
    cmp w11, #0xbf
    b.hi 51f
    b 33f
31: cmp w9, #0xed
    b.ne 32f
    cmp w11, #0x80
    b.lo 51f
    cmp w11, #0x9f
    b.hi 51f
    b 33f
32: and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 51f
33: add x10, x23, #2
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 52f
    add x23, x23, #3
    b 1b
4:  cmp w9, #0xf5
    b.hs 51f
    // 4-byte: F0..F4
    add x10, x23, #1
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    cmp w9, #0xf0
    b.ne 41f
    cmp w11, #0x90
    b.lo 51f
    cmp w11, #0xbf
    b.hi 51f
    b 43f
41: cmp w9, #0xf4
    b.ne 42f
    cmp w11, #0x80
    b.lo 51f
    cmp w11, #0x8f
    b.hi 51f
    b 43f
42: and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 51f
43: add x10, x23, #2
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 52f
    add x10, x23, #3
    cmp x10, x20
    b.hs 50f
    ldrb w11, [x19, x10]
    and w12, w11, #0xc0
    cmp w12, #0x80
    b.ne 53f
    add x23, x23, #4
    b 1b

50: mov x24, #0                     // incomplete
    b 60f
51: mov x24, #1
    b 60f
52: mov x24, #2
    b 60f
53: mov x24, #3

60: mov x0, #160
    bl SYM(arena_alloc)
    mov x19, x0                     // start
    mov x20, x0                     // cur
    cbz x21, 61f
    ADDR x9, ca_e_u8_f
    mov x10, #ca_e_u8_f_len
    b 62f
61: ADDR x9, ca_e_u8_t
    mov x10, #ca_e_u8_t_len
62: ldrb w11, [x9], #1
    strb w11, [x20], #1
    subs x10, x10, #1
    b.ne 62b
    cbz x24, 66f
    ADDR x9, ca_e_u8_inv1
    mov x10, #ca_e_u8_inv1_len
63: ldrb w11, [x9], #1
    strb w11, [x20], #1
    subs x10, x10, #1
    b.ne 63b
    add w11, w24, #'0'
    strb w11, [x20], #1
    ADDR x9, ca_e_u8_inv2
    mov x10, #ca_e_u8_inv2_len
64: ldrb w11, [x9], #1
    strb w11, [x20], #1
    subs x10, x10, #1
    b.ne 64b
    b 68f
66: ADDR x9, ca_e_u8_inc
    mov x10, #ca_e_u8_inc_len
67: ldrb w11, [x9], #1
    strb w11, [x20], #1
    subs x10, x10, #1
    b.ne 67b
68: mov x0, x20
    mov x1, x23
    bl ca_put_u64
    sub x9, x0, x19
    stp x19, x9, [x22]
90: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ca_read_file_text(x0 = const char *path, x1 = CA_CTX *ctx) -> 0 on success (sets CA_TEXT), 1 if CA_FAULT set, NOT_MINE otherwise.
.p2align 2
ca_read_file_text:
    stp x29, x30, [sp, #-(64 + STAT_STRUCT)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // path
    mov x20, x1                     // ctx
    stp xzr, xzr, [x20, #CA_TEXT]

    // Check "-" (stdin)
    ldrb w9, [x19]
    cmp w9, #'-'
    b.ne .crf_disk
    ldrb w9, [x19, #1]
    cbnz w9, .crf_disk

    // Stdin: reserve MOST_TEXT + 16 in demand-paged arena and read until EOF
    str xzr, [x20, #CA_ERR_IS_F]
    movz x0, #0x0010
    movk x0, #0x00a0, lsl #16       // 10485776 = 10 MiB + 16
    bl SYM(arena_alloc)
    mov x21, x0                     // buf
    mov x22, #0                     // total
    movz x23, #0x0001
    movk x23, #0x00a0, lsl #16      // MOST_TEXT + 1 = 10485761
1:  sub x2, x23, x22
    cbz x2, .crf_too_big            // > MOST_TEXT bytes
    mov x0, #0                      // fd 0 (stdin)
    add x1, x21, x22
    bl SYM(sys_read)
    tbnz x0, #63, .crf_io_err
    cbz x0, 2f
    add x22, x22, x0
    b 1b
2:  movz x9, #0x0000
    movk x9, #0x00a0, lsl #16       // 10485760 = MOST_TEXT
    cmp x22, x9
    b.hi .crf_too_big
    b .crf_utf8

.crf_disk:
    mov x9, #1
    str x9, [x20, #CA_ERR_IS_F]
    mov x0, x19
    NUMBER w1, (O_RDONLY | O_NONBLOCK)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, .crf_io_err
    mov x24, x0                     // fd
    add x1, sp, #64
    bl SYM(sys_fstat)
    tbnz x0, #63, .crf_close_io
    add x9, sp, #64
#ifdef OS_MAC
    ldrh w10, [x9, #STAT_MODE_OFF]
#else
    ldr w10, [x9, #STAT_MODE_OFF]
#endif
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.ne 25f
    mov x0, #-21                    // -EISDIR
    b .crf_close_io
25: cmp w10, #S_IFREG
    b.ne .crf_close_fail
    ldr x23, [x9, #STAT_SIZE_OFF]   // size
    movz x9, #0x0000
    movk x9, #0x00a0, lsl #16       // 10485760 = MOST_TEXT
    cmp x23, x9
    b.hi .crf_close_big
    cbz x23, 5f
    add x0, x23, #16
    bl SYM(arena_alloc)
    mov x21, x0
    mov x22, #0
3:  sub x2, x23, x22
    cbz x2, 4f
    mov x0, x24
    add x1, x21, x22
    bl SYM(sys_read)
    tbnz x0, #63, .crf_close_io
    cbz x0, 4f
    add x22, x22, x0
    b 3b
4:  mov x0, x24
    bl SYM(sys_close)
    b .crf_utf8
5:  mov x0, x24
    bl SYM(sys_close)
    mov x21, #0
    mov x22, #0

.crf_utf8:
    cbz x22, 8f
    mov x0, x21
    mov x1, x22
    bl SYM(k_utf8)
    cbnz x0, 8f
    mov x0, x21
    mov x1, x22
    ldr x2, [x20, #CA_ERR_IS_F]
    add x3, sp, #64                 // temp STR
    bl ca_build_utf8_err
    ldp x9, x10, [sp, #64]
    str x9, [x20, #CA_ERR_MSG]
    str x10, [x20, #(CA_ERR_MSG + 8)]
    mov x9, #CF_BAD_UTF8
    str x9, [x20, #CA_FAULT]
    mov x0, #1
    b .crf_ret
8:  stp x21, x22, [x20, #CA_TEXT]
    mov x0, #0
    b .crf_ret

.crf_close_big:
    mov x0, x24
    bl SYM(sys_close)
.crf_too_big:
    mov x9, #CF_TOO_BIG
    str x9, [x20, #CA_FAULT]
    mov x0, #1
    b .crf_ret

.crf_close_io:
    mov x21, x0
    mov x0, x24
    bl SYM(sys_close)
    mov x0, x21
.crf_io_err:
    str x0, [x20, #CA_IO_ERR]
    mov x9, #CF_IO
    str x9, [x20, #CA_FAULT]
    mov x0, #1
    b .crf_ret

.crf_close_fail:
    mov x0, x24
    bl SYM(sys_close)
.crf_fail:
    mov x0, #NOT_MINE
.crf_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(64 + STAT_STRUCT)
    ret

// ca_resolve_author(x0 = CA_CTX *ctx) -> 0 on success (sets ctx->CA_AUTHOR), else NOT_MINE.
// S12.3: --author unless blank (untrimmed), else write_layer_actor (trimmed), else first non-blank of
// BD_ACTOR, BEADS_ACTOR, USER, LOGNAME, USERNAME (untrimmed), else "unknown". Refused if > 200 bytes.
.p2align 2
ca_resolve_author:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // ctx

    // 1. --author if present and not blank (untrimmed)
    add x0, x19, #CA_LINE
    mov w1, #OPT_AUTHOR
    bl SYM(line_value)
    cbz x0, 10f
    mov x20, x0
    bl ca_c_len
    mov x21, x0
    mov x0, x20
    mov x1, x21
    bl SYM(write_is_blank)
    cbnz x0, 10f
    stp x20, x21, [x19, #CA_AUTHOR]
    b 50f

10: // 2. Configuration layer actor (trimmed)
    add x0, x19, #CA_SETUP
    add x1, x19, #CA_LINE
    add x2, x19, #CA_AUTHOR
    bl SYM(write_layer_actor)
    cmn x0, #1
    b.eq 95f
    cbz x0, 50f

    // 3. First non-blank of BD_ACTOR, BEADS_ACTOR, USER, LOGNAME, USERNAME (untrimmed)
    ADDR x22, ca_author_envs
20: ldr x0, [x22], #8
    cbz x0, 30f
    bl SYM(env_find)
    cbz x0, 20b
    mov x20, x0
    bl ca_c_len
    mov x21, x0
    mov x0, x20
    mov x1, x21
    bl SYM(k_utf8)
    cbz x0, 95f
    mov x0, x20
    mov x1, x21
    bl SYM(write_is_blank)
    cbnz x0, 20b
    stp x20, x21, [x19, #CA_AUTHOR]
    b 50f

30: ADDR x9, ca_unknown
    mov x10, #ca_unknown_len
    stp x9, x10, [x19, #CA_AUTHOR]

50: // S12.3: author must be <= 200 bytes
    ldr x9, [x19, #(CA_AUTHOR + 8)]
    cmp x9, #200
    b.ls 60f
    ldr x9, [x19, #CA_FAULT]        // a fault of the text comes first
    cbnz x9, 60f
    mov x9, #CF_AUTHOR
    str x9, [x19, #CA_FAULT]
60: mov x0, #0
    b 99f
95: mov x0, #NOT_MINE
99: ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ca_refuse(x0 = WRITE_CTX *wc, x1 = CA_CTX *): under the locks, as br: the issue is looked for, and then the first fault is told.
// The error's status. NOT_MINE if there is no fault any more, since somebody else has written in between.
.p2align 2
ca_refuse:
    stp x29, x30, [sp, #-(48 + IDR_SIZE)]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48..95] = ID_RES
    mov x19, x1                     // ctx
    ldr x20, [x0]                   // WRITE_CTX.set
    ldr x9, [x19, #(CA_LINE + L_WORDS)]
    ldr x21, [x9]                   // raw id
    mov x0, x21
    bl ca_c_len
    mov x3, x0
    mov x2, x21
    mov x0, x20
    add x1, x19, #(CA_SETUP + SU_PREFIX)
    add x4, sp, #48
    bl SYM(id_resolve)
    cbz x0, 1f
    tbnz x0, #63, 8f
    add x1, sp, #48
    bl SYM(id_emit_error)
    b 9f
1:  ldr x9, [x19, #CA_FAULT]
    cmp x9, #CF_IO
    b.eq 21f
    cmp x9, #CF_TOO_BIG
    b.eq 22f
    cmp x9, #CF_BAD_UTF8
    b.eq 23f
    cmp x9, #CF_NO_TEXT
    b.eq 2f
    cmp x9, #CF_BLANK
    b.eq 3f
    cmp x9, #CF_NUL
    b.eq 24f
    cmp x9, #CF_AUTHOR
    b.eq 4f
    // a tombstone?
    ldr x9, [sp, #(48 + IDR_INDEX)]
    ldr x10, [x20, #S_ISSUES]
    mov x11, #ISSUE_SIZE
    madd x0, x9, x11, x10
    bl ca_is_tombstone
    cbz x0, 8f
    ldr x20, [sp, #(48 + IDR_ID + 8)]
    mov x9, #ca_e_tomb_len
    add x0, x20, x9
    bl SYM(arena_alloc)
    mov x21, x0
    ADDR x9, ca_e_tomb
    mov x10, #ca_e_tomb_len
5:  ldrb w11, [x9], #1
    strb w11, [x0], #1
    subs x10, x10, #1
    b.ne 5b
    ldr x9, [sp, #(48 + IDR_ID)]
    mov x10, x20
6:  cbz x10, 7f
    ldrb w11, [x9], #1
    strb w11, [x0], #1
    sub x10, x10, #1
    b 6b
7:  mov x9, #ca_e_tomb_len
    add x2, x20, x9
    mov x1, x21
    ADDR x0, ca_f_issue
    bl SYM(error_validation)
    b 9f
2:  ADDR x0, ca_f_text
    ADDR x1, ca_e_no_text
    mov x2, #ca_e_no_text_len
    bl SYM(error_validation)
    b 9f
3:  ADDR x0, ca_f_text
    ADDR x1, ca_e_blank
    mov x2, #ca_e_blank_len
    bl SYM(error_validation)
    b 9f
4:  ADDR x0, ca_f_author
    ADDR x1, ca_e_author
    mov x2, #ca_e_author_len
    bl SYM(error_validation)
    b 9f
21: ldr x0, [x19, #CA_IO_ERR]
    add x1, sp, #48                 // reuse ID_RES slot for STR os_msg
    bl SYM(error_os)
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    bl SYM(error_io)
    b 9f
22: ldr x9, [x19, #CA_ERR_IS_F]
    cbz x9, 221f
    ADDR x0, ca_f_file
    ADDR x1, ca_e_big_f
    mov x2, #ca_e_big_f_len
    bl SYM(error_validation)
    b 9f
221:
    ADDR x0, ca_f_text
    ADDR x1, ca_e_big_t
    mov x2, #ca_e_big_t_len
    bl SYM(error_validation)
    b 9f
23: ldr x9, [x19, #CA_ERR_IS_F]
    cbz x9, 231f
    ADDR x0, ca_f_file
    b 232f
231:
    ADDR x0, ca_f_text
232:
    ldr x1, [x19, #CA_ERR_MSG]
    ldr x2, [x19, #(CA_ERR_MSG + 8)]
    bl SYM(error_validation)
    b 9f
24: ADDR x0, ca_f_content
    ADDR x1, ca_e_nul
    mov x2, #ca_e_nul_len
    bl SYM(error_validation)
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #(48 + IDR_SIZE)
    ret

// ca_apply(x0 = ISSUE *iss, x1 = CHANGE *ch, x2 = void *more [CA_CTX *]):
// Write callback for write_one (Step 3). Mutates *iss in memory and updates DB via change_comment if ch->pager != 0.
.p2align 2
ca_apply:
    stp x29, x30, [sp, #-256]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95]   = DATE whole_now (16)
    // [sp, #96..111]  = STR upd_str (16)
    // [sp, #112..127] = STR cmt_date (16)
    // [sp, #128..135] = uint64_t new_id (8)
    // [sp, #144..239] = COMMENT new_cmt (96)
    mov x19, x0                     // iss
    mov x20, x1                     // ch
    mov x21, x2                     // ctx

    // Re-check not tombstone under locks
    mov x0, x19
    bl ca_is_tombstone
    cbnz x0, .cap_fail

    // Format issue updated_at (with nanoseconds, S7.2)
    add x0, x20, #CH_NOW
    add x1, sp, #96
    bl SYM(write_date_str)

    // Format comment created_at (whole second, ns = 0, S12.5)
    ldr x9, [x20, #CH_NOW]          // sec
    str x9, [sp, #80]
    str xzr, [sp, #88]              // ns = 0, zero = 0
    add x0, sp, #80
    add x1, sp, #112
    bl SYM(write_date_str)

    // Populate COMMENT new_cmt at [sp, #144]
    add x22, sp, #144
    str xzr, [x22, #C_NUMBER]
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [x22, #C_ISSUE_ID]
    ldp x9, x10, [x21, #CA_AUTHOR]
    stp x9, x10, [x22, #C_AUTHOR]
    ldp x9, x10, [x21, #CA_TEXT]
    stp x9, x10, [x22, #C_TEXT]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x22, #C_CREATED_AT]
    ldr x9, [sp, #80]               // whole_now.sec
    str x9, [x22, #C_ORDER]
    str xzr, [x22, #(C_ORDER + 8)]  // ns = 0

    // Determine comment ID (and write DB rows if ch->pager != 0)
    // [sp, #136] = skip_updated_at (1 if change_comment saw table_seek NotFound and updated 0 rows of issues)
    str xzr, [sp, #136]
    ldr x9, [x20, #CH_PAGER]
    cbz x9, .cap_nodb_id

    mov x0, x20                     // CHANGE *
    mov x1, x19                     // const ISSUE *
    mov x2, x22                     // const COMMENT *
    add x3, sp, #128                // uint64_t *id
    bl SYM(change_comment)
    cmn x0, #2
    b.eq .cap_full
    tbnz x0, #63, .cap_ret
    str x0, [sp, #136]              // 0 = normal, 1 = issues row not updated -> preserve updated_at
    ldr x23, [sp, #128]             // new_id
    b .cap_append

.cap_nodb_id:
    // --no-db: max C_NUMBER across all issues in set + 1 (S12.5)
    ldr x0, [x20, #CH_SETUP]
    add x1, x21, #CA_ALL
    bl SYM(issue_all)
    cbnz x0, .cap_fail
    ldp x24, x25, [x21, #(CA_ALL + S_ISSUES)]
    mov x23, #0                     // max_id
1:  cbz x25, 4f
    ldr x9, [x24, #I_COMMENTS]
    ldr w10, [x24, #I_NCOMMENTS]
2:  cbz w10, 3f
    ldr x11, [x9, #C_NUMBER]
    cmp x11, x23
    csel x23, x11, x23, hi
    add x9, x9, #COMMENT_SIZE
    sub w10, w10, #1
    b 2b
3:  add x24, x24, #ISSUE_SIZE
    sub x25, x25, #1
    b 1b
4:  mov x9, #0x7fffffffffffffff
    cmp x23, x9
    b.hs .cap_full
    add x23, x23, #1                // new_id = max_id + 1

.cap_append:
    str x23, [x22, #C_NUMBER]
    // Allocate (ncomments + 1) * COMMENT_SIZE and append new_cmt
    ldr w24, [x19, #I_NCOMMENTS]
    add w25, w24, #1
    mov x9, #COMMENT_SIZE
    mul x0, x25, x9
    bl SYM(arena_alloc)
    mov x26, x0                     // new comments array
    ldr x9, [x19, #I_COMMENTS]
    mov x10, #0                     // byte offset
    mov x11, #COMMENT_SIZE
    mul x12, x24, x11               // old bytes
10: cmp x10, x12
    b.hs 11f
    add x13, x9, x10
    ldp q0, q1, [x13]
    add x14, x26, x10
    stp q0, q1, [x14]
    add x10, x10, #32
    b 10b
11: add x14, x26, x12               // dst for new_cmt (96 bytes)
    ldp q0, q1, [x22]
    ldp q2, q3, [x22, #32]
    ldp q4, q5, [x22, #64]
    stp q0, q1, [x14]
    stp q2, q3, [x14, #32]
    stp q4, q5, [x14, #64]
    str x26, [x19, #I_COMMENTS]
    str w25, [x19, #I_NCOMMENTS]

    // Update issue updated_at unless change_comment updated 0 rows of issues (table_seek NotFound)
    ldr x9, [sp, #136]
    cbnz x9, 12f
    ldp x9, x10, [sp, #96]
    stp x9, x10, [x19, #I_UPDATED_AT]
    ldr x9, [x20, #CH_NOW]
    ldr w10, [x20, #(CH_NOW + 8)]
    str x9, [x19, #I_UPDATED_SEC]
    str w10, [x19, #I_UPDATED_NS]
    mov x9, #1
    lsl x9, x9, #(I_UPDATED_AT / 16)
    ldr x10, [x19, #I_RAW]
    bic x10, x10, x9
    str x10, [x19, #I_RAW]
12:
    // Save results in ctx for Step 5 answer
    str x23, [x21, #CA_NEW_ID]
    ldp x9, x10, [sp, #112]
    stp x9, x10, [x21, #CA_CMT_DATE]
    ldp x9, x10, [x19, #I_ID]
    stp x9, x10, [x21, #CA_OUT_ID]
    mov x0, #0
    b .cap_ret

.cap_full:                          // no number is left
    ADDR x0, ca_e_db_full
    mov x1, #ca_e_db_full_len
    bl SYM(error_database)
    b .cap_ret
.cap_fail:
    mov x0, #NOT_MINE
.cap_ret:
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #256
    ret

// int64_t cmd_comments_add(void): `br comments add ID [TEXT...] [-m MSG] [-f FILE] [--author NAME]`
FN(cmd_comments_add)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]

    // Refuse RUST_LOG (non-empty changes stderr logging)
    ADDR x0, ca_env_rust_log
    bl SYM(env_find)
    cbz x0, 1f
    ldrb w9, [x0]
    cbnz w9, .ca_not_mine
1:
    mov x0, #CA_SIZE
    bl SYM(arena_alloc)
    mov x19, x0                     // CA_CTX *ctx

    mov x0, #CMD_COMMENTS_ADD
    add x1, x19, #CA_LINE
    bl SYM(line_command)
    cbnz x0, .ca_not_mine

    // Reject options not yet handled by write_one
    add x0, x19, #CA_LINE
    mov w1, #OPT_PORT_JSONL
    bl SYM(line_value)
    cbnz x0, .ca_not_mine

    ADDR x9, SYM(g_ctx)
    ldr x20, [x9, #CTX_FLAGS]
    and w10, w20, #F_JSON
    str w10, [x19, #CA_IS_JSON]
    and w11, w20, #F_QUIET
    str w11, [x19, #CA_IS_QUIET]

    // --no-auto-import and --allow-stale are handled cleanly by rows.S + write.S::w_db_export.
2:  // Determine rich TTY mode before touching disk
    ldr w10, [x19, #CA_IS_JSON]
    cbnz w10, 3f
    ldr w11, [x19, #CA_IS_QUIET]
    cbnz w11, 3f
    bl SYM(rich_mode)
    tbnz x0, #63, .ca_not_mine
    str x0, [x19, #CA_RICH]

3:  // Must have at least 1 positional word (the issue ID)
    ldr w21, [x19, #(CA_LINE + L_NWORDS)]
    cbz w21, .ca_not_mine
    ldr x22, [x19, #(CA_LINE + L_WORDS)]

    // ---- Open tracker setup first (matches br: storage opens before reading --file/stdin) ----
    add x0, x19, #CA_SETUP
    bl SYM(setup_open)
    cbnz x0, .ca_not_mine

    // ---- Step 1 pre-lock resolve target issue (matches br: resolve_issue_id runs before read_comment_text) ----
    add x0, x19, #CA_SETUP
    ldr x1, [x22]                   // words[0] = raw issue id
    add x2, x19, #CA_ISSUE
    add x3, x19, #CA_ALL
    bl ca_resolve_id
    tbz x0, #63, 235f
    add x0, x19, #CA_SETUP
    bl SYM(damage_add_precheck_err)
    b .ca_not_mine
235:
    cbnz x0, 26f

    // ---- Resolve comment text (S12.2): --file > --message > joined words[1..] ----
    add x0, x19, #CA_LINE
    mov w1, #OPT_FILE
    bl SYM(line_value)
    cbz x0, 10f
    mov x1, x19
    bl ca_read_file_text
    tbnz x0, #63, .ca_not_mine
    cbnz x0, 26f                    // CA_FAULT set (IO / >10MiB / UTF-8) -> emit under locks
    b 20f

10: add x0, x19, #CA_LINE
    mov w1, #OPT_MESSAGE
    bl SYM(line_value)
    cbz x0, 12f
    mov x23, x0
    bl ca_c_len
    stp x23, x0, [x19, #CA_TEXT]
    b 20f

12: // Join positional words[1..nwords) with single ASCII space
    cmp w21, #2
    b.hs 125f
    mov x9, #CF_NO_TEXT
    str x9, [x19, #CA_FAULT]
    b 26f
125:
    // Pass 1: total length
    mov x23, #1                     // i = 1
    mov x24, #0                     // total
13: cmp w23, w21
    b.hs 14f
    ldr x0, [x22, x23, lsl #3]
    bl ca_c_len
    add x24, x24, x0
    add x23, x23, #1
    cmp w23, w21
    b.hs 14f
    add x24, x24, #1                // space separator
    b 13b
14: mov x0, x24
    bl SYM(arena_alloc)
    stp x0, x24, [x19, #CA_TEXT]
    mov x24, x0                     // dst
    mov x23, #1                     // i = 1
15: cmp w23, w21
    b.hs 20f
    cmp x23, #1
    b.eq 16f
    mov w9, #' '
    strb w9, [x24], #1
16: ldr x9, [x22, x23, lsl #3]
17: ldrb w10, [x9], #1
    cbz w10, 18f
    strb w10, [x24], #1
    b 17b
18: add x23, x23, #1
    b 15b

20: // Validate comment text: not blank (Unicode White_Space), then resolve author, then NUL / author>200 / tombstone
    ldp x23, x24, [x19, #CA_TEXT]
    mov x0, x23
    mov x1, x24
    bl SYM(write_is_blank)
    cbz x0, 205f
    mov x9, #CF_BLANK
    str x9, [x19, #CA_FAULT]
    b 26f
205:
    mov x0, x19
    bl ca_resolve_author
    cbnz x0, .ca_not_mine

    ldp x23, x24, [x19, #CA_TEXT]
    mov x9, #0
21: cmp x9, x24
    b.hs 25f
    ldrb w10, [x23, x9]
    cbnz w10, 215f
    // Embedded NUL byte: if author ALSO > 200 (CF_AUTHOR already set), multiple validation errors -> NOT_MINE
    ldr x11, [x19, #CA_FAULT]
    cbnz x11, .ca_not_mine
    mov x11, #CF_NUL
    str x11, [x19, #CA_FAULT]
    b 26f
215:
    add x9, x9, #1
    b 21b

25: ldr x9, [x19, #CA_FAULT]
    cbnz x9, 26f
    add x0, x19, #CA_ISSUE
    bl ca_is_tombstone
    cbz x0, 27f
26: add x0, x19, #CA_SETUP
    mov x1, #0
    ADDR x2, ca_refuse
    mov x3, x19
    bl SYM(write_run)
    cbnz x0, .ca_ret
    b .ca_not_mine
27:

    // ---- Steps 1..5 via write_one ----
    add x0, x19, #CA_SETUP
    add x1, x19, #CA_ISSUE
    ADDR x2, ca_apply
    mov x3, x19
    bl SYM(write_one)
    cbnz x0, .ca_ret                // NOT_MINE or br error status

    // ---- Emit answer (S12.6) ----
    ldr w9, [x19, #CA_IS_JSON]
    cbz w9, 40f
    // JSON: {"id":N,"issue_id":"...","author":"...","text":"...","created_at":"..."}\n
    ADDR x0, ca_j_id
    mov x1, #ca_j_id_len
    bl SYM(out_bytes)
    ldr x0, [x19, #CA_NEW_ID]
    bl SYM(out_u64)
    ADDR x0, ca_j_iid
    mov x1, #ca_j_iid_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CA_OUT_ID]
    bl SYM(out_quoted)
    ADDR x0, ca_j_author
    mov x1, #ca_j_author_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CA_AUTHOR]
    bl SYM(out_quoted)
    ADDR x0, ca_j_text
    mov x1, #ca_j_text_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CA_TEXT]
    bl SYM(out_quoted)
    ADDR x0, ca_j_cat
    mov x1, #ca_j_cat_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CA_CMT_DATE]
    bl SYM(out_quoted)
    ADDR x0, ca_j_end
    mov x1, #ca_j_end_len
    bl SYM(out_bytes)
    mov x0, #0
    b .ca_ret

40: // Plain or rich text (unless -q)
    ldr w9, [x19, #CA_IS_QUIET]
    cbnz w9, 45f
    ldr x9, [x19, #CA_RICH]
    cbnz x9, 42f
    ADDR x0, ca_t_added
    mov x1, #ca_t_added_len
    bl SYM(out_bytes)
    ldp x0, x1, [x19, #CA_OUT_ID]
    mov x2, #0
    bl SYM(out_clean)
    ADDR x0, ca_t_nl
    mov x1, #ca_t_nl_len
    bl SYM(out_bytes)
    b 45f
42: mov x0, x19
    bl ca_emit_rich
45: mov x0, #0
    b .ca_ret

.ca_not_mine:
    mov x0, #NOT_MINE
.ca_ret:
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(cmd_comments_add)

// ca_emit_rich(x0 = CA_CTX *): render_comment_added_rich (comments.rs:368)
.p2align 2
ca_emit_rich:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] = STR scratch
    mov x19, x0

    mov x0, #ST_SUCCESS
    ADDR x1, ca_r_chk
    mov x2, #ca_r_chk_len
    bl SYM(out_styled)
    mov x0, #ST_SUCCESS
    ADDR x1, ca_r_added
    mov x2, #ca_r_added_len
    bl SYM(out_styled)

    ldp x9, x10, [x19, #CA_OUT_ID]
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    bl SYM(text_clean)
    mov x0, #ST_SECTION
    ldp x1, x2, [sp, #32]
    bl SYM(out_styled)

    ADDR x0, ca_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    ldp x9, x10, [x19, #CA_AUTHOR]
    stp x9, x10, [sp, #32]
    add x0, sp, #32
    bl SYM(text_clean)
    ldr x20, [sp, #40]              // cleaned author len
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov w9, #'@'
    strb w9, [x0]
    ldr x10, [sp, #32]
    mov x11, #0
1:  cmp x11, x20
    b.hs 2f
    ldrb w12, [x10, x11]
    add x13, x11, #1
    strb w12, [x0, x13]
    add x11, x11, #1
    b 1b
2:  mov x1, x0
    add x2, x20, #1
    mov x0, #ST_GREEN
    bl SYM(out_styled)

    mov x0, #ST_MUTED
    ADDR x1, ca_r_just_now
    mov x2, #ca_r_just_now_len
    bl SYM(out_styled)

    ADDR x0, ca_t_nl
    mov x1, #1
    bl SYM(out_bytes)

    ldp x0, x1, [x19, #CA_TEXT]
3:  cbz x1, 4f
    add x9, x0, x1
    ldurb w10, [x9, #-1]
    cmp w10, #'\n'
    b.ne 4f
    sub x1, x1, #1
    b 3b
4:  mov x2, #1
    bl SYM(out_clean)

    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// utf8_fault(x0 = const STR *text, x1 = STR *out): what Rust says of a text that isn't UTF-8 ("invalid utf-8 sequence of 1 bytes from index 3")
TEXT
FN(utf8_fault)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    stp xzr, xzr, [x19]
    mov x3, x1
    ldp x0, x1, [x0]
    mov x2, #1
    bl ca_build_utf8_err
    ldp x0, x1, [x19]
    cbz x1, 1f
    mov x9, #ca_e_u8_f_len
    add x0, x0, x9
    sub x1, x1, x9
    stp x0, x1, [x19]
1:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(utf8_fault)

NOTE_STACK
