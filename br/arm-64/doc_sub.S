// doc_sub.S (arm64): `br doctor` subcommands & Part 2 read-only modes (fta-fyk.6.4).
// Hand-written arm64 assembly translated to x86-64 by br/tools/a2x.py.
// Implements:
//   - doc_check_prefix_flags  (BEADS_DIR, --git-runtime-files conflicts, --selftest, --bundle)
//   - doc_discover_beads_with_db (--db path classification, derivation & errors)
//   - doc_run_capabilities    (`doctor capabilities [--format ...] [--command ...]`)
//   - doc_run_robot_docs      (`doctor robot-docs` / `robot_docs`)
//   - doc_run_explain         (`doctor explain [--list | <target>]`, no-ws & in-ws)
//   - doc_run_ls              (`doctor ls [--json]`)
//   - doc_check_git_tracked_runtime_files (`--git-runtime-files` via hardened `git` probes)
//   - doc_render_robot_triage (`--robot-triage` `br.doctor.triage.v1`)
//   - doc_render_rich         (rich_rust 0.2.3 TTY panel output via panel.S)
#include "asm.h"
#include "layout.h"
#include "line.h"
#include "sysdef.h"
#include "panel.h"

// ---- Shared layouts (matching cmd_doctor.S) ----
#define DV_PTR 0
#define DV_LEN 8
#define DV_CAP 16
#define DV_SIZE 24

#define CHK_NAME_P 0
#define CHK_NAME_N 8
#define CHK_MSG_P  16
#define CHK_MSG_N  24
#define CHK_DET_P  32
#define CHK_DET_N  40
#define CHK_STATUS 48
#define CHK_SIZE   64

// DOC_WS (64 bytes): output of doc_discover_beads_with_db
#define DWS_BD_P     0
#define DWS_BD_N     8
#define DWS_DB_P     16
#define DWS_DB_N     24
#define DWS_JL_P     32
#define DWS_JL_N     40
#define DWS_FOUND    48
#define DWS_IS_STD   56
#define DWS_SIZE     64

// JSONV (matches jsonv.S & api.h)
#define JV_NULL   0
#define JV_BOOL   1
#define JV_U64    2
#define JV_I64    3
#define JV_F64    4
#define JV_STR    5
#define JV_ARRAY  6
#define JV_OBJECT 7
#define JV_KIND   0
#define JV_A      8
#define JV_B      16
#define JV_SIZE   24

// Packed pages in doc_data.h
#define DS_PG_HANDBOOK   0
#define DS_PG_DCAP_TEXT  1
#define DS_PG_DCAP_JHEAD 2
#define DS_PG_DCAP_JOPS  3
#define DS_PG_FIXERS     4
#define DS_PG_DETECTORS  5
#define DS_PG_FINDINGS   6
#define DS_PAGE_COUNT    7

// Parsed registry structs
// DS_FIXER (80 bytes)
#define DF_ID_P    0
#define DF_ID_N    8
#define DF_SUB_P   16
#define DF_SUB_N   24
#define DF_AUTO    32
#define DF_MUT     40
#define DF_ADDR_P  48
#define DF_ADDR_N  56
#define DF_FILT_P  64
#define DF_FILT_N  72
#define DF_SIZE    80

// DS_DET (64 bytes)
#define DD_ID_P    0
#define DD_ID_N    8
#define DD_SUB_P   16
#define DD_SUB_N   24
#define DD_SEV_P   32
#define DD_SEV_N   40
#define DD_FAST    48
#define DD_SIZE    64

// DS_FIND (32 bytes)
#define DFN_CHK_P  0
#define DFN_CHK_N  8
#define DFN_FID_P  16
#define DFN_FID_N  24
#define DFN_SIZE   32

// RUN_ROW (48 bytes) for `doctor ls`
#define RR_ID_P    0
#define RR_ID_N    8
#define RR_HAS_EX  16
#define RR_EX_NEG  24
#define RR_EX_ABS  32
#define RR_ACTS    40
#define RR_SIZE    48

// SCORE_ITEM (32 bytes) for `doctor explain` nearest suggestions
#define SC_SCORE   0
#define SC_P       8
#define SC_N       16
#define SC_SIZE    32

// POSIX constants
#define S_IFMT  0170000
#define S_IFDIR 0040000
#define S_IFREG 0100000
#define E_EXIST_VAL  17
#define E_NOTDIR_VAL 20
#define E_ACCES_VAL  13

