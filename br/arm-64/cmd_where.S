// cmd_where.S (arm64): `br where` (cli/commands/where.rs): the tracker's folder, where it was found, its prefix and its two files. `br info`
// shares what finds them.
#include "asm.h"
#include "layout.h"
#include "sysdef.h"
#include "db.h"
#include "hold.h"
#include "line.h"
#include "panel.h"

#define WH_SETUP 0
#define WH_LINE (WH_SETUP + SU_SIZE)
#define WH_SAYS (WH_LINE + L_SIZE)     // STR[5]: folder, found as, prefix, database, JSONL. Address 0: not said
#define WH_PATH WH_SAYS
#define WH_FROM (WH_SAYS + 16)
#define WH_PREFIX (WH_SAYS + 32)
#define WH_DB (WH_SAYS + 48)
#define WH_JSONL (WH_SAYS + 64)
#define WH_TMP (WH_SAYS + 80)          // STR[2]
#define WH_RANK (WH_TMP + 32)          // u64: which of its three names the prefix in `config` has
#define WH_STORED (WH_RANK + 16)       // STR, and whether the database is open
#define WH_DATABASE (WH_STORED + 16)
#define WH_UNREAD (WH_DATABASE + DB_SIZE)   // u64: 1 if br reads nothing in the database, and has said why
#define WH_SIZE (WH_UNREAD + 16)
#define SAYS 5

// How each of them is said: in JSON, in plain text, in the panel
#define WT_JSON 0          // text and its length, each time
#define WT_LINE 16
#define WT_LABEL 32
#define WT_STYLE 48        // of the value
#define WT_SIZE 56

.macro SAY label
    ADDR x0, \label
    mov x1, #\label\()_len
    bl SYM(out_bytes)
.endm

RODATA
TEXT_LIT wh_j_path, "{\"path\":"
TEXT_LIT wh_j_from, ",\"redirected_from\":"
TEXT_LIT wh_j_prefix, ",\"prefix\":"
TEXT_LIT wh_j_db, ",\"database_path\":"
TEXT_LIT wh_j_jsonl, ",\"jsonl_path\":"
TEXT_LIT wh_j_end, "}\n"
TEXT_LIT wh_l_path, ""
TEXT_LIT wh_l_from, "  (via redirect from "
TEXT_LIT wh_l_prefix, "  prefix: "
TEXT_LIT wh_l_db, "  database: "
TEXT_LIT wh_l_jsonl, "  jsonl: "
TEXT_LIT wh_p_path, "Directory   "
TEXT_LIT wh_p_from, "            "
TEXT_LIT wh_p_prefix, "Prefix      "
TEXT_LIT wh_p_db, "Database    "
TEXT_LIT wh_p_jsonl, "JSONL       "
TEXT_LIT wh_via, "(via redirect from "
TEXT_LIT wh_close, ")\n"
TEXT_LIT wh_new_line, "\n"
TEXT_LIT wh_location, " Location"
TEXT_LIT wh_beads, "Beads"
TEXT_LIT wh_name, "issues.jsonl"
TEXT_LIT wh_status, "status"
TEXT_LIT wh_tombstone, "tombstone"
TEXT_LIT wh_id, "id"
TEXT_LIT wh_git, ".git"
wh_git_name: .asciz ".git"
wh_env_jsonl: .asciz "BEADS_JSONL="
wh_env_cache: .asciz "BEADS_CACHE_DIR="
wh_key: .asciz "issue_prefix"
wh_key_short: .asciz "prefix"
TEXT_LIT wh_bad_1, "Configuration error: issue_prefix "
TEXT_LIT wh_bad_2, " contains no usable ASCII letters, digits, or separators"
wh_bad_code: .asciz "CONFIG_ERROR"
// the names of the prefix in `config`, in this order
wh_names:
    .byte 12
    .ascii "issue_prefix"
    .byte 12
    .ascii "issue-prefix"
    .byte 6
    .ascii "prefix"
    .byte 0
// a merge that is half done
wh_merges:
    .byte 21
    .ascii "sync_merge_pending_v1"
    .byte 21
    .ascii "sync_merge_pending_v2"
    .byte 0
wh_s_wlock: .ascii SEP_S ".write.lock\0"

RELRO
.p2align 3
wh_table:
    .quad wh_j_path, wh_j_path_len, wh_l_path, wh_l_path_len, wh_p_path, wh_p_path_len, ST_ACCENT
    .quad wh_j_from, wh_j_from_len, wh_l_from, wh_l_from_len, wh_p_from, wh_p_from_len, ST_ACCENT
    .quad wh_j_prefix, wh_j_prefix_len, wh_l_prefix, wh_l_prefix_len, wh_p_prefix, wh_p_prefix_len, ST_SECTION
    .quad wh_j_db, wh_j_db_len, wh_l_db, wh_l_db_len, wh_p_db, wh_p_db_len, ST_ACCENT
    .quad wh_j_jsonl, wh_j_jsonl_len, wh_l_jsonl, wh_l_jsonl_len, wh_p_jsonl, wh_p_jsonl_len, ST_ACCENT

TEXT

// int64_t cmd_where(void)
//   x19 WH  x20 which of the five  x21 its line in the table  x22 the panel's text
FN(cmd_where)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    mov x19, x0
    mov x0, #CMD_WHERE
    add x1, x19, #WH_LINE
    bl SYM(asked_line)
    cbnz x0, 9f
    add x0, x19, #WH_SETUP
    bl SYM(setup_open)
    cbz x0, 05f
    mov x0, x19
    bl wh_ro_lock_fault
    b 9f
05: ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_NO_DB
    b.ne 06f
    add x0, x19, #WH_SETUP
    bl SYM(file_db_passed)
    str x0, [x19, #WH_UNREAD]
    tbnz x0, #63, 9f
    cbnz x0, 07f
    ldr w9, [x19, #(WH_SETUP + SU_HAS_DB)]
    cbz w9, 06f
    add x0, x19, #WH_SETUP
    bl SYM(file_unread)
    str x0, [x19, #WH_UNREAD]
    tbnz x0, #63, 9f
    cbnz x0, 07f
06: add x0, x19, #WH_SETUP
    bl SYM(read_watch)
07: mov x0, x19
    bl wh_places
    cbnz x0, 9f
    mov x0, x19
    bl wh_open
    cbnz x0, 9f
    mov x0, x19
    bl wh_prefix
    cbnz x0, 9f
    // Paths as Path::display shows them
    mov x20, #0
1:  add x2, x19, x20, lsl #4
    add x2, x2, #WH_SAYS
    ldp x0, x1, [x2]
    cbz x0, 2f
    bl SYM(text_lossy)
2:  add x20, x20, #1
    cmp x20, #SAYS
    b.lo 1b
    mov x20, #0
    ADDR x21, wh_table
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tst x9, #F_JSON
    b.ne 3f
    tst x9, #F_QUIET
    b.ne 8f
    bl SYM(rich_mode)
    tbnz x0, #63, 9f
    cbnz x0, 6f
    b 5f

3:  add x9, x19, x20, lsl #4
    ldr x9, [x9, #WH_SAYS]
    cbz x9, 4f
    ldp x0, x1, [x21, #WT_JSON]
    bl SYM(out_bytes)
    add x9, x19, x20, lsl #4
    add x9, x9, #WH_SAYS
    ldp x0, x1, [x9]
    bl SYM(out_quoted)
4:  add x21, x21, #WT_SIZE
    add x20, x20, #1
    cmp x20, #SAYS
    b.lo 3b
    SAY wh_j_end
    b 8f

5:  add x9, x19, x20, lsl #4
    ldr x9, [x9, #WH_SAYS]
    cbz x9, 52f
    ldp x0, x1, [x21, #WT_LINE]
    bl SYM(out_bytes)
    add x9, x19, x20, lsl #4
    add x9, x9, #WH_SAYS
    ldp x0, x1, [x9]
    mov x2, #0
    bl SYM(out_clean)
    cmp x20, #1
    b.ne 51f
    SAY wh_close
    b 52f
51: SAY wh_new_line
52: add x21, x21, #WT_SIZE
    add x20, x20, #1
    cmp x20, #SAYS
    b.lo 5b
    b 8f

6:  mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x22, x0
61: add x0, x19, x20, lsl #4
    add x0, x0, #WH_SAYS
    ldr x9, [x0]
    cbz x9, 64f
    bl SYM(text_clean)
    mov x0, x22
    mov x1, #ST_DIM
    ldp x2, x3, [x21, #WT_LABEL]
    bl SYM(txt_add)
    cmp x20, #1
    b.ne 62f
    mov x0, x22
    mov x1, #ST_MUTED
    ADDR x2, wh_via
    mov x3, #wh_via_len
    bl SYM(txt_add)
62: mov x0, x22
    ldr x1, [x21, #WT_STYLE]
    add x9, x19, x20, lsl #4
    add x9, x9, #WH_SAYS
    ldp x2, x3, [x9]
    bl SYM(txt_add)
    cmp x20, #1
    b.ne 63f
    mov x0, x22
    mov x1, #ST_MUTED
    ADDR x2, wh_close
    mov x3, #wh_close_len
    bl SYM(txt_add)
    b 64f
63: mov x0, x22
    mov x1, #PC_PLAIN
    ADDR x2, wh_new_line
    mov x3, #wh_new_line_len
    bl SYM(txt_add)
64: add x21, x21, #WT_SIZE
    add x20, x20, #1
    cmp x20, #SAYS
    b.lo 61b
    mov x0, x19
    bl wh_title
    mov x1, x0
    mov x0, x22
    mov x2, #ST_NONE
    bl SYM(panel_out)
    b 9f

8:  mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(cmd_where)

// wh_ro_lock_fault(x0 = WH *) -> >0 (emitted CONFIG_ERROR when .beads/ is unwritable and .write.lock is absent), or NOT_MINE.
.p2align 2
wh_ro_lock_fault:
    sub sp, sp, #(64 + H_SIZE + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FAULT]
    cbnz x10, 9f
    ldr x10, [x9, #CTX_FLAGS]
    tbnz x10, #1, 9f                // F_NO_DB
    ldr x20, [x19, #(WH_SETUP + SU_DIR)]
    cbz x20, 9f
    ldr x21, [x19, #(WH_SETUP + SU_DIR + 8)]
    cbz x21, 9f
    add x0, x19, #WH_SETUP
    add x1, sp, #48
    bl SYM(file_lease_refused)
    cbnz x0, 9f
    ldr x9, [x19, #(WH_SETUP + SU_JSONL)]
    cbz x9, 9f
    mov x0, x20
    add x1, sp, #(48 + H_SIZE)
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
#ifdef OS_MAC
    ldrh w9, [sp, #(48 + H_SIZE + STAT_MODE_OFF)]
#else
    ldr w9, [sp, #(48 + H_SIZE + STAT_MODE_OFF)]
#endif
    tst w9, #0200
    b.ne 9f
    add x0, x21, #16
    bl SYM(arena_alloc)
    mov x22, x0
    mov x9, #0
1:  cmp x9, x21
    b.hs 2f
    ldrb w10, [x20, x9]
    strb w10, [x22, x9]
    add x9, x9, #1
    b 1b
2:  ADDR x11, wh_s_wlock
    add x12, x22, x21
3:  ldrb w10, [x11], #1
    strb w10, [x12], #1
    cbnz w10, 3b
    mov x0, #AT_FDCWD
    mov x1, x22
    add x2, sp, #(48 + H_SIZE)
    bl SYM(sys_statat)
    cmn x0, #E_NOENT
    b.ne 9f
    add x0, x19, #WH_SETUP
    mov x1, #HOLD_TWO
    add x2, sp, #48
    bl SYM(hold_take)
    cbnz x0, 4f
    add x0, sp, #48
    bl SYM(hold_drop)
    b 9f
4:  cmn x0, #1
    b.eq 9f
    ADDR x9, SYM(g_ctx)
    ldr x10, [x9, #CTX_FLAGS]
    bic x10, x10, #F_TOON
    str x10, [x9, #CTX_FLAGS]
    b 10f
9:  mov x0, #NOT_MINE
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(64 + H_SIZE + STAT_STRUCT)
    ret

// int64_t where_places(const SETUP *setup, STR out[SAYS]): all of them but the prefix. 0 or NOT_MINE
FN(where_places)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x0, #WH_SIZE
    bl SYM(arena_alloc)
    mov x21, x0
    mov x9, #0
1:  ldp x10, x11, [x19], #16
    add x12, x21, x9
    stp x10, x11, [x12]
    add x9, x9, #16
    cmp x9, #SU_SIZE
    b.lo 1b
    mov x0, x21
    bl wh_places
    cbnz x0, 9f
    add x21, x21, #WH_SAYS
    mov x9, #SAYS
2:  ldp x10, x11, [x21], #16
    stp x10, x11, [x20], #16
    subs x9, x9, #1
    b.ne 2b
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(where_places)

.p2align 2
wh_places:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    bl wh_folder
    cbnz x0, 9f
    mov x0, x19
    bl wh_database
    cbnz x0, 9f
    mov x0, x19
    bl wh_jsonl
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// wh_title(WH) -> TXT: "PREFIX Location", or "Beads Location"
.p2align 2
wh_title:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x9, [x19, #(WH_PREFIX + 8)]
    add x0, x9, #32
    bl SYM(arena_alloc)
    mov x20, x0
    ldp x10, x11, [x19, #WH_PREFIX]
    cbnz x10, 1f
    ADDR x10, wh_beads
    mov x11, #wh_beads_len
1:  mov x12, x20
2:  cbz x11, 3f
    ldrb w13, [x10], #1
    strb w13, [x12], #1
    sub x11, x11, #1
    b 2b
3:  ADDR x10, wh_location
    mov x11, #wh_location_len
4:  ldrb w13, [x10], #1
    strb w13, [x12], #1
    subs x11, x11, #1
    b.ne 4b
    mov x0, #ST_BOLD
    mov x1, x20
    sub x2, x12, x20
    bl SYM(txt_styled)
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// wh_split(path, n) -> x0 the length of the folder (0: none is named), x1 where the last name begins (leaf)
.p2align 2
wh_split:
    mov x9, x1
1:  cbz x9, 2f
    sub x10, x9, #1
    ldrb w11, [x0, x10]
    CMP_SEP w11
    b.eq 3f
    mov x9, x10
    b 1b
2:  mov x0, #0
    mov x1, #0
    ret
3:  mov x1, x9                      // behind the slash
    cmp x10, #0
    csinc x0, x10, xzr, ne          // "/" stays "/"
    ret

// wh_beside(p, n, STR *out): the real path of the folder of p, and behind it its last name as it is spelled. 0; 1 if that folder isn't there;
// or NOT_MINE where the last name is none
//   x19 p  x20 n  x21 out  x22 where the name begins
.p2align 2
wh_beside:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    mov x20, x1
    mov x21, x2
    bl wh_split
    mov x22, x1
    subs x9, x20, x22
    b.eq 8f                         // "x/"
    ldrb w10, [x19, x22]
    cmp w10, #'.'
    b.ne 1f
    cmp x9, #1                      // "."
    b.eq 8f
    add x10, x19, x22
    ldrb w10, [x10, #1]
    cmp w10, #'.'
    b.ne 1f
    cmp x9, #2                      // ".."
    b.eq 8f
1:  mov x1, x0
    cbnz x1, 2f
    mov w9, #'.'
    strh w9, [sp, #48]
    add x0, sp, #48
    b 3f
2:  mov x0, x19
    ADDR x2, wh_l_path
    mov x3, #0
    add x4, sp, #48
    bl wh_copy
    ldr x0, [sp, #48]
3:  add x1, sp, #48
    bl SYM(path_real)
    cbnz x0, 9f
    ldp x0, x1, [sp, #48]
    add x2, x19, x22
    sub x3, x20, x22
    mov x4, x21
    bl wh_join
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// wh_join(p, n, q, m, STR *out): p/q. wh_copy(the same): pq. Both with a NUL behind them
.p2align 2
wh_join:
    mov w5, #1
    sub x9, x1, #1
    ldrb w9, [x0, x9]
    CMP_SEP w9
    csel w5, wzr, w5, eq
    b wh_put
wh_copy:
    mov w5, #0
wh_put:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    mov x23, x4
    mov w24, w5
    add x0, x1, x3
    add x0, x0, #2
    bl SYM(arena_alloc)
    mov x9, x0
1:  cbz x20, 2f
    ldrb w10, [x19], #1
    strb w10, [x9], #1
    sub x20, x20, #1
    b 1b
2:  cbz w24, 3f
    mov w10, #SEP
    strb w10, [x9], #1
3:  cbz x22, 4f
    ldrb w10, [x21], #1
    strb w10, [x9], #1
    sub x22, x22, #1
    b 3b
4:  sub x9, x9, x0
    stp x0, x9, [x23]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// wh_folder(WH): the folder, and where it was found if that is another path (Path's ==). 0 or NOT_MINE
//   x19 WH  x20 1 if --db or a variable names it
.p2align 2
wh_folder:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr x0, [x19, #(WH_SETUP + SU_DIR)]
    add x1, x19, #WH_PATH
    bl SYM(path_real)
    cbnz x0, 8f
    ldp x0, x1, [x19, #WH_PATH]
    bl wh_split
    ldp x9, x10, [x19, #WH_PATH]
    sub x10, x10, x1
    add x9, x9, x1
    cmp x10, #6
    b.ne 8f
    ldrb w11, [x9, #1]              // .beads or _beads: on a disk that ignores case, br sees .BEADS and refuses
    cmp w11, #'b'
    b.ne 8f
    ldrb w11, [x9, #2]
    cmp w11, #'e'
    b.ne 8f
    ldrb w11, [x9, #3]
    cmp w11, #'a'
    b.ne 8f
    ldrb w11, [x9, #4]
    cmp w11, #'d'
    b.ne 8f
    ldrb w11, [x9, #5]
    cmp w11, #'s'
    b.ne 8f
    add x0, x19, #WH_TMP
    bl SYM(setup_source)
    mov x20, x0
    ldp x9, x10, [x19, #WH_TMP]
    cbz x10, 8f
    cbnz x20, 3f
    // Found on the way up: `br` has the path of this folder there, without links
    mov x0, x9
    mov x1, x10
    bl wh_is_above
    cbnz x0, 2f
    ldp x0, x1, [x19, #WH_TMP]      // or it is the main checkout's, which .git here names. That has to be there
    bl wh_split
    cbz x0, 8f
    mov x1, x0
    ldr x0, [x19, #WH_TMP]
    ADDR x2, wh_git
    mov x3, #wh_git_len
    add x4, x19, #(WH_TMP + 16)
    bl wh_join
    ldr x0, [x19, #(WH_TMP + 16)]
    add x1, x19, #(WH_TMP + 16)
    bl SYM(path_real)
    cbnz x0, 8f
2:  ldp x0, x1, [x19, #WH_TMP]
    add x2, x19, #(WH_TMP + 16)
    bl wh_beside
    cbnz x0, 8f
    ldp x0, x1, [x19, #(WH_TMP + 16)]
    b 4f
3:  mov x0, x9
    mov x1, x10
4:  ldp x2, x3, [x19, #WH_PATH]
    bl wh_same
    cbnz x0, 7f
    ldr x0, [x19, #WH_TMP]
    add x1, x19, #WH_FROM
    bl SYM(path_real)
    cbnz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// wh_is_above(p, n) -> 1 if it is any number of ../ and then a name, 0 if not (leaf)
.p2align 2
wh_is_above:
    add x1, x0, x1
1:  sub x9, x1, x0
    cmp x9, #3
    b.lo 2f
    ldrb w10, [x0]
    ldrb w11, [x0, #1]
    ldrb w12, [x0, #2]
    cmp w10, #'.'
    b.ne 2f
    cmp w11, #'.'
    b.ne 2f
    CMP_SEP w12
    b.ne 2f
    add x0, x0, #3
    b 1b
2:  cmp x0, x1
    b.hs 3f
    ldrb w10, [x0], #1
    CMP_SEP w10
    b.ne 2b
    mov x0, #0
    ret
3:  mov x0, #1
    ret

// wh_same(p, n, q, m) -> 1 if p is the same path as q, an absolute one without anything odd: as Rust compares them, `//`, `/.` and a slash at
// the end don't count (leaf)
.p2align 2
wh_same:
    add x1, x0, x1
    add x3, x2, x3
    cmp x0, x1
    b.hs 8f
    ldrb w9, [x0]
    CMP_ABS x0, w9
    b.ne 8f
#ifdef OS_WIN
    ldrb w10, [x2]
    CMP_ABS x2, w10
    b.ne 8f
    eor w9, w9, w10                 // the disk's letter, large or small
    tst w9, #0xffffffdf
    b.ne 8f
    add x0, x0, #2
    add x2, x2, #2
#endif
1:  cmp x0, x1                      // to the next name of p
    b.hs 5f
    ldrb w9, [x0]
    CMP_SEP w9
    b.eq 2f
    cmp w9, #'.'
    b.ne 3f
    add x10, x0, #1
    cmp x10, x1
    b.hs 2f
    ldrb w9, [x10]
    CMP_SEP w9
    b.ne 3f
2:  add x0, x0, #1
    b 1b
3:  cmp x2, x3                      // q has a slash there, and then the same name
    b.hs 8f
    ldrb w9, [x2], #1
    CMP_SEP w9
    b.ne 8f
4:  cmp x0, x1
    b.hs 41f
    ldrb w9, [x0]
    CMP_SEP w9
    b.eq 41f
    cmp x2, x3
    b.hs 8f
    ldrb w10, [x2], #1
    cmp w9, w10
    b.ne 8f
    add x0, x0, #1
    b 4b
41: cmp x2, x3
    b.hs 1b
    ldrb w9, [x2]
    CMP_SEP w9
    b.ne 8f
    b 1b
5:  cmp x2, x3
    cset x0, eq
    ret
8:  mov x0, #0
    ret

// wh_database(WH): the database's path. 0 or NOT_MINE
//   x19 WH  x20 what --db says, or 0  x21 its length  x22 1 if --db given
.p2align 2
wh_database:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov w0, #OPT_DB
    bl SYM(line_global)
    mov x20, x0
    cmp x0, #0
    cset x22, ne
    cbnz x0, 1f
    ldr x20, [x19, #(WH_SETUP + SU_DB)]
1:  mov x0, x20
    add x1, x19, #WH_DB
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbz x0, 9f
    // Not there: its folder without links, and then the name; without that, too, as it is spelled
    mov x21, #0
2:  ldrb w9, [x20, x21]
    cbz w9, 3f
    add x21, x21, #1
    b 2b
3:  // When BEADS_CACHE_DIR is set (without --db), br's canonicalize_lossy returns raw "<cache>/beads.db" verbatim when absent!
    cbnz x22, 31f
    bl SYM(setup_db_folder_named)   // and so it does with a name that has a folder, too
    cbnz x0, 55f
    ADDR x0, wh_env_cache
    bl SYM(env_find)
    cbz x0, 31f
    ldrb w9, [x0]
    cbnz w9, 55f
31: mov x0, x20
    mov x1, x21
    bl wh_split
    cbz x0, 5f
    mov x0, x20
    mov x1, x21
    add x2, x19, #WH_DB
    bl wh_beside
    cbz x0, 9f
    // If parent dir doesn't exist and path is already absolute (e.g. canonical beads_dir + relative BD_DB), keep verbatim!
    ldrb w9, [x20]
    CMP_ABS x20, w9
    b.eq 55f
4:  mov x0, #NOT_MINE
    b 9f
5:  ldr w9, [x19, #(WH_SETUP + SU_HAS_JSONL)]
    cbz w9, 4b                      // `--db new.db`: how the other path is spelled then depends on more
55: stp x20, x21, [x19, #WH_DB]
    mov x0, #0
9:  ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// wh_jsonl(WH): the path of the JSONL file. 0 or NOT_MINE
//   x19 WH  x20 the setup's path  x21 its length
.p2align 2
wh_jsonl:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    ldp x20, x21, [x19, #(WH_SETUP + SU_JSONL)]
    mov x0, x20
    add x1, x19, #WH_JSONL
    bl SYM(path_real)
    tbnz x0, #63, 9f
    cbz x0, 9f
    // Not there: as BEADS_JSONL spells it, or the tracker's folder without links and the name as metadata.json has it
    ADDR x0, wh_env_jsonl
    bl SYM(env_find)
    cbz x0, 2f
    stp x0, xzr, [x19, #WH_TMP]
    mov x9, #0
1:  ldrb w10, [x0, x9]
    cbz w10, 11f
    add x9, x9, #1
    b 1b
11: str x9, [x19, #(WH_TMP + 8)]
    cbz x9, 2f
    ldp x9, x10, [x19, #WH_TMP]
    stp x9, x10, [x19, #WH_JSONL]
    add x0, x19, #WH_TMP
    bl SYM(text_trim)
    ldr x9, [x19, #(WH_TMP + 8)]
    cbnz x9, 8f
2:  ldp x0, x1, [x19, #(WH_SETUP + SU_DIR)]
    add x9, x1, #1
    cmp x21, x9
    b.ls 4f
    ldrb w9, [x20, x1]
    CMP_SEP w9
    b.ne 4f
    mov x2, x1
    mov x1, x20
    bl SYM(k_equal)
    cbz x0, 4f
    ldr x10, [x19, #(WH_SETUP + SU_DIR)]
    ldrb w9, [x10]
    CMP_ABS x10, w9
    b.ne 3f
    ldr x0, [x19, #(WH_SETUP + SU_DIR)]     // an absolute name in metadata.json could look the same
    ldr x1, [x19, #(WH_SETUP + SU_DIR + 8)]
    ldp x2, x3, [x19, #WH_PATH]
    bl wh_same
    cbz x0, 7f
3:  ldp x0, x1, [x19, #WH_PATH]
    ldr x9, [x19, #(WH_SETUP + SU_DIR + 8)]
    add x9, x9, #1
    add x2, x20, x9
    sub x3, x21, x9
    add x4, x19, #WH_JSONL
    bl wh_join
    b 8f
4:  mov x0, x20
    mov x1, x21
    add x2, x19, #WH_JSONL
    bl wh_beside
    cbz x0, 9f
    ldrb w9, [x20]
    CMP_ABS x20, w9
    b.ne 7f
    stp x20, x21, [x19, #WH_JSONL]
    b 8f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// wh_open(WH): what `br` does before every command that may ask the database: one of another schema is turned into today's, and a merge that is
// half done gets a warning. 0 if there is nothing of that kind, or NOT_MINE
.p2align 2
wh_open:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w9, [x19, #(WH_SETUP + SU_HAS_DB)]
    cbz w9, 8f
    ldr x9, [x19, #WH_UNREAD]
    cbnz x9, 8f
    mov x9, #1
    str x9, [x19, #(WH_RANK + 8)]
    add x0, x19, #WH_SETUP
    add x1, x19, #WH_DATABASE
    bl SYM(heal_look_open)
    cbz x0, 9f
    ldr x0, [x19, #(WH_SETUP + SU_DB)]
    add x1, x19, #WH_DATABASE
    bl SYM(heal_open_any_schema)
    cbnz x0, 9f
    ldr w9, [x19, #(WH_DATABASE + DB_USER_VERSION)]
    cmp w9, #19
    b.hi 9f                         // heal_startup has said that nobody can tell whether a merge is half done
    b.eq 1f
    ADDR x9, SYM(g_ctx)
    ldr x9, [x9, #CTX_FLAGS]
    tbnz x9, #1, 9f                 // F_NO_DB: `br` heals nothing, and asks it all the same
    mov x0, #NOT_MINE
    b 9f
1:
    add x0, x19, #WH_DATABASE
    bl SYM(db_unmerged)
    b 9f
8:  mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// int64_t db_unmerged(DB *): 0, or NOT_MINE if a merge is half done, or `br` couldn't see it
//   x19 DB
FN(db_unmerged)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x0
    ldr w1, [x19, #DB_ROOT_SEQUENCE]
    cbz w1, 1f
    mov w2, #0
    bl SYM(root_check)
    cbnz x0, 9f
1:  mov x0, x19
    bl SYM(hurt_key_seen)
    cbnz x0, 9f
    mov x0, x19
    ldr w1, [x19, #DB_ROOT_METADATA]
    ADDR x2, wh_metadata_row
    mov x3, #0
    bl SYM(tree_walk)
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(db_unmerged)

// wh_word(STR *, list) -> which of the words with their lengths before them it is, 1 and up, or 0
//   x19 STR  x20 the list  x21 which
.p2align 2
wh_word:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, #0
1:  ldrb w2, [x20], #1
    cbz w2, 8f
    add x21, x21, #1
    ldp x0, x9, [x19]
    mov x1, x20
    add x20, x20, x2
    cmp x9, x2
    b.ne 1b
    bl SYM(k_equal)
    cbz x0, 1b
    mov x0, x21
    b 9f
8:  mov x0, #0
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// wh_metadata_row(row, 0): NOT_MINE at a merge that is half done
.p2align 2
wh_metadata_row:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    // [sp, #16] = DB_VAL
    mov x1, #0
    add x2, sp, #16
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #16]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    add x0, sp, #(16 + DV_PTR)
    ADDR x1, wh_merges
    bl wh_word
    cbnz x0, 8f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x29, x30, [sp], #48
    ret

// wh_config_row(row, WH): the prefix that is stored there, under the first of its names
//   x19 WH  x20 which name  x21 row
.p2align 2
wh_config_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = DB_VAL
    mov x21, x0
    mov x19, x1
    mov x1, #0
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #48]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    add x0, sp, #(48 + DV_PTR)
    ADDR x1, wh_names
    bl wh_word
    cbz x0, 7f
    mov x20, x0
    ldr x9, [x19, #WH_RANK]
    cbz x9, 1f
    cmp x9, x20
    b.ls 7f
1:  str x20, [x19, #WH_RANK]
    stp xzr, xzr, [x19, #WH_STORED]
    mov x0, x21
    mov x1, #1
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #48]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f                         // another kind of value is none, and no other name is asked
    ldp x9, x10, [sp, #(48 + DV_PTR)]
    stp x9, x10, [x19, #WH_STORED]
    add x0, x19, #WH_STORED
    bl SYM(text_trim)
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// wh_first_row(row, STR *): the id of the first issue. 1: enough
.p2align 2
wh_first_row:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = DB_VAL
    mov x19, x1
    mov x1, #0
    add x2, sp, #32
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #32]
    cmp x9, #DB_VAL_TEXT
    b.ne 1f
    ldp x9, x10, [sp, #(32 + DV_PTR)]
    stp x9, x10, [x19]
1:  mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// wh_prefix(WH): the prefix, if there is one: that of the settings; that in the database; that of all ids in the file, if they have the same one;
// that of the first issue in the database, if no id in the file has any. 0 or NOT_MINE
//   x19 WH  x20 WH_FILE_*
#define WH_FILE_NONE 0
#define WH_FILE_ONE 1
#define WH_FILE_MIXED 2
.p2align 2
wh_prefix:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x0, wh_key
    add x1, x19, #WH_PREFIX
    bl SYM(where_setting)
    cbnz x0, 8f
    ADDR x0, wh_key_short
    add x1, x19, #WH_PREFIX
    bl SYM(where_setting)
    cbnz x0, 8f
    stp xzr, xzr, [x19, #WH_PREFIX]
    mov x20, #WH_FILE_NONE
    ldr w9, [x19, #(WH_SETUP + SU_HAS_JSONL)]
    cbz w9, 1f
    mov x0, x19
    bl wh_file_prefix
    tbnz x0, #63, 9f
    mov x20, x0
1:  ldr x9, [x19, #(WH_RANK + 8)]
    cbz x9, 8f                      // no database
    add x0, x19, #WH_DATABASE
    ldr w1, [x0, #DB_ROOT_CONFIG]
    ADDR x2, wh_config_row
    mov x3, x19
    bl SYM(tree_walk)
    cbnz x0, 7f
    ldp x9, x10, [x19, #WH_STORED]
    cbz x10, 2f
    stp x9, x10, [x19, #WH_PREFIX]
    b 8f
2:  cbnz x20, 8f
    stp xzr, xzr, [x19, #WH_TMP]
    add x0, x19, #WH_DATABASE
    ldr w1, [x0, #DB_ROOT_ISSUES]
    ADDR x2, wh_first_row
    add x3, x19, #WH_TMP
    bl SYM(tree_walk)
    tbnz x0, #63, 7f
    ldp x0, x1, [x19, #WH_TMP]
    cbz x1, 8f
    bl SYM(id_prefix)
    cbz x0, 8f
    ldr x9, [x19, #WH_TMP]
    stp x9, x0, [x19, #WH_PREFIX]
    b 8f
7:  mov x0, #NOT_MINE
    b 9f
8:  mov x0, #0
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// uint64_t where_setting(const char *key, STR *out): 1 if the settings have more than blanks under this name, and that, trimmed
FN(where_setting)
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov x19, x1
    bl SYM(setup_config_get)
    cbz x0, 9f
    mov x0, x19
    bl SYM(text_trim)
    ldr x9, [x19, #8]
    cmp x9, #0
    cset x0, ne
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
END(where_setting)

// uint64_t id_prefix(p, n): how long the prefix is if it is an id (util/id.rs, parse_id), or 0 (leaf)
//   x2 the last -  x3 where  x4 in this part  x5 the number
FN(id_prefix)
    mov x2, x1
1:  cbz x2, 8f
    sub x2, x2, #1
    ldrb w9, [x0, x2]
    cmp w9, #'-'
    b.ne 1b
    cbz x2, 8f
    cmp x2, #64
    b.hi 8f
    mov x3, #0
2:  ldrb w9, [x0, x3]
    sub w10, w9, #'a'
    cmp w10, #26
    b.lo 21f
    sub w10, w9, #'0'
    cmp w10, #11                    // digits and :
    b.lo 21f
    cmp w9, #'_'
    b.eq 21f
    cmp w9, #'-'
    b.eq 21f
    cmp w9, #'.'
    b.eq 21f
    cmp w9, #'#'
    b.ne 8f
21: add x3, x3, #1
    cmp x3, x2
    b.lo 2b
    add x3, x3, #1
    mov x4, #0
3:  cmp x3, x1                      // the hash
    b.hs 31f
    ldrb w9, [x0, x3]
    cmp w9, #'.'
    b.eq 31f
    sub w10, w9, #'a'
    cmp w10, #26
    b.lo 32f
    sub w10, w9, #'0'
    cmp w10, #10
    b.hs 8f
32: add x4, x4, #1
    add x3, x3, #1
    b 3b
31: cbz x4, 8f
    cmp x4, #40
    b.hi 8f
4:  cmp x3, x1                      // .1.2: numbers of 32 bits
    b.hs 7f
    add x3, x3, #1
    mov x4, #0
    mov x5, #0
5:  cmp x3, x1
    b.hs 6f
    ldrb w9, [x0, x3]
    cmp w9, #'.'
    b.eq 6f
    sub w10, w9, #'0'
    cmp w10, #10
    b.hs 8f
    mov x11, #10
    mul x5, x5, x11
    add x5, x5, x10
    lsr x11, x5, #32
    cbnz x11, 8f
    add x4, x4, #1
    add x3, x3, #1
    b 5b
6:  cbz x4, 8f
    b 4b
7:  mov x0, x2
    ret
8:  mov x0, #0
    ret
END(id_prefix)

// wh_named_row(row, ST_SIZE): what the database says under the three names of the prefix: issue_prefix and issue-prefix are one for `br`
//   x19 the two STRs  x20 which name  x21 row
.p2align 2
wh_named_row:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = DB_VAL
    mov x21, x0
    mov x19, x1
    mov x1, #0
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #48]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    add x0, sp, #(48 + DV_PTR)
    ADDR x1, wh_names
    bl wh_word
    cbz x0, 7f
    mov x20, x0
    mov x0, x21
    mov x1, #1
    add x2, sp, #48
    bl SYM(record_column)
    cbnz x0, 8f
    ldr x9, [sp, #48]
    cmp x9, #DB_VAL_TEXT
    b.ne 7f
    ldp x9, x10, [sp, #(48 + DV_PTR)]
    cmp x20, #3                     // "prefix" is the last of wh_names
    cset x11, eq
    add x11, x19, x11, lsl #4
    stp x9, x10, [x11]
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// int64_t id_prefix_of_file(const SETUP *setup, STR *out): what a tracker with a database gives an id where neither the settings nor the database
// name a prefix (load_config_from_startup_layers): that of the file's first issue which is no tombstone, or "br". 0 or NOT_MINE
FN(id_prefix_of_file)
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    str x19, [sp, #16]
    // [sp, #32] = STR
    mov x19, x1
    stp xzr, xzr, [sp, #32]
    ldr w9, [x0, #SU_HAS_JSONL]
    cbz w9, 1f
    ldr x0, [x0, #SU_JSONL]
    add x1, sp, #32
    bl wh_first_prefix
    tbnz x0, #63, 9f
1:  ldp x0, x1, [sp, #32]
    mov x2, x19
    bl SYM(id_normalize_prefix)     // "br" for nothing
    mov x0, #0
9:  ldr x19, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
END(id_prefix_of_file)

// int64_t id_prefix_here(const STR *set, const SET *issues, STR *out): the prefix that an id without one gets (config/mod.rs,
// load_config_from_startup_layers, and id_config_from_layer): that of the settings and the environment, `set`, if there is one. Else that in the
// database; that of the file's first issue which is no tombstone; or "br". Without a database, that of the first of `issues`. 0 or NOT_MINE
//   Where both `issue_prefix` and `prefix` are set, `br` takes either, as its hash map has them. This takes the first.
//   x19 SETUP  x20 issues  x21 out
FN(id_prefix_here)
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = the two STRs of wh_named_row
    mov x20, x1
    mov x21, x2
    cbz x0, 1f
    ldp x0, x1, [x0]
    cbz x0, 1f
    cbnz x1, 5f
1:  bl SYM(open_tracker)
    cbz x0, 4f
    mov x19, x0
    ldr x0, [x19, #SU_OPENED]
    stp xzr, xzr, [sp, #48]
    stp xzr, xzr, [sp, #64]
    ldr w1, [x0, #DB_ROOT_CONFIG]
    ADDR x2, wh_named_row
    add x3, sp, #48
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldp x0, x1, [sp, #48]
    cbnz x1, 5f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 2f
    ldr x0, [x19, #SU_JSONL]
    add x1, sp, #48
    bl wh_first_prefix
    tbnz x0, #63, 9f
    cbz x0, 2f
    ldp x0, x1, [sp, #48]
    b 5f
2:  ldp x0, x1, [sp, #64]
    b 5f
4:  mov x0, x20
    mov x1, x21
    bl SYM(id_first_prefix)
    ldp x0, x1, [x21]
5:  mov x2, x21
    bl SYM(id_normalize_prefix)     // "br" for nothing
    mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret
END(id_prefix_here)

// int64_t config_is_refused(const SETUP *, STR *what): whether `br` stops once it loads the whole configuration, as the prefix in the database, which is
// open, has nothing in it that an id could begin with. 1 and the prefix, 0, or NOT_MINE
//   x19 SETUP  x20 what
FN(config_is_refused)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = the two STRs of wh_named_row
    mov x19, x0
    mov x20, x1
    ldr x9, [x19, #SU_BAD_PREFIX]
    cbz x9, 7f
    ldr x9, [x19, #(SU_PREFIX + 8)] // that of the settings comes before it
    cbnz x9, 7f
    ldr x0, [x19, #SU_OPENED]
    cbz x0, 8f
    stp xzr, xzr, [sp, #32]
    stp xzr, xzr, [sp, #48]
    ldr w1, [x0, #DB_ROOT_CONFIG]
    ADDR x2, wh_named_row
    add x3, sp, #32
    bl SYM(tree_walk)
    cbnz x0, 8f
    ldp x0, x1, [sp, #32]
    cbnz x0, 2f
    ldr w9, [x19, #SU_HAS_JSONL]
    cbz w9, 1f
    ldr x0, [x19, #SU_JSONL]        // the file's is an issue_prefix, and `br` takes either of the two
    mov x1, x20
    bl wh_first_prefix
    tbnz x0, #63, 9f
    cbnz x0, 7f
1:  ldp x0, x1, [sp, #48]
    cbz x0, 8f
2:  stp x0, x1, [x20]
    bl SYM(yaml_is_usable_prefix)
    eor x0, x0, #1
    b 9f
7:  mov x0, #0
    b 9f
8:  mov x0, #NOT_MINE
9:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(config_is_refused)

// int64_t config_refused(const SETUP *): the same, with its error. The status, 0, or NOT_MINE. Call it before anything is put out
FN(config_refused)
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    // [sp, #16] = STR, [sp, #32] = STR[3], [sp, #88] = SETUP *
    str x0, [sp, #88]
    mov x0, #0
    bl SYM(setup_config_fault)      // what the settings have against it comes first
    cbnz x0, 9f
    ldr x0, [sp, #88]
    add x1, sp, #16
    bl SYM(config_is_refused)
    cmp x0, #1
    b.ne 9f
    ldp x0, x1, [sp, #16]
    add x2, sp, #48
    bl SYM(err_debug_quote)
    ADDR x9, wh_bad_1
    mov x10, #wh_bad_1_len
    stp x9, x10, [sp, #32]
    ADDR x9, wh_bad_2
    mov x10, #wh_bad_2_len
    stp x9, x10, [sp, #64]
    ADDR x0, wh_bad_code
    add x1, sp, #32
    mov x2, #3
    mov x3, #0
    mov x4, #0
    bl SYM(error_put)
9:  ldp x29, x30, [sp], #96
    ret
END(config_refused)

// wh_first_prefix(const char *path, STR *out) -> 1 and what stands before the last - in the first id of the file that has something on both of its
// sides, 0 if there is none, or NOT_MINE. Lines that are no JSON and tombstones don't count
//   x19 out  x20 where  x21 the end
.p2align 2
wh_first_prefix:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR, [sp, #64] = JSONV, [sp, #88] = JSONV_ERR
    mov x19, x1
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x20, x21, [sp, #48]
    add x21, x20, x21
1:  mov x0, #0
    cmp x20, x21
    b.hs 9f
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl wh_line_id
    mov x20, x0
    ldp x9, x10, [sp, #48]
    cbz x10, 1b
    sub x11, x10, #1
    ldrb w12, [x9, x11]
    cmp w12, #'-'
    b.eq 1b                         // nothing behind it
2:  cbz x11, 1b
    sub x11, x11, #1
    ldrb w12, [x9, x11]
    cmp w12, #'-'
    b.ne 2b
    cbz x11, 1b
    stp x9, x11, [x19]
    mov x0, #1
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// wh_file_prefix(WH) -> WH_FILE_*, with the prefix in WH_PREFIX if it is one; or NOT_MINE. Lines that are no JSON, tombstones and ids that are
// none don't count
//   x19 WH  x20 where  x21 the end
.p2align 2
wh_file_prefix:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    // [sp, #48] = STR
    mov x19, x0
    ldr x0, [x19, #(WH_SETUP + SU_JSONL)]
    add x1, sp, #48
    bl SYM(file_map)
    cbnz x0, 8f
    ldp x20, x21, [sp, #48]
    add x21, x20, x21
1:  cmp x20, x21
    b.hs 7f
    mov x0, x20
    mov x1, x21
    add x2, sp, #48
    bl wh_line_id
    mov x20, x0
    ldp x0, x1, [sp, #48]
    cbz x1, 1b
    bl SYM(id_prefix)
    cbz x0, 1b
    ldr x9, [sp, #48]
    ldp x10, x11, [x19, #WH_PREFIX]
    cbnz x11, 3f
    stp x9, x0, [x19, #WH_PREFIX]
    b 1b
3:  cmp x11, x0
    b.ne 6f
    mov x2, x0
    mov x0, x9
    mov x1, x10
    bl SYM(k_equal)
    cbnz x0, 1b
6:  stp xzr, xzr, [x19, #WH_PREFIX]
    mov x0, #WH_FILE_MIXED
    b 9f
7:  ldr x9, [x19, #(WH_PREFIX + 8)]
    cmp x9, #0
    cset x0, ne                     // WH_FILE_ONE
    b 9f
8:  mov x0, #NOT_MINE
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// wh_line_id(p, end, STR *out) -> where the next line begins, and the id in this one, or nothing: no JSON, no id, or a tombstone
//   x19 out  x20 where the next line begins
.p2align 2
wh_line_id:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32] = STR, [sp, #48] = JSONV, [sp, #80] = JSONV_ERR
    mov x19, x2
    mov x20, x0
    stp xzr, xzr, [x19]
    sub x1, x1, x0
    bl SYM(k_line)
    stp x20, x0, [sp, #32]
    add x20, x20, x0
    add x20, x20, #1
    ldp x0, x1, [sp, #32]
    bl SYM(k_utf8)
    cbz x0, 9f
    add x0, sp, #32
    bl SYM(text_trim)
    ldp x0, x1, [sp, #32]
    cbz x1, 9f
    add x2, sp, #48
    add x3, sp, #80
    bl SYM(jsonv_parse)
    cbnz x0, 9f
    ldr x9, [sp, #48]
    cmp x9, #7                      // JV_OBJECT
    b.ne 9f
    add x0, sp, #48
    ADDR x1, wh_status
    mov x2, #wh_status_len
    bl SYM(jsonv_get)
    cbz x0, 2f
    ldr x9, [x0]
    cmp x9, #5                      // JV_STR
    b.ne 2f
    ldp x9, x2, [x0, #8]
    mov x10, #wh_tombstone_len
    cmp x2, x10
    b.ne 2f
    mov x0, x9
    ADDR x1, wh_tombstone
    bl SYM(k_equal)
    cbnz x0, 9f
2:  add x0, sp, #48
    ADDR x1, wh_id
    mov x2, #wh_id_len
    bl SYM(jsonv_get)
    cbz x0, 9f
    ldr x9, [x0]
    cmp x9, #5
    b.ne 9f
    ldp x9, x10, [x0, #8]
    stp x9, x10, [x19]
9:  mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

NOTE_STACK