.macro DS_LOAD_MODE wdst, base
#ifdef OS_MAC
    ldrh \wdst, [\base, #STAT_MODE_OFF]
#else
    ldr \wdst, [\base, #STAT_MODE_OFF]
#endif
.endm

// ---- Unpacked page & parsed registry caches (BSS) ----
BSS_SYM(ds_raw_buf, 8, 3)
BSS_SYM(ds_fixers_p, 8, 3)
BSS_SYM(ds_fixers_n, 8, 3)
BSS_SYM(ds_dets_p, 8, 3)
BSS_SYM(ds_dets_n, 8, 3)
BSS_SYM(ds_finds_p, 8, 3)
BSS_SYM(ds_finds_n, 8, 3)

TEXT

// ============================================================================
// SECTION 1: Local string, vector, filesystem & packed-page helpers
// ============================================================================

// ds_c_len(x0=cstr) -> len
ds_c_len:
    mov x1, x0
1:  ldrb w2, [x0], #1
    cbnz w2, 1b
    sub x0, x0, x1
    sub x0, x0, #1
    ret

// ds_str_eq(x0=ap, x1=an, x2=bp, x3=bn) -> 1 or 0
ds_str_eq:
    cmp x1, x3
    b.ne 9f
    mov x3, x2
    mov x2, x1
    mov x1, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// ds_str_eq_c(x0=ap, x1=an, x2=cstr) -> 1 or 0
ds_str_eq_c:
    mov x3, #0
1:  ldrb w4, [x2, x3]
    cbz w4, 2f
    cmp x3, x1
    b.hs 9f
    ldrb w5, [x0, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
2:  cmp x3, x1
    cset x0, eq
    ret
9:  mov x0, #0
    ret

// ds_starts_with(x0=p, x1=n, x2=pfx_p, x3=pfx_n) -> 1 or 0
ds_starts_with:
    cmp x1, x3
    b.lo 9f
    mov x1, x2
    mov x2, x3
    b SYM(k_equal)
9:  mov x0, #0
    ret

// ds_starts_with_c(x0=p, x1=n, x2=cstr) -> 1 or 0
ds_starts_with_c:
    mov x3, #0
1:  ldrb w4, [x2, x3]
    cbz w4, 8f
    cmp x3, x1
    b.hs 9f
    ldrb w5, [x0, x3]
    cmp w4, w5
    b.ne 9f
    add x3, x3, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ds_ends_with_c(x0=p, x1=n, x2=cstr) -> 1 or 0
ds_ends_with_c:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x0, x2
    bl ds_c_len
    cmp x20, x0
    b.lo 9f
    mov x2, x0
    sub x9, x20, x2
    add x0, x19, x9
    mov x1, x21
    bl SYM(k_equal)
    b 8f
9:  mov x0, #0
8:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_has_byte(x0=p, x1=n, w2=byte) -> 1 or 0
ds_has_byte:
1:  cbz x1, 9f
    ldrb w3, [x0], #1
    cmp w3, w2
    b.eq 8f
    sub x1, x1, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ds_trim_ascii(x0=p, x1=n, x2=STR* out)
ds_trim_ascii:
1:  cbz x1, 2f
    ldrb w9, [x0]
    cmp w9, #32
    b.eq 11f
    sub w10, w9, #9
    cmp w10, #4
    b.hi 2f
11: add x0, x0, #1
    sub x1, x1, #1
    b 1b
2:  cbz x1, 3f
    sub x9, x1, #1
    ldrb w10, [x0, x9]
    cmp w10, #32
    b.eq 21f
    sub w11, w10, #9
    cmp w11, #4
    b.hi 3f
21: mov x1, x9
    b 2b
3:  stp x0, x1, [x2]
    ret

// ds_ci_contains(x0=hay_p, x1=hay_n, x2=low_ndl_p, x3=low_ndl_n) -> 1 or 0
// ASCII case-insensitive substring check where needle is already ASCII-lowercased.
ds_ci_contains:
    cbz x3, 8f
    cmp x1, x3
    b.lo 9f
    sub x4, x1, x3                  // max start offset
    mov x5, #0                      // pos
1:  mov x6, #0                      // j
2:  cmp x6, x3
    b.hs 8f
    add x7, x5, x6
    ldrb w9, [x0, x7]
    sub w10, w9, #'A'
    cmp w10, #25
    add w11, w9, #32
    csel w9, w11, w9, ls
    ldrb w12, [x2, x6]
    cmp w9, w12
    b.ne 3f
    add x6, x6, #1
    b 2b
3:  cmp x5, x4
    b.hs 9f
    add x5, x5, #1
    b 1b
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ds_lower_copy(x0=p, x1=n, x2=STR* out)
ds_lower_copy:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    add x0, x20, #1
    bl SYM(arena_alloc)
    mov x9, #0
1:  cmp x9, x20
    b.hs 2f
    ldrb w10, [x19, x9]
    sub w11, w10, #'A'
    cmp w11, #25
    add w12, w10, #32
    csel w10, w12, w10, ls
    strb w10, [x0, x9]
    add x9, x9, #1
    b 1b
2:  strb wzr, [x0, x20]
    stp x0, x20, [x21]
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_sb_to_str(x0=SBUF*, x1=STR* out): NUL-terminates SBUF and writes STR
ds_sb_to_str:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    mov w1, #0
    bl SYM(doc_sb_byte)
    ldp x9, x10, [x19, #DV_PTR]
    sub x10, x10, #1
    str x10, [x19, #DV_LEN]
    stp x9, x10, [x20]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ds_sb_spaces(x0=SBUF*, x1=count)
ds_sb_spaces:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
1:  cbz x20, 2f
    mov x0, x19
    mov w1, #' '
    bl SYM(doc_sb_byte)
    sub x20, x20, #1
    b 1b
2:  ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ds_sb_bool(x0=SBUF*, x1=0 or nonzero)
ds_sb_bool:
    ADDR x2, ds_s_true
    ADDR x3, ds_s_false
    cmp x1, #0
    csel x1, x2, x3, ne
    b SYM(doc_sb_put_c)

// ds_vec_grow(x0=DVEC*, x1=elem_size) -> ptr to new zeroed element
ds_vec_grow:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    mov x19, x0
    mov x20, x1
    ldp x9, x10, [x19, #DV_LEN]     // len, cap
    cmp x9, x10
    b.lo 2f
    lsl x10, x10, #1
    mov x11, #8
    cmp x10, x11
    csel x10, x10, x11, hi
    str x10, [x19, #DV_CAP]
    mul x0, x10, x20
    bl SYM(arena_alloc)
    mov x21, x0
    ldp x9, x10, [x19, #DV_PTR]     // old_ptr, old_len
    mul x10, x10, x20
    mov x11, x21
1:  cbz x10, 15f
    ldrb w12, [x9], #1
    strb w12, [x11], #1
    sub x10, x10, #1
    b 1b
15: str x21, [x19, #DV_PTR]
2:  ldp x9, x10, [x19, #DV_PTR]     // ptr, len
    add x11, x10, #1
    str x11, [x19, #DV_LEN]
    mul x10, x10, x20
    add x0, x9, x10
    ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_lstat(x0=cpath, x1=stat_buf) -> 0 or -errno
ds_lstat:
    mov x2, x1
    mov x1, x0
    mov x0, #AT_FDCWD
    b SYM(sys_statat)

// ds_stat_is_dir(x0=cpath), ds_stat_is_file(x0=cpath) -> 1 or 0 (both follow symlinks)
ds_stat_is_dir:
    mov w1, #S_IFDIR
    b ds_stat_is
ds_stat_is_file:
    mov w1, #S_IFREG
ds_stat_is:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    str x1, [sp, #16]
    add x1, sp, #32
    bl SYM(sys_stat)
    tbnz x0, #63, 9f
    add x9, sp, #32
    DS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    ldr w11, [sp, #16]
    cmp w10, w11
    cset x0, eq
    b 10f
9:  mov x0, #0
10: ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// ds_stat_exists(x0=cpath) -> 1 or 0 (lstat)
ds_stat_exists:
    sub sp, sp, #(32 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    add x1, sp, #32
    bl ds_lstat
    cmp x0, #0
    cset x0, ge
    ldp x29, x30, [sp]
    add sp, sp, #(32 + STAT_STRUCT)
    ret

// ds_cwd(x0=STR* out) -> 0 ok or -errno
ds_cwd:
    ADDR x0, ds_s_dot
    mov x1, x1
    b ds_cwd_impl
// actual signature: ds_cwd_get(x0=STR* out) -> 0 ok or -errno
ds_cwd_get:
    mov x1, x0
    ADDR x0, ds_s_dot
    b SYM(file_canon_dir)
ds_cwd_impl:
    b SYM(file_canon_dir)

// ds_list_dir(x0=cpath, x1=DVEC* of STR) -> 0 or -errno
ds_list_dir:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x1
    NUMBER w1, (O_RDONLY | O_NONBLOCK | O_DIRECTORY)
    mov x2, #0
    bl SYM(sys_open)
    tbnz x0, #63, 9f
    mov x20, x0
1:  mov x0, #8192
    bl SYM(arena_alloc)
    mov x21, x0
    mov x1, x0
    mov x0, x20
    mov x2, #8192
    bl SYM(sys_entries)
    cmp x0, #0
    b.le 8f
    mov x22, x21
    add x23, x21, x0
2:  cmp x22, x23
    b.hs 1b
    add x9, x22, #DE_NAME
    ldrb w10, [x9]
    cmp w10, #'.'
    b.ne 3f
    ldrb w10, [x9, #1]
    cbz w10, 5f
    cmp w10, #'.'
    b.ne 3f
    ldrb w10, [x9, #2]
    cbz w10, 5f
3:  mov x0, x19
    mov x1, #16
    bl ds_vec_grow
    add x9, x22, #DE_NAME
    mov x10, #0
4:  ldrb w11, [x9, x10]
    cbz w11, 41f
    add x10, x10, #1
    b 4b
41: stp x9, x10, [x0]
5:  ldrh w9, [x22, #DE_LENGTH]
    add x22, x22, x9
    b 2b
8:  mov x0, x20
    bl SYM(sys_close)
    mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_page(x0=page_idx 0..6) -> x0=ptr, x1=len
ds_page:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ADDR x9, SYM(ds_raw_buf)
    ldr x20, [x9]
    cbnz x20, 1f
    ADDR x9, doc_off
    ldr w20, [x9, #(DS_PAGE_COUNT * 4)]
    add x0, x20, #16
    bl SYM(arena_alloc)
    mov x1, x0
    mov x2, x20
    mov x20, x0
    ADDR x0, doc_packed
    bl SYM(unpack)
    ADDR x9, SYM(ds_raw_buf)
    str x20, [x9]
1:  ADDR x9, doc_off
    ldr w10, [x9, x19, lsl #2]
    add x11, x19, #1
    ldr w11, [x9, x11, lsl #2]
    add x0, x20, x10
    sub x1, x11, x10
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ds_split_csv(x0=p, x1=n, x2=STR** out_arr, x3=uint64_t* out_cnt)
ds_split_csv:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    // [sp, #48..71] DVEC
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    cbz x20, 9f
    add x10, x19, x20               // end
    mov x11, x19                    // cur
1:  mov x12, x11                    // seg start
2:  cmp x11, x10
    b.hs 3f
    ldrb w13, [x11]
    cmp w13, #','
    b.eq 3f
    add x11, x11, #1
    b 2b
3:  sub x13, x11, x12
    str x10, [sp, #72]              // wait: frame is 80, [sp,#72] is valid!
    // Save x11, x12 across ds_vec_grow
    mov x19, x11
    mov x20, x12
    mov x0, sp
    add x0, x0, #48
    mov x1, #16
    bl ds_vec_grow
    sub x13, x19, x20
    stp x20, x13, [x0]
    ldr x10, [sp, #72]
    mov x11, x19
    cmp x11, x10
    b.hs 9f
    add x11, x11, #1                // skip ','
    b 1b
9:  ldp x9, x10, [sp, #48]
    str x9, [x21]
    str x10, [x22]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ds_next_tab(x0=cur, x1=line_end, x2=STR* out) -> next cur (past '\t' or at line_end)
ds_next_tab:
    mov x3, x0
1:  cmp x3, x1
    b.hs 2f
    ldrb w4, [x3]
    cmp w4, #'\t'
    b.eq 2f
    add x3, x3, #1
    b 1b
2:  sub x4, x3, x0
    stp x0, x4, [x2]
    cmp x3, x1
    b.hs 3f
    add x3, x3, #1
3:  mov x0, x3
    ret

// ds_load_fixers(x0=uint64_t* cnt_out) -> x0=DS_FIXER*
ds_load_fixers:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] DVEC, [sp, #88..103] tmp STR
    mov x24, x0                     // cnt_out
    ADDR x9, SYM(ds_fixers_p)
    ldr x0, [x9]
    cbz x0, 1f
    ADDR x9, SYM(ds_fixers_n)
    ldr x1, [x9]
    str x1, [x24]
    b 99f
1:  stp xzr, xzr, [sp, #64]
    str xzr, [sp, #80]
    mov x0, #DS_PG_FIXERS
    bl ds_page
    mov x19, x0                     // cur
    add x20, x0, x1                 // end
2:  cmp x19, x20
    b.hs 10f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x21, x19, x0                // line_end
    cbz x0, 8f
    add x0, sp, #64
    mov x1, #DF_SIZE
    bl ds_vec_grow
    mov x22, x0                     // DS_FIXER*
    mov x0, x19
    mov x1, x21
    add x2, x22, #DF_ID_P
    bl ds_next_tab
    mov x1, x21
    add x2, x22, #DF_SUB_P
    bl ds_next_tab
    mov x1, x21
    add x2, sp, #88
    bl ds_next_tab
    mov x23, x0
    ldr x9, [sp, #88]
    ldrb w9, [x9]
    cmp w9, #'1'
    cset x9, eq
    str x9, [x22, #DF_AUTO]
    mov x0, x23
    mov x1, x21
    add x2, sp, #88
    bl ds_next_tab
    mov x23, x0
    ldr x9, [sp, #88]
    ldrb w9, [x9]
    cmp w9, #'1'
    cset x9, eq
    str x9, [x22, #DF_MUT]
    mov x0, x23
    mov x1, x21
    add x2, sp, #88
    bl ds_next_tab
    mov x23, x0
    ldp x0, x1, [sp, #88]
    add x2, x22, #DF_ADDR_P
    add x3, x22, #DF_ADDR_N
    bl ds_split_csv
    mov x0, x23
    mov x1, x21
    add x2, sp, #88
    bl ds_next_tab
    ldp x0, x1, [sp, #88]
    add x2, x22, #DF_FILT_P
    add x3, x22, #DF_FILT_N
    bl ds_split_csv
8:  add x19, x21, #1
    b 2b
10: ldp x0, x1, [sp, #64]
    ADDR x9, SYM(ds_fixers_p)
    str x0, [x9]
    ADDR x9, SYM(ds_fixers_n)
    str x1, [x9]
    str x1, [x24]
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ds_load_detectors(x0=uint64_t* cnt_out) -> x0=DS_DET*
ds_load_detectors:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #96]
    // [sp, #48..71] DVEC, [sp, #72..87] tmp STR
    mov x23, x0                     // cnt_out
    ADDR x9, SYM(ds_dets_p)
    ldr x0, [x9]
    cbz x0, 1f
    ADDR x9, SYM(ds_dets_n)
    ldr x1, [x9]
    str x1, [x23]
    b 99f
1:  stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    mov x0, #DS_PG_DETECTORS
    bl ds_page
    mov x19, x0
    add x20, x0, x1
2:  cmp x19, x20
    b.hs 10f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x21, x19, x0
    cbz x0, 8f
    add x0, sp, #48
    mov x1, #DD_SIZE
    bl ds_vec_grow
    mov x22, x0
    mov x0, x19
    mov x1, x21
    add x2, x22, #DD_ID_P
    bl ds_next_tab
    mov x1, x21
    add x2, x22, #DD_SUB_P
    bl ds_next_tab
    mov x1, x21
    add x2, x22, #DD_SEV_P
    bl ds_next_tab
    mov x1, x21
    add x2, sp, #72
    bl ds_next_tab
    ldr x9, [sp, #72]
    ldrb w9, [x9]
    cmp w9, #'1'
    cset x9, eq
    str x9, [x22, #DD_FAST]
8:  add x19, x21, #1
    b 2b
10: ldp x0, x1, [sp, #48]
    ADDR x9, SYM(ds_dets_p)
    str x0, [x9]
    ADDR x9, SYM(ds_dets_n)
    str x1, [x9]
    str x1, [x23]
99: ldr x23, [sp, #96]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret

// ds_load_findings(x0=uint64_t* cnt_out) -> x0=DS_FIND*
ds_load_findings:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #80]
    // [sp, #48..71] DVEC
    mov x23, x0                     // cnt_out
    ADDR x9, SYM(ds_finds_p)
    ldr x0, [x9]
    cbz x0, 1f
    ADDR x9, SYM(ds_finds_n)
    ldr x1, [x9]
    str x1, [x23]
    b 99f
1:  stp xzr, xzr, [sp, #48]
    str xzr, [sp, #64]
    mov x0, #DS_PG_FINDINGS
    bl ds_page
    mov x19, x0
    add x20, x0, x1
2:  cmp x19, x20
    b.hs 10f
    mov x0, x19
    sub x1, x20, x19
    bl SYM(k_line)
    add x21, x19, x0
    cbz x0, 8f
    add x0, sp, #48
    mov x1, #DFN_SIZE
    bl ds_vec_grow
    mov x22, x0
    mov x0, x19
    mov x1, x21
    add x2, x22, #DFN_CHK_P
    bl ds_next_tab
    mov x1, x21
    add x2, x22, #DFN_FID_P
    bl ds_next_tab
8:  add x19, x21, #1
    b 2b
10: ldp x0, x1, [sp, #48]
    ADDR x9, SYM(ds_finds_p)
    str x0, [x9]
    ADDR x9, SYM(ds_finds_n)
    str x1, [x9]
    str x1, [x23]
99: ldr x23, [sp, #80]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ds_pretty_json_at(x0=compact_p, x1=compact_n, x2=base_indent, x3=SBUF* out)
// Pretty-prints valid compact JSON matching serde_json::to_string_pretty at base_indent.
ds_pretty_json_at:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    str x25, [sp, #64]
    mov x19, x0                     // p
    mov x20, x1                     // len
    mov x21, x2                     // depth
    mov x22, x3                     // sb
    mov x23, #0                     // i
    mov x24, #0                     // in_str
    mov x25, #0                     // esc
1:  cmp x23, x20
    b.hs 99f
    ldrb w1, [x19, x23]
    cbz x24, 10f
    // Inside string
    mov x0, x22
    bl SYM(doc_sb_byte)
    ldrb w9, [x19, x23]
    cbz x25, 2f
    mov x25, #0
    b 8f
2:  cmp w9, #'\\'
    b.ne 3f
    mov x25, #1
    b 8f
3:  cmp w9, #'"'
    b.ne 8f
    mov x24, #0
    b 8f

10: // Outside string
    cmp w1, #'"'
    b.ne 11f
    mov x24, #1
    mov x0, x22
    bl SYM(doc_sb_byte)
    b 8f
11: cmp w1, #'{'
    b.eq 12f
    cmp w1, #'['
    b.ne 20f
12: mov w9, #'}'
    mov w10, #']'
    cmp w1, #'{'
    csel w9, w9, w10, eq            // matching close
    add x11, x23, #1
    cmp x11, x20
    b.hs 13f
    ldrb w12, [x19, x11]
    cmp w12, w9
    b.ne 13f
    // Empty {} or []
    mov x0, x22
    bl SYM(doc_sb_byte)
    mov x0, x22
    ldrb w1, [x19, x23]
    mov w9, #'}'
    mov w10, #']'
    cmp w1, #'{'
    csel w1, w9, w10, eq
    bl SYM(doc_sb_byte)
    add x23, x23, #2
    b 1b
13: mov x0, x22
    bl SYM(doc_sb_byte)
    add x21, x21, #2
    mov x0, x22
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x22
    mov x1, x21
    bl ds_sb_spaces
    b 8f

20: cmp w1, #'}'
    b.eq 21f
    cmp w1, #']'
    b.ne 22f
21: subs x21, x21, #2
    csel x21, x21, xzr, hs
    mov x0, x22
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x22
    mov x1, x21
    bl ds_sb_spaces
    mov x0, x22
    ldrb w1, [x19, x23]
    bl SYM(doc_sb_byte)
    b 8f

22: cmp w1, #','
    b.ne 23f
    mov x0, x22
    bl SYM(doc_sb_byte)
    mov x0, x22
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x22
    mov x1, x21
    bl ds_sb_spaces
    b 8f

23: cmp w1, #':'
    b.ne 24f
    mov x0, x22
    bl SYM(doc_sb_byte)
    mov x0, x22
    mov w1, #' '
    bl SYM(doc_sb_byte)
    b 8f

24: // Skip ASCII whitespace
    cmp w1, #' '
    b.eq 8f
    cmp w1, #9
    b.eq 8f
    cmp w1, #10
    b.eq 8f
    cmp w1, #13
    b.eq 8f
    mov x0, x22
    bl SYM(doc_sb_byte)
8:  add x23, x23, #1
    b 1b
99: ldr x25, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #80
    ret

// ============================================================================
// SECTION 2: Path derivation & workspace discovery with `--db` (`dbpath.rt`)
// ============================================================================

// ds_trim_slashes(x0=p, x1=n) -> x0=new_len (preserves leading "/" as 1)
ds_trim_slashes:
    cbz x1, 9f
    mov x2, x1
1:  cbz x2, 2f
    sub x3, x2, #1
    ldrb w4, [x0, x3]
    CMP_SEP w4
    b.ne 3f
    mov x2, x3
    b 1b
2:  mov x0, #1                      // all slashes -> "/"
    ret
3:  mov x0, x2
    ret
9:  mov x0, #0
    ret

// ds_is_beads_comp(x0=p, x1=n) -> 1 if ".beads" or "_beads", else 0
ds_is_beads_comp:
    cmp x1, #6
    b.ne 9f
    ldrb w9, [x0]
    cmp w9, #'.'
    b.eq 1f
    cmp w9, #'_'
    b.ne 9f
1:  add x0, x0, #1
    mov x1, #5
    ADDR x2, ds_s_beads_tail
    b ds_str_eq_c
9:  mov x0, #0
    ret

// ds_beads_dir_of(x0=p, x1=n) -> end_len of last .beads/_beads component, or 0 if none
ds_beads_dir_of:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0
    mov x20, x1
    mov x21, #0                     // comp_start
    mov x22, #0                     // pos
    mov x23, #0                     // found_end
1:  cmp x22, x20
    b.hs 5f
    ldrb w9, [x19, x22]
    CMP_SEP w9
    b.ne 2f
    add x0, x19, x21
    sub x1, x22, x21
    bl ds_is_beads_comp
    cbz x0, 11f
    mov x23, x22
11: add x21, x22, #1
2:  add x22, x22, #1
    b 1b
5:  add x0, x19, x21
    sub x1, x20, x21
    bl ds_is_beads_comp
    cbz x0, 6f
    mov x23, x20
6:  mov x0, x23
    ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_split_parent_file(x0=p, x1=n, x2=STR* parent_out, x3=STR* file_out) -> 1 ok, 0 invalid
// Matches dbpath.rt::split_parent_file.
ds_split_parent_file:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x21, x2
    mov x22, x3
    bl ds_trim_slashes
    mov x20, x0                     // trimmed len
    cbz x20, 9f
    // Find last '/'
    mov x9, x20
1:  cbz x9, 3f
    sub x10, x9, #1
    ldrb w11, [x19, x10]
    CMP_SEP w11
    b.eq 2f
    mov x9, x10
    b 1b
2:  // Slash at x10; file = [x10+1 .. x20]
    add x11, x10, #1
    sub x12, x20, x11               // file_n
    add x13, x19, x11               // file_p
    // Trim trailing slashes from parent [0..x10]
    mov x0, x19
    mov x1, x10
    cbz x10, 21f
    bl ds_trim_slashes
    b 22f
21: mov x0, #1                      // root "/"
22: stp x19, x0, [x21]
    stp x13, x12, [x22]
    b 4f
3:  // No slash: parent = "", file = [0..x20]
    stp xzr, xzr, [x21]
    stp x19, x20, [x22]
4:  ldp x9, x10, [x22]
    cbz x10, 9f
    cmp x10, #1
    b.ne 5f
    ldrb w11, [x9]
    cmp w11, #'.'
    b.eq 9f
5:  cmp x10, #2
    b.ne 8f
    ldrb w11, [x9]
    cmp w11, #'.'
    b.ne 8f
    ldrb w11, [x9, #1]
    cmp w11, #'.'
    b.eq 9f
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_walk_beads_dir(x0=STR* out) -> 1 if found, 0 if not
ds_walk_beads_dir:
    stp x29, x30, [sp, #-96]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] cur STR, [sp, #48..63] cand STR
    mov x19, x0
    stp xzr, xzr, [x19]
    add x0, sp, #32
    bl ds_cwd_get
    cbnz x0, 9f
1:  ldp x0, x1, [sp, #32]
    ADDR x2, ds_s_dot_beads
    mov x3, #6
    add x4, sp, #48
    bl SYM(path_join)
    cbz x0, 9f
    ldr x0, [sp, #48]
    bl ds_stat_is_dir
    cbnz x0, 8f
    // Move cur to parent
    ldp x9, x10, [sp, #32]
    cmp x10, #1
    b.ls 9f
2:  sub x10, x10, #1
    ldrb w11, [x9, x10]
    CMP_SEP w11
    b.ne 2b
    cmp x10, #0
    cinc x10, x10, eq
    str x10, [sp, #40]
    b 1b
8:  ldp x9, x10, [sp, #48]
    stp x9, x10, [x19]
    mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #96
    ret

// ds_check_basename_beads(x0=const STR* path) -> 1 if basename is ".beads" or "_beads", else 0
ds_check_basename_beads:
    ldp x9, x10, [x0]
    cmp x10, #7
    b.lo 9f
    add x9, x9, x10
    ldurb w11, [x9, #-7]
    CMP_SEP w11
    b.ne 9f
    sub x0, x9, #6
    mov x1, #6
    b ds_is_beads_comp
9:  mov x0, #0
    ret

RODATA
TEXT_LIT ds_s_beads_dir, "BEADS_DIR"
TEXT

// ds_beside(x0, x1 = a folder, perhaps empty, x2, x3 = a name with a NUL behind it, x21 = DOC_WS *): DWS_JL_P is that name in this folder. 1, or 0 if it can't be
ds_beside:
    cbz x1, 1f
    add x4, x21, #DWS_JL_P
    b SYM(path_join)
1:  stp x2, x3, [x21, #DWS_JL_P]
    mov x0, #1
    ret

// FN(doc_discover_beads_with_db)(x0=const char* cli_db_or_0, x1=uint64_t report_err, x2=DOC_WS* out)
// Returns:
//   -2        OK (check out->DWS_FOUND: 0 or 1; if cli_db!=0 & found, DWS_DB/JL/IS_STD filled)
//   NOT_MINE  unported edge case
//   0..255    error emitted via errors.S; return this exit status
FN(doc_discover_beads_with_db)
    sub sp, sp, #272
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..79] cwd STR, [sp, #80..95] derived STR, [sp, #96..111] cand STR
    // [sp, #112..127] parent STR, [sp, #128..143] file STR, [sp, #144..159] norm_db STR
    // [sp, #160..175] tmp STR, [sp, #176..199] SBUF, [sp, #200..215] msg STR
    // [sp, #216..231] canon_par STR
    mov x19, x0                     // cli_db_or_0
    mov x20, x1                     // report_err
    mov x21, x2                     // DOC_WS *out

    // Zero DOC_WS
    stp xzr, xzr, [x21, #0]
    stp xzr, xzr, [x21, #16]
    stp xzr, xzr, [x21, #32]
    stp xzr, xzr, [x21, #48]

    cbnz x19, 20f

    // ---- No --db: check BEADS_DIR else walk up ----
    ADDR x0, ds_env_beads_dir
    bl SYM(env_find)
    cbz x0, 5f
    mov x22, x0
    bl ds_c_len
    mov x1, x0
    mov x0, x22
    add x2, sp, #80
    bl ds_trim_ascii
    ldp x9, x10, [sp, #80]
    cbz x10, 5f
    // NUL-terminated copy
    add x0, sp, #176
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #176
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #176
    add x1, sp, #80
    bl ds_sb_to_str
    ldr x0, [sp, #80]
    bl ds_stat_is_dir
    cbz x0, 80f                     // BEADS_DIR set & not dir -> found=0 (prefix already caught if needed)
    ldr x0, [sp, #80]
    add x1, x21, #DWS_BD_P
    bl SYM(file_canon_dir)
    cbnz x0, 97f
    mov x9, #1
    str x9, [x21, #DWS_FOUND]
    str x9, [x21, #DWS_IS_STD]
    mov x19, #1                     // br's error names the variable, too
    b 51f

5:  add x0, x21, #DWS_BD_P
    bl ds_walk_beads_dir
    str x0, [x21, #DWS_FOUND]
    mov x9, #1
    str x9, [x21, #DWS_IS_STD]
    cbz x0, 80f
51: add x0, x21, #DWS_BD_P          // where its redirect leads
    add x1, sp, #80
    bl SYM(redirects_follow)
    cbnz x0, 52f
    ldp x9, x10, [sp, #80]
    stp x9, x10, [x21, #DWS_BD_P]
    b 80f
52: cmp x0, #7
    b.ne 97f
    cbz x20, 97f
    cbz x19, 53f
    ADDR x9, ds_s_beads_dir
    mov x10, #ds_s_beads_dir_len
    stp x9, x10, [sp, #96]
    add x0, sp, #96
    add x1, sp, #80
    bl SYM(setup_who_error)
    b 99f
53: ldp x0, x1, [sp, #80]
    bl SYM(error_config)
    b 99f

20: // ---- Explicit --db PATH ----
    mov x0, x19
    bl ds_c_len
    mov x22, x0                     // raw_len
    cbz x22, 97f
    add x0, sp, #64
    bl ds_cwd_get
    cbnz x0, 97f

    mov x0, x19
    mov x1, x22
    bl ds_beads_dir_of
    mov x23, x0                     // derived_len
    cbz x23, 30f

    // Derived .beads/_beads prefix from raw_db: raw_db[0..x23]
    add x0, sp, #176
    add x1, x23, #16
    bl SYM(doc_sb_init)
    add x0, sp, #176
    mov x1, x19
    mov x2, x23
    bl SYM(doc_sb_put)
    add x0, sp, #176
    add x1, sp, #80                 // derived STR (NUL-term)
    bl ds_sb_to_str

    // cand = derived if abs else cwd/derived
    ldrb w9, [x19]
    CMP_ABS x19, w9
    b.ne 21f
    ldp x9, x10, [sp, #80]
    stp x9, x10, [sp, #96]
    b 22f
21: ldp x0, x1, [sp, #64]
    ldp x2, x3, [sp, #80]
    add x4, sp, #96
    bl SYM(path_join)
    cbz x0, 97f

22: // Check cand is_dir
    ldr x0, [sp, #96]
    bl ds_stat_is_dir
    cbnz x0, 24f
    // Missing or not a dir!
    cbz x20, 97f
    // Check not _beads (for _beads, br has a slightly different error; return NOT_MINE if _beads)
    ldp x0, x1, [sp, #80]
    add x2, sp, #112
    add x3, sp, #128
    bl ds_split_parent_file
    cbz x0, 23f
    ldp x0, x1, [sp, #128]
    ADDR x2, ds_s_under_beads
    bl ds_str_eq_c
    cbnz x0, 97f
23: // Emit CONFIG_ERROR: "database override '<raw_db>' not found or not a .beads directory: <derived>"
    add x0, sp, #176
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #176
    ADDR x1, ds_s_db_ov_err1
    bl SYM(doc_sb_put_c)
    add x0, sp, #176
    mov x1, x19
    mov x2, x22
    bl SYM(doc_sb_put)
    add x0, sp, #176
    ADDR x1, ds_s_db_ov_err2
    bl SYM(doc_sb_put_c)
    add x0, sp, #176
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #176
    add x1, sp, #200
    bl ds_sb_to_str
    ldp x0, x1, [sp, #200]
    bl SYM(error_config)
    b 99f

24: // Refuse if cand/redirect exists
    ldp x0, x1, [sp, #96]
    ADDR x2, ds_s_redirect
    mov x3, #8
    add x4, sp, #160
    bl SYM(path_join)
    cbz x0, 97f
    ldr x0, [sp, #160]
    bl ds_stat_exists
    cbnz x0, 97f

    // Canonicalize cand -> out->DWS_BD_P/N
    ldr x0, [sp, #96]
    add x1, x21, #DWS_BD_P
    bl SYM(file_canon_dir)
    cbnz x0, 97f
    add x0, x21, #DWS_BD_P
    bl ds_check_basename_beads
    cbz x0, 97f
    mov x9, #1
    str x9, [x21, #DWS_FOUND]
    b 40f

30: // No .beads/_beads in raw_db: refuse if BD_DB/BD_DATABASE/BEADS_DB env set
    ADDR x0, ds_env_bd_db
    bl SYM(env_find)
    cbz x0, 31f
    ldrb w9, [x0]
    cbnz w9, 97f
31: ADDR x0, ds_env_bd_database
    bl SYM(env_find)
    cbz x0, 32f
    ldrb w9, [x0]
    cbnz w9, 97f
32: ADDR x0, ds_env_beads_db
    bl SYM(env_find)
    cbz x0, 33f
    ldrb w9, [x0]
    cbnz w9, 97f
33: // Check BEADS_DIR else walk_beads_dir
    ADDR x0, ds_env_beads_dir
    bl SYM(env_find)
    cbz x0, 35f
    mov x24, x0
    bl ds_c_len
    mov x1, x0
    mov x0, x24
    add x2, sp, #80
    bl ds_trim_ascii
    ldp x9, x10, [sp, #80]
    cbz x10, 35f
    add x0, sp, #176
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #176
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #176
    add x1, sp, #80
    bl ds_sb_to_str
    ldr x0, [sp, #80]
    bl ds_stat_is_dir
    cbz x0, 97f
    ldr x0, [sp, #80]
    add x1, x21, #DWS_BD_P
    bl SYM(file_canon_dir)
    cbnz x0, 97f
    mov x9, #1
    str x9, [x21, #DWS_FOUND]
    b 40f
35: add x0, x21, #DWS_BD_P
    bl ds_walk_beads_dir
    str x0, [x21, #DWS_FOUND]
    cbz x0, 80f                     // No workspace found

40: // ---- The database and the file beside it, as `br` makes the path whole (normalize_db_override_path, resolve_jsonl_path) ----
    mov x0, x19
    add x1, sp, #144
    bl SYM(path_real)
    tbnz x0, #63, 97f
    cbz x0, 43f                     // it is there: whole, and its links are followed
    mov x0, x19
    mov x1, x22
    add x2, sp, #112                // parent
    add x3, sp, #128                // file
    bl ds_split_parent_file
    cbz x0, 97f
    ldp x9, x10, [sp, #112]
    cbz x10, 42f                    // a bare name stays as it is typed
    add x0, sp, #176
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #176
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_put)
    add x0, sp, #176
    add x1, sp, #160
    bl ds_sb_to_str
    ldr x0, [sp, #160]
    add x1, sp, #216                // canon_par
    bl SYM(path_real)
    tbnz x0, #63, 97f
    cbnz x0, 42f                    // and so does one whose folder isn't there
    ldp x0, x1, [sp, #216]
    ldp x2, x3, [sp, #128]
    add x4, sp, #144
    bl SYM(path_join)
    cbz x0, 97f
    b 43f
42: stp x19, x22, [sp, #144]

43: ldp x0, x1, [sp, #144]
    stp x0, x1, [x21, #DWS_DB_P]
    add x2, sp, #112                // parent
    add x3, sp, #128                // file
    bl ds_split_parent_file
    cbz x0, 97f
    ldp x0, x1, [sp, #112]
    ldp x2, x3, [x21, #DWS_BD_P]
    bl ds_str_eq
    cbz x0, 44f
    ldp x0, x1, [sp, #128]
    ADDR x2, ds_s_beads_db
    bl ds_str_eq_c
44: str x0, [x21, #DWS_IS_STD]      // beads.db in the tracker's own folder
    ldp x0, x1, [sp, #112]
    ADDR x2, ds_s_beads_jsonl       // beads.jsonl, where only that is there
    mov x3, #11
    bl ds_beside
    cbz x0, 97f
    ldr x0, [x21, #DWS_JL_P]
    bl ds_stat_is_file
    mov x23, x0
    ldp x9, x10, [x21, #DWS_JL_P]
    stp x9, x10, [sp, #160]
    ldp x0, x1, [sp, #112]
    ADDR x2, ds_s_issues_jsonl
    mov x3, #12
    bl ds_beside
    cbz x0, 97f
    cbz x23, 80f
    ldr x0, [x21, #DWS_JL_P]
    bl ds_stat_is_file
    cbnz x0, 80f
    ldp x9, x10, [sp, #160]
    stp x9, x10, [x21, #DWS_JL_P]

80: mov x0, #-2
    b 99f
97: mov x0, #NOT_MINE
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #272
    ret
END(doc_discover_beads_with_db)

// ============================================================================
// SECTION 3: Shared prefix checks (BEADS_DIR, --git-runtime-files, --selftest, --bundle)
// ============================================================================

// FN(doc_check_prefix_flags)(x0=const LINE* line, x1=uint64_t has_subcommand)
// Returns: -2 (continue), NOT_MINE (-1), or exit status 0..255 after emitting error.
FN(doc_check_prefix_flags)
    sub sp, sp, #(368 + STAT_STRUCT)
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] tmp1 STR, [sp, #96..111] tmp2 STR, [sp, #112..127] tmp3 STR
    // [sp, #128..151] SBUF, [sp, #152..167] msg STR, [sp, #168..183] os_err STR
    // [sp, #184..247] DOC_WS (64B), [sp, #248..279] rand/hex buf (32B)
    // [sp, #368..] stat
    mov x19, x0                     // line
    mov x20, x1                     // has_subcommand

    mov x0, x19
    mov w1, #OPT_DB
    bl SYM(line_value)
    mov x21, x0                     // cli_db_or_0

    // 1. If cli_db == 0, check BEADS_DIR env var
    cbnz x21, 10f
    ADDR x0, ds_env_beads_dir
    bl SYM(env_find)
    cbz x0, 10f
    mov x22, x0
    bl ds_c_len
    mov x1, x0
    mov x0, x22
    add x2, sp, #80
    bl ds_trim_ascii
    ldp x9, x10, [sp, #80]
    cbz x10, 10f
    add x0, sp, #128
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #80
    bl ds_sb_to_str
    ldr x0, [sp, #80]
    bl ds_stat_is_dir
    cbz x0, 2f
    // Exists & dir: must resolve to .beads or _beads
    ldr x0, [sp, #80]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, 97f
    add x0, sp, #96
    bl ds_check_basename_beads
    cbz x0, 97f
    b 10f
2:  add x0, sp, #128
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, ds_s_beads_dir_err
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #152
    bl ds_sb_to_str
    ldp x0, x1, [sp, #152]
    bl SYM(error_config)
    b 99f

10: // 2. Read prefix flags
    mov x0, x19
    mov w1, #OPT_GIT_RUNTIME_FILES
    bl SYM(line_flag)
    mov x22, x0                     // git_rf
    mov x0, x19
    mov w1, #OPT_SELFTEST
    bl SYM(line_flag)
    mov x23, x0                     // selftest
    mov x0, x19
    mov w1, #OPT_BUNDLE
    bl SYM(line_value)
    mov x24, x0                     // bundle_or_0
    mov x0, x19
    mov w1, #OPT_REPAIR_INDEXES
    bl SYM(line_flag)
    mov x25, x0                     // repair_indexes
    mov x0, x19
    mov w1, #OPT_ROBOT_TRIAGE
    bl SYM(line_flag)
    mov x26, x0                     // robot_triage

    // 3. --git-runtime-files conflict check
    cbz x22, 20f
    orr x9, x20, x23
    orr x9, x9, x24
    orr x9, x9, x25
    orr x9, x9, x26
    cbz x9, 20f
    ADDR x0, ds_s_fld_git_rf
    ADDR x1, ds_s_git_rf_conflict
    mov x2, #ds_s_git_rf_conflict_len
    bl SYM(error_validation)
    b 99f

20: // 4. --selftest check
    cbz x23, 40f
    mov x0, x19
    mov w1, #OPT_SELFTEST_DIR
    bl SYM(line_value)
    cbnz x0, 21f
    ADDR x0, ds_env_tmpdir
    bl SYM(env_find)
    cbz x0, 201f
    ldrb w9, [x0]
    cbnz w9, 21f
201:
    ADDR x0, ds_s_slash_tmp
21: mov x25, x0                     // base cstr
    bl ds_c_len
    mov x26, x0                     // base_len
    ldrb w9, [x25]
    CMP_ABS x25, w9
    b.ne 22f
    stp x25, x26, [sp, #80]         // dir = base (already abs)
    b 23f
22: add x0, sp, #96
    bl ds_cwd_get
    cbnz x0, 97f
    ldp x0, x1, [sp, #96]
    mov x2, x25
    mov x3, x26
    add x4, sp, #80
    bl SYM(path_join)
    cbz x0, 97f

23: // Stat base dir to determine if mkdir is guaranteed to fail WITHOUT touching disk
    ldr x0, [sp, #80]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, 25f               // err_no = x0 (e.g. -ENOENT, -ENOTDIR, -EACCES)
    add x9, sp, #368
    DS_LOAD_MODE w10, x9
    and w11, w10, #S_IFMT
    cmp w11, #S_IFDIR
    b.eq 24f
    mov x0, #-E_NOTDIR_VAL
    b 25f
24: tst w10, #0200
    b.ne 97f                        // writable dir -> br would run selftest -> NOT_MINE
    bl SYM(sys_geteuid)
    cbz x0, 97f                     // root can write mode 555 -> NOT_MINE
    mov x0, #-E_ACCES_VAL

25: // Emit selftest validation error with synthetic dir/br-selftest-<6hex>
    add x1, sp, #168
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    // Generate 6 hex chars from sys_random (fallback clock)
    add x0, sp, #248
    mov x1, #4
    bl SYM(sys_random)
    ADDR x10, ds_hex_chars
    add x11, sp, #260
    mov x12, #0
26: cmp x12, #3
    b.hs 27f
    add x13, sp, #248
    ldrb w14, [x13, x12]
    lsr w15, w14, #4
    ldrb w15, [x10, x15]
    strb w15, [x11], #1
    and w15, w14, #15
    ldrb w15, [x10, x15]
    strb w15, [x11], #1
    add x12, x12, #1
    b 26b
27: // Build name "br-selftest-" + 6 hex
    add x0, sp, #128
    mov x1, #32
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, ds_s_selftest_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    add x1, sp, #260
    mov x2, #6
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #96
    bl ds_sb_to_str
    // Join dir + name
    ldp x0, x1, [sp, #80]
    ldp x2, x3, [sp, #96]
    add x4, sp, #112
    bl SYM(path_join)
    cbz x0, 97f
    // err_debug_quote(cand)
    ldp x0, x1, [sp, #112]
    add x2, sp, #96
    bl SYM(err_debug_quote)
    // Reason: "cannot create a throwaway workspace: <os_err> at path <quoted>"
    add x0, sp, #128
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, ds_s_selftest_err1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    ADDR x1, ds_s_selftest_err2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #96]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #152
    bl ds_sb_to_str
    ADDR x0, ds_s_fld_selftest
    ldp x1, x2, [sp, #152]
    bl SYM(error_validation)
    b 99f

40: // 5. --bundle check
    cbz x24, 80f
    mov x0, x21
    mov x1, #1
    add x2, sp, #184
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f                        // emitted db config error
    ldr x9, [sp, #(184 + DWS_FOUND)]
    cbnz x9, 42f
    // No workspace -> error_not_initialized (if cli_db == 0; else NOT_MINE)
    cbnz x21, 97f
    bl SYM(error_not_initialized)
    b 99f

42: // Workspace exists; check if bundle path fails creation (exists or missing/non-dir parent)
    mov x0, x24
    add x1, sp, #368
    bl ds_lstat
    tbz x0, #63, 44f                // exists -> EEXIST!
    cmn x0, #E_NOENT
    b.ne 46f                        // other lstat error
    // Does not exist: check parent directory if bundle contains '/'
    mov x0, x24
    bl ds_c_len
    mov x25, x0
    mov x0, x24
    mov x1, x25
    add x2, sp, #80                 // parent
    add x3, sp, #96                 // file
    bl ds_split_parent_file
    cbz x0, 97f
    ldp x9, x10, [sp, #80]
    cbz x10, 97f                    // no parent (current dir) -> creatable -> NOT_MINE
    add x0, sp, #128
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ldp x1, x2, [sp, #80]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #80
    bl ds_sb_to_str
    ldr x0, [sp, #80]
    add x1, sp, #368
    bl SYM(sys_stat)
    tbnz x0, #63, 46f               // parent stat failed
    add x9, sp, #368
    DS_LOAD_MODE w10, x9
    and w10, w10, #S_IFMT
    cmp w10, #S_IFDIR
    b.eq 97f                        // parent is dir -> creatable -> NOT_MINE
    mov x0, #-E_NOTDIR_VAL
    b 46f
44: mov x0, #-E_EXIST_VAL
46: add x1, sp, #168
    bl SYM(error_os)
    cmn x0, #1
    b.eq 97f
    add x0, sp, #128
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #128
    ADDR x1, ds_s_bundle_err1
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    mov x1, x24
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ADDR x1, ds_s_bundle_err2
    bl SYM(doc_sb_put_c)
    add x0, sp, #128
    ldp x1, x2, [sp, #168]
    bl SYM(doc_sb_put)
    add x0, sp, #128
    add x1, sp, #152
    bl ds_sb_to_str
    ADDR x0, ds_s_fld_bundle
    ldp x1, x2, [sp, #152]
    bl SYM(error_validation)
    b 99f

80: mov x0, #-2
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #(368 + STAT_STRUCT)
    ret
END(doc_check_prefix_flags)

// ============================================================================
// SECTION 4: `doctor robot-docs` & `doctor capabilities`
// ============================================================================

// ds_local_fmt_is_json(x0=const LINE* line) -> 1 if local `--format` is "json" or "toon", else 0
ds_local_fmt_is_json:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    str x19, [sp, #16]
    mov w1, #OPT_FORMAT
    bl SYM(line_value)
    cbz x0, 9f
    mov x19, x0
    ADDR x1, ds_s_json
    bl SYM(c_equal)
    cbnz x0, 8f
    mov x0, x19
    ADDR x1, ds_s_toon
    bl SYM(c_equal)
    cbnz x0, 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// FN(doc_run_robot_docs)(x0=const LINE* line) -> 0
FN(doc_run_robot_docs)
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    bl ds_local_fmt_is_json
    mov x19, x0                     // is_json
    mov x0, #DS_PG_HANDBOOK
    bl ds_page
    mov x20, x0                     // body_p
    mov x21, x1                     // body_n
    cbnz x19, 10f
    bl SYM(out_bytes)
    mov x0, #0
    b 99f
10: // Count newlines in handbook
    mov x22, #0
    mov x9, x20
    mov x10, x21
1:  cbz x10, 2f
    ldrb w11, [x9], #1
    cmp w11, #10
    cinc x22, x22, eq
    sub x10, x10, #1
    b 1b
2:  ADDR x0, ds_s_rdocs_j1
    mov x1, #ds_s_rdocs_j1_len
    bl SYM(out_bytes)
    mov x0, x22
    bl SYM(out_u64)
    ADDR x0, ds_s_rdocs_j2
    mov x1, #ds_s_rdocs_j2_len
    bl SYM(out_bytes)
    mov x0, x20
    mov x1, x21
    bl SYM(out_quoted)
    ADDR x0, ds_s_rdocs_j3
    mov x1, #ds_s_rdocs_j3_len
    bl SYM(out_bytes)
    mov x0, #0
99: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret
END(doc_run_robot_docs)

// ds_sb_pretty_str_arr(x0=SBUF*, x1=const STR* arr, x2=cnt, x3=item_ind_cstr, x4=close_ind_cstr)
ds_sb_pretty_str_arr:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sb
    mov x20, x1                     // arr
    mov x21, x2                     // cnt
    mov x22, x3                     // item_ind
    mov x23, x4                     // close_ind
    cbnz x21, 1f
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 99f
1:  ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x24, #0
2:  cmp x24, x21
    b.hs 5f
    cbz x24, 3f
    mov x0, x19
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
3:  mov x0, x19
    mov x1, x22
    bl SYM(doc_sb_put_c)
    mov x0, x19
    add x9, x20, x24, lsl #4
    ldp x1, x2, [x9]
    bl SYM(doc_sb_jstr)
    add x24, x24, #1
    b 2b
5:  mov x0, x19
    mov w1, #10
    bl SYM(doc_sb_byte)
    mov x0, x19
    mov x1, x23
    bl SYM(doc_sb_put_c)
    mov x0, x19
    mov w1, #']'
    bl SYM(doc_sb_byte)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_any_ci_contains(x0=const STR* arr, x1=cnt, x2=ndl_p, x3=ndl_n) -> 1 or 0
ds_any_ci_contains:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x20, 9f
    ldp x0, x1, [x19]
    mov x2, x21
    mov x3, x22
    bl ds_ci_contains
    cbnz x0, 8f
    add x19, x19, #16
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_fixer_matches(x0=const DS_FIXER*, x1=ndl_p, x2=ndl_n) -> 1 or 0
ds_fixer_matches:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    str x21, [sp, #32]
    cbz x2, 8f
    mov x19, x0
    mov x20, x1
    mov x21, x2
    ldp x0, x1, [x19, #DF_ID_P]
    mov x2, x20
    mov x3, x21
    bl ds_ci_contains
    cbnz x0, 8f
    ldp x0, x1, [x19, #DF_ADDR_P]
    mov x2, x20
    mov x3, x21
    bl ds_any_ci_contains
    cbnz x0, 8f
    ldp x0, x1, [x19, #DF_FILT_P]
    mov x2, x20
    mov x3, x21
    bl ds_any_ci_contains
    b 9f
8:  mov x0, #1
9:  ldr x21, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_sb_pretty_findings(x0=SBUF*, x1=const DS_FIND** ptr_arr, x2=cnt)
// (or pass x3=1 if x1 is flat DS_FIND* array instead of pointer array)
ds_sb_pretty_findings:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // sb
    mov x20, x1                     // arr
    mov x21, x2                     // cnt
    mov x22, x3                     // is_flat
    cbnz x21, 1f
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 99f
1:  ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x23, #0
2:  cmp x23, x21
    b.hs 5f
    cbz x23, 3f
    mov x0, x19
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
3:  cbz x22, 31f
    mov x9, #DFN_SIZE
    mul x9, x23, x9
    add x24, x20, x9
    b 32f
31: ldr x24, [x20, x23, lsl #3]
32: mov x0, x19
    ADDR x1, ds_s_pf_1
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, ds_s_pf_2
    bl SYM(doc_sb_put_c)
    mov x0, x19
    ldp x1, x2, [x24, #DFN_FID_P]
    bl SYM(doc_sb_jstr)
    mov x0, x19
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 2b
5:  mov x0, x19
    ADDR x1, ds_s_arr_close2
    bl SYM(doc_sb_put_c)
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_run_capabilities)(x0=const LINE* line) -> 0
FN(doc_run_capabilities)
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..95] needle STR, [sp, #96..119] kept_fix DVEC (DS_FIXER*)
    // [sp, #120..143] kept_det DVEC (DS_DET*), [sp, #144..167] kept_fnd DVEC (DS_FIND*)
    // [sp, #168..191] SBUF, [sp, #192..207] tmp STR
    mov x19, x0                     // line
    bl ds_local_fmt_is_json
    mov x20, x0                     // is_json

    // Build lowered trimmed needle from --command
    stp xzr, xzr, [sp, #80]
    mov x0, x19
    mov w1, #OPT_COMMAND
    bl SYM(line_value)
    cbz x0, 2f
    mov x21, x0
    bl ds_c_len
    mov x1, x0
    mov x0, x21
    add x2, sp, #192
    bl ds_trim_ascii
    ldp x0, x1, [sp, #192]
    cbz x1, 2f
    add x2, sp, #80
    bl ds_lower_copy

2:  // Zero DVECs
    stp xzr, xzr, [sp, #96]
    str xzr, [sp, #112]
    stp xzr, xzr, [sp, #120]
    str xzr, [sp, #136]
    stp xzr, xzr, [sp, #144]
    str xzr, [sp, #160]

    // Filter fixers
    add x0, sp, #208
    bl ds_load_fixers
    mov x21, x0
    ldr x22, [sp, #208]
3:  cbz x22, 4f
    mov x0, x21
    ldp x1, x2, [sp, #80]
    bl ds_fixer_matches
    cbz x0, 31f
    add x0, sp, #96
    mov x1, #8
    bl ds_vec_grow
    str x21, [x0]
31: add x21, x21, #DF_SIZE
    sub x22, x22, #1
    b 3b

4:  // Filter detectors
    add x0, sp, #208
    bl ds_load_detectors
    mov x21, x0
    ldr x22, [sp, #208]
5:  cbz x22, 6f
    ldp x2, x3, [sp, #80]
    cbz x3, 51f
    ldp x0, x1, [x21, #DD_ID_P]
    bl ds_ci_contains
    cbz x0, 52f
51: add x0, sp, #120
    mov x1, #8
    bl ds_vec_grow
    str x21, [x0]
52: add x21, x21, #DD_SIZE
    sub x22, x22, #1
    b 5b

6:  cbnz x20, 20f
    // ---- Text output ----
    add x0, sp, #168
    mov x1, #2048
    bl SYM(doc_sb_init)
    mov x0, #DS_PG_DCAP_TEXT
    bl ds_page
    mov x2, x1
    mov x1, x0
    add x0, sp, #168
    bl SYM(doc_sb_put)
    add x0, sp, #168
    ADDR x1, ds_s_dcap_t1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(96 + DV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ds_s_dcap_t2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [sp, #(120 + DV_LEN)]
    bl SYM(doc_sb_u64)
    add x0, sp, #168
    ADDR x1, ds_s_dcap_t3
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #168]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

20: // ---- JSON output: filter findings too ----
    add x0, sp, #208
    bl ds_load_findings
    mov x21, x0
    ldr x22, [sp, #208]
21: cbz x22, 25f
    ldp x2, x3, [sp, #80]
    cbz x3, 22f
    ldp x0, x1, [x21, #DFN_CHK_P]
    bl ds_ci_contains
    cbnz x0, 22f
    ldp x0, x1, [x21, #DFN_FID_P]
    ldp x2, x3, [sp, #80]
    bl ds_ci_contains
    cbz x0, 23f
22: add x0, sp, #144
    mov x1, #8
    bl ds_vec_grow
    str x21, [x0]
23: add x21, x21, #DFN_SIZE
    sub x22, x22, #1
    b 21b

25: add x0, sp, #168
    mov x1, #32768
    bl SYM(doc_sb_init)
    mov x0, #DS_PG_DCAP_JHEAD
    bl ds_page
    sub x2, x1, #1                  // strip trailing \n
    mov x1, x0
    add x0, sp, #168
    bl SYM(doc_sb_put)

    // Pretty fixers
    ldp x21, x22, [sp, #96]         // ptr_arr, cnt
    cbnz x22, 26f
    add x0, sp, #168
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 30f
26: add x0, sp, #168
    ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x23, #0
27: cmp x23, x22
    b.hs 29f
    cbz x23, 28f
    add x0, sp, #168
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
28: ldr x24, [x21, x23, lsl #3]     // DS_FIXER*
    add x0, sp, #168
    ADDR x1, ds_s_fx_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DF_ID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ds_s_fx_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DF_SUB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ds_s_fx_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [x24, #DF_AUTO]
    bl ds_sb_bool
    add x0, sp, #168
    ADDR x1, ds_s_fx_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [x24, #DF_MUT]
    bl ds_sb_bool
    add x0, sp, #168
    ADDR x1, ds_s_fx_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DF_ADDR_P]
    ADDR x3, ds_s_sp8
    ADDR x4, ds_s_sp6
    bl ds_sb_pretty_str_arr
    add x0, sp, #168
    ADDR x1, ds_s_fx_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DF_FILT_P]
    ADDR x3, ds_s_sp8
    ADDR x4, ds_s_sp6
    bl ds_sb_pretty_str_arr
    add x0, sp, #168
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 27b
29: add x0, sp, #168
    ADDR x1, ds_s_arr_close2
    bl SYM(doc_sb_put_c)

30: // Detectors
    add x0, sp, #168
    ADDR x1, ds_s_dcap_jdet
    bl SYM(doc_sb_put_c)
    ldp x21, x22, [sp, #120]
    cbnz x22, 31f
    add x0, sp, #168
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 35f
31: add x0, sp, #168
    ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x23, #0
32: cmp x23, x22
    b.hs 34f
    cbz x23, 33f
    add x0, sp, #168
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
33: ldr x24, [x21, x23, lsl #3]     // DS_DET*
    add x0, sp, #168
    ADDR x1, ds_s_fx_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DD_ID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ds_s_fx_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DD_SUB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ds_s_det_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldp x1, x2, [x24, #DD_SEV_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #168
    ADDR x1, ds_s_det_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #168
    ldr x1, [x24, #DD_FAST]
    bl ds_sb_bool
    add x0, sp, #168
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 32b
34: add x0, sp, #168
    ADDR x1, ds_s_arr_close2
    bl SYM(doc_sb_put_c)

35: // ops_supported + finding_id_map
    mov x0, #DS_PG_DCAP_JOPS
    bl ds_page
    sub x2, x1, #1                  // strip trailing \n
    mov x1, x0
    add x0, sp, #168
    bl SYM(doc_sb_put)
    add x0, sp, #168
    ldp x1, x2, [sp, #144]
    mov x3, #0                      // ptr array
    bl ds_sb_pretty_findings
    add x0, sp, #168
    ADDR x1, ds_s_json_end
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [sp, #168]
    bl SYM(out_bytes)
    mov x0, #0

99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret
END(doc_run_capabilities)

// ============================================================================
// SECTION 5: `doctor explain` (`--list`, unknown suggestions, no-ws & in-ws)
// ============================================================================

// ds_find_finding(x0=p, x1=n) -> DS_FIND* or 0
ds_find_finding:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    bl ds_load_findings
    mov x21, x0
    ldr x22, [sp, #48]
1:  cbz x22, 9f
    ldp x0, x1, [x21, #DFN_FID_P]
    mov x2, x19
    mov x3, x20
    bl ds_str_eq
    cbnz x0, 8f
    ldp x0, x1, [x21, #DFN_CHK_P]
    mov x2, x19
    mov x3, x20
    bl ds_str_eq
    cbnz x0, 8f
    add x21, x21, #DFN_SIZE
    sub x22, x22, #1
    b 1b
8:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_find_detector(x0=chk_p, x1=chk_n) -> DS_DET* or 0
ds_find_detector:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x0, sp, #48
    bl ds_load_detectors
    mov x21, x0
    ldr x22, [sp, #48]
1:  cbz x22, 9f
    ldp x0, x1, [x21, #DD_ID_P]
    mov x2, x19
    mov x3, x20
    bl ds_str_eq
    cbnz x0, 8f
    add x21, x21, #DD_SIZE
    sub x22, x22, #1
    b 1b
8:  mov x0, x21
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_str_arr_has(x0=const STR* arr, x1=cnt, x2=p, x3=n) -> 1 or 0
ds_str_arr_has:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
1:  cbz x20, 9f
    ldp x0, x1, [x19]
    mov x2, x21
    mov x3, x22
    bl ds_str_eq
    cbnz x0, 8f
    add x19, x19, #16
    sub x20, x20, #1
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_fixer_only(x0=const DS_FIXER*) -> x0=p, x1=n (filters[0] if non-empty else id)
ds_fixer_only:
    ldp x9, x10, [x0, #DF_FILT_P]
    cbz x10, 1f
    ldp x0, x1, [x9]
    ret
1:  ldp x0, x1, [x0, #DF_ID_P]
    ret

// ds_explain_unknown(x0=trimmed_p, x1=trimmed_n) -> exit status 4
ds_explain_unknown:
    sub sp, sp, #240
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] low STR, [sp, #112..135] tokens DVEC (STR), [sp, #136..159] scored DVEC (SCORE_ITEM)
    // [sp, #160..183] SBUF, [sp, #184..199] reason STR, [sp, #200..215] cand_a STR, [sp, #216..231] cand_b STR
    mov x19, x0                     // query_p
    mov x20, x1                     // query_n
    add x2, sp, #96
    bl ds_lower_copy

    stp xzr, xzr, [sp, #112]
    str xzr, [sp, #128]
    stp xzr, xzr, [sp, #136]
    str xzr, [sp, #152]

    // Split lowered query on '-', '_', '.', ' ' into tokens len >= 3 && != "fm"
    ldp x21, x22, [sp, #96]
    add x22, x21, x22               // end
    mov x23, x21                    // cur
1:  cmp x23, x22
    b.hs 5f
    mov x24, x23                    // seg_start
2:  cmp x23, x22
    b.hs 3f
    ldrb w9, [x23]
    cmp w9, #'-'
    b.eq 3f
    cmp w9, #'_'
    b.eq 3f
    cmp w9, #'.'
    b.eq 3f
    cmp w9, #' '
    b.eq 3f
    add x23, x23, #1
    b 2b
3:  sub x25, x23, x24
    cmp x25, #3
    b.lo 4f
    add x0, sp, #112
    mov x1, #16
    bl ds_vec_grow
    stp x24, x25, [x0]
4:  cmp x23, x22
    b.hs 5f
    add x23, x23, #1
    b 1b

5:  // Score every finding_id and check_name in findings
    add x0, sp, #232
    bl ds_load_findings
    mov x21, x0
    ldr x22, [sp, #232]
6:  cbz x22, 15f
    // Two candidates per finding: [DFN_FID_P], then [DFN_CHK_P]
    mov x27, #0
7:  cmp x27, #2
    b.hs 14f
    cbnz x27, 71f
    ldp x23, x24, [x21, #DFN_FID_P]
    b 72f
71: ldp x23, x24, [x21, #DFN_CHK_P]
72: // Count matching tokens
    mov x25, #0                     // score
    ldp x26, x28, [sp, #112]        // tok_arr, tok_cnt
8:  cbz x28, 10f
    mov x0, x23
    mov x1, x24
    ldp x2, x3, [x26]
    bl ds_ci_contains
    cbz x0, 9f
    add x25, x25, #1
9:  add x26, x26, #16
    sub x28, x28, #1
    b 8b
10: cbz x25, 13f
    add x0, sp, #136
    mov x1, #SC_SIZE
    bl ds_vec_grow
    str x25, [x0, #SC_SCORE]
    stp x23, x24, [x0, #SC_P]
13: add x27, x27, #1
    b 7b
14: add x21, x21, #DFN_SIZE
    sub x22, x22, #1
    b 6b

15: // Insertion sort scored descending by score, ascending by cand (k_compare)
    ldp x21, x22, [sp, #136]        // arr, cnt
    mov x23, #1                     // i
16: cmp x23, x22
    b.hs 20f
    mov x24, x23                    // j
17: cbz x24, 19f
    sub x25, x24, #1                // prev
    mov x9, #SC_SIZE
    mul x26, x25, x9
    add x26, x21, x26               // &arr[prev]
    mul x27, x24, x9
    add x27, x21, x27               // &arr[j]
    ldr x9, [x26, #SC_SCORE]        // sa
    ldr x10, [x27, #SC_SCORE]       // sb
    cmp x10, x9
    b.hi 18f                        // sb > sa -> swap
    b.lo 19f
    add x0, x27, #SC_P
    add x1, x26, #SC_P
    bl SYM(k_compare)
    tbz x0, #63, 19f                // cb >= ca -> no swap
18: // Swap 32 bytes
    ldp x9, x10, [x26, #0]
    ldp x11, x12, [x27, #0]
    stp x11, x12, [x26, #0]
    stp x9, x10, [x27, #0]
    ldp x9, x10, [x26, #16]
    ldp x11, x12, [x27, #16]
    stp x11, x12, [x26, #16]
    stp x9, x10, [x27, #16]
    mov x24, x25
    b 17b
19: add x23, x23, #1
    b 16b

20: // Build reason string
    add x0, sp, #160
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #160
    ADDR x1, ds_s_exp_unk1
    bl SYM(doc_sb_put_c)
    add x0, sp, #160
    mov x1, x19
    mov x2, x20
    bl SYM(doc_sb_put)
    add x0, sp, #160
    ADDR x1, ds_s_exp_unk2
    bl SYM(doc_sb_put_c)

    ldp x21, x22, [sp, #136]
    cbnz x22, 22f
    add x0, sp, #160
    ADDR x1, ds_s_exp_unk_list
    bl SYM(doc_sb_put_c)
    b 30f

22: add x0, sp, #160
    ADDR x1, ds_s_exp_unk_near
    bl SYM(doc_sb_put_c)
    mov x23, #0                     // idx
    mov x24, #0                     // emitted count (max 5)
    mov x25, #0                     // prev_p
    mov x26, #0                     // prev_n
23: cmp x23, x22
    b.hs 30f
    cmp x24, #5
    b.hs 30f
    mov x9, #SC_SIZE
    mul x9, x23, x9
    add x27, x21, x9
    ldp x0, x1, [x27, #SC_P]
    cbz x25, 24f
    mov x2, x25
    mov x3, x26
    bl ds_str_eq
    cbnz x0, 26f                    // dup
24: cbz x24, 25f
    add x0, sp, #160
    ADDR x1, ds_s_comma_sp
    bl SYM(doc_sb_put_c)
25: add x0, sp, #160
    ldp x1, x2, [x27, #SC_P]
    bl SYM(doc_sb_put)
    ldp x25, x26, [x27, #SC_P]
    add x24, x24, #1
26: add x23, x23, #1
    b 23b

30: add x0, sp, #160
    add x1, sp, #184
    bl ds_sb_to_str
    ADDR x0, ds_s_fld_finding_id
    ldp x1, x2, [sp, #184]
    bl SYM(error_validation)
    ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #240
    ret

// ds_format_observed_at(x0=STR* out): formats g_ctx clock as RFC3339 with "+00:00" instead of "Z"
ds_format_observed_at:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    // [sp, #32..47] DATE, [sp, #48..63] raw STR
    mov x19, x0
    ADDR x9, SYM(g_ctx)
    ldp x10, x11, [x9, #CTX_NOW_SEC]
    str x10, [sp, #32]
    str w11, [sp, #40]
    str wzr, [sp, #44]
    ldr x20, [x9, #CTX_OUT_LEN]
    add x0, sp, #32
    bl SYM(out_date)
    mov x0, x20
    add x1, sp, #48
    bl SYM(out_taken)
    ldp x9, x10, [sp, #48]
    add x0, x10, #8
    bl SYM(arena_alloc)
    ldp x9, x10, [sp, #48]
    mov x11, x0
    cbz x10, 3f
    sub x12, x10, #1
    ldrb w13, [x9, x12]
    cmp w13, #'Z'
    b.ne 1f
    mov x10, x12
1:  mov x14, #0
2:  cmp x14, x10
    b.hs 25f
    ldrb w15, [x9, x14]
    strb w15, [x11, x14]
    add x14, x14, #1
    b 2b
25: cmp w13, #'Z'
    b.ne 3f
    ADDR x15, ds_s_plus_0000
    mov x12, #6
    add x11, x11, x10
26: ldrb w14, [x15], #1
    strb w14, [x11], #1
    subs x12, x12, #1
    b.ne 26b
    add x10, x10, #6
3:  stp x0, x10, [x19]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_run_explain)(x0=const LINE* line, x1=const char* cli_db_or_0) -> status or NOT_MINE
FN(doc_run_explain)
    sub sp, sp, #448
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] target STR, [sp, #112..127] obs_at STR, [sp, #128..191] DOC_WS (64B)
    // [sp, #192..215] checks DVEC, [sp, #216..239] matched_fixers DVEC (DS_FIXER*)
    // [sp, #240..263] SBUF out, [sp, #264..287] SBUF tmp
    // [sp, #288..303] obs_status STR, [sp, #304..319] obs_msg STR
    // [sp, #320..335] obs_det_compact STR, [sp, #336..351] obs_det_pretty STR
    // [sp, #352] DS_FIND* entry, [sp, #360] DS_DET* det_or_0, [sp, #368] is_json, [sp, #376] no_db
    mov x19, x0                     // line
    mov x20, x1                     // cli_db_or_0

    // is_json = --json or --robot
    mov x0, x19
    mov w1, #OPT_JSON
    bl SYM(line_flag)
    mov x21, x0
    mov x0, x19
    mov w1, #OPT_ROBOT
    bl SYM(line_flag)
    orr x21, x21, x0
    cmp x21, #0
    cset x21, ne
    str x21, [sp, #368]

    mov x0, x19
    mov w1, #OPT_NO_DB
    bl SYM(line_flag)
    cmp x0, #0
    cset x9, ne
    str x9, [sp, #376]

    // --list mode?
    mov x0, x19
    mov w1, #OPT_LIST
    bl SYM(line_flag)
    cbz x0, 10f

    // Also validate cli_db if provided
    cbz x20, 2f
    mov x0, x20
    mov x1, #1
    add x2, sp, #128
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

2:  add x0, sp, #384
    bl ds_load_findings
    mov x22, x0                     // findings
    ldr x23, [sp, #384]             // count
    add x0, sp, #240
    mov x1, #8192
    bl SYM(doc_sb_init)
    ldr x9, [sp, #368]
    cbnz x9, 5f
    // Text --list
3:  cbz x23, 8f
    add x0, sp, #240
    ldp x1, x2, [x22, #DFN_FID_P]
    bl SYM(doc_sb_put)
    ldr x9, [x22, #DFN_FID_N]
    mov x10, #56
    subs x1, x10, x9
    csel x1, x1, xzr, hs
    add x1, x1, #1                  // pad + 1 space
    add x0, sp, #240
    bl ds_sb_spaces
    add x0, sp, #240
    ldp x1, x2, [x22, #DFN_CHK_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x22, x22, #DFN_SIZE
    sub x23, x23, #1
    b 3b
5:  // JSON --list
    add x0, sp, #240
    ADDR x1, ds_s_expl_list_j1
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    mov x1, x22
    mov x2, x23
    mov x3, #1                      // flat array
    bl ds_sb_pretty_findings
    add x0, sp, #240
    ADDR x1, ds_s_json_end
    bl SYM(doc_sb_put_c)
8:  ldp x0, x1, [sp, #240]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

10: // Target lookup mode
    ldr w9, [x19, #L_NWORDS]
    cbz w9, 97f
    ldr x22, [x19, #L_WORDS]
    ldr x22, [x22]                  // word[0] cstr
    mov x0, x22
    bl ds_c_len
    mov x1, x0
    mov x0, x22
    add x2, sp, #96
    bl ds_trim_ascii

    // Validate cli_db if given (before unknown? Wait: shell/src/told.rt validates cli_db in check_doctor_prefix FIRST!)
    cbz x20, 11f
    mov x0, x20
    mov x1, #1
    add x2, sp, #128
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

11: ldp x0, x1, [sp, #96]
    bl ds_find_finding
    cbnz x0, 12f
    ldp x0, x1, [sp, #96]
    bl ds_explain_unknown
    b 99f
12: str x0, [sp, #352]              // DS_FIND* entry
    ldp x0, x1, [x0, #DFN_CHK_P]
    bl ds_find_detector
    str x0, [sp, #360]              // DS_DET* or 0

    // Collect matching fixers: has(entry.fid, f.filters) || has(entry.chk, f.addressed)
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
    add x0, sp, #384
    bl ds_load_fixers
    mov x22, x0
    ldr x23, [sp, #384]
    ldr x24, [sp, #352]             // entry
13: cbz x23, 16f
    ldp x0, x1, [x22, #DF_FILT_P]
    ldp x2, x3, [x24, #DFN_FID_P]
    bl ds_str_arr_has
    cbnz x0, 14f
    ldp x0, x1, [x22, #DF_ADDR_P]
    ldp x2, x3, [x24, #DFN_CHK_P]
    bl ds_str_arr_has
    cbz x0, 15f
14: add x0, sp, #216
    mov x1, #8
    bl ds_vec_grow
    str x22, [x0]
15: add x22, x22, #DF_SIZE
    sub x23, x23, #1
    b 13b

16: // Format observed_at timestamp
    add x0, sp, #112
    bl ds_format_observed_at

    // Discover workspace
    mov x0, x20
    mov x1, #1
    add x2, sp, #128
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

    stp xzr, xzr, [sp, #288]        // obs_status
    stp xzr, xzr, [sp, #304]        // obs_msg
    stp xzr, xzr, [sp, #320]        // obs_det_compact
    stp xzr, xzr, [sp, #336]        // obs_det_pretty

    ldr x9, [sp, #(128 + DWS_FOUND)]
    cbnz x9, 20f

    // ---- No workspace ----
    ADDR x9, ds_s_no_workspace
    mov x10, #ds_s_no_workspace_len
    stp x9, x10, [sp, #288]
    ADDR x9, ds_s_no_ws_exp_msg
    mov x10, #ds_s_no_ws_exp_msg_len
    stp x9, x10, [sp, #304]
    b 40f

20: // ---- In workspace: collect flat checks ----
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    ldr x0, [sp, #376]              // no_db
    mov x1, x20                     // cli_db_or_0
    add x2, sp, #192                // checks DVEC*
    bl SYM(doc_collect_flat_checks)
    cbnz x0, 97f

    // Find first check matching entry.check_name or finding_id_for(chk.name) == entry.finding_id
    ldp x22, x23, [sp, #192]        // checks ptr, cnt
    ldr x24, [sp, #352]             // entry
    mov x25, #0                     // matched CHK*
21: cbz x23, 25f
    ldp x0, x1, [x22, #CHK_NAME_P]
    ldp x2, x3, [x24, #DFN_CHK_P]
    bl ds_str_eq
    cbnz x0, 24f
    // Look up finding_id for chk.name in findings table
    ldp x0, x1, [x22, #CHK_NAME_P]
    bl ds_find_finding
    cbz x0, 23f
    ldp x0, x1, [x0, #DFN_FID_P]
    ldp x2, x3, [x24, #DFN_FID_P]
    bl ds_str_eq
    cbnz x0, 24f
23: add x22, x22, #CHK_SIZE
    sub x23, x23, #1
    b 21b
24: mov x25, x22

25: cbnz x25, 28f
    // Not observed!
    ADDR x9, ds_s_not_observed
    mov x10, #ds_s_not_observed_len
    stp x9, x10, [sp, #288]
    add x0, sp, #264
    mov x1, #256
    bl SYM(doc_sb_init)
    add x0, sp, #264
    ADDR x1, ds_s_not_obs_m1
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_put)
    add x0, sp, #264
    ADDR x1, ds_s_not_obs_m2
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    add x1, sp, #304
    bl ds_sb_to_str
    b 40f

28: // Observed check x25
    ldr x9, [x25, #CHK_STATUS]
    cbnz x9, 281f
    ADDR x10, ds_s_ok
    mov x11, #2
    b 283f
281:
    cmp x9, #1
    b.ne 282f
    ADDR x10, ds_s_warn
    mov x11, #4
    b 283f
282:
    ADDR x10, ds_s_error
    mov x11, #5
283:
    stp x10, x11, [sp, #288]
    ldp x9, x10, [x25, #CHK_MSG_P]
    stp x9, x10, [sp, #304]
    ldp x9, x10, [x25, #CHK_DET_P]
    cbz x9, 40f
    // Wrap "{" + det + "}"
    add x0, sp, #264
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #264
    mov w1, #'{'
    bl SYM(doc_sb_byte)
    add x0, sp, #264
    ldp x1, x2, [x25, #CHK_DET_P]
    bl SYM(doc_sb_put)
    add x0, sp, #264
    mov w1, #'}'
    bl SYM(doc_sb_byte)
    add x0, sp, #264
    add x1, sp, #320                // obs_det_compact
    bl ds_sb_to_str
    // Pretty-print at indent 2
    add x0, sp, #264
    ldr x1, [sp, #328]
    lsl x1, x1, #1
    add x1, x1, #64
    bl SYM(doc_sb_init)
    ldp x0, x1, [sp, #320]
    mov x2, #2
    add x3, sp, #264
    bl ds_pretty_json_at
    add x0, sp, #264
    add x1, sp, #336                // obs_det_pretty
    bl ds_sb_to_str

40: // ---- Render explain output (text or JSON) ----
    add x0, sp, #240
    mov x1, #4096
    bl SYM(doc_sb_init)
    ldr x24, [sp, #352]             // DS_FIND* entry
    ldr x25, [sp, #360]             // DS_DET* det_or_0
    ldr x9, [sp, #368]              // is_json
    cbnz x9, 60f

    // ---- Text render ----
    add x0, sp, #240
    ldp x1, x2, [x24, #DFN_FID_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ADDR x1, ds_s_sp_lparen
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ADDR x1, ds_s_rparen_nl
    bl SYM(doc_sb_put_c)

    cbz x25, 42f
    add x0, sp, #240
    ADDR x1, ds_s_expt_sub
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x25, #DD_SUB_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ADDR x1, ds_s_expt_sev
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x25, #DD_SEV_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ADDR x1, ds_s_expt_fast
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #DD_FAST]
    ADDR x1, ds_s_yes_nl
    ADDR x2, ds_s_no_nl
    cmp x9, #0
    csel x1, x1, x2, ne
    add x0, sp, #240
    bl SYM(doc_sb_put_c)

42: add x0, sp, #240
    ADDR x1, ds_s_expt_obs
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #288]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)

    ldr x9, [sp, #304]
    cbz x9, 43f
    add x0, sp, #240
    ADDR x1, ds_s_expt_msg
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)

43: ldr x9, [sp, #320]
    cbz x9, 44f
    add x0, sp, #240
    ADDR x1, ds_s_expt_det
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #320]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)

44: // Fixers text
    ldp x22, x23, [sp, #216]
    cbnz x23, 45f
    add x0, sp, #240
    ADDR x1, ds_s_expt_nofix
    bl SYM(doc_sb_put_c)
    b 48f
45: mov x26, #0
46: cmp x26, x23
    b.hs 48f
    ldr x27, [x22, x26, lsl #3]     // DS_FIXER*
    add x0, sp, #240
    ADDR x1, ds_s_expt_fix1
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x27, #DF_ID_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ADDR x1, ds_s_expt_fix2
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [x27, #DF_AUTO]
    bl ds_sb_bool
    add x0, sp, #240
    ADDR x1, ds_s_expt_fix3
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [x27, #DF_MUT]
    bl ds_sb_bool
    add x0, sp, #240
    ADDR x1, ds_s_expt_fix4
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ds_fixer_only
    mov x2, x1
    mov x1, x0
    add x0, sp, #240
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x26, x26, #1
    b 46b

48: // Next commands text
    add x0, sp, #240
    ADDR x1, ds_s_expt_next_doc
    bl SYM(doc_sb_put_c)
    ldp x22, x23, [sp, #216]
    mov x26, #0
49: cmp x26, x23
    b.hs 50f
    ldr x27, [x22, x26, lsl #3]
    add x0, sp, #240
    ADDR x1, ds_s_expt_next_dry
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ds_fixer_only
    mov x2, x1
    mov x1, x0
    add x0, sp, #240
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x26, x26, #1
    b 49b
50: add x0, sp, #240
    ADDR x1, ds_s_expt_next_cap
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 80f

60: // ---- JSON render ----
    add x0, sp, #240
    ADDR x1, ds_s_expj_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x24, #DFN_FID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_3
    bl SYM(doc_sb_put_c)
    cbz x25, 61f
    add x0, sp, #240
    ldp x1, x2, [x25, #DD_SUB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x25, #DD_SEV_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [x25, #DD_FAST]
    bl ds_sb_bool
    b 62f
61: add x0, sp, #240
    ADDR x1, ds_s_expj_null_det
    bl SYM(doc_sb_put_c)

62: add x0, sp, #240
    ADDR x1, ds_s_expj_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #288]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_7
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [sp, #112]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_8
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #304]
    cbz x9, 63f
    add x0, sp, #240
    ldp x1, x2, [sp, #304]
    bl SYM(doc_sb_jstr)
    b 64f
63: add x0, sp, #240
    ADDR x1, ds_s_null
    bl SYM(doc_sb_put_c)

64: add x0, sp, #240
    ADDR x1, ds_s_expj_9
    bl SYM(doc_sb_put_c)
    ldr x9, [sp, #336]
    cbz x9, 65f
    add x0, sp, #240
    ldp x1, x2, [sp, #336]
    bl SYM(doc_sb_put)
    b 66f
65: add x0, sp, #240
    ADDR x1, ds_s_null
    bl SYM(doc_sb_put_c)

66: // fixers JSON array
    add x0, sp, #240
    ADDR x1, ds_s_expj_10
    bl SYM(doc_sb_put_c)
    ldp x22, x23, [sp, #216]
    cbnz x23, 67f
    add x0, sp, #240
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 72f
67: add x0, sp, #240
    ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x26, #0
68: cmp x26, x23
    b.hs 71f
    cbz x26, 69f
    add x0, sp, #240
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
69: ldr x27, [x22, x26, lsl #3]
    add x0, sp, #240
    ADDR x1, ds_s_fx_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x27, #DF_ID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_fx_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldp x1, x2, [x27, #DF_SUB_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_fx_3
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [x27, #DF_AUTO]
    bl ds_sb_bool
    add x0, sp, #240
    ADDR x1, ds_s_fx_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #240
    ldr x1, [x27, #DF_MUT]
    bl ds_sb_bool
    add x0, sp, #240
    ADDR x1, ds_s_expj_fx_dry
    bl SYM(doc_sb_put_c)
    // dry_run_command = "br doctor --repair --dry-run --only " + only
    add x0, sp, #264
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #264
    ADDR x1, ds_s_cmd_dry_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ds_fixer_only
    mov x2, x1
    mov x1, x0
    add x0, sp, #264
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ldp x1, x2, [sp, #264]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_fx_cmd
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #264
    ADDR x1, ds_s_cmd_rep_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ds_fixer_only
    mov x2, x1
    mov x1, x0
    add x0, sp, #264
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ldp x1, x2, [sp, #264]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
    add x26, x26, #1
    b 68b
71: add x0, sp, #240
    ADDR x1, ds_s_arr_close2
    bl SYM(doc_sb_put_c)

72: // next_commands JSON array
    add x0, sp, #240
    ADDR x1, ds_s_expj_11
    bl SYM(doc_sb_put_c)
    ldp x22, x23, [sp, #216]
    mov x26, #0
73: cmp x26, x23
    b.hs 74f
    ldr x27, [x22, x26, lsl #3]
    add x0, sp, #240
    ADDR x1, ds_s_comma_nl_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #264
    ADDR x1, ds_s_cmd_dry_pfx
    bl SYM(doc_sb_put_c)
    mov x0, x27
    bl ds_fixer_only
    mov x2, x1
    mov x1, x0
    add x0, sp, #264
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ldp x1, x2, [sp, #264]
    bl SYM(doc_sb_jstr)
    add x26, x26, #1
    b 73b
74: add x0, sp, #240
    ADDR x1, ds_s_comma_nl_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    mov x1, #128
    bl SYM(doc_sb_init)
    add x0, sp, #264
    ADDR x1, ds_s_cmd_cap_pfx
    bl SYM(doc_sb_put_c)
    add x0, sp, #264
    ldp x1, x2, [x24, #DFN_CHK_P]
    bl SYM(doc_sb_put)
    add x0, sp, #240
    ldp x1, x2, [sp, #264]
    bl SYM(doc_sb_jstr)
    add x0, sp, #240
    ADDR x1, ds_s_expj_end
    bl SYM(doc_sb_put_c)

80: bl SYM(doc_leave_openers)
    ldp x0, x1, [sp, #240]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #448
    ret
END(doc_run_explain)

// ============================================================================
// SECTION 6: `doctor ls` (`br.doctor.runs_list.v1`)
// ============================================================================

// ds_started_at(x0=id_p, x1=id_n) -> x0=id_p, x1=prefix_len before "__" (or id_n)
ds_started_at:
    mov x2, #0
1:  add x3, x2, #1
    cmp x3, x1
    b.hs 9f
    ldrb w4, [x0, x2]
    cmp w4, #'_'
    b.ne 2f
    ldrb w4, [x0, x3]
    cmp w4, #'_'
    b.eq 8f
2:  add x2, x2, #1
    b 1b
8:  mov x1, x2
9:  ret

// ds_count_lines(x0=p, x1=n) -> line count (0 if empty, else count('\n') + (last != '\n'))
ds_count_lines:
    cbz x1, 9f
    mov x2, #0
    mov x3, x1
    mov x4, x0
1:  ldrb w5, [x4], #1
    cmp w5, #10
    cinc x2, x2, eq
    subs x3, x3, #1
    b.ne 1b
    cmp w5, #10
    cinc x2, x2, ne
    mov x0, x2
    ret
9:  mov x0, #0
    ret

// FN(doc_run_ls)(x0=uint64_t is_json, x1=const char* cli_db_or_0) -> status or NOT_MINE
FN(doc_run_ls)
    sub sp, sp, #400
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..159] DOC_WS (64B), [sp, #160..175] repo_root STR, [sp, #176..191] runs_dir STR
    // [sp, #192..215] names DVEC (STR), [sp, #216..239] rows DVEC (RUN_ROW)
    // [sp, #240..255] tmp1 STR, [sp, #256..271] tmp2 STR, [sp, #272..287] file STR
    // [sp, #288..311] JSONV (24B), [sp, #312..343] JSONV_ERR (32B), [sp, #344..367] SBUF out
    // [sp, #368..391] SBUF cell
    mov x19, x0                     // is_json
    mov x20, x1                     // cli_db_or_0

    mov x0, x20
    mov x1, #1
    add x2, sp, #96
    bl SYM(doc_discover_beads_with_db)
    cmn x0, #1
    b.eq 97f
    cmn x0, #2
    b.ne 99f

    // Determine repo_root
    ldr x9, [sp, #(96 + DWS_FOUND)]
    cbz x9, 2f
    ldp x0, x1, [sp, #(96 + DWS_BD_P)]
    add x2, sp, #160
    add x3, sp, #240
    bl ds_split_parent_file
    cbz x0, 1f
    ldr x9, [sp, #168]
    cbnz x9, 4f
1:  ldp x9, x10, [sp, #(96 + DWS_BD_P)]
    stp x9, x10, [sp, #160]
    b 4f
2:  add x0, sp, #160
    bl ds_cwd_get
    cbz x0, 4f
    ADDR x9, ds_s_dot
    mov x10, #1
    stp x9, x10, [sp, #160]

4:  // runs_dir: BR_DOCTOR_RUNS_DIR/runs if non-empty else repo_root/.doctor/runs
    ADDR x0, ds_env_runs_dir
    bl SYM(env_find)
    cbz x0, 5f
    ldrb w9, [x0]
    cbz w9, 5f
    mov x21, x0
    bl ds_c_len
    mov x1, x0
    mov x0, x21
    ADDR x2, ds_s_runs
    mov x3, #4
    add x4, sp, #176
    bl SYM(path_join)
    cbz x0, 97f
    b 6f
5:  ldp x0, x1, [sp, #160]
    ADDR x2, ds_s_dot_doctor_runs
    mov x3, #12
    add x4, sp, #176
    bl SYM(path_join)
    cbz x0, 97f

6:  // List directory entries of runs_dir
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    stp xzr, xzr, [sp, #216]
    str xzr, [sp, #232]
    ldr x0, [sp, #176]
    add x1, sp, #192
    bl ds_list_dir
    tbnz x0, #63, 30f

    ldp x21, x22, [sp, #192]        // names ptr, cnt
10: cbz x22, 20f
    ldp x0, x1, [sp, #176]
    ldp x2, x3, [x21]
    add x4, sp, #240                // entry_path
    bl SYM(path_join)
    cbz x0, 19f
    ldr x0, [sp, #240]
    bl ds_stat_is_dir
    cbz x0, 19f
    // Create RUN_ROW
    add x0, sp, #216
    mov x1, #RR_SIZE
    bl ds_vec_grow
    mov x23, x0
    ldp x9, x10, [x21]
    stp x9, x10, [x23, #RR_ID_P]

    // actions.jsonl line count
    ldp x0, x1, [sp, #240]
    ADDR x2, ds_s_actions_jsonl
    mov x3, #13
    add x4, sp, #256
    bl SYM(path_join)
    cbz x0, 12f
    ldr x0, [sp, #256]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 12f
    ldp x0, x1, [sp, #272]
    bl ds_count_lines
    str x0, [x23, #RR_ACTS]

12: // report.json -> exit_code
    ldp x0, x1, [sp, #240]
    ADDR x2, ds_s_report_json
    mov x3, #11
    add x4, sp, #256
    bl SYM(path_join)
    cbz x0, 19f
    ldr x0, [sp, #256]
    add x1, sp, #272
    bl SYM(file_map)
    cbnz x0, 19f
    ldp x0, x1, [sp, #272]
    add x2, sp, #288
    add x3, sp, #312
    bl SYM(jsonv_parse)
    cbnz x0, 19f
    ldr x9, [sp, #(288 + JV_KIND)]
    cmp x9, #JV_OBJECT
    b.ne 19f
    add x0, sp, #288
    ADDR x1, ds_s_exit_code
    mov x2, #9
    bl SYM(jsonv_get)
    cbz x0, 19f
    ldr x9, [x0, #JV_KIND]
    cmp x9, #JV_U64
    b.ne 14f
    mov x10, #1
    str x10, [x23, #RR_HAS_EX]
    str xzr, [x23, #RR_EX_NEG]
    ldr x10, [x0, #JV_A]
    str x10, [x23, #RR_EX_ABS]
    b 19f
14: cmp x9, #JV_I64
    b.ne 19f
    mov x10, #1
    str x10, [x23, #RR_HAS_EX]
    ldr x10, [x0, #JV_A]
    tbnz x10, #63, 15f
    str xzr, [x23, #RR_EX_NEG]
    str x10, [x23, #RR_EX_ABS]
    b 19f
15: mov x11, #1
    str x11, [x23, #RR_EX_NEG]
    neg x10, x10
    str x10, [x23, #RR_EX_ABS]

19: add x21, x21, #16
    sub x22, x22, #1
    b 10b

20: // Sort rows DESCENDING by run_id (k_compare)
    ldp x21, x22, [sp, #216]
    mov x23, #1
21: cmp x23, x22
    b.hs 30f
    mov x24, x23
22: cbz x24, 24f
    sub x25, x24, #1
    mov x9, #RR_SIZE
    mul x26, x25, x9
    add x26, x21, x26
    mul x27, x24, x9
    add x27, x21, x27
    mov x0, x27
    mov x1, x26
    bl SYM(k_compare)
    cmp x0, #0
    b.le 24f                        // b <= a -> already descending
    // Swap 48 bytes
    ldp x9, x10, [x26, #0]
    ldp x11, x12, [x27, #0]
    stp x11, x12, [x26, #0]
    stp x9, x10, [x27, #0]
    ldp x9, x10, [x26, #16]
    ldp x11, x12, [x27, #16]
    stp x11, x12, [x26, #16]
    stp x9, x10, [x27, #16]
    ldp x9, x10, [x26, #32]
    ldp x11, x12, [x27, #32]
    stp x11, x12, [x26, #32]
    stp x9, x10, [x27, #32]
    mov x24, x25
    b 22b
24: add x23, x23, #1
    b 21b

30: // ---- Render ----
    add x0, sp, #344
    mov x1, #2048
    bl SYM(doc_sb_init)
    ldp x21, x22, [sp, #216]
    cbnz x19, 50f

    // Text render
    cbnz x22, 32f
    add x0, sp, #344
    ADDR x1, ds_s_ls_empty
    bl SYM(doc_sb_put_c)
    add x0, sp, #344
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_put)
    add x0, sp, #344
    mov w1, #10
    bl SYM(doc_sb_byte)
    b 80f

32: add x0, sp, #344
    ADDR x1, ds_s_ls_hdr
    bl SYM(doc_sb_put_c)
    mov x23, #0
33: cmp x23, x22
    b.hs 80f
    mov x9, #RR_SIZE
    mul x9, x23, x9
    add x24, x21, x9                // RUN_ROW*
    // run_id right-padded to 32
    add x0, sp, #344
    ldp x1, x2, [x24, #RR_ID_P]
    bl SYM(doc_sb_put)
    ldr x9, [x24, #RR_ID_N]
    mov x10, #32
    subs x1, x10, x9
    csel x1, x1, xzr, hs
    add x1, x1, #1
    add x0, sp, #344
    bl ds_sb_spaces
    // started_at right-padded to 20
    ldp x0, x1, [x24, #RR_ID_P]
    bl ds_started_at
    mov x25, x1                     // started_n
    mov x2, x1
    mov x1, x0
    add x0, sp, #344
    bl SYM(doc_sb_put)
    mov x10, #20
    subs x1, x10, x25
    csel x1, x1, xzr, hs
    add x1, x1, #1
    add x0, sp, #344
    bl ds_sb_spaces
    // exit_cell left-padded to 8
    add x0, sp, #368
    mov x1, #32
    bl SYM(doc_sb_init)
    ldr x9, [x24, #RR_HAS_EX]
    cbnz x9, 34f
    add x0, sp, #368
    mov w1, #'-'
    bl SYM(doc_sb_byte)
    b 36f
34: ldr x9, [x24, #RR_EX_NEG]
    cbz x9, 35f
    add x0, sp, #368
    mov w1, #'-'
    bl SYM(doc_sb_byte)
35: add x0, sp, #368
    ldr x1, [x24, #RR_EX_ABS]
    bl SYM(doc_sb_u64)
36: ldr x9, [sp, #(368 + DV_LEN)]
    mov x10, #8
    subs x1, x10, x9
    csel x1, x1, xzr, hs
    add x0, sp, #344
    bl ds_sb_spaces
    add x0, sp, #344
    ldp x1, x2, [sp, #368]
    bl SYM(doc_sb_put)
    add x0, sp, #344
    mov w1, #' '
    bl SYM(doc_sb_byte)
    // action_count left-padded to 10
    add x0, sp, #368
    mov x1, #32
    bl SYM(doc_sb_init)
    add x0, sp, #368
    ldr x1, [x24, #RR_ACTS]
    bl SYM(doc_sb_u64)
    ldr x9, [sp, #(368 + DV_LEN)]
    mov x10, #10
    subs x1, x10, x9
    csel x1, x1, xzr, hs
    add x0, sp, #344
    bl ds_sb_spaces
    add x0, sp, #344
    ldp x1, x2, [sp, #368]
    bl SYM(doc_sb_put)
    add x0, sp, #344
    mov w1, #10
    bl SYM(doc_sb_byte)
    add x23, x23, #1
    b 33b

50: // JSON render
    add x0, sp, #344
    ADDR x1, ds_s_lsj_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #344
    ldp x1, x2, [sp, #176]
    bl SYM(doc_sb_jstr)
    add x0, sp, #344
    ADDR x1, ds_s_lsj_2
    bl SYM(doc_sb_put_c)
    add x0, sp, #344
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #344
    ADDR x1, ds_s_lsj_3
    bl SYM(doc_sb_put_c)
    cbnz x22, 52f
    add x0, sp, #344
    ADDR x1, ds_s_lsj_empty_end
    bl SYM(doc_sb_put_c)
    b 80f

52: mov x23, #0
53: cmp x23, x22
    b.hs 58f
    mov x9, #RR_SIZE
    mul x9, x23, x9
    add x24, x21, x9
    cbnz x23, 54f
    ADDR x1, ds_s_lsj_row_first
    b 55f
54: ADDR x1, ds_s_lsj_row_next
55: add x0, sp, #344
    bl SYM(doc_sb_put_c)
    add x0, sp, #344
    ldp x1, x2, [x24, #RR_ID_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #344
    ADDR x1, ds_s_lsj_started
    bl SYM(doc_sb_put_c)
    ldp x0, x1, [x24, #RR_ID_P]
    bl ds_started_at
    mov x2, x1
    mov x1, x0
    add x0, sp, #344
    bl SYM(doc_sb_jstr)
    add x0, sp, #344
    ADDR x1, ds_s_lsj_exit
    bl SYM(doc_sb_put_c)
    ldr x9, [x24, #RR_HAS_EX]
    cbnz x9, 56f
    add x0, sp, #344
    ADDR x1, ds_s_null
    bl SYM(doc_sb_put_c)
    b 57f
56: ldr x9, [x24, #RR_EX_NEG]
    cbz x9, 561f
    add x0, sp, #344
    mov w1, #'-'
    bl SYM(doc_sb_byte)
561:
    add x0, sp, #344
    ldr x1, [x24, #RR_EX_ABS]
    bl SYM(doc_sb_u64)
57: add x0, sp, #344
    ADDR x1, ds_s_lsj_acts
    bl SYM(doc_sb_put_c)
    add x0, sp, #344
    ldr x1, [x24, #RR_ACTS]
    bl SYM(doc_sb_u64)
    add x0, sp, #344
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
    add x23, x23, #1
    b 53b
58: add x0, sp, #344
    ADDR x1, ds_s_lsj_nonempty_end
    bl SYM(doc_sb_put_c)

80: ldp x0, x1, [sp, #344]
    bl SYM(out_bytes)
    mov x0, #0
    b 99f
97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #400
    ret
END(doc_run_ls)

// ============================================================================
// SECTION 7: `--robot-triage` (`br.doctor.triage.v1`)
// ============================================================================

// FN(doc_render_robot_triage)(x0=const DVEC* checks) -> 0
FN(doc_render_robot_triage)
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] SBUF
    ldp x19, x20, [x0, #DV_PTR]     // checks ptr, cnt
    mov x21, #0                     // ok_n
    mov x22, #0                     // warn_n
    mov x23, #0                     // err_n
    mov x9, x19
    mov x10, x20
1:  cbz x10, 5f
    ldr x11, [x9, #CHK_STATUS]
    cmp x11, #0
    cinc x21, x21, eq
    cmp x11, #1
    cinc x22, x22, eq
    cmp x11, #2
    cinc x23, x23, eq
    add x9, x9, #CHK_SIZE
    sub x10, x10, #1
    b 1b

5:  add x0, sp, #80
    mov x1, #2048
    bl SYM(doc_sb_init)
    add x0, sp, #80
    ADDR x1, ds_s_tri_1
    bl SYM(doc_sb_put_c)
    // summary
    orr x9, x22, x23
    cbnz x9, 6f
    add x0, sp, #80
    ADDR x1, ds_s_tri_healthy
    bl SYM(doc_sb_put_c)
    b 7f
6:  add x0, sp, #80
    mov w1, #'"'
    bl SYM(doc_sb_byte)
    add x0, sp, #80
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_tri_sum_mid
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_tri_sum_end
    bl SYM(doc_sb_put_c)

7:  add x0, sp, #80
    ADDR x1, ds_s_tri_2
    bl SYM(doc_sb_put_c)
    orr x9, x22, x23
    cbnz x9, 8f
    add x0, sp, #80
    ADDR x1, ds_s_empty_arr
    bl SYM(doc_sb_put_c)
    b 15f
8:  add x0, sp, #80
    ADDR x1, ds_s_arr_open
    bl SYM(doc_sb_put_c)
    mov x24, #0                     // is_emitted
    mov x25, x19
    mov x26, x20
9:  cbz x26, 14f
    ldr x9, [x25, #CHK_STATUS]
    cbz x9, 13f
    cbz x24, 10f
    add x0, sp, #80
    ADDR x1, ds_s_comma_nl
    bl SYM(doc_sb_put_c)
10: mov x24, #1
    add x0, sp, #80
    ADDR x1, ds_s_fx_1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    ldp x1, x2, [x25, #CHK_NAME_P]
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, ds_s_tri_sev
    bl SYM(doc_sb_put_c)
    ldr x9, [x25, #CHK_STATUS]
    ADDR x1, ds_s_P0
    ADDR x2, ds_s_P2
    cmp x9, #2
    csel x1, x1, x2, eq
    add x0, sp, #80
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #80
    ADDR x1, ds_s_tri_msg
    bl SYM(doc_sb_put_c)
    ldp x1, x2, [x25, #CHK_MSG_P]
    cbnz x1, 11f
    ADDR x1, ds_s_empty
    mov x2, #0
11: add x0, sp, #80
    bl SYM(doc_sb_jstr)
    add x0, sp, #80
    ADDR x1, ds_s_obj_close4
    bl SYM(doc_sb_put_c)
13: add x25, x25, #CHK_SIZE
    sub x26, x26, #1
    b 9b
14: add x0, sp, #80
    ADDR x1, ds_s_arr_close2
    bl SYM(doc_sb_put_c)

15: add x0, sp, #80
    ADDR x1, ds_s_tri_3
    bl SYM(doc_sb_put_c)
    cbnz x23, 16f
    cbnz x22, 17f
    ADDR x1, ds_s_tri_rec_h
    b 18f
16: ADDR x1, ds_s_tri_rec_e
    b 18f
17: ADDR x1, ds_s_tri_rec_w
18: add x0, sp, #80
    bl SYM(doc_sb_jstr_c)
    add x0, sp, #80
    ADDR x1, ds_s_tri_4
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x21
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_tri_5
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_tri_6
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_tri_end
    bl SYM(doc_sb_put_c)

    ldp x0, x1, [sp, #80]
    bl SYM(out_bytes)
    mov x0, #0
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #112
    ret
END(doc_render_robot_triage)

// ============================================================================
// SECTION 8: `--git-runtime-files` (hardened git probes + runtime path classifier)
// ============================================================================

// ds_hardened_git_env() -> const char **envp
// Filters out any GIT_* variable from CTX_ENVP and adds br's hardened git probe env vars.
ds_hardened_git_env:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    bl SYM(log_given)
    ADDR x9, SYM(g_ctx)
    ldr x19, [x9, #CTX_ENVP]
    mov x20, #0
1:  ldr x9, [x19, x20, lsl #3]
    cbz x9, 2f
    add x20, x20, #1
    b 1b
2:  add x0, x20, #16                // room for up to 12 added vars + NULL
    lsl x0, x0, #3
    bl SYM(arena_alloc)
    mov x21, x0                     // result base
    mov x22, x0                     // dst ptr
    mov x23, x19                    // src ptr
3:  ldr x24, [x23], #8
    cbz x24, 5f
    // Skip if starts with "GIT_" or "PAGER=" or "GCM_INTERACTIVE=" or "LC_ALL="
    ldrb w12, [x24]
    cmp w12, #'G'
    b.ne 35f
    ldrb w12, [x24, #1]
    cmp w12, #'I'
    b.ne 32f
    ldrb w12, [x24, #2]
    cmp w12, #'T'
    b.ne 4f
    ldrb w12, [x24, #3]
    cmp w12, #'_'
    b.eq 3b
    b 4f
32: cmp w12, #'C'
    b.ne 4f
    mov x0, x24
    mov x1, #16
    ADDR x2, ds_ge_gcm_pfx
    bl ds_starts_with_c
    cbnz x0, 3b
    b 4f
35: cmp w12, #'P'
    b.ne 36f
    mov x0, x24
    mov x1, #6
    ADDR x2, ds_ge_pager_pfx
    bl ds_starts_with_c
    cbnz x0, 3b
    b 4f
36: cmp w12, #'L'
    b.ne 4f
    mov x0, x24
    mov x1, #7
    ADDR x2, ds_ge_lcall_pfx
    bl ds_starts_with_c
    cbnz x0, 3b
4:  str x24, [x22], #8
    b 3b
5:  // Append hardened env entries from RELRO table
    ADDR x10, ds_git_env_add
6:  ldr x11, [x10], #8
    str x11, [x22], #8
    cbnz x11, 6b
    bl SYM(log_hidden)
    mov x0, x21
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_run_git_probe(x0=folder_cstr, x1=const char** extra_argv, x2=const char** envp, x3=STR* out_said) -> 1 ok (exit 0), 0 fail, NOT_MINE
ds_run_git_probe:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    str x23, [sp, #48]
    mov x19, x0                     // folder
    mov x20, x1                     // extra_argv
    mov x21, x2                     // envp
    mov x22, x3                     // out_said
    mov x0, #(RUN_SIZE + 32 * 8)
    bl SYM(arena_alloc)
    mov x23, x0
    bl SYM(git_path)
    str x0, [x23, #RUN_NAME]
    add x9, x23, #RUN_SIZE
    str x9, [x23, #RUN_ARGV]
    str x21, [x23, #RUN_ENVP]
    str x19, [x23, #RUN_FOLDER]
    mov x10, #1000
    str x10, [x23, #RUN_LIMIT]
    mov w10, #RUN_NOTHING
    str w10, [x23, #RUN_IN]
    mov w10, #RUN_READ
    str w10, [x23, #RUN_OUT]
    str w10, [x23, #RUN_ERR]
    // Prefix argv: git --no-optional-locks -c core.fsmonitor=false -c core.untrackedCache=false -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null
    ADDR x10, ds_git_prefix_argv
1:  ldr x11, [x10], #8
    cbz x11, 2f
    str x11, [x9], #8
    b 1b
2:  ldr x11, [x20], #8
    str x11, [x9], #8
    cbnz x11, 2b
    mov x0, x23
    bl SYM(run_program)
    tbnz x0, #63, 9f
    cbnz x0, 8f
    ldr x9, [x23, #RUN_STATUS]
    cbnz x9, 8f
    ldp x9, x10, [x23, #RUN_SAID]
    stp x9, x10, [x22]
    mov x0, #1
    b 9f
8:  mov x0, #0
9:  ldr x23, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// ds_valid_rt_path(x0=p, x1=n) -> 1 if valid repo-relative index path, else 0
ds_valid_rt_path:
    cbz x1, 9f
    ldrb w9, [x0]
    cmp w9, #'/'
    b.eq 9f
    cmp w9, #'\\'
    b.eq 9f
    // Check drive-qualified "X:"
    cmp x1, #2
    b.lo 1f
    ldrb w10, [x0, #1]
    cmp w10, #':'
    b.ne 1f
    sub w11, w9, #'A'
    cmp w11, #25
    b.ls 9f
    sub w11, w9, #'a'
    cmp w11, #25
    b.ls 9f
1:  // Check each '/'-separated component: non-empty, != ".", != "..", no '\', no NUL
    mov x2, #0                      // pos
    mov x3, #0                      // comp_start
2:  cmp x2, x1
    b.hs 5f
    ldrb w9, [x0, x2]
    cbz w9, 9f
    cmp w9, #'\\'
    b.eq 9f
    cmp w9, #'/'
    b.ne 4f
    sub x4, x2, x3                  // comp_len
    cbz x4, 9f
    cmp x4, #1
    b.ne 3f
    ldrb w10, [x0, x3]
    cmp w10, #'.'
    b.eq 9f
3:  cmp x4, #2
    b.ne 35f
    ldrb w10, [x0, x3]
    cmp w10, #'.'
    b.ne 35f
    ldrb w10, [x0, x3]
    add x11, x3, #1
    ldrb w10, [x0, x11]
    cmp w10, #'.'
    b.eq 9f
35: add x3, x2, #1
4:  add x2, x2, #1
    b 2b
5:  sub x4, x1, x3
    cbz x4, 9f
    cmp x4, #1
    b.ne 6f
    ldrb w10, [x0, x3]
    cmp w10, #'.'
    b.eq 9f
6:  cmp x4, #2
    b.ne 8f
    ldrb w10, [x0, x3]
    cmp w10, #'.'
    b.ne 8f
    add x11, x3, #1
    ldrb w10, [x0, x11]
    cmp w10, #'.'
    b.eq 9f
8:  mov x0, #1
    ret
9:  mov x0, #0
    ret

// ds_is_ancestor_path(x0=anc_p, x1=anc_n, x2=desc_p, x3=desc_n) -> 1 if desc starts with anc + "/", else 0
ds_is_ancestor_path:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    cbz x1, 9f
    add x9, x1, #1
    cmp x3, x9
    b.lo 9f
    ldrb w10, [x2, x1]
    CMP_SEP w10
    b.ne 9f
    mov x19, x1
    mov x1, x2
    mov x2, x19
    bl SYM(k_equal)
    b 10f
9:  mov x0, #0
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ds_is_legacy_rec_suffix(x0=p, x1=n) -> 1 or 0
ds_is_legacy_rec_suffix:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    mov x20, x1
    ADDR x2, ds_s_rt_stale
    bl ds_starts_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_rt_rebuild
    bl ds_starts_with_c
    cbnz x0, 8f
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_rt_bad
    bl ds_starts_with_c
    cbz x0, 2f
    cmp x20, #4
    b.eq 8f
    ldrb w9, [x19, #4]
    cmp w9, #'_'
    b.eq 8f
    cmp w9, #'-'
    b.eq 8f
    cmp w9, #'.'
    b.eq 8f
2:  mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_rt_corrupt
    bl ds_starts_with_c
    cbz x0, 9f
    cmp x20, #8
    b.eq 8f
    ldrb w9, [x19, #8]
    cmp w9, #'_'
    b.eq 8f
    cmp w9, #'-'
    b.eq 8f
    cmp w9, #'.'
    b.eq 8f
9:  mov x0, #0
    b 10f
8:  mov x0, #1
10: ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret

// ds_is_runtime_db_suffix(x0=p, x1=n) -> 1 or 0
ds_is_runtime_db_suffix:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    cbz x1, 8f
    mov x19, x0
    mov x20, x1
    bl ds_is_legacy_rec_suffix
    cbnz x0, 8f
    // Check 8 sidecar suffixes: exact match OR prefix followed by legacy_rec_suffix
    ADDR x21, ds_rt_db_sfxs
1:  ldr x22, [x21], #8
    cbz x22, 9f
    mov x0, x19
    mov x1, x20
    mov x2, x22
    bl ds_starts_with_c
    cbz x0, 1b
    mov x0, x22
    bl ds_c_len
    cmp x0, x20
    b.eq 8f
    add x9, x19, x0
    sub x1, x20, x0
    mov x0, x9
    bl ds_is_legacy_rec_suffix
    cbnz x0, 8f
    b 1b
8:  mov x0, #1
    b 10f
9:  mov x0, #0
10: ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret

// ds_is_runtime_git_path(x0=rel_p, x1=rel_n, x2=db_rel_p_or_0, x3=db_rel_n) -> 1 or 0
// Exact port of beads_rattle/src/doctordb.rt::is_runtime_git_path.
ds_is_runtime_git_path:
    stp x29, x30, [sp, #-64]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    mov x19, x0                     // rel_p
    mov x20, x1                     // rel_n
    mov x21, x2                     // db_rel_p
    mov x22, x3                     // db_rel_n

    // 1. Check reserved components: .br_recovery, .br_history, .write-waiters.lock, .br-wal-index-<nonempty>
    mov x23, #0                     // seg_start
    mov x24, #0                     // pos
1:  cmp x24, x20
    b.hs 2f
    ldrb w9, [x19, x24]
    cmp w9, #'/'
    b.ne 15f
2:  add x0, x19, x23
    sub x1, x24, x23
    ADDR x2, ds_s_rt_c_rec
    bl ds_str_eq_c
    cbnz x0, 80f
    add x0, x19, x23
    sub x1, x24, x23
    ADDR x2, ds_s_rt_c_hist
    bl ds_str_eq_c
    cbnz x0, 80f
    add x0, x19, x23
    sub x1, x24, x23
    ADDR x2, ds_s_rt_c_wl
    bl ds_str_eq_c
    cbnz x0, 80f
    sub x9, x24, x23
    cmp x9, #15
    b.lo 3f
    add x0, x19, x23
    mov x1, x9
    ADDR x2, ds_s_rt_c_widx
    bl ds_starts_with_c
    cbnz x0, 80f
3:  cmp x24, x20
    b.hs 10f
    add x23, x24, #1
15: add x24, x24, #1
    b 1b

10: // 2. Check configured db_rel match
    cbz x21, 20f
    mov x0, x19
    mov x1, x20
    mov x2, x21
    mov x3, x22
    bl ds_starts_with
    cbz x0, 20f
    add x0, x19, x22
    sub x1, x20, x22
    bl ds_is_runtime_db_suffix
    cbnz x0, 80f

20: // 3. Top-level checks (only if no '/' in rel)
    mov x0, x19
    mov x1, x20
    mov w2, #'/'
    bl ds_has_byte
    cbnz x0, 90f

    // ends with ".lock"
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_dot_lock
    bl ds_ends_with_c
    cbnz x0, 80f

    // last ".db" occurrence + runtime_db_suffix
    mov x23, #0                     // found_end
    mov x24, #0                     // i
21: add x9, x24, #3
    cmp x9, x20
    b.hi 22f
    ldrb w10, [x19, x24]
    cmp w10, #'.'
    b.ne 211f
    add x11, x24, #1
    ldrb w10, [x19, x11]
    cmp w10, #'d'
    b.ne 211f
    add x11, x24, #2
    ldrb w10, [x19, x11]
    cmp w10, #'b'
    b.ne 211f
    add x23, x24, #3
211:
    add x24, x24, #1
    b 21b
22: cbz x23, 25f
    add x0, x19, x23
    sub x1, x20, x23
    bl ds_is_runtime_db_suffix
    cbnz x0, 80f

25: // Root ns/migration/vacuum sidecars
    cmp x20, #17
    b.lo 26f
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_sfx_ns_gate
    bl ds_ends_with_c
    cbnz x0, 80f
26: cmp x20, #16
    b.lo 27f
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_sfx_ns_use
    bl ds_ends_with_c
    cbnz x0, 80f
27: cmp x20, #25
    b.lo 28f
    mov x0, x19
    mov x1, x20
    ADDR x2, ds_s_sfx_mig
    bl ds_ends_with_c
    cbnz x0, 80f
28: ADDR x23, ds_rt_vac_sfxs
29: ldr x2, [x23], #8
    cbz x2, 90f
    mov x0, x19
    mov x1, x20
    bl ds_ends_with_c
    cbnz x0, 80f
    b 29b

80: mov x0, #1
    b 99f
90: mov x0, #0
99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #64
    ret

// FN(doc_check_git_tracked_runtime_files)(x0=const STR* beads_dir, x1=const STR* db_path, x2=DVEC* checks) -> 0 or NOT_MINE
FN(doc_check_git_tracked_runtime_files)
    sub sp, sp, #352
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    // [sp, #96..111] canon_beads STR, [sp, #112..127] db_rel STR
    // [sp, #128..143] probe_out STR, [sp, #144..159] prefix STR, [sp, #160..175] repo_root STR
    // [sp, #176..191] first STR, [sp, #192..215] tracked DVEC (STR)
    // [sp, #216..239] SBUF, [sp, #240..255] msg STR, [sp, #256..271] det STR
    // [sp, #272..287] tmp_par STR, [sp, #288..303] tmp_file STR, [sp, #304..343] argv buf (5 ptrs)
    mov x19, x0                     // beads_dir
    mov x20, x1                     // db_path
    mov x21, x2                     // checks

    // 1. Canonicalize beads_dir
    ldr x0, [x19]
    add x1, sp, #96
    bl SYM(file_canon_dir)
    cbnz x0, 97f

    // 2. Compute db_rel inside canon_beads (keeping db_path's leaf filename)
    stp xzr, xzr, [sp, #112]
    ldp x0, x1, [x20]
    add x2, sp, #272                // par
    add x3, sp, #288                // file
    bl ds_split_parent_file
    cbz x0, 5f
    ldp x9, x10, [sp, #272]
    cbz x10, 5f
    add x0, sp, #216
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ldp x1, x2, [sp, #272]
    bl SYM(doc_sb_put)
    add x0, sp, #216
    add x1, sp, #272
    bl ds_sb_to_str
    ldr x0, [sp, #272]
    add x1, sp, #240                // canon_par
    bl SYM(file_canon_dir)
    cbnz x0, 5f
    // Check canon_par == canon_beads or starts with canon_beads + "/"
    ldp x0, x1, [sp, #240]
    ldp x2, x3, [sp, #96]
    bl ds_str_eq
    cbz x0, 3f
    // Direct child of canon_beads -> db_rel = file
    ldp x9, x10, [sp, #288]
    stp x9, x10, [sp, #112]
    b 5f
3:  ldp x0, x1, [sp, #96]
    ldp x2, x3, [sp, #240]
    bl ds_is_ancestor_path
    cbz x0, 5f
    ldp x9, x10, [sp, #240]
    ldr x11, [sp, #104]             // canon_beads.n
    add x11, x11, #1                // skip '/'
    add x0, x9, x11
    sub x1, x10, x11                // rel_par
    ldp x2, x3, [sp, #288]          // file
    add x4, sp, #112
    bl SYM(path_join)

5:  // 3. Build hardened envp & run probe 1: rev-parse --is-inside-work-tree
    bl ds_hardened_git_env
    mov x22, x0                     // envp

    ldr x0, [sp, #96]               // canon_beads
    ADDR x1, ds_git_argv_iswt
    mov x2, x22
    add x3, sp, #128
    bl ds_run_git_probe
    tbnz x0, #63, 97f
    cbz x0, 70f                     // unavailable
    ldp x0, x1, [sp, #128]
    add x2, sp, #128
    bl ds_trim_ascii
    ldp x0, x1, [sp, #128]
    ADDR x2, ds_s_true
    bl ds_str_eq_c
    cbz x0, 70f

    // 4. Probe 2: rev-parse --show-prefix
    ldr x0, [sp, #96]
    ADDR x1, ds_git_argv_pfx
    mov x2, x22
    add x3, sp, #128
    bl ds_run_git_probe
    tbnz x0, #63, 97f
    cbz x0, 70f
    ldp x23, x24, [sp, #128]
    // Must end with '\n'
    cbz x24, 70f
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #10
    b.ne 70f
    mov x24, x9
    cbz x24, 10f
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cmp w10, #13
    csel x24, x9, x24, eq
10: mov x0, x23
    mov x1, x24
    bl SYM(k_utf8)
    cbz x0, 70f
    stp x23, x24, [sp, #144]        // metadata_prefix STR

    cbnz x24, 12f
    // Empty prefix: repo_root = canon_beads, first = "."
    ldp x9, x10, [sp, #96]
    stp x9, x10, [sp, #160]
    ADDR x9, ds_s_dot
    mov x10, #1
    stp x9, x10, [sp, #176]
    b 18f

12: // Non-empty prefix: must end with '/'
    sub x25, x24, #1                // rel_len (without trailing '/')
    ldrb w9, [x23, x25]
    cmp w9, #'/'
    b.ne 70f
    mov x0, x23
    mov x1, x25
    bl ds_valid_rt_path
    cbz x0, 70f
    // Verify canon_beads ends with "/" + relative, and compute repo_root = canon_beads without "/" + relative
    ldp x26, x27, [sp, #96]         // cb_p, cb_n
    add x9, x25, #1
    cmp x27, x9
    b.lo 70f
    sub x28, x27, x25               // pos of relative in cb
    sub x27, x28, #1                // slash pos (saved in callee-saved x27!)
    ldrb w10, [x26, x27]
    cmp w10, #'/'
    b.ne 70f
    add x0, x26, x28
    mov x1, x23
    mov x2, x25
    bl SYM(k_equal)
    cbz x0, 70f
    // repo_root = cb[0 .. (x27 == 0 ? 1 : x27)] NUL-terminated
    cmp x27, #0
    cinc x28, x27, eq
    add x0, sp, #216
    add x1, x28, #16
    bl SYM(doc_sb_init)
    add x0, sp, #216
    mov x1, x26
    mov x2, x28
    bl SYM(doc_sb_put)
    add x0, sp, #216
    add x1, sp, #160
    bl ds_sb_to_str
    // first = segment of prefix up to first '/' (NUL-terminated)
    mov x28, #0
14: cmp x28, x25
    b.hs 15f
    ldrb w10, [x23, x28]
    cmp w10, #'/'
    b.eq 15f
    add x28, x28, #1
    b 14b
15: add x0, sp, #216
    add x1, x28, #16
    bl SYM(doc_sb_init)
    add x0, sp, #216
    mov x1, x23
    mov x2, x28
    bl SYM(doc_sb_put)
    add x0, sp, #216
    add x1, sp, #176
    bl ds_sb_to_str

18: // 5. Probe 3: ls-files --cached -z -- <first>
    ADDR x9, ds_git_s_lsfiles
    str x9, [sp, #304]
    ADDR x9, ds_git_s_cached
    str x9, [sp, #312]
    ADDR x9, ds_git_s_z
    str x9, [sp, #320]
    ADDR x9, ds_git_s_dashdash
    str x9, [sp, #328]
    ldr x9, [sp, #176]
    str x9, [sp, #336]
    str xzr, [sp, #344]

    ldr x0, [sp, #160]              // repo_root
    add x1, sp, #304
    mov x2, x22                     // envp
    add x3, sp, #128
    bl ds_run_git_probe
    tbnz x0, #63, 97f
    cbz x0, 70f

    // 6. Parse NUL-separated records in probe_out
    stp xzr, xzr, [sp, #192]
    str xzr, [sp, #208]
    ldp x23, x24, [sp, #128]        // p, len
    cbz x24, 50f
    // Must end with NUL
    sub x9, x24, #1
    ldrb w10, [x23, x9]
    cbnz w10, 70f
    add x24, x23, x24               // end

20: cmp x23, x24
    b.hs 50f
    mov x25, x23                    // rec_start
21: ldrb w9, [x23], #1
    cbnz w9, 21b
    sub x26, x23, x25
    sub x26, x26, #1                // rec_len
    // Must be valid UTF-8 and valid runtime index path
    mov x0, x25
    mov x1, x26
    bl SYM(k_utf8)
    cbz x0, 70f
    mov x0, x25
    mov x1, x26
    bl ds_valid_rt_path
    cbz x0, 70f

    // Check scope_crosses_tracked_non_directory against metadata_path
    ldp x27, x28, [sp, #144]        // prefix_p, prefix_n
    cbz x28, 25f
    sub x28, x28, #1                // metadata_path len (without trailing '/')
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, x28
    bl ds_str_eq
    cbnz x0, 70f
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, x28
    bl ds_is_ancestor_path
    cbnz x0, 70f

25: // Strip metadata_prefix
    ldp x27, x28, [sp, #144]
    cbz x28, 26f
    mov x0, x25
    mov x1, x26
    mov x2, x27
    mov x3, x28
    bl ds_starts_with
    cbz x0, 20b                     // outside metadata_prefix -> skip
    add x25, x25, x28
    sub x26, x26, x28
26: // Check if rel is ancestor of db_rel
    ldp x2, x3, [sp, #112]
    cbz x2, 27f
    mov x0, x25
    mov x1, x26
    bl ds_is_ancestor_path
    cbnz x0, 70f
27: mov x0, x25
    mov x1, x26
    ldp x2, x3, [sp, #112]
    bl ds_is_runtime_git_path
    cbz x0, 20b
    add x0, sp, #192
    mov x1, #16
    bl ds_vec_grow
    stp x25, x26, [x0]
    b 20b

50: // Sort & dedup tracked
    ldp x0, x1, [sp, #192]
    bl SYM(doc_sort_strs)
    ldp x0, x1, [sp, #192]
    bl SYM(doc_dedup_strs)
    str x0, [sp, #200]
    ldp x23, x24, [sp, #192]        // tracked ptr, cnt
    cbnz x24, 55f
    // Clean: inspected=true, tracked_count=0
    ADDR x9, ds_s_grf_clean_det
    mov x10, #ds_s_grf_clean_det_len
    stp x9, x10, [sp, #256]
    mov x0, x21
    ADDR x1, ds_chk_git_rf
    mov x2, #0
    mov x3, #0
    add x4, sp, #256
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 99f

55: // Tracked runtime files found (still status OK = 0!)
    add x0, sp, #216
    mov x1, #192
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ADDR x1, ds_s_grf_msg1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #216
    ADDR x1, ds_s_grf_msg2
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    add x1, sp, #240
    bl ds_sb_to_str

    add x0, sp, #216
    mov x1, #512
    bl SYM(doc_sb_init)
    add x0, sp, #216
    ADDR x1, ds_s_grf_det1
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #216
    ADDR x1, ds_s_grf_det2
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    mov x1, x23
    mov x2, x24
    bl SYM(doc_sb_jstr_arr)
    add x0, sp, #216
    ADDR x1, ds_s_grf_det3
    bl SYM(doc_sb_put_c)
    add x0, sp, #216
    add x1, sp, #256
    bl ds_sb_to_str

    mov x0, x21
    ADDR x1, ds_chk_git_rf
    mov x2, #0
    add x3, sp, #240
    add x4, sp, #256
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 99f

70: // Unavailable
    ADDR x9, ds_s_grf_unavail_msg
    mov x10, #ds_s_grf_unavail_msg_len
    stp x9, x10, [sp, #240]
    ADDR x9, ds_s_grf_unavail_det
    mov x10, #ds_s_grf_unavail_det_len
    stp x9, x10, [sp, #256]
    mov x0, x21
    ADDR x1, ds_chk_git_rf
    mov x2, #0
    add x3, sp, #240
    add x4, sp, #256
    bl SYM(doc_push_check_fid)
    mov x0, #0
    b 99f

97: mov x0, #NOT_MINE
99: ldp x27, x28, [sp, #80]
    ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #352
    ret
END(doc_check_git_tracked_runtime_files)

// ============================================================================
// SECTION 9: Rich TTY rendering via panel.S (`leftovers.rt::doctor_rich`)
// ============================================================================

// ds_rich_push_check(x0=TXT* body, x1=const CHECK_ITEM* chk)
ds_rich_push_check:
    sub sp, sp, #160
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    // [sp, #64..87] SBUF wrapped, [sp, #88..111] SBUF pretty
    mov x19, x0                     // body
    mov x20, x1                     // chk
    ldr x21, [x20, #CHK_STATUS]
    cbnz x21, 1f
    mov x1, #ST_SUCCESS
    ADDR x2, ds_s_b_ok
    mov x3, #4
    b 3f
1:  cmp x21, #1
    b.ne 2f
    mov x1, #ST_WARNING
    ADDR x2, ds_s_b_warn
    mov x3, #6
    b 3f
2:  mov x1, #ST_ERROR
    ADDR x2, ds_s_b_err
    mov x3, #7
3:  mov x0, x19
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_sp1
    mov x3, #1
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #ST_BOLD
    ldp x2, x3, [x20, #CHK_NAME_P]
    bl SYM(txt_add)
    ldr x9, [x20, #CHK_MSG_P]
    cbz x9, 4f
    mov x0, x19
    mov x1, #ST_DIM
    ADDR x2, ds_s_colon_sp
    mov x3, #2
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ldp x2, x3, [x20, #CHK_MSG_P]
    bl SYM(txt_add)
4:  mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // If status != 0 && details != 0: pretty-print "{" + det + "}" at indent 0, 4-space dim prefix per line
    cbz x21, 99f
    ldp x9, x10, [x20, #CHK_DET_P]
    cbz x9, 99f
    add x0, sp, #64
    add x1, x10, #16
    bl SYM(doc_sb_init)
    add x0, sp, #64
    mov w1, #'{'
    bl SYM(doc_sb_byte)
    add x0, sp, #64
    ldp x1, x2, [x20, #CHK_DET_P]
    bl SYM(doc_sb_put)
    add x0, sp, #64
    mov w1, #'}'
    bl SYM(doc_sb_byte)

    add x0, sp, #88
    ldr x1, [sp, #(64 + DV_LEN)]
    lsl x1, x1, #1
    add x1, x1, #64
    bl SYM(doc_sb_init)
    ldp x0, x1, [sp, #64]
    mov x2, #0
    add x3, sp, #88
    bl ds_pretty_json_at

    ldp x22, x23, [sp, #88]         // cur, rem
5:  cbz x23, 99f
    mov x0, x22
    mov x1, x23
    bl SYM(k_line)
    mov x24, x0                     // line_len
    mov x0, x19
    mov x1, #ST_DIM
    ADDR x2, ds_s_sp4
    mov x3, #4
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #ST_DIM
    mov x2, x22
    mov x3, x24
    bl SYM(txt_add)
    mov x0, x19
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl
    mov x3, #1
    bl SYM(txt_add)
    add x22, x22, x24
    sub x23, x23, x24
    cbz x23, 99f
    add x22, x22, #1                // skip '\n'
    sub x23, x23, #1
    b 5b

99: ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #160
    ret

// FN(doc_render_rich)(x0=no_workspace, or 2: behind --repair, where a warning is still "OK", x1=const char* health_word_or_0, x2=const DVEC* shown_ptr_arr_or_0)
// Caller MUST have called rich_mode() > 0 already!
// Returns exit status (66 if no_workspace, 0 if ok, 1 if findings) or NOT_MINE.
FN(doc_render_rich)
    sub sp, sp, #208
    stp x29, x30, [sp]
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    // [sp, #80..103] SBUF counts, [sp, #112..175] synthetic no_ws CHECK_ITEM (64B), [sp, #176] --repair
    and x9, x0, #2
    str x9, [sp, #176]
    and x19, x0, #1                 // no_workspace
    mov x20, x1                     // health_word_or_0
    mov x21, x2                     // shown DVEC* of CHECK_ITEM*

    // Count ok / warn / err
    mov x22, #0                     // ok_c
    mov x23, #0                     // warn_c
    mov x24, #0                     // err_c
    cbz x19, 1f
    mov x24, #1
    b 5f
1:  ldp x9, x10, [x21, #DV_PTR]
2:  cbz x10, 5f
    ldr x11, [x9], #8
    ldr x12, [x11, #CHK_STATUS]
    cmp x12, #0
    cinc x22, x22, eq
    cmp x12, #1
    cinc x23, x23, eq
    cmp x12, #2
    cinc x24, x24, eq
    sub x10, x10, #1
    b 2b

5:  orr x9, x23, x24
    ldr x10, [sp, #176]
    cmp x10, #0
    csel x9, x24, x9, ne
    cmp x9, #0
    cset x25, eq                    // is_ok

    mov x0, #ST_NONE
    bl SYM(txt_new)
    mov x26, x0                     // TXT* body

    // "Diagnostics Report\n\n"
    mov x0, x26
    mov x1, #ST_BOLD
    ADDR x2, ds_s_rich_hdr
    mov x3, #ds_s_rich_hdr_len
    bl SYM(txt_add)
    mov x0, x26
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // "Status: OK" or "Status: Issues found"
    mov x0, x26
    mov x1, #ST_DIM
    ADDR x2, ds_s_rich_st
    mov x3, #8
    bl SYM(txt_add)
    cbz x25, 6f
    mov x1, #ST_SUCCESS
    ADDR x2, ds_s_rich_ok
    mov x3, #2
    b 7f
6:  mov x1, #ST_ERROR
    ADDR x2, ds_s_rich_iss
    mov x3, #12
7:  mov x0, x26
    bl SYM(txt_add)
    mov x0, x26
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl
    mov x3, #1
    bl SYM(txt_add)

    // Optional "Health: <word>\n"
    cbz x20, 8f
    mov x0, x26
    mov x1, #ST_DIM
    ADDR x2, ds_s_rich_hlth
    mov x3, #8
    bl SYM(txt_add)
    mov x0, x20
    bl ds_c_len
    mov x3, x0
    mov x2, x20
    mov x1, #ST_ACCENT
    mov x0, x26
    bl SYM(txt_add)
    mov x0, x26
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl
    mov x3, #1
    bl SYM(txt_add)

8:  // "Checks: <ok> ok, <warn> warn, <err> error\n\n"
    mov x0, x26
    mov x1, #ST_DIM
    ADDR x2, ds_s_rich_chks
    mov x3, #8
    bl SYM(txt_add)
    add x0, sp, #80
    mov x1, #64
    bl SYM(doc_sb_init)
    add x0, sp, #80
    mov x1, x22
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_rich_c1
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x23
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_rich_c2
    bl SYM(doc_sb_put_c)
    add x0, sp, #80
    mov x1, x24
    bl SYM(doc_sb_u64)
    add x0, sp, #80
    ADDR x1, ds_s_rich_c3
    bl SYM(doc_sb_put_c)
    mov x0, x26
    mov x1, #ST_ACCENT
    ldp x2, x3, [sp, #80]
    bl SYM(txt_add)
    mov x0, x26
    mov x1, #PC_PLAIN
    ADDR x2, ds_s_nl2
    mov x3, #2
    bl SYM(txt_add)

    cbz x19, 12f
    // Synthetic no_workspace check
    ADDR x9, ds_s_chk_beads_dir
    mov x10, #9
    stp x9, x10, [sp, #(112 + CHK_NAME_P)]
    ADDR x9, ds_s_nows_msg
    mov x10, #ds_s_nows_msg_len
    stp x9, x10, [sp, #(112 + CHK_MSG_P)]
    ADDR x9, ds_s_nows_det
    mov x10, #ds_s_nows_det_len
    stp x9, x10, [sp, #(112 + CHK_DET_P)]
    mov x9, #2
    str x9, [sp, #(112 + CHK_STATUS)]
    mov x0, x26
    add x1, sp, #112
    bl ds_rich_push_check
    b 20f

12: ldp x22, x23, [x21, #DV_PTR]
13: cbz x23, 20f
    ldr x1, [x22], #8
    mov x0, x26
    bl ds_rich_push_check
    sub x23, x23, #1
    b 13b

20: mov x0, #ST_BOLD
    ADDR x1, ds_s_rich_title
    mov x2, #6
    bl SYM(txt_styled)
    mov x1, x0
    mov x0, x26
    mov x2, #ST_MUTED
    bl SYM(panel_out)
    cbnz x0, 97f

    cbnz x19, 22f
    cmp x25, #0
    cset x0, eq
    b 99f
22: mov x0, #66
    b 99f
97: mov x0, #NOT_MINE
99: ldp x25, x26, [sp, #64]
    ldp x23, x24, [sp, #48]
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp]
    add sp, sp, #208
    ret
END(doc_render_rich)

// ============================================================================
// SECTION 10: Read-only data & packed doc_data.h
// ============================================================================
RODATA
#include "doc_data.h"

ds_hex_chars:       .ascii "0123456789abcdef"
ds_s_dot:           .asciz "."
ds_s_dot_beads:     .asciz ".beads"
ds_s_under_beads:   .asciz "_beads"
ds_s_beads_tail:    .asciz "beads"
ds_s_redirect:      .asciz "redirect"
ds_s_beads_db:      .asciz "beads.db"
ds_s_issues_jsonl:  .asciz "issues.jsonl"
ds_s_beads_jsonl:   .asciz "beads.jsonl"
ds_s_slash_tmp:     .asciz "/tmp"
ds_s_true:          .asciz "true"
ds_s_false:         .asciz "false"
ds_s_null:          .asciz "null"
ds_s_json:          .asciz "json"
ds_s_toon:          .asciz "toon"
ds_s_ok:            .asciz "ok"
ds_s_warn:          .asciz "warn"
ds_s_error:         .asciz "error"
ds_s_empty:         .asciz ""
ds_s_empty_arr:     .asciz "[]"
ds_s_arr_open:      .asciz "[\n"
ds_s_arr_close2:    .asciz "\n  ]"
ds_s_obj_close4:    .asciz "\n    }"
ds_s_comma_nl:      .asciz ",\n"
ds_s_comma_nl_4:    .asciz ",\n    "
ds_s_comma_sp:      .asciz ", "
ds_s_json_end:      .asciz "\n}\n"
ds_s_sp1:           .asciz " "
ds_s_sp4:           .asciz "    "
ds_s_sp6:           .asciz "      "
ds_s_sp8:           .asciz "        "
ds_s_colon_sp:      .asciz ": "
ds_s_nl:            .asciz "\n"
ds_s_nl2:           .asciz "\n\n"
ds_s_sp_lparen:     .asciz " ("
ds_s_rparen_nl:     .asciz ")\n"
ds_s_plus_0000:     .ascii "+00:00"
ds_s_yes_nl:        .asciz "yes\n"
ds_s_no_nl:         .asciz "no\n"

// Env names
ds_env_beads_dir:   .asciz "BEADS_DIR="
ds_env_bd_db:       .asciz "BD_DB="
ds_env_bd_database: .asciz "BD_DATABASE="
ds_env_beads_db:    .asciz "BEADS_DB="
ds_env_tmpdir:      .asciz "TMPDIR="
ds_env_runs_dir:    .asciz "BR_DOCTOR_RUNS_DIR="

// Prefix check strings
ds_s_beads_dir_err: .asciz "BEADS_DIR not found or not a .beads directory: "
ds_s_db_ov_err1:    .asciz "database override '"
ds_s_db_ov_err2:    .asciz "' not found or not a .beads directory: "
ds_s_fld_git_rf:    .asciz "git-runtime-files"
TEXT_LIT ds_s_git_rf_conflict, "--git-runtime-files requires the flat doctor report; omit doctor subcommands, --selftest, --bundle, --repair-indexes, and --robot-triage"
ds_s_fld_selftest:  .asciz "selftest"
ds_s_selftest_pfx:  .asciz "br-selftest-"
ds_s_selftest_err1: .asciz "cannot create a throwaway workspace: "
ds_s_selftest_err2: .asciz " at path "
ds_s_fld_bundle:    .asciz "bundle"
ds_s_bundle_err1:   .asciz "cannot create "
ds_s_bundle_err2:   .asciz " (an existing file is never overwritten): "

// robot-docs JSON framing
TEXT_LIT ds_s_rdocs_j1, "{\n  \"schema_version\": \"br.doctor.robot_docs.v1\",\n  \"tool\": \"br\",\n  \"tool_version\": \"0.7.6\",\n  \"contract_version\": \"br.doctor.contract.v1\",\n  \"title\": \"br doctor \342\200\224 Agent Handbook\",\n  \"line_count\": "
TEXT_LIT ds_s_rdocs_j2, ",\n  \"handbook\": "
TEXT_LIT ds_s_rdocs_j3, "\n}\n"

// capabilities strings
ds_s_dcap_t1:       .asciz "  Fixers     : "
ds_s_dcap_t2:       .asciz " registered\n  Detectors  : "
ds_s_dcap_t3:       .asciz " registered\n\nUse `br doctor capabilities --format json` for the machine envelope.\n"
ds_s_dcap_jdet:     .asciz ",\n  \"detectors\": "
ds_s_fx_1:          .asciz "    {\n      \"id\": "
ds_s_fx_2:          .asciz ",\n      \"subsystem\": "
ds_s_fx_3:          .asciz ",\n      \"auto_fixable\": "
ds_s_fx_4:          .asciz ",\n      \"mutates\": "
ds_s_fx_5:          .asciz ",\n      \"addressed_findings\": "
ds_s_fx_6:          .asciz ",\n      \"filter_ids\": "
ds_s_det_3:         .asciz ",\n      \"severity_default\": "
ds_s_det_4:         .asciz ",\n      \"fast_path\": "
ds_s_pf_1:          .asciz "    {\n      \"check_name\": "
ds_s_pf_2:          .asciz ",\n      \"finding_id\": "

// explain strings
ds_s_fld_finding_id: .asciz "finding_id"
ds_s_exp_unk1:       .asciz "unknown finding id or check name '"
ds_s_exp_unk2:       .asciz "'; "
ds_s_exp_unk_list:   .asciz "run `br doctor explain --list` to see every finding id"
ds_s_exp_unk_near:   .asciz "nearest: "
ds_s_expl_list_j1:   .asciz "{\n  \"schema_version\": \"br.doctor.explain.v1\",\n  \"findings\": "
TEXT_LIT ds_s_no_workspace, "no_workspace"
TEXT_LIT ds_s_no_ws_exp_msg, "No .beads workspace found; run `br init` or `cd` into one"
TEXT_LIT ds_s_not_observed, "not_observed"
ds_s_not_obs_m1:     .asciz "The flat doctor run did not emit `"
ds_s_not_obs_m2:     .asciz "` for this workspace (the check may only run in --repair or in a mode this workspace does not trigger)"
ds_s_expt_sub:       .asciz "  subsystem : "
ds_s_expt_sev:       .asciz "  severity: "
ds_s_expt_fast:      .asciz "  fast-path: "
ds_s_expt_obs:       .asciz "  observed  : "
ds_s_expt_msg:       .asciz "  message   : "
ds_s_expt_det:       .asciz "  details   : "
ds_s_expt_nofix:     .asciz "  fixers    : none (advisory finding; resolve by hand or rerun after a repair)\n"
ds_s_expt_fix1:      .asciz "  fixer     : "
ds_s_expt_fix2:      .asciz " (auto: "
ds_s_expt_fix3:      .asciz ", mutates: "
ds_s_expt_fix4:      .asciz ") -> br doctor --repair --dry-run --only "
ds_s_expt_next_doc:  .asciz "  next      : br doctor --json\n"
ds_s_expt_next_dry:  .asciz "  next      : br doctor --repair --dry-run --only "
ds_s_expt_next_cap:  .asciz "  next      : br doctor capabilities --format json --command "
ds_s_cmd_dry_pfx:    .asciz "br doctor --repair --dry-run --only "
ds_s_cmd_rep_pfx:    .asciz "br doctor --repair --only "
ds_s_cmd_cap_pfx:    .asciz "br doctor capabilities --format json --command "
ds_s_expj_1:         .asciz "{\n  \"schema_version\": \"br.doctor.explain.v1\",\n  \"finding_id\": "
ds_s_expj_2:         .asciz ",\n  \"check_name\": "
ds_s_expj_3:         .asciz ",\n  \"subsystem\": "
ds_s_expj_4:         .asciz ",\n  \"severity_default\": "
ds_s_expj_5:         .asciz ",\n  \"fast_path\": "
ds_s_expj_null_det:  .asciz "null,\n  \"severity_default\": null,\n  \"fast_path\": null"
ds_s_expj_6:         .asciz ",\n  \"observed_status\": "
ds_s_expj_7:         .asciz ",\n  \"observed_at\": "
ds_s_expj_8:         .asciz ",\n  \"message\": "
ds_s_expj_9:         .asciz ",\n  \"details\": "
ds_s_expj_10:        .asciz ",\n  \"fixers\": "
ds_s_expj_fx_dry:    .asciz ",\n      \"dry_run_command\": "
ds_s_expj_fx_cmd:    .asciz ",\n      \"command\": "
ds_s_expj_11:        .asciz ",\n  \"next_commands\": [\n    \"br doctor --json\""
ds_s_expj_end:       .asciz "\n  ]\n}\n"

// ls strings
ds_s_runs:               .asciz "runs"
ds_s_dot_doctor_runs:    .asciz ".doctor/runs"
ds_s_actions_jsonl:      .asciz "actions.jsonl"
ds_s_report_json:        .asciz "report.json"
ds_s_exit_code:          .asciz "exit_code"
ds_s_ls_empty:           .asciz "no doctor runs in "
ds_s_ls_hdr:             .asciz "run_id                           started_at               exit    actions\n"
ds_s_lsj_1:              .asciz "{\n  \"schema_version\": \"br.doctor.runs_list.v1\",\n  \"runs_dir\": "
ds_s_lsj_2:              .asciz ",\n  \"count\": "
ds_s_lsj_3:              .asciz ",\n  \"runs\": ["
ds_s_lsj_empty_end:      .asciz "]\n}\n"
ds_s_lsj_nonempty_end:   .asciz "\n  ]\n}\n"
ds_s_lsj_row_first:      .asciz "\n    {\n      \"run_id\": "
ds_s_lsj_row_next:       .asciz ",\n    {\n      \"run_id\": "
ds_s_lsj_started:        .asciz ",\n      \"started_at\": "
ds_s_lsj_exit:           .asciz ",\n      \"exit_code\": "
ds_s_lsj_acts:           .asciz ",\n      \"action_count\": "

// robot-triage strings
ds_s_tri_1:          .asciz "{\n  \"schema_version\": \"br.doctor.triage.v1\",\n  \"summary\": "
ds_s_tri_healthy:    .asciz "\"workspace healthy\""
ds_s_tri_sum_mid:    .asciz " error(s) and "
ds_s_tri_sum_end:    .asciz " warning(s) detected\""
ds_s_tri_2:          .asciz ",\n  \"findings\": "
ds_s_tri_sev:        .asciz ",\n      \"severity\": "
ds_s_tri_msg:        .asciz ",\n      \"message\": "
ds_s_P0:             .asciz "P0"
ds_s_P2:             .asciz "P2"
ds_s_tri_3:          .asciz ",\n  \"actions_planned\": [],\n  \"recommended_command\": "
ds_s_tri_rec_h:      .asciz "br doctor health"
ds_s_tri_rec_w:      .asciz "br doctor"
ds_s_tri_rec_e:      .asciz "br doctor --repair --dry-run"
ds_s_tri_4:          .asciz ",\n  \"capabilities_url\": \"br doctor capabilities --format json\",\n  \"robot_docs_command\": \"br doctor robot-docs\",\n  \"quick_ref\": {\n    \"healthy\": "
ds_s_tri_5:          .asciz ",\n    \"warn\": "
ds_s_tri_6:          .asciz ",\n    \"error\": "
ds_s_tri_end:        .asciz "\n  }\n}\n"

// --git-runtime-files strings
ds_ge_gcm_pfx:       .asciz "GCM_INTERACTIVE="
ds_ge_pager_pfx:     .asciz "PAGER="
ds_ge_lcall_pfx:     .asciz "LC_ALL="
ds_ge_opt_locks:     .asciz "GIT_OPTIONAL_LOCKS=0"
ds_ge_term_prompt:   .asciz "GIT_TERMINAL_PROMPT=0"
ds_ge_lit_path:      .asciz "GIT_LITERAL_PATHSPECS=1"
ds_ge_no_lazy:       .asciz "GIT_NO_LAZY_FETCH=1"
ds_ge_attr_nosys:    .asciz "GIT_ATTR_NOSYSTEM=1"
ds_ge_git_pager:     .asciz "GIT_PAGER="
ds_ge_pager:         .asciz "PAGER="
ds_ge_gcm:           .asciz "GCM_INTERACTIVE=Never"
ds_ge_lcall:         .asciz "LC_ALL=C"
ds_ge_cfg_nosys:     .asciz "GIT_CONFIG_NOSYSTEM=1"
ds_ge_cfg_glob:      .asciz "GIT_CONFIG_GLOBAL=/dev/null"

ds_git_s_git:        .asciz "git"
ds_git_s_noopt:      .asciz "--no-optional-locks"
ds_git_s_c:          .asciz "-c"
ds_git_s_fsm:        .asciz "core.fsmonitor=false"
ds_git_s_uc:         .asciz "core.untrackedCache=false"
ds_git_s_hooks:      .asciz "core.hooksPath=/dev/null"
ds_git_s_attrs:      .asciz "core.attributesFile=/dev/null"
ds_git_s_revparse:   .asciz "rev-parse"
ds_git_s_iswt:       .asciz "--is-inside-work-tree"
ds_git_s_showpfx:    .asciz "--show-prefix"
ds_git_s_lsfiles:    .asciz "ls-files"
ds_git_s_cached:     .asciz "--cached"
ds_git_s_z:          .asciz "-z"
ds_git_s_dashdash:   .asciz "--"

ds_s_rt_stale:       .asciz ".stale_"
ds_s_rt_rebuild:     .asciz ".rebuild_"
ds_s_rt_bad:         .asciz ".bad"
ds_s_rt_corrupt:     .asciz ".corrupt"
ds_s_rt_c_rec:       .asciz ".br_recovery"
ds_s_rt_c_hist:      .asciz ".br_history"
ds_s_rt_c_wl:        .asciz ".write-waiters.lock"
ds_s_rt_c_widx:      .asciz ".br-wal-index-"
ds_s_dot_lock:       .asciz ".lock"
ds_s_sfx_wal:        .asciz "-wal"
ds_s_sfx_shm:        .asciz "-shm"
ds_s_sfx_jrn:        .asciz "-journal"
ds_s_sfx_cert:       .asciz "-wal-cert"
ds_s_sfx_cert_h:     .asciz "-wal-cert-head"
ds_s_sfx_ns_gate:    .asciz "-fsqlite-ns-gate"
ds_s_sfx_ns_use:     .asciz "-fsqlite-ns-use"
ds_s_sfx_mig:        .asciz ".fsqlite-migration-state"
ds_s_vac_wal:        .asciz ".vacuum-wal"
ds_s_vac_shm:        .asciz ".vacuum-shm"
ds_s_vac_jrn:        .asciz ".vacuum-journal"
ds_s_vac_cert:       .asciz ".vacuum-wal-cert"
ds_s_vac_cert_h:     .asciz ".vacuum-wal-cert-head"

ds_chk_git_rf:       .asciz "git.tracked_runtime_files"
TEXT_LIT ds_s_grf_clean_det, "\"inspected\":true,\"tracked_count\":0"
TEXT_LIT ds_s_grf_unavail_msg, "Git runtime-file inventory is unavailable; run `br vcs-status --runtime-files --json` for details"
TEXT_LIT ds_s_grf_unavail_det, "\"inspected\":false"
ds_s_grf_msg1:       .asciz "Git tracks "
ds_s_grf_msg2:       .asciz " beads DB runtime file(s) under .beads/ (run `br vcs-status --runtime-files` for details)"
ds_s_grf_det1:       .asciz "\"inspected\":true,\"tracked_count\":"
ds_s_grf_det2:       .asciz ",\"tracked_files\":"
ds_s_grf_det3:       .asciz ",\"remediation\":\"Do not naively run `git rm --cached`. Follow docs/reliability/TRACKED_RUNTIME_AUDIT.md to snapshot local state and coordinate untracking across clones.\""

// Rich TTY strings
ds_s_b_ok:           .asciz "[OK]"
ds_s_b_warn:         .asciz "[WARN]"
ds_s_b_err:          .asciz "[ERROR]"
TEXT_LIT ds_s_rich_hdr, "Diagnostics Report\n"
ds_s_rich_st:        .asciz "Status: "
ds_s_rich_ok:        .asciz "OK"
ds_s_rich_iss:       .asciz "Issues found"
ds_s_rich_hlth:      .asciz "Health: "
ds_s_rich_chks:      .asciz "Checks: "
ds_s_rich_c1:        .asciz " ok, "
ds_s_rich_c2:        .asciz " warn, "
ds_s_rich_c3:        .asciz " error"
ds_s_rich_title:     .asciz "Doctor"
ds_s_chk_beads_dir:  .asciz "beads_dir"
TEXT_LIT ds_s_nows_msg, "Missing .beads directory (run `br init`)"
TEXT_LIT ds_s_nows_det, "\"finding_id\":\"fm-configs-metadata-json-stale\""

RELRO
.p2align 3
ds_git_env_add:
    .quad ds_ge_opt_locks
    .quad ds_ge_term_prompt
    .quad ds_ge_lit_path
    .quad ds_ge_no_lazy
    .quad ds_ge_attr_nosys
    .quad ds_ge_git_pager
    .quad ds_ge_pager
    .quad ds_ge_gcm
    .quad ds_ge_lcall
    .quad ds_ge_cfg_nosys
    .quad ds_ge_cfg_glob
    .quad 0

ds_git_prefix_argv:
    .quad ds_git_s_git
    .quad ds_git_s_noopt
    .quad ds_git_s_c
    .quad ds_git_s_fsm
    .quad ds_git_s_c
    .quad ds_git_s_uc
    .quad ds_git_s_c
    .quad ds_git_s_hooks
    .quad ds_git_s_c
    .quad ds_git_s_attrs
    .quad 0

ds_git_argv_iswt:
    .quad ds_git_s_revparse
    .quad ds_git_s_iswt
    .quad 0

ds_git_argv_pfx:
    .quad ds_git_s_revparse
    .quad ds_git_s_showpfx
    .quad 0

ds_rt_db_sfxs:
    .quad ds_s_sfx_wal
    .quad ds_s_sfx_shm
    .quad ds_s_sfx_jrn
    .quad ds_s_sfx_cert
    .quad ds_s_sfx_cert_h
    .quad ds_s_sfx_ns_gate
    .quad ds_s_sfx_ns_use
    .quad ds_s_sfx_mig
    .quad 0

ds_rt_vac_sfxs:
    .quad ds_s_vac_wal
    .quad ds_s_vac_shm
    .quad ds_s_vac_jrn
    .quad ds_s_vac_cert
    .quad ds_s_vac_cert_h
    .quad 0

NOTE_STACK
